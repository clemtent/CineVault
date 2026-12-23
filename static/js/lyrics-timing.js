/* Local LRC normalisation, shared with app/core/lyrics_timing.py.
   Word timings exist only when enhanced-LRC markers provide them. */
(() => {
  'use strict';
  const MAX_BYTES = 2 * 1024 * 1024, MAX_TIME = 86400, MAX_LINES = 5000;
  const stamp = '(\\d{1,4}):([0-5]?\\d)(?:[.:](\\d{1,6}))?';
  const empty = () => ({ lrc: '', plain: '', synced: false, lines: [], sync_level: 'none', source: 'sidecar_lrc' });
  const clean = (text, trim = true) => {
    text = text.normalize('NFC').replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/g, '').replace(/\s+/g, ' ');
    if (text.length > 8192) throw new Error('line too long');
    return trim ? text.trim() : text;
  };
  const seconds = match => {
    const t = +match[1] * 60 + +match[2] + (match[3] ? +match[3] / 10 ** match[3].length : 0);
    if (t > MAX_TIME) throw new Error('time too large');
    return t;
  };
  const round = t => Math.round(t * 1e6) / 1e6;
  const presentation = line => {
    const annotations = [...line.text.matchAll(/\([^()\n]{1,160}\)|（[^（）\n]{1,160}）/g)].slice(0, 64).map(match => ({ text: match[0], type: 'parenthetical', presentationOnly: true }));
    if (annotations.length) line.annotations = annotations;
    const words = line.words || []; if (words.length < 2) return line;
    const groups = [], counts = new Map(); let group = 0, cursor = 0, previous = null;
    for (const word of words) {
      const text = word.text.trim(), start = line.text.indexOf(text, cursor);
      if (start < 0) return line;
      if (previous != null && /\s/.test(line.text.slice(previous, start))) group++;
      groups.push(group); counts.set(group, (counts.get(group) || 0) + 1); cursor = start + text.length; previous = cursor;
    }
    words.forEach((word, index) => { if (counts.get(groups[index]) > 1) word.group = groups[index]; });
    return line;
  };
  function parse(value) {
    const none = empty();
    try {
      if (typeof value !== 'string') return none;
      const text = value.replace(/^\ufeff+/, '');
      if (text.includes('\0') || text.length > MAX_BYTES || (typeof TextEncoder !== 'undefined' && new TextEncoder().encode(text).length > MAX_BYTES)) return none;
      const offsets = [...text.matchAll(/\[offset:\s*([+-]?\d{1,9})\s*\]/gi)];
      const offset = offsets.length ? +offsets[offsets.length - 1][1] / 1000 : 0;
      if (Math.abs(offset) > MAX_TIME) return none;
      const lines = [], plain = [];
      for (const raw of text.split(/\r\n?|\n/)) {
        const stamps = [...raw.matchAll(new RegExp('\\[' + stamp + '\\]', 'g'))];
        const payload = raw.replace(new RegExp('\\[' + stamp + '\\]', 'g'), '').replace(/\[(?:ar|al|ti|au|by|re|ve|length|offset):[^\]]*\]/gi, '');
        const marks = [...payload.matchAll(new RegExp('<' + stamp + '>', 'g'))];
        const lyric = clean(payload.replace(new RegExp('<' + stamp + '>', 'g'), ''));
        if (!stamps.length) { if (lyric) plain.push(lyric); if (plain.length > MAX_LINES) return none; continue; }
        if (!lyric) { stamps.forEach(time => lines.push({ t: Math.max(0, seconds(time) - offset), text: '' })); if (lines.length > MAX_LINES) return none; continue; }
        const base = seconds(stamps[0]);
        for (const time of stamps) {
          const delta = seconds(time) - base, line = { t: Math.max(0, seconds(time) - offset), text: lyric };
          if (marks.length && !clean(payload.slice(0, marks[0].index))) {
            const words = [];
            marks.forEach((mark, index) => {
              const next = marks[index + 1], text = clean(payload.slice(mark.index + mark[0].length, next ? next.index : payload.length), false);
              if (!text.trim()) return;
              const word = { t: Math.max(0, seconds(mark) + delta - offset), text };
              if (next) { const end = seconds(next) + delta - offset; if (end > word.t) word.end = end; }
              words.push(word);
            });
            if (words.length && words.every((word, index) => !index || words[index - 1].t <= word.t)) {
              words[0].text = words[0].text.trimStart(); words[words.length - 1].text = words[words.length - 1].text.trimEnd(); line.words = words;
              words.forEach((word, index) => { if (index && words[index - 1].text.endsWith(' ')) word.text = word.text.trimStart(); });
              const last = marks[marks.length - 1];
              if (!clean(payload.slice(last.index + last[0].length))) { const end = seconds(last) + delta - offset; if (end > line.t) line.end = end; }
            }
          }
          lines.push(line); if (lines.length > MAX_LINES) return none;
        }
      }
      if (!lines.length) {
        if (plain.length > MAX_LINES) return none;
        return { ...none, plain: plain.join('\n'), lines: plain.map(text => presentation({ t: -1, text })) };
      }
      lines.sort((a, b) => a.t - b.t);
      let nextStart;
      for (let i = lines.length - 1; i >= 0; i--) {
        if (i + 1 < lines.length && lines[i + 1].t > lines[i].t) nextStart = lines[i + 1].t;
        if (!('end' in lines[i]) && nextStart !== undefined) lines[i].end = nextStart;
      }
      for (const line of lines) {
        line.t = round(line.t);
        (line.words || []).forEach((word, index, words) => {
          word.t = round(word.t);
          if (!('end' in word)) { const end = words[index + 1]?.t ?? line.end; if (end !== undefined && end > word.t) word.end = end; }
          if ('end' in word) { if (word.end <= word.t) delete word.end; else word.end = round(word.end); }
        });
        if ('end' in line) { if (line.end <= line.t) delete line.end; else line.end = round(line.end); }
        presentation(line);
      }
      return { lrc: text, plain: '', synced: true, lines, sync_level: lines.some(line => line.words?.length) ? 'word' : 'line', source: 'sidecar_lrc' };
    } catch (_) { return none; }
  }
  window.CvLyricsTiming = Object.freeze({ parse, parseLrc: value => parse(value).lines });
})();
