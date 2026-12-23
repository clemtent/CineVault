/* Connexion YouTube explicite : seuls les administrateurs importent un export dédié. */
(() => {
  "use strict";
  let dialog, epoch=0, controller;
  const admin=()=>typeof Auth!=="undefined"&&!!Auth.isAdmin;
  function explain(value){
    const text=String(value||"").replace(/\x1b\[[0-?]*[ -/]*[@-~]/g,"").replace(/[\x00-\x08\x0b-\x1f\x7f]/g,"").trim();
    const key=text.normalize("NFKD").replace(/[\u0300-\u036f]/g,"").toLowerCase();
    const auth=/not a bot|pas un robot|sign in|connectez-vous|login required|verification de connexion/.test(key);
    return {auth,message:auth?tr("YouTube demande une vérification de connexion. Importe une session valide dans YouTube › Session YouTube, puis réessaie."):text};
  }
  async function request(method="GET",data){
    controller=new AbortController();const c=controller,timer=setTimeout(()=>c.abort(),12000);
    try{
      const r=await fetch((API.BASE||"")+"/api/admin/youtube-session",{method,headers:API._headers(),credentials:"same-origin",cache:"no-store",signal:c.signal,...(data?{body:JSON.stringify(data)}:{})});
      const body=await r.json().catch(()=>({}));
      if(!r.ok)throw new Error(r.status===404?tr("Redémarre le serveur pour activer la connexion YouTube."):body.error||tr("La session YouTube est momentanément indisponible."));
      return body;
    }finally{clearTimeout(timer);if(controller===c)controller=null;}
  }
  function message(text){const el=dialog.querySelector("[data-session-message]");el.textContent=text;el.hidden=!text;}
  function update(data){
    dialog.querySelector("[data-session-status]").textContent=data.configured?"Session enregistrée sur le serveur":"Aucune session enregistrée";
    dialog.querySelector("[data-session-delete]").hidden=!data.configured;
  }
  function reset(){epoch++;controller?.abort();if(dialog){dialog.close();dialog.remove();dialog=null;}}
  async function open(){
    if(!admin()){if(typeof toast==="function")toast("L’administrateur doit connecter la session YouTube du serveur.");return;}
    if(dialog?.open)return;
    if(!dialog){
      dialog=document.createElement("dialog");dialog.className="ytx-session-dialog";dialog.setAttribute("aria-labelledby","ytx-session-title");
      dialog.innerHTML=`<button type="button" class="ytx-session-close" aria-label="Fermer">×</button><span class="ytx-session-label">TÉLÉCHARGEMENTS · YOUTUBE</span><h2 id="ytx-session-title">Session YouTube</h2><p>Quand YouTube demande de confirmer que tu n’es pas un robot, le serveur peut utiliser une session YouTube que tu importes ici.</p><ol><li>Connecte-toi à YouTube dans ton navigateur et termine la vérification si elle apparaît.</li><li>${tr("Exporte uniquement les cookies de <strong>youtube.com</strong> au format Netscape (.txt).")}</li><li>${tr("Importe ce fichier, puis utilise <strong>Réessayer</strong> sur ta vidéo.")}</li></ol><a href="https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies" target="_blank" rel="noopener noreferrer">Voir le guide officiel yt-dlp ↗</a><div class="ytx-session-state" data-session-status role="status">Vérification de la session…</div><label class="ytx-session-file"><strong>Importer un fichier de session</strong><span>Fichier .txt · youtube.com uniquement · 512 Ko maximum</span><input type="file" accept=".txt,text/plain" aria-label="Choisir le fichier de cookies YouTube"></label><p class="ytx-session-note">Réservé à l’administrateur. Le fichier reste sur le serveur, hors de la bibliothèque publique. N’importe jamais l’export de tous les sites de ton navigateur. Une session peut expirer ; YouTube peut aussi demander une nouvelle vérification.</p><p data-session-message role="status" hidden></p><button type="button" class="ytx-session-delete" data-session-delete hidden>Retirer la session du serveur</button>`;
      document.body.append(dialog);
      dialog.querySelector(".ytx-session-close").onclick=()=>dialog.close();
      dialog.querySelector("input").onchange=async e=>{
        const file=e.target.files[0];if(!file)return;
        const current=epoch,input=e.target;input.disabled=true;message("Enregistrement de la session…");
        try{
          if(file.size>512*1024)throw new Error(tr("Le fichier doit faire moins de 512 Ko."));
          const cookies=await file.text();if(current!==epoch)return;
          const data=await request("POST",{cookies});if(current!==epoch)return;
          update(data);message(tr("Session enregistrée. Tu peux réessayer le téléchargement.")+(data.resumed?" "+tr("{n} vidéo(s) de la veille remises en attente.",{n:data.resumed}):""));
        }catch(err){if(current===epoch)message(err.name==="AbortError"?tr("L’enregistrement a pris trop de temps. Réessaie."):err.message);}
        finally{input.value="";input.disabled=false;}
      };
      dialog.querySelector("[data-session-delete]").onclick=async e=>{
        const current=epoch;e.target.disabled=true;
        try{const data=await request("DELETE");if(current!==epoch)return;update(data);message(tr("Session retirée. Les nouveaux téléchargements utiliseront une session anonyme."));}
        catch(err){if(current===epoch)message(err.message);}finally{e.target.disabled=false;}
      };
    }
    const current=epoch;dialog.showModal();message("");
    try{const data=await request();if(current===epoch)update(data);}catch(err){if(current===epoch)message(err.message);}
  }
  document.addEventListener("cv:auth-changed",reset);
  window.addEventListener("storage",e=>{if(e.key==="cv_token")reset();});
  window.CvYoutubeSession=Object.freeze({open,explain});
})();
