<p align="center">
  <img src="static/cinevault-logo.png" alt="CinéVault" width="130">
</p>

<h1 align="center">CinéVault</h1>

<p align="center">
  <b>Ton propre service de streaming, sur ton ordinateur.</b><br>
  Films, séries, musique et télé en direct sur tous les écrans de la maison. Gratuit, sans publicité, open source.
</p>

<p align="center">
  <a href="README.md">English</a> · <b>Français</b>
</p>

<p align="center">
  <a href="https://lenavireclem.com/v3/#/invitation?code=qkzXDREU"><img alt="Rejoindre la communauté" src="https://img.shields.io/badge/communaut%C3%A9-lenavireclem.com-E8B84B"></a>
  <a href="https://www.paypal.com/pools/c/9vuvMHnvOQ"><img alt="Faire un don" src="https://img.shields.io/badge/don-PayPal-E8B84B"></a>
  <a href="LICENSE"><img alt="Licence GPL-3.0" src="https://img.shields.io/badge/licence-GPL--3.0-E8B84B"></a>
  <img alt="Windows, Android, Android TV, Web" src="https://img.shields.io/badge/fonctionne%20sur-Windows%20%C2%B7%20Android%20%C2%B7%20Android%20TV%20%C2%B7%20Web-555">
</p>

https://github.com/user-attachments/assets/ec5179b4-a2ee-45b2-b103-ff5fc7888515

<p align="center">
  <sub>Tous les titres et toutes les affiches de cette page sont inventés pour la démo.</sub>
</p>

---

## C'est quoi ?

CinéVault transforme un PC Windows en serveur média pour toute la maison. Ça marche comme un
service de streaming, sauf que les fichiers sont à toi, qu'ils restent chez toi et qu'il n'y a
aucun abonnement.

CinéVault ne fournit **aucun** film, aucune série ni aucune chaîne : il organise et diffuse
**tes propres fichiers**.

## Ce que tu as

| | |
|---|---|
| 🎬 **Films et séries** | Affiches, résumés, distributions et bandes-annonces (TMDB), reprise là où tu étais rendu, sagas, sous-titres, plusieurs éditions d'un même film, transcodage quand l'appareil en a besoin |
| 🎵 **Musique** | Ta bibliothèque, paroles synchronisées, radios, mix du jour et écoute partagée |
| 📺 **TV en direct** | Chaînes publiques gratuites, guide TV, retour en arrière et enregistrements programmés |
| 👨‍👩‍👧 **Pour la famille** | Un compte par personne, accès par bibliothèque, invitations, demandes de films, salons vidéo pour regarder ensemble |
| 🖥️ **La Régie** | L'application Windows qui démarre le serveur et montre son état, les disques, les lectures en cours, les comptes et les réglages |
| 🌍 **Deux langues** | Français et anglais. Les applications suivent la langue de ton appareil ; le lecteur web et l'appli Android te laissent aussi choisir |

## Captures d'écran

<p align="center">
  <a href="docs/media/cinevault-demo.mp4"><img src="docs/media/cinevault-demo.webp" alt="Tour de CinéVault" width="90%"></a>
  <br>
  <sub><a href="docs/media/cinevault-demo.mp4">Voir le tour (MP4)</a></sub>
</p>

Les captures sont prises avec l'interface en anglais.

### Lecteur web

<p align="center">
  <img src="docs/media/web-home.jpg" alt="Accueil avec la reprise de lecture" width="100%">
</p>

<table>
  <tr>
    <td width="50%"><img src="docs/media/web-movies.jpg" alt="Films"></td>
    <td width="50%"><img src="docs/media/web-detail.jpg" alt="Fiche d'un film"></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/media/web-shows.jpg" alt="Séries"></td>
    <td width="50%"><img src="docs/media/web-show-detail.jpg" alt="Saisons et épisodes"></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/media/web-music.jpg" alt="Musique"></td>
    <td width="50%"><img src="docs/media/web-settings.jpg" alt="Thèmes et couleurs"></td>
  </tr>
</table>

### Application Android

<p align="center">
  <img src="docs/media/app-phone-home.jpg" alt="Accueil Android" width="30%">
  <img src="docs/media/app-phone-music.jpg" alt="Musique Android" width="30%">
  <img src="docs/media/app-phone-settings.jpg" alt="Réglages Android" width="30%">
</p>

### Android TV

