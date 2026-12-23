"""
Script d'enrichissement des épisodes - met à jour tous les épisodes
sans titre depuis TMDB (puis TVMaze en fallback).
Usage: python enrich_episodes.py [--force] [--show "nom de la série"]
  --force  : re-enrichit même les épisodes déjà enrichis
"""
import sys
import argparse

sys.path.insert(0, '.')
# Force UTF-8 pour les noms de séries avec caractères spéciaux (Windows)
if hasattr(sys.stdout, 'reconfigure'):
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
from app.core.cache import MovieCache
from app.api.tmdb import TMDBClient
from app.api.tvmaze import enrich_show_episodes as tvmaze_enrich

def enrich_all(force=False, show_filter=None):
    cache = MovieCache()
    tmdb = TMDBClient(cache)

    # Get all shows
    conn = cache._conn()
    rows = conn.execute("SELECT show_key, name, tmdb_id FROM tv_shows ORDER BY name").fetchall()
    shows = [dict(r) for r in rows]

    if show_filter:
        shows = [s for s in shows if show_filter.lower() in s["name"].lower()]

    print(f"Séries à traiter: {len(shows)}")
    total_tmdb    = 0
    total_tvmaze  = 0
    total_errors  = 0

    for show in shows:
        sk = show["show_key"]
        name = show["name"]
        tmdb_id = show["tmdb_id"] or 0

        # Get episodes
        eps = cache.get_episodes_for_show(sk)
        eps = [dict(e) for e in eps]

        if not eps:
            print(f"  [SKIP] {name!r} — aucun épisode")
            continue

        # Check if enrichment needed
        needs_enrich = force or any(not ep.get("title") for ep in eps)
        if not needs_enrich:
            print(f"  [OK]   {name!r} — déjà enrichi ({len(eps)} eps)")
            continue

        missing = [e for e in eps if not e.get("title")] if not force else eps
        print(f"  [ENRICH] {name!r} — {len(missing)}/{len(eps)} sans titre (tmdb={tmdb_id})")

        # ── Étape 1 : TMDB ────────────────────────────────────────────────────
        if tmdb_id:
            seasons = sorted({ep["season_number"] for ep in missing})
            for season_num in seasons:
                try:
                    tmdb_eps = tmdb.get_tv_season(tmdb_id, season_num)
                    if not tmdb_eps:
                        continue
                    matched = 0
                    for te in tmdb_eps:
                        local = next(
                            (e for e in missing
                             if e["season_number"] == season_num
                             and e["episode_number"] == te["episode_number"]),
                            None
                        )
                        if local:
                            cache.update_episode_tmdb(
                                local["file_path"],
                                te["title"], te["overview"], te["still_path"],
                                te["air_date"], te["runtime"], te["vote_average"],
                            )
                            local["title"] = te["title"]  # marque comme enrichi
                            matched += 1
                            total_tmdb += 1
                    if matched:
                        print(f"    TMDB S{season_num}: +{matched}")
                except Exception as ex:
                    print(f"    TMDB S{season_num} ERREUR: {ex}")
                    total_errors += 1

        # ── Étape 2 : TVMaze fallback ─────────────────────────────────────────
        still_missing = [e for e in missing if not e.get("title")]
        if still_missing:
            try:
                n = tvmaze_enrich(cache, name, still_missing)
                if n:
                    print(f"    TVMaze fallback: +{n} épisodes")
                    total_tvmaze += n
                else:
                    print(f"    TVMaze: aucun match supplémentaire")
            except Exception as ex:
                print(f"    TVMaze ERREUR: {ex}")
                total_errors += 1

    print(f"\nTotal — TMDB: {total_tmdb}, TVMaze: {total_tvmaze}, erreurs: {total_errors}")
    print(f"Grand total enrichis: {total_tmdb + total_tvmaze}")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--force", action="store_true", help="Re-enrichit même si déjà enrichi")
    parser.add_argument("--show", default=None, help="Filtre par nom de série")
    args = parser.parse_args()
    enrich_all(force=args.force, show_filter=args.show)

