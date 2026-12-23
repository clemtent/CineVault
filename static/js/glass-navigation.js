/* A shared moving lens follows the real active section, including entries in Plus. */
(function () {
  "use strict";
  function init() {
    const nav=document.querySelector(".cv-topnav"); if (!nav || nav.querySelector(".cv-home-nav-lens")) return;
    const icons={
      home:'m3 10 9-7 9 7v10H3zM9 20v-7h6v7',movies:'M3 3h18v18H3zM7 3v18M17 3v18M3 8h4M3 16h4M17 8h4M17 16h4',
      series:'M3 6h18v14H3zM8 2l4 4 4-4M8 23h8',favorites:'M6 3h12v18l-6-4-6 4z',
      canaltv:'M4 7h16v13H4zM8 3l4 4 4-4',music:'M9 18V5l11-2v13M9 8l11-2M5 22a4 4 0 1 0 0-8 4 4 0 0 0 0 8M16 20a4 4 0 1 0 0-8 4 4 0 0 0 0 8',
      livetv:'M3 5h18v14H3zM8 22h8M12 19v3M10 9l5 3-5 3z',musicvideo:'M3 4h18v16H3zM10 8l6 4-6 4z',youtube:'M4 5h16a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2zM10 8l6 4-6 4z',
      radio:'M4 8h16v12H4zM4 8l14-5M8 12h4M8 16h1M16 14h1',sagas:'m12 3 9 5-9 5-9-5zM3 12l9 5 9-5M3 17l9 5 9-5',random:'M16 3h5v5M4 20 21 3M21 16v5h-5M15 15l6 6M4 4l5 5',
      requests:'M4 5h16v14H4zM12 8v8M8 12h8',suggestions:'M9 18h6M9 21h6M8 14a6 6 0 1 1 8 0l-1 2H9z',community:'M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2M22 21v-2a4 4 0 0 0-3-3.87M9 3a4 4 0 1 0 0 8 4 4 0 0 0 0-8M16 3a4 4 0 0 1 0 8'
    };
    nav.querySelectorAll('.cv-topnav__item,.cv-topnav__link[data-view]').forEach(item=>{
      const shape=icons[item.dataset.view || (item.id==='random-btn'?'random':'')];if(!shape || item.querySelector('svg'))return;
      const icon=document.createElementNS('http://www.w3.org/2000/svg','svg'),path=document.createElementNS('http://www.w3.org/2000/svg','path');
      icon.setAttribute('viewBox','0 0 24 24');icon.setAttribute('fill','none');icon.setAttribute('stroke','currentColor');icon.setAttribute('stroke-width','1.7');icon.setAttribute('stroke-linecap','round');icon.setAttribute('stroke-linejoin','round');icon.setAttribute('aria-hidden','true');path.setAttribute('d',shape);icon.appendChild(path);item.prepend(icon);
    });
    const lens=document.createElement("span"); lens.className="cv-home-nav-lens"; lens.setAttribute("aria-hidden","true"); nav.prepend(lens);
    const glint=document.createElement('span');glint.className='cv-nav-lens__glint';lens.append(glint);
    const hover=document.createElement('span');hover.className='cv-nav-hover-lens';hover.setAttribute('aria-hidden','true');hover.hidden=true;nav.append(hover);
    const hoverGlass=document.createElement('span');hoverGlass.className='cv-nav-hover-lens__glass';hover.append(hoverGlass);
    const hoverLight=document.createElement('span');hoverLight.className='cv-nav-hover-light';hoverGlass.append(hoverLight);
    const more=nav.querySelector('.cv-topnav__morebtn');
    const moreLabel=more?.querySelector('.cv-topnav__more-label');
    const topbar=nav.closest('#topbar');
    const island=nav.closest('.cv-navigation-island');
    const brand=island?.querySelector('.topbar-left');
    const controls=topbar?.querySelector('.topbar-right');
    const direct=[...nav.querySelectorAll(':scope > .cv-topnav__link[data-view]')];
    const menuLinks=[...nav.querySelectorAll('.cv-topnav__item[data-view]')];
    const overflowOrder=['radio','musicvideo','canaltv','music'].map(view=>({
      tab:direct.find(item=>item.dataset.view===view),
      item:menuLinks.find(item=>item.dataset.view===view)
    })).filter(({tab,item})=>tab&&item);
    const width=element=>element.getBoundingClientRect().width;
    const pixels=value=>parseFloat(value)||0;
    const padding=style=>pixels(style.paddingLeft)+pixels(style.paddingRight);
    const edges=style=>padding(style)+pixels(style.borderLeftWidth)+pixels(style.borderRightWidth);
    function fitNavigation() {
      if(!island||!brand||!controls||!more||!nav.offsetWidth)return;
      nav.setAttribute('data-overflow-fit','');
      // Measure folded tabs outside the flex line so the current layout remains stable.
      nav.setAttribute('data-overflow-measure','');
      const topStyle=getComputedStyle(topbar);
      const islandStyle=getComputedStyle(island);
      const navStyle=getComputedStyle(nav);
      const islandSpace=topbar.clientWidth-padding(topStyle)-width(controls)-pixels(topStyle.columnGap);
      const available=Math.min(islandSpace,pixels(islandStyle.maxWidth)||Infinity)
        -edges(islandStyle)-width(brand)-pixels(islandStyle.columnGap)-edges(navStyle);
      const gap=pixels(navStyle.columnGap);
      const tabWidths=new Map(direct.map(tab=>[tab,width(tab)+gap]));
      let required=width(more.parentElement)+[...tabWidths.values()].reduce((total,tabWidth)=>total+tabWidth,0);
      nav.removeAttribute('data-overflow-measure');
      const focusedElement=document.activeElement;
      let focusTarget=null;
      for(const {tab,item} of overflowOrder) {
        const overflow=required>available;
        if(overflow)required-=tabWidths.get(tab);
        tab.toggleAttribute('data-nav-overflow',overflow);
        item.toggleAttribute('data-nav-overflow',overflow);
        if(overflow&&focusedElement===tab)focusTarget=item.offsetWidth?item:more;
        if(!overflow&&focusedElement===item)focusTarget=more;
      }
      nav.toggleAttribute('data-overflow-tight',required>available);
      focusTarget?.focus({preventScroll:true});
    }
    const motion=matchMedia('(prefers-reduced-motion: reduce)');
    let frame=0,animation=null,shine=null,placed=false,last=null;
    let pointed=null,focused=null,hoverFrame=0,hoverTarget=null,hoverGoal=null,hoverBase=null,pointer=null,hoverRect=null;
    let hoverState=null,hoverTime=0,hoverVisible=false;
    // The requested liquid style opts into this short slide; the app's explicit
    // no-animation and performance settings still take precedence.
    const reduced=()=>motion.matches||document.documentElement.matches('.perf,.cv-reduce-motion')||document.body.classList.contains('no-animations');
    const geometry=el=>{
      const box=nav.getBoundingClientRect(),r=el.getBoundingClientRect();
      return {x:r.left-box.left-nav.clientLeft,y:r.top-box.top-nav.clientTop,w:r.width,h:r.height};
    };
    // Only transforms run during the slide: no layout, animated radius or blur.
    // The rim keeps the same rounded rectangle at rest and throughout motion.
    const liquidFrames=(from,to,strength=1)=>{
      const frames=[],dx=(to.x+to.w/2)-(from.x+from.w/2),dy=(to.y+to.h/2)-(from.y+from.h/2);
      for(let i=0;i<=24;i++){
        const u=i/24,e=Math.exp(-7.5*u),p=1-e*(Math.cos(8*u)+(7.5/8)*Math.sin(8*u));
        const progress=Math.max(0,Math.min(1,p));
        const pulse=u<.7?Math.sin(Math.PI*u/.7)*Math.exp(-1.8*u):0;
        const stretch=Math.min(42,Math.abs(dx)*.23)*pulse*strength;
        const w=from.w+(to.w-from.w)*progress+stretch;
        const h=(from.h+(to.h-from.h)*progress)*(1-.075*pulse*strength);
        const over=Math.min(9,Math.abs(dx)*.06),travel=Math.max(Math.min(0,dx)-over,Math.min(Math.max(0,dx)+over,dx*p));
        const x=from.x+from.w/2+travel-w/2,y=from.y+from.h/2+dy*progress-h/2;
        frames.push({transform:`translate(${x}px,${y}px) scale(${w/to.w},${h/to.h})`,offset:u});
      }
      frames[0]={transform:`translate(${from.x}px,${from.y}px) scale(${from.w/to.w},${from.h/to.h})`,offset:0};
      frames[24]={transform:`translate(${to.x}px,${to.y}px) scale(1,1)`,offset:1};
      return frames;
    };
    // One continuous spring keeps both position and velocity when its target
    // changes. Pointer movement never cancels/restarts a keyframe animation.
    const spring=(value,velocity,target,omega,dt)=>{
      const gap=value-target,c=velocity+omega*gap,e=Math.exp(-omega*dt);
      return [(gap+c*dt)*e+target,(velocity-omega*c*dt)*e];
    };
    const hideHover=(immediate=false)=>{
      hoverVisible=false;hoverTarget=null;hoverGoal=null;hoverRect=null;
      if(immediate||reduced()){
        if(hoverFrame)cancelAnimationFrame(hoverFrame);
        hoverFrame=0;hoverTime=0;hoverState=null;hover.hidden=true;hover.style.opacity='0';return;
      }
      if(!hover.hidden)scheduleHover();
    };
    const stepHover=time=>{
      hoverFrame=0;
      const target=pointed||focused,changed=hoverTarget!==target||!hoverGoal||!hoverState||hover.hidden;
      const disabled=reduced();
      if(!target||nav.closest('[inert]'))hoverVisible=false;
      else if(changed){
        if(!target.offsetWidth||!nav.offsetWidth){hideHover(true);return;}
        hoverGoal=geometry(target);hoverRect=target.getBoundingClientRect();hoverTarget=target;
        hover.dataset.view=target.dataset.view||'more';
        hover.dataset.current=String(target.dataset.view===lens.dataset.view||target===more&&more.hasAttribute('aria-current'));
        hoverVisible=true;
        // At rest the animated surface has the target's actual dimensions and radius.
        if(hoverBase?.w!==hoverGoal.w||hoverBase?.h!==hoverGoal.h){
          hoverBase=hoverGoal;
          hover.style.width=`${hoverBase.w}px`;hover.style.height=`${hoverBase.h}px`;
        }
        if(!hoverState||hover.hidden){
          const origin=disabled?hoverGoal:geometry(lens.hidden?target:lens);
          hoverState={x:origin.x+origin.w/2,y:origin.y+origin.h/2,w:origin.w,h:origin.h,vx:0,vy:0,vw:0,vh:0,opacity:0,px:.5,py:.5};
          hover.hidden=false;hoverTime=0;
        }
      }
      if(!hoverState)return;
      const state=hoverState,dt=hoverTime?Math.min(.032,Math.max(.001,(time-hoverTime)/1000)):1/60;
      hoverTime=time;
      const goal=hoverGoal||{x:state.x-state.w/2,y:state.y-state.h/2,w:state.w,h:state.h};
      const wanted={x:goal.x+goal.w/2,y:goal.y+goal.h/2,w:goal.w,h:goal.h};
      for(const [key,velocity,omega] of [['x','vx',20],['y','vy',20],['w','vw',24],['h','vh',24]]){
        if(disabled){state[key]=wanted[key];state[velocity]=0;}
        else [state[key],state[velocity]]=spring(state[key],state[velocity],wanted[key],omega,dt);
      }
      const fade=disabled?1:1-Math.exp(-24*dt),lightEase=disabled?1:1-Math.exp(-18*dt);
      const opacity=hoverVisible?1:0;
      state.opacity+=(opacity-state.opacity)*fade;
      const px=pointer&&target===pointed&&hoverRect?Math.max(0,Math.min(1,(pointer.x-hoverRect.left)/hoverRect.width)):.5;
      const py=pointer&&target===pointed&&hoverRect?Math.max(0,Math.min(1,(pointer.y-hoverRect.top)/hoverRect.height)):.5;
      state.px+=(px-state.px)*lightEase;state.py+=(py-state.py)*lightEase;
      const stretch=disabled?0:Math.min(.12,Math.abs(state.vx)*.00007),w=state.w*(1+stretch),h=state.h*(1-stretch*.28);
      hover.style.transform=`translate(${state.x-w/2}px,${state.y-h/2}px) scale(${w/hoverBase.w},${h/hoverBase.h})`;
      hover.style.opacity=state.opacity.toFixed(4);
      hoverLight.style.transform=`translate(${(state.px-.5)*48}%,${(state.py-.5)*32}%)`;
      if(!hoverVisible&&state.opacity<.004){hover.hidden=true;hoverState=null;hoverTime=0;return;}
      const moving=['x','y','w','h'].some(key=>Math.abs(state[key]-wanted[key])>.02)||['vx','vy','vw','vh'].some(key=>Math.abs(state[key])>.1);
      if(!disabled&&(moving||Math.abs(state.opacity-opacity)>.002||Math.abs(state.px-px)>.002||Math.abs(state.py-py)>.002))scheduleHover();
      else hoverTime=0;
    };
    const scheduleHover=()=>{if(!hoverFrame)hoverFrame=requestAnimationFrame(stepHover);};
    const updateHover=()=>{hoverGoal=null;hoverRect=null;scheduleHover();};
    nav.addEventListener('pointerover',event=>{
      if(event.pointerType==='touch')return;
      const target=event.target.closest('.cv-topnav__link');
      if(target&&nav.contains(target)){pointed=target;focused=null;pointer={x:event.clientX,y:event.clientY};scheduleHover();}
    });
    nav.addEventListener('pointermove',event=>{if(event.pointerType!=='touch'&&pointed){pointer={x:event.clientX,y:event.clientY};scheduleHover();}});
    nav.addEventListener('pointerleave',()=>{pointed=null;pointer=null;lens.style.removeProperty('--cv-nav-light-x');scheduleHover();});
    nav.addEventListener('focusin',event=>{const target=event.target.closest('.cv-topnav__link');if(target&&(target.matches(':focus-visible')||window.cvKeyboardIntent?.())){focused=target;scheduleHover();}});
    nav.addEventListener('focusout',()=>{focused=null;scheduleHover();});
    window.addEventListener('blur',()=>{pointed=null;focused=null;pointer=null;hideHover(true);});
    const update=() => {
      if (frame) return;
      frame=requestAnimationFrame(() => {
        frame=0;
        const activeView=document.querySelector("#views-wrap > .view.active")?.id.replace(/^view-/,"");
        fitNavigation();
        const current=direct.find(a=>a.dataset.view===activeView&&a.offsetWidth);
        const menuItem=menuLinks.find(a=>a.dataset.view===activeView);
        const moreText=tr('Plus');if(moreLabel&&moreLabel.textContent!==moreText)moreLabel.textContent=moreText;
        const inMenu=!!menuItem&&!current;
        if(more){
          if(inMenu&&more.getAttribute('aria-current')!=='page')more.setAttribute('aria-current','page');
          else if(!inMenu&&more.hasAttribute('aria-current'))more.removeAttribute('aria-current');
          const title=inMenu&&menuItem?menuItem.textContent.trim():'';
          if(more.title!==title)more.title=title;
        }
        const selected=current||(inMenu?more:null);
        if (!selected?.offsetWidth || !nav.offsetWidth) {animation?.cancel();shine?.cancel();animation=null;lens.hidden=true;placed=false;hideHover();return;}
        const box=nav.getBoundingClientRect(),rect=selected.getBoundingClientRect();
        const x=rect.left-box.left-nav.clientLeft,y=rect.top-box.top-nav.clientTop;
        const next={x,y,w:rect.width,h:rect.height,view:activeView};
        if(reduced()){
          animation?.cancel();shine?.cancel();animation=null;lens.classList.remove('is-sliding');
        }
        if(last&&placed&&last.x===x&&last.y===y&&last.w===next.w&&last.h===next.h&&last.view===next.view){updateHover();return;}
        const from=placed&&!lens.hidden?lens.getBoundingClientRect():null;
        const continuing=animation?.playState==='running';
        const remaining=continuing?Math.max(180,animation.effect.getTiming().duration-(animation.currentTime||0)):null;
        animation?.cancel();shine?.cancel();animation=null;lens.classList.remove('is-sliding');
        lens.style.width=rect.width+"px"; lens.style.height=rect.height+"px";
        lens.style.transform=`translate(${x}px,${y}px)`;
        lens.hidden=false;
        lens.dataset.view=activeView||'';
        if(from&&!reduced()&&(last?.view!==activeView||continuing)){
          const startX=from.left-box.left-nav.clientLeft,startY=from.top-box.top-nav.clientTop;
          const duration=remaining||parseFloat(getComputedStyle(nav).getPropertyValue('--cv-nav-slide-duration'))||640;
          animation=lens.animate(liquidFrames({x:startX,y:startY,w:from.width,h:from.height},next),{duration,easing:'linear'});
          shine=glint.animate([{opacity:0,transform:'translateX(-110%)'},{opacity:1,transform:'translateX(0)',offset:.4},{opacity:0,transform:'translateX(110%)'}],{duration:duration*.85,easing:'ease-out'});
          lens.classList.add('is-sliding');
          const running=animation;
          running.onfinish=()=>{if(animation===running){animation=null;lens.classList.remove('is-sliding');}};
        }
        placed=true;last=next;hoverGoal=null;hoverRect=null;updateHover();
      });
    };
    const resize=new ResizeObserver(()=>{hoverGoal=null;hoverRect=null;update();});
    for(const element of [nav,topbar,brand,controls])if(element)resize.observe(element);
    new MutationObserver(update).observe(nav,{attributes:true,subtree:true,attributeFilter:["aria-current"]});
    const views=new MutationObserver(update);
    document.querySelectorAll("#views-wrap > .view").forEach(view=>views.observe(view,{attributes:true,attributeFilter:["class"]}));
    window.addEventListener('resize',()=>{pointed=null;pointer=null;update();},{passive:true});
    motion.addEventListener('change',()=>{animation?.cancel();shine?.cancel();animation=null;lens.classList.remove('is-sliding');update();});
    document.fonts?.ready.then(update);
    const preferences=new MutationObserver(update);
    for(const el of [document.documentElement,document.body])preferences.observe(el,{attributes:true,attributeFilter:['class']});
    update();
  }
  if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",init,{once:true});else init();
})();
