/* Import commun : aperçu sans écriture, choix explicite, liste privée du compte. */
(function(){
  'use strict';
  let active=null;
  const fileHint=()=>tr('M3U, CSV, JSON, XSPF ou TXT · 2 Mo maximum');
  // Le français d'origine dit toujours « titres » (même pour 1) : on le garde tel quel.
  const trackCount=n=>cvI18n.isEn?trn(n,'{n} titre','{n} titres'):`${n} titres`;
  function open(options={}){
    if(active){active.focus();return;}
    const origin=document.activeElement,dialog=document.createElement('dialog');
    dialog.className='cv-import';dialog.setAttribute('aria-labelledby','cv-import-title');
    dialog.innerHTML=`<form method="dialog" class="cv-import__form">
      <header><div><p class="cv-import__eyebrow">${tr('TA BIBLIOTHÈQUE, TES PLAYLISTS')}</p><h2 id="cv-import-title">${tr('Importer une playlist')}</h2></div><button type="button" class="cv-btn cv-btn--ghost" data-close aria-label="${tr('Fermer')}">✕</button></header>
      <p>${tr('Colle un lien Spotify, Deezer ou YouTube, ou choisis un export. Tu vérifieras les titres avant de créer la playlist.')}</p>
      <label>${tr('Nom de la playlist')}<input name="name" maxlength="80" placeholder="${tr('Nom proposé automatiquement')}"></label>
      <label>${tr('Lien de la playlist')}<input name="url" type="url" placeholder="https://open.spotify.com/playlist/…" autofocus></label>
      <div class="cv-import__file"><button type="button" class="cv-btn cv-btn--secondary" data-file>${tr('Choisir un fichier')}</button><span data-filename data-no-tr>${fileHint()}</span><input type="file" name="file" accept=".m3u,.m3u8,.csv,.json,.xspf,.txt" hidden></div>
      <details><summary>${tr('Coller une liste ou le contenu d’un export')}</summary><textarea name="content" rows="5" placeholder="${tr('Artiste — Titre, un morceau par ligne')}"></textarea></details>
      <div class="cv-import__status" role="status" aria-live="polite"></div><div class="cv-import__preview" hidden></div>
      <footer><button type="button" class="cv-btn cv-btn--ghost" data-close>${tr('Annuler')}</button><button type="button" class="cv-btn cv-btn--secondary" data-preview>${tr('Vérifier les titres')}</button><button type="button" class="cv-btn cv-btn--accent" data-create hidden>${tr('Créer la playlist')}</button></footer>
    </form>`;
    document.body.append(dialog);active=dialog;
    const $=s=>dialog.querySelector(s),form=$('form'),status=$('[role="status"]'),preview=$('.cv-import__preview');
    let result=null,busy=false,generation=0,filename='playlist.txt';
    const close=()=>{generation++;dialog.close();};
    const tell=text=>{status.textContent=text;};
    const loading=on=>{busy=on;dialog.setAttribute('aria-busy',String(on));$('[data-preview]').disabled=on;$('[data-create]').disabled=on;dialog.querySelectorAll('input,textarea,[data-file]').forEach(el=>el.disabled=on);};
    const reset=()=>{if(!busy){result=null;preview.hidden=true;$('[data-create]').hidden=true;}};
    form.addEventListener('input',reset);
    form.elements.url.addEventListener('input',()=>{form.elements.content.value='';filename='playlist.txt';$('[data-filename]').textContent=fileHint();});
    form.elements.content.addEventListener('input',()=>{form.elements.url.value='';filename='playlist.txt';});
    dialog.querySelectorAll('[data-close]').forEach(b=>b.addEventListener('click',close));
    dialog.addEventListener('close',()=>{generation++;active=null;dialog.remove();origin?.focus();},{once:true});
    dialog.addEventListener('click',e=>{if(e.target===dialog){const r=dialog.getBoundingClientRect();if(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom)close();}});
    $('[data-file]').addEventListener('click',()=>form.elements.file.click());
    form.elements.file.addEventListener('change',async()=>{
      const file=form.elements.file.files[0];if(!file)return;
      if(file.size>2*1024*1024){tell(tr('Le fichier dépasse 2 Mo.'));return;}
      loading(true);
      try{const text=await file.text();if(!dialog.isConnected)return;filename=file.name;form.elements.content.value=text;form.elements.url.value='';$('[data-filename]').textContent=filename;loading(false);reset();tell(tr('Fichier prêt. Vérifie les titres pour continuer.'));}
      catch(_){if(dialog.isConnected){loading(false);tell(tr('Ce fichier ne peut pas être lu.'))}}
    });
    $('[data-preview]').addEventListener('click',async()=>{
      if(busy)return;const content=form.elements.content.value.trim(),url=form.elements.url.value.trim();
      if(!content&&!url){tell(tr('Colle un lien, choisis un fichier ou saisis une liste.'));return;}
      const mine=++generation;loading(true);tell(tr('Recherche des correspondances dans ta bibliothèque…'));
      try{
        const data=await API.plImport({preview:true,name:form.elements.name.value,...(content?{content,filename}:{url})});
        if(mine!==generation||!dialog.isConnected)return;
        if(!data.ok)throw new Error(data.error||tr('Import impossible'));result=data;
        if(!form.elements.name.value)form.elements.name.value=data.name;
        preview.replaceChildren();const summary=document.createElement('strong');summary.textContent=[trn(data.matched,'{n} titre disponible sur {total}','{n} titres disponibles sur {total}',{total:data.total}),trn(data.missing_count,'{n} absent','{n} absents'),trn(data.dups,'{n} doublon','{n} doublons')].join(' · ');preview.append(summary);
        const list=document.createElement('ol');
        for(const item of (data.items||[]).slice(0,200)){
          const li=document.createElement('li');li.classList.toggle('is-missing',!item.matched);li.textContent=`${item.title} · ${item.artist||tr('Artiste non précisé')} — ${item.duplicate?tr('Doublon ignoré'):item.matched?tr('Disponible'):tr('Absent de la bibliothèque')}`;list.append(li);
        }
        preview.append(list);preview.hidden=false;$('[data-create]').hidden=!data.matched;
        tell((data.warnings||[]).join(' ')||(data.missing_count?tr('Les titres absents ne seront pas ajoutés. Aucun téléchargement automatique.'):tr('L’ordre original sera conservé.')));
      }catch(error){if(mine===generation)tell(error.message||tr('La playlist n’est pas accessible.'));}
      finally{if(mine===generation)loading(false);}
    });
    $('[data-create]').addEventListener('click',async()=>{
      if(busy||!result)return;const mine=++generation;loading(true);tell(tr('Création de ta playlist…'));
      try{
        const made=await API.plImport({name:form.elements.name.value||result.name,track_ids:result.track_ids});
        if(mine!==generation)return;if(!made.ok)throw new Error(made.error||tr('Création impossible'));
        close();if(typeof toast==='function')toast(tr('« {name} » importée · {count}',{name:made.name,count:trackCount(made.matched)}),'ok');options.done?.(made);
      }catch(error){if(mine===generation)tell(error.message||tr('Création impossible.'));}
      finally{if(mine===generation)loading(false);}
    });
    form.addEventListener('submit',e=>{e.preventDefault();$('[data-preview]').click();});dialog.showModal();
  }
  window.CvPlaylistImport={open};
})();
