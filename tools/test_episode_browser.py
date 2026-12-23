"""Lecteur web complet dans Chromium, API fictive et vidéo temporaire locale."""
import json
import mimetypes
import os
from pathlib import Path
import re
import subprocess
import tempfile
from urllib.parse import urlsplit
try:
    from playwright.sync_api import sync_playwright
except ImportError as exc:  # test navigateur : sauté (avec la raison) plutôt qu'en erreur
    import unittest
    raise unittest.SkipTest('playwright absent : pip install playwright, puis playwright install chromium') from exc

ROOT=Path(__file__).resolve().parents[1]


def function(source,name):
    start=source.index('function '+name+'(')
    if source[max(0,start-6):start]=='async ':start-=6
    return source[start:source.index('\n}\n',start)+3]


def main():
    app=(ROOT/'static_next/js/app.js').read_text(encoding='utf-8').replace('\r\n','\n')
    html=(ROOT/'static_next/index.html').read_text(encoding='utf-8')
    html=re.sub(r'<script\b[^>]*>[\s\S]*?</script>','',html,flags=re.I)
    checks=[];errors=[]
    with tempfile.TemporaryDirectory(prefix='cv-web-episode-') as folder:
        media=Path(folder)/'fixture.webm'
        subprocess.run(['ffmpeg','-v','error','-f','lavfi','-i','testsrc2=size=640x360:rate=24',
            '-f','lavfi','-i','sine=frequency=440:sample_rate=48000','-t','12','-c:v','libvpx-vp9',
            '-deadline','realtime','-cpu-used','8','-threads','2','-c:a','libopus',str(media)],
            capture_output=True,check=True,timeout=15,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
        with sync_playwright() as pw:
            browser=pw.chromium.launch(args=['--autoplay-policy=no-user-gesture-required'])
            page=browser.new_page(viewport={'width':1440,'height':900})
            page.on('pageerror',lambda e:errors.append(str(e)))
            def route(r):
                path=urlsplit(r.request.url).path
                if path=='/':return r.fulfill(body=html,content_type='text/html')
                if path=='/fixture.webm':
                    data=media.read_bytes();span=r.request.headers.get('range','')
                    if span:
                        match=re.fullmatch(r'bytes=(\d+)-(\d*)',span)
                        assert match,span
                        start=int(match[1]);end=min(len(data)-1,int(match[2]) if match[2] else len(data)-1)
                        return r.fulfill(status=206,body=data[start:end+1],content_type='video/webm',
                            headers={'Accept-Ranges':'bytes','Content-Range':f'bytes {start}-{end}/{len(data)}'})
                    return r.fulfill(body=data,content_type='video/webm',headers={'Accept-Ranges':'bytes'})
                if path.startswith('/static/'):
                    target=ROOT/'static_next'/path[8:]
                    if target.is_file():return r.fulfill(path=str(target),content_type=mimetypes.guess_type(target)[0] or 'application/octet-stream')
                return r.fulfill(body='{}',content_type='application/json')
            page.route('**/*',route);page.goto('http://episode.test/')
            page.evaluate('''() => {
              document.getElementById('auth-overlay')?.remove();
              window.App={movies:[],series:[],_explicitResume:true};window.AppSettings={};
              window.toast=()=>{};window._sxex=(s,e)=>`S${s}E${e}`;
              window._resumeStart=p=>p?.position||0;
              window._withTimeout=(p,ms)=>Promise.race([p.catch(()=>null),new Promise(r=>setTimeout(()=>r(null),ms))]);
              window.saved=[];window.starts=[];
              window.API=new Proxy({
                seriesProgress:async()=>({position:3,duration:12}),movieProgress:async()=>({position:0}),
                seriesDetail:()=>new Promise(r=>setTimeout(()=>r({name:'Série de test',show_key:'fixture',episodes:[
                  {file_path:'e2.mp4',season_number:20,episode_number:2,title:'Épisode repris'},
                  {file_path:'e3.mp4',season_number:20,episode_number:3,title:'Épisode suivant'}]}),1800)),
                streamCheck:async()=>({status:'ok',direct:true,duration:12}),
                streamUrl:fp=>{starts.push(fp);return '/fixture.webm?episode='+fp},
                withTk:u=>u,imageUrl:()=>'',duration:async()=>({duration:12}),
                get:async()=>[],chapters:async()=>({chapters:[]}),skipSegments:async()=>({}),
                saveSeriesProgress:async(fp,pos)=>{saved.push({fp,pos});return {}},
                saveProgressBeacon:()=>{},hevcSupported:()=>false,av1Supported:()=>false,
              },{get:(target,key)=>key in target?target[key]:(()=>Promise.resolve([]))});
            }''')
            for script in ['player-segments.js','player-episodes.js','player-engine.js','player.js']:
                page.add_script_tag(path=str(ROOT/'static_next/js'/script))
            page.add_script_tag(content=function(app,'_buildEpCtx')+'\n'+function(app,'_playInProgressItem'))
            page.evaluate("_playInProgressItem({type:'episode',title:'Série de test',show_key:'fixture',file_path:'e2.mp4',season_number:20,episode_number:2,position:3})")
            assert page.locator('#player-next-ep-btn').is_hidden()
            try:
                page.wait_for_function("document.getElementById('player-video').currentTime>=3",timeout=10000)
            except Exception:
                print(json.dumps(dict(errors=errors,state=page.evaluate("({starts,src:document.getElementById('player-video').currentSrc,error:document.getElementById('player-video').error?.code,overlay:document.getElementById('player-overlay').className})")),ensure_ascii=True))
                raise
            page.locator('#player-next-ep-btn').wait_for(state='visible',timeout=8000)
            assert page.evaluate("starts[0]")=='e2.mp4';checks.append('reprise immédiate, fiche tardive, bouton suivant rétabli')
            for width in [1024,1440,1920]:
                page.set_viewport_size({'width':width,'height':900});page.mouse.move(width//2,500)
                box=page.locator('#player-next-ep-btn').bounding_box()
                assert box and box['x']>=0 and box['x']+box['width']<=width and box['width']>=40
                checks.append(f'bouton suivant visible et contenu à {width}px')
            page.set_viewport_size({'width':1440,'height':900})
            page.mouse.move(800,500)
            page.screenshot(path=str(ROOT/'logs/episode-next-browser-20261023.png'))
            page.locator('#player-next-ep-btn').click()
            page.wait_for_function("starts.includes('e3.mp4')",timeout=5000)
            checks.append('clic réel Épisode suivant lance le bon fichier')
            # Nouvelle reprise : laisser le <video> atteindre réellement la fin.
            page.evaluate("_playInProgressItem({type:'episode',title:'Série de test',show_key:'fixture',file_path:'e2.mp4',position:3})")
            page.wait_for_function("starts.at(-1)==='e2.mp4' && document.getElementById('player-video').currentTime>=3",timeout=7000)
            page.wait_for_timeout(1100)
            before=page.evaluate('starts.length')
            try:
                page.wait_for_function("n=>starts.length>n && starts.at(-1)==='e3.mp4'",arg=before,timeout=15000)
            except Exception:
                print(json.dumps(dict(errors=errors,state=page.evaluate("({starts,saved,activity:Player.activity(),pos:document.getElementById('player-video').currentTime,duration:document.getElementById('player-video').duration,paused:document.getElementById('player-video').paused,ended:document.getElementById('player-video').ended,overlay:document.getElementById('player-overlay').className,nextHidden:document.getElementById('player-next-ep-btn').hidden})")),ensure_ascii=True))
                raise
            checks.append('fin native de la vidéo après Reprendre enchaîne automatiquement')
            page.evaluate('Player.close()');browser.close()
    assert not errors,errors
    report=dict(ok=True,checks=checks,errors=errors,production_server_used=False,production_data_written=False,
                synthetic_video=True,real_chromium=True)
    (ROOT/'logs/episode-browser-report-20261023.json').write_text(json.dumps(report,ensure_ascii=False,indent=2),encoding='utf-8')
    print(json.dumps(report,ensure_ascii=True))


if __name__=='__main__':main()
