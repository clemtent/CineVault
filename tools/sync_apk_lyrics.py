"""Copie contrôlée du moteur web de paroles et de ses sources/licences dans l'APK."""
from pathlib import Path
import argparse
import hashlib
import json
import shutil
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'static_next'
TARGET = ROOT / 'flutter_app/assets/lyrics'
FILES = [
    'js/lyrics-timing.js', 'js/animated-lyrics.js', 'js/lyric-word-effects.js',
    'js/lyric-cinema.js', 'js/lyric-expression.js', 'js/lyric-natural-effects.js',
    'js/music-fluid-background.js', 'css/animated-lyrics.css',
    'css/lyric-word-effects.css', 'css/lyric-cinema.css', 'css/lyric-expression.css',
    'css/lyric-natural-effects.css',
]
FILES += [p.relative_to(SOURCE).as_posix() for p in
          (SOURCE / 'vendor/spicy-motion').rglob('*') if p.is_file()]

def sync():
    hashes = {}
    for name in FILES:
        src, dst = SOURCE / name, TARGET / name
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
        hashes[name] = hashlib.sha256(src.read_bytes()).hexdigest()
        assert src.read_bytes() == dst.read_bytes(), name
    (TARGET / 'sources.json').write_text(json.dumps({
        'source': 'static_next', 'identical_to_web': True, 'files': hashes,
    }, indent=2), encoding='utf-8')
    print(f'{len(hashes)} fichiers du moteur web et licences copiés et vérifiés.')

def verify_apk(path):
    """Refuse une livraison issue d'un ancien cache, même si sa version est neuve."""
    manifest = json.loads((TARGET / 'sources.json').read_text(encoding='utf-8'))
    with zipfile.ZipFile(path) as archive:
        prefix = 'assets/flutter_assets/assets/lyrics/'
        for name, expected in manifest['files'].items():
            assert hashlib.sha256((SOURCE / name).read_bytes()).hexdigest() == expected, name
        files = [p for p in TARGET.rglob('*') if p.is_file()]
        for file in files:
            name = file.relative_to(TARGET).as_posix()
            try:
                bundled = archive.read(prefix + name)
            except KeyError:
                raise SystemExit(f'APK périmée : fichier absent — {name}') from None
            if bundled != file.read_bytes():
                raise SystemExit(f'APK périmée : fichier différent — {name}')
        native_libs = [n for n in archive.namelist() if n.endswith('/libapp.so')]
        if not native_libs:
            raise SystemExit('APK invalide : aucun programme Flutter natif')
        for name in native_libs:
            program = archive.read(name)
            if b'assets/lyrics/index.html' not in program or b'CineLyrics' not in program:
                raise SystemExit(f'APK périmée : intégration native des paroles absente — {name}')
    print(f'{len(files)} fichiers de paroles présents et identiques dans {path}.')

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify-apk', type=Path, help='Vérifier le paquet final sans modifier les sources')
    args = parser.parse_args()
    if args.verify_apk:
        verify_apk(args.verify_apk)
    else:
        sync()
