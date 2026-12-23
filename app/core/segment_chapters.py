"""Semantic chapter markers, independent of FFmpeg and the catalogue database."""
from __future__ import annotations

import math
import re
import unicodedata

VERSION = "chapters_v2"
KINDS = ("recap", "intro", "credits", "post_credits")


def chapter_kind(title: str):
    title = "".join(c for c in unicodedata.normalize("NFD", str(title or ""))
                    if unicodedata.category(c) != "Mn").lower()
    title = re.sub(r"[-_’']", " ", title)
    title = re.sub(r"\s+", " ", title).strip()
    if not title or re.fullmatch(r"\d[\d:. ]*|(?:chapter|chapitre|partie|part|track)\s*\d+", title):
        return None
    if re.search(r"\b(?:no|sans|pas de|aucune?) (?:scene )?(?:post|after) ?credits?\b", title):
        return None
    if re.search(r"\b(?:(?:post|after|mid|during) ?credits?(?: scene)?|(?:scene )?(?:post|apres|mi|pendant) (?:le |les )?generique|stinger|bonus scene|scene bonus)\b", title):
        return "post_credits"
    if re.search(r"\b(?:recap|previously|precedemment|resume des episodes|story so far)\b", title):
        return "recap"
    if re.search(r"\b(?:end credits?|closing credits?|ending|outro|generique (?:de )?fin|generique de cloture)\b", title):
        return "credits"
    if re.search(r"\b(?:intro|opening(?: credits?)?|ouverture|op)\b", title):
        return "intro"
    if re.search(r"\b(?:credits?|generique|ed)\b", title):
        return "generic_credits"
    return None


def detect_chapters(chapters: list, duration: float = 0) -> dict:
    """Return plausible ranges. An unnamed last chapter proves no bonus scene."""
    result = dict.fromkeys(KINDS)
    duration = float(duration or 0)
    rows = []
    for row in chapters:
        try:
            start = float(row.get("start_time", row.get("start", 0)))
            end = float(row.get("end_time", row.get("end", 0)))
        except (TypeError, ValueError):
            continue
        if math.isfinite(start) and math.isfinite(end) and start >= 0:
            rows.append((start, end, row.get("tags", {}).get("title", row.get("title", ""))))
    rows.sort(key=lambda row: row[0])
    for i, (start, end, title) in enumerate(rows):
        kind = chapter_kind(title)
        if kind == "generic_credits":
            kind = "credits" if duration > 0 and start >= duration * .5 else "intro"
        if kind is None or result[kind] is not None:
            continue
        if end <= start:
            end = rows[i + 1][0] if i + 1 < len(rows) else duration
        if duration > 0:
            end = min(end, duration)
        length = end - start
        if length <= 0:
            continue
        if kind == "intro" and (length < 5 or length > 300 or start > min(900, duration * .35 if duration > 0 else 900)):
            continue
        if kind == "recap" and (length < 5 or length > 300 or start > 180):
            continue
        if kind in ("credits", "post_credits") and duration > 0 and start < duration * .5:
            continue
        result[kind] = {"start": round(start, 2), "end": round(end, 2)}
    return result
