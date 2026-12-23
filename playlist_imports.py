"""Import de métadonnées : liens publics ou exports, aperçu puis création privée.

Les chemins des M3U ne sont jamais ouverts et aucun morceau n'est téléchargé.
"""
import base64
from contextlib import closing
import csv
import difflib
import io
import json
import os
from pathlib import Path
import re
import sqlite3
import sys
import time
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from app.core.music_memory import normal

ROOT=Path(__file__).resolve().parent
MAX_TRACKS=5000

# Ce worker est un processus à part (le correctif TLS du serveur n'y est pas chargé). Le magasin de
# certificats Windows de ce PC est incomplet : sans certifi, Spotify échoue en
# « unable to get local issuer certificate » et l'import de playlist ne marche plus.
import ssl
def _tls_context():
    ctx=ssl.create_default_context()
    try:
        import certifi;ctx.load_verify_locations(cafile=certifi.where())
    except Exception:pass
    return ctx
TLS=_tls_context()
SHORT_HOSTS={'spotify.link','deezer.page.link','link.deezer.com'}


def expand_short(url):
    allowed=SHORT_HOSTS|{'open.spotify.com','deezer.com','www.deezer.com'}
    class Redirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self,req,fp,code,msg,headers,newurl):
            parsed=urllib.parse.urlsplit(newurl)
            if parsed.scheme!='https' or parsed.hostname not in allowed or parsed.username or parsed.port not in {None,443}:
                raise ValueError('La redirection de ce lien de playlist n’est pas autorisée.')
            return super().redirect_request(req,fp,code,msg,headers,newurl)
    parsed=urllib.parse.urlsplit(url)
    if parsed.scheme!='https' or parsed.username or parsed.port not in {None,443}:raise ValueError('Lien court invalide.')
    opener=urllib.request.build_opener(urllib.request.HTTPSHandler(context=TLS),Redirect())
    with opener.open(urllib.request.Request(url,headers={'User-Agent':'Mozilla/5.0'}),timeout=6) as response:expanded=response.geturl()
    if urllib.parse.urlsplit(expanded).hostname in SHORT_HOSTS:raise ValueError('Copie le lien complet de la playlist plutôt que le lien court.')
    return expanded


def entry(title,artist='',location=''):
    return dict(title=str(title or '').strip()[:300],artist=str(artist or '').strip()[:300],location=str(location or '')[:1000])


def split_name(value):
    bits=re.split(r'\s+[-–—]\s+',str(value),maxsplit=1)
    return entry(bits[1],bits[0]) if len(bits)==2 else entry(value)


