"""PILOTE AUTOMATIQUE de la bibliothèque.

Surveille les partages en continu et fait TOUT SEUL ce qu'on faisait à la main :
détecter un nouveau film / une nouvelle série / de nouveaux épisodes, les indexer,
récupérer leurs métadonnées TMDB, et réparer les fiches incomplètes.

Cadence (mesurée sur le vrai NAS) :
- TICK toutes les 10 s : signature = mtime des dossiers de niveau 1 et 2 → ~1,7 s.
- Un changement détecté doit être STABLE 2 ticks (~20 s) avant d'agir : une copie de
  fichier en cours change le mtime immédiatement alors que le fichier est incomplet.
- Passe PROFONDE (scan + persistance + TMDB) : ~4 s de parcours + le temps TMDB.
- Réconciliation périodique (défaut 15 min) même sans changement : rattrape les
  renommages, les métadonnées manquantes et les fichiers disparus.

Garde-fous :
- JAMAIS pendant une lecture (is_busy) → zéro concurrence avec le streaming.
- Rien si aucun disque n'est joignable (un NAS débranché ne doit rien déclencher).
- Une seule passe à la fois ; toute exception est journalisée, le thread ne meurt pas.
"""
from __future__ import annotations

import os
import threading
import time
import traceback
from app.core import mixed_library

TICK_S       = 10.0     # fréquence de la détection de changement
SETTLE_TICKS = 2        # nb de ticks stables avant d'agir (copie terminée)
RECONCILE_S  = 900.0    # passe complète périodique même sans changement (15 min)
BUSY_WAIT_S  = 15.0     # attente quand quelqu'un regarde un film

# Détection à DEUX NIVEAUX (mesuré sur le vrai NAS, 7 partages) :
#   - RAPIDE  (niveaux 1-2) : 1208 dossiers, ~0,85 s → à chaque tick (10 s).
#     Couvre 100 % des films et ~99 % des épisodes (structure Série/Saison/).
#   - PROFOND (toute la profondeur) : 1615 dossiers, ~3,0 s → 1 tick sur 6 (~60 s).
#     Rattrape les fichiers rangés plus bas (mesuré : ~85 épisodes aux niveaux 3-5).
# Ce compromis évite de solliciter le NAS 30 % du temps en permanence tout en
# garantissant que RIEN n'est ignoré, sur TOUS les disques.
SHALLOW_DEPTH = 2
MAX_DEPTH     = 8       # garde-fou contre une arborescence pathologique
DEEP_EVERY    = 6       # 1 tick sur 6 fait la passe profonde


