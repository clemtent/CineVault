/* Immersive episode chooser. One progress request per opening, independent of
   season/filter changes. Keep cards stable while playback progress advances. */
(function(){
  'use strict';
  const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const play='<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M8 5v14l11-7z"/></svg>';
  const check='<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" aria-hidden="true"><path d="m5 12 4 4L19 6"/></svg>';
  const season=ep=>ep?.season_number!==null&&ep?.season_number!==''&&Number.isFinite(Number(ep?.season_number))?Number(ep.season_number):1;
  const stamp=s=>{s=Math.max(0,Math.floor(Number(s)||0));return Math.floor(s/60)+':'+String(s%60).padStart(2,'0');};
  function create(options){
    const root=options.element,sc=root.querySelector('.plx-eps__scroll'),grid=root.querySelector('#plx-eps-list'),hero=root.querySelector('#plx-eps-feature'),select=root.querySelector('#plx-eps-season');
    const all=root.querySelector('[data-eps-all]'),seen=root.querySelector('[data-eps-seen]'),heading=root.querySelector('#plx-eps-grid-title'),count=root.querySelector('#plx-eps-count'),empty=root.querySelector('#plx-eps-empty');
    const spoilers=root.querySelector('[data-eps-spoilers]');
    let ctx=null,rows=new Map(),selected=1,showSeen=false,showAll=false,heroIndex=-1,sequence=0,lastSecond=-1;
    let showSpoilers=false,heroMasked=false,lastSafeIndex=-1;
    const image=(ep,size)=>ep.still_path?options.image(ep.still_path,size):'';
    const label=(ep,i)=>ep.title||(ctx.isChannel?tr('Programme {n}',{n:i+1}):tr('Épisode {n}',{n:ep.episode_number||i+1}));
    const number=(ep,i)=>ctx.isChannel?String(i+1):tr('É{n}',{n:ep.episode_number||i+1});
    function needsProtection(row) {
      if (ctx.isChannel || row.done || row.i === ctx.currentIndex) return false;
      // Les spéciaux ne font pas partie de la suite proposée pendant une saison ordinaire.
      return row.i > lastSafeIndex || (season(row.ep) === 0 && season(ctx.episodes[ctx.currentIndex]) !== 0);
    }
    const masked = row => !showSpoilers && needsProtection(row);
    function cardTitle(row, hide) {
      if (hide) return tr('Épisode {n}', {n: row.ep.episode_number || row.i + 1});
      return number(row.ep,row.i) + ' · ' + label(row.ep,row.i);
    }
    function pick(i){const row=rows.get(i);if(!row?.ep.file_path)return;options.pick(i);}
    function paintCardIdentity(row, hide) {
      if (row.masked === hide) return;
      row.masked = hide;
      const media = row.card.querySelector('.plx-ep__media');
      const src = hide ? '' : image(row.ep,'w500');
      media.classList.remove('has-no-image');
      media.firstElementChild.outerHTML = src
        ? '<img class="plx-ep__img" src="'+esc(src)+'" alt="" loading="lazy" decoding="async">'
        : '<span class="plx-ep__img plx-ep__img--empty" aria-hidden="true">'+play+'</span>';
      const img = media.querySelector('img');
      if (img) img.addEventListener('error', () => {
        if (img.parentElement !== media) return;
        img.hidden = true;
        media.classList.add('has-no-image');
      }, {once:true});
      row.card.querySelector('.plx-ep__line').textContent = cardTitle(row,hide);
    }
    function paintRow(row){
      const {card,ep,i}=row,done=row.done&&i!==ctx.currentIndex;
      const hide=masked(row);
      paintCardIdentity(row,hide);
      card.classList.toggle('is-seen',done);
      const fill=card.querySelector('.plx-ep__fill');fill.style.transform='scaleX('+Math.min(1,row.duration>0?row.position/row.duration:done?1:0)+')';
      fill.parentElement.hidden=!done&&row.position<=0;
      const parts=[];if(row.duration>0)parts.push(Math.round(row.duration/60)+' min');if(!done&&row.position>0&&row.duration>row.position)parts.push(tr('Reste {n} min',{n:Math.ceil((row.duration-row.position)/60)}));
      card.querySelector('.plx-ep__meta').textContent=ep.file_path?parts.join(' · '):tr('Indisponible');
      card.querySelector('.plx-ep__seen').hidden=!done;
      card.setAttribute('aria-label',cardTitle(row,hide)+(parts.length?', '+parts.join(', '):'')+(!ep.file_path?', '+tr('fichier indisponible'):''));
    }
    function paintHero(){
      const row=rows.get(heroIndex);if(!row)return;
      const current=heroIndex===ctx.currentIndex,clock=current?options.clock():null;
      const duration=current&&clock.duration>0?clock.duration:row.duration,position=current?Math.max(0,clock.position):row.position;
      const fill=hero.querySelector('[data-hero-fill]');fill.style.transform='scaleX('+Math.min(1,duration>0?position/duration:0)+')';
      fill.parentElement.hidden=!(duration>0&&position>0);
      hero.querySelector('[data-hero-time]').textContent=duration>0?(position>0?tr('{a} min sur {b} min',{a:Math.floor(position/60),b:Math.round(duration/60)}):Math.round(duration/60)+' min'):'';
      const action=hero.querySelector('[data-hero-play]');action.querySelector('span').textContent=current?tr('Reprendre'):row.done?tr('Revoir'):position>0?tr('Reprendre'):tr('Lecture');
      action.disabled=!row.ep.file_path;
      action.setAttribute('aria-label',current?tr('Reprendre {title}',{title:cardTitle(row,heroMasked)}):tr('Lire {title}',{title:cardTitle(row,heroMasked)}));
    }
    function mountHero(i){
      const row=rows.get(i),hide=!!row&&masked(row);
      if(heroIndex===i&&heroMasked===hide&&hero.firstElementChild){paintHero();return;}
      heroIndex=i;heroMasked=hide;hero.hidden=!row;if(!row){hero.textContent='';return;}
      const src=hide?'':image(row.ep,'w780');
      hero.innerHTML=(src?'<img class="plx-eps-feature__image" src="'+esc(src)+'" alt="" decoding="async">':'<div class="plx-eps-feature__placeholder" aria-hidden="true">'+play+'</div>')+
        '<div class="plx-eps-feature__shade"></div><div class="plx-eps-feature__content"><h3>'+esc(cardTitle(row,hide))+'</h3>'+
        '<div class="plx-eps-feature__actions"><div class="plx-eps-feature__progress"><div class="plx-eps-feature__track" hidden><span data-hero-fill></span></div><span data-hero-time></span></div><button type="button" class="plx-eps-feature__play" data-hero-play>'+play+'<span>'+esc(tr('Reprendre'))+'</span></button></div></div>';
      const img=hero.querySelector('img');if(img)img.addEventListener('error',()=>{if(hero.contains(img)){img.hidden=true;hero.classList.add('has-no-image');}},{once:true});
      hero.classList.remove('has-no-image');paintHero();
    }
    function filter(resetScroll=false){
      if(!ctx)return;
      root.dataset.mode=showAll?'all':showSeen?'seen':'preview';
      const inSeason=[...rows.values()].filter(r=>ctx.isChannel||season(r.ep)===selected);
      const playing=inSeason.find(r=>r.i===ctx.currentIndex),feature=playing||inSeason.find(r=>!r.done&&r.ep.file_path)||inSeason.find(r=>r.ep.file_path)||inSeason[0];
      mountHero(feature?.i??-1);
      const candidates=inSeason.filter(r=>r.i!==heroIndex&&(showAll||(showSeen?r.done:!r.done&&(!playing||r.i>ctx.currentIndex))));
      const visibleRows=new Set((showAll||showSeen||ctx.isChannel?candidates:candidates.slice(0,4)).map(r=>r.i));
      let visible=0,watched=0;
      rows.forEach(row=>{
        const belongs=ctx.isChannel||season(row.ep)===selected;
        if(belongs&&row.i!==heroIndex&&row.done)watched++;
        row.card.hidden=!visibleRows.has(row.i);
        if(!row.card.hidden)visible++;
      });
      heading.textContent=ctx.isChannel?tr('Les programmes'):showAll?tr('Tous les épisodes'):showSeen?tr('Les épisodes vus'):playing?tr('La suite de ta saison'):tr('Les épisodes de cette saison');
      count.textContent=ctx.isChannel?tr(visible!==1?'{n} programmes':'{n} programme',{n:visible}):tr(visible!==1?'{n} épisodes':'{n} épisode',{n:visible});
      empty.hidden=visible>0;empty.textContent=inSeason.length?tr('Les autres épisodes de cette saison ont déjà été vus.'):tr('Aucun épisode disponible pour cette saison.');
      if(inSeason.length===1)empty.textContent=tr('Cet épisode est le seul disponible dans cette saison.');
      seen.hidden=!watched;seen.querySelector('span').textContent=showSeen?tr('Masquer les épisodes vus'):tr('Afficher les épisodes vus');seen.setAttribute('aria-expanded',String(showSeen));
      all.querySelector('span').textContent=showAll?tr('À regarder'):tr('Tous les épisodes');all.setAttribute('aria-pressed',String(showAll));all.hidden=ctx.isChannel;
      spoilers.hidden = ![...rows.values()].some(needsProtection);
      spoilers.textContent = showSpoilers ? tr('Masquer les spoilers') : tr('Afficher les spoilers');
      spoilers.setAttribute('aria-expanded', String(showSpoilers));
      if(resetScroll)sc.scrollTop=0;
    }
    function open(context){
      if(!ctx||ctx.showKey!==context.showKey||ctx.isChannel!==context.isChannel)showSpoilers=false;
      ctx=context;const seq=++sequence;rows=new Map();heroIndex=-1;lastSecond=-1;showSeen=false;showAll=false;
      lastSafeIndex=Math.max(ctx.currentIndex,options.nextIndex());
      const titleEl=root.querySelector('#plx-eps-title');titleEl.setAttribute('data-no-tr','');titleEl.textContent=ctx.seriesName||tr('Épisodes');
      const episodes=Array.isArray(ctx.episodes)?ctx.episodes:[];
      selected=season(episodes[ctx.currentIndex]);
      const seasons=[...new Set(episodes.map(season))].sort((a,b)=>a-b);
      select.innerHTML=seasons.map(s=>'<option value="'+s+'">'+esc(s===0?tr('Spéciaux'):tr('Saison {n}',{n:s}))+'</option>').join('');select.value=selected;
      select.parentElement.hidden=ctx.isChannel||!seasons.length;
      grid.textContent='';
      const fragment=document.createDocumentFragment();
      episodes.forEach((ep,i)=>{
        const card=document.createElement('button');card.type='button';card.className='plx-ep';card.dataset.idx=i;card.dataset.season=season(ep);card.disabled=!ep.file_path;
        card.innerHTML='<span class="plx-ep__media"><span class="plx-ep__img"></span>'+
          '<span class="plx-ep__seen" hidden>'+check+'<span>'+esc(tr('Vu'))+'</span></span><span class="plx-ep__play" aria-hidden="true">'+play+'</span><span class="plx-ep__prog" hidden><span class="plx-ep__fill"></span></span></span>'+
          '<span class="plx-ep__info"><span class="plx-ep__line"></span><span class="plx-ep__meta"></span></span>';
        const row={i,ep,card,done:ep.watched===true||ep.watch_status==='watched',duration:Number(ep.duration)||Number(ep.runtime)*60||0,position:Number(ep.position)||0};rows.set(i,row);paintRow(row);fragment.appendChild(card);
      });
      grid.appendChild(fragment);filter(true);
      const paths=[...new Set(episodes.map(ep=>ep.file_path).filter(Boolean))].slice(0,500);
      if(!ctx.isChannel&&paths.length&&options.progress)Promise.resolve().then(()=>options.progress(paths)).then(map=>{
        if(seq!==sequence||!ctx||!map)return;
        rows.forEach(row=>{
          const p=map[row.ep.file_path];if(!p)return;
          row.duration=Number(p.duration)||row.duration;row.position=Math.max(0,Number(p.position)||0);
          row.done=row.done||p.finished===true||(row.duration>0&&row.position/row.duration>=.92);paintRow(row);
        });filter();
      }).catch(()=>{});
    }
    select.addEventListener('change',()=>{selected=Number(select.value);filter(true);});
    all.addEventListener('click',()=>{showAll=!showAll;showSeen=false;filter();});
    seen.addEventListener('click',()=>{showSeen=!showSeen;showAll=false;filter();});
    spoilers.addEventListener('click', () => {
      showSpoilers = !showSpoilers;
      rows.forEach(paintRow);
      filter();
    });
    hero.addEventListener('click',e=>{if(e.target.closest('[data-hero-play]'))pick(heroIndex);});
    grid.addEventListener('click',e=>{const card=e.target.closest('.plx-ep');if(card&&!card.disabled)pick(Number(card.dataset.idx));});
    return {open,close(){sequence++;ctx=null;},tick(){if(!ctx)return;const t=Math.floor(options.clock().position);if(t===lastSecond)return;lastSecond=t;paintHero();},focusTarget(){return hero.querySelector('button:not(:disabled)')||grid.querySelector('.plx-ep:not([hidden]):not(:disabled)')||select;},
      navigate(key,element){
        if(!element.matches('.plx-ep'))return false;
        const from=element.getBoundingClientRect(),cx=from.left+from.width/2,cy=from.top+from.height/2;
        const vertical=key==='ArrowUp'||key==='ArrowDown',forward=key==='ArrowDown'||key==='ArrowRight';
        const candidates=[...grid.querySelectorAll('.plx-ep:not([hidden]):not(:disabled)')].filter(c=>c!==element).map(c=>{const r=c.getBoundingClientRect();return {c,dx:r.left+r.width/2-cx,dy:r.top+r.height/2-cy};}).filter(c=>vertical?(forward?c.dy>1:c.dy<-1):(Math.abs(c.dy)<from.height*.5&&(forward?c.dx>1:c.dx<-1)));
        candidates.sort((a,b)=>vertical?Math.abs(a.dy)-Math.abs(b.dy)||Math.abs(a.dx)-Math.abs(b.dx):Math.abs(a.dx)-Math.abs(b.dx));
        const next=candidates[0]?.c||(key==='ArrowUp'?(spoilers.hidden?hero.querySelector('button:not(:disabled)'):spoilers):null);
        if(next){next.focus({preventScroll:true});next.scrollIntoView({block:'nearest'});}return true;
      }};
  }
  window.CvEpisodes={create};
})();
