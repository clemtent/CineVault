import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart' as dio;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart' show VideoPlayerPlatform;
import 'package:wakelock_plus/wakelock_plus.dart';
import '../api.dart';
import '../i18n.dart';
import '../time_estimate.dart';
import '../app_state.dart';
import '../cast.dart';
import '../device_hub.dart';
import '../downloads.dart';
import '../episode_spoilers.dart';
import '../music_controller.dart';
import '../network_release.dart';
import '../pip.dart';
import '../responsive.dart';
import '../video_caps.dart';
import '../video_service.dart';
import '../shazam.dart';
import '../subtitle_emphasis.dart';
import '../live_subtitles.dart';
import '../models.dart';
import '../theme.dart';
import '../design/cv_components.dart';
import '../design/cv_cards.dart' show cvDurationLabel, cvRatingLabel;
import '../design/cv_media_title.dart';
import '../design/cv_player_pause.dart';
import '../design/cv_player_panel.dart';
import '../design/cv_tv_episode_browser.dart';
import '../design/cv_tv_player_focus.dart';
import '../design/cv_tv_reading_panel.dart';
import '../design/cv_tv_volume_control.dart';
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'detail_screen.dart' show MovieDetailScreen;
import 'send_to_device.dart';
import 'video_rooms_screen.dart';

// Lecteur découpé en fichiers ciblés (même bibliothèque, accès aux membres privés) :
// la LOGIQUE (position, reprise, secours, sauvegardes, télécommande) reste ici ; l'INTERFACE
// est dans screens/player/ — chrome, scrubber, feuilles, épisodes, suivant/fin, calques.
part 'player/player_metrics.dart';
part 'player/player_chrome.dart';
part 'player/player_scrubber.dart';
part 'player/player_menus.dart';
part 'player/player_episodes.dart';
part 'player/player_next.dart';
part 'player/player_overlays.dart';
part 'player/player_subtitles.dart';
part 'player/player_live_subs.dart';
part 'player/player_pause.dart';
part 'player/player_report.dart';
part 'player/player_video_room.dart';
part 'player/player_live_dvr.dart';

