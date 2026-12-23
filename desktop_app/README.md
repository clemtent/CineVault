# CinéVault pour Windows

Client Windows du site CinéVault. L’exécutable contient Chromium et Node.js ; Python, pip et un serveur local ne sont pas nécessaires sur le PC client. Les lecteurs TV officiels utilisent aussi le runtime Microsoft Edge WebView2 Evergreen. Les médias et les traitements restent sur le serveur de la maison.

## Utilisation

Ouvrir `CineVault-Windows-Installation-1.0.18.exe` pour installer CinéVault avec la prise en charge des liens d’invitation et de films. `CineVault-Windows-1.0.18.exe` est la version portable. L’écran de connexion et la bibliothèque hors ligne utilisent les couleurs et les contrôles communs de CinéVault, en tenant compte du réglage **Apparence**. L’application recherche les adresses enregistrées et ouvre le site si le serveur répond. Sinon, elle affiche le formulaire de connexion avec l’ancienne adresse préremplie. Saisir une IP publique et son port, ou une URL HTTPS complète, puis cliquer sur **Enregistrer et ouvrir**. Une IP seule utilise le port 5174. L’adresse locale est facultative et sert sur le réseau de la maison.

Le mini-lecteur peut se réduire en barre compacte avec le bouton près de l’apparence, ou en réduisant sa hauteur. Le micro et la file de lecture sont côte à côte. Ouvrir l’un d’eux déploie la barre. Le fondu entre les titres se règle dans **Paramètres › Musique › Transition douce**, de 1 à 12 secondes (6 proposées).

Après connexion au compte, l’application relit `/api/server/addresses` sur ce même serveur pour apprendre sa nouvelle IP publique. Un domaine personnalisé est conservé. Les sessions du site et les adresses sont gardées dans le profil local de l’utilisateur Windows, entre les lancements.

- **Ctrl + Maj + S** : modifier l’adresse sans fermer la lecture en cours.
- **F11** : plein écran.
- **Ctrl + Maj + P** : image dans l’image de la musique ou du lecteur vidéo ouvert.
- **Alt** : afficher le menu Windows.

Pour diffuser depuis l’extérieur, laisse le serveur de la maison allumé et utilise une adresse accessible depuis Internet. L’application utilise les réglages actuels du routeur.

## Liens partagés

**Copier le lien Windows** copie un lien `cinevault://` depuis une invitation ou la fiche d’un film. L’installateur associe ces liens à CinéVault pour ton compte Windows. La version portable 1.0.17 ou plus récente active aussi les liens à son premier lancement si aucun lecteur CinéVault n’est déjà associé. Un clic transmet l’invitation ou le film à l’EXE. Le navigateur peut demander de confirmer l’ouverture de l’application. Si une connexion est nécessaire, l’EXE garde le lien en attente pour ouvrir le contenu après la connexion.

## Bibliothèque hors ligne

Choisis **Télécharger hors ligne** sur une fiche de film, dans le menu d’un épisode ou dans celui d’un morceau. Les films et séries sont préparés par le serveur en MP4 compatible (H.264/AAC, jusqu’à 1080p, avec la première piste audio). Les sous-titres textuels disponibles sont téléchargés avec la vidéo. La fenêtre signale les pistes qu’elle n’a pas pu récupérer.

Ouvre **CinéVault › Bibliothèque hors ligne**, utilise **Ctrl + Maj + D**, ou clique sur le bouton de l’écran de connexion si le serveur est inaccessible. Les copies restent dans le profil Windows. La progression des films, épisodes et morceaux se synchronise après reconnexion au même compte. Le menu d’un morceau propose **Reprendre l’écoute hors ligne** pour repartir de ce passage en ligne. L’écoute rejoint également l’historique du compte. Un téléchargement interrompu recommence lorsqu’une connexion est retrouvée.