class AutoPilot:
    def __init__(self, roots_fn, scan_fn, enrich_fn, is_busy, log=None,
                 tick_s: float = TICK_S, reconcile_s: float = RECONCILE_S):
        self._roots_fn  = roots_fn     # () -> [racines joignables]
        self._scan_fn   = scan_fn      # (kind, force) -> scan + persistance + TMDB
        self._enrich_fn = enrich_fn    # () -> ré-enrichit les épisodes incomplets
        self._is_busy   = is_busy      # () -> bool : lecture en cours ?
        self._log = log or (lambda m: None)
        self._tick_s = tick_s
        self._reconcile_s = reconcile_s
        self._thread = None
        self._stop = threading.Event()
        self._sig = None               # référence RAPIDE (niveaux 1-2)
        self._sig_deep = None          # référence PROFONDE (toute l'arborescence)
        self._ticks = 0
        self._pending = 0              # ticks consécutifs avec un changement
        self._last_deep = 0.0
        self.stats = {
            "running": False, "watching": False, "last_change": "", "last_scan": "",
            "scans": 0, "changes": 0, "errors": 0, "deep_checks": 0, "tick_s": tick_s,
            "shares": 0, "next_reconcile_in": 0, "phase": "démarrage",
        }

    # ── Cycle de vie ─────────────────────────────────────────────────────────
    def start(self):
        if self._thread and self._thread.is_alive():
            return
        self._thread = threading.Thread(target=self._run, name="autopilot", daemon=True)
        self._thread.start()

    def stop(self):
        self._stop.set()

    def _sleep(self, s: float):
        self._stop.wait(s)

    # ── Signature des partages (détection de changement) ─────────────────────
    def _signature(self, deep: bool = False) -> tuple:
        """Empreinte (chemin + mtime) des dossiers de TOUS les partages joignables.
        `deep=False` → niveaux 1-2 (~0,85 s) ; `deep=True` → toute la profondeur
        (~3,0 s). Ajout/suppression/renommage d'un fichier change le mtime de son
        dossier parent → la signature bouge."""
        limit = MAX_DEPTH if deep else SHALLOW_DEPTH
        parts = []

        def walk(path: str, depth: int, mixed: bool):
            if depth > limit:
                return
            try:
                for e in os.scandir(path):
                    try:
                        if not e.is_dir(follow_symlinks=False):
                            if mixed and os.path.splitext(e.name)[1].lower() in mixed_library.VIDEO_EXTENSIONS:
                                st = e.stat()
                                parts.append((e.path, st.st_mtime_ns, st.st_size))
                            continue
                        if mixed and (e.name.startswith(("$", ".")) or e.name.casefold() == "system volume information"):
                            continue
                        parts.append((e.path, int(e.stat().st_mtime)))
                    except OSError:
                        continue
                    walk(e.path, depth + 1, mixed)
            except OSError:
                # dossier/racine devenu injoignable → ignoré (pas de faux changement)
                pass

        for root in self._roots_fn():
            walk(root, 1, mixed_library.is_mixed_root(root))
        parts.sort()
        return tuple(parts)

    # ── Boucle principale ────────────────────────────────────────────────────
    def _run(self):
        self._sleep(20)                      # laisse le démarrage se terminer
        self.stats["running"] = True
        while not self._stop.is_set():
            try:
                if self._is_busy():
                    self.stats["phase"] = "en pause (lecture en cours)"
                    self._sleep(BUSY_WAIT_S)
                    continue
                roots = self._roots_fn()
                if not roots:
                    self.stats["phase"] = "aucun disque joignable"
                    self._sleep(BUSY_WAIT_S)
                    continue

                self.stats["watching"] = True
                self.stats["phase"] = "surveillance"
                # 1 tick sur DEEP_EVERY : passe PROFONDE (toute l'arborescence), sinon
                # passe rapide (niveaux 1-2). Chaque profondeur a sa propre référence.
                self._ticks += 1
                deep = (self._ticks % DEEP_EVERY == 0)
                sig = self._signature(deep=deep)
                if deep:
                    self.stats["deep_checks"] += 1
                    prev, self._sig_deep = self._sig_deep, sig
                    if prev is None:              # 1re passe profonde = référence
                        self._sleep(self._tick_s)
                        continue
                    if sig != prev:
                        self._pending += 1
                        self.stats["phase"] = f"changement profond (stabilisation {self._pending}/{SETTLE_TICKS})"
                        if self._pending >= SETTLE_TICKS:
                            self._pending = 0
                            self.stats["changes"] += 1
                            self.stats["last_change"] = time.strftime("%H:%M:%S")
                            self._log("[auto] changement detecte (analyse profonde) -> indexation")
                            self._deep_pass("changement")
                    self._sleep(self._tick_s)
                    continue

                if self._sig is None:            # 1re signature : référence
                    self._sig = sig
                elif sig != self._sig:
                    # changement → on attend qu'il se stabilise (copie en cours)
                    self._pending += 1
                    self._sig = sig
                    self.stats["phase"] = f"changement détecté (stabilisation {self._pending}/{SETTLE_TICKS})"
                    if self._pending >= SETTLE_TICKS:
                        self._pending = 0
                        self.stats["changes"] += 1
                        self.stats["last_change"] = time.strftime("%H:%M:%S")
                        self._log("[auto] changement détecté sur les partages → indexation")
                        self._deep_pass("changement")
                elif self._pending:
                    # stable depuis le dernier changement → on déclenche
                    self._pending += 1
                    if self._pending >= SETTLE_TICKS:
                        self._pending = 0
                        self.stats["changes"] += 1
                        self.stats["last_change"] = time.strftime("%H:%M:%S")
                        self._log("[auto] nouveau contenu stabilisé → indexation")
                        self._deep_pass("changement")

                # filet de sécurité : passe complète périodique
                due = time.time() - self._last_deep
                self.stats["next_reconcile_in"] = max(0, int(self._reconcile_s - due))
                if due >= self._reconcile_s:
                    self._deep_pass("périodique")

                self._sleep(self._tick_s)
            except Exception as e:
                self.stats["errors"] += 1
                self._log(f"[auto] erreur boucle : {e}\n{traceback.format_exc()}")
                self._sleep(BUSY_WAIT_S)

    # ── Passe profonde : indexe + enrichit ───────────────────────────────────
    def _deep_pass(self, reason: str):
        if self._is_busy():          # une lecture a démarré entre-temps
            return
        self._last_deep = time.time()
        t0 = time.time()
        self.stats["phase"] = f"indexation ({reason})"
        try:
            self._scan_fn("all", False)          # scan + persistance + TMDB des nouveautés
        except Exception as e:
            self.stats["errors"] += 1
            self._log(f"[auto] scan : {e}")
        try:
            self._enrich_fn()                     # répare les fiches incomplètes
        except Exception as e:
            self.stats["errors"] += 1
            self._log(f"[auto] enrichissement : {e}")
        self.stats["scans"] += 1
        self.stats["last_scan"] = time.strftime("%H:%M:%S")
        self.stats["phase"] = "surveillance"
        self._log(f"[auto] passe {reason} terminee en {time.time()-t0:.1f}s")
        # Les signatures ont pu bouger pendant le scan → on repart de l'état courant
        # (les DEUX profondeurs, sinon le prochain tick re-déclencherait un scan).
        try:
            self._sig = self._signature(deep=False)
            self._sig_deep = self._signature(deep=True)
        except Exception:
            pass
