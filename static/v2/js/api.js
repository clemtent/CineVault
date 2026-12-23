// Client des API CinéVault (mêmes routes que l'appli : rien de neuf côté serveur pour lire).
// Le jeton est partagé avec l'ancienne interface (localStorage cv_token).

const TOKEN_KEY = "cv_token";
export const token = () => { try { return localStorage.getItem(TOKEN_KEY) || ""; } catch { return ""; } };
export const setToken = (t) => { try { t ? localStorage.setItem(TOKEN_KEY, t) : localStorage.removeItem(TOKEN_KEY); } catch {} };

export class AuthError extends Error {}

async function request(method, path, body) {
  const headers = { "Content-Type": "application/json" };
  const t = token();
  if (t) headers["X-Auth-Token"] = t;
  const r = await fetch(path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  if (r.status === 401) throw new AuthError("auth");
  let data = null;
  try { data = await r.json(); } catch { data = null; }
  if (!r.ok) {
    const e = new Error((data && (data.error || data.message)) || `${r.status}`);
    e.status = r.status;
    throw e;
  }
  return data;
}
export const get = (p) => request("GET", p);
export const post = (p, b) => request("POST", p, b ?? {});

// Petit cache mémoire : les listes complètes (films, séries) servent à l'accueil, aux
// bibliothèques et à la recherche ; on ne les retélécharge pas à chaque page.
const memo = new Map();
export function cached(key, ttlMs, loader) {
  const hit = memo.get(key);
  if (hit && Date.now() - hit.at < ttlMs) return hit.promise;
  const promise = loader().catch((e) => { memo.delete(key); throw e; });
  memo.set(key, { at: Date.now(), promise });
  return promise;
}
export const invalidate = (prefix) => { for (const k of memo.keys()) if (k.startsWith(prefix)) memo.delete(k); };

const q = encodeURIComponent;
export const api = {
  login: (username, password) => post("/api/auth/login", { username, password }),
  logout: () => post("/api/auth/logout").catch(() => null),
  me: () => get("/api/auth/me"),
  home: () => cached("home", 60_000, () => get("/api/home")),
  inProgress: () => get("/api/in-progress"),
  movies: () => cached("movies", 120_000, () => get("/api/movies")),
  series: () => cached("series", 120_000, () => get("/api/series")),
  movie: (fp) => get(`/api/movies/detail?path=${q(fp)}`),
  show: (key) => get(`/api/series/detail?key=${q(key)}`),
  favorite: (fp, fav) => post("/api/movies/favorite", { file_path: fp, favorite: fav }),
  showFavorite: (key, fav) => post("/api/series/favorite", { show_key: key, favorite: fav }),
  watchStatus: (fp, status) => post("/api/movies/watch-status", { file_path: fp, status }),
  progress: (fp) => get(`/api/movies/progress?path=${q(fp)}`),
  saveProgress: (fp, position, duration, { episode = false, ...extra } = {}) =>
    post(`/api/${episode ? "series" : "movies"}/progress?path=${q(fp)}`, { ...extra, position, duration }),
  streamCheck: (fp, t = 0) => get(`/api/stream/check?path=${q(fp)}${t > 0 ? `&t=${Math.floor(t)}` : ""}${qualityParam() ? `&quality=${qualityParam()}` : ""}&hevc=${hevc() ? 1 : 0}&av1=0`),
  features: () => cached("features", 300_000, () => get("/api/features").catch(() => ({ plan: "free", features: {} }))),
};

export function image(path, size = "w342") {
  if (!path) return "";
  if (/^https?:/.test(path)) return path;
  return `/api/image?path=${q(path)}&size=${size}`;
}

let sid = "";
function streamSid() {
  if (sid) return sid;
  const a = new Uint8Array(12);
  crypto.getRandomValues(a);
  sid = "v" + Array.from(a, (b) => b.toString(16).padStart(2, "0")).join("").slice(0, 22);
  return sid;
}

let hevcOk = null;
export function hevc() {
  if (hevcOk !== null) return hevcOk;
  try {
    hevcOk = ["video/mp4; codecs=\"hvc1.1.6.L150.B0\"", "video/mp4; codecs=\"hev1.1.6.L150.B0\""]
      .some((t) => window.MediaSource && MediaSource.isTypeSupported(t));
  } catch { hevcOk = false; }
  return hevcOk;
}

// Une balise <video> n'envoie pas d'en-tête : jeton dans l'URL (routes /api/ seulement).
// Réglage « Qualité » (Réglages › Lecture) : auto = la meilleure que le navigateur lit.
export function qualityParam() {
  const v = (() => { try { return localStorage.getItem("cv2_quality") || "auto"; } catch { return "auto"; } })();
  return v === "1080" ? "1080p" : v === "720" ? "720p" : "";
}

export function streamUrl(fp, t = 0) {
  let url = `/api/stream?path=${q(fp)}`;
  if (t > 0) url += `&t=${Math.floor(t)}`;
  if (qualityParam()) url += `&quality=${qualityParam()}`;
  url += `&hevc=${hevc() ? 1 : 0}&av1=0&sid=${streamSid()}`;
  const tk = token();
  return tk ? `${url}&tk=${q(tk)}` : url;
}
