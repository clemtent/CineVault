/* api.js — accès au serveur CinéVault à travers le relais local de l'application Rust.
   Toutes les routes sont RELATIVES (/api/…) : le relais (127.0.0.1) les transmet au
   serveur de la maison. `API` est aussi l'objet attendu par player-engine.js
   (streamUrl, streamCheck, withTk). */
"use strict";

const Lite = {
  key: "",
  state: null,
  init() {
    const u = new URL(location.href);
    const k = u.searchParams.get("k");
    if (k) {
      try { sessionStorage.setItem("lite_key", k); } catch (_) {}
      u.searchParams.delete("k");
      history.replaceState(null, "", u.pathname + u.search + u.hash);
    }
    try { this.key = k || sessionStorage.getItem("lite_key") || ""; } catch (_) { this.key = k || ""; }
  },
  async call(path, body, method) {
    const r = await fetch("/lite/" + path, {
      method: method || (body ? "POST" : "GET"),
      headers: { "Content-Type": "application/json", "X-Lite-Key": this.key },
      body: body ? JSON.stringify(body) : undefined,
    });
    return r.json();
  },
  async load(probe) { this.state = await this.call("state" + (probe ? "?probe=1" : "")); return this.state; },
  setToken(token) { if (this.state) this.state.token = token || ""; return this.call("token", { token: token || "" }); },
  savePrefs() { return this.call("prefs", { prefs: this.state ? this.state.prefs : {} }); },
  pref(k, d) { const p = this.state && this.state.prefs; return p && p[k] !== undefined ? p[k] : d; },
  setPref(k, v) { if (!this.state) return; this.state.prefs = this.state.prefs || {}; this.state.prefs[k] = v; this.savePrefs().catch(() => {}); },
  window(action) { return this.call("window", { action }).catch(() => ({})); },
};
Lite.init();

