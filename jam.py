"""jam.py — ÉCOUTE À PLUSIEURS (« Jam ») pour CinéVault Musique.

Deux personnes (ou plus) écoutent EXACTEMENT la même chose, en même temps, depuis le web
ou depuis l'app Android. Tout le monde peut ajouter à la file, sauter un titre, mettre en
pause, chercher.

Comment ça marche
─────────────────
* Le SERVEUR détient l'état partagé : file, index courant, lecture/pause, position.
  Il ne diffuse PAS d'audio — chaque appareil lit le même titre depuis /api/music/stream.
* La position est stockée en « position à l'instant `updated` » : chaque client calcule
  `position + (maintenant − updated)` quand ça joue, et se recale s'il dérive de plus
  d'une seconde et demie. L'écart d'horloge entre appareils est mesuré à chaque sondage.
* Synchro par SONDAGE COURT (1 s) avec un curseur de version, pas par SSE : waitress
  travaille avec un pool de threads fixe et une connexion SSE en immobiliserait un par
  participant — le streaming vidéo en pâtirait. Un sondage inchangé coûte ~40 octets.
* L'HÔTE fait tourner le moteur de file (radio infinie) et pousse le
  résultat dans la file partagée : zéro duplication de la logique de reco côté serveur.

L'état vit en mémoire : redémarrer le serveur ferme les jams en cours (volontaire — une
session d'écoute n'a pas de sens après coup).
"""
from __future__ import annotations

import secrets
import threading
import time

from flask import jsonify, request

from invitations import invite_code, invite_links

# ── Réglages ────────────────────────────────────────────────────────────────
_CODE_ALPHABET = "ACDEFGHJKLMNPQRTUVWXY3467"   # sans I/O/0/1/S/5/2/Z : lisible à l'oral
_CODE_LEN      = 6
_MEMBER_TTL    = 45      # s sans sondage → affiché « absent » (mais toujours dans le Jam)
_MEMBER_DROP   = 150     # s sans sondage → vraiment retiré (large : rechargement de page,
                         # téléphone verrouillé, tunnel qui hoquette… ne doivent PAS éjecter)
_JAM_TTL       = 4 * 3600   # s sans la moindre activité → la session est effacée
_MAX_QUEUE     = 500     # garde-fou (une radio infinie ne doit pas gonfler sans fin)
_MAX_CHAT      = 60      # messages conservés
_CMD_GRACE     = 3500    # ms pendant lesquelles une commande fraîche est protégée du
                         # battement de cœur de l'hôte (voir _jam_tick)
_COLORS        = ["#f43f5e", "#8b5cf6", "#06b6d4", "#f59e0b", "#22c55e",
                  "#ec4899", "#3b82f6", "#f97316"]

_lock: threading.RLock = threading.RLock()
_jams: dict[str, dict] = {}       # code → session
_by_user: dict[int, str] = {}     # uid → code (un seul jam à la fois)


def _now_ms() -> int:
    return int(time.time() * 1000)


def _new_code() -> str:
    while True:
        code = "".join(secrets.choice(_CODE_ALPHABET) for _ in range(_CODE_LEN))
        if code not in _jams:
            return code


def _touch(jam: dict) -> None:
    """Marque la session modifiée : le curseur de version avance → tous les clients
    reçoivent le nouvel état au prochain sondage (dans la seconde)."""
    jam["v"] += 1
    jam["seen_at"] = time.time()   # (interne, jamais sérialisé) dernière activité


def _gc() -> None:
    """Retire les participants vraiment partis et les sessions mortes. Appelé à chaque
    requête : quelques comparaisons de nombres, c'est gratuit."""
    now = time.time()
    for code, jam in list(_jams.items()):
        if now - jam.get("seen_at", 0) > _JAM_TTL:
            for uid in list(jam["members"]):
                _by_user.pop(uid, None)
            _jams.pop(code, None)
            continue
        for uid, m in list(jam["members"].items()):
            if now - m["seen"] > _MEMBER_DROP:
                jam["members"].pop(uid, None)
                _by_user.pop(uid, None)
                jam["v"] += 1
        if not jam["members"]:
            _jams.pop(code, None)
        elif jam["host"] not in jam["members"]:
            jam["host"] = next(iter(jam["members"]))   # l'hôte est parti → relève
            jam["v"] += 1


