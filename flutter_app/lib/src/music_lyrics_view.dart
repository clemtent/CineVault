// Surface locale du moteur web : la lecture, la file et les seeks restent natifs.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'api.dart';
import 'design/cv_components.dart';
import 'i18n.dart';
import 'image_cache.dart';
import 'music_controller.dart';
import 'music_lyrics_data.dart';
import 'local_music.dart';

class MusicLyricsPreferences extends ChangeNotifier {
  MusicLyricsPreferences._();
  static final instance = MusicLyricsPreferences._();
  bool reduced = false, effects = true, fluid = true;
  double scale = 1, offset = 0;
  bool _loaded = false;
  Timer? _saveTimer;
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      reduced = p.getBool('cv_lyrics_reduced') ?? false;
      effects = p.getBool('cv_lyrics_effects') ?? true;
      fluid = p.getBool('cv_lyrics_fluid') ?? true;
      scale = (p.getDouble('cv_lyrics_scale') ?? 1).clamp(.8, 1.5);
      offset = (p.getDouble('cv_lyrics_offset') ?? 0).clamp(-3, 3);
      notifyListeners();
    } catch (_) {
      /* Réglages par défaut utilisables sans stockage. */
    }
  }

  Future<void> save() async {
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 250), _persist);
  }

  Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool('cv_lyrics_reduced', reduced);
      await p.setBool('cv_lyrics_effects', effects);
      await p.setBool('cv_lyrics_fluid', fluid);
      await p.setDouble('cv_lyrics_scale', scale);
      await p.setDouble('cv_lyrics_offset', offset);
    } catch (_) {
      /* Le réglage reste actif en mémoire. */
    }
  }

  Map<String, dynamic> packet({bool systemReduced = false}) => {
    'reduced': reduced || systemReduced,
    'effects': effects,
    'fluid': fluid,
    'scale': scale,
    'offset': offset,
  };
}

Future<void> showMusicLyricsSettings(
  BuildContext context,
) => CvSheet.show<void>(
  context,
  title: tr('Style des paroles'),
  builder: (context) => AnimatedBuilder(
    animation: MusicLyricsPreferences.instance,
    builder: (context, _) {
      final p = MusicLyricsPreferences.instance,
          f = CvTokens.of(context).format;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('Personnalise les effets sur les mots et la taille des paroles.'),
            style: CvType.bodySm(f),
          ),
          SwitchListTile(
            title: Text(tr('Animations douces')),
            subtitle: Text(
              tr('Réduire les mouvements sans retirer les paroles'),
            ),
            value: p.reduced,
            onChanged: (v) {
              p.reduced = v;
              p.save();
            },
          ),
          SwitchListTile(
            title: Text(tr('Effets sur les mots')),
            subtitle: Text(
              tr('Matières, émotions, instruments et expressions'),
            ),
            value: p.effects,
            onChanged: (v) {
              p.effects = v;
              p.save();
            },
          ),
          Text(
            tr('Taille des paroles · {p} %', {'p': (p.scale * 100).round()}),
            style: CvType.title(f),
          ),
          Slider(
            value: p.scale,
            min: .8,
            max: 1.5,
            divisions: 7,
            onChanged: (v) {
              p.scale = v;
              p.save();
            },
          ),
          Text(
            tr('Décalage · {v} s', {'v': '${p.offset >= 0 ? '+' : ''}${p.offset.toStringAsFixed(1)}'}),
            style: CvType.title(f),
          ),
          Slider(
            value: p.offset,
            min: -3,
            max: 3,
            divisions: 60,
            onChanged: (v) {
              p.offset = v;
              p.save();
            },
          ),
          CvButton.ghost(
            label: tr('Réglages par défaut'),
            icon: Icons.restart_alt_rounded,
            onPressed: () {
              p.reduced = false;
              p.effects = true;
              p.fluid = true;
              p.scale = 1;
              p.offset = 0;
              p.save();
            },
          ),
          CvButton.ghost(
            label: tr('Rechercher les paroles à nouveau'),
            icon: Icons.refresh_rounded,
            onPressed: () => MusicController.instance.retryLyrics(),
          ),
          CvButton.ghost(
            label: tr('Sources et licences du moteur'),
            icon: Icons.info_outline_rounded,
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const _LyricsSourcesScreen()),
              );
            },
          ),
        ],
      );
    },
  ),
);

class CvMusicLyrics extends StatefulWidget {
  const CvMusicLyrics({
    super.key,
    required this.controller,
    this.fullscreen = false,
  });
  final MusicController controller;
  final bool fullscreen;
  @override
  State<CvMusicLyrics> createState() => _CvMusicLyricsState();
}

