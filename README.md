<p align="center">
  <img src="static/cinevault-logo.png" alt="CinéVault" width="130">
</p>

<h1 align="center">CinéVault</h1>

<p align="center">
  <b>Your own streaming service, on your own computer.</b><br>
  Movies, TV shows, music and live TV on every screen in the house. Free, no ads, open source.
</p>

<p align="center">
  <b>English</b> · <a href="README.fr.md">Français</a>
</p>

<p align="center">
  <a href="https://lenavireclem.com/v3/#/invitation?code=qkzXDREU"><img alt="Join the community" src="https://img.shields.io/badge/community-lenavireclem.com-E8B84B"></a>
  <a href="https://www.paypal.com/pools/c/9vuvMHnvOQ"><img alt="Donate" src="https://img.shields.io/badge/donate-PayPal-E8B84B"></a>
  <a href="LICENSE"><img alt="GPL-3.0 licence" src="https://img.shields.io/badge/licence-GPL--3.0-E8B84B"></a>
  <img alt="Windows, Android, Android TV, Web" src="https://img.shields.io/badge/runs%20on-Windows%20%C2%B7%20Android%20%C2%B7%20Android%20TV%20%C2%B7%20Web-555">
</p>

https://github.com/user-attachments/assets/8d9de446-49a3-4cb6-80a2-122e5fb4fd44

<p align="center">
  <sub>Every title and poster shown on this page is invented for the demo.</sub>
</p>

---

## What is it?

CinéVault turns a Windows PC into a media server for your whole home. It works like a streaming
service, except that the files are yours, they stay at home, and nobody charges you a
subscription.

CinéVault provides **no** movies, shows or channels of its own: it organizes and streams
**your files**.

## What you get

| | |
|---|---|
| 🎬 **Movies and shows** | Posters, synopses, cast and trailers (TMDB), resume where you stopped, sagas, subtitles, several editions of one movie, transcoding when a device needs it |
| 🎵 **Music** | Your library, synced lyrics, radio stations, daily mixes and shared listening sessions |
| 📺 **Live TV** | Free public channels, TV guide, rewind and scheduled recordings |
| 👨‍👩‍👧 **For the household** | One account per person, access per library, invitations, movie requests, video rooms to watch together |
| 🖥️ **The console** | *La Régie*, a Windows app that starts the server and shows its health, disks, active streams, accounts and settings |
| 🌍 **Two languages** | English and French. The apps follow your device's language; the web player and the Android app also let you choose |

## Screenshots

<p align="center">
  <a href="docs/media/cinevault-demo.mp4"><img src="docs/media/cinevault-demo.webp" alt="A tour of CinéVault" width="90%"></a>
  <br>
  <sub><a href="docs/media/cinevault-demo.mp4">Watch the tour (MP4)</a></sub>
</p>

### Web player

<p align="center">
  <img src="docs/media/web-home.jpg" alt="Home screen with Continue watching" width="100%">
</p>

<table>
  <tr>
    <td width="50%"><img src="docs/media/web-movies.jpg" alt="Movies"></td>
    <td width="50%"><img src="docs/media/web-detail.jpg" alt="Movie page"></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/media/web-shows.jpg" alt="TV shows"></td>
    <td width="50%"><img src="docs/media/web-show-detail.jpg" alt="Seasons and episodes"></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/media/web-music.jpg" alt="Music"></td>
    <td width="50%"><img src="docs/media/web-settings.jpg" alt="Themes and accent colours"></td>
  </tr>
</table>

### Android app

<p align="center">
  <img src="docs/media/app-phone-home.jpg" alt="Android home" width="30%">
  <img src="docs/media/app-phone-music.jpg" alt="Android music" width="30%">
  <img src="docs/media/app-phone-settings.jpg" alt="Android settings" width="30%">
</p>

### Android TV

<table>
  <tr>
    <td width="50%"><img src="docs/media/app-tv-home.jpg" alt="Android TV home"></td>
    <td width="50%"><img src="docs/media/app-tv-movies.jpg" alt="Android TV movies"></td>
  </tr>
</table>

## Documentation

Step-by-step guides in **[`docs/`](docs/README.md)**:

- [Install the server](docs/en/install.md) · [Libraries: folders and file names](docs/en/libraries.md) · [Accounts and household](docs/en/accounts.md)
- [The apps](docs/en/apps.md) · [Live TV, music and more](docs/en/live-tv-music.md) · [Watch away from home](docs/en/remote-access.md)
- [Backup, updates and privacy](docs/en/backup-privacy.md) · [Troubleshooting](docs/en/troubleshooting.md) · [Build and understand the code](docs/en/development.md)

## Install

### 1. Download

