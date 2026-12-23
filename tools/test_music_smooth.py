"""Deux vraies pistes WAV synthétiques : fondu, pause, volume et arrêt propre, sans serveur."""
from pathlib import Path
from urllib.parse import urlsplit
import io,json,re,wave,math,struct
try:
    from playwright.sync_api import sync_playwright
except ImportError as exc:  # test navigateur : sauté (avec la raison) plutôt qu'en erreur
    import unittest
    raise unittest.SkipTest('playwright absent : pip install playwright, puis playwright install chromium') from exc

ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'logs/music_smooth_20261021.json'
buffer=io.BytesIO()
with wave.open(buffer,'wb') as wav:
    wav.setparams((1,2,8000,0,'NONE','not compressed'))
    wav.writeframes(b''.join(struct.pack('<h',int(1200*math.sin(2*math.pi*220*i/8000))) for i in range(48000)))
audio=buffer.getvalue()
html=(ROOT/'static_next/index.html').read_text(encoding='utf-8')
html=re.sub(r'<script\b[^>]*>[\s\S]*?</script>','',html,flags=re.I)
html=re.sub(r'<link\b[^>]*>','',html,flags=re.I)
with sync_playwright() as pw:
    browser=pw.chromium.launch(args=['--autoplay-policy=no-user-gesture-required','--mute-audio'])
    page=browser.new_page(viewport={'width':1100,'height':780})
    errors=[]
    page.on('pageerror',lambda e:errors.append(str(e)))
    def route(r):
        path=urlsplit(r.request.url).path
        if path=='/':return r.fulfill(body=html,content_type='text/html')
        if path.startswith('/audio/'):
            return r.fulfill(body=audio,content_type='audio/wav')
        return r.fulfill(status=404,body='')
    page.route('**/*',route)
    page.goto('https://music-smooth.test/')
    page.evaluate('''() => {
      window.Auth={user:{id:'test'}};window._navApplying=true;window.feedback=[];window.played=[];
      const image='data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg" width="30" height="30"></svg>';
      window.API={musicStreamUrl:id=>'/audio/'+id,musicCoverUrl:()=>image,musicFeedback:async(id,value)=>{feedback.push({id,value});return {ok:true}},musicPlayed:async id=>{played.push(id);return {ok:true}},musicLyrics:async()=>({status:'none',lrc:''})};
    }''')
    for name in ['music-pip-themes','music','music-smooth-transitions']:
        page.add_script_tag(path=str(ROOT/f'static_next/js/{name}.js'))
    page.evaluate('''() => {
      Music._radioOff=true;Music._wire();Music.inited=true;
      Music._loadLyrics=()=>{};Music._fsRender=()=>{};
      window.tracks=[{id:'one',title:'Un',duration:6},{id:'two',title:'Deux',duration:6},{id:'three',title:'Trois',duration:6}];
      document.getElementById('fs-vol-input').value='.6';document.getElementById('fs-vol-input').dispatchEvent(new Event('input'));
      CvMusicSmooth.configure({enabled:true,seconds:2});Music.play(tracks,0);
    }''')
    page.wait_for_function('Music.track.id==="two"&&Music.audio.currentTime>.2',timeout=10000)
    state=page.evaluate('''() => ({current:Music.track.id,physical:Music.audio.volume,master:Music._volume(),audible:[...document.querySelectorAll('audio')].filter(a=>!a.paused&&a.volume>0).length,slider:document.getElementById('mbar-vol').value})''')
    assert state['audible']==2,state
    assert 0<state['physical']<.6 and abs(state['master']-.6)<.001 and state['slider']=='60',state
    page.evaluate('Music.audio.pause()')
    assert page.evaluate('[...document.querySelectorAll("audio")].filter(a=>!a.paused).length')==0
    page.evaluate('Music.audio.play()')
    page.wait_for_function('[...document.querySelectorAll("audio")].filter(a=>!a.paused).length===2')
    page.evaluate('''() => {const input=document.getElementById('fs-vol-input');input.value='.4';input.dispatchEvent(new Event('input'));}''')
    assert abs(page.evaluate('Music._volume()')-.4)<.001
    page.evaluate('Music.seek(1)')
    assert page.locator('audio').count()==1
    assert abs(page.evaluate('Music.audio.volume')-.4)<.001
    assert page.locator('#music-audio').count()==1
    page.evaluate('CvMusicSmooth.configure({enabled:false});Music.next()')
    assert page.evaluate('Music.track.id')=='three'
    assert page.locator('audio').count()==1
    assert page.evaluate('CvMusicSmooth.getSettings().seconds')==2
    page.evaluate('''() => {CvMusicSmooth.configure({enabled:true});Music.repeat=0;Music.shuffle=true;Math.random=()=>0;window.played=[];Music.play(tracks,0);Music.audio.playbackRate=3;}''')
    page.wait_for_function('Music.track.id==="three"&&Music.audio.ended',timeout=10000)
    assert page.evaluate('played')==['one','two','three']
    assert page.locator('audio').count()==1
    assert abs(page.evaluate('Music.audio.volume')-.4)<.001
    assert page.evaluate('feedback.some(f=>f.id==="one"&&f.value==="complete")')
    # Compte distinct : réglages isolés ; retour au compte de test et bornes de durée.
    page.evaluate('Auth.user={id:"other"};window.dispatchEvent(new Event("cv:music-pip-preference-change"))')
    assert page.evaluate('CvMusicSmooth.getSettings()')=={'enabled':False,'seconds':6}
    page.evaluate('Auth.user={id:"test"};window.dispatchEvent(new Event("cv:music-pip-preference-change"))')
    assert page.evaluate('CvMusicSmooth.getSettings().seconds')==2
    page.evaluate('CvMusicSmooth.configure({seconds:100})')
    assert page.evaluate('CvMusicSmooth.getSettings().seconds')==12
    assert not errors,errors
    report={'ok':True,'overlap':state,'pause_stops_both':True,'volume_slider_stable':True,'seek_removes_outgoing_audio':True,'manual_next_cleans_up':True,'full_shuffle_tour_without_repeats':True,'natural_completion_cleans_up':True,'per_account_settings':True,'seconds_range':[1,12],'server_started':False,'synthetic_audio_only':True}
    OUT.write_text(json.dumps(report,indent=2),encoding='utf-8')
    print(json.dumps(report))
    browser.close()
