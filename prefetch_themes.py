"""Pré-télécharge la MUSIQUE DES FICHES de TOUTE la bibliothèque
dans cache/soundtracks/ → la musique d'intro devient instantanée dans l'app
(plus d'attente de téléchargement au premier affichage d'une fiche).

À lancer une fois (peut tourner en fond) :  python prefetch_themes.py
- Reprend où il s'est arrêté (saute ce qui est déjà en cache).
- Saute les titres déjà faits → relançable sans souci.
"""
import sys
import time

# La console Windows (cp1252) plante sur les titres Unicode (tirets/accents spéciaux)
# → on force UTF-8 avec remplacement pour que print() ne tue jamais le script.
try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

import threading


def _import_server_quietly():
    """server.py SANS ses services de fond. Ce script tourne À CÔTÉ du vrai serveur :
    un second décodeur TV couperait ses captures, et l'IA ou les scans tourneraient en double."""
    start = threading.Thread.start
    threading.Thread.start = lambda self: None
    try:
        import server
    finally:
        threading.Thread.start = start
    return server


server = _import_server_quietly()
from app.core.cache import MovieCache


def main():
    cc = MovieCache()._conn()
    movies = cc.execute("SELECT title, tmdb_id FROM movies WHERE title IS NOT NULL AND title!='' "
                        "AND coalesce(missing,0)=0").fetchall()
    shows  = cc.execute("SELECT name, show_name, tmdb_id FROM tv_shows").fetchall()

    items = [((m[0] or "").strip(), False, m[1] or 0) for m in movies]
    items += [((s[0] or s[1] or "").strip(), True, s[2] or 0) for s in shows]
    # une seule fois par œuvre (identifiant TMDB, sinon titre)
    seen = set()
    uniq = []
    for title, is_series, tmdb_id in items:
        if not title:
            continue
        k = (tmdb_id or title.lower(), is_series)
        if k in seen:
            continue
        seen.add(k)
        uniq.append((title, is_series, tmdb_id))

    total = len(uniq)

    def run_pass(items, label, pause):
        ok = skip = 0
        missed = []
        failures = 0                     # pannes d'affilée (blocage passager)
        for i, (title, is_series, tmdb_id) in enumerate(items, 1):
            key = server._soundtrack_key(title, is_series, tmdb_id)
            dest = server.SOUNDTRACK_DIR / f"{key}.m4a"
            if dest.exists():
                skip += 1
                continue
            t0 = time.time()
            try:
                p = server._download_theme(title, is_series, key, tmdb_id)
            except Exception as exc:
                p = None
                print(f"[{label} {i}/{len(items)}] ERREUR {title[:40]} : {exc}")
            kind = "série" if is_series else "film "
            # Rien de sûr → marque « aucune » ; sans marque, c'était une panne.
            absent = server.get_cache().get_api_cache_row(f"theme:none:{key}") is not None
            failures = 0 if (p or absent) else failures + 1
            if p and p.exists():
                ok += 1
                print(f"[{label} {i}/{len(items)}] OK  {kind} {title[:40]:40} ({round(time.time()-t0,1)}s)")
            else:
                missed.append((title, is_series, tmdb_id))
                why = "aucune musique sûre" if absent else "panne, à réessayer"
                print(f"[{label} {i}/{len(items)}] --  {kind} {title[:40]:40} ({why})")
            sys.stdout.flush()
            time.sleep(pause)   # gentil avec YouTube (évite le rate-limiting)
            if failures >= 6:
                print("--- plusieurs pannes d'affilée : pause de 10 minutes ---", flush=True)
                time.sleep(600)
                failures = 0
        return ok, skip, missed

    print(f"{total} titres (films + séries).\n--- PASSE 1 ---")
    ok1, skip, missed = run_pass(uniq, "P1", 2.0)
    # 2e passe sur les ratés (souvent du rate-limiting transitoire) après une pause.
    ok2 = 0
    cache = server.get_cache()
    retry = [m for m in missed
             if cache.get_api_cache_row(f"theme:none:{server._soundtrack_key(*m)}") is None]
    silent = [m for m in missed if m not in retry]
    if retry:
        print(f"\n--- PASSE 2 (nouvel essai des {len(retry)} pannes) ---")
        time.sleep(60)
        ok2, _, retry = run_pass(retry, "P2", 3.0)
    missed = silent + retry

    print(f"\nTerminé : {ok1 + ok2} téléchargés, {skip} déjà en cache, "
          f"{len(missed)} sans résultat (sur {total}). Cache : {server.SOUNDTRACK_DIR}")
    if missed:
        print("Sans générique trouvé (relance le script plus tard pour réessayer) :")
        for t, _is_series, _tmdb in missed[:40]:
            print("   -", t)


if __name__ == "__main__":
    main()
