# Dépannage

[Documentation](../README.md) · [Sauvegarde et vie privée](sauvegarde-vie-privee.md) · [English](../en/troubleshooting.md)

**Windows dit « Windows a protégé votre ordinateur ».** Les fichiers n'ont pas de certificat
commercial : **Informations complémentaires → Exécuter quand même**. En cas de doute, compare avec
`SHA256SUMS.txt`.

**Le téléphone ou la télé ne trouve pas le serveur.**
- Le PC serveur est-il allumé, et la console dit-elle que le serveur est en ligne ?
- Même réseau (pas le Wi-Fi « invité ») ?
- Adresse écrite avec le port : `192.168.1.50:5174`.
- Pare-feu Windows : autorise CinéVault sur les réseaux **privés**, et mets ton réseau de maison en
  « Privé » dans Windows.

**Pas d'affiches, pas de résumés.** Ajoute ta clé TMDB dans la console, teste-la, puis lance une
analyse.

**Un film a la mauvaise affiche ou le mauvais titre.** Nomme-le `Titre (Année).ext`, puis
**Paramètres → Santé de la bibliothèque** dans le lecteur web (administrateur).

**Un fichier n'apparaît pas.** Son dossier est-il dans **Bibliothèques** ? Le disque est-il
branché ? Le format est-il pris en charge (voir [Bibliothèques](bibliotheques.md)) ? Lance une
analyse.

**La vidéo saccade ou ne part pas.** Dans le lecteur, baisse la qualité ou choisis le mode
compatible. Convertir de la 4K demande un processeur ou une carte graphique récents.

**Pas de son ou mauvaise langue.** Choisis la piste audio dans les réglages du lecteur.

**Impossible de créer un compte depuis l'écran de connexion.** Par défaut, ça ne marche que depuis
le réseau de la maison (une connexion Tailscale compte comme « à distance »). Demande un lien
d'invitation, ou change le réglage : voir [Comptes](comptes.md#qui-peut-créer-un-compte).

**« Crée d'abord le compte administrateur ».** Ouvre la console sur le PC serveur et termine
l'assistant de premier démarrage.

**Le port 5174 est déjà pris.** Un autre CinéVault ou un autre programme tourne : ferme-le, ou
redémarre le PC.

Toujours coincé ? Ouvre un [signalement](https://github.com/clemtent/CineVault/issues) avec ce que
tu as fait, ce que tu as vu et ta version de CinéVault. Ne colle jamais de mot de passe, de clé ni
ton adresse publique.
