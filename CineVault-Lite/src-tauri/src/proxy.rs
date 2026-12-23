//! Relais local de CinéVault Lite.
//!
//! La fenêtre affiche `http://127.0.0.1:<port>/`, servi par ce module :
//!   * `/` et les fichiers de l'interface (dossier `ui/`, embarqué dans l'exécutable) ;
//!   * `/api/…` et `/static/…` relayés tels quels (méthode, en-têtes, plages d'octets,
//!     flux continus) vers le serveur CinéVault de la maison ;
//!   * `/lite/…` : petites commandes de l'application (adresse du serveur, jeton,
//!     préférences, plein écran), protégées par une clé aléatoire propre au lancement.
//!
//! Tout passe donc par la même origine : aucun problème de CORS, de contenu mixte
//! (http dans une page sécurisée) ni d'App Transport Security sous macOS, et le même
//! code fonctionne à l'identique sous Windows et sous macOS.

use crate::config::{normalize_url, replace_ipv4_host, Config};
use axum::{
    body::{to_bytes, Body},
    extract::{Request, State},
    http::{header, HeaderMap, HeaderName, HeaderValue, Method, StatusCode},
    response::{IntoResponse, Response},
    routing::{get, post},
    Json, Router,
};
use serde::Deserialize;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tauri::{AppHandle, Manager};
use tokio::sync::RwLock;

pub struct Inner {
    pub cfg: RwLock<Config>,
    pub cfg_path: PathBuf,
    pub client: reqwest::Client,
    pub app: AppHandle,
    pub key: String,
    pub reachable: AtomicBool,
    pub last_pick: AtomicU64,
}

pub type Shared = Arc<Inner>;

impl Inner {
    pub fn new(app: AppHandle, cfg_path: PathBuf) -> Shared {
        let cfg = Config::load(&cfg_path);
        let client = reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(10))
            .redirect(reqwest::redirect::Policy::none())
            .pool_idle_timeout(Duration::from_secs(60))
            .tcp_nodelay(true)
            .user_agent(concat!("CineVaultLite/", env!("CARGO_PKG_VERSION")))
            .build()
            .expect("client HTTP");
        #[cfg_attr(not(debug_assertions), allow(unused_mut))]
        let mut key: String = {
            use rand::Rng;
            let mut rng = rand::thread_rng();
            (0..32).map(|_| format!("{:x}", rng.gen::<u8>() % 16)).collect()
        };
        // Version de développement uniquement : clé fixe pour tester l'interface dans un
        // navigateur (jamais dans l'exécutable final, compilé en mode release).
        #[cfg(debug_assertions)]
        if let Ok(k) = std::env::var("CV_LITE_DEV_KEY") {
            if k.len() >= 8 {
                key = k;
            }
        }
        Arc::new(Inner {
            cfg: RwLock::new(cfg),
            cfg_path,
            client,
            app,
            key,
            reachable: AtomicBool::new(false),
            last_pick: AtomicU64::new(0),
        })
    }

    async fn save(&self) {
        let cfg = self.cfg.read().await.clone();
        cfg.save(&self.cfg_path);
    }
}

/// `GET <base>/api/ping` : n'importe quelle réponse < 500 prouve que CinéVault répond.
async fn ping(client: &reqwest::Client, base: &str) -> bool {
    let fut = client.get(format!("{base}/api/ping")).timeout(Duration::from_millis(2500)).send();
    matches!(fut.await, Ok(r) if r.status().as_u16() < 500)
}

