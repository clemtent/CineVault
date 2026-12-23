"""Langue des messages du serveur destinés aux gens (français / anglais).

Contrat avec les clients :
  • en-tête ``X-CV-Lang: fr|en`` (site web, appli, Régie) ;
  • repli : cookie ``cv_lang`` (EventSource, images, flux), puis ``Accept-Language`` ;
  • sans rien : français, exactement comme avant.

Le TEXTE FRANÇAIS est la clé : ``t("Connexion requise")`` → « Sign-in required » en anglais.
Gabarits : ``t("{n} films ajoutés", n=3)``. Les codes machine (``"auth"``, ``"forbidden"``…)
ne sont jamais traduits ; les titres TMDB, noms de fichiers et de chaînes non plus.

Filet de sécurité (``install(app)``) : en anglais seulement, les réponses JSON (et les petits
corps texte d'erreur) sont relues et les valeurs des clés « message » (error, reason, message…)
traduites quand elles correspondent EXACTEMENT à une clé de ``EN`` ou à un gabarit. Une clé
de ``EN`` qui contient ``{x}`` est aussi un gabarit : « Je lance {title}. » reconnaît
« Je lance Dune. ». Gabarit : ``{n}`` (et les autres noms de ``_NUMERIC``) = nombre ;
``{_x}`` = morceau qui DOIT lui-même être une clé traduite ; ``{x}`` = texte libre (traduit
s'il est lui-même une clé). En français, rien n'est relu : réponses identiques à l'octet près.
"""
from __future__ import annotations

import json
import re

try:  # le module reste importable hors de Flask (outils, tests)
    from flask import has_request_context, request
except Exception:  # pragma: no cover
    has_request_context = lambda: False  # noqa: E731
    request = None  # type: ignore

