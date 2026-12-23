# Comptes et foyer

[Documentation](../README.md) · [Bibliothèques](bibliotheques.md) · Suite : [Applications](applications.md) · [English](../en/accounts.md)

Une installation neuve n'a **aucun compte**. Le premier, créé dans la console, est
l'administrateur. Ensuite chacun a son compte, sa progression, ses reprises, ses favoris et ses
réglages.

## Ajouter du monde

- **Console → Comptes** : tu crées le compte toi-même et tu choisis ses bibliothèques.
- **Avec un lien d'invitation** (console → Foyer et invitations) : choisis une échéance et les
  bibliothèques permises, puis envoie le lien. Configure d'abord l'adresse publique de ton serveur,
  sinon le lien ne marche qu'à la maison.
- **Depuis l'écran de connexion** : « Créer un compte ».

> ⚠️ **Toute personne qui peut joindre ton serveur peut créer un compte** depuis l'écran de
> connexion, et un nouveau compte voit tes films, séries, musique et vidéos YouTube (pas la
> bibliothèque privée « Autre »). À la maison c'est généralement ce qu'on veut. Avant d'ouvrir ton
> serveur sur Internet, lis [Accès à distance](acces-distant.md).

## Qui voit quoi

Dans **Comptes**, choisis un compte puis **Modifier les accès**. Les bibliothèques publiques
(films, séries, musique, clips, YouTube) sont permises par défaut et peuvent être retirées compte
par compte. Les bibliothèques privées sont refusées par défaut. Les administrateurs voient tout.

## Mots de passe

Un compte créé depuis l'écran de connexion peut avoir un mot de passe de 4 caractères seulement :
demande à ta famille d'en choisir de plus longs.

Il n'y a pas encore de « mot de passe oublié ».

- Un membre du foyer : l'administrateur supprime le compte et en refait un. L'historique de ce
  compte est perdu.
- Le seul administrateur : restaure une [sauvegarde](sauvegarde-vie-privee.md). En dernier recours,
  arrête le serveur et supprime `server\cache\users.db` : la console te redemandera de créer le
  premier administrateur, et **tous les comptes et l'historique sont effacés**.

## Demandes et soirées à plusieurs

Les membres peuvent demander un film ou une série qu'ils ne trouvent pas ; l'administrateur voit
les demandes. Les salons vidéo et les « Jams » musicaux permettent de regarder ou d'écouter à
plusieurs au même moment, avec un code.
