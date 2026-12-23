"""livetv.py — TV EN DIRECT pour CinéVault (IPTV / M3U).

Charge des playlists M3U publiques (iptv-org) — vraies chaînes en .m3u8 direct, pas
de YouTube. L'utilisateur étant au QUÉBEC, les chaînes canadiennes (dont Radio-Canada
géo-bloquées au Canada) fonctionnent ; on ajoute des chaînes internationales libres.

Le lecteur CinéVault lit le HLS nativement. Le catalogue est contrôlé en fond et
seules les chaînes récemment lisibles sont proposées ; les services protégés
restent des liens officiels dans /api/livetv/directory.

Intégration server.py :
    from livetv import register_livetv_routes, prefetch_channels
    register_livetv_routes(app)
    prefetch_channels()
"""
from __future__ import annotations

import base64
import ipaddress
import json
from pathlib import Path
import re
import socket
import threading
import time
from urllib.parse import quote, urljoin, urlsplit

import requests
from flask import Response, abort, jsonify, request

from app.core.live_tv_catalog import LiveTvCatalog, ProbeError
from app.core.live_window import LiveWindow

_live_window = LiveWindow()
_live_captures = threading.BoundedSemaphore(4)

# Source : iptv-org, une playlist PAR PAYS → le `group` de la chaîne = le pays.
_PLAYLISTS = {
    "Canada": "https://iptv-org.github.io/iptv/countries/ca.m3u",
    "France": "https://iptv-org.github.io/iptv/countries/fr.m3u",
    "USA":    "https://iptv-org.github.io/iptv/countries/us.m3u",
    # Francophonie d'Europe + Royaume-Uni (mêmes règles : seuls les directs vérifiés s'affichent).
    "Belgique":    "https://iptv-org.github.io/iptv/countries/be.m3u",
    "Suisse":      "https://iptv-org.github.io/iptv/countries/ch.m3u",
    "Luxembourg":  "https://iptv-org.github.io/iptv/countries/lu.m3u",
    "Royaume-Uni": "https://iptv-org.github.io/iptv/countries/uk.m3u",
}
_UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
       "(KHTML, like Gecko) Chrome/124.0 Safari/537.36")

_TTL = 6 * 3600          # rafraîchit les playlists toutes les 6 h
_channels: list[dict] = []   # liste plate de chaînes résolues
_by_id: dict[str, dict] = {}
_ts = 0.0
_lock = threading.Lock()

# Attributs : texte sans virgule OU chaîne entre guillemets (qui, elle, peut en contenir :
# http-user-agent="… (KHTML, like Gecko) …") — sinon le nom de la chaîne était coupé là.
_EXTINF = re.compile(
    r'#EXTINF:-1\s*(?P<attrs>(?:[^,"]|"[^"]*")*),(?P<name>.+)')
_ATTR = re.compile(r'([\w-]+)="([^"]*)"')


def _slug(s: str) -> str:
    s = re.sub(r'[^a-z0-9]+', '-', (s or '').lower()).strip('-')
    return s[:48] or 'chan'


def _parse_m3u(text: str, country: str) -> list[dict]:
    out, cur = [], None
    for line in text.splitlines():
        line = line.strip()
        if line.startswith('#EXTINF'):
            m = _EXTINF.match(line)
            if not m:
                cur = None
                continue
            attrs = dict(_ATTR.findall(m.group('attrs')))
            name = m.group('name').strip()
            cur = {
                "name_raw": name,
                "logo": attrs.get('tvg-logo', ''),
                "group": (attrs.get('group-title', '') or 'Général').split(';')[0].strip(),
                "country": country,
            }
        elif line and not line.startswith('#') and cur is not None:
            cur["url"] = line
            out.append(cur)
            cur = None
    return out


def _clean_name(n: str) -> str:
    # retire les annotations [1080p] [Geo-blocked] [Not 24/7] (…) en fin
    n = re.sub(r'[Ⓐ-⓪]+', '', n)        # marqueurs Ⓖ Ⓓ Ⓨ (qualité/source Free-TV)
    n = re.sub(r'\s*\((\d{3,4}p)\)', '', n)
    n = re.sub(r'\s*\[[^\]]*\]', '', n)
    return n.strip()


_catalog_instance = None
_catalog_lock = threading.Lock()
_report_limit = {}
_report_limit_lock = threading.Lock()


