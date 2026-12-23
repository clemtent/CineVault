// CinéVault · radio_fullscreen.dart · RADIO : PLEIN ÉCRAN « EN ÉCOUTE » (contrat R3).
//
// L'écran PRINCIPAL d'écoute d'une radio (design/CONTRATS_V3.md § R3). On l'ouvre en
// touchant le mini-lecteur radio, depuis le panneau « En ce moment » de l'écran Radio
// (pochette ou bouton « Plein écran ») et depuis une carte « Tes radios » de l'accueil
// (appui long → « Plein écran »). Retour : chevron ⌄, geste Retour, touche Retour TV.
//
//  • Fond : pochette (sinon logo) très floue — décodée en 24 px puis agrandie, un flou
//    « gratuit », sans filtre — sous un voile sombre et un dégradé de la couleur
//    d'ambiance (`accent` du serveur), en fondu enchaîné quand le titre change.
//  • Grande pochette arrondie + pastille du logo ; EN DIRECT, émission, TITRE, artiste ;
//    progression du morceau quand le serveur connaît son début et sa durée ; visualiseur
//    RÉEL (contrat R4) : les bandes de fréquences du son joué (FFT du moteur natif, calées
//    sur ce qu'on entend), graves au centre, aigus vers les bords ; animation calme de
//    secours si aucune bande n'arrive ; horloge discrète.
//  • Commandes : radio précédente / lecture-pause / radio suivante (région de la radio,
//    incontournables d'abord) ; épingler à l'accueil ; minuterie de sommeil (fondu puis
//    pause) ; copier « Artiste — Titre » ; « Écouter dans ma musique » quand le titre est
//    déjà dans la bibliothèque, sinon « Ajouter à ma musique » (R4 : l'AUDIO du titre est
//    cherché sur YouTube et rangé dans la musique — Recherche… → Téléchargement 42 % →
//    « Dans ta musique ✓ », qui le fait écouter ; échec → Réessayer).
//  • « Déjà joué » (relu toutes les 45 s tant que l'écran est visible) et « Autres
//    radios » (épinglées puis la région : on zappe d'un toucher).
//  • Mode ambiance : 6 s sans geste pendant l'écoute → seules restent la pochette, le
//    titre, l'horloge et le visualiseur ; un toucher ou une touche ramène tout. Écran
//    maintenu allumé pendant l'écoute ; la veille radio globale peut ensuite prendre
//    le relais selon le délai choisi dans Paramètres.
//  • Mise en page : téléphone (et tablette) en portrait = une colonne qui défile,
//    l'historique dessous ; paysage et TV = deux colonnes (pochette à gauche ; infos,
//    commandes et onglets à droite). TV : focus D-pad, ◀ ▶ zappent sur la pochette,
//    touches média suivant / précédent = zapper, Menu = épingler.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase, Ticker;
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../api.dart' show Api;
import '../design/cv_cards.dart' show cvKeyboardMode, cvLineHeight;
import '../design/cv_nav.dart' show CvMiniPlayer;
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../music_controller.dart';
import '../radio.dart';
import '../theme.dart' show PerfMode, decodeCap;
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'main_shell.dart' show openRadioScreen;
import 'radio_screen.dart' show RadioScreen, toggleRadioPin;
import 'screensaver.dart' show ScreensaverHost;

/// Ouvre le plein écran « En écoute » de la radio choisie (rien si aucune radio). Déjà
/// ouvert : on y revient au lieu d'en empiler un deuxième.
void openRadioFullscreen(BuildContext context) {
  if (!RadioController.instance.active) return;
  final NavigatorState nav = Navigator.of(context, rootNavigator: true);
  if (RadioFullscreen.openCount > 0) {
    nav.popUntil((Route<dynamic> r) => r.settings.name == RadioFullscreen.routeName || r.isFirst);
    return;
  }
  unawaited(nav.push<void>(RadioFullscreen.route()));
}

class RadioFullscreen extends StatefulWidget {
  const RadioFullscreen({super.key});

  static const String routeName = '/radio/en-ecoute';

  /// Plein écrans montés (un seul à la fois).
  static int openCount = 0;

  /// Montée douce + fondu (aucune échelle animée sur la vue entière).
  static Route<void> route() => PageRouteBuilder<void>(
        settings: const RouteSettings(name: routeName),
        transitionDuration: CvMotion.slow,
        reverseTransitionDuration: CvMotion.base,
        pageBuilder: (BuildContext context, Animation<double> a, Animation<double> b) => const RadioFullscreen(),
        transitionsBuilder: (BuildContext context, Animation<double> a, Animation<double> b, Widget child) {
          if (CvMotion.reduced(context)) return child;
          final Animation<double> c = CurvedAnimation(parent: a, curve: CvMotion.standard, reverseCurve: CvMotion.exit);
          return FadeTransition(
            opacity: c,
            child: SlideTransition(
              position: Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero).animate(c),
              child: child,
            ),
          );
        },
      );

  @override
  State<RadioFullscreen> createState() => _RadioFullscreenState();
}

/// Onglets du bas.
enum _Tab { history, stations }

/// Ce que l'écran montre, calculé une fois par construction.
class _View {
  const _View({
    required this.f,
    required this.station,
    required this.now,
    required this.accent,
    required this.phase,
    required this.buffering,
    required this.pinned,
    required this.error,
  });

  final CvFormat f;
  final RadioStation station;

  /// Ce qui joue, s'il est annoncé (null sinon).
  final RadioNow? now;
  final Color accent;
  final RadioPhase phase;
  final bool buffering;
  final bool pinned;
  final String? error;

  bool get tv => f.isTv;
  bool get playing => phase == RadioPhase.playing;

  /// Un morceau (et non une simple émission) est annoncé.
  bool get song => now != null && now!.title.isNotEmpty;
  String get artist => now?.artist ?? '';
  String get songTitle => now?.title ?? '';
  String get artwork => now?.artwork ?? '';
  RadioLibraryTrack? get library => song ? now!.library : null;
  String get title => now?.headline ?? station.name;

  /// L'émission, en surtitre, quand un morceau est annoncé (sinon elle est le titre).
  String get program => song ? now!.program : '';
}

// ═══════════════════════════════════════════════════════════════════════════
// OUTILS
// ═══════════════════════════════════════════════════════════════════════════

String _two(int v) => v.toString().padLeft(2, '0');

/// « 21:59 » (anglais : « 9:59 PM »).
String _hhmm(DateTime t) => CvLang.isEn ? cvTime(t) : '${_two(t.hour)}:${_two(t.minute)}';

/// « 3:07 » (secondes).
String _mmss(double s) {
  final int v = s.isFinite ? s.round().clamp(0, 359999) : 0;
  return '${v ~/ 60}:${_two(v % 60)}';
}

/// Compte à rebours de la minuterie : « 29:41 », « 1:14:03 ».
String _countdown(Duration d) {
  final int s = d.inSeconds;
  final int h = s ~/ 3600;
  final int m = (s % 3600) ~/ 60;
  return h > 0 ? '$h:${_two(m)}:${_two(s % 60)}' : '$m:${_two(s % 60)}';
}

/// « 15 minutes », « 1 heure », « 1 h 30 ».
String _minutesLabel(int m) {
  if (m < 60) return tr('{n} minutes', {'n': m});
  final int h = m ~/ 60;
  final int r = m % 60;
  if (r == 0) return h == 1 ? tr('1 heure') : tr('{n} heures', {'n': h});
  return tr('{h} h {m}', {'h': h, 'm': _two(r)});
}

/// « Artiste — Titre » (le titre seul si l'artiste est inconnu).
String _songLine(String artist, String title) => artist.isEmpty ? title : '$artist — $title';

// ═══════════════════════════════════════════════════════════════════════════
// ÉCRAN
// ═══════════════════════════════════════════════════════════════════════════

class _RadioFullscreenState extends State<RadioFullscreen> with WidgetsBindingObserver {
  final RadioController _rc = RadioController.instance;

  /// Horloge de l'écran (1 s) : heure, progression, compte à rebours.
  final ValueNotifier<DateTime> _clock = ValueNotifier<DateTime>(DateTime.now());

  /// Minute courante : « il y a 5 min » de l'historique.
  final ValueNotifier<int> _minute = ValueNotifier<int>(0);

  /// Glissé horizontal sur la pochette (null = aucun doigt posé).
  final ValueNotifier<double?> _drag = ValueNotifier<double?>(null);

  final ScrollController _scroll = ScrollController();
  final FocusNode _pageNode = FocusNode(debugLabel: 'radio-plein-ecran', skipTraversal: true);
  final FocusNode _artNode = FocusNode(debugLabel: 'radio-plein-ecran-pochette');
  final FocusNode _playNode = FocusNode(debugLabel: 'radio-plein-ecran-lecture');
  final Map<String, FocusNode> _tvNodes = {
    for (final id in ['close', 'all', 'previous', 'next', 'sleep', 'pin', 'timer', 'copy', 'history', 'stations', 'music'])
      id: FocusNode(debugLabel: 'radio-tv-$id'),
  };

  /// « Ajouter à ma musique » : un ajout par titre, partagé avec « Déjà joué » et suivi
  /// même plein écran fermé (contrat R4).
  final MusicGrabs _grabs = MusicGrabs.instance;

  Timer? _tick;
  Timer? _idle;
  Timer? _histTimer;
  Timer? _histSoon;
  ModalRoute<dynamic>? _route;
  ValueListenable<bool>? _ticker;
  FocusNode? _focusBeforeAmbient;
  bool _fg = true;
  bool _ambient = false;
  bool _leaving = false;
  bool _wakeHeld = false;
  bool _artFocused = false;
  _Tab _tab = _Tab.history;
  String _stationId = '';
  String _nowKey = '';
  List<RadioHistoryItem>? _history;
  bool _historyFailed = false;
  int _histSeq = 0;
  _View? _lastView;