def _online(jam: dict) -> list[int]:
    now = time.time()
    return [uid for uid, m in jam["members"].items() if now - m["seen"] <= _MEMBER_TTL]


def _expected_position(jam: dict) -> int:
    """Position attendue MAINTENANT (ms) — la position stockée avance toute seule."""
    if not jam["playing"]:
        return jam["position_ms"]
    return jam["position_ms"] + (_now_ms() - jam["updated"])


def _public(jam: dict, uid: int | None) -> dict:
    """Vue envoyée aux clients (l'état interne garde des choses inutiles au réseau)."""
    now = time.time()
    members = []
    for muid, m in jam["members"].items():
        members.append({
            "uid": muid,
            "name": m["name"],
            "host": muid == jam["host"],
            "me": muid == uid,
            "online": now - m["seen"] <= _MEMBER_TTL,
            "color": m["color"],
            "avatar": m.get("avatar") or "",
        })
    members.sort(key=lambda m: (not m["host"], m["name"].lower()))
    return {
        "code": jam["code"],
        **invite_links('jam', jam['code']),
        "host": jam["host"],
        "is_host": uid == jam["host"],
        "members": members,
        "listeners": len(_online(jam)),
        "queue": jam["queue"],
        "idx": jam["idx"],
        "playing": jam["playing"],
        "position_ms": _expected_position(jam),
        "chat": jam["chat"][-_MAX_CHAT:],
        "v": jam["v"],
    }


def _find(uid: int | None) -> dict | None:
    if uid is None:
        return None
    code = _by_user.get(uid)
    return _jams.get(code) if code else None


def _clean_track(t: dict, by_uid: int, by_name: str) -> dict:
    """Ne garde que ce dont un lecteur a besoin (une file partagée de 300 titres bruts
    ferait des réponses de plusieurs Mo à chaque changement)."""
    keep = ("id", "title", "artist", "album", "year", "duration", "has_cover",
            "has_lrc", "cover_id", "reason", "mood", "energy")
    out = {k: t.get(k) for k in keep if t.get(k) is not None}
    out["id"] = str(t.get("id") or "")
    out["by"] = by_name
    out["by_uid"] = by_uid
    return out


