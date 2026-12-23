"""
TVMaze API — client léger, sans clé API, utilisé comme fallback
quand TMDB ne peut pas matcher les épisodes.

TVMaze API docs: https://www.tvmaze.com/api
- Pas de clé requise
- Limite : 20 req/10s (public), pas de signup
- Retourne des URLs d'images directes (pas de chemin TMDB)
"""

import html
import re
import time

import requests

TVMAZE_BASE = "https://api.tvmaze.com"
_last_req = 0.0
_min_interval = 0.12  # ~8 req/s max


def _get(path: str, params: dict | None = None) -> dict | list | None:
    global _last_req
    wait = _min_interval - (time.monotonic() - _last_req)
    if wait > 0:
        time.sleep(wait)
    try:
        r = requests.get(f"{TVMAZE_BASE}{path}", params=params, timeout=10)
        _last_req = time.monotonic()
        if r.status_code == 200:
            return r.json()
        if r.status_code == 429:
            time.sleep(3)
            return _get(path, params)
    except requests.RequestException as exc:
        print(f"[TVMaze] Erreur réseau: {exc}")
    return None


def _strip_html(text: str) -> str:
    """Supprime les balises HTML des résumés TVMaze (<p>, <b>, etc.)"""
    if not text:
        return ""
    return html.unescape(re.sub(r"<[^>]+>", "", text)).strip()


def search_show(name: str) -> int | None:
    """
    Cherche une série par nom, retourne l'ID TVMaze.
    Retourne None si introuvable.
    """
    results = _get("/search/shows", {"q": name})
    if not results:
        return None
    # Préférer le match le plus proche (premier résultat = meilleur score)
    return results[0]["show"]["id"]


def get_episodes(tvmaze_id: int) -> list[dict]:
    """
    Retourne tous les épisodes d'une série (sans les specials).
    Chaque épisode : {season, episode_number, title, overview, still_url, air_date, runtime}
    still_url est une URL directe (pas un chemin TMDB).
    """
    data = _get(f"/shows/{tvmaze_id}/episodes")
    if not data:
        return []
    episodes = []
    for ep in data:
        image = ep.get("image") or {}
        still = image.get("medium") or image.get("original") or ""
        episodes.append({
            "season":         ep.get("season", 0),
            "episode_number": ep.get("number", 0),
            "title":          ep.get("name", "") or "",
            "overview":       _strip_html(ep.get("summary", "") or ""),
            "still_url":      still,   # URL complète, pas un chemin TMDB
            "air_date":       ep.get("airdate", "") or "",
            "runtime":        ep.get("runtime") or 0,
        })
    return episodes


def enrich_show_episodes(cache, show_name: str, db_episodes: list[dict]) -> int:
    """
    Tente d'enrichir les épisodes DB sans titre depuis TVMaze.
    Retourne le nombre d'épisodes mis à jour.
    """
    tvmaze_id = search_show(show_name)
    if not tvmaze_id:
        return 0

    tvmaze_eps = get_episodes(tvmaze_id)
    if not tvmaze_eps:
        return 0

    # Index TVMaze par (saison, épisode)
    index = {(te["season"], te["episode_number"]): te for te in tvmaze_eps}

    updated = 0
    for ep in db_episodes:
        if ep.get("title"):
            continue  # déjà enrichi
        key = (ep["season_number"], ep["episode_number"])
        te = index.get(key)
        if te:
            cache.update_episode_tmdb(
                ep["file_path"],
                te["title"],
                te["overview"],
                te["still_url"],   # URL directe stockée dans still_path
                te["air_date"],
                te["runtime"],
                0.0,               # TVMaze ne fournit pas de vote_average
            )
            ep["title"]      = te["title"]
            ep["overview"]   = te["overview"]
            ep["still_path"] = te["still_url"]
            ep["air_date"]   = te["air_date"]
            ep["runtime"]    = te["runtime"]
            updated += 1

    return updated