def _publish_catalog(rows, timestamp):
    """Keep the existing relay / live captions lookup compatible with the directory."""
    global _channels, _by_id, _ts
    with _lock:
        _channels = rows
        _by_id = {row["id"]: row for row in rows}
        _ts = timestamp


def _catalog():
    global _catalog_instance
    if _catalog_instance is None:
        with _catalog_lock:
            if _catalog_instance is None:
                base = Path(__file__).resolve().parent
                _catalog_instance = LiveTvCatalog(
                    _PLAYLISTS, base / "app/data/livetv_curated.json",
                    base / "cache/livetv/catalog.json", on_publish=_publish_catalog)
    return _catalog_instance


_epg_instance = None
_epg_lock = threading.Lock()


def _epg():
    """Guide des programmes (« En cours / Ensuite »). Jamais bloquant, jamais une panne de TV."""
    global _epg_instance
    if _epg_instance is None:
        cat = _catalog()                      # avant le verrou : _catalog() prend son propre verrou
        with _epg_lock:
            if _epg_instance is None:
                from app.core.live_epg import LiveEpg
                base = Path(__file__).resolve().parent
                inst = LiveEpg(base / "cache/livetv/epg.json", cat.epg_rows)
                inst.set_alias_provider(cat.epg_aliases)
                _epg_instance = inst
    return _epg_instance


_dvr_instance = None
_dvr_lock = threading.Lock()


def _dvr_channel(cid):
    row = _catalog().lookup(cid)
    if not row:
        return None
    logo = row.get("logo") or ""
    if not logo:
        try:
            logo = _epg().logo_for(cid)
        except Exception:
            logo = ""
    return {"name": row.get("name") or cid, "logo": logo}


def _dvr_resolve(cid):
    text, base, _row = _catalog().playback_manifest(cid)
    return text, base


def _dvr_programs(cid, start, end):
    return _epg().programs_for(cid, start, end, limit=400)


def get_dvr():
    """Enregistreur + retour en arrière (app/core/live_dvr.py), créé une seule fois."""
    global _dvr_instance
    if _dvr_instance is None:
        with _dvr_lock:
            if _dvr_instance is None:
                from app.core.live_dvr import Dvr
                base = Path(__file__).resolve().parent
                inst = Dvr(base / "cache/livetv", _dvr_resolve, _dvr_programs, _dvr_channel)
                inst.start()
                _dvr_instance = inst
    return _dvr_instance


def _with_programs(channels):
    try:
        return _epg().annotate(channels)
    except Exception:
        return channels


def _refresh(force: bool = False):
    """Schedule maintenance; a page request never waits for a playlist download."""
    _catalog().schedule(force_sources=force)


# ── Relais NAVIGATEUR (CORS / contenu mixte) et sous-titres des chaînes ──────────
# Le web lit les chaînes avec hls.js, qui charge variantes et segments en XHR : un CDN
# sans en-têtes CORS (ou servi en http:// sous une page https://) bloque la lecture
# dans le navigateur, alors que l'APK (ExoPlayer, pas de CORS) lit la même chaîne.
# En mode ?proxy=1, la playlist renvoyée fait passer variantes, segments, clés et
# sous-titres par /api/livetv/p/<cid>, qui ne relaie QUE des hôtes déjà vus dans les
# playlists de CETTE chaîne, et jamais une adresse privée (pas de rebond vers le LAN).
_allowed_hosts: dict[str, set] = {}     # cid → hôtes vus dans ses playlists
_pub_cache: dict[str, tuple] = {}        # hôte → (public ?, horodatage)
_subs_cache: dict[str, tuple] = {}       # cid → (pistes sans jeton, horodatage)
_HLS_ATTR = re.compile(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)')


def _host_is_public(host: str) -> bool:
    host = (host or "").lower()
    if not host:
        return False
    now = time.time()
    hit = _pub_cache.get(host)
    if hit and now - hit[1] < 600:
        return hit[0]
    try:
        ips = {i[4][0] for i in socket.getaddrinfo(host, None)}
        ok = bool(ips) and all(ipaddress.ip_address(ip.split("%")[0]).is_global for ip in ips)
    except Exception:
        ok = False
    if len(_pub_cache) > 2000:
        _pub_cache.clear()
    _pub_cache[host] = (ok, now)
    return ok


def _b64(s: str) -> str:
    return base64.urlsafe_b64encode(s.encode("utf-8")).decode("ascii").rstrip("=")


def _unb64(s: str) -> str:
    return base64.urlsafe_b64decode((s + "=" * (-len(s) % 4)).encode("ascii")).decode("utf-8")


