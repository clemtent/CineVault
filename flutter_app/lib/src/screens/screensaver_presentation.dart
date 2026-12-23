import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../app_state.dart';
import '../design/cv_media_title.dart';
import '../i18n.dart';
import '../music_controller.dart';
import '../local_music.dart';
import '../radio.dart';
import '../theme.dart';

typedef AmbientScene = ({String path, String title, String logo, String kind, int year});

/// Présentation seule : aucun rechargement du catalogue, scan ou requête de lecture.
class AmbientScreensaver extends StatefulWidget {
  const AmbientScreensaver({super.key, required this.music, this.radio = false, required this.app, required this.onDismiss});
  final bool music;
  final bool radio;
  final AppState app;
  final VoidCallback onDismiss;
  @override
  State<AmbientScreensaver> createState() => _AmbientScreensaverState();
}

class _AmbientScreensaverState extends State<AmbientScreensaver> {
  final _focus = FocusNode(debugLabel: 'veille-ambiance');
  final _music = MusicController.instance;
  final _radio = RadioController.instance;
  List<AmbientScene> _scenes = [];
  Timer? _slide;
  int _index = 0;
  int _localEpoch = 0;
  String? _localArtwork, _localId;
  @override
  void initState() {
    super.initState();
    final seen = <String>{};
    _scenes = [
      for (final m in widget.app.movies)
        if (m.backdropPath.isNotEmpty && seen.add(m.backdropPath))
          (path: m.backdropPath, title: m.title, logo: m.logoPath, kind: 'Film', year: m.year),
      for (final s in widget.app.series)
        if (s.backdropPath.isNotEmpty && seen.add(s.backdropPath))
          (path: s.backdropPath, title: s.name, logo: s.logoPath, kind: tr('Série'), year: s.year),
    ]..shuffle();
    _scenes = _scenes.take(60).toList();
    if (widget.music) { _music.addListener(_resolveLocalArt); _resolveLocalArt(); }
    if (!widget.music && !widget.radio) {
      _slide = Timer.periodic(CvAmbient.slide, (_) {
        if (!mounted || _scenes.length < 2) return;
        setState(() => _index = (_index + 1) % _scenes.length);
        _preload();
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.requestFocus();
      _preload();
    });
  }
  void _resolveLocalArt() {
    final track = _music.track;
    final id = '${track?['id'] ?? ''}';
    if (_localId == id) return;
    _localId = id; _localArtwork = null;
    final epoch = ++_localEpoch;
    if (track == null || track['local'] != true || _music.localArtPath(track) != null) return;
    final local = LocalMusic.instance.byLocalId((track['local_id'] as num?)?.toInt() ?? 0);
    if (local == null) return;
    unawaited(LocalMusic.instance.artFor(local).then((path) {
      if (mounted && epoch == _localEpoch) setState(() => _localArtwork = path);
    }).catchError((Object _) {}));
  }
  void _preload() {
    if (widget.music || widget.radio || _scenes.length < 2 || widget.app.api == null) return;
    // Une seule image suivante décodée, jamais toute la bibliothèque en mémoire.
    final url = widget.app.api!.imageUrl(_scenes[(_index + 1) % _scenes.length].path, size: 'w1280');
    unawaited(precacheImage(ResizeImage(CachedNetworkImageProvider(url), width: 1280), context,
      onError: (_, __) {}));
  }
  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.handled;
    final key = event.logicalKey;
    // Android transmet Retour au Navigator par son canal système. Le traiter aussi
    // comme une touche de réveil dépilerait deux routes sur certaines télécommandes.
    if (key == LogicalKeyboardKey.goBack) return KeyEventResult.ignored;
    if (widget.radio && _radio.active) {
      if (key == LogicalKeyboardKey.mediaPlayPause || key == LogicalKeyboardKey.mediaPlay || key == LogicalKeyboardKey.mediaPause) {
        if (event is KeyDownEvent) { unawaited(key == LogicalKeyboardKey.mediaPlay ? _radio.resume() :
          key == LogicalKeyboardKey.mediaPause ? _radio.pause() : _radio.toggle()); }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.mediaTrackNext || key == LogicalKeyboardKey.mediaTrackPrevious) {
        if (event is KeyDownEvent) { unawaited(_radio.zap(key == LogicalKeyboardKey.mediaTrackNext ? 1 : -1)); }
        return KeyEventResult.handled;
      }
    }
    if (widget.music && _music.hasTrack) {
      if (key == LogicalKeyboardKey.mediaPlayPause || key == LogicalKeyboardKey.mediaPlay || key == LogicalKeyboardKey.mediaPause) {
        if (event is KeyDownEvent) {
          if (key == LogicalKeyboardKey.mediaPlay) { unawaited(_music.resume()); }
          else if (key == LogicalKeyboardKey.mediaPause) { unawaited(_music.pauseMedia()); }
          else { unawaited(_music.toggle()); }
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.mediaTrackNext || key == LogicalKeyboardKey.mediaTrackPrevious) {
        if (event is KeyDownEvent) unawaited(key == LogicalKeyboardKey.mediaTrackNext ? _music.next() : _music.prev());
        return KeyEventResult.handled;
      }
    }
    // Les touches volume restent celles du système et ne sortent pas de la veille.
    if (key == LogicalKeyboardKey.audioVolumeUp || key == LogicalKeyboardKey.audioVolumeDown || key == LogicalKeyboardKey.audioVolumeMute) {
      return KeyEventResult.ignored;
    }
    widget.onDismiss();
    return KeyEventResult.handled;
  }
  @override
  void dispose() {
    _localEpoch++; _music.removeListener(_resolveLocalArt);
    _slide?.cancel(); _focus.dispose(); super.dispose();
  }
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false, onPopInvokedWithResult: (didPop, result) { if (!didPop) widget.onDismiss(); },
    child: Focus(focusNode: _focus, autofocus: true, onKeyEvent: _key,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: widget.onDismiss,
        onPanStart: (_) => widget.onDismiss(),
        child: Material(color: CvColors.bg,
          child: widget.radio
            ? AnimatedBuilder(animation: _radio, builder: (context, _) => AmbientRadioView(
                station: _radio.station, now: _radio.now, phase: _radio.phase))
            : widget.music
            ? AnimatedBuilder(animation: _music, builder: (context, _) {
                final track = _music.track ?? const <String, dynamic>{};
                final next = _music.index >= 0 && _music.index + 1 < _music.queue.length ? _music.queue[_music.index + 1] : null;
                return AmbientMusicView(track: track, next: next, playing: _music.playing,
                  coverUrl: _music.coverUrl(track), localArt: _music.localArtPath(track) ?? _localArtwork,
                  position: _music.positionN, duration: _music.duration);
              })
            : AmbientCinemaView(scene: _scenes.isEmpty ? null : _scenes[_index], app: widget.app,
                index: _index, count: _scenes.length),
        ),
      ),
    ),
  );
}