class _CvMusicLyricsState extends State<CvMusicLyrics>
    with WidgetsBindingObserver {
  WebViewController? _web;
  final prefs = MusicLyricsPreferences.instance;
  bool _ready = false,
      _failed = false,
      _foreground = true,
      _visible = true,
      _systemReduced = false;
  String _signature = '', _coverId = '';
  int _coverEpoch = 0;
  Timer? _clockTimer, _loadTimer;
  DateTime _lastClock = DateTime.fromMillisecondsSinceEpoch(0);
  MusicController get mc => widget.controller;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    mc.addListener(_trackChanged);
    mc.positionN.addListener(_positionChanged);
    mc.lyricsRevisionN.addListener(_trackChanged);
    prefs.addListener(_preferencesChanged);
    prefs.load();
    _create();
  }

  Future<void> _create() async {
    if (kIsWeb ||
        ![
          TargetPlatform.android,
          TargetPlatform.iOS,
        ].contains(defaultTargetPlatform)) {
      _failed = true;
      return;
    }
    try {
      final web = WebViewController();
      _web = web;
      await web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await web.setBackgroundColor(Colors.transparent);
      await web.addJavaScriptChannel('CineLyrics', onMessageReceived: _message);
      await web.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (r) =>
              r.url.startsWith(
                    'file:///android_asset/flutter_assets/assets/lyrics/',
                  ) &&
                  (r.url.endsWith('/index.html') ||
                      r.url.contains('/vendor/spicy-motion/'))
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
          onWebResourceError: (e) {
            if (e.isForMainFrame == true && mounted) {
              setState(() => _failed = true);
            }
          },
        ),
      );
      if (!mounted) return;
      await web.loadFlutterAsset('assets/lyrics/index.html');
      if (!mounted) return;
      _loadTimer = Timer(const Duration(seconds: 10), () {
        if (mounted && !_ready) setState(() => _failed = true);
      });
      setState(() {});
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _message(JavaScriptMessage message) {
    if (!mounted || message.message.length > 2048) return;
    try {
      final value = jsonDecode(message.message);
      if (value is Map && value['action'] == 'renderError') {
        _loadTimer?.cancel();
        _web
            ?.runJavaScript('window.CvApkLyrics?.visible(false);')
            .catchError((_) {});
        setState(() => _failed = true);
        return;
      }
      if (value is Map && value['action'] == 'ready') {
        _loadTimer?.cancel();
        setState(() {
          _ready = true;
          _failed = false;
        });
        _signature = '';
        _coverId = '';
        _trackChanged();
        _preferencesChanged();
        _visibility();
        return;
      }
    } catch (_) {
      return;
    }
    final action = MusicLyricsAction.parse(
      message.message,
      '${mc.track?['id'] ?? ''}',
      mc.duration.inMilliseconds / 1000,
    );
    if (action == null || !_visible || !_foreground) return;
    switch (action.action) {
      case 'seek':
        mc.seek(Duration(milliseconds: (action.time! * 1000).round()));
      case 'play':
        mc.toggle();
      case 'previous':
        mc.prev();
      case 'next':
        mc.next();
      case 'shuffle':
        mc.setShuffle(!mc.shuffle);
      case 'repeat':
        mc.cycleRepeat();
    }
  }

  void _call(String method, dynamic value) {
    if (!_ready || _failed || _web == null || !mounted) return;
    _web!
        .runJavaScript('window.CvApkLyrics?.$method(${jsonEncode(value)});')
        .catchError((_) {});
  }

  void _trackChanged() {
    if (!mounted) return;
    final t = mc.track ?? const <String, dynamic>{};
    final packet = {
      'id': '${t['id'] ?? ''}',
      'title': '${t['title'] ?? ''}',
      'artist': '${t['artist'] ?? ''}',
      'album': '${t['album'] ?? ''}',
      'fullscreen': widget.fullscreen,
      'lyrics': mc.lyricsData.toJson(),
      'loading': mc.lyricsLoading,
      'pending': mc.lyricsData.pending,
      'error': mc.lyricsError,
    };
    final signature = jsonEncode(packet);
    if (signature != _signature) {
      _signature = signature;
      _call('setTrack', packet);
    }
    final coverId = '${t['local'] == true ? 'local:' : ''}${t['id'] ?? ''}';
    if (_ready && coverId != _coverId) {
      _coverId = coverId;
      _loadCover(t, ++_coverEpoch);
    }
    _clock(force: true);
    if (_failed) setState(() {});
  }

  Future<void> _loadCover(Map<String, dynamic> track, int epoch) async {
    try {
      File? file;
      final local = mc.localArtPath(track);
      if (local != null) {
        file = File(local);
      } else if (mc.isLocal(track)) {
        for (final entry in LocalMusic.instance.tracks) {
          if (entry.id == track['local_id']) {
            final path = await LocalMusic.instance.artFor(entry);
            if (path != null) file = File(path);
            break;
          }
        }
      } else if (!mc.isLocal(track)) {
        final url = mc.coverUrl(track);
        if (url.isEmpty) return;
        final key = Api.cacheKeyFor(url);
        file =
            (await cvImages.getFileFromCache(key))?.file ??
            await cvImages.getSingleFile(url, key: key);
      }
      if (file == null ||
          !mounted ||
          epoch != _coverEpoch ||
          await file.length() > 8000000) {
        return;
      }
      final source = await file.readAsBytes();
      Future<String?> image(int size, int limit) async {
        final codec = await ui.instantiateImageCodec(
          source,
          targetWidth: size,
          targetHeight: size,
        );
        final frame = await codec.getNextFrame();
        codec.dispose();
        final bytes = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        frame.image.dispose();
        if (bytes == null || bytes.lengthInBytes > limit) return null;
        return 'data:image/png;base64,${base64Encode(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes))}';
      }

      final background = await image(160, 140000);
      final artwork = background;
      if (background == null || !mounted || epoch != _coverEpoch) return;
      _call('setCover', {
        'image': artwork ?? background,
        'background': background,
      });
    } catch (_) {
      /* Le fond sombre reste lisible sans image en cache. */
    }
  }

  void _positionChanged() => _clock();
  void _clock({bool force = false}) {
    if (!_ready || !_visible || !_foreground || !mounted) return;
    final delta = DateTime.now().difference(_lastClock).inMilliseconds;
    if (!force && delta < 200) {
      _clockTimer ??= Timer(Duration(milliseconds: 200 - delta), () {
        _clockTimer = null;
        _clock(force: true);
      });
      return;
    }
    _clockTimer?.cancel();
    _clockTimer = null;
    _lastClock = DateTime.now();
    _call('update', {
      'id': '${mc.track?['id'] ?? ''}',
      'time': mc.position.inMilliseconds / 1000,
      'duration': mc.duration.inMilliseconds / 1000,
      'playing': mc.playing,
      'shuffle': mc.shuffle,
      'repeat': mc.repeat,
    });
  }

  void _preferencesChanged() =>
      _call('settings', prefs.packet(systemReduced: _systemReduced));
  void _visibility() {
    _call('visible', _visible && _foreground);
    if (_visible && _foreground) {
      _trackChanged();
      _clock(force: true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.of(context);
    _systemReduced = MediaQuery.disableAnimationsOf(context);
    _preferencesChanged();
    _visibility();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _visibility();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _coverEpoch++;
    _clockTimer?.cancel();
    _loadTimer?.cancel();
    mc.removeListener(_trackChanged);
    mc.positionN.removeListener(_positionChanged);
    mc.lyricsRevisionN.removeListener(_trackChanged);
    prefs.removeListener(_preferencesChanged);
    _web?.runJavaScript('window.CvApkLyrics?.destroy();').catchError((_) {});
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return _NativeLyricsFallback(controller: mc);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_web != null)
          WebViewWidget(
            controller: _web!,
            gestureRecognizers: {
              Factory<VerticalDragGestureRecognizer>(
                () => VerticalDragGestureRecognizer(),
              ),
            },
          ),
        if (!_ready) const Center(child: CircularProgressIndicator()),
      ],
    );
  }
}