def _allow(cid: str, url: str) -> None:
    h = (urlsplit(url).hostname or "").lower()
    if h:
        hs = _allowed_hosts.setdefault(cid, set())
        if len(hs) < 64:
            hs.add(h)


def _proxy_url(cid: str, absolute: str, tk: str = "") -> str:
    _allow(cid, absolute)
    return f"/api/livetv/p/{cid}?u={_b64(absolute)}" + (f"&tk={quote(tk)}" if tk else "")


_seeded: dict[str, float] = {}           # cid → dernier ré-apprentissage des hôtes


def _seed_hosts(cid: str, url: str) -> None:
    """Hôtes de la chaîne perdus (serveur redémarré pendant qu'un navigateur lit) : on
    relit sa playlist principale pour les réapprendre — au plus une fois par 30 s."""
    now = time.time()
    if now - _seeded.get(cid, 0) < 30:
        return
    _seeded[cid] = now
    try:
        text, base = _catalog().manifest(url)
        _rewrite(text, base, cid, True)      # _proxy_url → _allow de chaque URI
        _allow(cid, base)
    except Exception:
        pass


def _rewrite(text: str, base: str, cid: str, proxy: bool, tk: str = "", dvr: bool = False) -> str:
    """URLs relatives → absolues (ExoPlayer ne suit pas les redirections http→https) ;
    en mode relais, chaque URL passe par /api/livetv/p/<cid>."""
    if dvr:
        text = _live_window.extend(cid, base, text)

    def conv(u: str) -> str:
        a = urljoin(base, u)
        return _proxy_url(cid, a, tk) + ('&dvr=1' if dvr else '') if proxy else a
    out = []
    for line in text.splitlines():
        s = line.strip()
        if s and not s.startswith("#"):
            out.append(conv(s))                                        # segment / variante
        elif 'URI="' in s:
            out.append(re.sub(r'URI="([^"]+)"', lambda m: 'URI="' + conv(m.group(1)) + '"', s))
        else:
            out.append(line)
    return "\n".join(out)


def _cc_available() -> bool:
    """Sous-titres EN DIRECT par IA possibles (modèle Whisper présent) — contrat L2."""
    try:
        import livecc
        return livecc.available()
    except Exception:
        return False