/// Grande pochette + titrage éditorial. La progression est le seul sous-arbre audio
/// reconstruit à chaque tick ; les fonds et images gardent leur cache de rendu.
class AmbientMusicView extends StatelessWidget {
  const AmbientMusicView({super.key, required this.track, required this.playing,
    required this.position, required this.duration, this.next, this.coverUrl = '', this.localArt,
    this.artwork, this.artworkFallback, this.live = false, this.statusLabel = '', this.program = '', this.footer});
  final Map<String, dynamic> track;
  final Map<String, dynamic>? next;
  final bool playing;
  final ValueNotifier<Duration> position;
  final Duration duration;
  final String coverUrl;
  final String? localArt;
  /// Point d'injection visuel pour les captures, sans réseau ni lecteur factice.
  final Widget? artwork;
  final Widget? artworkFallback, footer;
  final bool live;
  final String statusLabel, program;

  Widget _image(BuildContext context, {bool background = false}) {
    if (artwork != null) return artwork!;
    final cap = background ? 480 : decodeCap(context, MediaQuery.sizeOf(context).shortestSide * .65, maxCap: 1000);
    final fallback = artworkFallback ?? const DecoratedBox(decoration: BoxDecoration(gradient: CvAmbient.halo),
      child: Center(child: Icon(Icons.graphic_eq_rounded, size: CvSizes.iconXl, color: CvColors.accent)));
    if (localArt?.isNotEmpty == true) {
      return Image.file(File(localArt!), fit: BoxFit.cover, cacheWidth: cap, errorBuilder: (_, __, ___) => fallback);
    }
    if (coverUrl.isEmpty) return fallback;
    return CachedNetworkImage(imageUrl: coverUrl, fit: BoxFit.cover, memCacheWidth: cap,
      fadeInDuration: CvMotion.of(context, CvMotion.hero), placeholder: (_, __) => fallback,
      errorWidget: (_, __, ___) => fallback);
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final title = '${track['title'] ?? tr('Ta musique')}';
    final artist = '${track['artist'] ?? ''}';
    final album = '${track['album'] ?? ''}';
    final key = '${track['id'] ?? ''}|$coverUrl|$localArt';
    return LayoutBuilder(builder: (context, box) {
      final portrait = box.maxHeight > box.maxWidth;
      final compact = box.maxHeight < 430;
      final inset = f.isTv ? CvSpace.tvSafe : EdgeInsets.all(portrait ? CvSpace.s6 : CvSpace.s8);
      final artSize = portrait
          ? math.min(box.maxWidth * .72, box.maxHeight * .37)
          : math.min(box.maxHeight * (compact ? .48 : .60), box.maxWidth * .34);
      final art = RepaintBoundary(child: AnimatedSwitcher(
        duration: CvMotion.of(context, CvAmbient.dissolve),
        child: Container(key: ValueKey(key), width: artSize, height: artSize,
          decoration: BoxDecoration(borderRadius: CvRadius.brMd, boxShadow: CvShadows.e3),
          child: ClipRRect(borderRadius: CvRadius.brMd, child: _image(context))),
      ));
      final info = Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: portrait ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (live) RadioEqualizer(active: playing) else _PlayingMark(playing: playing),
            const SizedBox(width: CvSpace.s2),
            Text(statusLabel.isNotEmpty ? statusLabel : playing ? tr('EN ÉCOUTE') : tr('EN PAUSE'), style: CvType.overline(f)),
          ]),
          SizedBox(height: compact ? CvSpace.s2 : CvSpace.s4),
          if (program.isNotEmpty && !compact) ...[
            Text(program, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
            const SizedBox(height: CvSpace.s2),
          ],
          AnimatedSwitcher(duration: CvMotion.of(context, CvMotion.hero),
            child: Text(title, key: ValueKey(title), maxLines: compact ? 2 : 3,
              overflow: TextOverflow.ellipsis, textAlign: portrait ? TextAlign.center : TextAlign.start,
              style: CvType.display(f))),
          const SizedBox(height: CvSpace.s3),
          Text(artist, maxLines: 2, overflow: TextOverflow.ellipsis,
            textAlign: portrait ? TextAlign.center : TextAlign.start,
            style: CvType.titleLg(f).copyWith(color: CvColors.text2, fontWeight: FontWeight.w500)),
          if (album.isNotEmpty && album.toLowerCase() != title.toLowerCase() && album.toLowerCase() != artist.toLowerCase() && !compact) ...[
            const SizedBox(height: CvSpace.s2),
            Text(album, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
          ],
          SizedBox(height: compact ? CvSpace.s4 : CvSpace.s6),
          if (!live || duration > Duration.zero) _MusicProgress(position: position, duration: duration)
          else Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.sensors_rounded, size: CvSizes.iconSm, color: CvColors.accent),
            const SizedBox(width: CvSpace.s2),
            Text(playing ? tr('Écoute en direct') : tr('Écoute en pause'), style: CvType.caption(f)),
          ]),
        ]);
      return ClipRect(child: Stack(fit: StackFit.expand, children: [
        // Flou sur une image réduite et mise en cache, jamais sur l'arbre entier.
        RepaintBoundary(child: AnimatedSwitcher(duration: CvMotion.of(context, CvAmbient.dissolve),
          child: _SlowDrift(key: ValueKey('bg-$key'), background: true,
            child: ImageFiltered(imageFilter: ImageFilter.blur(sigmaX: PerfMode.on.value ? 0 : 32,
              sigmaY: PerfMode.on.value ? 0 : 32), child: _image(context, background: true))))),
        const DecoratedBox(decoration: BoxDecoration(gradient: CvAmbient.musicVeil)),
        SafeArea(child: Padding(padding: inset, child: Stack(children: [
          Align(alignment: Alignment.topLeft, child: _Brand(music: true, radio: live)),
          const Align(alignment: Alignment.topRight, child: AmbientClock()),
          Positioned.fill(top: 62, bottom: compact ? 32 : portrait ? 96 : 116,
            child: Center(child: _SlowDrift(child: FittedBox(fit: BoxFit.scaleDown,
              child: SizedBox(width: box.maxWidth - inset.horizontal, child: portrait
              ? Column(mainAxisSize: MainAxisSize.min, children: [art, const SizedBox(height: CvSpace.s8), info])
              : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  art, const SizedBox(width: CvSpace.s12),
                  Flexible(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 680), child: info)),
                ])))))),
          Align(alignment: Alignment.bottomCenter, child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (footer != null && !compact) ...[footer!, const SizedBox(height: CvSpace.s4)],
            if (next != null && !compact) ...[
              Text(tr('ENSUITE'), style: CvType.overline(f).copyWith(color: CvColors.text3)),
              const SizedBox(height: CvSpace.s1),
              Text('${next!['title'] ?? ''}  ·  ${next!['artist'] ?? ''}', maxLines: 1,
                overflow: TextOverflow.ellipsis, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
              const SizedBox(height: CvSpace.s5),
            ],
            const _WakeHint(),
          ])),
        ]))),
      ]));
    });
  }
}

