"""Enrichit le catalogue entier en processus séparé, sans charger le serveur."""
from pathlib import Path
import argparse,json,os,sys,time

root=Path(__file__).resolve().parents[1];sys.path.insert(0,str(root))
import music_physical_editions as physical
import music_vinyl_metadata as metadata


def main():
    parser=argparse.ArgumentParser();parser.add_argument('--all',action='store_true');parser.add_argument('--limit',type=int,default=10)
    parser.add_argument('--idle-delay',type=float,default=.3);args=parser.parse_args()
    lease=physical.acquire_job(root,'music-edition-enrichment-v2.lock')
    if lease is None:
        print(json.dumps({'event':'already_running','version':physical.VERSION}),flush=True);return
    worker=metadata.Worker(root,root/'cache/music.db');s=worker.store;pages=0
    (root/'cache/music-editions-enrichment-v2.pid').write_text(str(os.getpid()),encoding='ascii')
    while True:
        page=physical.discover_page(s,root/'cache/music.db');pages+=1
        if page['done']:break
    # Réutilise les identités vinyles documentées de l'ancien catalogue ; les scans
    # restent à rechercher et ne sont jamais fabriqués à partir d'une couleur.
    old=root/'cache/music_vinyl_metadata.sqlite3'
    if old.exists():
        import sqlite3
        with sqlite3.connect(old.as_uri()+'?mode=ro',uri=True) as c:
            for key,artist,album,raw in c.execute("SELECT key,artist,album,result FROM albums WHERE status='found'"):
                if s.get(artist,album).get('status')=='found':continue
                data=json.loads(raw)
                if data.get('reason')!='documented_vinyl_edition':continue
                s.ensure([{'artist':artist,'album':album}]);s.save({'key':key},{**data,'artist':artist,'album':album,'media_type':'vinyl','physical_version':1,'artwork':{},'artwork_status':'pending'},retry_after=0)
    print(json.dumps({'event':'started','pid':os.getpid(),'inventory_pages':pages,'all':args.all,'version':physical.VERSION,'catalogue_before_scans':True}),flush=True)
    completed=0;reported=0
    while args.all or completed<args.limit:
        outcome=worker.process_one()
        if outcome is None:
            if not args.all:break
            time.sleep(30);continue
        completed+=1
        if time.monotonic()-reported>60:
            with s.connect() as c:
                counts={r['status']:r['n'] for r in c.execute('SELECT status,COUNT(*) n FROM albums GROUP BY status')}
                supports={'vinyl':0,'cd':0,'both':0}
                for row in c.execute("SELECT result FROM albums WHERE status='found'"):
                    formats=physical.available_formats(json.loads(row['result']))
                    for kind in formats:supports[kind]+=1
                    supports['both']+=len(formats)==2
            print(json.dumps({'event':'progress','counts':counts,'formats':supports,'current':s.state('current_album'),'last':outcome},ensure_ascii=True),flush=True);reported=time.monotonic()
        time.sleep(max(.25,args.idle_delay,min(300,outcome.get('cooldown',0))))
    physical.release_job(lease)


if __name__=='__main__':main()
