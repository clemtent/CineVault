# CinéVault Lite

Version **légère** de CinéVault, écrite en **Rust** (Tauri 2), pour :
- les **PC Windows peu puissants** (pas de Chromium embarqué, pas d'effets de verre) ;
- le **Mac** (même code, à construire sur le Mac — voir `POUR_CLAUDE_MAC.md`).

C'est une application **à part** : elle ne remplace pas la grande application CinéVault.

| | CinéVault (actuelle) | CinéVault Lite |
|---|---|---|
| Technologie | Electron (Chromium + Node.js) | Rust + WebView du système |
| Taille | ~100 Mo | voir `Windows/` (quelques Mo) |
| Style | verre, flous, animations | style streaming sobre, aucun flou |
| Mac | non | oui |

## Nouveau dans la version 1.1

- **English / français** : Paramètres › Langue (suit la langue du système par défaut).
- **Pages d'acteurs** : clique un visage dans une fiche ; biographie, titres déjà dans ta bibliothèque et ceux à demander.
- **Distribution des séries** dans la fiche.
- **Mes chaînes** (étoile sur une chaîne de TV en direct), gardées avec ton compte.
- **Guide des émissions** : en cours et les trois suivantes.
- **Au hasard** : un film pas encore vu, depuis l'accueil ou la page Films (avec tes filtres).
- Lecteur : **vitesse** (0,75× à 2×) et **minuterie** d'arrêt (15, 30 ou 60 min).

## Windows

- `Windows/CineVault-Lite.exe` : version **portable**, se lance directement.
- `Windows/CineVault Lite_1.1.0_x64-setup.exe` : **installateur** (raccourci menu Démarrer).

Il faut le runtime **Microsoft Edge WebView2** (déjà présent sur Windows 10/11 à jour ;
l'installateur le télécharge si besoin).

Au premier lancement : se connecter avec son compte CinéVault. L'adresse du serveur se
change dans **Paramètres › Serveur CinéVault** (ou « Changer » sur l'écran de connexion).

Raccourcis du lecteur : Espace (pause), ← / → (10 s), ↑ / ↓ (volume), F (plein écran),
M (muet), N (épisode suivant), Échap (quitter). Partout : « / » pour rechercher, F11 plein écran.

## Contenu de la version 1.0

Accueil, Films, Séries, **Chaînes CinéVault** (films en continu calés sur l'horloge),
**Sagas** (ordre de sortie / chronologique), Ma liste, recherche, lecteur vidéo complet
(reprise, audio, sous-titres, qualité, mode compatible, passer l'intro, épisode suivant),
Musique (albums, artistes, playlists, titres likés, mixes, file, paroles synchronisées,
radio continue), **Clips
musicaux**, **Jam** (écouter à plusieurs, synchronisé, avec discussion), Radio, TV en
direct, **YouTube** (vidéos téléchargées, recherche, téléchargement), Demandes,
**Communauté & idées** (qui regarde quoi, membres, boîte à idées), Profil, Paramètres.

Menu « Plus » de la barre du haut : YouTube, Clips, Jam, Demandes, Communauté.

hls.js (licence Apache-2.0) et le moteur vidéo `player-engine.js` viennent du site CinéVault.

## Mac

Copier **tout ce dossier** sur la clé USB, puis sur le Mac, et demander à Claude :
« Lis `POUR_CLAUDE_MAC.md` dans le dossier CineVault-Lite et construis l'application Mac. »

## Reconstruire (Windows)

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build_windows.ps1
```
