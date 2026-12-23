"""Analyse audio légère (numpy + ffmpeg) : tempo, punch, graves, brillance, régularité du rythme.

Pourquoi : 75 % de la bibliothèque n'a ni BPM ni genre fiable, donc « soirée » ou « détente » ne
reposaient que sur des mots du titre. On mesure ici le SON lui-même, sur 40 s au milieu du titre
(décodé en mono 11 kHz : ~0,3 s par titre). Les valeurs brutes sont stockées ; l'énergie finale est
calculée par rang centile sur toute la bibliothèque (voir music._audio_energy_scores), ce qui évite
tout seuil arbitraire.
Aucun import du serveur : utilisable seul, testable seul.
"""
import subprocess
import sys

import numpy as np

SR = 11025
WIN = 1024
HOP = 256
CLIP_S = 40


def _decode(ffmpeg, path, start, seconds=CLIP_S, timeout=30):
    flags = 0
    if sys.platform == "win32":
        flags = subprocess.CREATE_NO_WINDOW | getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0)
    cmd = [ffmpeg, "-v", "error", "-nostdin", "-ss", f"{max(0.0, start):.2f}", "-t", str(seconds), "-i", str(path),
           "-vn", "-sn", "-dn", "-ac", "1", "-ar", str(SR), "-f", "f32le", "pipe:1"]
    r = subprocess.run(cmd, capture_output=True, timeout=timeout, creationflags=flags)
    if r.returncode != 0 or len(r.stdout) < SR * 4 * 8:
        return None
    return np.frombuffer(r.stdout, dtype="<f4")


def analyze_samples(x):
    """x : mono float32 à SR Hz. Renvoie un dict de mesures brutes, ou None si le son est inexploitable."""
    if x is None or len(x) < SR * 8:
        return None
    x = x - float(np.mean(x))
    rms = float(np.sqrt(np.mean(x * x)))
    if rms < 1e-4:
        return None                                   # silence / titre vide
    n = 1 + (len(x) - WIN) // HOP
    if n < 100:
        return None
    idx = np.arange(WIN)[None, :] + HOP * np.arange(n)[:, None]
    frames = x[idx] * np.hanning(WIN)[None, :]
    mag = np.abs(np.fft.rfft(frames, axis=1)).astype(np.float32)
    freqs = np.fft.rfftfreq(WIN, 1.0 / SR)
    total = mag.sum(axis=1) + 1e-9
    centroid = float(np.mean((mag * freqs[None, :]).sum(axis=1) / total) / (SR / 2))
    bass = float(np.mean(mag[:, freqs < 150].sum(axis=1) / total))
    # Flux spectral compressé (log) = « densité d'attaques » : les titres rythmés/puissants en ont plus.
    lm = np.log1p(mag * 8.0)
    flux = np.maximum(0.0, lm[1:] - lm[:-1]).sum(axis=1)
    flux_mean = float(np.mean(flux))
    # Tempo : autocorrélation de l'enveloppe d'attaques, lags 60-190 BPM.
    env = flux - np.mean(flux)
    fps = SR / HOP
    ac = np.correlate(env, env, mode="full")[len(env) - 1:]
    ac = ac / (ac[0] + 1e-9)
    lo, hi = int(fps * 60 / 190), int(fps * 60 / 60)
    seg = ac[lo:hi + 1]
    if len(seg) < 4:
        return None
    best = lo + int(np.argmax(seg))
    strength = float(ac[best])
    bpm = 60.0 * fps / best
    while bpm < 78:
        bpm *= 2
    while bpm > 172:
        bpm /= 2
    loud_db = 20.0 * np.log10(rms)
    # Dynamique : un titre « écrasé » (très fort en permanence) pousse plus qu'un titre aéré.
    peak = float(np.percentile(np.abs(x), 99.5))
    crest = float(peak / rms)
    return dict(bpm=float(bpm), beat=float(max(0.0, min(1.0, strength))), flux=flux_mean, loud=float(loud_db),
                bass=bass, bright=centroid, crest=crest)


def analyze_file(ffmpeg, path, duration=None, timeout=30):
    """Décode ~40 s au milieu du titre (hors intro/outro) puis mesure. None en cas d'échec."""
    d = float(duration or 0)
    start = 0.0 if d <= CLIP_S + 10 else max(0.0, min(d * 0.4 - CLIP_S / 2, d - CLIP_S - 5))
    try:
        return analyze_samples(_decode(ffmpeg, path, start, CLIP_S, timeout))
    except Exception:
        return None