  @override
  void initState() {
    super.initState();
    RadioFullscreen.openCount++;
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_onAnyKey);
    _rc.addListener(_onRadio);
    _grabs.finished.addListener(_onGrabFinished);
    _artNode.addListener(_onArtFocus);
    _stationId = _rc.station?.id ?? '';
    _nowKey = _keyOf(_rc.now);
    _minute.value = DateTime.now().millisecondsSinceEpoch ~/ 60000;
    if (_rc.catalog == null) unawaited(_rc.loadCatalog());
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
    if (_rc.playing) _armIdle();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    // TickerMode : faux quand une page recouvre le plein écran (historique en pause).
    final ValueListenable<bool> t = TickerMode.getNotifier(context);
    if (!identical(t, _ticker)) {
      _ticker?.removeListener(_syncVisible);
      _ticker = t;
      t.addListener(_syncVisible);
    }
    _syncVisible();
  }

  @override
  void dispose() {
    RadioFullscreen.openCount--;
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onAnyKey);
    _rc.removeListener(_onRadio);
    _grabs.finished.removeListener(_onGrabFinished);
    _artNode.removeListener(_onArtFocus);
    _ticker?.removeListener(_syncVisible);
    _tick?.cancel();
    _idle?.cancel();
    _histTimer?.cancel();
    _histSoon?.cancel();
    if (_wakeHeld) {
      _wakeHeld = false;
      ScreensaverHost.inhibitors.remove(this);
      if (!ScreensaverHost.keepsAudioAwake) unawaited(WakelockPlus.disable().catchError((Object _) {}));
    }
    _clock.dispose();
    _minute.dispose();
    _drag.dispose();
    _scroll.dispose();
    _pageNode.dispose();
    _artNode.dispose();
    _playNode.dispose();
    for (final node in _tvNodes.values) { node.dispose(); }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool fg = state == AppLifecycleState.resumed;
    if (fg == _fg) return;
    _fg = fg;
    if (fg) _clock.value = DateTime.now();
    _syncVisible();
  }

  bool get _visible => _fg && (_ticker?.value ?? true);

  // Historique relu toutes les 45 s tant que l'écran est visible ; écran allumé seulement
  // pendant qu'on le regarde.
  void _syncVisible() {
    // La veille globale peut recouvrir ce lecteur. Au retour, ses commandes sont
    // déjà réveillées : un second appui ne doit pas être nécessaire.
    if (!_visible && _ambient) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_visible && _ambient) setState(() => _ambient = false);
      });
    }
    if (_visible) {
      if (_histTimer == null) {
        unawaited(_loadHistory());
        _histTimer = Timer.periodic(const Duration(seconds: 45), (_) => unawaited(_loadHistory()));
      }
    } else {
      _histTimer?.cancel();
      _histTimer = null;
    }
    _syncWake();
  }

  /// Écran maintenu allumé : le plein écran partage ce maintien avec la veille globale.
  void _syncWake() {
    final bool want = !_leaving && _visible && _rc.engaged;
    if (want == _wakeHeld) return;
    _wakeHeld = want;
    if (want) {
      unawaited(WakelockPlus.enable().catchError((Object _) {}));
    } else {
      ScreensaverHost.inhibitors.remove(this);
      if (!ScreensaverHost.keepsAudioAwake) unawaited(WakelockPlus.disable().catchError((Object _) {}));
    }
  }

  void _onTick() {
    if (!_visible) return;
    final DateTime t = DateTime.now();
    _clock.value = t;
    final int m = t.millisecondsSinceEpoch ~/ 60000;
    if (m != _minute.value) _minute.value = m;
    // Morceau sans doute terminé : « ce qui joue » est relu sans attendre les 15 s.
    final RadioNow? n = _rc.now;
    final double? e = n?.elapsedAt(t);
    if (n != null && e != null && e > n.duration + 3 && e < n.duration + 60) _rc.refreshNow();
  }

  static String _keyOf(RadioNow? n) => n == null ? '' : '${n.artist}|${n.title}|${n.program}';

  void _onRadio() {
    if (!mounted) return;
    final RadioStation? s = _rc.station;
    if (s == null) {
      _dismiss(); // arrêtée (notification, musique lancée…) : le plein écran se ferme
      return;
    }
    if (s.id != _stationId) {
      _stationId = s.id;
      _nowKey = _keyOf(_rc.now);
      _histSoon?.cancel();
      setState(() {
        _history = null;
        _historyFailed = false;
      });
      unawaited(_loadHistory());
    } else {
      final String k = _keyOf(_rc.now);
      if (k != _nowKey) {
        _nowKey = k;
        // Le titre précédent passe dans « Déjà joué » (cache serveur de 30 s : petit délai).
        _histSoon?.cancel();
        _histSoon = Timer(const Duration(seconds: 4), () => unawaited(_loadHistory()));
      }
    }
    if (!_rc.playing) {
      if (_ambient) _wake(); // pause, coupure, erreur : les commandes reviennent
    } else if (!_ambient && !(_idle?.isActive ?? false)) {
      _armIdle();
    }
    _syncWake();
  }

  void _onArtFocus() {
    final bool f = _artNode.hasPrimaryFocus;
    if (f != _artFocused && mounted) setState(() => _artFocused = f);
  }

  /// Ferme le plein écran (la radio s'est arrêtée), feuilles ouvertes par-dessus comprises.
  void _dismiss() {
    if (_leaving) return;
    _leaving = true;
    _syncWake();
    void go() {
      final ModalRoute<dynamic>? route = _route;
      if (!mounted || route == null || !route.isActive) return;
      final NavigatorState nav = Navigator.of(context);
      if (!route.isCurrent) nav.popUntil((Route<dynamic> r) => r == route || r.isFirst);
      if (route.isCurrent) nav.pop();
    }

    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => go());
    } else {
      go();
    }
  }

  void _close() {
    unawaited(Navigator.of(context).maybePop());
  }

  /// « Toutes les radios » : l'écran Radio (celui déjà ouvert dessous, sinon un nouveau).
  void _openAll() {
    final NavigatorState nav = Navigator.of(context, rootNavigator: true);
    _leaving = true;
    _syncWake();
    if (RadioScreen.openCount > 0) {
      nav.popUntil((Route<dynamic> r) => r.settings.name == RadioScreen.routeName || r.isFirst);
      return;
    }
    nav.pop();
    openRadioScreen(nav.context);
  }

  // ── Historique ────────────────────────────────────────────────────────────
  Future<void> _loadHistory() async {
    final RadioStation? s = _rc.station;
    final Api? api = _rc.api;
    if (s == null || api == null || !s.hasNow) return;
    final int seq = ++_histSeq;
    final List<RadioHistoryItem>? h = await api.radioHistory(s.id);
    if (!mounted || seq != _histSeq || _rc.station?.id != s.id) return;
    setState(() {
      if (h != null) {
        _history = h;
        _historyFailed = false;
      } else if (_history == null) {
        _historyFailed = true;
      }
    });
  }

  /// « il y a 5 min » (horloge du serveur ; appareil décalé : on corrige).
  String _ago(double at) {
    if (at <= 0) return '';
    double skew = 0;
    final RadioNow? n = _rc.now;
    if (n != null && n.at > 0 && n.receivedMs > 0) {
      final double d = n.receivedMs / 1000 - n.at;
      if (d.abs() > 30) skew = d;
    }
    final double nowS = DateTime.now().millisecondsSinceEpoch / 1000 - skew;
    final int m = ((nowS - at) / 60).floor();
    if (m < 1) return tr('à l’instant');
    if (m < 60) return tr('il y a {n} min', {'n': m});
    final int h = m ~/ 60;
    final int r = m % 60;
    return r == 0 ? tr('il y a {h} h', {'h': h}) : tr('il y a {h} h {m}', {'h': h, 'm': _two(r)});
  }

  // ── Mode ambiance ─────────────────────────────────────────────────────────
  void _armIdle() {
    _idle?.cancel();
    _idle = Timer(const Duration(seconds: 6), _maybeAmbient);
  }

  /// Un geste : le compte à rebours du mode ambiance repart de zéro.
  void _activity() {
    if (!_ambient) _armIdle();
  }

  void _maybeAmbient() {
    if (!mounted || _ambient || _leaving || !_rc.playing) return;
    // Lecteur d'écran (TalkBack) : les commandes ne disparaissent jamais.
    if (MediaQuery.maybeAccessibleNavigationOf(context) ?? false) return;
    final ModalRoute<dynamic>? route = _route;
    // Feuille ou menu ouverts, historique en cours de lecture : on attend.
    if ((route != null && !route.isCurrent) || (_scroll.hasClients && _scroll.offset > CvSpace.s6)) {
      _armIdle();
      return;
    }
    if (cvKeyboardMode()) {
      // Télécommande : le focus quitte les commandes masquées (rien de caché n'est
      // focalisable) ; la première touche ne fera que les ramener.
      final FocusNode? p = FocusManager.instance.primaryFocus;
      _focusBeforeAmbient = (p != null && p != _pageNode) ? p : null;
      _pageNode.requestFocus();
    }
    setState(() => _ambient = true);
  }

  void _wake() {
    if (!_ambient) {
      _activity();
      return;
    }
    setState(() => _ambient = false);
    _armIdle();
    if (cvKeyboardMode()) {
      final FocusNode? back = _focusBeforeAmbient;
      _focusBeforeAmbient = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (back != null && back.context != null && back.canRequestFocus) {
          back.requestFocus();
        } else {
          _artNode.requestFocus();
        }
      });
    }
  }

  void _onPointerDown(PointerDownEvent e) => _ambient ? _wake() : _activity();

  // Toute touche (même prise par un bouton) compte comme un geste. Observation seule.
  bool _onAnyKey(KeyEvent e) {
    if (e is KeyDownEvent && !_ambient) _activity();
    return false;
  }

  static final Set<LogicalKeyboardKey> _backKeys = <LogicalKeyboardKey>{
    LogicalKeyboardKey.goBack,
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.browserBack,
  };

  // Touches que l'élément focalisé n'a pas prises (télécommande, clavier).
  KeyEventResult _onPageKey(FocusNode node, KeyEvent e) {
    final LogicalKeyboardKey k = e.logicalKey;
    final bool down = e is KeyDownEvent;
    if (_backKeys.contains(k)) return KeyEventResult.ignored; // Retour : l'écran se ferme
    // Touches média : zapper, lecture / pause (et les commandes reviennent).
    if (k == LogicalKeyboardKey.mediaTrackNext || k == LogicalKeyboardKey.mediaFastForward) {
      if (down) {
        _wake();
        _zap(1);
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackPrevious || k == LogicalKeyboardKey.mediaRewind) {
      if (down) {
        _wake();
        _zap(-1);
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaPlayPause ||
        k == LogicalKeyboardKey.mediaPlay ||
        k == LogicalKeyboardKey.mediaPause) {
      if (down) {
        _wake();
        if (k == LogicalKeyboardKey.mediaPause) {
          unawaited(_rc.pause());
        } else if (k == LogicalKeyboardKey.mediaPlay) {
          if (!_rc.engaged) unawaited(_rc.resume());
        } else {
          unawaited(_rc.toggle());
        }
      }
      return KeyEventResult.handled;
    }
    // Mode ambiance : la première touche ramène les commandes, sans rien déclencher.
    if (_ambient) {
      if (down) _wake();
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (CvTokens.of(context).isTv && _tvDirection(k)) { return KeyEventResult.handled; }
    if (k == LogicalKeyboardKey.contextMenu) {
      final RadioStation? s = _rc.station;
      if (down && s != null) unawaited(toggleRadioPin(context, s)); // Menu = épingler
      return KeyEventResult.handled;
    }
    // Pochette (ou aucun bouton) : ◀ ▶ zappent, ↓ descend vers les commandes.
    final FocusNode? p = FocusManager.instance.primaryFocus;
    final bool onArt = p == _artNode || p == _pageNode;
    if (onArt && (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight)) {
      if (down) _zap(k == LogicalKeyboardKey.arrowRight ? 1 : -1);
      return KeyEventResult.handled;
    }
    if (onArt && k == LogicalKeyboardKey.arrowDown) {
      if (down) _playNode.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // L'ordre suit les rangées visibles, sans saut vers une commande éloignée.
  bool _tvDirection(LogicalKeyboardKey key) {
    if (![LogicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowRight].contains(key)) { return false; }
    final rows = <List<FocusNode>>[
      [_tvNodes['close']!, _tvNodes['all']!],
      if (_tvNodes['music']!.context != null) [_tvNodes['music']!],
      [_tvNodes['previous']!, _playNode, _tvNodes['next']!],
      [for (final id in ['sleep', 'pin', 'timer', 'copy']) _tvNodes[id]!],
      [_tvNodes['history']!, _tvNodes['stations']!],
    ];
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    for (var row = 0; row < rows.length; row++) {
      final col = rows[row].indexOf(primary);
      if (col < 0) continue;
      var nextRow = row, nextCol = col;
      if (key == LogicalKeyboardKey.arrowUp) nextRow--;
      if (key == LogicalKeyboardKey.arrowDown) nextRow++;
      if (key == LogicalKeyboardKey.arrowLeft) nextCol--;
      if (key == LogicalKeyboardKey.arrowRight) nextCol++;
      if (nextCol < 0 && nextRow == row) { _artNode.requestFocus(); return true; }
      nextRow = nextRow.clamp(0, rows.length - 1);
      nextCol = nextCol.clamp(0, rows[nextRow].length - 1);
      final target = rows[nextRow][nextCol];
      if (!target.canRequestFocus) return false;
      target.requestFocus();
      if (target.context != null) {
        Scrollable.ensureVisible(target.context!, duration: CvMotion.of(context, CvMotion.fast), alignment: .5);
      }
      return true;
    }
    return false;
  }

  // ── Actions ───────────────────────────────────────────────────────────────
  void _zap(int dir) {
    _activity();
    unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
    unawaited(_rc.zap(dir));
  }

  void _toggle() {
    _activity();
    unawaited(_rc.toggle());
  }

  void _pin(RadioStation s) {
    _activity();
    unawaited(toggleRadioPin(context, s));
  }

  Future<void> _copy(String artist, String title) async {
    _activity();
    final String line = _songLine(artist, title);
    try {
      await Clipboard.setData(ClipboardData(text: line));
    } catch (_) {
      return;
    }
    if (mounted) CvToast.show(context, tr('Copié : {line}', {'line': line}), kind: CvToastKind.success, icon: Icons.content_copy_rounded);
  }

  /// « Ajouter à ma musique » (contrat R4) : le serveur cherche l'AUDIO du titre sur
  /// YouTube et le range dans la bibliothèque ; le bouton suit l'avancement (toutes les 2 s).
  Future<void> _grab(String artist, String title) async {
    _activity();
    final Api? api = _rc.api;
    if (api == null || title.trim().isEmpty) return;
    if (artist.trim().isEmpty) {
      CvToast.show(context, tr('La station n’annonce pas l’artiste : impossible de trouver ce titre.'),
          kind: CvToastKind.warning);
      return;
    }
    final MusicGrabState st =
        await _grabs.start(api, artist: artist, title: title, station: _rc.station?.name ?? '');
    if (!mounted) return;
    switch (st.step) {
      case MusicGrabStep.done:
        CvToast.show(context, tr('« {title} » est déjà dans ta musique ✓', {'title': title}),
            kind: CvToastKind.success, icon: Icons.library_music_rounded);
      case MusicGrabStep.failed:
      case MusicGrabStep.outdated:
        CvToast.show(context, st.error.isEmpty ? tr('Impossible d’ajouter ce titre pour le moment.') : st.error,
            kind: st.step == MusicGrabStep.outdated ? CvToastKind.warning : CvToastKind.error);
      default:
        if (st.busy) {
          CvToast.show(context, tr('« {title} » arrive dans ta musique…', {'title': title}), icon: Icons.downloading_rounded);
        }
    }
  }

  /// Un ajout s'est terminé (même lancé avant l'ouverture de ce plein écran) : message,
  /// avec « Écouter » quand le titre est arrivé.
  void _onGrabFinished() {
    final MusicGrabEvent? e = _grabs.finished.value;
    if (e == null || !mounted || !_visible || _leaving) return;
    final String name = e.title.isEmpty ? tr('Le titre') : tr('« {q} »', {'q': e.title});
    final RadioLibraryTrack? t = e.state.track;
    if (e.state.done) {
      CvToast.show(
        context,
        tr('{name} est dans ta musique ✓', {'name': name}),
        kind: CvToastKind.success,
        icon: Icons.library_music_rounded,
        action: t != null ? tr('Écouter') : null,
        onAction: t != null ? () => _listenInMusic(t) : null,
      );
    } else {
      CvToast.show(context, e.state.error.isEmpty ? tr('Impossible d’ajouter {name}.', {'name': name}) : e.state.error,
          kind: e.state.step == MusicGrabStep.outdated ? CvToastKind.warning : CvToastKind.error);
    }
  }

  /// « Écouter dans ma musique » : ce titre de la bibliothèque, dans le lecteur musique.
  /// La radio s'arrête d'elle-même dès que la musique sort (RadioController._onMusic).
  void _listenInMusic(RadioLibraryTrack t) {
    final Api? api = _rc.api;
    if (api == null) return;
    final MusicController mc = MusicController.instance;
    mc.attach(api);
    _leaving = true;
    _syncWake();
    final NavigatorState nav = Navigator.of(context, rootNavigator: true);
    unawaited(mc.play(<dynamic>[t.toPlayMap()], 0));
    if (_route?.isCurrent ?? false) nav.pop();
    CvMiniPlayer.openMusic?.call(nav.context);
  }

  /// Choix d'un titre (« Déjà joué ») : écouter / ajouter (ou où en est l'ajout), copier.
  Future<void> _songMenu(BuildContext anchor, String artist, String title, RadioLibraryTrack? lib) async {
    _activity();
    final MusicGrabState g = _grabs.stateOf(artist, title);
    final RadioLibraryTrack? track = lib ?? g.track;
    final CvMenuPick<String>? pick = await CvMenu.show<String>(
      anchor,
      title: _songLine(artist, title),
      hasSelection: false,
      items: <CvMenuItem<String>>[
        if (track != null)
          CvMenuItem<String>('listen', tr('Écouter dans ma musique'), icon: Icons.library_music_rounded)
        else if (g.busy || g.done || g.step == MusicGrabStep.outdated)
          CvMenuItem<String>('busy', g.label,
              icon: g.done ? Icons.check_rounded : Icons.downloading_rounded, enabled: false)
        else if (artist.isNotEmpty)
          CvMenuItem<String>('add', g.step == MusicGrabStep.failed ? tr('Réessayer d’ajouter à ma musique') : tr('Ajouter à ma musique'),
              icon: g.step == MusicGrabStep.failed ? Icons.refresh_rounded : Icons.add_rounded),
        CvMenuItem<String>('copy', tr('Copier « Artiste — Titre »'), icon: Icons.content_copy_rounded),
      ],
    );
    if (pick == null || !mounted) return;
    switch (pick.value) {
      case 'listen':
        if (track != null) _listenInMusic(track);
      case 'add':
        unawaited(_grab(artist, title));
      case 'copy':
        unawaited(_copy(artist, title));
    }
  }

  /// Minuterie de sommeil : 15 / 30 / 45 / 60 / 90 min, ou l'arrêter.
  Future<void> _sleepSheet() async {
    _activity();
    await CvSheet.show<void>(
      context,
      title: tr('Minuterie de sommeil'),
      builder: (BuildContext ctx) => ValueListenableBuilder<DateTime>(
        valueListenable: _clock,
        builder: (BuildContext ctx, DateTime _, Widget? __) {
          final CvFormat f = CvTokens.of(ctx).format;
          final Duration? left = _rc.sleepLeft;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Text(
              left == null
                  ? tr('À l’heure dite, le son baisse doucement pendant 10 secondes, puis la radio se met en pause.')
                  : tr('La radio s’arrête dans {time}.', {'time': _countdown(left)}),
              style: CvType.body(f).copyWith(color: CvColors.text2),
            ),
            const SizedBox(height: CvSpace.s3),
            for (final int m in const <int>[15, 30, 45, 60, 90])
              CvListRow(
                autofocus: m == 15,
                radius: CvRadius.md,
                leading: const Icon(Icons.bedtime_outlined, size: CvSizes.iconLg, color: CvColors.text2),
                title: _minutesLabel(m),
                onTap: () {
                  _rc.setSleep(Duration(minutes: m));
                  Navigator.of(ctx).pop();
                  CvToast.show(context, tr('La radio s’arrêtera dans {time}', {'time': _minutesLabel(m)}),
                      kind: CvToastKind.success, icon: Icons.bedtime_rounded);
                },
              ),
            if (left != null) ...[
              const SizedBox(height: CvSpace.s4),
              CvButton.danger(
                label: tr('Arrêter la minuterie'),
                icon: Icons.timer_off_rounded,
                expand: true,
                onPressed: () {
                  _rc.cancelSleep();
                  Navigator.of(ctx).pop();
                  CvToast.show(context, tr('Minuterie arrêtée'), icon: Icons.timer_off_rounded);
                },
              ),
            ],
          ]);
        },
      ),
    );
    _activity();
  }

  // ── Construction ──────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[_rc, _rc.pinsN, _rc.catalogN]),
      builder: (BuildContext context, _) {
        final RadioStation? st = _rc.station;
        // Radio arrêtée : le plein écran se ferme en gardant sa dernière image.
        final _View? last = _lastView;
        if (st == null && last == null) return const ColoredBox(color: CvColors.bg);
        final RadioNow? n = _rc.now;
        final _View v = st == null
            ? last!
            : _View(
                f: CvTokens.of(context).format,
                station: st,
                now: (n != null && n.known) ? n : null,
                accent: radioAccent(n?.accent ?? '') ?? radioAccent(st.accent) ?? CvColors.accent,
                phase: _rc.phase,
                buffering: _rc.buffering,
                pinned: _rc.isPinned(st.id),
                error: _rc.error,
              );
        _lastView = v;
        final RadioStation s = v.station;
        // Visualiseur calme : mouvement réduit, Mode performance (TV, appareil modeste).
        final bool calm = CvMotion.reduced(context) || PerfMode.on.value;
        return Semantics(
          scopesRoute: true,
          namesRoute: true,
          explicitChildNodes: true,
          label: tr('Radio en écoute : {name}', {'name': s.name}),
          child: Scaffold(
            backgroundColor: CvColors.bg,
            resizeToAvoidBottomInset: false,
            body: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _onPointerDown,
              onPointerSignal: (_) => _activity(),
              child: Focus(
                focusNode: _pageNode,
                onKeyEvent: _onPageKey,
                child: Stack(children: [
                  Positioned.fill(
                    child: _Backdrop(image: v.artwork.isNotEmpty ? v.artwork : _rc.logoUrl(s), accent: v.accent),
                  ),
                  Positioned.fill(
                    child: IgnorePointer(
                      ignoring: _ambient,
                      child: LayoutBuilder(
                        builder: (BuildContext context, BoxConstraints c) => v.tv
                            ? _tvLayout(context, v, c, calm)
                            : c.maxWidth > c.maxHeight ? _twoColumns(context, v, c, calm) : _oneColumn(context, v, c, calm),
                      ),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Élément masqué en mode ambiance (fondu ; plus focalisable une fois caché).
  Widget _hide(Widget child) => AnimatedOpacity(
        opacity: _ambient ? 0 : 1,
        duration: CvMotion.of(context, _ambient ? CvMotion.hero : CvMotion.base),
        curve: _ambient ? CvMotion.exit : CvMotion.standard,
        child: ExcludeFocus(excluding: _ambient, child: child),
      );

  /// Salon : toutes les commandes principales tiennent dans la zone sûre 960 × 540.
  Widget _tvLayout(BuildContext context, _View v, BoxConstraints c, bool calm) {
    final side = math.max(32.0, c.maxWidth * .05);
    return Padding(
      padding: EdgeInsets.fromLTRB(side, 20, side, 24),
      child: Column(children: [
        _topBar(context, v, side: 0, height: 52),
        const SizedBox(height: CvSpace.s4),
        Expanded(child: Row(children: [
          SizedBox(width: (c.maxWidth - side * 2) * .38,
            child: LayoutBuilder(builder: (context, box) {
              final art = math.min(box.maxWidth - 20, math.max(120.0, box.maxHeight - 80));
              return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                _art(context, v, art),
                const SizedBox(height: CvSpace.s3),
                SizedBox(width: art, child: _Visualizer(color: v.accent, active: v.playing && !v.buffering, calm: calm, height: 28)),
                _hide(_tvHint(context, v)),
              ]);
            })),
          const SizedBox(width: CvSpace.s10),
          Expanded(child: SingleChildScrollView(controller: _scroll,
            padding: const EdgeInsets.all(CvSpace.s2),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _info(context, v, center: false),
              const SizedBox(height: CvSpace.s3),
              _hide(_progress(context, v)),
              const SizedBox(height: CvSpace.s3),
              _hide(_controls(context, v, center: false)),
              const SizedBox(height: CvSpace.s4),
              _hide(_actions(context, v, center: false)),
            ]))),
        ])),
        const SizedBox(height: CvSpace.s3),
        _hide(Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          CvButton.secondary(label: tr('Déjà joué'), icon: Icons.history_rounded, size: CvButtonSize.sm,
            focusNode: _tvNodes['history'], onPressed: () => _tvBrowse(v, _Tab.history)),
          const SizedBox(width: CvSpace.s3),
          CvButton.secondary(label: tr('Autres radios'), icon: Icons.radio_rounded, size: CvButtonSize.sm,
            focusNode: _tvNodes['stations'], onPressed: () => _tvBrowse(v, _Tab.stations)),
        ])),
      ]),
    );
  }

  Future<void> _tvBrowse(_View v, _Tab tab) async {
    _activity();
    await CvSheet.show<void>(context, title: tab == _Tab.history ? tr('Déjà joué') : tr('Autres radios'),
      builder: (ctx) => SingleChildScrollView(child: tab == _Tab.history ? _historyList(ctx, v)
        : Column(mainAxisSize: MainAxisSize.min, children: [
            for (final s in _others(v.station)) CvListRow(
              autofocus: s.id == v.station.id, title: s.name, subtitle: s.subtitle,
              leading: SizedBox.square(dimension: 44, child: RadioLogo(station: s)),
              trailing: s.id == v.station.id ? const Icon(Icons.check_rounded) : null,
              onTap: () { Navigator.of(ctx).pop(); if (s.id != v.station.id) unawaited(_rc.play(s)); },
            ),
          ])));
    if (mounted) { _activity(); _tvNodes[tab == _Tab.history ? 'history' : 'stations']!.requestFocus(); }
  }

  /// Téléphone (et tablette) en portrait : une colonne qui défile, l'historique dessous.
  Widget _oneColumn(BuildContext context, _View v, BoxConstraints c, bool calm) {
    final CvFormat f = v.f;
    final EdgeInsets pad = MediaQuery.paddingOf(context);
    final double side = f.isPhone ? CvSpace.s6 : CvSpace.s10;
    final double maxW = f.isPhone ? 520 : 600;
    final double w = math.min(c.maxWidth - 2 * side, maxW);
    final double art = math.min(w, f.isPhone ? 440.0 : 480.0);
    return Column(children: [
      SizedBox(height: pad.top),
      _topBar(context, v, side: side - CvSpace.s2, height: f.isPhone ? 56 : 64),
      Expanded(
        child: SingleChildScrollView(
          controller: _scroll,
          padding: EdgeInsets.fromLTRB(side, CvSpace.s3, side, pad.bottom + CvSpace.s12),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxW),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Center(child: _art(context, v, art)),
                const SizedBox(height: CvSpace.s6),
                _info(context, v, center: true),
                const SizedBox(height: CvSpace.s5),
                _hide(_progress(context, v)),
                const SizedBox(height: CvSpace.s2),
                _Visualizer(color: v.accent, active: v.playing && !v.buffering, calm: calm, height: f.isPhone ? 44 : 56),
                const SizedBox(height: CvSpace.s4),
                _hide(_controls(context, v, center: true)),
                const SizedBox(height: CvSpace.s6),
                _hide(_actions(context, v, center: true)),
                const SizedBox(height: CvSpace.s8),
                _hide(_tabs(context, v, center: true)),
              ]),
            ),
          ),
        ),
      ),
    ]);
  }

  /// Paysage, tablette, TV : pochette à gauche ; infos, commandes et onglets à droite.
  /// Mode ambiance : la colonne de droite s'efface, le titre revient seul, centré sur la
  /// hauteur de la pochette.
  Widget _twoColumns(BuildContext context, _View v, BoxConstraints c, bool calm) {
    final bool tv = v.tv;
    final CvFormat f = v.f;
    final EdgeInsets pad = MediaQuery.paddingOf(context);
    final bool short = c.maxHeight < 480;
    final double side = tv
        ? CvSpace.tvSafe.left
        : math.max(CvSpace.gutterFor(c.maxWidth), math.max(pad.left, pad.right) + CvSpace.s2);
    final double top = tv ? CvSpace.tvSafe.top - CvSpace.s2 : pad.top;
    final double bottom = tv ? CvSpace.tvSafe.bottom : math.max(pad.bottom, CvSpace.s4);
    final double barH = tv ? 56 : (short ? 52 : 64);
    final double gap = tv ? CvSpace.s10 : CvSpace.s8;
    final double innerW = c.maxWidth - 2 * side;
    final double leftW = innerW * (tv ? 0.40 : 0.42);
    final double vizH = short ? 32 : (tv ? 44 : 52);
    final double hintH = tv ? CvSpace.s8 : 0;
    // TV : place pour l'anneau de focus et le léger zoom de la pochette focalisée.
    final double focusPad = tv ? CvSpace.s3 : 0;
    final double colH = c.maxHeight - top - barH - bottom;
    final double art = math.max(
      120.0,
      math.min(leftW - 2 * focusPad, colH - CvSpace.s4 - vizH - hintH - 2 * focusPad),
    );
    // La colonne de droite commence à la hauteur de la pochette.
    final double artTop = focusPad + math.max(0.0, (colH - (art + CvSpace.s4 + vizH + hintH + 2 * focusPad)) / 2);
    const double ring = CvFocusStyle.ringGap + CvFocusStyle.ringWidth + CvSpace.s1;
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: Column(children: [
        _topBar(context, v, side: tv ? side : side - CvSpace.s2, height: barH),
        Expanded(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: side),
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SizedBox(
                width: leftW,
                child: Padding(
                  padding: EdgeInsets.only(top: artTop),
                  child: Column(children: [
                    _art(context, v, art),
                    const SizedBox(height: CvSpace.s4),
                    SizedBox(
                      width: art,
                      child: _Visualizer(color: v.accent, active: v.playing && !v.buffering, calm: calm, height: vizH),
                    ),
                    if (tv) _hide(_tvHint(context, v)),
                  ]),
                ),
              ),
              SizedBox(width: gap - ring),
              Expanded(
                child: Stack(children: [
                  Positioned.fill(
                    child: _hide(
                      SingleChildScrollView(
                        controller: _scroll,
                        padding: EdgeInsets.fromLTRB(ring, artTop, ring, bottom + CvSpace.s6),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          _info(context, v, center: false),
                          const SizedBox(height: CvSpace.s5),
                          _hide(_progress(context, v)),
                          const SizedBox(height: CvSpace.s4),
                          _hide(_controls(context, v, center: false)),
                          SizedBox(height: tv ? CvSpace.s5 : CvSpace.s6),
                          _hide(_actions(context, v, center: false)),
                          SizedBox(height: tv ? CvSpace.s6 : CvSpace.s8),
                          _hide(_tabs(context, v, center: false)),
                        ]),
                      ),
                    ),
                  ),
                  // Mode ambiance : le titre seul, en grand, face à la pochette.
                  Positioned(
                    left: ring,
                    right: ring,
                    top: artTop,
                    height: art,
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: _ambient ? 1 : 0,
                        duration: CvMotion.of(context, _ambient ? CvMotion.hero : CvMotion.fast),
                        curve: CvMotion.standard,
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                            Text(v.title,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: short ? CvType.headline(f) : CvType.display(f)),
                            if (v.now != null && v.artist.isNotEmpty) ...[
                              const SizedBox(height: CvSpace.s2),
                              Text(v.artist,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: CvType.titleLg(f).copyWith(color: CvColors.text2, fontWeight: FontWeight.w600)),
                            ],
                          ]),
                        ),
                      ),
                    ),
                  ),
                ]),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  // ── Barre du haut : ⌄ · station · Toutes les radios · horloge ────────────
  // L'horloge est au bout : seule à rester en mode ambiance, elle garde sa place.
  Widget _topBar(BuildContext context, _View v, {required double side, required double height}) {
    final CvFormat f = v.f;
    return SizedBox(
      height: height,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: side),
        child: Row(children: [
          ...[
            _hide(CvIconButton(icon: v.tv ? Icons.arrow_back_rounded : Icons.keyboard_arrow_down_rounded, tooltip: tr('Fermer'),
              focusNode: v.tv ? _tvNodes['close'] : null, round: false, onPressed: _close)),
            const SizedBox(width: CvSpace.s1),
          ],
          Expanded(child: _hide(_stationHead(context, v))),
          const SizedBox(width: CvSpace.s3),
          _hide(f.isPhone
              ? CvIconButton(icon: Icons.radio_rounded, tooltip: tr('Toutes les radios'), round: false, onPressed: _openAll)
              : CvButton.secondary(
                  label: tr('Toutes les radios'),
                  icon: Icons.radio_rounded,
                  size: CvButtonSize.sm,
                  focusNode: v.tv ? _tvNodes['all'] : null,
                  onPressed: _openAll,
                )),
          SizedBox(width: f.isPhone ? CvSpace.s2 : CvSpace.s5),
          _clockView(context, v),
          if (f.isPhone) const SizedBox(width: CvSpace.s2),
        ]),
      ),
    );
  }

  Widget _stationHead(BuildContext context, _View v) {
    final CvFormat f = v.f;
    final RadioStation s = v.station;
    final double logo = f.isTv ? 44 : 36;
    final String genre = s.genreLabel.isNotEmpty ? s.genreLabel : (_rc.catalog?.genreLabel(s.genre) ?? '');
    final String meta = <String>[if (s.subtitle.isNotEmpty) s.subtitle, if (genre.isNotEmpty) genre].join(' · ');
    return Semantics(
      header: true,
      label: [s.name, if (meta.isNotEmpty) meta].join(', '),
      excludeSemantics: true,
      child: Row(children: [
        SizedBox.square(
          dimension: logo,
          child: DecoratedBox(
            decoration: const BoxDecoration(borderRadius: CvRadius.brSm, boxShadow: CvShadows.e1),
            child: ClipRRect(borderRadius: CvRadius.brSm, child: RadioLogo(station: s)),
          ),
        ),
        const SizedBox(width: CvSpace.s3),
        Flexible(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
            if (meta.isNotEmpty)
              Text(meta,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text2)),
          ]),
        ),
      ]),
    );
  }

  /// Horloge, et dessous le compte à rebours de la minuterie : restent visibles en mode
  /// ambiance (la nuit, on voit l'heure et quand la radio s'arrêtera).
  Widget _clockView(BuildContext context, _View v) {
    final CvFormat f = v.f;
    return ValueListenableBuilder<DateTime>(
      valueListenable: _clock,
      builder: (BuildContext context, DateTime t, _) {
        final Duration? left = _rc.sleepLeft;
        final String hm = _hhmm(t);
        return Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
          Text(hm,
              semanticsLabel: tr('Il est {time}', {'time': hm}),
              style: (f.isTv ? CvType.titleLg(f) : CvType.title(f))
                  .copyWith(color: CvColors.text1, fontFeatures: CvType.tabular, height: 1.15)),
          if (left != null)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.bedtime_rounded, size: f.isTv ? CvSizes.iconSm : 13, color: CvColors.text2),
              const SizedBox(width: CvSpace.s1),
              Text(_countdown(left),
                  semanticsLabel: tr('Minuterie : arrêt dans {time}', {'time': _countdown(left)}),
                  style: CvType.caption(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular, height: 1.2)),
            ]),
        ]);
      },
    );
  }

  // ── Pochette : ◀ ▶ (TV) ou glissé (tactile) = zapper ; OK / toucher = lecture-pause ──
  Widget _art(BuildContext context, _View v, double size) {
    final double r = (size * 0.055).clamp(CvRadius.md, CvRadius.xl).toDouble();
    Widget box = CvFocusable(
      focusNode: _artNode,
      autofocus: false,
      radius: r,
      focusScale: CvMotion.scaleOf(context, 1.03),
      pressFeedback: false,
      semanticLabel: '${v.title}. ${v.playing ? tr('Pochette : touche pour mettre en pause, glisse ou gauche / droite pour changer de radio') : tr('Pochette : touche pour écouter, glisse ou gauche / droite pour changer de radio')}',
      onTap: _toggle,
      onLongPress: () => _pin(v.station),
      child: _ArtBox(station: v.station, artwork: v.artwork, size: size, radius: r, accent: v.accent),
    );
    if (!v.tv) {
      box = GestureDetector(
        onHorizontalDragStart: (_) => _drag.value = 0,
        onHorizontalDragUpdate: (DragUpdateDetails d) => _drag.value = (_drag.value ?? 0) + d.delta.dx,
        onHorizontalDragEnd: (DragEndDetails d) {
          final double dx = _drag.value ?? 0;
          final double vx = d.primaryVelocity ?? 0;
          _drag.value = null;
          if (dx.abs() > size * 0.18 || vx.abs() > 700) _zap((vx.abs() > 700 ? vx : dx) < 0 ? 1 : -1);
        },
        onHorizontalDragCancel: () => _drag.value = null,
        child: ValueListenableBuilder<double?>(
          valueListenable: _drag,
          builder: (BuildContext context, double? dx, Widget? child) => AnimatedContainer(
            duration: dx == null ? CvMotion.of(context, CvMotion.base) : Duration.zero,
            curve: CvMotion.standard,
            transform: Matrix4.translationValues((dx ?? 0) * 0.35, 0, 0),
            child: child,
          ),
          child: box,
        ),
      );
    }
    return box;
  }

  /// TV : rappel des touches sous la pochette focalisée.
  Widget _tvHint(BuildContext context, _View v) {
    final CvFormat f = v.f;
    final TextStyle st = CvType.caption(f).copyWith(color: CvColors.text2);
    return AnimatedOpacity(
      opacity: _artFocused ? 1 : 0,
      duration: CvMotion.of(context, CvMotion.base),
      child: Padding(
        padding: const EdgeInsets.only(top: CvSpace.s3),
        // Réduit plutôt que de déborder (texte agrandi dans les réglages d'accessibilité).
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.chevron_left_rounded, size: CvSizes.iconMd, color: CvColors.text2),
            const Icon(Icons.chevron_right_rounded, size: CvSizes.iconMd, color: CvColors.text2),
            const SizedBox(width: CvSpace.s1),
            Text(tr('Changer de radio'), style: st),
            const SizedBox(width: CvSpace.s4),
            Text('OK', style: st.copyWith(color: CvColors.text1, fontWeight: FontWeight.w700)),
            const SizedBox(width: CvSpace.s1),
            Text(tr('Lecture / pause'), style: st),
          ]),
        ),
      ),
    );
  }

  // ── Infos : EN DIRECT · émission, TITRE, artiste, ma musique ──────────────
  Widget _info(BuildContext context, _View v, {required bool center}) {
    final CvFormat f = v.f;
    final TextAlign ta = center ? TextAlign.center : TextAlign.start;
    final bool error = v.phase == RadioPhase.error;
    final String sub = error
        ? (v.error ?? tr('Cette radio ne répond pas pour le moment.'))
        : v.now != null
            ? v.artist
            : (v.station.hasNow
                ? tr('Le titre s’affiche dès que la station l’annonce.')
                : tr('Cette station n’annonce pas ses titres.'));
    final bool quiet = error || v.now == null;
    final TextStyle subStyle = quiet
        ? CvType.body(f).copyWith(color: error ? CvColors.danger : CvColors.text2)
        : CvType.titleLg(f).copyWith(color: CvColors.text2, fontWeight: FontWeight.w600);
    return Column(
      crossAxisAlignment: center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _hide(_liveLine(context, v)),
        const SizedBox(height: CvSpace.s2),
        Semantics(
          liveRegion: true,
          label: v.now != null ? tr('En ce moment : {name}', {'name': _songLine(v.artist, v.title)}) : v.title,
          excludeSemantics: true,
          child: AnimatedSwitcher(
            duration: CvMotion.of(context, CvMotion.base),
            layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
              alignment: center ? Alignment.topCenter : AlignmentDirectional.topStart,
              children: <Widget>[...previous, if (current != null) current],
            ),
            child: Column(
              key: ValueKey<String>('${v.title}|$sub'),
              crossAxisAlignment: center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(v.title, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: ta, style: CvType.headline(f)),
                if (sub.isNotEmpty) ...[
                  const SizedBox(height: CvSpace.s1),
                  Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: ta, style: subStyle),
                ],
              ],
            ),
          ),
        ),
        if (v.song) ...[
          const SizedBox(height: CvSpace.s4),
          _hide(_musicButton(context, v)),
        ],
      ],
    );
  }

  Widget _liveLine(BuildContext context, _View v) {
    final CvFormat f = v.f;
    final TextStyle st = CvType.overline(f);
    final double icon = f.isTv ? CvSizes.iconSm : 13;
    final (Widget lead, String label, Color color) = switch (v.phase) {
      RadioPhase.playing => (
          RadioEqualizer(active: !v.buffering, size: icon, color: CvColors.liveText),
          v.buffering ? tr('En direct · mise en mémoire…') : tr('En direct'),
          CvColors.liveText,
        ),
      RadioPhase.connecting => (
          SizedBox.square(
            dimension: icon - 2,
            child: const CircularProgressIndicator(strokeWidth: 2, color: CvColors.accent),
          ),
          tr('Connexion…'),
          CvColors.accent,
        ),
      RadioPhase.paused => (Icon(Icons.pause_rounded, size: icon + 2, color: CvColors.text2), tr('En pause'), CvColors.text2),
      RadioPhase.error => (Icon(Icons.cloud_off_rounded, size: icon + 2, color: CvColors.danger), tr('Indisponible'), CvColors.danger),
      RadioPhase.idle => (const SizedBox.shrink(), '', CvColors.text2),
    };
    return Row(mainAxisSize: MainAxisSize.min, children: [
      lead,
      const SizedBox(width: CvSpace.s2),
      Text(label.toUpperCase(), style: st.copyWith(color: color)),
      if (v.program.isNotEmpty) ...[
        Text('  ·  ', style: st.copyWith(color: CvColors.text3)),
        Flexible(
          child: Text(v.program.toUpperCase(),
              maxLines: 1, overflow: TextOverflow.ellipsis, style: st.copyWith(color: CvColors.text2)),
        ),
      ],
    ]);
  }

  /// « Écouter dans ma musique » (déjà dans la bibliothèque), sinon « Ajouter à ma
  /// musique » et son avancement : Recherche… → Téléchargement 42 % → « Dans ta musique ✓ »
  /// (toucher = l'écouter) ; échec → Réessayer.
  Widget _musicButton(BuildContext context, _View v) {
    final CvButtonSize size = v.f.isPhone ? CvButtonSize.sm : CvButtonSize.md;
    final RadioLibraryTrack? lib = v.library;
    if (lib != null) {
      return CvButton.secondary(
        label: tr('Écouter dans ma musique'),
        icon: Icons.library_music_rounded,
        size: size, focusNode: v.tv ? _tvNodes['music'] : null,
        onPressed: () => _listenInMusic(lib),
      );
    }
    final String artist = v.artist;
    final String title = v.songTitle;
    return ListenableBuilder(
      listenable: _grabs,
      builder: (BuildContext context, _) {
        final MusicGrabState g = _grabs.stateOf(artist, title);
        final String line = _songLine(artist, title);
        final RadioLibraryTrack? t = g.track;
        if (g.done) {
          return CvButton.secondary(
            label: g.label,
            icon: Icons.library_music_rounded,
            size: size, focusNode: v.tv ? _tvNodes['music'] : null,
            semanticLabel: t != null ? tr('{line} est dans ta musique : touche pour l’écouter', {'line': line}) : tr('{line} est dans ta musique', {'line': line}),
            onPressed: t == null ? null : () => _listenInMusic(t),
          );
        }
        if (g.busy) {
          return CvButton.secondary(
            label: g.label,
            size: size, focusNode: v.tv ? _tvNodes['music'] : null,
            loading: true,
            semanticLabel: tr('Ajout de {line} à ta musique : {state}', {'line': line, 'state': g.label}),
            onPressed: () => _activity(),
          );
        }
        final bool outdated = g.step == MusicGrabStep.outdated;
        final bool retry = g.step == MusicGrabStep.failed;
        return CvButton.secondary(
          label: outdated ? g.label : (retry ? tr('Réessayer') : tr('Ajouter à ma musique')),
          icon: outdated ? Icons.update_rounded : (retry ? Icons.refresh_rounded : Icons.add_rounded),
          size: size, focusNode: v.tv ? _tvNodes['music'] : null,
          semanticLabel: outdated
              ? tr('Mise à jour du serveur nécessaire pour ajouter des titres')
              : (retry ? tr('Réessayer d’ajouter {line} à ma musique', {'line': line}) : tr('Ajouter {line} à ma musique', {'line': line})),
          disabledReason: tr('Artiste inconnu'),
          onPressed: artist.isEmpty ? null : () => unawaited(_grab(artist, title)),
        );
      },
    );
  }

  // ── Progression du morceau (début et durée connus) ────────────────────────
  Widget _progress(BuildContext context, _View v) {
    final RadioNow? n = v.now;
    if (n == null || !n.timed) return const SizedBox.shrink();
    final CvFormat f = v.f;
    final TextStyle st = CvType.playerTime(f).copyWith(color: CvColors.text2);
    return ValueListenableBuilder<DateTime>(
      valueListenable: _clock,
      builder: (BuildContext context, DateTime t, _) {
        final double e = n.elapsedAt(t) ?? 0;
        // Fin dépassée d'une minute (pub, émission) : plus de barre en attendant la suite.
        if (e > n.duration + 60 || e < -30) return const SizedBox.shrink();
        final double pos = e.clamp(0.0, n.duration.toDouble());
        return Semantics(
          label: tr('Progression du morceau'),
          value: tr('{pos} sur {total}', {'pos': _mmss(pos), 'total': _mmss(n.duration.toDouble())}),
          excludeSemantics: true,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            CvMeter(value: pos / n.duration, height: CvSizes.progressHeight, color: v.accent),
            const SizedBox(height: CvSpace.s2),
            Row(children: [
              Text(_mmss(pos), style: st),
              const Spacer(),
              Text(_mmss(n.duration.toDouble()), style: st),
            ]),
          ]),
        );
      },
    );
  }

  // ── Commandes : ⏮ radio précédente · ⏯ · radio suivante ⏭ ────────────────
  Widget _controls(BuildContext context, _View v, {required bool center}) {
    final CvFormat f = v.f;
    final double big = f.isTv ? 60 : 80;
    final double side = f.isTv ? 44 : 56;
    final double gap = f.isPhone ? CvSpace.s8 : CvSpace.s6;
    final RadioStation? prev = _rc.neighbor(-1);
    final RadioStation? next = _rc.neighbor(1);
    return Row(
      mainAxisAlignment: center ? MainAxisAlignment.center : MainAxisAlignment.start,
      children: [
        _RoundControl(
          icon: Icons.skip_previous_rounded,
          size: side,
          focusNode: v.tv ? _tvNodes['previous'] : null,
          tooltip: prev == null ? tr('Radio précédente') : tr('Radio précédente : {name}', {'name': prev.name}),
          onTap: prev == null ? null : () => _zap(-1),
        ),
        SizedBox(width: gap),
        _PlayButton(
          size: big,
          phase: v.phase,
          buffering: v.buffering,
          glow: v.accent,
          focusNode: _playNode,
          onTap: _toggle,
        ),
        SizedBox(width: gap),
        _RoundControl(
          icon: Icons.skip_next_rounded,
          size: side,
          focusNode: v.tv ? _tvNodes['next'] : null,
          tooltip: next == null ? tr('Radio suivante') : tr('Radio suivante : {name}', {'name': next.name}),
          onTap: next == null ? null : () => _zap(1),
        ),
      ],
    );
  }

  // ── Actions : épingler · minuterie · copier ───────────────────────────────
  Widget _actions(BuildContext context, _View v, {required bool center}) {
    final CvFormat f = v.f;
    final RadioStation s = v.station;
    return Wrap(
      alignment: center ? WrapAlignment.center : WrapAlignment.start,
      spacing: f.isPhone ? CvSpace.s4 : CvSpace.s3,
      runSpacing: CvSpace.s3,
      children: [
        _ActionTile(
          icon: Icons.nightlight_round,
          label: tr('Veille'),
          focusNode: v.tv ? _tvNodes['sleep'] : null,
          semanticLabel: tr('Mode veille radio'),
          onTap: () => ScreensaverHost.preview(context, radio: true),
        ),
        _ActionTile(
          icon: v.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
          label: v.pinned ? tr('Épinglée') : tr('Épingler'),
          focusNode: v.tv ? _tvNodes['pin'] : null,
          semanticLabel: v.pinned ? tr('Retirer {name} de l’accueil', {'name': s.name}) : tr('Épingler {name} à l’accueil', {'name': s.name}),
          active: v.pinned,
          onTap: () => _pin(s),
        ),
        ValueListenableBuilder<DateTime>(
          valueListenable: _clock,
          builder: (BuildContext context, DateTime _, Widget? __) {
            final Duration? left = _rc.sleepLeft;
            return _ActionTile(
              icon: left != null ? Icons.bedtime_rounded : Icons.bedtime_outlined,
              label: left != null ? _countdown(left) : tr('Minuterie'),
              focusNode: v.tv ? _tvNodes['timer'] : null,
              semanticLabel: left != null ? tr('Minuterie de sommeil : arrêt dans {time}', {'time': _countdown(left)}) : tr('Minuterie de sommeil'),
              active: left != null,
              onTap: () => unawaited(_sleepSheet()),
            );
          },
        ),
        _ActionTile(
          icon: Icons.content_copy_rounded,
          label: tr('Copier'),
          focusNode: v.tv ? _tvNodes['copy'] : null,
          semanticLabel: v.song ? tr('Copier {line}', {'line': _songLine(v.artist, v.songTitle)}) : tr('Copier le titre'),
          onTap: v.song ? () => unawaited(_copy(v.artist, v.songTitle)) : null,
        ),
      ],
    );
  }

  // ── Onglets : « Déjà joué » · « Autres radios » ───────────────────────────
  Widget _tabs(BuildContext context, _View v, {required bool center}) {
    final Widget seg = CvSegmented<_Tab>(
      segments: <CvSegment<_Tab>>[
        CvSegment<_Tab>(_Tab.history, tr('Déjà joué'), icon: Icons.history_rounded),
        CvSegment<_Tab>(_Tab.stations, tr('Autres radios'), icon: Icons.radio_rounded),
      ],
      selected: _tab,
      onChanged: (_Tab t) {
        _activity();
        setState(() => _tab = t);
      },
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      center ? Center(child: seg) : seg,
      const SizedBox(height: CvSpace.s3),
      AnimatedSwitcher(
        duration: CvMotion.of(context, CvMotion.base),
        layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
          alignment: Alignment.topCenter,
          children: <Widget>[...previous, if (current != null) current],
        ),
        child: KeyedSubtree(
          key: ValueKey<_Tab>(_tab),
          child: _tab == _Tab.history ? _historyList(context, v) : _stationStrip(context, v),
        ),
      ),
    ]);
  }

  Widget _note(CvFormat f, String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s4, horizontal: CvSpace.s2),
        child: Text(text, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
      );

  Widget _historyList(BuildContext context, _View v) {
    final CvFormat f = v.f;
    if (!v.station.hasNow) return _note(f, tr('Cette station n’annonce pas ses titres : pas d’historique.'));
    final List<RadioHistoryItem>? h = _history;
    if (h == null) {
      return _historyFailed
          ? _note(f, tr('L’historique est indisponible pour le moment.'))
          : const CvSkeletonList(rows: 4);
    }
    if (h.isEmpty) return _note(f, tr('Les titres joués s’afficheront ici.'));
    // Minute (« il y a 5 min ») et ajouts à la musique en cours (« Téléchargement 42 % »).
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[_minute, _grabs]),
      builder: (BuildContext context, Widget? _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[for (final RadioHistoryItem it in h) _historyRow(context, v, it)],
      ),
    );
  }

  Widget _historyRow(BuildContext context, _View v, RadioHistoryItem it) {
    final CvFormat f = v.f;
    final double thumb = f.isTv ? 56 : 48;
    final String ago = _ago(it.at);
    final String sub = <String>[if (it.artist.isNotEmpty) it.artist, if (ago.isNotEmpty) ago].join(' · ');
    final MusicGrabState g = _grabs.stateOf(it.artist, it.title);
    final bool inLib = it.library != null || g.done;
    // Ajout en cours (« Recherche… », « Téléchargement 42 % ») ou échoué.
    final bool busy = !inLib && g.busy;
    final bool failed = !inLib && (g.step == MusicGrabStep.failed || g.step == MusicGrabStep.outdated);
    final String state = inLib ? tr('Dans ta musique') : (busy ? g.label : (failed ? tr('Échec de l’ajout') : ''));
    final IconData stateIcon =
        inLib ? Icons.check_circle_rounded : (busy ? Icons.downloading_rounded : Icons.error_outline_rounded);
    final Color stateColor = inLib ? CvColors.watched : (busy ? CvColors.accent : CvColors.danger);
    // Téléphone : la pastille passe sous l'artiste (en fin de ligne, elle mangeait le texte).
    final bool compact = f.isPhone;
    final Widget? tag = state.isEmpty
        ? null
        : CvStatusPill(
            state,
            tone: inLib ? CvTone.success : (busy ? CvTone.accent : CvTone.danger),
            icon: inLib ? Icons.check_rounded : stateIcon,
          );
    Widget? subtitleWidget;
    if (compact && state.isNotEmpty) {
      final TextStyle cap = CvType.caption(f);
      subtitleWidget = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: cap.copyWith(color: CvColors.text2)),
        const SizedBox(height: CvSpace.s1 / 2),
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(stateIcon, size: CvSizes.iconSm - 2, color: stateColor),
          const SizedBox(width: CvSpace.s1),
          Flexible(
            child: Text(state,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: cap.copyWith(color: stateColor, fontWeight: FontWeight.w700)),
          ),
        ]),
      ]);
    }
    return Builder(
      builder: (BuildContext anchor) => CvListRow(
        radius: CvRadius.md,
        leading: SizedBox.square(
          dimension: thumb,
          child: ClipRRect(borderRadius: CvRadius.brSm, child: _Cover(url: it.artwork, size: thumb)),
        ),
        title: it.title,
        subtitle: sub,
        subtitleWidget: subtitleWidget,
        trailing: (compact || tag == null) ? null : Padding(padding: const EdgeInsets.only(right: CvSpace.s2), child: tag),
        onTap: () => unawaited(_songMenu(anchor, it.artist, it.title, it.library)),
      ),
    );
  }

  /// Épinglées d'abord, puis la région de la radio (incontournables d'abord).
  List<RadioStation> _others(RadioStation s) {
    final List<RadioStation> out = <RadioStation>[];
    final Set<String> seen = <String>{};
    void add(RadioStation? x) {
      if (x != null && seen.add(x.id)) out.add(x);
    }

    for (final String id in _rc.pinsN.value) {
      add(_rc.stationById(id));
    }
    for (final RadioStation x in _rc.regionOf(s)) {
      add(x);
    }
    return out;
  }

  Widget _stationStrip(BuildContext context, _View v) {
    final CvFormat f = v.f;
    final List<RadioStation> list = _others(v.station);
    if (list.length < 2) return _note(f, tr('Aucune autre radio pour le moment.'));
    final double tile = f.isTv ? 104 : (f.isPhone ? 76 : 92);
    const double ring = CvFocusStyle.ringGap + CvFocusStyle.ringWidth;
    final double h = tile + CvSpace.s2 + cvLineHeight(context, CvType.caption(f)) + 2 * ring + CvSpace.s2;
    return SizedBox(
      height: h,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsets.all(ring),
        itemCount: list.length,
        separatorBuilder: (BuildContext context, int i) => SizedBox(width: CvSpace.cardGap(f) + CvSpace.s1),
        itemBuilder: (BuildContext context, int i) {
          final RadioStation s = list[i];
          final bool current = _rc.isCurrent(s.id);
          return _StationTile(
            station: s,
            size: tile,
            current: current,
            live: current && v.playing,
            pinned: _rc.isPinned(s.id),
            onTap: () {
              _activity();
              if (current) {
                unawaited(_rc.toggle());
              } else {
                unawaited(_rc.play(s));
              }
            },
          );
        },
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// PIÈCES
// ═══════════════════════════════════════════════════════════════════════════

/// Fond : pochette (ou logo) très floue — décodée en 24 px et agrandie, un flou sans
/// filtre ni coût GPU (TV comprise) — voile sombre, dégradé de la couleur d'ambiance et
/// bas assombri pour les listes. Fondu enchaîné au changement d'image ou de couleur.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.image, required this.accent});

  final String image;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final tv = CvTokens.of(context).isTv;
    final Duration fade = CvMotion.of(context, CvMotion.hero * 2);
    return RepaintBoundary(
      child: Stack(fit: StackFit.expand, children: [
        const ColoredBox(color: CvColors.bg),
        AnimatedSwitcher(
          duration: fade,
          child: image.isEmpty
              ? const SizedBox.expand(key: ValueKey<String>(''))
              : KeyedSubtree(
                  key: ValueKey<String>(image),
                  child: Transform.scale(
                    scale: tv ? 1.03 : 1.25,
                    child: CachedNetworkImage(
                      imageUrl: image,
                      fit: BoxFit.cover,
                      width: double.infinity,
                      height: double.infinity,
                      memCacheWidth: tv ? decodeCap(context, MediaQuery.sizeOf(context).width, maxCap: 1920) : 24,
                      filterQuality: FilterQuality.high,
                      fadeInDuration: Duration.zero,
                      fadeOutDuration: Duration.zero,
                      placeholder: (_, __) => const SizedBox.expand(),
                      errorWidget: (_, __, ___) => const SizedBox.expand(),
                    ),
                  ),
                ),
        ),
        ColoredBox(color: CvColors.bg.withValues(alpha: 0.58)),
        TweenAnimationBuilder<Color?>(
          tween: ColorTween(end: accent),
          duration: fade,
          curve: CvMotion.inOut,
          builder: (BuildContext context, Color? c, _) {
            final Color a = c ?? accent;
            return DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[a.withValues(alpha: 0.46), a.withValues(alpha: 0.14), a.withValues(alpha: 0)],
                  stops: const <double>[0, 0.5, 1],
                ),
              ),
            );
          },
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: <Color>[CvColors.bg.withValues(alpha: 0.82), CvColors.bg.withValues(alpha: 0)],
              stops: const <double>[0, 0.55],
            ),
          ),
        ),
      ]),
    );
  }
}

