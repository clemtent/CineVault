# -*- coding: utf-8 -*-
"""Sous-titres EN DIRECT générés par IA pour la TV en direct (contrat L2).

Comme les sous-titres pour malentendants d'une vraie télé, mais pour n'importe quelle
chaîne : le serveur suit la playlist HLS de la chaîne, télécharge chaque segment dès qu'il
paraît, en extrait le son, le transcrit avec Whisper sur la carte graphique (quelques
dixièmes de seconde pour ~6 s de son) et publie le texte comme une piste de sous-titres
HLS STANDARD :
  /api/livetv/cc/<cid>/subs.m3u8      playlist qui RECOPIE la numérotation (MEDIA-SEQUENCE),
                                      les durées et les discontinuités de la playlist suivie ;
  /api/livetv/cc/<cid>/seg/<n>.vtt    WebVTT d'un segment, calé par
                                      X-TIMESTAMP-MAP=MPEGTS:<pts 90 kHz du segment>.
hls.js (site) et le moteur de l'APK la lisent comme n'importe quelle piste de chaîne.

Les lecteurs jouent 2 à 4 segments DERRIÈRE le direct : le texte est prêt avant l'image.
Une transcription démarre à la 1re demande de la playlist et s'arrête 90 s après la
dernière ; 3 chaînes au plus en même temps. La langue est détectée sur les premières
phrases puis gardée (le texte est dans la langue parlée, comme à la télé).
"""
from __future__ import annotations

import os
import re
import subprocess
import threading
import time
from urllib.parse import quote, urljoin

import requests

import whisper_engine as we

MAX_ACTIVE = 3
IDLE_STOP_S = 90
AHEAD = 5                    # segments transcrits en arrière du direct au démarrage
_UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
       "(KHTML, like Gecko) Chrome/126.0 Safari/537.36")
_ATTR = re.compile(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)')
_capts: dict = {}
_lock = threading.Lock()


def _nw() -> int:
    return subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0


def _ffprobe() -> str:
    ff = we._ffmpeg()
    cand = os.path.join(os.path.dirname(ff), "ffprobe.exe" if os.name == "nt" else "ffprobe")
    return cand if os.path.isfile(cand) else "ffprobe"


def _attrs(line: str) -> dict:
    return {k: v.strip('"') for k, v in _ATTR.findall(line.split(":", 1)[1] if ":" in line else line)}


def available() -> bool:
    return we.available()