class PlayerScreen extends StatefulWidget {
  final String streamUrl;
  final String title;
  final String? localPath;
  final String? filePath;
  final int startAt;
  final int durationHint; // durée approx. (s, runtime TMDB) → barre fiable AVANT ffprobe
  final int? startAudio;
  final String? startQuality;
  final PlaybackHandoff? handoff;
  final bool isSeries;
  final List<Episode>? episodes; // épisodes JOUABLES (toutes saisons) pour suivant/précédent
  final int episodeIndex;
  final String? seriesName;
  final SeriesDetail? seriesDetail; // détail complet (toutes saisons) pour le panneau
  // Clé de la série (show_key). À TRANSMETTRE depuis la fiche série : elle porte la mémoire
  // des pistes audio / sous-titres par série (EP-08). Absente → le lecteur la retrouve
  // lui-même (catalogue chargé, par tmdbId / nom / « Reprendre ») ; et si le contexte série
  // manque (reprise), il le charge avec.
  final String? showKey;
  // FILM : id TMDB → alerte « scène post-générique ». SÉRIE : id TMDB de la SÉRIE (sert à
  // « Envoyer sur un écran ») — il n'est JAMAIS utilisé pour l'alerte post-générique, dont
  // la base ne connaît que des films (les id TMDB films et séries se chevauchent).
  final int tmdbId;
  final String channelName; // CANAL TV : si non vide → mode flux continu (titres = films)
  final bool isLiveStream;  // TV EN DIRECT : flux HLS (.m3u8) → hint HLS pour ExoPlayer
  // TV EN DIRECT : identifiant de la chaîne → ses sous-titres (contrat L1,
  // player/player_live_subs.dart). Vide = pas de sous-titres du direct.
  final String liveChannelId;
  // ADOPTION : contrôleur DÉJÀ en lecture confié par le mini-lecteur → reprise
  // instantanée à l'agrandissement (pas de rechargement du flux).
  final VideoPlayerController? adoptController;
  // ADOPTION : le contrôleur adopté est-il un flux remux (position figée, `startAt` = début
  // du flux) ? Fourni par le mini-lecteur ; null = déduit comme avant.
  final bool? adoptRemux;
  // ADOPTION : identifiant de session de lecture (R13) du lecteur d'origine — le film
  // agrandi depuis le mini-lecteur reste la MÊME session pour l'arbitrage serveur.
  final String? playbackSessionId;
  // Flux SANS fichier serveur (bande-annonce, clip…) : message affiché si la lecture
  // échoue, à la place du message « fichier illisible » (qui ne veut rien dire ici).
  final String? failureMessage;
  // Vidéo de la bibliothèque PRIVÉE : rien n'est annoncé (ni titre, ni « qui regarde quoi »).
  final bool isPrivate;
  final VideoRoomState? videoRoom;
  // ENREGISTREMENT de la TV : position sauvegardée côté serveur (toutes les 10 s et à la
  // fermeture). Null = lecture habituelle.
  final void Function(int seconds)? onPositionSave;
  const PlayerScreen({
    super.key,
    required this.streamUrl,
    required this.title,
    this.localPath,
    this.filePath,
    this.startAt = 0,
    this.durationHint = 0,
    this.startAudio,
    this.startQuality,
    this.handoff,
    this.isSeries = false,
    this.episodes,
    this.episodeIndex = 0,
    this.seriesName,
    this.seriesDetail,
    this.showKey,
    this.tmdbId = 0,
    this.channelName = '',
    this.isLiveStream = false,
    this.liveChannelId = '',
    this.adoptController,
    this.adoptRemux,
    this.playbackSessionId,
    this.failureMessage,
    this.isPrivate = false,
    this.videoRoom,
    this.onPositionSave,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

/// Luminosité de la FENÊTRE et volume SYSTÈME (média) via le canal natif `cinevault/pip`
/// (MainActivity.kt : getBrightness / setBrightness / getVolume / setVolume), pour les
/// glissements verticaux du lecteur (PUI-13). null = indisponible (ancien APK natif) → le
/// lecteur garde son voile logiciel et le volume du lecteur. Valeurs 0 → 1 ;
/// setBrightness(-1) rend la luminosité du système.
abstract final class _NativeAv {
  static const MethodChannel _ch = MethodChannel('cinevault/pip');

  static Future<double?> _get(String method) async {
    try {
      final v = await _ch.invokeMethod<num>(method);
      return v?.toDouble();
    } catch (_) {
      return null;
    }
  }

  static Future<double?> brightness() => _get('getBrightness');
  static Future<double?> volume() => _get('getVolume');

  static Future<void> setBrightness(double v) async {
    try {
      await _ch.invokeMethod<void>('setBrightness', {'value': v});
    } catch (_) {}
  }

  static Future<void> setVolume(double v) async {
    try {
      await _ch.invokeMethod<void>('setVolume', {'value': v});
    } catch (_) {}
  }
}

class _Cue {
  final int startMs, endMs;
  final String text;
  _Cue(this.startMs, this.endMs, this.text);
}

enum _Fit { normal, zoom, stretch }

typedef _StreamSelection = ({String? file, String quality, int? audio});

class _PlayerScreenState extends State<PlayerScreen> with WidgetsBindingObserver {
  VideoPlayerController? _video;
  String? _error;
  Timer? _saveTimer, _hideTimer, _toastTimer;
  bool _controls = true, _reloading = false, _advancing = false;
  // SECOURS lecture : 0 = normal, 1 = mode COMPATIBLE (serveur ré-encode H.264 baseline +
  // AAC). Si la lecture normale plante, on bascule automatiquement en compatible (infaillible).
  int _fallbackLevel = 0;
  bool _recovering = false;
  bool _hlsOff = false;   // le HLS a échoué → repli sur l'ancien flux ffmpeg (non-seekable)
  (_StreamSelection, StreamCheck)? _checkedStream;
  bool _adoptedRemux = false;
  // ── VRAIE 4K ──────────────────────────────────────────────────────────────
  // Définition de la SOURCE (sonde C2, 0 = inconnue) : avec les capacités RÉELLES de
  // l'appareil (VideoCaps), elle décide si on demande la 4K ou d'emblée la 1080p, et si
  // l'image passe par la sortie vidéo directe sur TV.
  int _srcW = 0, _srcH = 0;
  bool _srcHdr = false;
  // 1080p imposée par l'APPAREIL (aucun décodeur matériel 4K) → pastille explicite.
  bool _capByDevice = false;
  // Sortie vidéo DIRECTE (SurfaceView, « Vraie 4K sur la TV ») : sur une TV 4K, l'interface
  // est dessinée en 1080p — une vidéo rendue DANS l'interface (texture) y est donc réduite à
  // 1080p. La SurfaceView envoie l'image 4K (et le HDR) directement à l'écran.
  bool _surfacePref = true;   // réglage Paramètres › Lecture (cv_video_surface_4k)
  bool _surfaceOff = false;   // échec d'ouverture en sortie directe → texture jusqu'à la fin
  bool _onSurface = false;    // le contrôleur COURANT a été ouvert en sortie directe
  // Dernière (ré)ouverture du flux : le tampon du démarrage (segments 4K fabriqués à la
  // demande) ne doit pas faire croire à un réseau lent.
  DateTime _openedAt = DateTime.fromMillisecondsSinceEpoch(0);
  Api? _api;
  VideoRoomState? _videoRoom;
  Timer? _videoRoomTimer;
  Map<String, dynamic>? _videoRoomOutgoing;
  bool _videoRoomPolling = false, _videoRoomSending = false, _videoRoomApplying = false;
  bool _videoRoomConnected = true, _videoRoomReplacing = false;
  // État de l'app, capturé à l'ouverture : TOUTES les sauvegardes de position passent par
  // AppState.saveProgress (file d'attente hors-ligne, « Reprendre » optimiste, et
  // afterPlayback() qui attend vraiment la dernière écriture) — y compris depuis dispose().
  late final AppState _app;
  // Arbitrage multi-appareils (R13) : UNE session par instance de lecteur, envoyée avec
  // `playing` à chaque sauvegarde — le serveur refuse qu'une session EN PAUSE écrase la
  // position d'une autre session (autre appareil) qui lit encore.
  late final String _sessionId = widget.playbackSessionId ?? Api.newPlaybackSessionId();
  // Lecture d'un fichier TÉLÉCHARGÉ : clé de sa progression locale (OfflineProgress) →
  // la position est gardée sur le téléphone ET poussée au serveur au retour en ligne
  // (R16 / APK-SEC-04). null en streaming.
  String? _offlineKey;
  int _base = 0;
  // Fraction de seconde du VRAI départ d'un flux remux (X-Stream-Start, contrat C3) : ffmpeg
  // en copie démarre à la keyframe, pas au `t` demandé. Sert à la précision des sous-titres.
  double _baseFracMs = 0;
  int _realDuration = 0; // durée absolue (ffprobe) — fiable même en remux fMP4
  int _durHint = 0;      // repli immédiat (runtime TMDB) avant que ffprobe réponde
  // Position RELATIVE (ms) dans le flux courant. ExoPlayer ne fait PAS avancer
  // position.inMilliseconds sur les flux remux fMP4 (chunked, sans durée) → on
  // l'estime à l'horloge murale quand le contrôleur est figé, et on se cale dessus
  // quand il avance (cas direct/local). Position absolue = _base + _relMs.
  double _relMs = 0;
  int _lastCtrlMs = 0;
  DateTime _relWall = DateTime.now(); // horloge du dernier avancement de _relMs
  // Un seek/rechargement VOLONTAIRE fait forcément reculer le contrôleur : on ignore la
  // détection de « flux reparti à zéro » pendant les deux ticks qui suivent.
  int _ignoreBackTicks = 0;
  int _lastSavedPos = 0;        // dernière position envoyée au serveur
  bool _seekedByUser = false;   // un recul DEMANDÉ a le droit d'être sauvegardé
  // ── REPÈRE DE POSITION (anti « ça repart au début ») ───────────────────────
  // Dernière position ABSOLUE connue et fiable (s). Un flux remux est un fMP4 « live » :
  // mettre l'app en arrière-plan, la fenêtre flottante, une coupure réseau ou une erreur
  // de décodage TUENT le contrôleur natif — `_video.value` redevient alors non initialisé
  // et `_base + _relMs` s'effondrait sur `_base` (= 0 pour un film lancé depuis le début),
  // d'où le « pause / retour dans l'app → retour au générique ». Ce repère survit à tout :
  // sauvegarde, reprise, secours et rechargement partent de LUI.
  int _anchor = 0;
  bool _paused = false;       // pause VOLONTAIRE (≠ flux qui meurt tout seul)
  // REPRISES SILENCIEUSES : une erreur de flux (connexion endormie pendant une pause, flux
  // relancé par le lecteur, serveur momentanément occupé) est d'abord réparée en RECRÉANT le
  // même flux au repère, sans rien afficher, jusqu'à 3 fois. L'écran « Réessayer / mode
  // compatible » et les secours qui dégradent la qualité ne viennent qu'après.
  int _silentRetries = 0;
  DateTime _silentRetryAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _silentRetryPending = false;
  static const int _maxSilentRetries = 3;
  bool _awaitingHandoff = false;
  bool _handoffTracksReady = false;
  bool _bgHandled = false;    // on a traité un passage en arrière-plan (reprise à faire)
  bool _checkingBackground = false;
  bool _wasPlayingBg = false; // la lecture tournait au moment de quitter l'app
  bool _restoring = false;    // restauration en cours (anti-double rechargement)
  Timer? _posTimer;
  Timer? _seekDebounce;       // recharge remux débouncée (sauts répétés / drag)
  Timer? _resumeGuard;        // garde-fou : reload seulement si la reprise native n'a pas pris
  // Qualité réseau : bascule auto 1080p→720p si ça rame (moins de bande passante).
  String _quality = 'native'; // 'native'(auto) | 'original' | '1080p' | '720p' | '480p'
  NetworkPlaybackQuality? _networkQuality;
  List<dynamic> _qualityTracks = []; // qualités dispo (selon résolution source)
  bool _prevBuffering = false;
  int _bufferCount = 0;
  DateTime? _bufferWindowStart;
  double? _dragValue;
  _Fit _fit = _Fit.normal;
  // Zoom & pan (pincer pour couper les bandes noires, déplacer, double-tap = reset)
  double _scale = 1.0;
  Offset _offset = Offset.zero;
  double _baseScale = 1.0;
  Offset _baseOffset = Offset.zero;
  double _swipeAccum = 0;
  String? _toast; // pile glass éphémère (affichage/audio/sous-titres)
  bool _subLoading = false;
  // Double-tap pour avancer/reculer (style YouTube), avec retour visuel.
  int _seekRipple = 0;        // secondes cumulées (+/-) affichées
  bool _rippleRight = true;   // côté de l'animation
  int _rippleBase = 0;        // position de départ du cumul
  Timer? _rippleTimer;        // commit du seek après la rafale de taps
  int _panelSeason = -1;      // saison affichée dans le panneau épisodes

  // ── INTERFACE (screens/player/) ─────────────────────────────────────────────
  // Cadence de la position (4 Hz) : SEULS la barre, les temps et les calques qui suivent
  // la position (sous-titres, Passer, suivant, fin) s'y abonnent — plus aucun setState
  // global à chaque tick (PUI-14 : tout l'arbre était reconstruit 4 fois par seconde).
  final ValueNotifier<int> _tick = ValueNotifier<int>(0);
  int _lastSig = -1;                // lecture/tampon/prêt/erreur : un setState seulement s'ils changent
  DateTime? _bufferingSince;        // tampon depuis… (« Connexion lente » après 5 s)
  double _speed = 1.0;              // vitesse de lecture (0,5 → 1,5)
  double _volume = 1.0;             // volume du lecteur (glissement vertical à droite)
  double _dim = 0.0;                // luminosité logicielle (glissement vertical à gauche)
  // Natif (PUI-13) : luminosité de la fenêtre et volume SYSTÈME, 0 → 1 ; null = pas de
  // méthode native → repli sur le voile logiciel (_dim) et le volume du lecteur (_volume).
  double? _sysBright, _sysVol;
  double _sentBright = -2, _sentVol = -2;   // dernières valeurs envoyées (anti-rafale)
  bool _brightTouched = false;              // luminosité forcée → rendue au système en sortant
  int _gaugeKind = 0;               // jauge affichée (luminosité / volume), 0 = aucune
  Timer? _gaugeTimer;
  bool _locked = false;             // écran verrouillé (cadenas, appui long 1 s)
  bool _autoLowered = false;        // qualité baissée AUTOMATIQUEMENT (réseau lent) → pastille
  bool _showRemaining = true;       // temps restant (sinon durée totale)
  DateTime? _pausedAt;              // pause depuis… (« Vous regardez ? » après 10 s)
  bool _stillWatching = false;
  bool _pauseWasShown = false;
  // Le toucher qui ferme « Vous regardez ? » n'agit pas en plus (fenêtre courte : un
  // toucher tombé sur un bouton ne doit pas « avaler » le suivant, bien plus tard).
  DateTime _swallowTapUntil = DateTime.fromMillisecondsSinceEpoch(0);
  String? _skipKey;                 // segment « Passer » affiché (effacement après 8 s)
  DateTime _skipShownAt = DateTime.now();
  bool _endWasVisible = false;      // écran de fin affiché (film / dernier épisode)
  bool _endScreenDismissed = false; // « Regarder le générique »
  bool _suggestionsAsked = false;
  List<Map<String, dynamic>> _suggestions = const [];
  IconData? _toastIcon;
  int _toastSeq = 0;
  String? _loadingImgKey;
  String _loadingImg = '';
  // Gestes : double-tap reconnu à la main (tap simple IMMÉDIAT, PUI-18) + glissements.
  DateTime? _lastTapAt;
  int _lastTapZone = 0;
  bool _controlsBeforeTap = true;
  Offset _dragStart = Offset.zero;
  int _dragMode = 0;
  final FocusNode _actionsFocus = FocusNode(debugLabel: 'rangée d\'actions');
  final Map<String, FocusNode> _actionNodes = {};
  // Lecture/Pause du centre : focalisé par OK quand les contrôles sont masqués (§7.4.8).
  final FocusNode _playFocus = FocusNode(debugLabel: 'lecture/pause');
  final FocusNode _settingsFocus = FocusNode(debugLabel: 'réglages de lecture');
  final FocusNode _infoFocus = FocusNode(debugLabel: 'informations du titre');
  final FocusNode _exitFocus = FocusNode(debugLabel: 'retour à la fiche');
  final FocusNode _rewindFocus = FocusNode(debugLabel: 'reculer de 10 secondes');
  final FocusNode _forwardFocus = FocusNode(debugLabel: 'avancer de 10 secondes');
  final FocusNode _restartFocus = FocusNode(debugLabel: 'recommencer');
  final FocusNode _pauseEpisodesFocus = FocusNode(debugLabel: 'épisodes en pause');
  final FocusNode _endFocus = FocusNode(debugLabel: 'écran de fin');

  /// setState utilisable depuis les fichiers d'interface (extensions).
  void _rebuild([VoidCallback? fn]) {
    if (!mounted) return;
    setState(fn ?? () {});
  }

  /// Notifie les widgets abonnés à la position (sans reconstruire tout le lecteur).
  void _bump() {
    if (mounted) _tick.value++;
  }

  // Fichier LOCAL (téléchargé) de l'épisode EN COURS, sinon null (flux réseau). Chaque
  // épisode résout le sien (Downloads.videoPathFor) : une série téléchargée enchaîne ses
  // épisodes en local, et bascule sur le flux pour ceux qui ne sont pas sur l'appareil.
  String? _localPath;
  bool get _isLocal => _localPath != null;

  // ── TÉLÉCOMMANDE / CLAVIER (Android TV, boîtiers, clavier) ──────────────────
  // Le lecteur entier est un nœud de focus : quand les contrôles sont masqués, c'est LUI
  // qui reçoit les touches (OK = lecture/pause, ←/→ = ±10 s, ↑/↓ = afficher les contrôles).
  final FocusNode _rootFocus = FocusNode(debugLabel: 'lecteur');
  final FocusNode _scrubFocus = FocusNode(debugLabel: 'barre de lecture');
  final FocusNode _skipFocus = FocusNode(debugLabel: 'passer');
  final FocusNode _nextFocus = FocusNode(debugLabel: 'épisode suivant');
  final FocusNode _cancelFocus = FocusNode(debugLabel: 'annuler suivant');
  final FocusNode _retryFocus = FocusNode(debugLabel: 'réessayer');
  final FocusNode _sleepFocus = FocusNode(debugLabel: 'reprendre (veille)');
  // Dernière interaction au D-pad / clavier (≠ doigt) : Retour masque alors d'abord les
  // contrôles / la carte au lieu de quitter, et la carte « suivant » prend le focus.
  bool _keyMode = false;
  // Repérage à la télécommande : cible affichée (vignette + temps) AVANT de lancer le seek ;
  // le seek part au relâchement (~0,9 s sans appui) ou sur OK. Maintien = accélération.
  int? _keySeekTarget;
  Timer? _keySeekCommit;
  DateTime? _keySeekStart;
  DateTime _keySeekLast = DateTime.fromMillisecondsSinceEpoch(0);
  // Apparition / disparition des surcouches focalisables (focus donné au bon bouton).
  bool _skipWasShown = false, _cardWasShown = false, _errorWasShown = false, _sleepWasShown = false,
      _endShownFocus = false;
  String _errorCode = '';          // code discret de l'écran d'erreur (« Erreur 502 · disque »)
  int _epGen = 0;                  // anti-course : dernier changement d'épisode demandé
  int? _defaultAudio;              // piste audio jouée SANS choix explicite (null = inconnue)
  String? _resolvedShowKey;        // show_key retrouvée quand l'appelant ne l'a pas fournie
  // Route du lecteur (mémorisée au build) : une feuille (réglages, épisodes…) ouverte
  // par-dessus ne doit jamais se faire voler le focus par les minuteries du lecteur.
  ModalRoute<dynamic>? _route;
  bool get _isTopRoute => _route?.isCurrent ?? false;

  // Média courant (change quand on passe d'un épisode à l'autre)
  String? _curFile;
  late String _curTitle;
  late int _epIndex;

  // Aperçu de frame au seek : on PRÉCHARGE les vignettes en fond (plus de spinner).
  int _frameStep = 5;            // intervalle des aperçus (= pas du prefetch)
  String? _lastFramePreviewUrl;  // dernière vignette affichée (fallback anti-spinner)

  List<dynamic> _audio = [];
  int? _audioIdx;
  List<dynamic> _subs = [];
  int _subSel = -1;
  // off | smart (défaut : seulement si l'audio n'est pas en français) | always
  String _autoMode = 'off';   // « Jamais » par défaut (30 sept)
  List<Map<String, dynamic>> _chapters = []; // chapitres (MKV) cliquables
  bool _pipSupported = false; // Picture-in-Picture dispo (Android O+)
  bool _lastPlaying = false;   // dernier état lecture poussé au PiP auto
  bool _detached = false;      // le contrôleur a été confié au mini-lecteur (ne pas le disposer)
  List<_Cue> _cues = [];
  // Sous-titres PRÉCHARGÉS (index → cues) pour un affichage instantané, sans attente.
  final Map<int, List<_Cue>> _subCache = {};
  // Sous-titres GÉNÉRÉS PAR IA (contrat A1) en cours de génération sur le serveur :
  // secondes de film déjà traitées (X-Subtitle-Upto), -1 = rien en cours.
  double _aiSubUpto = -1;
  // TV EN DIRECT : sous-titres de la chaîne (player/player_live_subs.dart) + décalage
  // manuel (ms, retenu par chaîne).
  LiveSubtitles? _liveSubs;
  int _liveSubOffset = 0;
  // Personnalisation des sous-titres (persistée en local).
  double _subFontSize = 19; // 14 petit · 19 moyen · 25 grand · 32 très grand
  // Apparence (couleur, contour, fond…) + sous-titres DYNAMIQUES (player_subtitles.dart).
  SubStyle _subStyle = const SubStyle();
  int _subVOffset = 0;      // décalage vertical en px (+ = plus haut)
  int _subHAlign = 0;       // -1 gauche · 0 centre · 1 droite
  // Segments récap / intro / générique (boutons « Passer le récap / l'intro / le générique »).
  int _introStart = 0, _introEnd = 0, _creditsEnd = 0;
  int _recapStart = 0, _recapEnd = 0; // « Précédemment dans… »
  // Alerte scène post-générique (films connus).
  bool _hasPostCredit = false;
  int _postCreditCount = 0;
  bool _pcDuring = false;   // scène PENDANT le générique (mi-générique)
  bool _pcAfter  = true;    // scène APRÈS le générique
  bool _pcDismissed = false;
  // Détection d'endormissement (accéléromètre, intelligent, en soirée).
  StreamSubscription? _accelSub;
  Timer? _sleepCheckTimer;
  DateTime _lastMove = DateTime.now();
  double _lastAccelMag = 0;
  bool _sleepPrompted = false;
  bool _sleepDetectOn = true;   // pref cv_sleep_detect
  int _sleepHour = 23;          // déclenche à partir de cette heure
  // Générique de fin + autoplay épisode suivant
  int _creditsStart = 0;        // seconde de début du générique (0 = inconnu → repli)
  bool _autoAdvCancelled = false; // l'utilisateur a annulé l'enchaînement auto
  bool _autoAdvArmed = false;   // l'overlay est apparu → countdown lancé
  bool _endSaved = false;       // sauvegarde « fin atteinte » déjà envoyée (marque « vu »)
  static const int _autoAdvSecs = 10; // on enchaîne 10 s après le début du générique
  // Temps RESTANT du compte à rebours (ms). Il ne s'écoule que pendant la lecture effective :
  // FIGÉ en pause, pendant un seek / rechargement et pendant le tampon (contrat C5, EP-03).
  // (Avant : une échéance à l'horloge murale → l'épisode suivant partait même en pause.)
  int _autoAdvLeftMs = _autoAdvSecs * 1000;
  bool _endCardClosed = false;  // carte de FIN (après « Annuler ») fermée par l'utilisateur
  // Minuteur de veille (comme le web) : null | 'episode' | '15'/'30'/'45'/'60' (minutes)
  String? _sleepMode;
  DateTime? _sleepEnd;          // échéance pour les minuteurs en durée

  // Contexte série (mutable : peut être chargé après coup via showKey lors d'une reprise).
  List<Episode> _episodes = const [];
  SeriesDetail? _seriesDetail;
  String _seriesName = '';
  List<Episode> get _eps => _episodes;
  // Navigation entre épisodes — y compris pour une série TÉLÉCHARGÉE : _playEpisode
  // résout le fichier local de CHAQUE épisode (sinon le flux), il ne relit plus jamais le
  // fichier du premier (DEMANDE I5B).
  bool get _hasEps => _eps.length > 1;
  bool get _isChannel => widget.channelName.isNotEmpty; // CANAL TV : flux continu de films

  // Clé de série EFFECTIVE (mémoire des pistes, « Envoyer sur un écran », mini-lecteur).
  String get _showKey {
    final k = widget.showKey ?? '';
    return k.isNotEmpty ? k : (_resolvedShowKey ?? '');
  }

  // L'appelant n'a pas fourni la show_key (ex. ancienne fiche série) : on la retrouve dans
  // ce que l'app a déjà chargé — par id TMDB de la série, par nom, ou via « Reprendre ».
  String? _findShowKey() {
    if (!widget.isSeries || _isChannel) return null;
    try {
      final app = context.read<AppState>();
      final tid = _seriesDetail?.tmdbId ?? 0;
      if (tid > 0) {
        for (final s in app.series) {
          if (s.tmdbId == tid && s.showKey.isNotEmpty) return s.showKey;
        }
      }
      final nm = _seriesName.toLowerCase().trim();
      if (nm.isNotEmpty) {
        for (final s in app.series) {
          if (s.name.toLowerCase().trim() == nm && s.showKey.isNotEmpty) return s.showKey;
        }
      }
      final files = <String>{..._episodes.map((e) => e.filePath), if (widget.filePath != null) widget.filePath!};
      for (final ip in app.inProgress) {
        if (ip.showKey.isNotEmpty && files.contains(ip.filePath)) return ip.showKey;
      }
    } catch (_) {}
    return null;
  }

  _StreamSelection get _streamSelection => (file: _curFile, quality: _quality, audio: _audioIdx);

  StreamCheck? get _streamDecision {
    final checked = _checkedStream;
    return checked != null && checked.$1 == _streamSelection ? checked.$2 : null;
  }

  bool get _keepVideo => !_isLocal && !_isChannel && !widget.isLiveStream && _fallbackLevel == 0 &&
      _streamDecision?.copiesVideo == true;

  bool get _keepSourceQuality => _keepVideo ||
      (_curFile != null && !_isLocal && !_isChannel && !widget.isLiveStream &&
          _fallbackLevel == 0 && VideoCaps.playbackQuality(_quality) == 'original');

  // Le serveur doit préparer le flux (remux ou vraie conversion) au lieu de servir le fichier brut.
  bool get _needsTranscode {
    if (_curFile == null) return false;
    if (_adoptedRemux) return true;
    final sd = _streamDecision?.direct;
    if (sd != null) return !sd;
    if (_audioIdx != null || _quality != 'native') return true;
    // Ancien serveur (pas de /api/stream/check) : déduction historique par l'extension.
    final fp = _curFile!.toLowerCase();
    const direct = ['.mp4', '.m4v', '.webm', '.ogg'];
    return !direct.any(fp.endsWith);
  }

  // HLS façon Plex : le contenu transcodé est servi en playlist VOD segmentée (/api/hls)
  // → seek/pause NATIFS (ExoPlayer), fini le rechargement du flux à chaque action. On
  // n'active PAS pour : fichier local, canal/live (déjà leur propre flux), mode compatible
  // de secours, ou si le HLS a déjà échoué (_hlsOff → repli sur l'ancien flux ffmpeg).
  bool get _useHls {
    if (_isLocal) return false;
    if (_isChannel || widget.isLiveStream) return false;
    if (_fallbackLevel >= 1 || _hlsOff || _keepSourceQuality) return false;
    return _needsTranscode;
  }

  bool get _remux {
    if (_isLocal) return false;
    if (_curFile == null) return false;
    if (_useHls) return false;          // HLS = seekable nativement (seek/pause sans reload)
    // Mode compatible = le serveur transcode (flux fMP4 non-seekable) même pour un .mp4.
    if (_fallbackLevel >= 1) return true;
    // Sans HLS (repli), le flux ffmpeg reste non-seekable → on traite comme remux.
    return _needsTranscode;
  }

  int get _absPos {
    final v = _video;
    // Contrôleur mort/pas encore prêt : on rend le REPÈRE (jamais `_base` seul, qui
    // renverrait au début du film après une mise en arrière-plan ou une erreur).
    if (v == null || !v.value.isInitialized) return _anchor > _base ? _anchor : _base;
    return _base + ((_baseFracMs + _relMs) / 1000).floor();
  }

  // Position absolue en MILLISECONDES (précise) — pour la synchro des sous-titres.
  int get _absMs => _base * 1000 + (_baseFracMs + _relMs).round();

  // Met à jour le repère anti-retour-au-début (appelé dès qu'on connaît une position sûre).
  void _mark() => _anchor = _base + ((_baseFracMs + _relMs) / 1000).floor();

  // Cale _relMs sur une position relative connue (après un seek) sans laisser le
  // prochain tick l'écraser avec un contrôleur figé.
  void _setRel(double ms) {
    _relMs = ms < 0 ? 0 : ms;
    _relWall = DateTime.now();
    final v = _video;
    _lastCtrlMs = (v != null && v.value.isInitialized) ? v.value.position.inMilliseconds : 0;
    // Le seek n'est peut-être pas encore appliqué : la position lue ci-dessus peut être
    // l'ANCIENNE. On neutralise donc la détection de recul le temps qu'elle se cale.
    _ignoreBackTicks = 3;
    _mark();
  }

  // Rattrape _relMs à l'horloge réelle (avant une action déclenchée alors que le timer
  // peut être gelé — typiquement les boutons de la fenêtre PiP).
  void _syncRel() {
    final v = _video;
    if (v == null || !v.value.isInitialized) return;
    if (v.value.isPlaying && !v.value.isBuffering) {
      final ctrlMs = v.value.position.inMilliseconds;
      if (!(ctrlMs > _lastCtrlMs + 60)) {
        // (horloge murale × vitesse de lecture : un flux figé lu en 1,5× avance 1,5× plus vite)
        _relMs += DateTime.now().difference(_relWall).inMilliseconds * _speed;
      }
      _lastCtrlMs = ctrlMs;
    }
    _relWall = DateTime.now();
    _mark();
  }

  // Avance la position : suit le contrôleur s'il bouge (direct/local), sinon
  // horloge murale (remux figé). Appelé toutes les ~250 ms.
  void _tickPos() {
    final v = _video;
    if (!mounted || v == null || !v.value.isInitialized || _reloading) return;
    // Direct en pause : le retard « −mm:ss » grandit même si la position ne bouge pas.
    if (_livePauseStart != null) _bump();
    // Seek remux en attente : on fige la position sur la cible (pas de dérive).
    if (_seekDebounce?.isActive ?? false) { _bump(); return; }
    final ctrlMs = v.value.position.inMilliseconds;
    final now = DateTime.now();
    // Temps écoulé depuis le tick précédent (borné : un timer gelé en PiP ne doit pas faire
    // sauter d'un coup le compte à rebours de l'épisode suivant).
    final dtMs = now.difference(_relWall).inMilliseconds.clamp(0, 1000);
    // TÉLÉCOMMANDE : le focus doit TOUJOURS rester dans le lecteur quand il est au premier
    // plan (un bouton retiré de l'écran le lâche) — sinon les touches suivantes se perdent.
    if (!_rootFocus.hasFocus && _isTopRoute) {
      _requestFocusSafe(_defaultFocusTarget());
    }

    // ── LE FLUX EST REPARTI À ZÉRO TOUT SEUL ──────────────────────────────
    // Un flux transcodé meurt quand on met en pause (le ffmpeg du serveur s'arrête faute
    // de lecteur). ExoPlayer voit alors une FIN de flux et, à la reprise, rejoue le fMP4
    // DEPUIS SON DÉBUT — c'est le « ça recommence au lieu de reprendre ». Pire : le
    // contrôleur étant revenu à 0, la règle « il avance, on lui fait confiance » juste
    // en dessous écrasait _relMs deux ticks plus tard → la position SAUVEGARDÉE tombait
    // à zéro, et « Reprendre la lecture » renvoyait au tout début du film.
    // Un recul BRUTAL du contrôleur n'est jamais une lecture normale : on refuse de le
    // suivre, et on se replace pile au repère (_anchor, tenu à jour à chaque tick).
    // TV EN DIRECT : l'horloge des sous-titres suit la position d'ExoPlayer ; et là, un
    // recul est NORMAL (la fenêtre de direct glisse d'un segment) : jamais de « reprise ».
    _liveSubs?.onPlayerTick(
        controllerId: identityHashCode(v),
        positionMs: ctrlMs,
        durationMs: v.value.duration.inMilliseconds,
        playing: v.value.isPlaying && !v.value.isBuffering);
    if (_ignoreBackTicks > 0) {
      _ignoreBackTicks--;
    } else if (!widget.isLiveStream && ctrlMs < _lastCtrlMs - 1500) {
      _relWall = now;
      _lastCtrlMs = ctrlMs;
      final back = _anchor, tot = _total;
      // (pas au tout début, pas à la toute fin : là, c'est une vraie fin de lecture)
      if (back > 5 && (tot <= 0 || back < tot - 10) && !_reloading) {
        if (_remux) {
          _reloadAt(back, exact: true);        // flux non-seekable → on le recrée au bon endroit
        } else {
          v.seekTo(Duration(seconds: back));   // HLS / direct → seek natif
          _setRel(back * 1000.0);
        }
      }
      return;
    }

    if (v.value.isPlaying && !v.value.isBuffering) {
      if (ctrlMs > _lastCtrlMs + 60) {
        _relMs = ctrlMs.toDouble();      // le contrôleur avance → on lui fait confiance
      } else {
        // Contrôleur figé (remux « live ») → on avance à l'horloge RÉELLE. Robuste même
        // si le timer Dart est gelé (PiP/arrière-plan) : on rattrape le temps écoulé.
        // (× vitesse de lecture : en 1,5×, le film avance de 1,5 s par seconde réelle.)
        _relMs += now.difference(_relWall).inMilliseconds * _speed;
      }
    }
    _relWall = now;          // dernier point d'horloge (lecture OU pause)
    _lastCtrlMs = ctrlMs;
    _mark();                 // repère à jour → une reprise repart TOUJOURS d'ici
    _checkNetwork(v);
    // Minuteur de veille en durée : échéance atteinte → pause.
    if (_sleepEnd != null && DateTime.now().isAfter(_sleepEnd!)) {
      _sleepEnd = null; _sleepMode = null;
      _pauseVideo();
      _showToast(tr('Minuteur écoulé — lecture en pause'), icon: Icons.bedtime_rounded);
    }
    final tot = _total;
    // HUB : publie l'état de lecture (télécommande distante + « qui regarde quoi »).
    DeviceHub.instance.localVideo = {
      'kind': widget.isPrivate ? 'private' : (widget.isSeries ? 'episode' : 'movie'),
      if (!widget.isPrivate) 'session_id': _sessionId,
      'title': widget.isPrivate ? '' : _curTitle,
      'position': _absPos,
      'duration': tot,
      'playing': v.value.isPlaying,
    };
    final hasNext = _nextEp != null;
    // ÉPISODE SUIVANT (contrat C5, même règle que le web) : la carte apparaît au DÉBUT du
    // générique s'il est connu, sinon 25 s avant la fin, avec un compte à rebours de 10 s.
    final trigger = _creditsTrigger(tot);
    if (!_waitingForRoomHost && !_advancing && !_autoAdvCancelled && hasNext && !_autoAdvArmed &&
        trigger > 0 && _absPos >= trigger) {
      _autoAdvArmed = true;
      _autoAdvLeftMs = _autoAdvSecs * 1000;
    }
    // Le compte à rebours ne s'écoule QUE pendant la lecture effective : figé en pause,
    // pendant le tampon, et pendant un seek / rechargement (retours anticipés plus haut) —
    // y compris pendant qu'on GLISSE la barre ou qu'on repère à la télécommande (le seek
    // n'est pas encore parti, mais l'utilisateur est en train de chercher un moment).
    // (rafale de double-taps ±10 s comprise : le seek ne part qu'à la fin de la rafale.)
    if (_autoAdvArmed && !_autoAdvCancelled && v.value.isPlaying && !v.value.isBuffering &&
        _dragValue == null && _keySeekTarget == null && _seekRipple == 0) {
      _autoAdvLeftMs -= dtMs;
    }
    // Enchaînement : à la fin du countdown du générique, OU à la toute fin de l'épisode.
    final reachedEnd = tot > 0 && _absPos >= tot - 2;
    // FIN atteinte → on force une sauvegarde « terminé » pour que le film / dernier épisode
    // soit marqué « vu » (crochet), même sans enchaînement automatique.
    if (reachedEnd && !_endSaved) { _endSaved = true; _saveProgress(finished: true); _publishVideoRoom(playing: false); }
    // GARDE ANTI-COUPURE : s'il reste une scène après le générique, on n'enchaîne
    // JAMAIS tout seul — la carte « épisode suivant » reste affichée, c'est
    // l'utilisateur qui décide. Sans ça, le countdown zappe en pleine scène cachée.
    final countdownDone = _autoAdvArmed && !_autoAdvCancelled && !_hasPostCredits && _autoAdvLeftMs <= 0;
    if (!_waitingForRoomHost && !_advancing && (reachedEnd || countdownDone)) {
      if (_sleepMode == 'episode') {
        _advancing = true; _sleepMode = null;
        _pauseVideo();
        _showToast(tr("Fin de l'épisode — lecture en pause"), icon: Icons.bedtime_rounded);
      } else if (hasNext && !_autoAdvCancelled) {
        // (« Annuler » = on regarde le générique ; en fin de fichier, une carte de FIN
        //  sans compte à rebours propose l'épisode suivant — cf. _showEndCard.)
        _advancing = true; _playEpisode(_epIndex + 1); return;
      }
    }
    _onTickUi();
  }

  // Interface à la cadence de la position : ce qui CHANGE D'ÉTAT (« Vous regardez ? »,
  // écran de fin) déclenche un setState ponctuel ; le reste (barre, temps, sous-titres,
  // Passer, carte suivant) ne reconstruit que les widgets abonnés à _tick.
  void _onTickUi() {
    final now = DateTime.now();
    // « Passer » : horodatage d'apparition du segment (il s'efface au bout de 8 s).
    final seg = _skipSeg;
    final key = seg == null ? null : '${seg.$1}@${seg.$2}';
    if (key != _skipKey) { _skipKey = key; _skipShownAt = now; }
    // « Vous regardez ? » après 10 s de pause sans interaction (jamais en PiP).
    final pa = _pausedAt;
    final still = _paused && pa != null && now.difference(pa) >= CvMotion.stillWatching &&
        !_pauseSceneVisible &&
        _error == null && !_sleepPrompted && _ready && !Pip.isActive && !_locked &&
        _isTopRoute && _dragValue == null && _keySeekTarget == null;
    final end = _endScreenVisible;
    if (end && !_suggestionsAsked) _loadSuggestions();
    if (still != _stillWatching || end != _endWasVisible) {
      setState(() { _stillWatching = still; _endWasVisible = end; });
    }
    _syncOverlayFocus();
    _bump();
  }

  // Réseau lent (bufferings répétés) → on descend d'UN cran de qualité.
  // Avant, le moindre ralentissement faisait chuter directement en 720p : sur une source
  // 4K, l'image devenait franchement pixelisée alors qu'un simple passage en 1080p aurait
  // suffi — et comme le message passait inaperçu, ça ressemblait à « la 4K est moche ».
  // Palier par palier : 4K/auto → 1080p → 720p, et jamais en dessous. Une qualité choisie
  // à la main (« Originale », « 1080p »… ) n'est jamais dégradée sans le dire.
  void _checkNetwork(VideoPlayerController v) {
    if (_isLocal || _reloading || _keepSourceQuality) return;
    final next = _quality == 'native' ? '1080p' : (_quality == '1080p' ? '720p' : null);
    if (next == null) return;              // déjà au plancher, ou qualité imposée
    final buffering = v.value.isBuffering;
    // Les 12 s qui suivent une (ré)ouverture ne comptent pas : le démarrage d'une 4K (1ers
    // segments fabriqués à la demande) remplit le tampon par à-coups, sans que le réseau y
    // soit pour rien — sinon la vraie 4K retombait en 1080p à chaque lancement.
    final settling = DateTime.now().difference(_openedAt).inSeconds < 12;
    if (buffering && !_prevBuffering && v.value.isPlaying && !settling) {
      final now = DateTime.now();
      if (_bufferWindowStart == null || now.difference(_bufferWindowStart!).inSeconds > 30) {
        _bufferWindowStart = now; _bufferCount = 1;
      } else {
        _bufferCount++;
      }
      if (_bufferCount >= 3) {
        _quality = next;
        _autoLowered = true;   // pastille « Réseau lent · 1080p » tant qu'on reste dégradé
        _bufferCount = 0;
        _bufferWindowStart = null;
        _showToast(tr('Réseau lent — qualité {q}', {'q': next}), icon: Icons.signal_cellular_alt_rounded);
        _reloadAt(_absPos);
      }
    }
    _prevBuffering = buffering;
  }

  // Instant (s) où la carte « épisode suivant » apparaît — contrat C5, IDENTIQUE au web :
  // début du générique s'il est détecté, sinon 25 s avant la fin. 0 = pas de carte.
  int _creditsTrigger(int tot) {
    if (tot <= 0) return 0;
    if (_creditsStart > 0 && _creditsStart < tot) return _creditsStart;
    return tot > 60 ? tot - 25 : 0;
  }

  // Y a-t-il une SCÈNE APRÈS LE GÉNÉRIQUE dans cet épisode ?
  // (générique détecté qui se termine avant la fin du fichier → ce qui reste est
  //  du contenu : Rick and Morty, Marvel, anime… en ont systématiquement).
  bool get _hasPostCredits {
    final tot = _total;
    if (tot <= 0 || _creditsEnd <= _creditsStart || _creditsStart <= 0) return false;
    return (tot - _creditsEnd) >= 15;
  }

  // Épisode suivant (pour l'overlay d'enchaînement), ou null.
  Episode? get _nextEp =>
      (_hasEps && _epIndex >= 0 && _epIndex < _eps.length - 1) ? _eps[_epIndex + 1] : null;

  // Affiche l'overlay « épisode suivant » quand le countdown est armé.
  bool get _showAutoAdv => _autoAdvArmed && !_autoAdvCancelled && !_advancing && _nextEp != null;

  // Carte de FIN : l'utilisateur a annulé l'enchaînement (il voulait voir le générique) et
  // le fichier est fini → on propose l'épisode suivant SANS compte à rebours, plutôt que de
  // laisser une image figée sans issue (EP-10).
  bool get _showEndCard {
    final tot = _total;
    return _autoAdvCancelled && !_endCardClosed && !_advancing && _nextEp != null &&
        tot > 0 && _absPos >= tot - 2;
  }

  bool get _ready => _video?.value.isInitialized ?? false;
  bool get _cardVisible => _ready && (_showAutoAdv || _showEndCard);
  // « Passer » : visible tant que les contrôles sont affichés ; contrôles masqués, il
  // s'efface au bout de 8 s et reste disponible dans la rangée d'actions (§6.19).
  bool get _skipVisible => _ready && !_cardVisible && !_endWasVisible && !_locked && _skipSeg != null &&
      (_controls || _skipKey == null ||
          DateTime.now().difference(_skipShownAt) < CvMotion.skipHide);

  // Segment intro/générique en cours → (libellé, seconde de fin, seconde de début) pour le
  // bouton « Passer » (le début sert à la barre qui se vide).
  // Le générique est laissé à la carte « épisode suivant » quand elle est affichée (séries).
  (String, int, int)? get _skipSeg {
    final p = _absPos;
    // « Précédemment dans… » d'abord (il se déroule avant/après le générique de début).
    if (_recapEnd > _recapStart && p >= _recapStart && p < _recapEnd - 1) {
      return (tr('Passer le récap'), _recapEnd, _recapStart);
    }
    if (_introEnd > _introStart && p >= _introStart && p < _introEnd - 1) {
      return (tr("Passer l'intro"), _introEnd, _introStart);
    }
    if (_creditsStart > 0 && _creditsEnd > _creditsStart && !_showAutoAdv &&
        p >= _creditsStart && p < _creditsEnd - 1) {
      return (tr('Passer le générique'), _creditsEnd, _creditsStart);
    }
    return null;
  }

  int get _total {
    // Priorité : durée ffprobe (absolue, fiable) > repli runtime TMDB > lecteur natif.
    // Le lecteur natif ne connaît PAS la durée des flux remux fMP4 (elle « grandit »
    // au fil du buffering) → sans repli la barre saute dans tous les sens.
    if (_realDuration > 0) return _realDuration;
    if (_durHint > 0) return _durHint;
    final v = _video;
    if (v == null || !v.value.isInitialized) return 0;
    final d = v.value.duration.inSeconds;
    return d > 0 ? _base + d : 0;
  }

  // Répliques ACTIVES (plusieurs à la fois possibles : deux personnages, chanson + dialogue),
  // trouvées par recherche DICHOTOMIQUE dans les cues triées (plus de parcours complet à
  // chaque image — PUI-15).
  String get _curCue {
    // TV EN DIRECT : répliques de la chaîne, calées sur la fenêtre de direct.
    final live = _liveSubs;
    if (live != null) return live.textNow();
    final cues = _cues;
    if (cues.isEmpty) return '';
    final ms = _absMs; // précis (ms) → plus de sous-titres saccadés/à la seconde
    var lo = 0, hi = cues.length - 1, idx = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (cues[mid].startMs <= ms) {
        idx = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (idx < 0) return '';
    final active = <String>[];
    for (var j = idx; j >= 0 && j > idx - 12; j--) {
      if (ms <= cues[j].endMs) active.add(cues[j].text);
    }
    return active.reversed.join('\n');
  }

  // Piste courante écrite « tout en majuscules » (garde-fou calculé à son chargement).
  bool get _subsAllCaps => _liveSubs?.allCaps ?? (_capsTracks[_cues] ?? false);

  @override
  void initState() {
    super.initState();
    _app = context.read<AppState>();
    _api = _app.api;
    _videoRoom = widget.videoRoom;
    if (_videoRoom != null) {
      _paused = !_videoRoom!.playing;
      _speed = _videoRoom!.rate;
      _startVideoRoomPolling();
    }
    _curFile = widget.filePath;
    _audioIdx = widget.startAudio;
    _quality = widget.startQuality ?? 'native';
    final handoff = widget.handoff;
    if (handoff != null) {
      _paused = true;
      _awaitingHandoff = true;
      _handoffTracksReady = handoff.subtitle == null && handoff.audio == null;
      unawaited(_awaitHandoff(handoff));
    }
    final lp = widget.localPath ?? '';
    _localPath = lp.isEmpty ? null : lp;
    Pip.listen();   // l'état « fenêtre flottante » doit être suivi dès l'ouverture
    if (lp.isNotEmpty) {
      final fp = widget.filePath ?? '';
      _offlineKey = Downloads.instance?.itemForLocalPath(lp)?.progressKey ??
          (fp.isNotEmpty ? OfflineProgress.keyFor(filePath: fp) : null);
    }
    _curTitle = widget.title;
    _epIndex = widget.episodeIndex;
    _durHint = widget.durationHint;
    _episodes = widget.episodes ?? const [];
    _seriesDetail = widget.seriesDetail;
    _seriesName = widget.seriesName ?? '';
    // ADOPTION d'un flux remux (le lecteur d'origine était en repli ffmpeg non seekable) :
    // on garde CE mode, sinon les seeks suivants seraient tentés nativement sur un flux
    // qui ne le permet pas.
    if (widget.adoptController != null && widget.adoptRemux == true && !_remux) {
      _hlsOff = true;
      _adoptedRemux = true;
    }
    _base = (widget.adoptRemux ?? _remux) ? widget.startAt : 0;
    _anchor = widget.startAt;   // reprise : le repère démarre là où on s'était arrêté
    // Garde-fou de _saveProgress : si le flux repart tout seul au début, on n'écrase pas
    // la position de reprise qu'on vient justement de relire.
    _lastSavedPos = widget.startAt;
    if ((widget.showKey ?? '').isEmpty) _resolvedShowKey = _findShowKey();
    // TV / boîtier sans écran tactile : on démarre en « mode télécommande ».
    _keyMode = DeviceProfile.isTv || !DeviceProfile.hasTouch;
    WidgetsBinding.instance.addObserver(this);
    // On ne peut pas regarder un film ET écouter de la musique en même temps (l'audio se
    // chevaucherait). Ouvrir le lecteur vidéo met donc la musique en pause.
    MusicController.instance.pauseMedia();
    // Un film minimisé qui jouait encore en fond doit s'arrêter quand on en ouvre un autre
    // (sinon deux pistes audio en même temps). L'agrandissement l'a déjà libéré → no-op.
    VideoService.instance.close();
    VideoService.enterFullscreen();   // bloque l'écran de veille aerial pendant la vidéo
    WakelockPlus.enable();
    SystemUiPolicy.immersive();   // barres système masquées (politique unique, apk-coque-17)
    // Hors-ligne : navigation OK mais lecture impossible (pas de réseau vers le NAS). Les
    // minuteries démarrent quand même : « Réessayer » doit pouvoir relancer la lecture.
    if (!_isLocal && _app.offline) {
      _error = tr("Tu es hors-ligne : le serveur CinéVault n'est pas joignable. Reconnecte-toi au réseau puis réessaie.");
      _errorCode = 'Hors-ligne';
    } else {
      // TV EN DIRECT « décodeur » : retour en arrière actif dès l'ouverture (le serveur
      // capte la chaîne ; sinon il retombe sur sa mémoire courte).
      if (_canBufferLive) { _liveDvr = true; _liveOpenedAt = DateTime.now(); }
      _init();
      _loadTracks();
    }
    if (widget.isLiveStream && widget.liveChannelId.isNotEmpty) {
      // Lecteur ouvert (même en pause) → le serveur garde la capture du direct.
      _liveHoldTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        if (_liveDvr && !_app.offline) _api?.liveTvHold(widget.liveChannelId);
      });
    }
    if (widget.onPositionSave != null) {
      _recSaveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
        final p = _absPos;
        if (p > 0 && !_detached) widget.onPositionSave!(p);
      });
    }
    // Reprise d'un épisode sans contexte fourni (ou d'un épisode TÉLÉCHARGÉ, que la fiche
    // passe seul) → on charge la série (panneau, saisons, épisode suivant). Hors-ligne,
    // l'appel échoue en silence et le lecteur garde l'épisode seul.
    if (_episodes.length <= 1 && _showKey.isNotEmpty && !_app.offline) _loadSeriesContext();
    // Fichier téléchargé compris : sa position est gardée sur le téléphone (reprise hors-ligne).
    if (_curFile != null || _offlineKey != null) {
      // 8 s : au pire on perd 8 s de progression si le téléphone est tué brutalement.
      _saveTimer = Timer.periodic(const Duration(seconds: 8), (_) => _saveProgress());
    }
    _posTimer = Timer.periodic(const Duration(milliseconds: 250), (_) => _tickPos());
    // HUB : une télécommande distante peut piloter ce lecteur (pause/seek/suivant…).
    DeviceHub.instance.remoteControl.addListener(_onRemote);
    _loadSubPrefs();
    // TV EN DIRECT : pistes de sous-titres de la chaîne (contrat L1), dès l'ouverture —
    // la playlist lue au même moment qu'ExoPlayer lit la sienne cale mieux l'horloge.
    if (widget.isLiveStream && widget.liveChannelId.isNotEmpty && !_app.offline) _initLiveSubs();
    // Jauges tactiles (PUI-13) : vraie luminosité / vrai volume si le natif les expose.
    if (!DeviceProfile.isTv && Platform.isAndroid) {
      _NativeAv.brightness().then((b) { if (mounted && b != null) _sysBright = b.clamp(0.0, 1.0); });
      _NativeAv.volume().then((v) { if (mounted && v != null) _sysVol = v.clamp(0.0, 1.0); });
    }
    Pip.isSupported().then((s) {
      if (!mounted) return;
      setState(() => _pipSupported = s);
      if (s) _syncAutoPip();   // quitter l'app en lecture → PiP auto (façon YouTube)
    });
    // Alerte scène post-générique (FILMS connus uniquement : la base ne référence que des
    // films, et un id TMDB de série peut tomber sur celui d'un film → fausse alerte).
    if (!widget.isSeries && !_isChannel && widget.tmdbId > 0 && _api != null) {
      _api!.postCredits(widget.tmdbId).then((d) {
        if (mounted && d['has_scene'] == true) {
          setState(() {
            _hasPostCredit   = true;
            _postCreditCount = (d['count'] as num?)?.toInt() ?? 1;
            // `during` = la scène est AU MILIEU du générique, pas à la fin
            // (ex : Avengers L'Ère d'Ultron n'a QUE ça — annoncer « après » ferait
            //  attendre pour rien jusqu'au bout du fichier).
            _pcDuring = d['during'] == true;
            _pcAfter  = d['after'] != false;
          });
        }
      });
    }
    _startSleepDetection();
    _armHide();
  }

