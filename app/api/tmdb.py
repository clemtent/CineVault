import hashlib
import json
import re
import unicodedata
import time
from typing import Optional


def _is_image_bytes(data, path: str = "") -> bool:
    """Vrai si `data` commence par les octets magiques d'une image (JPEG, PNG, GIF,
    WebP ; SVG seulement si le chemin demandé est un .svg — logos TMDB)."""
    if not data:
        return False
    b = bytes(data[:16])
    if b[:3] == b"\xff\xd8\xff" or b[:8] == b"\x89PNG\r\n\x1a\n" or b[:4] == b"GIF8":
        return True
    if b[:4] == b"RIFF" and b[8:12] == b"WEBP":
        return True
    if (path or "").lower().endswith(".svg"):
        head = bytes(data[:1024]).lstrip().lower()
        return head.startswith(b"<svg") or (head.startswith(b"<?xml") and b"<svg" in head)
    return False


def _norm_title(s: str) -> str:
    """Normalise un titre pour comparaison : minuscule, SANS ACCENTS, sans (année)
    ni ponctuation.

    Les accents sont décisifs : les noms de fichiers en sont très souvent dépourvus
    (« Les Nouveaux Heros », « La Belle Et La Bete », « Clochette et le Tournoi des
    Fees ») alors que TMDB les porte. Sans dépouillement, le garde-fou de
    `search_movie` rejetait le BON film que TMDB venait pourtant de renvoyer.
    Idem pour les tirets longs (« Furiosa — Une saga Mad Max »)."""
    s = (s or "").lower()
    s = re.sub(r"\(\d{4}\)", "", s)
    s = unicodedata.normalize("NFKD", s)
    s = "".join(c for c in s if not unicodedata.combining(c))
    s = s.replace("&", " et ")
    # « and » et « et » doivent se normaliser PAREIL des deux côtés, sinon
    # « Minions and Monsters » (nom de fichier) ne trouve jamais
    # « Minions & Monsters » (TMDB, normalisé en « minions et monsters »).
    s = re.sub(r"\band\b", " et ", s)
    s = re.sub(r"[!?.:,_'’\-–—/\\]+", " ", s)
    return re.sub(r"\s+", " ", s).strip()


_ROMAN = {"ii": "2", "iii": "3", "iv": "4", "vi": "6", "vii": "7", "viii": "8", "ix": "9"}

def _clean_search_title(t: str) -> str:
    """Nettoie un titre de fichier avant la recherche TMDB : retire les tags d'édition
    / release / qualité (Dc, 3D, DVDRip, VFF, 1080p, x265…) qui font échouer le match,
    et convertit les chiffres romains de suite (Le Roi Lion II → 2). Conservateur :
    n'altère pas un titre propre."""
    orig = (t or "").strip()
    s = orig
    # préfixe de site de torrent (Torrent911 Com / Cc …)
    s = re.sub(r"^\s*torrent\d*\s*(?:com|cc|org|net|to)?\s*[-_. ]*", "", s, flags=re.I)
    # contenu entre crochets / accolades [ … ] { … }
    s = re.sub(r"\[[^\]]*\]|\{[^}]*\}", " ", s)
    # année (AAAA) collée au titre
    s = re.sub(r"\((?:19|20)\d{2}\)", " ", s)
    # points / underscores de séparation (release-style) → espaces
    s = re.sub(r"[._]+", " ", s)
    # tags d'édition / release / qualité / groupes de release (Mhdgz, HDLight…)
    s = re.sub(
        r"\b(dc|directors?\s*cut|version\s*longue|int[ée]grale|extreme|uncut|remaster\w*|"
        r"3d|imax|collector|sbs|vff?|vfq|vfi|vostfr|multi|truefrench|multitruefrench|dvdrip|brrip|blu?ray|"
        r"web.?dl|hdtv|hdlight|hdlol|remux|x26[45]|h26[45]|hevc|1080p|720p|2160p|4k|uhd|hdr|ac3|dts|"
        r"mhdgz|mhd|bonus)\b.*$",
        "", s, flags=re.I).strip(" -,.")
    s = " ".join(_ROMAN.get(w.lower(), w) for w in s.split())
    return s if s else orig

import requests

from app.core.cache import MovieCache

from app.core.api_keys import tmdb_credentials

# Clé de CETTE installation : CV_TMDB_KEY (passée par la Régie), sinon la clé perso
# de ce PC (absente de la version publique). Aucune clé n'est écrite dans ce fichier.
API_KEY, BEARER_TOKEN = tmdb_credentials()

BASE_URL = "https://api.themoviedb.org/3"
IMAGE_BASE = "https://image.tmdb.org/t/p"

