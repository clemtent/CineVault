# Construit CineVault Lite pour Windows (exe portable + installateur) dans CineVault-Lite\Windows\.
# Prérequis : Rust (rustup), Visual Studio Build Tools (C++), tauri-cli (cargo install tauri-cli --version "^2" --locked).
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location (Join-Path $root "src-tauri")
cargo tauri build --bundles nsis -- --locked
$out = Join-Path $root "Windows"
New-Item -ItemType Directory -Force $out | Out-Null
Copy-Item "target\release\cinevault-lite.exe" (Join-Path $out "CineVault-Lite.exe") -Force
Get-ChildItem "target\release\bundle\nsis\*.exe" | Copy-Item -Destination $out -Force
Write-Host "OK : $out"
Get-ChildItem $out