  // Ratio réel de la vidéo (sinon 16:9) pour les fenêtres PiP.
  (int, int) _videoRatio() {
    final v = _video;
    if (v != null && v.value.isInitialized) {
      final sz = v.value.size;
      if (sz.width > 0 && sz.height > 0) return (sz.width.round(), sz.height.round());
    }
    return (16, 9);
  }

  // Passe en Picture-in-Picture avec le ratio réel de la vidéo (sinon 16:9).
  void _enterPip() {
    final (w, h) = _videoRatio();
    // La fenêtre flottante ne montre QUE la vidéo : on replie les contrôles et le toast
    // avant la bascule (sinon ils apparaissent un instant dans la petite fenêtre).
    _hideTimer?.cancel();
    _toastTimer?.cancel();
    if (mounted) setState(() { _controls = false; _toast = null; });
    Pip.onAction = _onPipAction;
    Pip.enter(width: w, height: h, playing: _video?.value.isPlaying ?? true);
  }

  // « Mode compatible » de l'écran d'erreur : on force le ré-encodage H.264 + AAC au repère.
  Future<void> _retryCompat() async {
    setState(() {
      _error = null; _errorCode = '';
      _fallbackLevel = 1; _recovering = false;
      if (_quality == 'original') _quality = '1080p';
    });
    _showToast(tr('Mode compatible'), icon: Icons.healing_rounded);
    await _reloadAt(_anchor);
    if (mounted && _audio.isEmpty && _subs.isEmpty) _loadTracks();
  }

  // PiP AUTOMATIQUE : indique au natif qu'on regarde un film → quitter l'app (Accueil)
  // bascule tout seul en fenêtre flottante. À rappeler quand l'état lecture change.
  void _syncAutoPip({bool enabled = true}) {
    if (!_pipSupported) return;
    final playing = _video?.value.isPlaying ?? false;
    final (w, h) = _videoRatio();
    Pip.onAction = _onPipAction;
    Pip.setAuto(enabled: enabled, playing: playing, width: w, height: h);
  }

  // Bouton pressé dans la fenêtre PiP (play/pause/±10 s).
  void _onPipAction(String action) {
    _syncRel(); // le timer Dart peut être gelé en PiP → on cale la position d'abord
    switch (action) {
      case 'play':
      case 'pause':
        _togglePlay();
        break;
      case 'fwd':
        _skip(10);
        break;
      case 'rwd':
        _skip(-10);
        break;
    }
    // Rafraîchit l'icône play/pause de la fenêtre PiP.
    Pip.update(playing: _video?.value.isPlaying ?? false);
  }

  String _urlAt(num t, {bool exact = false}) {
    if (_liveDvr) {
      final url = Uri.parse(widget.streamUrl);
      return url.replace(queryParameters: {...url.queryParameters, 'dvr': '1'}).toString();
    }
    if (_curFile != null && _curFile!.isNotEmpty && _api != null) {
      // HLS façon Plex : playlist VOD segmentée (seek/pause natifs). Le `t` est ignoré
      // (position gérée nativement par seekTo). Repli automatique si _hlsOff.
      if (_useHls) {
        return _api!.hlsUrl(_curFile!, audio: _audioIdx, quality: _quality, trace: _sessionId);
      }
      // SECOURS : la lecture normale a échoué. Souvent parce que la source est en 4K et
      // que le décodeur H.264 de l'appareil ne gère pas la 4K (beaucoup de téléphones et
      // de Chromecast ne décodent la 4K qu'en HEVC/VP9). Re-tenter en 4K ne sert donc à
      // rien → on PLAFONNE à 1080p H.264 (décodable partout) en plus du mode compatible.
      final q = (_fallbackLevel >= 1 && _quality == 'native') ? '1080p' : _quality;
      return _api!.streamUrl(_curFile!, t: t, audio: _audioIdx, quality: q,
          compat: _fallbackLevel >= 1, exact: exact, copyVideo: _keepVideo, trace: _sessionId);
    }
    return widget.streamUrl;
  }

  // URL pour le CAST : mode COMPATIBLE (H.264 baseline + AAC) ET plafonné à 1080p — un
  // Chromecast ne décode PAS le H.264 en 4K (seulement en HEVC/VP9), d'où « la TV charge
  // puis rien » sur les gros films. Avec NVENC côté serveur, le transcodage reste rapide.
  String _castUrlAt(int t) => _castUrlBuilder()?.call(t) ?? widget.streamUrl;

  // Fabrique d'URL Cast « flux qui démarre à `t` », confiée au CastController : le flux compat
  // n'est PAS seekable, donc un seek sur le téléviseur RECHARGE le flux à la bonne position
  // (PLAY-17). Valeurs CAPTURÉES (le lecteur se ferme dès que la diffusion démarre).
  // null sans fichier serveur (l'URL ne dépendrait pas de `t` → seek natif, comme avant).
  String Function(int)? _castUrlBuilder() {
    final api = _api, fp = _curFile;
    if (api == null || fp == null || fp.isEmpty) return null;
    final audio = _audioIdx;
    final q = _quality == 'native' ? '1080p' : _quality;
    return (int t) => api.streamUrl(fp, t: t, audio: audio, quality: q, compat: true);
  }

  // En-tête d'authentification pour le lecteur natif (ExoPlayer le renvoie aussi sur chaque
  // segment HLS) — en plus du `tk=` des URL média (C1). Uniquement vers NOTRE serveur.
  Map<String, String> _mediaHeaders(String url) {
    final t = _api?.token;
    if (t == null || t.isEmpty || _api == null || !url.startsWith(_api!.baseUrl)) return const {};
    return {'X-Auth-Token': t};
  }

  // Logo CinéVault affiché sur le téléviseur (sinon écran vide « pas de logo »).
  String get _castImage => _api != null ? '${_api!.baseUrl}/static/cinevault-logo.png' : '';

  // SECOURS : la lecture normale a échoué → on passe en mode COMPATIBLE (le serveur
  // ré-encode en H.264 baseline + AAC, lisible partout) et on relance au même endroit.
  /// Recrée le flux courant au repère, en silence (aucun écran, même mode, même qualité).
  /// Rend `false` quand les reprises silencieuses sont épuisées : l'appelant passe alors aux
  /// secours habituels. Le compteur repart de zéro après 2 min sans incident.
  bool _silentRetry({int? at}) {
    if (_isLocal || widget.isLiveStream) return false;
    if (_silentRetryPending) return true;          // une reprise est déjà programmée
    final now = DateTime.now();
    if (now.difference(_silentRetryAt) > const Duration(minutes: 2)) _silentRetries = 0;
    if (_silentRetries >= _maxSilentRetries) return false;
    _silentRetries++;
    _silentRetryAt = now;
    _silentRetryPending = true;
    // Repère SÛR : si le contrôleur vient de repartir à zéro (flux relancé par le lecteur),
    // sa position ment — on garde le dernier repère connu.
    final pos = at ?? max(_absPos, _anchor);
    Future.delayed(Duration(milliseconds: 500 * _silentRetries), () {
      _silentRetryPending = false;
      if (!mounted || _error != null || _detached) return;
      _reloadAt(pos, exact: true);
    });
    return true;
  }

  void _recoverPlayback() {
    if (_recovering || _isChannel) return;
    // 0) Sortie vidéo DIRECTE (TV 4K) en échec : même flux, rendu classique (texture) —
    //    avant toute dégradation de la qualité. Vaut aussi pour un fichier téléchargé.
    if (_onSurface && !_surfaceOff) {
      // (Sans `_recovering` : si le rendu classique échoue AUSSI, le rechargement enchaîne
      // sur les secours suivants au lieu de s'arrêter sur un écran d'erreur.)
      _surfaceOff = true;
      final pos = _absPos;
      if (mounted) setState(() { _error = null; _errorCode = ''; });
      _reloadAt(pos);
      return;
    }
    if (_fallbackLevel >= 1 || _isLocal) return;
    if (_keepSourceQuality) {
      _setError((tr('La lecture à cette qualité a été interrompue. Tu peux réessayer ou choisir le mode compatible.'),
          'Lecture interrompue · qualité conservée'));
      return;
    }
    _recovering = true;
    final pos = _absPos;
    // 1er secours : si on était en HLS, repli sur l'ancien flux ffmpeg (NVENC, bonne qualité,
    // seek par rechargement) AVANT de dégrader en mode compatible H.264 baseline.
    if (_useHls && !_hlsOff) {
      _hlsOff = true;
      // (_base est recalculé par _openController selon le NOUVEAU mode du flux)
      if (mounted) setState(() { _error = null; _errorCode = ''; });
      _reloadAt(pos).whenComplete(() => _recovering = false);
      return;
    }
    if (mounted) setState(() { _fallbackLevel = 1; _error = null; _errorCode = ''; });
    // Flux sans fichier serveur (bande-annonce, clip) : pas de « mode compatible », juste
    // un nouvel essai de la même adresse (le serveur a pu finir de la préparer entre-temps).
    _showToast(_curFile == null ? tr('Nouvel essai…') : tr('Lecture instable — passage en mode compatible'),
        icon: Icons.healing_rounded);
    _reloadAt(pos).whenComplete(() => _recovering = false);
  }

  // Échec sans remède : le message propre au flux (bande-annonce…) s'il est fourni, sinon
  // le message générique « fichier illisible ».
  (String, String) get _streamFailure {
    final m = widget.failureMessage;
    if (_curFile == null && m != null && m.isNotEmpty) return (m, 'Lecture impossible · flux');
    return _genericFailure;
  }

