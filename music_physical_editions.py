"""Éditions physiques et scans sourcés ; travail réseau réservé au processus enfant."""
from contextlib import closing
import hashlib
import io
import json
from pathlib import Path
import re
import sqlite3
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import unicodedata

import music_vinyl_metadata as metadata

VERSION = 2
MAX_IMAGE = 12 * 1024**2
ROLES = ("front", "medium", "back", "liner", "spine")


def artist_query(value):
    text=unicodedata.normalize("NFKC",str(value or ""))
    if re.search(r"[A-Za-z]{2}",text) and any(c.isalpha() and ord(c)>0x24f for c in text):
        text="".join(c for c in text if ord(c)<128 or unicodedata.category(c)[0] in "PS" or c.isspace())
        for _ in range(4):text=re.sub(r"\(\s*\)|\[\s*\]","",text)
    return re.sub(r"\s+"," ",text).strip()


def album_query(value):
    # Seuls les suffixes éditoriaux génériques peuvent être écartés de la recherche.
    # Un titre de concert, de reprise ou d'une œuvre différente reste distinct.
    return re.sub(r"\s*[\[(](?:deluxe(?: edition)?|bonus(?: tracks?)?|expanded(?: edition)?|special edition|\d{4} remaster(?:ed)?|remaster(?:ed)?(?: \d{4})?)[\])]\s*$","",str(value or ""),flags=re.I).strip()


def acquire_job(root,name='music-edition-job.lock'):
    path=Path(root)/'cache'/name;path.parent.mkdir(parents=True,exist_ok=True)
    handle=path.open("a+b")
    try:
        if path.stat().st_size==0:handle.write(b"0");handle.flush()
        handle.seek(0)
        if __import__('os').name=='nt':
            import msvcrt
            msvcrt.locking(handle.fileno(),msvcrt.LK_NBLCK,1)
        else:
            import fcntl
            fcntl.flock(handle,fcntl.LOCK_EX|fcntl.LOCK_NB)
        return handle
    except OSError:handle.close();return None


def release_job(handle):
    if handle is None:return
    try:
        handle.seek(0)
        if __import__('os').name=='nt':
            import msvcrt
            msvcrt.locking(handle.fileno(),msvcrt.LK_UNLCK,1)
        else:
            import fcntl
            fcntl.flock(handle,fcntl.LOCK_UN)
    finally:handle.close()


def image_url(value):
    """Les images viennent exclusivement des archives liées à une édition vérifiée."""
    try:
        p=urllib.parse.urlparse(str(value or ""))
        host=p.hostname or ""
        return p.scheme in {"https","http"} and not p.username and not p.password and not p.port and (
            host=="coverartarchive.org" or host=="archive.org" or host.endswith(".archive.org") or
            host in {"i.discogs.com","images.discogs.com"})
    except ValueError:
        return False


class ImageRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,req,fp,code,msg,headers,newurl):
        if not image_url(newurl):
            raise ValueError("image_redirect_rejected")
        return super().redirect_request(req,fp,code,msg,headers,newurl.replace("http://","https://",1))


def _images(data):
    images={}
    for entry in data.get("images",[])[:100]:
        if not isinstance(entry,dict) or entry.get("approved") is False:
            continue
        types={str(t).casefold() for t in entry.get("types",[]) if isinstance(t,str)}
        role="front" if entry.get("front") else "back" if entry.get("back") else next((r for r in ROLES if r in types),None)
        url=entry.get("image","")
        if role and role not in images and image_url(url):
            images[role]={"url":url.replace("http://","https://",1),
                          "preview":str((entry.get("thumbnails") or {}).get("1200") or "").replace("http://","https://",1),
                          "comment":str(entry.get("comment") or "")[:160]}
            if role=='medium':images[role]['layout']='label' if re.search(r'\b(?:centre label|center label|label only|label scan|etiquette seule)\b',str(entry.get('comment') or ''),re.I) else 'full'
    return images