/// Grande pochette carrée arrondie (ombre teintée) + pastille du logo de la station ;
/// sans pochette : le logo posé sur une plaque de sa couleur.
class _ArtBox extends StatelessWidget {
  const _ArtBox({
    required this.station,
    required this.artwork,
    required this.size,
    required this.radius,
    required this.accent,
  });

  final RadioStation station;
  final String artwork;
  final double size;
  final double radius;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final BorderRadius br = BorderRadius.circular(radius);
    final double logo = (size * 0.2).clamp(40.0, 76.0);
    final Widget plate = _LogoPlate(key: ValueKey<String>('logo:${station.id}'), station: station, accent: accent);
    return SizedBox.square(
      dimension: size,
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: br,
              boxShadow: <BoxShadow>[
                ...CvShadows.e3,
                BoxShadow(
                  color: accent.withValues(alpha: 0.32),
                  blurRadius: size * 0.22,
                  offset: Offset(0, size * 0.05),
                ),
              ],
            ),
          ),
        ),
        Positioned.fill(
          child: ClipRRect(
            borderRadius: br,
            child: AnimatedSwitcher(
              duration: CvMotion.of(context, CvMotion.hero),
              child: artwork.isEmpty
                  ? plate
                  : CachedNetworkImage(
                      key: ValueKey<String>(artwork),
                      imageUrl: artwork,
                      fit: BoxFit.cover,
                      width: size,
                      height: size,
                      memCacheWidth: decodeCap(context, size, maxCap: 1000),
                      fadeInDuration: Duration.zero,
                      fadeOutDuration: Duration.zero,
                      placeholder: (_, __) => plate,
                      errorWidget: (_, __, ___) => plate,
                    ),
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(borderRadius: br, border: Border.all(color: CvColors.innerOutline)),
            ),
          ),
        ),
        if (artwork.isNotEmpty)
          Positioned(
            right: size * 0.045,
            bottom: size * 0.045,
            width: logo,
            height: logo,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(logo * 0.24),
                boxShadow: const <BoxShadow>[...CvShadows.onImage, ...CvShadows.e2],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(logo * 0.24),
                child: RadioLogo(station: station),
              ),
            ),
          ),
      ]),
    );
  }
}

