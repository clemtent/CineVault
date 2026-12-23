/* ═══════════════════════════════════════════════════════════════════════════
   CinéVault — MOTION KIT  (2026-07)
   VRAI moteur d'animation Motion (motion.dev, ex-Framer Motion) en JS vanilla,
   SANS build : on importe la lib auto-hébergée (static/js/vendor/motion.js,
   motion@12.42.2, bundle autonome). Remplace la révélation « maison » de
   motion.js par du vrai RESSORT physique + parallaxe + retour tactile.
   100 % défensif : toute erreur est avalée, rien ne peut casser l'app.
═══════════════════════════════════════════════════════════════════════════ */
import { animate, scroll, press } from "/static/js/vendor/motion.js?v=20260707m";

(function () {
  "use strict";
  window.__MOTION_KIT__ = true;               // motion.js le voit et se désactive
  const motionPreference = window.matchMedia?.("(prefers-reduced-motion: reduce)");
  const reduced = () => motionPreference?.matches ||
    document.documentElement.matches(".tv,.perf,.cv-reduce-motion") ||
    document.body.classList.contains("no-animations");

  /* ── 1) RÉVÉLATION au scroll : ressort + cascade (le showcase Motion) ──────
     Sélecteurs = grilles catalogue + sections/colonnes des fiches + similaires.
     (Les rangées d'accueil .home-row gardent leur propre entrée CSS `rowIn`.) */
  const REVEAL = ".cards-grid .card, .dx-body2 > .dx-section, .dx-mid > div, #series-similar .similar-card, #detail-similar .similar-card";
  const seen = new WeakSet();
  const observed = new Set();
  let intersection;

  function stopObserving(target) {
    observed.delete(target);
    intersection.unobserve(target);
  }

  function reveal(entries) {
    const skipMotion = document.hidden || reduced();
    for (const { target, isIntersecting, intersectionRatio } of entries) {
      if (!observed.has(target)) continue;
      if (!target.isConnected) {
        stopObserving(target);
        continue;
      }
      if (!isIntersecting || intersectionRatio < 0.1) continue;
      stopObserving(target);
      seen.add(target);
      if (skipMotion) continue;
      let position = 0;
      let sibling = target.previousElementSibling;
      while (sibling && position < 6) {
        position++;
        sibling = sibling.previousElementSibling;
      }
      try {
        // Sobre : fondu court + 8 px, décélération standard, léger décalage plafonné.
        animate(target, { opacity: [0, 1], y: [8, 0] }, {
          duration: 0.24, ease: [0.2, 0, 0, 1], delay: position * 0.03
        });
      } catch (_) {}
    }
  }

  function observe(target) {
    if (!target.isConnected || seen.has(target) || observed.has(target)) return;
    observed.add(target);
    intersection.observe(target);
  }

  function scan(root) {
    if (root.matches?.(REVEAL)) observe(root);
    root.querySelectorAll(REVEAL).forEach(observe);
  }

  /* ── 2) RETOUR TACTILE : enfoncement ressort sur les gros boutons ──────────*/
  function pressify() {
    if (reduced()) return;
    try {
      press(".dx-play, .hero-btn-play, .dx-iconbtn, .dx-close", (el) => {
        if (reduced()) return;
        animate(el, { scale: 0.97 }, { duration: 0.1, ease: [0.2, 0, 0, 1] });
        return () => animate(el, { scale: 1 }, { duration: 0.16, ease: [0.2, 0, 0, 1] });
      });
    } catch (_) {}
  }

  /* ── 3) PARALLAXE : le backdrop de la fiche détail glisse au scroll ────────
     Mis en place à la 1re ouverture de la fiche (là, .dx-top est mesurable). */
  let parallaxDone = false;
  function setupParallax() {
    if (parallaxDone || reduced()) return;
    try {
      const ov  = document.getElementById("detail-overlay");
      const top = document.querySelector("#detail-modal .dx-top");
      const img = document.getElementById("detail-header-img");
      if (ov && top && img) {
        parallaxDone = true;
        scroll(
          animate(img, { transform: ["translateY(0px) scale(1.04)", "translateY(40px) scale(1.04)"] }, { ease: "linear" }),
          { container: ov, target: top, offset: ["start start", "end start"] }
        );
      }
    } catch (_) {}
  }

  function watchDetailOpen() {
    try {
      const ov = document.getElementById("detail-overlay");
      if (!ov) return;
      new MutationObserver(() => {
        if (ov.classList.contains("visible")) requestAnimationFrame(setupParallax);
      }).observe(ov, { attributes: true, attributeFilter: ["class"] });
    } catch (_) {}
  }

  /* ── Démarrage ─────────────────────────────────────────────────────────────*/
  function start() {
    pressify();
    watchDetailOpen();
    if (typeof IntersectionObserver !== "function") return;
    intersection = new IntersectionObserver(reveal, { threshold: 0.1, rootMargin: "0px 0px -5% 0px" });
    scan(document.body);
    new MutationObserver(records => {
      for (const record of records) {
        for (const node of record.addedNodes) {
          if (node.nodeType === 1 && node.isConnected) scan(node);
        }
      }
      if (records.some(record => record.removedNodes.length)) {
        for (const target of observed) {
          if (!target.isConnected) stopObserving(target);
        }
      }
    }).observe(document.body, { childList: true, subtree: true });
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
  else start();
})();