Le bouton PiP du lecteur musical ouvre une petite fenêtre épinglée au-dessus des autres applications, y compris quand la fenêtre principale est réduite. Elle retrouve sa taille et sa position sur son écran au prochain lancement. Si l’écran a été retiré, elle se place dans la zone visible de l’écran de la fenêtre principale. Ses commandes contrôlent la musique de la fenêtre principale : pause/reprise, précédent/suivant, progression, volume et paroles. Le bouton de liste ouvre la file actuelle et permet de choisir un titre. Fermer le PiP laisse la musique jouer. Le mini-lecteur se ferme avec sa page ou avec l’application.

Le PiP garde les informations et les commandes visibles dans la pochette. Le bouton **Apparence** ouvre les trois styles ; Verre utilise l’ambiance sombre par défaut et propose une ambiance claire. Le choix reste privé au compte. La file possède un seul bouton en bas et le volume vertical s’ouvre au clic. La fenêtre garde des coins carrés. Le style Vinyle affiche le disque entier, avec la pochette centrée sur 50 % de son diamètre ; tourner son bord permet d’avancer dans le morceau.

**Paramètres › Apparence › Animations musicales**, ainsi que le menu Apparence du PiP, propose **Complètes** par défaut, **Auto** pour suivre Windows, ou **Réduites**. Le choix est enregistré par compte et actualise les aperçus. Il règle les paroles, le fond et le vinyle ; le réglage général **Réduire les animations** reste prioritaire dans tous les modes.

Les paroles animées fonctionnent dans le PiP et le plein écran. Le mouvement réagit aux basses lorsque la capture audio est disponible, sans modifier le son. Les longues notes et les vocalises ondulent lettre par lettre ; les syllabes gardent leur découpage et les chœurs peuvent chanter en même temps que deux interprètes, alignés de chaque côté. Le plein écran place la pochette et les commandes à gauche, les paroles à droite, avec des tailles ajustées à l’espace disponible. Le PiP suit la phrase près du haut pour laisser voir la suite. Les doublons sont retirés ; le bouton arrondi **Reprendre la synchronisation** permet de revenir au suivi après un défilement manuel.