<table>
  <tr>
    <td width="50%"><img src="docs/media/app-tv-home.jpg" alt="Accueil Android TV"></td>
    <td width="50%"><img src="docs/media/app-tv-movies.jpg" alt="Films sur Android TV"></td>
  </tr>
</table>

## Documentation

Des guides pas à pas dans **[`docs/`](docs/README.md)** :

- [Installer le serveur](docs/fr/installation.md) · [Bibliothèques : dossiers et noms](docs/fr/bibliotheques.md) · [Comptes et foyer](docs/fr/comptes.md)
- [Les applications](docs/fr/applications.md) · [Télé en direct, musique et le reste](docs/fr/tele-musique.md) · [Hors de la maison](docs/fr/acces-distant.md)
- [Sauvegarde, mises à jour et vie privée](docs/fr/sauvegarde-vie-privee.md) · [Dépannage](docs/fr/depannage.md) · [Construire et comprendre le code](docs/fr/developpement.md)

## Installer

### 1. Télécharger

Tout est dans la **[dernière version](https://github.com/clemtent/CineVault/releases/latest)** :

| Fichier | Pour quoi | Sur quel appareil |
|---|---|---|
| `CineVault-Serveur-Setup-….exe` | le serveur et sa console (tout est inclus : Python, FFmpeg) | le PC Windows 10/11 qui garde tes films |
| `CineVault-Windows-Installation-….exe` | le lecteur Windows | tes PC |
| `CineVault-Windows-….exe` | le même lecteur, sans installation (portable) | tes PC |
| `CineVault-Lite-Installation-….exe` ou `CineVault-Lite-….exe` | CinéVault Lite, un petit lecteur pour les PC modestes | tes PC |
| `CineVault-….apk` | l'application | téléphone, tablette et Android TV / Google TV |

`SHA256SUMS.txt` permet de vérifier que les fichiers sont intacts.

Les fichiers ne sont pas signés par un certificat commercial : Windows peut afficher « Windows a
protégé votre ordinateur » (**Informations complémentaires → Exécuter quand même**), et Android
demande d'autoriser l'installation depuis cette source.

### 2. Le serveur (en premier)

1. Lance `CineVault-Serveur-Setup-….exe` (aucun droit administrateur) puis ouvre **CinéVault
   Serveur**.
2. L'assistant de premier lancement te guide : compte administrateur, tes dossiers de films, de
   séries et de musique, puis ta **clé TMDB** gratuite.
3. Si Windows demande l'accès au réseau, accepte pour le **réseau privé**.

L'installateur est en français ; la console suit la langue de Windows (français ou anglais).
Rien n'est rempli d'avance : tu crées ton compte et tu choisis tes propres dossiers.

### 3. Les lecteurs

- **Lecteur Windows** : sur le même PC que le serveur, il le trouve tout seul. Sur un autre PC,
  tape l'adresse du serveur, par exemple `192.168.1.50:5174`.
- **Android et Android TV** : installe l'APK, puis tape la même adresse au premier lancement.
  Sur une télé, envoie l'APK avec une clé USB ou une appli comme *Send Files to TV*.
- **CinéVault Lite** (PC modestes) : comme le lecteur Windows, en beaucoup plus petit et léger.
- **Sans rien installer** : ouvre `http://adresse-du-serveur:5174` dans un navigateur.

Pour trouver l'adresse du PC serveur : **Paramètres Windows → Réseau → Propriétés → Adresse IPv4**.

### La clé TMDB gratuite (une par installation)

Les affiches et les fiches viennent de [TMDB](https://www.themoviedb.org). Chaque installation
utilise **sa propre clé**, gratuite pour un usage personnel :

1. Crée un compte sur https://www.themoviedb.org/signup
2. Va dans **Paramètres → API** (https://www.themoviedb.org/settings/api) et demande une clé
   (usage personnel, non commercial).
3. Copie la **« Clé d'API »** ou le **« Jeton d'accès en lecture »**.
4. Colle-la dans la Régie : assistant de premier lancement, ou **Paramètres → Bibliothèques →
   Affiches et fiches (TMDB)**, puis **Tester la clé** et **Enregistrer**.

La clé est chiffrée par ton compte Windows et ne sert qu'à parler à TMDB. Sans clé, CinéVault
fonctionne quand même, mais sans affiches ni résumés.

## Bâtir à partir du code

Prérequis : Windows 10 ou 11, Python 3.12, [Flutter](https://flutter.dev) 3.x, Node.js 20+
(lecteur Windows), FFmpeg dans le `PATH`.

| Dossier | Contenu |
|---|---|
| `server.py`, `music.py`, `app/`, `static/`, `templates/` | le serveur (Python, Flask/Waitress) et le lecteur web |
| `server_console/` | la Régie (Flutter, Windows) |
| `flutter_app/` | l'appli Android et Android TV (Flutter) |
| `desktop_app/` | le lecteur Windows (Electron) |
| `CineVault-Lite/` | le lecteur léger Windows / Mac (Rust + Tauri) |
| `tools/` | tests, paquet autonome, installeur, maintenance |
| `design/` | système de design (jetons de couleurs et de typographie) |

**Serveur**

```powershell
python -m venv .venv
.venv\Scripts\pip install -r requirements.txt
$env:CV_TMDB_KEY = "ta-cle-tmdb"
.venv\Scripts\python server.py          # puis http://127.0.0.1:5174
```

**Régie**

```powershell
cd server_console
flutter pub get
flutter run -d windows
flutter test
```

**Paquet autonome Windows** (Régie + serveur + Python + FFmpeg) : lance
`.venv\Scripts\python tools\build_server_standalone.py --public`, puis compile
`tools\installer\CineVault-Serveur.iss` avec Inno Setup.

**Appli Android / Android TV** : `cd flutter_app`, puis `flutter build apk --release`.

**Lecteur Windows** : `cd desktop_app`, `npm ci`, puis `npm start`.

**CinéVault Lite** : voir `CineVault-Lite/LISEZ-MOI.md`.

### Services facultatifs

Ils restent éteints tant que tu ne fournis pas **tes propres** clés, en variables
d'environnement du serveur :

| Service | Variables |
|---|---|
| Spotify (import de listes) | `SPOTIFY_CLIENT_ID`, `SPOTIFY_CLIENT_SECRET` |
| Genius (paroles) | `CV_GENIUS_TOKEN` |
| Last.fm (recommandations) | `CV_LASTFM_KEY` |
| RapidAPI (Shazam, Rotten Tomatoes) | `CV_RAPIDAPI_KEY` |
| Montage auto des partages réseau Windows (`net use`) | `CV_NAS_PASS` |

Tu peux aussi les mettre dans `app/core/personal_keys.py` (ignoré par git, jamais livré) :
`TMDB_API_KEY`, `SPOTIFY_CLIENT_ID`, `SPOTIFY_CLIENT_SECRET`, `RAPIDAPI_KEY`, `GENIUS_TOKEN`,
`LASTFM_KEY`, `NAS_PASS`. Ne mets **jamais** une clé ni un mot de passe directement dans le code.

## Attribution TMDB

<img src="static/accueil/tmdb.svg" alt="TMDB" height="18">

This product uses the TMDB API but is not endorsed or certified by TMDB.
Ce produit utilise l'API TMDB, mais n'est ni approuvé ni certifié par TMDB.
Chaque installation est soumise aux [conditions de TMDB](https://www.themoviedb.org/api-terms-of-use).

Les autres composants et services tiers (FFmpeg, yt-dlp, iptv-org, guides TV…) sont décrits dans
[`LICENCES-TIERS.txt`](LICENCES-TIERS.txt).

## Soutenir le projet

CinéVault est gratuit et le restera. Les dons volontaires sont les bienvenus :
**[collecte PayPal](https://www.paypal.com/pools/c/9vuvMHnvOQ)**, ouverte jusqu'en janvier 2027. Tu
peux aussi aider sans argent : parles-en autour de toi, signale les bogues et propose des idées dans
les [issues](../../issues). Nouvelles et discussions : **[CinéVault sur Le Navire](https://lenavireclem.com/v3/#/invitation?code=qkzXDREU)**.

## Contribuer

Les signalements de bogues et les pull requests sont les bienvenus : voir
[CONTRIBUTING.md](CONTRIBUTING.md#contribuer-à-cinévault). En contribuant, tu acceptes que ton code
soit publié sous la même licence.

## Licence

CinéVault est un logiciel libre : tu peux le redistribuer et le modifier selon les termes de la
**GNU General Public License version 3** ou (à ton choix) toute version ultérieure, publiée par
la Free Software Foundation. Il est distribué **sans aucune garantie**. Voir [`LICENSE`](LICENSE).

Copyright © 2026 Le Navire Clem et les contributeurs de CinéVault.
