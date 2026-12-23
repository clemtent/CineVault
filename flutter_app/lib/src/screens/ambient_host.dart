import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../main.dart' show appNavigatorKey;
import '../app_state.dart';
import '../music_controller.dart';
import '../radio.dart';
import '../responsive.dart';
import '../theme.dart';
import '../video_service.dart';
import 'screensaver_presentation.dart';

/// Les menus et dialogues doivent rester utilisables sans déclencher la veille.
class ScreensaverObserver extends NavigatorObserver {
  int _popups = 0;
  bool get popupOpen => _popups > 0;
  void _add(Route<dynamic>? r, int d) {
    if (r is PopupRoute) _popups = (_popups + d).clamp(0, 1 << 20);
  }
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _add(route, 1);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _add(route, -1);
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _add(route, -1);
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _add(oldRoute, -1); _add(newRoute, 1);
  }
}
final screensaverObserver = ScreensaverObserver();

enum ScreensaverMode { cinema, music, radio }

/// La musique fonctionne aussi sur téléphone, partout dans l'APK.
/// Les vidéos et les dialogues ont priorité. Aucun démarrage audio ici.
ScreensaverMode? idleScreensaverMode({
  required bool foreground, required bool video, required bool popup,
  required bool inhibited, required bool bigScreen, required bool cinemaEnabled,
  required bool musicEnabled, required bool musicPlaying, required bool hasArtwork,
  required Duration idle, required int cinemaDelay, required int musicDelay,
  bool radioPlaying = false, bool radioEnabled = true, int radioDelay = 2,
}) {
  if (!foreground || video || popup || inhibited) return null;
  if (radioPlaying) {
    return radioEnabled && idle >= Duration(minutes: radioDelay.clamp(1, 60)) ? ScreensaverMode.radio : null;
  }
  if (musicPlaying && musicEnabled) {
    return idle >= Duration(minutes: musicDelay.clamp(1, 60)) ? ScreensaverMode.music : null;
  }
  if (!musicPlaying && bigScreen && cinemaEnabled && hasArtwork &&
      idle >= Duration(minutes: cinemaDelay.clamp(1, 60))) {
    return ScreensaverMode.cinema;
  }
  return null;
}

/// Route au-dessus de toute l'APK : ni la page courante ni la file audio ne sont recréées.
/// Le premier appui de réveil est absorbé par la route, jamais transmis à une tuile.
class ScreensaverHost extends StatefulWidget {
  const ScreensaverHost({super.key, required this.child});
  final Widget child;
  static final Set<Object> inhibitors = <Object>{};
  static _ScreensaverHostState? _active;
  static ScreensaverMode? get activeMode => _active?._mode;
  static bool get keepsAudioAwake => _active?._wakeHeld ?? false;
  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static void preview(BuildContext context, {bool music = false, bool radio = false}) {
    if (!supported) return;
    _active?._show(radio ? ScreensaverMode.radio : music ? ScreensaverMode.music : ScreensaverMode.cinema);
  }
  @override
  State<ScreensaverHost> createState() => _ScreensaverHostState();
}

class _ScreensaverHostState extends State<ScreensaverHost> with WidgetsBindingObserver {
  Timer? _tick;
  DateTime _last = DateTime.now();
  Route<void>? _route;
  ScreensaverMode? _mode;
  bool _foreground = true, _bigScreen = false, _wakeHeld = false, _closing = false;
  SharedPreferences? _prefs;
  final _music = MusicController.instance;
  final _radio = RadioController.instance;
  FocusNode? _previousFocus;
  bool get _showing => _route != null;
  bool get _musicEnabled => _prefs?.getBool('cv_screensaver_music') ?? true;
  bool get _radioEnabled => _prefs?.getBool('cv_screensaver_radio') ?? true;