/// Pas de pochette : le logo (carré 256 px) au centre d'une plaque de sa couleur.
class _LogoPlate extends StatelessWidget {
  const _LogoPlate({super.key, required this.station, required this.accent});

  final RadioStation station;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color.lerp(accent, CvColors.bg, 0.45) ?? accent,
            Color.lerp(accent, CvColors.bg, 0.85) ?? CvColors.bg,
          ],
        ),
      ),
      child: Center(
        child: FractionallySizedBox(
          widthFactor: 0.56,
          heightFactor: 0.56,
          child: DecoratedBox(
            decoration: const BoxDecoration(borderRadius: CvRadius.brLg, boxShadow: CvShadows.e3),
            child: ClipRRect(borderRadius: CvRadius.brLg, child: RadioLogo(station: station)),
          ),
        ),
      ),
    );
  }
}

/// Pochette d'un titre « Déjà joué » (note de musique si absente).
class _Cover extends StatelessWidget {
  const _Cover({required this.url, required this.size});

  final String url;
  final double size;

  @override
  Widget build(BuildContext context) {
    const Widget none = ColoredBox(
      color: CvColors.surface2,
      child: Center(child: Icon(Icons.music_note_rounded, size: CvSizes.iconMd, color: CvColors.text3)),
    );
    if (url.isEmpty) return none;
    return CachedNetworkImage(
      imageUrl: url,
      fit: BoxFit.cover,
      width: size,
      height: size,
      memCacheWidth: decodeCap(context, size, maxCap: 240),
      fadeInDuration: CvMotion.of(context, CvMotion.base),
      placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
      errorWidget: (_, __, ___) => none,
    );
  }
}