# Traductions anglaises : {texte français exact: texte anglais}.
EN: dict[str, str] = {
    # ── Comptes, connexion, sessions ─────────────────────────────────────────
    "Connexion requise": "Sign-in required",
    "Connexion requise.": "Sign-in required.",
    "connexion requise": "sign-in required",
    "Connexion requise pour lire ce média à distance.": "Sign-in required to play this media remotely.",
    "Non connecté": "Not signed in",
    "Session expirée : reconnecte-toi.": "Session expired: sign in again.",
    "Identifiant ou mot de passe incorrect.": "Incorrect username or password.",
    "Réservé à l'administrateur.": "Admins only.",
    "Accès administrateur requis": "Admin access required",
    "Administrateur requis": "Admin required",
    "admin requis": "admin required",
    "Le compte administrateur garde toujours tous les accès.": "The admin account always keeps full access.",
    "L'accès à cette bibliothèque est désactivé pour ton compte.": "Access to this library is turned off for your account.",
    "Cette bibliothèque est désactivée sur le serveur.": "This library is turned off on the server.",
    "Chemin non autorisé.": "Path not allowed.",
    "Redémarrage du serveur": "Server restarting",
    "Utilisateur introuvable": "User not found",
    "Profil modifié": "Profile changed",
    "Trop de tentatives. Réessaie dans une minute.": "Too many attempts. Try again in a minute.",
    "Trop de tentatives. Réessaie dans quelques minutes.": "Too many attempts. Try again in a few minutes.",
    "Entre le code à six chiffres affiché sur la TV.": "Enter the six-digit code shown on the TV.",
    "Ce code a expiré ou a déjà été utilisé.": "This code has expired or has already been used.",
    "Code de connexion expiré": "Sign-in code expired",
    "Le mot de passe doit faire au moins 4 caractères.": "Password must be at least 4 characters.",
    "Le nom d'utilisateur ne peut pas être vide.": "Username can't be empty.",
    "Ce nom d'utilisateur est déjà pris.": "This username is already taken.",
    "La création du premier administrateur est réservée à un serveur neuf.":
        "Creating the first admin is only possible on a new server.",
    "L’identifiant ne correspond plus à ce compte.": "The username no longer matches this account.",
    "Un administrateur ne peut pas être supprimé.": "An admin can't be deleted.",
    "Préférence inconnue.": "Unknown preference.",
    "La préférence musicale doit être un booléen.": "The music preference must be a boolean.",
    "Préférence d’apparence musicale inconnue.": "Unknown music appearance preference.",
    "Titre manquant.": "Missing title.",
    "Suggestion vide.": "Empty suggestion.",
    "Sauvegarde temporairement occupée ; réessaie dans un instant.": "Saving is busy right now; try again in a moment.",
    "La création de comptes est réservée au réseau de la maison. Demande une invitation au propriétaire du serveur.":
        "Accounts can only be created on the home network. Ask the server owner for an invitation.",
    "La création de comptes se fait seulement sur invitation. Demande un lien d’invitation au propriétaire du serveur.":
        "Accounts are by invitation only. Ask the server owner for an invitation link.",
    "Crée ton compte à partir de la page de ton serveur CinéVault, avec son adresse sur le réseau de la maison.":
        "Create your account from your CinéVault server's own page, using its home network address.",
    "Ce choix n’est pas reconnu.": "This choice isn't recognized.",
    "Le service des comptes est indisponible.": "The account service is unavailable.",
    "Le service des comptes est momentanément indisponible.": "The account service is temporarily unavailable.",
    "Les accès aux bibliothèques sont invalides.": "The library access settings are invalid.",
    "Les renseignements du compte sont invalides.": "The account details are invalid.",
    "Utilise de 3 à 40 lettres, chiffres, points, tirets ou traits de soulignement.":
        "Use 3 to 40 letters, numbers, periods, hyphens or underscores.",
    "Saisis un nom affiché de 1 à 80 caractères.": "Enter a display name of 1 to 80 characters.",
    "Le mot de passe doit contenir de 8 à 128 caractères.": "Password must be 8 to 128 characters.",
    "Cet identifiant est déjà utilisé.": "This username is already in use.",
    "Ce compte est introuvable.": "This account can't be found.",
    "Un administrateur conserve l’accès à toutes les bibliothèques.": "An admin keeps access to every library.",
    "La confirmation du compte est invalide.": "The account confirmation is invalid.",
    "Choisis une image de 1,5 Mio ou moins.": "Choose an image of 1.5 MiB or less.",
    "Le traitement des images est indisponible.": "Image processing is unavailable.",
    "L’image dépasse 16 mégapixels.": "The image is larger than 16 megapixels.",
    "Choisis une image PNG, JPEG, WebP ou GIF lisible.": "Choose a readable PNG, JPEG, WebP or GIF image.",
    "Le contenu de l’image est invalide.": "The image content is invalid.",
    "Impossible d’enregistrer cette image sur le serveur.": "Couldn't save this image on the server.",
    "La couleur doit être au format #RRGGBB.": "The color must use the #RRGGBB format.",
    "Aucun fichier": "No file",
    "Nom de fichier vide": "Empty file name",
    "Format non supporté (jpeg/png/webp/gif uniquement)": "Unsupported format (jpeg/png/webp/gif only)",
    "Période invalide": "Invalid period",
    "Favori invalide": "Invalid favorite",
    "Liste de chaînes invalide": "Invalid channel list",
    "Chaîne ou état invalide": "Invalid channel or state",

    # ── Invitations au foyer, liens partagés ─────────────────────────────────
    "Les renseignements de l’invitation sont invalides.": "The invitation details are invalid.",
    "Entre une adresse HTTP ou HTTPS utilisable par la personne invitée.":
        "Enter an HTTP or HTTPS address the invited person can use.",
    "Choisis une durée de 1, 3 ou 7 jours.": "Choose a duration of 1, 3 or 7 days.",
    "L’adresse courriel est invalide.": "The email address is invalid.",
    "Crée d’abord le compte administrateur dans Régie.": "Create the admin account in Régie first.",
    "Il y a déjà 100 invitations en attente.": "There are already 100 pending invitations.",
    "Cette invitation est introuvable.": "This invitation can't be found.",
    "Cette invitation n’est plus en attente.": "This invitation is no longer pending.",
    "Cette invitation est invalide ou n’est plus disponible.": "This invitation is invalid or no longer available.",
    "Le nom affiché doit contenir de 1 à 80 caractères et le mot de passe au moins 8.":
        "The display name must be 1 to 80 characters and the password at least 8.",
    "Le formulaire d’invitation est invalide.": "The invitation form is invalid.",
    "Le formulaire dépasse la taille permise.": "The form is larger than allowed.",
    "Adresse publique du serveur indisponible.": "The server's public address is unavailable.",
    "Film indisponible pour ce compte.": "Movie unavailable for this account.",
    "Film invalide.": "Invalid movie.",
    "Liste cinéma": "Movie list",
    "Salon vidéo": "Video room",
    "Jam musical": "Music Jam",
    "Film partagé": "Shared movie",
    "Écoute avec tes amis.": "Listen with your friends.",
    "Rejoins une écoute synchronisée et ajoute tes morceaux à la file.":
        "Join a synced listening session and add your songs to the queue.",
    "Rejoindre le Jam": "Join the Jam",
    "Regardez ensemble.": "Watch together.",
    "Rejoins le salon pour retrouver la lecture synchronisée.": "Join the room to watch in sync.",
    "Rejoindre le salon": "Join the room",
    "Découvre la liste partagée.": "Check out the shared list.",
    "Retrouve les films et séries qui ont été réunis pour toi.": "See the movies and shows gathered for you.",
    "Ouvrir la liste": "Open the list",
    "Un film à découvrir.": "A movie to discover.",
    "Ouvre sa fiche avec ton compte CinéVault pour retrouver les détails et la lecture.":
        "Open its page with your CinéVault account to see the details and play it.",
    "Ouvrir la fiche": "Open the movie page",
    "Continuer dans le navigateur": "Continue in the browser",
    "Ouvrir CinéVault sur Android": "Open CinéVault on Android",
    "Ouvrir CinéVault sur Windows": "Open CinéVault on Windows",
    "Code d’invitation": "Invitation code",

    # ── Bibliothèques, analyses, correspondances ─────────────────────────────
    "Films": "Movies",
    "Séries": "Shows",
    "Musique": "Music",
    "Clips musicaux": "Music videos",
    "Autre": "Other",
    "La bibliothèque prépare ses accès. Réessaie dans quelques secondes.":
        "The library is getting ready. Try again in a few seconds.",
    "Page invalide.": "Invalid page.",
    "Trop de chemins.": "Too many paths.",
    "Filtres invalides.": "Invalid filters.",
    "Filtres ou chemins invalides.": "Invalid filters or paths.",
    "Recherche trop longue.": "Search is too long.",
    "tmdb_id manquant ou invalide.": "Missing or invalid tmdb_id.",
    "scope inconnu (memory, tmdb, title, all).": "Unknown scope (memory, tmdb, title, all).",
    "Ménage déjà en cours.": "Cleanup already running.",
    "Paramètres de correspondance invalides": "Invalid match parameters",
    "TMDB introuvable": "Not found on TMDB",
    "série introuvable": "show not found",
    "Type de fiche inconnu": "Unknown item type",
    "Demande de suivi invalide": "Invalid follow request",
    "Chemin du film requis": "Movie path required",
    "déjà en cours": "already running",
    "un scan est déjà en cours": "a scan is already running",
    "rien à appliquer": "nothing to apply",
    "une analyse est déjà en cours": "an analysis is already running",
    "file_path ou show_key requis": "file_path or show_key required",
    "Univers indisponibles": "Universes unavailable",
    "tmdb_id manquant": "Missing tmdb_id",
    "Univers indisponible": "Universe unavailable",
    "Univers inconnu": "Unknown universe",
    "Mélange total": "Shuffle everything",
    "Années 60": "1960s",
    "Années 70": "1970s",
    "Années 80": "1980s",
    "Années 90": "1990s",
    "corps JSON (objet) requis": "JSON body (object) required",
    "show_key requis": "show_key required",
    "status 'watched' ou 'unwatched' requis": "status 'watched' or 'unwatched' required",
    "season invalide": "invalid season",
    "série ou saison introuvable": "show or season not found",
    "file_paths (liste) ou show_key requis": "file_paths (list) or show_key required",
    "trop de chemins (max {n})": "too many paths (max {n})",
    "audio trop court": "audio too short",
    "reconnaissance audio non configurée": "audio recognition isn't set up",
    "paramètres invalides": "invalid parameters",
    "Déjà demandé": "Already requested",
    "Ce titre est déjà dans la bibliothèque.": "This title is already in the library.",
    "statut inconnu": "unknown status",
    "introuvable": "not found",
    "indisponible": "unavailable",
    "vide": "empty",
    "Paramètres de recherche invalides.": "Invalid search parameters.",
    "Filtre inconnu": "Unknown filter",
    "Recherche invalide.": "Invalid search.",
    "Donne un nom à la recherche et vérifie ses filtres.": "Name the search and check its filters.",
    "Tri inconnu.": "Unknown sort.",
    "Maximum de 24 recherches épinglées atteint.": "You've reached the maximum of 24 pinned searches.",
    "Le nom doit contenir de 1 à 60 caractères sur une seule ligne.":
        "The name must be 1 to 60 characters on a single line.",
    "Les réglages des bibliothèques sont illisibles.": "The library settings can't be read.",
    "Impossible d’enregistrer les réglages des bibliothèques.": "Couldn't save the library settings.",
    "Choisis le contenu de la bibliothèque.": "Choose what the library contains.",
    "Cette bibliothèque est inconnue.": "This library is unknown.",
    "Ce type de bibliothèque existe déjà.": "This library type already exists.",
    "Cette bibliothèque a été retirée.": "This library was removed.",
    "L’état de la bibliothèque est invalide.": "The library state is invalid.",
    "Aucune modification demandée.": "No changes requested.",
    "Aucune modification demandée": "No changes requested",
    "Une bibliothèque porte déjà ce nom.": "A library already has this name.",
    "Choisis un chemin absolu et une catégorie valide": "Choose an absolute path and a valid category",
    "Choisis un chemin de dossier absolu.": "Choose an absolute folder path.",
    "Choisis une bibliothèque existante.": "Choose an existing library.",
    "Ce dossier chevauche une source de « {other} ». Choisis un dossier distinct ou retire l’autre source dans Régie.":
        "This folder overlaps a source of “{other}”. Choose a separate folder or remove the other source in Régie.",
    "Série": "Show",
    "Bibliothèque de séries indisponible": "Shows library unavailable",
    "Série invalide": "Invalid show",
    "Tu suis déjà 24 séries.": "You're already following 24 shows.",
    "résolution faible (nom)": "low resolution (name)",
    "fichier inconnu": "unknown file",
    "Le service des demandes n’est pas disponible": "The request service isn't available",
    "Statut inconnu": "Unknown status",
    "Demande introuvable": "Request not found",
    "Bibliothèque indisponible": "Library unavailable",
    "Catégorie inconnue": "Unknown category",
    "Catalogue YouTube actualisé": "YouTube catalog refreshed",
    "Catalogue privé indisponible": "Private catalog unavailable",
    "Service musical indisponible": "Music service unavailable",
    "Service d’indexation indisponible": "Indexing service unavailable",
    "Une indexation est déjà demandée depuis la console": "Indexing has already been requested from the console",
    "Indexation demandée en arrière-plan": "Indexing requested in the background",
    # flux d'analyse (SSE, admin)
    "🔍 Démarrage du scan films…": "🔍 Starting the movie scan…",
    "⚡ Mode FORCE — re-match TMDB pour tous les films…": "⚡ FORCE mode — re-matching every movie on TMDB…",
    "🗑️ Mode FORCE — nettoyage des anciens épisodes…": "🗑️ FORCE mode — cleaning up old episodes…",
    "🔍 Scan des partages séries…": "🔍 Scanning the show shares…",
    "📂 {n} épisode(s) trouvé(s)…": "📂 {n} episode(s) found…",
    "🧹 {n} épisode(s) absent(s) — rescan TMDB…": "🧹 {n} missing episode(s) — TMDB rescan…",

    # ── Lecture, flux, conversion ────────────────────────────────────────────
    "Le serveur n'arrive pas à LIRE ce fichier. Il est bien listé sur le partage, mais ses données sont "
    "inaccessibles (disque défaillant, plein, ou déconnecté).":
        "The server can't READ this file. It's listed on the share, but its data can't be accessed "
        "(failing, full or disconnected drive).",
    "Fichier introuvable : le partage réseau n'est pas monté, ou le fichier a été déplacé ou renommé.":
        "File not found: the network share isn't mounted, or the file was moved or renamed.",
    "Aucun fichier demandé.": "No file requested.",
    "Lecture directe (fichier lu tel quel).": "Direct play (file played as is).",
    "ffmpeg est introuvable sur le serveur : ce fichier doit être converti pour être lu.":
        "ffmpeg can't be found on the server: this file needs converting to play.",
    "Remux sans ré-encodage.": "Remux without re-encoding.",
    "Conversion à la volée ({enc}).": "On-the-fly conversion ({enc}).",
    "Vidéo d’origine, piste audio convertie en AAC.": "Original video, audio track converted to AAC.",
    "La vidéo ne peut pas être servie sans ré-encodage.": "The video can't be served without re-encoding.",
    "La résolution originale ne peut pas être conservée dans ce mode.":
        "The original resolution can't be kept in this mode.",
    "{reason} Analyse ffprobe indisponible pour l'instant : lecture tentée quand même.":
        "{reason} ffprobe analysis is unavailable right now: trying playback anyway.",
    "Emplacement du cache modifié : redémarrer le serveur.": "Cache location changed: restart the server.",
    "Analyse du fichier en cours, réessayez dans quelques secondes.":
        "Analyzing the file, try again in a few seconds.",
    "Cache vidéo indisponible. Vérifiez le disque configuré.": "Video cache unavailable. Check the configured drive.",
    "Segment impossible à fabriquer (voir le journal serveur).": "Couldn't build this segment (see the server log).",
    "Ce flux ne peut pas reprendre au milieu : relance la lecture à ta position.":
        "This stream can't resume midway: restart playback from your position.",
    "ffmpeg est introuvable sur le serveur : conversion impossible.":
        "ffmpeg can't be found on the server: conversion isn't possible.",
    "L’encodeur pour la résolution originale est occupé.": "The original-resolution encoder is busy.",
    "Les conversions sont momentanément occupées. Réessayez dans deux secondes.":
        "Conversions are busy right now. Try again in two seconds.",
    "Cette lecture a été remplacée par une demande plus récente.": "This playback was replaced by a newer request.",
    "La conversion n'a pas démarré à temps (partage réseau trop lent ou bloqué). Réessayez dans un instant.":
        "The conversion didn't start in time (network share too slow or stuck). Try again in a moment.",
    "La copie vidéo a échoué. La lecture en mode compatible doit être choisie séparément.":
        "Video copy failed. Compatibility mode playback must be chosen separately.",
    "La conversion à la résolution originale a échoué.": "Conversion at the original resolution failed.",
    "Le serveur n'a pas réussi à convertir ce fichier pour la lecture (erreur ffmpeg, détail dans le journal serveur).":
        "The server couldn't convert this file for playback (ffmpeg error, details in the server log).",
    "Cette piste de sous-titres n'a pas pu être extraite du fichier.":
        "This subtitle track couldn't be extracted from the file.",
    "Sous-titres IA indisponibles sur ce serveur.": "AI subtitles aren't available on this server.",
    "La génération des sous-titres a échoué : {error}": "Subtitle generation failed: {error}",
    "Aucune trame audio.": "No audio frames.",
    "Le stockage répond trop lentement. Réessaie dans quelques secondes.":
        "Storage is responding too slowly. Try again in a few seconds.",
    "Le stockage est déjà en vérification. Réessaie dans une seconde.":
        "Storage is already being checked. Try again in a second.",
    "La vérification du stockage a échoué temporairement.": "The storage check failed temporarily.",
    "Un dossier est requis": "A folder is required",
    "Opération de stockage inconnue": "Unknown storage operation",
    "Le lecteur a fermé sa connexion.": "The player closed its connection.",
    "Le stockage ou le convertisseur ne fournit plus de données.": "Storage or the converter stopped sending data.",
    "Position média invalide": "Invalid media position",
    "Les lecteurs de fichiers sont momentanément occupés.": "File readers are busy right now.",
    "Ce volume attend encore la fin d’une lecture disque bloquée.":
        "This drive is still waiting for a stuck disk read to finish.",
    "Le fichier média s’est interrompu avant la fin.": "The media file stopped before the end.",
    "Un convertisseur attend encore son arrêt. Réessaie dans quelques secondes.":
        "A converter is still shutting down. Try again in a few seconds.",
    "Sortie du convertisseur trop volumineuse.": "Converter output is too large.",
    "Le convertisseur ne lit plus son entrée audio.": "The converter stopped reading its audio input.",
    "Entrée audio : {error}": "Audio input: {error}",
    "Préchargement abandonné.": "Preloading canceled.",
    "Le convertisseur a dépassé son délai global.": "The converter ran past its overall time limit.",
    "Capacité momentanément occupée. Réessayez dans deux secondes.":
        "Capacity is busy right now. Try again in two seconds.",
    "Le fichier ne contient pas un en-tête vidéo exploitable. Il peut être incomplet, altéré ou ne pas "
    "correspondre à son extension. Vérifie sa copie d’origine.":
        "The file doesn't contain a usable video header. It may be incomplete, damaged or not match its "
        "extension. Check the original copy.",
    "Les données du fichier ne sont pas accessibles sur le disque ou le partage. La lecture sera retentée "
    "après son retour.":
        "The file's data can't be accessed on the drive or share. Playback will be retried once it's back.",
    "Le disque ou le partage répond trop lentement pour analyser ce fichier. Une nouvelle tentative reste possible.":
        "The drive or share is responding too slowly to analyze this file. You can try again.",
    "L’analyse vidéo a échoué temporairement. Le fichier sera vérifié à nouveau.":
        "Video analysis failed temporarily. The file will be checked again.",
    "Signalement trop volumineux": "Report too large",
    "Signalement invalide": "Invalid report",
    "Serveur occupé. Réessaie dans un instant.": "Server busy. Try again in a moment.",
    "Trop de signalements. Réessaie dans une minute.": "Too many reports. Try again in a minute.",
    # pistes audio / sous-titres (les noms de langues restent dans leur langue : « Français »)
    "Stéréo": "Stereo",
    "Doublé": "Dubbed",
    "Forcé": "Forced",
    "Français (Whisper SDH)": "French (Whisper SDH)",
    "Générés par IA": "AI-generated",
    "En direct (IA)": "Live (AI)",
    "Piste {n}": "Track {n}",
    "{x} (Forcé)": "{x} (Forced)",
    "{x} (Forcé, SDH)": "{x} (Forced, SDH)",
    "{x} (Forcé, CC)": "{x} (Forced, CC)",
    "{x} (Forcé, SDH, CC)": "{x} (Forced, SDH, CC)",

    # ── Assistant vocal, recherche de film par description ───────────────────
    "Je n'ai rien entendu.": "I didn't hear anything.",
    "C'est parti pour la musique.": "Here comes the music.",
    "Je mets de la musique.": "Putting some music on.",
    "Dis-moi quoi jouer, par exemple « mets Dune ».": "Tell me what to play, for example “play Dune”.",
    "Je n'ai pas trouvé ça dans ta bibliothèque.": "I couldn't find that in your library.",
    "Je n'ai pas trouvé d'épisode jouable pour {name}.": "I couldn't find a playable episode for {name}.",
    "Je reprends {title} sur la télé.": "Resuming {title} on the TV.",
    "Je reprends {title}.": "Resuming {title}.",
    "Je lance {title} sur la télé.": "Playing {title} on the TV.",
    "Je lance {title}.": "Playing {title}.",
    "Pour chercher un film par description, il me faut une clé d'IA. Colle une clé Google Gemini (gratuite) "
    "dans cache/llm_key.txt puis relance le serveur.":
        "To find a movie from a description, I need an AI key. Paste a (free) Google Gemini key into "
        "cache/llm_key.txt, then restart the server.",
    "Voici ce que j'ai trouvé !": "Here's what I found!",
    "Mon IA gratuite est un peu surchargée là, réessaie dans quelques secondes 🙏 (pour que ce soit toujours "
    "instantané et plus malin, tu peux coller une clé Groq gratuite — dis-le-moi)":
        "My free AI is a bit overloaded right now, try again in a few seconds 🙏 (to keep it instant and "
        "smarter, you can paste a free Groq key — just tell me)",
    "{x} — mais dis-moi un détail de plus (un acteur, une scène) et je te trouve ça !":
        "{x} — but give me one more detail (an actor, a scene) and I'll find it!",
    "Donne-moi un détail de plus (une scène, un acteur, l'époque) et je te sors les bons films !":
        "Give me one more detail (a scene, an actor, the era) and I'll pull up the right movies!",

    # ── Demandes, YouTube, téléchargements ───────────────────────────────────
    "Téléchargements YouTube indisponibles": "YouTube downloads unavailable",
    "La recherche YouTube a échoué": "YouTube search failed",
    "Colle un lien YouTube (youtube.com ou youtu.be)": "Paste a YouTube link (youtube.com or youtu.be)",
    "Lien ou recherche manquant": "Missing link or search",
    "Nom ou lien de chaîne manquant": "Missing channel name or link",
    "La chaîne n'a pas pu être lue sur YouTube": "The channel couldn't be read on YouTube",
    "Aucune chaîne YouTube trouvée pour « {q} »": "No YouTube channel found for “{q}”",
    "Aucune vidéo récente sur cette chaîne": "No recent videos on this channel",
    "YouTube demande une vérification de connexion. Dans YouTube › Session YouTube, importe une session valide, "
    "puis réessaie ce téléchargement.":
        "YouTube is asking for a sign-in check. In YouTube › YouTube session, import a valid session, "
        "then try this download again.",
    "YouTube limite momentanément les demandes. Le téléchargement pourra être retenté après une pause.":
        "YouTube is limiting requests for now. The download can be retried after a pause.",
    "Le téléchargement a échoué. Réessaie dans un instant.": "The download failed. Try again in a moment.",
    "Recherche déjà occupée, réessaie dans quelques secondes.": "Search is busy, try again in a few seconds.",
    "Délai de mise en file dépassé": "Queue timeout exceeded",
    "Le traitement YouTube a dépassé le délai autorisé": "YouTube processing took longer than allowed",
    "Le processus YouTube s'est arrêté sans résultat": "The YouTube process stopped without a result",
    "Échec du processus YouTube": "YouTube process failed",
    "Cette recherche est déjà en cours, réessaie dans quelques secondes.":
        "This search is already running, try again in a few seconds.",
    "Fichier de clip incomplet": "Incomplete music video file",
    "vidéo en direct : impossible à télécharger": "live video: can't be downloaded",
    "vidéo trop longue (plus de 6 h)": "video too long (over 6 h)",
    "Trop de téléchargements en attente pour ce compte": "Too many pending downloads for this account",
    "dossier YouTube non configuré": "YouTube folder isn't set up",
    "aucune vidéo trouvée": "no video found",
    "vidéo refusée": "video refused",
    "type inconnu : {kind}": "unknown type: {kind}",
    "Le fichier de session doit faire moins de 512 Ko.": "The session file must be under 512 KB.",
    "Choisis un export de cookies au format Netscape pour youtube.com.":
        "Choose a Netscape-format cookie export for youtube.com.",
    "Exporte uniquement les cookies de youtube.com, puis importe ce fichier.":
        "Export only the youtube.com cookies, then import that file.",
    "Cette session a expiré. Exporte une nouvelle session YouTube.": "This session has expired. Export a new YouTube session.",
    "Fichier de session trop volumineux": "Session file too large",
    "Impossible d’enregistrer la session sur le serveur.": "Couldn't save the session on the server.",
    "Chaîne introuvable. Utilise son @pseudo ou son lien exact.": "Channel not found. Use its @handle or exact link.",
    "Identité de chaîne non vérifiée. Utilise son lien YouTube.": "Channel identity not verified. Use its YouTube link.",
    "Indique une chaîne YouTube, son @pseudo ou son lien.": "Enter a YouTube channel, its @handle or its link.",
    "Chaîne inconnue": "Unknown channel",
    "Confirme cette chaîne avec son @pseudo ou son lien exact.": "Confirm this channel with its @handle or exact link.",
    "Indique le lien ou le @pseudo de cette chaîne.": "Enter this channel's link or @handle.",
    "Annulé": "Canceled",
    "Téléchargement interrompu": "Download interrupted",
    "Vidéo": "Video",
    "Identifiant de chaîne invalide": "Invalid channel ID",
    "Flux de chaîne trop volumineux": "Channel feed too large",
    "Vérification après redémarrage": "Checking after restart",
    "Chaîne officielle non confirmée ; nouvel essai dans 24 h": "Official channel not confirmed; trying again in 24 h",
    "enabled doit être un booléen": "enabled must be a boolean",
    # étapes des téléchargements (affichées dans le corps des notifications)
    "en file d'attente": "queued",
    "préparation": "preparing",
    "recherche": "searching",
    "analyse": "analyzing",
    "téléchargement": "downloading",
    "assemblage": "merging",
    "fusion": "merging",
    "conversion": "converting",
    "étiquettes": "tagging",
    "indexation": "indexing",
    "annulation…": "canceling…",
    "annulé": "canceled",
    "terminé": "done",
    "échec": "failed",
    "erreur": "error",
    "connexion YouTube requise": "YouTube sign-in required",
    "recherche du clip officiel": "searching for the official music video",
    "identification de l'artiste et classement": "identifying the artist and sorting",
    "déjà dans la bibliothèque": "already in the library",
    "Déjà dans la bibliothèque": "Already in the library",
    "déjà dans ta musique": "already in your music",
    "dans ta musique": "in your music",
    "secours (API)": "fallback (API)",
    "Ajouté automatiquement": "Added automatically",
    "Recherche automatique : {error}": "Automatic search: {error}",

    # ── Notifications ────────────────────────────────────────────────────────
    "Ton téléchargement": "Your download",
    "Des films de ce disque sont de nouveau lisibles.": "Movies on this drive can be played again.",
    "Films de nouveau disponibles": "Movies available again",
    "Ce film est de nouveau lisible": "This movie can be played again",
    "{n} films suivis sont de nouveau lisibles": "{n} followed movies can be played again",
    "{label} de nouveau disponible": "{label} available again",
    "Saison {season} · Épisode {episode}": "Season {season} · Episode {episode}",
    "Paramètre invalide": "Invalid parameter",
    "Objet JSON requis": "JSON object required",
    "Identifiant invalide": "Invalid ID",
    "Limite de suppression requise": "Deletion limit required",
    "Notification introuvable": "Notification not found",
    "Le média est temporairement indisponible. Réessaie dans un instant.":
        "The media is temporarily unavailable. Try again in a moment.",
    "Curseur invalide": "Invalid cursor",
    "Abonnement trop volumineux": "Subscription too large",
    "Abonnement invalide": "Invalid subscription",
    "Notifications Web à configurer sur le serveur.": "Web notifications need to be set up on the server.",

    # ── TV en direct, guide, enregistrements ─────────────────────────────────
    "Cette chaîne est momentanément indisponible.": "This channel is temporarily unavailable.",
    "Sous-titres en direct indisponibles : {error}": "Live subtitles unavailable: {error}",
    "Retour en arrière indisponible": "Rewind unavailable",
    "Enregistrement en préparation": "Recording being prepared",
    "Demande invalide": "Invalid request",
    "playlist sans variante": "playlist without variants",
    "trop de chaînes sous-titrées en même temps": "too many captioned channels at once",
    "chaîne illisible : {error}": "unreadable channel: {error}",
    "guide trop volumineux": "guide too large",
    "guide trop gros": "guide too big",
    "Site officiel": "Official site",
    "Compte gratuit · site officiel": "Free account · official site",
    "Abonnement télé · site officiel": "TV subscription · official site",
    "Chaîne indisponible": "Channel unavailable",
    "Réglages invalides": "Invalid settings",
    "Dossier invalide": "Invalid folder",
    "Choisis un dossier complet (ex. D:\\Enregistrements TV)": "Choose a full folder path (e.g. D:\\Enregistrements TV)",
    "Impossible de créer ce dossier": "Couldn't create this folder",
    "Ce dossier n’est pas accessible en écriture": "This folder isn't writable",
    "Valeur hors limites ({lo} à {hi})": "Value out of range ({lo} to {hi})",
    "Le serveur était arrêté à l’heure de l’émission": "The server was off when the show aired",
    "Arrêté : espace d’enregistrement plein": "Stopped: recording space full",
    "ffmpeg introuvable sur le serveur": "ffmpeg can't be found on the server",
    "Disque presque plein": "Disk almost full",
    "Trop d’enregistrements en même temps": "Too many recordings at the same time",
    "Rien n’a pu être enregistré (chaîne indisponible)": "Nothing could be recorded (channel unavailable)",
    "Chaîne introuvable": "Channel not found",
    "L’enregistrement n’est pas disponible sur ce serveur (ffmpeg manquant)":
        "Recording isn't available on this server (ffmpeg missing)",
    "Heure de l’émission invalide": "Invalid show time",
    "Cette émission est déjà terminée": "This show has already ended",
    "Durée maximale d’un enregistrement : {h} h": "Maximum recording length: {h} h",
    "Trop loin dans le temps": "Too far ahead",
    "Émission sans titre": "Untitled show",
    "Limite atteinte : {n} enregistrements programmés par compte": "Limit reached: {n} scheduled recordings per account",
    "Espace d’enregistrement plein ({size} Go). Supprime d’anciens enregistrements.":
        "Recording space full ({size} GB). Delete old recordings.",
    "Déjà {n} enregistrements à cette heure-là": "Already {n} recordings at that time",
    "Limite atteinte : {n} séries suivies par compte": "Limit reached: {n} followed shows per account",
    "Série introuvable": "Show not found",
    "Enregistrement introuvable": "Recording not found",
    "Arrêté avant la fin": "Stopped before the end",
    "Finalisation en cours, réessaie dans un instant": "Finishing up, try again in a moment",
    "Position invalide": "Invalid position",

    # ── Musique : accueil, palmarès, listes, clips ───────────────────────
    "Bonjour": "Hello",
    "Bonsoir": "Good evening",
    "Ta sélection": "Your picks",
    "Rien que pour toi, d'après tes écoutes": "Just for you, based on your listening",
    "Découvertes": "Discoveries",
    "Des titres que tu n'as jamais lancés": "Tracks you've never played",
    "Soirée": "Party",
    "Du son qui envoie pour monter le volume": "Big tunes to turn it up",
    "Détente": "Chill",
    "Douceur et vibes tranquilles": "Soft, easygoing vibes",
    "100% Français": "100% French",
    "La chanson et le son d'ici": "French songs and local sounds",
    "Hits internationaux": "International hits",
    "Les tubes qui tournent en anglais": "The English-language hits everyone's playing",
    "Années 2020": "2020s",
    "Le son d'aujourd'hui": "Today's sound",
    "Années 2010": "2010s",
    "La décennie qui a tout changé": "The decade that changed everything",
    "On remonte un peu le temps": "Going back in time a little",
    "Sport": "Workout",
    "De l'énergie pour t'entraîner": "Energy for your workout",
    "Romantique": "Romantic",
    "Des titres doux, pour deux": "Soft songs for two",
    "Concentration": "Focus",
    "Calme et fluide, pour rester dans le flow": "Calm and smooth, to stay in the flow",
    "Bonne humeur": "Feel good",
    "Du soleil dans les enceintes": "Sunshine through the speakers",
    "Route": "Road trip",
    "Pour le trajet, ni trop calme ni trop fort": "For the drive, not too calm, not too loud",
    "Nuit": "Night",
    "Tout en douceur pour la fin de soirée": "Easy listening for late evening",
    "Mélancolie": "Melancholy",
    "Quand on a le cœur un peu lourd": "For when your heart feels a little heavy",
    "Réveil": "Wake up",
    "Démarrer la journée du bon pied": "Start the day on the right foot",
    "Rap de rue": "Street rap",
    "Du rap plus sombre et musclé": "Darker, harder-hitting rap",
    "Ambiance sombre": "Dark mood",
    "Des sonorités plus sombres et tendues": "Darker, tenser sounds",
    "Épique": "Epic",
    "Une ambiance de grand écran": "A big-screen feel",
    "Musiques de film": "Movie soundtracks",
    "Les bandes originales de ta bibliothèque": "The soundtracks in your library",
    "Ta demande": "Your request",
    "D'après tes écoutes": "Based on your listening",
    "À découvrir": "To discover",
    "Mix du jour": "Mix of the day",
    "Rien que pour toi": "Just for you",
    "Mix Découverte": "Discovery Mix",
    "Des titres jamais écoutés": "Tracks you've never played",
    "Découvertes de la semaine": "This week's discoveries",
    "Rien que pour toi · nouveau chaque lundi": "Just for you · new every Monday",
    "Nouveautés pour toi": "New for you",
    "Les derniers ajouts dans tes genres": "The latest additions in your genres",
    "Mix {artist}": "{artist} Mix",
    "{n} titres du genre": "{n} tracks in this genre",
    "Années {d}": "{d}s",
    "{n} titres · {range}": "{n} tracks · {range}",
    "Top Monde": "Top Global",
    "Classement mondial": "Global chart",
    "Palmarès France": "France chart",
    "Palmarès États-Unis": "United States chart",
    "Palmarès Canada": "Canada chart",
    "Top Royaume-Uni": "Top UK",
    "Palmarès UK": "UK chart",
    "Top Brésil": "Top Brazil",
    "Palmarès Brésil": "Brazil chart",
    "Top Allemagne": "Top Germany",
    "Palmarès Allemagne": "Germany chart",
    "Top Italie": "Top Italy",
    "Palmarès Italie": "Italy chart",
    "Top Espagne": "Top Spain",
    "Palmarès Espagne": "Spain chart",
    "Top Mexique": "Top Mexico",
    "Palmarès Mexique": "Mexico chart",
    "Top Pays-Bas": "Top Netherlands",
    "Palmarès Pays-Bas": "Netherlands chart",
    "Top Japon": "Top Japan",
    "Palmarès Japon": "Japan chart",
    "Top Australie": "Top Australia",
    "Palmarès Australie": "Australia chart",
    "Le meilleur de la pop": "The best of pop",
    "Dance & électro": "Dance & electro",
    "Rock du moment": "Rock right now",
    "Rescan complet réservé à l'administrateur.": "Full rescan is for admins only.",
    "rescan récent": "recent rescan",
    "q, artist+title ou url attendu": "q, artist+title or url expected",
    "yt-dlp manquant": "yt-dlp missing",
    "lien manquant": "missing link",
    "lien YouTube attendu": "YouTube link expected",
    "nom manquant": "missing name",
    "Playlist introuvable": "Playlist not found",
    "Révision introuvable": "Revision not found",
    "Action inconnue": "Unknown action",
    "Format inconnu": "Unknown format",
    "item manquant": "missing item",
    "clip introuvable": "music video not found",
    "titre introuvable": "track not found",
    "Le fichier dépasse 2 Mo.": "The file is larger than 2 MB.",
    "Aucun titre de cette playlist n’est présent dans ta bibliothèque.":
        "None of the tracks in this playlist are in your library.",
    "action invalide": "invalid action",
    "Pagination invalide": "Invalid pagination",
    "palmarès inconnu": "unknown chart",
    "Dossier musique injoignable — suppression annulée.": "Music folder unreachable — deletion canceled.",
    "Fichier du clip téléchargé introuvable": "Downloaded music video file not found",
    "aucun clip officiel trouvé sur YouTube": "no official music video found on YouTube",
    "lien YouTube invalide": "invalid YouTube link",
    "L'artiste n'a pas pu être identifié. Indique son nom puis réessaie.":
        "The artist couldn't be identified. Enter their name and try again.",
    "qualité trop basse ({h}p)": "quality too low ({h}p)",
    "API : aucun format vidéo": "API: no video format",
    "API : aucun lien de fichier": "API: no file link",
    "API : fichier jamais prêt": "API: file never ready",
    "API qualités: HTTP {st}": "API qualities: HTTP {st}",
    "API téléchargement: HTTP {st}": "API download: HTTP {st}",
    "Édition vinyle répertoriée": "Listed vinyl edition",
    "Réponse de classement trop grande": "Chart response too large",
    "Date du classement mondial absente": "Global chart date missing",
    "Palmarès inconnu": "Unknown chart",
    "Classement incomplet ou non daté": "Chart incomplete or undated",
    "Date future de classement": "Chart date is in the future",
    "bibliothèque musique injoignable": "music library unreachable",
    "titre introuvable sur YouTube": "track not found on YouTube",
    "fichier audio introuvable après la conversion": "audio file not found after conversion",
    "titre téléchargé mais non indexé": "track downloaded but not indexed",
    "artiste et titre requis": "artist and title required",
    "tâche inconnue": "unknown task",
    "Playlist importée": "Imported playlist",
    # suggestions de clips
    "Tu l'as aimé": "You liked it",
    "Tu l'écoutes souvent": "You play it often",
    "Aucun clip de cet artiste pour l'instant": "No music videos from this artist yet",
    "Un de tes artistes": "One of your artists",
    "Un de ses titres phares": "One of their signature songs",
    "Dans ta musique": "In your music",
    "limit / offset invalides": "invalid limit / offset",
    "key manquante": "missing key",
    "Suggestion inconnue": "Unknown suggestion",
    "Clip officiel pas encore trouvé": "Official music video not found yet",
    "Déjà {n} clips en file pour ton compte : attends qu'ils soient téléchargés.":
        "Already {n} music videos queued for your account: wait for them to finish downloading.",
    # import de listes de lecture
    "La redirection de ce lien de playlist n’est pas autorisée.": "This playlist link's redirect isn't allowed.",
    "Lien court invalide.": "Invalid short link.",
    "Copie le lien complet de la playlist plutôt que le lien court.":
        "Copy the full playlist link instead of the short link.",
    "Le fichier doit être un texte de moins de 2 Mo.": "The file must be text under 2 MB.",
    "Ce JSON ne contient pas une liste de titres.": "This JSON doesn't contain a track list.",
    "Aucun titre reconnu dans ce fichier.": "No tracks recognized in this file.",
    "Limite de 5 000 titres : divise cet export en plusieurs fichiers.":
        "5,000-track limit: split this export into several files.",
    "Réponse de playlist trop volumineuse.": "Playlist response too large.",
    "Colle le lien de la playlist, pas celui d’un titre ou d’un album.":
        "Paste the playlist link, not a track or album link.",
    "Le lien YouTube ne contient pas de playlist.": "The YouTube link doesn't contain a playlist.",
    "Lien attendu : playlist Spotify, Deezer ou YouTube. Les exports M3U, CSV, JSON et XSPF sont aussi acceptés.":
        "Expected link: a Spotify, Deezer or YouTube playlist. M3U, CSV, JSON and XSPF exports are also accepted.",
    "Identifiant Deezer invalide.": "Invalid Deezer ID.",
    "Playlist Deezer introuvable ou privée.": "Deezer playlist not found or private.",
    "Import partiel : {n} titres reçus sur {total}. Utilise un export pour récupérer toute la liste.":
        "Partial import: {n} of {total} tracks received. Use an export to get the whole list.",
    "Import partiel : {n} titres sur {total}.": "Partial import: {n} of {total} tracks.",
    "Cette playlist Spotify n’est pas accessible. Utilise une playlist publique ou un export de fichier.":
        "This Spotify playlist isn't accessible. Use a public playlist or a file export.",
    "Spotify peut limiter cet aperçu à 100 titres. Utilise un export pour garantir la liste complète.":
        "Spotify may limit this preview to 100 tracks. Use an export to make sure you get the full list.",
    "Playlist reçue partiellement ; utilise un export pour importer la liste complète.":
        "Playlist partially received; use an export to import the full list.",
    "Playlist vide, privée ou inaccessible. Un fichier exporté peut être importé à la place.":
        "Playlist empty, private or inaccessible. You can import an exported file instead.",
    "Aucun titre disponible à importer, ou liste trop longue.": "No tracks available to import, or the list is too long.",
    "Ces titres ne sont plus disponibles dans la bibliothèque.": "These tracks are no longer available in the library.",
    "La playlist est inaccessible pour le moment. Essaie un export de fichier.":
        "The playlist can't be reached right now. Try a file export.",
    # radio
    "Radio inconnue": "Unknown radio station",
    "logo pas encore récupéré": "logo not fetched yet",
    "pins attendu (liste)": "pins expected (list)",
    "{n} radios au plus à l'accueil": "{n} stations at most on Home",
    "Montréal": "Montreal",
    "Québec": "Quebec",
    "États-Unis": "United States",
    "Pop & adulte": "Pop & adult contemporary",
    "Actualités & talk": "News & talk",
    "Francophone & variété": "French-language & variety",
    "Classique": "Classical",
    "Électro & dance": "Electro & dance",
    "Rétro": "Retro",
    "Alternatif & indé": "Alternative & indie",
    "Chill & ambiance": "Chill & ambient",
    "Métal": "Metal",
    "Monde": "World",
    # Jam (écoute partagée)
    "Invité": "Guest",
    "Connecte-toi pour lancer un Jam.": "Sign in to start a Jam.",
    "Connecte-toi pour rejoindre un Jam.": "Sign in to join a Jam.",
    "Ce code de Jam n'existe pas (ou la session est terminée).": "This Jam code doesn't exist (or the session has ended).",
    "{name} a rejoint le Jam": "{name} joined the Jam",
    "{name} a quitté le Jam": "{name} left the Jam",
    "{name} est maintenant l'hôte": "{name} is now the host",
    "Tu n'es dans aucun Jam.": "You're not in a Jam.",
    "Aucun titre à ajouter.": "No tracks to add.",
    "Impossible de retirer ce titre.": "Couldn't remove this track.",
    "La file est vide.": "The queue is empty.",
    "Plus rien dans cette direction.": "Nothing more in that direction.",

    # ── Listes vidéo, salons, soirées cinéma ─────────────────────────────────
    "Connecte-toi à ton compte CinéVault.": "Sign in to your CinéVault account.",
    "Données invalides.": "Invalid data.",
    "Donne un nom de 1 à 80 caractères à la liste.": "Give the list a name of 1 to 80 characters.",
    "Les filtres de la liste sont invalides.": "The list's filters are invalid.",
    "Le type de la liste ne peut pas être changé.": "The list type can't be changed.",
    "Titre indisponible dans ta bibliothèque.": "Title unavailable in your library.",
    "Cette liste se remplit d’après ses filtres.": "This list fills itself from its filters.",
    "Nombre maximal de titres atteint pour cette liste.": "This list has reached its maximum number of titles.",
    "Ce lien de partage est introuvable ou désactivé.": "This share link wasn't found or is turned off.",
    "Choisis un film ou un épisode de la bibliothèque.": "Choose a movie or an episode from the library.",
    "Ce titre est indisponible pour ton compte.": "This title is unavailable for your account.",
    "Réglages de lecture invalides.": "Invalid playback settings.",
    "Soirée introuvable.": "Movie night not found.",
    "Les films de cette soirée sont indisponibles pour ton compte.":
        "This movie night's movies are unavailable for your account.",
    "Choisis entre un et trois films.": "Choose between one and three movies.",
    "Choisis une date et une heure à venir.": "Choose an upcoming date and time.",
    "Choisis des films différents.": "Choose different movies.",
    "Cette soirée est terminée.": "This movie night is over.",
    "Réponse invalide.": "Invalid response.",
    "Le vote est terminé.": "Voting is over.",
    "Ce film est indisponible pour ton compte.": "This movie is unavailable for your account.",
    "Seul l’hôte peut lancer la soirée.": "Only the host can start the movie night.",
    "Entre le code du salon à 8 caractères.": "Enter the 8-character room code.",
    "Le salon est introuvable ou terminé.": "The room wasn't found or has ended.",
    "Le salon est complet.": "The room is full.",
    "Le salon est terminé.": "The room has ended.",
    "Seul l’hôte contrôle la lecture du salon.": "Only the host controls the room's playback.",
    "La lecture a déjà changé. Essaie de nouveau.": "Playback has already changed. Try again.",

    # ── Régie (canal local de la console) : journal, tâches, accès à distance ──
    "Accès local privé": "Private local access",
    "Les comptes sont temporairement indisponibles.": "Accounts are temporarily unavailable.",
    "Enregistreur indisponible : {error}": "Recorder unavailable: {error}",
    "Référence de lecture invalide.": "Invalid playback reference.",
    "Le fichier de cette lecture est indisponible.": "This playback's file is unavailable.",
    "Le volume du fichier ne répond pas.": "The file's drive isn't responding.",
    "La lecture ou son fichier a changé.": "The playback or its file has changed.",
    "Chemin absolu requis": "Absolute path required",
    "Période d’historique invalide.": "Invalid history period.",
    "Historique des mesures temporairement indisponible.": "Metrics history temporarily unavailable.",
    "Historique de connexion indisponible": "Connection history unavailable",
    "Paramètres de l’historique invalides": "Invalid history parameters",
    "L’historique de connexion est temporairement indisponible.": "Connection history is temporarily unavailable.",
    "Service temporairement indisponible.": "Service temporarily unavailable.",
    "Route inconnue": "Unknown route",
    "Ce serveur ne peut pas préparer son arrêt": "This server can't prepare to stop",
    "Cette tâche est déjà terminée": "This task has already finished",
    "Catalogue temporairement indisponible.": "Catalog temporarily unavailable.",
    "Paramètres incorrects": "Incorrect parameters",
    "Des partages répondent trop lentement.": "Some shares are responding too slowly.",
    "[stockage] Connexion au partage indisponible (identifiants masqués).":
        "[storage] Share connection unavailable (credentials hidden).",
    "Bibliothèques mises à jour": "Libraries updated",
    "Réglages des enregistrements TV modifiés": "TV recording settings changed",
    "Compte membre créé": "Member account created",
    "Premier administrateur créé": "First admin created",
    "Accès d’un membre modifiés": "Member's access changed",
    "Compte membre supprimé": "Member account deleted",
    "Invitation créée": "Invitation created",
    "Invitation révoquée": "Invitation revoked",
    "Réglage de création de comptes modifié": "Account sign-up setting changed",
    "Correspondance corrigée": "Match corrected",
    "Journal d’activité initialisé": "Activity log started",
    "Lecture arrêtée": "Playback stopped",
    "Lecture détectée": "Playback detected",
    "Lecture démarrée": "Playback started",
    "Lecture reprise": "Playback resumed",
    "Lecture mise en pause": "Playback paused",
    "Lecture en pause détectée": "Paused playback detected",
    "Téléchargement mis en file": "Download queued",
    "Téléchargement en cours": "Downloading",
    "Tâche de téléchargement terminée": "Download task finished",
    "Téléchargement annulé": "Download canceled",
    "Échec du téléchargement": "Download failed",
    "Indexation": "Indexing",
    "Indexation démarrée": "Indexing started",
    "Indexation arrêtée": "Indexing stopped",
    "Analyse approfondie": "Deep scan",
    "Analyse approfondie démarrée": "Deep scan started",
    "Analyse approfondie arrêtée": "Deep scan stopped",
    "Identification démarrée": "Identification started",
    "Identification arrêtée": "Identification stopped",
    "Analyse des génériques": "Credits detection",
    "Analyse des génériques active": "Credits detection running",
    "Analyse des génériques au repos": "Credits detection idle",
    "{_name} terminée": "{_name} finished",
    "Échec": "Failed",
    "Base des comptes indisponible": "Account database unavailable",
    "Catalogue indisponible": "Catalog unavailable",
    "Recherche TMDB indisponible": "TMDB search unavailable",
    "Correction indisponible": "Correction unavailable",
    "Fiche invalide": "Invalid item",
    "Fréquence invalide": "Invalid frequency",
    "Analyse planifiée : toutes les {h} h": "Scheduled scan: every {h} h",
    "Analyse planifiée : désactivée": "Scheduled scan: off",
    "Tâche inconnue": "Unknown task",
    "Tâche lancée : {_task}": "Task started: {_task}",
    "Ménage indisponible": "Cleanup unavailable",
    "Échec du ménage": "Cleanup failed",
    "Analyse des bibliothèques": "Library scan",
    "Ménage du disque": "Disk cleanup",
    "Sauvegarde de l'index": "Index backup",
    "Tri mensuel et vérification": "Monthly sort and check",
    "Nettoyage du cache vidéo": "Video cache cleanup",
    "Ajoute les nouveaux films, séries et morceaux des dossiers configurés.":
        "Adds new movies, shows and tracks from the configured folders.",
    "Libère l'espace du cache vidéo, des images et des anciennes copies.":
        "Frees up space used by the video cache, images and old copies.",
    "Copie vérifiée des bases (catalogue, comptes, musique).": "Verified copy of the databases (catalog, accounts, music).",
    "Sauvegarde complète puis tri des fichiers temporaires anciens.": "Full backup, then cleanup of old temporary files.",
    "Retire les segments vidéo préparés qui ne servent plus.": "Removes prepared video segments that are no longer used.",
    "Toutes les {h} h": "Every {h} h",
    "Manuelle seulement": "Manual only",
    "Chaque dimanche vers 3 h": "Every Sunday around 3 AM",
    "Le 1er du mois vers 4 h": "On the 1st of each month around 4 AM",
    "Adresse publique inconnue pour le moment.": "Public address unknown for now.",
    "Le port ne répond pas depuis ce PC. Ouvre-le (UPnP ou routeur), puis vérifie avec un téléphone en données "
    "mobiles : certains routeurs bloquent ce test depuis l'intérieur.":
        "The port doesn't respond from this PC. Open it (UPnP or router), then check with a phone on mobile "
        "data: some routers block this test from inside the network.",
    "Le serveur répond sur {ip}:{port}.": "The server responds on {ip}:{port}.",
    "Aucun routeur UPnP trouvé sur le réseau (UPnP désactivé sur la box ?).":
        "No UPnP router found on the network (is UPnP turned off on the router?).",
    "Le routeur ne propose pas la redirection de port UPnP.": "The router doesn't offer UPnP port forwarding.",
    "Le routeur a refusé la redirection automatique.": "The router refused automatic forwarding.",
    "Port {port} redirigé vers {ip} par le routeur.": "Port {port} forwarded to {ip} by the router.",
    "Redirection UPnP du port {port} activée": "UPnP forwarding for port {port} turned on",
    # appareils de l'historique des connexions
    "Télévision": "TV",
    "Connexion TV par code": "TV sign-in with a code",
    "Télévision Android": "Android TV",
    "Télévision connectée": "Smart TV",
    "Appareil non déterminé": "Unknown device",
    "CinéVault Lite déclaré": "CinéVault Lite (declared)",
    "Application Electron": "Electron app",
    "Client Dart": "Dart client",
    # ── Page d'invitation ──
    'Si CinéVault ne s’ouvre pas, utilise le bouton Windows ou continue dans le navigateur.': 'If CinéVault doesn’t open, use the Windows button or continue in the browser.',
}