def parse_file(content,filename='playlist.txt'):
    if not isinstance(content,str) or len(content.encode('utf-8'))>2*1024*1024:raise ValueError('Le fichier doit être un texte de moins de 2 Mo.')
    content=content.lstrip('\ufeff').strip();suffix=Path(filename).suffix.lower();rows=[];name=Path(filename).stem
    if suffix=='.json' or content.startswith(('[','{')):
        data=json.loads(content)
        if isinstance(data,dict):name=data.get('name') or data.get('title') or name;data=data.get('tracks',data.get('items',[]))
        if isinstance(data,dict):data=data.get('items',data.get('data',[]))
        if not isinstance(data,list):raise ValueError('Ce JSON ne contient pas une liste de titres.')
        for item in data:
            if isinstance(item,str):rows.append(split_name(item));continue
            if not isinstance(item,dict):continue
            item=item.get('track') or item;artist=item.get('artist') or item.get('artists') or ''
            if isinstance(artist,list):artist=', '.join(x.get('name','') if isinstance(x,dict) else str(x) for x in artist)
            if isinstance(artist,dict):artist=artist.get('name','')
            rows.append(entry(item.get('title') or item.get('name'),artist))
    elif suffix=='.xspf' or content.startswith('<?xml'):
        tree=ET.fromstring(content)
        for track in tree.iter():
            if track.tag.rsplit('}',1)[-1]!='track':continue
            fields={x.tag.rsplit('}',1)[-1]:x.text for x in track}
            rows.append(entry(fields.get('title'),fields.get('creator'),fields.get('location')))
    elif suffix in {'.m3u','.m3u8'} or content.startswith('#EXTM3U'):
        pending=None
        for line in content.splitlines():
            line=line.strip()
            if line.startswith('#PLAYLIST:'):name=line.partition(':')[2].strip()
            elif line.startswith('#EXTINF:'):pending=split_name(line.partition(',')[2])
            elif line and not line.startswith('#'):
                item=pending or split_name(Path(urllib.parse.unquote(line).replace('\\','/')).stem)
                item['location']=line;rows.append(item);pending=None
    elif suffix=='.csv' or (content.splitlines() and any(d in content.splitlines()[0] for d in [',',';','\t']) and any(x in content.splitlines()[0].lower() for x in ['track name','artist','titre','artiste'])):
        try:dialect=csv.Sniffer().sniff(content[:8192],delimiters=',;\t')
        except csv.Error:dialect=csv.excel
        for item in csv.DictReader(io.StringIO(content),dialect=dialect):
            fields={normal(k):v for k,v in item.items() if k}
            title=next((fields[k] for k in ['trackname','title','titre','song','name'] if fields.get(k)), '')
            artist=next((fields[k] for k in ['artistnames','artistname','artist','artiste','artists','creator'] if fields.get(k)), '')
            if title:rows.append(entry(title,artist))
    else:
        rows=[split_name(line.strip()) for line in content.splitlines() if line.strip() and not line.startswith('#')]
    rows=[r for r in rows if r['title']]
    if not rows:raise ValueError('Aucun titre reconnu dans ce fichier.')
    if len(rows)>MAX_TRACKS:raise ValueError('Limite de 5 000 titres : divise cet export en plusieurs fichiers.')
    return str(name)[:80],rows


def fetch_json(url,headers=None,method=None,data=None):
    req=urllib.request.Request(url,headers={'User-Agent':'CineVault/1.0',**(headers or {})},data=data,method=method)
    with urllib.request.urlopen(req,timeout=6,context=TLS) as response:
        raw=response.read(3*1024*1024+1)
    if len(raw)>3*1024*1024:raise ValueError('Réponse de playlist trop volumineuse.')
    return json.loads(raw)


