# -*- coding: utf-8 -*-
"""Moteur de reconnaissance vocale PARTAGÉ des sous-titres IA (contrats L2 et A1).

Whisper « large-v3-turbo » (faster-whisper, CTranslate2) sur la carte graphique, chargé à
la première demande puis libéré après 10 min sans travail (la mémoire vidéo sert aussi
aux transcodages NVENC). Le modèle est dans cache/whisper/ (tools/fetch_whisper.py) :
aucun téléchargement n'est fait ici (local_files_only).

- transcribe(audio) : audio float32 mono 16 kHz → [(début s, fin s, texte)], langue.
- decode(source, start, duration) : ffmpeg → audio float32 mono 16 kHz (fichier, URL ou
  octets d'un segment HLS).
- Au plus 2 transcriptions à la fois (le GPU les enchaîne en quelques dixièmes de seconde).
"""
from __future__ import annotations

import os
import shutil
import subprocess
import threading
import time

ROOT = os.path.dirname(os.path.abspath(__file__))
MODEL_NAME = "large-v3-turbo"
MODEL_DIR = os.path.join(ROOT, "cache", "whisper")
IDLE_UNLOAD_S = 600

_lock = threading.Lock()
_sem = threading.BoundedSemaphore(2)
_state = {"model": None, "device": "", "last": 0.0, "janitor": None, "error": ""}
_avail_cache = [None, 0.0]


def _nw() -> int:
    return subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0


def _ffmpeg() -> str:
    for c in (os.environ.get("CV_FFMPEG") or "", r"C:\ffmpeg\bin\ffmpeg.exe"):
        if c and os.path.isfile(c):
            return c
    return shutil.which("ffmpeg") or "ffmpeg"


def available() -> bool:
    """Le modèle est présent sur le disque et faster-whisper importable (mis en cache 60 s)."""
    now = time.time()
    if _avail_cache[0] is not None and now - _avail_cache[1] < 60:
        return _avail_cache[0]
    ok = False
    try:
        import importlib.util
        if importlib.util.find_spec("faster_whisper") is not None and os.path.isdir(MODEL_DIR):
            for dp, dn, fn in os.walk(MODEL_DIR):
                if "model.bin" in fn:
                    ok = True
                    break
    except Exception:
        ok = False
    _avail_cache[0], _avail_cache[1] = ok, now
    return ok


def _janitor() -> None:
    while True:
        time.sleep(60)
        with _lock:
            m = _state["model"]
            if m is not None and time.time() - _state["last"] > IDLE_UNLOAD_S:
                _state["model"] = None
                del m
                try:
                    import gc
                    gc.collect()
                except Exception:
                    pass
                print("[ia-sous-titres] modele libere (inactif)", flush=True)


