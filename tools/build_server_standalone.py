"""Paquet AUTONOME du serveur CinéVault (Windows) : rien à installer chez l'utilisateur.

    dist/serveur/CineVault-Serveur-Autonome-<version>/
        CineVault-Serveur.exe (+ DLL Flutter)   console de supervision (point d'entrée)
        server-config.json                      chemins RELATIFS : server / runtime\\python
        server_process_control.py
        server/                                 code du serveur (sans aucune donnée perso)
        runtime/python/                         CPython complet + bibliothèques du serveur
        runtime/ffmpeg/                         ffmpeg.exe + ffprobe.exe (GPL v3) + licences
        LICENCES-TIERS.txt

Ne copie JAMAIS : cache/ (bases, comptes, clés), users.db, logs/, remote_config.json,
static/uploads (avatars), keystores/, dist/, ni la bibliothèque privée.

VERSION PUBLIQUE (celle qu'on distribue) : --public
    dist/serveur/CineVault-Serveur-Public-<version>/
  - Régie recompilée dans une COPIE temporaire avec --dart-define=CINEVAULT_PUBLIC=true :
    ton dossier build/ de la Régie reste intact ;
  - sans app/core/personal_keys.py : aucune clé perso (TMDB, Spotify, RapidAPI, Genius,
    Last.fm). Chaque installation saisit sa clé TMDB dans l'assistant de premier lancement ;
  - contrôle final : le paquet est REFUSÉ (et supprimé) si une clé perso s'y trouve encore.

usage : .venv\\Scripts\\python.exe tools\\build_server_standalone.py [--public] [--ffmpeg DOSSIER_BIN] [--zip]
"""
from __future__ import annotations

import argparse
import fnmatch
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CONSOLE = ROOT / "server_console"
CONSOLE_RELEASE = CONSOLE / "build" / "windows" / "x64" / "runner" / "Release"

# ── Code du serveur ──────────────────────────────────────────────────────────
SERVER_DIRS = ["app", "static", "templates", "tools"]
SKIP_ALWAYS = ["__pycache__", "*.pyc", "*.pyo", ".pytest_cache", "*.bak", "*.log", "*.tmp", "*.part"]
SKIP_IN = {
    # Données de l'utilisateur ou de développement : jamais livrées.
    "static": ["uploads", "design-preview", "data/livetv-requested.json"],
    "tools": ["test_*.py", "*_test.py", "build_*.ps1", "build_server_standalone.py", "android_tv_preview.dart"],
    "app": [],
    "templates": [],
}
ROOT_FILE_DENY = ["_*", "debug_*", "diag*.py", "check_*.py",
                  "force_rescan_series.py"]
# Version publique : en plus, jamais les clés personnelles de ce PC.
# Outils de publication (installateur, export du dépôt public) : jamais dans le paquet du serveur.
PUBLIC_SKIP_IN = {"app": ["core/personal_keys.py"],
                  "tools": ["installer", "public_repo", "export_public_repo.py"]}
# Script DDNS autonome (ton nom de domaine), inutile au serveur.
PUBLIC_ROOT_DENY = ["ddns_updater.py"]
PUBLIC_DEFINE = "CINEVAULT_PUBLIC=true"
# Marqueurs interdits dans la version publique (aucun dans le dépôt public).
PRIVATE_MARKERS: list[bytes] = []
ROOT_FILE_KEEP_TXT = ["requirements.txt"]

# ── Python ──────────────────────────────────────────────────────────────────
STDLIB_SKIP = ["site-packages", "test", "idlelib", "tkinter", "turtledemo", "ensurepip", "lib2to3",
               "venv", "__pycache__", "unittest/test", "turtle.py"]
SITE_SKIP = ["PyQt6", "PyQt6-*", "PyQt6_*", "pyqt6*", "setuptools", "setuptools-*",
             "_distutils_hack", "distutils-precedence.pth", "pytest*", "_pytest", "pluggy*", "iniconfig*",
             "__pycache__"]