/// Grand bouton lecture / pause : disque BLANC (action principale), halo de la couleur
/// d'ambiance ; anneau pendant la connexion ou la mise en mémoire.
class _PlayButton extends StatelessWidget {
  const _PlayButton({
    required this.size,
    required this.phase,
    required this.buffering,
    required this.glow,
    required this.focusNode,
    required this.onTap,
  });

  final double size;
  final RadioPhase phase;
  final bool buffering;
  final Color glow;
  final FocusNode focusNode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final String label = switch (phase) {
      RadioPhase.playing => tr('Pause'),
      RadioPhase.connecting => tr('Connexion en cours, touche pour arrêter'),
      RadioPhase.error => tr('Réessayer'),
      _ => tr('Écouter'),
    };
    final IconData icon = switch (phase) {
      RadioPhase.playing || RadioPhase.connecting => Icons.pause_rounded,
      RadioPhase.error => Icons.refresh_rounded,
      _ => Icons.play_arrow_rounded,
    };
    final bool spin = phase == RadioPhase.connecting || (phase == RadioPhase.playing && buffering);
    return CvFocusable(
      focusNode: focusNode,
      autofocus: CvTokens.of(context).isTv,
      onTap: onTap,
      radius: size / 2,
      focusScale: CvFocusStyle.controlScaleFor(context),
      semanticLabel: label,
      child: SizedBox.square(
        dimension: size,
        child: Stack(alignment: Alignment.center, children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: CvColors.cta,
              shape: BoxShape.circle,
              boxShadow: <BoxShadow>[
                BoxShadow(color: glow.withValues(alpha: 0.42), blurRadius: size * 0.5),
                ...CvShadows.e2,
              ],
            ),
            child: SizedBox.square(dimension: size),
          ),
          Icon(icon, size: size * 0.5, color: CvColors.ctaInk),
          if (spin)
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(size * 0.07),
                child: CircularProgressIndicator(strokeWidth: 2.5, color: CvColors.ctaInk.withValues(alpha: 0.45)),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Radio précédente / suivante : icône sur disque translucide ; TV : s'inverse au focus.
class _RoundControl extends StatelessWidget {
  const _RoundControl({required this.icon, required this.size, required this.tooltip, this.onTap, this.focusNode});
  final FocusNode? focusNode;

  final IconData icon;
  final double size;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bool tv = CvTokens.of(context).isTv;
    final bool disabled = onTap == null;
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: CvFocusable(
        focusNode: focusNode,
        onTap: onTap,
        enabled: !disabled,
        radius: size / 2,
        focusScale: CvFocusStyle.controlScaleFor(context),
        showRing: !tv,
        halo: !tv,
        semanticLabel: tooltip,
        builder: (BuildContext context, bool focused) {
          final bool inv = tv && focused;
          return AnimatedContainer(
            duration: CvMotion.of(context, CvMotion.fast),
            curve: CvMotion.standard,
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: inv ? CvColors.cta : CvColors.fill1,
              border: Border.all(color: inv ? CvColors.cta : CvColors.stroke2),
            ),
            child: Icon(
              icon,
              size: size * 0.54,
              color: inv ? CvColors.ctaInk : (disabled ? CvColors.textDisabled : CvColors.text1),
            ),
          );
        },
      ),
    );
  }
}

