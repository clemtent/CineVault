# Build and understand the code

[Documentation](../README.md) · [Français](../fr/developpement.md)

## How it fits together

```text
 phone / TV (Flutter)   Windows player (Electron)   CinéVault Lite (Rust/Tauri)   browser
          \                        |                          |                     /
           \_______________________|__________________________|____________________/
                                   HTTP, port 5174 (/api/…)
                                             |
                          server.py  (Python, Flask + Waitress)
                        /            |              |             \
                 cache/*.db       FFmpeg        your folders     TMDB and other
                 (SQLite)       (transcoding)                    outside services
                                             |
                          console "La Régie" (Flutter, Windows)
                          starts the server and administers it
```

## Where things are

| Path | What it is |
|---|---|
| `server.py`, `music.py`, `livetv.py`, `radio.py` | HTTP routes |
| `app/core/` | accounts, scanning, libraries, live TV recording, console channel |
| `static/`, `templates/` | web player (plain JavaScript, no build step) |
| `server_console/` | console (Flutter, Windows) |
| `flutter_app/` | Android and Android TV app |
| `desktop_app/` | Windows player (Electron) |
| `CineVault-Lite/` | light player: `ui/` is the interface, `src-tauri/` the Rust shell and relay |
| `tools/` | tests, standalone package, installer, maintenance |
| `design/` | colour and type tokens |

## Run from source

Requirements: Windows 10/11, Python 3.12, FFmpeg in the `PATH`; Flutter 3.x for the console and
Android app, Node.js 20+ for the Windows player, Rust and the Tauri CLI for Lite.

```powershell
python -m venv .venv
.venv\Scripts\pip install -r requirements.txt
$env:CV_TMDB_KEY = "your-tmdb-key"
.venv\Scripts\python server.py
```

Then open `http://127.0.0.1:5174`. A source checkout starts with empty databases in `cache\`: create
the first administrator in the console (`cd server_console`, then `flutter run -d windows`).

Environment variables: `PORT` (default 5174), `CV_TMDB_KEY`, and the optional keys listed in the
[main page](../../README.md#optional-services).

## Tests

```powershell
.venv\Scripts\python -m unittest discover -s tools -p "test_*.py"
```

```powershell
cd server_console; flutter test
```

```powershell
cd flutter_app; flutter test
```

```powershell
cd desktop_app; node --test test/*.test.js
```

## Build the releases

| File | Command |
|---|---|
| Server installer | `.venv\Scripts\python tools\build_server_standalone.py --public`, then compile `tools\installer\CineVault-Serveur.iss` with Inno Setup |
| Android APK | `cd flutter_app; flutter build apk --release` |
| Windows player | `cd desktop_app; npm ci; npm run build` |
| CinéVault Lite | `cd CineVault-Lite\src-tauri; cargo tauri build` |

An APK you build yourself is signed with your own key: Android will not install it over an APK from
the releases. Uninstall the other one first.

## Conventions

- The interface is written in French and that French text is the translation key. When you add a
  sentence, add its English version to the dictionaries (`static/js/i18n/`,
  `server_console/lib/i18n_en.dart`, `flutter_app/lib/src/`, `CineVault-Lite/ui/js/i18n/`).
- No keys or passwords in the code. Personal keys go in `app/core/personal_keys.py`, ignored by git.

See [CONTRIBUTING](../../CONTRIBUTING.md).