def _skip(rel: str, patterns: list[str]) -> bool:
    parts = rel.replace("\\", "/").split("/")
    for pattern in patterns:
        if "/" in pattern:
            if rel.replace("\\", "/") == pattern or rel.replace("\\", "/").startswith(pattern + "/"):
                return True
        elif any(fnmatch.fnmatch(part, pattern) for part in parts):
            return True
    return False


def copy_tree(src: Path, dst: Path, patterns: list[str]) -> int:
    total = 0
    for path in src.rglob("*"):
        rel = path.relative_to(src).as_posix()
        if _skip(rel, patterns + SKIP_ALWAYS):
            continue
        target = dst / rel
        if path.is_dir():
            target.mkdir(parents=True, exist_ok=True)
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)
        total += path.stat().st_size
    return total


def build_server(dest: Path, public: bool = False) -> int:
    server = dest / "server"
    server.mkdir(parents=True, exist_ok=True)
    total = 0
    deny = ROOT_FILE_DENY + (PUBLIC_ROOT_DENY if public else [])
    for item in sorted(ROOT.glob("*.py")):
        if any(fnmatch.fnmatch(item.name, p) for p in deny):
            continue
        shutil.copy2(item, server / item.name)
        total += item.stat().st_size
    for name in ROOT_FILE_KEEP_TXT:
        shutil.copy2(ROOT / name, server / name)
    for name in SERVER_DIRS:
        skip = SKIP_IN.get(name, []) + (PUBLIC_SKIP_IN.get(name, []) if public else [])
        total += copy_tree(ROOT / name, server / name, skip)
    # Version de l'appli annoncée aux clients (/api/app-version lit ce fichier).
    (server / "flutter_app").mkdir(exist_ok=True)
    shutil.copy2(ROOT / "flutter_app" / "pubspec.yaml", server / "flutter_app" / "pubspec.yaml")
    for empty in ("cache", "logs", "static/uploads/avatars", "media"):
        (server / empty).mkdir(parents=True, exist_ok=True)
    # Marqueur lu par app/core/library_sources.py : aucun dossier par défaut de ce PC.
    (server / "PACKAGED").write_text("Paquet autonome CinéVault Serveur", encoding="utf-8")
    return total


def build_python(dest: Path) -> int:
    home = Path(sys.base_prefix)
    venv_site = Path(sys.prefix) / "Lib" / "site-packages"
    if not (home / "python.exe").is_file():
        raise SystemExit(f"Python de base introuvable : {home}")
    out = dest / "runtime" / "python"
    out.mkdir(parents=True, exist_ok=True)
    total = 0
    for item in home.iterdir():
        if item.is_file() and (item.suffix.lower() in (".exe", ".dll") or item.name == "LICENSE.txt"):
            if item.name.lower().startswith(("python", "vcruntime", "pythonw")) or item.name == "LICENSE.txt":
                shutil.copy2(item, out / item.name)
                total += item.stat().st_size
    total += copy_tree(home / "DLLs", out / "DLLs", ["_tkinter.pyd", "tcl*.dll", "tk*.dll"])
    total += copy_tree(home / "Lib", out / "Lib", STDLIB_SKIP)
    total += copy_tree(venv_site, out / "Lib" / "site-packages", SITE_SKIP)
    # Le serveur se lance avec `python.exe -u server.py` : pas de ._pth (site-packages normal).
    return total


def _lib_version(readme: str, name: str) -> str:
    """Version d'une bibliothèque d'après README-build.txt de gyan.dev (« x264 v0.165… »)."""
    found = re.search(rf"^{name}\s+(\S+)", readme, re.M)
    return found.group(1) if found else "(version : voir README-build.txt)"


