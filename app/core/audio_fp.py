"""Empreinte audio pour la détection de générique commun entre épisodes.

NUMPY PUR — scipy n'est PAS dans le venv du projet (seulement dans le python
système). Tout le pipeline (STFT, corrélation croisée) est fait avec np.fft +
stride_tricks.

Principe (façon Chromaprint / Haitsma-Kalker), VALIDÉ sur la vraie bibliothèque :
- 8 kHz mono, 20 trames/s (résolution 50 ms).
- 16 bandes de fréquence log (100-3800 Hz).
- DOUBLE DÉRIVÉE (temps × fréquence) → un bit par (bande, trame). C'est le point
  crucial : une empreinte spectrale BRUTE a ~0,48 de similarité entre deux séries
  SANS RAPPORT (la pente commune de la parole/musique) → faux positifs garantis.
  La double dérivée annule cette pente : base 0,50 exactement, générique 0,78-0,92.
- Comparaison = % de bits identiques (distance de Hamming) à chaque décalage.

Mesuré : décodage ~100× le temps réel, matching 2×5 min ≈ 20 ms.
"""
from __future__ import annotations

from app.core import hidden_subprocess as subprocess
import zlib
import numpy as np

# Binaires — surchargés par le worker avec les chemins du serveur.
FFMPEG  = "ffmpeg"
FFPROBE = "ffprobe"

# Version de l'empreinte : à INCRÉMENTER si le format des bits change (invalide le
# cache d'empreintes). v2 = ajout du bit de validité (anti-silence).
FP_VERSION = 2

SR    = 8000          # 8 kHz mono : suffit pour une empreinte d'enveloppe spectrale
FPS   = 20            # 20 trames/s → 50 ms
NFFT  = 512
HOP   = SR // FPS     # 400 échantillons
BANDS = 17            # → 16 bits après dérivée en fréquence
# Une trame est « valide » si le son VARIE entre les deux images qui la composent.
# Sans ça, un silence numérique (ou un bourdon parfaitement constant) donne une
# empreinte tout-à-zéro → deux épisodes SANS RAPPORT « matchent » à 0,99 sur leur
# silence commun (fréquent sur les rips : noir/silence en tête ou en fin). Ce seuil
# est en unités log : un vrai contenu varie bien plus, un silence ~0.
_VALID_FLOOR = 0.02
_VALID_BIT   = np.uint32(1) << 16
_BAND_EDGES = np.logspace(np.log10(100), np.log10(3800), BANDS + 1)
_HANN = np.hanning(NFFT).astype(np.float32)
_FREQS = np.fft.rfftfreq(NFFT, 1.0 / SR)
_BAND_IDX = [int(np.searchsorted(_FREQS, e)) for e in _BAND_EDGES]

# Table de popcount sur un octet (matching Hamming vectorisé, sans dépendance).
_POP8 = np.array([bin(i).count("1") for i in range(256)], dtype=np.uint8)


# ── Décodage ────────────────────────────────────────────────────────────────
def decode_audio(path: str, dur: float, ss: float = 0.0) -> np.ndarray:
    """Décode une fenêtre audio en PCM float32 mono 8 kHz via ffmpeg.
    Lève sur échec (ffmpeg absent, fichier illisible, partage tombé) : l'appelant
    doit distinguer « analysé, rien » de « échec » (sinon re-analyse impossible)."""
    proc = subprocess.run(
        [FFMPEG, "-hide_banner", "-loglevel", "error",
         "-ss", str(ss), "-t", str(dur), "-i", path,
         "-vn", "-ac", "1", "-ar", str(SR), "-f", "f32le", "-"],
        capture_output=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"ffmpeg rc={proc.returncode}: {proc.stderr[:200]!r}")
    return np.frombuffer(proc.stdout, dtype=np.float32)


def decode_audio_tail(path: str, dur: float, total: float) -> tuple[np.ndarray, float]:
    """Décode les `dur` dernières secondes. Renvoie (samples, offset_debut_fenetre)
    pour pouvoir reconvertir les positions en secondes absolues dans l'épisode."""
    ss = max(0.0, total - dur)
    return decode_audio(path, dur, ss=ss), ss


def probe_duration(path: str) -> float:
    """Durée totale du fichier en secondes (en-tête uniquement, rapide).
    0.0 si illisible."""
    proc = subprocess.run(
        [FFPROBE, "-v", "error", "-show_entries", "format=duration",
         "-of", "default=noprint_wrappers=1:nokey=1", path],
        capture_output=True, text=True, encoding="utf-8", errors="replace",
    )
    try:
        return float(proc.stdout.strip())
    except (ValueError, AttributeError):
        return 0.0


# ── Empreinte ───────────────────────────────────────────────────────────────
def _stft_mag(a: np.ndarray) -> np.ndarray:
    """Spectrogramme (magnitude) en numpy pur → (n_bandes=16 non, ici renvoie
    la matrice bandes×trames après regroupement). STFT via stride_tricks."""
    if a.size < NFFT:
        return np.zeros((BANDS, 0), dtype=np.float32)
    n_frames = 1 + (a.size - NFFT) // HOP
    # Fenêtres glissantes sans copie (puis * hann force la copie).
    frames = np.lib.stride_tricks.as_strided(
        a, shape=(n_frames, NFFT),
        strides=(a.strides[0] * HOP, a.strides[0]),
        writeable=False,
    ) * _HANN
    spec = np.abs(np.fft.rfft(frames, axis=1))          # (n_frames, NFFT/2+1)
    # Regroupement en bandes log.
    bands = np.empty((BANDS, n_frames), dtype=np.float32)
    for i in range(BANDS):
        lo, hi = _BAND_IDX[i], max(_BAND_IDX[i + 1], _BAND_IDX[i] + 1)
        bands[i] = spec[:, lo:hi].mean(axis=1)
    return bands


