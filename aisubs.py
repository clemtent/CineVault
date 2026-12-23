# -*- coding: utf-8 -*-
"""Sous-titres de films / séries GÉNÉRÉS PAR IA (contrat A1).

Pour un fichier sans sous-titres (ou quand on veut une transcription) : le son est lu par
tranches de 5 min (ffmpeg, directement dans le fichier du partage), transcrit par Whisper
sur la carte graphique, et la piste WebVTT grandit au fil de l'eau :
- la génération COMMENCE là où l'on regarde (paramètre t), va jusqu'à la fin, puis reprend
  depuis le début ;
- /api/subtitle/ai répond 202 + les répliques déjà prêtes (X-Subtitle-Upto = secondes de
  film traitées), puis 200 quand tout est fait — exactement comme l'extraction d'une piste
  intégrée : le site et l'APK savent déjà afficher une piste qui se remplit ;
- résultat gardé dans cache/aisubs/<empreinte>.vtt (+ .json de progression : une
  génération interrompue reprend où elle en était).
Un film à la fois (la carte graphique sert aussi aux sous-titres en direct).
"""
from __future__ import annotations

import hashlib
import json
import os
import threading
import time

import whisper_engine as we

ROOT = os.path.dirname(os.path.abspath(__file__))
DIR = os.path.join(ROOT, "cache", "aisubs")
CHUNK = 300.0
OVERLAP = 2.0
IDLE_STOP_S = 15 * 60          # plus personne ne le demande depuis 15 min : on s'arrête

_lock = threading.Lock()
_jobs: dict = {}
_gpu = threading.BoundedSemaphore(1)


def key_for(path: str, sig) -> str:
    return hashlib.md5(f"{path}|{sig[0]}|{sig[1]}".encode("utf-8")).hexdigest()


def final_path(key: str) -> str:
    return os.path.join(DIR, f"{key}.vtt")


def _state_path(key: str) -> str:
    return os.path.join(DIR, f"{key}.json")


def vtt_text(cues: list) -> str:
    out = ["WEBVTT", ""]
    for a, b, t in sorted(cues):
        out.append(f"{we.vtt_time(a)} --> {we.vtt_time(b)}")
        out.append(we.wrap(t))
        out.append("")
    return "\n".join(out) + "\n"


def _load_state(key: str) -> dict:
    try:
        with open(_state_path(key), encoding="utf-8") as f:
            d = json.load(f)
        return {"cues": [tuple(c) for c in d.get("cues", [])], "done": set(d.get("done", [])),
                "lang": d.get("lang", "")}
    except Exception:
        return {"cues": [], "done": set(), "lang": ""}


def _save_state(job: dict) -> None:
    tmp = _state_path(job["key"]) + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump({"cues": job["cues"], "done": sorted(job["done"]), "lang": job["lang"]}, f,
                  ensure_ascii=False)
    os.replace(tmp, _state_path(job["key"]))


def request(path: str, sig, duration: float, t: float = 0.0, lang: str = "",
            audio_index: int | None = None) -> dict:
    """La génération de ce fichier (démarrée au besoin) : {key, cues, processed, total, done…}.
    `lang` = langue DÉCLARÉE de la piste audio jouée (« fr »), sinon détection par passage."""
    os.makedirs(DIR, exist_ok=True)
    key = key_for(path, sig)
    with _lock:
        job = _jobs.get(key)
        if job is None:
            st = _load_state(key)
            job = {"key": key, "path": path, "total": max(0.0, float(duration or 0)),
                   "cues": st["cues"], "done": st["done"], "lang": lang or "",
                   "audio": audio_index,
                   "start": max(0.0, float(t or 0)), "finished": False, "error": "",
                   "last_access": time.time(), "ev": threading.Event(), "running": False}
            _jobs[key] = job
        job["last_access"] = time.time()
        if not job["running"] and not job["finished"]:
            job["running"] = True
            threading.Thread(target=_run, args=(job,), name=f"aisubs-{key[:8]}", daemon=True).start()
        return job


def processed_seconds(job: dict) -> float:
    return min(job["total"] or 1e9, len(job["done"]) * CHUNK)


def _order(job: dict) -> list:
    total = job["total"] or CHUNK
    n = max(1, int((total + CHUNK - 1) // CHUNK))
    first = min(n - 1, int(job["start"] // CHUNK))
    return list(range(first, n)) + list(range(0, first))


def _run(job: dict) -> None:
    try:
        with _gpu:
            for idx in _order(job):
                if idx in job["done"]:
                    continue
                if time.time() - job["last_access"] > IDLE_STOP_S:
                    return                                    # reprise à la prochaine demande
                start = idx * CHUNK
                audio = we.decode(job["path"], start=start, duration=CHUNK + OVERLAP, timeout=300,
                                  audio_index=job.get("audio"))
                cues = []
                if len(audio) > 1600:
                    # Langue DÉCLARÉE de la piste : imposée. Inconnue : redétectée à chaque passage
                    # de 30 s (une chanson anglaise au générique ne fait plus tout passer en anglais).
                    segs, lang, prob = we.transcribe(audio, language=job["lang"] or None,
                                                     multilingual=not job["lang"])
                    for a, b, t in we.split_long(segs):
                        if a >= CHUNK:                        # la marge appartient à la tranche suivante
                            continue
                        cues.append((round(start + a, 3), round(start + min(b, CHUNK + OVERLAP), 3), t))
                with _lock:
                    job["cues"] = sorted(job["cues"] + cues)
                    job["done"].add(idx)
                _save_state(job)
                job["ev"].set()
        n = max(1, int(((job["total"] or CHUNK) + CHUNK - 1) // CHUNK))
        if len(job["done"]) >= n:
            tmp = final_path(job["key"]) + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                f.write(vtt_text(job["cues"]))
            os.replace(tmp, final_path(job["key"]))
            job["finished"] = True
            try:
                os.remove(_state_path(job["key"]))
            except OSError:
                pass
            print(f"[ia-sous-titres] termine : {len(job['cues'])} repliques ({job['lang'] or '?'})", flush=True)
    except Exception as exc:
        job["error"] = str(exc)[:200]
        print(f"[ia-sous-titres] echec : {ascii(job['error'])[:160]}", flush=True)
    finally:
        job["running"] = False
        job["ev"].set()
        with _lock:
            if job.get("finished") or job.get("error"):
                _jobs.pop(job["key"], None)