def build_ffmpeg(dest: Path, ffmpeg_bin: Path) -> int:
    out = dest / "runtime" / "ffmpeg"
    out.mkdir(parents=True, exist_ok=True)
    total = 0
    for name in ("ffmpeg.exe", "ffprobe.exe"):
        src = ffmpeg_bin / name
        if not src.is_file():
            raise SystemExit(f"{name} introuvable dans {ffmpeg_bin}")
        shutil.copy2(src, out / name)
        total += src.stat().st_size
    pkg = ffmpeg_bin.parent
    for name in ("LICENSE", "README.txt"):
        if (pkg / name).is_file():
            shutil.copy2(pkg / name, out / ("LICENSE.txt" if name == "LICENSE" else "README-build.txt"))
    version = subprocess.run([str(out / "ffmpeg.exe"), "-hide_banner", "-version"], capture_output=True,
                             text=True, errors="replace").stdout.splitlines()[0]
    readme = (pkg / "README.txt").read_text(errors="replace") if (pkg / "README.txt").is_file() else ""
    source = re.search(r"Source Code:\s*(\S+)", readme)
    (out / "SOURCES.txt").write_text(
        "FFmpeg livré avec CinéVault Serveur\n"
        f"{version}\n\n"
        "Licence : GNU GPL version 3 (voir LICENSE.txt). FFmpeg est un programme séparé, lancé par\n"
        "CinéVault en sous-processus ; il n'est pas modifié.\n\n"
        f"Code source exact de cette version : {source.group(1) if source else 'https://ffmpeg.org/download.html'}\n"
        "Configuration et bibliothèques : README-build.txt (build www.gyan.dev).\n\n"
        "Encodeurs GPL inclus dans ce FFmpeg (licence GNU GPL v2 ou plus) :\n"
        f"  x264 {_lib_version(readme, 'x264')} — source : https://code.videolan.org/videolan/x264\n"
        f"  x265 {_lib_version(readme, 'x265')} — source : https://bitbucket.org/multicoreware/x265_git\n"
        "Les autres bibliothèques et leurs versions sont listées dans README-build.txt.\n\n"
        "Sur demande, CinéVault fournit une copie du code source correspondant pendant au moins\n"
        "trois ans après la distribution de cette version.\n",
        encoding="utf-8")
    return total


NOTICES = """CinéVault Serveur — composants et services tiers
=================================================

CinéVault Serveur est un logiciel indépendant. Il n'est ni produit, ni approuvé, ni
certifié par les projets et services nommés ci-dessous. CinéVault ne fournit aucun film,
aucune série ni aucune chaîne : il organise et diffuse les fichiers de la personne qui
l'installe, sur son propre ordinateur.


1. Logiciels livrés dans ce paquet
----------------------------------

FFmpeg — runtime\\ffmpeg\\ffmpeg.exe et ffprobe.exe
  Licence : GNU GPL version 3 (runtime\\ffmpeg\\LICENSE.txt). Build « full » de
  www.gyan.dev, compilé avec --enable-gpl et --enable-version3, sans composant « nonfree ».
  Il inclut notamment deux encodeurs sous GNU GPL v2 ou plus :
    - x264 (H.264) : https://code.videolan.org/videolan/x264
    - x265 (HEVC)  : https://bitbucket.org/multicoreware/x265_git
  Versions exactes, liste complète des bibliothèques et accès au code source :
  runtime\\ffmpeg\\SOURCES.txt et runtime\\ffmpeg\\README-build.txt.
  FFmpeg est un programme séparé, lancé par CinéVault en sous-processus ; il n'est pas modifié.

yt-dlp — runtime\\python\\Lib\\site-packages\\yt_dlp
  Licence : The Unlicense (domaine public). https://github.com/yt-dlp/yt-dlp
  Sert aux clips et extraits vidéo de YouTube. Chaque personne qui l'utilise reste
  responsable du respect des conditions d'utilisation de YouTube et du droit d'auteur.

CPython — runtime\\python : licence PSF (runtime\\python\\LICENSE.txt).

Bibliothèques Python — runtime\\python\\Lib\\site-packages (Flask, Waitress, Requests…) :
  chacune avec sa licence dans son dossier *.dist-info.

Console Régie — CineVault-Serveur.exe et ses DLL : Flutter (licence BSD) et ses greffons
  (window_manager, tray_manager, file_selector, screen_retriever : licences MIT ou BSD).


2. Données et services en ligne
-------------------------------

TMDB (The Movie Database) — affiches, résumés, distributions, bandes-annonces.
  This product uses the TMDB API but is not endorsed or certified by TMDB.
  Ce produit utilise l'API TMDB, mais n'est ni approuvé ni certifié par TMDB.
  Chaque installation utilise SA PROPRE clé TMDB gratuite (assistant de premier lancement,
  ou Paramètres → Bibliothèques), soumise aux conditions de TMDB :
  https://www.themoviedb.org/api-terms-of-use

iptv-org — TV en direct : listes publiques de chaînes en libre accès.
  https://github.com/iptv-org/iptv — licence The Unlicense (domaine public).
  CinéVault ne fournit aucune chaîne : il relaie, pour le foyer, des flux publics listés par
  ce projet. Les flux et les programmes restent la propriété de leurs diffuseurs.

Guides TV — guides XMLTV publics (xmltvfr.fr, epgshare01.online, epg.pw, epg.kanya.io…),
  propriété de leurs auteurs respectifs.

YouTube — lecture de clips et d'extraits avec yt-dlp, selon les conditions de YouTube.

Services facultatifs — Spotify, Genius, Last.fm et RapidAPI (Shazam, Rotten Tomatoes) ne
  sont utilisés que si la personne fournit ses propres clés (variables d'environnement).
  La version publique n'en contient aucune.
"""


