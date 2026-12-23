"""live_epg.py — guide des programmes (EPG) de la TV en direct.

Les playlists IPTV ne disent que le NOM d'une chaîne. Ici on télécharge quelques guides
XMLTV gratuits (fichiers .xml.gz publics, adresses FIXES — jamais une adresse venue d'un
client), on garde seulement la fenêtre utile (de maintenant - 2 h à + 36 h) et on rattache
chaque chaîne du catalogue à sa chaîne du guide :

  1. même identifiant tvg-id (« CBFT.ca@SD » = « CBFT.ca »), sinon
  2. même NOM normalisé (sans accents, sans HD/SD/4K, sans parenthèses), alias compris.

Jamais d'approximation floue : une chaîne sans correspondance sûre n'affiche rien plutôt
qu'un mauvais programme. Les guides sont tiers et peuvent disparaître : toute erreur reste
silencieuse (la TV continue de marcher sans la ligne « En cours »).
"""
from __future__ import annotations

import gzip
import json
import re
import tempfile
import threading
import time
import unicodedata
import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone
from pathlib import Path

import requests

# (nom, adresse, pays pour lesquels il sert). Ordre = priorité en cas d'égalité.
# Un guide ne sert QUE pour les chaînes de ses pays : « Pluto TV Comédie » Canada et France
# portent le même nom mais pas le même horaire.
_FRANCO = ("France", "Canada", "Suisse", "Belgique", "Luxembourg")
SOURCES = (
    ("xmltvfr", "https://xmltvfr.fr/xmltv/xmltv.xml.gz", _FRANCO),
    ("pw_ca", "https://epg.pw/xmltv/epg_CA.xml.gz", ("Canada",)),
    ("pw_fr", "https://epg.pw/xmltv/epg_FR.xml.gz", _FRANCO + ("Japon",)),
    ("kanya_us", "https://epg.kanya.io/us/guide.xml.gz", ("USA", "Canada")),
    # Chaînes gratuites financées par la pub (Pluto TV, Samsung TV Plus, Plex) : guide par pays.
    ("pluto_ca", "https://i.mjh.nz/PlutoTV/ca.xml.gz", ("Canada",)),
    ("pluto_fr", "https://i.mjh.nz/PlutoTV/fr.xml.gz", ("France", "Suisse", "Belgique", "Luxembourg")),
    ("pluto_us", "https://i.mjh.nz/PlutoTV/us.xml.gz", ("USA",)),
    ("samsung_ca", "https://i.mjh.nz/SamsungTVPlus/ca.xml.gz", ("Canada",)),
    ("samsung_fr", "https://i.mjh.nz/SamsungTVPlus/fr.xml.gz", ("France", "Suisse", "Belgique", "Luxembourg")),
    ("samsung_us", "https://i.mjh.nz/SamsungTVPlus/us.xml.gz", ("USA",)),
    ("plex_ca", "https://i.mjh.nz/Plex/ca.xml.gz", ("Canada",)),
    ("plex_us", "https://i.mjh.nz/Plex/us.xml.gz", ("USA",)),
    # Guides par pays d'epgshare01 (complètent les régions et les petites chaînes).
    ("es_ca", "https://epgshare01.online/epgshare01/epg_ripper_CA2.xml.gz", ("Canada",)),
    ("es_us", "https://epgshare01.online/epgshare01/epg_ripper_US2.xml.gz", ("USA", "Canada")),
    ("es_fr", "https://epgshare01.online/epgshare01/epg_ripper_FR1.xml.gz", _FRANCO),
    ("es_be", "https://epgshare01.online/epgshare01/epg_ripper_BE2.xml.gz", ("Belgique", "Luxembourg")),
    ("es_ch", "https://epgshare01.online/epgshare01/epg_ripper_CH1.xml.gz", ("Suisse",)),
    ("es_uk", "https://epgshare01.online/epgshare01/epg_ripper_UK1.xml.gz", ("Royaume-Uni",)),
    ("pw_gb", "https://epg.pw/xmltv/epg_GB.xml.gz", ("Royaume-Uni",)),
)

