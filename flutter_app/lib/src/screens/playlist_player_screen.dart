import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../music_controller.dart';
import '../responsive.dart' show SystemUiPolicy;
import '../widgets.dart' show CvFocusable, CvFocusStyle;

/// Un élément jouable d'une playlist (contrat C1) : CLIP vidéo ou TITRE audio.
@immutable
class PlaylistMediaItem {
  const PlaylistMediaItem({
    required this.clip,
    required this.id,
    required this.title,
    required this.artist,
    required this.stream,
    required this.art,
  });

  final bool clip;
  /// Identifiant NU (sans « clip: »).
  final String id;
  final String title, artist;
  /// URL de lecture (jeton `tk` compris) et image (vignette du clip / pochette).
  final String stream, art;

  /// Élément de `GET /api/music/playlist/<pid>` : `kind: clip | track` (C1). Dans une
  /// playlist de CLIPS (kind video), tout élément est un clip. null = inutilisable.
  static PlaylistMediaItem? fromJson(Api api, Map<dynamic, dynamic> m, {bool videoPlaylist = false}) {
    var id = '${m['id'] ?? ''}';
    final itemId = '${m['item_id'] ?? ''}';
    final isClip = videoPlaylist || m['kind'] == 'clip' || id.startsWith('clip:') || itemId.startsWith('clip:');
    if (id.startsWith('clip:')) id = id.substring(5);
    if (id.isEmpty || id == 'null') return null;
    String? media(dynamic v) {
      final s = v == null ? '' : '$v';
      if (s.isEmpty || s == 'null') return null;
      return Api.ensureTk(api.fullUrl(s), token: api.token);
    }
    final title = '${m['title'] ?? ''}';
    final artist = '${m['artist'] ?? ''}';
    if (isClip) {
      return PlaylistMediaItem(
        clip: true,
        id: id,
        title: title,
        artist: artist,
        stream: media(m['stream']) ?? api.mvStreamUrl(id),
        art: media(m['thumb']) ?? api.mvThumbUrl(id),
      );
    }
    final cover = m['has_cover'] == 1 ? id : '${m['cover_id'] ?? id}';
    return PlaylistMediaItem(
      clip: false,
      id: id,
      title: title,
      artist: artist,
      stream: api.musicStreamUrl(id),
      art: api.musicCoverUrl(cover),
    );
  }

  /// Liste jouable d'une playlist (éléments inconnus écartés).
  static List<PlaylistMediaItem> listOf(Api api, List<dynamic> items, {bool videoPlaylist = false}) => [
        for (final e in items.whereType<Map>())
          if (fromJson(api, e, videoPlaylist: videoPlaylist) case final PlaylistMediaItem it) it,
      ];
}

/// LECTEUR DE PLAYLIST (clips + titres) : les CLIPS en vidéo, les TITRES en audio avec leur
/// pochette, dans l'ordre de la playlist ; précédent / suivant et enchaînement automatique.
///
/// Toucher = afficher / masquer les commandes ; glisser ← → = suivant / précédent ;
/// télécommande : OK = lecture / pause, ← → = ± 10 s (commandes masquées), touches
/// piste suivante / précédente et chaîne +/− = élément suivant / précédent.
class PlaylistPlayerScreen extends StatefulWidget {
  const PlaylistPlayerScreen({super.key, required this.items, this.startIndex = 0, this.title = ''});

  final List<PlaylistMediaItem> items;
  final int startIndex;
  /// Nom de la playlist (en-tête).
  final String title;

  @override
  State<PlaylistPlayerScreen> createState() => _PlaylistPlayerScreenState();
}

class _PlaylistPlayerScreenState extends State<PlaylistPlayerScreen> {
  VideoPlayerController? _c;
  late int _i = widget.items.isEmpty ? 0 : widget.startIndex.clamp(0, widget.items.length - 1);
  int _gen = 0;
  bool _loading = true, _failed = false, _finished = false, _controls = true, _advancing = false;
  Timer? _hideTimer, _skipTimer;
  final FocusNode _root = FocusNode(debugLabel: 'lecteur de playlist');
  final FocusNode _playFocus = FocusNode(debugLabel: 'lecture/pause playlist');