/// Antenne en direct : métadonnées existantes du contrôleur, sans nouveau polling.
/// Une durée n'est affichée que si la station annonce un début et une fin fiables.
class AmbientRadioView extends StatefulWidget {
  const AmbientRadioView({super.key, required this.station, required this.now, required this.phase});
  final RadioStation? station;
  final RadioNow? now;
  final RadioPhase phase;
  @override
  State<AmbientRadioView> createState() => _AmbientRadioViewState();
}
class _AmbientRadioViewState extends State<AmbientRadioView> {
  final _position = ValueNotifier(Duration.zero);
  Timer? _timer;
  @override
  void initState() {
    super.initState(); _update();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _update());
  }
  void _update() {
    final now = widget.now;
    final elapsed = now?.elapsedAt(DateTime.now());
    _position.value = Duration(milliseconds: ((elapsed ?? 0).clamp(0, (now?.duration ?? 0).toDouble()) * 1000).round());
  }
  @override
  void didUpdateWidget(AmbientRadioView oldWidget) { super.didUpdateWidget(oldWidget); _update(); }
  @override
  void dispose() { _timer?.cancel(); _position.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final s = widget.station;
    final now = widget.now;
    final f = CvTokens.of(context).format;
    final announced = now?.known == true;
    final logo = s == null ? const RadioWordmarkTile(name: 'Radio') : RadioLogo(station: s);
    final artUrl = now?.artwork ?? '';
    final playing = widget.phase == RadioPhase.playing;
    return AmbientMusicView(live: true, playing: playing, position: _position,
      duration: now?.timed == true ? Duration(seconds: now!.duration) : Duration.zero,
      statusLabel: widget.phase == RadioPhase.connecting ? tr('CONNEXION…') :
        widget.phase == RadioPhase.error ? tr('FLUX INDISPONIBLE') : playing ? tr('EN DIRECT') : tr('EN PAUSE'),
      program: now?.title.isNotEmpty == true ? now?.program ?? '' : '',
      track: {'id': '${s?.id}|${now?.title}', 'title': announced ? now!.headline : s?.name ?? tr('Ta radio'),
        'artist': announced && now!.artist.isNotEmpty ? now.artist : s?.subtitle ?? ''},
      coverUrl: artUrl, artwork: artUrl.isEmpty ? logo : null, artworkFallback: logo,
      footer: Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox.square(dimension: CvSpace.s10, child: ClipRRect(borderRadius: CvRadius.brSm, child: logo)),
        const SizedBox(width: CvSpace.s3),
        Flexible(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(s?.name ?? 'Radio', maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.label(f)),
          if (s?.subtitle.isNotEmpty == true) Text(s!.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f)),
        ])),
      ]));
  }
}

