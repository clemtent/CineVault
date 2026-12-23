/* A track change moves the presentation once. Playback and layout stay independent. */
(() => {
  'use strict';
  const surfaces = {
    main: {
      labels: '#mbar-title, #mbar-artist, #mbar-album, #fs-song-title, #fs-song-artist, #fs-song-album',
      artwork: '#mbar-cover, #fs-cover-img, #fs-cover-ph',
    },
    pip: {
      labels: '#pip-title, #pip-artist',
      artwork: '#pip-cover, #pip-cover-empty, #pip-thumb',
    },
    theater: {
      labels: '.cv-theater-controls__title, .cv-theater-controls__detail',
      artwork: '.cv-theater-controls__art img',
    },
    radioBar: { labels: '.rd-bar__now', artwork: '.rd-bar__art img' },
    radioFull: { labels: '.rfs__title, .rfs__artist', artwork: '.rfs__art img' },
  };
  const states = new WeakMap(), animations = new WeakMap(), tooltips = new WeakMap();
  const labelSelector = '[data-cv-track-label]';

  function isTruncated(field) {
    if (!field?.matches(labelSelector)) return false;
    const text = field.querySelector('.music-title-link') || field;
    return text.clientWidth > 0 &&
      (text.scrollWidth > text.clientWidth + 1 || text.scrollHeight > text.clientHeight + 1);
  }

  function reducedMotion(doc) {
    const mode = window.Music?._lyricMotionMode?.() || 'auto';
    return doc.documentElement.matches('.cv-reduce-motion, .pip-reduce-motion') ||
      doc.body.classList.contains('no-animations') || mode === 'reduced' ||
      (mode === 'auto' && doc.defaultView?.matchMedia?.('(prefers-reduced-motion: reduce)').matches);
  }

  function setupTooltips(doc) {
    if (tooltips.has(doc)) return tooltips.get(doc);
    let timer, anchor, tip;
    function hide() {
      doc.defaultView?.clearTimeout(timer);
      tip?.remove();
      anchor = tip = null;
    }
    function show(field) {
      if (anchor !== field || !field.isConnected || !isTruncated(field)) return;
      tip = doc.createElement('div');
      tip.className = 'cv-track-tooltip';
      tip.setAttribute('aria-hidden', 'true');
      tip.textContent = field.dataset.cvTrackLabel;
      (doc.fullscreenElement || doc.body).append(tip);
      const rect = field.getBoundingClientRect(), box = tip.getBoundingClientRect();
      const view = doc.documentElement;
      const left = Math.max(10, Math.min(rect.left, view.clientWidth - box.width - 10));
      const top = rect.top - box.height - 9;
      tip.style.left = `${left}px`;
      tip.style.top = `${top >= 10 ? top : Math.max(10, Math.min(rect.bottom + 9, view.clientHeight - box.height - 10))}px`;
      if (!reducedMotion(doc)) {
        tip.animate?.([{ opacity: 0, translate: '0 4px' }, { opacity: 1, translate: 'none' }],
          { duration: 140, easing: 'ease-out' });
      }
    }
    function enter(event) {
      if (event.pointerType === 'touch') return;
      const field = event.target.closest?.(labelSelector);
      if (!field || anchor === field) return;
      hide();
      if (!field.dataset.cvTrackLabel || !isTruncated(field)) return;
      anchor = field;
      timer = doc.defaultView?.setTimeout(() => show(field), 240);
    }
    function leave(event) {
      if (anchor && anchor.contains(event.target) && !anchor.contains(event.relatedTarget)) hide();
    }
    doc.addEventListener('pointerover', enter);
    doc.addEventListener('pointerout', leave);
    doc.addEventListener('focusin', enter);
    doc.addEventListener('focusout', leave);
    doc.addEventListener('pointerdown', hide);
    doc.addEventListener('scroll', hide, { capture: true, passive: true });
    doc.addEventListener('fullscreenchange', hide);
    doc.addEventListener('visibilitychange', hide);
    doc.defaultView?.addEventListener('resize', hide, { passive: true });
    tooltips.set(doc, hide);
    return hide;
  }

  function slide(element, distance, duration) {
    animations.get(element)?.cancel();
    if (!element.animate || element.closest('#fs-modal:not(.open)') || !element.getClientRects().length) return;
    const animation = element.animate([
      { translate: `${distance}px`, opacity: .24 },
      { translate: 'none', opacity: 1 },
    ], { duration, easing: 'cubic-bezier(.22,.75,.24,1)' });
    animations.set(element, animation);
    animation.finished.then(clear, clear);
    function clear() { if (animations.get(element) === animation) animations.delete(element); }
  }

  function render(doc, name, trackKey, direction = 1, reduced = false) {
    const surface = surfaces[name];
    if (!doc || !surface) return;
    let bySurface = states.get(doc);
    if (!bySurface) states.set(doc, bySurface = new Map());
    const previous = bySurface.get(name);
    const id = trackKey == null ? null : String(trackKey);
    if (id === previous?.id) return;
    previous?.pending.abort();
    const pending = new AbortController();
    bySurface.set(name, { id, pending });
    if (id == null) {
      tooltips.get(doc)?.();
      for (const field of doc.querySelectorAll(surface.labels)) field.removeAttribute('data-cv-track-label');
      return;
    }
    const hideTooltip = setupTooltips(doc);
    hideTooltip();
    const labels = doc.querySelectorAll(surface.labels);
    for (const field of labels) {
      field.removeAttribute('title');
      field.dataset.cvTrackLabel = field.textContent.trim();
    }
    if (!previous?.id || reduced || doc.hidden || reducedMotion(doc)) return;
    const sign = direction === -1 ? -1 : 1;
    for (const field of labels) slide(field, sign * 22, 275);
    for (const art of doc.querySelectorAll(surface.artwork)) {
      const reveal = () => {
        if (!pending.signal.aborted && !doc.hidden && !reducedMotion(doc)) {
          slide(art, sign * (name === 'main' && art.id === 'fs-cover-img' ? 72 : 36), 330);
        }
      };
      if (art.tagName === 'IMG' && !art.complete && art.getAttribute('src')) {
        art.addEventListener('load', reveal, { once: true, signal: pending.signal });
      } else reveal();
    }
  }

  window.CvTrackPresentation = Object.freeze({ render, isTruncated });
})();
