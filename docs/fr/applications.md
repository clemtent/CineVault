# Les applications

[Documentation](../README.md) · [Comptes](comptes.md) · Suite : [Télé et musique](tele-musique.md) · [English](../en/apps.md)

Toutes les applis parlent à **ton** serveur. Au premier lancement, chacune demande son adresse, par
exemple `192.168.1.50:5174`, puis ton nom d'utilisateur et ton mot de passe.

| Tu veux regarder sur… | Utilise | Fichier dans la version |
|---|---|---|
| N'importe quel navigateur | le lecteur web, rien à installer | — |
| Un PC Windows | le lecteur Windows | `CineVault-Windows-Installation-….exe` (ou la version portable `CineVault-Windows-….exe`) |
| Un PC modeste ou vieux | CinéVault Lite | `CineVault-Lite-Installation-….exe` (ou la version portable `CineVault-Lite-….exe`) |
| Téléphone ou tablette Android | l'application | `CineVault-….apk` |
| Android TV / Google TV | la même application | `CineVault-….apk` |
| Mac | CinéVault Lite, construit sur le Mac | voir `CineVault-Lite/POUR_CLAUDE_MAC.md` |

iPhone et iPad : le lecteur web dans Safari.

## Lecteur web

Ouvre `http://adresse-du-serveur:5174`. Accueil, films, séries, sagas, Ma liste, recherche,
musique, radio, télé en direct, demandes, paramètres (thèmes, couleur d'accent, taille des
affiches, langue).

![Accueil du lecteur web](../media/web-home.jpg)

## Lecteur Windows

Sur le même PC que le serveur, il le trouve tout seul. Sur un autre PC, écris l'adresse du serveur.

## Android et Android TV

1. Télécharge le `.apk` sur l'appareil et ouvre-le. Autorise « installer depuis cette source » si
   c'est demandé.
2. Écris l'adresse du serveur, puis connecte-toi.

Sur une télé sans navigateur, envoie l'APK avec une clé USB ou une appli comme *Send Files to TV*.
Tout se fait à la télécommande.

<img src="../media/app-tv-home.jpg" alt="Android TV" width="70%">

## CinéVault Lite

Une petite application Windows (environ 6 Mo, installateur sous 3 Mo) écrite en Rust : sans effets lourds, faite pour les
PC modestes. Elle a besoin de Microsoft Edge WebView2, déjà présent sur Windows 10/11 à jour.

On y trouve : accueil, films, séries, chaînes CinéVault, sagas, Ma liste, recherche, pages
d'acteurs, lecteur vidéo (reprise, audio, sous-titres, qualité, passer l'intro, épisode suivant,
vitesse, minuterie), musique avec paroles synchronisées, clips, Jam, radio, télé en direct avec
« Mes chaînes » et guide des émissions, YouTube, demandes, communauté, profil — en français ou en
anglais.

| Touche | Action |
|---|---|
| `Espace` | lecture / pause |
| `←` `→` | reculer / avancer de 10 s |
| `↑` `↓` | volume |
| `F` | plein écran |
| `M` | muet |
| `N` | épisode suivant |
| `/` | rechercher |
| `Échap` | quitter |

## Langue

Les applications suivent la langue de l'appareil (français ou anglais). Le lecteur web,
l'application Android et Lite permettent aussi de la choisir dans les paramètres.