class AmbientCinemaView extends StatelessWidget {
  const AmbientCinemaView({super.key, required this.scene, required this.app, this.index = 0, this.count = 0});
  final AmbientScene? scene;
  final AppState app;
  final int index, count;
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final item = scene;
    final url = item != null ? app.api?.imageUrl(item.path, size: 'w1280') ?? '' : '';
    return Stack(fit: StackFit.expand, children: [
      const DecoratedBox(decoration: BoxDecoration(gradient: CvAmbient.halo)),
      if (url.isNotEmpty) RepaintBoundary(child: AnimatedSwitcher(
        duration: CvMotion.of(context, CvAmbient.dissolve),
        child: _SlowDrift(key: ValueKey(url), background: true, child: CachedNetworkImage(
          imageUrl: url, fit: BoxFit.cover, memCacheWidth: decodeCap(context, MediaQuery.sizeOf(context).width, maxCap: 1920),
          fadeInDuration: CvMotion.of(context, CvMotion.hero),
          placeholder: (_, __) => const SizedBox.expand(), errorWidget: (_, __, ___) => const SizedBox.expand())))),
      const DecoratedBox(decoration: BoxDecoration(gradient: CvAmbient.scrim)),
      const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroLeft)),
      SafeArea(child: Padding(padding: f.isTv ? CvSpace.tvSafe : const EdgeInsets.all(CvSpace.s8),
        child: Stack(children: [
          const Align(alignment: Alignment.topLeft, child: _Brand(music: false)),
          const Align(alignment: Alignment.topRight, child: AmbientClock()),
          Align(alignment: Alignment.bottomLeft, child: _SlowDrift(child: FractionallySizedBox(
            widthFactor: .7,
            child: AnimatedSwitcher(duration: CvMotion.of(context, CvAmbient.dissolve),
              child: Column(key: ValueKey(item?.path), mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(item == null ? tr('TA BIBLIOTHÈQUE EN IMAGES') : '${tr(item.kind).toUpperCase()}${item.year > 0 ? '  /  ${item.year}' : ''}',
                    style: CvType.overline(f)),
                  const SizedBox(height: CvSpace.s4),
                  CvMediaTitle(title: item?.title ?? tr('Le cinéma, chez toi.'), api: app.api,
                    logoPath: item?.logo ?? '', maxHeight: f.isTv ? 140 : 110, style: CvType.display(f)),
                  const SizedBox(height: CvSpace.s8),
                  Row(children: [
                    if (count > 1) ...[
                      Text('${(index + 1).toString().padLeft(2, '0')} / ${count.toString().padLeft(2, '0')}',
                        style: CvType.caption(f).copyWith(fontFeatures: CvType.tabular)),
                      const SizedBox(width: CvSpace.s4),
                      Container(width: CvSpace.s8, height: 1, color: CvColors.stroke3),
                      const SizedBox(width: CvSpace.s4),
                    ],
                    const Flexible(child: _WakeHint()),
                  ]),
                ])),
          ))),
        ]))),
    ]);
  }
}

