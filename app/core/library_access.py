"""Droits d'accès aux bibliothèques, par compte.

Règle : tous les comptes ont accès à toutes les bibliothèques PUBLIQUES, sauf celles que l'admin
retire explicitement à un compte. Une bibliothèque PRIVÉE (« Autre ») n'est accessible qu'aux comptes
à qui l'admin l'a donnée. L'admin voit toujours tout (il ne peut pas se verrouiller dehors).
"""

LIBRARIES = (
    {"id": "movies",  "label": "Films",           "private": False},
    {"id": "series",  "label": "Séries",          "private": False},
    {"id": "music",   "label": "Musique",         "private": False},
    {"id": "clips",   "label": "Clips musicaux",  "private": False},
    {"id": "youtube", "label": "YouTube",         "private": False},
    {"id": "other",   "label": "Autre",           "private": True},
)
IDS = tuple(lib["id"] for lib in LIBRARIES)
PRIVATE = frozenset(lib["id"] for lib in LIBRARIES if lib["private"])


def label(lib_id: str) -> str:
    for lib in LIBRARIES:
        if lib["id"] == lib_id:
            return lib["label"]
    return lib_id


def effective(overrides: dict, is_admin: bool = False, libraries=LIBRARIES) -> frozenset:
    """Bibliothèques accessibles. `overrides` : {bibliothèque: 0/1} posé par l'admin pour ce compte."""
    if is_admin:
        return frozenset(lib["id"] for lib in libraries)
    out = set()
    for lib in libraries:
        value = (overrides or {}).get(lib["id"])
        allowed = (not lib["private"]) if value is None else bool(value)
        if allowed:
            out.add(lib["id"])
    return frozenset(out)
