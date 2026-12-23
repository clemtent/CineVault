(function () {
  'use strict';

  function dialog(title) {
    const box = document.createElement('dialog');
    box.className = 'cv-feature-dialog';
    const heading = document.createElement('h2');
    heading.textContent = title;
    box.append(heading);
    box.addEventListener('close', () => box.remove(), {once: true});
    document.body.append(box);
    return box;
  }

  async function playbackReport(snapshot) {
    const box = dialog(tr('Signaler un problème de lecture'));
    box.insertAdjacentHTML('beforeend', `<form style="display:grid;gap:12px">
      <p>${tr('Le titre et les détails techniques de cette lecture seront envoyés à l’administration.')}</p>
      <label>${tr('Problème')} <select name="category"><option value="video">${tr('Image')}</option>
      <option value="audio">${tr('Son')}</option><option value="subtitles">${tr('Sous-titres')}</option>
      <option value="buffering">${tr('Coupures ou chargement')}</option><option value="other">${tr('Autre')}</option></select></label>
      <label>${tr('Détails')} <textarea name="note" rows="3" maxlength="380"></textarea></label>
      <p role="status"></p><div><button type="submit" class="cv-btn cv-btn--primary">${tr('Envoyer')}</button>
      <button type="button" class="cv-btn" data-close>${tr('Fermer')}</button></div></form>`);
    const form = box.querySelector('form');
    const status = box.querySelector('[role="status"]');
    form.querySelector('[data-close]').onclick = () => box.close();
    form.onsubmit = async event => {
      event.preventDefault();
      const submit = form.querySelector('[type="submit"]');
      submit.disabled = true;
      try {
        const result = await fetch(`${API.BASE}/api/media/report`, {
          method: 'POST', headers: API._headers(),
          body: JSON.stringify({...snapshot, ...Object.fromEntries(new FormData(form))}),
        });
        const data = await result.json();
        if (!result.ok) throw new Error(data.error);
        status.textContent = tr('Signalement envoyé · n°{id}', {id: data.id});
      } catch (error) {
        status.textContent = error.message || tr('Le signalement n’a pas été envoyé.');
        submit.disabled = false;
      }
    };
    box.showModal();
  }

  function confirmTv(code = '') {
    if (document.querySelector('dialog[data-tv-pair]')) return;
    const box = dialog(tr('Connecter une Android TV'));
    box.dataset.tvPair = '';
    box.insertAdjacentHTML('beforeend', `<form style="display:grid;gap:12px">
      <p>${tr('Confirme uniquement un code affiché sur une TV que tu veux connecter à ton compte.')}</p>
      <label>${tr('Code de la TV')} <input name="code" maxlength="6" pattern="[0-9]{6}" inputmode="numeric" autocomplete="one-time-code" placeholder="123456" required></label>
      <p role="status"></p><div><button type="submit" class="cv-btn cv-btn--primary">${tr('Autoriser la TV')}</button>
      <button type="button" class="cv-btn" data-close>${tr('Fermer')}</button></div></form>`);
    const form = box.querySelector('form');
    const status = form.querySelector('[role="status"]');
    form.elements.code.value = /^\d{6}$/.test(code) ? code : '';
    form.querySelector('[data-close]').onclick = () => box.close();
    form.onsubmit = async event => {
      event.preventDefault();
      const submit = form.querySelector('[type="submit"]');
      submit.disabled = true;
      try {
        const result = await fetch(`${API.BASE}/api/auth/tv-pair/approve`, {
          method: 'POST', headers: API._headers(), body: JSON.stringify({code: form.elements.code.value}),
        });
        const data = await result.json();
        if (!result.ok) throw new Error(data.error);
        status.textContent = tr('{name} a été autorisée.', {name: data.device_name});
      } catch (error) {
        status.textContent = error.message || tr('La TV n’a pas été autorisée.');
        submit.disabled = false;
      }
    };
    box.showModal();
  }

  const url = new URL(location.href);
  const pairingCode = url.searchParams.get('tv_pair');
  function pairingFromLink() {
    if (!pairingCode || !url.searchParams.has('tv_pair') || typeof Auth === 'undefined' || !Auth.user) return;
    url.searchParams.delete('tv_pair');
    history.replaceState(history.state, '', url.pathname + url.search + location.hash);
    confirmTv(pairingCode);
  }

  document.addEventListener('cv:auth-changed', pairingFromLink);
  document.addEventListener('click', event => {
    if (event.target.closest('button[data-tv-pair]')) confirmTv();
  });
  pairingFromLink();
  window.CvPlaybackReport = {open: playbackReport};
})();