# Messages avec des parties variables : (motif ancré sur le français, remplacement anglais).
# (La plupart des gabarits sont directement des clés de EN avec {x} ; ici, les cas restants.)
PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"^(\d+) épisodes?$"), r"\1 episodes"),
    (re.compile(r"^(\d+) films?$"), r"\1 movies"),
]

# Valeur selon la clé quand un même mot français a deux sens (« Sport » : radio ≠ ambiance musicale).
BY_KEY: dict[str, dict[str, str]] = {
    "label": {"Sport": "Sports"},
}

# Valeurs « name » produites par le serveur (les autres « name » — personnes, listes, artistes,
# chaînes — ne sont JAMAIS traduits).
NAME_LABELS = frozenset({
    "Invité", "En direct (IA)", "Générés par IA", "Playlist importée",
    "Top Monde", "Top Royaume-Uni", "Top Brésil", "Top Allemagne", "Top Italie", "Top Espagne",
    "Top Mexique", "Top Pays-Bas", "Top Japon", "Top Australie",
})

# Clés JSON lues par le filet de sécurité.
MESSAGE_KEYS = frozenset({
    "error", "message", "reason", "detail", "hint", "warning", "msg", "say", "reply", "notice",
    "toast", "status_text", "body", "help", "note", "explanation", "summary", "caption", "heading",
    "headline", "label", "when", "greeting", "cta", "action_label",
})
# Ces clés portent aussi des titres de médias : on ne les lit pas dans un objet « média ».
GUARDED_KEYS = frozenset({"title", "subtitle", "sub", "text", "description"})
LIST_KEYS = frozenset({"errors", "warnings", "hints", "messages", "notes", "reasons", "details"})
MEDIA_KEYS = frozenset({
    "tmdb_id", "file_path", "path", "show_key", "artist", "album", "album_artist", "track_id", "imdb_id",
    "poster_path", "backdrop_path", "still_path", "stream_url", "url", "channel_id", "video_id", "yt_id",
    "youtube_id", "release_date", "first_air_date", "overview", "isrc", "tvg_id", "logo", "freq", "duration",
    "episode_number", "season_number",
})
# Routes jamais relues (journaux : jamais traduits).
SKIP_PREFIXES = ("/api/admin/logs", "/static/")
MAX_JSON_BYTES = 512 * 1024
MAX_TEXT_BYTES = 4096

