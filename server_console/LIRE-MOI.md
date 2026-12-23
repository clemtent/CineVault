# CinéVault Serveur — Windows 1.12.0

Ouvrir **CineVault-Serveur.exe** dans ce dossier. Conserver `data/` et les DLL à côté de l’EXE : c’est une application Flutter native portable.

## Premier lancement

La console démarre automatiquement `server.py` si son port est libre. Si un serveur fonctionne déjà, elle s’y connecte sans lancer de doublon. Le bouton Redémarrer charge les nouvelles capacités du backend. Aucun serveur réel n’a été redémarré pendant cette publication.

Avec une nouvelle base de comptes, Régie ouvre automatiquement le formulaire du premier administrateur dans **Comptes**. Crée le compte depuis la console Windows sur le PC serveur. Une fois connecté dans le lecteur ou le site, tu peux utiliser le même compte pour administrer ta bibliothèque. La création des membres devient disponible après cette étape. Les serveurs déjà utilisés conservent leurs comptes et leurs administrateurs.

Le dossier et le Python de cet ordinateur sont préconfigurés dans `server-config.json`. Les bibliothèques Python du serveur restent installées dans cet environnement. Pour déplacer la console ou changer le dossier serveur : Paramètres, modifier le chemin, puis Entrée. Le serveur, ses bases et les médias ne sont pas copiés dans l’application.

## Nouveautés 1.12.0

- **Français ou anglais** : Régie s’affiche dans la langue de Windows (français si Windows est en français, anglais sinon). Paramètres → Général → **Langue** permet de choisir Automatique, Français ou English ; le titre de la fenêtre, le menu de la zone de notification et les messages du serveur suivent ce choix.

## Nouveautés 1.10.0

- **Assistant de premier lancement** (version autonome) : compte administrateur, dossiers de films, séries et musique, démarrage avec Windows et fréquence d’analyse.
- **Historique de lecture** : qui a regardé quoi sur 7, 30 ou 90 jours, heures regardées et membres actifs.
- **Correspondances** : corrige une fiche mal identifiée en choisissant le bon titre TMDB.
- **Tâches planifiées** : analyse automatique des bibliothèques (1 à 24 h), état et lancement manuel du ménage, de la sauvegarde, du tri mensuel et du cache vidéo.
- **Accès à distance** : adresses à copier, test de joignabilité depuis Internet et ouverture du port par UPnP après confirmation.
- **Alertes** : notifications Windows quand le serveur s’arrête, qu’un disque manque ou se remplit, qu’une maintenance échoue ou qu’un problème de lecture est signalé.

## Fonctionnement

- **Vue d’ensemble Régie** : état du serveur et historique interactif du réseau, du système, des disques et du GPU. Les vues de 15 minutes, 1 heure et 24 heures conservent les pics mesurés à partir de l’activation de l’historique local. Le stockage liste les volumes montés. Les lectures en direct montrent le compte, l’appareil, la progression et la pochette ou l’affiche disponible.
  Dans **Bibliothèques et stockage**, le bouton **Réorganiser** permet de glisser les cartes à la position voulue. Régie enregistre leur ordre sur ce PC pour la prochaine ouverture.
- Dans **Bibliothèques du lecteur**, crée autant de collections que nécessaire, y compris plusieurs collections d’un même type. Choisis **Photos**, **Vidéos personnelles** ou **Médias mixtes** pour les souvenirs du foyer. Ajoute les dossiers à la collection, lance leur indexation et accorde les accès dans **Comptes**. Tu peux renommer, masquer, retirer ou restaurer chaque collection avec ses dossiers.
- **Lectures en direct** : comptes, titres, artistes, appareils, état et progression. Les clients signalent leur présence ; les clients anciens qui n’envoient aucune activité peuvent ne pas apparaître. La présence web/EXE est publiée avec la mise à jour du site, celle des appareils mobiles dépend de leurs heartbeats existants.
  Pour une lecture associée à un fichier local indexé, **Voir le fichier** le sélectionne dans l’Explorateur Windows et **Ouvrir le dossier** affiche son emplacement.