def _matches(release,artist,album):
    if metadata._matches(release,artist,album):return True
    # Le nom crédité sur l'édition est une preuve exacte, même après un changement de nom.
    credits=release.get("artist-credit") or []
    names=" ".join(str(c.get("name") or (c.get("artist") or {}).get("name") or "") for c in credits if isinstance(c,dict))
    return metadata.identity(album_query(release.get("title")))==metadata.identity(album_query(album)) and metadata.identity(artist_query(names))==metadata.identity(artist_query(artist))


def image_size(url):
    """Lit seulement l'en-tête du scan pour départager les éditions disponibles."""
    from PIL import ImageFile
    if not image_url(url):return 0
    parser=ImageFile.Parser()
    try:
        req=urllib.request.Request(url,headers={"User-Agent":"CineVaultPhysicalEditions/1.0","Range":"bytes=0-131071"})
        with urllib.request.build_opener(ImageRedirect()).open(req,timeout=8) as response:
            for _ in range(16):
                part=response.read(8192)
                if not part:break
                parser.feed(part)
                if parser.image:return min(parser.image.size)
    except (OSError,ValueError):pass
    return 0


def discogs_candidate(chosen,artist,album,kind,client):
    """Le lien artiste MusicBrainz fournit l'identité Discogs, sans recherche floue."""
    credit=next((a for a in chosen.get("artist-credit",[]) if isinstance(a,dict)),{})
    aid=(credit.get("artist") or {}).get("id","")
    if not metadata._MBID.fullmatch(aid):return None
    data=client.get_json("https://musicbrainz.org/ws/2/artist/"+aid+"?inc=url-rels&fmt=json")
    for relation in (data.get("relations") or [])[:100]:
        link=(relation.get("url") or {}).get("resource","") if isinstance(relation,dict) else ""
        match=re.match(r"^https?://(?:www\.)?discogs\.com/(?:[a-z]{2}/)?artist/(\d{1,12})(?:[-/?#]|$)",link)
        if not match:continue
        did=match[1]
        releases=client.get_json("https://api.discogs.com/artists/"+did+"/releases?per_page=100&sort=year&sort_order=desc")
        matches=[r for r in releases.get("releases",[]) if isinstance(r,dict) and metadata.identity(r.get("title"))==metadata.identity(album) and r.get("role","Main")=="Main"]
        for row in matches[:3]:
            rid=str(row.get("main_release") or row.get("id") or "")
            if row.get("type")=="master" and not row.get("main_release"):
                master=client.get_json("https://api.discogs.com/masters/"+rid)
                rid=str(master.get("main_release") or "")
            if not re.fullmatch(r"\d{1,12}",rid):continue
            release=client.get_json("https://api.discogs.com/releases/"+rid)
            formats=[f for f in release.get("formats",[]) if isinstance(f,dict) and str(f.get("name","")).lower()==("vinyl" if kind=="vinyl" else "cd")]
            if not formats or metadata.identity(release.get("title"))!=metadata.identity(album) or not any(str(a.get("id"))==did for a in release.get("artists",[]) if isinstance(a,dict)):continue
            front=next((i for i in release.get("images",[]) if isinstance(i,dict) and i.get("type")=="primary" and image_url(i.get("uri"))),None)
            if front:return {"source_url":"https://www.discogs.com/release/"+rid,"edition":kind.upper()+" · "+str(release.get("year") or "")+" · "+str(release.get("country") or ""),
                "appearance":metadata.parse_appearance(" ".join(str(f.get("text") or "") for f in formats),format_text=True) if kind=="vinyl" else None,
                "artwork":{"front":{"url":front["uri"],"preview":"","comment":"Pochette de l’édition Discogs"}}}
        break
    return None


def available_formats(value):
    editions=value.get('editions') or {}
    return [kind for kind in ('vinyl','cd') if editions.get(kind,{}).get('status')=='found' or
            (value.get('status')=='found' and value.get('media_type')==kind)]


def select_format(value,kind):
    edition=(value.get('editions') or {}).get(kind)
    return {**value,**edition,'editions':value['editions'],'available_formats':available_formats(value),'selected_format':kind} if edition else value


