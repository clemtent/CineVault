import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import '../../main.dart' show routeObserver;
import '../api.dart';
import '../radio.dart' show appAudioBusy;

/// Une seule bande-annonce par fiche visible. L'image reste affichée jusqu'à
/// l'arrivée des premières images ; sortir de la fiche libère le décodeur.
class CvTvDetailPreview extends StatefulWidget {
  const CvTvDetailPreview({super.key, required this.api, required this.tmdbId,
    required this.kind, required this.title, required this.visible, this.onPlayingChanged});
  final Api api;
  final int tmdbId;
  final String kind, title;
  final bool visible;
  final ValueChanged<bool>? onPlayingChanged;
  @override
  State<CvTvDetailPreview> createState() => _CvTvDetailPreviewState();
}

class _CvTvDetailPreviewState extends State<CvTvDetailPreview> with RouteAware, WidgetsBindingObserver {
  VideoPlayerController? _video;
  Timer? _delay, _fade;
  PageRoute<dynamic>? _route;
  int _generation = 0;
  bool _covered = false, _foreground = true, _playing = false, _attempted = false;
  bool get _eligible => mounted && widget.visible && !_covered && _foreground && !appAudioBusy();

  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); }
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute && route != _route) {
      routeObserver.unsubscribe(this); _route = route; routeObserver.subscribe(this, route);
    }
    _arm();
  }
  @override
  void didUpdateWidget(CvTvDetailPreview old) {
    super.didUpdateWidget(old);
    if (old.title != widget.title || old.tmdbId != widget.tmdbId || old.kind != widget.kind) _release();
    if (!widget.visible) { _release(); } else { _arm(); }
  }
  void _arm() {
    if (!_eligible || _attempted || _delay != null) return;
    _delay = Timer(const Duration(seconds: 6), () { _delay = null; _start(); });
  }
  void _notify(bool value) {
    if (_playing == value) return;
    _playing = value; widget.onPlayingChanged?.call(value);
    if (mounted) setState(() {});
  }
  Future<void> _start() async {
    if (!_eligible) return;
    _attempted = true;
    final generation = ++_generation;
    bool current() => _eligible && generation == _generation;
    final prefs = await SharedPreferences.getInstance();
    if (!current() || !(prefs.getBool('cv_tv_trailer_autoplay') ?? true)) return;
    final keys = await widget.api.trailerKeys(widget.tmdbId, widget.kind, widget.title);
    for (final key in keys.take(2)) {
      if (!current()) return;
      VideoPlayerController? video;
      try {
        final ready = await widget.api.trailerPrepare(key).timeout(const Duration(seconds: 20));
        if (!current()) return;
        if (ready == false) continue;
        video = VideoPlayerController.networkUrl(Uri.parse(widget.api.trailerProxyUrl(key)),
          videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
        _video = video;
        await video.initialize().timeout(const Duration(seconds: 12));
        if (!current() || _video != video) {
          if (_video == video) _release(retry: false);
          return;
        }
        await video.setVolume(0);
        video.addListener(_tick);
        await video.play();
        return;
      } catch (_) {
        if (_video == video) _video = null;
        await video?.dispose();
      }
    }
  }
  void _tick() {
    final video = _video;
    if (video == null) return;
    final value = video.value;
    if (value.hasError || (value.duration > Duration.zero && value.position >= value.duration) ||
        value.position >= const Duration(seconds: 75) || !_eligible) {
      _release(retry: false); return;
    }
    if (!_playing && value.isPlaying && value.position > Duration.zero) {
      _notify(true);
      var step = 0;
      _fade = Timer.periodic(const Duration(milliseconds: 100), (timer) {
        if (_video != video || !_eligible || ++step > 10) { timer.cancel(); return; }
        unawaited(video.setVolume(.24 * step / 10).catchError((_) {}));
      });
    }
  }
  void _release({bool retry = true}) {
    ++_generation; _delay?.cancel(); _delay = null; _fade?.cancel(); _fade = null;
    _attempted = !retry;
    final video = _video; _video = null;
    video?.removeListener(_tick);
    if (video != null) { unawaited(video.dispose().catchError((_) {})); }
    // didUpdateWidget peut se produire pendant le build du héros.
    if (_playing) {
      _playing = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_playing) { widget.onPlayingChanged?.call(false); setState(() {}); }
      });
    }
  }
  @override
  void didPushNext() { _covered = true; _release(); }
  @override
  void didPopNext() { _covered = false; _arm(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) { _arm(); } else { _release(); }
  }
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this); routeObserver.unsubscribe(this);
    _release(); super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final video = _video;
    return IgnorePointer(child: ExcludeSemantics(child: AnimatedOpacity(
      opacity: _playing && widget.visible ? 1 : 0, duration: const Duration(milliseconds: 900),
      child: video != null && video.value.isInitialized
        ? ClipRect(child: FittedBox(fit: BoxFit.cover, child: SizedBox(
          width: video.value.size.width, height: video.value.size.height, child: VideoPlayer(video))))
        : const SizedBox.expand(),
    )));
  }
}
