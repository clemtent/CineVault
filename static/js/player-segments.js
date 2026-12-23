/* Semantic chapter fallback plus published server marks. A late end-of-credits
   boundary alone is an estimate, not proof of a post-credits scene. */
(function(){
  'use strict';
  const fold=s=>String(s||'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[-_’']/g,' ').replace(/\s+/g,' ').trim();
  function chapterKind(title){
    const s=fold(title);
    if(!s||/^(?:\d[\d:. ]*|(?:chapter|chapitre|partie|part|track)\s*\d+)$/i.test(s))return null;
    if(/\b(?:no|sans|pas de|aucune?) (?:scene )?(?:post|after) ?credits?\b/.test(s))return null;
    if(/\b(?:(?:post|after|mid|during) ?credits?(?: scene)?|(?:scene )?(?:post|apres|mi|pendant) (?:le |les )?generique|stinger|bonus scene|scene bonus)\b/.test(s))return 'post_credits';
    if(/\b(?:recap|previously|precedemment|resume des episodes|story so far)\b/.test(s))return 'recap';
    if(/\b(?:end credits?|closing credits?|ending|outro|generique (?:de )?fin|generique de cloture)\b/.test(s))return 'credits';
    if(/\b(?:intro|opening(?: credits?)?|ouverture|op)\b/.test(s))return 'intro';
    if(/\b(?:credits?|generique|ed)\b/.test(s))return 'generic_credits';
    return null;
  }
  function valid(kind,raw,duration){
    if(!raw||raw.start==null||raw.end==null)return null;const start=Number(raw.start),end=Math.min(Number(raw.end),duration>0?duration:Infinity);
    if(!Number.isFinite(start)||!Number.isFinite(end)||start<0||end<=start)return null;
    const len=end-start;
    if(kind==='intro'&&(len<5||len>300||start>Math.min(900,duration>0?duration*.35:900)))return null;
    if(kind==='recap'&&(len<5||len>300||start>180))return null;
    if((kind==='credits'||kind==='post_credits')&&duration>0&&start<duration*.5)return null;
    return {start,end,source:raw.source||'detected'};
  }
  function resolve({segments={},chapters=[],duration=0}={}){
    segments=segments||{};duration=Number(duration)||0;
    const out={intro:null,recap:null,credits:null},posts=[];
    for(const kind of Object.keys(out))out[kind]=valid(kind,segments[kind],duration);
    const incoming=Array.isArray(segments.post_credits)?segments.post_credits:[segments.post_credits];
    let candidate=null;
    for(const item of incoming){
      const source=item?.source||segments.segment_meta?.post_credits?.source;
      const p=valid('post_credits',item,duration);
      if(p){if(source==='audiofp'||source==='black')candidate={...p,estimated:true};else posts.push(p);}
    }
    const sorted=chapters.slice().sort((a,b)=>Number(a.start)-Number(b.start));
    const semantic={};
    sorted.forEach((c,i)=>{
      let kind=chapterKind(c.title);if(!kind)return;
      if(kind==='generic_credits')kind=duration>0&&Number(c.start)>=duration*.5?'credits':'intro';
      const mark=valid(kind,{start:c.start,end:c.end>c.start?c.end:sorted[i+1]?.start??duration,source:'chapters',title:c.title},duration);
      if(!mark)return;
      if(kind==='post_credits'){mark.title=c.title;posts.push(mark);}
      else if(!semantic[kind])semantic[kind]=mark;
    });
    for(const [kind,mark] of Object.entries(semantic))if(segments.segment_meta?.[kind]?.source!=='manual')out[kind]=mark;
    posts.sort((a,b)=>a.start-b.start);
    const unique=posts.filter((p,i)=>!posts.slice(0,i).some(q=>Math.abs(q.start-p.start)<2));
    const c=out.credits,estimate=!unique.length?(candidate||(c&&duration-c.end>=15?{start:c.end,end:duration,estimated:true}:null)):null;
    return {...out,posts:unique,estimate};
  }
  window.CvSegments={chapterKind,resolve};
})();
