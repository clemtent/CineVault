//! Réglages persistants de CinéVault Lite (fichier `lite.json` du dossier de config
//! de l'utilisateur : %APPDATA%\ca.cinevault.lite sous Windows,
//! ~/Library/Application Support/ca.cinevault.lite sous macOS).

use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// Adresses connues du serveur de la maison (mêmes valeurs que la version Electron).
pub const DEFAULT_PUBLIC_URL: &str = "";
pub const DEFAULT_LOCAL_URL: &str = "http://127.0.0.1:5174";
pub const DEFAULT_PORT: u16 = 5174;

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct Config {
    /// Adresse publique (hors de la maison) : IP:port ou URL https complète.
    #[serde(default)]
    pub public_url: String,
    /// Adresse locale (réseau de la maison), facultative.
    #[serde(default)]
    pub local_url: String,
    /// Dernière adresse qui a répondu.
    #[serde(default)]
    pub active_url: String,
    /// Jeton de session CinéVault (X-Auth-Token).
    #[serde(default)]
    pub token: String,
    /// Préférences de l'interface (qualité, sous-titres, lecture auto…), libres.
    #[serde(default)]
    pub prefs: serde_json::Value,
}

impl Config {
    pub fn load(path: &Path) -> Config {
        let mut cfg: Config = std::fs::read_to_string(path)
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default();
        if cfg.public_url.is_empty() && cfg.local_url.is_empty() {
            cfg.public_url = DEFAULT_PUBLIC_URL.to_string();
            cfg.local_url = DEFAULT_LOCAL_URL.to_string();
        }
        if !cfg.prefs.is_object() {
            cfg.prefs = serde_json::json!({});
        }
        cfg
    }

    pub fn save(&self, path: &PathBuf) {
        if let Some(dir) = path.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        if let Ok(s) = serde_json::to_string_pretty(self) {
            // Écriture atomique : fichier temporaire puis renommage.
            let tmp = path.with_extension("json.tmp");
            if std::fs::write(&tmp, s).is_ok() {
                let _ = std::fs::rename(&tmp, path);
            }
        }
    }

    /// Adresses à essayer, dans l'ordre de préférence (réseau local d'abord : plus rapide).
    pub fn candidates(&self) -> Vec<String> {
        let mut out: Vec<String> = Vec::new();
        for u in [&self.local_url, &self.active_url, &self.public_url] {
            if !u.is_empty() && !out.contains(u) {
                out.push(u.clone());
            }
        }
        out
    }
}

/// Normalise une adresse saisie : « 1.2.3.4 » → « http://1.2.3.4:5174 »,
/// « 1.2.3.4:8080 » → « http://1.2.3.4:8080 », URL complète gardée (sans « / » final).
/// `None` si l'adresse est invalide.
pub fn normalize_url(input: &str) -> Option<String> {
    let s = input.trim().trim_end_matches('/');
    if s.is_empty() {
        return None;
    }
    let has_scheme = s.starts_with("http://") || s.starts_with("https://");
    if !has_scheme && s.contains("://") {
        return None; // autre protocole (ftp://, file://…)
    }
    let with_scheme = if has_scheme { s.to_string() } else { format!("http://{s}") };
    let mut url = reqwest::Url::parse(&with_scheme).ok()?;
    if url.scheme() != "http" && url.scheme() != "https" {
        return None;
    }
    url.host_str()?;
    // Port 5174 par défaut seulement si l'utilisateur n'en a écrit AUCUN (« :80 » explicite
    // est gardé : l'URL le rend implicite, d'où le test sur le texte saisi).
    let typed_port = s.split('/').next().unwrap_or("").contains(':');
    if !has_scheme && url.port().is_none() && !typed_port {
        url.set_port(Some(DEFAULT_PORT)).ok()?;
    }
    // On ne garde que l'origine (+ un éventuel préfixe de chemin sans « / » final).
    let mut out = format!("{}://{}", url.scheme(), url.host_str()?);
    if let Some(p) = url.port() {
        out.push_str(&format!(":{p}"));
    }
    let path = url.path().trim_end_matches('/');
    if !path.is_empty() {
        out.push_str(path);
    }
    Some(out)
}

/// Remplace l'hôte IPv4 d'une adresse par une nouvelle IP publique (port gardé).
/// Un domaine personnalisé n'est jamais modifié.
pub fn replace_ipv4_host(url: &str, ip: &str) -> Option<String> {
    let mut u = reqwest::Url::parse(url).ok()?;
    let host = u.host_str()?.to_string();
    if host.parse::<std::net::Ipv4Addr>().is_err() || ip.parse::<std::net::Ipv4Addr>().is_err() {
        return None;
    }
    if host == ip {
        return None;
    }
    u.set_host(Some(ip)).ok()?;
    normalize_url(u.as_str())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_addresses() {
        assert_eq!(normalize_url("1.2.3.4").as_deref(), Some("http://1.2.3.4:5174"));
        assert_eq!(normalize_url(" 1.2.3.4:80/ ").as_deref(), Some("http://1.2.3.4"));
        assert_eq!(normalize_url("1.2.3.4:8080").as_deref(), Some("http://1.2.3.4:8080"));
        assert_eq!(normalize_url("https://cv.example.com/").as_deref(), Some("https://cv.example.com"));
        assert_eq!(normalize_url("http://192.168.1.50:5174").as_deref(), Some("http://192.168.1.50:5174"));
        assert_eq!(normalize_url("ftp://x"), None);
        assert_eq!(normalize_url(""), None);
    }

    #[test]
    fn replaces_public_ip() {
        assert_eq!(
            replace_ipv4_host("http://1.2.3.4:5174", "5.6.7.8").as_deref(),
            Some("http://5.6.7.8:5174")
        );
        assert_eq!(replace_ipv4_host("https://cv.example.com", "5.6.7.8"), None);
        assert_eq!(replace_ipv4_host("http://1.2.3.4:5174", "1.2.3.4"), None);
    }
}