/// Action secondaire (épingler, minuterie, copier) : disque + libellé dessous.
/// TV : s'inverse au focus ; `active` = teinte accent (épinglée, minuterie en cours).
class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.label,
    required this.semanticLabel,
    this.active = false,
    this.onTap,
    this.focusNode,
  });

  final IconData icon;
  final String label;
  final String semanticLabel;
  final bool active;
  final FocusNode? focusNode;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final double d = f.isTv ? 40 : 48;
    final bool disabled = onTap == null;
    return SizedBox(
      width: f.isTv ? 76 : 84,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        CvFocusable(
          focusNode: focusNode,
          onTap: onTap,
          enabled: !disabled,
          radius: d / 2,
          focusScale: CvFocusStyle.controlScaleFor(context),
          showRing: !f.isTv,
          halo: !f.isTv,
          semanticLabel: semanticLabel,
          builder: (BuildContext context, bool focused) {
            final bool inv = f.isTv && focused;
            return AnimatedContainer(
              duration: CvMotion.of(context, CvMotion.fast),
              curve: CvMotion.standard,
              width: d,
              height: d,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: inv ? CvColors.cta : (active ? CvColors.accentSoft : CvColors.fill1),
                border: Border.all(
                  color: inv ? CvColors.cta : (active ? CvColors.accent.withValues(alpha: 0.6) : CvColors.stroke2),
                ),
              ),
              child: Icon(
                icon,
                size: f.isTv ? 26 : CvSizes.iconMd + 2,
                color: inv
                    ? CvColors.ctaInk
                    : disabled
                        ? CvColors.textDisabled
                        : (active ? CvColors.accent : CvColors.text1),
              ),
            );
          },
        ),
        const SizedBox(height: CvSpace.s2),
        ExcludeSemantics(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: CvType.caption(f).copyWith(
              color: disabled ? CvColors.textDisabled : (active ? CvColors.text1 : CvColors.text2),
              fontFeatures: CvType.tabular,
            ),
          ),
        ),
      ]),
    );
  }
}

