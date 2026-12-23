"""Palmarès datés : réseau en sous-processus, lecture locale pendant les requêtes."""
from datetime import datetime,timedelta,timezone
from email.utils import parsedate_to_datetime
from html.parser import HTMLParser
import hashlib,json,re,threading,time,unicodedata,urllib.request,uuid
from pathlib import Path

COUNTRIES={'france':'fr','usa':'us','canada':'ca','uk':'gb','bresil':'br','allemagne':'de','italie':'it','espagne':'es','mexique':'mx','paysbas':'nl','japon':'jp','australie':'au'}
GENRES={'pop':14,'hiphop':18,'dance':17,'rock':21,'rnb':15}
_services={};_lock=threading.Lock()


def week(now=None):
    date=datetime.fromtimestamp(time.time() if now is None else now,timezone.utc).date()
    return (date-timedelta(days=date.weekday())).isoformat()


def identity(value):
    return ''.join(c for c in unicodedata.normalize('NFKD',str(value)).casefold() if c.isalnum())


def fetch(url):
    with urllib.request.urlopen(urllib.request.Request(url,headers={'User-Agent':'CineVaultCharts/1.0','Cache-Control':'no-cache'}),timeout=12) as response:
        raw=response.read(3_000_001)
    if len(raw)>3_000_000:raise ValueError('Réponse de classement trop grande')
    return raw


class WorldTable(HTMLParser):
    def __init__(self):super().__init__();self.rows=[];self.row=None;self.cell=None;self.table=False
    def handle_starttag(self,tag,attrs):
        if tag=='tbody':self.table=True
        if self.table and tag=='tr':self.row=[]
        if self.row is not None and tag=='td':self.cell=[]
    def handle_data(self,data):
        if self.cell is not None:self.cell.append(data)
    def handle_endtag(self,tag):
        if tag=='td' and self.cell is not None:
            self.row.append(''.join(self.cell).strip());self.cell=None
        if tag=='tr' and self.row is not None:self.rows.append(self.row);self.row=None
        if tag=='tbody':self.table=False


def date_label(value):
    if isinstance(value,dict):value=value.get('label','')
    try:return datetime.fromisoformat(value.replace('Z','+00:00')).date().isoformat()
    except (TypeError,ValueError):
        try:return parsedate_to_datetime(value).date().isoformat()
        except (TypeError,ValueError):return ''


def cover(value):
    value=str(value or '')
    if not re.match(r'^https://[a-z0-9.-]+\.mzstatic\.com/',value):return ''
    return re.sub(r'/\d+x\d+bb(?=[.])','/600x600bb',value)


def fetch_definition(definition,get=fetch):
    key,name,subtitle,kind,ref=definition
    entries=[];source_date=''
    if key=='monde':
        url='https://kworb.net/apple_songs/';source='Kworb · indice mondial Apple Music'
        text=get(url).decode('utf-8','replace');parser=WorldTable();parser.feed(text)
        match=re.search(r'Worldwide Apple Music Song Chart\s*-\s*(\d{4}/\d{2}/\d{2})',text)
        if not match:raise ValueError('Date du classement mondial absente')
        source_date=match[1].replace('/','-')
        for row in parser.rows:
            if len(row)<3 or not row[0].isdigit() or ' - ' not in row[2]:continue
            artist,title=row[2].split(' - ',1)
            entries.append({'rank':int(row[0]),'artist':artist,'title':title,'cover_url':''})
            if len(entries)==50:break
    elif key in COUNTRIES:
        country=COUNTRIES[key];url=f'https://rss.marketingtools.apple.com/api/v2/{country}/music/most-played/50/songs.json';source='Apple Music · '+name.removeprefix('Top ')
        try:feed=json.loads(get(url)).get('feed',{})
        except (OSError,ValueError):feed={}
        if not feed.get('results'):
            url=f'https://itunes.apple.com/{country}/rss/topsongs/limit=50/json';source='iTunes · ventes · '+name.removeprefix('Top ')+' (secours)'
            feed=json.loads(get(url)).get('feed',{})
            for row in feed.get('entry',[])[:50]:
                images=row.get('im:image') or []
                title=row.get('im:name',{}).get('label','');artist=row.get('im:artist',{}).get('label','')
                if title and artist:entries.append({'rank':len(entries)+1,'title':title,'artist':artist,'cover_url':cover(images[-1].get('label')) if images else ''})
        source_date=date_label(feed.get('updated',''))
        for row in feed.get('results',[])[:50]:
            if row.get('name') and row.get('artistName'):entries.append({'rank':len(entries)+1,'title':row['name'],'artist':row['artistName'],'cover_url':cover(row.get('artworkUrl100')),'external_url':row.get('url','')})
    elif key in GENRES:
        url=f'https://itunes.apple.com/us/rss/topsongs/limit=50/genre={GENRES[key]}/json';source='iTunes · ventes aux États-Unis · '+name.removeprefix('Top ')
        feed=json.loads(get(url)).get('feed',{});source_date=date_label(feed.get('updated',''))
        for row in feed.get('entry',[])[:50]:
            title=row.get('im:name',{}).get('label','');artist=row.get('im:artist',{}).get('label','')
            images=row.get('im:image') or []
            if title and artist:entries.append({'rank':len(entries)+1,'title':title,'artist':artist,'cover_url':cover(images[-1].get('label')) if images else ''})
    else:raise ValueError('Palmarès inconnu')
    if len(entries)<10 or not source_date:raise ValueError('Classement incomplet ou non daté')
    if source_date>datetime.now(timezone.utc).date().isoformat():raise ValueError('Date future de classement')
    return {'version':2,'key':key,'name':name,'subtitle':subtitle,'source':source,'source_url':url,'source_date':source_date,'checked_at':time.time(),'week':week(),'entries':entries,'fingerprint':hashlib.sha256(json.dumps([(r['artist'],r['title']) for r in entries]).encode()).hexdigest()}


