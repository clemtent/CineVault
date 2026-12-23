"""Small, persistent live-TV directory and bounded background stream checks.

The catalog contains public sources only. A healthy playlist is not enough: a
variant and a short media segment must also be reachable. Official account / pay
TV sites remain links, never streams to resolve or protections to work around.
"""
from __future__ import annotations

from collections import deque
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
import ipaddress
import json
import math
from pathlib import Path
import re
import socket
import threading
import time
import unicodedata
from urllib.parse import urljoin, urlsplit

import requests


USER_AGENT = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
              "(KHTML, like Gecko) Chrome/124.0 Safari/537.36")
SOURCE_TTL = 6 * 3600
LANGUAGES_URL = "https://iptv-org.github.io/api/feeds.json"
LANGUAGES_TTL = 7 * 86400
HEALTH_TTL = 15 * 60
RECENT_SUCCESS = 2 * 3600
FAILURE_SPACING = 45
MAX_WORKERS = 8
_ATTR = re.compile(r'([\w-]+)="([^"]*)"')
_URI = re.compile(r'URI="([^"]+)"')
_COUNTRIES = {"Canada": 0, "France": 1, "Belgique": 2, "Suisse": 3, "Luxembourg": 4,
              "USA": 5, "Royaume-Uni": 6}


def slug(value):
    return re.sub(r"[^a-z0-9]+", "-", (value or "").lower()).strip("-")[:48] or "chan"


def clean_name(value):
    value = re.sub(r"[Ⓐ-⓪]+", "", value or "")
    value = re.sub(r"\s*\(\d{3,4}p\)", "", value)
    return re.sub(r"\s*\[[^\]]*\]", "", value).strip()


def _key(value):
    value = unicodedata.normalize("NFKD", clean_name(str(value or "")))
    value = "".join(c for c in value if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9]+", "", value.lower())


def _rank(value, default=10000):
    try:
        return max(0, min(10000, int(value)))
    except (ValueError, TypeError, OverflowError):
        return default


def _timestamp(value):
    try:
        value = float(value or 0)
        return value if math.isfinite(value) and value >= 0 else 0
    except (ValueError, TypeError, OverflowError):
        return 0


def _http_url(value):
    if not isinstance(value, str) or len(value) > 4096:
        return ""
    try:
        parsed = urlsplit(value)
        return value if parsed.scheme in ("http", "https") and parsed.hostname and not parsed.username and not parsed.password else ""
    except ValueError:
        return ""


def parse_m3u(text, country):
    rows, current = [], None
    for line in text.lstrip("\ufeff").splitlines():
        line = line.strip()
        if line.startswith("#EXTINF"):
            # Split at a comma outside quoted attributes (user agents may contain commas).
            match = re.match(r'#EXTINF:[^\s,]+\s*(?P<attrs>(?:[^,"]|"[^"]*")*),(?P<name>.+)', line)
            if not match:
                current = None
                continue
            attrs = dict(_ATTR.findall(match.group("attrs")))
            current = {"name_raw": match.group("name").strip(),
                       "logo": attrs.get("tvg-logo", ""), "tvg_id": attrs.get("tvg-id", ""),
                       "category": (attrs.get("group-title") or "Général").split(";")[0],
                       "country": country}
        elif line and not line.startswith("#") and current is not None:
            if line.startswith(("http://", "https://")):
                current["url"] = line
                rows.append(current)
            current = None
    return rows


class ProbeError(Exception):
    def __init__(self, reason, permanent=False):
        super().__init__(reason)
        self.reason, self.permanent = reason, permanent


