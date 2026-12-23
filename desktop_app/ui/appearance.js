'use strict';

const appearance = (window.cinevaultApp || window.cinevaultOffline)?.appearance;
const appearanceSelect = document.getElementById('appearance-mode');

if (appearance && appearanceSelect) {
  let current;

  function renderAppearance(state) {
    if (!state) return;
    current = state;
    document.documentElement.dataset.cvAppearance = state.mode;
    document.documentElement.dataset.cvColorScheme = state.scheme;
    appearanceSelect.value = state.mode;
    appearanceSelect.disabled = false;
  }

  appearance.onState(renderAppearance);
  appearance.state().then(state => {
    if (!current) renderAppearance(state);
  }).catch(() => {});

  appearanceSelect.addEventListener('change', async () => {
    appearanceSelect.disabled = true;
    try {
      const state = await appearance.set(appearanceSelect.value);
      renderAppearance(state || current);
    } catch {
      renderAppearance(current);
    }
  });
}