def atomic(path,data):
    path.parent.mkdir(parents=True,exist_ok=True);temp=path.with_name(path.name+'.'+uuid.uuid4().hex+'.tmp')
    try:temp.write_text(json.dumps(data,ensure_ascii=False),encoding='utf-8');temp.replace(path)
    finally:temp.unlink(missing_ok=True)


class Service:
    def __init__(self,root,definitions):
        self.root=Path(root);self.folder=self.root/'cache/music_charts_v2';self.definitions={d[0]:d for d in definitions};self.retry={};self.wake=threading.Event();self.thread=None
    def read(self,key):
        try:return json.loads((self.folder/(key+'.json')).read_text(encoding='utf-8'))
        except (OSError,ValueError):
            try:return json.loads((self.root/'cache/charts'/(key+'.json')).read_text(encoding='utf-8'))
            except (OSError,ValueError):return {}
    def due(self,data,now=None):
        now=time.time() if now is None else now
        return data.get('version')!=2 or data.get('week')!=week(now) or now-float(data.get('checked_at',0))>=6*3600
    def snapshot(self,key,limit=50):
        data=self.read(key);definition=self.definitions[key]
        if self.due(data):self.wake.set()
        old_date=(datetime.now(timezone.utc).date()-timedelta(days=8)).isoformat()
        result={**data,'key':key,'name':definition[1],'subtitle':definition[2],'entries':data.get('entries',[])[:limit],'stale':self.due(data) or bool(data.get('source_date') and data['source_date']<old_date)}
        if data.get('version')!=2:result.update(source='Ancien relevé Deezer',source_url='https://www.deezer.com/channels/charts',source_date='',week='',stale=True)
        return result
    def refresh(self,key,runner=None):
        if runner is None:
            from media_work import _run
            runner=lambda definition:_run({'operation':'music_chart','definition':definition},[],lane='probe',timeout=45)['info']
        data=runner(self.definitions[key]);data['checked_at']=time.time()
        previous_week=(datetime.fromisoformat(data['week']).date()-timedelta(days=7)).isoformat()
        previous=self.folder/'history'/key/(previous_week+'.json')
        try:old=json.loads(previous.read_text(encoding='utf-8'))
        except (OSError,ValueError):old={}
        ranks={(identity(r['artist']),identity(r['title'])):r['rank'] for r in old.get('entries',[])} if old.get('source')==data.get('source') else {}
        # Complète les pochettes du monde à partir des mêmes titres, sans changer les rangs.
        covers={}
        for other in self.definitions:
            for row in self.read(other).get('entries',[]):
                if row.get('cover_url'):covers[(identity(row['artist']),identity(row['title']))]=row['cover_url']
        for row in data['entries']:
            ident=(identity(row['artist']),identity(row['title']));rank=ranks.get(ident)
            row['cover_url']=row.get('cover_url') or covers.get(ident,'');row['last_week']=rank
            row['trend']='' if not ranks else 'new' if rank is None else 'up' if rank>row['rank'] else 'down' if rank<row['rank'] else 'same'
        atomic(self.folder/(key+'.json'),data)
        history=self.folder/'history'/key/(data['week']+'.json')
        if not history.exists():atomic(history,data)
        return data
    def run(self):
        while True:
            worked=False
            # Le monde bénéficie des pochettes des flux nationaux déjà chargés.
            for key in sorted(self.definitions,key=lambda k:k=='monde'):
                if time.time()<self.retry.get(key,0) or not self.due(self.read(key)):continue
                try:self.refresh(key);self.retry.pop(key,None)
                except Exception:self.retry[key]=time.time()+600
                worked=True;time.sleep(1)
            self.wake.clear();self.wake.wait(30 if worked else 60)


def service(root,definitions,start=True):
    key=str(Path(root).resolve())
    with _lock:
        instance=_services.setdefault(key,Service(root,definitions))
        if start and instance.thread is None:
            instance.thread=threading.Thread(target=instance.run,name='music-charts-cache',daemon=True);instance.thread.start()
        return instance
