// Captures d'écran EN ANGLAIS de l'appli (page GitHub), avec les VRAIES données du
// serveur de TEST (jamais le vrai serveur 5174) :
//   1. lancer C:\cvdl\testserver.py (127.0.0.1:5199, jeton de test UITEST_ADMIN_TOKEN) ;
//   2. flutter test test/screenshots_en_test.dart --dart-define=CV_SHOTS=true
// Sorties : CV_SHOTS_DIR (ou ../logs/captures-en)/app-*.png. Sauté dans les tests normaux.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cinevault/main.dart' show CineVaultApp, appNavigatorKey;
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/downloads.dart';
import 'package:cinevault/src/i18n.dart';
import 'package:cinevault/src/responsive.dart' show DeviceProfile;
import 'package:cinevault/src/screens/live_tv_guide_screen.dart';
import 'package:cinevault/src/screens/settings_screen.dart';

const bool _shots = bool.fromEnvironment('CV_SHOTS');
const String _server = String.fromEnvironment('CV_SHOTS_SERVER', defaultValue: 'http://127.0.0.1:5199');
const String _token = String.fromEnvironment('CV_SHOTS_TOKEN', defaultValue: 'UITEST_ADMIN_TOKEN');
const String _outDir = String.fromEnvironment('CV_SHOTS_DIR', defaultValue: '../logs/captures-en');

/// Images réelles (via le serveur de test), en mémoire : pas de sqflite ni path_provider.
final CacheManager _shotImages = CacheManager(Config(
  'cv_shots',
  repo: JsonCacheInfoRepository.withFile(File('${Directory.systemTemp.path}/cv_shots_cache.json')),
  fileSystem: MemoryCacheSystem(),
  fileService: HttpFileService(),
));

Future<void> _loadFonts() async {
  Future<ByteData> f(String name) => File('C:/Windows/Fonts/$name').readAsBytes().then(ByteData.sublistView);
  for (final family in ['Inter', 'InterDisplay', 'Roboto', 'serif']) {
    final l = FontLoader(family);
    for (final n in ['segoeuil.ttf', 'segoeui.ttf', 'seguisb.ttf', 'segoeuib.ttf', 'seguibl.ttf']) {
      l.addFont(f(n));
    }
    await l.load();
  }
  await (FontLoader('MaterialIcons')
        ..addFont(File('C:/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf')
            .readAsBytes().then(ByteData.sublistView)))
      .load();
}

/// Laisse le réseau réel avancer (runAsync) tout en faisant tourner les images.
Future<void> _settle(WidgetTester tester, {int rounds = 20}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _shot(WidgetTester tester, GlobalKey key, String name, double dpr) async {
  await tester.runAsync(() async {
    final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: dpr);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir)..createSync(recursive: true);
    await File('${dir.path}/app-$name.png').writeAsBytes(png!.buffer.asUint8List());
  });
}

void _mockPlatform({required bool tv}) {
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockMethodCallHandler(const MethodChannel('cinevault/device'),
      (_) async => {'isTv': tv, 'touchscreen': !tv, 'lowRam': false});
  for (final ch in ['cinevault/invitations', 'cinevault/local_music', 'cinevault/network-release',
    'cinevault/remote-notices', 'cinevault/pip', 'cinevault/radio',
    'cinevault/tv-home', 'plugins.flutter.io/path_provider', 'home_widget',
    'dev.fluttercommunity.plus/wakelock_plus']) {
    m.setMockMethodCallHandler(MethodChannel(ch), (call) async {
      if (call.method.toLowerCase().contains('directory') || call.method.toLowerCase().contains('path')) {
        return Directory.systemTemp.path;
      }
      return null;
    });
  }
}

Future<AppState> _app(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({
    'local_url': _server, 'public_url': _server, 'token': _token, 'cv_lang': 'en',
    'cv_onboarding_done': true,
  });
  final app = AppState();
  await tester.runAsync(() async {
    await app.init();
    for (var i = 0; i < 40 && (app.movies.isEmpty || app.loadingCatalog); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  });
  return app;
}

Widget _root(AppState app, GlobalKey key) => RepaintBoundary(
      key: key,
      child: MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: app),
          ChangeNotifierProvider(create: (_) => Downloads()),
        ],
        child: const CineVaultApp(),
      ),
    );

Future<void> _tapText(WidgetTester tester, String french) async {
  final f = find.text(tr(french));
  if (f.evaluate().isEmpty) return;
  await tester.tap(f.first, warnIfMissed: false);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    if (!_shots) return;
    HttpOverrides.global = null; // vrai réseau (serveur de test) pour ces captures seulement
    CachedNetworkImageProvider.defaultCacheManager = _shotImages;
    await _loadFonts();
  });

  setUp(() {
    final prev = FlutterError.onError;
    FlutterError.onError = (d) {
      final s = d.exceptionAsString();
      if (s.contains('MissingPluginException') || s.contains('overflowed') ||
          s.contains('HttpException') || s.contains('SocketException')) {
        return;
      }
      prev?.call(d);
    };
    addTearDown(() => FlutterError.onError = prev);
    CvLang.debugSet('en');
    addTearDown(() => CvLang.debugSet('fr'));
  });

  testWidgets('Téléphone : accueil, films, musique, guide TV, réglages', (tester) async {
    _mockPlatform(tv: false);
    await DeviceProfile.load();
    tester.view.devicePixelRatio = 2.625;
    tester.view.physicalSize = const Size(1080, 2400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final key = GlobalKey();
    final app = await _app(tester);
    await tester.pumpWidget(_root(app, key));
    await _settle(tester, rounds: 30);
    await _shot(tester, key, 'phone-home', 1);

    await _tapText(tester, 'Films');
    await _settle(tester);
    await _shot(tester, key, 'phone-movies', 1);

    await _tapText(tester, 'Musique');
    await _settle(tester, rounds: 30);
    await _shot(tester, key, 'phone-music', 1);

    appNavigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => LiveTvGuideScreen(channels: const [], favorites: const {})));
    await _settle(tester, rounds: 30);
    await _shot(tester, key, 'phone-tv-guide', 1);
    appNavigatorKey.currentState!.pop();
    await _settle(tester, rounds: 4);

    appNavigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
    await _settle(tester, rounds: 8);
    await _shot(tester, key, 'phone-settings', 1);

    await tester.pumpWidget(const SizedBox());
    await _settle(tester, rounds: 2);
  }, skip: !_shots, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('Android TV : accueil, films, guide TV', (tester) async {
    _mockPlatform(tv: true);
    await DeviceProfile.load();
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final key = GlobalKey();
    final app = await _app(tester);
    await tester.pumpWidget(_root(app, key));
    await _settle(tester, rounds: 30);
    await _shot(tester, key, 'tv-home', 1);

    await _tapText(tester, 'Films');
    await _settle(tester);
    await _shot(tester, key, 'tv-movies', 1);

    appNavigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => LiveTvGuideScreen(channels: const [], favorites: const {})));
    await _settle(tester, rounds: 30);
    await _shot(tester, key, 'tv-guide', 1);

    await tester.pumpWidget(const SizedBox());
    await _settle(tester, rounds: 2);
  }, skip: !_shots, timeout: const Timeout(Duration(minutes: 5)));
}