def _collection(artist,album,editions):
    # Les deux supports gardent chacun leur édition, leur provenance et leurs scans.
    kind=next((k for k in ('vinyl','cd') if editions.get(k,{}).get('artwork',{}).get('medium')),next(iter(editions),'unknown'))
    base=editions.get(kind,{**metadata.fallback(reason='no_matching_physical_release'),'media_type':'unknown'})
    return {**base,'artist':artist,'album':album,'physical_version':VERSION,'editions':editions,
            'available_formats':list(editions),'catalogue_complete':True,
            'artwork_status':'pending' if any(e.get('artwork_status')=='pending' for e in editions.values()) else 'ready' if any(a.get('cache') for e in editions.values() for a in e.get('artwork',{}).values()) else 'unavailable',
            'provider_cooldown':max((e.get('provider_cooldown',0) for e in editions.values()),default=0)}


def resolve_album(artist,album,client,*,include_artwork=True):
    if not metadata.identity(artist) or not metadata.identity(album) or metadata.identity(artist) in {"inconnu","unknown","variousartists"}:
        return {**metadata.fallback(reason="incomplete_album_metadata"),"physical_version":VERSION,"media_type":"unknown"}
    quote=lambda v:str(v)[:300].replace("\\","\\\\").replace('"','\\"')
    base=f'artist:"{quote(artist_query(artist))}" AND release:"{quote(album_query(album))}"'
    # Une recherche commune évite qu'une requête « vinyle » vide ou temporairement
    # refusée masque les CD pourtant répertoriés du même album.
    data=client.get_json("https://musicbrainz.org/ws/2/release/?"+urllib.parse.urlencode({"query":base,"fmt":"json","limit":100}))
    search_rows=data.get("releases") or []
    groups={r.get("release-group",{}).get("id") for r in search_rows if isinstance(r,dict) and _matches(r,artist,album)}
    groups={g for g in groups if metadata._MBID.fullmatch(str(g or ""))}
    if len(groups)==1 and include_artwork:
        # Le catalogue détaillé indique quelles éditions possèdent des scans.
        # Il évite de sélectionner au hasard six éditions sans images.
        group=next(iter(groups))
        try:
            detail=client.get_json("https://musicbrainz.org/ws/2/release/?"+urllib.parse.urlencode({"release-group":group,"inc":"artist-credits+media","fmt":"json","limit":100}))
            if detail.get("releases"):data=detail
        except metadata.ProviderUnavailable:
            pass
    rows={r['id']:r for r in [*search_rows,*(data.get('releases') or [])] if isinstance(r,dict)
          and metadata._MBID.fullmatch(str(r.get('id',''))) and _matches(r,artist,album) and r.get('status','Official')=='Official'}
    def matches_format(row,kind):
        return metadata._vinyl(row) if kind=='vinyl' else any(str(m.get('format','')).casefold() in {'cd','sacd','hdcd','enhanced cd','copy control cd'} for m in row.get('media',[]) if isinstance(m,dict))
    # Une première page très fournie peut ne contenir qu'un support : recherche
    # explicite de l'autre format, sans conclure à son absence à cause de la limite.
    if len(search_rows)>=100 or int(data.get('release-count') or 0)>100:
        for kind,query in [('vinyl','(12vinyl OR 10vinyl OR 7vinyl OR vinyl)'),('cd','(cd OR sacd OR hdcd)')]:
            if any(matches_format(row,kind) for row in rows.values()):continue
            extra=client.get_json('https://musicbrainz.org/ws/2/release/?'+urllib.parse.urlencode({'query':base+' AND format:'+query,'fmt':'json','limit':100}))
            for row in extra.get('releases') or []:
                if isinstance(row,dict) and metadata._MBID.fullmatch(str(row.get('id',''))) and _matches(row,artist,album) and row.get('status','Official')=='Official':rows[row['id']]=row
    identities={tuple((a.get("artist") or {}).get("id") for a in r.get("artist-credit",[]) if isinstance(a,dict)) for r in rows.values() if any(matches_format(r,k) for k in ('vinyl','cd'))}
    if len(identities)>1:
        return {**metadata.fallback(reason="ambiguous_artist_credit"),"physical_version":VERSION,"media_type":"unknown"}
    editions={}
    for kind in ('vinyl','cd'):
        candidates=[r for r in rows.values() if matches_format(r,kind)]
        if candidates:editions[kind]=_resolve_edition(artist,album,kind,candidates,client,include_artwork=include_artwork)
    return _collection(artist,album,editions)


