"""Place the optional, isolated lyrics runtime on the configured cache disk.

This installer copies an already prepared local Python package directory. It
never changes global Python packages, downloads media, or touches music files.
The server never installs packages or downloads models by itself.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat


def no_links(path):
    for item in (path, *path.parents):
        try:
            info = item.lstat()
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(info.st_mode) or getattr(info, 'st_file_attributes', 0) & 0x400:
            raise ValueError('Links and junctions are not accepted')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    config = json.loads((root / 'app/data/music_lyrics_alignment.json').read_text(encoding='utf-8'))
    target = Path(config['runtime_path']).absolute()
    source = args.source.absolute()
    no_links(source); no_links(target)
    if not source.is_relative_to(root) or not source.is_dir():
        raise ValueError('Expected a prepared package folder within this project')
    if (target.name != 'lyrics-runtime' or target.parent.name != 'cache video cinevault'
            or target.exists() or source == target):
        raise ValueError('Expected a new dedicated lyrics-runtime cache folder')
    for relative in ('qwen_asr', 'transformers', 'huggingface_hub', 'accelerate'):
        if not (source / relative).is_dir():
            raise ValueError('Incomplete isolated lyrics runtime')
    files = []
    for folder, directories, names in os.walk(source, followlinks=False):
        base = Path(folder)
        no_links(base)
        for name in directories:
            no_links(base / name)
        for name in names:
            path = base / name
            no_links(path)
            files.append(path)
    manifest = {'version': 1, 'role': 'cinevault-music-lyrics-runtime', 'files': {}}
    target.mkdir(parents=True, exist_ok=False)
    for path in files:
        relative = path.relative_to(source)
        if '__pycache__' in relative.parts or path.suffix == '.pyc':
            continue
        destination = target / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, destination)
        manifest['files'][relative.as_posix()] = hashlib.sha256(destination.read_bytes()).hexdigest()
    manifest['total_bytes'] = sum((target / name).stat().st_size for name in manifest['files'])
    (target / '.cinevault-lyrics-runtime.json').write_text(json.dumps(manifest, indent=2), encoding='utf-8')
    print(json.dumps({'ok': True, 'files': len(manifest['files']), 'bytes': manifest['total_bytes'],
                      'target': str(target)}))


if __name__ == '__main__':
    main()
