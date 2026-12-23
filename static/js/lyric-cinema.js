/* Matières de paroles : fragments des glyphes réels, budget par lecteur et
   poses fournies par l'horloge audio. Aucune boucle d'animation supplémentaire. */
(function(global){
  'use strict';
  const modes=new Set(['destruction','death','fatal','latex']);
  const palettes={destruction:['#c3cedb','#fff2df','#43434f'],death:['#a3aeb9','#e6edf0','#3c4658'],fatal:['#b94c60','#ffd6cd','#401b30'],latex:['#69768d','#f7f9ff','#070b13']};
  const clamp=v=>Math.max(0,Math.min(1,v));
  const smooth=(a,b,t)=>{const p=clamp((t-a)/(b-a));return p*p*(3-2*p);};
  function pose(mode,time,target,drive=0){
    const age=Math.max(0,time-target.t),p=clamp(age/Math.max(.04,target.end-target.t));
    const force=clamp(Number.isFinite(drive)?drive:0),progress=smooth(.025,.66,p);
    return {split:mode==='destruction'?.12+progress*.88:mode==='fatal'?.14+smooth(.03,.34,p)*.58:progress*.62,
      drift:mode==='death'?progress*.92:mode==='destruction'?progress*.35:progress*.18,
      strike:Math.exp(-age*8)*(1+force*.3),decay:smooth(.12,.94,p),
      shear:mode==='latex'?Math.sin(age*2.4)*(.45+force*.55):Math.sin(age*2.1)*.16,
      shine:(age%3.7)/3.7,age,p};
  }
  function mount(root){
    const doc=root.ownerDocument;let pieces=0,particles=0;
    if(doc!==global.document&&!doc.getElementById('cv-lyric-cinema-style'))try{
      const sheet=global.document.getElementById('cv-lyric-cinema-style')?.sheet;
      if(sheet){const style=doc.createElement('style');style.id='cv-lyric-cinema-style';style.textContent=[...sheet.cssRules].map(r=>r.cssText).join('\n');doc.head.append(style);}
    }catch(_){}
    const props=['split','drift','strike','decay','shear','shine','age','ink','soft','depth'];
    function decorate(item){
      const kind=item.description.mode;if(!modes.has(kind)||item.cinema)return;
      const node=item.element,record={glyphs:[],nodes:[],pieces:0,particles:0};item.cinema=record;
      node.dataset.lcKind=kind;['ink','soft','depth'].forEach((name,i)=>node.style.setProperty('--cv-lc-'+name,palettes[kind][i]));
      if(kind!=='latex'&&item.wordSync){
        let glyphs=kind==='fatal'?[...node.querySelectorAll('.cv-al-syllable')]:[...node.querySelectorAll('.cv-al-letter')];if(!glyphs.length)glyphs=[...node.querySelectorAll('.cv-al-syllable')];
        const count=kind==='destruction'?4:kind==='fatal'?3:2;
        // Plafond partagé : les doublages n'ajoutent pas un nombre illimité de
        // calques. Le texte d'origine reste intact et accessible une seule fois.
        if(pieces+glyphs.length*count<=96)for(const [index,glyph]of glyphs.entries()){
          glyph.classList.add('cv-lc-glyph');record.glyphs.push(glyph);
          if(kind==='fatal')for(const letter of glyph.querySelectorAll('.cv-al-letter')){letter.classList.add('cv-lc-glyph');record.glyphs.push(letter);}
          const text=glyph.textContent;
          for(let j=0;j<count;j++){
            const part=doc.createElement('i');part.className='cv-lc-piece';part.setAttribute('aria-hidden','true');part.dataset.lcText=text;part.dataset.lcPart=String(j);
            const direction=j%2?1:-1,seed=(index*37+j*19)%17;
            part.style.setProperty('--cv-lc-dx',String(direction*(.028+seed*.0045)));
            part.style.setProperty('--cv-lc-dy',String((j<2?-1:1)*(.025+seed*.003)));
            part.style.setProperty('--cv-lc-turn',String(direction*(3+seed*.7)));
            part.style.setProperty('--cv-lc-delay',String(index*.045+j*.035));
            glyph.append(part);record.nodes.push(part);record.pieces++;pieces++;
          }
        }
      }
      const atmosphere=doc.createElement('span');atmosphere.className='cv-lc-atmosphere';atmosphere.setAttribute('aria-hidden','true');
      const count=Math.min(kind==='latex'?3:kind==='destruction'?14:kind==='death'?12:10,48-particles);
      for(let i=0;i<count;i++){
        const particle=doc.createElement('i');particle.style.setProperty('--cv-lc-i',String(i));particle.style.setProperty('--cv-lc-dir',String(i%2?1:-1));
        particle.style.setProperty('--cv-lc-seed',String(((i*31+7)%23)/23));atmosphere.append(particle);record.particles++;particles++;
      }
      node.append(atmosphere);record.nodes.push(atmosphere);
    }
    function update(item,time,drive){
      if(!item.cinema)return;
      for(const[name,value]of Object.entries(pose(item.description.mode,time,item,drive))){
        if(name==='p')continue;const key='--cv-lc-'+name,text=value.toFixed(4);
        if(item.element.style.getPropertyValue(key)!==text)item.element.style.setProperty(key,text);
      }
    }
    function clean(item){
      const record=item.cinema;if(!record)return;
      for(const node of record.nodes)node.remove();for(const glyph of record.glyphs)glyph.classList.remove('cv-lc-glyph');
      pieces-=record.pieces;particles-=record.particles;item.element.removeAttribute('data-lc-kind');props.forEach(name=>item.element.style.removeProperty('--cv-lc-'+name));item.cinema=null;
    }
    return Object.freeze({decorate,update,clean,accepts:kind=>modes.has(kind),getState:()=>({pieces,particles,maxPieces:96,maxParticles:48,independentFrame:false})});
  }
  global.CvLyricCinema=Object.freeze({mount,pose});
})(window);
