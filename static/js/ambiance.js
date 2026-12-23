/* ═══════════════════════════════════════════════════════════════════════════
   FOND D'AMBIANCE (Accueil, Films, Séries) — desktop, souris.
   Le titre survolé (affiche, vignette, vitrine) teinte doucement tout le fond de
   la page : son image, très floue et assombrie, apparaît derrière les rangées
   (façon Apple TV / Prime Video). Un seul calque fixe à 2 couches en fondu
   enchaîné, changé au plus toutes les ~250 ms ; rien au clavier, au tactile, sur
   TV, en mode performance ou si le réglage « Fond d'ambiance » est coupé.
   ═══════════════════════════════════════════════════════════════════════════ */
(function () {
  "use strict";
  const wrap = document.getElementById("views-wrap");
  if (!wrap) return;
  const MQ = window.matchMedia("(hover: hover) and (pointer: fine) and (min-width: 1024px)");
  const VIEWS = ["home", "movies", "series"];
  const docEl = document.documentElement;

  const layer = document.createElement("div");
  layer.id = "cv-ambiance";
  layer.setAttribute("aria-hidden", "true");
  layer.innerHTML = '<div class="cv-amb__l"><canvas aria-hidden="true"></canvas></div><div class="cv-amb__l"><canvas aria-hidden="true"></canvas></div><div class="cv-amb__veil"></div>';
  wrap.prepend(layer);
  const L = layer.querySelectorAll(".cv-amb__l");
  let front = 0, cur = "", pending = "", timer = 0, seq = 0, hovered = null;

  const view = () => (window.App && App.view) || document.body.dataset.cvView || "";
  const on = () => MQ.matches && !document.hidden && !docEl.matches(".tv,.perf,.cv-no-amb")
    && !document.body.matches(".cv-modal-open,.cv-search-open,.cv-actor-open") && VIEWS.includes(view());

  function backdropOf(el) {
    if (el.dataset && el.dataset.backdrop) return el.dataset.backdrop;
    let it = el._cvItem || null;
    if (!it && el.classList.contains("cv-card--grid") && typeof _catItemOf === "function") it = _catItemOf(el);
    if (!it) return "";
    if (it.backdrop_path) return it.backdrop_path;
    if (it.show_key) {
      const s = (App.series || []).find(x => x.show_key === it.show_key);
      if (s && s.backdrop_path) return s.backdrop_path;
    }
    if (it.file_path && typeof _movieByFp === "function") {
      const m = _movieByFp(it.file_path);
      if (m && m.backdrop_path) return m.backdrop_path;
    }
    return it.still_path || "";
  }
  function paintAmbiance(element, img) {
    const canvas = element.querySelector("canvas");
    const context = canvas.getContext("2d");
    if (!context || typeof context.filter !== "string" || !img.naturalWidth || !img.naturalHeight) return false;
    const { width, height } = element.getBoundingClientRect();
    if (!width || !height) return false;

    // Blur a small bitmap once. The compositor only scales and crossfades it.
    const ratio = Math.min(1, 352 / Math.max(width, height));
    canvas.width = Math.max(1, Math.round(width * ratio));
    canvas.height = Math.max(1, Math.round(height * ratio));
    const unit = parseFloat(getComputedStyle(docEl).getPropertyValue("--cv-dp")) || 1;
    const blur = Math.max(1, 34 * unit * ratio);
    const bleed = Math.ceil(blur * 2);
    const fillWidth = canvas.width + bleed * 2;
    const fillHeight = canvas.height + bleed * 2;
    const fit = Math.max(fillWidth / img.naturalWidth, fillHeight / img.naturalHeight);
    const drawWidth = img.naturalWidth * fit;
    const drawHeight = img.naturalHeight * fit;
    context.filter = `blur(${blur.toFixed(2)}px) saturate(1.3)`;
    context.drawImage(img, (canvas.width - drawWidth) / 2,
      -bleed + (fillHeight - drawHeight) * .3, drawWidth, drawHeight);
    return true;
  }

  function show(path) {
    if (!path || path === cur || path === pending) return;
    pending = path;
    const my = ++seq;
    const url = API.imageUrl(path, "w780");
    const img = new Image();
    img.decoding = "async";
    img.onload = () => {
      if (my !== seq) return;
      pending = "";
      if (!on()) return;
      const back = L[1 - front];
      let buffered = false;
      try { buffered = paintAmbiance(back, img); } catch (_) {}
      back.classList.toggle("is-buffered", buffered);
      back.style.backgroundImage = buffered ? "" : `url("${url}")`;
      back.classList.add("is-on");
      L[front].classList.remove("is-on");
      front = 1 - front;
      cur = path;
      layer.classList.add("is-on");
    };
    img.onerror = () => { if (my === seq) pending = ""; };
    img.src = url;
  }

  function cancelPending() {
    hovered = null;
    clearTimeout(timer);
    if (pending) { pending = ""; seq++; }
  }

  function clear() {
    cancelPending();
    cur = "";
    layer.classList.remove("is-on");
    L.forEach(l => l.classList.remove("is-on"));
  }

  const cardFor = target => target?.closest?.(".view.active .cv-card, .view.active .cv-spot, .view.active .cv-epb");
  wrap.addEventListener("pointerover", e => {
    if (e.pointerType && e.pointerType !== "mouse") return;
    if (!on()) return;
    const el = cardFor(e.target);
    if (!el || el === hovered) return;
    cancelPending();
    hovered = el;
    timer = setTimeout(() => { if (hovered === el && el.isConnected && on()) show(backdropOf(el)); }, 240);
  }, { passive: true });
  wrap.addEventListener("pointerout", e => {
    if (hovered && cardFor(e.target) === hovered && cardFor(e.relatedTarget) !== hovered) cancelPending();
  }, { passive: true });
  wrap.addEventListener("scroll", cancelPending, { passive: true, capture: true });
  document.addEventListener("visibilitychange", () => { if (document.hidden) clear(); });

  // Changement de vue : le fond s'efface (il reviendra au prochain survol)
  new MutationObserver(clear).observe(document.body, { attributes: true, attributeFilter: ["data-cv-view"] });
  window.addEventListener("hashchange", () => { if (!VIEWS.includes(view())) clear(); });
})();