  void _listener() {
    final err = _video?.value.hasError ?? false;
    // CANAL TV : erreur de lecture en cours (fichier corrompu) → saute au suivant.
    if (_isChannel && !_advancing && err && _nextEp != null) {
      _advancing = true;
      _playEpisode(_epIndex + 1);
      return;
    }
    // Un flux transcodé MEURT dès qu'on cesse de le lire (le ffmpeg serveur s'arrête) :
    // en pause volontaire ou app en arrière-plan, ce n'est PAS une panne. On ne recharge
    // surtout pas ici (la lecture repartirait toute seule, et en mode dégradé) — la
    // reprise se fera au « play » / au retour dans l'app, pile au repère.
    if (err && (_paused || _bgHandled || _restoring)) return;
    // REPRISE SILENCIEUSE : flux recréé au repère, même mode, même qualité (voir _silentRetry).
    if (!_isChannel && err && _error == null && !_recovering && _silentRetry()) return;
    // SECOURS : erreur de lecture EN COURS (codec, flux) → bascule en mode compatible.
    if (!_isChannel && err && _error == null && !_recovering && _fallbackLevel < 1) {
      _recoverPlayback();
      return;
    }
    // Plus aucun secours possible (déjà en mode compatible) : on le DIT, avec « Réessayer »,
    // au lieu de laisser une image figée sans explication.
    if (!_isChannel && err && _error == null && !_recovering && !_reloading && _fallbackLevel >= 1) {
      _video?.removeListener(_listener);
      _diagnoseFailure().then((why) {
        if (!mounted || _error != null) return;
        _setError(why ?? _streamFailure);
      });
      return;
    }
    // Le PiP auto doit connaître l'état lecture/pause à jour (icône + reprise).
    final playing = _video?.value.isPlaying ?? false;
    if (playing != _lastPlaying) { _lastPlaying = playing; _syncAutoPip(); }
    // Rafraîchit l'icône lecture/pause & l'état tampon ; la position est gérée
    // par _tickPos (horloge murale pour les flux remux figés). Le contrôleur notifie à
    // CHAQUE mise à jour de position : on ne reconstruit tout le lecteur que si l'état
    // (lecture / tampon / prêt / erreur) change, sinon seuls les abonnés à _tick.
    final val = _video?.value;
    if (val != null && val.isBuffering) {
      _bufferingSince ??= DateTime.now();
    } else {
      _bufferingSince = null;
    }
    final sig = val == null
        ? 0
        : (val.isPlaying ? 1 : 0) | (val.isBuffering ? 2 : 0) | (val.isInitialized ? 4 : 0) | (val.hasError ? 8 : 0);
    if (sig != _lastSig) {
      _lastSig = sig;
      if (mounted) setState(() {});
    } else {
      _bump();
    }
  }

  Future<void> _init() async {
    // ADOPTION : on reprend le contrôleur DÉJÀ en lecture confié par le mini-lecteur →
    // reprise INSTANTANÉE, aucun rechargement du flux (fini « ça recharge pour rien »).
    final adopt = widget.adoptController;
    // …sauf s'il est MORT entre-temps (flux transcodé coupé par un passage en
    // arrière-plan) : on le jette et on recharge proprement au bon endroit.
    if (adopt != null && adopt.value.isInitialized && !adopt.value.hasError) {
      try {
        _video = adopt;
        // Vitesse et volume réglés avant la réduction : le contrôleur les garde, l'état du
        // lecteur doit les reprendre (horloge murale × vitesse, pastille, jauge).
        _speed = adopt.value.playbackSpeed;
        _volume = adopt.value.volume;
        _applyOrientation();
        if (widget.adoptRemux ?? _remux) {
          _setRel(0);   // _base = startAt (initState) → position absolue = startAt
        } else {
          _setRel(adopt.value.position.inMilliseconds.toDouble());   // direct/local : position réelle
        }
        if (!adopt.value.isPlaying) adopt.play();
        adopt.addListener(_listener);
        if (mounted) setState(() {});
        return;
      } catch (_) {
        _video = null;
        try { await adopt.dispose(); } catch (_) {}
        // souci d'adoption → on retombe sur un chargement normal ci-dessous.
      }
    } else if (adopt != null) {
      try { await adopt.dispose(); } catch (_) {}   // contrôleur mort : on le libère
    }
    // VRAIE 4K : capacités RÉELLES de l'appareil (décodeurs matériels, écran) et réglage
    // « Vraie 4K sur la TV », lus AVANT de construire l'URL (paramètre hevc, 1080p d'emblée
    // si aucun décodeur matériel 4K, sortie vidéo directe). Quelques ms après le 1er appel.
    await VideoCaps.load();
    final api = _api;
    if (api != null && !_isLocal && !_isChannel && !widget.isLiveStream) {
      final preference = await NetworkPlaybackQuality.load(api.baseUrl, _app.user?.id);
      if (!mounted) return;
      _networkQuality = preference;
      if (widget.startQuality == null && const {'native', 'original', '1080p', '720p'}.contains(preference.value)) {
        _quality = preference.value;
      }
    }
    try {
      final p = await SharedPreferences.getInstance();
      _surfacePref = p.getBool('cv_video_surface_4k') ?? true;
    } catch (_) {}
    if (!mounted) return;
    int start = widget.startAt;
    final file = _curFile;
    final network = !_isLocal;
    if (network && file != null && file.isNotEmpty && _api != null && !widget.isLiveStream) {
      // Sonde du serveur (C2 : direct ou transcodé ? fichier lisible ? durée réelle) —
      // quelques dizaines de ms sur le réseau local, aucun transcodage.
      // La durée optionnelle se charge pendant la sonde, sans attente supplémentaire.
      if (_realDuration <= 0 && start > 0 && !_isChannel && adopt == null) {
        unawaited(_api!.duration(file).then((value) {
          if (mounted && _curFile == file && value > 0 && _realDuration <= 0) {
            setState(() => _realDuration = value);
          }
        }).catchError((Object _) {}));
      }
      final fail = await _probeServerDecision(file);
      if (!mounted || _curFile != file) return;
      // Durée réelle pour la règle « terminé » : celle de la sonde ; sinon (ancien serveur)
      // on la demande, sans jamais retarder le démarrage de plus de 1,5 s.
      final realDur = _realDuration;
      if (fail != null) {
        // CANAL TV : un fichier cassé ne doit pas bloquer le flux → on saute au suivant.
        if (_isChannel && _nextEp != null && !_advancing) {
          _advancing = true;
          _playEpisode(_epIndex + 1, resume: false);
          return;
        }
        _setError(fail);
        return;
      }
      // Règle unique « terminé » (C4, R04) : un titre fini se relance DEPUIS LE DÉBUT
      // (« Revoir »), jamais dans le générique ni à la dernière seconde. (Pas pour un
      // agrandissement depuis le mini-lecteur : là, on reprend EXACTEMENT où on en était.)
      if (widget.handoff == null && adopt == null && start > 0 && realDur > 0 &&
          (isFinishedAt(start, realDur) || start >= realDur - 30)) {
        start = 0;
        _lastSavedPos = 0;
        _showToast(tr('Lecture depuis le début'), icon: Icons.replay_rounded);
      }
    }
    _anchor = start;
    try {
      final v = await _openController(start, exact: _awaitingHandoff);
      // Façon Plex : si une session Cast est déjà connectée, on DIFFUSE au lieu de lire ici.
      if (widget.handoff == null && await _maybeAutoCast()) return;
      if (!_paused) v.play();
      v.addListener(_listener);
      if (mounted) setState(() {});
      _ackHandoffReady();
    } catch (e) {
      // CANAL TV : un fichier cassé ne doit pas bloquer le flux → on saute au suivant.
      if (_isChannel && _nextEp != null && !_advancing) {
        _advancing = true;
        _playEpisode(_epIndex + 1, resume: false);
        return;
      }
      // On demande d'abord au serveur POURQUOI : si le fichier est illisible sur
      // le disque (502) ou absent (404), basculer en mode compatible ne sert à
      // rien et cacherait la vraie cause derrière « Lecture impossible ».
      final why = await _diagnoseFailure();
      if (!mounted) return;
      if (why != null) { _setError(why); return; }
      // SECOURS : sortie vidéo directe → rendu classique ; puis mode compatible.
      if (_onSurface && !_surfaceOff && !_isChannel) { _recoverPlayback(); return; }
      if (_fallbackLevel < 1 && !_isChannel && !_isLocal) { _recoverPlayback(); return; }
      _setError(_streamFailure);
    }
  }

  // Ouvre le flux à la position ABSOLUE `absT` : crée le contrôleur, l'initialise et le
  // positionne. UNE seule fonction pour le lancement ET les rechargements (épisode suivant,
  // piste audio, qualité, reprise…) — avant, le rechargement oubliait l'indice HLS et la
  // position (PLAY-02) : chaque changement d'épisode échouait puis retombait en fMP4.
  //  · flux SEEKABLE (fichier direct, local, HLS) : _base = 0, puis seekTo(absT) natif ;
  //  · flux remux/transcodé NON seekable : l'URL porte t=absT (ffmpeg -ss) → _base = absT,
  //    corrigé ensuite par le vrai départ annoncé par le serveur (X-Stream-Start, C3).
  // ⚠️ Le mode est figé UNE fois ici : un _hlsOff posé pendant l'initialisation ne doit
  // pas désaligner l'URL et le calcul de la position.
  Future<VideoPlayerController> _openController(int absT, {bool exact = false}) async {
    final file = _curFile;
    if (file != null && !_isLocal && !_isChannel && !widget.isLiveStream &&
        _fallbackLevel == 0 && _streamDecision == null) {
      await _probeServerDecision(file);
      if (!mounted || _curFile != file) throw StateError('Lecture remplacée');
      if (_streamDecision case final check?) {
        final failure = _failureFromCheck(check);
        if (failure != null) throw StateError(failure.$1);
      }
    }
    final lp = _localPath;
    final local = lp != null;
    final hls = _useHls, remux = _remux;
    final startMs = (_awaitingHandoff ? widget.handoff?.positionMs : null) ?? absT * 1000;
    final url = local ? '' : _urlAt(startMs % 1000 == 0 ? startMs ~/ 1000 : startMs / 1000, exact: exact);
    // VRAIE 4K sur TV : sortie vidéo DIRECTE (SurfaceView) plutôt qu'une texture dessinée
    // dans l'interface en 1080p. Repli automatique sur la texture en cas d'échec.
    final surface = _wantsSurface;
    final viewType = surface ? VideoViewType.platformView : VideoViewType.textureView;
    final v = local
        ? VideoPlayerController.file(File(lp), viewType: viewType)
        : VideoPlayerController.networkUrl(Uri.parse(url),
            // TV en direct ET films/séries en HLS : on dit explicitement à ExoPlayer
            // que c'est du HLS (l'URL /api/hls ou /api/livetv n'a pas d'extension .m3u8).
            formatHint: (widget.isLiveStream || hls) ? VideoFormat.hls : null,
            httpHeaders: _mediaHeaders(url),
            viewType: viewType);
    _video = v;
    _onSurface = surface;
    _openedAt = DateTime.now();
    _base = remux ? absT : 0;
    _baseFracMs = remux ? (startMs % 1000).toDouble() : 0;
    _anchor = absT;   // le repère suit le rechargement (jamais de retour au début)
    await v.initialize();
    // Réglages de la séance conservés d'un flux à l'autre (piste, qualité, épisode…).
    if (_volume < 1) { try { await v.setVolume(_volume); } catch (_) {} }
    if (_speed != 1.0 && !widget.isLiveStream) { try { await v.setPlaybackSpeed(_speed); } catch (_) {} }
    _applyOrientation();
    if (!remux && startMs > 0 && !widget.isLiveStream) {
      // Seek natif AVANT la lecture (sinon on entend le début du segment 0).
      await v.seekTo(Duration(milliseconds: startMs));
      // ExoPlayer peut terminer un seek après l'appui Pause : conserver l'intention TV.
      if (mounted && v == _video && CvTokens.of(context).isTv && _paused) await v.pause();
    }
    _setRel(remux ? 0 : startMs.toDouble());
    if (remux && !local) _probeStreamStart(url, absT, v);
    return v;
  }

  // Client HTTP léger du lecteur : HEAD sur le flux (en-têtes C3) et progression des
  // épisodes du panneau (lot).
  static final dio.Dio _http = dio.Dio(dio.BaseOptions(
    connectTimeout: const Duration(seconds: 4),
    receiveTimeout: const Duration(seconds: 6),
  ));

  // VRAI départ d'un flux remux (contrat C3, en-tête X-Stream-Start) : en copie, ffmpeg
  // démarre à la keyframe PRÉCÉDENTE — jusqu'à ~10 s avant le `t` demandé. Sans correction,
  // la barre, la sauvegarde et les sous-titres étaient décalés d'autant.
  // On le lit par une requête HEAD sur la MÊME URL : Flask/Werkzeug répond sans jamais
  // exécuter le corps (aucun ffmpeg lancé, le flux en cours n'est pas tué). Ancien serveur
  // sans l'en-tête → on garde `t`.
  // Le serveur a déjà répondu SANS l'en-tête (pas encore relancé avec C3) : inutile de
  // refaire un HEAD à chaque seek — chacun lui coûte un contrôle disque + ffprobe.
  static bool _noStreamStartHeader = false;

  Future<void> _probeStreamStart(String url, int requested, VideoPlayerController ctrl) async {
    if (_noStreamStartHeader) return;
    final initialFraction = _baseFracMs;
    double? start;
    try {
      final r = await _http
          .head<void>(url, options: dio.Options(headers: _mediaHeaders(url), validateStatus: (_) => true))
          .timeout(const Duration(seconds: 7));
      final raw = r.headers.value('x-stream-start');
      final code = r.statusCode ?? 0;
      // (Seulement si AUCUN en-tête C3 n'est là, X-Stream-Mode compris : un serveur récent
      // qui omet X-Stream-Start pour un flux donné ne coupe pas la sonde des suivants.)
      if (raw == null && r.headers.value('x-stream-mode') == null && code >= 200 && code < 300) {
        _noStreamStartHeader = true;
      }
      start = double.tryParse(raw ?? '');
    } catch (_) {
      return;
    }
    final s = start;
    if (s == null || !s.isFinite || s < 0) return;
    // Entre-temps : autre flux, seek demandé, ou valeur incohérente → on n'y touche pas.
    if (!mounted || _video != ctrl || _base != requested || _baseFracMs != initialFraction) return;
    if ((_seekDebounce?.isActive ?? false) || (s - requested).abs() > 30) return;
    setState(() {
      _base = s.floor();
      _baseFracMs = (s - s.floor()) * 1000;
      _mark();
    });
  }

  // La décision ne vaut que pour cette combinaison fichier, qualité et piste audio.
  Future<(String, String)?> _probeServerDecision(String fp) async {
    final api = _api;
    if (api == null || _isLocal) return null;
    final selection = _streamSelection;
    final copyFirst = !_isChannel && (selection.quality == 'native' || selection.quality == 'original');
    var c = await api.streamCheck(fp, audio: selection.audio, quality: selection.quality,
        copyVideo: copyFirst, trace: _sessionId);
    if (!mounted || _streamSelection != selection) return null;
    if (copyFirst && c.status == 'copy_unavailable') {
      c = await api.streamCheck(fp, audio: selection.audio, quality: selection.quality, trace: _sessionId);
      if (!mounted || _streamSelection != selection) return null;
    }
    _checkedStream = (selection, c);
    _adoptedRemux = false;
    if (c.duration > 0 && _realDuration <= 0) _realDuration = c.duration.round();   // durée ffprobe
    // Définition de la source (vraie 4K) : connue → on règle la qualité AVANT l'URL.
    if (c.width > 0 || c.height > 0) {
      _srcW = c.width;
      _srcH = c.height;
      _srcHdr = c.hdr;
      _applyDeviceCap();
    }
    return _failureFromCheck(c);
  }

  // Source au-delà de la 1080p que l'appareil ne sait pas décoder (VideoCaps) — aucun
  // décodeur matériel 4K, ou 4K HDR 10 bits sans HEVC Main10 : « Automatique » demande
  // d'emblée la 1080p (le serveur réduit, et convertit le HDR) — avant, la 4K partait,
  // échouait au décodage, puis retombait en mode compatible après un écran noir.
  void _applyDeviceCap() {
    if (_quality != 'native' || _keepSourceQuality || !VideoCaps.loaded) return;
    if (!(_srcW > 2000 || _srcH > 1100)) return;
    if (VideoCaps.uhd && !(_srcHdr && !VideoCaps.hevcMain10)) return;
    _quality = '1080p';
    _capByDevice = true;
  }

  // Sortie vidéo DIRECTE (SurfaceView) pour la VRAIE 4K sur TV : TV Android + écran capable
  // de 4K + décodeur matériel 4K + source 4K + qualité native / originale, hors secours,
  // chaîne et direct ; désactivable (Paramètres › Lecture) et abandonnée après un échec.
  bool get _wantsSurface {
    if (_fit != _Fit.normal) return false;
    if (!Platform.isAndroid || !DeviceProfile.isTv || !_surfacePref || _surfaceOff) return false;
    if (_fallbackLevel >= 1 || _isChannel || widget.isLiveStream) return false;
    if (!(VideoCaps.display4k && VideoCaps.uhd)) return false;
    if (_quality != 'native' && _quality != 'original') return false;
    // Une sonde réseau lente ne doit pas enfermer une TV 4K dans une texture HD.
    // La sortie directe convient aussi aux sources HD et n'ajoute aucun pixel.
    return (_srcW <= 0 && _srcH <= 0) || _srcW >= 3200 || _srcH >= 2000;
  }

  /// Définition RÉELLEMENT décodée (taille de l'image du lecteur — jamais le nom du fichier) :
  /// « 4K » seulement à partir de 3200 px de large ou 2000 lignes. null = pas encore connue.
  String? get _decodedQuality {
    final v = _video;
    if (v == null || !v.value.isInitialized) return null;
    final s = v.value.size;
    final w = max(s.width, s.height), h = min(s.width, s.height);
    if (w <= 0 || h <= 0) return null;
    if (w >= 3200 || h >= 2000) return '4K';
    if (w >= 2400 || h >= 1300) return '1440p';
    if (w >= 1800 || h >= 1000) return '1080p';
    if (w >= 1200 || h >= 700) return '720p';
    return '${h.round()}p';
  }

  /// La SOURCE dépasse la 1080p (sonde C2, sinon les qualités proposées par le serveur).
  bool get _sourceAboveHd {
    if (_srcW > 2000 || _srcH > 1100) return true;
    for (final t in _qualityTracks) {
      if (t is Map && t['native'] == true && ((t['height'] as num?)?.toInt() ?? 0) > 1100) return true;
    }
    return false;
  }

  // (message traduit à l'affichage ; le CODE reste en français : player_overlays le teste.)
  (String, String) get _genericFailure => (
    tr("Ce fichier n'a pas pu être lu, même en mode compatible. Il est peut-être endommagé ou dans un format que cet appareil ne sait pas décoder."),
    'Lecture impossible · format');

  (String, String)? _failureFromCheck(StreamCheck c) {
    final r = c.reason.trim();
    switch (c.status) {
      case 'missing':
        return (r.isNotEmpty ? r : Api.streamErrorMessage(404), 'Erreur 404 · fichier introuvable');
      case 'unreadable':
        return (r.isNotEmpty ? r : Api.streamErrorMessage(502), 'Erreur 502 · disque illisible');
      case 'forbidden':
        return (r.isNotEmpty ? r : Api.streamErrorMessage(403), 'Erreur 403 · accès refusé');
      case 'unavailable':
        return (r.isNotEmpty ? r : Api.streamErrorMessage(503), 'Erreur 503 · conversion indisponible');
      case 'copy_unavailable':
      case 'quality_unavailable':
        return (r.isNotEmpty ? r : tr('La qualité demandée ne peut pas être conservée.'),
            'Lecture impossible · qualité indisponible');
    }
    return null;
  }

  /// Renvoie (message, code) DÉFINITIF si re-tenter est inutile (fichier illisible,
  /// absent, refusé, serveur injoignable), sinon null → on peut tenter le mode compatible.
  /// Passe par la sonde légère /api/stream/check (C2) : plus jamais de `Range: bytes=0-1`
  /// sur /api/stream, qui lançait un transcodage complet juste pour un diagnostic.
  Future<(String, String)?> _diagnoseFailure() async {
    if (_api == null || _curFile == null || _isLocal) return null;
    final fp = _curFile!;
    final c = await _api!.streamCheck(fp, audio: _audioIdx, quality: _quality,
        copyVideo: _keepVideo, compat: _fallbackLevel >= 1, fresh: true, trace: _sessionId);
    if (c.known) return _failureFromCheck(c);
    if (!c.reachable) {
      return (tr('Le serveur CinéVault ne répond pas. Vérifie la connexion (Wi-Fi, données mobiles) puis réessaie.'),
          'Réseau · serveur injoignable');
    }
    // Serveur pas encore relancé (route absente) : on lit SEULEMENT le code de réponse par
    // une requête HEAD. Surtout pas de GET sur /api/stream (ni `Api.streamStatus`, qui y
    // retombe) : un GET démarre ffmpeg et TUE le flux en cours de la même clé. Flask répond
    // à un HEAD sans exécuter le générateur (aucun ffmpeg), et le contrôle de lisibilité
    // (404 / 502) est fait dans la vue, avant le corps.
    final status = await _headStatus(_api!.streamUrl(fp));
    if (status == 502 || status == 404 || status == 403) {
      return (Api.streamErrorMessage(status), 'Erreur $status');
    }
    return null;
  }

  // Code HTTP d'une URL média lu par HEAD (0 = injoignable) — diagnostic seulement.
  Future<int> _headStatus(String url) async {
    try {
      final r = await _http
          .head<void>(url, options: dio.Options(headers: _mediaHeaders(url), validateStatus: (_) => true))
          .timeout(const Duration(seconds: 6));
      return r.statusCode ?? 0;
    } catch (_) {
      return 0;
    }
  }

  void _setError((String, String) e) {
    if (!mounted) return;
    if (_awaitingHandoff) widget.handoff?.ready(false);
    _cancelKeySeek();
    setState(() {
      _error = e.$1;
      _errorCode = e.$2;
      _reloading = false;
      _controls = true;
    });
  }

  // « Réessayer » de l'écran d'erreur : on repart de zéro côté secours (HLS, mode
  // compatible), on re-sonde le serveur, puis on relance pile au repère.
  Future<void> _retry() async {
    final fp = _curFile;
    setState(() {
      _error = null; _errorCode = '';
      _fallbackLevel = 0; _hlsOff = false; _recovering = false; _checkedStream = null;
      _adoptedRemux = false;
    });
    if (fp != null && !_isLocal) {
      final fail = await _probeServerDecision(fp);
      if (!mounted || _curFile != fp) return;
      if (fail != null) { _setError(fail); return; }
    }
    await _reloadAt(_anchor);
    if (mounted && _curFile == fp && _audio.isEmpty && _subs.isEmpty) _loadTracks();
  }

