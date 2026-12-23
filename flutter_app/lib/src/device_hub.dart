import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';

import 'api.dart';
import 'app_state.dart';
import 'downloads.dart';
import 'music_controller.dart';
import 'video_service.dart';
import 'screens/detail_screen.dart' show waitPlayerFinalSave;
import 'screens/player_screen.dart';

class PlaybackHandoff {
  PlaybackHandoff(this.ticket, this.positionMs, this.playing, this.audio, this.subtitle);
  final String ticket;
  final int positionMs;
  final bool playing;
  final int? audio;
  final String? subtitle;
  final _ready = Completer<bool>();
  final _decision = Completer<bool>();

  Future<bool> get decision => _decision.future;

  void ready(bool result) {
    if (!_ready.isCompleted) _ready.complete(result);
  }

  void _finish(bool committed) {
    if (!_decision.isCompleted) _decision.complete(committed);
    if (!committed) ready(false);
  }

  static String? subtitleKey(dynamic value) {
    if (value is! Map || value['live'] == true) return null;
    final path = value['path'];
    if (path is String && path.isNotEmpty) return 'file:$path';
    final url = Uri.tryParse('${value['url'] ?? ''}');
    if (url?.path == '/api/subtitle') {
      final stream = url?.queryParameters['stream'];
      if (stream != null && RegExp(r'^\d{1,4}$').hasMatch(stream)) return 'stream:$stream';
    }
    if (url?.path == '/api/subtitle/ai' && value['ai'] == true) return 'ai:default';
    return null;
  }
}

/// ════════════════════════════════════════════════════════════════════════════
///  HUB D'APPAREILS — « Envoyer sur la TV » (Groupe A)
///
///  Chaque instance de CinéVault (téléphone, tablette, TV) s'enregistre auprès du
///  serveur et ouvre un canal SSE (`/api/devices/listen`). Un autre appareil du
///  foyer y dépose des commandes (play / pause / seek / message…) livrées en temps
///  réel. Le téléphone devient une télécommande ; la TV joue.
///
///  Réutilise l'auth par token de [Api] + le pattern SSE déjà présent côté serveur.
/// ════════════════════════════════════════════════════════════════════════════
class DeviceHub {
  DeviceHub._();
  static final DeviceHub instance = DeviceHub._();

