'use strict';
// Deterministic, local-only build. No package install, download or minification.
const fs=require('node:fs'),path=require('node:path'),crypto=require('node:crypto');
const base=__dirname;
const springSource=fs.readFileSync(path.join(base,'source/Spring.ts'),'utf8').replace(/\r/g,'');
const splineSource=fs.readFileSync(path.join(base,'source/cubic-spline-3.0.3.js'),'utf8').replace(/\r/g,'');
const spring=springSource.replace('export class Spring','class Spring').replace(/\bprivate\s+/g,'').replace(/([A-Za-z_$][\w$]*)\?:\s*(?:number|boolean)/g,'$1').replace(/:\s*(?:number|boolean|void)\b/g,'');
const spline=splineSource.replace('module.exports = class Spline','const Spline = class Spline');
const output=`/* Spicy motion primitives, revision 0ecf3925aac0e9b76b9095ee23b6d5118d9a18cc.
 * Original Spring.ts: Spikerko/spicy-lyrics (AGPL-3.0), with Fraktality MIT origin.
 * cubic-spline 3.0.3: Morgan Herlocker (MIT). See NOTICE.txt and adjacent licences.
 * Rebuild: node tools/build_spicy_motion.cjs. Complete sources are in ./source/.
 * This component contains no Spotify account, network, DOM or playback code. */
(function(global){'use strict';
${spring}
${spline}
const curves=Object.freeze({
  scale:new Spline([0,.7,1],[.95,1.0505,1]),
  letterScale:new Spline([0,.7,1],[.95,1.175,1]),
  y:new Spline([0,.9,1],[.01,-1/60,0]),
  letterY:new Spline([0,.9,1],[.01,-1/56,0]),
  glow:new Spline([0,.15,.6,1],[0,1,1,0])
});
global.CvSpicyMotion=Object.freeze({Spring,Spline,curves,revision:'0ecf3925aac0e9b76b9095ee23b6d5118d9a18cc'});
})(window);
`;
new(require('node:vm').Script)(output);
fs.writeFileSync(path.join(base,'spicy-motion.js'),output);
console.log('Spicy motion built '+crypto.createHash('sha256').update(output).digest('hex'));
const strip=file=>require('node:module').stripTypeScriptTypes(fs.readFileSync(path.join(base,'source',file),'utf8'),{mode:'strip'}).replace(/^import[^\n]*\n/gm,'').replace(/\bexport default function /g,'function ').replace(/^export /gm,'');
const animator=strip('LyricsAnimator.ts'),emphasize=strip('Emphasize.ts');
const d3Sin=fs.readFileSync(path.join(base,'source/d3-ease-3.0.1/sin.js'),'utf8').replace(/^export /gm,'');
let scopedCss=fs.readFileSync(path.join(base,'source/Mixed.css'),'utf8').replace(/#SpicyLyricsPage/g,'.cv-al-root[data-upstream=true]').replace(/\.LyricsContainer\s+/g,'').replace(/\.LyricsContent/g,'.cv-al-scroller').replace(/\.spicy-pip-wrapper\s+/g,'.pip-root ');
// Preserve the upstream gradient stops and animated alpha; choose their RGB ink
// from the owner document's light/dark palette instead of assuming white text.
scopedCss=scopedCss.replace(/rgba\(\s*255\s*,\s*255\s*,\s*255\s*,\s*(var\([^)]*\)|[\d.]+%?)\s*\)/g,'rgb(from var(--cv-al-ink) r g b / $1)')
  .replace(/rgba\(\s*var\(--gradient-color\)\s*,\s*var\(--gradient-color\)\s*,\s*var\(--gradient-color\)\s*,\s*(var\([^)]*\))\s*\)/g,'rgb(from var(--cv-al-ink) r g b / $1)')
  .replace(/color:\s*white\s*;/g,'color:var(--cv-al-ink);');