_NUMERIC = frozenset({
    "n", "count", "total", "i", "h", "hours", "lo", "hi", "port", "mine", "max", "d", "st", "season",
    "episode", "pct", "minutes", "days",
})
_KEY_GATE = re.compile(
    rb'"(?:' + b"|".join(re.escape(k.encode()) for k in sorted(MESSAGE_KEYS | GUARDED_KEYS | LIST_KEYS | {"name"}))
    + rb')"\s*:')


# ── Langue de la requête ─────────────────────────────────────────────────────
def header_lang(headers, cookies=None) -> str:
    """'fr' ou 'en' d'après X-CV-Lang, puis le cookie cv_lang, puis Accept-Language."""
    try:
        v = (headers.get("X-CV-Lang") or "").strip().lower()
        if v.startswith("en"):
            return "en"
        if v.startswith("fr"):
            return "fr"
        if cookies is not None:
            c = (cookies.get("cv_lang") or "").strip().lower()
            if c in ("fr", "en"):
                return c
        al = (headers.get("Accept-Language") or "").strip().lower()
        if al:
            first = al.split(",")[0].split(";")[0].strip()
            if first and not first.startswith("fr") and first != "*":
                return "en"
    except Exception:
        pass
    return "fr"


def request_lang() -> str:
    """'fr' ou 'en' pour la requête en cours ('fr' hors requête)."""
    if not has_request_context():
        return "fr"
    return header_lang(request.headers, request.cookies)


