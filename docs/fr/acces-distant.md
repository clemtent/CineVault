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
> - Ta page de connexion est visible de tout Internet. Par défaut, on ne peut pas y créer de compte
>   de l'extérieur : garde ce réglage (voir [Comptes](comptes.md#qui-peut-créer-un-compte)).
> - La connexion est en **HTTP** simple : les mots de passe ne sont pas chiffrés en route.
>
> Si tu le fais quand même, limite qui peut joindre le serveur et prends un mot de passe long que tu
> n'utilises nulle part ailleurs.

Pour arrêter : enlève la redirection dans ton routeur.

### HTTPS avec un relais

Tu peux mettre Caddy, Nginx, Apache ou Traefik devant le serveur. CinéVault reconnaît un relais aux
en-têtes qu'il ajoute et traite alors ses visiteurs comme « à distance » : connexion obligatoire pour
les vidéos et, par défaut, pas de création de compte.

- **Caddy, Apache et Traefik** ajoutent ces en-têtes tout seuls.
- **Nginx n'en ajoute aucun** : mets cette ligne avec ton `proxy_pass`, sinon le serveur croira que
  tout Internet est chez toi.

  ```nginx
  proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
  ```

**Vérifie avant de partager l'adresse :** depuis ton téléphone sur les données mobiles, ouvre-la et
choisis « Créer un compte ». La page doit te dire que c'est réservé au réseau de la maison.

## Connexion lente

La limite, c'est la vitesse **d'envoi** de la maison. Baisse la qualité dans le lecteur (720p ou
480p) : le serveur convertit la vidéo à la volée, ce qui fait travailler son processeur.