def register_jam_routes(app, current_user=None):
    """Branche les routes /api/jam/*. `current_user` : callable () -> dict|None."""
    _cur = current_user or (lambda: None)

    def _me():
        u = _cur() or {}
        uid = u.get("id")
        name = (u.get("display_name") or u.get("username") or "").strip() or "Invité"
        # Photo de profil + couleur perso : le Jam montre de VRAIS visages, pas des initiales.
        return uid, name, (u.get("avatar_url") or "").strip(), (u.get("avatar_color") or "").strip()

    def _err(msg, code=400):
        return jsonify({"ok": False, "error": msg}), code

    # ── Créer / rejoindre / quitter ─────────────────────────────────────────
    @app.route("/api/jam/create", methods=["POST"])
    def _jam_create():
        uid, name, avatar, acolor = _me()
        if uid is None:
            return _err("Connecte-toi pour lancer un Jam.", 401)
        with _lock:
            _gc()
            _leave(uid)                     # on ne peut pas être dans deux jams
            code = _new_code()
            jam = {
                "code": code, "host": uid, "v": 1, "seen_at": time.time(),
                "members": {uid: {"name": name, "seen": time.time(),
                                  "color": acolor or _COLORS[0], "avatar": avatar}},
                "queue": [], "idx": -1,
                "playing": False, "position_ms": 0, "updated": _now_ms(), "cmd_at": 0,
                "chat": [],
            }
            _jams[code] = jam
            _by_user[uid] = code
            return jsonify({"ok": True, "jam": _public(jam, uid), "st": _now_ms()})

    @app.route("/api/jam/join", methods=["POST"])
    def _jam_join():
        uid, name, avatar, acolor = _me()
        if uid is None:
            return _err("Connecte-toi pour rejoindre un Jam.", 401)
        data = request.get_json(silent=True)
        code = invite_code(data.get("code") if isinstance(data, dict) else None, 'jam')
        with _lock:
            _gc()
            jam = _jams.get(code)
            if not jam:
                return _err("Ce code de Jam n'existe pas (ou la session est terminée).", 404)
            if _by_user.get(uid) != code:
                _leave(uid)
            if uid not in jam["members"]:
                color = _COLORS[len(jam["members"]) % len(_COLORS)]
                jam["members"][uid] = {"name": name, "seen": time.time(),
                                       "color": acolor or color, "avatar": avatar}
                jam["chat"].append({"uid": 0, "name": "", "text": f"{name} a rejoint le Jam",
                                    "ts": _now_ms(), "sys": True})
                _touch(jam)
            else:
                jam["members"][uid]["seen"] = time.time()
            _by_user[uid] = code
            return jsonify({"ok": True, "jam": _public(jam, uid), "st": _now_ms()})

    def _leave(uid: int) -> None:
        """Retire l'utilisateur de sa session (à appeler AVEC le verrou)."""
        code = _by_user.pop(uid, None)
        jam = _jams.get(code) if code else None
        if not jam:
            return
        gone = jam["members"].pop(uid, None)
        if gone:
            jam["chat"].append({"uid": 0, "name": "", "text": f"{gone['name']} a quitté le Jam",
                                "ts": _now_ms(), "sys": True})
        if not jam["members"]:
            _jams.pop(code, None)
            return
        if jam["host"] == uid:
            # L'hôte s'en va : le plus ancien participant reprend les commandes (c'est
            # lui qui alimentera la file).
            jam["host"] = next(iter(jam["members"]))
            jam["chat"].append({"uid": 0, "name": "", "sys": True, "ts": _now_ms(),
                                "text": f"{jam['members'][jam['host']]['name']} est maintenant l'hôte"})
        _touch(jam)

    @app.route("/api/jam/leave", methods=["POST"])
    def _jam_leave():
        uid, _, _, _ = _me()
        with _lock:
            if uid is not None:
                _leave(uid)
        return jsonify({"ok": True})

    # ── État (sondage court) ────────────────────────────────────────────────
    @app.route("/api/jam/state")
    def _jam_state():
        uid, name, avatar, acolor = _me()
        try:
            since = int(request.args.get("v") or 0)
        except ValueError:
            since = 0
        with _lock:
            _gc()
            jam = _find(uid)
            if not jam:
                return jsonify({"ok": True, "jam": None, "v": 0, "st": _now_ms()})
            m = jam["members"].get(uid)
            if m:
                m["seen"] = time.time()
                if m["name"] != name and name != "Invité":
                    m["name"] = name
                if avatar and m.get("avatar") != avatar:
                    m["avatar"] = avatar        # photo changée en cours de session
            # Rien de neuf → réponse minuscule (le client garde son état local).
            if since == jam["v"]:
                return jsonify({"ok": True, "changed": False, "v": jam["v"],
                                "st": _now_ms(),
                                "position_ms": _expected_position(jam),
                                "playing": jam["playing"]})
            return jsonify({"ok": True, "changed": True, "jam": _public(jam, uid),
                            "v": jam["v"], "st": _now_ms()})

    # ── Décorateur maison : récupère la session du demandeur ────────────────
    def _with_jam(fn):
        def wrapper(*a, **kw):
            uid, name, avatar, acolor = _me()
            with _lock:
                jam = _find(uid)
                if not jam or uid not in jam["members"]:
                    return _err("Tu n'es dans aucun Jam.", 404)
                jam["members"][uid]["seen"] = time.time()
                res = fn(jam, uid, name, request.get_json(silent=True) or {})
                if res is not None:
                    return res
                return jsonify({"ok": True, "v": jam["v"], "st": _now_ms(),
                                "jam": _public(jam, uid)})
        wrapper.__name__ = fn.__name__
        return wrapper

    # ── File d'attente ──────────────────────────────────────────────────────
    @app.route("/api/jam/queue/add", methods=["POST"])
    @_with_jam
    def _jam_add(jam, uid, name, data):
        tracks = data.get("tracks") or []
        if not isinstance(tracks, list) or not tracks:
            return _err("Aucun titre à ajouter.")
        mode = (data.get("mode") or "end").lower()      # "end" | "next"
        have = {t["id"] for t in jam["queue"]}
        fresh = [_clean_track(t, uid, name) for t in tracks
                 if isinstance(t, dict) and t.get("id") and str(t["id"]) not in have]
        # dédoublonnage interne au lot
        seen, uniq = set(), []
        for t in fresh:
            if t["id"] in seen:
                continue
            seen.add(t["id"]); uniq.append(t)
        if not uniq:
            return jsonify({"ok": True, "added": 0, "v": jam["v"]})
        if mode == "next" and jam["idx"] >= 0:
            at = jam["idx"] + 1
            jam["queue"][at:at] = uniq
        else:
            jam["queue"].extend(uniq)
        # Garde-fou : on rogne le PASSÉ lointain, jamais ce qui reste à jouer.
        if len(jam["queue"]) > _MAX_QUEUE and jam["idx"] > 30:
            cut = jam["idx"] - 20
            jam["queue"] = jam["queue"][cut:]
            jam["idx"] -= cut
        if jam["idx"] < 0 and jam["queue"]:            # file vide jusqu'ici → on démarre
            jam["idx"] = 0
            jam["playing"] = True
            jam["position_ms"] = 0
            jam["updated"] = _now_ms()
            jam["cmd_at"] = _now_ms()
        _touch(jam)
        return jsonify({"ok": True, "added": len(uniq), "v": jam["v"],
                        "jam": _public(jam, uid), "st": _now_ms()})

    @app.route("/api/jam/queue/remove", methods=["POST"])
    @_with_jam
    def _jam_remove(jam, uid, name, data):
        try:
            i = int(data.get("index"))
        except (TypeError, ValueError):
            return _err("Index invalide.")
        if not (0 <= i < len(jam["queue"])) or i == jam["idx"]:
            return _err("Impossible de retirer ce titre.")
        jam["queue"].pop(i)
        if i < jam["idx"]:
            jam["idx"] -= 1
        _touch(jam)

    @app.route("/api/jam/queue/clear", methods=["POST"])
    @_with_jam
    def _jam_clear(jam, uid, name, data):
        """« Vider la file » : on efface ce qui reste À VENIR, jamais le titre en cours."""
        if jam["idx"] >= 0:
            jam["queue"] = jam["queue"][:jam["idx"] + 1]
        else:
            jam["queue"] = []
        _touch(jam)

    @app.route("/api/jam/queue/set", methods=["POST"])
    @_with_jam
    def _jam_set(jam, uid, name, data):
        """Remplace TOUTE la file (nouvel album / playlist / mix lancé par quelqu'un)."""
        tracks = data.get("tracks") or []
        if not isinstance(tracks, list) or not tracks:
            return _err("File vide.")
        try:
            idx = int(data.get("idx") or 0)
        except ValueError:
            idx = 0
        jam["queue"] = [_clean_track(t, uid, name) for t in tracks
                        if isinstance(t, dict) and t.get("id")][:_MAX_QUEUE]
        jam["idx"] = max(0, min(idx, len(jam["queue"]) - 1))
        jam["playing"] = True
        jam["position_ms"] = 0
        jam["updated"] = _now_ms()
        jam["cmd_at"] = _now_ms()
        _touch(jam)

    # ── Transport (lecture / pause / suivant / précédent / seek) ─────────────
    @app.route("/api/jam/control", methods=["POST"])
    @_with_jam
    def _jam_control(jam, uid, name, data):
        action = (data.get("action") or "").lower()
        n = len(jam["queue"])
        if action == "play":
            jam["playing"] = True
        elif action == "pause":
            jam["position_ms"] = _expected_position(jam)
            jam["playing"] = False
        elif action == "seek":
            try:
                jam["position_ms"] = max(0, int(data.get("position_ms") or 0))
            except (TypeError, ValueError):
                return _err("Position invalide.")
        elif action in ("next", "prev", "goto"):
            if not n:
                return _err("La file est vide.")
            if action == "goto":
                try:
                    tgt = int(data.get("idx"))
                except (TypeError, ValueError):
                    return _err("Index invalide.")
            else:
                tgt = jam["idx"] + (1 if action == "next" else -1)
            if tgt < 0 or tgt >= n:
                return _err("Plus rien dans cette direction.")
            jam["idx"] = tgt
            jam["position_ms"] = 0
            jam["playing"] = True
        else:
            return _err("Action inconnue.")
        jam["updated"] = _now_ms()
        jam["cmd_at"] = _now_ms()      # protège la commande le temps qu'elle atteigne l'hôte
        _touch(jam)

    @app.route("/api/jam/tick", methods=["POST"])
    @_with_jam
    def _jam_tick(jam, uid, name, data):
        """Battement de cœur de l'HÔTE : c'est sa lecture qui fait référence. Il ne
        déclenche PAS de changement de version (sinon tout le monde se recalerait en
        boucle) — les invités lisent la position dans la réponse de sondage.

        ⚠️ COURSE À ÉVITER : l'hôte bat toutes les 3 s et sonde toutes les secondes, donc
        un battement tombe sur un sondage sur trois et l'ordre d'arrivée est un tirage au
        sort. Quand un invité mettait en pause, le battement de l'hôte — parti AVANT qu'il
        ait vu la pause — arrivait avec son `playing: true` d'origine et ANNULAIT la
        commande, définitivement (≈1 pause sur 3 perdue).

        Deux garde-fous : l'hôte annonce la version qu'il a appliquée (s'il n'est pas à
        jour, son rapport est périmé et on n'écrase rien), et toute commande fraîche est
        protégée le temps qu'elle lui parvienne."""
        if uid != jam["host"]:
            return jsonify({"ok": True, "v": jam["v"]})
        try:
            client_v = int(data.get("v") or 0)
        except (TypeError, ValueError):
            client_v = 0
        stale = client_v != jam["v"]
        recent_cmd = (_now_ms() - jam.get("cmd_at", 0)) < _CMD_GRACE
        if stale or recent_cmd:
            # Rapport périmé : on ne touche à RIEN. Le prochain battement (3 s) sera bon,
            # et entre-temps la position avance toute seule à l'horloge.
            return jsonify({"ok": True, "v": jam["v"], "st": _now_ms(), "stale": True})
        try:
            pos = max(0, int(data.get("position_ms") or 0))
        except (TypeError, ValueError):
            return _err("Position invalide.")
        idx = data.get("idx")
        bump = False
        if isinstance(idx, int) and 0 <= idx < len(jam["queue"]) and idx != jam["idx"]:
            jam["idx"] = idx          # l'hôte a enchaîné tout seul (fin de titre)
            bump = True
        playing = bool(data.get("playing"))
        if playing != jam["playing"]:
            jam["playing"] = playing
            bump = True
        jam["position_ms"] = pos
        jam["updated"] = _now_ms()
        jam["seen_at"] = time.time()
        if bump:
            _touch(jam)
        return jsonify({"ok": True, "v": jam["v"], "st": _now_ms()})

    # ── Petit chat ──────────────────────────────────────────────────────────
    @app.route("/api/jam/chat", methods=["POST"])
    @_with_jam
    def _jam_chat(jam, uid, name, data):
        text = (data.get("text") or "").strip()[:280]
        if not text:
            return _err("Message vide.")
        jam["chat"].append({"uid": uid, "name": name, "text": text, "ts": _now_ms()})
        jam["chat"] = jam["chat"][-_MAX_CHAT:]
        _touch(jam)

    return app