  PlaylistMediaItem get _item => widget.items[_i];
  bool get _hasNext => _i < widget.items.length - 1;
  bool get _hasPrev => _i > 0;

  @override
  void initState() {
    super.initState();
    // Une seule source sonore : la musique en cours se met en pause.
    MusicController.instance.pauseMedia();
    WakelockPlus.enable();
    SystemUiPolicy.immersive();
    if (widget.items.isNotEmpty) _open(_i);
    // Télécommande / clavier : le focus part de Lecture / Pause.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && FocusManager.instance.highlightMode == FocusHighlightMode.traditional) _playFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _skipTimer?.cancel();
    _c?.removeListener(_onTick);
    _c?.dispose();
    _root.dispose();
    _playFocus.dispose();
    WakelockPlus.disable();
    SystemUiPolicy.app();
    super.dispose();
  }

  Future<void> _open(int i) async {
    final gen = ++_gen;
    _skipTimer?.cancel();
    final old = _c;
    _c = null;
    if (old != null) {
      old.removeListener(_onTick);
      unawaited(old.dispose());
    }
    setState(() {
      _i = i;
      _loading = true;
      _failed = false;
      _finished = false;
      _advancing = false;
    });
    final it = widget.items[i];
    final api = context.read<AppState>().api;
    final ctrl = VideoPlayerController.networkUrl(
      Uri.parse(it.stream),
      httpHeaders: api?.token != null ? {'X-Auth-Token': api!.token!} : const <String, String>{},
    );
    try {
      await ctrl.initialize();
    } catch (_) {
      await ctrl.dispose();
      if (!mounted || gen != _gen) return;
      _onFailure();
      return;
    }
    if (!mounted || gen != _gen) {
      await ctrl.dispose();
      return;
    }
    ctrl.addListener(_onTick);
    setState(() {
      _c = ctrl;
      _loading = false;
    });
    await ctrl.play();
    // Titre audio écouté : alimente l'historique musique (mixes perso), comme le lecteur audio.
    if (!it.clip && api != null) unawaited(api.musicPlayed(it.id));
    _armHide();
  }

  void _onFailure() {
    setState(() {
      _loading = false;
      _failed = true;
    });
    // Élément illisible : on passe au suivant après un court message.
    if (_hasNext) {
      _skipTimer = Timer(CvMotion.toast, () {
        if (mounted && _failed) _next();
      });
    }
  }

  void _onTick() {
    final c = _c;
    if (c == null || !mounted) return;
    final v = c.value;
    if (v.hasError && !_failed) {
      _onFailure();
      return;
    }
    final ended = v.isCompleted ||
        (v.duration > Duration.zero && v.position >= v.duration - const Duration(milliseconds: 250) && !v.isPlaying);
    if (ended && !_advancing) {
      _advancing = true;
      if (_hasNext) {
        _next();
      } else {
        setState(() {
          _finished = true;
          _controls = true;
        });
        _hideTimer?.cancel();
      }
      return;
    }
    setState(() {});
  }

  void _next() {
    if (!_hasNext) return;
    _open(_i + 1);
  }

  void _prev() {
    final c = _c;
    // Au-delà de 3 s : on revient au DÉBUT de l'élément (comme un lecteur audio).
    if (c != null && c.value.position > const Duration(seconds: 3)) {
      c.seekTo(Duration.zero);
      return;
    }
    if (_hasPrev) _open(_i - 1);
  }

  void _toggle() {
    final c = _c;
    if (c == null) return;
    if (_finished) {
      _open(0);
      return;
    }
    c.value.isPlaying ? c.pause() : c.play();
    _armHide();
    setState(() {});
  }

