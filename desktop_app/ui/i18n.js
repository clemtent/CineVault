'use strict';
// Français / anglais du lecteur PC. Le texte français est la clé.
// Chargé par le processus principal (require) et par les pages locales (<script>).
(() => {
  const EN = {
    // Menus
    'Adresse du serveur…': 'Server address…',
    'Bibliothèque hors ligne': 'Offline library',
    'Réessayer la connexion': 'Retry connection',
    'Quitter': 'Quit',
    'Affichage': 'View',
    'Actualiser': 'Reload',
    'Plein écran': 'Full screen',
    'Choisir les écrans…': 'Choose screens…',
    'Notifications de mise à jour': 'Update notifications',
    'Image dans l’image': 'Picture in picture',
    'Taille normale': 'Actual size',
    'Agrandir': 'Zoom in',
    'Réduire': 'Zoom out',
    'Édition': 'Edit',
    'Annuler': 'Cancel',
    'Rétablir': 'Redo',
    'Couper': 'Cut',
    'Copier': 'Copy',
    'Coller': 'Paste',
    'Tout sélectionner': 'Select all',
    // Fenêtres et boîtes de dialogue
    'CinéVault · Commandes': 'CinéVault · Controls',
    'CinéVault · Hors ligne': 'CinéVault · Offline',
    'CinéVault · Mini-lecteur': 'CinéVault · Mini player',
    'Connexion au serveur · CinéVault': 'Server connection · CinéVault',
    'Lien partagé · CinéVault': 'Shared link · CinéVault',
    'Ouvrir ce lien sur un autre serveur CinéVault ?': 'Open this link on another CinéVault server?',
    'Ouvrir le lien': 'Open the link',
    'Autorisation · CinéVault': 'Permission · CinéVault',
    'Autoriser CinéVault à utiliser le microphone ou la caméra ?': 'Allow CinéVault to use the microphone or camera?',
    'Autoriser CinéVault à utiliser les notifications ?': 'Allow CinéVault to use notifications?',
    'Autoriser CinéVault à utiliser le presse-papiers ?': 'Allow CinéVault to use the clipboard?',
    'Refuser': 'Deny',
    'Autoriser': 'Allow',
    'Choisir le disque des téléchargements': 'Choose the downloads drive',
    'L’écran de démarrage n’a pas pu être chargé.': 'The start screen couldn’t be loaded.',
    'Un journal a été enregistré dans le profil de l’application.': 'A log was saved in the app profile.',
    'Le démarrage a rencontré une erreur. Tu peux réessayer la connexion.': 'Something went wrong at startup. You can retry the connection.',
    'Le serveur de ce lien est inaccessible. Le lien est gardé pour le prochain essai.': 'The server for this link can’t be reached. The link is kept for the next try.',
    'Connexion impossible. Vérifie l’adresse, le port et que le serveur de la maison est allumé.': 'Couldn’t connect. Check the address, the port and that the home server is on.',
    'Le serveur ne répond plus. Tu peux réessayer ou corriger son adresse.': 'The server stopped responding. You can retry or fix its address.',
    'Connecte-toi avant de télécharger.': 'Sign in before downloading.',
    'Ferme la lecture hors ligne avant de déplacer les fichiers.': 'Close offline playback before moving files.',
    'Impossible d’utiliser ce dossier. Vérifie que le disque est accessible en écriture.': 'This folder can’t be used. Check that the drive is writable.',
    'Accès refusé.': 'Access denied.',
    // Adresse du serveur
    'Indique l’adresse publique ou le domaine de ton serveur.': 'Enter your server’s public address or domain.',
    'Cette adresse contient des caractères invalides.': 'This address contains invalid characters.',
    'Adresse invalide. Exemple : 198.51.100.45:5174 ou https://mon-serveur.fr': 'Invalid address. Example: 203.0.113.10:5174 or https://my-server.com',
    'Utilise une adresse HTTP ou HTTPS sans mot de passe ni paramètres.': 'Use an HTTP or HTTPS address without a password or parameters.',
    'Le serveur redirige vers une autre adresse. Indique directement son adresse finale.': 'The server redirects to another address. Enter its final address directly.',
    'Cette adresse répond, mais ce n’est pas le site CinéVault.': 'This address responds, but it isn’t the CinéVault site.',
    'Le serveur redirige trop de fois.': 'The server redirects too many times.',
    'Le serveur n’a pas répondu à temps.': 'The server didn’t respond in time.',
    'Serveur introuvable. Vérifie ou remplace l’adresse de la maison ci-dessous.': 'Server not found. Check or replace the home address below.',
    'Chaîne officielle inconnue.': 'Unknown official channel.',
    // Téléchargements
    'Un fichier différent existe déjà dans le dossier de destination.': 'A different file already exists in the destination folder.',
    'La copie n’a pas passé la vérification.': 'The copy failed verification.',
    'Le fichier n’est plus présent sur cet ordinateur.': 'The file is no longer on this computer.',
    'Attends la fin du déplacement.': 'Wait for the move to finish.',
    'Attends la fin du téléchargement ou du déplacement en cours.': 'Wait for the current download or move to finish.',
    'Ouvre d’abord ton compte CinéVault.': 'Sign in to your CinéVault account first.',
    'Le disque de destination est indisponible ou manque d’espace.': 'The destination drive is unavailable or out of space.',
    'Le compte a changé pendant le déplacement.': 'The account changed during the move.',
    'Reconnecte le disque des téléchargements existants.': 'Reconnect the drive that holds your existing downloads.',
    'Vérifie l’accès et l’espace disponible sur les deux disques.': 'Check access and free space on both drives.',
    'Supprime un téléchargement avant d’en ajouter un autre.': 'Delete a download before adding another one.',
    'Téléchargement introuvable.': 'Download not found.',
    'Adresse de téléchargement invalide.': 'Invalid download address.',
    'Connexion interrompue. Le téléchargement reprendra.': 'Connection lost. The download will resume.',
    'Ta session a expiré. Reconnecte-toi au serveur.': 'Your session expired. Sign in to the server again.',
    'Ton compte n’a pas accès à ce fichier.': 'Your account doesn’t have access to this file.',
    'Le serveur ne trouve plus ce fichier.': 'The server can no longer find this file.',
    'Le serveur n’a pas pu préparer ce téléchargement. Réessaie plus tard.': 'The server couldn’t prepare this download. Try again later.',
    'La préparation vidéo prend trop de temps. Réessaie plus tard.': 'Preparing the video is taking too long. Try again later.',
    'Ce format audio ne peut pas être lu hors ligne.': 'This audio format can’t be played offline.',
    'Le serveur doit fournir un MP4 compatible pour ce titre.': 'The server has to provide a compatible MP4 for this title.',
    'Reconnecte le disque de téléchargement ou choisis un autre emplacement.': 'Reconnect the download drive or choose another location.',
    'Taille de téléchargement inconnue ou supérieure à 16 Gio.': 'Download size unknown or over 16 GiB.',
    'Il manque de l’espace disque pour ce téléchargement.': 'Not enough disk space for this download.',
    'Le serveur a envoyé un fichier incomplet ou incorrect.': 'The server sent an incomplete or wrong file.',
    'Le téléchargement est incomplet. Réessaie.': 'The download is incomplete. Try again.',
    'Le téléchargement a été interrompu. Réessaie.': 'The download was interrupted. Try again.',
    // Mises à jour
    'Taille de l’installateur inattendue': 'Unexpected installer size',
    'Installateur non authentifié': 'Installer not authenticated',
    'Dossier de mise à jour invalide': 'Invalid update folder',
    'Journal de mise à jour invalide': 'Invalid update log',
    'Notification de mise à jour illisible': 'Unreadable update notification',
    'Retour de version rejeté': 'Version rollback rejected',
    'Mise à jour de CinéVault': 'CinéVault update',
    // Page de connexion
    'CinéVault · Connexion au serveur': 'CinéVault · Server connection',
    'Lecteur Windows': 'Windows player',
    'Apparence': 'Appearance',
    'Par défaut (Windows)': 'Default (Windows)',
    'Sombre': 'Dark',
    'Clair': 'Light',
    'Retrouve ta médiathèque.': 'Get back to your library.',
    'Retrouvons ton serveur.': 'Let’s find your server.',
    'Connecte le lecteur à ton serveur CinéVault pour accéder à tes films, séries et à ta musique.': 'Connect the player to your CinéVault server to reach your movies, series and music.',
    'Connexion au serveur': 'Server connection',
    'Adresses de connexion': 'Connection addresses',
    'Recherche du serveur de la maison…': 'Looking for the home server…',
    'Serveur introuvable': 'Server not found',
    'Adresse publique de la maison': 'Home public address',
    'IP publique:5174 ou https://ton-domaine.fr': 'public IP:5174 or https://your-domain.com',
    'Pour accéder à la bibliothèque depuis un autre réseau. Une IP seule utilise le port 5174.': 'To reach the library from another network. A bare IP uses port 5174.',
    'Adresse locale': 'Local address',
    'Facultatif': 'Optional',
    'Connexion directe lorsque tu es sur le Wi-Fi de la maison.': 'Direct connection when you’re on the home Wi-Fi.',
    'Enregistrer et ouvrir': 'Save and open',
    'Connexion en cours…': 'Connecting…',
    'Réessayer': 'Retry',
    'Modifier l’adresse à tout moment :': 'Change the address at any time:',
    'Maj': 'Shift',
    'La connexion a échoué. Vérifie l’adresse du serveur puis réessaie.': 'The connection failed. Check the server address and try again.',
    'Impossible de lire les adresses enregistrées.': 'Couldn’t read the saved addresses.',
    // Page hors ligne
    'CinéVault · Bibliothèque hors ligne': 'CinéVault · Offline library',
    'Disque des téléchargements': 'Downloads drive',
    'Changer le dossier': 'Change folder',
    'Emplacement par défaut': 'Default location',
    'Déplacer les téléchargements': 'Move downloads',
    'Fermer la lecture': 'Close playback',
    'Fermer': 'Close',
    'Téléchargements': 'Downloads',
    'Afficher': 'Show',
    'Tout': 'All',
    'Films': 'Movies',
    'Épisodes': 'Episodes',
    'Musique': 'Music',
    'Film': 'Movie',
    'Épisode': 'Episode',
    'Lire': 'Play',
    'Reprendre': 'Resume',
    'Depuis le début': 'From the start',
    'Supprimer': 'Delete',
    'Préparation du MP4 sur le serveur…': 'Preparing the MP4 on the server…',
    'Récupération des sous-titres…': 'Fetching subtitles…',
    'Démarrage du téléchargement…': 'Starting the download…',
    'Téléchargement en échec.': 'Download failed.',
    'Reconnecte le disque qui contient ce fichier.': 'Reconnect the drive that holds this file.',
    'En attente': 'Pending',
    'En attente d’une connexion au serveur': 'Waiting for a connection to the server',
    'Certains sous-titres sont indisponibles.': 'Some subtitles are unavailable.',
    'Le téléchargement a déjà été retiré.': 'The download was already removed.',
    'Copie locale supprimée.': 'Local copy deleted.',
    'Téléchargement annulé.': 'Download cancelled.',
    'Impossible de retirer ce téléchargement. Réessaie une fois la lecture fermée.': 'Couldn’t remove this download. Try again once playback is closed.',
    'Avancement du téléchargement': 'Download progress',
    'Impossible de relancer le téléchargement.': 'Couldn’t restart the download.',
    'Espace disponible inconnu': 'Free space unknown',
    'Serveur connecté': 'Server connected',
    'Lecture hors ligne': 'Offline playback',
    'Copie et vérification des téléchargements…': 'Copying and checking downloads…',
    'Aucun téléchargement dans cette catégorie.': 'No downloads in this category.',
    'Connecte-toi à CinéVault puis utilise « Télécharger hors ligne » sur un film, un épisode ou un morceau.': 'Sign in to CinéVault, then use “Download for offline” on a movie, an episode or a track.',
    'Fichiers déplacés. Certaines anciennes copies sont encore présentes.': 'Files moved. Some old copies are still there.',
    'Impossible de modifier l’emplacement des téléchargements.': 'Couldn’t change the download location.',
    'Ce fichier ne peut pas être lu. Supprime la copie puis télécharge-la de nouveau.': 'This file can’t be played. Delete the copy and download it again.'
  };

  const plural = n => (n === '1' ? '' : 's');
  const PATTERNS = [
    [/^Autorisation demandée par ton serveur : (.*)$/, m => `Permission requested by your server: ${m[1]}`],
    [/^Le serveur répond avec une erreur \((\d+)\)\.$/, m => `The server returns an error (${m[1]}).`],
    [/^Écran (\d+)$/, m => `Screen ${m[1]}`],
    [/^([\d.,]+ (?:Gio|Mio|GiB|MiB)) sur ([\d.,]+ (?:Gio|Mio|GiB|MiB))$/, m => `${m[1]} of ${m[2]}`],
    [/^([\d.,]+ (?:Gio|Mio|GiB|MiB)) libres$/, m => `${m[1]} free`],
    [/^Reprendre à ([\d:]+)$/, m => `Resume at ${m[1]}`],
    [/^(\d+) progressions? à synchroniser$/, m => `${m[1]} progress update${plural(m[1])} to sync`],
    [/^(\d+) téléchargements? déplacés?\.$/, m => `${m[1]} download${plural(m[1])} moved.`],
    [/^Supprimer la copie hors ligne de « (.*) » \?$/, m => `Delete the offline copy of “${m[1]}”?`]
  ];

  const isFrench = locale => /^fr\b/i.test(String(locale || 'fr'));

  function one(text) {
    if (Object.prototype.hasOwnProperty.call(EN, text)) return EN[text];
    for (const [rx, make] of PATTERNS) {
      const m = rx.exec(text);
      if (m) return make(m);
    }
    return null;
  }

  // Anglais d'un message (clé exacte, gabarit ou morceaux séparés par « · ») ; sinon inchangé.
  function english(text) {
    const trimmed = String(text).trim();
    if (!trimmed) return text;
    let found = one(trimmed);
    if (found === null && trimmed.includes(' · ')) {
      found = trimmed.split(' · ').map(part => one(part) ?? part).join(' · ');
    }
    return found === null ? text : String(text).replace(trimmed, () => found);
  }

  const api = { EN, isFrench, english, translate: (text, locale) => (isFrench(locale) ? text : english(text)) };
  if (typeof module !== 'undefined' && module.exports) { module.exports = api; return; }

  window.CvDeskI18n = { ...api, en: !isFrench(navigator.language) };
  if (!window.CvDeskI18n.en) return;

  // Pages locales en anglais : textes et attributs traduits, y compris ceux ajoutés ensuite.
  document.documentElement.lang = 'en';
  const ATTRIBUTES = ['placeholder', 'aria-label', 'title', 'alt'];
  // Un titre de film ou le nom du compte n'est jamais traduit.
  const USER_TEXT = '#account, #player-title, #storage-path, .meta strong';
  function visit(node) {
    if (node.nodeType === Node.TEXT_NODE) {
      if (node.parentElement?.closest(USER_TEXT)) return;
      const next = english(node.nodeValue);
      if (next !== node.nodeValue) node.nodeValue = next;
      return;
    }
    if (node.nodeType !== Node.ELEMENT_NODE || node.tagName === 'SCRIPT' || node.tagName === 'STYLE') return;
    for (const name of ATTRIBUTES) {
      const value = node.getAttribute(name);
      if (value === null) continue;
      const next = english(value);
      if (next !== value) node.setAttribute(name, next);
    }
    for (const child of node.childNodes) visit(child);
  }
  const nativeConfirm = window.confirm.bind(window);
  window.confirm = message => nativeConfirm(english(message));
  visit(document.documentElement);
  new MutationObserver(records => {
    for (const record of records) {
      if (record.type === 'childList') record.addedNodes.forEach(visit);
      else visit(record.target);
    }
  }).observe(document.documentElement, {
    subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ATTRIBUTES
  });
})();
