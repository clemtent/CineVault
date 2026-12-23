"""Analyse d'une SAISON : détecte le générique de début (intro), le générique de
fin (credits) et l'éventuelle scène post-générique, par empreinte audio croisée
entre les épisodes.

Le moteur (app/core/audio_fp.py) est validé sur la vraie bibliothèque : ~75 % des
épisodes des séries à générique récurrent, 0 faux positif sur les contrôles
négatifs. Les séries SANS générique récurrent (Fallout, The Witcher…) ne matchent
pas — c'est le comportement voulu : rien à sauter, donc pas de bouton.

Règle : un segment n'est retenu que s'il est CORROBORÉ par au moins `min_votes`
autres épisodes de la saison (une seule paire ne suffit pas → anti-faux-positif).
"""
from __future__ import annotations

import numpy as np

from . import audio_fp as A

HEAD_WIN   = 300.0     # on cherche l'intro dans les 5 premières minutes
TAIL_WIN   = 300.0     # et le générique de fin dans les 5 dernières
MIN_VOTES  = 2         # nb d'épisodes qui doivent être d'accord
MIN_INTRO  = 10.0      # durée minimale d'un générique crédible (s)
POST_MIN   = 15.0      # candidat après le générique, pas une scène confirmée


def _win_key(window: str) -> str:
    """Nom de fenêtre versionné : un changement de format d'empreinte (FP_VERSION)
    invalide automatiquement le cache (l'ancienne clé n'est plus lue)."""
    return f"{window}{A.FP_VERSION}"


# ── Empreintes (avec cache DB) ───────────────────────────────────────────────
def _load_or_make_fp(sdb, path: str, window: str, file_size: int, before_decode=None):
    """Renvoie (fp:np.uint32, total_dur, win_offset). Lève si illisible.
    Décode UNE fois puis persiste : tout recalcul ultérieur est gratuit.
    `before_decode()` (optionnel) est appelé AVANT un décodage réel (cache manquant)
    pour laisser le worker mettre l'analyse en pause si quelqu'un regarde un film."""
    wk = _win_key(window)
    row = sdb.get_fp(path, wk, file_size=file_size)
    if row:
        return A.unpack(row["fp"]), row["total_dur"], row["win_offset"]
    if before_decode:
        before_decode()
    if window == "head":
        samples = A.decode_audio(path, HEAD_WIN, ss=0.0)
        total   = A.probe_duration(path)
        offset  = 0.0
    else:
        total = A.probe_duration(path)
        if total <= 0:
            raise RuntimeError("durée inconnue")
        samples, offset = A.decode_audio_tail(path, TAIL_WIN, total)
    fp = A.fingerprint(samples)
    sdb.put_fp(path, wk, A.pack(fp), total_dur=total,
               win_offset=offset, file_size=file_size)
    return fp, total, offset


def _confidence(mean_score: float, votes: int) -> float:
    """Confiance publiée : le score de Hamming, avec un petit bonus par vote
    concordant supplémentaire. Le GATE de segments_db décide de l'affichage."""
    return round(min(0.97, mean_score + 0.02 * (votes - MIN_VOTES)), 3)


def _vote(fps: dict, is_tail: bool, thr: float = 0.72):
    """Pour chaque épisode, agrège les segments communs concordants → (start, end,
    confidence, votes) en secondes RELATIVES à la fenêtre analysée."""
    votes = {k: [] for k in fps}
    ks = sorted(fps)
    for i, a in enumerate(ks):
        for b in ks[i + 1:]:
            for s in A.common_segments(fps[a], fps[b], thr=thr, min_s=MIN_INTRO):
                if not is_tail and (s["ep1"][0] > 240 or s["ep2"][0] > 240):
                    continue                       # l'intro est en début d'épisode
                votes[a].append((s["ep1"][0], s["ep1"][1], s["score"], b))
                votes[b].append((s["ep2"][0], s["ep2"][1], s["score"], a))
    out = {}
    for k in ks:
        v = votes[k]
        if len(v) < MIN_VOTES:
            out[k] = None
            continue
        # regroupe les votes qui se chevauchent, garde le groupe le plus soutenu
        v.sort()
        groups, cur = [], [v[0]]
        for s in v[1:]:
            if s[0] < cur[-1][1] - 3:
                cur.append(s)
            else:
                groups.append(cur); cur = [s]
        groups.append(cur)
        # Plusieurs correspondances de la même paire ne font qu'un seul vote.
        # Sinon deux épisodes suffisaient à simuler une majorité de trois.
        groups = [list({x[3]: max((y for y in group if y[3] == x[3]),
                                 key=lambda y: y[2]) for x in group}.values())
                  for group in groups]
        g = max(groups, key=lambda group: (len(group), sum(x[2] for x in group)))
        if len(g) < MIN_VOTES:
            out[k] = None
            continue
        st = float(np.median([x[0] for x in g]))
        en = float(np.median([x[1] for x in g]))
        sc = float(np.mean([x[2] for x in g]))
        out[k] = (round(st, 2), round(en, 2), _confidence(sc, len(g)), len(g))
    return out


def analyze_season(sdb, episodes: list[tuple[str, int]], *, before_decode=None):
    """`episodes` = [(file_path, file_size), …] d'UNE saison (≥ MIN_VOTES+1 idéalement).

    Renvoie {file_path: {"intro": (s,e,conf) | None,
                          "credits": (s,e,conf) | None,   # en secondes ABSOLUES
                          "post_credits": bool}}.
    Un fichier dont UNE des deux fenêtres a échoué (disque tombé) est ABSENT du
    résultat → l'appelant ne le marque pas 'fait', il retentera (la fenêtre déjà
    décodée est relue depuis le cache au prochain passage)."""
    head, tail, meta, failed = {}, {}, {}, set()
    for path, size in episodes:
        try:
            head[path] = _load_or_make_fp(sdb, path, "head", size, before_decode)[0]
        except Exception:
            failed.add(path)
        try:
            fp, total, offset = _load_or_make_fp(sdb, path, "tail", size, before_decode)
            tail[path] = fp
            meta[path] = (total, offset)
        except Exception:
            failed.add(path)

    intro   = _vote(head, is_tail=False)
    credits = _vote(tail, is_tail=True)

    result = {}
    for path, _ in episodes:
        if path in failed:
            continue                              # une fenêtre a raté → on retentera
        r = {"intro": None, "credits": None, "post_credits": False}
        iv = intro.get(path)
        if iv:
            r["intro"] = (iv[0], iv[1], iv[2])
        cv = credits.get(path)
        if cv and path in meta:
            total, offset = meta[path]
            abs_start = offset + cv[0]
            abs_end   = offset + cv[1]
            # Garde-fous : le générique de FIN doit être APRÈS la fenêtre d'intro
            # (sur un épisode court, total ≤ TAIL_WIN, la fenêtre de queue est
            # identique à celle de tête → l'intro y serait reprise comme « générique »),
            # et ne doit pas chevaucher l'intro détectée.
            intro_end = r["intro"][1] if r["intro"] else 0.0
            if abs_start >= max(HEAD_WIN, intro_end + 1.0):
                r["credits"] = (round(abs_start, 2), round(abs_end, 2), cv[2])
                if total - abs_end >= POST_MIN:      # contenu après le générique
                    r["post_credits"] = True
        result[path] = r
    return result
