"""Emplacements supplémentaires persistants, sans déplacer ni supprimer les médias."""
import hashlib
import json
import os
from pathlib import Path
import threading
from app.core.library_preferences import is_custom_id

CONFIG = Path(__file__).resolve().parents[2]/"cache"/"library_sources.json"
# Paquet AUTONOME (installé chez quelqu'un d'autre) : fichier PACKAGED à la racine du
# serveur, ou CV_PACKAGED=1. Les dossiers « historiques » de ce PC (D:\, F:\, partages…)
# ne servent alors JAMAIS de défaut : l'utilisateur ajoute ses propres bibliothèques.
PACKAGED = bool(os.environ.get("CV_PACKAGED")) or (Path(__file__).resolve().parents[2] / "PACKAGED").exists()
KINDS = {"movies", "series", "music", "clips", "youtube", "other"}   # « other » : bibliothèque privée (accès par compte)
_lock = threading.RLock()


def entries(config=None):
    try:
        raw=json.loads(Path(config or CONFIG).read_text(encoding="utf-8"))
        return [r for r in raw.get("sources",[]) if isinstance(r,dict) and
                (r.get("kind") in KINDS or is_custom_id(r.get("kind")))]
    except (OSError, ValueError): return []


def legacy_defaults(defaults):
    """Dossiers par défaut de l'installation d'origine ; aucun dans un paquet autonome."""
    return []  # dépôt public : chaque installation ajoute ses propres dossiers


def first_path(kind, fallback, config=None):
    """Premier dossier configuré pour [kind] (activé), sinon [fallback]."""
    for row in entries(config):
        if row["kind"] == kind and row.get("enabled", True) and row.get("path"):
            return row["path"]
    return fallback


def paths(kind, defaults, config=None):
    result=list(map(str,defaults))
    for row in entries(config):
        if row["kind"] == kind and row.get("enabled",True) and row.get("path"):
            if os.path.normcase(row["path"]) not in [os.path.normcase(p) for p in result]: result.append(row["path"])
    return result


def add(kind, path, config=None):
    if (kind not in KINDS and not is_custom_id(kind)) or not isinstance(path,str) or not os.path.isabs(path) or "\x00" in path:
        raise ValueError("Choisis un chemin absolu et une catégorie valide")
    path=os.path.normpath(path.strip())
    item={"id":hashlib.sha256((kind+os.path.normcase(path)).encode()).hexdigest()[:20],
          "kind":kind,"path":path,"enabled":True}
    with _lock:
        rows=entries(config)
        rows=[r for r in rows if r.get("id")!=item["id"]]+[item]
        target=Path(config or CONFIG)
        target.parent.mkdir(parents=True,exist_ok=True)
        temp=target.with_suffix(".tmp")
        temp.write_text(json.dumps({"sources":rows},ensure_ascii=True),encoding="utf-8")
        temp.replace(target)
    return item


def remove(source_id, config=None):
    with _lock:
        target=Path(config or CONFIG)
        rows=[r for r in entries(config) if r.get("id")!=source_id]
        target.parent.mkdir(parents=True,exist_ok=True)
        temp=target.with_suffix(".tmp")
        temp.write_text(json.dumps({"sources":rows},ensure_ascii=True),encoding="utf-8")
        temp.replace(target)


def under(path, roots):
    path=os.path.normcase(os.path.abspath(path))
    return any(path.startswith(os.path.normcase(os.path.abspath(r)).rstrip("\\/")+os.sep) for r in roots)
