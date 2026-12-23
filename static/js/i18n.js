'use strict';
/* CinéVault · langue de l'interface (français / anglais).

   Choix de la langue : ?lang=fr|en (gardé) > choix gardé (localStorage « cv_lang ») >
   première langue du navigateur (« fr… » → français, sinon anglais).

   Traduction : le TEXTE FRANÇAIS est la clé.
     tr('Reprendre')                         → « Resume » en anglais
     tr('{n} épisodes restants', { n: 3 })   → gabarits {x}
     trn(n, '{n} film', '{n} films')         → pluriel (fr : 0-1 singulier ; en : 1 seulement)
   Les dictionnaires anglais sont dans static/js/i18n/en-*.js : cvI18n.add({ 'fr': 'en' }).

   Traducteur du DOM (anglais seulement) : chaque nœud texte dont le contenu (sans les
   espaces autour) est une clé connue est remplacé, ainsi que les attributs placeholder,
   title, aria-label, alt, data-tooltip, data-tip, aria-description et la valeur des boutons
   <input type=button|submit>. Les motifs (cvI18n.addPatterns) couvrent les textes avec
   chiffres. À exclure : translate="no", data-no-tr ou classe « notranslate »
   (titres TMDB, noms de fichiers, chaînes…).

   En français, rien n'est observé ni modifié : le site est exactement comme avant.

   L'en-tête X-CV-Lang (fr|en) part avec chaque fetch vers le même serveur ; le cookie
   cv_lang sert de repli (EventSource, images, flux). */