class MusicLyricsFullscreen extends StatelessWidget {
  const MusicLyricsFullscreen({
    super.key,
    this.background = CvColors.bg,
    this.api,
  });
  final Color background;
  final Api? api;
  @override
  Widget build(BuildContext context) {
    final mc = MusicController.instance;
    final f = CvTokens.of(context).format;
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: AnimatedBuilder(
        animation: mc,
        builder: (context, _) {
          final track = mc.track ?? const <String, dynamic>{};
          return Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: _KaraokeBackdrop(
                  controller: mc,
                  api: api,
                  background: background,
                ),
              ),
              SafeArea(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(CvSpace.s2),
                      child: Row(
                        children: [
                          CvIconButton(
                            icon: Icons.close_rounded,
                            tooltip: tr('Fermer le karaoké'),
                            autofocus: true,
                            onPressed: () => Navigator.pop(context),
                          ),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  tr('KARAOKÉ'),
                                  style: CvType.overline(
                                    f,
                                  ).copyWith(color: CvColors.text2),
                                ),
                                Text(
                                  '${track['title'] ?? ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: CvType.title(f),
                                ),
                                if ('${track['artist'] ?? ''}'.isNotEmpty)
                                  Text(
                                    '${track['artist']}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: CvType.bodySm(
                                      f,
                                    ).copyWith(color: CvColors.text2),
                                  ),
                              ],
                            ),
                          ),
                          CvIconButton(
                            icon: Icons.tune_rounded,
                            tooltip: tr('Style des paroles'),
                            onPressed: () => showMusicLyricsSettings(context),
                          ),
                        ],
                      ),
                    ),
                    // Le texte reçoit toute la hauteur restante, pas seulement celle de la barre.
                    Expanded(
                      child: CvMusicLyrics(controller: mc, fullscreen: true),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _KaraokeBackdrop extends StatelessWidget {
  const _KaraokeBackdrop({
    required this.controller,
    required this.background,
    this.api,
  });
  final MusicController controller;
  final Color background;
  final Api? api;
  @override
  Widget build(BuildContext context) {
    final track = controller.track ?? const <String, dynamic>{};
    final local = controller.localArtPath(track);
    final artist = '${track['artist'] ?? ''}'
        .split(RegExp(r'[,&/]'))
        .first
        .trim();
    final cover = controller.coverUrl(track);
    final banner = track['local'] == true || artist.isEmpty
        ? ''
        : api?.musicArtistImgUrl(artist) ?? '';
    Widget fallback() => cover.isEmpty
        ? ColoredBox(color: background)
        : CachedNetworkImage(
            imageUrl: cover,
            fit: BoxFit.cover,
            memCacheWidth: 240,
            errorWidget: (_, __, ___) => ColoredBox(color: background),
          );
    final art = local != null
        ? Image.file(
            File(local),
            fit: BoxFit.cover,
            cacheWidth: 240,
            errorBuilder: (_, __, ___) => fallback(),
          )
        : banner.isEmpty
        ? fallback()
        : CachedNetworkImage(
            imageUrl: banner,
            fit: BoxFit.cover,
            memCacheWidth: 240,
            errorWidget: (_, __, ___) => fallback(),
          );
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28),
            child: art,
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  background.withValues(alpha: .70),
                  CvColors.scrim,
                  background.withValues(alpha: .85),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NativeLyricsFallback extends StatelessWidget {
  const _NativeLyricsFallback({required this.controller});
  final MusicController controller;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([controller, controller.lrcIndexN]),
    builder: (context, _) {
      final f = CvTokens.of(context).format;
      if (controller.lyricsLoading && controller.lyricsData.isEmpty) {
        return Center(child: Text(tr('Recherche des paroles…')));
      }
      if (controller.lrc.isEmpty) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(CvSpace.s6),
          child: Text(
            controller.plainLyrics.isEmpty
                ? tr('Les paroles ne sont pas disponibles pour ce titre.')
                : controller.plainLyrics,
            textAlign: TextAlign.center,
            style: CvType.titleLg(f),
          ),
        );
      }
      return ListView.builder(
        padding: const EdgeInsets.symmetric(
          horizontal: CvSpace.s5,
          vertical: CvSpace.s20,
        ),
        itemCount: controller.lrc.length,
        itemBuilder: (context, i) => Padding(
          padding: const EdgeInsets.symmetric(vertical: CvSpace.s4),
          child: Text(
            controller.lrc[i].text,
            textAlign: TextAlign.center,
            style: CvType.headline(f).copyWith(
              color: i == controller.lrcIndex ? CvColors.text1 : CvColors.text2,
            ),
          ),
        ),
      );
    },
  );
}