  @override
  void initState() {
    super.initState();
    ScreensaverHost._active = this;
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_onKey);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    _music.addListener(_musicChanged);
    _radio.addListener(_radioChanged);
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      _prefs = p; _syncWake();
    });
    _tick = Timer.periodic(const Duration(seconds: 5), (_) => _check());
  }

  void _musicChanged() {
    _syncWake();
    if (_mode == ScreensaverMode.music && !_music.hasTrack) _hide();
    if (_mode == ScreensaverMode.radio && _music.playing) _hide();
  }
  void _radioChanged() {
    _syncWake();
    if (_mode == ScreensaverMode.radio && !_radio.active) _hide();
    if (_mode == ScreensaverMode.music && _radio.playing) _hide();
  }

  void _syncWake() {
    final want = ScreensaverHost.supported && _foreground &&
        ((_musicEnabled && _music.hasTrack && _music.playing) || (_radioEnabled && _radio.engaged)) && !VideoService.fullscreen &&
        !VideoService.instance.active && ScreensaverHost.inhibitors.isEmpty;
    if (want == _wakeHeld) return;
    _wakeHeld = want;
    if (want) {
      unawaited(WakelockPlus.enable().catchError((Object _) {}));
    } else if (!VideoService.fullscreen && !VideoService.instance.active && ScreensaverHost.inhibitors.isEmpty) {
      unawaited(WakelockPlus.disable().catchError((Object _) {}));
    }
  }

  bool _onKey(KeyEvent event) {
    // Retirer la route ici laisserait le même OK activer le bouton situé dessous.
    if (!_showing && (event is KeyDownEvent || event is KeyRepeatEvent)) _last = DateTime.now();
    return false;
  }
  void _onPointer(PointerEvent event) {
    if (!_showing && (event is PointerDownEvent || event is PointerMoveEvent || event is PointerSignalEvent)) {
      _last = DateTime.now();
    }
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _last = DateTime.now();
    _syncWake();
    if (!_foreground) _hide();
  }

  void _check() {
    if (!mounted || !ScreensaverHost.supported) return;
    _syncWake();
    if (_showing) {
      if (VideoService.fullscreen || VideoService.instance.active) _hide();
      return;
    }
    final app = context.read<AppState>();
    final mode = idleScreensaverMode(
      foreground: _foreground, video: VideoService.fullscreen || VideoService.instance.active,
      popup: screensaverObserver.popupOpen, inhibited: ScreensaverHost.inhibitors.isNotEmpty,
      bigScreen: _bigScreen, cinemaEnabled: _prefs?.getBool('cv_screensaver') ?? true,
      musicEnabled: _musicEnabled, musicPlaying: _music.hasTrack && _music.playing,
      hasArtwork: app.movies.any((m) => m.backdropPath.isNotEmpty) || app.series.any((s) => s.backdropPath.isNotEmpty),
      idle: DateTime.now().difference(_last), cinemaDelay: _prefs?.getInt('cv_screensaver_delay_min') ?? 5,
      musicDelay: _prefs?.getInt('cv_screensaver_music_delay_min') ?? 2,
      radioPlaying: _radio.engaged, radioEnabled: _radioEnabled,
      radioDelay: _prefs?.getInt('cv_screensaver_radio_delay_min') ?? 2,
    );
    if (mode != null) _show(mode);
  }

  void _show(ScreensaverMode mode) {
    final nav = appNavigatorKey.currentState;
    if (_showing || nav == null || !_foreground || VideoService.fullscreen || VideoService.instance.active) return;
    _previousFocus = FocusManager.instance.primaryFocus;
    _mode = mode;
    final app = context.read<AppState>();
    _closing = false;
    _route = PageRouteBuilder<void>(
      opaque: true, barrierDismissible: false,
      transitionDuration: CvMotion.of(context, CvMotion.hero),
      reverseTransitionDuration: CvMotion.of(context, CvMotion.slow),
      pageBuilder: (context, a, b) => AmbientScreensaver(
        music: mode == ScreensaverMode.music, radio: mode == ScreensaverMode.radio, app: app, onDismiss: _hide),
      transitionsBuilder: (context, a, b, child) => FadeTransition(opacity: a, child: child),
    );
    nav.push(_route!).then((_) {
      _route = null; _mode = null; _closing = false; _last = DateTime.now();
      final focus = _previousFocus; _previousFocus = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && focus?.context != null && focus!.canRequestFocus) focus.requestFocus();
      });
    });
  }

  void _hide() {
    final route = _route;
    if (route == null || _closing) return;
    _closing = true;
    final nav = route.navigator;
    if (route.isCurrent) { nav?.pop(); } else { nav?.removeRoute(route); }
  }

  @override
  void dispose() {
    if (ScreensaverHost._active == this) ScreensaverHost._active = null;
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onKey);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    _music.removeListener(_musicChanged);
    _radio.removeListener(_radioChanged);
    _tick?.cancel();
    if (_wakeHeld && !VideoService.fullscreen && !VideoService.instance.active && ScreensaverHost.inhibitors.isEmpty) {
      unawaited(WakelockPlus.disable().catchError((Object _) {}));
    }
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final r = Responsive.of(context);
    _bigScreen = r.isTv || r.isTablet;
    return widget.child;
  }
}