- **Téléchargements** : file réelle, progression, erreurs, annulation individuelle et report des nouveaux travaux. Les transferts déjà actifs restent à débit réduit lorsque les travaux sont différés.
- **Performances** : processeur et charge par cœur logique, mémoire et pagination, GPU et VRAM, trafic et liens réseau, opérations et latence par disque, processus CinéVault et files HTTP. Les courbes affichent une ou trois minutes d’historique. Certains capteurs dépendent du matériel et des pilotes. Un tiret signale une mesure indisponible.
  Sous Windows, les cartes graphiques détectées affichent leur modèle, la charge du moteur le plus occupé et l’utilisation des mémoires dédiée et partagée, selon les compteurs du pilote. NVIDIA SMI complète les données sur les cartes compatibles quand il est disponible.
- **Tâches de fond** : indexation, génériques, identification, processus enfants avec PID, CPU, mémoire, entrées/sorties, threads et requêtes HTTP en cours. Aucun parcours des disques média n’est ajouté pour les mesures ; les compteurs viennent des bases locales en lecture seule.
- **Bibliothèques** : chaque source affiche l’espace total, utilisé et libre de son volume, son accessibilité et le nombre d’éléments indexés. **Détails du disque** affiche les débits, les opérations par seconde et les compteurs matériels disponibles pour le disque associé par Windows. L’usure, les heures, la température et les erreurs varient selon le disque et son contrôleur. Une alerte de remplacement s’appuie sur l’état matériel ou sur une endurance remontée proche de sa limite. Pour un partage réseau, Régie mesure l’accès au dossier. Les mesures arrivent en arrière-plan.
- **Comptes** : la liste et la fiche défilent ensemble. Les photos de profil sont chargées depuis le serveur et les initiales s’affichent en secours. La fiche rassemble le rôle, la date de création et les accès par bibliothèque. Tu peux créer un membre, modifier ses accès ou le supprimer après confirmation. La suppression révoque ses sessions et efface ses données de compte, dont ses favoris vidéo, son historique, sa progression, ses demandes et ses suggestions. Les administrateurs sont protégés. Le bouton de suppression indique si le serveur doit être redémarré pour activer la fonction.
  Régie propose une photo ou une couleur d’initiales à la création. **Comptes → Invitations** génère un lien à usage unique et peut ouvrir un brouillon de courriel. L’invité peut créer un compte local ou rejoindre le foyer avec son compte existant sur ce serveur. **Paramètres → Foyer et invitations** règle l’adresse, la durée et les bibliothèques proposées.