def from_url(url):
    url=str(url or '').strip();parsed=urllib.parse.urlsplit(url);host=(parsed.hostname or '').lower()
    if host in SHORT_HOSTS:
        url=expand_short(url);parsed=urllib.parse.urlsplit(url);host=(parsed.hostname or '').lower()
    warnings=[];rows=[];name='Playlist importée';started=time.monotonic()
    if url.startswith('spotify:playlist:'):host='open.spotify.com';identifier=url.rsplit(':',1)[-1]
    elif host in {'open.spotify.com','www.deezer.com','deezer.com'}:
        match=re.search(r'(?:^|/)playlist/([A-Za-z0-9]+)(?:/|$)',parsed.path)
        if not match:raise ValueError('Colle le lien de la playlist, pas celui d’un titre ou d’un album.')
        identifier=match[1]
    elif host in {'youtube.com','www.youtube.com','music.youtube.com','m.youtube.com','youtu.be'}:
        identifier=urllib.parse.parse_qs(parsed.query).get('list',[''])[0]
        if not re.fullmatch(r'[\w-]{10,100}',identifier):raise ValueError('Le lien YouTube ne contient pas de playlist.')
    else:raise ValueError('Lien attendu : playlist Spotify, Deezer ou YouTube. Les exports M3U, CSV, JSON et XSPF sont aussi acceptés.')
    if host.endswith('deezer.com'):
        if not identifier.isdigit():raise ValueError('Identifiant Deezer invalide.')
        data=fetch_json('https://api.deezer.com/playlist/'+identifier)
        if data.get('error'):raise ValueError('Playlist Deezer introuvable ou privée.')
        name=data.get('title') or name;total=int(data.get('nb_tracks') or 0)
        for offset in range(0,min(MAX_TRACKS,total or MAX_TRACKS),100):
            page=fetch_json(f'https://api.deezer.com/playlist/{identifier}/tracks?limit=100&index={offset}')
            entries=page.get('data') or []
            rows.extend(entry(t.get('title'),(t.get('artist') or {}).get('name')) for t in entries)
            if len(entries)<100:break
            if time.monotonic()-started>25:break
        if total>len(rows):warnings.append(f'Import partiel : {len(rows)} titres reçus sur {total}. Utilise un export pour récupérer toute la liste.')
        source='deezer'
    elif host=='open.spotify.com':
        source='spotify';cid=os.environ.get('CV_SPOTIFY_ID','');secret=os.environ.get('CV_SPOTIFY_SECRET','')
        config=ROOT/'cache/spotify.json'
        if (not cid or not secret) and config.is_file():
            stored=json.loads(config.read_text(encoding='utf-8-sig'));cid=stored.get('client_id') or stored.get('id') or cid;secret=stored.get('client_secret') or stored.get('secret') or secret
        if cid and secret:
            try:
                token=fetch_json('https://accounts.spotify.com/api/token',headers={'Authorization':'Basic '+base64.b64encode((cid+':'+secret).encode()).decode(),'Content-Type':'application/x-www-form-urlencoded'},data=b'grant_type=client_credentials')['access_token']
                headers={'Authorization':'Bearer '+token}
                info=fetch_json('https://api.spotify.com/v1/playlists/'+identifier+'?fields=name',headers=headers);name=info.get('name') or name
                total=0
                for offset in range(0,MAX_TRACKS,100):
                    page=fetch_json(f'https://api.spotify.com/v1/playlists/{identifier}/tracks?limit=100&offset={offset}',headers=headers)
                    total=int(page.get('total') or 0);items=page.get('items') or []
                    for item in items:
                        track=item.get('track') or {};rows.append(entry(track.get('name'),', '.join(a.get('name','') for a in track.get('artists') or [])))
                    if not page.get('next') or time.monotonic()-started>25:break
                if total>len(rows):warnings.append(f'Import partiel : {len(rows)} titres sur {total}.')
            except Exception:rows=[]
        if not rows:
            req=urllib.request.Request(f'https://open.spotify.com/embed/playlist/{identifier}',headers={'User-Agent':'Mozilla/5.0'})
            with urllib.request.urlopen(req,timeout=8,context=TLS) as response:html=response.read(3*1024*1024).decode('utf-8','replace')
            match=re.search(r'<script[^>]*id="__NEXT_DATA__"[^>]*>(.*?)</script>',html,re.S)
            if not match:raise ValueError('Cette playlist Spotify n’est pas accessible. Utilise une playlist publique ou un export de fichier.')
            data=json.loads(match[1]);entity=data.get('props',{}).get('pageProps',{}).get('state',{}).get('data',{}).get('entity',{})
            name=entity.get('name') or entity.get('title') or name
            rows=[entry(t.get('title'),t.get('subtitle')) for t in entity.get('trackList') or []]
            if len(rows)>=100:warnings.append('Spotify peut limiter cet aperçu à 100 titres. Utilise un export pour garantir la liste complète.')
    else:
        import yt_dlp
        source='youtube'
        with yt_dlp.YoutubeDL({'quiet':True,'no_warnings':True,'extract_flat':True,'skip_download':True,'playlistend':MAX_TRACKS,'socket_timeout':6,'retries':0}) as ydl:
            data=ydl.extract_info('https://www.youtube.com/playlist?list='+identifier,download=False)
        name=data.get('title') or name
        for t in data.get('entries') or []:
            item=split_name(re.sub(r'\s*[(\[](?:official|clip|lyrics?|audio).*?[)\]]','',t.get('title') or '',flags=re.I))
            if t.get('artist'):item['artist']=t['artist']
            rows.append(item)
        if (data.get('playlist_count') or len(rows))>len(rows):warnings.append('Playlist reçue partiellement ; utilise un export pour importer la liste complète.')
    rows=[r for r in rows if r['title']]
    if not rows:raise ValueError('Playlist vide, privée ou inaccessible. Un fichier exporté peut être importé à la place.')
    return name,rows,source,warnings


