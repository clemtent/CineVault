"""Embarque les vrais composants web de bibliothèque, sans serveur ni lecteur web."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'static_next'
TARGET = ROOT / 'flutter_app/assets/media'
FILES = [
    'js/api.js', 'js/music.js', 'js/music-library-crates.js',
    'js/music-physical-editions.js', 'js/vinyl-appearance.js',
    'js/music-gallery-background.js', 'js/saga-collection.js', 'js/saga-dossier.js',
    'js/live-render.js',
    'js/music-insights.js', 'css/music-insights.css',
    'css/tokens.css', 'css/style.css', 'css/cv-legacy.css', 'css/components.css',
    'css/catalog.css', 'css/sections.css', 'css/motion.css',
    'css/music-collections.css', 'css/music-library-crates.css',
    'css/music-library-chrome.css', 'css/music-album-panorama.css',
    'css/music-album-page.css', 'css/music-gallery-background.css',
    'css/music-physical-editions.css', 'css/vinyl-appearance.css',
    'css/physical-media.css', 'css/saga-collection.css', 'css/saga-dossier.css',
    'css/saga-editions.css',
]
FILES += [p.relative_to(SOURCE).as_posix() for directory in ['assets/saga-marks', 'fonts']
          for p in (SOURCE / directory).glob('*') if p.is_file()]


def native_catalog_cards():
    catalog = (SOURCE / 'js/catalog.js').read_text(encoding='utf-8')
    excerpt = catalog[catalog.index('function _uvEntryState('):catalog.index('function _uvGroupOf(')]
    # Flutter envoie le statut du foyer pour chaque entrée du dossier.
    excerpt = excerpt.replace(
        'CvHouseholdRequests.status(e.tmdb_id, e.media_type, e.season)',
        '["pending", "accepted", "not_found", "added"].includes(e.requested)',
    ).replace(
        'CvHouseholdRequests.label(e.tmdb_id, e.media_type, e.requested === "refused" ? "Redemander" : "Demander", e.season, 0, true)',
        'blocked ? "Déjà demandé" : (e.requested === "refused" ? "Redemander" : "Demander")',
    )
    assert 'CvHouseholdRequests' not in excerpt, 'Adapter le statut du foyer au dossier natif'
    return excerpt


def sync():
    hashes = {}
    for name in FILES:
        src, dst = SOURCE / name, TARGET / name
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
        hashes[name] = hashlib.sha256(src.read_bytes()).hexdigest()
    # Les cartes du dossier gardent aussi exactement leur gabarit de catalogue.
    excerpt = native_catalog_cards()
    (TARGET / 'catalog-cards.js').write_text(excerpt, encoding='utf-8')
    # La page APK est en file:// ; les images gardent l'origine du serveur configuré.
    gallery = (SOURCE / 'js/music-gallery-background.js').read_text(encoding='utf-8')
    guard = "url.origin===location.origin&&url.pathname.startsWith('/api/')"
    assert gallery.count(guard) == 1
    gallery = gallery.replace(guard, "url.origin===new URL(API.BASE||location.href).origin&&url.pathname.startsWith('/api/')")
    (TARGET / 'native-gallery.js').write_text(gallery, encoding='utf-8')
    (TARGET / 'sources.json').write_text(json.dumps({
        'source': 'static_next', 'files': hashes,
        'fonts_source': 'https://github.com/rsms/inter/releases/download/v4.1/Inter-4.1.zip',
        'fonts': {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in (TARGET / 'fonts').glob('*') if p.is_file()},
        'catalog_cards_sha256': hashlib.sha256(excerpt.encode()).hexdigest(),
        'native_gallery_sha256': hashlib.sha256(gallery.encode()).hexdigest(),
    }, indent=2), encoding='utf-8')
    print(f'{len(hashes)} composants/styles/visuels web copiés sans modification.')


def verify(path):
    manifest = json.loads((TARGET / 'sources.json').read_text(encoding='utf-8'))
    for name, sha in manifest['files'].items():
        assert hashlib.sha256((SOURCE / name).read_bytes()).hexdigest() == sha, name
    with zipfile.ZipFile(path) as archive:
        files = [p for p in TARGET.rglob('*') if p.is_file()]
        for file in files:
            name = file.relative_to(TARGET).as_posix()
            assert archive.read('assets/flutter_assets/assets/media/' + name) == file.read_bytes(), name
        for name in archive.namelist():
            if name.endswith('/libapp.so'):
                assert b'assets/media/index.html' in archive.read(name), name
    print(f'{len(files)} fichiers de bibliothèque vérifiés dans l’APK.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify-apk', type=Path)
    args = parser.parse_args()
    verify(args.verify_apk) if args.verify_apk else sync()
