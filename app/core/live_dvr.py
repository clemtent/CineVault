"""live_dvr.py — « décodeur » de la TV en direct : retour en arrière ET enregistrements.

Une seule mécanique pour les deux : le serveur CAPTE lui-même la chaîne avec ffmpeg
(copie, aucun réencodage) en petits morceaux HLS sur disque.

* Retour en arrière (timeshift) : pendant qu'une chaîne est regardée, ses dernières
  heures restent sur disque (fenêtre glissante). Le lecteur reçoit une playlist live
  longue : pause, ◀◀, ▶▶ et « Direct » marchent comme sur un décodeur. La capture
  s'arrête et s'efface quelques minutes après la fermeture du lecteur.
* Enregistrements : programmés depuis le guide (une émission, ou « toujours cette
  émission » sur la chaîne). Le serveur enregistre tout seul, même si personne ne
  regarde, avec une marge avant/après. On peut regarder pendant l'enregistrement
  (depuis le début). À la fin, les morceaux deviennent un seul .mp4 rangé dans
  <dossier>/<Émission>/.
* Limites réglables (console du serveur) : enregistrements simultanés, programmés par
  compte, séries par compte, durée maximale, espace total, espace libre à garder.

Aucun import de server.py : livetv.py fournit le catalogue (URL des chaînes) et le
guide (émissions). Tout est borné : jamais de blocage d'une requête au-delà de ~15 s.
"""
from __future__ import annotations

import ctypes
import json
import os
import re
import shutil
import threading
import time
import uuid
from pathlib import Path
from urllib.parse import urljoin

from app.core import hidden_subprocess as subprocess

UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/124.0 Safari/537.36")

DEFAULTS = {
    "folder": r"D:\Enregistrements TV",
    "max_parallel": 2,          # enregistrements en même temps (tous comptes)
    "max_per_user": 30,         # programmés + en cours, par compte
    "max_rules_per_user": 10,   # « toujours enregistrer cette émission », par compte
    "max_hours": 4,             # durée maximale d'un enregistrement
    "quota_gb": 300,            # espace total des enregistrements
    "keep_free_gb": 20,         # espace libre à garder sur le disque
    "pre_minutes": 1,           # marge avant le début
    "post_minutes": 3,          # marge après la fin
    "timeshift_minutes": 120,   # retour en arrière possible dans le direct
    "timeshift_max": 3,         # chaînes en retour en arrière en même temps
}
LIMITS = {                      # bornes des réglages (console)
    "max_parallel": (1, 6), "max_per_user": (1, 200), "max_rules_per_user": (0, 50),
    "max_hours": (1, 12), "quota_gb": (5, 20000), "keep_free_gb": (1, 2000),
    "pre_minutes": (0, 15), "post_minutes": (0, 30), "timeshift_minutes": (0, 360),
    "timeshift_max": (0, 8),
}
TS_SEG = 4                      # secondes par morceau (retour en arrière)
REC_SEG = 6                     # secondes par morceau (enregistrement)
TS_IDLE = 180                   # capture du direct arrêtée 3 min après le dernier signe
_SEG_RE = re.compile(r"^s\d{6}\.ts$")


class DvrError(Exception):
    def __init__(self, message, status=400):
        super().__init__(message)
        self.status = status


# ── Lecture Windows partagée : ffmpeg doit pouvoir renommer/effacer pendant qu'on lit ─
def read_shared(path: Path) -> bytes | None:
    """Lit un fichier sans bloquer son renommage / sa suppression par ffmpeg (Windows)."""
    if os.name != "nt":
        try:
            return Path(path).read_bytes()
        except OSError:
            return None
    k32 = ctypes.windll.kernel32
    k32.CreateFileW.restype = ctypes.c_void_p
    handle = k32.CreateFileW(str(path), 0x80000000, 0x7, None, 3, 0x80, None)
    if handle in (None, ctypes.c_void_p(-1).value):
        return None
    try:
        import msvcrt
        fd = msvcrt.open_osfhandle(handle, os.O_RDONLY)
    except OSError:
        k32.CloseHandle(ctypes.c_void_p(handle))
        return None
    try:
        with os.fdopen(fd, "rb") as fh:
            return fh.read()
    except OSError:
        return None