# ── Durées de vie du cache TMDB (api_cache de movies.db) ─────────────────────
# Avant : max_age=0 par défaut = « jamais expiré » → nouvelles saisons invisibles,
# recherches ratées figées à vie (1 376 `results: []` en base), filmographies gelées.
# Désormais chaque réponse a une durée de vie DÉDUITE de l'endpoint (et, pour les
# séries/saisons/films récents, du CONTENU de la réponse) — calculée à la LECTURE,
# donc les ~12 500 entrées déjà en base en profitent sans migration.
_HOUR = 3600
_DAY = 86400
TTL_SEARCH        = 1 * _DAY      # search/* avec résultats
TTL_SEARCH_EMPTY  = 6 * _HOUR     # search/* SANS résultat (film pas encore sur TMDB, faute…)
TTL_MOVIE         = 30 * _DAY     # movie/{id}, credits, keywords, release_dates…
TTL_MOVIE_RECENT  = 3 * _DAY      # film pas encore sorti / sorti il y a < 120 j (affiche, synopsis bougent)
TTL_TV            = 3 * _DAY      # tv/{id} au statut inconnu
TTL_TV_RUNNING    = 1 * _DAY      # tv/{id} en cours (Returning Series / In Production / Planned / Pilot)
TTL_TV_ENDED      = 30 * _DAY     # tv/{id} terminée depuis > 6 mois
TTL_SEASON        = 3 * _DAY      # tv/{id}/season/{n}
TTL_SEASON_LIVE   = 12 * _HOUR    # saison dont un épisode est à venir / récent (< 60 j) / sans date
TTL_SEASON_OLD    = 30 * _DAY     # saison entièrement diffusée depuis > 1 an
TTL_PERSON        = 7 * _DAY      # person/*, recommandations, similaires, castings, collections
TTL_LIST          = 6 * _HOUR     # trending / discover / listes « now playing »
TTL_DEFAULT       = 3 * _DAY
STALE_KEEP        = 120 * _DAY    # au-delà, une entrée tmdb: jamais relue est purgée (ménage)

_TV_RUNNING = {"Returning Series", "In Production", "Planned", "Pilot"}


def _days_since(date_s: str) -> float | None:
    """Jours écoulés depuis une date AAAA-MM-JJ (négatif = dans le futur), None si vide/illisible."""
    try:
        import datetime as _dt
        d = _dt.date.fromisoformat((date_s or "")[:10])
        return (_dt.date.today() - d).days
    except Exception:
        return None


def ttl_for(endpoint: str, data) -> int:
    """Durée de vie (s) d'une réponse TMDB selon son endpoint et son contenu."""
    ep = (endpoint or "").strip().strip("/")
    parts = ep.split("/")
    head = parts[0] if parts else ""
    sub = parts[2] if len(parts) >= 3 else ""
    d = data if isinstance(data, dict) else {}
    if head == "search":
        return TTL_SEARCH if d.get("results") else TTL_SEARCH_EMPTY
    if head in ("trending", "discover") or sub in ("now_playing", "upcoming", "popular", "top_rated"):
        return TTL_LIST
    if head in ("person", "collection"):
        return TTL_PERSON
    if head == "movie":
        if sub in ("recommendations", "similar", "videos", "watch"):
            return TTL_PERSON
        if len(parts) == 2:
            age = _days_since(d.get("release_date") or "")
            if (d.get("status") and d.get("status") != "Released") or age is None or age < 120:
                return TTL_MOVIE_RECENT
        return TTL_MOVIE
    if head == "tv":
        if len(parts) == 2:
            status = d.get("status") or ""
            if status in _TV_RUNNING:
                return TTL_TV_RUNNING
            if status in ("Ended", "Canceled"):
                last = _days_since(d.get("last_air_date") or "")
                return TTL_TV_ENDED if (last is not None and last > 180) else TTL_TV
            return TTL_TV
        if sub == "season" and len(parts) == 4:
            ages = [_days_since(e.get("air_date") or "") for e in (d.get("episodes") or [])]
            if not ages or any(a is None or a < 60 for a in ages):
                return TTL_SEASON_LIVE
            if all(a > 365 for a in ages):
                return TTL_SEASON_OLD
            return TTL_SEASON
        return TTL_PERSON        # castings, épisodes, recommandations, similaires…
    if head in ("genre", "configuration", "find"):
        return TTL_MOVIE
    return TTL_DEFAULT


def _cacheable(data) -> bool:
    """Seules les VRAIES réponses sont mises en cache : jamais un dict vide ni une
    erreur TMDB déguisée en 200 ({"success": false, "status_message": …})."""
    if not isinstance(data, dict) or not data:
        return False
    if data.get("success") is False or ("status_code" in data and "status_message" in data):
        return False
    return True