class _Captioner:
    def __init__(self, cid: str, src: str, lang_hint: str = ""):
        self.cid, self.src, self.lang_hint = cid, src, lang_hint
        self.media_url = ""
        self.init_url, self.init_data = "", b""
        self.window: list = []          # [(msn, durée, uri absolue, discontinuité ?)]
        self.target = 6
        self.disc_seq = 0
        self.segs: dict = {}            # msn → {"cues": [...] | None, "pts": int | None}
        self.lang = ""
        self.votes: list = []
        self.prompt = ""
        self.priority: list = []
        self.last_access = time.time()
        self.alive = True
        self.error = ""
        self.started = False
        self.cond = threading.Condition()
        self.thread = threading.Thread(target=self._run, name=f"livecc-{cid}", daemon=True)

    # ── playlist suivie ────────────────────────────────────────────────────────
    def resolve(self) -> None:
        r = requests.get(self.src, timeout=12, headers={"User-Agent": _UA})
        r.raise_for_status()
        text, base = r.text, r.url
        if "#EXT-X-STREAM-INF" not in text:
            self.media_url = base
            return
        lines = text.splitlines()
        audio = {}
        for ln in lines:
            if ln.startswith("#EXT-X-MEDIA:") and "TYPE=AUDIO" in ln:
                a = _attrs(ln)
                if a.get("GROUP-ID") and a.get("URI") and (a["GROUP-ID"] not in audio or a.get("DEFAULT") == "YES"):
                    audio[a["GROUP-ID"]] = urljoin(base, a["URI"])
        best = None
        for i, ln in enumerate(lines):
            if ln.startswith("#EXT-X-STREAM-INF"):
                a = _attrs(ln)
                try:
                    bw = int(float(a.get("BANDWIDTH", "0") or 0))
                except ValueError:
                    bw = 0
                uri = next((x.strip() for x in lines[i + 1:] if x.strip() and not x.startswith("#")), "")
                if uri and (best is None or bw < best[0]):
                    best = (bw, urljoin(base, uri), a.get("AUDIO", ""))
        if not best:
            raise RuntimeError("playlist sans variante")
        # Son dans une piste séparée : c'est elle qu'on écoute (même horloge que l'image)
        self.media_url = audio.get(best[2]) or best[1]

    def refresh(self) -> None:
        r = requests.get(self.media_url, timeout=10, headers={"User-Agent": _UA})
        r.raise_for_status()
        base = r.url
        seq, disc_seq, target = 0, 0, self.target
        items, dur, disc = [], None, False
        for raw in r.text.splitlines():
            ln = raw.strip()
            if ln.startswith("#EXT-X-MEDIA-SEQUENCE:"):
                seq = int(float(ln.split(":", 1)[1] or 0))
            elif ln.startswith("#EXT-X-DISCONTINUITY-SEQUENCE:"):
                disc_seq = int(float(ln.split(":", 1)[1] or 0))
            elif ln.startswith("#EXT-X-TARGETDURATION:"):
                target = max(1, int(float(ln.split(":", 1)[1] or 6)))
            elif ln.startswith("#EXT-X-MAP:"):
                u = _attrs(ln).get("URI")
                if u and urljoin(base, u) != self.init_url:
                    self.init_url = urljoin(base, u)
                    try:
                        self.init_data = requests.get(self.init_url, timeout=10,
                                                      headers={"User-Agent": _UA}).content
                    except Exception:
                        self.init_data = b""
            elif ln.startswith("#EXTINF:"):
                try:
                    dur = float(ln[8:].split(",")[0])
                except ValueError:
                    dur = float(target)
            elif ln == "#EXT-X-DISCONTINUITY":
                disc = True
            elif ln and not ln.startswith("#"):
                items.append((seq + len(items), dur or float(target), urljoin(base, ln), disc))
                dur, disc = None, False
        with self.cond:
            self.window, self.target, self.disc_seq = items, target, disc_seq
            for msn, *_ in items:
                self.segs.setdefault(msn, {"cues": None, "pts": None})
            if items:
                first = items[0][0]
                for k in [k for k in self.segs if k < first - 30]:
                    self.segs.pop(k, None)
            self.cond.notify_all()

    # ── travail ────────────────────────────────────────────────────────────────
    def _next(self):
        with self.cond:
            while self.priority:
                m = self.priority.pop(0)
                s = self.segs.get(m)
                if s is not None and s["cues"] is None:
                    return m
            if not self.window:
                return None
            last = self.window[-1][0]
            for msn, *_ in self.window:
                if msn >= last - AHEAD and self.segs.get(msn, {}).get("cues") is None:
                    return msn
        return None

    def _probe_pts(self, data: bytes):
        try:
            r = subprocess.run([_ffprobe(), "-v", "error", "-show_entries", "format=start_time",
                                "-of", "default=nw=1:nk=1", "-i", "pipe:0"],
                               input=data, capture_output=True, timeout=20, creationflags=_nw())
            v = (r.stdout or b"").decode("ascii", "replace").strip().splitlines()
            if v and v[0] not in ("", "N/A"):
                return int(round(float(v[0]) * 90000)) % (1 << 33)
        except Exception:
            pass
        return None

    def _process(self, msn: int) -> None:
        with self.cond:
            item = next((w for w in self.window if w[0] == msn), None)
        if item is None:
            with self.cond:
                self.segs.setdefault(msn, {"cues": None, "pts": None})["cues"] = []
                self.cond.notify_all()
            return
        _m, dur, uri, _d = item
        cues, pts = [], None
        try:
            resp = requests.get(uri, timeout=15, headers={"User-Agent": _UA}, stream=True)
            resp.raise_for_status()
            buf = bytearray()
            for ch in resp.iter_content(256 * 1024):
                buf += ch
                if len(buf) > 40 * 1024 * 1024:
                    break
            data = (self.init_data or b"") + bytes(buf)
            pts = self._probe_pts(data)
            audio = we.decode(None, data=data, timeout=30)
            if len(audio) > 1600:
                segs, lang, prob = we.transcribe(audio, language=self.lang or None,
                                                 prompt=self.prompt or None, beam=3)
                # Langue gardée seulement après 3 segments parlés d'affilée dans la même langue
                # (une pub ou une chanson en anglais au démarrage ne fige plus l'anglais).
                if not self.lang and lang and prob >= 0.7 and segs:
                    self.votes = (self.votes + [lang])[-3:]
                    if len(self.votes) == 3 and len(set(self.votes)) == 1:
                        self.lang = lang
                segs = we.split_long(segs, max_s=5.0)
                for a, b, t in segs:
                    a2, b2 = max(0.0, a), min(float(dur) + 1.0, max(b, a + 0.8))
                    cues.append((a2, b2, t))
                if segs:
                    self.prompt = (self.prompt + " " + " ".join(t for _, _, t in segs))[-220:]
        except Exception as exc:
            self.error = str(exc)[:200]
        with self.cond:
            s = self.segs.setdefault(msn, {"cues": None, "pts": None})
            s["cues"], s["pts"] = cues, pts
            self.cond.notify_all()

    def _run(self) -> None:
        last_refresh = 0.0
        try:
            if not self.media_url:
                self.resolve()
            while self.alive and time.time() - self.last_access < IDLE_STOP_S:
                now = time.time()
                if now - last_refresh >= max(1.5, self.target / 2):
                    try:
                        self.refresh()
                    except Exception as exc:
                        self.error = str(exc)[:200]
                    last_refresh = now
                msn = self._next()
                if msn is None:
                    time.sleep(0.5)
                    continue
                self._process(msn)
        except Exception as exc:
            self.error = str(exc)[:200]
            print(f"[livecc] {self.cid} : {ascii(self.error)[:160]}", flush=True)
        finally:
            self.alive = False
            with _lock:
                if _capts.get(self.cid) is self:
                    _capts.pop(self.cid, None)
            print(f"[livecc] {self.cid} : transcription arretee", flush=True)

    # ── sorties ────────────────────────────────────────────────────────────────
    def playlist(self, tk: str = "") -> str:
        with self.cond:
            items, target, disc_seq = list(self.window), self.target, self.disc_seq
        q = f"?tk={quote(tk)}" if tk else ""
        out = ["#EXTM3U", "#EXT-X-VERSION:3", f"#EXT-X-TARGETDURATION:{target}",
               f"#EXT-X-MEDIA-SEQUENCE:{items[0][0] if items else 0}"]
        if disc_seq:
            out.append(f"#EXT-X-DISCONTINUITY-SEQUENCE:{disc_seq}")
        for msn, dur, _u, disc in items:
            if disc:
                out.append("#EXT-X-DISCONTINUITY")
            out.append(f"#EXTINF:{dur:.3f},")
            out.append(f"/api/livetv/cc/{quote(self.cid)}/seg/{msn}.vtt{q}")
        return "\n".join(out) + "\n"

    def vtt(self, msn: int, wait: float = 4.0) -> str:
        deadline = time.time() + wait
        with self.cond:
            s = self.segs.get(msn)
            if s is not None and s["cues"] is None and msn not in self.priority:
                self.priority.append(msn)          # demandé par un lecteur : en premier
            while s is not None and s["cues"] is None and time.time() < deadline:
                self.cond.wait(max(0.05, deadline - time.time()))
                s = self.segs.get(msn)
            cues = list(s["cues"] or []) if s else []
            pts = s["pts"] if s else None
        head = "WEBVTT\n"
        if pts is not None:
            head += f"X-TIMESTAMP-MAP=MPEGTS:{pts},LOCAL:00:00:00.000\n"
        body = "".join(f"\n{we.vtt_time(a)} --> {we.vtt_time(b)}\n{we.wrap(t)}\n" for a, b, t in cues)
        return head + body


def get(cid: str, src: str, lang_hint: str = "", create: bool = True):
    """Transcription de la chaîne (démarrée au besoin, fenêtre lue tout de suite)."""
    with _lock:
        c = _capts.get(cid)
        if c is not None and c.alive:
            c.last_access = time.time()
            return c
        if not create:
            return None
        if len([x for x in _capts.values() if x.alive]) >= MAX_ACTIVE:
            raise RuntimeError("trop de chaînes sous-titrées en même temps")
        c = _Captioner(cid, src, lang_hint)
        _capts[cid] = c
    try:
        c.resolve()
        c.refresh()
    except Exception as exc:
        with _lock:
            _capts.pop(cid, None)
        raise RuntimeError(f"chaîne illisible : {exc}")
    c.thread.start()
    print(f"[livecc] {cid} : transcription demarree", flush=True)
    return c


def language(cid: str) -> str:
    c = _capts.get(cid)
    return (c.lang if c else "") or ""


def status() -> list:
    with _lock:
        return [{"cid": k, "lang": c.lang, "segments": sum(1 for s in c.segs.values() if s["cues"] is not None),
                 "error": c.error, "idle_s": int(time.time() - c.last_access)} for k, c in _capts.items()]
