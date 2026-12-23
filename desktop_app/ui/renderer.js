'use strict';
(() => {
  const $ = id => document.getElementById(id);
  const bridge = window.cinevaultApp;
  let initialized = false;
  function render(state) {
    if (!state) return;
    if (!initialized && state.settings) {
      $('public-url').value = state.settings.publicUrl || '';
      $('local-url').value = state.settings.localUrl || '';
      initialized = true;
    }
    $('version').textContent = state.version ? 'v' + state.version : '';
    document.body.classList.toggle('is-busy', !!state.busy);
    document.body.classList.toggle('has-error', !!state.error);
    $('connect-button').disabled = !!state.busy;
    $('retry-button').disabled = !!state.busy;
    $('public-url').disabled = !!state.busy;
    $('local-url').disabled = !!state.busy;
    $('status-text').textContent = state.busy ? 'Recherche du serveur de la maison…' : state.error ? 'Serveur introuvable' : 'Adresses de connexion';
    $('heading').textContent = state.error ? 'Retrouvons ton serveur.' : 'Retrouve ta médiathèque.';
    $('error').hidden = !state.error;
    $('error').textContent = state.error || '';
    $('connect-button').querySelector('.button-label').textContent = state.busy ? 'Connexion en cours…' : 'Enregistrer et ouvrir';
  }
  async function perform(action) {
    render({ busy: true, version: $('version').textContent.replace(/^v/, '') });
    try { render(await action()); }
    catch (_) { render({ busy: false, error: 'La connexion a échoué. Vérifie l’adresse du serveur puis réessaie.' }); }
  }
  $('server-form').addEventListener('submit', event => {
    event.preventDefault();
    const value = { publicUrl: $('public-url').value, localUrl: $('local-url').value };
    if (bridge) perform(() => bridge.connect(value));
  });
  $('retry-button').addEventListener('click', () => { if (bridge) perform(() => bridge.retry()); });
  $('offline-button').addEventListener('click', () => bridge?.openOffline().catch(() => {}));
  if (bridge) { bridge.onState(render); bridge.getState().then(render).catch(() => render({error:'Impossible de lire les adresses enregistrées.'})); }
})();