def fingerprint(samples: np.ndarray) -> np.ndarray:
    """PCM → empreinte : un uint32 par trame (bits 0-15 = signature, bit 16 = validité).
    Vide si l'audio est trop court."""
    B = _stft_mag(samples)
    if B.shape[1] < 3:
        return np.zeros(0, dtype=np.uint32)
    B = np.log1p(B * 1000.0)
    D = np.diff(B, axis=1)          # dérivée temporelle → annule le niveau
    D2 = np.diff(D, axis=0)         # dérivée fréquentielle → annule la pente (16 lignes)
    bits = (D2 > 0).astype(np.uint32)                       # (16, n_frames-1)
    weights = (np.uint32(1) << np.arange(bits.shape[0], dtype=np.uint32))[:, None]
    fp = (bits * weights).sum(axis=0).astype(np.uint32)     # (n_frames-1,)
    # bit de validité : y a-t-il eu une VRAIE variation temporelle sur cette trame ?
    valid = np.abs(D).max(axis=0) > _VALID_FLOOR
    fp |= valid.astype(np.uint32) * _VALID_BIT
    return fp


# ── Stockage (zlib) ─────────────────────────────────────────────────────────
def pack(fp: np.ndarray) -> bytes:
    return zlib.compress(fp.astype("<u4").tobytes(), 6)


def unpack(blob: bytes) -> np.ndarray:
    return np.frombuffer(zlib.decompress(blob), dtype="<u4")


# ── Comparaison (Hamming) ───────────────────────────────────────────────────
def _popcount(x: np.ndarray) -> np.ndarray:
    x = x.astype(np.uint32)
    return (_POP8[x & 0xFF] + _POP8[(x >> 8) & 0xFF] +
            _POP8[(x >> 16) & 0xFF] + _POP8[(x >> 24) & 0xFF])


def _match_curve(f1: np.ndarray, f2: np.ndarray, lag: int) -> np.ndarray | None:
    """Fraction de bits identiques trame par trame, au décalage `lag`.
    1.0 = identique, ~0.5 = sans rapport. Les trames NON VALIDES (silence des deux
    côtés) sont neutralisées à 0.5 → un silence commun ne crée jamais de match."""
    if lag >= 0:
        a, b = f1[lag:], f2[:f1.size - lag]
    else:
        a, b = f1[:f2.size + lag], f2[-lag:]
    L = min(a.size, b.size)
    if L < FPS:
        return None
    a, b = a[:L], b[:L]
    sim = 1.0 - _popcount(np.bitwise_xor(a, b) & 0xFFFF) / 16.0   # signature = bits 0-15
    both_valid = ((a >> 16) & 1) & ((b >> 16) & 1)
    return np.where(both_valid == 1, sim, 0.5)


def _top_lags(f1: np.ndarray, f2: np.ndarray, topk: int = 6) -> list[int]:
    """Meilleurs décalages via corrélation croisée FFT des bits en ±1."""
    def expand(f):
        bits = ((f[:, None] >> np.arange(16)) & 1).astype(np.float32) * 2.0 - 1.0
        v = ((f >> 16) & 1).astype(np.float32)     # trames invalides → 0 (n'alignent rien)
        return bits * v[:, None]
    A, B = expand(f1), expand(f2)
    N = 1 << (f1.size + f2.size - 1).bit_length()
    corr = np.zeros(N)
    for k in range(16):
        corr += np.fft.irfft(np.fft.rfft(A[:, k], N) * np.fft.rfft(B[::-1, k], N), N)
    corr = corr[:f1.size + f2.size - 1]
    out, seen = [], []
    for i in np.argsort(corr)[::-1]:
        lag = int(i) - (f2.size - 1)
        if any(abs(lag - s) < FPS for s in seen):
            continue
        seen.append(lag)
        out.append(lag)
        if len(out) >= topk:
            break
    return out


def common_segments(f1: np.ndarray, f2: np.ndarray,
                    thr: float = 0.72, min_s: float = 10.0) -> list[dict]:
    """Tous les segments communs entre deux empreintes.
    Renvoie une liste de {ep1:(s,e), ep2:(s,e), dur, score} en SECONDES relatives
    au début de chaque fenêtre analysée."""
    out = []
    if f1.size < FPS or f2.size < FPS:
        return out
    win = FPS                                   # lissage 1 s
    for lag in _top_lags(f1, f2):
        cv = _match_curve(f1, f2, lag)
        if cv is None or cv.size < win:
            continue
        sm = np.convolve(cv, np.ones(win) / win, mode="same")
        good = sm > thr
        run = st = 0
        def emit(s, e):
            o1, o2 = max(lag, 0), max(-lag, 0)
            out.append({
                "ep1": (round((s + o1) / FPS, 2), round((e + o1) / FPS, 2)),
                "ep2": (round((s + o2) / FPS, 2), round((e + o2) / FPS, 2)),
                "dur": round((e - s) / FPS, 2),
                "score": float(sm[s:e].mean()),
            })
        for i, g in enumerate(good):
            if g:
                if run == 0:
                    st = i
                run += 1
            else:
                if run >= min_s * FPS:
                    emit(st, i)
                run = 0
        if run >= min_s * FPS:
            emit(st, good.size)
    return out