MAX_DOWNLOAD = 60 * 1024 * 1024        # octets compressés par guide
MAX_XML = 900 * 1024 * 1024            # octets décompressés par guide (garde-fou)
WINDOW_BACK, WINDOW_FWD = 2 * 3600, 76 * 3600  # guide sur ~3 jours
MAX_PER_CHANNEL = 170
CACHE_VERSION = 3  # 2 : images + logos ; 3 : 3 jours
REFRESH_EVERY = 6 * 3600
RETRY_AFTER = 20 * 60
UA = "Mozilla/5.0 (compatible; CineVault-EPG)"

# Suffixe tvg-id d'une déclinaison par pays / langue (« Frasier.us@CA », « Polar.de@FR »).
_REGION_FEED = re.compile(r"(?i)ca|canada|fr|france|uk|gb|us|usa|de|es|it|be|ch|mx|"
                          r"french|english|spanish|latino|international")
_QUALITY = re.compile(r"\b(?:uhd|fhd|hd|sd|4k|\d{3,4}p(?:\d{2})?)\b", re.I)

# Noms que les guides écrivent autrement que les playlists (clé et valeurs normalisées).
EXTRA_ALIASES = {
    "iciradiocanadatele": ["icitele", "cbftmontreal", "cbftdt", "iciradiocanadatelegrandmontreal"],
    "icirdi": ["icirdi"],
    "icitele": ["iciradiocanadatele"],
    "tva": ["tvahd", "cftmdt"],
    "noovo": ["noovomontreal"],
    "cbcnewsnetwork": ["cbcnews"],
    "cbcnewsexplore": [],
}


def norm(value) -> str:
    s = unicodedata.normalize("NFD", str(value or "").lower())
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    s = re.sub(r"\(.*?\)|\[.*?\]", " ", s)
    s = _QUALITY.sub(" ", s)
    return re.sub(r"[^a-z0-9]", "", s)


def base_id(value) -> str:
    """« CBFT.ca@SD » -> « cbft.ca » : le suffixe @feed ne fait pas partie de l'identité."""
    return str(value or "").split("@")[0].strip().lower()


def parse_time(value: str) -> int | None:
    """XMLTV : « 20261211143000 +0000 » (le décalage manque parfois : on suppose UTC)."""
    m = re.match(r"\s*(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?\s*([+-]\d{4})?", value or "")
    if not m:
        return None
    y, mo, d, h, mi, s, off = m.groups()
    try:
        dt = datetime(int(y), int(mo), int(d), int(h), int(mi), int(s or 0), tzinfo=timezone.utc)
        if off:
            sign = 1 if off[0] == "+" else -1
            dt -= sign * timedelta(hours=int(off[1:3]), minutes=int(off[3:5]))
        return int(dt.timestamp())
    except ValueError:
        return None


class _Capped:
    """Fichier décompressé lu avec un plafond (un guide piégé ne doit pas saturer la RAM)."""

    def __init__(self, fh, limit):
        self.fh, self.left = fh, limit

    def read(self, n=-1):
        data = self.fh.read(n if n and n > 0 else 1 << 20)
        self.left -= len(data)
        if self.left < 0:
            raise ValueError("guide trop volumineux")
        return data


def _thumb(src: str) -> str:
    """Vignette raisonnable : https quand l'hôte le permet, taille réduite quand l'URL le dit."""
    if src.startswith("http://") and re.match(r"http://(?:[\w-]+\.)*(?:tmsimg\.com|tv\.sfr\.net)/", src):
        src = "https://" + src[7:]
    if "tmsimg.com/" in src:  # Gracenote : 960×540 ≈ 450 ko -> 480×270 ≈ 150 ko
        src = re.sub(r"\?.*$", "", src) + "?w=480&h=270"
    elif "images.pluto.tv/" in src:
        src = re.sub(r"([?&])w=\d+", r"\g<1>w=480", re.sub(r"([?&])h=\d+", r"\g<1>h=480", src))
    return src


def _img(el) -> str:
    """Adresse http(s) de la 1re <icon src> d'un élément ("" sinon)."""
    for ic in el.findall("icon"):
        src = (ic.get("src") or "").strip()
        if src.startswith(("http://", "https://")) and len(src) <= 600 and " " not in src:
            return _thumb(src)
    return ""


