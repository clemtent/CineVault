import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cinevault/main.dart' show appNavigatorKey;
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/music_controller.dart';
import 'package:cinevault/src/radio.dart';
import 'package:cinevault/src/screens/screensaver.dart';
import 'package:cinevault/src/screens/screensaver_presentation.dart';
import 'package:cinevault/src/theme.dart';

ScreensaverMode? mode({bool video = false, bool popup = false, bool foreground = true,
  bool inhibited = false, bool music = true, bool enabled = true, bool big = false,
  bool art = false, int idle = 120}) => idleScreensaverMode(
    foreground: foreground, video: video, popup: popup, inhibited: inhibited, bigScreen: big,
    cinemaEnabled: true, musicEnabled: enabled, musicPlaying: music, hasArtwork: art,
    idle: Duration(seconds: idle), cinemaDelay: 5, musicDelay: 2);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mediaCalls = <String>[];
  setUpAll(() async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('xyz.luan/audioplayers'), (call) async {
      mediaCalls.add(call.method);
      if (call.method == 'create') {
        final id = (call.arguments as Map)['playerId'];
        messenger.setMockMethodCallHandler(MethodChannel('xyz.luan/audioplayers/events/$id'), (_) async => null);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('xyz.luan/audioplayers.global'), (_) async => null);
    messenger.setMockMethodCallHandler(const MethodChannel('xyz.luan/audioplayers.global/events'), (_) async => null);
    for (final family in ['Inter', 'InterDisplay']) {
      final font = FontLoader(family)..addFont(File('C:/Windows/Fonts/segoeui.ttf').readAsBytes().then(ByteData.sublistView));
      await font.load();
    }
    final icons = FontLoader('MaterialIcons')..addFont(File('C:/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf')
      .readAsBytes().then(ByteData.sublistView));
    await icons.load();
  });
  test('Déclenchement musique tous formats, priorités et délai respectés', () {
    expect(mode(), ScreensaverMode.music);
    expect(mode(idle: 119), isNull);
    expect(mode(enabled: false), isNull);
    expect(mode(music: false), isNull);
    expect(mode(video: true), isNull);
    expect(mode(popup: true), isNull);
    expect(mode(foreground: false), isNull);
    expect(mode(inhibited: true), isNull);
    expect(mode(music: false, art: true, big: true, idle: 300), ScreensaverMode.cinema);
    expect(mode(music: false, art: true, big: false, idle: 300), isNull);
  });
  test('Radio : priorité de l’antenne, activation indépendante et délai', () {
    ScreensaverMode? radio({bool enabled = true, bool video = false, int seconds = 120}) => idleScreensaverMode(
      foreground: true, video: video, popup: false, inhibited: false, bigScreen: false,
      cinemaEnabled: true, musicEnabled: true, musicPlaying: false, hasArtwork: false,
      idle: Duration(seconds: seconds), cinemaDelay: 5, musicDelay: 2,
      radioPlaying: true, radioEnabled: enabled);
    expect(radio(), ScreensaverMode.radio);
    expect(radio(enabled: false), isNull);
    expect(radio(video: true), isNull);
    expect(radio(seconds: 119), isNull);
  });
  for (final size in [const Size(320, 568), const Size(844, 390), const Size(960, 540)]) {
    testWidgets('Radio ${size.width} : station sans titres puis métadonnées en direct', (tester) async {
      tester.view.devicePixelRatio = 1; tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize); addTearDown(tester.view.resetDevicePixelRatio);
      const station = RadioStation(id: 'fixture', name: 'Radio CinéVault', city: 'Montréal', freq: '96,9 FM');
      Widget view(RadioNow? now) => MaterialApp(theme: cvTheme(format: size.width >= 900 ? CvFormat.tv : CvFormat.phone),
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true,
          textScaler: const TextScaler.linear(1.3)), child: child!),
        home: Material(child: AmbientRadioView(station: station, now: now, phase: RadioPhase.playing)));
      await tester.pumpWidget(view(null));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('EN DIRECT'), findsOneWidget);
      expect(find.text('AMBIANCE RADIO'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(view(const RadioNow(id: 'fixture', title: 'Un très long titre de la radio qui passe en direct',
        artist: 'Artiste de la radio', program: 'Le grand programme du soir')));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Artiste de la radio'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final size in [const Size(390, 844), const Size(320, 568), const Size(844, 390),
    const Size(800, 1280), const Size(960, 540), const Size(1366, 768)]) {
    testWidgets('Veille musicale contenue ${size.width} × ${size.height}', (tester) async {
      tester.view.devicePixelRatio = 1; tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize); addTearDown(tester.view.resetDevicePixelRatio);
      final position = ValueNotifier(const Duration(seconds: 64));
      final key = GlobalKey();
      late final ui.Image art;
      await tester.runAsync(() async {
        // Pochette dessinée ici : le test ne dépend d'aucun fichier hors du dépôt.
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 600, 600), Paint()
          ..shader = ui.Gradient.linear(Offset.zero, const Offset(600, 600),
              const [Color(0xFF1B2A4A), Color(0xFFD97B4F)]));
        art = await recorder.endRecording().toImage(600, 600);
      });
      final cover = RawImage(image: art, fit: BoxFit.cover);
      final f = size.width >= 900 ? CvFormat.tv : size.width >= 600 ? CvFormat.tablet : CvFormat.phone;
      await tester.pumpWidget(MaterialApp(theme: cvTheme(format: f),
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(
          disableAnimations: true, textScaler: const TextScaler.linear(1.3)), child: child!),
        home: Material(child: RepaintBoundary(key: key, child: AmbientMusicView(
          track: {'id': 'test', 'title': size.width == 320 ? 'Un très long titre avec plusieurs artistes invités et une édition spéciale' : 'Starfall',
            'artist': 'ILLENIUM', 'album': 'ILLENIUM'},
          playing: true, position: position, duration: const Duration(minutes: 3, seconds: 42),
          next: const {'title': 'From the Ashes', 'artist': 'ILLENIUM · Skylar Grey'}, artwork: cover)))));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.text('EN ÉCOUTE'), findsOneWidget);
      expect(find.text('1:04'), findsOneWidget);
      position.value = const Duration(seconds: 65);
      await tester.pump();
      expect(find.text('1:05'), findsOneWidget);
      // Images de contrôle, seulement si le dossier des journaux existe.
      if ((size.width == 390 || size.width == 960) && Directory('../logs').existsSync()) {
        await tester.runAsync(() async {
          final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final picture = await boundary.toImage();
          final png = await picture.toByteData(format: ui.ImageByteFormat.png);
          await File('../logs/screensaver-music-${size.width.toInt()}.png').writeAsBytes(png!.buffer.asUint8List());
        });
      }
      await tester.pumpWidget(const SizedBox()); position.dispose();
    });
  }

  testWidgets('Veille globale : musique continue, premier OK absorbé, focus restauré', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({'cv_screensaver_music_delay_min': 1});
    final app = AppState();
    final mc = MusicController.instance;
    mc.track = {'id': 'fixture', 'title': 'Titre de vérification', 'artist': 'Banc audio'};
    mc.queue = [mc.track!]; mc.index = 0; mc.playing = true;
    final focus = FocusNode();
    var clicks = 0;
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app,
      child: MaterialApp(navigatorKey: appNavigatorKey, navigatorObservers: [screensaverObserver],
        theme: cvTheme(format: CvFormat.phone), builder: (_, child) => ScreensaverHost(child: child!),
        home: Scaffold(body: Center(child: ElevatedButton(focusNode: focus, autofocus: true,
          onPressed: () => clicks++, child: const Text('Bouton de la page')))))));
    await tester.pump(const Duration(milliseconds: 200));
    mediaCalls.clear();
    expect(ScreensaverHost.supported, true);
    expect(appNavigatorKey.currentState, isNotNull);
    ScreensaverHost.preview(tester.element(find.text('Bouton de la page')), music: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.byType(AmbientScreensaver), findsOneWidget);
    expect(mc.playing, true); expect(mc.track!['id'], 'fixture');
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'veille-ambiance');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.byType(AmbientScreensaver), findsNothing);
    expect(clicks, 0); expect(mc.playing, true); expect(focus.hasFocus, true);
    expect(mediaCalls.where((c) => ['play', 'resume', 'pause', 'stop', 'release', 'setSourceUrl'].contains(c)), isEmpty);
    // Toucher la veille ne transmet pas le même tap au bouton de la page.
    ScreensaverHost.preview(tester.element(find.text('Bouton de la page')), music: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tapAt(tester.getCenter(find.byType(AmbientScreensaver)));
    await tester.pump(const Duration(seconds: 1));
    expect(clicks, 0); expect(mc.playing, true);
    ScreensaverHost.preview(tester.element(find.text('Bouton de la page')), music: true);
    await tester.pump(); await tester.pump(const Duration(seconds: 1)); await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump(); await tester.pump(const Duration(seconds: 1)); await tester.pump();
    expect(find.byType(AmbientScreensaver), findsNothing);
    expect(find.text('Bouton de la page'), findsOneWidget);
    expect(mc.playing, true);
    // La même route conserve également l'antenne sans appeler le moteur audio.
    final rc = RadioController.instance;
    rc.station = const RadioStation(id: 'radio-test', name: 'Radio test'); rc.phase = RadioPhase.playing;
    ScreensaverHost.preview(tester.element(find.text('Bouton de la page')), radio: true);
    await tester.pump(); await tester.pump(const Duration(seconds: 1)); await tester.pump();
    expect(find.byType(AmbientRadioView), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump(); await tester.pump(const Duration(seconds: 1)); await tester.pump();
    expect(rc.phase, RadioPhase.playing);
    expect(clicks, 0);
    rc.station = null; rc.phase = RadioPhase.idle;
    await tester.pumpWidget(const SizedBox());
    mc.track = null; mc.queue = []; mc.index = -1; mc.playing = false;
    app.dispose(); focus.dispose(); debugDefaultTargetPlatformOverride = null;
  });
}
