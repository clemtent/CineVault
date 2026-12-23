"""File GPU autonome ; ne lance ni n’importe jamais le serveur."""
from pathlib import Path
import argparse
import json
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from app.core import music_lyrics_auto as auto
from app.core.music_lyrics_alignment import LyricsAlignment


def main():
    import os
    if os.name=='nt':
        import ctypes
        ctypes.windll.kernel32.SetPriorityClass(ctypes.windll.kernel32.GetCurrentProcess(),0x4000)
    parser = argparse.ArgumentParser()
    parser.add_argument('--loop', action='store_true')
    parser.add_argument('--inventory-only', action='store_true')
    args = parser.parse_args()
    folder = auto.cache_root(); folder.mkdir(parents=True, exist_ok=True)
    # Même primitive de verrouillage que l’aligneur ; propriétaire distinct.
    owner = LyricsAlignment(ROOT)
    with owner._file_lock('.auto-worker.lock') as acquired:
        if not acquired:
            print('Un travailleur de paroles est déjà actif.', flush=True)
            return
        next_scan = 0
        while True:
            if time.time() >= next_scan:
                print(json.dumps(auto.discover(), ensure_ascii=True), flush=True)
                next_scan = time.time()+300
            if args.inventory_only: break
            state = auto.run_once()
            if not args.loop: break
            time.sleep(15 if state in ('idle','gpu_busy','playback') else 3)


if __name__ == '__main__': main()