def _resolve_edition(artist,album,kind,candidates,client,*,include_artwork=True):
    # Une édition candidate cohérente : ses visuels, son support et sa description restent liés.
    candidates.sort(key=lambda r:(not bool((r.get("cover-art-archive") or {}).get("front")),
        -int((r.get("cover-art-archive") or {}).get("count") or 0),str(r.get("date") or "9999"),r["id"]))
    if not include_artwork:
        chosen=candidates[0]
        return {'status':'found','media_type':kind,'artist':artist,'album':album,'colors':[metadata.BLACK],'finish':'solid',
                'source_url':'https://musicbrainz.org/release/'+chosen['id'],'release_id':chosen['id'],
                'provider':'MusicBrainz','edition':('Vinyle' if kind=='vinyl' else 'CD')+' · '+metadata._edition(chosen),
                'match':'album_candidate','reason':'verified_physical_edition','artwork':{},'artwork_status':'pending',
                '_candidate_releases':candidates[:8]}
    chosen=candidates[0];images={};best=(-1,-1);cooldown=0
    for candidate in candidates[:6]:
        if candidate.get("cover-art-archive",{}).get("artwork") is False:continue
        try:
            found=_images(client.get_json("https://coverartarchive.org/release/"+candidate["id"]))
        except metadata.ProviderUnavailable as exc:
            cooldown=max(cooldown,exc.retry_after)
            break
        quality=client.image_size(found.get('medium',found.get('front',{})).get('url','')) if found and hasattr(client,"image_size") else 0
        score=(int("front" in found)+3*int("medium" in found),quality)
        if found and score>best:
            best=score
            chosen,images=candidate,found
        if "medium" in images and "front" in images and (not hasattr(client,"image_size") or best[1]>=3000):
            break
    appearance=metadata.parse_appearance(chosen.get("disambiguation","")) if kind=="vinyl" else None
    source="https://musicbrainz.org/release/"+chosen["id"]
    # Discogs est consulté via le lien de cette édition exacte, jamais via un titre voisin.
    discogs_url=""
    if "medium" not in images:
        try:
            detail=client.get_json("https://musicbrainz.org/ws/2/release/"+chosen["id"]+"?inc=artist-credits+url-rels&fmt=json")
            if _matches(detail,artist,album):
                for relation in (detail.get("relations") or [])[:100]:
                    link=(relation.get("url") or {}).get("resource","") if isinstance(relation,dict) else ""
                    match=re.match(r"^https?://(?:www\.)?discogs\.com/(?:[a-z]{2}/)?release/(\d{1,12})(?:[-/?#]|$)",link)
                    if not match:continue
                    discogs=client.get_json("https://api.discogs.com/releases/"+match[1])
                    if not metadata._matches(discogs,artist,album,discogs=True):break
                    formats=[f for f in discogs.get("formats",[]) if isinstance(f,dict) and str(f.get("name","")).lower()==("vinyl" if kind=="vinyl" else "cd")]
                    if not formats:break
                    discogs_url="https://www.discogs.com/release/"+match[1]
                    if kind=="vinyl" and not appearance:
                        appearance=metadata.parse_appearance(" ".join(str(f.get("text") or "") for f in formats),format_text=True)
                    for image in discogs.get("images",[])[:20]:
                        if isinstance(image,dict) and image.get("type")=="primary" and image_url(image.get("uri")):
                            images.setdefault("front",{"url":image["uri"],"preview":"","comment":"Pochette Discogs"});break
                    # Les images Discogs secondaires non typées ne deviennent pas arbitrairement des disques.
                    break
        except metadata.ProviderUnavailable as exc:
            cooldown=max(cooldown,exc.retry_after)
    candidate=None
    if not images:
        try:candidate=discogs_candidate(chosen,artist,album,kind,client)
        except metadata.ProviderUnavailable as exc:cooldown=max(cooldown,exc.retry_after)
        if candidate:
            source=discogs_url=candidate["source_url"];images=candidate["artwork"];appearance=candidate.get("appearance")
    return {"status":"found","physical_version":VERSION,"media_type":kind,"artist":artist,"album":album,
            "colors":(appearance or {}).get("colors",[metadata.BLACK]),"finish":(appearance or {}).get("finish","solid"),
            "appearance_documented":bool(appearance),"source_url":source,"discogs_url":discogs_url,
            "provider":"MusicBrainz / Cover Art Archive"+(" / Discogs" if discogs_url else ""),"release_id":"" if candidate else chosen["id"],
            "edition":candidate["edition"] if candidate else ("Vinyle" if kind=="vinyl" else "CD")+" · "+metadata._edition(chosen),
            "edition_candidates":len(candidates),"match":"album_candidate","reason":"verified_physical_edition",
            "artwork":images,"artwork_status":"pending" if images else "unavailable","provider_cooldown":cooldown,
            '_candidate_releases':candidates[:8]}