def _ffmpeg() -> str | None:
    return shutil.which("ffmpeg")


def _safe_name(text: str, limit: int = 80) -> str:
    text = re.sub(r'[<>:"/\\|?*\x00-\x1f]+', " ", text or "").strip(" .")
    text = re.sub(r"\s+", " ", text)
    return (text[:limit].rstrip(" .") or "Émission")


def _attrs(line: str) -> dict:
    out = {}
    for k, v in re.findall(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)', line.split(":", 1)[-1]):
        out[k] = v.strip('"')
    return out


def pick_inputs(text: str, base: str) -> list[str]:
    """Entrées ffmpeg d'une chaîne : la variante HLS la plus belle sous ~6,5 Mb/s (sinon
    la plus légère), plus sa piste audio séparée s'il y en a une."""
    if "#EXT-X-STREAM-INF" not in text:
        return [base]
    variants, audio, pending = [], {}, None
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("#EXT-X-STREAM-INF"):
            pending = _attrs(s)
        elif s.startswith("#EXT-X-MEDIA") and "TYPE=AUDIO" in s:
            a = _attrs(s)
            if a.get("URI"):
                group = audio.setdefault(a.get("GROUP-ID", ""), [])
                (group.insert(0, a) if a.get("DEFAULT") == "YES" else group.append(a))
        elif s and not s.startswith("#") and pending is not None:
            try:
                bw = int(pending.get("BANDWIDTH") or 0)
            except ValueError:
                bw = 0
            variants.append((bw, urljoin(base, s), pending.get("AUDIO", "")))
            pending = None
    if not variants:
        return [base]
    fitting = [v for v in variants if 0 < v[0] <= 6_500_000]
    bw, url, group = max(fitting) if fitting else min(variants)
    out = [url]
    if group and audio.get(group):
        out.append(urljoin(base, audio[group][0]["URI"]))
    return out


def playlist_segments(text: str) -> int:
    return sum(1 for line in text.splitlines() if line.startswith("#EXTINF"))