Everything is in the **[latest release](https://github.com/clemtent/CineVault/releases/latest)**:

| File | What it is | Where it goes |
|---|---|---|
| `CineVault-Serveur-Setup-….exe` | the server and its console (everything included: Python, FFmpeg) | the Windows 10/11 PC that holds your films |
| `CineVault-Windows-Installation-….exe` | the Windows player | your PCs |
| `CineVault-Windows-….exe` | the same player, no installation (portable) | your PCs |
| `CineVault-Lite-Installation-….exe` or `CineVault-Lite-….exe` | CinéVault Lite, a small player for modest PCs | your PCs |
| `CineVault-….apk` | the app | phone, tablet and Android TV / Google TV |

`SHA256SUMS.txt` lets you check that the files are intact.

The files are not signed with a commercial certificate: Windows may show "Windows protected your
PC" (**More info → Run anyway**), and Android asks you to allow installs from that source.

### 2. The server (first)

1. Run `CineVault-Serveur-Setup-….exe` (no administrator rights) and open **CinéVault Serveur**.
2. The first-run assistant walks you through it: administrator account, your film, series and
   music folders, then your free **TMDB key**.
3. If Windows asks for network access, allow it on **private networks**.

The installer is in French; the console follows your Windows language (English or French).
Nothing is pre-filled: you create your account and choose your own folders.

### 3. The players

- **Windows player**: on the same PC as the server, it finds it by itself. On another PC, type
  the server address, for example `192.168.1.50:5174`.
- **Android and Android TV**: install the APK, then type the same address on first launch. On a
  TV, send the APK with a USB stick or an app such as *Send Files to TV*.
- **CinéVault Lite** (modest PCs): same as the Windows player, but much smaller and lighter.
- **Nothing to install**: open `http://server-address:5174` in a browser.

To find the server PC's address: **Windows Settings → Network → Properties → IPv4 address**.

### The free TMDB key (one per installation)

Posters and descriptions come from [TMDB](https://www.themoviedb.org). Each installation uses
**its own key**, free for personal use:

1. Create an account at https://www.themoviedb.org/signup
2. Open **Settings → API** (https://www.themoviedb.org/settings/api) and request a key
   (personal, non-commercial use).
3. Copy the **API Key** or the **API Read Access Token**.
4. Paste it in the console, in the first-run assistant or later in the library settings, then test
   and save it.

The key is encrypted with your Windows account and is only used to talk to TMDB. Without a key,
CinéVault still works, but without posters or synopses.

## Build from source

Requirements: Windows 10 or 11, Python 3.12, [Flutter](https://flutter.dev) 3.x,
Node.js 20+ (Windows player), FFmpeg in the `PATH`.

| Folder | What is inside |
|---|---|
| `server.py`, `music.py`, `app/`, `static/`, `templates/` | the server (Python, Flask/Waitress) and the web player |
| `server_console/` | the console (Flutter, Windows) |
| `flutter_app/` | the Android and Android TV app (Flutter) |
| `desktop_app/` | the Windows player (Electron) |
| `CineVault-Lite/` | a light player for Windows and Mac (Rust + Tauri) |
| `tools/` | tests, standalone package, installer, maintenance |
| `design/` | the design system (colour and type tokens) |

**Server**

```powershell
python -m venv .venv
.venv\Scripts\pip install -r requirements.txt
$env:CV_TMDB_KEY = "your-tmdb-key"
.venv\Scripts\python server.py          # then http://127.0.0.1:5174
```

**Console**

```powershell
cd server_console
flutter pub get
flutter run -d windows
flutter test
```

**Standalone Windows package** (console + server + Python + FFmpeg): run
`.venv\Scripts\python tools\build_server_standalone.py --public`, then compile
`tools\installer\CineVault-Serveur.iss` with Inno Setup.

**Android / Android TV app**: `cd flutter_app`, then `flutter build apk --release`.

**Windows player**: `cd desktop_app`, `npm ci`, then `npm start`.

**CinéVault Lite**: see `CineVault-Lite/LISEZ-MOI.md`.

> The code and its comments are mostly written in French. French text is also the translation key:
> the English dictionaries map each French sentence to English.

### Optional services

These stay off until you provide **your own** keys, as environment variables on the server:

| Service | Variables |
|---|---|
| Spotify (playlist import) | `SPOTIFY_CLIENT_ID`, `SPOTIFY_CLIENT_SECRET` |
| Genius (lyrics) | `CV_GENIUS_TOKEN` |
| Last.fm (recommendations) | `CV_LASTFM_KEY` |
| RapidAPI (Shazam, Rotten Tomatoes) | `CV_RAPIDAPI_KEY` |
| Automatic mounting of Windows network shares (`net use`) | `CV_NAS_PASS` |

You can also put them in `app/core/personal_keys.py` (ignored by git, never shipped):
`TMDB_API_KEY`, `SPOTIFY_CLIENT_ID`, `SPOTIFY_CLIENT_SECRET`, `RAPIDAPI_KEY`, `GENIUS_TOKEN`,
`LASTFM_KEY`, `NAS_PASS`. **Never** write a key or a password directly in the code.

## TMDB attribution

<img src="static/accueil/tmdb.svg" alt="TMDB" height="18">

This product uses the TMDB API but is not endorsed or certified by TMDB.
Every installation is subject to the [TMDB terms of use](https://www.themoviedb.org/api-terms-of-use).

Other third-party components and services (FFmpeg, yt-dlp, iptv-org, TV guides…) are listed in
[`LICENCES-TIERS.txt`](LICENCES-TIERS.txt).

## Support the project

CinéVault is free and will stay free. Voluntary donations are welcome:
**[PayPal fundraiser](https://www.paypal.com/pools/c/9vuvMHnvOQ)** (in French), open until January
2027. You can also help for free: tell people about it, report bugs and suggest ideas in the
[issues](../../issues). News and discussion: **[CinéVault on Le Navire](https://lenavireclem.com/v3/#/invitation?code=qkzXDREU)**.

## Contributing

Bug reports and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). By contributing,
you agree that your code is published under the same licence.

## Licence

CinéVault is free software: you can redistribute it and modify it under the terms of the
**GNU General Public License version 3** or (at your option) any later version, as published by
the Free Software Foundation. It is distributed **without any warranty**. See [`LICENSE`](LICENSE).

Copyright © 2026 Le Navire Clem and the CinéVault contributors.