def cache_images(root,result,*,opener=None):
    """Conserve les octets originaux ; aucun agrandissement ni dessin inventé."""
    from PIL import Image
    if result.get('editions'):
        editions={kind:cache_images(root,value,opener=opener) for kind,value in result['editions'].items()}
        return _collection(result.get('artist',''),result.get('album',''),editions)
    folder=Path(root)/"cache"/"music-edition-art"
    folder.mkdir(parents=True,exist_ok=True)
    opener=opener or urllib.request.build_opener(ImageRedirect())
    for role,entry in result.get("artwork",{}).items():
        for url in dict.fromkeys([entry.get("url"),entry.get("preview")]):
            if not image_url(url):continue
            digest=hashlib.sha256(url.encode()).hexdigest();target=folder/(digest+".img")
            try:
                if target.is_file():
                    raw=target.read_bytes()
                else:
                    req=urllib.request.Request(url,headers={"User-Agent":"CineVaultPhysicalEditions/1.0 (personal music library)","Accept":"image/*"})
                    with opener.open(req,timeout=15) as response:
                        if not image_url(response.geturl()):raise ValueError("untrusted_image")
                        raw=response.read(MAX_IMAGE+1)
                    if len(raw)>MAX_IMAGE:continue
                with Image.open(io.BytesIO(raw)) as img:
                    if img.width*img.height>32_000_000 or img.format not in {"JPEG","PNG","WEBP"}:continue
                    width,height=img.size;mime=Image.MIME[img.format];img.verify()
                if not target.is_file():
                    temp=target.with_name(target.name+"."+uuid.uuid4().hex+".tmp")
                    try:temp.write_bytes(raw);temp.replace(target)
                    finally:temp.unlink(missing_ok=True)
                entry.update(cache=digest,width=width,height=height,mime=mime,bytes=len(raw),original=url==entry.get("url"))
                if max(width,height)>1600:
                    # Le scan original reste intact. Une surface légère évite de décoder
                    # plusieurs dizaines de mégapixels pour chaque petite pochette.
                    small=folder/(digest+"-surface.img")
                    if not small.is_file():
                        with Image.open(io.BytesIO(raw)) as image:
                            image.thumbnail((1400,1400),Image.Resampling.LANCZOS)
                            image.convert("RGB").save(small,"JPEG",quality=94,subsampling=0)
                    entry["surface_cache"]=digest+"-surface"
                break
            except (OSError,ValueError,urllib.error.URLError):
                continue
    result["artwork_status"]="ready" if any(e.get("cache") for e in result.get("artwork",{}).values()) else "unavailable"
    return result


