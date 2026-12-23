# Sauvegarde, mises à jour et vie privée

[Documentation](../README.md) · [Accès à distance](acces-distant.md) · Suite : [Dépannage](depannage.md) · [English](../en/backup-privacy.md)

## Où sont tes données

Dans le dossier d'installation, `%LOCALAPPDATA%\Programs\CineVault Serveur` :

| Dossier | Contenu |
|---|---|
| `server\cache` | comptes, progression, informations de la bibliothèque, dossiers, réglages, affiches |
| `server\logs` | journaux techniques |

Tes films et ta musique restent où ils sont.

## Sauvegarder

1. Arrête le serveur depuis la console.
2. Copie le dossier `server\cache` sur un autre disque.
3. Redémarre le serveur.

Pour restaurer : installe CinéVault, arrête le serveur et remets le dossier. La clé TMDB est
protégée par ton compte Windows : sur un autre PC, colle-la de nouveau.

## Mettre à jour

| Quoi | Comment |
|---|---|
| Serveur | lance le nouveau `CineVault-Serveur-Setup` par-dessus l'ancien |
| Lecteur Windows, Lite | lance le nouvel installateur, ou remplace le fichier portable |
| Android / Android TV | installe le nouvel APK par-dessus l'ancien |

Sauvegarde avant une grosse mise à jour.

## Vie privée

- Sur ton **réseau de maison**, le serveur fait confiance : un appareil sur le même Wi-Fi peut
  ouvrir les médias sans se connecter. Ne l'installe pas sur un réseau que tu ne contrôles pas.
- Il n'y a **pas de nuage CinéVault** ni de compte CinéVault : les comptes existent seulement sur
  ton serveur.
- CinéVault n'a aucune statistique d'usage et n'envoie rien à ses auteurs.
- Un téléchargement neuf ne contient **aucune bibliothèque, aucun compte et aucun historique**.

Pour faire son travail, ton serveur contacte quand même des services extérieurs :

| Service | Pourquoi | Ce qu'il apprend |
|---|---|---|
| TMDB | affiches, fiches, bandes-annonces | les titres cherchés |
| Services d'information musicale (Deezer, TheAudioDB et, avec tes clés, Genius, Last.fm, Spotify) | pochettes, artistes, paroles | noms d'artistes et de chansons |
| YouTube | bandes-annonces, clips, téléchargements | les vidéos demandées |
| Sources de télé en direct, de guide et de radio | chaînes et programmes | ton adresse IP, comme tout spectateur |
| ThemerrDB, base de paroles AMLL (GitHub) | musique de générique, paroles mot à mot | le titre cherché |
| api.ipify.org, ifconfig.me, icanhazip.com | connaître ton adresse publique | ton adresse IP |
