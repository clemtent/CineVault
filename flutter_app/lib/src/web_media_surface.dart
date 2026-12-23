// Présentation web locale ; aucune lecture multimédia dans la WebView.
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'api.dart';
import 'design/cv_components.dart';
import 'i18n.dart';
import 'music_controller.dart';
import 'web_media_protocol.dart';
import 'screens/playlist_player_screen.dart';
import 'theme.dart' show PerfMode;

class CvWebMedia extends StatefulWidget {
  const CvWebMedia({
    super.key,
    required this.api,
    required this.kind,
    required this.data,
    required this.onAction,
    this.onHistory,
    this.fallback,
    this.bottomInset = 24,
    this.manageBack = false,
  });
  final Api api;
  final String kind;
  final Map<String, dynamic> data;
  final void Function(String action, Map<String, dynamic> value) onAction;
  final ValueChanged<bool>? onHistory;
  final Widget? fallback;
  final double bottomInset;
  final bool manageBack;
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  @override
  State<CvWebMedia> createState() => CvWebMediaState();
}

class CvWebMediaState extends State<CvWebMedia> with WidgetsBindingObserver {
  WebViewController? _web;
  bool _ready = false, _failed = false, _visible = true, _foreground = true;
  bool canGoBack = false;
  int _activeRequests = 0;
  Timer? _loadTimer;
  String _signature = '';
  final _mc = MusicController.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _mc.addListener(_playerChanged);
    PerfMode.on.addListener(_configure);
    _create();
  }

  Future<void> _create() async {
    if (!CvWebMedia.supported) {
      _failed = true;
      return;
    }
    try {
      final web = WebViewController();
      _web = web;
      await web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await web.setBackgroundColor(Colors.transparent);
      await web.addJavaScriptChannel('CineMedia', onMessageReceived: _message);
      await web.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (r) =>
              r.url.startsWith(
                    'file:///android_asset/flutter_assets/assets/media/',
                  ) &&
                  !r.url.contains('..')
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
          onWebResourceError: (e) {
            if (mounted && e.isForMainFrame == true) {
              setState(() => _failed = true);
            }
          },
        ),
      );
      if (!mounted) return;
      await web.loadFlutterAsset('assets/media/index.html');
      if (!mounted) return;
      _loadTimer = Timer(const Duration(seconds: 12), () {
        if (mounted && !_ready) setState(() => _failed = true);
      });
      setState(() {});
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _call(String method, dynamic value) {
    if (!_ready || !mounted || _web == null || _failed) return;
    _web!
        .runJavaScript('window.CvNativeMedia?.$method(${jsonEncode(value)});')
        .catchError((_) {});
  }

  void _configure() {
    if (!_ready) return;
    if (!_visible || !_foreground) {
      _visibility();
      return;
    }
    final config = {
      'kind': widget.kind,
      'data': widget.data,
      'base': widget.api.baseUrl,
      'token': widget.api.token ?? '',
      'account': Object.hash(widget.api.baseUrl, widget.api.token),
      'bottomInset': widget.bottomInset,
      'reduced': MediaQuery.disableAnimationsOf(context) || PerfMode.on.value,
      'textScale': MediaQuery.textScalerOf(context).scale(1).clamp(.8, 1.6),
    };
    final signature = jsonEncode(config);
    if (signature != _signature) {
      _signature = signature;
      _call('configure', config);
    }
    _playerChanged();
    _visibility();
  }

  void back() => _call('back', null);
  void refresh() => _call('refresh', null);
  void _playerChanged() => _call('player', {
    'track': WebMediaProtocol.tracks([
      if (_mc.track != null) _mc.track!,
    ]).firstOrNull,
    'playing': _mc.playing,
    'shuffle': _mc.shuffle,
    'repeat': _mc.repeat,
  });

  Future<void> _message(JavaScriptMessage message) async {
    if (!mounted || message.message.length > 4000000) return;
    Map<String, dynamic> value;
    try {
      value = Map<String, dynamic>.from(jsonDecode(message.message) as Map);
    } catch (_) {
      return;
    }
    final action = value['action'];
    if (action == 'ready') {
      _loadTimer?.cancel();
      setState(() {
        _ready = true;
        _failed = false;
      });
      _configure();
      return;
    }
    if (action == 'history') {
      final next = value['canGoBack'] == true;
      if (next != canGoBack) {
        setState(() => canGoBack = next);
      }
      widget.onHistory?.call(next);
      return;
    }
    final id = value['request'];
    if (id is int && id >= 0 && _activeRequests < 24) {
      _activeRequests++;
      try {
        dynamic result;
        if (action == 'request') {
          if ((value['method'] == 'GET' ||
                  value['path'] == '/api/music/entities') &&
              (!_visible || !_foreground)) {
            throw const FormatException('Vue masquée');
          }
          result = await widget.api.webMediaRequest(
            '${value['method']}',
            '${value['path']}',
            value['body'],
          );
        } else if (action == 'dialog' && _visible && _foreground) {
          result = await _dialog(value);
        } else {
          throw const FormatException('Message inconnu');
        }
        if (mounted) {
          _call('resolve', {'request': id, 'ok': true, 'value': result});
        }
      } catch (_) {
        if (mounted) {
          _call('resolve', {
            'request': id,
            'ok': false,
            'error': tr('Cette action est momentanément indisponible.'),
          });
        }
      } finally {
        _activeRequests--;
      }
      return;
    }
    if (!_ready || !_visible || !_foreground || action is! String) return;
    if (action == 'pause') {
      _mc.pauseMedia();
      return;
    }
    if (action == 'openLink') {
      final url = Uri.tryParse('${value['url'] ?? ''}');
      final base = Uri.tryParse(widget.api.baseUrl);
      if (url == null || url.userInfo.isNotEmpty) return;
      final provider =
          url.scheme == 'https' &&
          const {
            'discogs.com',
            'www.discogs.com',
            'musicbrainz.org',
            'www.musicbrainz.org',
          }.contains(url.host) &&
          url.path.startsWith('/release/');
      final image =
          base != null &&
          url.origin == base.origin &&
          RegExp(
            r'^/api/music/edition-art/[0-9a-f]{64}(?:-surface)?$',
          ).hasMatch(url.path);
      if (provider || image) {
        await launchUrl(url, mode: LaunchMode.externalApplication);
      }
      return;
    }
    if (action == 'play' || action == 'queue') {
      final rows = WebMediaProtocol.tracks(value['tracks']);
      if (rows.isEmpty) return;
      _mc.attach(widget.api);
      if (action == 'queue') {
        await _mc.enqueue(rows);
        return;
      }
      final index = value['index'];
      if (index is! int || index < 0 || index >= rows.length) return;
      if (rows.any(
        (t) => t['kind'] == 'clip' || '${t['id']}'.startsWith('clip:'),
      )) {
        final list = PlaylistMediaItem.listOf(widget.api, rows);
        if (list.length != rows.length || !mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => PlaylistPlayerScreen(
              items: list,
              startIndex: index,
              title: '${value['title'] ?? 'Playlist'}',
            ),
          ),
        );
      } else {
        _mc.setShuffle(value['shuffle'] == true);
        await _mc.play(rows, index);
      }
      return;
    }
    if (!const {
      'trackMenu',
      'addPlaylist',
      'download',
      'back',
      'playlistOptions',
      'toast',
      'saga',
      'details',
      'playEntry',
      'requestEntry',
      'order',
      'soundtrack',
      'trackPrevious',
      'trackNext',
      'openPlayer',
    }.contains(action)) {
      return;
    }
    if (action == 'trackPrevious') {
      await _mc.prev();
      return;
    }
    if (action == 'trackNext') {
      await _mc.next();
      return;
    }
    widget.onAction(action, value);
  }

  Future<dynamic> _dialog(Map<String, dynamic> value) async {
    final title = '${value['title'] ?? ''}'.substring(
      0,
      '${value['title'] ?? ''}'.length.clamp(0, 200),
    );
    if (value['kind'] == 'confirm') {
      return CvConfirm.show(
        context,
        title: title,
        message: '${value['body'] ?? ''}',
        confirmLabel: '${value['confirmLabel'] ?? tr('Confirmer')}',
      );
    }
    final text = TextEditingController(text: '${value['value'] ?? ''}');
    final result = await CvSheet.show<String>(
      context,
      title: title,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: text,
            autofocus: true,
            maxLength: 160,
            decoration: InputDecoration(
              hintText: '${value['placeholder'] ?? tr('Nom…')}',
            ),
            onSubmitted: (_) => Navigator.pop(ctx, text.text.trim()),
          ),
          const SizedBox(height: CvSpace.s3),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              CvButton.ghost(
                label: tr('Annuler'),
                onPressed: () => Navigator.pop(ctx),
              ),
              const SizedBox(width: CvSpace.s2),
              CvButton.accent(
                label: '${value['confirmLabel'] ?? tr('Valider')}',
                onPressed: () => Navigator.pop(ctx, text.text.trim()),
              ),
            ],
          ),
        ],
      ),
    );
    text.dispose();
    return result;
  }

  void _visibility() => _call('visible', _visible && _foreground);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.of(context);
    _configure();
  }

  @override
  void didUpdateWidget(CvWebMedia oldWidget) {
    super.didUpdateWidget(oldWidget);
    _configure();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      _configure();
    } else {
      _visibility();
    }
  }

  @override
  void dispose() {
    _loadTimer?.cancel();
    _mc.removeListener(_playerChanged);
    PerfMode.on.removeListener(_configure);
    WidgetsBinding.instance.removeObserver(this);
    _web?.runJavaScript('window.CvNativeMedia?.destroy();').catchError((_) {});
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return widget.fallback ??
          Center(
            child: Text(
              tr('Cette présentation nécessite Android System WebView à jour.'),
            ),
          );
    }
    final surface = Stack(
      fit: StackFit.expand,
      children: [
        if (_web != null)
          WebViewWidget(
            controller: _web!,
            gestureRecognizers: widget.kind == 'sagas'
                ? const <Factory<OneSequenceGestureRecognizer>>{}
                : {
                    Factory<OneSequenceGestureRecognizer>(
                      () => EagerGestureRecognizer(),
                    ),
                  },
          ),
        if (!_ready) const Center(child: CircularProgressIndicator()),
      ],
    );
    if (!widget.manageBack) return surface;
    return PopScope(
      canPop: !canGoBack || !_visible,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _visible && canGoBack) back();
      },
      child: surface,
    );
  }
}
