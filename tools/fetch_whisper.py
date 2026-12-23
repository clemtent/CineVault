# -*- coding: utf-8 -*-
"""Télécharge (une fois) le modèle de reconnaissance vocale des sous-titres IA :
Whisper « large-v3-turbo » au format faster-whisper (~1,6 Go, Hugging Face
mobiuslabsgmbh/faster-whisper-large-v3-turbo), dans cache/whisper/ du projet.
Puis un essai de chargement sur la carte graphique.

Usage : python tools/fetch_whisper.py"""
import os
import sys
import time

sys.stdout.reconfigure(encoding="utf-8")
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEST = os.path.join(ROOT, "cache", "whisper")
os.makedirs(DEST, exist_ok=True)

from faster_whisper import WhisperModel  # noqa: E402

t0 = time.time()
print("téléchargement / vérification du modèle dans", DEST, flush=True)
m = WhisperModel("large-v3-turbo", device="cuda", compute_type="int8_float16", download_root=DEST)
print(f"modèle chargé sur le GPU en {time.time() - t0:.0f} s", flush=True)
import numpy as np  # noqa: E402

t1 = time.time()
segs, info = m.transcribe(np.zeros(16000 * 5, dtype=np.float32), language="fr", vad_filter=True)
list(segs)
print(f"essai de transcription OK ({time.time() - t1:.2f} s)", flush=True)
total = 0
for dp, dn, fn in os.walk(DEST):
    for f in fn:
        total += os.path.getsize(os.path.join(dp, f))
print(f"taille sur disque : {total / 1e9:.2f} Go")