  void _seek(int seconds) {
    final c = _c;
    if (c == null || !c.value.isInitialized) return;
    final d = c.value.duration;
    var t = c.value.position + Duration(seconds: seconds);
    if (t < Duration.zero) t = Duration.zero;
    if (d > Duration.zero && t > d) t = d;
    c.seekTo(t);
  }

  void _armHide() {
    _hideTimer?.cancel();
    final touch = FocusManager.instance.highlightMode == FocusHighlightMode.touch;
    _hideTimer = Timer(touch ? CvMotion.controlsHideTouch : CvMotion.controlsHide, () {
      if (!mounted || _finished || _failed) return;
      if (_c?.value.isPlaying ?? false) setState(() => _controls = false);
    });
  }

  void _showControls({bool focusPlay = false}) {
    setState(() => _controls = true);
    _armHide();
    if (focusPlay) WidgetsBinding.instance.addPostFrameCallback((_) => _playFocus.requestFocus());
  }

  KeyEventResult _onKey(FocusNode n, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.mediaTrackNext || k == LogicalKeyboardKey.channelUp) {
      _next();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackPrevious || k == LogicalKeyboardKey.channelDown) {
      _prev();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaPlayPause || k == LogicalKeyboardKey.mediaPlay || k == LogicalKeyboardKey.mediaPause) {
      _toggle();
      return KeyEventResult.handled;
    }
    final ok = k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.space;
    if (_controls) {
      _armHide();
      // Aucun bouton n'a encore le focus (ouverture) : OK = lecture / pause.
      if (ok && _root.hasPrimaryFocus) {
        _toggle();
        _playFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored; // les boutons focalisés gèrent OK et les flèches
    }
    if (k == LogicalKeyboardKey.arrowLeft) {
      _seek(-10);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight) {
      _seek(10);
      return KeyEventResult.handled;
    }
    if (ok || k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      _showControls(focusPlay: true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  static String _fmt(Duration d) {
    final s = d.inSeconds;
    final h = s ~/ 3600, m = (s % 3600) ~/ 60, x = s % 60;
    final mm = h > 0 ? m.toString().padLeft(2, '0') : '$m';
    return '${h > 0 ? '$h:' : ''}$mm:${x.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    if (widget.items.isEmpty) {
      return Scaffold(
        backgroundColor: CvColors.bg,
        appBar: AppBar(),
        body: CvEmpty(icon: Icons.queue_music_rounded, title: tr('Rien à lire dans cette playlist')),
      );
    }
    final it = _item;
    final c = _c;
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: Focus(
        focusNode: _root,
        autofocus: true,
        onKeyEvent: _onKey,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _controls ? setState(() => _controls = false) : _showControls(),
          onHorizontalDragEnd: (d) {
            final v = d.primaryVelocity ?? 0;
            if (v < -400) _next();
            if (v > 400) _prev();
          },
          child: Stack(fit: StackFit.expand, children: [
            _stage(f, it, c),
            if (_loading)
              const Center(
                child: SizedBox.square(
                    dimension: 44, child: CircularProgressIndicator(color: CvColors.accent, strokeWidth: 3)),
              ),
            if (_failed)
              Center(
                child: _Banner(
                  icon: Icons.error_outline_rounded,
                  text: it.clip ? tr('Ce clip ne peut pas être lu') : tr('Ce titre ne peut pas être lu'),
                  sub: _hasNext ? tr('Passage à l\'élément suivant…') : null,
                ),
              ),
            AnimatedOpacity(
              opacity: _controls ? 1 : 0,
              duration: CvMotion.of(context, CvMotion.base),
              child: IgnorePointer(ignoring: !_controls, child: _chrome(f, it, c)),
            ),
          ]),
        ),
      ),
    );
  }