(function () {
  var KEY = 'cv_lang';
  var lang = 'fr';
  var explicit = '';
  try {
    var q = new URLSearchParams(location.search).get('lang');
    if (q === 'fr' || q === 'en') localStorage.setItem(KEY, q);
    explicit = localStorage.getItem(KEY) || '';
  } catch (e) {}
  if (explicit === 'fr' || explicit === 'en') {
    lang = explicit;
  } else {
    var nav = 'fr';
    try { nav = (navigator.languages && navigator.languages[0]) || navigator.language || 'fr'; } catch (e) {}
    lang = /^fr/i.test(nav) ? 'fr' : 'en';
    explicit = '';
  }
  var isEn = lang === 'en';
  var root = document.documentElement;
  root.setAttribute('lang', lang);
  root.setAttribute('data-lang', lang);
  try { document.cookie = 'cv_lang=' + lang + '; path=/; max-age=31536000; SameSite=Lax'; } catch (e) {}

  var EN = Object.create(null);
  var PATTERNS = [];
  var missing = new Set();

  function fill(s, vars) {
    if (!vars) return s;
    return String(s).replace(/\{(\w+)\}/g, function (m, k) {
      return Object.prototype.hasOwnProperty.call(vars, k) && vars[k] != null ? String(vars[k]) : m;
    });
  }

  function tr(fr, vars) {
    if (fr == null) return '';
    var key = String(fr);
    var s = key;
    if (isEn) {
      var hit = EN[key];
      if (hit != null) s = hit;
      else if (key && /[A-Za-zÀ-ÿ]/.test(key)) missing.add(key);
    }
    return fill(s, vars);
  }

  function trn(n, one, many, vars) {
    var num = Number(n) || 0;
    var singular = isEn ? num === 1 : Math.abs(num) < 2;
    var v = { n: n };
    if (vars) for (var k in vars) v[k] = vars[k];
    return tr(singular ? one : many, v);
  }

  // Locale pour toLocaleDateString / Intl : « fr-FR » (ou celle donnée) en français.
  function loc(frTag) { return isEn ? 'en-US' : (frTag || 'fr-FR'); }

  function add(dict) {
    if (!dict || !isEn) return;
    for (var k in dict) if (Object.prototype.hasOwnProperty.call(dict, k)) EN[k] = dict[k];
    if (started) schedule(document.documentElement);
  }

  // Motifs : [RegExp ancrée, remplacement (chaîne $1 ou fonction)] ; indice facultatif
  // (sous-chaîne testée avant la RegExp, pour aller vite).
  function addPatterns(list) {
    if (!list || !isEn) return;
    for (var i = 0; i < list.length; i++) {
      var p = list[i];
      if (Array.isArray(p)) PATTERNS.push({ re: p[0], to: p[1], hint: p[2] || '' });
      else if (p && p.re) PATTERNS.push({ re: p.re, to: p.to, hint: p.hint || '' });
    }
  }

  // Texte traduit, ou null. Garde les espaces autour.
  function translateText(raw) {
    if (!raw) return null;
    var t = raw.trim();
    if (!t || t.length > 600) return null;
    var hit = EN[t];
    if (hit == null && t.indexOf(' ') >= 0) hit = EN[t.replace(/ /g, ' ')];
    if (hit == null) {
      for (var i = 0; i < PATTERNS.length; i++) {
        var p = PATTERNS[i];
        if (p.hint && t.indexOf(p.hint) < 0) continue;
        p.re.lastIndex = 0;
        if (p.re.test(t)) {
          p.re.lastIndex = 0;
          hit = t.replace(p.re, p.to);
          break;
        }
      }
    }
    if (hit == null || hit === t) return null;
    if (t === raw) return hit;
    var lead = raw.slice(0, raw.indexOf(t));
    var trail = raw.slice(raw.indexOf(t) + t.length);
    return lead + hit + trail;
  }

  var ATTRS = ['placeholder', 'title', 'aria-label', 'alt', 'data-tooltip', 'data-tip', 'aria-description', 'aria-roledescription'];
  var SKIP_TAGS = { SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, TEXTAREA: 1, CODE: 1, PRE: 1, TEMPLATE: 1 };
  var SKIP_SEL = '[translate="no"],[data-no-tr],.notranslate,[contenteditable="true"]';
  var done = new WeakMap();   // nœud texte → valeur que NOUS avons posée (évite de boucler)

  function skipped(el) {
    if (!el || el.nodeType !== 1) return false;
    if (SKIP_TAGS[el.tagName]) return true;
    return !!(el.closest && el.closest(SKIP_SEL));
  }

  function doText(node) {
    var v = node.nodeValue;
    if (!v || done.get(node) === v) return;
    var parent = node.parentNode;
    if (!parent || skipped(parent)) return;
    var out = translateText(v);
    if (out != null) { done.set(node, out); node.nodeValue = out; }
  }

  function doAttrs(el) {
    for (var i = 0; i < ATTRS.length; i++) {
      var a = ATTRS[i];
      var v = el.getAttribute(a);
      if (!v) continue;
      var out = translateText(v);
      if (out != null) el.setAttribute(a, out);
    }
    if (el.tagName === 'INPUT') {
      var ty = (el.getAttribute('type') || '').toLowerCase();
      if (ty === 'button' || ty === 'submit' || ty === 'reset') {
        var val = el.getAttribute('value');
        var o = val && translateText(val);
        if (o != null) { el.setAttribute('value', o); el.value = o; }
      }
    }
  }

  function walk(node) {
    if (!node) return;
    if (node.nodeType === 3) { doText(node); return; }
    if (node.nodeType !== 1 && node.nodeType !== 9 && node.nodeType !== 11) return;
    if (node.nodeType === 1) {
      if (skipped(node)) return;
      doAttrs(node);
    }
    var tw = document.createTreeWalker(node, 5 /* SHOW_ELEMENT | SHOW_TEXT */, {
      acceptNode: function (n) {
        if (n.nodeType === 1) return (SKIP_TAGS[n.tagName] || (n.matches && n.matches(SKIP_SEL))) ? 2 /* REJECT */ : 1;
        return 1;
      }
    });
    var n;
    while ((n = tw.nextNode())) {
      if (n.nodeType === 3) doText(n);
      else doAttrs(n);
    }
  }

  // Lot : les ajouts d'une même tâche sont traités ensemble, avant le prochain dessin.
  var pending = new Set();
  var scheduled = false;
  function flush() {
    scheduled = false;
    var list = Array.from(pending);
    pending.clear();
    for (var i = 0; i < list.length; i++) {
      var n = list[i];
      if (n.isConnected === false) continue;
      walk(n);
    }
    if (document.title) {
      var tt = translateText(document.title);
      if (tt != null) document.title = tt;
    }
  }
  function schedule(n) {
    pending.add(n);
    if (!scheduled) { scheduled = true; (window.queueMicrotask || function (f) { Promise.resolve().then(f); })(flush); }
  }

  var started = false;
  function start() {
    if (started || !isEn) return;
    started = true;
    var mo = new MutationObserver(function (records) {
      for (var i = 0; i < records.length; i++) {
        var r = records[i];
        if (r.type === 'childList') {
          for (var j = 0; j < r.addedNodes.length; j++) {
            var a = r.addedNodes[j];
            if (a.nodeType === 3) doText(a); else schedule(a);
          }
        } else if (r.type === 'characterData') {
          doText(r.target);
        } else if (r.type === 'attributes') {
          var el = r.target;
          if (!skipped(el)) doAttrs(el);
        }
      }
    });
    mo.observe(root, {
      childList: true, subtree: true, characterData: true,
      attributes: true, attributeFilter: ATTRS.concat(['value'])
    });
    schedule(root);
    document.addEventListener('DOMContentLoaded', function () { schedule(document.documentElement); });
  }

  // Changer de langue : on garde le choix et on recharge (tout se redessine proprement).
  function setLang(l) {
    var v = (l === 'fr' || l === 'en') ? l : '';
    try { if (v) localStorage.setItem(KEY, v); else localStorage.removeItem(KEY); } catch (e) {}
    try { window.cinevaultDesktop && window.cinevaultDesktop.setLanguage && window.cinevaultDesktop.setLanguage(v || lang); } catch (e) {}
    location.reload();
  }

  // Vérification : textes visibles qui ont l'air français (hors zones exclues).
  function audit(rootEl) {
    var out = new Map();
    var FR = /[éèêàâçôûùîœÉÈÀ]|\b(le|la|les|des|du|une|un|et|pour|dans|sur|avec|aucun|aucune|tous|toutes|ton|ta|tes|votre|vos|est|pas|plus|à)\b/i;
    var tw = document.createTreeWalker(rootEl || document.body, 4, null);
    var n;
    while ((n = tw.nextNode())) {
      var t = (n.nodeValue || '').trim();
      if (!t || t.length < 2 || !/[A-Za-zÀ-ÿ]/.test(t)) continue;
      var p = n.parentElement;
      if (!p || skipped(p)) continue;
      if (!(p.offsetWidth || p.offsetHeight || p.getClientRects().length)) continue;
      if (FR.test(t)) out.set(t, (out.get(t) || 0) + 1);
    }
    var attrs = document.querySelectorAll('[placeholder],[title],[aria-label]');
    for (var i = 0; i < attrs.length; i++) {
      var el = attrs[i];
      if (skipped(el)) continue;
      ['placeholder', 'title', 'aria-label'].forEach(function (a) {
        var v = el.getAttribute(a);
        if (v && FR.test(v)) out.set('@' + a + ': ' + v, (out.get('@' + a + ': ' + v) || 0) + 1);
      });
    }
    return Array.from(out.keys());
  }

  window.cvI18n = {
    lang: lang,
    isEn: isEn,
    pref: explicit,          // '' = langue du navigateur
    tr: tr,
    trn: trn,
    loc: loc,
    add: add,
    addPatterns: addPatterns,
    translateText: function (s) { var o = translateText(s); return o == null ? s : o; },
    translateTree: function (n) { if (isEn) walk(n || document.documentElement); },
    setLang: setLang,
    missing: missing,
    audit: audit,
    dict: EN
  };
  window.tr = tr;
  window.trn = trn;
  window.cvTr = tr;

  // Toutes les requêtes vers ce serveur portent la langue (X-CV-Lang).
  try {
    var nativeFetch = window.fetch;
    if (nativeFetch) {
      window.fetch = function (input, init) {
        try {
          var url = typeof input === 'string' ? input : (input && input.url) || String(input);
          var same = !/^[a-z][a-z0-9+.-]*:/i.test(url) || url.indexOf(location.origin + '/') === 0;
          if (same) {
            if (input instanceof Request && !init) {
              if (!input.headers.has('X-CV-Lang')) {
                var h0 = new Headers(input.headers);
                h0.set('X-CV-Lang', lang);
                input = new Request(input, { headers: h0 });
              }
            } else {
              init = Object.assign({}, init || {});
              var h = new Headers(init.headers || (input instanceof Request ? input.headers : undefined));
              if (!h.has('X-CV-Lang')) h.set('X-CV-Lang', lang);
              init.headers = h;
            }
          }
        } catch (e) {}
        return nativeFetch.call(this, input, init);
      };
    }
  } catch (e) {}

  // Lecteur PC (Electron) : ses menus et fenêtres suivent la langue du site.
  try { window.cinevaultDesktop && window.cinevaultDesktop.setLanguage && window.cinevaultDesktop.setLanguage(lang); } catch (e) {}

  if (isEn) start();
})();
