import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'i18n.dart';
import 'music_controller.dart';
import 'video_service.dart';

const _channel = MethodChannel('cinevault/network-release');

Future<String> cinevaultNetworkKind() async {
  if (!Platform.isAndroid) return 'unknown';
  try {
    return await _channel.invokeMethod<String>('network') ?? 'unknown';
  } on PlatformException {
    return 'unknown';
  } on MissingPluginException {
    return 'unknown';
  }
}

class NetworkPlaybackQuality {
  const NetworkPlaybackQuality(this.kind, this.value);
  final String kind;
  final String value;

  String get label => switch (kind) {
    'wifi' => 'Wi-Fi',
    'ethernet' => 'Ethernet',
    'mobile' => tr('Données mobiles'),
    'metered' => tr('Réseau limité'),
    _ => tr('Autre réseau'),
  };

  bool get isMetered => kind == 'mobile' || kind == 'metered';

  String _key(String origin, int? account) => 'cv_quality:$origin:$account:$kind';

  static Future<NetworkPlaybackQuality> load(String origin, int? account) async {
    final network = NetworkPlaybackQuality(await cinevaultNetworkKind(), 'native');
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(network._key(origin, account));
    return NetworkPlaybackQuality(network.kind, saved ?? 'native');
  }

  Future<void> save(String origin, int? account, String quality) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key(origin, account), quality);
  }
}

class NetworkReleaseMonitor extends StatefulWidget {
  const NetworkReleaseMonitor({required this.origin, required this.child, super.key});
  final String? origin;
  final Widget child;

  @override
  State<NetworkReleaseMonitor> createState() => _NetworkReleaseMonitorState();
}

class _NetworkReleaseMonitorState extends State<NetworkReleaseMonitor>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _running = false;
  bool _permissionShown = false;
  DateTime? _idleSince;
  DateTime? _lastCheck;
  String? _ready;

  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid) return;
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => unawaited(_tick()));
  }

  @override
  void didUpdateWidget(NetworkReleaseMonitor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.origin != oldWidget.origin && Platform.isAndroid) {
      _ready = null;
      _lastCheck = null;
      _idleSince = null;
      _permissionShown = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_tick());
    else _idleSince = null;
  }

  bool get _canApply {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == AppLifecycleState.resumed &&
        !VideoService.fullscreen &&
        !VideoService.instance.active &&
        !MusicController.instance.playing;
  }

  Future<void> _tick() async {
    final base = widget.origin;
    if (_running || !mounted || base == null) return;
    final now = DateTime.now();
    if (_canApply) {
      _idleSince ??= now;
    } else {
      _idleSince = null;
    }
    final canCheck = _lastCheck == null || now.difference(_lastCheck!) >= const Duration(minutes: 15);
    _running = true;
    try {
      if (_ready != base && canCheck) {
        _lastCheck = now;
        final status = await _channel.invokeMethod<String>('stage', {'base': base});
        if (!mounted || widget.origin != base) return;
        if (status == 'waiting-network') _lastCheck = null;
        if (status == 'ready') _ready = base;
      }
      final idleSince = _idleSince;
      if (_ready != base || !_canApply || idleSince == null ||
          now.difference(idleSince) < const Duration(seconds: 30)) return;
      final result = await _channel.invokeMethod<String>('apply', {'base': base});
      if (!mounted) return;
      if (result == 'permission' && !_permissionShown) {
        _permissionShown = true;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(tr('Mise à jour vérifiée. Android demande une autorisation d’installation.')),
          duration: const Duration(seconds: 15),
          action: SnackBarAction(
            label: tr('Autoriser'),
            onPressed: () => unawaited(_channel.invokeMethod<bool>('settings')),
          ),
        ));
      }
    } on PlatformException {
      // A failed check leaves the running app untouched and will be retried.
    } on MissingPluginException {
      // The release channel is an Android capability.
    } finally {
      _running = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (Platform.isAndroid) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
