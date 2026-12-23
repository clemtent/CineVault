(function () {
  'use strict';

  async function api(path, method = 'GET', data) {
    const response = await fetch(`${API.BASE}${path}`, {method, headers: API._headers(),
      body: data ? JSON.stringify(data) : undefined});
    const result = await response.json();
    if (!response.ok) throw new Error(result.error || 'Action indisponible');
    return result;
  }

  const calendar = '/api/me/calendar';
  const push = '/api/notifications/push';
  const worker = '/cv-notifications-sw.js';
  let account;
  function subscription() {
    return navigator.serviceWorker.getRegistration('/').then(reg => reg?.pushManager.getSubscription());
  }

  async function togglePush(status) {
    if (!('Notification' in window) || !('serviceWorker' in navigator) || !('PushManager' in window)) {
      throw new Error('Ce navigateur doit accéder à CinéVault en HTTPS pour recevoir les notifications.');
    }
    const current = await subscription();
    if (current) {
      await api(push, 'DELETE', {endpoint: current.endpoint});
      await current.unsubscribe();
      status.textContent = 'Notifications Web désactivées.';
      return;
    }
    if (await Notification.requestPermission() !== 'granted') throw new Error('Autorisation de notification refusée.');
    const config = await api(push);
    if (!config.enabled) throw new Error('Les notifications Web doivent être configurées sur le serveur.');
    await navigator.serviceWorker.register(worker, {scope: '/'});
    const reg = await navigator.serviceWorker.ready;
    const key = config.public_key.replace(/-/g, '+').replace(/_/g, '/');
    const decoded = Uint8Array.from(atob(key.padEnd(Math.ceil(key.length / 4) * 4, '=')), c => c.charCodeAt(0));
    const created = await reg.pushManager.subscribe({userVisibleOnly: true, applicationServerKey: decoded});
    try { await api(push, 'POST', created.toJSON()); }
    catch (error) { await created.unsubscribe(); throw error; }
    status.textContent = 'Notifications Web activées sur ce navigateur.';
  }

  async function open() {
    if (document.querySelector('dialog[data-calendar]')) return;
    const box = document.createElement('dialog');
    box.dataset.calendar = '';
    box.className = 'cv-feature-dialog cv-feature-dialog--wide';
    box.innerHTML = `<h2>Mon calendrier</h2><p role="status" data-status>Chargement…</p><ul></ul>
      <div><button type="button" class="cv-btn cv-btn--secondary" data-push>Notifications Web</button>
      <button type="button" class="cv-btn" data-close>Fermer</button></div><p role="status" data-push-status></p>`;
    document.body.append(box);
    box.addEventListener('close', () => box.remove(), {once: true});
    box.querySelector('[data-close]').onclick = () => box.close();
    const pushButton = box.querySelector('[data-push]');
    const pushStatus = box.querySelector('[data-push-status]');
    pushButton.onclick = async () => {
      pushButton.disabled = true;
      try { await togglePush(pushStatus); } catch (error) { pushStatus.textContent = error.message; }
      finally { pushButton.disabled = false; }
    };
    box.showModal();
    const status = box.querySelector('[data-status]');
    const list = box.querySelector('ul');
    for (let attempt = 0; attempt < 5 && box.open; attempt++) {
      try {
        const result = await api(calendar);
        list.replaceChildren(...result.items.map(event => {
          const item = document.createElement('li');
          const details = event.kind === 'episode' ? `S${event.season} · E${event.episode} ${event.episode_title}`
            : event.status === 'added' ? tr('Disponible') : tr('Demande acceptée');
          item.textContent = `${event.date} · ${event.title} · ${details}`;
          return item;
        }));
        status.textContent = result.loading ? 'Actualisation des dates…' : result.items.length ? '' : 'Aucune date connue pour tes séries et demandes.';
        if (!result.loading) return;
        await new Promise(resolve => setTimeout(resolve, 1500));
      } catch (error) { status.textContent = error.message; return; }
    }
    if (box.open && status.textContent) status.textContent = 'Les dates sont en cours d’actualisation. Réouvre le calendrier dans un instant.';
  }

  async function mountFollow(host, showKey) {
    host.querySelector('[data-calendar-follow]')?.remove();
    if (!showKey || typeof Auth === 'undefined' || !Auth.user) return;
    const button = document.createElement('button');
    button.type = 'button';
    button.dataset.calendarFollow = '';
    button.className = 'cv-btn cv-btn--secondary';
    host.append(button);
    const paint = following => {
      button.textContent = following ? 'Ne plus suivre les sorties' : 'Suivre les sorties';
      button.setAttribute('aria-pressed', String(following));
    };
    button.disabled = true;
    paint(false);
    try {
      const {following} = await api(`${calendar}?show_key=${encodeURIComponent(showKey)}`);
      paint(following);
    } catch (_) { button.remove(); return; }
    button.disabled = false;
    button.onclick = async () => {
      button.disabled = true;
      try { paint((await api(calendar, 'POST', {show_key: showKey,
        follow: button.getAttribute('aria-pressed') !== 'true'})).following); }
      catch (error) { button.textContent = error.message; }
      finally { button.disabled = false; }
    };
  }

  function accountChanged() {
    const newAccount = typeof Auth !== 'undefined' ? Auth.user?.id : null;
    if (account && account !== newAccount && 'serviceWorker' in navigator) {
      subscription().then(sub => sub?.unsubscribe()).catch(() => {});
    }
    account = newAccount;
    const url = new URL(location.href);
    if (account && url.searchParams.has('calendar')) {
      url.searchParams.delete('calendar');
      history.replaceState(history.state, '', url.pathname + url.search + url.hash);
      open();
    }
  }
  document.addEventListener('cv:auth-changed', accountChanged);
  document.addEventListener('click', event => { if (event.target.closest('button[data-view-calendar]')) open(); });
  // Le bouton du profil vit dans la rangée d'actions de la couverture (à côté de « Modifier ») :
  // profile.js redessine cette rangée, on y remet donc une copie à chaque rendu.
  const profileHost = document.getElementById('pf-me');
  if (profileHost) {
    const placeButton = () => {
      const actions = profileHost.querySelector('.pf-actions');
      if (!actions || actions.querySelector('[data-view-calendar]')) return;
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'cv-btn cv-btn--secondary';
      button.dataset.viewCalendar = '';
      button.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="5" width="18" height="16" rx="2"/><path d="M16 3v4M8 3v4M3 11h18"/></svg><span>Calendrier</span>';
      const edit = actions.querySelector('[data-act="edit"]');
      if (edit) edit.after(button); else actions.append(button);
    };
    new MutationObserver(placeButton).observe(profileHost, {childList: true, subtree: true});
    placeButton();
  }
  accountChanged();
  window.CvCalendar = {mountFollow};
})();