/// Essaie toutes les adresses connues EN PARALLÈLE et garde la meilleure (locale d'abord).
pub async fn pick_server(s: &Shared) -> bool {
    let cands = s.cfg.read().await.candidates();
    let checks = cands.iter().map(|u| ping(&s.client, u));
    let results = futures_util::future::join_all(checks).await;
    let chosen = cands.iter().zip(results).find(|(_, ok)| *ok).map(|(u, _)| u.clone());
    let ok = chosen.is_some();
    if let Some(u) = chosen {
        let mut c = s.cfg.write().await;
        if c.active_url != u {
            c.active_url = u;
            drop(c);
            s.save().await;
        }
    } else if s.cfg.read().await.active_url.is_empty() {
        let mut c = s.cfg.write().await;
        c.active_url = c.public_url.clone();
    }
    s.reachable.store(ok, Ordering::Relaxed);
    ok
}

/// Démarre le relais : port fixe 47821 si libre (stable entre les lancements), sinon un
/// port libre quelconque. Renvoie le port choisi.
pub async fn start(s: Shared) -> std::io::Result<u16> {
    let listener = match tokio::net::TcpListener::bind(("127.0.0.1", 47821)).await {
        Ok(l) => l,
        Err(_) => tokio::net::TcpListener::bind(("127.0.0.1", 0)).await?,
    };
    let port = listener.local_addr()?.port();
    let app = Router::new()
        .route("/lite/state", get(lite_state))
        .route("/lite/connect", post(lite_connect))
        .route("/lite/token", post(lite_token))
        .route("/lite/prefs", post(lite_prefs))
        .route("/lite/learn-ip", post(lite_learn_ip))
        .route("/lite/window", post(lite_window))
        .fallback(dispatch)
        .with_state(s.clone());
    tauri::async_runtime::spawn(async move {
        if let Err(e) = axum::serve(listener, app).await {
            eprintln!("[lite] relais arrêté : {e}");
        }
    });
    // Choix du serveur en tâche de fond : la fenêtre s'ouvre tout de suite.
    let s2 = s.clone();
    tauri::async_runtime::spawn(async move {
        pick_server(&s2).await;
    });
    Ok(port)
}

// ── Commandes /lite ────────────────────────────────────────────────────────────

fn authorized(s: &Shared, headers: &HeaderMap) -> bool {
    headers.get("x-lite-key").and_then(|v| v.to_str().ok()) == Some(s.key.as_str())
}

fn forbidden() -> Response {
    (StatusCode::FORBIDDEN, Json(json!({"ok": false, "error": "clé locale invalide"}))).into_response()
}

async fn state_json(s: &Shared) -> Value {
    let c = s.cfg.read().await;
    json!({
        "ok": true,
        "version": env!("CARGO_PKG_VERSION"),
        "platform": std::env::consts::OS,
        "base": c.active_url,
        "reachable": s.reachable.load(Ordering::Relaxed),
        "public_url": c.public_url,
        "local_url": c.local_url,
        "token": c.token,
        "prefs": c.prefs,
    })
}

#[derive(Deserialize)]
struct StateQuery {
    #[serde(default)]
    probe: Option<String>,
}

async fn lite_state(
    State(s): State<Shared>,
    headers: HeaderMap,
    axum::extract::Query(q): axum::extract::Query<StateQuery>,
) -> Response {
    if !authorized(&s, &headers) {
        return forbidden();
    }
    if q.probe.is_some() {
        pick_server(&s).await;
    }
    Json(state_json(&s).await).into_response()
}

#[derive(Deserialize)]
struct ConnectBody {
    #[serde(default)]
    public_url: String,
    #[serde(default)]
    local_url: String,
}

async fn lite_connect(State(s): State<Shared>, headers: HeaderMap, Json(b): Json<ConnectBody>) -> Response {
    if !authorized(&s, &headers) {
        return forbidden();
    }
    let public = normalize_url(&b.public_url);
    let local = normalize_url(&b.local_url);
    if public.is_none() && local.is_none() {
        return (StatusCode::BAD_REQUEST, Json(json!({"ok": false, "error": "Adresse invalide."}))).into_response();
    }
    {
        let mut c = s.cfg.write().await;
        c.public_url = public.unwrap_or_default();
        c.local_url = local.unwrap_or_default();
        c.active_url.clear();
    }
    let ok = pick_server(&s).await;
    s.save().await;
    let mut st = state_json(&s).await;
    st["ok"] = json!(ok);
    if !ok {
        st["error"] = json!("Aucune des adresses ne répond. Vérifie que le serveur est allumé et accessible.");
    }
    Json(st).into_response()
}