class Store(metadata.Store):
    def __init__(self,path):
        super().__init__(path)
        if self.state('catalogue_version')!=str(VERSION):
            with self.connect() as c:
                c.execute("UPDATE albums SET next_attempt=0 WHERE COALESCE(json_extract(result,'$.physical_version'),0)<?",(VERSION,))
                c.execute("INSERT INTO state VALUES('catalogue_version',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",(str(VERSION),))

    def ensure(self,rows,*,priority=0):
        super().ensure(rows,priority=priority)
        if priority:
            with self.connect() as c:
                c.executemany("UPDATE albums SET priority=MAX(priority,?),next_attempt=MIN(next_attempt,?) WHERE key=? AND status='found' AND (COALESCE(json_extract(result,'$.physical_version'),0)<? OR json_extract(result,'$.artwork_status')='pending')",
                              [(priority,time.time(),metadata.album_identity(r.get('album_artist') or r['artist'],r['album']),VERSION) for r in rows])

    def next_due(self,now=None):
        now=time.time() if now is None else now
        artwork_after=float(self.state('artwork_provider_after','0'))
        with self.connect() as c:
            row=c.execute("SELECT * FROM albums WHERE next_attempt<=? AND (?<=? OR COALESCE(json_extract(result,'$.physical_version'),0)<? OR status!='found' OR json_extract(result,'$.artwork_status')!='pending') ORDER BY CASE WHEN priority>1000000 THEN 0 WHEN COALESCE(json_extract(result,'$.physical_version'),0)<? THEN 1 ELSE 2 END,priority DESC,checked,key LIMIT 1",(now,artwork_after,now,VERSION,VERSION)).fetchone()
        return dict(row) if row else None

    def save(self,row,result,*,retry_after=None,now=None):
        now=time.time() if now is None else now
        pending_art=result.get('artwork_status')=='pending'
        delay=retry_after if retry_after is not None else (2 if pending_art else 30*86400 if result['status']=='found' and all(e.get('artwork',{}).get('medium',{}).get('cache') for e in (result.get('editions') or {'one':result}).values()) else 86400 if result['status']=='found' else 3*86400)
        with self.connect() as c:
            existing=c.execute('SELECT status FROM albums WHERE key=?',(row['key'],)).fetchone()
            if result['status']=='pending' and existing and existing['status']=='found':
                c.execute('UPDATE albums SET next_attempt=?,attempts=attempts+1 WHERE key=?',(now+delay,row['key']));return
            priority=row.get('priority',0) if pending_art else 0
            c.execute("UPDATE albums SET status=?,result=?,checked=?,next_attempt=?,attempts=attempts+1,priority=? WHERE key=?",
                      (result["status"],json.dumps(result,ensure_ascii=False),now,now+delay,priority,row["key"]))


def store(root):
    return Store(Path(root)/"cache"/"music_physical_editions.sqlite3")


def public(value):
    result={k:v for k,v in value.items() if k not in {'artwork','editions'} and not k.startswith('_')}
    if value.get('editions'):result['editions']={kind:public(edition) for kind,edition in value['editions'].items() if kind in {'vinyl','cd'}}
    result['available_formats']=available_formats(value)
    result["artwork"]={}
    for role,entry in value.get("artwork",{}).items():
        if role in ROLES and re.fullmatch(r"[0-9a-f]{64}",entry.get("cache","")):
            surface=entry.get("surface_cache") or entry["cache"]
            result["artwork"][role]={"url":"/api/music/edition-art/"+surface,"original_url":"/api/music/edition-art/"+entry["cache"],
                **{k:entry[k] for k in ("width","height","original","comment","layout") if k in entry}}
    return result


def enrich_albums(root,albums):
    """Lecture groupée du cache ; ne fait jamais de réseau dans une requête de lecture."""
    try:
        s=store(root);s.ensure(albums)
        cached=s.get_many(albums)
        for album in albums:
            album["physical"]=public(cached.get(metadata.album_identity(album.get("album_artist") or album["artist"],album["album"]),metadata.fallback("pending","queued")))
    except (OSError,sqlite3.Error):
        pass
    return albums