# ── Capture : un ffmpeg qui écrit une chaîne en morceaux HLS, relancé s'il tombe ─────
class Capture:
    def __init__(self, cid: str, folder: Path, resolve, *, window: int = 0, seg: int = TS_SEG,
                 until: float = 0.0, on_end=None):
        self.cid, self.folder, self.resolve = cid, Path(folder), resolve
        self.window, self.seg, self.until, self.on_end = window, seg, until, on_end
        self.proc = None
        self.wanted = True
        self.error = ""
        self.started = time.time()
        self.restarts = 0
        self.lock = threading.Lock()
        self.thread = threading.Thread(target=self._run, name=f"cv-dvr-{cid[:20]}", daemon=True)
        self.thread.start()

    @property
    def playlist(self) -> Path:
        return self.folder / "index.m3u8"

    def segments(self) -> int:
        data = read_shared(self.playlist)
        return playlist_segments(data.decode("utf-8", "replace")) if data else 0

    def _command(self, inputs: list[str]) -> list[str]:
        cmd = [_ffmpeg(), "-hide_banner", "-loglevel", "error", "-fflags", "+genpts+discardcorrupt"]
        for u in inputs:
            cmd += ["-user_agent", UA, "-rw_timeout", "20000000", "-i", u]
        cmd += ["-map", "0:v:0?", "-map", f"{len(inputs) - 1}:a:0?", "-c", "copy", "-sn", "-dn",
                "-f", "hls", "-hls_time", str(self.seg)]
        flags = ["append_list", "discont_start", "temp_file", "program_date_time"]
        if self.window:
            cmd += ["-hls_list_size", str(max(4, self.window // self.seg)), "-hls_delete_threshold", "3"]
            flags.append("delete_segments")
        else:
            cmd += ["-hls_list_size", "0", "-hls_playlist_type", "event"]
        cmd += ["-hls_flags", "+".join(flags),
                "-hls_segment_filename", str(self.folder / "s%06d.ts"), str(self.playlist)]
        return cmd

    def _run(self):
        delay = 3
        while self.wanted:
            if self.until and time.time() >= self.until:
                break
            try:
                self.folder.mkdir(parents=True, exist_ok=True)
                text, base = self.resolve(self.cid)
                inputs = pick_inputs(text, base)
                log = open(self.folder / "ffmpeg.log", "ab")
                try:
                    with self.lock:
                        if not self.wanted:
                            break
                        self.proc = subprocess.Popen(self._command(inputs), stdin=subprocess.PIPE,
                                                     stdout=subprocess.DEVNULL, stderr=log)
                    began = time.time()
                    while self.proc.poll() is None:
                        if not self.wanted or (self.until and time.time() >= self.until):
                            self._quit()
                            break
                        time.sleep(1)
                finally:
                    log.close()
                if time.time() - began > 60:
                    delay = 3                       # a tenu une minute : la chaîne va bien
                self.error = "" if self.proc.returncode in (0, None) else "Flux interrompu"
            except Exception as exc:               # catalogue / réseau / disque
                self.error = str(exc)[:200] or "Chaîne indisponible"
            if not self.wanted or (self.until and time.time() >= self.until):
                break
            self.restarts += 1
            end = time.time() + delay
            while self.wanted and time.time() < end:
                time.sleep(0.5)
            delay = min(60, delay * 2)
        if self.on_end:
            try:
                self.on_end(self)
            except Exception:
                pass

    def _quit(self):
        p = self.proc
        if p is None or p.poll() is not None:
            return
        try:
            p.stdin.write(b"q")
            p.stdin.flush()
        except Exception:
            pass
        try:
            p.wait(8)
        except Exception:
            try:
                p.kill()
                p.wait(5)
            except Exception:
                pass

    def stop(self, wait: bool = False):
        with self.lock:
            self.wanted = False
        self._quit()
        if wait:
            self.thread.join(20)


class Dvr:
    def __init__(self, base: Path, resolve, programs, channel):
        """resolve(cid) -> (playlist texte, URL de base) ; programs(cid, start, end) -> émissions ;
        channel(cid) -> dict (nom, logo) ou None."""
        self.base = Path(base)
        self.resolve, self.programs, self.channel = resolve, programs, channel
        self.lock = threading.RLock()
        self.settings_path = self.base / "dvr_settings.json"
        self.db_path = self.base / "recordings.json"
        self.settings = self._load_settings()
        db = self._read(self.db_path, {})
        self.items: dict[str, dict] = {r["id"]: r for r in db.get("recordings", []) if r.get("id")}
        self.rules: dict[str, dict] = {r["id"]: r for r in db.get("rules", []) if r.get("id")}
        self.captures: dict[str, Capture] = {}          # enregistrements en cours
        self.shifts: dict[str, tuple[Capture, float]] = {}   # retour en arrière : (capture, dernier signe)
        self._usage = (0.0, 0, 0)                          # (horodatage, octets utilisés, octets libres)
        self._started = False

    # ── Persistance ──────────────────────────────────────────────────────────────
    @staticmethod
    def _read(path: Path, default):
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return default

    @staticmethod
    def _write(path: Path, data):
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False, indent=1), encoding="utf-8")
        tmp.replace(path)

    def _save(self):
        with self.lock:
            self._write(self.db_path, {"recordings": list(self.items.values()), "rules": list(self.rules.values())})

    def _load_settings(self) -> dict:
        out = dict(DEFAULTS)
        saved = self._read(self.settings_path, {})
        if isinstance(saved, dict):
            for k, v in saved.items():
                if k in DEFAULTS and type(v) is type(DEFAULTS[k]):
                    out[k] = v
        return out

    def get_settings(self) -> dict:
        with self.lock:
            out = dict(self.settings)
        used, free = self.usage()
        folder = Path(out["folder"])
        out.update({"used_bytes": used, "free_bytes": free, "folder_ok": self._folder_ok(folder),
                    "ffmpeg": bool(_ffmpeg()), "limits": {k: list(v) for k, v in LIMITS.items()},
                    "recording_now": len(self.captures), "timeshift_now": len(self.shifts)})
        return out

    def update_settings(self, data: dict) -> dict:
        if not isinstance(data, dict):
            raise DvrError("Réglages invalides")
        with self.lock:
            new = dict(self.settings)
            for k, v in data.items():
                if k == "folder":
                    if not isinstance(v, str) or not v.strip() or len(v) > 400:
                        raise DvrError("Dossier invalide")
                    p = Path(v.strip())
                    if not p.is_absolute():
                        raise DvrError("Choisis un dossier complet (ex. D:\\Enregistrements TV)")
                    try:
                        p.mkdir(parents=True, exist_ok=True)
                    except OSError:
                        raise DvrError("Impossible de créer ce dossier")
                    if not self._folder_ok(p):
                        raise DvrError("Ce dossier n’est pas accessible en écriture")
                    new["folder"] = str(p)
                elif k in LIMITS:
                    lo, hi = LIMITS[k]
                    if type(v) is not int or not lo <= v <= hi:
                        raise DvrError(f"Valeur hors limites ({lo} à {hi})")
                    new[k] = v
            moved = new["folder"] != self.settings["folder"]
            self.settings = new
            self._write(self.settings_path, new)
            if moved:
                for cid in list(self.shifts):
                    self._stop_shift(cid)
            self._usage = (0.0, 0, 0)
        return self.get_settings()

    @staticmethod
    def _folder_ok(folder: Path) -> bool:
        try:
            folder.mkdir(parents=True, exist_ok=True)
            probe = folder / f".cv-test-{uuid.uuid4().hex[:8]}"
            probe.write_bytes(b"ok")
            probe.unlink()
            return True
        except OSError:
            return False

    @property
    def folder(self) -> Path:
        return Path(self.settings["folder"])

    def usage(self) -> tuple[int, int]:
        """(octets des enregistrements, octets libres du disque) — recalculé au plus 1×/min."""
        at, used, free = self._usage
        if time.time() - at < 60:
            return used, free
        used = 0
        try:
            for root, _dirs, files in os.walk(self.folder):
                if ".tampon-direct" in root:
                    continue
                for f in files:
                    try:
                        used += os.path.getsize(os.path.join(root, f))
                    except OSError:
                        pass
        except OSError:
            pass
        try:                                  # le disque lui-même (le dossier peut ne pas exister encore)
            probe = self.folder if self.folder.exists() else Path(self.folder.anchor or self.folder)
            free = shutil.disk_usage(probe).free
        except OSError:
            free = -1                         # inconnu : on ne bloque pas là-dessus
        self._usage = (time.time(), used, free)
        return used, free

    # ── Démarrage / boucle ─────────────────────────────────────────────────────────
    def start(self):
        if self._started:
            return
        self._started = True
        self._kill_orphans()
        threading.Thread(target=self._loop, name="cv-dvr", daemon=True).start()

    def _kill_orphans(self):
        """ffmpeg restés d'un serveur arrêté brutalement : ils écriraient en double."""
        try:
            import psutil
            mark = str(self.folder).lower()
            for p in psutil.process_iter(["name", "cmdline"]):
                if (p.info.get("name") or "").lower().startswith("ffmpeg"):
                    line = " ".join(p.info.get("cmdline") or []).lower()
                    if mark and mark in line and ("\\.en-cours\\" in line or "\\.tampon-direct\\" in line):
                        p.kill()
        except Exception:
            pass
        shutil.rmtree(self.folder / ".tampon-direct", ignore_errors=True)

    def _loop(self):
        last_rules = 0.0
        while True:
            try:
                now = time.time()
                if now - last_rules > 600:
                    last_rules = now
                    self._expand_rules()
                self._tick(now)
                self._reap_shifts(now)
            except Exception as exc:
                print(f"[dvr] boucle : {exc}", flush=True)
            time.sleep(10)

    def _tick(self, now: float):
        pre, post = self.settings["pre_minutes"] * 60, self.settings["post_minutes"] * 60
        changed = False
        with self.lock:
            for r in list(self.items.values()):
                st = r.get("status")
                if st == "scheduled" and r["end"] + post <= now:
                    r.update(status="failed", error="Le serveur était arrêté à l’heure de l’émission")
                    changed = True
                elif st == "scheduled" and r["start"] - pre <= now:
                    self._begin(r, r["end"] + post)
                    changed = True
                elif st == "recording" and r["id"] not in self.captures:
                    # serveur redémarré pendant l'enregistrement : on reprend (même playlist)
                    if r["end"] + post > now:
                        self._begin(r, r["end"] + post)
                    else:
                        threading.Thread(target=self._finish, args=(r["id"],), daemon=True).start()
                    changed = True
            # espace : on coupe proprement si le plafond est dépassé
            full = []
            if self.captures:
                used, free = self.usage()
                if used > self.settings["quota_gb"] * 2**30 or 0 <= free < self.settings["keep_free_gb"] * 2**30 // 2:
                    for rid, cap in list(self.captures.items()):
                        self.items[rid]["error"] = "Arrêté : espace d’enregistrement plein"
                        full.append(cap)
        for cap in full:                      # hors verrou : l'arrêt attend ffmpeg
            cap.stop()
        if changed:
            self._save()

    def _work(self, rid: str) -> Path:
        return self.folder / ".en-cours" / rid

    def _begin(self, r: dict, until: float):
        used, free = self.usage()
        if not _ffmpeg():
            r.update(status="failed", error="ffmpeg introuvable sur le serveur")
            return
        if 0 <= free < self.settings["keep_free_gb"] * 2**30:
            r.update(status="failed", error="Disque presque plein")
            return
        if len(self.captures) >= self.settings["max_parallel"]:
            r.update(status="failed", error="Trop d’enregistrements en même temps")
            return
        r.update(status="recording", error="")
        rid = r["id"]
        self.captures[rid] = Capture(r["cid"], self._work(rid), self.resolve, seg=REC_SEG,
                                     until=until, on_end=lambda cap, rid=rid: self._finish(rid))

    def _finish(self, rid: str):
        """Fin d'un enregistrement : un seul .mp4 rangé par émission (sinon on garde les morceaux)."""
        with self.lock:
            r = self.items.get(rid)
            self.captures.pop(rid, None)
            if not r or r.get("status") not in ("recording",):
                return
            r["status"] = "processing"
        self._save()
        work = self._work(rid)
        playlist = work / "index.m3u8"
        data = read_shared(playlist)
        if not data or playlist_segments(data.decode("utf-8", "replace")) == 0:
            with self.lock:
                r.update(status="failed", error=r.get("error") or "Rien n’a pu être enregistré (chaîne indisponible)")
            shutil.rmtree(work, ignore_errors=True)
            self._save()
            return
        if b"#EXT-X-ENDLIST" not in data:
            try:
                with open(playlist, "ab") as fh:
                    fh.write(b"\n#EXT-X-ENDLIST\n")
            except OSError:
                pass
        when = time.strftime("%Y-%m-%d %Hh%M", time.localtime(r["start"]))
        show = _safe_name(r.get("title"))
        target_dir = self.folder / show
        target = target_dir / f"{show} - {when} - {_safe_name(r.get('channel'), 40)}.mp4"
        n = 2
        while target.exists():
            target = target_dir / f"{show} - {when} - {_safe_name(r.get('channel'), 40)} ({n}).mp4"
            n += 1
        ok = False
        try:
            target_dir.mkdir(parents=True, exist_ok=True)
            tmp = target.with_suffix(".part.mp4")
            res = subprocess.run([_ffmpeg(), "-hide_banner", "-loglevel", "error", "-y",
                                  "-allowed_extensions", "ALL", "-i", str(playlist), "-map", "0",
                                  "-c", "copy", "-movflags", "+faststart", str(tmp)],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=3 * 3600)
            if res.returncode == 0 and tmp.exists() and tmp.stat().st_size > 0:
                tmp.replace(target)
                ok = True
            else:
                tmp.unlink(missing_ok=True)
        except Exception:
            ok = False
        with self.lock:
            if ok:
                r.update(status="done", file=str(target), size=target.stat().st_size, kind="mp4")
                shutil.rmtree(work, ignore_errors=True)
            else:
                # on garde les morceaux : lisibles tels quels (HLS)
                size = sum(f.stat().st_size for f in work.glob("*.ts"))
                r.update(status="done", file=str(work), size=size, kind="hls")
            r["finished"] = time.time()
            self._usage = (0.0, 0, 0)
        self._save()

    # ── Règles « toujours enregistrer cette émission » ──────────────────────────────
    def _expand_rules(self):
        now = time.time()
        for rule in list(self.rules.values()):
            try:
                progs = self.programs(rule["cid"], now, now + 76 * 3600) or []
            except Exception:
                continue
            want = rule["title"].casefold().strip()
            for p in progs:
                if (p.get("title") or "").casefold().strip() != want or p["start"] < now - 60:
                    continue
                if self._find(rule["user"], rule["cid"], p["start"]):
                    continue
                try:
                    self.schedule(rule["user"], rule["cid"], p, rule_id=rule["id"], quiet=True)
                except DvrError:
                    break                      # limite atteinte : on réessaiera plus tard

    def _find(self, user, cid, start):
        with self.lock:
            for r in self.items.values():
                if r["user"] == user and r["cid"] == cid and abs(r["start"] - start) < 120 \
                        and r.get("status") != "cancelled":
                    return r
        return None

    # ── API ─────────────────────────────────────────────────────────────────────────
    def _channel_info(self, cid):
        ch = self.channel(cid)
        if not ch:
            raise DvrError("Chaîne introuvable", 404)
        return ch

    def _program_at(self, cid, start, end):
        try:
            for p in self.programs(cid, start - 60, end + 60) or []:
                if abs(p["start"] - start) < 90:
                    return p
        except Exception:
            pass
        return None

    def schedule(self, user, cid, prog: dict, rule_id: str = "", quiet: bool = False) -> dict:
        if not _ffmpeg():
            raise DvrError("L’enregistrement n’est pas disponible sur ce serveur (ffmpeg manquant)", 503)
        ch = self._channel_info(cid)
        try:
            start, end = int(prog["start"]), int(prog["end"])
        except (KeyError, TypeError, ValueError):
            raise DvrError("Heure de l’émission invalide")
        now = time.time()
        if end <= now:
            raise DvrError("Cette émission est déjà terminée")
        if end - start <= 0 or end - start > self.settings["max_hours"] * 3600:
            raise DvrError(f"Durée maximale d’un enregistrement : {self.settings['max_hours']} h")
        if start > now + 8 * 86400:
            raise DvrError("Trop loin dans le temps")
        known = self._program_at(cid, start, end)
        title = ((known or {}).get("title") or prog.get("title") or "").strip()[:200]
        if not title:
            raise DvrError("Émission sans titre")
        existing = self._find(user, cid, start)
        if existing and existing.get("status") in ("scheduled", "recording", "processing", "done"):
            return self.public(existing)
        with self.lock:
            mine = [r for r in self.items.values() if r["user"] == user and r.get("status") in ("scheduled", "recording")]
            if len(mine) >= self.settings["max_per_user"]:
                raise DvrError(f"Limite atteinte : {self.settings['max_per_user']} enregistrements programmés par compte", 409)
            used, _free = self.usage()
            if used >= self.settings["quota_gb"] * 2**30:
                raise DvrError(f"Espace d’enregistrement plein ({self.settings['quota_gb']} Go). Supprime d’anciens enregistrements.", 409)
            pre, post = self.settings["pre_minutes"] * 60, self.settings["post_minutes"] * 60
            busy = {(r["cid"], r["start"]) for r in self.items.values()
                    if r.get("status") in ("scheduled", "recording")
                    and r["start"] - pre < end + post and r["end"] + post > start - pre}
            if (cid, start) not in busy and len(busy) >= self.settings["max_parallel"]:
                raise DvrError(f"Déjà {self.settings['max_parallel']} enregistrements à cette heure-là", 409)
            rid = uuid.uuid4().hex[:16]
            r = {"id": rid, "user": user, "cid": cid, "channel": ch.get("name", ""),
                 "logo": ch.get("logo", ""), "title": title,
                 "description": ((known or {}).get("description") or prog.get("description") or "")[:1200],
                 "image": (known or {}).get("image") or prog.get("image") or "",
                 "start": start, "end": end, "status": "scheduled", "rule": rule_id,
                 "created": now, "error": "", "position": 0}
            self.items[rid] = r
            if start - pre <= now:                     # déjà commencée : on enregistre tout de suite
                self._begin(r, end + post)
        self._save()
        return self.public(r)

    def add_rule(self, user, cid, title) -> dict:
        title = (title or "").strip()[:200]
        if not title:
            raise DvrError("Émission sans titre")
        ch = self._channel_info(cid)
        with self.lock:
            for rule in self.rules.values():
                if rule["user"] == user and rule["cid"] == cid and rule["title"].casefold() == title.casefold():
                    return dict(rule)
            mine = [x for x in self.rules.values() if x["user"] == user]
            if len(mine) >= self.settings["max_rules_per_user"]:
                raise DvrError(f"Limite atteinte : {self.settings['max_rules_per_user']} séries suivies par compte", 409)
            rule = {"id": uuid.uuid4().hex[:12], "user": user, "cid": cid, "channel": ch.get("name", ""),
                    "logo": ch.get("logo", ""), "title": title, "created": time.time()}
            self.rules[rule["id"]] = rule
        self._save()
        threading.Thread(target=self._expand_rules, daemon=True).start()
        return dict(rule)

    def remove_rule(self, user, rule_id, admin=False):
        with self.lock:
            rule = self.rules.get(rule_id)
            if not rule or (rule["user"] != user and not admin):
                raise DvrError("Série introuvable", 404)
            self.rules.pop(rule_id)
            # les épisodes encore à venir de cette série sont annulés
            for r in list(self.items.values()):
                if r.get("rule") == rule_id and r.get("status") == "scheduled":
                    self.items.pop(r["id"])
        self._save()

    def remove(self, user, rid, admin=False) -> str:
        """Programmé : annulé. En cours : arrêté (on garde ce qui est enregistré).
        Terminé / en échec : supprimé (fichier compris)."""
        cap = None
        with self.lock:
            r = self.items.get(rid)
            if not r or (r["user"] != user and not admin):
                raise DvrError("Enregistrement introuvable", 404)
            st = r.get("status")
            if st == "scheduled":
                self.items.pop(rid)
                result = "cancelled"
            elif st == "recording":
                cap = self.captures.get(rid)
                r["error"] = "Arrêté avant la fin"
                result = "stopped"
            elif st == "processing":
                raise DvrError("Finalisation en cours, réessaie dans un instant", 409)
            else:
                self.items.pop(rid)
                result = "deleted"
        if result == "stopped" and cap:
            cap.stop()                        # hors verrou : la fin (mp4) suit toute seule
        if result == "deleted":
            f = r.get("file")
            if f:
                p = Path(f)
                try:
                    if p.is_dir():
                        shutil.rmtree(p, ignore_errors=True)
                    elif p.exists():
                        p.unlink()
                    if p.parent != self.folder and p.parent.exists() and not any(p.parent.iterdir()):
                        p.parent.rmdir()
                except OSError:
                    pass
            shutil.rmtree(self._work(rid), ignore_errors=True)
            self._usage = (0.0, 0, 0)
        self._save()
        return result

    def set_position(self, user, rid, pos):
        with self.lock:
            r = self.items.get(rid)
            if not r or r["user"] != user:
                raise DvrError("Enregistrement introuvable", 404)
            try:
                r["position"] = max(0, int(float(pos)))
            except (TypeError, ValueError):
                raise DvrError("Position invalide")
        self._save()

    def public(self, r: dict) -> dict:
        out = {k: r.get(k) for k in ("id", "cid", "channel", "logo", "title", "description", "image",
                                     "start", "end", "status", "error", "rule", "size", "position", "kind")}
        st = r.get("status")
        if st == "recording" or (st == "done" and r.get("kind") == "hls"):
            out["play"] = f"/api/livetv/rec/{r['id']}/index.m3u8"
        elif st == "done":
            out["play"] = f"/api/livetv/rec/{r['id']}/video.mp4"
        else:
            out["play"] = None
        return out

    def listing(self, user) -> dict:
        with self.lock:
            mine = sorted((r for r in self.items.values() if r["user"] == user), key=lambda r: r["start"])
            rules = [dict(x) for x in self.rules.values() if x["user"] == user]
            busy = sum(1 for r in mine if r.get("status") in ("scheduled", "recording"))
        used, free = self.usage()
        s = self.settings
        return {"recordings": [self.public(r) for r in mine],
                "rules": [{k: v for k, v in x.items() if k != "user"} for x in rules],
                "available": bool(_ffmpeg()) and self._folder_ok(self.folder),
                "limits": {"max_per_user": s["max_per_user"], "scheduled": busy,
                           "max_rules_per_user": s["max_rules_per_user"], "max_hours": s["max_hours"],
                           "max_parallel": s["max_parallel"], "quota_bytes": s["quota_gb"] * 2**30,
                           "used_bytes": used, "free_bytes": free,
                           "timeshift_minutes": s["timeshift_minutes"]}}

    def item(self, rid, user=None, admin=False):
        with self.lock:
            r = self.items.get(rid)
            if not r or (user is not None and r["user"] != user and not admin):
                return None
            return dict(r)

    def rec_folder(self, r) -> Path | None:
        if r.get("status") == "recording":
            return self._work(r["id"])
        if r.get("status") == "done" and r.get("kind") == "hls":
            return Path(r["file"])
        return None

    # ── Retour en arrière dans le direct ──────────────────────────────────────────────
    def shift_folder(self, cid) -> Path:
        safe = re.sub(r"[^A-Za-z0-9_.-]+", "_", cid)[:80]
        return self.folder / ".tampon-direct" / safe

    def timeshift(self, cid, wait: float = 12.0) -> Capture | None:
        """Capture du direct de la chaîne (démarrée au besoin) ; None = pas possible ou pas prête."""
        minutes = self.settings["timeshift_minutes"]
        if not minutes or not _ffmpeg():
            return None
        with self.lock:
            hit = self.shifts.get(cid)
            if hit and not hit[0].wanted:
                hit = None
            if hit:
                self.shifts[cid] = (hit[0], time.time())
                cap = hit[0]
            else:
                if len(self.shifts) >= self.settings["timeshift_max"]:
                    # on libère la chaîne la plus anciennement regardée si elle est inactive
                    oldest = min(self.shifts.items(), key=lambda kv: kv[1][1])
                    if time.time() - oldest[1][1] < 45:
                        return None
                    self._stop_shift(oldest[0])
                _used, free = self.usage()
                if 0 <= free < self.settings["keep_free_gb"] * 2**30:
                    return None
                folder = self.shift_folder(cid)
                shutil.rmtree(folder, ignore_errors=True)
                cap = Capture(cid, folder, self.resolve, window=minutes * 60, seg=TS_SEG)
                self.shifts[cid] = (cap, time.time())
        end = time.time() + wait
        while time.time() < end:
            if cap.segments() >= 2:
                return cap
            if not cap.wanted or (cap.restarts and cap.segments() == 0):
                return None                   # chaîne en panne : on ne fait pas attendre pour rien
            time.sleep(0.4)
        return cap if cap.segments() >= 2 else None

    def touch(self, cid) -> bool:
        with self.lock:
            hit = self.shifts.get(cid)
            if hit:
                self.shifts[cid] = (hit[0], time.time())
            return bool(hit)

    def _stop_shift(self, cid):
        hit = self.shifts.pop(cid, None)
        if hit:
            cap = hit[0]

            def _clean():
                cap.stop(wait=True)
                shutil.rmtree(cap.folder, ignore_errors=True)
            threading.Thread(target=_clean, daemon=True).start()

    def _reap_shifts(self, now):
        with self.lock:
            for cid, (cap, seen) in list(self.shifts.items()):
                if now - seen > TS_IDLE or not cap.wanted:
                    self._stop_shift(cid)

    def shift_playlist(self, cid) -> str | None:
        with self.lock:
            hit = self.shifts.get(cid)
            if hit:
                self.shifts[cid] = (hit[0], time.time())
        if not hit:
            return None
        data = read_shared(hit[0].playlist)
        return data.decode("utf-8", "replace") if data else None

    def segment(self, folder: Path, name: str) -> bytes | None:
        if not _SEG_RE.match(name or ""):
            return None
        return read_shared(folder / name)

    def status(self) -> dict:
        with self.lock:
            return {"recording": [self.public(self.items[r]) for r in self.captures if r in self.items],
                    "timeshift": sorted(self.shifts)}
