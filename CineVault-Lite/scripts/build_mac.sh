#!/usr/bin/env bash
# Construit CineVault Lite.app + .dmg sur macOS et les copie dans CineVault-Lite/Mac/.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"

[ -f "$HOME/.cargo/env" ] && source "$HOME/.cargo/env"
command -v cargo >/dev/null || { echo "Rust absent : curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh"; exit 1; }
cargo tauri --version >/dev/null 2>&1 || cargo install tauri-cli --version "^2" --locked

cd "$ROOT/src-tauri"
# Les fichiers venus d'une clé USB formatée pour Windows peuvent porter des attributs
# étendus qui gênent la signature ad hoc : on les retire.
xattr -cr "$ROOT" 2>/dev/null || true

cargo tauri build --bundles app,dmg -- --locked

mkdir -p "$ROOT/Mac"
rm -rf "$ROOT/Mac/CineVault Lite.app"
cp -R "target/release/bundle/macos/CineVault Lite.app" "$ROOT/Mac/"
cp target/release/bundle/dmg/*.dmg "$ROOT/Mac/" 2>/dev/null || true
echo
echo "OK : $ROOT/Mac/"
ls -la "$ROOT/Mac/"
