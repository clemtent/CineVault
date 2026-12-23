"""Playlists personnelles : attente réseau, défilement et réponses anciennes, sans serveur."""
from pathlib import Path
import json
try:
    from playwright.sync_api import sync_playwright
except ImportError as exc:  # test navigateur : sauté (avec la raison) plutôt qu'en erreur
    import unittest
    raise unittest.SkipTest('playwright absent : pip install playwright, puis playwright install chromium') from exc

ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'logs/music_playlist_live_20261021.json'
with sync_playwright() as pw:
    browser=pw.chromium.launch()
    page=browser.new_page(viewport={'width':1100,'height':700})
    errors=[]
    page.on('pageerror',lambda e:errors.append(str(e)))
    page.route('**/*',lambda r:r.fulfill(body='<html><body><div id="view-music" style="height:650px;overflow:auto"><div id="music-content"></div></div></body></html>',content_type='text/html'))
    page.goto('https://playlist-live.test/')
    for name in ['tokens','music-collections']:
        page.add_style_tag(path=str(ROOT/f'static_next/css/{name}.css'))
    page.add_style_tag(content='.plrow{min-height:68px}.music-collection-batch{min-height:340px}.plgrid{display:grid;grid-template-columns:repeat(3,1fr)}')
    page.add_script_tag(path=str(ROOT/'static_next/js/music.js'))
    page.add_script_tag(path=str(ROOT/'static_next/js/live-render.js'))
    page.evaluate('''() => {
      window._navApplying=true;window.calls=0;window.gate=null;window.fail=false;
      window.fixture={id:1,name:'Playlist personnelle',items:Array.from({length:180},(_,i)=>({id:'t'+i,title:'Titre '+i,artist:'Inconnu',album:'Album',duration:180,has_cover:1}))};
      window.cards=Array.from({length:80},(_,i)=>({id:i+1,name:'Playlist '+i,count:10,cover_id:'t'+i}));
      const cover='data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"><rect width="20" height="20" fill="teal"/></svg>';
      window.API={musicCoverUrl:()=>cover,plGet:async()=>{calls++;if(gate)await gate;if(fail)throw Error('Hors ligne');return structuredClone(fixture)},plList:async()=>{calls++;if(gate)await gate;return structuredClone(cards)}};
      Music.tab='playlists';Music._curThunk=()=>{};
    }''')
    page.evaluate('Music._openPlaylist(1)')
    page.wait_for_selector('.plrow')
    page.evaluate('''() => {
      window.row=document.querySelector('.plrow');window.hero=document.querySelector('h1');
      window.observer=new MutationObserver(r=>window.changes+=r.filter(x=>x.type==='childList').length);window.changes=0;
      observer.observe(document.getElementById('music-content'),{subtree:true,childList:true});
      document.getElementById('view-music').scrollTop=2000;
      window.gate=new Promise(resolve=>window.release=resolve);window.refresh=Music._refreshLibraryView();
    }''')
    page.evaluate('document.getElementById("view-music").scrollTop=4400')
    assert page.locator('.plrow').count()==180
    page.evaluate('release();gate=null;refresh')
    assert page.evaluate('row===document.querySelector(".plrow")&&hero===document.querySelector("h1")')
    assert page.evaluate('document.getElementById("view-music").scrollTop')==4400
    assert page.evaluate('changes')==0
    # Une vraie modification conserve la recherche et la position atteinte pendant la requête.
    page.locator('.music-auto-search input').fill('Titre')
    page.evaluate('''() => {
      gate=new Promise(resolve=>window.release=resolve);window.refresh=Music._refreshLibraryView();
      fixture.items.push({id:'new',title:'Titre ajouté',artist:'Inconnu',duration:90});
      document.getElementById('view-music').scrollTop=5400;
    }''')
    page.evaluate('release();gate=null;refresh')
    assert page.locator('.plrow').count()==181
    assert page.locator('.music-auto-search input').input_value()=='Titre'
    assert page.evaluate('document.getElementById("view-music").scrollTop')==5400
    page.evaluate('window.fail=true;window.kept=document.querySelector(".pl-list")')
    page.evaluate('Music._refreshLibraryView().catch(()=>{})')
    assert page.evaluate('kept===document.querySelector(".pl-list")')
    page.evaluate('window.fail=false;Music._curThunk=()=>{};Music._renderPlaylists(document.getElementById("music-content"))')
    page.wait_for_selector('.plgrid')
    for _ in range(3):
        page.locator('.music-auto-more button').click()
    loaded=page.locator('.plhome').count()
    page.evaluate('window.kept=document.querySelector(".plhome");Music._refreshLibraryView()')
    assert page.evaluate('kept===document.querySelector(".plhome")')
    page.evaluate('cards.push({id:99,name:"Nouvelle playlist",count:2});Music._refreshLibraryView()')
    assert page.locator('.plhome').count()>=loaded
    page.evaluate('''() => {
      gate=new Promise(resolve=>window.release=resolve);window.refresh=Music._refreshLibraryView();
      Music._curThunk=()=>{};document.getElementById('music-content').innerHTML='<h1>Autre page</h1>';
    }''')
    page.evaluate('release();gate=null;refresh')
    assert page.locator('#music-content h1').inner_text()=='Autre page'
    assert not errors,errors
    report={'ok':True,'stable_rows':180,'keeps_content_during_fetch':True,'keeps_scroll_during_fetch':True,'preserves_filter_on_change':True,'keeps_loaded_playlists':loaded,'ignores_old_responses':True,'keeps_content_on_failure':True,'server_started':False}
    OUT.write_text(json.dumps(report,indent=2),encoding='utf-8')
    print(json.dumps(report))
    browser.close()