#[derive(Deserialize)]
struct TokenBody {
    #[serde(default)]
    token: String,
}

async fn lite_token(State(s): State<Shared>, headers: HeaderMap, Json(b): Json<TokenBody>) -> Response {
    if !authorized(&s, &headers) {
        return forbidden();
    }
    s.cfg.write().await.token = b.token.trim().to_string();
    s.save().await;
    Json(json!({"ok": true})).into_response()
}

async fn lite_prefs(State(s): State<Shared>, headers: HeaderMap, Json(b): Json<Value>) -> Response {
    if !authorized(&s, &headers) {
        return forbidden();
    }
    if let Some(p) = b.get("prefs").filter(|p| p.is_object()) {
        s.cfg.write().await.prefs = p.clone();
        s.save().await;
    }
    Json(json!({"ok": true})).into_response()
}

#[derive(Deserialize)]
struct LearnIp {
    #[serde(default)]
    ip: String,
}

/// La box change d'IP publique de temps en temps : le serveur la donne
/// (`/api/server/addresses`), on met l'adresse publique à jour (domaine gardé tel quel).
async fn lite_learn_ip(State(s): State<Shared>, headers: HeaderMap, Json(b): Json<LearnIp>) -> Response {
    if !authorized(&s, &headers) {
        return forbidden();
    }
    let changed = {
        let mut c = s.cfg.write().await;
        match replace_ipv4_host(&c.public_url, b.ip.trim()) {
            Some(n) => {
                if c.active_url == c.public_url {
                    c.active_url = n.clone();
                }
                c.public_url = n;
                true
            }
            None => false,
        }
    };
    if changed {
        s.save().await;
    }
    Json(json!({"ok": true, "changed": changed})).into_response()
}

#[derive(Deserialize)]
struct WindowBody {
    #[serde(default)]
    action: String,
}

async fn lite_window(State(s): State<Shared>, headers: HeaderMap, Json(b): Json<WindowBody>) -> Response {
    if !authorized(&s, &headers) {
        return forbidden();
    }
    let Some(w) = s.app.get_webview_window("main") else {
        return Json(json!({"ok": false})).into_response();
    };
    if b.action == "show" {
        // L'interface est peinte : on montre la fenêtre (évite le flash blanc au lancement).
        let _ = w.show();
        let _ = w.set_focus();
        return Json(json!({"ok": true})).into_response();
    }
    let cur = w.is_fullscreen().unwrap_or(false);
    let want = match b.action.as_str() {
        "fullscreen" => Some(true),
        "windowed" => Some(false),
        "toggle" => Some(!cur),
        _ => None,
    };
    if let Some(f) = want {
        let _ = w.set_fullscreen(f);
    }
    Json(json!({"ok": true, "fullscreen": want.unwrap_or(cur)})).into_response()
}

// ── Interface + relais ────────────────────────────────────────────────────────

async fn dispatch(State(s): State<Shared>, req: Request) -> Response {
    let path = req.uri().path();
    if path.starts_with("/api/") || path.starts_with("/static/") {
        return proxy(s, req).await;
    }
    serve_ui(&s, path)
}