class _Brand extends StatelessWidget {
  const _Brand({required this.music, this.radio = false});
  final bool music;
  final bool radio;
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Image.asset('assets/cinevault-mark.png', width: CvSizes.iconLg, height: CvSizes.iconLg),
      const SizedBox(width: CvSpace.s2),
      Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text('CinéVault', style: CvType.label(f)),
        Text(radio ? tr('AMBIANCE RADIO') : music ? tr('AMBIANCE MUSIQUE') : tr('INSTANT CINÉMA'),
          style: CvType.badge(f).copyWith(color: CvColors.text2)),
      ]),
    ]);
  }
}

class _WakeHint extends StatelessWidget {
  const _WakeHint();
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Text(f.isTv ? tr('Une touche pour revenir') : tr('Touche l’écran pour revenir'),
      textAlign: TextAlign.center, style: CvType.caption(f).copyWith(color: CvColors.text2));
  }
}

class _MusicProgress extends StatelessWidget {
  const _MusicProgress({required this.position, required this.duration});
  final ValueNotifier<Duration> position;
  final Duration duration;
  static String time(Duration value) {
    final seconds = value.inSeconds.clamp(0, 864000);
    final h = seconds ~/ 3600;
    return '${h > 0 ? '$h:' : ''}${h > 0 ? (seconds ~/ 60 % 60).toString().padLeft(2, '0') : seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Duration>(valueListenable: position,
    builder: (context, value, _) {
      final f = CvTokens.of(context).format;
      final ratio = duration.inMilliseconds > 0 ? (value.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0) : 0.0;
      return Column(mainAxisSize: MainAxisSize.min, children: [
        ClipRRect(borderRadius: CvRadius.brPill, child: LinearProgressIndicator(value: ratio,
          minHeight: 2, color: CvColors.text1, backgroundColor: CvColors.stroke3)),
        const SizedBox(height: CvSpace.s3),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(time(value), style: CvType.caption(f).copyWith(fontFeatures: CvType.tabular)),
          Text(duration > Duration.zero ? '−${time(duration - value)}' : tr('En lecture'),
            style: CvType.caption(f).copyWith(fontFeatures: CvType.tabular)),
        ]),
      ]);
    });
}