def parse_xmltv(fileobj, now: int, icons: dict | None = None):
    """-> (noms {id guide: [noms]}, programmes {id guide: [[début, fin, titre, description, image]]}).
    `icons` (facultatif) reçoit {id guide: logo de la chaîne}."""
    names: dict[str, list[str]] = {}
    progs: dict[str, list] = {}
    lo, hi = now - WINDOW_BACK, now + WINDOW_FWD
    for _event, el in ET.iterparse(fileobj, events=("end",)):
        if el.tag == "channel":
            cid = el.get("id") or ""
            if cid:
                names[cid] = [d.text.strip() for d in el.findall("display-name") if d.text and d.text.strip()][:6]
                if icons is not None:
                    logo = _img(el)
                    if logo:
                        icons[cid] = logo
            el.clear()
        elif el.tag == "programme":
            cid = el.get("channel") or ""
            start, stop = parse_time(el.get("start")), parse_time(el.get("stop"))
            if cid and start is not None and stop is not None and stop > lo and start < hi and stop > start:
                title = ""
                for t in el.findall("title"):
                    if t.text and t.text.strip():
                        title = t.text.strip()
                        break
                if title:
                    desc = ""
                    d = el.find("desc")
                    if d is not None and d.text:
                        desc = re.sub(r"\s+", " ", d.text).strip()[:280]
                    lst = progs.setdefault(cid, [])
                    if len(lst) < MAX_PER_CHANNEL:
                        lst.append([start, stop, title[:160], desc, _img(el)])
            el.clear()
    for lst in progs.values():
        lst.sort(key=lambda p: p[0])
    return names, progs