/// Tuile « Autres radios » : logo carré (anneau de focus autour du logo seul), nom
/// dessous ; la radio en écoute est cerclée, avec l'égaliseur ; épinglée = punaise.
class _StationTile extends StatelessWidget {
  const _StationTile({
    required this.station,
    required this.size,
    required this.current,
    required this.live,
    required this.pinned,
    required this.onTap,
  });

  final RadioStation station;
  final double size;
  final bool current;
  final bool live;
  final bool pinned;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final double r = CvRadius.card(f) + 2;
    final double inset = f.isTv ? CvSpace.s2 : CvSpace.s1 + 1;
    return SizedBox(
      width: size,
      child: Column(children: [
        CvFocusable(
          onTap: onTap,
          radius: r,
          focusScale: CvFocusStyle.controlScaleFor(context),
          semanticLabel: [
            station.name,
            if (current) (live ? tr('en écoute') : tr('choisie, en pause')),
            if (pinned) tr('épinglée à l’accueil'),
          ].join(', '),
          child: SizedBox.square(
            dimension: size,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(r),
              child: Stack(fit: StackFit.expand, children: [
                RadioLogo(station: station),
                if (current)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(r),
                      border: Border.all(color: CvColors.accent, width: 2.5),
                    ),
                  ),
                if (live)
                  Positioned(
                    right: inset,
                    bottom: inset,
                    child: const _Disc(child: RadioEqualizer(active: true, size: CvSizes.iconSm - 4, color: CvColors.text1)),
                  ),
                if (pinned)
                  Positioned(
                    left: inset,
                    bottom: inset,
                    child: const _Disc(child: Icon(Icons.push_pin_rounded, size: CvSizes.iconSm - 4, color: CvColors.text1)),
                  ),
              ]),
            ),
          ),
        ),
        const SizedBox(height: CvSpace.s2),
        ExcludeSemantics(
          child: Text(
            station.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: CvType.caption(f).copyWith(
              color: current ? CvColors.text1 : CvColors.text2,
              fontWeight: current ? FontWeight.w700 : null,
            ),
          ),
        ),
      ]),
    );
  }
}