def discover_page(s,music_db):
    """Toutes les apparitions d'album, y compris les albums partagés par un même titre."""
    with closing(sqlite3.connect(Path(music_db).resolve().as_uri()+"?mode=ro",uri=True,timeout=2)) as c:
        c.row_factory=sqlite3.Row
        rows=[dict(r) for r in c.execute("SELECT album_key AS id,artist,album,COUNT(DISTINCT track_id) AS tracks FROM track_albums WHERE album_key>? GROUP BY album_key ORDER BY album_key LIMIT 128",(s.state("inventory_cursor"),))]
    s.ensure(rows);complete=len(rows)<128
    for row in rows:
        if row['tracks']>=3:s.ensure([row],priority=min(100,row['tracks']))
    s.set_state("inventory_cursor","" if complete else rows[-1]["id"])
    return {"done":complete,"scanned":len(rows)}


def job(root,artist,album):
    s=store(root)
    try:
        previous=s.get(artist,album);client=metadata.PublicClient()
        if previous.get('physical_version')==VERSION and previous.get('editions') and previous.get('artwork_status')=='pending':
            editions={}
            for kind,edition in previous['editions'].items():
                candidates=edition.get('_candidate_releases') or []
                editions[kind]=_resolve_edition(artist,album,kind,candidates,client) if candidates and edition.get('artwork_status')=='pending' else edition
            result=cache_images(root,_collection(artist,album,editions))
            if result.get('provider_cooldown'):
                s.set_state('artwork_provider_after',time.time()+result['provider_cooldown'])
                for edition in result['editions'].values():
                    if edition.get('provider_cooldown') and not edition.get('artwork',{}).get('medium',{}).get('cache'):edition['artwork_status']='pending'
                result=_collection(artist,album,result['editions']);result.pop('provider_cooldown',None)
            return result
        result=resolve_album(artist,album,client,include_artwork=False)
        # Un recensement n'efface jamais les scans déjà acquis de la même édition.
        for kind,edition in result.get('editions',{}).items():
            old=(previous.get('editions') or {previous.get('media_type'):previous}).get(kind,{})
            if edition.get('release_id') and edition.get('release_id')==old.get('release_id') and old.get('artwork_status')!='pending' and old.get('artwork'):
                edition.update(artwork=old['artwork'],artwork_status=old['artwork_status'])
        if previous.get('status')=='found':
            for kind,edition in (previous.get('editions') or {previous.get('media_type'):previous}).items():
                if kind in {'vinyl','cd'} and edition.get('source_url') and kind not in result.get('editions',{}):
                    result.setdefault('editions',{})[kind]=edition
        return _collection(artist,album,result['editions']) if result.get('editions') else result
    except metadata.ProviderUnavailable as exc:
        return {"_retry_after":exc.retry_after,"reason":str(exc)}
    finally:
        s.set_state('provider_after',max(float(s.state('provider_after','0')),time.time()+1.15))


def isolated(root,artist,album):
    from media_work import _run
    result=_run({"operation":"physical_edition","root":str(root),"artist":artist,"album":album},[],lane="probe",timeout=180)["info"]
    if "_retry_after" in result:
        raise metadata.ProviderUnavailable(result["reason"],result["_retry_after"])
    return result


def register_routes(app,root,current_user):
    from flask import abort,send_file

    @app.get("/api/music/edition-art/<digest>")
    def physical_edition_art(digest):
        if not current_user():return abort(401)
        if not re.fullmatch(r"[0-9a-f]{64}(?:-surface)?",digest):return abort(404)
        target=Path(root)/"cache"/"music-edition-art"/(digest+".img")
        if not target.is_file():return abort(404)
        from PIL import Image
        with Image.open(target) as img:mime=Image.MIME.get(img.format,"application/octet-stream")
        response=send_file(target,mimetype=mime,conditional=True,max_age=86400)
        response.headers["Cache-Control"]="private, max-age=86400"
        response.headers["X-Content-Type-Options"]="nosniff"
        return response