def write_notices(dest: Path) -> None:
    (dest / "LICENCES-TIERS.txt").write_text(NOTICES, encoding="utf-8")


def find_flutter() -> str:
    found = shutil.which("flutter") or shutil.which("flutter.bat")
    if found:
        return found
    default = Path(r"C:\flutter\bin\flutter.bat")
    if default.is_file():
        return str(default)
    raise SystemExit("flutter introuvable : --flutter <chemin de flutter.bat>")


def build_public_console(work: Path, flutter: str) -> Path:
    """Compile la Régie PUBLIQUE dans une copie de server_console : le dossier build/ de la
    Régie perso n'est jamais touché. Retourne le dossier Release."""
    copy = work / "server_console"
    # Sans les fichiers générés (build, .dart_tool, liens « ephemeral » des greffons) : Flutter
    # les recrée ; copiés, les liens font échouer la compilation.
    shutil.copytree(CONSOLE, copy, symlinks=True, ignore=shutil.ignore_patterns(
        "build", ".dart_tool", "ephemeral", ".idea", "*.iml", "flutter_*.log"))
    print("Régie publique : flutter build windows --release --dart-define=" + PUBLIC_DEFINE, flush=True)
    subprocess.run([flutter, "build", "windows", "--release", "--dart-define=" + PUBLIC_DEFINE],
                   cwd=copy, check=True)
    release = copy / "build" / "windows" / "x64" / "runner" / "Release"
    if not (release / "CineVault-Serveur.exe").is_file():
        raise SystemExit("Compilation de la Régie publique : CineVault-Serveur.exe absent.")
    return release


def public_readme(text: str) -> str:
    """LIRE-MOI de la version publique : identique (rien à retirer dans le dépôt public)."""
    return text


def build_console(dest: Path, release: Path = CONSOLE_RELEASE, public: bool = False) -> None:
    exe = release / "CineVault-Serveur.exe"
    if not exe.is_file():
        raise SystemExit("Console non compilée : cd server_console ; flutter build windows --release")
    copy_tree(release, dest, [])
    shutil.copy2(ROOT / "tools" / "server_process_control.py", dest / "server_process_control.py")
    readme = (CONSOLE / "LIRE-MOI.md").read_text(encoding="utf-8")
    (dest / "LIRE-MOI.md").write_text(public_readme(readme) if public else readme, encoding="utf-8")
    config = {"root": "server", "python": r"runtime\python\python.exe", "port": 5174,
              "autoStart": True, "closeToTray": True, "packaged": True}
    if public:
        config["edition"] = "public"
    (dest / "server-config.json").write_text(json.dumps(config, indent=2), encoding="utf-8")


def _personal_values() -> dict[str, str]:
    """Nom → valeur des secrets de app/core/personal_keys.py (clés et mots de passe de ce PC)."""
    path = ROOT / "app" / "core" / "personal_keys.py"
    if not path.is_file():
        return {}
    values: dict = {}
    exec(compile(path.read_text(encoding="utf-8"), str(path), "exec"), values)
    return {k: v.strip() for k, v in values.items()
            if k.isupper() and isinstance(v, str) and len(v.strip()) >= 8}


