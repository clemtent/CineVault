/* ═══════════════════════════════════════════════════════════════════════════
   SOUS-TITRES v4 (web) — réglages complets + sous-titres DYNAMIQUES.
   Spécification commune web + APK : design/SOUS_TITRES_DYNAMIQUES.md.
   - Réglages partagés (localStorage « cv_sub ») par le lecteur, son panneau
     « Apparence » et la page Paramètres ; tout changement est diffusé
     (événement « cv:subs », et « storage » entre onglets).
   - Analyse des répliques UNE fois par piste : cris, chuchotements, chansons,
     descriptions sonores, noms de personnages ; italiques d'origine conservées.
   - Rendu : une ligne = un élément RÉUTILISÉ tant que sa réplique reste à
     l'écran → l'animation d'entrée ne rejoue jamais.
   - Voix (option, Chrome / Edge) : captureStream() → filtre voix → analyseur,
     JAMAIS relié aux haut-parleurs (le son de la vidéo n'est pas touché) ;
     mesure toutes les 50 ms pendant la lecture avec cette option activée
     (l'ancien mode « réactif » gelait la page et coupait le son : PLY-09).
   ═══════════════════════════════════════════════════════════════════════════ */
(function () {
  "use strict";

  const KEY = "cv_sub";
  const DEF = Object.freeze({
    // Texte
    font: "default", scale: 100, weight: "semibold", color: "#ffffff", textOpacity: 100,
    caps: "off", lineHeight: "normal", italics: "on",
    // Contour
    edge: "outline", edgeColor: "#000000",
    // Fond
    bgStyle: "box", bgColor: "#000000", bgOpacity: 60, bgRadius: "on",
    // Position
    pos: "bottom", vOffset: 0, align: "center", width: "normal",
    // Dynamique
    dyn: "on", dynIntensity: "normal", dynAnim: "on", dynSource: "text",
    animStyle: "adaptive", animDuration: 280, songMotion: "off",
    // Descriptions et personnages
    sound: "dim", speakers: "on",
    // Choix de la piste
    lang: "fr", sdh: "auto", forced: "on",
  });
  const CHOICES = {
    font: ["default", "sans", "rounded", "serif", "mono", "casual", "smallcaps"],
    weight: ["normal", "semibold", "bold"],
    caps: ["on", "off"], italics: ["on", "off"], bgRadius: ["on", "off"],
    lineHeight: ["tight", "normal", "loose"],
    edge: ["none", "outline", "outline-thick", "shadow", "raised", "depressed", "glow"],
    bgStyle: ["none", "line", "box", "band"],
    pos: ["bottom", "top"], align: ["left", "center", "right"], width: ["narrow", "normal", "wide"],
    dyn: ["on", "off"], dynIntensity: ["subtle", "normal", "strong"], dynAnim: ["on", "off"],
    dynSource: ["text", "voice"], sound: ["normal", "dim", "hide"], speakers: ["on", "off"],
    animStyle: ["adaptive", "cinema", "slide", "pulse"], songMotion: ["on", "off"],
    lang: ["fr", "en", "any"], sdh: ["auto", "prefer", "avoid"], forced: ["on", "off"],
  };
  const LEGACY_SIZE = { sm: 80, md: 100, lg: 120, xl: 150 };
  const HEX = /^#[0-9a-f]{6}$/i;
  const clamp = (v, a, b) => Math.min(b, Math.max(a, v));

  /* ── Réglages ────────────────────────────────────────────────────────── */
  function migrate(raw) {
    raw = raw && typeof raw === "object" ? raw : {};
    const s = { ...DEF };
    Object.keys(DEF).forEach(k => { if (raw[k] != null) s[k] = raw[k]; });
    // Anciennes clés (lecteur v3) : size S/M/L/XL, shadow, glow, bg oui/non
    if (raw.scale == null && LEGACY_SIZE[raw.size]) s.scale = LEGACY_SIZE[raw.size];
    if (raw.edge == null && (raw.glow || raw.shadow)) s.edge = raw.glow === "on" ? "glow" : (raw.shadow === "off" ? "none" : "outline");
    if (raw.bgStyle == null && raw.bg) s.bgStyle = raw.bg === "off" ? "none" : "box";
    s.scale = clamp(Math.round(+s.scale || 100), 50, 200);
    s.textOpacity = clamp(Math.round(+s.textOpacity || 100), 25, 100);
    s.bgOpacity = clamp(Math.round(+s.bgOpacity), 0, 100);
    if (!isFinite(s.bgOpacity)) s.bgOpacity = DEF.bgOpacity;
    s.vOffset = clamp(Math.round(+s.vOffset || 0), 0, 25);
    s.animDuration = clamp(Math.round(+s.animDuration || DEF.animDuration), 120, 600);
    ["color", "edgeColor", "bgColor"].forEach(k => { if (!HEX.test(String(s[k]))) s[k] = DEF[k]; });
    Object.keys(CHOICES).forEach(k => { if (!CHOICES[k].includes(s[k])) s[k] = DEF[k]; });
    return s;
  }
  let cache = null;
  function get() {
    if (!cache) {
      let raw = {};
      try { raw = JSON.parse(localStorage.getItem(KEY) || "{}"); } catch (_) {}
      cache = migrate(raw);
    }
    return { ...cache };
  }
  function emit() { try { window.dispatchEvent(new CustomEvent("cv:subs", { detail: get() })); } catch (_) {} }
  function save() { try { localStorage.setItem(KEY, JSON.stringify(cache)); } catch (_) {} }
  function set(patch) { cache = migrate({ ...get(), ...(patch || {}) }); save(); emit(); return get(); }
  function reset() { cache = { ...DEF }; save(); emit(); return get(); }
  window.addEventListener("storage", e => { if (e.key === KEY) { cache = null; emit(); } });

  /* ── Style : variables CSS + classes sur le calque ─────────────────── */
  const FONTS = {
    default: "var(--cv-font)",
    sans: '"Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif',
    rounded: '"Arial Rounded MT Bold", "Varela Round", Nunito, "Trebuchet MS", sans-serif',
    serif: 'Georgia, "Times New Roman", Times, serif',
    mono: 'Consolas, "Cascadia Mono", "Courier New", monospace',
    casual: '"Comic Sans MS", "Segoe Print", "Chalkboard SE", cursive',
    smallcaps: "var(--cv-font)",
  };
  const WEIGHT = { normal: 500, semibold: 600, bold: 800 };
  const LINE_H = { tight: 1.15, normal: 1.3, loose: 1.5 };
  const WIDTH = { narrow: "30em", normal: "42em", wide: "60em" };
  // Intensité → échelles des cris / exclamations / chuchotements (spec §3)
  const INTENSITY = {
    subtle: { shout: 1.06, exclaim: 1.02, whisper: 0.99, whisperO: 1, shoutW: 700 },
    normal: { shout: 1.12, exclaim: 1.03, whisper: 0.97, whisperO: 1, shoutW: 700 },
    strong: { shout: 1.18, exclaim: 1.05, whisper: 0.95, whisperO: 1, shoutW: 800 },
  };
  function rgba(hex, a) {
    const n = parseInt(String(hex).slice(1), 16);
    return `rgba(${(n >> 16) & 255}, ${(n >> 8) & 255}, ${n & 255}, ${(+a).toFixed(3)})`;
  }
  function edgeShadow(edge, c, textColor) {
    const ring = (d, blur) => [
      [-d, -d], [0, -d], [d, -d], [-d, 0], [d, 0], [-d, d], [0, d], [d, d],
    ].map(([x, y]) => `${x}em ${y}em 0 ${c}`).join(", ") + `, 0 0 ${blur}em ${c}`;
    switch (edge) {
      case "outline":       return ring(0.045, 0.12);
      case "outline-thick": return ring(0.08, 0.18);
      case "shadow":        return `0.06em 0.08em 0.1em ${c}, 0 0 0.3em ${rgba(c, 0.55)}`;
      case "raised":        return `0.04em 0.04em 0 ${c}, 0.08em 0.08em 0 ${c}, 0.1em 0.12em 0.08em ${rgba(c, 0.6)}`;
      case "depressed":     return `-0.05em -0.05em 0 ${c}, 0.04em 0.04em 0 ${rgba("#ffffff", 0.35)}`;
      case "glow":          return `0 0 0.06em ${c}, 0 0 0.14em ${c}, 0 0 0.45em ${rgba(textColor, 0.75)}`;
      default:              return "none";
    }
  }
  function reducedMotion() {
    try {
      return window.matchMedia("(prefers-reduced-motion: reduce)").matches
        || document.body.classList.contains("no-animations")
        || document.documentElement.classList.contains("cv-reduce-motion");
    } catch (_) { return false; }
  }
  /* Applique les réglages au calque (overlay) des sous-titres. Conserve les classes
     d'état que le lecteur pose lui-même (hidden, is-preview…). */
  const OWNED = /^(pos-|al-|sub-|dyn-|sound-|spk-|nital)/;
  function applyStyle(ovl, s) {
    if (!ovl) return;
    s = s || get();
    const it = INTENSITY[s.dynIntensity] || INTENSITY.normal;
    [...ovl.classList].forEach(c => { if (OWNED.test(c)) ovl.classList.remove(c); });
    ovl.classList.add(
      "pos-" + s.pos, "al-" + s.align, "sub-bgs-" + s.bgStyle,
      "sound-" + s.sound,
      s.dyn === "on" ? "dyn-on" : "dyn-off",
      s.speakers === "on" ? "spk-on" : "spk-off");
    if (s.dyn === "on" && s.dynAnim === "on" && !reducedMotion()) ovl.classList.add("dyn-anim");
    ovl.classList.add("sub-motion-" + s.animStyle);
    if (s.songMotion === "on") ovl.classList.add("sub-song-motion");
    if (s.caps === "on") ovl.classList.add("sub-caps");
    if (s.font === "smallcaps") ovl.classList.add("sub-smallcaps");
    if (s.italics === "off") ovl.classList.add("nital");
    const st = ovl.style;
    st.setProperty("--pl-sub-k", (0.055 * s.scale / 100).toFixed(4));
    st.setProperty("--sub-font", FONTS[s.font] || FONTS.default);
    st.setProperty("--sub-weight", String(WEIGHT[s.weight] || 600));
    st.setProperty("--sub-lh", String(LINE_H[s.lineHeight] || 1.3));
    st.setProperty("--sub-maxw", WIDTH[s.width] || WIDTH.normal);
    st.setProperty("--sub-color", rgba(s.color, s.textOpacity / 100));
    st.setProperty("--sub-edge", edgeShadow(s.edge, s.edgeColor, s.color));
    st.setProperty("--sub-bg", rgba(s.bgColor, s.bgOpacity / 100));
    st.setProperty("--sub-radius", s.bgRadius === "on" ? "0.18em" : "0");
    st.setProperty("--sub-voff", `calc(var(--pl-vid-h) * ${(s.vOffset / 100).toFixed(3)})`);
    st.setProperty("--sub-k-shout", String(it.shout));
    st.setProperty("--sub-k-exclaim", String(it.exclaim));
    st.setProperty("--sub-k-whisper", String(it.whisper));
    st.setProperty("--sub-o-whisper", String(it.whisperO));
    st.setProperty("--sub-w-shout", String(it.shoutW));
    st.setProperty("--sub-anim-time", s.animDuration + "ms");
  }

  /* ── Lecture d'un fichier VTT / SRT ─────────────────────────────────── */
  function parseTime(s) {
    const p = String(s).trim().replace(",", ".").split(":");
    if (p.length === 3) return (+p[0]) * 3600 + (+p[1]) * 60 + parseFloat(p[2]);
    if (p.length === 2) return (+p[0]) * 60 + parseFloat(p[1]);
    return parseFloat(p[0]) || 0;
  }
  function parse(text) {
    const cues = [];
    const lines = String(text || "").replace(/^﻿/, "").replace(/\r\n?/g, "\n").split("\n");
    for (let i = 0; i < lines.length; i++) {
      const ln = lines[i];
      const a = ln.indexOf("-->");
      if (a < 0) continue;
      const start = parseTime(ln.slice(0, a));
      const end = parseTime(ln.slice(a + 3).trim().split(/\s/)[0]);
      i++;
      const tl = [];
      while (i < lines.length && lines[i].trim() !== "") { tl.push(lines[i]); i++; }
      if (!(end > start) || !tl.length) continue;
      // Codes de positionnement ASS ({\an8}…) : retirés
      const raw = tl.join("\n").replace(/\{\\[^}]*\}/g, "");
      cues.push({ start, end, raw, text: cleanText(raw) });
    }
    cues.sort((x, y) => x.start - y.start);
    return cues;
  }

  /* ── Balises : <i> <b> <u> gardées, <v Nom> = personnage, le reste ignoré ── */
  const ENT = { amp: "&", lt: "<", gt: ">", nbsp: " ", quot: '"', apos: "'", lrm: "", rlm: "" };
  const decode = s => s.replace(/&(#x?[0-9a-f]+|[a-z]+);/gi, (m, e) => {
    if (e[0] === "#") { const n = e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10); return Number.isInteger(n) && n >= 0 && n <= 0x10ffff ? String.fromCodePoint(n) : m; }
    const k = e.toLowerCase(); return k in ENT ? ENT[k] : m;
  });
  function tokenize(raw) {
    const out = [];
    const rx = /<[^>]*>/g;
    let i = 0, m;
    while ((m = rx.exec(raw))) {
      if (m.index > i) out.push({ t: "text", v: decode(raw.slice(i, m.index)) });
      const tag = m[0];
      const mm = /^<(\/?)([a-z]+)(?:\.[\w.-]+)?(?:\s+([^>]*))?>$/i.exec(tag);
      if (mm) {
        const name = mm[2].toLowerCase();
        if (name === "i" || name === "b" || name === "u") out.push({ t: mm[1] ? "close" : "open", n: name });
        else if (name === "v" && !mm[1] && mm[3]) out.push({ t: "voice", v: mm[3].trim() });
      }
      i = m.index + tag.length;
    }
    if (i < raw.length) out.push({ t: "text", v: decode(raw.slice(i)) });
    return out;
  }
  function cleanText(raw) { return tokenize(raw).filter(t => t.t === "text").map(t => t.v).join(""); }

  /* ── Analyse d'une ligne (spec §2) ──────────────────────────────────── */
  // Ligne faite UNIQUEMENT de descriptions (« [Rires] [Applaudissements] » compris)
  const RX_SOUND = /^(?:(?:\[[^\]]{1,80}\]|\([^)]{1,80}\)|\*[^*]{1,80}\*)\s*)+$/;
  const RX_TAG = /^(\[[^\]]{1,40}\]|\([^)]{1,40}\))\s*/;
  const RX_SPK = /^([A-ZÀ-ÖØ-Þ][A-ZÀ-ÖØ-Þ'’. -]{1,24})\s*:(?=\s|\[|\()\s*/;
  // Mots complets des étiquettes (minuscules, sans accents), avec leurs flexions :
  // « criant » compte, « critique » / « cristal » ne désignent pas un cri.
  const RX_WHISPER = /\b(?:chuchot(?:e|es|ent|ant|ante|ants|antes|ement|ements|er)?|murmur(?:e|es|ent|ant|ante|ants|antes|ement|ements|er|s|ed|ing)?|(?:a )?voix basse|tout bas|doucement|whisper(?:s|ed|ing)?|quietly|softly|under (?:\w+ )?breath|sotto voce)\b/;
  const RX_SHOUT = /\b(?:cri(?:s|e|es|ent|er|ant|ante|ants|antes)?|hurl(?:e|es|ent|er|ant|ante|ants|antes|ement|ements)?|s'ecri(?:e|er|ant)|s'exclam(?:e|ant)|(?:a )?voix forte|shout(?:s|ed|ing)?|yell(?:s|ed|ing)?|scream(?:s|ed|ing)?|exclaim(?:s|ed|ing)?)\b/;
  const fold = s => s.toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, "").replace(/[’`]/g, "'");
  function letterStats(s) {
    const L = s.match(/\p{L}/gu) || [], U = s.match(/\p{Lu}/gu) || [];
    return { letters: L.length, upper: U.length };
  }
  function isCapsLine(s) {
    const { letters, upper } = letterStats(s);
    if (letters >= 4) return upper / letters >= 0.8;
    return letters >= 2 && upper === letters && /!/.test(s);
  }
  function analyzeLine(clean, capsOK, voiceName) {
    const s0 = clean;
    let i = 0;
    while (i < s0.length && /\s/.test(s0[i])) i++;
    let dash = "";
    const md = /^[-–—]\s*/.exec(s0.slice(i));
    if (md) { dash = s0[i]; i += md[0].length; }
    let speaker = voiceName || "";
    const ms = RX_SPK.exec(s0.slice(i));
    if (ms && ms[1].trim().split(/\s+/).length <= 3 && /\p{L}/u.test(ms[1])) { speaker = ms[1].trim(); i += ms[0].length; }
    const rest = s0.slice(i).trim();
    let kind = "normal", tag = "";
    if (RX_SOUND.test(rest)) kind = "sound";
    else {
      let body = rest;
      const tags = [];
      for (;;) {
        const mt = RX_TAG.exec(s0.slice(i));
        if (!mt || !s0.slice(i + mt[0].length).trim()) break;
        tags.push(mt[1]); i += mt[0].length; body = s0.slice(i).trim();
      }
      tag = tags.join(" ");
      const ft = tag ? fold(tag) : "";
      if (/[♪♫]/.test(body) || /^#|#$/.test(body)) kind = "song";
      else if (ft && RX_WHISPER.test(ft)) kind = "whisper";
      else if ((ft && RX_SHOUT.test(ft) && !/\b(?:sans|without|not)\s+(?:crier|hurler|shout\w*|scream\w*)\b/.test(ft)) || (capsOK && isCapsLine(body)) || /!\s*!|\?\s*!|!\s*\?/.test(body)) kind = "shout";
      else if (/!\s*[»"”’')]*\s*$/.test(body)) kind = "exclaim";
    }
    return { kind, dash, speaker, tag, skip: i };
  }

  /* Prépare une piste : analyse de chaque ligne, garde-fou « fichier tout en
     majuscules » (spec §2), identifiants stables. */
  function prepare(cues, options) {
    const previous = new Map(((options && options.previous) || []).map(c => [c.id, c]));
    let n4 = 0, caps = 0;
    cues.forEach(c => c.raw.split("\n").forEach(l => {
      const clean = cleanText(l), info = analyzeLine(clean, false, "");
      const t = clean.slice(info.skip);
      const { letters, upper } = letterStats(t);
      if (letters >= 4) { n4++; if (upper / letters >= 0.8) caps++; }
    }));
    const capsOK = typeof options?.capsOK === "boolean" ? options.capsOK : !(n4 >= 6 && caps >= n4 * 0.8);
    cues.forEach((c, idx) => {
      let hash = 0x811c9dc5;
      for (const char of c.raw) hash = Math.imul(hash ^ char.codePointAt(0), 0x01000193) >>> 0;
      c.id = "q" + Math.round((c.start || 0) * 1000) + "_" + hash.toString(36);
      const old = previous.get(c.id);
      // A growing partial file must not restyle a line already on screen.
      if (old && old.raw === c.raw && old.lines) { c.lines = old.lines; return; }
      c.lines = c.raw.split("\n").map(rawLine => {
        const toks = tokenize(rawLine);
        const voice = (toks.find(t => t.t === "voice") || {}).v || "";
        const clean = toks.filter(t => t.t === "text").map(t => t.v).join("");
        const info = analyzeLine(clean, capsOK, voice);
        return { toks, clean, ...info, signature: JSON.stringify([toks, info]) };
      }).filter(l => l.clean.trim() || l.speaker);
    });
    cues.capsOK = capsOK;
    return cues;
  }

  /* ── Rendu ──────────────────────────────────────────────────────────── */
  /* Teinte d'un personnage : FNV-1a 32 bits sur les codes UTF-16 du nom en MAJUSCULES,
     modulo 6 — même calcul et même palette que l'APK (un personnage garde sa couleur sur
     le PC et sur la TV). « h × 31 + c » ne marchait pas : 31 ≡ 1 modulo 6. */
  const SPK_N = 6;
  function spkIndex(name) {
    let h = 0x811c9dc5;
    const up = String(name).trim().toUpperCase();
    for (let i = 0; i < up.length; i++) h = Math.imul(h ^ up.charCodeAt(i), 0x01000193) >>> 0;
    return (h % SPK_N) + 1;
  }
  function appendText(parent, text) {
    if (!/[♪♫]/.test(text)) { parent.appendChild(document.createTextNode(text)); return; }
    text.split(/([♪♫])/).forEach(part => {
      if (!part) return;
      if (part === "♪" || part === "♫") { const n = document.createElement("span"); n.className = "sub-note"; n.textContent = part; parent.appendChild(n); }
      else parent.appendChild(document.createTextNode(part));
    });
  }
  // Fragment des jetons, les `skip` premiers caractères (tiret, nom, étiquette) omis.
  function fragment(toks, skip) {
    const root = document.createDocumentFragment();
    const stack = [root];
    let left = skip;
    toks.forEach(t => {
      const cur = stack[stack.length - 1];
      if (t.t === "text") {
        let v = t.v;
        if (left > 0) { const cut = Math.min(left, v.length); v = v.slice(cut); left -= cut; if (!v) return; if (left === 0) v = v.replace(/^\s+/, ""); }
        if (v) appendText(cur, v);
      } else if (t.t === "open") {
        const el = document.createElement(t.n);
        cur.appendChild(el);
        stack.push(el);
      } else if (t.t === "close") {
        for (let k = stack.length - 1; k > 0; k--) {
          if (stack[k].tagName.toLowerCase() === t.n) { stack.length = k; break; }
        }
      }
    });
    return root;
  }
  function buildLine(ln, s) {
    const el = document.createElement("span");
    el.className = "sub-line k-" + ln.kind;
    const inner = document.createElement("span");
    inner.className = "sub-l";
    if (ln.dash) inner.appendChild(document.createTextNode(ln.dash + " "));
    if (ln.speaker) {
      if (s.speakers === "on") {
        const sp = document.createElement("span");
        sp.className = "sub-spk";
        sp.style.setProperty("--spk-c", `var(--cv-sub-spk-${spkIndex(ln.speaker)})`);
        sp.textContent = ln.speaker;
        inner.appendChild(sp);
        inner.appendChild(document.createTextNode(" "));
      } else inner.appendChild(document.createTextNode(ln.speaker + " : "));
    }
    if (ln.tag && s.sound !== "hide") {
      const tg = document.createElement("span");
      tg.className = "sub-tag";
      tg.textContent = ln.tag;
      inner.appendChild(tg);
      inner.appendChild(document.createTextNode(" "));
    }
    inner.appendChild(fragment(ln.toks, ln.skip));
    el.appendChild(inner);
    return el;
  }
  /* Affiche les répliques actives dans `textEl` (div .player-sub-text). Les lignes
     déjà à l'écran sont gardées telles quelles ; seules les nouvelles s'animent.
     Renvoie true si quelque chose est affiché. */
  function render(textEl, active, s, opts) {
    if (!textEl) return false;
    const preview = !!(opts && opts.preview);   // aperçu : ne touche pas à l'analyse de la voix
    s = s || get();
    const map = textEl._cvLines || (textEl._cvLines = new Map());
    const want = [];
    (active || []).forEach(c => (c.lines || []).forEach((ln, i) => {
      if (ln.kind === "sound" && s.sound === "hide") return;
      want.push([c.id + ":" + i, c, ln]);
    }));
    const keep = new Set(want.map(w => w[0]));
    map.forEach((el, k) => { if (!keep.has(k)) { el.remove(); map.delete(k); } });
    let prev = null;
    want.forEach(([k, c, ln]) => {
      let el = map.get(k);
      const signature = JSON.stringify([ln.signature || ln.clean, ln.kind, s.speakers, s.sound === "hide"]);
      if (!el || el._cvRenderKey !== signature) {
        const fresh = !el;
        if (el) el.remove();
        el = buildLine(ln, s);
        // Texte du fichier de sous-titres : jamais traduit par l'interface (anglais).
        if (!preview) el.setAttribute("data-no-tr", "");
        el._cvRenderKey = signature;
        el.dataset.cue = String(c.id);
        el._cvCueStart = c.start;
        const clock = Number.isFinite(opts?.time) ? opts.time : c.start;
        el.style.setProperty("--sub-enter-ms", Math.max(1, Math.min(s.animDuration, (c.end - clock) * 450)) + "ms");
        // Seeking into an existing line shows the complete text immediately.
        if (fresh && clock - c.start < .15 && s.dyn === "on" && s.dynAnim === "on" && !reducedMotion()) el.classList.add("is-new");
        el.addEventListener("animationend", ev => { if (!ev.animationName.includes("sway")) el.classList.remove("is-new", "v-anim"); });
        map.set(k, el);
        const v = !preview && s.dynSource === "voice" && (ln.kind === "normal" || ln.kind === "exclaim") ? voice.verdict(c.id) : null;
        if (v) el.classList.add("v-" + v);
      }
      const next = prev ? prev.nextSibling : textEl.firstChild;
      if (next !== el) textEl.insertBefore(el, next);
      prev = el;
    });
    const shown = want.length > 0;
    if (!preview) voice.sync(shown ? [...new Set(want.map(w => w[1].id))] : [], textEl, s);
    return shown;
  }
  /* Oublie les lignes affichées (changement de réglages ou de piste) : le prochain
     rendu reconstruit tout. */
  function clear(textEl) {
    if (!textEl) return;
    if (textEl._cvLines) textEl._cvLines.clear();
    textEl.textContent = "";
  }

  // Called at cue boundaries and media state changes, never on every video frame.
  function syncAnimations(textEl, state) {
    if (!textEl?.getAnimations) return;
    for (const anim of textEl.getAnimations({ subtree: true })) {
      if (!String(anim.animationName || "").startsWith("cv-sub-")) continue;
      const line = anim.effect?.target?.closest('.sub-line');
      if (!line || !Number.isFinite(line._cvCueStart)) continue;
      if (Number.isFinite(state.time)) anim.currentTime = Math.max(0, (state.time - line._cvCueStart) * 1000);
      anim.playbackRate = Math.max(.1, Number(state.rate) || 1);
      if (state.paused) anim.pause(); else if (anim.playState !== "finished") anim.play();
    }
  }

  /* ── Voix (spec §5) ─────────────────────────────────────────────────── */
  const voice = (() => {
    let vid=null,ctx=null,stream=null,src=null,chain=null,an=null,rawAnalyser=null,buf=null,spectrum=null;
    let timer=0,broken=false,enabled=false,host=null,smooth=null,lastTime=null;
    const history=[],cues=new Map();
    const supported=()=>!broken&&!!vid&&typeof vid.captureStream==="function"&&!/firefox/i.test(navigator.userAgent);
    function rebuildSource(){
      try{src?.disconnect();}catch(_){}src=null;
      if(!stream||!ctx)return;
      const track=stream.getAudioTracks().find(t=>t.readyState==='live');
      if(!track){pause();return;}
      try{
        src=ctx.createMediaStreamSource(new MediaStream([track]));src.connect(chain);src.connect(rawAnalyser);
        if(enabled&&vid&&!vid.paused&&!timer)timer=setInterval(tick,50);
      }catch(_){src=null;pause();}
    }
    function ensure(){
      if(!supported())return false;
      try{
        if(!ctx){
          const AC=window.AudioContext||window.webkitAudioContext;ctx=new AC({latencyHint:'interactive'});
          const hp=ctx.createBiquadFilter(),lp=ctx.createBiquadFilter();hp.type='highpass';hp.frequency.value=150;lp.type='lowpass';lp.frequency.value=3800;
          an=ctx.createAnalyser();an.fftSize=2048;an.smoothingTimeConstant=0;hp.connect(lp);lp.connect(an);chain=hp;
          rawAnalyser=ctx.createAnalyser();rawAnalyser.fftSize=1024;rawAnalyser.smoothingTimeConstant=.4;
          buf=new Float32Array(an.fftSize);spectrum=new Float32Array(rawAnalyser.frequencyBinCount);
          // Neither analysis branch is connected to the speakers.
        }
        if(ctx.state==='suspended')ctx.resume().catch(()=>{});
        if(!stream){stream=vid.captureStream();stream.addEventListener('addtrack',rebuildSource);stream.addEventListener('removetrack',rebuildSource);}
        if(!src)rebuildSource();return !!src;
      }catch(_){broken=true;return false;}
    }
    function strip(){host?.querySelectorAll('.v-shout,.v-whisper').forEach(el=>el.classList.remove('v-shout','v-whisper','v-anim'));}
    function resetLevel(){
      history.length=0;smooth=null;lastTime=null;
      cues.forEach(st=>{st.hotSince=null;st.hot=0;st.verdict=null;});strip();
    }
    function measure(){
      an.getFloatTimeDomainData(buf);rawAnalyser.getFloatFrequencyData(spectrum);
      let sum=0,peak=0,all=0,speech=0;
      for(const value of buf){sum+=value*value;peak=Math.max(peak,Math.abs(value));}
      const rms=Math.sqrt(sum/buf.length),bin=ctx.sampleRate/rawAnalyser.fftSize;
      for(let i=0;i<spectrum.length;i++){
        const hz=i*bin;if(hz<70||hz>8000)continue;
        const energy=Number.isFinite(spectrum[i])?10**(spectrum[i]/10):0;
        all+=energy;if(hz>=180&&hz<=3500)speech+=energy;
      }
      return {db:20*Math.log10(rms+1e-9),ratio:all>0?speech/all:0,crest:rms>0?peak/rms:Infinity};
    }
    function mark(id){
      host?.querySelectorAll('.sub-line').forEach(el=>{
        if(el.dataset.cue!==String(id)||!el.matches('.k-normal,.k-exclaim'))return;
        el.classList.remove('v-whisper');el.classList.add('v-shout');
      });
    }
    function tick(){
      if(!enabled||!vid||vid.paused||vid.seeking||!src)return;
      const ct=Number(vid.currentTime);if(!Number.isFinite(ct))return;
      if(lastTime!==null&&(ct<lastTime-.08||ct-lastTime>.5))resetLevel();
      lastTime=ct;
      const sample=measure();smooth=smooth===null?sample.db:smooth+(sample.db-smooth)*.45;
      const voiced=sample.db>-56&&sample.ratio>=.6&&sample.crest<12;
      const sorted=history.slice().sort((a,b)=>a-b),base=sorted.length?sorted[Math.floor(sorted.length*.5)]:null;
      const calibrated=history.length>=12;
      const loud=voiced&&calibrated&&smooth-base>=9;
      cues.forEach((st,id)=>{
        if(st.verdict)return;
        if(!loud){st.hot=0;st.hotSince=null;return;}
        st.hot++;if(st.hotSince===null)st.hotSince=ct;
        if(st.hot>=3&&ct-st.hotSince>=.15){st.verdict='shout';mark(id);}
      });
      if(voiced){history.push(base===null?sample.db:Math.min(sample.db,base+3));if(history.length>160)history.shift();}
    }
    function pause(){clearInterval(timer);timer=0;}
    function play(){if(enabled&&vid&&!vid.paused&&ensure()&&!timer)timer=setInterval(tick,50);}
    return {
      attach(v){
        if(v===vid)return;
        if(vid){for(const e of ['play','playing'])vid.removeEventListener(e,play);for(const e of ['pause','ended'])vid.removeEventListener(e,pause);for(const e of ['seeking','emptied'])vid.removeEventListener(e,resetLevel);}
        pause();try{src?.disconnect();}catch(_){}enabled=false;cues.clear();vid=v;stream=null;src=null;broken=false;resetLevel();
        if(vid){for(const e of ['play','playing'])vid.addEventListener(e,play);for(const e of ['pause','ended'])vid.addEventListener(e,pause);for(const e of ['seeking','emptied'])vid.addEventListener(e,resetLevel);}
      },
      supported(){return !!vid&&typeof vid.captureStream==='function'&&!/firefox/i.test(navigator.userAgent);},
      verdict(id){return cues.get(id)?.verdict||null;},
      sync(ids,textEl,s){
        host=textEl;enabled=s.dyn==='on'&&s.dynSource==='voice';
        const want=new Set(ids);cues.forEach((_,id)=>{if(!want.has(id))cues.delete(id);});
        if(!enabled){pause();cues.clear();strip();return;}
        ids.forEach(id=>{if(!cues.has(id))cues.set(id,{hotSince:null,hot:0,verdict:null});});
        play();
      },
      stop(){enabled=false;pause();cues.clear();strip();},
      resetLevel,
    };
  })();

  window.CvSubs = { KEY, DEF, CHOICES, get, set, reset, applyStyle, parse, prepare, render, clear, syncAnimations, voice, analyzeLine, cleanText, reducedMotion };
})();