def is_en() -> bool:
    return request_lang() == "en"


# ── Gabarits ─────────────────────────────────────────────────────────────────
_PLACEHOLDER = re.compile(r"\{(\w+)\}")


def _compile(fr: str, en: str):
    parts = _PLACEHOLDER.split(fr)
    rx, names = [], []
    for i, part in enumerate(parts):
        if i % 2 == 0:
            rx.append(re.escape(part))
        elif part in names:
            rx.append(f"(?P={part})")
        else:
            names.append(part)
            rx.append(f"(?P<{part}>-?\\d+(?:[.,]\\d+)?)" if part.lstrip("_") in _NUMERIC else f"(?P<{part}>.+?)")
    literal = sum(len(parts[i]) for i in range(0, len(parts), 2))
    return (re.compile("".join(rx), re.S), parts[0], parts[-1], tuple(names), en, literal)


_BY_FIRST: dict[str, list] = {}
_WILD: list = []


def _build() -> None:
    _BY_FIRST.clear()
    _WILD.clear()
    for fr, en in EN.items():
        if "{" not in fr or not _PLACEHOLDER.search(fr):
            continue
        entry = _compile(fr, en)
        (_BY_FIRST.setdefault(entry[1][0], []) if entry[1] else _WILD).append(entry)
    for bucket in (*_BY_FIRST.values(), _WILD):
        bucket.sort(key=lambda e: -e[5])          # le plus précis d'abord


