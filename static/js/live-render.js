/* Une actualisation conserve les images décodées, la position et le focus. */
(() => {
  "use strict";
  let depth=0;
  const painting=new WeakSet();
  const retiredImages=new WeakSet();
  // Seules les bandes qu'on a fait défiler ont une position à retenir. Lire les autres
  // obligeait le navigateur à calculer chaque rangée hors écran à chaque actualisation.
  const scrolled=new WeakSet();
  document.addEventListener("scroll",e=>{if(e.target.nodeType===1)scrolled.add(e.target);},{capture:true,passive:true});
  const key=node=>node.id || [node.tagName,node.className?.split?.(" ")[0],node.closest(".cv-row,.uv-group")?.querySelector(".cv-row__title,.uv-group__title")?.textContent,node.closest("[data-pos]")?.dataset.pos].join(":");
  function capture(root) {
    if(!root)return ()=>{};
    const images=new Map();
    const sceneSource=root.querySelector('.uv-dossier__scene img.is-active')?.getAttribute('src');
    root.querySelectorAll("img[src]").forEach(img=>{if(img.complete&&img.naturalWidth){const src=img.getAttribute("src"),list=images.get(src)||[];list.push(img);images.set(src,list);}});
    const scroll=[root,...[...root.querySelectorAll(".cv-row__track,.uv-entries,.uv-dossier__years,.mlc-browser-thumbs,.ytx-channel-filters")].filter(n=>scrolled.has(n))].map(n=>({key:key(n),x:n.scrollLeft,y:n.scrollTop}));
    const focused=root.contains(document.activeElement)?document.activeElement:null;
    const target=focused?.closest("[data-fp],[data-show-key],[data-pos],[data-focus-id],[data-key]");
    const identity=target?[...target.attributes].find(a=>["data-fp","data-show-key","data-pos","data-focus-id","data-key"].includes(a.name)):null;
    return ()=>{
      const scene=root.querySelector('.uv-dossier__scene');
      if(sceneSource&&scene&&!scene.querySelector('img.is-active')){
        scene.style.backgroundImage=`url(${JSON.stringify(sceneSource)})`;scene.style.backgroundSize='cover';scene.style.backgroundPosition='64% 18%';
        const observer=new MutationObserver(()=>{if(scene.querySelector('img.is-active')?.complete){scene.style.backgroundImage='';observer.disconnect();}});
        observer.observe(scene,{subtree:true,attributes:true,attributeFilter:['class']});setTimeout(()=>observer.disconnect(),5000);
      }
      root.querySelectorAll("img[src]").forEach(next=>{
        const list=images.get(next.getAttribute("src"));if(!list?.length)return;
        const at=list.findIndex(n=>n===next||!n.isConnected);if(at<0)return;const [old]=list.splice(at,1);if(old===next)return;
        for(const a of [...old.attributes])if(a.name!=="src"&&!next.hasAttribute(a.name))old.removeAttribute(a.name);
        for(const a of next.attributes)if(a.name!=="src")old.setAttribute(a.name,a.value);
        retiredImages.add(next);old.classList.add("is-loaded");old.onload=next.onload;old.onerror=next.onerror;next.replaceWith(old);
        old.closest(".is-loading,.loading")?.classList.remove("is-loading","loading");
      });
      root.querySelectorAll(".cv-row,.cv-card,.cv-episode,.uv-entry,.mlc-tray,.mlc-browser-cover,.yt-card").forEach(n=>{n.style.animation="none";});
      const restore=()=>{if(scroll.length<2&&!scroll[0].x&&!scroll[0].y)return;const nodes=[root,...root.querySelectorAll(".cv-row__track,.uv-entries,.uv-dossier__years,.mlc-browser-thumbs,.ytx-channel-filters")];for(const s of scroll){const n=nodes.find(n=>key(n)===s.key);if(n){n.scrollLeft=s.x;n.scrollTop=s.y;}}};restore();
      if(focused&&!focused.isConnected&&identity){const n=root.querySelector(`[${identity.name}="${CSS.escape(identity.value)}"]`);(n?.matches("button,a,input")?n:n?.querySelector("button,a,input"))?.focus({preventScroll:true});}
      requestAnimationFrame(restore);
    };
  }
  function paint(root,callback){if(!root||painting.has(root))return callback();const finish=capture(root);painting.add(root);try{return callback();}finally{finish();painting.delete(root);}}
  async function background(callback){depth++;try{return await callback();}finally{depth--;}}
  window.CvLiveDom={capture,paint,background,get active(){return depth>0;}};
  // Les fiches musicales se terminent après leur appel réseau : réutilisation
  // des pochettes retirées dans la même microtâche, avant le prochain affichage.
  const observeMusic=()=>{
    const root=document.getElementById('music-content');if(!root)return;
    const retired=retiredImages;
    new MutationObserver(records=>{
      const pool=new Map();
      for(const r of records)for(const n of r.removedNodes)if(n.nodeType===1){for(const img of [n,...n.querySelectorAll('img[src]')])if(img.tagName==='IMG'&&!retired.has(img)&&!img.isConnected&&img.complete&&img.naturalWidth){const src=img.getAttribute('src'),list=pool.get(src)||[];list.push(img);pool.set(src,list);}}
      if(!pool.size)return;
      root.querySelectorAll('img[src]').forEach(next=>{const old=pool.get(next.getAttribute('src'))?.shift();if(!old||old===next)return;retired.add(next);old.className=next.className;old.classList.add('is-loaded');old.onload=next.onload;old.onerror=next.onerror;next.replaceWith(old);old.closest('.loading,.is-loading')?.classList.remove('loading','is-loading');});
    }).observe(root,{childList:true,subtree:true});
  };
  if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',observeMusic,{once:true});else observeMusic();
  const roots={renderMovies:["movies-rows","movies-grid"],renderSeries:["series-rows","series-grid"],renderFavorites:["favorites-grid"],buildHomeRows:["home-rows"],_uvRenderUniverse:["sagas-root"],_uvRenderList:["sagas-root"],renderYoutube:["yt-grid"]};
  for(const [name,ids]of Object.entries(roots)){
    const fn=window[name];if(typeof fn!=="function")continue;
    window[name]=function(...args){if(!depth)return fn.apply(this,args);const self=this;const run=i=>i===ids.length?fn.apply(self,args):paint(document.getElementById(ids[i]),()=>run(i+1));return run(0);};
  }
})();