  Future<void> _loadTracks() async {
    if (_curFile == null || _api == null || _isLocal) return;
    final file = _curFile!;
    // Durée réelle (corrige la barre de temps des flux remux mkv/avi…).
    _api!.duration(file).then((d) {
      if (mounted && _curFile == file && d > 0) {
        setState(() => _realDuration = d);
        _prefetchFrames(file, d); // précharge les vignettes d'aperçu en fond
      }
    });
    // Segments intro / générique → bouton « Passer l'intro / le générique » + overlay suivant.
    _api!.skipSegments(file, series: widget.isSeries).then((seg) {
      if (!mounted || _curFile != file) return;
      int sec(dynamic v) => (v is num) ? v.round() : 0;
      setState(() {
        // Le « récap » ne concerne que les épisodes de série (pas les films).
        final recap = widget.isSeries ? seg['recap'] : null;
        if (recap is Map && recap['start'] != null && recap['end'] != null) {
          _recapStart = sec(recap['start']); _recapEnd = sec(recap['end']);
        }
        final intro = seg['intro'];
        if (intro is Map && intro['start'] != null && intro['end'] != null) {
          _introStart = sec(intro['start']); _introEnd = sec(intro['end']);
        }
        final c = seg['credits'];
        if (c is Map && c['start'] != null) {
          _creditsStart = sec(c['start']);
          if (c['end'] != null) _creditsEnd = sec(c['end']);
        }
      });
      // Intro / récap / générique manquants → on re-demande plusieurs fois : seul le récap
      // est analysé à la demande (lancé par cet appel) ; intro et générique viennent du
      // worker de fond, qui passe en priorité la saison en cours (voir _repollSegments).
      if ((widget.isSeries && (_recapEnd <= _recapStart || _introEnd <= _introStart)) || _creditsStart <= 0) {
        _repollSegments(file);
      }
    });
    final res = await Future.wait([_api!.audioTracks(file), _api!.subtitles(file)]);
    if (!mounted || _curFile != file) return;
    // « Générés par IA » (A1) toujours EN DERNIER, après les pistes du fichier.
    final subs = [...res[1].where((s) => s is! Map || s['ai'] != true), ...res[1].where((s) => s is Map && s['ai'] == true)];
    setState(() { _audio = res[0]; _subs = subs; _defaultAudio = _findDefaultAudio(_audio); });
    _preloadSubs(file); // précharge les VTT en tâche de fond → activation instantanée
    _api!.chapters(file).then((c) { if (mounted && _curFile == file) setState(() => _chapters = c); });
    _api!.qualityTracks(file).then((q) { if (mounted && _curFile == file) setState(() => _qualityTracks = q); });
    // Applique les pistes MÉMORISÉES pour la série (audio + sous-titres) ; sinon
    // comportement par défaut (auto-subs si activé).
    final transfer = widget.handoff;
    if (transfer != null && file == widget.filePath) {
      if (transfer.audio != null && !_audio.any((track) => track is Map && track['index'] == transfer.audio)) {
        transfer.ready(false);
        return;
      }
      if (transfer.subtitle != null) {
        final index = _subs.indexWhere((track) => PlaybackHandoff.subtitleKey(track) == transfer.subtitle);
        if (index < 0) { transfer.ready(false); return; }
        unawaited(_selectSub(index, remember: false));
      }
      _handoffTracksReady = true;
      _ackHandoffReady();
    } else {
      _applySeriesTrackPrefs(file);
    }
  }

  // ── Mémoire des pistes par SÉRIE (audio + sous-titres) ──────────────────────
  // Fini de re-régler VF/VO + sous-titres à chaque épisode : on retient le choix par
  // série (clé show_key, en local) et on le ré-applique au lancement de chaque épisode.
  Future<void> _rememberTrack({String? audioLabel, String? subLabel}) async {
    final sk = _showKey;
    if (!widget.isSeries || sk.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    if (audioLabel != null && audioLabel.isNotEmpty) await p.setString('cv_ser_aud_$sk', audioLabel);
    if (subLabel != null) await p.setString('cv_ser_sub_$sk', subLabel);
  }

  // Retrouve l'index d'une piste par libellé (exact, sinon partiel/langue). Les sous-titres
  // GÉNÉRÉS PAR IA (A1) ne sont jamais repris d'un épisode à l'autre : choix à la main.
  int? _matchTrack(List tracks, String label) {
    final want = label.toLowerCase().trim();
    if (want.isEmpty) return null;
    for (var i = 0; i < tracks.length; i++) {
      final t = Map<String, dynamic>.from(tracks[i] as Map);
      if (t['ai'] == true) continue;
      if ('${t['label'] ?? t['name'] ?? ''}'.toLowerCase().trim() == want) return i;
    }
    for (var i = 0; i < tracks.length; i++) {
      if ((tracks[i] as Map)['ai'] == true) continue;
      final lbl = '${(tracks[i] as Map)['label'] ?? (tracks[i] as Map)['name'] ?? ''}'.toLowerCase();
      if (lbl.isNotEmpty && (lbl.contains(want) || want.contains(lbl))) return i;
    }
    return null;
  }

  Future<void> _applySeriesTrackPrefs(String file) async {
    // Films (ou série sans clé) → comportement par défaut (auto-subs).
    final sk = _showKey;
    if (!widget.isSeries || sk.isEmpty) {
      _autoPickSub();
      return;
    }
    final p = await SharedPreferences.getInstance();
    if (!mounted || _curFile != file) return;
    final audLbl = p.getString('cv_ser_aud_$sk');
    final subLbl = p.getString('cv_ser_sub_$sk');
    // Audio mémorisé → retrouve la piste par libellé (l'ordre peut changer entre épisodes).
    // Si c'est déjà la piste jouée par défaut, _selectAudio ne recharge rien (PUI-21).
    if (audLbl != null && _audio.isNotEmpty) {
      final idx = _matchTrack(_audio, audLbl);
      if (idx != null && idx != (_audioIdx ?? _defaultAudio)) await _selectAudio(idx, remember: false);
    }
    // Sous-titres mémorisés.
    if (subLbl != null) {
      if (subLbl == '__off__') {
        // l'utilisateur les avait coupés pour cette série → on les laisse coupés.
      } else if (_subs.isNotEmpty && _subSel == -1) {
        final idx = _matchTrack(_subs, subLbl);
        if (idx != null) _selectSub(idx, remember: false);
      }
    } else {
      _autoPickSub();   // pas de mémo → sous-titres automatiques
    }
  }

  /// Sous-titres automatiques (même règle que le site) : « toujours » = la meilleure piste ;
  /// « si besoin » (défaut) = seulement quand l'audio n'est PAS en français (film en VO) →
  /// piste française complète ; audio en français → rien (les passages forcés restent
  /// au choix de l'utilisateur). Avant, l'option était coupée par défaut : jamais rien.
  void _autoPickSub() {
    if (widget.handoff != null && _curFile == widget.filePath) return;
    if (_subSel != -1 || _subs.isEmpty || _autoMode == 'off') return;
    if (_autoMode == 'always') {
      final best = _bestSubIdx();
      if (best >= 0) _selectSub(best, remember: false);
      return;
    }
    if (!_audioIsForeign()) return;
    // VO : français complet d'abord ; sinon N'IMPORTE QUELLE autre langue (un film coréen
    // sous-titré seulement en anglais) — jamais une piste « forcée » seule, jamais les
    // sous-titres générés par IA (A1 : seulement en mode « Toujours », et s'ils sont seuls).
    int other = -1;
    for (var i = 0; i < _subs.length; i++) {
      final s = Map<String, dynamic>.from(_subs[i] as Map);
      if (s['ai'] == true) continue;
      final lbl = '${s['label'] ?? s['name'] ?? ''}'.toLowerCase();
      if (s['forced'] == true || lbl.contains('forc')) continue;
      final fr = lbl.contains('fran') || lbl.contains('french') || lbl.contains('whisper') ||
          RegExp(r'\b(vf[fiq]?|fr|fre|fra)\b').hasMatch(lbl);
      if (fr) {
        _selectSub(i, remember: false);
        _showToast(tr('Sous-titres activés : la vidéo n’est pas en français'), icon: Icons.subtitles_rounded);
        return;
      }
      if (other < 0) other = i;
    }
    if (other >= 0) {
      _selectSub(other, remember: false);
      _showToast(tr('Sous-titres activés (pas de piste française)'), icon: Icons.subtitles_rounded);
    }
  }

  /// L'audio en cours est-il dans une autre langue que le français ? Langue de la piste
  /// (code ou libellé), sinon le nom du fichier (VOSTFR = VO ; MULTI / VFF = français).
  bool _audioIsForeign() {
    Map? a;
    final cur = _audioIdx ?? _defaultAudio;
    if (cur != null && cur >= 0 && cur < _audio.length) {
      a = _audio[cur] as Map;
    } else if (_audio.isNotEmpty) {
      a = _audio.first as Map;
    }
    if (a != null) {
      final code = '${a['lang'] ?? ''}'.toLowerCase().trim();
      final lbl = '${a['label'] ?? ''}'.toLowerCase();
      if (const {'fr', 'fre', 'fra', 'fr-fr', 'fr-ca'}.contains(code) ||
          lbl.contains('fran') || lbl.contains('french')) {
        return false;
      }
      if (code.isNotEmpty && code != 'und' && code != 'unknown') return true;
      if (lbl.contains('english') || lbl.contains('anglais')) return true;
    }
    final name = (_curFile ?? '').split(RegExp(r'[\\/]')).last;
    if (RegExp(r'(^|[^a-z])(vostfr|vost|subfrench|vo)([^a-z]|$)', caseSensitive: false).hasMatch(name)) return true;
    return false;
  }

  // Re-demande les segments manquants pendant la lecture.
  //  · Au 1er appel, /api/skip-segments lit seulement les CHAPITRES du fichier. Ensuite, le
  //    RÉCAP est le SEUL segment qu'il fait analyser à la demande (blackdetect en fond,
  //    épisodes seulement, quelques secondes à ~1 min) → il arrive au 1er ou 2e rappel.
  //  · INTRO et GÉNÉRIQUE DE FIN : jamais analysés à la demande. Ils viennent du worker de
  //    fond (empreinte audio croisée entre épisodes + fondu au noir), qui passe EN PREMIER
  //    la saison des séries regardées récemment : s'ils manquent au lancement, ils peuvent
  //    arriver pendant l'épisode — d'où les rappels espacés jusqu'à ~4,5 min. Faute de
  //    générique connu, la carte « épisode suivant » tombe à 25 s de la fin (C5).
  Future<void> _repollSegments(String file) async {
    for (final wait in const [12, 18, 25, 40, 55, 60, 60]) {   // jusqu'à ~4,5 min (empreinte audio + blackdetect)
      await Future.delayed(Duration(seconds: wait));
      if (!mounted || _curFile != file) return;
      final needRecap = widget.isSeries && _recapEnd <= _recapStart;
      final needIntro = widget.isSeries && _introEnd <= _introStart;
      final needCredits = _creditsStart <= 0;
      if (!needRecap && !needIntro && !needCredits) return;   // tout est déjà là
      try {
        final seg = await _api!.skipSegments(file, series: widget.isSeries);
        if (!mounted || _curFile != file) return;
        setState(() {
          final recap = widget.isSeries ? seg['recap'] : null;
          if (recap is Map && recap['start'] != null && recap['end'] != null) {
            _recapStart = (recap['start'] as num).round();
            _recapEnd = (recap['end'] as num).round();
          }
          final intro = widget.isSeries ? seg['intro'] : null;
          if (intro is Map && intro['start'] != null && intro['end'] != null) {
            _introStart = (intro['start'] as num).round();
            _introEnd = (intro['end'] as num).round();
          }
          final c = seg['credits'];
          if (c is Map && c['start'] != null) {
            _creditsStart = (c['start'] as num).round();
            if (c['end'] != null) _creditsEnd = (c['end'] as num).round();
          }
        });
      } catch (_) {}
    }
  }

  // Index du « meilleur » sous-titre, TOUTES LANGUES : français complet d'abord, puis une
  // piste complète dans n'importe quelle autre langue, et seulement ensuite une piste
  // « forcée » (quelques répliques étrangères, pas le film entier). Sous-titres GÉNÉRÉS PAR
  // IA (A1, L2) : seulement s'il n'y a AUCUNE autre piste et en mode « Toujours ».
  // -1 = rien à choisir (l'appelant ne touche alors à rien).
  int _bestSubIdx() {
    int frForced = -1, anyNonForced = -1, anyForced = -1, ai = -1;
    for (var i = 0; i < _subs.length; i++) {
      final s = Map<String, dynamic>.from(_subs[i] as Map);
      if (s['ai'] == true) {
        if (ai < 0) ai = i;
        continue;
      }
      final lbl = '${s['label'] ?? s['name'] ?? ''}'.toLowerCase();
      final forced = s['forced'] == true || lbl.contains('forc');
      final isFr = lbl.contains('fran') || lbl.contains('french') ||
          lbl.contains('vf') || lbl.contains('whisper') || lbl.contains(' fr');
      if (isFr && !forced) return i;
      if (isFr && forced && frForced < 0) frForced = i;
      if (!forced && anyNonForced < 0) anyNonForced = i;
      if (forced && anyForced < 0) anyForced = i;
    }
    if (anyNonForced >= 0) return anyNonForced;
    if (frForced >= 0) return frForced;
    if (anyForced >= 0) return anyForced;
    if (ai >= 0 && _autoMode == 'always') return ai;
    return -1;
  }

  // Télécharge + parse TOUS les sous-titres en arrière-plan et les met en cache,
  // pour qu'au moment où l'utilisateur les active, ce soit immédiat (plus d'attente).
  Future<void> _preloadSubs(String file) async {
    _subCache.clear();
    for (var i = 0; i < _subs.length; i++) {
      final idx = i;
      final s = Map<String, dynamic>.from(_subs[i] as Map);
      final url = '${s['url'] ?? ''}';
      if (url.isEmpty) continue;
      // Pistes INTÉGRÉES au fichier (MKV) : les extraire coûte un ffmpeg par piste au
      // serveur → chargées seulement quand on les choisit (DEMANDE C3). Idem, et à plus
      // forte raison, les sous-titres GÉNÉRÉS PAR IA (A1) : une transcription entière.
      if (s['embedded'] == true || s['ai'] == true) continue;
      _api!.fetchVtt(url, cancelled: () => !mounted || _curFile != file).then((vtt) {
        if (!mounted || _curFile != file) return;
        final cues = _parseVtt(vtt);
        if (cues.isNotEmpty) {
          _subCache[idx] = cues;
          // Si l'utilisateur attendait justement cette piste, on l'affiche tout de suite.
          if (_subSel == idx && _cues.isEmpty) {
            setState(() { _cues = cues; _subLoading = false; });
          }
        }
      });
    }
  }

  // ── Personnalisation des sous-titres (persistée) ────────────────────────────
  Future<void> _loadSubPrefs() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    const d = SubStyle();
    setState(() {
      _subFontSize = p.getDouble('cv_sub_size') ?? 19;
      _subVOffset = p.getInt('cv_sub_voff') ?? 0;
      _subHAlign = p.getInt('cv_sub_align') ?? 0;
      // Sous-titres automatiques : « Jamais » PAR DÉFAUT (30 sept : ils s'allumaient tout
      // seuls). Nouvelle clé cv_auto_subs3 — les anciennes (cv_auto_subs2 / cv_auto_subs)
      // ne comptent plus : seul un choix fait depuis (Paramètres ou lecteur) vaut.
      final m = p.getString('cv_auto_subs3');
      _autoMode = (m == 'off' || m == 'smart' || m == 'always') ? m! : 'off';
      _subStyle = SubStyle(
        color: p.getInt('cv_sub_color') ?? d.color,
        textOpacity: p.getDouble('cv_sub_opacity') ?? d.textOpacity,
        weight: p.getInt('cv_sub_weight') ?? d.weight,
        upper: p.getBool('cv_sub_upper') ?? d.upper,
        edge: SubEdge.values.asNameMap()[p.getString('cv_sub_edge')] ?? d.edge,
        // Style de fond absent (réglage d'avant les sous-titres dynamiques) : l'ancien
        // « Avec fond / Sans fond » (cv_sub_bg) devient « Bloc » / « Aucun ».
        bg: SubBg.values.asNameMap()[p.getString('cv_sub_bg_style')] ??
            ((p.getBool('cv_sub_bg') ?? true) ? SubBg.block : SubBg.none),
        bgOpacity: p.getDouble('cv_sub_bg_opacity') ?? d.bgOpacity,
        dyn: p.getBool('cv_sub_dynamic') ?? d.dyn,
        intensity: p.getInt('cv_sub_intensity') ?? d.intensity,
        animate: p.getBool('cv_sub_anim') ?? d.animate,
        sounds: SubSounds.values.asNameMap()[p.getString('cv_sub_sounds')] ?? d.sounds,
        names: p.getBool('cv_sub_names') ?? d.names,
      );
    });
    // Si l'auto est déjà activé et que les pistes sont chargées, applique-le.
    if (_subs.isNotEmpty && _subs.every((s) => (s as Map)['live'] != true)) {
      _autoPickSub();
    } else if (_autoMode == 'always' && _subSel == -1 && _subs.isNotEmpty) {
      // TV en direct : comme une télé, les sous-titres sont PROPOSÉS (détectés) mais ne
      // s'allument seuls qu'en mode « toujours ».
      final best = _bestSubIdx();
      if (best >= 0) _selectSub(best, remember: false);
    }
  }

  Future<void> _saveSubPrefs() async {
    final p = await SharedPreferences.getInstance();
    final s = _subStyle;
    await Future.wait<bool>([
      p.setDouble('cv_sub_size', _subFontSize),
      // Ancienne clé tenue à jour (fond oui / non) : cohérente si une version précédente
      // de l'app relit ces réglages.
      p.setBool('cv_sub_bg', s.bg != SubBg.none),
      p.setInt('cv_sub_voff', _subVOffset),
      p.setInt('cv_sub_align', _subHAlign),
      p.setInt('cv_sub_color', s.color),
      p.setDouble('cv_sub_opacity', s.textOpacity),
      p.setInt('cv_sub_weight', s.weight),
      p.setBool('cv_sub_upper', s.upper),
      p.setString('cv_sub_edge', s.edge.name),
      p.setString('cv_sub_bg_style', s.bg.name),
      p.setDouble('cv_sub_bg_opacity', s.bgOpacity),
      p.setBool('cv_sub_dynamic', s.dyn),
      p.setInt('cv_sub_intensity', s.intensity),
      p.setBool('cv_sub_anim', s.animate),
      p.setString('cv_sub_sounds', s.sounds.name),
      p.setBool('cv_sub_names', s.names),
    ]);
  }

  // Charge le détail série (reprise) → alimente le panneau épisodes + le sélecteur
  // de saison + les boutons ⏮/⏭, et corrige le titre/index de l'épisode courant.
  Future<void> _loadSeriesContext() async {
    if (_api == null || _showKey.isEmpty) return;
    try {
      final d = await _api!.seriesDetail(_showKey);
      if (!mounted) return;
      final all = d.episodes.where((e) => e.filePath.isNotEmpty).toList()
        ..sort((a, b) => a.seasonNumber != b.seasonNumber
            ? a.seasonNumber.compareTo(b.seasonNumber)
            : a.episodeNumber.compareTo(b.episodeNumber));
      final idx = all.indexWhere((e) => e.filePath == _curFile);
      setState(() {
        _seriesDetail = d;
        _episodes = all;
        if (d.name.isNotEmpty) _seriesName = d.name;
        if (idx >= 0) {
          _epIndex = idx;
          _curTitle = '$_seriesName — ${all[idx].code}';
        }
      });
    } catch (_) {}
  }

  // ── Sous-titres ─────────────────────────────────────────────────────────────
  Future<void> _selectSub(int i, {bool remember = true}) async {
    if (i < 0) {
      _stopLiveSubs();
      // (une piste encore en chargement — intégrée, IA — s'arrête d'elle-même : _subSel change)
      setState(() { _subSel = -1; _cues = []; _subLoading = false; _aiSubUpto = -1; });
      if (remember) {
        _rememberTrack(subLabel: '__off__');
        // Coupés par l'utilisateur → restent coupés PARTOUT ensuite (épisode suivant,
        // autres séries, films) : le réglage automatique repasse sur « Jamais ».
        if (_autoMode != 'off') {
          _autoMode = 'off';
          SharedPreferences.getInstance().then((p) {
            p.setString('cv_auto_subs3', 'off');
            p.setString('cv_auto_subs2', 'off');
            p.setBool('cv_auto_subs', false);
          });
          _showToast(tr('Sous-titres coupés : ils ne s’allumeront plus tout seuls'), icon: Icons.subtitles_off_rounded);
          return;
        }
      }
      _showToast(tr('Sous-titres désactivés'), icon: Icons.subtitles_off_rounded);
      return;
    }
    // Piste de la TV EN DIRECT : playlist de sous-titres suivie en continu.
    if (i < _subs.length && (_subs[i] as Map)['live'] == true) return _selectLiveSub(i);
    final s = Map<String, dynamic>.from(_subs[i] as Map);
    // Sous-titres GÉNÉRÉS PAR IA (A1) : transcription à la demande, jamais mémorisée.
    if (s['ai'] == true) return _selectAiSub(i, s);
    final label = '${s['label'] ?? s['name'] ?? ''}';
    if (remember) _rememberTrack(subLabel: label);
    // Déjà préchargé ? → affichage INSTANTANÉ.
    final cached = _subCache[i];
    if (cached != null) {
      setState(() { _subSel = i; _cues = cached; _subLoading = false; });
      _showToast(tr('Sous-titres : {label}', {'label': label}), icon: Icons.subtitles_rounded);
      return;
    }
    // Sinon on charge (le préchargement le rattrapera aussi).
    final url = '${s['url'] ?? ''}';
    setState(() { _subSel = i; _subLoading = true; _cues = []; });
    // Piste intégrée en cours d'extraction : le serveur répond 202 → fetchVtt réessaie,
    // jusqu'à ce que l'utilisateur change de piste ou ferme le lecteur. Chaque 202 porte
    // les répliques DÉJÀ extraites : affichées tout de suite (le reste arrive ensuite).
    var partialShown = false;
    final vtt = await _api!.fetchVtt(url, cancelled: () => !mounted || _subSel != i,
        onPartial: (part, upto) {
          if (!mounted || _subSel != i) return;
          final cues = _parseVtt(part);
          if (cues.isEmpty) return;
          setState(() { _cues = cues; _subLoading = false; });
          if (!partialShown) {
            partialShown = true;
            _showToast(tr('Sous-titres : le reste arrive…'), icon: Icons.subtitles_rounded);
          }
        });
    if (!mounted || _subSel != i) return;
    final cues = _parseVtt(vtt);
    _subCache[i] = cues;
    setState(() { _cues = cues; _subLoading = false; });
    _showToast(cues.isEmpty ? tr('Sous-titres indisponibles') : tr('Sous-titres : {label}', {'label': label}),
        icon: Icons.subtitles_rounded);
  }

