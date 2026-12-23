# Regarder hors de la maison

[Documentation](../README.md) · [Télé et musique](tele-musique.md) · Suite : [Sauvegarde et vie privée](sauvegarde-vie-privee.md) · [English](../en/remote-access.md)

À la maison, il n'y a rien à faire. De l'extérieur, choisis une de ces méthodes.

## Recommandé : un réseau privé (Tailscale)

[Tailscale](https://tailscale.com) est gratuit pour un usage personnel et n'ouvre **rien** sur ton
routeur.

1. Installe Tailscale sur le PC serveur et connecte-toi.
2. Installe-le sur ton téléphone ou ton portable avec le même compte.
3. Dans CinéVault, utilise l'adresse Tailscale du serveur, par exemple `100.x.y.z:5174`.

Seuls tes appareils peuvent joindre le serveur.

## Ouvrir un port (lis d'abord l'avertissement)

La page **Accès à distance** de la console teste si ton serveur est joignable de l'extérieur, peut
demander à ton routeur d'ouvrir le port (UPnP) et affiche ton adresse publique. Tu peux aussi
rediriger toi-même le port TCP `5174` vers le PC serveur dans ton routeur.

> ⚠️ Sache ce que ça veut dire :
> - **Quiconque trouve l'adresse peut créer un compte** et regarder tes films, séries et musique
>   (voir [Comptes](comptes.md)).
> - La connexion est en **HTTP** simple : les mots de passe ne sont pas chiffrés en route.
>
> Si tu le fais quand même, mets un **relais HTTPS** (Caddy, Nginx, un service de tunnel…) devant
> le serveur, limite qui peut le joindre et prends un mot de passe long que tu n'utilises nulle
> part ailleurs.

Pour arrêter : enlève la redirection dans ton routeur.

## Connexion lente

La limite, c'est la vitesse **d'envoi** de la maison. Baisse la qualité dans le lecteur (720p ou
480p) : le serveur convertit la vidéo à la volée, ce qui fait travailler son processeur.