  // Scène : la vidéo du clip, ou la pochette du titre sur son fond flou.
  Widget _stage(CvFormat f, PlaylistMediaItem it, VideoPlayerController? c) {
    if (it.clip) {
      if (c == null || !c.value.isInitialized) {
        return it.art.isEmpty
            ? const SizedBox.shrink()
            : Opacity(
                opacity: 0.35,
                child: CachedNetworkImage(imageUrl: it.art, fit: BoxFit.cover, errorWidget: (_, __, ___) => const SizedBox.shrink()),
              );
      }
      final ar = c.value.aspectRatio > 0 ? c.value.aspectRatio : 16 / 9;
      return ColoredBox(
        color: Colors.black,
        child: Center(child: AspectRatio(aspectRatio: ar, child: VideoPlayer(c))),
      );
    }
    // Titre audio : pochette + titre dans l'espace LIBRE entre l'en-tête et le panneau du
    // bas (côte à côte en paysage large, empilés en portrait).
    final pad = MediaQuery.paddingOf(context);
    final top = pad.top + (f.isTv ? CvSpace.tvSafe.top : CvSpace.s2) + CvSpace.s12 + CvSpace.s2;
    final bottom = _panelHeight(f) + pad.bottom;
    Widget cover(double side) => Container(
          width: side,
          height: side,
          decoration: const BoxDecoration(borderRadius: CvRadius.brLg, boxShadow: CvShadows.e3),
          child: ClipRRect(
            borderRadius: CvRadius.brLg,
            child: it.art.isEmpty
                ? const ColoredBox(color: CvColors.surface2, child: Icon(Icons.music_note_rounded, color: CvColors.text3, size: 64))
                : CachedNetworkImage(imageUrl: it.art, fit: BoxFit.cover,
                    errorWidget: (_, __, ___) =>
                        const ColoredBox(color: CvColors.surface2, child: Icon(Icons.music_note_rounded, color: CvColors.text3))),
          ),
        );
    return Stack(fit: StackFit.expand, children: [
      if (it.art.isNotEmpty)
        RepaintBoundary(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 40, sigmaY: 40),
            child: CachedNetworkImage(imageUrl: it.art, fit: BoxFit.cover, memCacheWidth: 240,
                errorWidget: (_, __, ___) => const SizedBox.shrink()),
          ),
        ),
      DecoratedBox(decoration: BoxDecoration(color: CvColors.bg.withValues(alpha: 0.62))),
      Padding(
        padding: EdgeInsets.fromLTRB(CvSpace.gutter(f), top, CvSpace.gutter(f), bottom),
        child: LayoutBuilder(builder: (context, c) {
          final wide = c.maxWidth > c.maxHeight && c.maxWidth >= 600;
          final title = Text(it.title, textAlign: wide ? TextAlign.left : TextAlign.center, maxLines: 2,
              overflow: TextOverflow.ellipsis, style: CvType.headline(f));
          final artist = Text(it.artist, textAlign: wide ? TextAlign.left : TextAlign.center, maxLines: 1,
              overflow: TextOverflow.ellipsis, style: CvType.title(f).copyWith(color: CvColors.text2));
          if (wide) {
            final side = math.min(c.maxHeight, 360.0).clamp(80.0, 360.0).toDouble();
            return Center(
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                cover(side),
                const SizedBox(width: CvSpace.s8),
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
                        children: [title, const SizedBox(height: CvSpace.s1), artist]),
                  ),
                ),
              ]),
            );
          }
          final side = math.min(c.maxWidth * 0.78, c.maxHeight - 120).clamp(80.0, 420.0).toDouble();
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              cover(side),
              const SizedBox(height: CvSpace.s5),
              title,
              const SizedBox(height: CvSpace.s1),
              artist,
            ]),
          );
        }),
      ),
    ]);
  }

  // Hauteur du panneau du bas (barre, temps, commandes ; « À suivre » au-dessus sur téléphone).
  double _panelHeight(CvFormat f) =>
      (f.isTv ? CvSpace.tvSafe.bottom : CvSpace.s4) + 48 + 24 + CvSpace.s2 + (f.isTv ? 72 : 64) +
      (f.isPhone && _hasNext ? 64 + CvSpace.s3 : 0);

  // Commandes : en-tête (retour, playlist, rang), transport (⏮ ⏯ ⏭), barre et « À suivre ».
  Widget _chrome(CvFormat f, PlaylistMediaItem it, VideoPlayerController? c) {
    final pad = MediaQuery.paddingOf(context);
    final side = f.isTv ? CvSpace.tvSafe.left : CvSpace.gutter(f);
    final playing = c?.value.isPlaying ?? false;
    final pos = c?.value.position ?? Duration.zero;
    final dur = c?.value.duration ?? Duration.zero;
    final next = _hasNext ? widget.items[_i + 1] : null;
    final big = f.isTv ? 72.0 : 64.0;
    return Stack(fit: StackFit.expand, children: [
      const Positioned(top: 0, left: 0, right: 0, height: 160,
          child: DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.playerTop))),
      Positioned(bottom: 0, left: 0, right: 0, height: _panelHeight(f) + CvSpace.s12,
          child: const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.playerBottom))),
      // En-tête
      Positioned(
        top: pad.top + (f.isTv ? CvSpace.tvSafe.top : CvSpace.s2),
        left: side - CvSpace.s2,
        right: side,
        child: Row(children: [
          if (!f.isTv)
            CvIconButton(icon: Icons.arrow_back_rounded, tooltip: tr('Retour'), round: false, onImage: true,
                onPressed: () => Navigator.of(context).maybePop()),
          const SizedBox(width: CvSpace.s2),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(it.clip ? '${it.artist} — ${it.title}' : it.title,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
              Text(
                [
                  if (widget.title.isNotEmpty) widget.title,
                  tr('{i} sur {n}', {'i': _i + 1, 'n': widget.items.length}),
                  it.clip ? tr('Clip') : tr('Audio'),
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: CvType.caption(f).copyWith(color: CvColors.text2),
              ),
            ]),
          ),
        ]),
      ),
      // Fin de la playlist
      if (_finished)
        Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _Banner(icon: Icons.check_circle_outline_rounded, text: tr('Fin de la playlist')),
            const SizedBox(height: CvSpace.s5),
            Wrap(spacing: CvSpace.s3, children: [
              CvButton.play(label: tr('Rejouer'), icon: Icons.replay_rounded, autofocus: true, onPressed: () => _open(0)),
              CvButton.secondary(label: tr('Fermer'), onPressed: () => Navigator.of(context).maybePop()),
            ]),
          ]),
        ),
      // Panneau du bas : « À suivre », barre, temps, ⏮ ⏯ ⏭
      Positioned(
        left: side,
        right: side,
        bottom: pad.bottom + (f.isTv ? CvSpace.tvSafe.bottom : CvSpace.s4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          if (next != null && !_finished && f.isPhone)
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(bottom: CvSpace.s3),
                child: _UpNext(item: next, onTap: _next),
              ),
            ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              activeTrackColor: CvColors.accent,
              inactiveTrackColor: CvColors.progressTrack,
              thumbColor: CvColors.text1,
              overlayColor: CvColors.focusGlow,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            ),
            child: Slider(
              value: dur.inMilliseconds > 0 ? (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0) : 0,
              onChanged: (c == null || dur == Duration.zero)
                  ? null
                  : (v) {
                      c.seekTo(Duration(milliseconds: (v * dur.inMilliseconds).round()));
                      _armHide();
                    },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: CvSpace.s6),
            child: Row(children: [
              Text(_fmt(pos), style: CvType.playerTime(f)),
              const Spacer(),
              Text(dur > Duration.zero ? _fmt(dur) : '--:--', style: CvType.playerTime(f).copyWith(color: CvColors.text2)),
            ]),
          ),
          if (!_finished) ...[
            const SizedBox(height: CvSpace.s2),
            Row(children: [
              // Tablette / TV : « À suivre » à droite des commandes (colonnes égales → commandes centrées).
              const Expanded(child: SizedBox.shrink()),
              _RoundBtn(icon: Icons.skip_previous_rounded, label: tr('Précédent'), size: big * 0.78,
                  onTap: (_hasPrev || pos > const Duration(seconds: 3)) ? _prev : null),
              SizedBox(width: f.isTv ? CvSpace.s8 : CvSpace.s6),
              _RoundBtn(
                icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                label: playing ? tr('Pause') : tr('Lecture'),
                size: big,
                primary: true,
                focusNode: _playFocus,
                onTap: _toggle,
              ),
              SizedBox(width: f.isTv ? CvSpace.s8 : CvSpace.s6),
              _RoundBtn(icon: Icons.skip_next_rounded, label: tr('Suivant'), size: big * 0.78, onTap: _hasNext ? _next : null),
              Expanded(
                child: (next != null && !f.isPhone)
                    ? Align(alignment: Alignment.centerRight, child: _UpNext(item: next, onTap: _next))
                    : const SizedBox.shrink(),
              ),
            ]),
          ],
        ]),
      ),
    ]);
  }
}

