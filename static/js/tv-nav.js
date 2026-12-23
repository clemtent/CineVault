/* tv-nav.js — CinéVault · navigation 10-foot (lot W1, DESIGN_SYSTEM §5.6, §7)
   Chargé UNIQUEMENT quand <html class="tv"> (injecté à la fin de app.js).
   - Navigation spatiale D-pad : rangées (roving tabindex via window.cvNav), puis
     candidat géométrique le plus proche partout ailleurs (recouvrement préféré).
   - Rail focusable : ← depuis la 1re colonne le déplie, → rend le focus au contenu.
   - Retour (Échap, Retour arrière hors champ, BrowserBack/GoBack, 461 webOS, 10009
     Tizen) : couche ouverte → page défilée → rail → accueil → « Quitter CinéVault ? ».
   - Touches média : lecture/pause, avance/retour rapide, titre suivant/précédent.
   Le lecteur vidéo garde ses propres raccourcis (flèches = ±10 s). */
(function () {
  "use strict";
  if (!document.documentElement.classList.contains("tv") || window.cvTvNav) return;

  const $ = id => document.getElementById(id);
  const FOCUSABLE = 'a[href], button:not([disabled]), input:not([type="hidden"]):not([disabled]), select, textarea, summary, [tabindex]:not([tabindex="-1"]), [data-nav-row][tabindex]';
  const DIRS = { ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right" };
  const BACK_CODES = new Set([461, 10009]);
  let lastContent = null;          // dernier élément focalisé hors du rail
  let quitDlg = null;

  const nav = () => window.cvNav;
  const rail = () => $("sidebar");
  const visible = el => (nav() ? nav().visible(el) : !!(el && el.getClientRects().length));

  function playerActive() {
    const po = $("player-overlay");
    return !!(po && !po.classList.contains("hidden") && !po.classList.contains("minimized"));
  }
  function livePlayerActive() {
    const lp = $("livetv-player");
    return !!(lp && !lp.classList.contains("hidden"));
  }

  /* Couche modale la plus haute (le focus y est piégé, §7.4-6) */
  function topLayer() {
    if (quitDlg) return quitDlg;
    const more = $("cv-more");
    if (more && !more.hidden) return more.querySelector(".cv-more-sheet__panel") || more;
    const cands = [
      ...document.querySelectorAll('[aria-modal="true"]'),
      ...document.querySelectorAll(".overlay:not(.hidden), #actor-overlay:not(.hidden), #rqd-overlay:not(.hidden), #recap-modal:not(.hidden), .cv-search-panel.so-visible"),
    ].filter(el => el.offsetParent !== null || getComputedStyle(el).position === "fixed")
     .filter(el => { const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0 && getComputedStyle(el).visibility !== "hidden"; });
    if (!cands.length) return null;
    // La plus haute : z-index le plus grand, puis la dernière dans le document
    cands.sort((a, b) => {
      const za = parseInt(getComputedStyle(a).zIndex, 10) || 0, zb = parseInt(getComputedStyle(b).zIndex, 10) || 0;
      if (za !== zb) return za - zb;
      return a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1;
    });
    return cands[cands.length - 1];
  }

  function focusables(scope, excludeRail) {
    const r = rail();
    return [...(scope || document).querySelectorAll(FOCUSABLE)].filter(el => {
      if (excludeRail && r && r.contains(el)) return false;
      if (el.closest("#topbar, .cv-skip-link") || el.classList.contains("cv-skip-link")) return false;   // pas de topbar sur TV
      return visible(el);
    });
  }

  function focusEl(el) {
    if (!el) return false;
    try { el.focus({ preventScroll: true }); } catch (_) { return false; }
    reveal(el);
    return true;
  }

  /* Rangée tenue sous le billboard réduit / à 15 % du haut ; carte tenue à la gouttière */
  function reveal(el) {
    try { el.scrollIntoView({ block: "nearest", inline: "nearest" }); } catch (_) {}
    const view = el.closest(".view, .overlay, #actor-overlay, .cv-search-panel, .cv-more-sheet__body");
    if (!view || view.scrollHeight <= view.clientHeight) return;
    const vr = view.getBoundingClientRect(), r = el.getBoundingClientRect();
    const hasBillboard = !!view.querySelector(".cv-billboard, #hero");
    const anchor = vr.top + vr.height * (hasBillboard && el.closest("[data-nav-row]") ? 0.38 : 0.15);
    const tooHigh = r.top < vr.top + vr.height * 0.1;
    const tooLow = r.bottom > vr.bottom - vr.height * 0.08;
    if (tooHigh || tooLow) {
      const reduce = matchMedia("(prefers-reduced-motion: reduce)").matches || document.body.classList.contains("no-animations");
      const top = el.closest("[data-nav-row]") ? r.top - anchor : r.top - (vr.top + vr.height * 0.15);
      try { view.scrollBy({ top, behavior: reduce ? "auto" : "smooth" }); } catch (_) { view.scrollTop += top; }
    }
  }

  /* ── Rail ─────────────────────────────────────────────────────────────── */
  function railItems() {
    const r = rail();
    return r ? [...r.querySelectorAll(".cv-rail__item")].filter(visible) : [];
  }
  function openRail() {
    const r = rail(); if (!r) return false;
    const items = railItems();
    const cur = items.find(x => x.getAttribute("aria-current") === "page") || items[0];
    if (!cur) return false;
    r.classList.add("is-open");
    try { cur.focus({ preventScroll: true }); } catch (_) {}
    return true;
  }
  function leaveRail() {
    const r = rail(); if (r) r.classList.remove("is-open");
    if (lastContent && lastContent.isConnected && visible(lastContent) && !(r && r.contains(lastContent))) return focusEl(lastContent);
    return focusFirstContent();
  }
  function focusFirstContent() {
    const v = document.querySelector("#views-wrap > .view.active");
    if (!v) return false;
    // Billboard réduit (36 %, il suivait une carte) : ses boutons sont masqués. Il
    // reprend sa taille AVANT de chercher le CTA, sinon Retour tombait sur une carte
    // et la page restait défilée (Retour → rail → Quitter n'arrivait jamais).
    const reduced = v.querySelector(".cv-billboard.is-reduced:not(.is-empty)");
    if (reduced) reduced.classList.remove("is-reduced");
    // Par ordre de priorité (§7.5) : CTA du billboard, carte mémorisée, chip active
    const PRIO = [".cv-billboard .cv-btn--play", "#hero-play-btn", '.cv-card__link[tabindex="0"]', 'a[data-nav-row][tabindex="0"], button[data-nav-row][tabindex="0"]', '.cv-chip[aria-pressed="true"]'];
    let el = null;
    for (const sel of PRIO) { el = [...v.querySelectorAll(sel)].find(visible); if (el) break; }
    return focusEl(el || focusables(v, true)[0]);
  }

  /* ── Flèches ──────────────────────────────────────────────────────────── */
  function onArrow(e) {
    const dir = DIRS[e.key];
    const t = document.activeElement;
    const r = rail();
    const inRail = !!(r && t && r.contains(t));

    // Rien de focalisé : premier élément utile (TV = focus toujours visible)
    if (!t || t === document.body || t === document.documentElement) {
      e.preventDefault();
      const layer = topLayer();
      if (layer) focusEl(focusables(layer)[0]); else focusFirstContent();
      return;
    }
    // Champs : ←/→ déplacent le curseur ; ↑/↓ en sortent
    if (/^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName) || t.isContentEditable) {
      if (dir === "left" || dir === "right") return;
      if (t.type === "range") return;
    }

    if (inRail) {
      e.preventDefault();
      const items = railItems(), i = items.indexOf(t);
      if (dir === "up" && i > 0) focusEl(items[i - 1]);
      else if (dir === "down" && i < items.length - 1) focusEl(items[i + 1]);
      else if (dir === "right") leaveRail();
      return;
    }

    const layer = topLayer();
    // Rangées de cartes (contenu principal) : colonne mémorisée, butée à droite
    if (!layer && nav() && nav().item(t)) {
      if (nav().rowKey(e)) { reveal(document.activeElement); return; }
    }
    const scope = layer || document;
    const cands = focusables(scope, !layer);
    const next = nav() ? nav().pick(t, dir, cands) : null;
    e.preventDefault();
    if (next) { focusEl(next); return; }
    // Bord gauche du contenu : le rail se déplie (jamais depuis une couche modale)
    if (dir === "left" && !layer) openRail();
  }

  /* ── Retour ───────────────────────────────────────────────────────────── */
  function isBackKey(e) {
    if (e.key === "BrowserBack" || e.key === "GoBack" || BACK_CODES.has(e.keyCode)) return true;
    if (e.key === "Backspace") {
      const t = e.target;
      return !(t && (/^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName) || t.isContentEditable));
    }
    return e.key === "Escape";
  }
  function sendEscape() {
    document.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", code: "Escape", keyCode: 27, bubbles: true, cancelable: true }));
  }
  function onBack(e) {
    // 0. Dialogue « Quitter ? » ouvert → Annuler
    if (quitDlg) { e.preventDefault(); closeQuit(); return; }
    // 1. Lecteur : ses propres règles (contrôles puis sortie) via Échap
    if (playerActive() || livePlayerActive()) {
      if (e.key !== "Escape") { e.preventDefault(); sendEscape(); }
      return;
    }
    // 2. Couche ouverte (feuille, recherche, fiche, bilan…) → la fermer
    const layer = topLayer();
    if (layer) {
      if (e.key !== "Escape") { e.preventDefault(); sendEscape(); }
      setTimeout(() => {           // si personne n'a fermé la couche : Retour d'historique
        if (topLayer() === layer && window._navStack && window._navStack.length) window.navBack();
      }, 60);
      return;
    }
    e.preventDefault();
    const stack = window._navStack || [];
    const top = stack[stack.length - 1];
    // 2 bis. Sous-page empilée (artiste, album…) → la dépiler
    if (top && top._cvKind && top._cvKind !== "section") { window.navBack(); return; }
    // 3. Page défilée → en haut, focus sur le CTA ou la 1re carte
    const v = document.querySelector("#views-wrap > .view.active");
    const r = rail();
    const inRail = !!(r && r.contains(document.activeElement));
    if (!inRail && v && v.scrollTop > 40) {
      try { v.scrollTo({ top: 0, behavior: "smooth" }); } catch (_) { v.scrollTop = 0; }
      setTimeout(focusFirstContent, 250);
      return;
    }
    // 4. Contenu → rail (section courante)
    if (!inRail) { openRail(); return; }
    // 5. Rail sur une section ≠ Accueil → Accueil
    if (window.App && App.view !== "home") {
      if (top && top._cvKind === "section") window.navBack();
      else if (typeof setView === "function") setView("home");
      setTimeout(() => { const items = railItems(); const h = items.find(x => x.dataset.view === "home"); if (h) focusEl(h); }, 80);
      return;
    }
    // 6. Accueil → « Quitter CinéVault ? »
    openQuit();
  }

  function openQuit() {
    if (quitDlg) return;
    const prev = document.activeElement;
    const d = document.createElement("div");
    d.className = "cv-tv-quit";
    d.setAttribute("role", "alertdialog");
    d.setAttribute("aria-modal", "true");
    d.setAttribute("aria-labelledby", "cv-tv-quit-t");
    d.innerHTML = `<div class="cv-tv-quit__card">
        <h2 id="cv-tv-quit-t" class="cv-tv-quit__title">Quitter CinéVault ?</h2>
        <div class="cv-tv-quit__actions">
          <button type="button" class="cv-tv-quit__btn" data-q="cancel">Annuler</button>
          <button type="button" class="cv-tv-quit__btn" data-q="quit">Quitter</button>
        </div>
      </div>`;
    d._prev = prev;
    document.body.appendChild(d);
    quitDlg = d;
    d.addEventListener("click", ev => {
      const b = ev.target.closest("[data-q]");
      if (!b) { if (ev.target === d) closeQuit(); return; }
      if (b.dataset.q === "cancel") closeQuit();
      else { try { window.close(); } catch (_) {} setTimeout(() => { try { history.go(-(history.length - 1)); } catch (_) {} }, 150); }
    });
    requestAnimationFrame(() => { const c = d.querySelector('[data-q="cancel"]'); if (c) c.focus(); });
  }
  function closeQuit() {
    if (!quitDlg) return;
    const prev = quitDlg._prev;
    quitDlg.remove();
    quitDlg = null;
    if (prev && prev.isConnected) { try { prev.focus({ preventScroll: true }); } catch (_) {} }
  }

  /* ── Touches média (§7.8) ─────────────────────────────────────────────── */
  function onMedia(e) {
    const k = e.key;
    const video = playerActive();
    const musicOn = !!(window.Music && document.body.classList.contains("has-music-bar"));
    const send = key => document.dispatchEvent(new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true }));
    if (k === "MediaPlayPause" || k === "MediaPlay" || k === "MediaPause") {
      if (video) send("k"); else if (musicOn && Music.toggle) Music.toggle();
    } else if (k === "MediaFastForward") {
      if (video) send("ArrowRight");
    } else if (k === "MediaRewind") {
      if (video) send("ArrowLeft");
    } else if (k === "MediaTrackNext") {
      if (musicOn && Music.next) Music.next();
    } else if (k === "MediaTrackPrevious") {
      if (musicOn && Music.prev) Music.prev();
    } else return false;
    e.preventDefault();
    return true;
  }

  /* ── Écoute (capture sur window) ──────────────────────────────────────────
     Les rangées de l'accueil gèrent déjà ←/→/↑/↓ (capture, lot Accueil) et arrêtent
     la propagation : on écoute sur la MÊME cible (window) pour passer juste après
     elles et ne traiter que ce qu'elles laissent — dont ← sur la 1re carte d'une
     rangée, qui doit déplier le rail (§7.4). */
  window.addEventListener("keydown", e => {
    if (e.altKey || e.ctrlKey || e.metaKey) return;
    // Lecteur vidéo ouvert (non réduit) : il gère SEUL Retour (Échap, Retour arrière,
    // 461, 10009), flèches et touches média, avec stopImmediatePropagation. Rien ne
    // doit être intercepté ici en capture (sinon lecture/pause déclenchée 2 fois).
    if (playerActive()) return;
    if (e.defaultPrevented) {
      const ae = document.activeElement;
      if (e.key === "ArrowLeft" && ae && ae.classList && ae.classList.contains("cv-card__link") && !topLayer()) {
        const track = ae.closest(".cv-row__track");
        if (track && track.querySelector(".cv-card__link") === ae) openRail();
      }
      return;
    }
    if (/^Media/.test(e.key) && onMedia(e)) return;
    if (isBackKey(e)) {
      // Échap dans un champ : laisser le champ le gérer d'abord (vider, fermer)
      if (e.key === "Escape" && e.target && /^(INPUT|TEXTAREA)$/.test(e.target.tagName)) return;
      if (e.key === "Escape" && (topLayer() || playerActive() || livePlayerActive())) return;   // les couches écoutent Échap
      onBack(e);
      return;
    }
    if (!DIRS[e.key]) return;
    if (playerActive() || livePlayerActive()) return;   // le lecteur a ses flèches
    if (quitDlg) {                                        // dialogue : ←/→ entre les 2 boutons
      e.preventDefault();
      const bs = [...quitDlg.querySelectorAll("button")];
      const i = bs.indexOf(document.activeElement);
      if (e.key === "ArrowRight" || e.key === "ArrowDown") (bs[i + 1] || bs[0]).focus();
      else (bs[i - 1] || bs[bs.length - 1]).focus();
      return;
    }
    // Feuille « Plus » et panneau de recherche gèrent déjà ↑/↓ entre leurs lignes
    const t = e.target;
    if (t && t.closest && t.closest(".cv-more-sheet") && (e.key === "ArrowUp" || e.key === "ArrowDown")) return;
    if (t && t.matches && t.matches(".cv-search-panel [data-sr]")) return;
    onArrow(e);
  }, true);

  // Mémorise le dernier élément de contenu ; referme le rail quand le focus le quitte
  document.addEventListener("focusin", e => {
    const r = rail(), t = e.target;
    if (r && r.contains(t)) { r.classList.add("is-open"); return; }
    if (r) r.classList.remove("is-open");
    if (t && t !== document.body && !t.closest(".cv-more-sheet, .cv-tv-quit")) lastContent = t;
  });

  // Focus initial : CTA du billboard, sinon 1re carte (§7.5)
  function initialFocus(tries) {
    if (document.activeElement && document.activeElement !== document.body) return;
    if (document.getElementById("auth-overlay") && !document.getElementById("auth-overlay").classList.contains("hidden")) {
      const i = document.querySelector("#auth-overlay input");
      if (i) { try { i.focus(); } catch (_) {} }
      return;
    }
    if (!focusFirstContent() && tries < 20) setTimeout(() => initialFocus(tries + 1), 500);
  }
  setTimeout(() => initialFocus(0), 1200);

  window.cvTvNav = { openRail, leaveRail, focusFirstContent, openQuit, closeQuit };
})();
