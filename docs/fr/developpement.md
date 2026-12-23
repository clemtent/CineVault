# Construire et comprendre le code

[Documentation](../README.md) · [English](../en/development.md)

## Comment les morceaux se parlent

```text
 téléphone / télé (Flutter)   lecteur Windows (Electron)   CinéVault Lite (Rust/Tauri)   navigateur
          \                              |                            |                     /
           \_____________________________|____________________________|____________________/
                                       HTTP, port 5174 (/api/…)
                                                   |
                                server.py  (Python, Flask + Waitress)
                              /            |              |             \
                       cache/*.db       FFmpeg        tes dossiers     TMDB et autres
                       (SQLite)       (conversion)                     services extérieurs
                                                   |
                                console « La Régie » (Flutter, Windows)
                                démarre le serveur et l'administre
```

## Où trouver quoi

| Chemin | Ce que c'est |
|---|---|
| `server.py`, `music.py`, `livetv.py`, `radio.py` | les routes HTTP |
| `app/core/` | comptes, analyse, bibliothèques, enregistrement télé, canal de la console |
| `static/`, `templates/` | lecteur web (JavaScript simple, aucune compilation) |
| `server_console/` | console (Flutter, Windows) |
| `flutter_app/` | application Android et Android TV |
| `desktop_app/` | lecteur Windows (Electron) |
| `CineVault-Lite/` | lecteur léger : `ui/` est l'interface, `src-tauri/` la coque Rust et son relais |
| `tools/` | tests, paquet autonome, installateur, entretien |
| `design/` | couleurs et typographie |

## Lancer depuis les sources

Il faut : Windows 10/11, Python 3.12, FFmpeg dans le `PATH` ; Flutter 3.x pour la console et
l'application Android, Node.js 20+ pour le lecteur Windows, Rust et le CLI Tauri pour Lite.

```powershell
python -m venv .venv
.venv\Scripts\pip install -r requirements.txt
$env:CV_TMDB_KEY = "ta-cle-tmdb"
.venv\Scripts\python server.py
```

Ouvre ensuite `http://127.0.0.1:5174`. Une copie des sources démarre avec des bases vides dans
`cache\` : crée le premier administrateur dans la console (`cd server_console`, puis
`flutter run -d windows`).

Variables d'environnement : `PORT` (5174 par défaut), `CV_TMDB_KEY` et les clés facultatives listées
sur la [page principale](../../README.fr.md).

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

## Construire les fichiers à distribuer

| Fichier | Commande |
|---|---|
| Installateur du serveur | `.venv\Scripts\python tools\build_server_standalone.py --public`, puis compiler `tools\installer\CineVault-Serveur.iss` avec Inno Setup |
| APK Android | `cd flutter_app; flutter build apk --release` |
| Lecteur Windows | `cd desktop_app; npm ci; npm run build` |
| CinéVault Lite | `cd CineVault-Lite\src-tauri; cargo tauri build` |

Un APK que tu construis toi-même est signé avec ta propre clé : Android ne l'installera pas par-dessus
un APK des versions publiées. Désinstalle l'autre d'abord.

## Conventions

- L'interface est écrite en français et ce texte sert de clé de traduction. Quand tu ajoutes une
  phrase, ajoute sa version anglaise dans les dictionnaires (`static/js/i18n/`,
  `server_console/lib/i18n_en.dart`, `flutter_app/lib/src/`, `CineVault-Lite/ui/js/i18n/`).
- Aucune clé ni mot de passe dans le code. Les clés perso vont dans `app/core/personal_keys.py`,
  ignoré par git.

Voir [CONTRIBUTING](../../CONTRIBUTING.md).