- **Demandes** : affiches TMDB, titre d’origine, année, copie du titre choisi, filtres et actions de modération.
- **Journaux** : lectures et travaux en cours, fil des événements constatés par le serveur et accès au journal technique complet. Tu peux rechercher, filtrer par source et niveau, inspecter et copier un événement, ou figer seulement le fil. L’export JSON contient les mesures, le journal technique et les événements reçus. Le nouveau fil commence quand le serveur charge le backend mis à jour.
- **Journaux → Connexions** : historique local des connexions réussies ou refusées, avec heure, adresse IP, type de client et localisation approximative si la base locale le permet. Régie conserve au plus 2 000 entrées pendant 30 jours et l’historique commence au chargement du backend mis à jour. Les IP sont résolues sur ce serveur avec [DB-IP City Lite](https://db-ip.com/db/download/ip-to-city-lite), sous licence CC BY 4.0. L’export du diagnostic reste distinct de l’historique des connexions.
- **Paramètres** : lancement automatique, réduction dans la zone de notification, démarrage Windows et débit des téléchargements. Le débit est mémorisé et réappliqué à la connexion d’un nouveau serveur.
  Les options avancées de transcodage, de journal HTTP et de tâches de fond sont appliquées à la prochaine ouverture du serveur par Régie. **Par défaut** reprend la configuration existante du serveur.
  **Transcodage** affiche les encodeurs testés par FFmpeg et les sessions réelles du serveur. Régie présente les réglages matériels correspondant aux encodeurs utilisables sur le PC.
- **Connecter les lecteurs** dans Paramètres affiche les adresses IPv4 de cet ordinateur et rappelle comment se connecter sur Android TV.
- **En-tête** : utilise le menu **Actions du serveur → Personnaliser l’en-tête** pour choisir le nom affiché dans Régie. La barre personnalisée accueille aussi les commandes Windows de réduction, agrandissement et fermeture.

Fermer la fenêtre la réduit par défaut dans la zone de notification. Le menu de l’icône permet de revenir à la console ou de la quitter en gardant le serveur lancé. **Arrêter** force l’arrêt du serveur de ce dossier et de ses enfants, même lancé à la main avec un chemin relatif et sans canal de supervision. **Redémarrer** fait cet arrêt puis relance après vérification du port. Aucun autre programme utilisant le port n’est tué.

Si Windows refuse les droits d’arrêt, le contrôleur demande automatiquement l’élévation administrateur par le dialogue UAC Windows. Seul l’outil d’arrêt est élevé, puis il revérifie le dossier serveur, le port, les PID et leurs dates de création. Annuler l’UAC annule la tentative élevée. Le délai du contrôleur laisse le temps de répondre au dialogue.

Un processus peut avoir reçu l’arrêt forcé tout en restant retenu par des entrées/sorties dans Windows. La console distingue maintenant cet état d’un processus étranger et d’un refus de droits, avec les PID concernés. Elle ne lance jamais un second serveur tant que le port reste bloqué. Un redémarrage Windows peut être nécessaire si le pilote ne libère pas les opérations en attente ([documentation Microsoft](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-terminateprocess)).

Version 1.1.2 : avant l'arrêt forcé, le contrôleur demande au canal privé de fermer
l'écoute HTTP et les connexions de lecture, sans attendre les tâches disque occupées.
Cette demande est bornée à 1,2 seconde et vérifie le dossier, le port, le PID et sa
date de création. Un canal absent ou une ancienne version n'empêche pas l'arrêt
forcé. Les erreurs d'arrêt restent visibles pendant les rafraîchissements.
Le serveur doit charger le nouveau code pour utiliser cette préparation.

## Démarrage Windows

**F11** bascule le plein écran et **Échap** en sort. L’option **Paramètres → Démarrage → Démarrer en plein écran** applique ce mode à la prochaine ouverture de Régie, y compris à la connexion Windows si le lancement automatique est activé.

L’option est désactivée par défaut. L’activer dans Paramètres ajoute une entrée `CineVaultServer` à `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, pour le compte Windows actuel, sans droits administrateur. La désactiver retire cette entrée. Windows peut différer le lancement à l’ouverture de session. Si tu déplaces l’application, désactive puis réactive cette option.

Préférences et canal privé : `%LOCALAPPDATA%\CineVaultServer`. Le canal de supervision écoute uniquement sur `127.0.0.1` avec un secret aléatoire. Il ne contient pas les mots de passe ou jetons des membres. Ne pas partager `connection.json`. Le diagnostic exclut ce secret et masque les jetons reconnus dans les journaux.

## Optimisations publiées

Les connexions en direct, les lectures, l’interface, les métadonnées, les recherches et les images disposent de capacités séparées. Une file pleine reçoit une réponse temporaire 503 avec délai de reprise au lieu d’attendre indéfiniment. Les accès de métadonnées aux disques restent limités à quatre processus, deux secondes par opération, avec cache et regroupement des requêtes identiques. Les analyses optionnelles cèdent la priorité à la lecture directe comme au transcodage.

Ces protections limitent les blocages du serveur ; elles ne suppriment pas les délais d’un disque défaillant, d’une connexion Internet, d’un encodage ou d’un service externe. Aucune modification du partage Films1 ni déplacement des vidéos YouTube n’a été effectué.

## Incidents et redémarrage après les lectures

L’onglet **Incidents** affiche les signalements envoyés depuis les lecteurs et les derniers événements de chaque session. Il regroupe les alertes de stockage, les échecs de maintenance et les erreurs de conversion. Les signalements sont conservés dans `cache/playback_reports.db`.

**Redémarrer après les lectures** garde la demande en attente tant que la console est ouverte, y compris lorsqu’elle est réduite dans la zone de notification. Le serveur vérifie que les lectures surveillées sont terminées et réserve un court créneau au contrôleur. Le même bouton permet d’annuler l’attente.

## Notifications Web du calendrier

Installer `pywebpush` dans l’environnement Python du serveur. Générer une paire VAPID avec `vapid --gen` dans un dossier privé, puis exporter la clé publique avec `vapid --applicationServerKey`. Fournir au processus `CV_WEB_PUSH_PUBLIC_KEY` (clé publique), `CV_WEB_PUSH_PRIVATE_KEY` (chemin absolu du PEM privé) et `CV_WEB_PUSH_CONTACT` (contact `mailto:`).

Sur le site HTTPS, ouvrir **Profil › Mon calendrier › Notifications Web** et accepter l’autorisation du navigateur. Sur Android, l’option d’arrière-plan utilise l’adresse HTTPS configurée et le planificateur du système. Android choisit quand effectuer la vérification périodique.

## Vérification et compilation

`flutter analyze`, `flutter test` dans `server_console/`. Tests backend isolés : `tools/test_http_capacity.py`, `tools/test_server_console.py`, `tools/test_media_storage.py`. Ils n’importent jamais le serveur de production.

Compilation et distribution : `powershell -File tools/build_server_console.ps1`. Le dossier portable et le ZIP sont produits sous `dist/serveur/`. Lancer l’EXE avec `--demo` montre des données fictives sans lancer le serveur. `--demo-first-run` ouvre la configuration d’un serveur fictif neuf. `--self-test --test-output=<chemin.json>` vérifie le démarrage natif en mode caché, sans serveur ni changement du démarrage Windows.

Les mesures système sont échantillonnées environ toutes les 1,5 s, le GPU toutes les 8 s et les compteurs de bibliothèque toutes les 30 s. La console consulte le canal local toutes les 2 s. Les cartes déjà affichées restent présentes pendant les rafraîchissements.

Références : [Flutter Windows](https://docs.flutter.dev/platform-integration/windows/building), [Waitress](https://docs.pylonsproject.org/projects/waitress/en/stable/design.html), [démarrage Windows](https://learn.microsoft.com/en-us/windows/win32/setupapi/run-and-runonce-registry-keys), [signaux de supervision SRE](https://sre.google/sre-book/monitoring-distributed-systems/), [conception des tableaux de bord Grafana](https://grafana.com/docs/grafana/latest/visualizations/dashboards/build-dashboards/best-practices/), [compteurs et oneshot psutil](https://psutil.readthedocs.io/stable/index.html).

## Paquet autonome (installation chez quelqu’un d’autre)

`.venv\Scripts\python.exe tools\build_server_standalone.py` produit `dist\serveur\CineVault-Serveur-Autonome-<version>\` : console, code du serveur (aucune donnée personnelle : ni `cache\`, ni comptes, ni clés, ni journaux), Python complet avec ses bibliothèques (`runtime\python`) et FFmpeg (`runtime\ffmpeg`, GPL v3, licence et accès aux sources dans `SOURCES.txt`). `server-config.json` y porte des chemins relatifs et `"packaged": true` : ces chemins passent avant d’anciens réglages de console sur le PC et ne sont jamais réécrits. Le fichier `server\PACKAGED` désactive les dossiers de bibliothèque par défaut de l’installation d’origine : l’utilisateur ajoute ses propres dossiers.

Le serveur cherche FFmpeg d’abord dans `runtime\ffmpeg` (ou `CV_RUNTIME_DIR`), puis sur le PC. Installeur : `tools\installer\CineVault-Serveur.iss` (Inno Setup 6, installation par utilisateur sans droits admin).