_build()


def _template(s: str, depth: int):
    if depth > 2 or not s:
        return None
    for bucket in (_BY_FIRST.get(s[0], ()), _WILD):
        for rx, prefix, suffix, names, en, _lit in bucket:
            if not s.startswith(prefix) or not s.endswith(suffix):
                continue
            m = rx.fullmatch(s)
            if not m:
                continue
            values = {}
            for name in names:
                v = m.group(name)
                if name.lstrip("_") in _NUMERIC:
                    values[name] = v
                    continue
                tv = EN.get(v)
                if tv is None or "{" in tv:
                    tv = _template(v, depth + 1)
                if tv is None and name.startswith("_"):
                    values = None
                    break
                values[name] = v if tv is None else tv
            if values is None:
                continue
            try:
                return en.format(**values)
            except (KeyError, IndexError, ValueError):
                continue
    for rx, repl in PATTERNS:
        if rx.fullmatch(s):
            return rx.sub(repl, s) if isinstance(repl, str) else rx.sub(repl, s)
    return None


def _core(s: str, depth: int = 0):
    hit = EN.get(s)
    if hit is not None and "{" not in s:
        return hit
    hit = _template(s, depth)
    if hit is not None:
        return hit
    if depth == 0 and " · " in s:
        segs = s.split(" · ")
        out, changed = [], False
        for seg in segs:
            tr = EN.get(seg) if "{" not in seg else None
            if tr is None:
                tr = _template(seg, 1)
            if tr is None:
                out.append(seg)
            else:
                out.append(tr)
                changed = True
        if changed:
            return " · ".join(out)
    return None