  Api? _api;
  String? _deviceId;
  String _name = 'Appareil';
  String _kind = 'phone';
  GlobalKey<NavigatorState>? _navKey;

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: Duration.zero, // SSE : jamais de timeout entre deux événements
    headers: {'Content-Type': 'application/json'},
  ))..interceptors.add(cvLangInterceptor);

  Timer? _heartbeat;
  Timer? _reconnectTimer;
  CancelToken? _channelCancel;
  StreamSubscription? _sse;
  bool _running = false;
  int _backoff = 1;
  PlaybackHandoff? _incomingHandoff;

  /// Dernière commande de transport reçue POUR CET appareil (le lecteur vidéo
  /// plein écran monté l'écoute et y réagit). Les commandes musique vont
  /// directement au MusicController.
  final ValueNotifier<Map<String, dynamic>?> remoteControl = ValueNotifier(null);

  /// État vidéo local courant (renseigné par PlayerScreen), lu par le heartbeat.
  Map<String, dynamic>? localVideo;

  String? get deviceId => _deviceId;
  String get kind => _kind;

  Map<String, String> get _headers =>
      _api?.token != null ? {'X-Auth-Token': _api!.token!} : <String, String>{};

  // ── Démarrage / arrêt ─────────────────────────────────────────────────────
  void attach(Api api, {
    required String deviceId,
    required String name,
    required String kind,
    required GlobalKey<NavigatorState> navKey,
  }) {
    // Ré-attache si le serveur a changé (nouvelle URL résolue).
    final changed = _api?.baseUrl != api.baseUrl || _deviceId != deviceId;
    _api = api;
    _deviceId = deviceId;
    _name = name;
    _kind = kind;
    _navKey = navKey;
    if (_running && !changed) return;
    stop();
    _running = true;
    _openChannel();
    _heartbeat = Timer.periodic(const Duration(seconds: 8), (_) => _sendHeartbeat());
    _sendHeartbeat();
  }

  void stop() {
    _running = false;
    _heartbeat?.cancel();
    _heartbeat = null;
    _sse?.cancel();
    _sse = null;
    _reconnectTimer?.cancel();
    _channelCancel?.cancel();
    _channelCancel = null;
    _incomingHandoff?._finish(false);
    _incomingHandoff = null;
  }

  // ── Canal SSE (reçoit les commandes) ──────────────────────────────────────
  Future<void> _openChannel() async {
    if (!_running || _api == null || _deviceId == null) return;
    final channel = _channelCancel = CancelToken();
    final url = '${_api!.baseUrl}/api/devices/listen'
        '?device=${Uri.encodeQueryComponent(_deviceId!)}'
        '&name=${Uri.encodeQueryComponent(_name)}'
        '&kind=$_kind&handoff=1';
    try {
      final resp = await _dio.get<ResponseBody>(url, cancelToken: channel,
          options: Options(responseType: ResponseType.stream, headers: _headers));
      if (_channelCancel != channel) return;
      _backoff = 1; // connexion réussie
      final buffer = StringBuffer();
      String event = '';
      final data = StringBuffer();
      _sse = utf8.decoder.bind(resp.data!.stream).listen((chunk) {
        buffer.write(chunk);
        var text = buffer.toString();
        // Traite ligne par ligne ; garde le reliquat incomplet dans le buffer.
        int nl;
        while ((nl = text.indexOf('\n')) >= 0) {
          var line = text.substring(0, nl);
          text = text.substring(nl + 1);
          if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
          if (line.isEmpty) {
            if (data.isNotEmpty || event.isNotEmpty) {
              _dispatch(event, data.toString());
            }
            event = '';
            data.clear();
          } else if (line.startsWith(':')) {
            // commentaire (ping) — on ignore
          } else if (line.startsWith('event:')) {
            event = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            data.write(line.substring(5).trimLeft());
          }
        }
        buffer
          ..clear()
          ..write(text);
      }, onError: (_) => _reconnect(channel), onDone: () => _reconnect(channel), cancelOnError: true);
    } catch (_) {
      _reconnect(channel);
    }
  }

  void _reconnect(CancelToken channel) {
    if (_channelCancel != channel) return;
    _sse?.cancel();
    _sse = null;
    if (!_running) return;
    final delay = _backoff.clamp(1, 20);
    _backoff = (_backoff * 2).clamp(1, 20);
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: delay), _openChannel);
  }

  void _dispatch(String event, String data) {
    if (event != 'cmd' || data.isEmpty) return;
    Map<String, dynamic> cmd;
    try {
      cmd = Map<String, dynamic>.from(jsonDecode(data) as Map);
    } catch (_) {
      return;
    }
    // Exécute sur le thread UI.
    SchedulerBinding.instance.addPostFrameCallback((_) => _execute(cmd));
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  // ── Exécution des commandes reçues ────────────────────────────────────────
  void _execute(Map<String, dynamic> cmd) {
    final action = '${cmd['action'] ?? ''}';
    final mc = MusicController.instance;
    switch (action) {
      case 'handoff_prepare':
        unawaited(_prepareHandoff(cmd));
        break;
      case 'handoff_commit':
      case 'handoff_cancel':
        final transfer = _incomingHandoff;
        if (transfer != null && transfer.ticket == cmd['ticket']) {
          transfer._finish(action == 'handoff_commit');
          _incomingHandoff = null;
        }
        break;
      case 'play':
        _executePlay(cmd);
        break;
      case 'pause':
        if (mc.track != null && mc.playing) {
          mc.pauseMedia();
        } else {
          remoteControl.value = {'action': 'pause', 'ts': DateTime.now().millisecondsSinceEpoch};
        }
        break;
      case 'resume':
        if (mc.track != null && !mc.playing) {
          mc.resume();
        } else {
          remoteControl.value = {'action': 'resume', 'ts': DateTime.now().millisecondsSinceEpoch};
        }
        break;
      case 'toggle':
        if (mc.track != null) {
          mc.toggle();
        } else {
          remoteControl.value = {'action': 'toggle', 'ts': DateTime.now().millisecondsSinceEpoch};
        }
        break;
      case 'seek':
        final pos = (cmd['position'] as num?)?.toInt() ?? 0;
        if (mc.track != null) {
          mc.seek(Duration(seconds: pos));
        } else {
          remoteControl.value = {'action': 'seek', 'position': pos, 'ts': DateTime.now().millisecondsSinceEpoch};
        }
        break;
      case 'next':
        if (mc.track != null) {
          mc.next();
        } else {
          remoteControl.value = {'action': 'next', 'ts': DateTime.now().millisecondsSinceEpoch};
        }
        break;
      case 'prev':
        if (mc.track != null) {
          mc.prev();
        } else {
          remoteControl.value = {'action': 'prev', 'ts': DateTime.now().millisecondsSinceEpoch};
        }
        break;
      case 'stop':
        if (mc.track != null) mc.stop();
        VideoService.instance.close();
        remoteControl.value = {'action': 'stop', 'ts': DateTime.now().millisecondsSinceEpoch};
        break;
      case 'message':
        _showMessage('${cmd['text'] ?? ''}', from: '${cmd['from'] ?? ''}',
            seconds: (cmd['seconds'] as num?)?.toInt() ?? 8);
        break;
    }
  }

  Future<void> _prepareHandoff(Map<String, dynamic> command) async {
    final api = _api;
    final device = _deviceId;
    final nav = _navKey?.currentState;
    final ticket = command['ticket'];
    final media = command['media'];
    final state = command['session'];
    if (api == null || device == null || ticket is! String || media is! Map || state is! Map) return;
    final path = '/api/devices/handoffs/${Uri.encodeComponent(ticket)}';
    Future<Map<String, dynamic>> reply(String stage) =>
        _handoffRequest(api, path, {'device': device, 'stage': stage});
    final item = media['file_path'];
    final appState = WidgetsBinding.instance.lifecycleState;
    if (item is! String || item.isEmpty || nav == null ||
        _incomingHandoff != null || VideoService.fullscreen || VideoService.instance.active ||
        (appState != AppLifecycleState.resumed && appState != AppLifecycleState.inactive)) {
      await reply('reject');
      return;
    }
    final milliseconds = ((state['position'] as num? ?? 0) * 1000).round();
    final transfer = PlaybackHandoff(ticket, milliseconds, state['playing'] == true,
        (state['audio'] as num?)?.toInt(), state['subtitle'] as String?);
    _incomingHandoff = transfer;
    final ttl = (command['ttl'] as num?)?.toInt() ?? 35;
    final expires = Timer(Duration(seconds: ttl), () {
      if (_incomingHandoff == transfer) _incomingHandoff = null;
      transfer._finish(false);
    });
    unawaited(transfer.decision.whenComplete(expires.cancel));
    final series = state['kind'] == 'episode';
    // Toujours reprendre le fichier serveur pour garder sa piste audio et
    // l'identité des sous-titres, y compris si une autre copie a été téléchargée.
    unawaited(nav.push<void>(MaterialPageRoute(builder: (_) => PlayerScreen(
      streamUrl: api.streamUrl(item, t: milliseconds ~/ 1000),
      title: '${media['title'] ?? ''}',
      filePath: item,
      startAt: milliseconds ~/ 1000,
      durationHint: (state['duration'] as num?)?.round() ?? 0,
      isSeries: series,
      showKey: series ? media['show_key'] as String? : null,
      tmdbId: (media['tmdb_id'] as num?)?.toInt() ?? 0,
      startAudio: transfer.audio,
      handoff: transfer,
    ))));
    final prepared = await transfer._ready.future
        .timeout(Duration(seconds: (ttl - 3).clamp(1, 35)), onTimeout: () => false);
    if (_incomingHandoff != transfer) return;
    if (prepared && (await reply('ready'))['status'] == 'ready') return;
    _incomingHandoff = null;
    transfer._finish(false);
    await reply('reject');
  }

  void _executePlay(Map<String, dynamic> cmd) {
    final api = _api;
    final nav = _navKey?.currentState;
    if (api == null) return;
    final media = Map<String, dynamic>.from((cmd['media'] as Map?) ?? const {});
    final kind = '${media['kind'] ?? 'movie'}';
    final pos = (cmd['position'] as num?)?.toInt() ?? 0;

    if (kind == 'music') {
      final track = <String, dynamic>{
        'id': media['id'],
        'title': media['title'] ?? '',
        'artist': media['subtitle'] ?? media['artist'] ?? '',
        if (media['poster'] != null) 'cover': media['poster'],
      };
      MusicController.instance.play([track], 0);
      return;
    }

    final file = '${media['file_path'] ?? ''}';
    if (file.isEmpty || nav == null) return;
    final isSeries = media['kind'] == 'episode' || media['is_series'] == true;
    final showKey = '${media['show_key'] ?? ''}';
    // Coupe la musique éventuelle avant d'ouvrir une vidéo.
    if (MusicController.instance.track != null) MusicController.instance.pauseMedia();
    // Copie téléchargée sur CET appareil → fichier local (NAS épargné).
    final local = Downloads.instance?.videoPathFor(file);
    // AppState lu au-dessus du Navigator (providers posés autour de MaterialApp).
    AppState? app;
    try { app = nav.context.read<AppState>(); } catch (_) {}
    nav.push(MaterialPageRoute(builder: (_) => PlayerScreen(
          streamUrl: local == null ? api.streamUrl(file, t: pos) : '',
          localPath: local,
          title: '${media['title'] ?? ''}',
          filePath: file,
          startAt: pos,
          durationHint: (media['duration'] as num?)?.toInt() ?? 0,
          isSeries: isSeries,
          showKey: (isSeries && showKey.isNotEmpty) ? showKey : null,
          tmdbId: (media['tmdb_id'] as num?)?.toInt() ?? 0,
        ))).then((_) {
      // Au retour : dernière position écrite PUIS « Reprendre » relu.
      if (app != null) waitPlayerFinalSave(app);
    });
  }

  void _showMessage(String text, {String from = '', int seconds = 8}) {
    final ctx = _navKey?.currentContext;
    if (ctx == null || text.trim().isEmpty) return;
    showDialog(
      context: ctx,
      barrierDismissible: true,
      barrierColor: Colors.black87,
      builder: (c) {
        final nav = Navigator.of(c);
        Future.delayed(Duration(seconds: seconds.clamp(3, 30)), () {
          if (nav.canPop()) nav.pop();
        });
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.all(28),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 34),
            decoration: BoxDecoration(
              gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                  colors: [Color(0xF2232A3A), Color(0xF2141926)]),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: const Color(0x33FFFFFF)),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.notifications_active_rounded, color: Color(0xFF7FB2FF), size: 46),
              const SizedBox(height: 18),
              Text(text, textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800, height: 1.25)),
              if (from.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text('— $from', style: const TextStyle(color: Color(0xB3FFFFFF), fontSize: 15)),
              ],
            ]),
          ),
        );
      },
    );
  }

  // ── Heartbeat (signale mon état) ──────────────────────────────────────────
  Future<void> _sendHeartbeat() async {
    final api = _api;
    if (api == null || _deviceId == null) return;
    final now = _currentNow();
    try {
      await _dio.post('${api.baseUrl}/api/devices/heartbeat',
          data: {
            'device': _deviceId,
            'name': _name,
            'kind': _kind,
            'state': now == null ? 'idle' : (now['playing'] == true ? 'playing' : 'paused'),
            'now': now,
          },
          options: Options(headers: _headers, validateStatus: (s) => true));
    } catch (_) {}
  }

  /// Ce que joue CET appareil, pour le heartbeat + « qui regarde quoi ».
  Map<String, dynamic>? _currentNow() {
    final mc = MusicController.instance;
    final vs = VideoService.instance;
    // Une vidéo active passe avant le dernier titre musical resté en pause.
    final activeVideo = localVideo != null && localVideo!['playing'] == true;
    if (mc.track != null && (mc.playing || (!activeVideo && !vs.playing))) {
      final t = mc.track!;
      final trackId = '${t['id'] ?? ''}';
      return {
        'kind': 'music',
        'track_id': trackId,
        'server_file': t['local'] != true && RegExp(r'^[0-9a-fA-F]{16}$').hasMatch(trackId),
        'title': '${t['title'] ?? ''}',
        'subtitle': '${t['artist'] ?? ''}',
        'artist': '${t['artist'] ?? ''}',
        'poster': mc.coverUrl(t),
        'position': mc.position.inSeconds,
        'duration': mc.duration.inSeconds,
        'playing': mc.playing,
      };
    }
    if (localVideo != null) return localVideo;
    if (vs.active) {
      return {
        'kind': 'movie',
        'title': vs.title,
        'position': (vs.absPos / 1000).round(),
        'duration': (vs.total / 1000).round(),
        'playing': vs.playing,
      };
    }
    return null;
  }

  // ── Côté « télécommande » : lister + commander les autres appareils ────────
  Future<List<Map<String, dynamic>>> fetchDevices() async {
    final api = _api;
    if (api == null) return const [];
    try {
      final r = await _dio.get('${api.baseUrl}/api/devices',
          options: Options(headers: _headers, validateStatus: (s) => true));
      final list = (r.data is Map ? (r.data['devices'] as List?) : null) ?? const [];
      return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<bool> sendCommand(String targetDevice, Map<String, dynamic> cmd) async {
    final api = _api;
    if (api == null) return false;
    try {
      final r = await _dio.post(
          '${api.baseUrl}/api/devices/${Uri.encodeComponent(targetDevice)}/command',
          data: cmd,
          options: Options(headers: _headers, validateStatus: (s) => true));
      return r.statusCode == 200 && (r.data is Map) && r.data['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> _handoffRequest(Api api, String path, [Map<String, dynamic>? body]) async {
    if (!identical(_api, api) || !_running) return const {};
    try {
      final response = await _dio.request<Object?>('${api.baseUrl}$path',
          data: body, options: Options(method: body == null ? 'GET' : 'POST', headers: _headers,
              sendTimeout: const Duration(seconds: 4), receiveTimeout: const Duration(seconds: 4),
              validateStatus: (_) => true)).timeout(const Duration(seconds: 5));
      return response.data is Map ? Map<String, dynamic>.from(response.data as Map) : const {};
    } catch (_) {
      return const {};
    }
  }

  Future<bool> sendHandoff(String target, Map<String, dynamic> state, {
    required bool Function() current,
    required Future<void> Function() hold,
    required void Function() restore,
  }) async {
    final api = _api, source = _deviceId;
    if (api == null || source == null || !current()) return false;
    var committed = false, held = false;
    String? route;
    try {
      if (state['playing'] == true) {
        held = true;
        await hold();
      }
      final response = await _handoffRequest(api, '/api/devices/${Uri.encodeComponent(target)}/handoff',
          {'source': source, 'state': state});
      final ticket = response['ticket'];
      if (ticket is! String) return false;
      route = '/api/devices/handoffs/${Uri.encodeComponent(ticket)}';
      final wait = Stopwatch()..start();
      final ttl = (response['ttl'] as num?)?.toInt() ?? 35;
      while (wait.elapsed.inSeconds < ttl && current() && _deviceId == source) {
        final status = (await _handoffRequest(api, route))['status'];
        if (status == 'ready') {
          if (!current()) break;
          committed = (await _handoffRequest(api, route, {'device': source, 'stage': 'commit'}))['status'] == 'committed';
          if (!committed) committed = (await _handoffRequest(api, route))['status'] == 'committed';
          return committed;
        }
        if (status != 'pending') break;
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      if (!committed) {
        if (held) restore();
        if (route != null) {
          unawaited(_handoffRequest(api, route, {'device': source, 'stage': 'cancel'}));
        }
      }
    }
  }
}