class _RoundBtn extends StatelessWidget {
  const _RoundBtn({
    required this.icon,
    required this.label,
    required this.size,
    required this.onTap,
    this.primary = false,
    this.focusNode,
  });
  final IconData icon;
  final String label;
  final double size;
  final VoidCallback? onTap;
  final bool primary;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return CvFocusable(
      onTap: onTap,
      enabled: enabled,
      focusNode: focusNode,
      radius: size,
      focusScale: CvFocusStyle.controlScaleFor(context),
      semanticLabel: label,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: primary ? CvColors.cta : CvColors.surfacePlayer,
          border: primary ? null : Border.all(color: CvColors.stroke2),
        ),
        child: Icon(icon,
            size: size * 0.52,
            color: primary ? CvColors.ctaInk : (enabled ? CvColors.text1 : CvColors.textDisabled)),
      ),
    );
  }
}

class _UpNext extends StatelessWidget {
  const _UpNext({required this.item, required this.onTap});
  final PlaylistMediaItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final w = f.isTv ? 96.0 : 72.0;
    return CvFocusable(
      onTap: onTap,
      radius: CvRadius.md,
      focusScale: CvFocusStyle.controlScaleFor(context),
      semanticLabel: tr('À suivre : {title}', {'title': item.title}),
      child: Container(
        padding: const EdgeInsets.all(CvSpace.s2),
        constraints: const BoxConstraints(maxWidth: 360),
        decoration: CvDecorations.player(radius: CvRadius.md),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          ClipRRect(
            borderRadius: CvRadius.brSm,
            child: SizedBox(
              width: w,
              height: w * 9 / 16,
              child: item.art.isEmpty
                  ? const ColoredBox(color: CvColors.surface2)
                  : CachedNetworkImage(imageUrl: item.art, fit: BoxFit.cover, errorWidget: (_, __, ___) => const ColoredBox(color: CvColors.surface2)),
            ),
          ),
          const SizedBox(width: CvSpace.s3),
          Flexible(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(tr('À SUIVRE'), style: CvType.overline(f).copyWith(color: CvColors.gold)),
              Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.label(f)),
              Text(item.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(color: CvColors.text2)),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.text, this.sub});
  final IconData icon;
  final String text;
  final String? sub;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Container(
      padding: EdgeInsets.all(CvSpace.padInner(f)),
      decoration: CvDecorations.player(),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, color: CvColors.text1, size: CvSizes.iconXl),
        const SizedBox(height: CvSpace.s2),
        Text(text, style: CvType.title(f)),
        if (sub != null) Text(sub!, style: CvType.caption(f).copyWith(color: CvColors.text2)),
      ]),
    );
  }
}
