# -*- coding: utf-8 -*-
"""Récupère Inter 4.1 (licence OFL) depuis la release OFFICIELLE rsms/inter et
pose les fichiers web dans static_next/fonts/ (DESIGN_SYSTEM §3.4, D12).

Source unique acceptée : https://github.com/rsms/inter/releases/download/v4.1/Inter-4.1.zip
(aucun miroir, aucun CDN tiers). Contrôles avant d'écrire quoi que ce soit :
  - l'archive est un zip valide et contient web/InterVariable.woff2,
    web/InterVariable-Italic.woff2 et LICENSE.txt ;
  - chaque .woff2 commence par la signature « wOF2 » ;
  - la licence mentionne bien « SIL Open Font License ».
Les empreintes SHA-256 sont affichées (à noter dans le rapport de lot).

Usage :
  python tools/fetch_inter.py            # web : static_next/fonts/
  python tools/fetch_inter.py --apk      # + instances statiques TTF pour l'APK
                                          #   (flutter_app/assets/fonts/, lot A0)
  python tools/fetch_inter.py --zip C:\\chemin\\Inter-4.1.zip   # archive déjà téléchargée

Une fois les fichiers posés : dans static_next/index.html, activer le <link>
fonts.css + le preload, et retirer le <link> Google Fonts (§10.2.1).
"""
import hashlib
import io
import os
import sys
import urllib.request
import zipfile

URL = "https://github.com/rsms/inter/releases/download/v4.1/Inter-4.1.zip"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WEB_DIR = os.path.join(ROOT, "static_next", "fonts")
APK_DIR = os.path.join(ROOT, "flutter_app", "assets", "fonts")

WEB_FILES = {
    "web/InterVariable.woff2": "InterVariable.woff2",
    "web/InterVariable-Italic.woff2": "InterVariable-Italic.woff2",
    "LICENSE.txt": "LICENSE.txt",
}
# Instances statiques pour Flutter (familles Inter + InterDisplay, §3.4)
APK_FILES = {
    "extras/ttf/Inter-Regular.ttf": "Inter-Regular.ttf",
    "extras/ttf/Inter-Medium.ttf": "Inter-Medium.ttf",
    "extras/ttf/Inter-SemiBold.ttf": "Inter-SemiBold.ttf",
    "extras/ttf/Inter-Bold.ttf": "Inter-Bold.ttf",
    "extras/ttf/InterDisplay-ExtraBold.ttf": "InterDisplay-ExtraBold.ttf",
    "extras/ttf/InterDisplay-Black.ttf": "InterDisplay-Black.ttf",
    "LICENSE.txt": "LICENSE.txt",
}


def _find(zf, suffix):
    """Chemin réel dans l'archive (la racine du zip peut varier d'une release à l'autre)."""
    for n in zf.namelist():
        if n.replace("\\", "/").endswith(suffix):
            return n
    raise SystemExit("ERREUR : %s absent de l'archive" % suffix)


def _check(name, data):
    if name.endswith(".woff2") and data[:4] != b"wOF2":
        raise SystemExit("ERREUR : %s n'a pas la signature wOF2 (%r)" % (name, data[:4]))
    if name.endswith(".ttf") and data[:4] not in (b"\x00\x01\x00\x00", b"true"):
        raise SystemExit("ERREUR : %s n'est pas un TrueType (%r)" % (name, data[:4]))
    if name.endswith("LICENSE.txt") and b"SIL Open Font License" not in data:
        raise SystemExit("ERREUR : LICENSE.txt ne mentionne pas la licence OFL")


def _extract(zf, mapping, dest):
    os.makedirs(dest, exist_ok=True)
    blobs = {}
    for src, out in mapping.items():
        data = zf.read(_find(zf, src))
        _check(out, data)
        blobs[out] = data
    # Tout est vérifié : on écrit seulement maintenant (jamais de pose partielle)
    for out, data in blobs.items():
        p = os.path.join(dest, out)
        with open(p, "wb") as f:
            f.write(data)
        print("  %-32s %8d o  sha256 %s" % (out, len(data), hashlib.sha256(data).hexdigest()))


def main():
    args = sys.argv[1:]
    if "--zip" in args:
        with open(args[args.index("--zip") + 1], "rb") as f:
            raw = f.read()
    else:
        print("Téléchargement", URL)
        req = urllib.request.Request(URL, headers={"User-Agent": "CineVault-fetch-inter"})
        with urllib.request.urlopen(req, timeout=120) as r:
            raw = r.read()
    if raw[:2] != b"PK":
        raise SystemExit("ERREUR : la réponse n'est pas une archive zip")
    zf = zipfile.ZipFile(io.BytesIO(raw))
    print("Web ->", WEB_DIR)
    _extract(zf, WEB_FILES, WEB_DIR)
    if "--apk" in args:
        print("APK ->", APK_DIR)
        _extract(zf, APK_FILES, APK_DIR)
    print("OK")


if __name__ == "__main__":
    main()