/// Une horloge indépendante : le changement de minute ne redessine pas les images.
class AmbientClock extends StatefulWidget {
  const AmbientClock({super.key});
  @override
  State<AmbientClock> createState() => _AmbientClockState();
}
class _AmbientClockState extends State<AmbientClock> {
  Timer? _timer;
  DateTime _now = DateTime.now();
  static const _days = ['Lun.', 'Mar.', 'Mer.', 'Jeu.', 'Ven.', 'Sam.', 'Dim.'];
  static const _months = ['janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', 'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.'];
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      final now = DateTime.now();
      if (mounted && (now.minute != _now.minute || now.day != _now.day || now.hour != _now.hour)) setState(() => _now = now);
    });
  }
  @override
  void dispose() { _timer?.cancel(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
      Text(CvLang.isEn ? cvTime(_now) : '${_now.hour.toString().padLeft(2, '0')}:${_now.minute.toString().padLeft(2, '0')}',
        style: CvType.headline(f).copyWith(fontWeight: FontWeight.w400, fontFeatures: CvType.tabular)),
      const SizedBox(height: CvSpace.s1),
      Text(
          CvLang.isEn
              ? '${cvWeekdayName(_now.weekday, short: true)}, ${cvMonthName(_now.month, short: true)} ${_now.day}'
              : '${_days[_now.weekday - 1]} ${_now.day} ${_months[_now.month - 1]}',
          style: CvType.caption(f)),
    ]);
  }
}

class _SlowDrift extends StatefulWidget {
  const _SlowDrift({super.key, required this.child, this.background = false});
  final Widget child;
  final bool background;
  @override
  State<_SlowDrift> createState() => _SlowDriftState();
}
class _SlowDriftState extends State<_SlowDrift> with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(vsync: this, duration: CvAmbient.drift);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (CvMotion.reduced(context) || PerfMode.on.value) { _motion.stop(); }
    else if (!_motion.isAnimating) { _motion.repeat(reverse: true); }
  }
  @override
  void dispose() { _motion.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => AnimatedBuilder(animation: _motion, child: widget.child,
    builder: (context, child) {
      final t = Curves.easeInOut.transform(_motion.value);
      return Transform.translate(offset: Offset((t - .5) * (widget.background ? 18 : 6), (t - .5) * -6),
        child: Transform.scale(scale: widget.background ? 1.04 + t * .025 : 1, child: child));
    });
}

class _PlayingMark extends StatelessWidget {
  const _PlayingMark({required this.playing});
  final bool playing;
  @override
  Widget build(BuildContext context) => Icon(playing ? Icons.graphic_eq_rounded : Icons.pause_rounded,
    size: CvSizes.iconSm, color: CvColors.accent);
}
