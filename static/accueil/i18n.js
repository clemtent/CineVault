'use strict';
/* CinéVault · vitrine : langue de la page.
   Français par défaut; anglais si la première langue du navigateur n'est pas le français,
   ou si le visiteur choisit EN. Le choix est gardé (localStorage « cv-lang », ou ?lang=fr|en).
   La détection elle-même se fait dans le <head> (data-lang sur <html>) pour éviter un flash.
   Les textes sont retrouvés par leur version française; un paragraphe qui contient du balisage
   porte data-i18n="clé" et est remplacé en entier par HTML[clé].
   Les titres et résumés TMDB restent en français : le serveur les fournit en français. */
(() => {
  const root = document.documentElement;
  const lang = root.getAttribute('data-lang') === 'en' ? 'en' : 'fr';

  const EN = {
    // ── En-tête, pied de page, commun ──
    'Passer au contenu': 'Skip to content',
    'CinéVault, accueil': 'CinéVault, home',
    'Navigation principale': 'Main navigation',
    'Fonctionnalités': 'Features',
    'TV en direct': 'Live TV',
    'Musique': 'Music',
    'Applications': 'Apps',
    'Guide': 'Guide',
    'Langue': 'Language',
    'Français': 'Français',
    'FR': 'FR',
    'Mon compte': 'My account',
    'Ouvrir le lecteur': 'Open the player',
    'Ouvrir le menu': 'Open menu',
    'Fermer le menu': 'Close menu',
    'Ta médiathèque personnelle, sur ton propre serveur.': 'Your personal media library, on your own server.',
    'Découvrir': 'Explore',
    'Appareils': 'Devices',
    'Aide': 'Help',
    'Dépannage': 'Troubleshooting',
    'Questions fréquentes': 'Frequently asked questions',
    'Compte': 'Account',
    'Visuels et données cinéma fournis par TMDB.': 'Movie images and data provided by TMDB.',
    'Retour en haut': 'Back to top',
    'Fil d’Ariane': 'Breadcrumb',
    'Accueil': 'Home',
    'Ciné': 'Ciné',
    'Vault': 'Vault',
    'CinéVault.': 'CinéVault.',
    'TMDB': 'TMDB',
    'Windows': 'Windows',
    'Android': 'Android',
    'Android TV': 'Android TV',
    'Web': 'Web',
    'Windows · Android · Android TV · Web': 'Windows · Android · Android TV · Web',
    'Régie': 'Régie',
    'Chromecast': 'Chromecast',
    'Widgets': 'Widgets',
    'PowerShell': 'PowerShell',
    'Questions': 'Questions',
    'Installation': 'Installation',

    // ── Accueil : en-tête de page et héros ──
    'CinéVault — Ton cinéma, chez toi': 'CinéVault — Your cinema, at home',
    'CinéVault réunit tes films, tes séries, ta musique, la TV en direct et la radio sur ton propre serveur, avec des applications pour Windows, Android, Android TV et le Web.':
      'CinéVault brings your movies, shows, music, live TV and radio together on your own server, with apps for Windows, Android, Android TV and the web.',
    'Ton serveur média maison': 'Your home media server',
    'Ton cinéma,': 'Your cinema,',
    'chez toi.': 'at home.',
    'Films, séries, musique, TV en direct et radio : CinéVault réunit tout sur ton propre serveur et te suit sur chaque écran de la maison.':
      'Movies, shows, music, live TV and radio: CinéVault brings it all together on your own server and follows you to every screen in the house.',
    'Installer le serveur': 'Install the server',
    'Tes fichiers restent chez toi': 'Your files stay at home',
    'Un compte par personne': 'One account per person',
    'Reprise sur tous tes écrans': 'Resume on every screen',
    'À l’affiche aujourd’hui': 'Showing today',
    'Suspendre le défilement': 'Pause slideshow',
    'Reprendre le défilement': 'Resume slideshow',
    'Voir la fiche de Dune : Deuxième partie': 'View details for Dune: Part Two',
    'Voir la fiche de {0}': 'View details for {0}',
    '2024 · Science-fiction · 2 h 45': '2024 · Science Fiction · 2h 45m',
    'Bande-annonce': 'Trailer',
    'La fiche': 'Details',
    'Choisir une œuvre': 'Choose a title',
    'Films': 'Movies',
    'Séries': 'Shows',
    'Radio': 'Radio',
    'Clips': 'Music videos',
    'Guide télé': 'TV guide',
    'Enregistrements': 'Recordings',
    'Hors ligne': 'Offline',

    // ── Accueil : fonctionnalités ──
    'Tout en un': 'All in one',
    'Une seule app.': 'One app.',
    'Tout ce que tu aimes.': 'Everything you love.',
    'Ta vidéothèque, ta musique, la télé et la radio, réunies dans une interface pensée autant pour le salon que pour le téléphone.':
      'Your videos, music, TV and radio together in one interface, designed as much for the living room as for your phone.',
    'Reprendre': 'Resume',
    'Interstellar': 'Interstellar',
    '1 h 04 restante': '1h 04m left',
    'Films et séries': 'Movies and shows',
    'Fiches détaillées, bandes-annonces, choix de la piste audio et des sous-titres. Tu reprends exactement là où tu t’étais arrêté, peu importe l’écran.':
      'Detailed pages, trailers, and your choice of audio track and subtitles. Pick up exactly where you left off, whatever the screen.',
    'Ma liste': 'My list',
    'Reprise': 'Resume',
    'Sous-titres': 'Subtitles',
    'Coffrets de sagas': 'Saga box sets',
    'Demandes': 'Requests',
    'Paroles qui s’animent au rythme de la chanson, égaliseur 10 bandes et radio qui enchaîne toute seule.':
      'Lyrics that move with the song, a 10-band equalizer and a radio that keeps the music going on its own.',
    'Découvrir la musique': 'Explore music',
    'Des chaînes gratuites d’ici et d’ailleurs, un vrai guide télé, le retour en arrière et les enregistrements.':
      'Free channels from here and around the world, a real TV guide, rewind and recordings.',
    'Découvrir la télé': 'Explore live TV',
    'Nouvelles': 'News',
    'Météo': 'Weather',
    'Cuisine': 'Cooking',
    'Match en direct': 'Live game',
    'Film de la soirée': 'Tonight’s movie',
    'Les stations de Montréal et du monde, avec le titre qui joue en direct. Tes trois favorites t’attendent sur l’accueil.':
      'Stations from Montréal and around the world, with the song that’s playing right now. Your three favourites wait for you on the home screen.',
    'Tes vidéoclips rangés par genre, par année et par énergie, prêts à jouer en continu.':
      'Your music videos sorted by genre, year and energy, ready to play back to back.',
    'Télécharge un film ou un épisode sur ton téléphone ou ton PC, et regarde-le sans réseau. Ta progression suit au retour.':
      'Download a movie or episode to your phone or PC and watch it without a connection. Your progress catches up when you’re back.',
    'É': 'É', 'M': 'M', 'L': 'L', 'J': 'J',
    'Toute la maison': 'The whole household',
    'Un compte par personne : chacun garde sa liste, son historique et ses accès aux bibliothèques.':
      'One account per person: everyone keeps their own list, history and library access.',

    // ── Accueil : rayon d'affiches ──
    'Tendances du jour · TMDB': 'Trending today · TMDB',
    'Tendances du jour': 'Trending today',
    'Tendances TMDB': 'TMDB trending',
    'Sélection CinéVault': 'CinéVault picks',
    'Ce soir, on regarde quoi?': 'What are we watching tonight?',
    'Type de contenu': 'Content type',
    'Affiches précédentes': 'Previous posters',
    'Affiches suivantes': 'Next posters',
    'Les titres présentés ne sont pas fournis avec CinéVault : la lecture dépend des fichiers de ton serveur.':
      'The titles shown are not included with CinéVault: what you can play depends on the files on your server.',
    '{0}, {1} : voir la fiche': '{0}, {1}: view details',
    'Fiche et bande-annonce': 'Details and trailer',
    'Voir la fiche': 'View details',
    'Série': 'Series',
    'Film': 'Movie',

    // ── Accueil : TV en direct ──
    'La télé,': 'Live TV,',
    'comme un vrai décodeur.': 'just like a set-top box.',
    'Des chaînes gratuites du Canada, de la France, des États-Unis et d’ailleurs, avec le guide des émissions sur plusieurs jours.':
      'Free channels from Canada, France, the United States and beyond, with a programme guide covering several days.',
    'Ce qui joue maintenant et plus tard, chaîne par chaîne, avec les images des émissions.':
      'What’s on now and later, channel by channel, with pictures of each show.',
    'Retour en arrière': 'Rewind',
    'Mets sur pause, recule jusqu’à deux heures, puis reviens au direct.': 'Pause, rewind up to two hours, then jump back to live.',
    'Programme une émission ou toute une série depuis le guide : ça s’enregistre même si tu ne regardes pas.':
      'Schedule a show or a whole series from the guide: it records even when you’re not watching.',
    'Mes chaînes': 'My channels',
    'Tes chaînes favorites t’attendent directement sur l’accueil.': 'Your favourite channels wait for you right on the home screen.',
    'Direct': 'Live',
    '12 · Cinéma': '12 · Movies',
    'Revenir au direct': 'Back to live',
    '− 12 min': '− 12 min',
    'Ce soir': 'Tonight',
    'Bulletin de nouvelles': 'Evening news',
    'Grand reportage': 'Special report',
    'Résumé': 'Highlights',
    'Jeunesse': 'Kids',
    'Documentaire nature': 'Nature documentary',

    // ── Accueil : musique ──
    'Ta musique,': 'Your music,',
    'mise en scène.': 'centre stage.',
    'Ta collection prend vie : grandes pochettes, paroles synchronisées et enchaînements soignés, du téléphone jusqu’à la télé du salon.':
      'Your collection comes alive: big album art, synced lyrics and smooth transitions, from your phone to the living-room TV.',
    'Paroles animées': 'Animated lyrics',
    'Les paroles défilent et s’animent au rythme de la voix.': 'Lyrics scroll and light up in time with the voice.',
    'Écoute à plusieurs': 'Listen together',
    'Avec Jam, écoutez la même musique au même moment, même à distance.': 'With Jam, listen to the same music at the same time, even from far away.',
    'Égaliseur 10 bandes': '10-band equalizer',
    'Règle le son à ton goût, sans toucher aux fichiers.': 'Tune the sound to your taste without touching your files.',
    'Lecture en cours': 'Now playing',
    'Lumière d’or': 'Golden Light',
    'Ton artiste préféré': 'Your favourite artist',
    'Les néons s’allument sur la ville': 'Neon lights come on across the city',
    'On monte le son, la nuit est à nous': 'Turn it up, the night is ours',
    'Et chaque refrain nous ramène ici': 'And every chorus brings us back here',
    'Sous la lumière d’or, on danse encore': 'Under the golden light, we’re still dancing',
    'Radio en direct': 'Live radio',
    'Montréal': 'Montréal',
    'Jam': 'Jam',
    '2 personnes à l’écoute': '2 people listening',

    // ── Accueil : appareils ──
    'Sur tous tes écrans.': 'On all your screens.',
    'Au même endroit.': 'All in one place.',
    'Commence un film sur la télé du salon, finis-le au lit sur ton téléphone. Ta progression suit ton compte, d’un appareil à l’autre.':
      'Start a movie on the living-room TV and finish it in bed on your phone. Your progress follows your account from one device to the next.',
    'Dune : Deuxième partie': 'Dune: Part Two',
    'The Last of Us': 'The Last of Us',
    'Le Robot sauvage': 'The Wild Robot',
    'Pensée pour la télécommande. Connecte la télé en scannant un code QR avec ton téléphone.':
      'Built for the remote. Connect the TV by scanning a QR code with your phone.',
    'Télécommande': 'Remote control',
    'Code QR': 'QR code',
    'Audio et sous-titres': 'Audio and subtitles',
    'Voir l’application': 'See the app',
    'Widgets d’écran d’accueil, diffusion vers la télé, contrôles sur l’écran verrouillé et téléchargements hors ligne.':
      'Home-screen widgets, casting to the TV, lock-screen controls and offline downloads.',
    'Le lecteur de bureau, avec sa fenêtre flottante pour garder ta vidéo ou ta musique à portée de main.':
      'The desktop player, with a floating window to keep your video or music within reach.',
    'Fenêtre flottante': 'Floating window',
    'Navigateur': 'Browser',
    'Rien à installer : ouvre l’adresse de ton serveur sur le réseau de la maison et c’est parti.':
      'Nothing to install: open your server’s address on your home network and you’re all set.',
    'Aucune installation': 'Nothing to install',
    'Tous les ordis': 'Any computer',
    'Voir comment': 'See how',

    // ── Accueil : serveur (Régie) ──
    'Ton serveur': 'Your server',
    'Ta médiathèque.': 'Your library.',
    'Tes règles.': 'Your rules.',
    'CinéVault tourne sur ton PC Windows. Avec Régie, tu choisis les dossiers à partager, tu crées les comptes du foyer et tu vois ce qui joue en direct.':
      'CinéVault runs on your Windows PC. With Régie, you choose which folders to share, create accounts for your household and see what’s playing right now.',
    'Dossiers et bibliothèques': 'Folders and libraries',
    'Ajoute tes dossiers et choisis les sections qui apparaissent dans le lecteur.': 'Add your folders and choose which sections appear in the player.',
    'Accès par bibliothèque': 'Access by library',
    'Décide qui voit quoi. Chacun garde ses listes et son historique.': 'Decide who sees what. Everyone keeps their own lists and history.',
    'Photos et vidéos du foyer': 'Household photos and videos',
    'Tes souvenirs de famille, à côté de tes films.': 'Your family memories, right next to your movies.',
    'Demandes de films et séries': 'Movie and show requests',
    'Chacun peut demander un titre; tu vois tout au même endroit.': 'Anyone can request a title; you see every request in one place.',
    'Aperçu interactif': 'Interactive preview',
    'Sections de Régie (aperçu)': 'Régie sections (preview)',
    'Vue d’ensemble': 'Overview',
    'Bibliothèques': 'Libraries',
    'Comptes': 'Accounts',
    'Performances': 'Performance',
    'Indexation': 'Indexing',
    'Suivre les dossiers analysés': 'Follow folder scans',
    'Lectures en direct': 'Live playback',
    'Voir qui regarde ou écoute': 'See who’s watching or listening',
    'Stockage': 'Storage',
    'Consulter l’espace des volumes': 'Check drive space',
    'Dossiers': 'Folders',
    'Associer un dossier à une bibliothèque': 'Link a folder to a library',
    'Organisation': 'Organization',
    'Nommer ou masquer une section': 'Name or hide a section',
    'Catalogue': 'Catalogue',
    'Actualiser les fiches et les affiches': 'Refresh details and posters',
    'Profils': 'Profiles',
    'Créer un compte pour chaque personne': 'Create an account for each person',
    'Invitations': 'Invitations',
    'Inviter un membre à rejoindre le foyer': 'Invite someone to join the household',
    'Autorisations': 'Permissions',
    'Choisir les bibliothèques accessibles': 'Choose which libraries they can see',
    'Historique': 'History',
    'Repérer les pics de charge sur 24 h': 'Spot load peaks over 24 hours',
    'Carte graphique': 'Graphics card',
    'Suivre la charge et la mémoire vidéo': 'Track GPU load and video memory',
    'Disques': 'Drives',
    'Vérifier l’espace libre et la santé des volumes': 'Check free space and drive health',

    // ── Accueil : installation, questions, fin ──
    'Prêt en trois étapes.': 'Ready in three steps.',
    'Commence sur le PC qui héberge tes médias, puis connecte tes appareils sur le réseau de la maison.':
      'Start on the PC that hosts your media, then connect your devices on your home network.',
    'Installe Régie': 'Install Régie',
    'Sur le PC Windows qui héberge tes fichiers, lance la version autonome de CinéVault Serveur. Python et FFmpeg sont inclus.':
      'On the Windows PC that hosts your files, run the standalone CinéVault Server. Python and FFmpeg are included.',
    'Configure ton foyer': 'Set up your household',
    'Crée le premier compte administrateur, choisis tes dossiers et lance leur indexation.':
      'Create the first admin account, choose your folders and start indexing them.',
    'Connecte tes écrans': 'Connect your screens',
    'Entre l’adresse du serveur dans l’application, ou ouvre-la simplement dans ton navigateur.':
      'Enter the server’s address in the app, or simply open it in your browser.',
    'Suivre le guide d’installation': 'Follow the installation guide',
    'Les applications': 'The apps',
    'Tu te demandes…': 'You might be wondering…',
    'Le guide couvre l’installation pas à pas et les problèmes courants.': 'The guide covers step-by-step installation and common problems.',
    'Consulter le dépannage': 'See troubleshooting',
    'CinéVault fournit-il les films et la musique?': 'Does CinéVault provide the movies and music?',
    'Non. CinéVault organise et lit les médias que tu ajoutes depuis tes propres dossiers.':
      'No. CinéVault organizes and plays the media you add from your own folders.',
    'Le PC serveur doit-il rester allumé?': 'Does the server PC need to stay on?',
    'Oui : il doit rester allumé, connecté au réseau et exécuter le serveur pendant que les autres appareils l’utilisent.':
      'Yes: it needs to stay on, connected to the network and running the server while other devices use it.',
    'Faut-il installer Python sur tous les appareils?': 'Do I need Python on every device?',
    'Non. La version autonome du serveur inclut Python et FFmpeg. Sur les autres appareils, utilise l’application CinéVault ou le navigateur.':
      'No. The standalone server includes Python and FFmpeg. On other devices, use the CinéVault app or the browser.',
    'Est-ce que chaque personne garde sa progression?': 'Does each person keep their own progress?',
    'Oui. Crée un compte par personne dans Régie pour que chacun retrouve sa progression, son historique et ses favoris.':
      'Yes. Create one account per person in Régie so everyone keeps their own progress, history and favourites.',
    'Je peux regarder sans réseau?': 'Can I watch without a connection?',
    'Oui : télécharge d’abord le film ou l’épisode dans l’application Android ou Windows. Ta progression se synchronise quand tu retrouves ton serveur.':
      'Yes: first download the movie or episode in the Android or Windows app. Your progress syncs once you’re back in touch with your server.',
    'La salle est prête.': 'The theatre is ready.',
    'Les lumières s’éteignent.': 'The lights go down.',
    'Ouvre ton lecteur et retrouve tout ce que tu aimes, au même endroit.': 'Open your player and find everything you love, in one place.',

    // ── Accueil : fiche ──
    'Fermer la fiche': 'Close details',
    'Chercher dans le lecteur': 'Search in the player',
    'La bande-annonce est lue depuis YouTube, seulement quand tu la demandes.': 'The trailer plays from YouTube, only when you ask for it.',
    'Fermer la bande-annonce': 'Close trailer',
    'Le résumé en français n’est pas encore disponible.': 'No summary is available yet.',
    'Création · {0}': 'Created by {0}',
    'Réalisation · {0}': 'Directed by {0}',

    // ── Guide ──
    'Guide d’installation · CinéVault': 'Installation guide · CinéVault',
    'Installe le serveur CinéVault, configure Régie et connecte ton navigateur, ton PC Windows ou ton appareil Android.':
      'Install the CinéVault server, set up Régie and connect your browser, Windows PC or Android device.',
    'Guide d’installation': 'Installation guide',
    'Installer': 'Install',
    'Tu héberges le serveur? Commence sur le PC Windows qui a accès à tes disques. Tu rejoins un foyer existant? Passe directement à la connexion de ton appareil.':
      'Hosting the server? Start on the Windows PC that can reach your drives. Joining an existing household? Skip straight to connecting your device.',
    'Préparer le serveur': 'Prepare the server',
    'Connecter mon appareil': 'Connect my device',
    'Ce qu’il te faut': 'What you need',
    'Un PC Windows': 'A Windows PC',
    'Allumé quand tu veux regarder': 'On whenever you want to watch',
    'Tes dossiers de médias': 'Your media folders',
    'Sur un disque ou un partage réseau': 'On a drive or a network share',
    'Le réseau de la maison': 'Your home network',
    'Pour relier tes appareils au serveur': 'To connect your devices to the server',
    'Voir les applications': 'See the apps',
    'Sur cette page': 'On this page',
    'Prérequis': 'Requirements',
    'Connecter un appareil': 'Connect a device',
    'Ton serveur est déjà en ligne?': 'Server already online?',
    'Préparer le PC serveur': 'Prepare the server PC',
    'Le PC serveur': 'The server PC',
    'Un PC Windows qui peut rester allumé lorsque tu souhaites utiliser CinéVault, avec accès aux disques ou aux partages qui contiennent tes médias.':
      'A Windows PC that can stay on whenever you want to use CinéVault, with access to the drives or shares that hold your media.',
    'CinéVault Serveur': 'CinéVault Server',
    'La version autonome inclut Régie, le serveur, Python et les outils vidéo FFmpeg et ffprobe. Le lecteur s’installe séparément sur les appareils de ton choix.':
      'The standalone version includes Régie, the server, Python and the FFmpeg and ffprobe video tools. The player is installed separately on the devices you choose.',
    'Connecte d’abord le serveur et tes appareils au même réseau local. Essaie le lecteur Web avant d’installer des applications clientes.':
      'First connect the server and your devices to the same local network. Try the web player before installing any client apps.',
    'Installer le serveur Windows': 'Install the Windows server',
    'Ouvrir la version autonome': 'Open the standalone version',
    'Configurer ton foyer': 'Set up your household',
    'Dans l’assistant de Régie, crée le premier administrateur, indique tes dossiers de films, de séries et de musique et choisis la fréquence des analyses. Vérifie que le serveur est en ligne.':
      'In the Régie setup assistant, create the first administrator, point it to your movie, show and music folders and choose how often they’re scanned. Check that the server is online.',
    'Partager tes bibliothèques': 'Share your libraries',
    'Installation manuelle depuis le code source': 'Manual installation from source code',
    'Préparer l’environnement Python': 'Set up the Python environment',
    'Copier': 'Copy',
    'Copié': 'Copied',
    'Commandes copiées.': 'Commands copied.',
    'Sélectionne les commandes pour les copier manuellement.': 'Select the commands to copy them manually.',
    'Documentation des environnements Python': 'Python virtual environments documentation',
    'Lancer Régie': 'Launch Régie',
    'Créer le premier administrateur': 'Create the first administrator',
    'Ajouter une bibliothèque': 'Add a library',
    'Connecter tes appareils': 'Connect your devices',
    'Exemple d’adresse locale': 'Example local address',
    'Navigateur Web': 'Web browser',
    'Téléphone ou tablette Android': 'Android phone or tablet',
    'Installe l’APK CinéVault sur ton appareil et renseigne l’adresse locale dans l’écran de configuration.':
      'Install the CinéVault APK on your device and enter the local address on the setup screen.',
    'Installe l’APK CinéVault sur ta télé ou ton boîtier Android TV. Utilise la télécommande pour entrer l’adresse et sélectionner les champs de connexion.':
      'Install the CinéVault APK on your Android TV or set-top box. Use the remote to enter the address and move between the sign-in fields.',
    'Comparer les applications': 'Compare the apps',
    'Régie indique que le serveur est hors ligne.': 'Régie says the server is offline.',
    'La page est inaccessible depuis un autre appareil.': 'The page won’t load from another device.',
    'Vérifie l’adresse locale, le port, le réseau de l’appareil et que le PC serveur est réveillé. Un Wi-Fi invité peut isoler les appareils. Si nécessaire, vérifie que le pare-feu Windows autorise les connexions du serveur sur ton réseau privé.':
      'Check the local address, the port, the device’s network and that the server PC is awake. A guest Wi-Fi network can isolate devices. If needed, check that Windows Firewall allows the server’s connections on your private network.',
    'Un dossier apparaît vide.': 'A folder shows up empty.',
    'Certains films refusent de démarrer.': 'Some movies won’t start.',
    'Dois-je installer Python sur chaque appareil?': 'Do I need to install Python on every device?',
    'La version autonome inclut déjà Python. Sur les autres appareils, ouvre le lecteur Web ou installe l’application CinéVault adaptée à ton appareil.':
      'The standalone version already includes Python. On your other devices, open the web player or install the CinéVault app made for that device.',
    'Dois-je copier mes films sur le PC serveur?': 'Do I need to copy my movies to the server PC?',
    'Le serveur peut indexer les fichiers à leur emplacement actuel, sur un disque ou un partage réseau. Le compte Windows qui lance le serveur doit pouvoir lire les dossiers sélectionnés.':
      'The server can index files where they already are, on a drive or a network share. The Windows account that runs the server must be able to read the selected folders.',
    'Chaque personne peut-elle avoir sa propre progression?': 'Can each person keep their own progress?',
    'Comment inviter quelqu’un à rejoindre le foyer?': 'How do I invite someone to join the household?',
    'Puis-je accéder à mes médias en dehors de la maison?': 'Can I reach my media away from home?',
    'Pour l’accès à distance, le PC serveur doit rester allumé et le lecteur doit disposer d’une adresse configurée pour cet accès. Commence par valider la connexion sur le réseau de la maison. Utilise une adresse HTTPS pour un accès publié sur Internet.':
      'For remote access, the server PC must stay on and the player needs an address set up for that access. Start by making sure the connection works on your home network. Use an HTTPS address for access published on the internet.',
    'Tout est prêt?': 'All set?',
    'Ouvre le lecteur et retrouve tes bibliothèques, tes favoris et ta progression.': 'Open the player to find your libraries, favourites and progress.',

    // ── Applications ──
    'Applications CinéVault': 'CinéVault apps',
    'Choisis le lecteur CinéVault pour Windows, Android, Android TV ou le navigateur, puis connecte-le à ton serveur.':
      'Choose the CinéVault player for Windows, Android, Android TV or the browser, then connect it to your server.',
    'Ouvre ta médiathèque dans ce navigateur ou choisis une application pour ton PC, ton téléphone ou la télé du salon.':
      'Open your media library in this browser, or choose an app for your PC, your phone or the living-room TV.',
    'Ouvrir le lecteur Web': 'Open the web player',
    'Choisir par appareil.': 'Pick your device.',
    'Chaque lecteur se connecte à ton serveur : avec ton compte, tu retrouves tes bibliothèques, tes favoris et ta progression.':
      'Every player connects to your server: sign in and your libraries, favourites and progress are right there.',
    'Lecteur de bureau': 'Desktop player',
    'Garde ta vidéo ou ta musique à portée de main grâce à la fenêtre flottante du lecteur de bureau.':
      'Keep your video or music within reach with the desktop player’s floating window.',
    'Installe le lecteur ou utilise la version portable.': 'Install the player or use the portable version.',
    'Prépare tes téléchargements pour une lecture hors ligne.': 'Prepare your downloads to watch offline.',
    'Télécharger pour Windows': 'Download for Windows',
    'Téléphone et tablette': 'Phone and tablet',
    'Sur téléphone ou tablette, reprends un épisode depuis l’accueil et bascule en plein écran.':
      'On a phone or tablet, resume an episode from the home screen and switch to full screen.',
    'Installe le fichier APK sur ton appareil Android.': 'Install the APK file on your Android device.',
    'Entre l’adresse de ton serveur au premier lancement.': 'Enter your server’s address the first time you open it.',
    'Widgets d’écran d’accueil, diffusion vers la télé et contrôles sur l’écran verrouillé.': 'Home-screen widgets, casting to the TV and lock-screen controls.',
    'Image dans l’image': 'Picture-in-picture',
    'Télécharger pour Android': 'Download for Android',
    'Télé et boîtier': 'TV and set-top box',
    'Choisis ta série avec les flèches de la télécommande, puis lance l’épisode avec la touche OK.':
      'Pick your show with the remote’s arrow keys, then start the episode with OK.',
    'Installe l’APK sur ta télé ou ton boîtier Android TV.': 'Install the APK on your Android TV or set-top box.',
    'Connecte la télé en scannant un code QR avec ton téléphone.': 'Connect the TV by scanning a QR code with your phone.',
    'Change la piste audio et les sous-titres en cours de lecture.': 'Switch the audio track and subtitles while you watch.',
    'Télécharger pour Android TV': 'Download for Android TV',
    'Le serveur héberge aussi son lecteur. Ouvre-le directement dans ton navigateur et retrouve les bibliothèques de ton compte.':
      'The server hosts its own player too. Open it straight in your browser and find your account’s libraries.',
    'Sur le réseau de la maison, utilise l’adresse affichée dans Régie.': 'On your home network, use the address shown in Régie.',
    'Sur un ordinateur partagé, déconnecte-toi depuis ton profil après la lecture.': 'On a shared computer, sign out from your profile when you’re done.',
    'Régie, sur le PC serveur': 'Régie, on the server PC',
    'Installe Régie sur le PC Windows qui a accès à tes médias. Elle te permet de choisir les dossiers à partager, de créer les comptes du foyer et de suivre les lectures en cours.':
      'Install Régie on the Windows PC that can reach your media. It lets you choose which folders to share, create household accounts and follow what’s playing.',
    'Télécharger Régie': 'Download Régie',
    'Connexion': 'Connection',
    'Relier une application à ton serveur.': 'Connect an app to your server.',
    'Démarre le serveur': 'Start the server',
    'Indique son adresse': 'Enter its address',
    'Relie l’appareil au réseau de la maison, puis saisis l’adresse locale dans le lecteur ou dans le navigateur.':
      'Connect the device to your home network, then enter the local address in the player or the browser.',
    'Ouvre ta session': 'Sign in',
    'Utilise ton compte du foyer pour retrouver tes bibliothèques, tes favoris et ta progression.':
      'Use your household account to find your libraries, favourites and progress.',
    'Voir les étapes par appareil': 'See the steps for each device',
    'Voir le guide': 'See the guide',
    'Fermer': 'Close',
    'Le lecteur Windows': 'The Windows player',
    'L’installateur ou la version portable du lecteur Windows.': 'The installer or the portable version of the Windows player.',
    'Le lecteur Android': 'The Android player',
    'Le fichier APK pour les téléphones et tablettes Android.': 'The APK file for Android phones and tablets.',
    'Le lecteur Android TV': 'The Android TV player',
    'Le fichier APK pour un appareil Android TV.': 'The APK file for an Android TV device.',
    'CinéVault Serveur · Régie': 'CinéVault Server · Régie',
    'L’archive portable de Régie pour le PC Windows qui héberge tes médias.': 'The portable Régie archive for the Windows PC that hosts your media.',
    'Télécharger CinéVault': 'Download CinéVault',
    'Le lien de téléchargement sera ajouté ici.': 'The download link will be added here.',
    'Les fichiers à télécharger seront proposés ici. Retrouve les formats et les étapes de configuration sur la page Applications.':
      'Downloadable files will be offered here. Formats and setup steps are on the Apps page.',
    'Voir les étapes d’installation': 'See the installation steps',
    'L’installateur de CinéVault Serveur pour le PC Windows qui héberge tes médias : Régie, serveur, Python et FFmpeg inclus.':
      'The CinéVault Server installer for the Windows PC that hosts your media: Régie, server, Python and FFmpeg included.',
    'Bientôt disponible : le lien de téléchargement sera ajouté ici.': 'Coming soon: the download link will be added here.',
    'Version {0}': 'Version {0}',
    'Empreinte SHA-256': 'SHA-256 checksum',
    'Télécharger': 'Download',

    // ── Conditions et confidentialité ──
    'Conditions et confidentialité': 'Terms and privacy',
    'Communauté': 'Community',
    'Une question, une idée?': 'A question or an idea?',
    'Rejoins la communauté sur': 'Join the community at',
    'Où poser une question ou proposer une idée?': 'Where can I ask a question or suggest an idea?',
    'Rejoins la communauté CinéVault pour l’entraide, les idées et les nouveautés :': 'Join the CinéVault community for help, ideas and news:',
    'Conditions et confidentialité · CinéVault': 'Terms and privacy · CinéVault',
    'Conditions d’utilisation et confidentialité de CinéVault : tes fichiers et tes comptes restent sur ton serveur.':
      'CinéVault terms of use and privacy: your files and accounts stay on your server.',
    'CinéVault s’installe chez toi. Tes fichiers, tes comptes et ton historique restent sur ton serveur : rien n’est envoyé à l’auteur de CinéVault.':
      'CinéVault runs at home. Your files, accounts and history stay on your server: nothing is sent to CinéVault’s author.',
    'En bref': 'In short',
    'Tes données restent chez toi': 'Your data stays at home',
    'Aucun compte CinéVault, aucune statistique': 'No CinéVault account, no analytics',
    'Tes fichiers, ta responsabilité': 'Your files, your responsibility',
    'CinéVault ne fournit aucun film ni aucune série': 'CinéVault provides no movies or series',
    'Logiciel gratuit, fourni tel quel': 'Free software, provided as is',
    'Sans garantie': 'No warranty',
    'Le logiciel': 'The software',
    'Tes contenus': 'Your content',
    'Confidentialité': 'Privacy',
    'Services tiers': 'Third-party services',
    'Garantie': 'Warranty',
    'Garantie et responsabilité': 'Warranty and liability',
    'CinéVault est un logiciel gratuit que tu installes sur ton propre ordinateur : un serveur, sa console Régie et des lecteurs pour Windows, Android, Android TV et le navigateur. Ce n’est pas un service en ligne : c’est toi qui fais fonctionner ton serveur.':
      'CinéVault is free software that you install on your own computer: a server, its Régie console, and players for Windows, Android, Android TV and the browser. It isn’t an online service: you run your own server.',
    'En installant ou en utilisant CinéVault, tu acceptes ces conditions. Si tu n’es pas d’accord, n’utilise pas le logiciel.':
      'By installing or using CinéVault, you accept these terms. If you don’t agree, don’t use the software.',
    'CinéVault ne fournit, ne vend et n’héberge aucun film, aucune série, aucune musique ni aucune chaîne. Il organise et diffuse, pour ton foyer, les fichiers que tu choisis d’ajouter.':
      'CinéVault doesn’t provide, sell or host any movies, series, music or channels. It organises and streams, for your household, the files you choose to add.',
    'Tu es responsable des fichiers que tu ajoutes et des personnes avec qui tu les partages.':
      'You are responsible for the files you add and for the people you share them with.',
    'N’ajoute que des contenus que tu as le droit d’utiliser, et respecte le droit d’auteur de ton pays.':
      'Only add content you have the right to use, and respect the copyright law of your country.',
    'Les clips YouTube et la TV en direct donnent accès à des contenus publics de tiers : leurs conditions d’utilisation s’appliquent.':
      'YouTube clips and live TV give access to public third-party content: their terms of use apply.',
    'L’auteur de CinéVault ne reçoit aucune donnée : pas de compte CinéVault, pas de statistiques d’utilisation, pas de publicité.':
      'CinéVault’s author receives no data: no CinéVault account, no usage statistics, no ads.',
    'Pour les affiches, les guides et les clips, ton serveur interroge des services publics. Ces services voient l’adresse IP de ton serveur et appliquent leurs propres conditions.':
      'For posters, guides and clips, your server queries public services. These services see your server’s IP address and apply their own terms.',
    'CinéVault est fourni « tel quel », sans garantie d’aucune sorte. Dans la mesure permise par la loi, son auteur n’est pas responsable des pertes de données, des interruptions ou des dommages liés à son utilisation. Garde des copies de sauvegarde de tes fichiers.':
      'CinéVault is provided “as is”, without warranty of any kind. To the extent permitted by law, its author is not liable for data loss, interruptions or damage related to its use. Keep backup copies of your files.',
    'Ces conditions peuvent changer avec une nouvelle version de CinéVault. La date ci-dessous indique la dernière mise à jour.':
      'These terms may change with a new version of CinéVault. The date below shows the last update.',
    'Dernière mise à jour : 14 décembre 2026': 'Last updated: December 14, 2026',
  };

  // Genres TMDB (en français côté serveur) : traduits sans être signalés s'il en manque un.
  const GENRES = {
    'Action': 'Action', 'Aventure': 'Adventure', 'Animation': 'Animation', 'Comédie': 'Comedy', 'Crime': 'Crime',
    'Documentaire': 'Documentary', 'Drame': 'Drama', 'Familial': 'Family', 'Fantastique': 'Fantasy', 'Histoire': 'History',
    'Horreur': 'Horror', 'Musique': 'Music', 'Mystère': 'Mystery', 'Romance': 'Romance', 'Science-Fiction': 'Science Fiction',
    'Science-fiction': 'Science Fiction', 'Téléfilm': 'TV Movie', 'Thriller': 'Thriller', 'Guerre': 'War', 'Western': 'Western',
    'Action & Adventure': 'Action & Adventure', 'Science-Fiction & Fantastique': 'Sci-Fi & Fantasy',
    'Guerre & Politique': 'War & Politics', 'Drame historique': 'Historical drama', 'Suspense': 'Thriller', 'Satire': 'Satire',
  };

  // Paragraphes qui contiennent du balisage : remplacés en entier.
  // Les libellés de Régie restent en français (c'est ce qu'affiche l'application), avec leur sens entre parenthèses.
  const HTML = {
    'a-title': 'CinéVault <span class="gold-text">players.</span>',
    'a-step-1': 'In Régie, check that the server is online and note its address in <strong>Paramètres › Réseau et lecteurs</strong> (Settings › Network and players).',
    'g-inst-1': 'Run the CinéVault Server installer. With the portable version, extract the whole archive to a folder of your choice, then open <code>CineVault-Serveur.exe</code>. Keep the <code>server</code>, <code>runtime</code> and <code>data</code> folders next to the app.',
    'g-inst-3': 'In <strong>Bibliothèques › Ajouter une bibliothèque</strong> (Libraries › Add a library), choose the type, name the collection and add its folder. For example, you can keep family videos separate from your movies. In <strong>Comptes</strong> (Accounts), give access to the members you choose.',
    'g-man-intro': 'This method uses the folder that contains <code>server.py</code> and <code>requirements.txt</code>, the portable console, <a href="https://www.python.org/downloads/windows/">Python 3.12 for Windows</a> and <a href="https://ffmpeg.org/download.html">FFmpeg with ffprobe</a>.',
    'g-man-1a': 'Open PowerShell in the folder that contains <code>server.py</code>. These commands create an environment in <code>.venv</code> and install the server’s dependencies into it.',
    'g-man-1b': 'If the <code>py</code> launcher can’t find Python, check that <code>python --version</code> reports 3.12, then use <code>python -m venv .venv</code> for the first command.',
    'g-man-2a': 'Extract the whole Régie archive, then run <code>CineVault-Serveur.exe</code>. Open <strong>Paramètres › Réseau et lecteurs › Connexion et lancement</strong> (Settings › Network and players › Connection and startup). Enter the folder that contains <code>server.py</code> and the full path to the new <code>.venv\\Scripts\\python.exe</code>. The default port is <code>5174</code>.',
    'g-man-2b': 'Add the folder containing <code>ffmpeg.exe</code> and <code>ffprobe.exe</code> to the Windows <code>PATH</code>, or set the FFmpeg path in <strong>Paramètres › Transcodage</strong> (Settings › Transcoding). Then check that Régie shows the server as online.',
    'g-man-3': 'With a new accounts database, Régie opens the form in <strong>Comptes</strong> (Accounts). Create your admin account from the server PC, then use the same credentials in the player. If you’re reusing an installation, sign in with your existing account.',
    'g-man-4a': 'In <strong>Bibliothèques</strong> (Libraries), choose the media type and add the matching folder. For example, link your movies folder to <strong>Films</strong> and your seasons folder to <strong>Séries</strong>. Start indexing and check the first titles in the player.',
    'g-man-4b': 'You can rename and show the libraries you want. In <strong>Comptes</strong> (Accounts), give each member the libraries they can browse.',
    'g-dev-intro': 'On the server PC, open <strong>Paramètres › Réseau et lecteurs</strong> (Settings › Network and players) in Régie and note the IPv4 address it shows. On each device, use that address with the port shown, then sign in with your CinéVault account.',
    'g-dev-addr': 'Replace the example with the values from Régie. The address <code>127.0.0.1</code> only works on the PC that hosts the server.',
    'g-dev-web': 'Type the address into the browser’s address bar. If this guide is open on your server, you can also <a href="/#/">launch the web player here</a>.',
    'g-dev-win': 'Open the CinéVault player installer or its portable version. Enter the address on the server connection screen. For the built-in official channels, install the Evergreen runtime if needed. <a href="https://developer.microsoft.com/en-us/microsoft-edge/webview2/">Microsoft Edge WebView2</a>',
    'g-tr-1': 'Check the server folder, the Python executable path and the port in <strong>Connexion et lancement</strong> (Connection and startup). Look in <strong>Journaux</strong> (Logs) to find the startup message.',
    'g-tr-3': 'In <strong>Bibliothèques</strong> (Libraries), check that the folder is reachable and start indexing. If your administrator can see the content, check the member’s access in <strong>Comptes</strong> (Accounts).',
    'g-tr-4': 'Check that the file is reachable from the server, then that FFmpeg is detected in <strong>Paramètres › Transcodage</strong> (Settings › Transcoding). Look in <strong>Incidents</strong> or <strong>Journaux</strong> (Logs) to tell an unreachable file from a failed conversion.',
    'g-faq-3': 'Yes. In <strong>Comptes</strong> (Accounts), create one member per person and choose their libraries. Favourites, history and progress are tied to the account used for playback.',
    'c-title': 'Terms and <span class="gold-text">privacy.</span>',
    'c-priv-server': '<strong>On your server:</strong> household accounts, passwords (never stored in plain text), history, progress, favourites and logs stay in the server folder, on your computer. You can delete them at any time.',
    'c-priv-remote': '<strong>Remote access:</strong> if you open your server to the Internet, you control who can reach it. Use strong passwords and only invite people you trust.',
    'c-priv-page': '<strong>This page:</strong> no cookies and no analytics. Your browser only keeps your language choice. A trailer loads from YouTube (youtube-nocookie.com) only if you start it.',
    'c-svc-tmdb': '<strong>TMDB:</strong> posters, summaries and cast, using your server’s free TMDB key. This product uses the TMDB API but is not endorsed or certified by TMDB. <a href="https://www.themoviedb.org/api-terms-of-use" rel="noopener noreferrer">TMDB terms</a>',
    'c-svc-iptv': '<strong>Live TV:</strong> public channel lists from the <a href="https://github.com/iptv-org/iptv" rel="noopener noreferrer">iptv-org</a> project and public TV guides. CinéVault provides no channels; streams remain the property of their broadcasters.',
    'c-svc-yt': '<strong>YouTube:</strong> clips and excerpts played with yt-dlp, under YouTube’s terms of service.',
    'c-svc-lic': '<strong>Included software:</strong> FFmpeg (GNU GPL, with x264 and x265), Python, yt-dlp and other open-source components. Their licences and access to the source code are in the <code>LICENCES-TIERS.txt</code> file shipped with the server.',
    'g-faq-4': 'In <strong>Comptes › Invitations</strong> (Accounts › Invitations), create a single-use link. You can copy it or open a draft email. The guest follows the link using an address that can reach your server.',
  };

  const missing = new Set();
  const norm = text => String(text).replace(/[\s  ]+/g, ' ').trim();
  const fill = (text, args) => args.reduce((out, value, n) => out.replaceAll('{' + n + '}', value), text);
  const lookup = (text, report) => {
    if (lang !== 'en') return null;
    const key = norm(text);
    if (!key || !/[A-Za-zÀ-ÿ]/.test(key)) return null;
    if (Object.hasOwn(EN, key)) return EN[key];
    if (Object.hasOwn(GENRES, key)) return GENRES[key];
    if (report) missing.add(key);
    return null;
  };
  const t = (text, ...args) => fill(lookup(text, true) ?? text, args);
  const soft = text => lookup(text, false) ?? text;
  window.cvI18n = { lang, locale: lang === 'en' ? 'en-CA' : 'fr-CA', t, soft, missing };

  // Bouton FR / EN : le choix est gardé, puis la page se recharge dans la bonne langue.
  for (const button of document.querySelectorAll('button[data-lang]')) {
    button.setAttribute('aria-pressed', String(button.dataset.lang === lang));
    button.addEventListener('click', () => {
      const next = button.dataset.lang;
      if (next === lang) return;
      const url = new URL(location.href);
      url.searchParams.delete('lang');
      try { localStorage.setItem('cv-lang', next); } catch { url.searchParams.set('lang', next); }
      if (url.href === location.href) location.reload();
      else location.replace(url.href);
    });
  }

  if (lang !== 'en') return;
  try {
    for (const el of document.querySelectorAll('[data-i18n]')) {
      const html = HTML[el.dataset.i18n];
      if (html) el.innerHTML = html;
      else missing.add('#' + el.dataset.i18n);
    }
    // <html lang="en"> est déjà posé : seuls les passages marqués en anglais DANS la page sont ignorés.
    const skip = 'script, style, code, pre, svg, [data-i18n], body [lang="en"], [translate="no"]';
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (node.parentElement?.closest(skip)) continue;
      const value = lookup(node.nodeValue, true);
      if (value == null) continue;
      const [, lead, , trail] = node.nodeValue.match(/^(\s*)([\s\S]*?)(\s*)$/);
      node.nodeValue = lead + value + trail;
    }
    for (const el of document.querySelectorAll('[aria-label], [title], [alt], [placeholder]')) {
      if (el.closest('body [lang="en"], [translate="no"]')) continue;
      for (const name of ['aria-label', 'title', 'alt', 'placeholder']) {
        const value = el.hasAttribute(name) ? lookup(el.getAttribute(name), true) : null;
        if (value != null) el.setAttribute(name, value);
      }
    }
    const meta = document.querySelector('meta[name="description"]');
    const description = meta && lookup(meta.content, true);
    if (description) meta.content = description;
    const title = lookup(document.title, true);
    if (title) document.title = title;
  } finally {
    root.classList.remove('i18n-wait');
  }
})();