class LiveTvCatalog:
    def __init__(self, playlists, curated_path, cache_path, *, get=None,
                 public_host=None, clock=None, on_publish=None):
        self.playlists = dict(playlists)
        self.curated_path, self.cache_path = Path(curated_path), Path(cache_path)
        self.get = get or requests.get
        self.clock = clock or time.time
        self.public_host = public_host or self._public_host
        self.on_publish = on_publish
        self.lock = threading.RLock()
        self._save_lock = threading.Lock()
        self.channels, self.curated, self.sources = {}, [], {}
        self.legacy_ids = {}
        self.source_at, self.source_attempt, self.last_checked = 0.0, 0.0, 0.0
        self.refreshing, self.source_refreshing = False, False
        self._thread = None
        self._event, self._stop = threading.Event(), threading.Event()
        self._force_sources = False
        self._reports, self._report_at = set(), {}
        self._last_save = 0.0
        self._dns = {}
        self._langs, self._langs_at, self._langs_attempt = {}, 0.0, 0.0
        self._load_languages()
        self._load_cache()
        self._read_curated()
        self._build_channels()

    def _public_host(self, host):
        now = self.clock()
        with self.lock:
            hit = self._dns.get(host)
            if hit and now - hit[1] < 300:
                return hit[0]
        try:
            addresses = {item[4][0].split("%")[0] for item in socket.getaddrinfo(host, None)}
            result = bool(addresses) and all(ipaddress.ip_address(ip).is_global for ip in addresses)
        except (OSError, ValueError):
            result = False
        with self.lock:
            if len(self._dns) > 3000:
                self._dns.clear()
            self._dns[host] = (result, now)
        return result

    def _safe_url(self, url):
        try:
            parsed = urlsplit(url)
            if (parsed.scheme not in ("http", "https") or not parsed.hostname
                    or parsed.username or parsed.password or not self.public_host(parsed.hostname)):
                raise ProbeError("unsafe_url", True)
            parsed.port  # Reject malformed ports as well.
        except (ValueError, TypeError):
            raise ProbeError("unsafe_url", True) from None
        return url

    def _fetch(self, url, *, limit=512 * 1024, prefix=False, deadline=None, byte_range=False):
        """Manual redirects, public destinations only, bounded bodies, always closed."""
        deadline = deadline or self.clock() + 18
        headers = {"User-Agent": USER_AGENT}
        if byte_range:
            headers["Range"] = "bytes=0-2047"
        for _ in range(5):
            self._safe_url(url)
            remaining = deadline - self.clock()
            if remaining <= 0:
                raise ProbeError("timeout")
            response = None
            try:
                response = self.get(url, headers=headers,
                                    timeout=(min(3, remaining), min(6, remaining)),
                                    allow_redirects=False, stream=True)
                status = response.status_code
                if status in (301, 302, 303, 307, 308):
                    location = response.headers.get("Location", "")
                    if not location:
                        raise ProbeError("redirect")
                    url = urljoin(url, location)
                    continue
                if status not in (200, 206):
                    raise ProbeError("restricted" if status in (401, 403, 451) else
                                     "missing" if status in (404, 410) else "upstream",
                                     status in (401, 403, 404, 410, 451))
                data = bytearray()
                for part in response.iter_content(chunk_size=min(2048, limit + 1)):
                    if self.clock() >= deadline:
                        raise ProbeError("timeout")
                    if not part:
                        continue
                    data.extend(part[:max(0, limit + 1 - len(data))])
                    if len(data) >= limit:
                        if prefix:
                            del data[limit:]
                            break
                        if len(data) > limit:
                            raise ProbeError("oversized")
                return bytes(data), url, response.headers
            except ProbeError:
                raise
            except requests.Timeout:
                raise ProbeError("timeout") from None
            except Exception:
                raise ProbeError("network") from None
            finally:
                if response is not None:
                    response.close()
        raise ProbeError("redirect")

    @staticmethod
    def _manifest(data):
        text = data.decode("utf-8-sig", "replace")
        if not text.lstrip().startswith("#EXTM3U"):
            raise ProbeError("not_hls", True)
        # AES-128 identity is regular HLS. SAMPLE-AES / external key systems require DRM.
        for line in text.splitlines():
            if line.startswith(("#EXT-X-KEY:", "#EXT-X-SESSION-KEY:")):
                attrs = dict(re.findall(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)', line.split(":", 1)[1]))
                method = attrs.get("METHOD", "NONE").strip('"')
                key_format = attrs.get("KEYFORMAT", '"identity"').strip('"')
                if method not in ("NONE", "AES-128") or key_format != "identity":
                    raise ProbeError("protected", True)
        return text

    def manifest(self, url, deadline=None):
        data, final, headers = self._fetch(url, deadline=deadline)
        return self._manifest(data), final

    def _probe_url(self, url, deadline):
        text, final = self.manifest(url, deadline)
        variants = []
        lines = [line.strip() for line in text.splitlines() if line.strip()]
        for i, line in enumerate(lines):
            if line.startswith("#EXT-X-STREAM-INF:") and i + 1 < len(lines) and not lines[i + 1].startswith("#"):
                variants.append(urljoin(final, lines[i + 1]))
        if variants:
            errors = []
            for variant in variants[:2]:
                try:
                    media, base = self.manifest(variant, deadline)
                    self._probe_media(media, base, deadline)
                    return
                except ProbeError as error:
                    errors.append(error)
            raise ProbeError(errors[-1].reason, all(error.permanent for error in errors))
        self._probe_media(text, final, deadline)

    def _probe_media(self, text, base, deadline):
        # Ask for the newest complete segment; old live segments routinely expire.
        media = [line.strip() for line in text.splitlines() if line.strip() and not line.strip().startswith("#")]
        if not media:
            media = [match.group(1) for line in text.splitlines() if line.startswith("#EXT-X-PART:")
                     for match in [_URI.search(line)] if match]
        if not media or "#EXT-X-STREAM-INF:" in text:
            raise ProbeError("empty_hls")
        for line in text.splitlines():
            if line.startswith("#EXT-X-KEY:") and "METHOD=AES-128" in line:
                uri = _URI.search(line)
                if not uri:
                    raise ProbeError("missing_key", True)
                key, _, _ = self._fetch(urljoin(base, uri.group(1)), limit=32, prefix=True, deadline=deadline)
                if len(key) != 16:
                    raise ProbeError("missing_key")
        data, _, headers = self._fetch(urljoin(base, media[-1]), limit=2048, prefix=True,
                                      deadline=deadline, byte_range=True)
        ctype = (headers.get("Content-Type") or "").lower()
        lead = data.lstrip()[:80].lower()
        if len(data) < 32 or "text/html" in ctype or "application/json" in ctype or lead.startswith((b"<!doctype", b"<html", b"{", b"#extm3u")):
            raise ProbeError("invalid_media")

    def probe(self, channel):
        deadline, errors = self.clock() + 22, []
        urls = list(channel.get("urls") or [])
        active = channel.get("active_url")
        if active in urls:
            urls.remove(active)
            urls.insert(0, active)
        for url in urls[:8]:
            try:
                self._probe_url(url, deadline)
                return {"ok": True, "url": url}
            except ProbeError as error:
                errors.append(error)
                if self.clock() >= deadline:
                    break
        return {"ok": False, "reason": errors[-1].reason if errors else "no_source",
                "permanent": bool(errors) and all(error.permanent for error in errors)}

    def _read_curated(self):
        try:
            if self.curated_path.stat().st_size > 512 * 1024:
                return
            data = json.loads(self.curated_path.read_text(encoding="utf-8"))
            if not isinstance(data, dict):
                return
            rows = data.get("channels", [])
            if data.get("version") != 1 or not isinstance(rows, list):
                return
            cleaned = []
            for row in rows[:500]:
                if (not isinstance(row, dict) or not isinstance(row.get("id"), str)
                        or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}", row["id"])
                        or not isinstance(row.get("name"), str) or not row["name"].strip()):
                    continue
                safe = dict(row)
                safe.update(name=row["name"][:180], country=str(row.get("country") or "Canada")[:60],
                            rank=_rank(row.get("rank"), 1000), logo=_http_url(row.get("logo")),
                            official_url=_http_url(row.get("official_url")),
                            access=row.get("access") if row.get("access") in ("direct", "free_account", "subscription", "official_site") else "official_site")
                safe["urls"] = [url for url in (row.get("urls") or [])[:8] if _http_url(url)] if isinstance(row.get("urls"), list) else []
                safe["aliases"] = [alias[:180] for alias in (row.get("aliases") or [])[:40] if isinstance(alias, str)] if isinstance(row.get("aliases"), list) else []
                cleaned.append(safe)
            with self.lock:
                self.curated = cleaned
        except (OSError, ValueError, TypeError):
            pass

    def _load_cache(self):
        try:
            if self.cache_path.stat().st_size > 6 * 1024 * 1024:
                return
            data = json.loads(self.cache_path.read_text(encoding="utf-8"))
            if not isinstance(data, dict) or data.get("version") != 1:
                return
            source_data, channel_data = data.get("sources", {}), data.get("channels", [])
            if not isinstance(source_data, dict) or not isinstance(channel_data, list):
                return
            self.sources = {country: [row for row in rows[:5000] if isinstance(row, dict) and _http_url(row.get("url"))] for country, rows in source_data.items()
                            if country in self.playlists and isinstance(rows, list)}
            self.channels = {}
            for row in channel_data[:5000]:
                if (not isinstance(row, dict) or not isinstance(row.get("id"), str)
                        or not re.fullmatch(r"[A-Za-z0-9._-]{1,80}", row["id"])
                        or not isinstance(row.get("urls"), list) or not isinstance(row.get("name"), str)
                        or not isinstance(row.get("country"), str)):
                    continue
                safe = dict(row)
                safe.update(urls=[url for url in row["urls"][:8] if _http_url(url)],
                            active_url=_http_url(row.get("active_url")),
                            failures=_rank(row.get("failures"), 0))
                for field in ("last_success", "last_checked", "last_failure"):
                    safe[field] = _timestamp(row.get(field))
                self.channels[safe["id"]] = safe
            legacy = data.get("legacy_ids", {})
            self.legacy_ids = {key: cid for key, cid in list(legacy.items())[:5000]
                               if isinstance(key, str) and isinstance(cid, str) and re.fullmatch(r"[a-zA-Z0-9._-]{1,80}", cid)} if isinstance(legacy, dict) else {}
            self.source_at = _timestamp(data.get("source_at"))
            self.last_checked = _timestamp(data.get("last_checked"))
        except (OSError, ValueError, TypeError, KeyError):
            self.sources, self.channels = {}, {}

    def _save(self, force=False):
        now = self.clock()
        with self.lock:
            if not force and now - self._last_save < 30:
                return
            self._last_save = now
            data = {"version": 1, "source_at": self.source_at, "last_checked": self.last_checked,
                    "sources": self.sources, "channels": list(self.channels.values()), "legacy_ids": self.legacy_ids}
            payload = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
        with self._save_lock:
            try:
                self.cache_path.parent.mkdir(parents=True, exist_ok=True)
                tmp = self.cache_path.with_suffix(".tmp")
                tmp.write_text(payload, encoding="utf-8")
                tmp.replace(self.cache_path)
            except OSError:
                pass  # A full / disconnected disk must not prevent TV playback.

    def _build_channels(self):
        with self.lock:
            previous, sources, curated = self.channels, dict(self.sources), list(self.curated)
            legacy_ids = dict(self.legacy_ids)
        aliases, entries, grouped, protected_brands = {}, {}, {}, []
        for row in curated:
            entries[row["id"]] = row
            for alias in [row["id"], row["name"], *(row.get("aliases") or [])]:
                aliases[(_key(alias), row.get("country", "Canada"))] = row["id"]
            if row.get("access") != "direct" and len(_key(row["name"])) >= 5:
                protected_brands.append((_key(row["name"]), row.get("country", "Canada")))
        for country, rows in sources.items():
            for raw in rows:
                if (not isinstance(raw, dict) or not _http_url(raw.get("url"))
                        or not isinstance(raw.get("name_raw"), str) or "[Not 24/7]" in raw["name_raw"]):
                    continue
                name = clean_name(raw.get("name_raw", ""))
                if not name:
                    continue
                curated_id = aliases.get((_key(name), country)) or aliases.get((_key(raw.get("tvg_id")), country))
                # A broadcaster requiring an account / TV provider remains an official link.
                if curated_id and entries[curated_id].get("access") != "direct":
                    continue
                if not curated_id and any(country == brand_country and _key(name).startswith(brand)
                                          for brand, brand_country in protected_brands):
                    continue  # Regional / HD variants of a protected service remain official-only.
                key = "curated:" + curated_id if curated_id else country + ":" + (_key(raw.get("tvg_id")) or _key(name))
                logo = _http_url(raw.get("logo"))
                legacy = legacy_ids.get(country + "|" + _key(name)) or slug((logo[-20:] or "") + name)
                item = grouped.setdefault(key, {"id": legacy, "name": name, "group": country,
                    "country": country, "logo": logo, "category": str(raw.get("category") or "Général")[:80],
                    "rank": 10000, "urls": [], "curated_id": curated_id or "",
                    "tvg_id": str(raw.get("tvg_id") or "")[:120]})
                if raw["url"] not in item["urls"] and len(item["urls"]) < 8:
                    item["urls"].append(raw["url"])
        for curated_id, row in entries.items():
            if row.get("access") != "direct":
                continue
            key = "curated:" + curated_id
            item = grouped.get(key)
            urls = [url for url in row.get("urls", []) if isinstance(url, str) and url.startswith(("http://", "https://"))]
            if not item and not urls:
                continue
            if item is None:
                old_id = next((legacy_ids.get(row.get("country", "Canada") + "|" + _key(alias))
                               for alias in [row["name"], *(row.get("aliases") or [])]
                               if legacy_ids.get(row.get("country", "Canada") + "|" + _key(alias))), str(curated_id))
                item = {"id": old_id, "group": row.get("country", "Canada"),
                        "country": row.get("country", "Canada"), "urls": [], "curated_id": curated_id}
                grouped[key] = item
            item.update(name=row["name"], logo=row.get("logo") or item.get("logo", ""),
                        category=row.get("category", item.get("category", "Général")),
                        rank=_rank(row.get("rank"), 1000))
            item["urls"] = list(dict.fromkeys(urls + item["urls"]))[:8]
        built = {}
        old_curated = {row.get("curated_id"): row for row in previous.values() if row.get("curated_id")}
        old_name = {(_key(row.get("name")), row.get("country")): row for row in previous.values()}
        for item in grouped.values():
            old = previous.get(item["id"]) or old_curated.get(item.get("curated_id")) or old_name.get((_key(item["name"]), item["country"]))
            if old and (old.get("curated_id") != old.get("id") or item["id"] == item.get("curated_id")):
                item["id"] = old["id"]  # Keep device favorites / already-open stream URLs stable.
            if old and old.get("active_url") in item["urls"]:
                for field in ("active_url", "health", "last_success", "last_checked", "failures", "last_failure", "reason"):
                    item[field] = _timestamp(old.get(field)) if field in ("last_success", "last_checked", "last_failure") else old.get(field)
            else:
                item.update(health="unknown", last_success=0, last_checked=0, failures=0)
            built[item["id"]] = item
        with self.lock:
            self.channels = built
        self._publish()

    def seed_legacy(self, rows):
        """Optional one-time migration of public IDs from the previous TV endpoint."""
        with self.lock:
            for row in rows[:5000] if isinstance(rows, list) else []:
                if (isinstance(row, dict) and isinstance(row.get("id"), str)
                        and re.fullmatch(r"[a-zA-Z0-9._-]{1,80}", row["id"]) and row.get("name")):
                    self.legacy_ids[str(row.get("country") or row.get("group") or "Canada") + "|" + _key(row["name"])] = row["id"]
        self._build_channels()
        self._save(force=True)

    @staticmethod
    def _sort(row):
        return (_rank(row.get("rank")), _COUNTRIES.get(row.get("country"), 9),
                row.get("name", "").casefold(), row.get("id", ""))

    def _visible(self, row):
        now = self.clock()
        return (row.get("health") in ("healthy", "degraded") and bool(row.get("active_url"))
                and 0 <= now - float(row.get("last_success") or 0) <= RECENT_SUCCESS)

    def _public(self, row):
        return {"id": row["id"], "name": row["name"], "group": row["group"], "country": row["country"],
                "logo": row.get("logo", ""), "stream_url": "/api/livetv/stream/" + row["id"],
                "current_program": None, "next_program": None, "rank": row.get("rank", 10000),
                "category": row.get("category", "Général"), "health": row.get("health", "unknown"),
                "last_checked": row.get("last_checked", 0), "language": self.language_of(row)}

    # ── langue des chaînes (base iptv-org : langues de chaque « feed ») ─────────
    def _languages_path(self):
        return self.cache_path.parent / "languages.json"

    def _load_languages(self):
        try:
            raw = json.loads(self._languages_path().read_text(encoding="utf-8"))
            if isinstance(raw, dict) and isinstance(raw.get("map"), dict):
                self._langs, self._langs_at = raw["map"], float(raw.get("at") or 0)
        except (OSError, ValueError):
            pass

    def _fetch_languages(self):
        """feeds.json d'iptv-org (≈ 8 Mo) -> {"chaine@feed": "fra", "chaine": "fra"} (1re langue)."""
        self._langs_attempt = self.clock()
        r = self.get(LANGUAGES_URL, timeout=(10, 60), headers={"User-Agent": "CineVault"})
        r.raise_for_status()
        out = {}
        for f in r.json():
            ch, feed, langs = f.get("channel"), f.get("id"), f.get("languages") or []
            if not ch or not langs:
                continue
            out[f"{ch}@{feed}".casefold()] = langs[0]
            if f.get("is_main") or ch.casefold() not in out:
                out[ch.casefold()] = langs[0]
        if len(out) > 1000:
            with self.lock:
                self._langs, self._langs_at = out, self.clock()
            self._languages_path().parent.mkdir(parents=True, exist_ok=True)
            tmp = self._languages_path().with_suffix(".tmp")
            tmp.write_text(json.dumps({"at": self._langs_at, "map": out}, separators=(",", ":")), encoding="utf-8")
            tmp.replace(self._languages_path())

    def language_of(self, row):
        """Code ISO 639-3 de la langue principale ("fra", "eng"…) ou "" si inconnue."""
        tvg = str(row.get("tvg_id") or "").casefold()
        langs = getattr(self, "_langs", {})
        if tvg:
            hit = langs.get(tvg) or langs.get(tvg.split("@", 1)[0])
            if hit:
                return hit
        # chaînes sans identifiant (souvent nos chaînes « connues ») : nom à la française
        # (accent, ICI, Noovo, Télé…) ou langue évidente du pays
        name = str(row.get("name") or "")
        if re.search(r"[éèêàçùô]|^(?:ICI|Noovo|TVA|Télé|Canal|Unis|Savoir|Z\b|RDS|LCN|Évasion|Prise 2|Séries\+|Vrak)", name):
            return "fra"
        return {"France": "fra", "Belgique": "fra", "Luxembourg": "fra", "USA": "eng",
                "Royaume-Uni": "eng", "Canada": "eng"}.get(row.get("country"), "")

    def directory(self):
        with self.lock:
            ordered = sorted(self.channels.values(), key=self._sort)
            available = [row for row in ordered if self._visible(row)]
            good_curated = {row.get("curated_id") for row in available}
            official = []
            labels = {"direct": "Site officiel", "free_account": "Compte gratuit · site officiel",
                      "subscription": "Abonnement télé · site officiel", "official_site": "Site officiel"}
            for row in sorted(self.curated, key=self._sort):
                if not row.get("official_url") or (row.get("access") == "direct" and row["id"] in good_curated):
                    continue
                official.append({"id": row["id"], "name": row["name"], "country": row.get("country", "Canada"),
                    "group": row.get("country", "Canada"), "logo": row.get("logo", ""),
                    "official_url": row["official_url"], "access_label": labels.get(row.get("access"), "Site officiel"),
                    "access": row.get("access", "official_site"), "rank": row.get("rank", 1000)})
            return {"channels": [self._public(row) for row in available], "official": official,
                    "summary": {"checking": sum(row.get("health") == "unknown" for row in ordered),
                                "available": len(available), "unavailable": sum(not self._visible(row) and row.get("health") != "unknown" for row in ordered),
                                "last_checked": self.last_checked, "refreshing": self.refreshing or self.source_refreshing}}

    def lookup(self, cid):
        with self.lock:
            row = self.channels.get(cid)
            return dict(row) if row else None

    def epg_rows(self):
        """Identité minimale des chaînes pour rattacher le guide des programmes."""
        with self.lock:
            return [{"id": r["id"], "name": r.get("name", ""), "country": r.get("country", ""),
                     "tvg_id": r.get("tvg_id", ""), "curated_id": r.get("curated_id", "")}
                    for r in self.channels.values()]

    def epg_aliases(self, curated_id):
        """Noms alternatifs (fiche officielle) d'une chaîne reconnue, pour le guide."""
        if not curated_id:
            return []
        with self.lock:
            for row in self.curated:
                if row.get("id") == curated_id:
                    return [row.get("name", ""), *(row.get("aliases") or [])]
        return []

    def _publish(self):
        if self.on_publish:
            with self.lock:
                rows = [dict(row, url=row.get("active_url") or (row.get("urls") or [""])[0])
                        for row in self.channels.values()]
            self.on_publish(rows, self.source_at)

    def _record(self, cid, result):
        now = self.clock()
        with self.lock:
            row = self.channels.get(cid)
            if not row:
                return
            row["last_checked"] = now
            self.last_checked = now
            if result.get("ok"):
                row.update(health="healthy", active_url=result["url"], last_success=now,
                           failures=0, last_failure=0, reason="")
            else:
                if now - float(row.get("last_failure") or 0) >= FAILURE_SPACING:
                    row["failures"] = int(row.get("failures") or 0) + 1
                    row["last_failure"] = now
                keep = not result.get("permanent") and int(row.get("failures") or 0) < 2 and self._visible(dict(row, health="healthy"))
                row["health"] = "degraded" if keep else "restricted" if result.get("reason") in ("restricted", "protected") else "unavailable"
                row["reason"] = result.get("reason", "network")
        self._publish()
        self._save()

    def fetch_sources(self):
        """Keep each country's previous catalog if its source is temporarily down."""
        def fetch(item):
            country, url = item
            try:
                body, _, _ = self._fetch(url, limit=2 * 1024 * 1024, deadline=self.clock() + 15)
                if not body.lstrip(b"\xef\xbb\xbf\r\n ").startswith(b"#EXTM3U"):
                    return country, None
                rows = parse_m3u(body.decode("utf-8-sig", "replace"), country)
                return country, rows if rows else None
            except ProbeError:
                return country, None
        with self.lock:
            self.source_refreshing = True
            self.source_attempt = self.clock()
        try:
            with ThreadPoolExecutor(max_workers=4, thread_name_prefix="tv-sources") as pool:
                results = list(pool.map(fetch, self.playlists.items()))
            with self.lock:
                good = False
                for country, rows in results:
                    if rows is not None:
                        self.sources[country] = rows
                        good = True
                if good:
                    self.source_at = self.clock()
            self._read_curated()
            self._build_channels()
            self._save(force=True)
        finally:
            with self.lock:
                self.source_refreshing = False

    def _run_checks(self):
        with self.lock:
            now = self.clock()
            rows = sorted(self.channels.values(), key=self._sort)
            queue = deque(row["id"] for row in rows if row.get("health") == "unknown"
                          or now - float(row.get("last_checked") or 0) >= HEALTH_TTL)
            self.refreshing = bool(queue or self._reports)
        inflight = {}
        try:
            with ThreadPoolExecutor(max_workers=MAX_WORKERS, thread_name_prefix="tv-health") as pool:
                while queue or inflight or self._reports:
                    if self._stop.is_set():
                        break
                    with self.lock:
                        reports, self._reports = self._reports, set()
                    for cid in reports:
                        if cid not in inflight.values():
                            try:
                                queue.remove(cid)
                            except ValueError:
                                pass
                            queue.appendleft(cid)
                    while queue and len(inflight) < MAX_WORKERS:
                        cid = queue.popleft()
                        row = self.lookup(cid)
                        if row:
                            inflight[pool.submit(self.probe, row)] = cid
                    if not inflight:
                        break
                    done, _ = wait(inflight, timeout=1, return_when=FIRST_COMPLETED)
                    for future in done:
                        cid = inflight.pop(future)
                        try:
                            result = future.result()
                        except Exception:
                            result = {"ok": False, "reason": "network", "permanent": False}
                        self._record(cid, result)
        finally:
            with self.lock:
                self.refreshing = False
            self._save(force=True)

    def _loop(self):
        while not self._stop.is_set():
            self._event.clear()
            with self.lock:
                force, self._force_sources = self._force_sources, False
                now = self.clock()
                # un pays ajouté depuis le dernier téléchargement se charge tout de suite
                source_due = (not self.source_at or now - self.source_at >= SOURCE_TTL
                              or any(key not in self.sources for key in self.playlists))
                retry_due = now - self.source_attempt >= 300
            try:
                if force or (source_due and retry_due):
                    self.fetch_sources()
                if (now - self._langs_at > LANGUAGES_TTL and now - self._langs_attempt > 3600):
                    try:
                        self._fetch_languages()
                    except Exception:
                        pass
                self._run_checks()
            except Exception:
                # Background maintenance must never take down the application.
                pass
            self._event.wait(60)

    def start(self):
        with self.lock:
            if self._thread and self._thread.is_alive():
                return
            now = self.clock()
            self.source_refreshing = (not self.source_at or now - self.source_at >= SOURCE_TTL) and now - self.source_attempt >= 300
            self.refreshing = any(row.get("health") == "unknown" or now - _timestamp(row.get("last_checked")) >= HEALTH_TTL
                                  for row in self.channels.values())
            self._thread = threading.Thread(target=self._loop, name="tv-directory", daemon=True)
            self._thread.start()

    def schedule(self, force_sources=False):
        if force_sources:
            with self.lock:
                self._force_sources = True
        self.start()
        if force_sources:
            self._event.set()

    def report(self, cid):
        """A client can request a check; it cannot change another viewer's health."""
        with self.lock:
            if cid not in self.channels:
                return False
            now = self.clock()
            if now - self._report_at.get(cid, 0) < 60:
                return True
            self._report_at[cid] = now
            self._reports.add(cid)
        self.schedule()
        self._event.set()
        return True

    def playback_manifest(self, cid):
        """Only return HLS. Try known alternatives instead of redirecting to HTML."""
        row = self.lookup(cid)
        if not row:
            raise KeyError(cid)
        urls = list(row.get("urls") or [])
        active = row.get("active_url")
        if active in urls:
            urls.remove(active)
            urls.insert(0, active)
        deadline, errors = self.clock() + 18, []
        for url in urls[:8]:
            try:
                text, base = self.manifest(url, deadline)
                # No optimistic health success: only a complete background probe does that.
                with self.lock:
                    current = self.channels.get(cid)
                    if current:
                        current["active_url"] = url
                self._publish()
                return text, base, row
            except ProbeError as error:
                errors.append(error)
                if self.clock() >= deadline:
                    break
        self.report(cid)
        raise ProbeError(errors[-1].reason if errors else "no_source")
