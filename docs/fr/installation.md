# Installer le serveur

[Documentation](../README.md) · Suite : [Bibliothèques](bibliotheques.md) · [English](../en/install.md)

Le serveur, c'est le PC qui garde tes fichiers. Tout le reste (télé, téléphone, autres
ordinateurs) se branche dessus. Il faut **Windows 10 ou 11 (64 bits)**.

## 1. Télécharger et lancer l'installateur

1. Prends `CineVault-Serveur-Setup-….exe` dans la
   [dernière version](https://github.com/clemtent/CineVault/releases/latest).
2. Lance-le. Pas besoin des droits d'administrateur : il s'installe pour ton compte Windows, dans
   `%LOCALAPPDATA%\Programs\CineVault Serveur`.
3. Windows peut afficher « Windows a protégé votre ordinateur », parce que le fichier n'a pas de
   certificat commercial : **Informations complémentaires → Exécuter quand même**. Tu peux d'abord
   comparer son empreinte avec `SHA256SUMS.txt` :

```powershell
Get-FileHash .\CineVault-Serveur-Setup-1.12.0.exe -Algorithm SHA256
```

L'installateur propose un raccourci sur le Bureau et le démarrage avec Windows. Python et FFmpeg
sont inclus : rien d'autre à installer. La console suit la langue de Windows (français ou anglais).

## 2. L'assistant de premier démarrage

Ouvre **CinéVault Serveur** (la console, « La Régie »). Sur une installation neuve il n'y a ni
compte ni bibliothèque : tu crées tout toi-même, en quatre étapes.

| Étape | Ce que tu fais |
|---|---|
| **Ton compte administrateur** | Un nom d'utilisateur et un mot de passe (6 caractères ou plus). Ce compte gère le serveur |
| **Tes dossiers** | Tu indiques où sont tes films, tes séries et ta musique. Tu peux passer et les ajouter plus tard |
| **Affiches et fiches** | Tu colles ta clé TMDB gratuite (voir plus bas). Tu peux passer et l'ajouter plus tard |
| **Démarrage** | Démarrer avec Windows, et à quelle fréquence chercher les nouveaux fichiers |

Ensuite le serveur analyse tes dossiers et télécharge les affiches. La première fois, une grosse
bibliothèque prend un moment.

## 3. La clé TMDB gratuite

Les affiches, résumés et distributions viennent de [TMDB](https://www.themoviedb.org). Chaque
installation utilise sa propre clé, gratuite pour un usage personnel :

1. Crée un compte sur https://www.themoviedb.org/signup et confirme ton courriel.
2. Ouvre https://www.themoviedb.org/settings/api et demande une clé (usage personnel, non
   commercial).
3. Copie la **clé API** ou le **jeton d'accès en lecture**.
4. Colle-la dans l'assistant, ou plus tard dans les réglages des bibliothèques de la console, puis
   teste et enregistre.

La clé est chiffrée avec ton compte Windows. Sans clé, tes fichiers se lisent quand même, mais
sans affiches ni résumés.

## 4. Laisser entrer les autres appareils

Quand Windows demande l'accès au réseau, autorise-le sur les **réseaux privés**.

Pour trouver l'adresse du PC serveur : **Paramètres Windows → Réseau → Propriétés → Adresse
IPv4**. Elle ressemble à `192.168.1.50`. L'adresse de CinéVault, c'est ce numéro suivi de `:5174`.

Essaie depuis un autre ordinateur ou un téléphone sur le même Wi-Fi : `http://192.168.1.50:5174`.

> Astuce : donne une adresse fixe au PC serveur dans ton routeur (souvent appelé « réservation
> DHCP ») pour qu'elle ne change pas.

## Mettre à jour

Télécharge le nouvel installateur et lance-le par-dessus l'ancien. Tes comptes, ta progression et
tes bibliothèques sont gardés. Voir [Sauvegarde et mises à jour](sauvegarde-vie-privee.md).

## Désinstaller

Paramètres Windows → Applications → CinéVault Serveur. Tes données (`server\cache` dans le dossier
d'installation) ne sont **pas** effacées. Supprime ce dossier toi-même pour tout enlever. Tes films
et ta musique ne sont jamais touchés.