Les fichiers voisins portant le même nom que le morceau, avec l’extension `.ttml` ou `.lrc`, apportent les repères temporels ; le TTML a priorité. En leur absence, ou pour enrichir un LRC par ligne, le serveur recherche en arrière-plan une correspondance exacte dans le [catalogue communautaire AMLL](https://github.com/amll-dev/amll-ttml-db), publié sous CC0. Les résultats sont mis en cache localement, dans une limite de 32 Mio et 128 morceaux. Les paroles déjà affichées restent visibles pendant cette recherche. Ce catalogue ne couvre pas tous les titres : les vrais repères de mots/syllabes donnent les effets détaillés ; un LRC classique suit les lignes, et les paroles sans repères restent lisibles. Les vocalises absentes des paroles ne sont pas inventées. Cliquer une ligne avance à ce passage. Le défilement manuel suspend le suivi ; **Reprendre la synchronisation** le réactive. Tout le moteur de rendu est servi localement par CinéVault.

Le fond flouté déforme doucement la pochette avec un rendu WebGL limité en résolution et en cadence ; plusieurs couches CSS prennent le relais si WebGL est indisponible. Il fonctionne en plein écran et dans le PiP. La pause fige sa phase ; la reprise poursuit le mouvement. Le réglage d’animations réduites garde un fond flouté fixe et supprime les déplacements des lettres.

Le rendu utilise les véritables composants d’animation **Animate** et **Emphasize** de [Spicy Lyrics](https://github.com/Spikerko/spicy-lyrics), fournis localement avec leurs sources et licences dans `static_next/vendor/spicy-motion/`. Les sources TypeScript, la feuille de style et le script de construction accompagnent le code généré. Le composant Spicy est sous **AGPL-3.0**, avec les mentions **MIT** de Spring/Fraktality, cubic-spline et d3-ease dans ce même dossier. CinéVault conserve son adaptateur de paroles, ses repères temporels et ses commandes ; cette intégration ne fournit pas les fonctions Spotify de l’extension complète. Aucun compte Spotify ni service privé Spicy n’est nécessaire.

Les chaînes compatibles disposent de **Ouvrir ici**. Leur page ou lecteur officiel apparaît dans une vue WebView2 enfant intégrée à la fenêtre CinéVault, sans lancer de navigateur externe. Le runtime **Microsoft Edge WebView2 Evergreen** est requis sur chaque PC client ; il est installé sur le PC actuel. Le lecteur protégé de Télé-Québec a été testé avec `mediaKeys` actives et une horloge de lecture avançant pendant cinq secondes. L’accès reste soumis aux conditions et à la zone de diffusion du diffuseur.

Les comptes gratuits et les abonnements payants des diffuseurs ne sont pas inclus. Les 77 noms de la liste complémentaire sont recherchables ; **Autres chaînes de ta liste** regroupe les accès payants, les anciennes chaînes et les cas à vérifier. Les directs indisponibles sont masqués automatiquement. CBC Montréal, ICI Télévision Montréal et Natyf TV restent signalés comme accès à vérifier tant que leur lecture n’a pas été confirmée.

## Sauvegardes et entretien automatiques

`server.py` démarre le superviseur de maintenance après **180 secondes**. Il vérifie ensuite les échéances chaque minute : sauvegarde ZIP le **dimanche à 03 h** dans `D:\CineVault`, sauvegarde puis rotation et tri le **premier du mois à 04 h**, et entretien du cache vidéo de `L:\cache video cinevault\hls` **toutes les deux heures**. Les horaires suivent l’heure Windows locale. Les sauvegardes regroupent les bases SQLite et les informations nécessaires au fonctionnement, dans des dossiers par mois et semaine.

Les verrous et les journaux persistants évitent les doublons et permettent le rattrapage après un arrêt. Les tâches Windows gardent leur rôle de secours avec les mêmes protections. Le mois courant est conservé, puis jusqu’à deux archives par mois précédent, avec au moins deux sauvegardes au total. Le nettoyage cible les fichiers temporaires recréables et inactifs ; le tri attend une sauvegarde vérifiée. L’ancien rappel mensuel Codex est en pause (**PAUSED**) : l’entretien fonctionne sans intervention de Codex. Le superviseur sera actif au prochain démarrage normal du serveur. Le détail des protections et des rapports se trouve dans `tools/SAUVEGARDES_CINEVAULT.md`.

## Construction et vérification

Le portable embarque aussi les sources, le builder et les licences du moteur des paroles dans `resources/spicy-lyrics`, pour conserver ces composants même si le dépôt amont disparaît.

```powershell
cd desktop_app
npm ci
npm test
npm run build
```

L’installateur se trouve dans `dist/windows/CineVault-Windows-Installation-VERSION.exe` et la version portable dans `dist/windows/CineVault-Windows-VERSION.exe`. Les dépendances sont épinglées dans `package-lock.json`. Le logo vient des fichiers `static/cinevault-mark.png` et `static/cinevault-logo.png`.

L’exécutable et le moteur de développement acceptent `--self-test --self-test-output CHEMIN.json`. Ce mode utilise un profil de test distinct, ouvre un rendu caché et vérifie les codecs, MSE, le repli de connexion et l’isolation du site. Il ouvre aussi le vrai PiP musical natif avec le code du site, teste ses commandes sur un flux audio silencieux et vérifie sa fermeture/réouverture. Il ne se connecte pas à un compte.

Le mode `--startup-check --startup-check-output CHEMIN.json` suit le démarrage normal avec la vraie session persistante, dans un profil de test distinct. Il vérifie après cinq secondes que la fenêtre reste ouverte et que le site ou le formulaire de reconnexion est chargé. Ces deux vérifications sont à exécuter sur l’EXE portable construit, en plus des tests de connexion.

Le contenu distant tourne avec Node désactivé, isolation de contexte et sandbox. Les messages de configuration ne sont acceptés que depuis l’écran local de l’application. Les certificats et la sécurité web restent actifs. Voir les [règles de sécurité Electron](https://www.electronjs.org/docs/latest/tutorial/security).
