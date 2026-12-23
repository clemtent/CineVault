"""Vérifie les scans décentrés dans le vrai rendu PiP, sans serveur ni compte."""
from pathlib import Path
import json
import time
from urllib.parse import urlsplit
try:
    from playwright.sync_api import sync_playwright
except ImportError as exc:  # test navigateur : sauté (avec la raison) plutôt qu'en erreur
    import unittest
    raise unittest.SkipTest('playwright absent : pip install playwright, puis playwright install chromium') from exc

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'logs/pip_cd_alignment_20261021'
OUT.mkdir(exist_ok=True)
KEY = 'aa83fb0b993cc2bc9dff6d9038cd987cca25c2e210bad3605ed37515e0f76312'

def scan(w, h, x, y, radius):
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}">
    <rect width="100%" height="100%" fill="white"/>
    <circle cx="{x}" cy="{y}" r="{radius}" fill="#c3bccc" stroke="#444" stroke-width="4"/>
    <path d="M{x-100} {y-80}h200v40h-200z" fill="#a34b68"/>
    <circle cx="{x}" cy="{y}" r="40" fill="#ddd" stroke="#333" stroke-width="4"/>
    <circle cx="{x}" cy="{y}" r="24" fill="white" stroke="#333" stroke-width="2"/></svg>'''.encode()

fixtures = {
    '1'*64: (scan(520, 500, 247, 255, 220), 'image/svg+xml', (247/520, 255/500)),
    '2'*64: (scan(500, 520, 263, 246, 220), 'image/svg+xml', (263/500, 246/520)),
}
real = ROOT / 'cache/music-edition-art' / (KEY + '.img')
if real.is_file():
    fixtures[KEY] = (real.read_bytes(), 'image/jpeg', (.486, .509))
report = {'ok': False, 'cases': [], 'server_started': False}

def route(request):
    path = urlsplit(request.request.url).path
    key = path.rsplit('/', 1)[-1]
    if key in fixtures:
        body, mime, _ = fixtures[key]
        return request.fulfill(body=body, content_type=mime)
    if path == '/':
        return request.fulfill(body='<html><head></head><body></body></html>', content_type='text/html')
    if path == '/api/music/cover/demo':
        return request.fulfill(body='<svg xmlns="http://www.w3.org/2000/svg" width="500" height="500"><rect width="500" height="500" fill="#873d51"/></svg>', content_type='image/svg+xml')
    return request.fulfill(status=404, body='')

with sync_playwright() as pw:
    browser = pw.chromium.launch()
    page = browser.new_page(viewport={'width': 380, 'height': 580})
    page.route('**/*', route)
    page.goto('https://pip-alignment.test/')
    page.add_style_tag(path=str(ROOT / 'static_next/css/tokens.css'))
    page.add_script_tag(path=str(ROOT / 'static_next/js/music-pip-themes.js'))
    page.add_script_tag(path=str(ROOT / 'static_next/js/music-physical-editions.js'))
    page.add_style_tag(content=page.evaluate('CvMusicPiPThemes.css()'))
    page.add_style_tag(path=str(ROOT / 'static_next/css/music-physical-editions.css'))
    page.evaluate('''() => {
      document.body.innerHTML=CvMusicPiPThemes.html();
      CvMusicPiPThemes.apply(document,'vinyl');
      document.getElementById('pip-root').dataset.cvTrack='demo';
      document.getElementById('pip-title').textContent='Sunrise (feat. Jason Walker)';
      document.getElementById('pip-artist').textContent='Kygo, Jason Walker';
      window.paint=key=>CvPhysicalEditions.paint(document.getElementById('pip-vinyl-rotor'),{
        status:'found',media_type:'cd',artwork:{medium:{url:'/api/music/edition-art/'+key,layout:'full'}}});
    }''')
    for key, (_, _, expected) in fixtures.items():
        start = time.monotonic()
        page.evaluate('key=>paint(key)', key)
        page.wait_for_selector('.cv-edition-medium[data-cv-disc-aligned=true][data-cv-loaded=true]')
        geometry = page.evaluate('CvPhysicalEditions.discGeometry(document.querySelector(".cv-edition-medium"))')
        assert abs(geometry['x']-expected[0]) < .005, geometry
        assert abs(geometry['y']-expected[1]) < .005, geometry
        if key == KEY:
            page.evaluate('document.querySelector(".cv-edition-medium").dataset.cvDiscAligned="false"')
            page.locator('.pip-art-frame').screenshot(path=str(OUT / 'avant.png'))
            page.evaluate('document.querySelector(".cv-edition-medium").dataset.cvDiscAligned="true"')
            page.locator('.pip-art-frame').screenshot(path=str(OUT / 'apres.png'))
        for width, height in [(380, 580), (320, 480), (640, 440)]:
            page.set_viewport_size({'width': width, 'height': height})
            for angle in [0, 45, 137, 270]:
                result = page.evaluate('''({g,angle})=>{
                  const rotor=document.getElementById('pip-vinyl-rotor'),im=rotor.querySelector('.cv-edition-medium');
                  rotor.style.animation='none';rotor.style.rotate=angle+'deg';
                  const x=parseFloat(getComputedStyle(im).left)+g.x*parseFloat(getComputedStyle(im).width);
                  const y=parseFloat(getComputedStyle(im).top)+g.y*parseFloat(getComputedStyle(im).height);
                  const r=rotor.getBoundingClientRect(),f=document.getElementById('pip-art-frame').getBoundingClientRect();
                  return {dx:x-rotor.clientWidth/2,dy:y-rotor.clientHeight/2,cx:r.x+r.width/2-f.x-f.width/2,cy:r.y+r.height/2-f.y-f.height/2};
                }''', {'g': geometry, 'angle': angle})
                assert max(map(abs, result.values())) < .8, result
        report['cases'].append({'key': key, 'geometry': geometry, 'rotations': 4, 'sizes': 3, 'elapsed': round(time.monotonic()-start, 3)})
    # Le même fichier peut revenir après un changement de format : aucune image
    # remontée, pas de géométrie CD conservée sur le vinyle et retour CD immédiat.
    page.evaluate('''key=>{
      const node=document.getElementById('pip-vinyl-rotor'),image=node.querySelector('.cv-edition-medium');
      const data={status:'found',media_type:'vinyl',artwork:{medium:{url:'/api/music/edition-art/'+key,layout:'full'}}};
      CvPhysicalEditions.paint(node,data);
      if(image.dataset.cvDiscAligned==='true')throw Error('Alignement CD conservé sur un vinyle');
      paint(key);
      if(node.querySelector('.cv-edition-medium')!==image||image.dataset.cvDiscAligned!=='true')throw Error('Image ou alignement perdu au retour CD');
    }''', key)
    # Une pochette adaptée n'est jamais prise pour un scan à recentrer.
    page.evaluate('paint("f".repeat(64))')
    page.wait_for_selector('.cv-edition-medium[data-cv-adapted=true][data-cv-loaded=true]')
    assert page.locator('.cv-edition-medium[data-cv-disc-aligned=true]').count() == 0
    assert page.evaluate('CvPhysicalEditions.discGeometry(document.querySelector(".cv-edition-medium"))') is None
    browser.close()
    report['ok'] = True
(OUT / 'qa.json').write_text(json.dumps(report, indent=2), 'utf8')
print(json.dumps({'ok': report['ok'], 'scans': len(report['cases']), 'positions': len(report['cases'])*12, 'fallback_preserved': True}))