const API = {
  BASE: "",
  token() { return (Lite.state && Lite.state.token) || ""; },
  _sidVal: "",
  _sid() {
    if (!this._sidVal) {
      const a = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-";
      let s = ""; for (let i = 0; i < 16; i++) s += a[Math.floor(Math.random() * a.length)];
      this._sidVal = s;
    }
    return this._sidVal;
  },
  headers(json) {
    const h = {};
    if (json !== false) h["Content-Type"] = "application/json";
    const t = this.token();
    if (t) h["X-Auth-Token"] = t;
    return h;
  },
  async req(method, path, body, opts) {
    const o = opts || {};
    const ctl = o.timeout ? new AbortController() : null;
    const timer = ctl ? setTimeout(() => ctl.abort(), o.timeout) : 0;
    let r;
    try {
      r = await fetch(path, {
        method, headers: this.headers(), signal: ctl ? ctl.signal : undefined,
        body: body === undefined ? undefined : JSON.stringify(body),
      });
    } finally { if (timer) clearTimeout(timer); }
    if (r.status === 401 && this.token() && !/\/api\/auth\//.test(path)) this._maybeExpired();
    let data = null;
    const ct = r.headers.get("content-type") || "";
    if (ct.includes("json")) { try { data = await r.json(); } catch (_) { data = null; } }
    else { try { data = await r.text(); } catch (_) { data = null; } }
    if (!r.ok && !o.raw) {
      const err = new Error((data && data.error) || (r.status + " " + r.statusText));
      err.status = r.status; err.data = data;
      throw err;
    }
    return o.raw ? { status: r.status, data, headers: r.headers } : data;
  },
  get(p, o) { return this.req("GET", p, undefined, o); },
  post(p, b, o) { return this.req("POST", p, b || {}, o); },
  put(p, b, o) { return this.req("PUT", p, b || {}, o); },
  del(p, o) { return this.req("DELETE", p, undefined, o); },
  q(obj) {
    const s = Object.entries(obj).filter(([, v]) => v !== undefined && v !== null && v !== "")
      .map(([k, v]) => encodeURIComponent(k) + "=" + encodeURIComponent(v)).join("&");
    return s ? "?" + s : "";
  },

  _expChecking: false,
  async _maybeExpired() {
    if (this._expChecking) return;
    this._expChecking = true;
    try {
      const r = await fetch("/api/auth/me", { headers: this.headers() });
      if (r.status === 401) window.dispatchEvent(new CustomEvent("cv:auth-expired"));
    } catch (_) {} finally { setTimeout(() => { this._expChecking = false; }, 5000); }
  },

  /* ── Jeton sur les URL média (contrat C1) ── */
  withTk(url) {
    if (!url || typeof url !== "string" || !url.startsWith("/api/")) return url;
    if (/[?&]tk=/.test(url)) return url;
    const t = this.token();
    return t ? url + (url.includes("?") ? "&" : "?") + "tk=" + encodeURIComponent(t) : url;
  },
  img(path, size) {
    if (!path) return "";
    if (/^https?:/.test(path)) return path;
    return `/api/image?path=${encodeURIComponent(path)}&size=${size || "w342"}`;
  },

  _hevc: null,
  hevcSupported() {
    if (this._hevc !== null) return this._hevc;
    const types = ['video/mp4; codecs="hvc1.1.6.L153.B0"', 'video/mp4; codecs="hev1.1.6.L93.B0"'];
    let ok = false;
    try { const v = document.createElement("video"); ok = types.some(t => v.canPlayType(t) !== ""); } catch (_) {}
    if (!ok && window.MediaSource && MediaSource.isTypeSupported) { try { ok = types.some(t => MediaSource.isTypeSupported(t)); } catch (_) {} }
    return (this._hevc = ok);
  },
  _av1: null,
  av1Supported() {
    if (this._av1 !== null) return this._av1;
    const types = ['video/mp4; codecs="av01.0.08M.08"'];
    let ok = false;
    try { const v = document.createElement("video"); ok = types.some(t => v.canPlayType(t) !== ""); } catch (_) {}
    if (!ok && window.MediaSource && MediaSource.isTypeSupported) { try { ok = types.some(t => MediaSource.isTypeSupported(t)); } catch (_) {} }
    return (this._av1 = ok);
  },

  /* Utilisés par player-engine.js */
  streamUrl(filePath, startSec = 0, audioIdx = null, quality = "native", compat = false) {
    let url = `/api/stream?path=${encodeURIComponent(filePath)}`;
    if (startSec > 0) url += `&t=${Math.floor(startSec)}`;
    if (audioIdx !== null && audioIdx !== undefined) url += `&audio=${audioIdx}`;
    if (quality && quality !== "native") url += `&quality=${encodeURIComponent(quality)}`;
    if (compat) url += "&compat=1";
    else url += `&hevc=${this.hevcSupported() ? 1 : 0}&av1=${this.av1Supported() ? 1 : 0}`;
    url += `&sid=${this._sid()}`;
    return this.withTk(url);
  },
  async streamCheck(fp, opts = {}, timeoutMs = 0) {
    let q = `/api/stream/check?path=${encodeURIComponent(fp)}`;
    if (opts.t > 0) q += `&t=${Math.floor(opts.t)}`;
    if (opts.audio !== null && opts.audio !== undefined) q += `&audio=${opts.audio}`;
    if (opts.quality && opts.quality !== "native") q += `&quality=${encodeURIComponent(opts.quality)}`;
    if (opts.compat) q += "&compat=1";
    else q += `&hevc=${this.hevcSupported() ? 1 : 0}&av1=${this.av1Supported() ? 1 : 0}`;
    const ctl = timeoutMs > 0 ? new AbortController() : null;
    const timer = ctl ? setTimeout(() => ctl.abort(), timeoutMs) : 0;
    try {
      const r = await fetch(q, { headers: this.headers(), signal: ctl ? ctl.signal : undefined });
      let data = null;
      try { data = await r.json(); } catch (_) { data = null; }
      if (!data || typeof data !== "object" || data.lite_proxy) return { _unsupported: true, _http: r.status };
      data._http = r.status;
      const mode = r.headers.get("X-Stream-Mode"), start = r.headers.get("X-Stream-Start");
      if (mode && data.mode == null) data.mode = mode;
      if (start != null && start !== "" && data.start == null) data.start = Number(start);
      return data;
    } finally { if (timer) clearTimeout(timer); }
  },

  /* ── Raccourcis ── */
  musicCover(id) { return id ? this.withTk(`/api/music/cover/${encodeURIComponent(id)}`) : ""; },
  musicStream(id) { return this.withTk(`/api/music/stream/${encodeURIComponent(id)}`); },
  artistImg(name) { return name ? this.withTk(`/api/music/artist-image?name=${encodeURIComponent(name)}`) : ""; },
  frameUrl(path, t, w) { return this.withTk(`/api/frame?path=${encodeURIComponent(path)}&t=${Math.round(t)}&w=${w || 240}`); },

  newSession(prefix) { return (prefix || "lite") + "-" + Date.now().toString(36) + "-" + Math.random().toString(36).slice(2, 10); },
  saveProgress(kind, path, position, duration, sessionId, playing) {
    return this.req("POST", `/api/${kind}/progress?path=${encodeURIComponent(path)}`, {
      position: Math.floor(position), duration: Math.floor(duration), session_id: sessionId, playing: !!playing,
    }, { raw: true, timeout: 12000 }).catch(() => null);
  },
};