class LiveEpg:
    def __init__(self, cache_path, catalog_rows, *, sources=SOURCES, get=None, clock=None):
        """catalog_rows : callable () -> liste de lignes du catalogue (id, name, country, tvg_id,
        curated_id) ; aliases_for : voir set_alias_provider."""
        self.cache_path = Path(cache_path)
        self.catalog_rows = catalog_rows
        self.sources = tuple(sources)
        self.get = get or requests.get
        self.clock = clock or time.time
        self.lock = threading.RLock()
        self.refreshing = False
        self.fetched_at = 0.0
        self.last_attempt = 0.0
        # source -> {"names": {gid: [noms]}, "progs": {gid: [[...]]}}
        self.data: dict[str, dict] = {}
        self._alias_provider = lambda cid: []
        self._map_sig = None
        self._map: dict[str, list] = {}
        self._load_cache()

    def set_alias_provider(self, fn):
        self._alias_provider = fn

    # ── persistance ──────────────────────────────────────────────────────────
    def _load_cache(self):
        try:
            raw = json.loads(self.cache_path.read_text(encoding="utf-8"))
            if isinstance(raw, dict) and isinstance(raw.get("data"), dict):
                self.data = raw["data"]
                # ancien format (sans images) : on le garde mais on retélécharge tout de suite
                self.fetched_at = float(raw.get("fetched_at") or 0) if raw.get("v") == CACHE_VERSION else 0.0
        except (OSError, ValueError):
            pass

    def _save(self):
        try:
            self.cache_path.parent.mkdir(parents=True, exist_ok=True)
            tmp = self.cache_path.with_suffix(".tmp")
            tmp.write_text(json.dumps({"v": CACHE_VERSION, "fetched_at": self.fetched_at, "data": self.data},
                                      ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
            tmp.replace(self.cache_path)
        except OSError:
            pass

    # ── téléchargement ───────────────────────────────────────────────────────
    def ensure(self):
        """Lance (en arrière-plan) un rafraîchissement si les données sont vieilles."""
        now = self.clock()
        with self.lock:
            if self.refreshing:
                return
            stale = now - self.fetched_at > REFRESH_EVERY
            if not stale or now - self.last_attempt < RETRY_AFTER:
                return
            self.refreshing, self.last_attempt = True, now
        try:
            threading.Thread(target=self._refresh, daemon=True, name="cv-live-epg").start()
        except Exception:
            with self.lock:
                self.refreshing = False

    def _download(self, url, dest: Path):
        with self.get(url, stream=True, timeout=(10, 60), headers={"User-Agent": UA}) as r:
            r.raise_for_status()
            size = 0
            with dest.open("wb") as fh:
                for chunk in r.iter_content(1 << 16):
                    size += len(chunk)
                    if size > MAX_DOWNLOAD:
                        raise ValueError("guide trop gros")
                    fh.write(chunk)

    def _refresh(self):
        try:
            now = int(self.clock())
            fresh, ok = {}, 0
            with tempfile.TemporaryDirectory(prefix="cv-epg-") as tmp:
                for name, url, _countries in self.sources:
                    try:
                        dest = Path(tmp) / (name + ".xml.gz")
                        self._download(url, dest)
                        icons: dict = {}
                        with gzip.open(dest, "rb") as gz:
                            names, progs = parse_xmltv(_Capped(gz, MAX_XML), now, icons)
                        if progs:
                            fresh[name] = {"names": names, "progs": progs, "icons": icons}
                            ok += 1
                    except Exception:
                        # garde l'ancienne version de CE guide s'il y en avait une
                        if name in self.data:
                            fresh[name] = self.data[name]
            if ok:
                fresh = self._prune(fresh)
                with self.lock:
                    self.data, self.fetched_at, self._map_sig = fresh, self.clock(), None
                self._save()
        finally:
            with self.lock:
                self.refreshing = False

    def _prune(self, data):
        """Ne garde que les chaînes du guide rattachées à une chaîne du catalogue."""
        mapping = self._build_map(data)
        keep: dict[str, set] = {}
        for refs in mapping.values():
            for src, gid in refs:
                keep.setdefault(src, set()).add(gid)
        out = {}
        for src, blob in data.items():
            ids = keep.get(src, set())
            out[src] = {"names": {g: n for g, n in blob["names"].items() if g in ids},
                        "progs": {g: p for g, p in blob["progs"].items() if g in ids},
                        "icons": {g: u for g, u in (blob.get("icons") or {}).items() if g in ids}}
        return out

    # ── rattachement chaîne du catalogue -> chaîne du guide ───────────────────
    def _build_map(self, data):
        index_id: dict[str, list] = {}
        index_name: dict[str, list] = {}
        order = {name: i for i, (name, _u, _c) in enumerate(self.sources)}
        countries = {name: set(c or ()) for name, _u, c in self.sources}
        for src, blob in data.items():
            for gid, names in blob["names"].items():
                if gid not in blob["progs"]:
                    continue
                index_id.setdefault(base_id(gid), []).append((src, gid))
                for n in names:
                    index_name.setdefault(norm(n), []).append((src, gid))
                # « TF1.fr » -> « tf1 » ; les identifiants opaques (Pluto : 24 hex) ne sont pas des noms.
                head = gid.split(".")[0]
                if "." in gid and not re.fullmatch(r"[0-9a-f]{16,}", head):
                    index_name.setdefault(norm(head), []).append((src, gid))
        mapping = {}
        for row in self.catalog_rows():
            country = row.get("country") or ""

            def ok(ref):
                allowed = countries.get(ref[0])
                return not allowed or country in allowed

            refs = []
            tvg = str(row.get("tvg_id") or "")
            feed = tvg.split("@", 1)[1] if "@" in tvg else ""
            # Une déclinaison régionale « …us@CA » / « …de@FR » n'a pas l'horaire de l'original :
            # seul le guide du pays (par le nom) peut la décrire.
            if tvg and not _REGION_FEED.fullmatch(feed):
                refs += [r for r in index_id.get(base_id(tvg), []) if ok(r)]
            keys = {norm(row.get("name"))}
            # « Pluto TV Comedy CA » / « One Piece FR » = « Pluto TV Comedy » dans le guide du pays
            short = re.sub(r"\s+(?:CA|FR|UK|US|Canada|France)\s*$", "", str(row.get("name") or ""))
            if short != row.get("name"):
                keys.add(norm(short))
            for alias in self._alias_provider(row.get("curated_id")):
                keys.add(norm(alias))
            for k in list(keys):
                keys.update(EXTRA_ALIASES.get(k, []))
            if not refs:
                # Stations régionales « … CBAFT-DT » / tvg « …@CBAFTDT » / « CBFTDT.ca » :
                # l'indicatif donne l'id du guide.
                m = (re.search(r"\b([A-Z]{4})-DT\b", str(row.get("name") or ""))
                     or re.search(r"@([A-Z]{4})DT\b", tvg)
                     or re.fullmatch(r"([A-Z]{4})DT\.ca(?:@.*)?", tvg))
                if m:
                    refs += [r for r in index_id.get(m.group(1).lower() + ".ca", []) if ok(r)]
            if not refs:
                for k in keys:
                    if len(k) >= 3:
                        refs += [r for r in index_name.get(k, []) if ok(r)]
            if refs:
                refs = sorted(dict.fromkeys(refs), key=lambda r: order.get(r[0], 99))
                mapping[row["id"]] = refs[:6]
        return mapping

    def _mapping(self):
        with self.lock:
            sig = (self.fetched_at, id(self.data))
            if self._map_sig != sig:
                self._map = self._build_map(self.data)
                self._map_sig = sig
            return self._map

    # ── lecture ──────────────────────────────────────────────────────────────
    def program_for(self, cid, now=None):
        """-> (en cours | None, ensuite | None) pour une chaîne du catalogue."""
        now = int(now if now is not None else self.clock())
        refs = self._mapping().get(cid)
        if not refs:
            return None, None
        best = None
        for src, gid in refs:
            progs = self.data.get(src, {}).get("progs", {}).get(gid) or []
            cur = next((p for p in progs if p[0] <= now < p[1]), None)
            if cur:
                nxt = next((p for p in progs if p[0] >= cur[1]), None)
                return self._cur(cur), self._nxt(nxt)
            if best is None:
                best = progs
        nxt = next((p for p in (best or []) if p[0] > now), None)
        return None, self._nxt(nxt)

    def programs_for(self, cid, start, end, limit=90):
        """Émissions d'une chaîne qui touchent [start, end[ (grille du guide), du meilleur guide."""
        refs = self._mapping().get(cid)
        if not refs:
            return []
        best = []
        for src, gid in refs:
            progs = self.data.get(src, {}).get("progs", {}).get(gid) or []
            rows = [p for p in progs if p[1] > start and p[0] < end]
            # le guide qui couvre le plus de la fenêtre gagne (un guide tronqué perd)
            if sum(min(p[1], end) - max(p[0], start) for p in rows) > \
                    sum(min(p[1], end) - max(p[0], start) for p in best):
                best = rows
        return [self._cur(p) for p in best[:limit]]

    def logo_for(self, cid):
        """Logo de la chaîne d'après le guide (secours quand la playlist n'en a pas)."""
        for src, gid in self._mapping().get(cid) or ():
            u = (self.data.get(src, {}).get("icons") or {}).get(gid)
            if u:
                return u
        return ""

    def guide(self, ids, start, end):
        """{id: [émissions]} pour les chaînes demandées (seulement celles que le guide connaît)."""
        self.ensure()
        if not self.data:
            return {}
        out = {}
        for cid in ids:
            rows = self.programs_for(cid, start, end)
            if rows:
                out[cid] = rows
        return out

    @staticmethod
    def _cur(p):
        out = {"title": p[2], "description": p[3], "start": p[0], "end": p[1]}
        if len(p) > 4 and p[4]:
            out["image"] = p[4]
        return out

    @staticmethod
    def _nxt(p):
        if not p:
            return None
        out = {"title": p[2], "start": p[0], "end": p[1]}
        if len(p) > 4 and p[4]:
            out["image"] = p[4]
        return out

    def annotate(self, channels):
        """Remplit current_program / next_program des chaînes publiques (liste de dicts)."""
        self.ensure()
        if not self.data:
            return channels
        now = int(self.clock())
        for ch in channels:
            cur, nxt = self.program_for(ch.get("id"), now)
            if cur:
                ch["current_program"] = cur
            if nxt:
                ch["next_program"] = nxt
            if not ch.get("logo"):
                logo = self.logo_for(ch.get("id"))
                if logo:
                    ch["logo"] = logo
        return channels

    def status(self):
        with self.lock:
            return {"fetched_at": self.fetched_at, "refreshing": self.refreshing,
                    "sources": {k: len(v.get("progs", {})) for k, v in self.data.items()},
                    "mapped": len(self._mapping()) if self.data else 0}