scopedCss+=`
.cv-al-root[data-upstream=true] .cv-al-scroller{--DefaultLyricsSize:var(--cv-al-size)!important}
.cv-al-root[data-upstream=true][data-reduce-motion=true] .line,.cv-al-root[data-upstream=true][data-reduce-motion=true] .word,.cv-al-root[data-upstream=true][data-reduce-motion=true] .letter,.cv-al-root[data-upstream=true][data-reduce-motion=true] .letterGroup{transform:none!important;scale:1!important;animation:none!important;transition:none!important}
@media(prefers-reduced-motion:reduce){.cv-al-root[data-upstream=true]:not([data-respect-system-motion=false]) .line,.cv-al-root[data-upstream=true]:not([data-respect-system-motion=false]) .word,.cv-al-root[data-upstream=true]:not([data-respect-system-motion=false]) .letter,.cv-al-root[data-upstream=true]:not([data-respect-system-motion=false]) .letterGroup{transform:none!important;scale:1!important;animation:none!important;transition:none!important}}
`;
const animateOutput=`/* Complete original Spicy Lyrics Animate + Emphasize at 0ecf3925aac0e9b76b9095ee23b6d5118d9a18cc.
 * AGPL-3.0: see NOTICE.txt, LICENSE-AGPL-3.0.txt, ./source/, and build.cjs.
 * TypeScript/import/export syntax, CSS scoping and palette RGB ink are adapted.
 * No Spotify, account, provider or network service is loaded by this component. */
(function(global){'use strict';
global.CvSpicyAnimate=Object.freeze({revision:'0ecf3925aac0e9b76b9095ee23b6d5118d9a18cc',css:()=>${JSON.stringify(scopedCss)},create(env){
 const {Spring,Spline}=global.CvSpicyMotion,performance=env.performance,document=env.document;
 ${d3Sin}
 const easeSinOut=sinOut;
 const makeStore=value=>{const listeners=new Set();return{get:()=>value,set:next=>{value=next;listeners.forEach(fn=>fn(value))},subscribe:fn=>{listeners.add(fn);fn(value);return()=>listeners.delete(fn)},clear:()=>listeners.clear()}};
 const $currentLyricsType=makeStore('Syllable'),$simpleLyricsMode=makeStore(false),$simpleLyricsModeRenderingType=makeStore('calculate');
 const LyricsObject={Types:{Syllable:{Lines:[]},Line:{Lines:[]},Static:{Lines:[]}}};
 const SimpleLyricsMode_LetterEffectsStrengthConfig={LongerThan:1500,Longer:{Glow:.4,YOffset:.45,Scale:1.103},Shorter:{Glow:.285,YOffset:.1,Scale:1.09}};
 const preHiddenDotLineMs=500,BlurMultiplier=1.25,timeOffset=0,IdleEmphasisLyricsScale=.95,ConvertTime=value=>value*1000,ArabicPersianRegex=/[\\u0600-\\u06ff]/;
 let onMounted=()=>{},CurrentLineLyricsObject=-1;
 const setOnNewElementMounted=fn=>{onMounted=fn};
 ${animator}
 ${emphasize}
 return Object.freeze({Animate,findActiveElement,registry:LyricsObject,stores:{$currentLyricsType,$simpleLyricsMode,$simpleLyricsModeRenderingType},onMounted:()=>onMounted(),setCurrent:i=>{CurrentLineLyricsObject=i},Emphasize,reset:()=>{setBlurringLastLine(null);lastFrameTime=performance.now()},destroy:()=>{Object.values(LyricsObject.Types).forEach(type=>type.Lines.length=0);_styleQueue.clear();$simpleLyricsMode.clear();$currentLyricsType.clear();$simpleLyricsModeRenderingType.clear();onMounted=()=>{}}});
}});
})(window);
`;
new(require('node:vm').Script)(animateOutput);fs.writeFileSync(path.join(base,'spicy-animate.js'),animateOutput);fs.writeFileSync(path.join(base,'spicy-renderer.css'),scopedCss);console.log('Complete Spicy Animate built '+crypto.createHash('sha256').update(animateOutput).digest('hex'));
