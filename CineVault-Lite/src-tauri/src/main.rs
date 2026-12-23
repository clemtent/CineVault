//! CinéVault Lite — application de bureau légère (Windows & macOS), écrite en Rust.
//!
//! * Fenêtre native via Tauri 2 + la WebView du système (aucun Chromium embarqué).
//! * Un relais HTTP local (voir `proxy.rs`) sert l'interface et relaie l'API du
//!   serveur CinéVault de la maison.
//! * L'interface (`ui/`) est un style « streaming » sobre : aucun effet de verre,
//!   aucun flou, aucune animation lourde — pensée pour les PC peu puissants.

#![cfg_attr(all(not(debug_assertions), target_os = "windows"), windows_subsystem = "windows")]

mod config;
mod proxy;

use std::time::Duration;
use tauri::{Manager, WebviewUrl, WebviewWindowBuilder};

fn main() {
    tauri::Builder::default()
        .setup(|app| {
            let handle = app.handle().clone();
            let cfg_dir = app
                .path()
                .app_config_dir()
                .unwrap_or_else(|_| std::env::temp_dir().join("cinevault-lite"));
            let shared = proxy::Inner::new(handle.clone(), cfg_dir.join("lite.json"));
            let key = shared.key.clone();
            let port = tauri::async_runtime::block_on(proxy::start(shared))?;

            let url: tauri::Url = format!("http://127.0.0.1:{port}/?k={key}").parse()?;
            let builder = WebviewWindowBuilder::new(app, "main", WebviewUrl::External(url))
                .title("CinéVault Lite")
                .inner_size(1280.0, 780.0)
                .min_inner_size(880.0, 540.0)
                .center()
                .visible(false);

            // Windows (WebView2) : lecture automatique de l'épisode suivant / de la file
            // musicale sans geste. On garde les options par défaut de Tauri.
            #[cfg(target_os = "windows")]
            let builder = builder.additional_browser_args(
                "--disable-features=msWebOOUI,msPdfOOUI,msSmartScreenProtection \
                 --autoplay-policy=no-user-gesture-required",
            );

            let window = builder.build()?;

            // Filet : si l'interface ne s'est pas annoncée, on montre quand même la fenêtre.
            tauri::async_runtime::spawn(async move {
                tokio::time::sleep(Duration::from_millis(2500)).await;
                if !window.is_visible().unwrap_or(true) {
                    let _ = window.show();
                    let _ = window.set_focus();
                }
            });
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("erreur au lancement de CinéVault Lite");
}