class _LyricsSourcesScreen extends StatelessWidget {
  const _LyricsSourcesScreen();
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('Sources et licences'))),
    body: FutureBuilder<String>(
      future: rootBundle.loadString('assets/lyrics/sources.json'),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final files = (jsonDecode(snapshot.data!)['files'] as Map).keys
            .cast<String>()
            .toList();
        final paths = [
          'vendor/spicy-motion/NOTICE.txt',
          'vendor/spicy-motion/LICENSE-AGPL-3.0.txt',
          'apk-lyrics.js',
          'apk-lyrics.css',
          ...files.where(
            (f) =>
                !f.endsWith('index.html') &&
                !f.endsWith('NOTICE.txt') &&
                !f.endsWith('LICENSE-AGPL-3.0.txt'),
          ),
        ];
        return ListView(
          children: [
            Padding(
              padding: const EdgeInsets.all(CvSpace.s5),
              child: Text(
                tr('Spicy Lyrics · Animate / Emphasize. Sources, adaptations et licences incluses dans cette application.'),
              ),
            ),
            for (final path in paths)
              ListTile(
                title: Text(path),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => _LyricsSourceText(path: path),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}

class _LyricsSourceText extends StatelessWidget {
  const _LyricsSourceText({required this.path});
  final String path;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(path.split('/').last)),
    body: FutureBuilder<String>(
      future: rootBundle.loadString('assets/lyrics/$path'),
      builder: (context, snapshot) => snapshot.hasData
          ? SingleChildScrollView(
              padding: const EdgeInsets.all(CvSpace.s5),
              child: SelectableText(
                snapshot.data!,
                style: CvType.bodySm(
                  CvTokens.of(context).format,
                ).copyWith(fontFamily: 'monospace'),
              ),
            )
          : const Center(child: CircularProgressIndicator()),
    ),
  );
}