_MEMO: dict[str, str] = {}
_MEMO_MAX = 20000


def translate(text: str, lang: str | None = None) -> str:
    """Traduit un message déjà formé (clé exacte, gabarit, segments « · »). Inchangé en français."""
    if not isinstance(text, str) or not text:
        return text
    if (lang or request_lang()) != "en":
        return text
    hit = _MEMO.get(text)
    if hit is not None:
        return hit
    res = text
    stripped = text.strip()
    if stripped:
        tr = _core(stripped)
        if tr is not None:
            res = tr if stripped == text else text.replace(stripped, tr, 1)
    if len(text) <= 600:
        if len(_MEMO) >= _MEMO_MAX:
            _MEMO.clear()
        _MEMO[text] = res
    return res


def t(fr: str, lang: str | None = None, **vars) -> str:
    """Message dans la langue de la requête ; ``{x}`` remplis avec ``vars``."""
    s = fr
    if (lang or request_lang()) == "en":
        s = EN.get(fr, fr)
    if vars:
        try:
            s = s.format(**vars)
        except (KeyError, IndexError, ValueError):
            pass
    return s


# ── Filet de sécurité JSON ───────────────────────────────────────────────────
def _translate_list(items: list, lang: str) -> bool:
    changed = False
    for i, item in enumerate(items):
        if type(item) is str:
            new = translate(item, lang)
            if new != item:
                items[i] = new
                changed = True
    return changed


