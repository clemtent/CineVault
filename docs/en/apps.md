# The apps

[Documentation](../README.md) · [Accounts](accounts.md) · Next: [Live TV and music](live-tv-music.md) · [Français](../fr/applications.md)

All apps talk to **your** server. On first launch each one asks for its address, for example
`192.168.1.50:5174`, then for your user name and password.

| You want to watch on… | Use | File in the release |
|---|---|---|
| Any browser | the web player, nothing to install | — |
| A Windows PC | the Windows player | `CineVault-Windows-Installation-….exe` (or the portable `CineVault-Windows-….exe`) |
| A modest or old PC | CinéVault Lite | `CineVault-Lite-Installation-….exe` (or the portable `CineVault-Lite-….exe`) |
| Phone or tablet (Android) | the app | `CineVault-….apk` |
| Android TV / Google TV | the same app | `CineVault-….apk` |
| Mac | CinéVault Lite, built on the Mac | see `CineVault-Lite/POUR_CLAUDE_MAC.md` |

iPhone and iPad: use the web player in Safari.

## Web player

Open `http://server-address:5174`. Home, movies, shows, sagas, My list, search, music, radio,
live TV, requests, settings (themes, accent colour, card size, language).

![Home of the web player](../media/web-home.jpg)

## Windows player

On the same PC as the server, it finds it by itself. On another PC, type the server address.

## Android and Android TV

1. Download the `.apk` on the device and open it. Allow "install from this source" when asked.
2. Type the server address, then sign in.

On a TV without a browser, send the APK with a USB stick or an app such as *Send Files to TV*.
Everything works with the remote.

<img src="../media/app-tv-home.jpg" alt="Android TV" width="70%">

## CinéVault Lite

A small Windows app (about 6 MB, installer under 3 MB) written in Rust: no heavy effects, made for weak PCs. It needs
Microsoft Edge WebView2, already present on up-to-date Windows 10/11.

It has: home, movies, shows, CinéVault channels, sagas, My list, search, actor pages, the video
player (resume, audio, subtitles, quality, skip intro, next episode, playback speed, sleep timer),
music with synced lyrics, music videos, Jam, radio, live TV with "My channels" and a TV guide,
YouTube, requests, community, profile — in English or French.

| Key | Action |
|---|---|
| `Space` | play / pause |
| `←` `→` | 10 s back / forward |
| `↑` `↓` | volume |
| `F` | full screen |
| `M` | mute |
| `N` | next episode |
| `/` | search |
| `Esc` | leave |

## Language

The apps follow your device's language (English or French). The web player, the Android app and
Lite also let you choose it in the settings.