/// Petit disque sombre posé sur un logo (égaliseur, punaise).
class _Disc extends StatelessWidget {
  const _Disc({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        width: CvSizes.iconLg,
        height: CvSizes.iconLg,
        alignment: Alignment.center,
        decoration: const BoxDecoration(color: CvColors.imageOutline, shape: BoxShape.circle),
        child: child,
      );
}

// ═══════════════════════════════════════════════════════════════════════════
// VISUALISEUR (spectre RÉEL, contrat R4)
// ═══════════════════════════════════════════════════════════════════════════

/// Ce que le visualiseur dessine à l'image courante.
class _VizClock extends ChangeNotifier {
  /// Temps de l'animation de secours.
  double t = 0;

  /// « Énergie » de l'animation de secours (0 = repos, 1 = pleine lecture).
  double level = 0;

  /// Part des VRAIES bandes (0 = animation de secours, 1 = spectre réel) : fondu entre
  /// les deux quand les bandes arrivent ou cessent.
  double real = 0;

  /// Bandes affichées (lissées à chaque image), des graves aux aigus.
  final Float64List bands = Float64List(RadioSpectrum.count);

  void changed() => notifyListeners();
}

/// Visualiseur du plein écran, couleur d'ambiance, barres symétriques autour d'une ligne :
/// les VRAIES bandes de fréquences du son joué ([RadioController.spectrum], ~30 fois/s,
/// calées sur ce qu'on entend), graves au centre et aigus vers les bords — la grosse caisse
/// fait battre le cœur, les cymbales scintillent sur les côtés. Entre deux paquets de
/// bandes, chaque image glisse vers les dernières reçues (mouvement fluide à 60 i/s). Aucune
/// bande (vieux téléphone, format inattendu) : animation CALME de secours. En pause, les
/// barres retombent en douceur puis tout s'arrête. `calm` (mouvement réduit, Mode
/// performance / TV) : barres plus larges, mouvement adouci, ~15 images/s. Hors écran
/// (TickerMode) : il ne demande plus de bandes et s'arrête.
class _Visualizer extends StatefulWidget {
  const _Visualizer({required this.color, required this.active, required this.calm, required this.height});

  final Color color;
  final bool active;
  final bool calm;
  final double height;

  @override
  State<_Visualizer> createState() => _VisualizerState();
}

class _VisualizerState extends State<_Visualizer> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);
  final _VizClock _clock = _VizClock();
  final RadioSpectrum _spectrum = RadioController.instance.spectrum;
  bool _listening = false;
  Duration _last = Duration.zero;
  Duration _lastPaint = Duration.zero;
  double _t = 0;
  double _level = 0;
  double _real = 0;

  @override
  void initState() {
    super.initState();
    _level = widget.active ? 1 : 0;
    _clock.level = _level;
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Visible (aucune page par-dessus) : on DEMANDE les bandes au moteur ; caché : non.
    final bool on = TickerMode.of(context);
    if (on != _listening) {
      _listening = on;
      if (on) {
        _spectrum.addListener(_onBands);
      } else {
        _spectrum.removeListener(_onBands);
      }
    }
  }

  @override
  void didUpdateWidget(covariant _Visualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  // Des bandes arrivent pendant l'écoute : la boucle d'images tourne (au cas où).
  void _onBands() {
    if (widget.active && !_ticker.isActive) _sync();
  }

  bool get _bandsUp {
    for (final double b in _clock.bands) {
      if (b > 0.004) return true;
    }
    return false;
  }

  void _sync() {
    final bool need = widget.active || _level > 0 || _bandsUp;
    if (need && !_ticker.isActive) {
      _last = Duration.zero;
      _lastPaint = Duration.zero;
      _ticker.start();
    } else if (!need && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    final double dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.1);
    _last = elapsed;
    final bool calm = widget.calm;
    _t += dt * (calm ? 0.4 : 1.0);
    final bool fresh = _spectrum.fresh;
    // Énergie de l'animation de secours (retombe en pause).
    _level += ((widget.active ? 1.0 : 0.0) - _level) * math.min(1.0, dt * 3.2);
    // Spectre réel ⇄ secours : fondu (~0,3 s) ; en pause, on garde le mélange (tout retombe).
    if (widget.active) _real += ((fresh ? 1.0 : 0.0) - _real) * math.min(1.0, dt * 6);
    // Bandes affichées : elles glissent vers les dernières reçues (rien en pause).
    final Float64List src = _spectrum.bands;
    final Float64List shown = _clock.bands;
    final double k = math.min(1.0, dt * (calm ? 9.0 : 26.0));
    bool up = false;
    for (int i = 0; i < shown.length; i++) {
      final double want = (widget.active && fresh && i < src.length) ? src[i] : 0.0;
      shown[i] += (want - shown[i]) * k;
      if (shown[i] > 0.004) up = true;
    }
    if (!widget.active && _level < 0.01 && !up) {
      _level = 0;
      shown.fillRange(0, shown.length, 0);
      _clock
        ..t = _t
        ..level = 0
        ..real = _real
        ..changed();
      _ticker.stop();
      return;
    }
    if (calm && elapsed - _lastPaint < const Duration(milliseconds: 66)) return;
    _lastPaint = elapsed;
    _clock
      ..t = _t
      ..level = _level
      ..real = _real
      ..changed();
  }

  @override
  void dispose() {
    if (_listening) _spectrum.removeListener(_onBands);
    _ticker.dispose();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: RepaintBoundary(
          child: SizedBox(
            height: widget.height,
            width: double.infinity,
            child: CustomPaint(painter: _VizPainter(_clock, widget.color, widget.calm)),
          ),
        ),
      );
}

class _VizPainter extends CustomPainter {
  _VizPainter(this.c, this.color, this.calm) : super(repaint: c);

  final _VizClock c;
  final Color color;
  final bool calm;

  // Tirages fixes par barre (phase, vitesse) : même « personnalité » à chaque ouverture.
  static final List<List<double>> _seed = () {
    final math.Random r = math.Random(29);
    return List<List<double>>.generate(
        128, (_) => <double>[r.nextDouble(), r.nextDouble(), r.nextDouble(), r.nextDouble()]);
  }();

  /// Bande lue à la distance [a] du centre (0 = graves, 1 = aigus), interpolée.
  static double _bandAt(Float64List b, double a) {
    if (b.isEmpty) return 0;
    final double pos = a.clamp(0.0, 1.0) * (b.length - 1);
    final int i = pos.floor();
    if (i >= b.length - 1) return b[b.length - 1];
    final double f = pos - i;
    return b[i] + (b[i + 1] - b[i]) * f;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final double bw = calm ? 6 : 4;
    final double gap = calm ? 5 : 3.5;
    final int n = ((size.width + gap) / (bw + gap)).floor().clamp(8, 128);
    final double total = n * bw + (n - 1) * gap;
    final double x0 = (size.width - total) / 2;
    final double mid = size.height / 2;
    final double t = c.t;
    final double level = c.level;
    final double real = c.real.clamp(0.0, 1.0);
    final Float64List bands = c.bands;
    // Pulsation ~118 BPM de l'animation de secours : les barres « tapent » un peu ensemble.
    final double beat =
        real >= 1 ? 0 : math.pow(math.max(0.0, math.cos(2 * math.pi * t * 118 / 60)), 6).toDouble();
    final Paint p = Paint()..isAntiAlias = true;
    const double rest = 0.09;
    for (int i = 0; i < n; i++) {
      final double u = n == 1 ? 0 : (i / (n - 1)) * 2 - 1; // −1 … 1
      double sim = rest;
      if (real < 1) {
        final List<double> s = _seed[i % _seed.length];
        final double env = 0.34 + 0.66 * math.pow(math.cos(u * math.pi / 2), 1.3).toDouble();
        final double w1 = 0.5 + 0.5 * math.sin(2 * math.pi * (t * (0.55 + s[0] * 1.25) + s[1]));
        final double w2 = 0.5 + 0.5 * math.sin(2 * math.pi * (t * (0.17 + s[2] * 0.33) + s[3]));
        final double dyn =
            ((0.16 + 0.66 * w1 * (0.5 + 0.5 * w2) + 0.22 * beat * (1 - u.abs())) * env).clamp(0.0, 1.0);
        sim = rest + (dyn - rest) * level;
      }
      // Vraies bandes : graves au centre, aigus vers les bords.
      final double spec = rest + (1 - rest) * _bandAt(bands, u.abs());
      final double v = sim + (spec - sim) * real;
      final double h = math.max(bw, size.height * v.clamp(rest, 1.0));
      final double x = x0 + i * (bw + gap);
      p.color = color.withValues(alpha: 0.38 + 0.62 * (h / size.height).clamp(0.0, 1.0));
      canvas.drawRRect(
        RRect.fromLTRBR(x, mid - h / 2, x + bw, mid + h / 2, Radius.circular(bw / 2)),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _VizPainter old) => old.color != color || old.calm != calm || !identical(old.c, c);
}