def personal_secrets() -> list[str]:
    """Valeurs de app/core/personal_keys.py (clés perso de ce PC), à bannir du paquet public."""
    return sorted(set(_personal_values().values()))


def _secret_label(secret: str, names: dict[str, str]) -> str:
    # Jamais un morceau du secret dans un message : seulement le nom de sa variable.
    return "clé perso " + names.get(secret, "(valeur fournie)")


def audit_public(dest: Path, secrets: list[str]) -> list[str]:
    """Problèmes de la version publique : fichier ou valeur de clés perso
    dans n'importe quel fichier du paquet (code, Régie compilée, runtime). Vide = paquet sain."""
    problems = []
    if any(dest.rglob("personal_keys.py")):
        problems.append("app/core/personal_keys.py est dans le paquet")
    names = {value: name for name, value in _personal_values().items()}
    keys = [(s.encode("utf-8"), _secret_label(s, names)) for s in secrets]
    markers = [(m, "trace privée " + m.decode("latin-1")) for m in PRIVATE_MARKERS]
    for path in dest.rglob("*"):
        if not path.is_file():
            continue
        rel = path.relative_to(dest)
        # Marqueurs : Régie et serveur (pas runtime\) ; clés perso : partout.
        needles = keys + ([] if rel.parts[0] == "runtime" else markers)
        data = path.read_bytes()
        for needle, label in needles:
            if needle in data:
                problems.append(f"{label} dans {rel}")
    return problems


def main() -> None:
    parser = argparse.ArgumentParser()
    default_ffmpeg = next(iter(sorted(
        (Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft" / "WinGet" / "Packages").glob(
            "Gyan.FFmpeg*/*/bin"), reverse=True)), None)
    parser.add_argument("--ffmpeg", type=Path, default=default_ffmpeg, help="dossier bin de ffmpeg (GPL, sans nonfree)")
    parser.add_argument("--zip", action="store_true")
    parser.add_argument("--out", type=Path, default=None)
    parser.add_argument("--public", action="store_true",
                        help="version publique : sans clés perso (contrôlée avant d'être gardée)")
    parser.add_argument("--console-release", type=Path, default=None,
                        help="dossier Release d'une Régie déjà compilée (avec --public : compilée avec "
                             "--dart-define=" + PUBLIC_DEFINE + ")")
    parser.add_argument("--flutter", default=None, help="chemin de flutter.bat (version publique)")
    args = parser.parse_args()
    if not args.ffmpeg:
        raise SystemExit("ffmpeg introuvable : --ffmpeg <dossier bin>")
    version = re.search(r"^version:\s*([0-9.]+)", (CONSOLE / "pubspec.yaml").read_text(encoding="utf-8"), re.M).group(1)
    edition = "Public" if args.public else "Autonome"
    dest = args.out or ROOT / "dist" / "serveur" / f"CineVault-Serveur-{edition}-{version}"
    secrets = personal_secrets() if args.public else []
    with tempfile.TemporaryDirectory(prefix="cv-public-", ignore_cleanup_errors=True) as work:
        release = args.console_release or CONSOLE_RELEASE
        if args.public and not args.console_release:
            release = build_public_console(Path(work), args.flutter or find_flutter())
        if dest.exists():
            shutil.rmtree(dest)
        dest.mkdir(parents=True)
        build_console(dest, release, public=args.public)
    sizes = {"serveur": build_server(dest, public=args.public), "python": build_python(dest),
             "ffmpeg": build_ffmpeg(dest, args.ffmpeg)}
    write_notices(dest)
    for key, value in sizes.items():
        print(f"{key:8} {value / 1e6:8.1f} Mo")
    if args.public:
        problems = audit_public(dest, secrets)
        if problems:
            shutil.rmtree(dest, ignore_errors=True)
            raise SystemExit("Version publique REFUSÉE et supprimée :\n  " + "\n  ".join(problems))
        print(f"Contrôle public OK : aucune des {len(secrets)} clés perso.")
    print(dest)
    if args.zip:
        archive = shutil.make_archive(str(dest), "zip", dest)
        print(archive)


if __name__ == "__main__":
    main()