  /// Génération des sous-titres IA en cours pour la piste AFFICHÉE (pastille du haut).
  bool get _aiSubGenerating =>
      _aiSubUpto >= 0 && _subSel >= 0 && _subSel < _subs.length && (_subs[_subSel] as Map)['ai'] == true;

  /// Sous-titres GÉNÉRÉS PAR IA (contrat A1) : le serveur transcrit l'audio à partir de la
  /// position demandée (`t` = là où on regarde), jusqu'à la fin puis depuis le début. Tant
  /// que ce n'est pas fini, il répond 202 avec les répliques DÉJÀ prêtes : affichées au fil
  /// de l'eau, avec la pastille « Sous-titres IA · n % ». La piste n'entre dans le cache
  /// qu'une fois COMPLÈTE (200). L'attente dure tant qu'elle reste choisie (film long,
  /// carte graphique occupée) ; elle n'est jamais mémorisée pour la série (choix à la main).
  Future<void> _selectAiSub(int i, Map<String, dynamic> s) async {
    final api = _api;
    final file = _curFile;
    final base = '${s['url'] ?? ''}';
    if (api == null || file == null || base.isEmpty) return;
    final cached = _subCache[i];
    if (cached != null) {
      setState(() { _subSel = i; _cues = cached; _subLoading = false; _aiSubUpto = -1; });
      _showToast(tr('Sous-titres IA prêts'), icon: Icons.auto_awesome_rounded);
      return;
    }
    setState(() { _subSel = i; _subLoading = true; _cues = []; _aiSubUpto = 0; });
    bool gone() => !mounted || _subSel != i || _curFile != file;
    var told = false;
    void tell() {
      if (told || gone()) return;
      told = true;
      _showToast(tr('Sous-titres IA : génération en cours…'), icon: Icons.auto_awesome_rounded);
    }
    // Déjà transcrits (cache disque du serveur) → réponse immédiate : pas d'annonce d'attente.
    final hint = Timer(const Duration(milliseconds: 1200), tell);
    var last = '';
    const maxWait = Duration(hours: 6);
    final started = DateTime.now();
    final vtt = await api.fetchVtt('$base${base.contains('?') ? '&' : '?'}t=${max(0, _absPos)}',
        maxWait: maxWait,
        cancelled: gone,
        onPartial: (part, upto) {
          if (gone()) return;
          last = part;
          tell();
          final cues = _parseVtt(part);
          setState(() {
            _aiSubUpto = upto;
            if (cues.isNotEmpty) {
              _cues = cues;
              _subLoading = false;
            }
          });
        });
    hint.cancel();
    if (gone()) return;
    final cues = _parseVtt(vtt);
    // fetchVtt ne rend une PARTIE qu'au bout du délai : affichée, jamais mise en cache.
    final timedOut = DateTime.now().difference(started) >= maxWait - const Duration(seconds: 15);
    final complete = vtt.isNotEmpty && !(timedOut && vtt == last);
    if (complete && cues.isNotEmpty) _subCache[i] = cues;
    setState(() {
      if (cues.isNotEmpty) _cues = cues;
      _subLoading = false;
      _aiSubUpto = -1;
    });
    if (vtt.isEmpty) {
      _showToast(_cues.isEmpty ? tr('Sous-titres IA indisponibles') : tr('Sous-titres IA interrompus'),
          icon: Icons.subtitles_off_rounded);
    } else if (cues.isEmpty) {
      _showToast(tr('Sous-titres IA : aucune parole détectée'), icon: Icons.auto_awesome_rounded);
    } else {
      _showToast(complete ? tr('Sous-titres IA prêts') : tr('Sous-titres IA partiels'), icon: Icons.auto_awesome_rounded);
    }
  }

  List<_Cue> _parseVtt(String vtt) {
    final cues = <_Cue>[];
    final blocks = vtt.replaceAll('\r\n', '\n').split('\n\n');
    for (final b in blocks) {
      final lines = b.trim().split('\n');
      final ti = lines.indexWhere((l) => l.contains('-->'));
      if (ti < 0) continue;
      final tparts = lines[ti].split('-->');
      if (tparts.length < 2) continue;
      try {
        final start = _ts(tparts[0]);
        final end = _ts(tparts[1].trim().split(' ').first);
        // On GARDE <i> / <b> / <u> (voix off, chansons en italique — SubtitleText les rend) ;
        // toutes les autres balises (voix <v>, couleurs, classes) sont retirées.
        final text = lines.sublist(ti + 1).join('\n')
            .replaceAll(RegExp(r'<(?!/?[ibu]>)[^>]*>', caseSensitive: false), '').trim();
        final bare = text.replaceAll(RegExp(r'</?[ibu]>', caseSensitive: false), '').trim();
        if (bare.isNotEmpty && end > start) cues.add(_Cue(start, end, text));
      } catch (_) {}
    }
    // Triées par début : _curCue cherche par dichotomie.
    cues.sort((a, b) => a.startMs.compareTo(b.startMs));
    // Garde-fou « fichier tout en majuscules » (sous-titres dynamiques), une fois par piste.
    _capsTracks[cues] = SubEmphasis.mostlyCaps(cues.map((c) => c.text));
    return cues;
  }

  int _ts(String s) {
    s = s.trim();
    final p = s.split(':');
    double sec = 0;
    if (p.length == 3) {
      sec = int.parse(p[0]) * 3600 + int.parse(p[1]) * 60 + double.parse(p[2].replaceAll(',', '.'));
    } else if (p.length == 2) {
      sec = int.parse(p[0]) * 60 + double.parse(p[1].replaceAll(',', '.'));
    }
    return (sec * 1000).round();
  }

  // ── Audio ───────────────────────────────────────────────────────────────────
  // Piste audio jouée quand on n'en IMPOSE aucune : celle que le serveur marque
  // (`default` / `selected` sur /api/audio-tracks), ou l'unique piste. null = inconnue —
  // on ne suppose plus « la piste 0 » (fausse coche, rechargement inutile : PUI-21).
  int? _findDefaultAudio(List<dynamic> tracks) {
    for (var i = 0; i < tracks.length; i++) {
      final t = tracks[i];
      if (t is Map && (t['default'] == true || t['selected'] == true)) return i;
    }
    return tracks.length == 1 ? 0 : null;
  }

  Future<void> _selectAudio(int? idx, {bool remember = true}) async {
    // Piste déjà active → rien à recharger. Sans piste imposée (_audioIdx == null), la piste
    // active est celle par défaut du fichier : la « re-choisir » ne doit ni recharger le flux
    // ni faire perdre la lecture directe (qui deviendrait un transcodage).
    // Revenir à la piste par défaut = ne plus IMPOSER de piste (`audio=` absent) : le flux
    // redevient celui d'origine (lecture directe possible) au lieu d'un transcodage inutile.
    final want = (idx != null && idx == _defaultAudio) ? null : idx;
    if (want == _audioIdx) {
      if (remember && idx != null && idx < _audio.length) {
        _rememberTrack(audioLabel: '${(_audio[idx] as Map)['label'] ?? ''}');
      }
      return;
    }
    _audioIdx = want;
    if (idx != null && idx < _audio.length) {
      final t = Map<String, dynamic>.from(_audio[idx] as Map);
      _showToast(tr('Audio : {label}', {'label': t['label'] ?? tr('Piste {n}', {'n': idx + 1})}),
          icon: Icons.multitrack_audio_rounded);
      if (remember) _rememberTrack(audioLabel: '${t['label'] ?? ''}');
    } else if (idx == null) {
      _showToast(tr('Audio : piste par défaut'), icon: Icons.multitrack_audio_rounded);
    }
    await _reloadAt(_absPos); // recharge le flux avec la nouvelle piste
  }

  // ── Navigation épisodes ──────────────────────────────────────────────────────
  // Change d'épisode (panneau, ⏮/⏭, touches média, télécommande distante, enchaînement).
  // Contrat C5 (même comportement que le web) :
  //  · l'épisode QUITTÉ dans son générique (carte affichée, ≥ 92 % ou générique entamé) est
  //    TERMINÉ → sauvé comme fini = marqué « vu » pour ce compte ;
  //  · le nouvel épisode reprend à SA propre position enregistrée (0 s'il est terminé ou
  //    jamais commencé) — avant, il repartait TOUJOURS à 0 et la sauvegarde suivante
  //    écrasait la progression existante (R15 / EP-06).
  // `resume: false` = canal TV (films enchaînés : toujours depuis le début).
  Future<void> _playEpisode(int i, {bool resume = true}) async {
    if (_waitingForRoomHost || i < 0 || i >= _eps.length) return;
    final gen = ++_epGen;
    final leftTot = _total;
    final leftFinished = _autoAdvArmed ||
        isFinishedAt(_absPos, leftTot, creditsStart: _creditsStart);
    _saveProgress(finished: leftFinished);
    final ep = _eps[i];
    // L'ancien flux se tait TOUT DE SUITE (la position du nouvel épisode arrive en ~50 ms,
    // puis le flux s'ouvre) ; ses erreurs de fin de vie ne doivent pas déclencher le secours.
    final old = _video;
    old?.removeListener(_listener);
    try { old?.setVolume(0); old?.pause(); } catch (_) {}
    _seekDebounce?.cancel();
    _resumeGuard?.cancel();
    _cancelKeySeek();
    // Fichier de CET épisode : la copie téléchargée s'il y en a une (hors-ligne, NAS
    // épargné), sinon le flux réseau. (Avant, le lecteur relisait le fichier local du
    // PREMIER épisode pour tout épisode suivant — DEMANDE I5B.)
    final lp = _isChannel ? null : Downloads.instance?.videoPathFor(ep.filePath);
    final dlItem = lp != null ? Downloads.instance?.itemForLocalPath(lp) : null;
    setState(() {
      _epIndex = i;
      _curFile = ep.filePath;
      _localPath = lp;
      _offlineKey = lp != null
          ? (dlItem?.progressKey ?? OfflineProgress.keyFor(filePath: ep.filePath))
          : null;
      _stillWatching = false; _pausedAt = null; _endScreenDismissed = false; _endWasVisible = false;
      _suggestionsAsked = false; _suggestions = const []; _skipKey = null; _loadingImgKey = null;
      _curTitle = _isChannel ? ep.title : '$_seriesName — ${ep.code}';
      _subSel = -1; _cues = []; _audio = []; _subs = []; _audioIdx = null; _defaultAudio = null;
      _chapters = []; _scale = 1.0; _offset = Offset.zero; // reset chapitres + zoom
      _hasPostCredit = false; _pcDismissed = false; _sleepPrompted = false; _lastMove = DateTime.now();
      _subCache.clear();
      // ⚠️ le récap aussi : sans ça, l'épisode suivant héritait du « Passer le récap »
      // du précédent et proposait de sauter une vraie scène.
      _creditsStart = 0; _introStart = 0; _introEnd = 0; _creditsEnd = 0;
      _recapStart = 0; _recapEnd = 0;
      _anchor = 0;   // nouvel épisode → nouveau repère (sinon on hériterait du précédent)
      _bgHandled = false; _restoring = false; _paused = false; _reloadWanted = null;
      _autoAdvCancelled = false; _autoAdvArmed = false; _autoAdvLeftMs = _autoAdvSecs * 1000;
      _endSaved = false; _endCardClosed = false;
      _base = 0; _baseFracMs = 0; _advancing = false; _realDuration = 0; _relMs = 0; _lastCtrlMs = 0;
      _lastSavedPos = 0; _seekedByUser = false; _ignoreBackTicks = 3;   // nouveau fichier
      // Nouveau fichier → secours réinitialisés (HLS compris : un échec HLS sur un épisode
      // ne doit pas condamner les suivants au vieux flux non seekable).
      _fallbackLevel = 0; _recovering = false; _hlsOff = false; _checkedStream = null;
      _adoptedRemux = false;
      // Vraie 4K : définition du NOUVEAU fichier inconnue jusqu'à sa sonde ; la 1080p imposée
      // par l'appareil ne vaut que pour une source 4K (réappliquée par la sonde si besoin).
      _srcW = 0; _srcH = 0; _srcHdr = false;
      if (_capByDevice) { _quality = 'native'; _capByDevice = false; }
      _error = null; _errorCode = '';
      _durHint = ep.runtime > 0 ? ep.runtime * 60 : 0; // repli durée du nouvel épisode
      _reloading = true;   // fige la position / le compte à rebours jusqu'au nouveau flux
    });
    // Hors-ligne et épisode PAS sur l'appareil : inutile d'essayer le réseau.
    if (lp == null && _app.offline && !_isChannel) {
      _setError((tr("Tu es hors-ligne et cet épisode n'est pas téléchargé. Reconnecte-toi au réseau puis réessaie."),
          'Hors-ligne'));
      return;
    }
    // Position propre de l'épisode (C5) + décision direct/transcodage du serveur (C2),
    // demandées EN PARALLÈLE. Épisode téléchargé : la plus fraîche entre le téléphone et
    // le serveur (AppState.startPositionForDownload), comme depuis la fiche.
    final canResume = resume && !_isChannel && _api != null;
    final progF = (canResume && dlItem == null)
        ? _api!.progress(ep.filePath, series: true, timeout: const Duration(seconds: 3))
        : Future<ProgressInfo?>.value(null);
    final localAtF = (canResume && dlItem != null)
        ? _app.startPositionForDownload(dlItem)
            .timeout(const Duration(seconds: 4), onTimeout: () => 0)
            .catchError((Object _) => 0)
        : Future<int>.value(-1);
    final failF = _probeServerDecision(ep.filePath);   // (null pour un fichier local)
    final prog = await progF;
    final localAt = await localAtF;
    final fail = await failF;
    if (!mounted || gen != _epGen) return;
    int at = localAt >= 0 ? localAt : (prog?.resumeAt ?? 0);   // 0 si TERMINÉ (C4 : « Revoir »)
    var d = (prog?.duration ?? 0) > 0 ? prog!.duration : (_realDuration > 0 ? _realDuration : _durHint);
    if (prog == null && canResume && localAt < 0) {
      // Serveur lent / muet sur la progression : on se rabat sur « Reprendre » déjà chargé,
      // plutôt que de repartir à 0 — la sauvegarde suivante ÉCRASERAIT la vraie position.
      try {
        for (final ip in context.read<AppState>().inProgress) {
          if (ip.filePath == ep.filePath) {
            if (!isFinishedAt(ip.position, ip.duration)) at = ip.position;
            if (ip.duration > 0) d = ip.duration;
            break;
          }
        }
      } catch (_) {}
    }
    if (at < 10 || (d > 0 && at >= d - 30)) at = 0;
    // Le garde-fou de _saveProgress protège ainsi la position reprise si le flux redémarre.
    // (Posé AVANT l'éventuelle erreur : « Réessayer » repart de ce repère, pas de 0.)
    _anchor = at;
    _lastSavedPos = at;
    if (fail != null) {
      if (_isChannel && _nextEp != null) { _playEpisode(_epIndex + 1, resume: false); return; }
      _setError(fail);
      return;
    }
    await _reloadAt(at);
    if (!mounted || gen != _epGen) return;
    _publishVideoRoom(position: at);
    _loadTracks();
    if (at > 0) _showToast(tr('Reprise à {t}', {'t': _fmt(at)}), icon: Icons.history_rounded);
  }

  Future<void> _seekToAbs(int absT) async {
    if (_waitingForRoomHost) return;
    final v = _video;
    if (v == null || !v.value.isInitialized || _error != null) return;
    absT = absT.clamp(0, _total > 0 ? _total : absT);
    _publishVideoRoom(position: absT);
    _seekedByUser = true;   // recul VOULU → le garde-fou de _saveProgress le laisse passer
    _ignoreBackTicks = 3;
    // Retour AVANT le déclencheur → la carte « épisode suivant » disparaît et son compte à
    // rebours repartira de zéro au générique (un « Annuler » déjà donné reste valable).
    final tot = _total;
    final trig = _creditsTrigger(tot);
    if (_autoAdvArmed && (trig <= 0 || absT < trig)) {
      _autoAdvArmed = false;
      _autoAdvLeftMs = _autoAdvSecs * 1000;
    }
    if (tot > 0 && absT < tot - 10) { _endSaved = false; _endCardClosed = false; }
    // Retour AVANT le générique : l'écran de fin pourra réapparaître (même après
    // « Regarder le générique »).
    if (trig <= 0 || absT < trig) _endScreenDismissed = false;
    if (!_remux) {
      // Flux direct/local/HLS : seek natif fiable (le flux démarre à 0 → _base = 0).
      _base = 0;
      _baseFracMs = 0;
      await v.seekTo(Duration(seconds: absT));
      _setRel(absT * 1000.0);
      if (mounted) setState(() {});
      return;
    }
    // Flux remux (mkv/avi → fMP4 chunked) : le seek dans le buffer était PEU FIABLE
    // (revenait parfois à la position de départ, ±10s capricieux). On RECHARGE
    // toujours le flux au bon timestamp via ffmpeg -ss → seek exact garanti.
    // Affichage mis à jour tout de suite, rechargement débouncé pour absorber les
    // sauts répétés (+10/+10…) et les drags.
    setState(() { _base = absT; _baseFracMs = 0; _relMs = 0; _lastCtrlMs = 0; _anchor = absT; });
    _seekDebounce?.cancel();
    // Debounce court : l'aperçu image masque déjà la latence ffmpeg (pas plus bas, sinon un
    // drag lance trop de spawns NVENC ; _register_stream tue de toute façon le ffmpeg précédent).
    _seekDebounce = Timer(const Duration(milliseconds: 220), () {
      if (mounted) _reloadAt(absT);
    });
  }

  // ⚠️ UN SEUL rechargement à la fois. Recréer le flux prend une à deux secondes ; si
  // deux rechargements partaient en parallèle (un seek + une reprise, un retour dans
  // l'app pendant un saut…), chacun créait son contrôleur et ne libérait QUE celui qu'il
  // avait capturé : le premier restait vivant et on entendait le film EN DOUBLE, puis
  // tout partait de travers. On sérialise donc, en ne gardant que la dernière cible
  // demandée (les sauts en rafale n'en font plus qu'un).
  bool _reloadBusy = false;
  int? _reloadWanted;
  bool _reloadWantedExact = false;

  Future<void> _reloadAt(int absT, {bool exact = false}) async {
    // Direct : un rechargement repart du bord du direct.
    if (widget.isLiveStream) { _liveBehindBase = 0; _livePauseStart = null; }
    _reloadWanted = absT;
    _reloadWantedExact = exact;
    if (_reloadBusy) return;          // un rechargement tourne : il prendra cette cible
    _reloadBusy = true;
    try {
      while (_reloadWanted != null && mounted) {
        final target = _reloadWanted!;
        final ex = _reloadWantedExact;
        _reloadWanted = null;
        await _doReloadAt(target, exact: ex);
      }
    } finally {
      _reloadBusy = false;
    }
  }

  Future<void> _doReloadAt(int absT, {bool exact = false}) async {
    final old = _video;
    // Coupe IMMÉDIATEMENT le son de l'ancien flux (sinon il continue pendant que le nouveau
    // se prépare → « écran figé mais le son avance »). L'image d'aperçu prend le relais.
    // Ses erreurs de fin de vie (flux coupé) ne doivent pas déclencher le secours.
    old?.removeListener(_listener);
    try { old?.setVolume(0); old?.pause(); } catch (_) {}
    if (mounted) setState(() => _reloading = true);
    try {
      // Même chemin que le lancement : indice HLS + position (seek natif ou t=) — PLAY-02.
      final v = await _openController(absT, exact: exact);
      if (!_paused) v.play();   // on ne relance pas tout seul si l'utilisateur est en pause
      v.addListener(_listener);
      _ackHandoffReady();
    } catch (_) {
      final why = await _diagnoseFailure();     // 502/404/403/injoignable → inutile de réessayer
      if (!mounted) return;
      // Ouverture ratée sans cause définitive (flux pas prêt, serveur occupé) : on retente
      // en silence au même repère avant tout écran d'erreur ou mode compatible.
      if (why == null && !_isChannel && _silentRetry(at: absT)) {
        try { await old?.dispose(); } catch (_) {}
        if (mounted) setState(() => _reloading = false);
        return;
      }
      if (why != null) {
        _setError(why);
      } else if (_recovering || _fallbackLevel >= 1) {
        // Si on est DÉJÀ en mode compatible (ou en train d'y basculer) → plus de recours.
        _setError(_streamFailure);
      } else if (_isChannel && _nextEp != null && !_advancing) {
        _advancing = true;   // CANAL TV : on saute au film suivant
        _playEpisode(_epIndex + 1, resume: false);
      } else if (!_isLocal || (_onSurface && !_surfaceOff)) {
        _recoverPlayback();   // sortie directe → texture ; HLS → flux ffmpeg → mode compatible
      } else {
        _setError(_streamFailure);
      }
    }
    try { await old?.dispose(); } catch (_) {}
    if (mounted) setState(() => _reloading = false);
  }

