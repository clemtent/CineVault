"""Clés des services externes du serveur : TMDB, Spotify, RapidAPI, Genius, Last.fm.

Pour chaque clé, dans l'ordre :
  1. une variable d'environnement. La Régie passe CV_TMDB_KEY (clé saisie dans
     l'assistant de premier lancement ou dans Paramètres → Serveur) ;
  2. les clés personnelles de ce PC : app/core/personal_keys.py. Ce fichier n'est
     JAMAIS livré dans la version publique : tools/build_server_standalone.py --public
     le retire, puis refuse le paquet si une de ses valeurs s'y retrouve.
Sans l'un ni l'autre : chaîne vide, et la fonction qui en dépend reste éteinte.
"""
from __future__ import annotations

import base64
import importlib
import json
import os
import re

TMDB_ENV = "CV_TMDB_KEY"
_TMDB_V3 = re.compile(r"^[0-9a-fA-F]{32}$")
_TMDB_V4 = re.compile(r"^eyJ[\w-]+\.[\w-]+\.[\w-]+$")


def personal(name: str) -> str:
    """Clé personnelle `name` de ce PC, ou "" (version publique : fichier absent)."""
    try:
        personal_keys = importlib.import_module("app.core.personal_keys")
    except ImportError:
        return ""
    value = getattr(personal_keys, name, "")
    return value.strip() if isinstance(value, str) else ""


def key(name: str, *env_names: str) -> str:
    """Première variable d'environnement non vide parmi `env_names`, sinon la clé perso."""
    for env in env_names:
        value = (os.environ.get(env) or "").strip()
        if value:
            return value
    return personal(name)


# Nom sans « PASS » : l'export public prendrait sinon cette ligne pour un mot de passe en dur.
NAS_ENV = "CV_NAS_PASS"
_nas_warned = False


def nas_password() -> str:
    """Mot de passe du compte Windows/NAS pour monter les partages réseau (`net use`).

    Où le mettre (jamais dans le code) : variable d'environnement CV_NAS_PASS, sinon la
    ligne NAS_PASS = "…" dans app/core/personal_keys.py (ignoré par git, jamais livré).
    Sans l'un ni l'autre : "" et un seul avertissement ; aucun montage réseau n'est tenté
    (disques locaux et partages déjà montés marchent comme avant)."""
    global _nas_warned
    value = key("NAS_PASS", NAS_ENV)
    if not value and not _nas_warned:
        _nas_warned = True
        print(f"[NAS] Aucun mot de passe réseau configuré ({NAS_ENV}, ou NAS_PASS dans "
              "app/core/personal_keys.py) : pas de montage automatique des partages réseau.",
              flush=True)
    return value


def _tmdb_v3_from_token(token: str) -> str:
    """Le jeton TMDB v4 (« jeton d'accès en lecture ») porte la clé v3 dans son champ aud."""
    try:
        payload = token.split(".")[1]
        data = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    except (IndexError, ValueError):
        return ""
    aud = data.get("aud") if isinstance(data, dict) else None
    return aud if isinstance(aud, str) and _TMDB_V3.match(aud) else ""


def tmdb_credentials(given: str | None = None) -> tuple[str, str]:
    """(clé API v3, jeton v4) pour TMDB.

    CV_TMDB_KEY accepte l'une ou l'autre forme, telles que TMDB les affiche dans
    « Paramètres → API » : la clé v3 (32 caractères) ou le jeton v4 (« eyJ… »).
    Une valeur fournie mais illisible est ignorée (avertissement dans le journal)."""
    value = (os.environ.get(TMDB_ENV) if given is None else given) or ""
    value = value.strip()
    if _TMDB_V4.match(value):
        return _tmdb_v3_from_token(value), value
    if _TMDB_V3.match(value):
        return value, ""
    if value:
        print(f"[TMDB] {TMDB_ENV} ignorée : ni une clé v3 (32 caractères) ni un jeton v4.", flush=True)
    return personal("TMDB_API_KEY"), personal("TMDB_BEARER")
