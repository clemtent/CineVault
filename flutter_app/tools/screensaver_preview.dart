// Banc Android uniquement, données fictives et WAV synthétique local.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:cinevault/main.dart' show appNavigatorKey;
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/models.dart';
import 'package:cinevault/src/music_controller.dart';
import 'package:cinevault/src/radio.dart';
import 'package:cinevault/src/responsive.dart';
import 'package:cinevault/src/screens/screensaver.dart';
import 'package:cinevault/src/screens/radio_fullscreen.dart';
import 'package:cinevault/src/theme.dart';

class _Api extends Api {
  _Api() : super('http://10.0.2.2:18089');
  @override
  String musicCoverUrl(String id) => '$baseUrl/cover';
  @override
  String musicStreamUrl(String id) => '$baseUrl/audio';
  @override
  String imageUrl(String path, {String size = 'w500'}) => '$baseUrl/backdrop';
  @override
  String radioLogoUrl(RadioStation station) => '$baseUrl/cover';
  @override
  Future<RadioNow?> radioNow(String id) async => RadioNow(id: id, title: 'Le titre en direct',
    artist: 'Banc radio', program: 'Émission de vérification', artwork: '$baseUrl/cover');
  @override
  Future<List<RadioHistoryItem>?> radioHistory(String id) async => [];
  @override
  Future<RadioCatalog?> radioStations() async => null;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DeviceProfile.load();
  assert(() {
    unawaited(_run());
    return true;
  }());
}
Future<void> _run() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool('cv_screensaver_music', true);
  await prefs.setInt('cv_screensaver_music_delay_min', 1);
  await prefs.setBool('cv_screensaver_radio', true);
  await prefs.setInt('cv_screensaver_radio_delay_min', 1);
  final app = AppState()..api = _Api()..movies = [Movie.fromJson({
    'title': 'Ambiance cinéma', 'backdrop_path': 'qa.jpg', 'year': 2026,
  })];
  await PerfMode.load();
  runApp(ChangeNotifierProvider<AppState>.value(value: app,
    child: MaterialApp(navigatorKey: appNavigatorKey, navigatorObservers: [screensaverObserver],
      theme: cvTheme(format: DeviceProfile.isTv ? CvFormat.tv : CvFormat.phone),
      builder: (_, child) => ScreensaverHost(child: child!), home: const _Page())));
}
class _Page extends StatefulWidget {
  const _Page();
  @override
  State<_Page> createState() => _PageState();
}
class _PageState extends State<_Page> {
  int clicks = 0;
  final mc = MusicController.instance;
  final rc = RadioController.instance;
  Timer? _report;
  HttpServer? _commands;
  bool _writing = false;
  @override
  void initState() {
    super.initState();
    mc.attach(_Api()); mc.radioOff = true;
    rc.attach(_Api());
    HttpServer.bind(InternetAddress.loopbackIPv4, 18090).then((server) {
      if (!mounted) { server.close(force: true); return; }
      _commands = server;
      server.listen((request) async {
        try {
          switch (request.uri.path) {
            case '/play': await _play();
            case '/music': ScreensaverHost.preview(context, music: true);
            case '/cinema': ScreensaverHost.preview(context);
            case '/radio-play': await rc.play(const RadioStation(id: 'qa-radio', name: 'Radio de vérification',
              stream: 'http://10.0.2.2:18089/audio', city: 'Montréal', freq: '96,9 FM'));
            case '/radio': ScreensaverHost.preview(context, radio: true);
            case '/radio-full': openRadioFullscreen(context);
            case '/reset':
              if (ScreensaverHost.activeMode != null) appNavigatorKey.currentState?.pop();
              await mc.stop(); await rc.stop();
          }
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode({'playing': mc.playing, 'position': mc.position.inSeconds,
            'mode': ScreensaverHost.activeMode?.name, 'track': mc.track?['id'], 'clicks': clicks,
            'radio_playing': rc.playing, 'station': rc.station?.id,
            'radio_fullscreen': RadioFullscreen.openCount > 0}));
        } catch (error) {
          request.response.statusCode = 500; request.response.write('$error');
        } finally { await request.response.close(); }
      });
    });
    getApplicationDocumentsDirectory().then((directory) {
      if (!mounted) return;
      _report = Timer.periodic(const Duration(milliseconds: 500), (_) async {
        if (_writing) return;
        _writing = true;
        try {
          final file = File('${directory.path}/screensaver-qa.json');
          final temp = File('${file.path}.tmp');
          await temp.writeAsString(jsonEncode({'playing': mc.playing, 'position': mc.position.inSeconds,
            'mode': ScreensaverHost.activeMode?.name, 'track': mc.track?['id'], 'clicks': clicks,
            'radio_playing': rc.playing, 'station': rc.station?.id}));
          await temp.rename(file.path);
        } finally { _writing = false; }
      });
    });
  }
  @override
  void dispose() { _report?.cancel(); _commands?.close(force: true); super.dispose(); }
  Future<void> _play() async {
    await mc.play([
      {'id': 'qa-1', 'title': 'Starfall', 'artist': 'ILLENIUM', 'local': true},
      {'id': 'qa-2', 'title': 'From the Ashes', 'artist': 'ILLENIUM · Skylar Grey', 'local': true},
    ], 0);
  }
  @override
  Widget build(BuildContext context) => Scaffold(body: Center(child: Column(
    mainAxisSize: MainAxisSize.min, children: [
      const Text('BANC VEILLE APK · DONNÉES FICTIVES'),
      ElevatedButton(autofocus: true, onPressed: _play, child: const Text('Lire le son de test')),
      ElevatedButton(onPressed: () => ScreensaverHost.preview(context, music: true), child: const Text('Veille musique')),
      ElevatedButton(onPressed: () => ScreensaverHost.preview(context), child: const Text('Veille cinéma')),
      ElevatedButton(onPressed: () => rc.play(const RadioStation(id: 'qa-radio', name: 'Radio de vérification',
        stream: 'http://10.0.2.2:18089/audio', city: 'Montréal', freq: '96,9 FM')),
        child: const Text('Lire la radio de test')),
      ElevatedButton(onPressed: () => ScreensaverHost.preview(context, radio: true), child: const Text('Veille radio')),
      ElevatedButton(onPressed: () => setState(() => clicks++), child: Text('Compteur page : $clicks')),
      AnimatedBuilder(animation: mc, builder: (_, __) => Text(mc.playing ? 'LECTURE ACTIVE' : 'LECTURE PAUSE')),
      ValueListenableBuilder<Duration>(valueListenable: mc.positionN,
        builder: (_, d, __) => Text('POSITION AUDIO : ${d.inSeconds}')),
    ])));
}
