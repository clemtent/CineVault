/* Les données et actions passent exclusivement par l'application ; aucun audio web. */
(() => {
  'use strict';
  let seq=0,base='',token='';const pending=new Map(),tracks=new Map(),albums=new Map(),playlists=new Map();
  const esc=value=>String(value??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  function send(action,value={}){window.CineMedia?.postMessage(JSON.stringify({action,...value}));}
  function rpc(action,value){return new Promise((resolve,reject)=>{const request=++seq,timer=setTimeout(()=>{pending.delete(request);reject(Error('Délai dépassé'));},35000);pending.set(request,{resolve,reject,timer});send(action,{...value,request});});}
  const fields=['id','title','artist','album','album_artist','primary_artist','album_key','cover_id','kind','ext','duration','track_no','year','has_cover','has_lrc'];
  function cleanTrack(row){return Object.fromEntries(fields.filter(k=>['string','number','boolean'].includes(typeof row?.[k])).map(k=>[k,row[k]]));}
  function remember(value,depth=0){if(depth>5||!value||typeof value!=='object')return value;if(Array.isArray(value)){value.forEach(v=>remember(v,depth+1));return value;}if(typeof value.id==='string'&&value.title)tracks.set(value.id,cleanTrack(value));if(value.key&&value.album)albums.set(value.key,value);if(value.items&&value.id)playlists.set(String(value.id),value);for(const [key,child] of Object.entries(value))if(['tracks','items','recent','most_played','favorites','forgotten','entries','recently_added','discover','albums'].includes(key))remember(child,depth+1);while(tracks.size>10000)tracks.delete(tracks.keys().next().value);return value;}
  API.get=path=>rpc('request',{method:'GET',path}).then(remember);
  API.post=(path,body)=>rpc('request',{method:'POST',path,body});
  API.del=path=>rpc('request',{method:'DELETE',path});
  API.patch=()=>Promise.reject(Error('Action indisponible'));
  API._headers=()=>({});API._tk=()=>token;
  API.withTk=value=>{if(typeof value!=='string'||!value)return '';if(value.startsWith('/static/'))return new URL(value.slice(8),location.href).href;if(!value.startsWith('/api/'))return value;return base+value+(token&&!/[?&]tk=/.test(value)?(value.includes('?')?'&':'?')+'tk='+encodeURIComponent(token):'');};
  API.imageUrl=(path,size='w500')=>path?API.withTk('/api/image?path='+encodeURIComponent(path)+'&size='+size):'';
  window.fetch=async(value,options={})=>{const raw=String(value);const url=new URL(raw,base||'https://native.invalid');if(url.origin!==new URL(base||'https://native.invalid').origin||options.method&&options.method!=='GET')throw Error('Ressource non autorisée');const data=await API.get(url.pathname+url.search);return {ok:true,status:200,json:async()=>data};};
  window.CvDialog={prompt:value=>rpc('dialog',{kind:'prompt',...value}),confirm:value=>rpc('dialog',{kind:'confirm',...value})};
  window.esc=esc;window.toast=message=>send('toast',{message:String(message)});window.Auth={user:{id:'native'}};
  window._CAT_IC={play:'<svg viewBox="0 0 24 24" fill="currentColor" width="18" height="18"><path d="M8 5v14l11-7Z"/></svg>',chev:'›',tick:'✓',request:'＋'};
  window._catFallbackVars=()=>'';
  window._uvOpenEntry=e=>send('details',{position:e.position});window._uvPlay=e=>send('playEntry',{position:e.position});
  window._uvAsk=async e=>{send('requestEntry',{position:e.position});};
  window.fmtRuntime=minutes=>Math.floor(minutes/60)+' h '+String(minutes%60).padStart(2,'0');
  const logoQueue=new Map(),logoCache=new Map();let logoTimer;
  window._cvLogoFor=(node,key,path)=>{if(!node)return;const paint=p=>{const img=node.querySelector('img');if(!img||!p)return;img.onload=()=>{if(img.naturalWidth)node.classList.add('has-logo');};img.src=API.imageUrl(p,'w500');};if(path||logoCache.has(key)){paint(path||logoCache.get(key));return;}if(!logoQueue.has(key))logoQueue.set(key,[]);logoQueue.get(key).push(paint);clearTimeout(logoTimer);logoTimer=setTimeout(async()=>{const batch=[...logoQueue.entries()].slice(0,80);batch.forEach(([k])=>logoQueue.delete(k));const q=new URLSearchParams();for(const type of ['movie','tv']){const ids=batch.map(([k])=>k).filter(k=>k.startsWith(type+':')).map(k=>k.split(':')[1]);if(ids.length)q.set(type,ids.join(','));}try{const values=await API.get('/api/logos?'+q);for(const [k,callbacks] of batch){const [type,id]=k.split(':'),p=values?.[type]?.[id]||'';logoCache.set(k,p);callbacks.forEach(cb=>cb(p));}}catch(_){}},40);};
  window.CvNativeBridge={send,rpc,esc,tracks,albums,playlists,cleanTrack,remember,configure(value){const nextBase=String(value.base||'').replace(/\/$/,''),nextToken=String(value.token||'');if(nextBase!==base||nextToken!==token){tracks.clear();albums.clear();playlists.clear();window.CvMusicLibraryCrates?.invalidate();}base=nextBase;token=nextToken;API.BASE=base;},resolve(value){const p=pending.get(value.request);if(!p)return;clearTimeout(p.timer);pending.delete(value.request);value.ok?p.resolve(value.value):p.reject(Error(value.error||'Indisponible'));},destroy(){token='';clearTimeout(logoTimer);for(const p of pending.values()){clearTimeout(p.timer);p.reject(Error('Vue fermée'));}pending.clear();}};
})();