def _get_model():
    with _lock:
        if _state["model"] is None:
            from faster_whisper import WhisperModel
            t0 = time.time()
            try:
                _state["model"] = WhisperModel(MODEL_NAME, device="cuda", compute_type="int8_float16",
                                               download_root=MODEL_DIR, local_files_only=True, num_workers=2)
                _state["device"] = "cuda"
            except Exception as exc:
                # Pas de GPU utilisable : processeur (plus lent, mais ça marche)
                _state["error"] = str(exc)[:200]
                _state["model"] = WhisperModel(MODEL_NAME, device="cpu", compute_type="int8",
                                               download_root=MODEL_DIR, local_files_only=True,
                                               cpu_threads=max(2, (os.cpu_count() or 4) // 2))
                _state["device"] = "cpu"
            print(f"[ia-sous-titres] modele charge ({_state['device']}) en {time.time() - t0:.0f} s", flush=True)
            if _state["janitor"] is None:
                t = threading.Thread(target=_janitor, name="whisper-janitor", daemon=True)
                _state["janitor"] = t
                t.start()
        _state["last"] = time.time()
        return _state["model"]


def status() -> dict:
    return {"available": available(), "loaded": _state["model"] is not None,
            "device": _state["device"], "model": MODEL_NAME}


def transcribe(audio, language: str | None = None, prompt: str | None = None,
               vad: bool = True, beam: int = 5, multilingual: bool = False) -> tuple:
    """→ ([(début, fin, texte)], langue détectée, probabilité).
    `multilingual` : langue redétectée à chaque passage de 30 s (film avec une chanson en
    anglais au générique : le reste reste transcrit en français)."""
    with _sem:
        m = _get_model()
        kw = {"multilingual": True} if (multilingual and not language) else {}
        segs, info = m.transcribe(
            audio, language=language, task="transcribe", beam_size=beam,
            vad_filter=vad, vad_parameters={"min_silence_duration_ms": 400},
            initial_prompt=prompt or None, condition_on_previous_text=False,
            no_speech_threshold=0.6, temperature=0.0, **kw)
        out = []
        for s in segs:
            t = (s.text or "").strip()
            if t and not _hallucination(t):
                out.append((float(s.start), float(s.end), t))
    _state["last"] = time.time()
    return out, getattr(info, "language", "") or "", float(getattr(info, "language_probability", 0) or 0)


# Phrases fantômes typiques de Whisper sur du silence / de la musique
_GHOSTS = ("sous-titrage", "sous-titres réalisés", "amara.org", "merci d'avoir regardé",
           "thanks for watching", "subtitles by", "sous-titres par", "abonnez-vous")


def _hallucination(t: str) -> bool:
    low = t.lower()
    return any(g in low for g in _GHOSTS) or len(set(low.replace(" ", ""))) <= 2


def decode(source, start: float | None = None, duration: float | None = None,
           data: bytes | None = None, timeout: float = 120, audio_index: int | None = None):
    """Audio → numpy float32 mono 16 kHz. `source` = chemin / URL, ou `data` = octets (segment).
    `audio_index` : n° de la piste audio (0:a:N) — celle que le lecteur fait entendre."""
    import numpy as np
    cmd = [_ffmpeg(), "-hide_banner", "-nostdin", "-loglevel", "error"]
    if start is not None and start > 0:
        cmd += ["-ss", f"{start:.3f}"]
    if duration is not None:
        cmd += ["-t", f"{duration:.3f}"]
    cmd += ["-i", "pipe:0" if data is not None else str(source)]
    if audio_index is not None and audio_index >= 0:
        cmd += ["-map", f"0:a:{int(audio_index)}"]
    cmd += ["-vn", "-sn", "-dn", "-ac", "1", "-ar", "16000", "-f", "f32le", "pipe:1"]
    r = subprocess.run(cmd, input=data, capture_output=True, timeout=timeout, creationflags=_nw())
    if r.returncode != 0 and not r.stdout:
        raise RuntimeError((r.stderr or b"").decode("utf-8", "replace").strip()[-200:] or "ffmpeg")
    return np.frombuffer(r.stdout, dtype=np.float32).copy()


_LANG3 = {"fre": "fr", "fra": "fr", "eng": "en", "spa": "es", "ger": "de", "deu": "de", "ita": "it",
          "por": "pt", "jpn": "ja", "kor": "ko", "chi": "zh", "zho": "zh", "rus": "ru", "ara": "ar",
          "dut": "nl", "nld": "nl", "pol": "pl", "tur": "tr", "swe": "sv", "hin": "hi"}


def lang2(code: str) -> str:
    """Code langue d'une piste (« fre », « fra », « fr-FR ») → code Whisper (« fr ») ; '' inconnu."""
    c = (code or "").strip().lower().replace("_", "-").split("-")[0]
    if not c or c in ("und", "unk", "mis", "mul", "zxx"):
        return ""
    return _LANG3.get(c, c if len(c) == 2 else "")


def vtt_time(t: float) -> str:
    t = max(0.0, t)
    h, rem = divmod(t, 3600)
    m, s = divmod(rem, 60)
    return f"{int(h):02d}:{int(m):02d}:{s:06.3f}"


def wrap(text: str, width: int = 42) -> str:
    """Réplique sur 2 lignes au plus, coupées au mot (comme des sous-titres de télé)."""
    words, lines, cur = text.split(), [], ""
    for w in words:
        if cur and len(cur) + 1 + len(w) > width and len(lines) < 1:
            lines.append(cur)
            cur = w
        else:
            cur = f"{cur} {w}".strip()
    if cur:
        lines.append(cur)
    return "\n".join(lines)


def split_long(segs: list, max_s: float = 6.0, max_chars: int = 84) -> list:
    """Découpe les répliques trop longues (Whisper rend parfois 15 s d'un bloc) en morceaux
    lisibles, au prorata du texte."""
    out = []
    for a, b, t in segs:
        if b - a <= max_s and len(t) <= max_chars:
            out.append((a, b, t))
            continue
        words = t.split()
        n = max(2, int(max(len(t) / max_chars, (b - a) / max_s) + 0.999))
        per = max(1, len(words) // n)
        chunks = [" ".join(words[i:i + per]) for i in range(0, len(words), per)]
        dur = (b - a) / max(1, len(chunks))
        for i, c in enumerate(chunks):
            out.append((a + i * dur, a + (i + 1) * dur, c))
    return out
