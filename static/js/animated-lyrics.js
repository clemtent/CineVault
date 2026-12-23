/* Local CineVault lyrics adapter. Motion uses the licensed upstream Animate/Emphasize engines described in
   ../vendor/spicy-motion/NOTICE.txt. Timing data stays local; no remote script or lyric service is loaded here. */
(function () {
  'use strict';
  const clamp = (value, low, high) => Math.max(low, Math.min(high, value));
  const finite = value => typeof value === 'number' && Number.isFinite(value);
  // Libellés d'interface (anglais via i18n.js) ; copie autonome (APK) sans i18n.js : français.
  const _tr = text => typeof window.tr === 'function' ? window.tr(text) : text;
  function advanceVocalEnvelope(value, target, seconds) {
    const elapsed = clamp(seconds, 0, .064), goal = clamp(target, 0, 1);
    const response = goal > value ? .12 : .32;
    return clamp(value + (goal - value) * (1 - Math.exp(-elapsed / response)), 0, 1);
  }
  function normalize(lines, synced) {
    if (!Array.isArray(lines)) return [];
    const result = [], seen = new Map(), aliases = new Map();
    for (const [sourceIndex, item] of lines.slice(0, 10000).entries()) {
      const text = typeof item === 'string' ? item : item && typeof item.text === 'string' ? item.text : '';
      if (!text.trim()) continue;
      if (synced && (!finite(item.t) || item.t < 0)) continue;
      const line = { text: text.slice(0, 5000), t: synced ? item.t : 0, end: null, words: null, wordSync: false,
        id: typeof item?.id === 'string' ? item.id.slice(0, 160) : 'line-' + sourceIndex,
        role: item?.role === 'background' ? 'background' : 'lead',
        parent: typeof item?.parent === 'string' ? item.parent.slice(0, 160) : null,
        agent: typeof item?.agent === 'string' ? item.agent.slice(0, 100) : null,
        independentVoice: typeof item?.id === 'string' && ['lead', 'background'].includes(item?.role) };
      if (synced && finite(item.end) && item.end > item.t) line.end = item.end;
      if (synced && Array.isArray(item.words) && item.words.length <= 300) {
        const words = []; let cursor = 0, previous = -Infinity;
        for (const word of item.words) {
          const wordText = typeof word?.text === 'string' ? word.text.trim() : '';
          const start = wordText ? line.text.indexOf(wordText, cursor) : -1;
          if (start < 0 || !finite(word.t) || word.t < item.t - .15 || word.t < previous || (word.end != null && (!finite(word.end) || word.end <= word.t))) { words.length = 0; break; }
          words.push({ text: wordText, t: word.t, end: finite(word.end) ? word.end : null, endInferred:!finite(word.end), start, finish: start + wordText.length,
            group: Number.isInteger(word.group) && word.group >= 0 ? word.group : null });
          previous = word.t; cursor = start + wordText.length;
        }
        if (words.length) { line.words = words; line.wordSync = true; if (line.end == null && words[words.length - 1].end != null) line.end = words[words.length - 1].end; }
      }
      if (synced) {
        // An identical cue repeated by a provider is not a second singer. Voice and
        // syllable identities are part of the key, so genuine unison/duets survive.
        const key = JSON.stringify([line.t, line.text.normalize('NFC'), line.role, line.agent, line.parent,
          line.words?.map(word => [word.t, word.end, word.text, word.group]) || null]);
        const previous = seen.get(key);
        if (previous) {
          if (typeof item.id === 'string' && line.id !== previous.id) aliases.set(line.id, previous.id);
          if (finite(line.end)) previous.end = previous.end == null ? line.end : Math.min(previous.end, line.end);
          continue;
        }
        seen.set(key, line);
      }
      result.push(line);
    }
    result.forEach(line => { if (line.parent && aliases.has(line.parent)) line.parent = aliases.get(line.parent); });
    if (synced) result.sort((a, b) => a.t - b.t);
    const nextStarts = [], clocks = new Map();
    for (let i = result.length - 1; i >= 0; i--) {
      const line = result[i], key = JSON.stringify([line.role, line.agent, line.parent]), next = clocks.get(key);
      nextStarts[i] = next && (next.t > line.t ? next.t : next.next);
      clocks.set(key, { t: line.t, next: nextStarts[i] });
    }
    result.forEach((line, i) => {
      // Plain LRC has one current phrase, not overlapping vocal lanes. Bad or
      // provider-inferred ends must not keep its previous phrase illuminated.
      line.independentVoice = line.independentVoice || line.wordSync || !!line.agent || line.role === 'background' || !!line.parent;
      if (line.role === 'lead' && !line.parent && finite(nextStarts[i])) line.end = line.end == null ? nextStarts[i] : Math.min(line.end, nextStarts[i]);
      line.words?.forEach((word, j) => {
      // Real neighbouring timestamps bound missing ends; no word starts are estimated from characters.
      const next = line.words[j + 1]?.t ?? line.end ?? nextStarts[i];
      if (word.end == null && finite(next) && next > word.t) word.end = next;
      });
    });
    return result;
  }
  function arrange(lines) {
    const lead = lines.filter(line => line.role !== 'background'), byId = new Map(lead.map(line => [line.id, line]));
    lead.forEach(line => { line.backgrounds = []; });
    for (const line of lines) {
      if (line.role !== 'background') continue;
      const parent = line.parent && byId.get(line.parent);
      if (parent && parent.backgrounds.length < 32) parent.backgrounds.push(line);
      else { line.backgrounds = []; lead.push(line); }
    }
    lead.sort((a, b) => a.t - b.t);
    const primary = lead.find(line => line.agent)?.agent;
    lead.forEach(line => { line.opposite = !!primary && !!line.agent && line.agent !== primary; });
    return lead;
  }
  function wordGroups(line) {
    const groups = [];
    for (const word of line.words || []) {
      const last = groups[groups.length - 1];
      if (word.group != null && last?.group === word.group && last.finish === word.start) {
        last.fragments.push(word); last.finish = word.finish;
        if (finite(word.end)) last.end = Math.max(last.end || 0, word.end);
      } else groups.push({ ...word, fragments: [word] });
    }
    return groups;
  }
  function reducedAnimatorStore() {
    const fixed = value => ({ Step: () => value, SetGoal: () => {} });
    return { Scale: fixed(1), YOffset: fixed(0), Glow: fixed(0) };
  }
  function mount(container, options = {}) {
    if (!container || typeof container.appendChild !== 'function') throw new TypeError('A lyrics container is required');
    const doc = container.ownerDocument, win = doc.defaultView || window;
    const upstreamMotion = window.CvSpicyMotion;
    let motionClock = 0;
    const softenedSprings = new WeakSet();
    function softenStores() {
      for (const engine of engines()) for (const type of Object.values(engine.registry.Types)) for (const entry of type.Lines) {
        const soften = (store, strength) => {
          for (const key of ['Scale','Glow']) {
            const spring = store?.[key];
            if (!spring || softenedSprings.has(spring)) continue;
            const step = spring.Step.bind(spring);
            spring.Step = (...args) => { const value = step(...args); return key === 'Scale' ? finite(value) ? 1 + clamp(value - 1, -.12, .22) * strength : 1 : finite(value) ? clamp(value,0,1) * .65 : 0; };
            softenedSprings.add(spring);
          }
        };
        for (const word of entry.Syllables?.Lead || []) {
          soften(word.AnimatorStore, .6);
          for (const letter of word.Letters || []) soften(letter.AnimatorStore, .42);
        }
      }
    }
    const originalEngine = window.CvSpicyAnimate && upstreamMotion ? window.CvSpicyAnimate.create({ document: doc, performance: { now: () => motionClock } }) : null;
    let lineFallbackEngine = null;
    const engines = () => [originalEngine, lineFallbackEngine].filter(Boolean);
    if (originalEngine && !doc.getElementById('cv-spicy-animate-style')) {
      const style = doc.createElement('style'); style.id = 'cv-spicy-animate-style'; style.textContent = window.CvSpicyAnimate.css(); doc.head.appendChild(style);
    }
    const motionPreference = win.matchMedia?.('(prefers-reduced-motion: reduce)');
    let respectSystemMotion = options.respectSystemMotion !== false, requestedReduced = !!options.reducedMotion;
    let destroyed = false, lyrics = [], synced = false, playing = false, reduced = requestedReduced || respectSystemMotion && !!motionPreference?.matches;
    let time = 0, offset = 0, anchorTime = 0, anchorClock = 0, levelTarget = 0, level = 0, index = -2;
    let frame = null, following = true, visible = true, from = 0, to = 0, prefix = [0], heights = [], lastGap = false, scrollFrame = null;
    const rows = new Map(), parts = new Map(), backingRows = new Set(), removers = [];
    let glyphCount = 0;
    let paintClock = 0;
    let lastPaintedTime = null, lastPaintedClock = 0, lastPaintedPlaying = false, lastManualScroll = 0, lastViewportCheck = 0, followTimer = null, vocalLevel = 0, vocalClock = 0, vocalResumeAt = 0, seekResets = 0;
    const segmenter = typeof Intl.Segmenter === 'function' ? new Intl.Segmenter(undefined, { granularity: 'grapheme' }) : null;
    const glyphs = text => segmenter ? Array.from(segmenter.segment(text), item => item.segment) : Array.from(text);
    const create = (tag, cls, parent) => { const node = doc.createElement(tag); node.className = cls; if (parent) parent.appendChild(node); return node; };
    const root = create('div', 'cv-al-root', container);
    if (originalEngine) { root.dataset.upstream = 'true'; root.classList.add('SpicyRenderer'); }
    root.dataset.follow = 'true'; root.dataset.playing = 'false'; root.dataset.mode = 'plain'; root.dataset.noAmbient = String(options.ambient === false);
    root.dataset.compact = String(!!options.compact);
    const natural = window.CvLyricNaturalEffects?.mount(root, {semanticEffects:options.semanticEffects,getAnimationsEnabled:options.getAnimationsEnabled});
    const semantic = window.CvLyricWordEffects?.mount(root, {semanticEffects:options.semanticEffects,getAnimationsEnabled:options.getAnimationsEnabled,natural});
    const expression = window.CvLyricExpression?.mount(root, {semanticEffects:options.semanticEffects,getAnimationsEnabled:options.getAnimationsEnabled});
    const ambient = create('div', 'cv-al-ambient', root), coverLight = create('div', 'cv-al-cover-light', ambient); create('div', 'cv-al-glow', ambient);
    const scroller = create('div', 'cv-al-scroller', root); scroller.tabIndex = 0; scroller.setAttribute('role', 'region'); scroller.setAttribute('aria-label', options.label || _tr('Paroles de la musique'));
    if (originalEngine) scroller.classList.add('LyricsContent');
    const lines = create('div', 'cv-al-lines', scroller), topSpacer = create('div', 'cv-al-spacer', lines), bottomSpacer = create('div', 'cv-al-spacer', lines);
    lines.setAttribute('data-no-tr', '');   // texte des chansons : jamais traduit
    if (originalEngine) lines.classList.add('SpicyLyricsScrollContainer');
    const dots = create('div', 'cv-al-dots', root); dots.hidden = true; dots.setAttribute('role', 'status'); dots.setAttribute('aria-label', _tr('Passage instrumental'));
    for (let i = 0; i < 3; i++) create('span', '', dots).setAttribute('aria-hidden', 'true');
    const followButton = create('button', 'cv-al-follow', root); followButton.type = 'button'; followButton.hidden = true;
    const followIcon = doc.createElementNS('http://www.w3.org/2000/svg', 'svg');
    followIcon.setAttribute('viewBox', '0 0 24 24'); followIcon.setAttribute('aria-hidden', 'true');
    const followPath = doc.createElementNS('http://www.w3.org/2000/svg', 'path');
    followPath.setAttribute('d', 'M20 7v5h-5M20 12a8 8 0 1 0-2.2 5.5M12 7v5l3 2'); followIcon.appendChild(followPath);
    followButton.append(followIcon, doc.createTextNode(options.followLabel || _tr('Reprendre la synchronisation')));
    const on = (target, event, listener, opts) => { target.addEventListener(event, listener, opts); removers.push(() => target.removeEventListener(event, listener, opts)); };
    const setFollowing = next => {
      if (following === next) return;
      following = next; root.dataset.follow = String(next); followButton.hidden = next || !synced;
      try { options.onFollowChange?.(next); } catch (_) {}
    };
    function buildPrefix() { prefix = [0]; for (let i = 0; i < lyrics.length; i++) prefix.push(prefix[i] + heights[i]); }
    function estimate() {
      const font = rows.size ? parseFloat(win.getComputedStyle(rows.values().next().value).fontSize) : clamp(scroller.clientWidth * .075, 21.6, 70.4);
      const width = Math.max(100, scroller.clientWidth * .9), charWidth = font * .51;
      heights = lyrics.map(line => Math.max(1, Math.ceil(line.text.length * charWidth / width)) * font * 1.24 + 30 + line.backgrounds.reduce((sum,bg) => sum + Math.max(1,Math.ceil(bg.text.length * charWidth * .75 / width)) * font * .75 * 1.24 + 24, 0));
      buildPrefix();
    }
    function measureRows() {
      let changed = false;
      for (const [i, row] of rows) {
        const height = row.offsetHeight + (originalEngine ? (parts.get(i) || []).slice(1).reduce((sum,part) => sum + part.copy.parentElement.offsetHeight, 0) : 0);
        if (height > 0 && Math.abs(heights[i] - height) > .5) { heights[i] = height; changed = true; }
      }
      if (changed) { buildPrefix(); setSpacers(); }
    }
    function setSpacers() { topSpacer.style.height = prefix[from] + 'px'; bottomSpacer.style.height = (prefix[lyrics.length] - prefix[to]) + 'px'; }
    function findAt(position) {
      let low = 0, high = lyrics.length;
      while (low < high) { const middle = (low + high) >> 1; if (prefix[middle] < position) low = middle + 1; else high = middle; }
      return clamp(low - 1, 0, Math.max(0, lyrics.length - 1));
    }
    function activeAt(line, now) {
      if (!synced || now < line.t) return false;
      if (!line.independentVoice && line !== lyrics[index]) return false;
      const duration = options.getDuration?.();
      const end = line.end ?? line.words?.[line.words.length - 1]?.end ?? (finite(duration) ? duration : null);
      return end == null ? line === lyrics[index] : now < end;
    }
    function decorateRows(now = actualTime(win.performance.now())) {
      for (const [i, row] of rows) {
        const distance = Math.min(3, Math.abs(i - index)); row.style.setProperty('--cv-al-depth', String(distance));
        const active = activeAt(lyrics[i], now) || lyrics[i].backgrounds.some(line => activeAt(line, now));
        row.dataset.active = String(active); row.dataset.near = String(distance <= 1 || active);
        row.dataset.sung = String(now >= lyrics[i].t && !active);
        if (active) row.setAttribute('aria-current', 'true'); else row.removeAttribute('aria-current');
      }
    }
    function buildPart(line, parent, background = false) {
      if (originalEngine && synced) return buildOriginalPart(line, parent, background);
      const copy = create('span', 'cv-al-copy' + (background ? ' cv-al-backing' : ' cv-al-primary'), parent);
      copy.dataset.role = line.role; copy.dataset.wordSync = String(line.wordSync);
      copy.dataset.seek = String(line.t); copy.dataset.lyricActive = 'false';
      const result = { line, copy, groups: [] };
      if (line.words) {
        let cursor = 0;
        for (const [j, group] of wordGroups(line).entries()) {
          if (group.start > cursor) copy.appendChild(doc.createTextNode(line.text.slice(cursor, group.start)));
          const word = create('span', 'cv-al-word', copy); word.dataset.word = String(j);
          const record = { group, node: word, fragments: [] };
          for (const fragment of group.fragments) {
            const syllable = create('span', 'cv-al-syllable', word), text = line.text.slice(fragment.start, fragment.finish);
            const characters = glyphs(text), duration = finite(fragment.end) ? fragment.end - fragment.t : 0;
            const held = duration >= 1 && characters.length <= 48 && glyphCount + characters.length <= 4000 && /\p{L}/u.test(text) && !/[\u0590-\u08ff\ufb1d-\ufdff\ufe70-\ufefc]/u.test(text);
            syllable.dataset.held = String(held);
            const letters = [];
            if (held) { glyphCount += characters.length; characters.forEach((letter, k) => { const node = create('span', 'cv-al-letter', syllable); node.textContent = letter; node.dataset.letter = String(k); letters.push(node); }); }
            else syllable.textContent = text;
            record.fragments.push({ fragment, node: syllable, letters });
          }
          result.groups.push(record); cursor = group.finish;
        }
        if (cursor < line.text.length) copy.appendChild(doc.createTextNode(line.text.slice(cursor)));
      } else {
        // Parentheses are presentation hints only; no backing-voice timing is inferred.
        let cursor = 0;
        for (const match of line.text.matchAll(/\([^()]{1,240}\)/g)) {
          copy.appendChild(doc.createTextNode(line.text.slice(cursor, match.index)));
          create('span', 'cv-al-aside', copy).textContent = match[0]; cursor = match.index + match[0].length;
        }
        copy.appendChild(doc.createTextNode(line.text.slice(cursor)));
      }
      return result;
    }
    function originalEnd(line) {
      if (finite(line.end)) return line.end;
      const duration = options.getDuration?.();
      return lyrics.find(next => next.t > line.t && next.role === line.role && next.agent === line.agent)?.t ?? (finite(duration) && duration > line.t ? duration : Infinity);
    }
    function buildOriginalPart(line, parent, background) {
      const copy = create('span', 'cv-al-copy' + (background ? ' cv-al-backing' : ' cv-al-primary'), parent);
      copy.dataset.role = line.role; copy.dataset.wordSync = String(line.wordSync); copy.dataset.seek = String(line.t); copy.dataset.lyricActive = 'false';
      parent.classList.add('line'); parent.dataset.wordSync = String(line.wordSync); if (background) parent.classList.add('bg-line'); parent.classList.toggle('OppositeAligned', parent.dataset.opposite === 'true');
      let engine = originalEngine, mode = lines.dataset.lyricsType;
      if (mode === 'Syllable' && !line.wordSync) {
        if (!lineFallbackEngine) {
          lineFallbackEngine = window.CvSpicyAnimate.create({ document: doc, performance: { now: () => motionClock } });
          lineFallbackEngine.stores.$currentLyricsType.set('Line'); lineFallbackEngine.stores.$simpleLyricsMode.set(reduced);
        }
        engine = lineFallbackEngine; mode = 'Line'; parent.classList.add('cv-al-line-fallback');
      }
      const registry = engine.registry.Types[mode].Lines, end = originalEnd(line);
      const entry = { HTMLElement: parent, StartTime: line.t * 1000, EndTime: end * 1000, TotalTime: (end - line.t) * 1000, BGLine: background, Syllables: { Lead: [] } };
      registry.push(entry); engine.setCurrent(registry.length - 1);
      const result = { line, copy, groups: [], original: entry };
      if (mode === 'Line') { copy.textContent = line.text; return result; }
      const groups = line.words ? wordGroups(line) : [{ t: line.t, end, start: 0, finish: line.text.length, fragments: [{ t: line.t, end, start: 0, finish: line.text.length, text: line.text }] }];
      let cursor = 0;
      for (const [j, group] of groups.entries()) {
        if (group.start > cursor) copy.appendChild(doc.createTextNode(line.text.slice(cursor, group.start)));
        const word = create('span', 'cv-al-word word-group', copy); word.dataset.word = String(j);
        const record = { group, node: word, fragments: [] };
        for (const [k, fragment] of group.fragments.entries()) {
          const text = line.text.slice(fragment.start, fragment.finish), holder = create('span', 'cv-al-syllable', word);
          const held = line.wordSync && !reduced && finite(fragment.end) && fragment.end - fragment.t >= 1 && glyphCount + text.length <= 4000 && !/[\u0590-\u08ff\ufb1d-\ufdff\ufe70-\ufefc]/u.test(text);
          holder.dataset.held = String(held);
          if (held) { originalEngine.Emphasize(text.split(''), holder, { StartTime: fragment.t, EndTime: fragment.end, Text: text }, background); glyphCount += text.length; }
          else { holder.textContent = text; holder.classList.add('word'); if (background) holder.classList.add('bg-word'); entry.Syllables.Lead.push({ HTMLElement: holder, StartTime: fragment.t * 1000, EndTime: (fragment.end ?? end) * 1000, TotalTime: ((fragment.end ?? end) - fragment.t) * 1000, BGWord: background }); }
          if (j === groups.length - 1 && k === group.fragments.length - 1) holder.classList.add('LastWordInLine');
          else if (k < group.fragments.length - 1) holder.classList.add('PartOfWord');
          const original = entry.Syllables.Lead[entry.Syllables.Lead.length - 1], letters = [...holder.children];
          letters.forEach((letter, n) => { letter.classList.add('cv-al-letter'); letter.dataset.letter = String(n); });
          record.fragments.push({ fragment, node: holder, letters, original });
        }
        result.groups.push(record); cursor = group.finish;
      }
      if (cursor < line.text.length) copy.appendChild(doc.createTextNode(line.text.slice(cursor)));
      return result;
    }
    function renderWindow(center, force = false) {
      // Garder une marge de lignes évite de recréer les 48 lignes à chaque
      // phrase. Les vrais horaires et les voix déjà montées restent inchangés.
      if(!force&&rows.has(center)&&(from===0||center-from>=8)&&(to===lyrics.length||to-center>8))return;
      const cost = i => 1 + lyrics[i].backgrounds.length;
      const virtual = synced && lyrics.reduce((sum,line) => sum + 1 + line.backgrounds.length, 0) > 48;
      let nextFrom = 0, nextTo = lyrics.length;
      if (virtual) {
        const anchor = clamp(center, 0, lyrics.length - 1), anchorCost = cost(anchor);
        nextFrom = anchor; nextTo = anchor + 1; let budget = anchorCost;
        while (nextFrom > 0 && budget + cost(nextFrom - 1) <= Math.min(48, anchorCost + 16)) budget += cost(--nextFrom);
        while (nextTo < lyrics.length && budget + cost(nextTo) <= 48) budget += cost(nextTo++);
        if (nextTo === lyrics.length) while (nextFrom > 0 && budget + cost(nextFrom - 1) <= 48) budget += cost(--nextFrom);
      }
      if (!force && nextFrom === from && nextTo === to) return;
      from = nextFrom; to = nextTo;
      rows.forEach(row => row.remove()); backingRows.forEach(row => row.remove()); backingRows.clear(); rows.clear(); parts.clear(); glyphCount = 0;
      if (originalEngine) {
        const mode = lyrics.some(line => line.wordSync || line.backgrounds.some(bg => bg.wordSync)) ? 'Syllable' : 'Line';
        lines.dataset.lyricsType = mode; originalEngine.stores.$currentLyricsType.set(mode);
        engines().forEach(engine => Object.values(engine.registry.Types).forEach(type => type.Lines.length = 0));
      }
      const fragment = doc.createDocumentFragment();
      for (let i = from; i < to; i++) {
        const line = lyrics[i], row = create(synced ? 'button' : 'p', 'cv-al-row'); row.dataset.index = String(i); row.dataset.wordSync = String(line.wordSync);
        row.dataset.opposite = String(line.opposite); row.dataset.role = line.role;
        if (synced) { row.type = 'button'; row.setAttribute('aria-label', [line.text, ...line.backgrounds.map(bg => bg.text)].join(' — ')); }
        rows.set(i, row); fragment.appendChild(row);
        const rowParts = [buildPart(line, row)];
        for (const bg of line.backgrounds) {
          if (originalEngine && synced) { const bgRow = create('button', 'cv-al-row cv-al-backing-row', fragment); bgRow.type = 'button'; bgRow.dataset.index = String(i); bgRow.dataset.role = 'background'; bgRow.dataset.seek = String(bg.t); bgRow.dataset.opposite = String(line.opposite); bgRow.setAttribute('aria-label', bg.text); backingRows.add(bgRow); rowParts.push(buildPart(bg, bgRow, true)); }
          else rowParts.push(buildPart(bg, row, true));
        }
        parts.set(i, rowParts);
      }
      lines.insertBefore(fragment, bottomSpacer); engines().forEach(engine => engine.onMounted()); setSpacers(); decorateRows(); measureRows(); refreshSemanticTargets();
    }
    function refreshSemanticTargets() {
      if (!semantic && !expression && !natural) return;
      const targets=[],expressive=[];
      for (const [i,rowParts] of parts) for (const part of rowParts) {
        const end=originalEnd(part.line);
        const fast=part.groups.filter(r=>finite(r.group.end)&&r.group.end-r.group.t<=.25).length>=3;
        if (part.line.wordSync) for (const record of part.groups) {
          const target={element:record.node,text:record.node.textContent,context:part.line.text,contextOffset:record.group.start,t:record.group.t,end:Math.min(record.group.end ?? end,end),wordSync:true};
          const durations=part.groups.filter(other=>other!==record&&finite(other.group.end)&&other.group.end-other.group.t>=.08&&other.group.end-other.group.t<1.2).map(other=>(other.group.end-other.group.t)/Math.max(1,(other.node.textContent.normalize('NFD').replace(/\p{M}/gu,'').match(/[aeiouy]+/gi)||[]).length)).sort((a,b)=>a-b);
          const cadence=durations.length>=3?durations[Math.floor(durations.length/2)]:null;
          targets.push(target);expressive.push({...target,role:part.line.role,fast,cadence,endInferred:record.group.fragments.some(fragment=>fragment.endInferred),fragments:record.fragments.map(fragment=>({element:fragment.node,t:fragment.fragment.t,end:fragment.fragment.end}))});
        }
        else targets.push({element:part.copy,text:part.line.text,t:part.line.t,end,wordSync:false});
        const previous=lyrics[i-1];
        expressive.push({kind:'phrase',element:part.copy,text:part.line.text,t:part.line.t,end,role:part.line.role,gap:previous&&finite(previous.end)&&part.line.role==='lead'?part.line.t-previous.end:0,wordSync:false,sourceWordSync:part.line.wordSync});
      }
      natural?.setTargets(targets);semantic?.setTargets(targets);expression?.setTargets(expressive);
    }
    let delivery=null;
    let pulseRows=new Set();
    function paintAudioLevels(){
      const bass=reduced?'0':level.toFixed(3),voice=reduced?'0':vocalLevel.toFixed(3),next=new Set();
      const put=(node,name,value)=>{if(node.style.getPropertyValue(name)!==value)node.style.setProperty(name,value);};
      // Le signal audio ne doit pas invalider les centaines de glyphes hors
      // lecture : seules les lignes chantées et la lumière ambiante le reçoivent.
      if(options.ambient!==false)put(ambient,'--cv-al-level',bass);
      const visit=row=>{if(row.dataset.active!=='true')return;next.add(row);put(row,'--cv-al-level',bass);put(row,'--cv-al-vocal',voice);};
      rows.forEach(visit);backingRows.forEach(visit);
      for(const row of pulseRows)if(!next.has(row)){row.style.removeProperty('--cv-al-level');row.style.removeProperty('--cv-al-vocal');}
      pulseRows=next;
    }
    function updateSemanticEffects(now = actualTime(win.performance.now()), seek = false) {
      if(seek)delivery=null;
      else if(isPlaying()&&!reduced&&win.performance.now()>=vocalResumeAt)try{delivery=options.getPerformance?.()||null;}catch(_){delivery=null;}
      // Mesurer les matières avant de transformer le texte évite d'alterner
      // les lectures de géométrie et les écritures pour chaque effet.
      const state={time:now,playing:isPlaying(),reducedMotion:reduced,visible:visible&&doc.visibilityState!=='hidden',seek};
      natural?.update(state);semantic?.update(state);
      expression?.update({...state,energy:vocalLevel||level*.35,performance:delivery});
    }
    function currentScrollRow() {
      const now = actualTime(win.performance.now()), active = [];
      for (const rowParts of parts.values()) for (const part of rowParts) {
        if (activeAt(part.line, now)) active.push(part.copy.parentElement);
      }
      if (!active.length) return rows.get(index) || null;
      const mounted = [...lines.querySelectorAll('.cv-al-row')], first = mounted.indexOf(active[0]), last = mounted.indexOf(active[active.length - 1]);
      return last - first <= 1 ? active[0] : active[active.length - 1];
    }
    function scrollToCurrent(instant = false) {
      if (!following || index < 0 || !synced) return;
      renderWindow(index);
      const row = currentScrollRow(); if (!row) return;
      const anchor = options.compact ? Math.min(50, scroller.clientHeight * .2) : scroller.clientHeight * .45 - row.offsetHeight * .5;
      const target = Math.max(0, row.offsetTop - anchor);
      scroller.scrollTo({ top: target, behavior: instant || reduced ? 'instant' : 'smooth' });
    }
    function resumeVisibleFollow(clock) {
      if (following || !synced || clock - lastManualScroll < 750 || clock - lastViewportCheck < 350) return;
      lastViewportCheck = clock;
      const row = currentScrollRow(); if (!row) return;
      const visibleHeight = Math.min(row.offsetTop + row.offsetHeight, scroller.scrollTop + scroller.clientHeight) - Math.max(row.offsetTop, scroller.scrollTop);
      if (visibleHeight >= 5) { setFollowing(true); scrollToCurrent(false); }
    }
    function findCurrent(now) {
      let low = 0, high = lyrics.length;
      while (low < high) { const middle = (low + high) >> 1; if (lyrics[middle].t <= now) low = middle + 1; else high = middle; }
      return low - 1;
    }
    function motion(record, progress, letter, delta, snap) {
      const curve = upstreamMotion?.curves;
      const rise = clamp(progress / .7, 0, 1), settle = clamp((progress - .7) / .3, 0, 1);
      const rawScale = curve ? (letter ? curve.letterScale : curve.scale).at(progress) : progress < .7 ? .95 + (letter ? .225 : .1005) * (1 - (1 - rise) ** 3) : 1 + (letter ? .175 : .0505) * (1 - settle) ** 3;
      const targetScale = 1 + (rawScale - 1) * (letter ? .42 : .6);
      const targetY = curve ? (letter ? curve.letterY : curve.y).at(progress) * (letter ? 2 : 1) : -Math.sin(progress * Math.PI) * .035;
      const targetGlow = curve ? clamp(curve.glow.at(progress), 0, 1) : Math.sin(progress * Math.PI);
      if (!upstreamMotion || reduced) { record.settling = false; return { scale: reduced ? 1 : targetScale, y: reduced ? 0 : targetY, glow: reduced ? 0 : targetGlow }; }
      if (!record.motion) record.motion = {
        scale: new upstreamMotion.Spring(targetScale, .88, .64),
        y: new upstreamMotion.Spring(targetY, 1.45, .4),
        glow: new upstreamMotion.Spring(targetGlow, 1.18, .56),
      };
      const springs = record.motion;
      springs.scale.SetGoal(targetScale, snap); springs.y.SetGoal(targetY, snap); springs.glow.SetGoal(targetGlow, snap);
      const value = { scale: springs.scale.Step(delta), y: springs.y.Step(delta), glow: clamp(springs.glow.Step(delta), 0, 1) };
      record.settling = !springs.scale.CanSleep() || !springs.y.CanSleep() || !springs.glow.CanSleep();
      return value;
    }
    function paintPart(part, now, delta, instant) {
      const { line, copy } = part, active = activeAt(line, now);
      if(copy.dataset.lyricActive!==String(active))copy.dataset.lyricActive=String(active);
      if (originalEngine) {
        if (line.role === 'background'&&copy.parentElement.dataset.active!==String(active)) { copy.parentElement.dataset.active = String(active); if (active) copy.parentElement.setAttribute('aria-current', 'true'); else copy.parentElement.removeAttribute('aria-current'); }
        for (const record of part.groups) {
          const singing=now>=record.group.t&&now<(finite(record.group.end)?record.group.end:originalEnd(line));
          if(record.singing!==singing){record.singing=singing;record.node.dataset.singing=String(singing);}
          for (const unit of record.fragments) {const on=now>=unit.fragment.t&&now<(finite(unit.fragment.end)?unit.fragment.end:originalEnd(line));if(unit.singing!==on){unit.singing=on;unit.node.dataset.singing=String(on);}}
        }
        return;
      }
      if (!line.wordSync) {
        const end = line.end ?? lyrics[index + 1]?.t;
        const progress = finite(end) ? clamp((now - line.t) / Math.max(.25, end - line.t), 0, 1) : Number(now >= line.t);
        copy.style.setProperty('--cv-al-progress', (progress * 100).toFixed(2) + '%');
        return;
      }
      part.settling = false;
      for (const record of part.groups) {
        const { group, node } = record;
        const progress = group.end == null ? Number(now >= group.t) : clamp((now - group.t) / (group.end - group.t), 0, 1);
        const singing = now >= group.t && (group.end == null || now < group.end);
        // Past and upcoming words keep their paint; only the singing group needs frame updates.
        if (record.progress === progress && record.singing === singing && record.reduced === reduced && !record.settling) continue;
        const snap = instant || reduced || !isPlaying() && record.progress !== progress;
        record.progress = progress; record.singing = singing; record.reduced = reduced;
        const wordMotion = motion(record, progress, false, delta, snap);
        node.style.setProperty('--cv-al-word-progress', (progress * 100).toFixed(2) + '%');
        node.style.setProperty('--cv-al-word-lift', (reduced ? 0 : Math.sin(progress * Math.PI)).toFixed(4));
        node.style.setProperty('--cv-al-word-scale', wordMotion.scale.toFixed(4));
        node.style.setProperty('--cv-al-word-y', wordMotion.y.toFixed(5));
        node.style.setProperty('--cv-al-word-glow', wordMotion.glow.toFixed(4));
        node.dataset.singing = String(singing);
        for (const unit of record.fragments) {
          const fragment = unit.fragment;
          const p = fragment.end == null ? Number(now >= fragment.t) : clamp((now - fragment.t) / (fragment.end - fragment.t), 0, 1);
          const on = now >= fragment.t && (fragment.end == null || now < fragment.end);
          unit.node.dataset.singing = String(on);
          unit.node.style.setProperty('--cv-al-progress', (p * 100).toFixed(2) + '%');
          // Glyph phases are a visual wave inside the authentic timed syllable;
          // they never become seek positions or fabricated lyric timestamps.
          unit.letterMotion ||= unit.letters.map(() => ({}));
          unit.letters.forEach((letter, k) => {
            const phase = clamp((p - k / Math.max(1, unit.letters.length) * .22) / .78, 0, 1);
            const wave = reduced || !on ? 0 : Math.sin(Math.PI * phase);
            const glyphMotion = motion(unit.letterMotion[k], phase, true, delta, snap);
            letter.style.setProperty('--cv-al-letter-wave', wave.toFixed(4));
            letter.style.setProperty('--cv-al-letter-scale', glyphMotion.scale.toFixed(4));
            letter.style.setProperty('--cv-al-letter-y', glyphMotion.y.toFixed(5));
            letter.style.setProperty('--cv-al-letter-glow', glyphMotion.glow.toFixed(4));
            letter.style.setProperty('--cv-al-letter-fill', (clamp(p * 1.3 - k / Math.max(1, unit.letters.length) * .3, 0, 1) * 100).toFixed(2) + '%');
          });
        }
        record.settling ||= record.fragments.some(unit => unit.letterMotion?.some(letter => letter.settling));
        part.settling ||= record.settling;
      }
    }
    function paint(now, instant = false) {
      if (destroyed || !synced || !lyrics.length) return;
      const clock = win.performance.now(), currentPlaying = isPlaying(), delta = currentPlaying && paintClock ? clamp((clock - paintClock) / 1000, 0, .064) : 0;
      const expected = lastPaintedTime == null ? now : lastPaintedTime + (lastPaintedPlaying ? Math.max(0,clock - lastPaintedClock) / 1000 : 0);
      const seek = lastPaintedTime != null && (Math.abs(now - expected) > .85 || !currentPlaying && !lastPaintedPlaying && Math.abs(now - lastPaintedTime) > .001);
      lastPaintedTime = now; lastPaintedClock = clock; lastPaintedPlaying = currentPlaying;
      if (seek) {
        seekResets++; instant = true; setFollowing(true);
        // The analyser can still contain the previous position for a short
        // buffer. Never carry that phrase's energy across a seek, even paused.
        vocalLevel = 0; vocalClock = 0; vocalResumeAt = clock + 64;
        root.style.setProperty('--cv-al-vocal', '0');
      }
      paintClock = clock;
      if (originalEngine) { motionClock += delta * 1000; if (instant) engines().forEach(engine => engine.reset()); }
      const active = findCurrent(now), changed = active !== index;
      if (changed) {
        index = active;
        if (following) renderWindow(Math.max(0, index));
        decorateRows(now); scrollToCurrent(instant);
      }
      if (seek && !changed) scrollToCurrent(true);
      resumeVisibleFollow(clock);
      const line = lyrics[index], next = lyrics[index + 1];
      if (originalEngine) {
        // Metadata may arrive after the lyric payload. Refresh only inferred
        // boundaries; explicit vocal/word timestamps remain the supplied data.
        let boundaryChanged=false;
        for (const rowParts of parts.values()) for (const part of rowParts) {
          const end = originalEnd(part.line) * 1000, entry = part.original;
          if (!entry || entry.EndTime === end) continue;
          boundaryChanged=true;
          entry.EndTime = end; entry.TotalTime = end - entry.StartTime;
          for (const record of part.groups) for (const unit of record.fragments) if (!finite(unit.fragment.end)) { unit.original.EndTime = end; unit.original.TotalTime = end - unit.original.StartTime; }
        }
        if (boundaryChanged) refreshSemanticTargets();
        if (instant) for (const engine of engines()) for (const type of Object.values(engine.registry.Types)) for (const entry of type.Lines) {
          entry.AnimatorStore = null;
          for (const word of entry.Syllables?.Lead || []) { word.AnimatorStore = null; for (const letter of word.Letters || []) letter.AnimatorStore = null; }
        }
        // Upstream's simple-mode Scale/Glow Step stubs return undefined. Supply
        // finite, static registry values so reduced motion cannot paint NaN
        // shadows or run an otherwise invisible Y-offset spring.
        if (reduced) for (const engine of engines()) for (const type of Object.values(engine.registry.Types)) for (const entry of type.Lines) for (const word of entry.Syllables?.Lead || []) {
          word.AnimatorStore ||= reducedAnimatorStore();
          for (const letter of word.Letters || []) letter.AnimatorStore ||= reducedAnimatorStore();
        }
        engines().forEach(engine => engine.Animate(now * 1000));
        softenStores();
        // A paused seek has no later animation frame. Run the unchanged upstream
        // springs to their goal on the component's isolated clock, not the audio clock.
        if (instant) { motionClock += 3000; engines().forEach(engine => engine.Animate(now * 1000)); }
      }
      let hasVocals = false;
      for (const [i, rowParts] of parts) {
        const active = rowParts.some(part => activeAt(part.line, now));
        const voiceChanged = rowParts.some(part => part.copy.dataset.lyricActive !== String(activeAt(part.line, now)));
        if (active) hasVocals = true;
        const row = rows.get(i), state = String(originalEngine ? activeAt(rowParts[0].line, now) : active);
        const sung=String(now>=lyrics[i].t&&!active);if(row.dataset.sung!==sung)row.dataset.sung=sung;
        if (row.dataset.active !== state) {
          row.dataset.active = state;
          if (active) row.setAttribute('aria-current', 'true'); else row.removeAttribute('aria-current');
        }
        // Only visible active, just-finished and upcoming phrases need frame work.
        if (instant || active || voiceChanged || rowParts.some(part => part.settling) || Math.abs(i - index) <= 1) rowParts.forEach(part => paintPart(part, now, delta, instant));
      }
      const gap = !hasVocals && (index < 0 ? lyrics[0].t - now > 1 : line.end != null && now > line.end + .45 && (!next || next.t - line.end >= 3));
      if (gap !== lastGap) { lastGap = gap; dots.hidden = !gap; root.dataset.gap = String(gap); }
      paintAudioLevels();updateSemanticEffects(now,seek);
    }
    function isPlaying() { try { return options.getPlaying ? !!options.getPlaying() : playing; } catch (_) { return playing; } }
    function actualTime(clock) {
      try { const value = options.getTime?.(); if (finite(value)) return Math.max(0, value + offset); } catch (_) {}
      return Math.max(0, anchorTime + (isPlaying() ? (clock - anchorClock) / 1000 : 0) + offset);
    }
    function schedule() {
      if (!destroyed && !frame && synced && lyrics.length && isPlaying() && visible && doc.visibilityState !== 'hidden') frame = win.requestAnimationFrame(tick);
    }
    function tick(clock) {
      frame = null; if (destroyed) return;
      const currentPlaying = isPlaying(); if(root.dataset.playing!==String(currentPlaying))root.dataset.playing=String(currentPlaying);
      paint(actualTime(clock));
      try { const sample = options.getLevel?.(); if (finite(sample)) levelTarget = clamp(sample, 0, 1); } catch (_) {}
      const target = currentPlaying ? levelTarget : 0; level = currentPlaying ? level + (target - level) * .16 : 0;
      if (currentPlaying) {
        let sample = 0; try { const value = clock >= vocalResumeAt ? options.getVocalLevel?.() : 0; if (finite(value)) sample = clamp(value,0,1); } catch (_) {}
        const elapsed = vocalClock ? Math.max(0, clock - vocalClock) / 1000 : 1 / 60;
        vocalClock = clock;
        vocalLevel = reduced ? 0 : advanceVocalEnvelope(vocalLevel, sample, elapsed);
      }
      paintAudioLevels();
      schedule();
    }
    function update(state = {}) {
      if (destroyed) return;
      const clock = win.performance.now(), previous = actualTime(clock);
      if (finite(state.time)) { time = Math.max(0, state.time); anchorTime = time; anchorClock = clock; }
      else { anchorTime = Math.max(0, previous - offset); anchorClock = clock; }
      if (typeof state.playing === 'boolean') playing = state.playing;
      if (finite(state.offset)) offset = state.offset;
      if (finite(state.level)) levelTarget = clamp(state.level, 0, 1);
      const next = actualTime(clock);
      root.dataset.playing = String(isPlaying());
      paint(next);
      if (!isPlaying() && frame) { win.cancelAnimationFrame(frame); frame = null; }
      if (!isPlaying()) { level = 0; vocalClock = 0; paintAudioLevels(); }
      schedule();
    }
    function setLyrics(value, hasTiming = true) {
      if (destroyed) return;
      pulseRows.clear();
      delivery=null;
      vocalLevel = 0; vocalClock = 0; vocalResumeAt = 0;
      root.style.setProperty('--cv-al-vocal', '0');
      lyrics = arrange(normalize(value, !!hasTiming)); synced = !!hasTiming; index = -2; from = 0; to = 0; lastGap = false;
      dots.hidden = true; root.dataset.gap = 'false'; root.dataset.mode = synced ? 'synced' : 'plain'; root.dataset.empty = String(!lyrics.length);
      lines.querySelector('.cv-al-empty')?.remove();
      estimate(); renderWindow(0, true); setFollowing(true); followButton.hidden = true;
      if (!lyrics.length) { const empty = create('p', 'cv-al-empty', lines); empty.textContent = options.emptyText || _tr('Les paroles ne sont pas disponibles.'); }
      if (frame) { win.cancelAnimationFrame(frame); frame = null; }
      scroller.scrollTop = 0; paint(actualTime(win.performance.now()), true); schedule();
    }
    function setCover(url) {
      if (destroyed) return;
      let safe = '';
      if (typeof url === 'string' && url.length < 200000) {
        try { const parsed = new URL(url, doc.location?.href || location.href); if (['http:', 'https:', 'blob:'].includes(parsed.protocol) || parsed.protocol === 'data:' && /^data:image\/(png|jpe?g|webp|svg\+xml)[;,]/i.test(url)) safe = parsed.href; } catch (_) {}
      }
      coverLight.style.backgroundImage = safe ? 'url(' + JSON.stringify(safe) + ')' : 'none';
    }
    function follow() { setFollowing(true); scrollToCurrent(true); }
    function setSemanticEffects(value) {semantic?.setOptions(value);expression?.setOptions(value);natural?.setOptions(value);updateSemanticEffects();}
    function setReducedMotion(value, system = respectSystemMotion) { requestedReduced = !!value; respectSystemMotion = system !== false; const next = requestedReduced || respectSystemMotion && !!motionPreference?.matches, changed = reduced !== next; reduced = next; root.dataset.reduceMotion = String(reduced); root.dataset.respectSystemMotion = String(respectSystemMotion); if (reduced) { vocalLevel = 0; root.style.setProperty('--cv-al-vocal','0'); } if (originalEngine) { root.classList.toggle('SimpleLyricsMode', reduced); engines().forEach(engine => engine.stores.$simpleLyricsMode.set(reduced)); if (changed && lyrics.length) { renderWindow(Math.max(0,index),true); paint(actualTime(win.performance.now()),true); } } updateSemanticEffects(); }
    const manual = () => { if (synced) { lastManualScroll = win.performance.now(); setFollowing(false); if (followTimer) win.clearTimeout(followTimer); followTimer = win.setTimeout(() => { followTimer = null; if (!destroyed) resumeVisibleFollow(win.performance.now()); },760); } };
    on(scroller, 'wheel', manual, { passive: true }); on(scroller, 'touchstart', manual, { passive: true });
    on(scroller, 'scroll', () => updateSemanticEffects(), {passive:true});
    on(scroller, 'keydown', event => { if (['ArrowUp', 'ArrowDown', 'Home', 'End', 'PageUp', 'PageDown'].includes(event.key)) manual(); });
    on(scroller, 'scroll', () => {
      if (following || !synced || lyrics.reduce((sum,line) => sum + 1 + line.backgrounds.length, 0) <= 48 || scrollFrame) return;
      scrollFrame = win.requestAnimationFrame(() => { scrollFrame = null; if (!destroyed) renderWindow(findAt(Math.max(0, scroller.scrollTop - scroller.clientHeight * .4))); });
    }, { passive: true });
    on(lines, 'click', event => {
      const row = event.target.closest('.cv-al-row'); if (!synced || !row || !lines.contains(row)) return;
      const line = lyrics[Number(row.dataset.index)]; if (!line) return;
      const subline = event.target.closest('.cv-al-backing[data-seek],.cv-al-backing-row[data-seek]');
      const seekTime = subline && finite(Number(subline.dataset.seek)) ? Number(subline.dataset.seek) : line.t;
      try { options.onSeek?.(Math.max(0, seekTime - offset)); } catch (_) {}
      follow();
    });
    on(followButton, 'click', follow);
    if (motionPreference?.addEventListener) on(motionPreference, 'change', () => setReducedMotion(requestedReduced, respectSystemMotion));
    on(doc, 'visibilitychange', () => { if (doc.visibilityState === 'hidden' && frame) { win.cancelAnimationFrame(frame); frame = null; } else { paint(actualTime(win.performance.now()), true); schedule(); } });
    let resize, intersection;
    if (typeof win.ResizeObserver === 'function') { resize = new win.ResizeObserver(() => { if (destroyed) return; estimate(); measureRows(); scrollToCurrent(true); updateSemanticEffects(); }); resize.observe(scroller); }
    if (typeof win.IntersectionObserver === 'function') { intersection = new win.IntersectionObserver(entries => { visible = entries[entries.length - 1].isIntersecting; if (!visible && frame) { win.cancelAnimationFrame(frame); frame = null; } else schedule(); updateSemanticEffects(); }); intersection.observe(root); }
    setReducedMotion(requestedReduced); setLyrics([], false);
    return Object.freeze({
      setLyrics, update, setCover, follow, setReducedMotion, setSemanticEffects,
      getState: () => ({ synced, index, following, playing: isPlaying(), activeFrame: !!frame, reducedMotion: reduced, respectSystemMotion, count: lyrics.length, rendered: rows.size, backgroundCount: lyrics.reduce((sum,line)=>sum+line.backgrounds.length,0), glyphCount, seekResets, lineFallbackCount: lineFallbackEngine?.registry.Types.Line.Lines.length || 0, wordEffects:semantic?.getState() || null, expression:expression?.getState() || null, natural:natural?.getState() || null, motionEngine: originalEngine ? 'spicy-animate' : upstreamMotion ? 'spicy-spring' : 'local-fallback' }),
      destroy() {
        if (destroyed) return; destroyed = true;
        semantic?.destroy();
        natural?.destroy();expression?.destroy();pulseRows.clear();
        if (frame) win.cancelAnimationFrame(frame); if (scrollFrame) win.cancelAnimationFrame(scrollFrame); if (followTimer) win.clearTimeout(followTimer);
        resize?.disconnect(); intersection?.disconnect(); engines().forEach(engine => engine.destroy()); removers.splice(0).forEach(remove => remove()); rows.clear(); backingRows.clear(); parts.clear(); lyrics = []; root.remove();
      },
    });
  }
  const CSS = String.raw`/* Shared, locally rendered lyrics. This file is embedded byte for byte by animated-lyrics.js for native PiP. */
.cv-al-root{--cv-al-ink:var(--pip-text,var(--cv-text-1,currentColor));--cv-al-accent:var(--pip-accent,var(--cv-accent,currentColor));--cv-al-bg:var(--pip-bg,var(--cv-bg,Canvas));--cv-al-size:clamp(1.35rem,7.5cqw,4.4rem);--cv-al-small:clamp(.75rem,2.6vw,1rem);--cv-al-level:0;--cv-al-backing-size:.75em;--cv-al-aside-size:.78em;--cv-al-layer-back:-1;--cv-al-layer-text:1;--cv-al-layer-gap:2;--cv-al-layer-controls:3;--cv-al-spring:cubic-bezier(.2,.85,.2,1);position:relative;isolation:isolate;width:100%;height:100%;min-height:0;overflow:hidden;color:var(--cv-al-ink);container-type:size}
.cv-al-root *{box-sizing:border-box}
.cv-al-scroller{position:relative;z-index:var(--cv-al-layer-text);width:100%;height:100%;overflow:auto;overscroll-behavior:contain;scrollbar-width:none;scroll-behavior:smooth;outline-offset:-4px;mask-image:linear-gradient(transparent,CanvasText 13%,CanvasText 83%,transparent);-webkit-mask-image:linear-gradient(transparent,CanvasText 13%,CanvasText 83%,transparent)}
.cv-al-scroller::-webkit-scrollbar{display:none}
.cv-al-lines{position:relative;min-height:100%;padding:42cqh 5% 48cqh;transition:opacity .4s ease}
.cv-al-row{--cv-al-depth:3;display:block;position:relative;width:100%;margin:0;padding:clamp(11px,2.6cqw,22px) 0;border:0;border-radius:0;background:none;color:inherit;font-family:inherit;font-size:var(--cv-al-size);font-weight:700;letter-spacing:-.035em;line-height:1.24;text-align:left;text-wrap:pretty;overflow-wrap:anywhere;cursor:pointer;opacity:calc(.76 - var(--cv-al-depth) * .13);filter:blur(calc(var(--cv-al-depth) * .32px));transform:translate3d(0,calc(var(--cv-al-depth) * 1px),0) scale(.975);transform-origin:0 50%;transition:transform .75s var(--cv-al-spring),opacity .55s ease,filter .55s ease;transition-delay:calc(var(--cv-al-depth) * 14ms);-webkit-tap-highlight-color:transparent}
.cv-al-row[data-active=true]{--cv-al-depth:0;opacity:1;filter:none;transform:translate3d(0,0,0) scale(1.025);text-shadow:0 0 calc(12px + var(--cv-al-level) * 18px) color-mix(in srgb,var(--cv-al-accent) 25%,transparent)}
.cv-al-row[data-near=true]{will-change:transform,opacity}
.cv-al-row:focus-visible{outline:2px solid var(--cv-al-accent);outline-offset:3px}
.cv-al-row:hover{opacity:1;filter:none}
.cv-al-copy{--cv-al-progress:0%;display:inline;white-space:pre-wrap}
.cv-al-copy[data-word-sync=false][data-lyric-active=true]{background:linear-gradient(90deg,var(--cv-al-ink) var(--cv-al-progress),color-mix(in srgb,var(--cv-al-ink) 47%,transparent) var(--cv-al-progress));background-clip:text;-webkit-background-clip:text;-webkit-text-fill-color:transparent}
.cv-al-word{--cv-al-word-progress:0%;--cv-al-word-lift:0;--cv-al-word-scale:1;display:inline-block;max-width:100%;white-space:pre-wrap;overflow-wrap:anywhere;transform-origin:50% 80%}
.cv-al-copy[data-lyric-active=true] .cv-al-syllable{background:linear-gradient(90deg,var(--cv-al-ink) var(--cv-al-progress),color-mix(in srgb,var(--cv-al-ink) 51%,transparent) var(--cv-al-progress));background-clip:text;-webkit-background-clip:text;-webkit-text-fill-color:transparent}
.cv-al-row[data-active=true] .cv-al-word[data-singing=true]{text-shadow:0 0 calc(10px + var(--cv-al-level) * 16px) color-mix(in srgb,var(--cv-al-ink) 36%,transparent);transform:translateY(calc(var(--cv-al-word-lift) * -1.1px)) scale(var(--cv-al-word-scale))}
.cv-al-root[data-follow=false] .cv-al-row{filter:none;opacity:.7}
.cv-al-root[data-follow=false] .cv-al-row[data-active=true]{opacity:1}
.cv-al-root[data-mode=plain] .cv-al-lines{padding-block:16px}
.cv-al-root[data-mode=plain] .cv-al-row{cursor:text;filter:none;opacity:1;transform:none;font-size:calc(var(--cv-al-size) * .78);font-weight:500;line-height:1.55;transition:none}
.cv-al-spacer{display:block;width:1px;pointer-events:none}
.cv-al-follow{position:absolute;z-index:var(--cv-al-layer-controls);left:50%;bottom:14px;display:flex;align-items:center;justify-content:center;gap:8px;transform:translateX(-50%);max-width:calc(100% - 28px);min-height:40px;padding:10px 16px;border:1px solid color-mix(in srgb,var(--cv-al-ink) 24%,transparent);border-radius:999px;background:color-mix(in srgb,var(--cv-al-bg) 94%,transparent);color:var(--cv-al-ink);font-family:inherit;font-size:var(--cv-al-small);font-weight:600;white-space:nowrap;cursor:pointer;box-shadow:0 8px 24px color-mix(in srgb,var(--cv-al-bg) 70%,transparent)}
.cv-al-follow svg{flex:none;width:17px;height:17px;fill:none;stroke:currentColor;stroke-width:1.7;stroke-linecap:round;stroke-linejoin:round}
.cv-al-follow:focus-visible{outline:2px solid var(--cv-al-accent);outline-offset:3px}
.cv-al-dots{position:absolute;z-index:var(--cv-al-layer-gap);left:5%;top:46%;display:flex;align-items:center;gap:9px;height:40px;pointer-events:none}
.cv-al-dots span{width:9px;height:9px;border-radius:50%;background:var(--cv-al-ink);opacity:.38;animation:cvAlBreath 1.3s ease-in-out infinite;animation-play-state:paused}
.cv-al-dots span:nth-child(2){animation-delay:.18s}.cv-al-dots span:nth-child(3){animation-delay:.36s}
.cv-al-root[data-playing=true] .cv-al-dots span{animation-play-state:running}
.cv-al-root[data-gap=true] .cv-al-lines{opacity:.32}
.cv-al-root[data-empty=true] .cv-al-scroller{mask-image:none;-webkit-mask-image:none}
.cv-al-empty{display:grid;place-items:center;min-height:100%;margin:0;padding:20px;text-align:center;font-size:var(--cv-al-small);font-weight:500;line-height:1.6;color:color-mix(in srgb,var(--cv-al-ink) 70%,transparent)}
.cv-al-ambient,.cv-al-cover-light,.cv-al-glow{position:absolute;pointer-events:none;z-index:var(--cv-al-layer-back)}
.cv-al-ambient{inset:0;overflow:hidden;opacity:.65;mask-image:radial-gradient(ellipse at 50% 50%,CanvasText 28%,transparent 74%);-webkit-mask-image:radial-gradient(ellipse at 50% 50%,CanvasText 28%,transparent 74%)}
.cv-al-cover-light{inset:-20%;background-position:center;background-size:cover;filter:blur(48px) saturate(1.1);opacity:.36;animation:cvAlDrift 24s ease-in-out infinite alternate;animation-play-state:paused}
.cv-al-glow{inset:-20%;background:radial-gradient(ellipse at 22% 25%,color-mix(in srgb,var(--cv-al-accent) 27%,transparent),transparent 62%);opacity:calc(.5 + var(--cv-al-level) * .3);transform:scale(calc(1 + var(--cv-al-level) * .035))}
.cv-al-root[data-playing=true] .cv-al-cover-light{animation-play-state:running}
.cv-al-root[data-no-ambient=true] .cv-al-ambient{display:none}
.cv-al-root [hidden]{display:none}
.cv-al-root[data-reduce-motion=true] *{animation:none;transition:none}
.cv-al-root[data-reduce-motion=true] .cv-al-row{transform:none;filter:none}
.cv-al-root[data-reduce-motion=true] .cv-al-word,.cv-al-root[data-reduce-motion=true] .cv-al-row .cv-al-word[data-singing]{transform:none}
.cv-al-root[data-reduce-motion=true] .cv-al-scroller{scroll-behavior:auto}
@keyframes cvAlBreath{0%,100%{opacity:.32;transform:translateY(0) scale(.9)}50%{opacity:1;transform:translateY(-4px) scale(1.1)}}
@keyframes cvAlDrift{from{transform:translate3d(-2%,-1%,0) scale(1.04)}to{transform:translate3d(2%,2%,0) scale(1.1)}}
@supports(transition-timing-function:linear(0,1.03,1)){.cv-al-root{--cv-al-spring:linear(0,.06,.22,.47,.72,.9,1.015,1.035,1.025,1.01,1)}}
@media(prefers-reduced-motion:reduce){.cv-al-root:not([data-respect-system-motion=false]) *{animation:none;transition:none}.cv-al-root:not([data-respect-system-motion=false]) .cv-al-row{transform:none;filter:none}.cv-al-root:not([data-respect-system-motion=false]) .cv-al-word,.cv-al-root:not([data-respect-system-motion=false]) .cv-al-row[data-active] .cv-al-word[data-singing]{transform:none}.cv-al-root:not([data-respect-system-motion=false]) .cv-al-scroller{scroll-behavior:auto}}
@container(max-width:500px){.cv-al-lines{padding-inline:3%}.cv-al-row{letter-spacing:-.025em}.cv-al-dots{left:3%}}
.pip-lyrics-live.has-animated-lyrics{padding:0;overflow:hidden;mask-image:none;-webkit-mask-image:none}
.pip-lyrics-live.has-animated-lyrics::before,.pip-lyrics-live.has-animated-lyrics::after{display:none}
#fs-lyrics-body.has-animated-lyrics{padding:0;overflow:hidden;min-height:0;mask-image:none;-webkit-mask-image:none;--cv-al-accent:var(--fs-accent,var(--cv-accent))}
#fs-lyrics-body.has-animated-lyrics .cv-al-root{--cv-al-accent:var(--fs-accent,var(--cv-accent))}

/* Independent voices and sustained syllables keep their real timing data. */
.cv-al-primary{display:block}
.cv-al-row[data-opposite=true]{text-align:right;transform-origin:100% 50%}
.cv-al-backing{display:block;margin-top:6px;font-size:var(--cv-al-backing-size);font-weight:600;line-height:1.4;opacity:.34;transition:opacity .35s ease}
.cv-al-backing[data-lyric-active=true]{opacity:.92}
.cv-al-aside{font-size:var(--cv-al-aside-size);opacity:.8}
.cv-al-syllable{--cv-al-progress:0%;display:inline-block;max-width:100%;white-space:pre-wrap;overflow-wrap:anywhere}
.cv-al-letter{--cv-al-letter-wave:0;--cv-al-letter-fill:0%;display:inline-block;white-space:pre;transform-origin:50% 85%}
.cv-al-copy[data-lyric-active=true] .cv-al-syllable[data-held=true]{background:none;-webkit-text-fill-color:initial}
.cv-al-copy[data-lyric-active=true] .cv-al-syllable[data-held=true] .cv-al-letter{background:linear-gradient(90deg,var(--cv-al-ink) var(--cv-al-letter-fill),color-mix(in srgb,var(--cv-al-ink) 51%,transparent) var(--cv-al-letter-fill));background-clip:text;-webkit-background-clip:text;-webkit-text-fill-color:transparent}
.cv-al-copy[data-lyric-active=true] .cv-al-syllable[data-held=true][data-singing=true] .cv-al-letter{transform:translate3d(0,calc(var(--cv-al-letter-wave) * -.09em),0) scale(calc(.98 + var(--cv-al-letter-wave) * .195));text-shadow:0 0 calc(var(--cv-al-letter-wave) * .38em) color-mix(in srgb,var(--cv-al-ink) 46%,transparent)}
.cv-al-root[data-reduce-motion=true] .cv-al-copy[data-lyric-active] .cv-al-syllable[data-held][data-singing] .cv-al-letter{transform:none;text-shadow:none}
@media(prefers-reduced-motion:reduce){.cv-al-root:not([data-respect-system-motion=false]) .cv-al-copy[data-lyric-active] .cv-al-syllable[data-held][data-singing] .cv-al-letter{transform:none;text-shadow:none}}

.cv-al-row[data-active=true] .cv-al-primary[data-lyric-active=false]{opacity:.51}
.cv-al-copy[data-word-sync=true] .cv-al-word{transform:translate3d(0,calc(var(--cv-al-word-y,0) * 1em),0) scale(var(--cv-al-word-scale));text-shadow:none}
.cv-al-row[data-active=true] .cv-al-copy[data-word-sync=true] .cv-al-word[data-singing=true]{text-shadow:0 0 calc(4px + var(--cv-al-word-glow,0) * 2px) color-mix(in srgb,var(--cv-al-ink) calc(var(--cv-al-word-glow,0) * 35%),transparent)}
.cv-al-copy[data-lyric-active=true] .cv-al-syllable[data-held=true][data-singing=true] .cv-al-letter{transform:translate3d(0,calc(var(--cv-al-letter-y,0) * 1em),0) scale(var(--cv-al-letter-scale,1));text-shadow:0 0 calc(4px + var(--cv-al-letter-glow,0) * 12px) color-mix(in srgb,var(--cv-al-ink) calc(var(--cv-al-letter-glow,0) * 74%),transparent)}
.cv-al-root[data-reduce-motion=true] .cv-al-copy[data-word-sync] .cv-al-word,.cv-al-root[data-reduce-motion=true] .cv-al-copy[data-lyric-active] .cv-al-syllable[data-held][data-singing] .cv-al-letter{transform:none;text-shadow:none}
@media(prefers-reduced-motion:reduce){.cv-al-root:not([data-respect-system-motion=false]) .cv-al-copy[data-word-sync] .cv-al-word,.cv-al-root:not([data-respect-system-motion=false]) .cv-al-copy[data-lyric-active] .cv-al-syllable[data-held][data-singing] .cv-al-letter{transform:none;text-shadow:none}}

/* Compact lyrics follow near the top so the next phrases remain visible. */
.cv-al-root[data-compact=true] .cv-al-lines{padding-block:min(50px,20cqh) calc(100cqh - min(50px,20cqh))}
.cv-al-root[data-compact=true] .cv-al-scroller{mask-image:linear-gradient(transparent,CanvasText 7%,CanvasText 86%,transparent);-webkit-mask-image:linear-gradient(transparent,CanvasText 7%,CanvasText 86%,transparent)}

/* Layout bridge only: the isolated upstream stylesheet and Animate own vocal paint/state. */
.cv-al-root[data-upstream=true]{--DefaultLyricsSize:var(--cv-al-size);--SpicyLyrics-LineSpacing:1cqw 0}
.cv-al-root[data-upstream=true] .cv-al-row{display:block;filter:none;transform:none;text-shadow:none;transition:opacity .2s cubic-bezier(.61,1,.88,1);transition-delay:0}
.cv-al-root[data-upstream=true] .cv-al-copy{display:block;background:none;-webkit-text-fill-color:inherit;text-shadow:inherit}
.cv-al-root[data-upstream=true] .cv-al-word{display:inline;max-width:none;transform:none;text-shadow:none;white-space:normal}
.cv-al-root[data-upstream=true] .cv-al-syllable{display:inline-block;background:none;text-shadow:none}
.cv-al-root[data-upstream=true] .cv-al-syllable::after{content:none}
.cv-al-root[data-upstream=true] .cv-al-backing{font-size:inherit;font-weight:inherit;opacity:1;margin:0;line-height:inherit}
.cv-al-root[data-upstream=true] .cv-al-backing-row{font-size:calc(var(--cv-al-size) * .75)}
.cv-al-root[data-upstream=true] .cv-al-row[data-opposite=true]{text-align:right}
.cv-al-root[data-upstream=true] .cv-al-copy[data-word-sync=false][data-lyric-active=true]{background:none;-webkit-text-fill-color:inherit}
/* A partial timed-word payload keeps its remaining phrases in the real Line
   engine. Their paint stays at phrase granularity inside the mixed container. */
.cv-al-root[data-upstream=true].SpicyRenderer .cv-al-scroller .SpicyLyricsScrollContainer[data-lyrics-type=Syllable] .line.cv-al-line-fallback[data-word-sync=false].Active{background-image:linear-gradient(var(--gradient-degrees),color-mix(in srgb,var(--cv-al-ink) calc(var(--gradient-alpha) * 100%),transparent) var(--gradient-position),color-mix(in srgb,var(--cv-al-ink) calc(var(--gradient-alpha-end) * 100%),transparent) calc(var(--gradient-position) + 20% + var(--gradient-offset)));scale:1.05}
/* Audio energy moves the whole active LRC phrase; it never fabricates word clocks. */
.cv-al-root[data-upstream=true][data-reduce-motion=false] .cv-al-row[data-word-sync=false][data-active=true]{transform:translate3d(0,calc(var(--cv-al-vocal,0) * -.8px),0);filter:drop-shadow(0 0 calc(var(--cv-al-vocal,0) * 8px) color-mix(in srgb,var(--cv-al-ink) calc(var(--cv-al-vocal,0) * 18%),transparent))}
/* Explicit Full strengthens only the whole-phrase audio envelope. The original
   Line scale/paint and every measured word remain owned by upstream Animate. */
.cv-al-root[data-upstream=true][data-reduce-motion=false][data-respect-system-motion=false] .cv-al-row[data-word-sync=false][data-active=true]{transform:translate3d(0,calc(var(--cv-al-vocal,0) * -1.1px),0) scale(calc(1 + var(--cv-al-vocal,0) * .004));filter:drop-shadow(0 0 calc(var(--cv-al-vocal,0) * 6px) color-mix(in srgb,var(--cv-al-ink) calc(var(--cv-al-vocal,0) * 20%),transparent));will-change:transform,filter}
/* Progress metadata stays outside the lyric flow and away from the bottom follow control. */
.cv-lyrics-preparation{--cv-al-status-size:.75rem;position:absolute;z-index:var(--cv-al-layer-controls);top:10px;right:12px;display:block;max-width:calc(100% - 24px);padding:5px 9px;border:1px solid color-mix(in srgb,var(--cv-al-ink) 12%,transparent);border-radius:999px;background:color-mix(in srgb,var(--cv-al-bg) 72%,transparent);color:color-mix(in srgb,var(--cv-al-ink) 82%,transparent);font-family:inherit;font-size:var(--cv-al-status-size);font-weight:500;line-height:1.35;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;pointer-events:none}
.cv-lyrics-preparation[hidden],.cv-lyrics-preparation:empty{display:none}
`;
  window.CvAnimatedLyrics = Object.freeze({ mount, normalize, css: () => CSS });
})();