  void _applyOrientation() {
    final v = _video;
    if (v == null || !v.value.isInitialized) return;
    if (v.value.aspectRatio >= 1.0) {
      SystemChrome.setPreferredOrientations(
          [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    } else {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }
  }

  // `finished: true` = le titre est TERMINÉ (générique atteint, fin du fichier, épisode
  // suivant lancé depuis la carte) → on envoie la durée complète : le serveur le marque
  // « vu » pour ce compte, le retire de « Reprendre », et « Lire » repartira de 0 (C4).
  void _saveProgress({bool finished = false, bool deferred = false}) {
    // CANAL TV : on NE sauve PAS la progression (sinon les films enchaînés par la chaîne
    // s'empilent dans « Reprendre la lecture »). Le live n'a pas de filePath → déjà ignoré.
    if (_isChannel || widget.isLiveStream) return;
    // Rien à identifier : ni chemin serveur, ni téléchargement connu.
    if (_curFile == null && _offlineKey == null) return;
    // On n'exige PLUS un contrôleur vivant : c'est justement quand le flux vient de
    // mourir (arrière-plan, réseau) qu'il faut sauver — le repère `_anchor` fait foi.
    final dur = _total;
    final pos = (finished && dur > 0) ? dur : _absPos;
    if (pos <= 0 || dur <= 0) return;
    // GARDE-FOU : ne JAMAIS remplacer une position sérieuse par un gros retour en
    // arrière qu'on n'a pas demandé (flux qui a redémarré, contrôleur recréé…). Sinon
    // une simple pause suffisait à perdre l'avancement du film. Un recul VOULU (barre de
    // progression, ± 10 s) lève le garde-fou via _seekedByUser.
    if (!finished && !_seekedByUser && _lastSavedPos > 120 && pos < _lastSavedPos - 90) return;
    _seekedByUser = false;
    _lastSavedPos = pos;
    // Sauvegarde UNIQUE via AppState : serveur (film ou épisode), « Reprendre » mis à jour
    // tout de suite, position gardée sur le téléphone pour un fichier téléchargé, et file
    // d'attente si le serveur ne répond pas (poussée au retour en ligne).
    final app = _app, fp = _curFile ?? '', series = widget.isSeries, key = _offlineKey;
    // `playing` = la vidéo défile (ou va défiler : rechargement sans pause voulue).
    final playing = !_paused && ((_video?.value.isPlaying ?? false) || _reloading);
    final sid = _sessionId;
    void send() => app.saveProgress(
        filePath: fp, position: pos, duration: dur, isSeries: series, offlineKey: key,
        sessionId: sid, playing: playing);
    // Depuis dispose() : AppState met « Reprendre » à jour (notifyListeners) — interdit
    // pendant la finalisation de l'arbre → envoi reporté d'une micro-tâche (position et
    // durée déjà figées ci-dessus ; afterPlayback() attend bien cette écriture).
    if (deferred) {
      scheduleMicrotask(send);
    } else {
      send();
    }
  }

  // ── Cycle de vie : quitter l'app / revenir ──────────────────────────────────
  // Un flux remux est un fMP4 « live » non-seekable : quand Android met l'app en
  // arrière-plan, ExoPlayer perd le flux (le ffmpeg serveur s'arrête) et repart de zéro
  // au retour → « je reviens et c'est au début ». On sauve la position AVANT de partir,
  // et on RECHARGE pile à cette position en revenant.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (!mounted || _detached) return;
    switch (state) {
      case AppLifecycleState.inactive:
        // Simple perte de focus (volet de notifications, appel…) : on sécurise la
        // progression, sans rien couper.
        _syncRel();
        _saveProgress();
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _onBackground();
        break;
      case AppLifecycleState.resumed:
        _onForeground();
        break;
      case AppLifecycleState.detached:
        _saveProgress();
        break;
    }
  }

  Future<void> _onBackground() async {
    if (_checkingBackground || _bgHandled) return;
    _syncRel();          // le timer Dart va être gelé → on cale la position d'abord
    _saveProgress();     // filet : même si Android tue l'app, la position est au serveur
    final v = _video;
    final wasPlaying = !_paused && (v?.value.isPlaying == true || v?.value.isBuffering == true);
    _checkingBackground = true;
    // FENÊTRE FLOTTANTE : Android « met l'activité en pause » alors que la vidéo doit
    // continuer → on ne touche à rien.
    bool inPip;
    try {
      inPip = Pip.isActive || await Pip.checkActive();
    } finally {
      _checkingBackground = false;
    }
    if (inPip || !mounted || _detached || CastController.instance.casting ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) return;
    _wasPlayingBg = wasPlaying;
    _bgHandled = true;
    // Le flux est perdu de toute façon : on met en pause pour ne pas laisser ExoPlayer
    // vider son tampon dans le vide (et déclencher une erreur au retour).
    if (_wasPlayingBg) { try { v?.pause(); } catch (_) {} }
  }

  Future<void> _onForeground() async {
    Pip.checkActive();
    if (!_bgHandled || !mounted || _detached) return;
    _bgHandled = false;
    if (CastController.instance.casting || _isLocal) {
      if (_wasPlayingBg) { try { _video?.play(); } catch (_) {} }
      return;
    }
    final v = _video;
    final dead = v == null || !v.value.isInitialized || v.value.hasError;
    // ⚠️ On ne RECHARGE que si c'est vraiment nécessaire. Recharger, c'est un écran noir
    // d'une à deux secondes : hors de question de l'infliger à chaque retour dans l'app.
    //   · lecteur mort → obligatoire ;
    //   · ça jouait et c'est un flux transcodé → il est périmé côté serveur, on recrée ;
    //   · c'était en PAUSE et le lecteur est vivant → on ne touche à RIEN. L'image reste
    //     affichée, et le rechargement se fera au moment où l'utilisateur appuie sur
    //     Lecture (voir _togglePlay), là où l'attente est attendue.
    if (dead || (_remux && _wasPlayingBg)) {
      if (_restoring || _reloadBusy) return;
      _restoring = true;
      final pos = _absPos;
      if (mounted) setState(() => _error = null);
      await _reloadAt(pos, exact: true);
      _restoring = false;
      if (!_wasPlayingBg) { try { _video?.pause(); } catch (_) {} }
    } else if (_wasPlayingBg) {
      try { v.play(); } catch (_) {}   // mp4 direct : reprise native, instantanée
    }
  }

  // Masquage automatique des contrôles après 4 s d'inactivité — JAMAIS en pause (on garde
  // titre, position et bouton Lecture à l'écran, comme Netflix / Prime : PUI-10), ni
  // pendant un repérage à la télécommande ou un glisser de la barre.
  void _armHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(CvMotion.controlsHideTouch, () {
      if (!mounted || !_controls) return;
      if (_paused || _keySeekTarget != null || _dragValue != null) return;
      // Une feuille (réglages, épisodes…) est ouverte par-dessus : on attend sa fermeture.
      if (!_isTopRoute) { _armHide(); return; }
      final v = _video;
      if (v != null && v.value.isInitialized && !v.value.isPlaying && !v.value.isBuffering &&
          !_reloading) {
        return;   // arrêté (fin de fichier, flux en attente) : on laisse les contrôles
      }
      _setControls(false);
    });
  }