class TMDBClient:
    """TMDB API client with in-memory rate-limiting and SQLite image cache."""

    def __init__(self, cache: MovieCache):
        self.cache = cache
        self._session = requests.Session()
        self._session.headers.update({"Accept": "application/json"})
        if BEARER_TOKEN:
            self._session.headers["Authorization"] = f"Bearer {BEARER_TOKEN}"
        elif API_KEY:
            # Clé v3 seule : envoyée en paramètre (hors clé de cache, voir cache_key).
            self._session.params = {"api_key": API_KEY}
        self._last_req = 0.0
        self._min_interval = 0.26  # ≈ 4 req/s (TMDB free tier allows 50/s)
        # Espacement des requêtes PARTAGÉ entre les threads (waitress = 32 threads,
        # + enrichissement de fond + pilote auto) : sans verrou, chacun calculait
        # son attente sur le même _last_req et ils partaient tous ensemble.
        import threading as _th
        self._rl_lock = _th.Lock()

    # ── Internal HTTP (cache disque avec durée de vie) ───────────────────────
    @staticmethod
    def cache_key(endpoint: str, params: dict | None = None) -> str:
        """Clé api_cache d'un appel TMDB (endpoint normalisé + paramètres triés).
        Même formule qu'avant : les entrées déjà en base restent valides."""
        endpoint = (endpoint or "").strip().lstrip("/")
        p = {"language": "fr-FR", **(params or {})}
        return "tmdb:" + hashlib.md5(
            (endpoint + "?" + json.dumps(p, sort_keys=True, ensure_ascii=False)).encode("utf-8")
        ).hexdigest()

    def _get(self, endpoint: str, params: dict | None = None,
             max_age: int | None = None) -> dict | None:
        """GET TMDB avec cache disque.

        max_age : None (défaut) ou 0 → durée de vie AUTOMATIQUE selon l'endpoint et
        le contenu (`ttl_for`) ; > 0 → plafond explicite en secondes (on garde le
        plus court des deux : un appelant qui veut du frais l'obtient toujours).
        Stale-if-error : si l'entrée a expiré et que TMDB ne répond pas (réseau,
        5xx, 429 persistant), on RESSERT l'ancienne valeur plutôt que None — une
        fiche ne perd plus son studio/sa saga sur un simple hoquet réseau."""
        # « /collection/9485 » (ancien appel) → même URL et même clé que « collection/9485 »
        # (sinon https://…/3//collection/… et une entrée de cache à part).
        endpoint = (endpoint or "").strip().lstrip("/")
        p = {"language": "fr-FR", **(params or {})}
        ckey = self.cache_key(endpoint, params)

        # 1) Cache : servi tant qu'il est dans sa durée de vie.
        stale = None
        row = None
        try:
            row = self.cache.get_api_cache_row(ckey)
        except Exception:
            row = None
        if row is not None:
            try:
                stale = json.loads(row[0])
                ttl = ttl_for(endpoint, stale)
                if max_age and max_age > 0:
                    ttl = min(ttl, int(max_age))
                if time.time() - float(row[1] or 0) <= ttl:
                    return stale
            except Exception:
                stale = None

        # Aucune clé TMDB sur cette installation : pas d'appel voué au refus (401).
        if not (API_KEY or BEARER_TOKEN):
            return stale

        # 2) Appel réseau (rate-limité), 3 essais max sur 429 (Retry-After respecté).
        url = f"{BASE_URL}/{endpoint}"
        for attempt in range(3):
            with self._rl_lock:
                wait = self._min_interval - (time.monotonic() - self._last_req)
                if wait > 0:
                    time.sleep(wait)
                self._last_req = time.monotonic()
            try:
                resp = self._session.get(url, params=p, timeout=12)
            except requests.RequestException as exc:
                print(f"[TMDB] Erreur réseau : {exc}")
                break
            if resp.status_code == 200:
                try:
                    data = resp.json()
                except ValueError:
                    break
                if _cacheable(data):
                    try:
                        self.cache.set_api_cache(ckey, json.dumps(data, ensure_ascii=False))
                    except Exception:
                        pass
                    return data
                break                      # 200 vide / erreur déguisée : jamais en cache
            if resp.status_code == 429:
                if attempt >= 2:
                    break                  # dernier essai : pas d'attente inutile → stale
                try:
                    ra = float(resp.headers.get("Retry-After") or 0)
                except ValueError:
                    ra = 0.0
                time.sleep(min(max(ra, 1.0 + attempt), 10.0))
                continue
            if resp.status_code == 404:
                # L'id n'existe plus sur TMDB (fusion/suppression) : réponse FIABLE,
                # on ne ressert pas l'ancienne copie.
                try:
                    self.cache.delete_api_cache([ckey])
                except Exception:
                    pass
                return None
            break                          # 401/5xx… : panne côté TMDB → stale-if-error
        return stale

    def title_cache_keys(self, kind: str, tmdb_id: int) -> list[str]:
        """Clés api_cache d'UN titre (purge ciblée « rafraîchir la fiche »). Les clés
        sont des md5 : on les recalcule pour chaque endpoint connu du code (fr-FR et
        en-US), saisons comprises (nombre de saisons lu dans la fiche en cache)."""
        tid = int(tmdb_id)
        keys: list[str] = []
        langs = ({}, {"language": "en-US"})
        if kind == "tv":
            eps = [f"tv/{tid}", f"tv/{tid}/aggregate_credits", f"tv/{tid}/credits",
                   f"tv/{tid}/recommendations", f"tv/{tid}/similar", f"tv/{tid}/videos"]
            n = 0
            try:
                row = self.cache.get_api_cache_row(self.cache_key(f"tv/{tid}"))
                if row:
                    det = json.loads(row[0]) or {}
                    n = max([int(s.get("season_number") or 0) for s in (det.get("seasons") or [])]
                            + [int(det.get("number_of_seasons") or 0)])
            except Exception:
                n = 0
            eps += [f"tv/{tid}/season/{s}" for s in range(0, max(n, 1) + 2)]
        else:
            eps = [f"movie/{tid}", f"movie/{tid}/credits", f"movie/{tid}/keywords",
                   f"movie/{tid}/release_dates", f"movie/{tid}/recommendations",
                   f"movie/{tid}/similar", f"movie/{tid}/videos"]
        for ep in eps:
            for extra in langs:
                keys.append(self.cache_key(ep, extra))
        # Logo du titre : réponse /images + logo retenu (clé dérivée).
        mt = "tv" if kind == "tv" else "movie"
        keys.append(self.cache_key(f"{mt}/{tid}/images", self._LOGO_PARAMS))
        keys.append(self.logo_cache_key(mt, tid))
        return keys

    # ── Logo du titre (billboard / fiche) ────────────────────────────────────
    _LOGO_PARAMS = {"include_image_language": "fr,en"}
    LOGO_TTL = 30 * _DAY           # logo trouvé
    LOGO_TTL_NONE = 7 * _DAY       # aucun logo fr/en : on redemande dans une semaine

    @staticmethod
    def logo_cache_key(kind: str, tmdb_id: int) -> str:
        return f"tmdblogo:{'tv' if kind == 'tv' else 'movie'}:{int(tmdb_id)}"

    @staticmethod
    def _pick_logo(images: dict) -> str:
        """Logo le mieux noté en français, sinon en anglais, sinon "" (jamais une
        autre langue : un logo en japonais sur une fiche française n'aide personne).
        PNG préféré ; un SVG est demandé en .png (TMDB le rastérise) pour que tous
        les clients (Flutter compris, qui n'affiche pas le SVG) puissent l'afficher."""
        logos = [lg for lg in (images or {}).get("logos") or [] if lg.get("file_path")]
        for lang in ("fr", "en"):
            cands = [lg for lg in logos if lg.get("iso_639_1") == lang]
            if not cands:
                continue
            cands.sort(key=lambda lg: (not str(lg["file_path"]).lower().endswith(".png"),
                                       -(lg.get("vote_average") or 0),
                                       -(lg.get("width") or 0)))
            p = str(cands[0]["file_path"])
            if p.lower().endswith(".svg"):
                p = p[:-4] + ".png"
            return p
        return ""

    def logo_path(self, kind: str, tmdb_id: int, network: bool = True) -> str | None:
        """Chemin TMDB du logo-titre (utilisable tel quel avec /api/image), "" s'il
        n'y en a pas en fr/en. network=False : lecture du cache SEULE — renvoie
        None si la réponse n'est pas encore connue (l'appelant la fait chercher
        en fond au lieu de bloquer la requête)."""
        try:
            tid = int(tmdb_id or 0)
        except (TypeError, ValueError):
            return ""
        if tid <= 0:
            return ""
        mt = "tv" if kind == "tv" else "movie"
        key = self.logo_cache_key(mt, tid)
        try:
            row = self.cache.get_api_cache_row(key)
        except Exception:
            row = None
        if row is not None:
            try:
                p = (json.loads(row[0]) or {}).get("p") or ""
                ttl = self.LOGO_TTL if p else self.LOGO_TTL_NONE
                if time.time() - float(row[1] or 0) <= ttl:
                    return p
                if not network:
                    return p                 # périmé mais utilisable : rafraîchi en fond
            except Exception:
                pass
        if not network:
            return None
        images = self._get(f"{mt}/{tid}/images", self._LOGO_PARAMS)
        if images is None:
            return ""                        # TMDB muet : rien en cache, on réessaiera
        p = self._pick_logo(images)
        try:
            self.cache.set_api_cache(key, json.dumps({"p": p}))
        except Exception:
            pass
        return p

    # ── Pays en français ─────────────────────────────────────────────────────
    _COUNTRIES_FR_FALLBACK = {
        "US": "États-Unis", "GB": "Royaume-Uni", "FR": "France", "DE": "Allemagne",
        "IT": "Italie", "ES": "Espagne", "BE": "Belgique", "CH": "Suisse",
        "CA": "Canada", "JP": "Japon", "KR": "Corée du Sud", "CN": "Chine",
        "HK": "Hong Kong", "TW": "Taïwan", "IN": "Inde", "AU": "Australie",
        "NZ": "Nouvelle-Zélande", "IE": "Irlande", "NL": "Pays-Bas", "LU": "Luxembourg",
        "DK": "Danemark", "SE": "Suède", "NO": "Norvège", "FI": "Finlande",
        "IS": "Islande", "PL": "Pologne", "CZ": "Tchéquie", "HU": "Hongrie",
        "AT": "Autriche", "PT": "Portugal", "GR": "Grèce", "RU": "Russie",
        "UA": "Ukraine", "TR": "Turquie", "IL": "Israël", "MX": "Mexique",
        "BR": "Brésil", "AR": "Argentine", "CL": "Chili", "CO": "Colombie",
        "ZA": "Afrique du Sud", "MA": "Maroc", "DZ": "Algérie", "TN": "Tunisie",
        "EG": "Égypte", "SN": "Sénégal", "TH": "Thaïlande", "RO": "Roumanie",
        "BG": "Bulgarie", "RS": "Serbie", "HR": "Croatie", "MT": "Malte",
        "AE": "Émirats arabes unis", "SA": "Arabie saoudite", "IR": "Iran",
        "SG": "Singapour", "MY": "Malaisie", "ID": "Indonésie", "PH": "Philippines",
        "VN": "Viêt Nam", "NG": "Nigeria", "KE": "Kenya", "LT": "Lituanie",
        "LV": "Lettonie", "EE": "Estonie", "SK": "Slovaquie", "SI": "Slovénie",
        "CY": "Chypre", "QA": "Qatar", "JO": "Jordanie", "LB": "Liban",
        "PE": "Pérou", "VE": "Venezuela", "CU": "Cuba", "PR": "Porto Rico",
        "SU": "Union soviétique", "XC": "Tchécoslovaquie", "YU": "Yougoslavie",
        "XG": "Allemagne de l'Est",
    }
    _countries_memo: dict | None = None

    def country_names_fr(self) -> dict:
        """{code ISO → nom français} + {nom anglais TMDB → nom français}.
        Source : configuration/countries?language=fr-FR (native_name = nom traduit),
        mise en cache 30 j ; repli sur une table intégrée si TMDB est injoignable."""
        memo = TMDBClient._countries_memo
        if memo is not None and time.time() - memo.get("_ts", 0) < 86400:
            return memo
        out: dict = {}
        by_en: dict = {}
        # configuration/countries renvoie une LISTE (pas un objet) : _get ne la met
        # pas en cache → lecture/écriture api_cache faite ici (clé dédiée, 30 j).
        ckey = "tmdbcountries:fr-FR"
        rows = None
        stale = None                  # copie périmée : resservie si TMDB ne répond pas
        try:
            row = self.cache.get_api_cache_row(ckey)
            if row is not None:
                if time.time() - float(row[1] or 0) <= 30 * _DAY:
                    rows = json.loads(row[0])
                else:
                    stale = json.loads(row[0])
        except Exception:
            rows = None
        if not isinstance(rows, list):
            try:
                with self._rl_lock:
                    wait = self._min_interval - (time.monotonic() - self._last_req)
                    if wait > 0:
                        time.sleep(wait)
                    self._last_req = time.monotonic()
                resp = self._session.get(f"{BASE_URL}/configuration/countries",
                                         params={"language": "fr-FR"}, timeout=8)
                data = resp.json() if resp.status_code == 200 else None
                if isinstance(data, list) and data:
                    rows = data
                    self.cache.set_api_cache(ckey, json.dumps(data, ensure_ascii=False))
            except Exception as exc:
                print(f"[TMDB] pays (fr) : {exc}")
        if not isinstance(rows, list) and isinstance(stale, list):
            rows = stale              # stale-if-error : noms FR d'hier plutôt qu'anglais
        rows = rows if isinstance(rows, list) else []
        for r in rows:
            iso = (r.get("iso_3166_1") or "").upper()
            fr = r.get("native_name") or ""
            if iso and fr:
                out[iso] = fr
                if r.get("english_name"):
                    by_en[r["english_name"]] = fr
        for iso, fr in self._COUNTRIES_FR_FALLBACK.items():
            out.setdefault(iso, fr)
        res = {"_ts": time.time() if rows else time.time() - 86400 + 600,
               "iso": out, "en": by_en}
        TMDBClient._countries_memo = res
        return res

    def countries_fr(self, countries) -> list[str]:
        """Liste de pays (dicts TMDB {iso_3166_1, name} ou simples noms) → noms FR."""
        tab = self.country_names_fr()
        iso_map, en_map = tab.get("iso", {}), tab.get("en", {})
        out: list[str] = []
        for c in countries or []:
            if isinstance(c, dict):
                iso = (c.get("iso_3166_1") or "").upper()
                name = iso_map.get(iso) or en_map.get(c.get("name") or "") or c.get("name") or ""
            else:
                name = en_map.get(str(c)) or str(c)
            if name and name not in out:
                out.append(name)
        return out

    # ── Recommandations (films ET séries), forme commune ─────────────────────
    def recommendations(self, kind: str, tmdb_id: int, limit: int = 30) -> list[dict]:
        """Recommandations TMDB puis « similaires » en complément, normalisées :
        {tmdb_id, media_type, title, year, poster_path, backdrop_path, vote_average,
        vote_count, genre_ids}. Les entrées obscures (< 20 votes) sont écartées."""
        mt = "tv" if kind == "tv" else "movie"
        out: list[dict] = []
        seen: set = set()

        def _add(data):
            for m in (data or {}).get("results") or []:
                tid = m.get("id")
                if not tid or tid in seen or (m.get("vote_count") or 0) < 20:
                    continue
                seen.add(tid)
                d = m.get("release_date") or m.get("first_air_date") or ""
                out.append({
                    "tmdb_id":       tid,
                    "media_type":    mt,
                    "title":         m.get("title") or m.get("name") or "",
                    "year":          int(d[:4]) if d[:4].isdigit() else 0,
                    "poster_path":   m.get("poster_path") or "",
                    "backdrop_path": m.get("backdrop_path") or "",
                    "vote_average":  round(float(m.get("vote_average") or 0), 1),
                    "vote_count":    int(m.get("vote_count") or 0),
                    "genre_ids":     m.get("genre_ids") or [],
                })

        _add(self._get(f"{mt}/{int(tmdb_id)}/recommendations"))
        if len(out) < 12:
            _add(self._get(f"{mt}/{int(tmdb_id)}/similar"))
        return out[:limit]

    # ── Public API ───────────────────────────────────────────────────────────
    def search_movie(self, title: str, year: int | None = None) -> dict | None:
        """Meilleur film : nom exact + nb de votes + année (pas juste results[0])."""
        title = _clean_search_title(title)
        params = {"query": title}
        if year:
            params["primary_release_year"] = year
        result = self._get("search/movie", params)
        items = (result or {}).get("results") or []
        if not items and year:   # repli sans année
            items = ((self._get("search/movie", {"query": title}) or {}).get("results") or [])
        if not items:
            return None
        nl = _norm_title(title)
        # Comparaison AUSSI faite espaces retirés : _norm_title transforme
        # l'apostrophe en espace (« Gerald's Game » → « gerald s game ») alors que
        # les noms de fichiers n'ont pas d'apostrophe (« Geralds Game »). Sans ça le
        # garde-fou ci-dessous rejetait le BON film pour TOUS les titres à
        # apostrophe (Gerald's Game, A Dog's Way Home, Dante's Peak…).
        nlx = nl.replace(" ", "")
        def name_score(it: dict) -> float:
            name = _norm_title(it.get("title") or "")
            orig = _norm_title(it.get("original_title") or "")
            if nl and (name == nl or orig == nl):
                return 12
            if nlx and (name.replace(" ", "") == nlx or orig.replace(" ", "") == nlx):
                return 11
            if nl and (nl in name or name in nl or nl in orig):
                return 4
            return 0
        def score(it: dict) -> float:
            s = name_score(it)
            s += min((it.get("vote_count") or 0) / 80.0, 8)
            s += min((it.get("popularity") or 0) / 40.0, 3)
            rd = (it.get("release_date") or "")[:4]
            if year and rd.isdigit():
                if int(rd) == year:
                    s += 10
                elif abs(int(rd) - year) <= 1:
                    s += 5
            return s
        items.sort(key=score, reverse=True)
        best = items[0]
        # GARDE-FOU : aucun résultat dont le nom ressemble VRAIMENT au titre recherché
        # (ni exact, ni même en sous-chaîne) → on préfère ne PAS matcher (tmdb_id=0,
        # corrigible via « Corriger la fiche ») plutôt qu'attacher un film totalement
        # différent juste parce qu'il est populaire/très voté.
        if name_score(best) <= 0:
            return None
        return best

    def get_details(self, tmdb_id: int) -> dict | None:
        return self._get(f"movie/{tmdb_id}")

    def get_credits(self, tmdb_id: int) -> dict | None:
        return self._get(f"movie/{tmdb_id}/credits")

    def fetch_full(self, title: str, year: int | None = None) -> dict | None:
        """Search + details + credits, return a normalised movie dict."""
        hit = self.search_movie(title, year)
        if not hit:
            return None
        return self.fetch_full_by_id(hit["id"], title, year)

    def fetch_full_by_id(self, tmdb_id: int, title: str = "", year: int | None = None) -> dict | None:
        """Comme fetch_full mais avec l'id TMDB EXACT (correction d'un mauvais match)."""
        details = self.get_details(tmdb_id)
        credits = self.get_credits(tmdb_id)
        if not details:
            return None

        # Keywords
        kw_raw = self._get(f"movie/{tmdb_id}/keywords") or {}
        keywords = [k["name"] for k in kw_raw.get("keywords", [])]

        # Director, writer, composer, cast
        director = ""
        writer   = ""
        composer = ""
        cast: list[dict] = []
        if credits:
            for c in credits.get("crew", []):
                job = c.get("job", "")
                if job == "Director" and not director:
                    director = c["name"]
                if job in ("Screenplay", "Writer", "Story") and not writer:
                    writer = c["name"]
                if job in ("Original Music Composer", "Music", "Score") and not composer:
                    composer = c["name"]
            for a in credits.get("cast", [])[:20]:
                cast.append(
                    {
                        "id": a["id"],
                        "name": a["name"],
                        "character": a.get("character", ""),
                        "profile_path": a.get("profile_path") or "",
                    }
                )

        # Year from release_date
        rd = details.get("release_date", "")
        movie_year = int(rd[:4]) if rd and len(rd) >= 4 else (year or 0)

        # Spoken languages
        spoken_languages = [
            lg.get("name") or lg.get("english_name", "")
            for lg in details.get("spoken_languages", [])
        ]

        return {
            "tmdb_id": tmdb_id,
            "title": details.get("title") or title,
            "year": movie_year,
            "overview": details.get("overview", ""),
            "tagline": details.get("tagline", ""),
            "vote_average": details.get("vote_average", 0.0),
            "vote_count": details.get("vote_count", 0),
            "genres": [g["name"] for g in details.get("genres", [])],
            "runtime": details.get("runtime", 0),
            "poster_path": details.get("poster_path") or "",
            "backdrop_path": details.get("backdrop_path") or "",
            "cast": cast,
            "director": director,
            "writer": writer,
            "composer": composer,
            "original_language": details.get("original_language", ""),
            "production_countries": [
                c["name"] for c in details.get("production_countries", [])
            ],
            "spoken_languages": spoken_languages,
            "budget": details.get("budget", 0),
            "revenue": details.get("revenue", 0),
            "status": details.get("status", ""),
            "homepage": details.get("homepage", ""),
            "keywords": keywords,
        }

    # ── Image helpers ────────────────────────────────────────────────────────
    def image_url(self, path: str, size: str = "w500") -> str:
        return f"{IMAGE_BASE}/{size}{path}" if path else ""

    def download_image(self, path: str, size: str = "w500") -> bytes | None:
        if not path:
            return None
        url = self.image_url(path, size)

        cached = self.cache.get_image(url)
        # Une entrée de cache qui n'est PAS une image (page d'erreur HTML d'un proxy,
        # corps vide… mis en cache par l'ancien code) n'est jamais resservie : on
        # retélécharge, et la bonne image remplace la mauvaise.
        if cached and _is_image_bytes(cached, path):
            return cached

        try:
            resp = requests.get(url, timeout=20)
            ctype = (resp.headers.get("Content-Type") or "").lower()
            data = resp.content
            # On ne met en cache QUE de vraies images : statut 200, Content-Type
            # image/* ET octets magiques d'un format d'image connu.
            if (resp.status_code == 200 and ctype.startswith("image/")
                    and _is_image_bytes(data, path)):
                self.cache.save_image(url, data)
                return data
            if resp.status_code == 200:
                print(f"[TMDB] Image refusee (pas une image : {ctype or '?'}) {url}")
        except requests.RequestException as exc:
            print(f"[TMDB] Image download error {url}: {exc}")
        return None

    def prefetch_images(self, movie: dict) -> None:
        """
        Pre-download and cache every image for a movie so subsequent opens
        are instant (served from SQLite, no network call).
        Downloads: poster (w500), backdrop (w1280), all actor photos (w185).
        """
        if pp := movie.get("poster_path"):
            self.download_image(pp, "w500")
        if bp := movie.get("backdrop_path"):
            self.download_image(bp, "w1280")
        for actor in movie.get("cast", []):
            if prof := actor.get("profile_path"):
                self.download_image(prof, "w185")

    # ── TV / Series ──────────────────────────────────────────────────────────
    def search_tv_show(self, show_name: str, year: int | None = None) -> dict | None:
        """Choisit la MEILLEURE série (pas juste results[0]) : nom exact + nb de votes
        + année. Corrige les faux matchs (ex. 'Panic' tombait sur la série 1957 au
        lieu de 2021 car elle apparaissait en premier)."""
        show_name = _clean_search_title(show_name)
        params = {"query": show_name}
        if year:
            params["first_air_date_year"] = year
        result = self._get("search/tv", params)
        items = (result or {}).get("results") or []
        if not items and year:   # repli sans année
            items = ((self._get("search/tv", {"query": show_name}) or {}).get("results") or [])
        if not items:
            return None
        nl = _norm_title(show_name)
        nlx = nl.replace(" ", "")     # cf. search_movie : tolérance aux apostrophes
        def name_score(it: dict) -> float:
            name = _norm_title(it.get("name") or "")
            orig = _norm_title(it.get("original_name") or "")
            if nl and (name == nl or orig == nl):
                return 12
            if nlx and (name.replace(" ", "") == nlx or orig.replace(" ", "") == nlx):
                return 11
            if nl and (nl in name or name in nl or nl in orig):
                return 4
            return 0
        def score(it: dict) -> float:
            s = name_score(it)
            # popularité PLAFONNÉE quand l'année est connue : sinon le show d'origine,
            # très voté, écrase toujours un remake récent moins voté.
            pop_cap = 4 if year else 8
            s += min((it.get("vote_count") or 0) / 50.0, pop_cap)
            s += min((it.get("popularity") or 0) / 30.0, 3)
            fy = (it.get("first_air_date") or "")[:4]
            if year and fy.isdigit():
                dy = abs(int(fy) - year)
                if dy == 0:
                    s += 20          # année exacte = quasi décisive
                elif dy <= 1:
                    s += 8
                elif dy >= 3:
                    s -= 12          # écart net d'années → probablement le mauvais show/remake
            return s
        items.sort(key=score, reverse=True)
        best = items[0]
        # GARDE-FOU (fix « Dutton Ranch ») : aucun résultat dont le nom ressemble VRAIMENT
        # au titre recherché (ni exact, ni même en sous-chaîne) → on préfère ne PAS
        # matcher (tmdb_id=0, corrigible via « Corriger la fiche ») plutôt qu'attacher une
        # série totalement différente juste parce qu'elle est populaire/très votée (avant :
        # items[0] était renvoyé même à similarité de nom nulle).
        if name_score(best) <= 0:
            return None
        return best

    def get_tv_details(self, tmdb_id: int, max_age: int | None = None) -> dict | None:
        # max_age : plafond explicite (ex. 3600 pour « saisons manquantes ») ;
        # None → durée automatique (1 j si en cours, 30 j si terminée depuis longtemps).
        return self._get(f"tv/{tmdb_id}", max_age=max_age)

    def get_tv_cast(self, tmdb_id: int) -> list[dict]:
        """Casting principal d'une série (aggregate_credits = toutes saisons), repli credits."""
        data = self._get(f"tv/{tmdb_id}/aggregate_credits") or self._get(f"tv/{tmdb_id}/credits")
        if not data:
            return []
        out = []
        for c in (data.get("cast") or [])[:20]:
            roles = c.get("roles") or []
            character = roles[0].get("character") if roles else c.get("character", "")
            out.append({
                "id":           c.get("id"),
                "name":         c.get("name", ""),
                "character":    character or "",
                "profile_path": c.get("profile_path") or "",
            })
        return out

    def get_episode_cast(self, tmdb_id: int, season: int, episode: int) -> list[dict]:
        """Invités (guest stars) d'un épisode précis."""
        data = self._get(f"tv/{tmdb_id}/season/{season}/episode/{episode}/credits")
        if not data:
            return []
        out = []
        for c in (data.get("guest_stars") or [])[:15]:
            out.append({
                "id":           c.get("id"),
                "name":         c.get("name", ""),
                "character":    c.get("character", ""),
                "profile_path": c.get("profile_path") or "",
            })
        return out

    def get_tv_season(self, tmdb_id: int, season_number: int, max_age: int | None = None) -> list[dict]:
        # Durée automatique : 12 h si un épisode est à venir/récent/sans date, 30 j si
        # tout est diffusé depuis > 1 an, 3 j sinon. max_age>0 = plafond explicite.
        data = self._get(f"tv/{tmdb_id}/season/{season_number}", max_age=max_age)
        if not data:
            return []
        episodes = []
        for ep in data.get("episodes", []):
            episodes.append({
                "episode_number": ep.get("episode_number", 0),
                "title":          ep.get("name", ""),
                "overview":       ep.get("overview", ""),
                "still_path":     ep.get("still_path") or "",
                "air_date":       ep.get("air_date", ""),
                "runtime":        ep.get("runtime") or 0,
                "vote_average":   ep.get("vote_average", 0.0),
            })
        return episodes

    def fetch_full_tv_show(self, show_name: str, year: int | None = None) -> dict | None:
        """Search + fetch TV show details. Returns normalised dict."""
        # Année dans le nom du dossier (« Knight Rider (2008) ») → désambiguïse.
        if year is None:
            m = re.search(r"\((\d{4})\)", show_name or "")
            if m:
                year = int(m.group(1))
        query = re.sub(r"\(\d{4}\)", "", show_name or "").strip() or show_name
        hit = self.search_tv_show(query, year=year)
        if not hit:
            return None
        tmdb_id = hit["id"]
        details = self.get_tv_details(tmdb_id)
        if not details:
            return None
        rd = details.get("first_air_date", "")
        return {
            "tmdb_id":          tmdb_id,
            "name":             details.get("name") or show_name,
            "overview":         details.get("overview", ""),
            "poster_path":      details.get("poster_path") or "",
            "backdrop_path":    details.get("backdrop_path") or "",
            "vote_average":     details.get("vote_average", 0.0),
            "genres":           [g["name"] for g in details.get("genres", [])],
            "first_air_date":   rd,
            "number_of_seasons": details.get("number_of_seasons", 0),
        }

    def get_similar_movies(self, tmdb_id: int) -> list[dict]:
        """Return up to 20 recommended movies from TMDB (recommendations > similar fallback)."""
        def _parse(data) -> list[dict]:
            result = []
            for m in (data or {}).get("results", []):
                if m.get("vote_count", 0) < 20:   # skip obscure entries
                    continue
                rd   = m.get("release_date", "")
                year = int(rd[:4]) if rd and len(rd) >= 4 else None
                result.append({
                    "tmdb_id":      m["id"],
                    "title":        m.get("title", ""),
                    "year":         year,
                    "poster_path":  m.get("poster_path") or "",
                    "vote_average": m.get("vote_average", 0.0),
                })
            return result

        # Primary: recommendations (based on viewing behaviour — much more relevant)
        recs = _parse(self._get(f"movie/{tmdb_id}/recommendations"))
        if len(recs) >= 6:
            return recs[:20]

        # Fallback: similar (metadata-based) merged with what we got
        seen = {r["tmdb_id"] for r in recs}
        sims = [s for s in _parse(self._get(f"movie/{tmdb_id}/similar")) if s["tmdb_id"] not in seen]
        return (recs + sims)[:20]

    def get_collection(self, collection_id: int) -> dict | None:
        """Return a TMDB collection (saga) with its `parts` (member movies)."""
        return self._get(f"collection/{collection_id}", {"language": "fr-FR"})

    def search_person(self, name: str) -> dict | None:
        result = self._get("search/person", {"query": name})
        if result and result.get("results"):
            return result["results"][0]
        return None

    def get_person_details(self, person_id: int) -> dict | None:
        return self._get(
            f"person/{person_id}",
            {"append_to_response": "movie_credits,tv_credits"}
        )
