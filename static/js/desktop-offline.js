'use strict';

(() => {
  const bridge = window.cinevaultDesktop;
  if (!bridge?.downloadOffline) return;
  // Langue de l'interface (i18n.js) ; sans elle (tests), le français tel quel.
  const _tr = typeof window.tr === 'function' ? window.tr
    : (text, vars) => String(text).replace(/\{(\w+)\}/g, (m, k) => vars && vars[k] != null ? String(vars[k]) : m);

  const label = _tr('Télécharger hors ligne');
  const resumeLabel = _tr('Reprendre l’écoute hors ligne');
  let resumeRequest = 0;
  async function download(item) {
    try {
      const result = await bridge.downloadOffline(item);
      if (!result?.ok) { toast(result?.error || _tr('Téléchargement indisponible.'), 'error'); return; }
      toast(result.state === 'ready' ? _tr('Déjà téléchargé sur ce PC.') : _tr('Ajouté à la bibliothèque hors ligne.'));
      await bridge.openOffline();
    } catch { toast(_tr('Impossible de démarrer le téléchargement.'), 'error'); }
  }

  window.CvDesktopOffline = {
    label,
    resumeLabel,
    async resumeMusic(track, player) {
      if (!bridge.offlineMusicResume) return;
      const request = ++resumeRequest;
      const session = player._listeningSession;
      try {
        const position = await bridge.offlineMusicResume(track.id);
        if (request !== resumeRequest || player._listeningSession !== session) return;
        if (player._jam()) { toast(_tr('Quitte le Jam pour reprendre le morceau.')); return; }
        if (!(position > 0)) { toast(_tr('Aucune position de reprise pour ce morceau.')); return; }
        player.play([track], 0, position);
      } catch { toast(_tr('Impossible de récupérer la position du morceau.'), 'error'); }
    },
    movie(movie, path) {
      return download({ kind: 'movie', ref: path || movie.file_path, title: movie.title || movie.title_guess,
        info: movie.year ? String(movie.year) : '' });
    },
    episode(series, episode) {
      const show = series.name || series.title || '';
      const season = String(Number(episode.season_number) || 0).padStart(2, '0');
      const number = String(Number(episode.episode_number) || 0).padStart(2, '0');
      return download({ kind: 'episode', ref: episode.file_path, title: episode.title || _tr('Épisode {n}', { n: number }),
        info: [show, `S${season}E${number}`].filter(Boolean).join(' · ') });
    },
    music(track) {
      return download({ kind: 'music', ref: track.id, title: track.title || _tr('Morceau'), info: track.artist || '' });
    },
  };
  if (!bridge.offlineMusicResume) delete window.CvDesktopOffline.resumeMusic;
  bridge.refreshOffline().catch(() => {});
})();