def match_entries(c,entries):
    c.row_factory=sqlite3.Row
    tracks=[dict(r) for r in c.execute('SELECT id,title,artist,primary_artist,path FROM tracks WHERE COALESCE(missing,0)=0')]
    by_title={};by_file={}
    for t in tracks:
        by_title.setdefault(normal(t['title']),[]).append(t)
        by_file.setdefault(normal(Path(str(t.get('path') or '').replace('\\','/')).name),[]).append(t)
    result=[];seen=set();duplicates=0
    for item in entries:
        nt=normal(item['title']);na=normal(item['artist']);candidates=by_title.get(nt,[]);match=None
        for t in candidates:
            artists=[normal(t.get('artist')),normal(t.get('primary_artist'))]
            if na and any(a and (a==na or (len(a)>=4 and len(na)>=4 and (na in a or a in na))) for a in artists):match=t;break
        if not na and len(candidates)==1:match=candidates[0]
        if not match and item.get('location'):
            key=normal(Path(urllib.parse.unquote(item['location']).replace('\\','/')).name);hits=by_file.get(key,[])
            if len(hits)==1:match=hits[0]
        # Aucun simple « titre contient titre » : il ne faut pas importer une autre chanson.
        tid=str(match['id']) if match else None
        duplicate=tid in seen if tid else False
        if tid:seen.add(tid)
        if duplicate:duplicates+=1
        result.append(dict(title=item['title'],artist=item['artist'],id=tid,matched=bool(tid),duplicate=duplicate))
    return result,duplicates


def preview(db,body):
    if body.get('content') is not None:
        name,entries=parse_file(body['content'],body.get('filename') or 'playlist.txt');source='file';warnings=[]
    else:name,entries,source,warnings=from_url(body.get('url',''))
    with closing(sqlite3.connect(Path(db).resolve().as_uri()+'?mode=ro',uri=True,timeout=.5)) as c:items,duplicates=match_entries(c,entries)
    ids=[i['id'] for i in items if i['matched'] and not i['duplicate']]
    missing=[f"{i['artist']} — {i['title']}".strip(' —') for i in items if not i['matched']]
    return dict(ok=True,preview=True,name=str(body.get('name') or name)[:80],source=source,items=items,track_ids=ids,
                total=len(items),matched=len(ids),dups=duplicates,missing=missing,missing_count=len(missing),warnings=warnings)


def create(c,uid,body):
    if not uid:raise ValueError('Connexion requise')
    ids=body.get('track_ids')
    if not isinstance(ids,list) or not ids or len(ids)>MAX_TRACKS:raise ValueError('Aucun titre disponible à importer, ou liste trop longue.')
    name=str(body.get('name') or 'Playlist importée').strip()[:80];valid=[]
    for tid in dict.fromkeys(str(i) for i in ids):
        if c.execute('SELECT 1 FROM tracks WHERE id=? AND COALESCE(missing,0)=0',(tid,)).fetchone():valid.append(tid)
    if not valid:raise ValueError('Ces titres ne sont plus disponibles dans la bibliothèque.')
    now=time.time();pid=c.execute('INSERT INTO playlists(user_id,name,kind,created_at) VALUES(?,?,?,?)',(uid,name,'music',now)).lastrowid
    c.executemany('INSERT INTO playlist_items(playlist_id,item_id,position,added_at) VALUES(?,?,?,?)',[(pid,tid,i,now) for i,tid in enumerate(valid)])
    c.commit();return dict(ok=True,id=pid,name=name,matched=len(valid),total=len(ids),missing=[],dups=len(ids)-len(valid))


if __name__=='__main__':
    payload=json.loads(sys.stdin.buffer.readline(3*1024*1024));db=payload.pop('db')
    try:result=preview(db,payload)
    except (ValueError,KeyError,json.JSONDecodeError,ET.ParseError) as error:result={'ok':False,'error':str(error)[:350]}
    except Exception:result={'ok':False,'error':'La playlist est inaccessible pour le moment. Essaie un export de fichier.'}
    sys.stdout.write(json.dumps(result,ensure_ascii=True))