def _walk(node, lang: str = "en", extra_keys=frozenset()) -> bool:
    """Traduit EN PLACE les messages d'un objet JSON déjà décodé ; vrai si quelque chose a changé."""
    changed = False
    if isinstance(node, dict):
        guarded = not MEDIA_KEYS.isdisjoint(node)
        for k, v in node.items():
            tv = type(v)
            if tv is str:
                if not v:
                    continue
                if (k in MESSAGE_KEYS or k in extra_keys or (k in GUARDED_KEYS and not guarded)
                        or (k == "name" and v in NAME_LABELS)):
                    special = BY_KEY.get(k)
                    new = special[v] if special and v in special else translate(v, lang)
                    if new != v:
                        node[k] = new
                        changed = True
            elif tv is dict:
                if _walk(v, lang, extra_keys):
                    changed = True
            elif tv is list:
                if (k in LIST_KEYS or k in MESSAGE_KEYS) and _translate_list(v, lang):
                    changed = True
                if _walk(v, lang, extra_keys):
                    changed = True
    elif isinstance(node, list):
        for item in node:
            if type(item) in (dict, list) and _walk(item, lang, extra_keys):
                changed = True
    return changed


def translate_obj(obj, lang: str = "en", extra_keys=()):
    """Copie traduite d'un objet JSON (l'original n'est jamais modifié)."""
    if lang != "en":
        return obj
    copy = json.loads(json.dumps(obj, default=str))
    _walk(copy, lang, frozenset(extra_keys))
    return copy


def translate_json_bytes(raw: bytes, lang: str = "en", extra_keys=(), ensure_ascii: bool = False) -> bytes:
    """Corps JSON traduit (inchangé si rien à traduire, si trop gros ou illisible)."""
    if lang != "en" or len(raw) > MAX_JSON_BYTES or not _KEY_GATE.search(raw):
        return raw
    try:
        obj = json.loads(raw)
    except ValueError:
        return raw
    if not _walk(obj, lang, frozenset(extra_keys)):
        return raw
    return json.dumps(obj, ensure_ascii=ensure_ascii, separators=(",", ":")).encode("utf-8")


def localize_response(response):
    """Relit une réponse Flask en anglais ; ne lève jamais (réponse d'origine en cas de doute)."""
    try:
        if request_lang() != "en":
            return response
        if response.direct_passthrough or response.is_streamed:
            return response
        if request.method == "HEAD" or response.status_code in (204, 304) or "Content-Encoding" in response.headers:
            return response
        if request.path.startswith(SKIP_PREFIXES):
            return response
        mt = (response.mimetype or "").lower()
        if mt == "application/json" or mt.endswith("+json"):
            length = response.calculate_content_length()
            if length is None or length > MAX_JSON_BYTES:
                return response
            raw = response.get_data()
            new = translate_json_bytes(raw, "en")
            if new is not raw:
                response.set_data(new)
        elif mt in ("text/plain", "text/html") and response.status_code >= 400:
            length = response.calculate_content_length()
            if length is None or length > MAX_TEXT_BYTES:
                return response
            text = response.get_data(as_text=True)
            new = translate(text, "en")
            if new != text:
                response.set_data(new)
    except Exception:
        pass
    return response


def install(app) -> None:
    """Branche la traduction des réponses (filet de sécurité) sur l'appli Flask.

    Elle passe AVANT tous les after_request (compression gzip, filtre des bibliothèques…),
    quel que soit leur ordre d'enregistrement : on enveloppe ``app.process_response``."""
    if getattr(app, "_cv_i18n_installed", False):
        return
    original = app.process_response

    def process_response(response):
        return original(localize_response(response))

    app.process_response = process_response
    app._cv_i18n_installed = True