fn serve_ui(s: &Shared, path: &str) -> Response {
    let rel = path.trim_start_matches('/');
    let rel = if rel.is_empty() { "index.html" } else { rel };
    let resolver = s.app.asset_resolver();
    let asset = resolver.get(rel.to_string()).or_else(|| {
        // Route inconnue (ex. rechargement) → l'application d'une seule page.
        if rel.contains('.') { None } else { resolver.get("index.html".to_string()) }
    });
    match asset {
        Some(a) => {
            let mut r = Response::new(Body::from(a.bytes));
            if let Ok(v) = HeaderValue::from_str(&a.mime_type) {
                r.headers_mut().insert(header::CONTENT_TYPE, v);
            }
            r.headers_mut().insert(header::CACHE_CONTROL, HeaderValue::from_static("no-cache"));
            r
        }
        None => (StatusCode::NOT_FOUND, "introuvable").into_response(),
    }
}

/// En-têtes « de saut » (propres à UNE connexion) : jamais retransmis.
fn hop_by_hop(name: &HeaderName) -> bool {
    matches!(
        name.as_str(),
        "connection"
            | "keep-alive"
            | "proxy-authenticate"
            | "proxy-authorization"
            | "te"
            | "trailer"
            | "transfer-encoding"
            | "upgrade"
            | "host"
            | "x-lite-key"
    )
}

fn proxy_error(status: StatusCode, msg: &str) -> Response {
    let mut r = (status, Json(json!({"ok": false, "error": msg, "lite_proxy": true}))).into_response();
    r.headers_mut().insert("x-lite-proxy", HeaderValue::from_static("down"));
    r
}

async fn proxy(s: Shared, req: Request) -> Response {
    let base = s.cfg.read().await.active_url.clone();
    if base.is_empty() {
        return proxy_error(StatusCode::SERVICE_UNAVAILABLE, "Aucun serveur configuré.");
    }
    let pq = req.uri().path_and_query().map(|p| p.as_str().to_string()).unwrap_or_else(|| "/".into());
    let url = format!("{base}{pq}");
    let method = req.method().clone();
    let mut headers = HeaderMap::new();
    for (k, v) in req.headers() {
        if !hop_by_hop(k) {
            headers.append(k.clone(), v.clone());
        }
    }
    let mut rb = s.client.request(method.clone(), &url).headers(headers);
    if !(method == Method::GET || method == Method::HEAD || method == Method::OPTIONS) {
        // Corps des requêtes d'écriture (JSON, envoi d'avatar) : petits, lus d'un bloc.
        match to_bytes(req.into_body(), 64 * 1024 * 1024).await {
            Ok(b) => rb = rb.body(b),
            Err(_) => return proxy_error(StatusCode::PAYLOAD_TOO_LARGE, "Envoi trop volumineux."),
        }
    }
    match rb.send().await {
        Ok(up) => {
            let status = up.status();
            let mut builder = Response::builder().status(status);
            if let Some(h) = builder.headers_mut() {
                for (k, v) in up.headers() {
                    if !hop_by_hop(k) {
                        h.append(k.clone(), v.clone());
                    }
                }
            }
            s.reachable.store(true, Ordering::Relaxed);
            // Corps relayé AU FIL DE L'EAU (films, musique, HLS) : rien n'est gardé en mémoire.
            builder
                .body(Body::from_stream(up.bytes_stream()))
                .unwrap_or_else(|_| proxy_error(StatusCode::BAD_GATEWAY, "Réponse invalide du serveur."))
        }
        Err(e) => {
            if e.is_connect() || e.is_timeout() {
                s.reachable.store(false, Ordering::Relaxed);
                // Bascule automatique local ↔ public (au plus une recherche toutes les 5 s).
                let now = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| d.as_secs())
                    .unwrap_or(0);
                let last = s.last_pick.load(Ordering::Relaxed);
                if now.saturating_sub(last) >= 5
                    && s.last_pick.compare_exchange(last, now, Ordering::Relaxed, Ordering::Relaxed).is_ok()
                {
                    let s2 = s.clone();
                    tauri::async_runtime::spawn(async move {
                        pick_server(&s2).await;
                    });
                }
            }
            proxy_error(StatusCode::BAD_GATEWAY, "Serveur CinéVault injoignable.")
        }
    }
}