def register_livetv_routes(app, admin_check=None, current_user=None):
    """admin_check : callable () -> bool (admin courant), fourni par server.py.
    Sans lui, les routes d'administration sont refusées (jamais ouvertes par défaut).
    current_user : callable () -> dict|None (compte connecté) — enregistrements par compte."""
    _is_admin = admin_check or (lambda: False)
    _user = current_user or (lambda: None)

    @app.route("/api/livetv/channels")
    def _lt_channels():
        _refresh()
        # Legacy array kept for installed Android / Android TV clients.
        response = jsonify(_with_programs(_catalog().directory()["channels"]))
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.route("/api/livetv/directory")
    def _lt_directory():
        _refresh()
        directory = _catalog().directory()
        _with_programs(directory["channels"])
        response = jsonify(directory)
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.route("/api/livetv/guide")
    def _lt_guide():
        """Grille des émissions : ?ids=a,b,c (300 max ; absent = toutes les chaînes visibles),
        ?start=<epoch> (défaut : maintenant - 30 min), ?hours=1..24 (défaut 4) ; jusqu'à 3 jours à l'avance."""
        _refresh()
        now = int(time.time())
        try:
            start = int(float(request.args.get("start") or (now - 1800)))
            hours = max(1, min(24, int(float(request.args.get("hours") or 4))))
        except (TypeError, ValueError):
            return jsonify({"error": "bad_window"}), 400
        start = max(now - 6 * 3600, min(now + 72 * 3600, start))
        end = start + hours * 3600
        visible = [c["id"] for c in _catalog().directory()["channels"]]
        raw = request.args.get("ids")
        if raw:
            wanted = [i for i in dict.fromkeys(s.strip() for s in raw.split(",")) if i][:300]
            allowed = set(visible)
            ids = [i for i in wanted if i in allowed]
        else:
            ids = visible
        try:
            programs = _epg().guide(ids, start, end)
        except Exception:
            programs = {}
        response = jsonify({"start": start, "end": end, "now": now, "programs": programs})
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.route("/api/livetv/epg/status")
    def _lt_epg_status():
        if not _is_admin():
            return abort(403)
        return jsonify(_epg().status())

    @app.route("/api/livetv/report/<cid>", methods=["POST"])
    def _lt_report(cid):
        # Reports only request an independent server check. A bad connection on one
        # device must never remove a channel for every other viewer.
        if request.content_length is not None and request.content_length > 512:
            return jsonify({"ok": False, "error": "too_large"}), 413
        body = request.stream.read(513)
        if len(body) > 512:
            return jsonify({"ok": False, "error": "too_large"}), 413
        if body:
            try:
                if not isinstance(json.loads(body), dict):
                    raise ValueError()
            except (ValueError, UnicodeDecodeError):
                return jsonify({"ok": False, "error": "invalid_report"}), 400
        if not _catalog().lookup(cid):
            return abort(404)
        now, key = time.time(), request.remote_addr or "local"
        with _report_limit_lock:
            if len(_report_limit) > 512:
                for old in list(_report_limit):
                    if now - _report_limit[old][0] > 60:
                        _report_limit.pop(old, None)
                if len(_report_limit) > 512:
                    _report_limit.pop(min(_report_limit, key=lambda k: _report_limit[k][0]), None)
            stamp, count = _report_limit.get(key, (now, 0))
            if now - stamp >= 60:
                stamp, count = now, 0
            if count >= 12:
                return jsonify({"ok": True, "checking": True}), 202, {"Retry-After": "60"}
            _report_limit[key] = (stamp, count + 1)
        _catalog().report(cid)
        return jsonify({"ok": True, "checking": True}), 202

    @app.route("/api/livetv/stream/<cid>")
    def _lt_stream(cid):
        _refresh()
        if not _catalog().lookup(cid):
            return abort(404)
        # On PROXIFIE le m3u8 (au lieu de rediriger) : ExoPlayer (app mobile) NE SUIT PAS
        # les redirections http→https → la chaîne ne se lisait pas. On récupère la playlist
        # et on réécrit les URLs relatives en ABSOLUES (segments/variantes sur le CDN).
        # ?proxy=1 (web, après un échec CORS / contenu mixte) : tout passe par le relais.
        dvr = request.args.get('dvr') == '1'
        proxy = request.args.get("proxy") == "1" or dvr
        tk = request.args.get("tk", "")
        # ?cc=1 (site) : la playlist déclare aussi la piste « En direct (IA) » (contrat L2)
        cc = request.args.get("cc") == "1" and request.args.get("media") != "1" and _cc_available()
        if dvr and request.args.get("media") != "1" and request.args.get("ram") != "1":
            # Retour en arrière « décodeur » : le serveur capte la chaîne sur disque ; le
            # lecteur reçoit une playlist principale FIXE vers cette capture (jamais de
            # bascule en cours de lecture). Capture impossible → mémoire courte habituelle.
            try:
                cap = get_dvr().timeshift(cid)
            except Exception as exc:
                print(f"[dvr] retour en arrière {cid} : {exc}", flush=True)
                cap = None
            if cap is not None:
                q = f"?tk={quote(tk)}" if tk else ""
                text = ("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-STREAM-INF:BANDWIDTH=4000000\n"
                        f"/api/livetv/ts/{quote(cid)}/index.m3u8{q}\n")
                if cc:
                    text = _with_cc(text, cid, _catalog().lookup(cid) or {}, True, tk, True)
                return Response(text, content_type="application/vnd.apple.mpegurl",
                                headers={"Cache-Control": "no-store", "X-CV-Timeshift": "1"})
        try:
            raw, base, c = _catalog().playback_manifest(cid)
            if proxy:
                _allow(cid, base)
            text = _rewrite(raw, base, cid, proxy, tk, dvr)
            if cc:
                text = _with_cc(text, cid, c, proxy, tk, dvr)
            return Response(text, content_type="application/vnd.apple.mpegurl",
                            headers={"Cache-Control": "no-store"})
        except (ProbeError, KeyError):
            return Response("Cette chaîne est momentanément indisponible.", status=503,
                            mimetype="text/plain; charset=utf-8",
                            headers={"Cache-Control": "no-store", "Retry-After": "60"})

    def _cc_lang(c: dict, cid: str) -> str:
        try:
            import livecc
            lang = livecc.language(cid)
        except Exception:
            lang = ""
        if lang:
            return lang
        return "fr" if (c.get("country") or "").upper() in ("FR", "CA", "BE", "CH", "LU", "MC") else ""

    def _with_cc(text: str, cid: str, c: dict, proxy: bool, tk: str, dvr: bool) -> str:
        """Ajoute la piste de sous-titres IA à la playlist principale ; une playlist
        « média » (sans variantes) est emballée dans une playlist principale."""
        q = f"?tk={quote(tk)}" if tk else ""
        uri = f"/api/livetv/cc/{quote(cid)}/subs.m3u8{q}"
        lang = _cc_lang(c, cid)
        lang_attr = f',LANGUAGE="{lang}"' if lang else ""
        if "#EXT-X-STREAM-INF" not in text:
            params = ["media=1"] + (["proxy=1"] if proxy else []) + (['dvr=1'] if dvr else []) + ([f"tk={quote(tk)}"] if tk else [])
            media_uri = f"/api/livetv/stream/{quote(cid)}?" + "&".join(params)
            return ("#EXTM3U\n#EXT-X-VERSION:3\n"
                    f'#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="cvcc",NAME="En direct (IA)"{lang_attr},'
                    f'DEFAULT=NO,AUTOSELECT=NO,URI="{uri}"\n'
                    '#EXT-X-STREAM-INF:BANDWIDTH=2500000,SUBTITLES="cvcc"\n'
                    f"{media_uri}\n")
        groups = set(re.findall(r'SUBTITLES="([^"]+)"', text))
        out, added = [], False
        for line in text.splitlines():
            if line.startswith("#EXT-X-STREAM-INF") and "SUBTITLES=" not in line:
                line += ',SUBTITLES="cvcc"'
                groups.add("cvcc")
            out.append(line)
            if not added and line.startswith("#EXTM3U"):
                added = True
                for g in sorted(groups or {"cvcc"}):
                    out.append(f'#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="{g}",NAME="En direct (IA)"'
                               f'{lang_attr},DEFAULT=NO,AUTOSELECT=NO,URI="{uri}"')
        text2 = "\n".join(out)
        # Groupe ajouté APRÈS l'en-tête (variantes sans SUBTITLES) : on déclare aussi « cvcc »
        if "cvcc" in groups and 'GROUP-ID="cvcc"' not in text2:
            text2 = text2.replace("#EXTM3U", "#EXTM3U\n"
                                  f'#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="cvcc",NAME="En direct (IA)"'
                                  f'{lang_attr},DEFAULT=NO,AUTOSELECT=NO,URI="{uri}"', 1)
        return text2

    @app.route("/api/livetv/cc/<cid>/subs.m3u8")
    def _lt_cc_playlist(cid):
        """Piste de sous-titres EN DIRECT générés par IA (contrat L2) : démarre la
        transcription de la chaîne si besoin, puis recopie la fenêtre de sa playlist."""
        if not _cc_available():
            return abort(404)
        _refresh()
        with _lock:
            c = _by_id.get(cid)
        if not c:
            return abort(404)
        try:
            import livecc
            cap = livecc.get(cid, c["url"], lang_hint=_cc_lang(c, cid))
        except Exception as exc:
            return Response(f"Sous-titres en direct indisponibles : {exc}", status=503,
                            mimetype="text/plain; charset=utf-8")
        return Response(cap.playlist(request.args.get("tk", "")),
                        content_type="application/vnd.apple.mpegurl",
                        headers={"Cache-Control": "no-store"})

    @app.route("/api/livetv/cc/<cid>/seg/<int:msn>.vtt")
    def _lt_cc_segment(cid, msn):
        """WebVTT d'un segment (calé sur l'image par X-TIMESTAMP-MAP) ; attend au plus 4 s
        qu'il soit transcrit, sinon un segment vide (le suivant sera prêt à temps)."""
        try:
            import livecc
            with _lock:
                c = _by_id.get(cid)
            cap = livecc.get(cid, c["url"], create=True) if c else None
        except Exception:
            cap = None
        body = cap.vtt(msn) if cap is not None else "WEBVTT\n"
        return Response(body, mimetype="text/vtt; charset=utf-8",
                        headers={"Cache-Control": "no-store", "Access-Control-Allow-Origin": "*"})

    @app.route("/api/livetv/p/<cid>")
    def _lt_relay(cid):
        """Relais d'une variante / d'un segment / d'une clé / de sous-titres d'une chaîne,
        pour le navigateur. Seuls les hôtes publics déjà vus dans les playlists de CETTE
        chaîne sont relayés ; redirections suivies à la main (hôte revérifié)."""
        try:
            url = _unb64(request.args.get("u", ""))
        except Exception:
            return abort(400)
        tk = request.args.get("tk", "")
        dvr = request.args.get('dvr') == '1'
        original_url = url
        sp = urlsplit(url)
        host = (sp.hostname or "").lower()
        if sp.scheme not in ("http", "https") or not host:
            return abort(403)
        if host not in _allowed_hosts.get(cid, ()):
            with _lock:
                c = _by_id.get(cid)
            if c:
                _seed_hosts(cid, c["url"])
        if host not in _allowed_hosts.get(cid, ()) or not _host_is_public(host):
            return abort(403)
        cached = _live_window.get(cid, url) if dvr else None
        if cached:
            mime, data = cached
            return Response(data, content_type=mime, headers={'Cache-Control': 'no-store'})
        try:
            r = requests.get(url, timeout=(6, 25), stream=True, headers={"User-Agent": _UA},
                             allow_redirects=False)
            hops = 0
            while r.is_redirect and hops < 3:
                nxt = urljoin(url, r.headers.get("Location", ""))
                r.close()
                if not _host_is_public(urlsplit(nxt).hostname or ""):
                    return abort(403)
                _allow(cid, nxt)
                url, hops = nxt, hops + 1
                r = requests.get(url, timeout=(6, 25), stream=True, headers={"User-Agent": _UA},
                                 allow_redirects=False)
        except Exception:
            return abort(502)
        if r.status_code != 200:
            code = r.status_code
            r.close()
            return Response(status=502 if code >= 500 or code < 400 else code)
        ct = (r.headers.get("Content-Type") or "").lower()
        path = urlsplit(url).path.lower()
        if "mpegurl" in ct or path.endswith((".m3u8", ".m3u")):
            buf = bytearray()
            try:
                for chunk in r.iter_content(64 * 1024):
                    buf += chunk
                    if len(buf) > 4 * 1024 * 1024:         # une playlist ne pèse pas 4 Mo
                        return abort(502)
            finally:
                r.close()
            text = buf.decode("utf-8", "replace")
            return Response(_rewrite(text, url, cid, True, tk, dvr),
                            content_type="application/vnd.apple.mpegurl",
                            headers={"Cache-Control": "no-store"})

        mime = ct or 'application/octet-stream'
        record = dvr and _live_window.can_record(cid, original_url)
        def _gen():
            capture = record and _live_captures.acquire(blocking=False)
            saved = bytearray() if capture else None
            try:
                for chunk in r.iter_content(64 * 1024):
                    if chunk:
                        if saved is not None:
                            if len(saved) + len(chunk) <= _live_window.max_segment:
                                saved.extend(chunk)
                            else:
                                saved = None
                        yield chunk
                if saved is not None:
                    _live_window.put(cid, original_url, mime, saved)
            finally:
                r.close()
                if capture:
                    _live_captures.release()
        return Response(_gen(), content_type=mime,
                        headers={"Cache-Control": "no-store"})

    @app.route("/api/livetv/subs/<cid>")
    def _lt_subs(cid):
        """Sous-titres d'une chaîne (contrat L1) : pistes WebVTT déclarées par sa playlist
        HLS (#EXT-X-MEDIA TYPE=SUBTITLES), servies par le relais, et `cc` = sous-titres
        codés dans l'image (CEA-608/708) annoncés par la chaîne."""
        _refresh()
        with _lock:
            c = _by_id.get(cid)
        if not c:
            return abort(404)
        tk = request.args.get("tk", "")
        hit = _subs_cache.get(cid)
        if not hit or time.time() - hit[1] > 300:
            tracks, cc = [], False
            try:
                raw, base = _catalog().manifest(c["url"])
                if raw:
                    _allow(cid, base)
                    for line in raw.splitlines():
                        s = line.strip()
                        if s.startswith("#EXT-X-MEDIA:"):
                            a = {k: v.strip('"') for k, v in _HLS_ATTR.findall(s[13:])}
                            kind = a.get("TYPE", "").upper()
                            if kind == "SUBTITLES" and a.get("URI"):
                                tracks.append({
                                    "id": f"{a.get('GROUP-ID', 'subs')}:{len(tracks)}",
                                    "lang": a.get("LANGUAGE", ""),
                                    "name": a.get("NAME") or a.get("LANGUAGE") or "Sous-titres",
                                    "default": a.get("DEFAULT") == "YES",
                                    "forced": a.get("FORCED") == "YES",
                                    "abs": urljoin(base, a["URI"]),
                                })
                            elif kind == "CLOSED-CAPTIONS":
                                cc = True
                        elif s.startswith("#EXT-X-STREAM-INF") and "CLOSED-CAPTIONS=" in s \
                                and "CLOSED-CAPTIONS=NONE" not in s:
                            cc = True
            except Exception:
                pass
            hit = ({"tracks": tracks, "cc": cc}, time.time())
            _subs_cache[cid] = hit
        data = hit[0]
        # Jeton ajouté à la volée (jamais celui d'un autre compte gardé en cache)
        out = [{k: v for k, v in t.items() if k != "abs"} | {"url": _proxy_url(cid, t["abs"], tk)}
               for t in data["tracks"]]
        # Sous-titres EN DIRECT générés par IA (contrat L2), pour TOUTES les chaînes
        if _cc_available():
            q = f"?tk={quote(tk)}" if tk else ""
            out.append({"id": "ai", "name": "En direct (IA)", "lang": _cc_lang(c, cid), "ai": True,
                        "default": False, "forced": False,
                        "url": f"/api/livetv/cc/{quote(cid)}/subs.m3u8{q}"})
        return jsonify({"tracks": out, "cc": data["cc"]})

    # (Ancien /api/livetv/proxy SUPPRIMÉ : proxy HTTP générique qu'aucun client — web
    #  static/, static_next/, APK — n'appelait, et qui suivait les redirections : un 302
    #  public → 192.168.x contournait le contrôle anti-SSRF. /api/livetv/stream/<id> ne
    #  va que vers les URL des playlists, pas vers une URL fournie par le client.)

    @app.route("/api/livetv/refresh", methods=["POST"])
    @app.route("/api/livetv/refresh/<cid>", methods=["POST"])
    def _lt_refresh(cid=None):
        # Re-télécharge les 3 playlists et re-sonde ~1 000 flux : réservé à l'admin.
        try:
            ok = bool(_is_admin())
        except Exception:
            ok = False
        if not ok:
            return jsonify({"ok": False, "error": "forbidden",
                            "reason": "Réservé à l'administrateur."}), 403
        if cid:
            if not _catalog().report(cid):
                return abort(404)
        else:
            _refresh(force=True)
        return jsonify({"ok": True, "summary": _catalog().directory()["summary"]}), 202

    # ── Retour en arrière (capture du direct sur disque) ────────────────────────────
    _TS_HEADERS = {"Cache-Control": "no-store"}

    def _hls_from(folder_text, prefix, tk):
        q = f"?tk={quote(tk)}" if tk else ""
        out = []
        for line in folder_text.splitlines():
            s = line.strip()
            out.append(f"{prefix}{s}{q}" if s and not s.startswith("#") else line)
        return "\n".join(out) + "\n"

    @app.route("/api/livetv/ts/<cid>/index.m3u8")
    def _lt_ts_playlist(cid):
        text = get_dvr().shift_playlist(cid)
        if not text:
            return Response("Retour en arrière indisponible", status=404, mimetype="text/plain",
                            headers=_TS_HEADERS)
        return Response(_hls_from(text, f"/api/livetv/ts/{quote(cid)}/", request.args.get("tk", "")),
                        content_type="application/vnd.apple.mpegurl", headers=_TS_HEADERS)

    @app.route("/api/livetv/ts/<cid>/<name>")
    def _lt_ts_segment(cid, name):
        d = get_dvr()
        d.touch(cid)
        data = d.segment(d.shift_folder(cid), name)
        if data is None:
            return abort(404)
        return Response(data, content_type="video/mp2t", headers={"Cache-Control": "private, max-age=3600"})

    @app.route("/api/livetv/ts/<cid>/hold", methods=["GET", "POST"])
    def _lt_ts_hold(cid):
        """Le lecteur est encore ouvert (même en pause) : on garde la capture."""
        return jsonify({"ok": get_dvr().touch(cid)})

    # ── Enregistrements ─────────────────────────────────────────────────────────────
    from app.core.live_dvr import DvrError

    def _me():
        u = _user()
        return (u or {}).get("id")

    def _dvr_error(exc):
        return jsonify({"ok": False, "error": str(exc)}), getattr(exc, "status", 400)

    @app.route("/api/livetv/recordings", methods=["GET", "POST"])
    def _lt_recordings():
        uid = _me()
        if uid is None:
            return jsonify({"error": "Connexion requise"}), 401
        d = get_dvr()
        if request.method == "GET":
            r = jsonify(d.listing(uid))
            r.headers["Cache-Control"] = "private, no-store"
            return r
        data = request.get_json(silent=True)
        if not isinstance(data, dict) or not isinstance(data.get("channel"), str):
            return jsonify({"ok": False, "error": "Demande invalide"}), 400
        try:
            if data.get("series"):
                rule = d.add_rule(uid, data["channel"], str(data.get("title") or ""))
                return jsonify({"ok": True, "rule": {k: v for k, v in rule.items() if k != "user"},
                                **d.listing(uid)})
            rec = d.schedule(uid, data["channel"], data)
            return jsonify({"ok": True, "recording": rec, **d.listing(uid)})
        except DvrError as exc:
            return _dvr_error(exc)

    @app.route("/api/livetv/recordings/<rid>", methods=["DELETE"])
    def _lt_recording_delete(rid):
        uid = _me()
        if uid is None:
            return jsonify({"error": "Connexion requise"}), 401
        d = get_dvr()
        try:
            result = d.remove(uid, rid, admin=False)
        except DvrError as exc:
            return _dvr_error(exc)
        return jsonify({"ok": True, "result": result, **d.listing(uid)})

    @app.route("/api/livetv/recordings/rules/<rule_id>", methods=["DELETE"])
    def _lt_rule_delete(rule_id):
        uid = _me()
        if uid is None:
            return jsonify({"error": "Connexion requise"}), 401
        d = get_dvr()
        try:
            d.remove_rule(uid, rule_id)
        except DvrError as exc:
            return _dvr_error(exc)
        return jsonify({"ok": True, **d.listing(uid)})

    @app.route("/api/livetv/recordings/<rid>/progress", methods=["POST"])
    def _lt_recording_progress(rid):
        uid = _me()
        if uid is None:
            return jsonify({"error": "Connexion requise"}), 401
        data = request.get_json(silent=True) or {}
        try:
            get_dvr().set_position(uid, rid, data.get("position"))
        except DvrError as exc:
            return _dvr_error(exc)
        return jsonify({"ok": True})

    def _own_rec(rid):
        uid = _me()
        if uid is None:
            return None
        return get_dvr().item(rid, uid)

    @app.route("/api/livetv/rec/<rid>/index.m3u8")
    def _lt_rec_playlist(rid):
        r = _own_rec(rid)
        folder = get_dvr().rec_folder(r) if r else None
        if folder is None:
            return abort(404)
        from app.core.live_dvr import read_shared
        data = read_shared(folder / "index.m3u8")
        if not data:
            return Response("Enregistrement en préparation", status=404, mimetype="text/plain")
        return Response(_hls_from(data.decode("utf-8", "replace"), f"/api/livetv/rec/{rid}/",
                                  request.args.get("tk", "")),
                        content_type="application/vnd.apple.mpegurl", headers=_TS_HEADERS)

    @app.route("/api/livetv/rec/<rid>/video.mp4")
    def _lt_rec_file(rid):
        r = _own_rec(rid)
        if not r or r.get("status") != "done" or r.get("kind") != "mp4":
            return abort(404)
        p = Path(r["file"])
        if not p.is_file():
            return abort(404)
        from flask import send_file
        resp = send_file(str(p), mimetype="video/mp4", conditional=True, max_age=0)
        resp.headers["Cache-Control"] = "private, no-store"
        return resp

    @app.route("/api/livetv/rec/<rid>/<name>")
    def _lt_rec_segment(rid, name):
        r = _own_rec(rid)
        d = get_dvr()
        folder = d.rec_folder(r) if r else None
        data = d.segment(folder, name) if folder else None
        if data is None:
            return abort(404)
        return Response(data, content_type="video/mp2t", headers={"Cache-Control": "private, max-age=3600"})

    @app.route("/api/livetv/status")
    def _lt_status():
        directory = _catalog().directory()
        return jsonify({"channels": len(directory["channels"]),
                        "age_s": max(0, int(time.time() - _ts)) if _ts else 0,
                        **directory["summary"]})


def prefetch_channels():
    """Charge les playlists en arrière-plan au démarrage (non bloquant)."""
    _refresh()
    try:
        _epg().ensure()        # guide des programmes : en arrière-plan aussi
    except Exception:
        pass
    # Enregistreur : les émissions programmées s'enregistrent même si personne n'ouvre la TV.
    threading.Thread(target=lambda: _safe(get_dvr), name="cv-dvr-start", daemon=True).start()


def _safe(fn):
    try:
        fn()
    except Exception as exc:
        print(f"[dvr] non démarré : {exc}", flush=True)
