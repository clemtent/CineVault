// Banc natif radio : données fictives, aucune connexion au serveur de production.
import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/audio_handler.dart';
import 'package:cinevault/src/music_controller.dart';
import 'package:cinevault/src/radio.dart';
import 'package:cinevault/src/responsive.dart';
import 'package:cinevault/src/screens/radio_screen.dart';
import 'package:cinevault/src/theme.dart';
import 'package:cached_network_image/cached_network_image.dart';

final stations = List.generate(48, (i) => RadioStation(id: 'qa-$i', name: i == 0 ? 'Ciné Radio' : 'Radio ${i + 1}',
  region: i < 40 ? 'montreal' : 'france', city: i < 40 ? 'Montréal' : 'Paris', genre: 'pop', freq: '96.9 FM',
  logo: 'http://127.0.0.1:18089/cover.png', stream: 'http://127.0.0.1:18089/audio.mp3', accent: '#9b61ca'));
final catalog = RadioCatalog(stations: stations,
  regions: const [RadioFacet('montreal', 'Montréal', 40), RadioFacet('france', 'France', 8)],
  genres: const [RadioFacet('pop', 'Pop', 48)]);
class RadioPreviewApi extends Api {
  RadioPreviewApi() : super('http://127.0.0.1:18089');
  @override Future<RadioCatalog?> radioStations() async => catalog;
  @override Future<List<String>?> radioPins() async => [];
  @override Future<List<String>?> setRadioPins(List<String> ids) async => ids;
  @override Future<RadioNow?> radioNow(String id) async => RadioNow(id: id, title: 'Midnight city', artist: 'Artiste de démonstration',
    artwork: 'http://127.0.0.1:18089/cover.png');
  @override Future<List<RadioHistoryItem>?> radioHistory(String id) async => List.generate(12,
    (i) => RadioHistoryItem(title: 'Titre déjà joué ${i + 1}', artist: 'Artiste', artwork: 'http://127.0.0.1:18089/cover.png'));
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DeviceProfile.load();
  assert(() {
    unawaited(AudioService.init(builder: () => CineAudioHandler(), config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.cinevault.audio', androidNotificationChannelName: 'Banc radio TV',
      androidNotificationOngoing: false, androidStopForegroundOnPause: false))
      .then((handler) => MusicController.instance.audioHandler = handler));
    final api = RadioPreviewApi();
    final rc = RadioController.instance;
    rc.attach(api); rc.catalogN.value = catalog; rc.station = stations.first; rc.phase = RadioPhase.paused;
    rc.now = const RadioNow(id: 'qa-0', title: 'Midnight city', artist: 'Artiste de démonstration', artwork: 'http://127.0.0.1:18089/cover.png');
    final errors = <String>[];
    FlutterError.onError = (details) { errors.add(details.exceptionAsString()); FlutterError.presentError(details); };
    runApp(ChangeNotifierProvider(create: (_) => AppState()..api = api..booting = false,
      child: MaterialApp(theme: cvTheme(format: CvFormat.tv), home: const RadioScreen(),
        builder: (context, child) => Stack(children: [child!,
          const Positioned(right: 20, bottom: 2, child: IgnorePointer(child: Text('BANC RADIO TV · DONNÉES FICTIVES',
            textDirection: TextDirection.ltr, style: TextStyle(color: Colors.white54, fontSize: 9)))),
        ]))));
    probe(errors);
    return true;
  }());
}

Future<void> probe(List<String> errors) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 18092);
  await for (final request in server) {
    final labels = <String>[], images = <int>[];
    void visit(Element element) {
      final w = element.widget;
      if (w is Offstage && w.offstage || w is AnimatedOpacity && w.opacity == 0) return;
      if (w is Text && w.data != null) labels.add(w.data!);
      if (w is CachedNetworkImage) images.add(w.memCacheWidth ?? 0);
      element.visitChildren(visit);
    }
    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    final focus = FocusManager.instance.primaryFocus;
    final box = focus?.context?.findRenderObject();
    final rect = box is RenderBox && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode({'fixture_only': true, 'focus': focus?.debugLabel, 'labels': labels,
      'focus_rect': rect == null ? null : [rect.left, rect.top, rect.right, rect.bottom],
      'images': images, 'errors': errors, 'phase': RadioController.instance.phase.name,
      'station': RadioController.instance.station?.id}));
    await request.response.close();
  }
}