  // Affiche / masque les contrôles. `focus` : nœud à focaliser une fois affichés (D-pad).
  void _setControls(bool show, {FocusNode? focus}) {
    if (!mounted) return;
    if (_controls != show) setState(() => _controls = show);
    if (show) {
      _armHide();
      if (focus != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _controls) _requestFocusSafe(focus);
        });
        WidgetsBinding.instance.scheduleFrame();
      }
    } else {
      _hideTimer?.cancel();
      // Le focus était peut-être sur un bouton qui vient d'être retiré de la navigation
      // (ExcludeFocus) : on le rend au lecteur (ou au bouton « Passer » / à la carte),
      // sinon les touches suivantes de la télécommande se perdraient.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _controls) return;
        final pf = FocusManager.instance.primaryFocus;
        if (pf == _skipFocus || pf == _nextFocus || pf == _cancelFocus) return;
        if (_isTopRoute) _requestFocusSafe(_defaultFocusTarget());
      });
    }
  }

  // Nœud qui doit avoir le focus quand rien d'autre ne le réclame.
  FocusNode _defaultFocusTarget() {
    if (_error != null) return _retryFocus;
    if (_sleepPrompted) return _sleepFocus;
    if (_pauseSceneVisible && _controls) return _playFocus;
    if (_endWasVisible) return _endFocus;
    if (_cardVisible && !_locked) return _nextFocus;
    if (_skipVisible && !_controls) return _skipFocus;
    return _rootFocus;
  }

  // requestFocus seulement si le nœud est bien dans l'arbre (sinon on retombe sur le lecteur).
  void _requestFocusSafe(FocusNode n) {
    if (n.context != null && n.canRequestFocus) {
      n.requestFocus();
    } else if (_rootFocus.context != null) {
      _rootFocus.requestFocus();
    }
  }

  // Toast du lecteur : pilule en haut (TV : en haut à droite), icône Material + texte,
  // fondu + glissement, 1,6 s, sans emoji ni flou (PUI-19). Jamais dans la fenêtre PiP.
  void _showToast(String msg, {IconData? icon}) {
    if (!mounted || Pip.isActive) return;
    setState(() {
      _toast = msg;
      _toastIcon = icon;
      _toastSeq++;
    });
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  // « Vous regardez ? » : toute touche ou tout toucher la ferme (les contrôles reviennent).
  void _dismissStill() {
    if (_paused) _pausedAt = DateTime.now();
    if (!_stillWatching) return;
    _swallowTapUntil = DateTime.now().add(const Duration(milliseconds: 600));
    setState(() { _stillWatching = false; _controls = true; });
    _hideTimer?.cancel();
  }

  void _toggleControls() => _setControls(!_controls);

  // PAUSE volontaire (bouton, OK, touche média, PiP, minuteurs) : on la RETIENT (_paused),
  // pour qu'un rechargement (piste, qualité, retour dans l'app) ne relance pas tout seul.
  void _pauseVideo() {
    if (_waitingForRoomHost) return;
    final v = _video;
    _resumeGuard?.cancel();
    _paused = true;
    _liveMarkPause();
    _publishVideoRoom(playing: false);
    _pausedAt = DateTime.now();   // « Vous regardez ? » au bout de 10 s
    try { v?.pause(); } catch (_) {}
    _saveProgress(); // sécurise la progression à la pause
    // En pause, les contrôles RESTENT affichés (pas dans la fenêtre PiP : trop petite).
    if (mounted && !Pip.isActive) {
      _hideTimer?.cancel();
      if (!_controls) setState(() => _controls = true);
    }
  }

  void _resumeVideo() {
    if (_waitingForRoomHost || _awaitingHandoff) return;
    final v = _video;
    if (v == null) return;
    _paused = false;
    _liveMarkResume();
    _publishVideoRoom(playing: true);
    _pausedAt = null;
    if (_stillWatching) setState(() => _stillWatching = false);
    // Contrôleur mort pendant la pause (flux transcodé coupé côté serveur, erreur réseau) :
    // on le recrée pile au repère au lieu d'appeler play() dans le vide.
    if (!v.value.isInitialized || v.value.hasError) {
      _reloadAt(_absPos, exact: true);
      _armHide();
      return;
    }
    // REPRISE : on essaie D'ABORD une reprise NATIVE (le buffer ExoPlayer en avant du point de
    // pause est intact → repart instantanément, plus de re-tampon systématique). Repli sur un
    // reload SEULEMENT si, après ~1 s, la lecture n'a pas réellement repris (buffer live vidé).
    v.play();
    if (_remux) {
      _resumeGuard?.cancel();
      // Filet CONSERVATEUR : on ne recharge QUE si, après ~1,2 s, ExoPlayer n'est pas reparti
      // en lecture (isPlaying==false = flux live vraiment mort). Un flux remux garde souvent
      // une position « figée » même en lecture → ne pas s'y fier. Les blocages en tampon sont
      // déjà gérés par _checkNetwork (reload après 3 bufferings).
      _resumeGuard = Timer(const Duration(milliseconds: 1200), () {
        final vv = _video;
        if (!mounted || vv == null || _reloading || !vv.value.isInitialized) return;
        if (!vv.value.isPlaying && !_paused) _reloadAt(_absPos, exact: true);
      });
    }
    _armHide();
  }

  void _togglePlay() {
    if (_awaitingHandoff) return;
    final v = _video;
    // Écran d'erreur affiché : une touche média, la télécommande distante ou le PiP ne
    // doivent pas relancer (en cachette, derrière le panneau) un flux mort ou celui de
    // l'épisode précédent — c'est « Réessayer » qui relance.
    if (v == null || _error != null) return;
    // Pendant un rechargement — ou le PREMIER chargement (contrôleur pas encore initialisé,
    // sans erreur) — on retient juste l'intention : le nouveau flux la respecte. Sinon une
    // touche média pressée pendant le chargement lançait un 2e contrôleur en parallèle.
    if (_reloading || (!v.value.isInitialized && !v.value.hasError)) {
      setState(() => _paused = !_paused);
      _showToast(_paused ? tr('Pause') : tr('Lecture'),
          icon: _paused ? Icons.pause_rounded : Icons.play_arrow_rounded);
      return;
    }
    if (CvTokens.of(context).isTv ? !_paused : v.value.isPlaying) {
      _pauseVideo();
    } else {
      _resumeVideo();
    }
  }

  void _skip(int s) { _seekToAbs(_absPos + s); _armHide(); }

  bool _liveDvr = false;
  // Retour en arrière : retard sur le direct (s) = base + durée de la pause en cours.
  double _liveBehindBase = 0;
  DateTime? _livePauseStart;
  DateTime _liveOpenedAt = DateTime.now();
  DateTime _liveKeyLast = DateTime(0);
  Timer? _liveHoldTimer, _recSaveTimer;
  bool get _canBufferLive => widget.isLiveStream && widget.streamUrl.contains('/api/livetv/stream/');

  Future<void> _setLiveBuffer(bool enabled) async {
    if (!_canBufferLive || _reloading) return;
    _liveDvr = enabled;
    await _reloadAt(0);
    if (enabled) _liveOpenedAt = DateTime.now();
    if (mounted && enabled) _showToast(tr('Retour en arrière activé'), icon: Icons.history);
  }

  Future<void> _rewindLive() => _liveSeek(-30);

  // Épisode suivant demandé explicitement (bouton, carte, touche média « suivant »).
  void _playNext() {
    if (_nextEp == null) return;
    _advancing = true;
    _playEpisode(_epIndex + 1);
  }

  // Sortie RÉELLE du lecteur (≠ minimiser) : « Quitter la lecture », « Retour » de l'écran
  // d'erreur, touche Stop. La progression est sauvée par dispose().
  void _exitPlayer() {
    _cancelKeySeek();
    if (mounted) Navigator.of(context).pop();
  }

  // ── TÉLÉCOMMANDE (Android TV) / CLAVIER ─────────────────────────────────────
  // Touches reçues par le lecteur (nœud racine) — elles remontent depuis le bouton
  // focalisé : un bouton qui les traite (OK) les consomme avant nous.
  //  · touches MÉDIA : toujours (lecture/pause, avance/retour rapide, suivant, stop) ;
  //  · contrôles MASQUÉS : OK = lecture/pause, ←/→ = ±10 s avec aperçu (maintien =
  //    accélération), ↑/↓ = afficher les contrôles ; toute touche les fait apparaître ;
  //  · contrôles VISIBLES : navigation standard entre les rangées (flèches = focus,
  //    OK = activer) ; on ne fait que garder les contrôles affichés.
  // Retour est géré par PopScope (_onBack) : il ferme d'abord ce qui est ouvert.
  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final k = e.logicalKey;
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final down = e is KeyDownEvent;
    _keyMode = true;
    _lastMove = DateTime.now();   // une touche pressée = quelqu'un d'éveillé (détection veille)
    // ── Touches MÉDIA ──
    if (k == LogicalKeyboardKey.mediaPlayPause) {
      if (down) _mediaToggle();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaPlay) {
      if (down) {
        if (CvTokens.of(context).isTv) { _resumeVideo(); _setControls(true); }
        else if (!(_video?.value.isPlaying ?? false)) { _mediaToggle(); }
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaPause) {
      if (down) {
        if (CvTokens.of(context).isTv) { _pauseVideo(); _setControls(true); }
        else if (_video?.value.isPlaying ?? false) { _mediaToggle(); }
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaFastForward || k == LogicalKeyboardKey.mediaRewind) {
      _keySeekStep(k == LogicalKeyboardKey.mediaFastForward ? 1 : -1, repeat: !down);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackNext || (CvTokens.of(context).isTv && k == LogicalKeyboardKey.channelUp)) {
      if (down) _playNext();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackPrevious || (CvTokens.of(context).isTv && k == LogicalKeyboardKey.channelDown)) {
      if (down && _hasEps && _epIndex > 0) _playEpisode(_epIndex - 1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaStop) {
      if (down) _exitPlayer();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape) {
      if (down) Navigator.of(context).maybePop();   // → PopScope → _onBack
      return KeyEventResult.handled;
    }
    // Écran d'erreur, « Toujours là ? », chargement : leurs boutons ont le focus →
    // navigation standard.
    if (_error != null || _sleepPrompted || !_ready) return KeyEventResult.ignored;
    // Écran de fin : navigation standard entre Revoir / Retour / suggestions.
    if (_endWasVisible) return KeyEventResult.ignored;
    if (CvTokens.of(context).isTv && k == LogicalKeyboardKey.info) {
      if (down) _showTitleInfo();
      return KeyEventResult.handled;
    }
    // « Vous regardez ? » : n'importe quelle touche la ferme et rend les contrôles.
    if (_stillWatching) {
      if (down) { _dismissStill(); _setControls(true, focus: _scrubFocus); }
      return KeyEventResult.handled;
    }
    if (_paused) _pausedAt = DateTime.now();   // on est là : pas de « Vous regardez ? »
    if (k == LogicalKeyboardKey.contextMenu) {
      if (down) _showSettings();
      return KeyEventResult.handled;
    }
    final isOk = k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter || k == LogicalKeyboardKey.gameButtonA ||
        k == LogicalKeyboardKey.space;
    final isLR = k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight;
    final isUD = k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown;
    final pf = FocusManager.instance.primaryFocus;
    final onRoot = pf == null || pf == _rootFocus;
    final onCard = pf == _nextFocus || pf == _cancelFocus;
    if (!_chromeShown) {
      if (isOk) {
        if (!onRoot) return KeyEventResult.ignored;   // « Passer » / carte : activation standard
        // §7.4.8 : OK AFFICHE les contrôles et focalise Lecture/Pause, SANS changer l'état
        // de lecture (un 2e OK met en pause). Touches média : lecture/pause directe.
        if (down) _setControls(true, focus: _playFocus);
        return KeyEventResult.handled;
      }
      if (isLR) {
        if (onCard) return KeyEventResult.ignored;    // ←/→ entre « Épisode suivant » et « Regarder le générique »
        _keySeekStep(k == LogicalKeyboardKey.arrowRight ? 1 : -1, repeat: !down);
        return KeyEventResult.handled;
      }
      if (isUD && onCard) return KeyEventResult.ignored; // ↑/↓ entre les deux boutons de la carte TV.
      if (isUD || k == LogicalKeyboardKey.info) {
        // ↑ = contrôles (focus sur la barre) ; ↓ = directement la rangée d'actions (§7.4).
        if (down) {
          _setControls(true,
              focus: k == LogicalKeyboardKey.arrowDown && _actionsFocus.context != null ? _actionsFocus :
                CvTvPlayerFocus.timelineOrPlay(_scrubFocus, _playFocus));
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    // Contrôles VISIBLES : on les garde affichés tant qu'on navigue.
    _armHide();
    // Direct : ←/→ sur la barre du direct (« Direct » focalisé) = 30 s en arrière / en avant.
    if (widget.isLiveStream && isLR && pf == _scrubFocus) {
      _keySeekStep(k == LogicalKeyboardKey.arrowRight ? 1 : -1, repeat: !down);
      return KeyEventResult.handled;
    }
    if (CvTokens.of(context).isTv && CvTvPlayerFocus.move(k, paused: _pauseSceneVisible,
        settings: _settingsFocus, info: _infoFocus, exit: _exitFocus, play: _playFocus, rewind: _rewindFocus,
        forward: _forwardFocus, scrub: _scrubFocus, actions: _actionsFocus,
        restart: _restartFocus, episodes: _pauseEpisodesFocus)) {
      return KeyEventResult.handled;
    }
    if (onRoot && (isOk || isLR || isUD)) {
      // Rien de focalisé dans les contrôles (affichés au doigt) : on entre dans la barre.
      if (isOk) {
        if (down) {
          if (_keySeekTarget != null) { _commitKeySeek(); } else { _togglePlay(); }
        }
      } else if (isLR) {
        _keySeekStep(k == LogicalKeyboardKey.arrowRight ? 1 : -1, repeat: !down);
      } else if (down) {
        _requestFocusSafe(k == LogicalKeyboardKey.arrowDown && _actionsFocus.context != null ? _actionsFocus :
          _pauseSceneVisible ? _playFocus : CvTvPlayerFocus.timelineOrPlay(_scrubFocus, _playFocus));
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // Lecture/pause par touche média : on montre l'état (les contrôles restent en pause).
  void _mediaToggle() {
    _togglePlay();
    if (!_controls) _setControls(true);
  }

  // Barre de lecture focalisée : ←/→ = repérage avec aperçu (maintien = accélération),
  // OK = valider le repérage (ou lecture/pause). ↑/↓ ne sont PAS traités → ils passent à
  // la navigation entre rangées SANS modifier la position (PUI-03 : l'ancien Slider
  // décalait le film de 5 % à chaque ↑/↓, un piège de focus).
  KeyEventResult _onScrubKey(FocusNode node, KeyEvent e) {
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
      if (e is KeyUpEvent) return KeyEventResult.handled;
      _keyMode = true;
      _keySeekStep(k == LogicalKeyboardKey.arrowRight ? 1 : -1, repeat: e is KeyRepeatEvent);
      return KeyEventResult.handled;
    }
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter || k == LogicalKeyboardKey.gameButtonA) {
      _keyMode = true;
      if (_keySeekTarget != null) {
        _commitKeySeek();
      } else {
        _togglePlay();
      }
      _armHide();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // Un pas de repérage à la télécommande. Appuis successifs = +10 s cumulés ; MAINTIEN =
  // accélération (10 s, puis 30 s après 1,5 s, puis 60 s après 4 s), cadence bornée à
  // ~7 pas/s quel que soit le taux de répétition du boîtier. La cible s'affiche (vignette +
  // temps) et le seek ne part qu'au relâchement (~0,9 s sans appui) ou sur OK.
  void _keySeekStep(int dir, {bool repeat = false}) {
    if (widget.isLiveStream) {
      // Direct : ←/→ (et ◀◀/▶▶) = 30 s dans la mémoire du direct ; maintien = 1 pas / 0,45 s.
      final now = DateTime.now();
      if (repeat && now.difference(_liveKeyLast).inMilliseconds < 450) return;
      _liveKeyLast = now;
      if (!_controls) _setControls(true);
      _liveSeek(dir * 30);
      return;
    }
    final v = _video;
    if (v == null || !v.value.isInitialized || widget.isLiveStream || _reloading || _error != null) return;
    final now = DateTime.now();
    if (!repeat || _keySeekStart == null) {
      _keySeekStart = now;
    } else if (now.difference(_keySeekLast).inMilliseconds < 140) {
      return;
    }
    _keySeekLast = now;
    final held = now.difference(_keySeekStart!).inMilliseconds;
    final step = !repeat ? 10 : (held < 1500 ? 10 : (held < 4000 ? 30 : 60));
    final tot = _total;
    var t = (_keySeekTarget ?? _absPos) + dir * step;
    if (t < 0) t = 0;
    if (tot > 0 && t > tot - 1) t = tot - 1;
    setState(() {
      _keySeekTarget = t;
      _dragValue = t.toDouble();   // réutilise l'aperçu vignette du glisser
      _controls = true;
    });
    _hideTimer?.cancel();
    if (!_scrubFocus.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controls) _requestFocusSafe(_scrubFocus);
      });
    }
    _keySeekCommit?.cancel();
    _keySeekCommit = Timer(const Duration(milliseconds: 900), _commitKeySeek);
  }

  void _commitKeySeek() {
    _keySeekCommit?.cancel();
    final t = _keySeekTarget;
    if (t == null || !mounted) return;
    setState(() { _keySeekTarget = null; _dragValue = null; });
    _seekToAbs(t);
    _armHide();
  }

  void _cancelKeySeek() {
    _keySeekCommit?.cancel();
    if (_keySeekTarget != null && mounted) {
      setState(() { _keySeekTarget = null; _dragValue = null; });
    }
  }

  // Touche RETOUR (système / télécommande). Au D-pad, elle ferme d'abord ce qui est
  // ouvert — aperçu de repérage, carte « épisode suivant », contrôles — puis minimise.
  // Au doigt : minimise directement (comme avant).
  void _onBack() {
    if (_keySeekTarget != null) { _cancelKeySeek(); _armHide(); return; }
    // Écran verrouillé : Retour ne fait pas sortir (c'est tout l'intérêt du cadenas).
    if (_locked) {
      _showToast(tr('Appui long sur le cadenas pour déverrouiller'), icon: Icons.lock_rounded);
      return;
    }
    if (_stillWatching) { _dismissStill(); _setControls(true, focus: _scrubFocus); return; }
    // Écran de fin : Retour = on quitte (retour à la fiche), comme Netflix.
    if (_endWasVisible && _error == null) { _exitPlayer(); return; }
    if (_keyMode && _ready && _error == null) {
      if (_showAutoAdv) {
        setState(() => _autoAdvCancelled = true);
        _requestFocusSafe(_rootFocus);
        return;
      }
      if (_controls && !_paused) { _setControls(false); return; }
    }
    if (CvTokens.of(context).isTv) { _exitPlayer(); } else { _minimize(); }
  }

  // HUB : commande reçue d'une télécommande distante (autre appareil du foyer).
  void _onRemote() {
    final c = DeviceHub.instance.remoteControl.value;
    if (c == null || !mounted) return;
    final v = _video;
    switch ('${c['action']}') {
      case 'pause':
        if (v?.value.isPlaying ?? false) _togglePlay();
        break;
      case 'resume':
        if (!(v?.value.isPlaying ?? true)) _togglePlay();
        break;
      case 'toggle':
        _togglePlay();
        break;
      case 'seek':
        _seekToAbs((c['position'] as num?)?.toInt() ?? _absPos);
        break;
      case 'next':
        _playNext();
        break;
      case 'prev':
        if (_hasEps && _epIndex > 0) _playEpisode(_epIndex - 1);
        break;
      case 'stop':
        _minimize();
        break;
    }
  }

  // « Envoyer sur un écran » : bascule la lecture en cours vers un autre appareil du foyer.
  Future<void> _sendToScreen() async {
    final file = _curFile;
    if (file == null || _isChannel || widget.videoRoom != null ||
        _awaitingHandoff || CastController.instance.casting) {
      return;
    }
    if (_subSel >= 0 && _subSel < _subs.length && PlaybackHandoff.subtitleKey(_subs[_subSel]) == null) {
      _showToast(tr('Cette piste de sous-titres ne peut pas être transférée.'), icon: Icons.info_outline);
      return;
    }
    final media = <String, dynamic>{
      'kind': widget.isSeries ? 'episode' : 'movie',
      'file_path': file,
      'title': _curTitle,
      'is_series': widget.isSeries,
      'show_key': _showKey,
      'tmdb_id': widget.isSeries ? (_seriesDetail?.tmdbId ?? widget.tmdbId) : widget.tmdbId,
      'duration': _total,
      'poster': '',
    };
    var wasPlaying = false;
    final target = await showSendToDeviceSheet(context, media: media, position: _absPos,
        overVideo: true, transfer: (
      snapshot: () {
        _syncRel();
        wasPlaying = !_paused && !_endWasVisible;
        return {
          ...media,
          'position': _ready ? max(0, _absMs) / 1000 : _absPos,
          'playing': wasPlaying,
          'audio': _audioIdx,
          'subtitle': _subSel >= 0 && _subSel < _subs.length
              ? PlaybackHandoff.subtitleKey(_subs[_subSel]) : null,
        };
      },
      current: () => mounted && _curFile == file,
      hold: () async {
        _pauseVideo();
        await _video?.pause();
      },
      restore: () { if (mounted && _curFile == file && wasPlaying) _resumeVideo(); },
    ));
    if (!mounted || target == null || _curFile != file) return;
    CvToast.show(context, tr('Lecture transférée sur {name}', {'name': target['name']}), kind: CvToastKind.success);
    _exitPlayer();
  }

  void _ackHandoffReady() {
    if (_awaitingHandoff && _ready && _handoffTracksReady) widget.handoff?.ready(true);
  }

  Future<void> _awaitHandoff(PlaybackHandoff transfer) async {
    final committed = await transfer.decision;
    if (!mounted) return;
    _awaitingHandoff = false;
    if (committed) {
      if (transfer.playing) _resumeVideo();
    } else if (_isTopRoute) {
      _exitPlayer();
    }
  }

  // Double-tap (gauche=−10s, droite=+10s) : cumule les taps puis applique UN seul
  // seek (évite les rechargements en rafale sur les flux remux). Retour visuel façon
  // YouTube via _seekRipple.
  void _doubleTapSeek(bool forward) {
    const step = 10;
    setState(() {
      if (_seekRipple == 0 || _rippleRight != forward) {
        _seekRipple = 0;
        _rippleBase = _absPos;
        _rippleRight = forward;
      }
      _seekRipple += forward ? step : -step;
    });
    _rippleTimer?.cancel();
    _rippleTimer = Timer(const Duration(milliseconds: 480), () {
      if (!mounted) return;
      _seekToAbs(_rippleBase + _seekRipple);
      setState(() => _seekRipple = 0);
    });
    if (!_controls) _armHide();
  }

  String _fmt(int sec) {
    if (sec < 0) sec = 0;
    final h = sec ~/ 3600, m = (sec % 3600) ~/ 60, s = sec % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  // Précharge en FOND toutes les vignettes d'aperçu (~150, pas régulier) pour que
  // le seek les affiche instantanément. Séquentiel + throttle → ménage le NAS.
  Future<void> _prefetchFrames(String file, int durationSec) async {
    if (durationSec <= 0 || _api == null) return;
    var step = (durationSec / 150).round();
    step = ((step / 5).round() * 5).clamp(5, 60); // arrondi 5 s, borné 5..60
    _frameStep = step;
    await Future.delayed(const Duration(seconds: 6)); // laisse la lecture démarrer
    for (var t = 0; t < durationSec; t += step) {
      if (!mounted || _curFile != file) return; // stop si on change d'épisode
      try {
        await precacheImage(CachedNetworkImageProvider(_api!.frameUrl(file, t.toDouble())), context);
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 110)); // throttle (ménage le NAS)
    }
  }

  // Diffusion démarrée depuis le lecteur : on QUITTE le lecteur (paysage) — la diffusion
  // CONTINUE via la barre globale + l'écran de contrôle portrait (état = CastController,
  // persiste partout dans l'app). Façon Plex.
  void _onCastStarted() {
    _video?.pause();
    final nav = Navigator.of(context);
    nav.pop();                            // ferme le lecteur
    nav.push(NowCastingScreen.route());   // écran de contrôle
  }

  // Si une session Cast est DÉJÀ connectée (ex. connectée depuis l'accueil), on diffuse ce
  // film au lieu de le lire localement (façon Plex). Renvoie true si la diffusion a démarré.
  Future<bool> _maybeAutoCast() async {
    // On ne détourne vers la TV QUE si l'utilisateur a explicitement armé la diffusion
    // (bouton Cast / connexion). Une session Chromecast fantôme ne doit plus voler la
    // lecture locale (« la TV charge puis rien » alors qu'on ne caste plus vraiment).
    if (!CastController.instance.armed || !castConnected ||
        CastController.instance.casting || !mounted || _isLocal) {
      return false;
    }
    final ok = await CastController.instance.castMedia(
        url: _castUrlAt(_absPos), title: _curTitle, startAbs: _absPos, total: _total, image: _castImage,
        urlAt: _castUrlBuilder());
    if (ok && mounted) { _onCastStarted(); return true; }
    return false;
  }

  // RETOUR = on MINIMISE (le film continue en petit en bas, façon Plex/YouTube) au lieu de
  // fermer. Le contrôleur est confié au VideoService ; toucher la barre ré-ouvre le plein
  // écran à la même position. Si rien n'est prêt (erreur / pas encore initialisé) → on ferme.
  void _minimize() {
    final v = _video;
    // Rien à minimiser (erreur / pas encore prêt) → on SORT vraiment. pop() est impératif :
    // il ignore le PopScope(canPop:false) (maybePop, lui, serait bloqué → écran figé).
    if (v == null || !v.value.isInitialized || _error != null) {
      Navigator.of(context).pop();
      return;
    }
    _cancelKeySeek();
    _saveProgress();
    v.removeListener(_listener);
    Pip.setAuto(enabled: false);
    // Valeurs CAPTURÉES (surtout pas `this`, qui va être disposé) pour reconstruire le
    // plein écran à l'identique quand on ré-agrandit.
    // (fichier local de l'épisode EN COURS ; en flux réseau, l'URL est reconstruite depuis
    //  capFile par le lecteur rouvert — widget.streamUrl ne sert qu'en repli)
    final capFile = _curFile, capLocal = _localPath, capUrl = widget.streamUrl;
    final capTitle = _curTitle, capName = _seriesName;
    final capEps = _episodes, capIdx = _epIndex, capDetail = _seriesDetail;
    final capShowKey = _showKey.isNotEmpty ? _showKey : null, capSeries = widget.isSeries;
    final capTmdb = widget.tmdbId, capChannel = widget.channelName, capLive = widget.isLiveStream;
    final capLiveId = widget.liveChannelId;
    final capTotal = _total;
    final capApp = _app;
    final capOfflineKey = _offlineKey;
    final capIsChannel = _isChannel;
    final capRemux = _remux;
    final capSession = _sessionId;   // le mini-lecteur continue la MÊME session (R13)
    final capOnPos = widget.onPositionSave;
    VideoService.instance.attach(
      controller: v,
      title: capTitle,
      remux: capRemux,
      absPos: _absPos,
      total: capTotal,
      // Le film continue en mini-lecteur → la progression doit continuer à être
      // sauvegardée (sinon la reprise revenait à l'instant où on avait minimisé).
      // Même chemin que le plein écran (AppState) : fichier téléchargé compris.
      save: capOnPos != null
          ? (pos, tot) { if (pos > 0) capOnPos(pos); }
          : ((capFile == null && capOfflineKey == null) || capIsChannel || capLive)
          ? null
          : (pos, tot) {
              if (pos <= 0 || tot <= 0) return;
              // Micro-tâche : VideoService.close() sauve depuis l'initState d'un NOUVEAU
              // lecteur (en plein build) — AppState ne doit pas notifier à ce moment-là.
              final playing = VideoService.instance.playing;
              scheduleMicrotask(() => capApp.saveProgress(filePath: capFile ?? '', position: pos,
                  duration: tot, isSeries: capSeries, offlineKey: capOfflineKey,
                  sessionId: capSession, playing: playing));
            },
      reopen: (ctrl, startAt) => PlayerScreen(
        streamUrl: capUrl,
        title: capTitle,
        localPath: capLocal,
        filePath: capFile,
        startAt: startAt,
        durationHint: capTotal,
        isSeries: capSeries,
        episodes: capEps,
        episodeIndex: capIdx,
        seriesName: capName,
        seriesDetail: capDetail,
        showKey: capShowKey,
        tmdbId: capTmdb,
        channelName: capChannel,
        isLiveStream: capLive,
        liveChannelId: capLiveId,   // sous-titres du direct retrouvés à l'agrandissement
        adoptController: ctrl,   // reprise instantanée (pas de rechargement)
        adoptRemux: capRemux,
        playbackSessionId: capSession,
        onPositionSave: capOnPos,
      ),
    );
    _detached = true;
    _video = null;   // on ne possède plus le contrôleur → dispose ne le tuera pas
    if (mounted) Navigator.of(context).pop();   // impératif : bypasse le PopScope(canPop:false)
  }

  @override
  void dispose() {
    _liveHoldTimer?.cancel();
    _recSaveTimer?.cancel();
    if (!_detached && widget.onPositionSave != null) {
      final p = _absPos;
      if (p > 0) widget.onPositionSave!(p);
    }
    if (_awaitingHandoff) widget.handoff?.ready(false);
    _closeVideoRoomPlayback();
    WidgetsBinding.instance.removeObserver(this);
    _saveTimer?.cancel();
    _hideTimer?.cancel();
    _toastTimer?.cancel();
    _rippleTimer?.cancel();
    _posTimer?.cancel();
    _seekDebounce?.cancel();
    _resumeGuard?.cancel();
    _keySeekCommit?.cancel();
    _accelSub?.cancel();
    _sleepCheckTimer?.cancel();
    _gaugeTimer?.cancel();
    _liveSubs?.dispose();   // TV en direct : plus de sondage des sous-titres
    // Les boutons de la fenêtre PiP ne doivent plus viser ce lecteur disposé.
    if (Pip.onAction == _onPipAction) Pip.onAction = null;
    for (final node in _actionNodes.values) { node.dispose(); }
    for (final n in [_rootFocus, _scrubFocus, _skipFocus, _nextFocus, _cancelFocus, _retryFocus, _sleepFocus,
        _actionsFocus, _endFocus, _playFocus, _settingsFocus, _infoFocus, _exitFocus, _rewindFocus,
        _forwardFocus, _restartFocus, _pauseEpisodesFocus]) {
      n.dispose();
    }
    // Luminosité réglée au doigt : elle ne vaut que pour le film → rendue au système.
    if (_brightTouched) unawaited(_NativeAv.setBrightness(-1));
    DeviceHub.instance.remoteControl.removeListener(_onRemote);
    DeviceHub.instance.localVideo = null;   // ce lecteur ne joue plus rien
    VideoService.exitFullscreen();   // la veille aerial peut de nouveau s'armer
    // Sortie dans le générique (règle unique C4 : 92 % ou début du générique connu) → on
    // l'envoie TERMINÉ (position = durée) : vu pour ce compte, « Revoir » depuis le début.
    // (Fichier téléchargé compris : sa position reste sur le téléphone — reprise hors-ligne.)
    if ((_curFile != null || _offlineKey != null) && !_detached) {
      _saveProgress(finished: isFinishedAt(_absPos, _total, creditsStart: _creditsStart), deferred: true);
    }
    Pip.setAuto(enabled: false);   // plus de film ouvert → pas de PiP auto
    WakelockPlus.disable();
    // Retour aux barres système de l'app (edge-to-edge, barres visibles) — politique unique
    // de la coque (apk-coque-17) : sinon la barre de navigation restait masquée après un film.
    SystemUiPolicy.app();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    _video?.removeListener(_listener);
    _video?.dispose();
    _tick.dispose();
    super.dispose();
  }

  // ── Détection d'endormissement (accéléromètre, intelligent, en soirée) ──────
  Future<void> _startSleepDetection() async {
    final p = await SharedPreferences.getInstance();
    _sleepDetectOn = p.getBool('cv_sleep_detect') ?? true;
    _sleepHour = p.getInt('cv_sleep_hour') ?? 23;
    // TV / boîtier : pas d'accéléromètre (et on ne tient pas une télé en main) → sans
    // mouvement mesurable, la détection mettait le film en pause au bout de 10 min, la nuit.
    if (!_sleepDetectOn || !mounted || DeviceProfile.isTv) return;
    _lastMove = DateTime.now();
    _accelSub = accelerometerEventStream().listen((e) {
      final mag = sqrt(e.x * e.x + e.y * e.y + e.z * e.z);
      if ((mag - _lastAccelMag).abs() > 0.55) _lastMove = DateTime.now(); // bougé
      _lastAccelMag = mag;
    }, onError: (Object _) {
      // Capteur absent / refusé : on coupe la détection plutôt que de conclure « endormi ».
      _sleepDetectOn = false;
      _accelSub?.cancel();
      _sleepCheckTimer?.cancel();
    });
    _sleepCheckTimer = Timer.periodic(const Duration(seconds: 30), (_) => _onSleepCheck());
  }

  void _onSleepCheck() {
    if (!_sleepDetectOn || _sleepPrompted) return;
    final v = _video;
    if (v == null || !v.value.isInitialized || !v.value.isPlaying) return;
    final now = DateTime.now();
    // Seulement la nuit (>= heure configurée, ou avant 5 h).
    if (!(now.hour >= _sleepHour || now.hour < 5)) return;
    if (now.difference(_lastMove).inMinutes >= 10) {
      _pauseVideo();
      setState(() { _sleepPrompted = true; _controls = true; });
    }
  }

  void _dismissSleep() {
    setState(() { _sleepPrompted = false; _lastMove = DateTime.now(); });
    _resumeVideo();   // (recrée le flux s'il est mort pendant la longue pause)
    _armHide();
  }

  @override
  Widget build(BuildContext context) {
    _route = ModalRoute.of(context);
    _syncOverlayFocus();
    final m = PlayerMetrics.of(context);
    return PopScope(
      // Retour système = MINIMISER (mini-lecteur en bas) au lieu de fermer le film ; au
      // D-pad, il ferme d'abord l'aperçu / la carte / les contrôles (voir _onBack).
      canPop: false,
      onPopInvokedWithResult: (didPop, _) { if (!didPop) _onBack(); },
      child: Listener(
        // Un doigt sur l'écran = on n'est plus « à la télécommande » ; il ferme aussi
        // « Vous regardez ? » (et repousse son apparition tant qu'on interagit).
        onPointerDown: (_) {
          _keyMode = false;
          _lastMove = DateTime.now();
          _dismissStill();
        },
        child: Focus(
          focusNode: _rootFocus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: Scaffold(
            backgroundColor: CvColors.bg,
            // Fenêtre flottante (PiP) : la vidéo SEULE + sous-titres réduits (PUI-05).
            body: ValueListenableBuilder<bool>(
              valueListenable: Pip.active,
              builder: (context, pip, _) => pip ? _pipView(m) : _fullView(m),
            ),
          ),
        ),
      ),
    );
  }

  // Donne le focus au bon bouton quand une surcouche APPARAÎT (écran d'erreur, « Toujours
  // là ? », écran de fin, carte « épisode suivant », bouton « Passer » avec contrôles
  // masqués — comme Netflix TV), et le rend au lecteur quand elle DISPARAÎT avec le focus.
  // Appelé au build ET à chaque tick (les calques qui suivent la position ne reconstruisent
  // plus tout le lecteur).
  void _syncOverlayFocus() {
    if (!_isTopRoute) return; // Un panneau conserve le focus et la mémoire de pause.
    final err = _error != null;
    final sleep = _sleepPrompted && !err;
    final end = !err && _endWasVisible;
    final pause = !err && _pauseSceneVisible && _controls;
    final card = !err && _cardVisible && !_locked && !end && !_pauseSceneVisible;
    final skip = !err && _skipVisible && !_pauseSceneVisible;
    FocusNode? want;
    if (err && !_errorWasShown) {
      want = _retryFocus;
    } else if (sleep && !_sleepWasShown) {
      want = _sleepFocus;
    } else if (end && !_endShownFocus) {
      want = _endFocus;
    } else if (pause && !_pauseWasShown && _keyMode) {
      want = _playFocus;
    } else if (card && !_cardWasShown && (!_controls || _keyMode)) {
      want = _nextFocus;
    } else if (skip && !_skipWasShown && (!_controls || (_keyMode && !_pauseSceneVisible))) {
      want = _skipFocus;
    }
    final lost = (!card && _cardWasShown && (_nextFocus.hasFocus || _cancelFocus.hasFocus)) ||
        (!skip && _skipWasShown && _skipFocus.hasFocus) ||
        (!end && _endShownFocus && _endFocus.hasFocus) ||
        (!err && _errorWasShown) || (!sleep && _sleepWasShown);
    _errorWasShown = err; _sleepWasShown = sleep; _cardWasShown = card; _skipWasShown = skip;
    _endShownFocus = end;
    _pauseWasShown = pause;
    if (want == null && !lost) return;
    final target = want;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isTopRoute) return;
      _requestFocusSafe(target ?? _defaultFocusTarget());
    });
  }

}
