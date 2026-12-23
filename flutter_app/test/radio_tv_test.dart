import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/design/cv_sections.dart';
import 'package:cinevault/src/radio.dart';
import 'package:cinevault/src/responsive.dart';
import 'package:cinevault/src/screens/radio_fullscreen.dart';
import 'package:cinevault/src/screens/radio_screen.dart';

final stations = List.generate(48, (i) => RadioStation(id: 'qa-$i', name: 'Radio ${i + 1}',
  region: i < 40 ? 'montreal' : 'france', city: 'Montréal', genre: 'pop', stream: 'https://fixture.invalid/audio'));
final catalog = RadioCatalog(stations: stations,
  regions: const [RadioFacet('montreal', 'Montréal', 40), RadioFacet('france', 'France', 8)],
  genres: const [RadioFacet('pop', 'Pop', 48)]);
class RadioTestApi extends Api {
  RadioTestApi() : super('http://radio-fixture.invalid');
  @override Future<RadioCatalog?> radioStations() async => catalog;
  @override Future<List<String>?> radioPins() async => [];
  @override Future<List<RadioHistoryItem>?> radioHistory(String id) async => const [RadioHistoryItem(title: 'Un titre déjà joué', artist: 'Artiste')];
  @override String radioLogoUrl(RadioStation s) => '';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('cinevault/device'), (_) async => {'isTv': true, 'touchscreen': false});
    messenger.setMockMethodCallHandler(const MethodChannel('xyz.luan/audioplayers'), (call) async {
      final id = call.arguments?['playerId'];
      if (id != null) messenger.setMockMethodCallHandler(MethodChannel('xyz.luan/audioplayers/events/$id'), (_) async => null);
      return null;
    });
    for (final channel in ['xyz.luan/audioplayers.global','xyz.luan/audioplayers.global/events','cinevault/radio']) {
      messenger.setMockMethodCallHandler(MethodChannel(channel), (_) async => null);
    }
    await DeviceProfile.load();
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final rc = RadioController.instance;
    rc.attach(RadioTestApi()); rc.catalogN.value = catalog;
    rc.station = stations.first; rc.phase = RadioPhase.paused;
    rc.now = const RadioNow(id: 'qa-0', title: 'Un grand titre de musique', artist: 'Artiste', artwork: 'https://fixture.invalid/cover.png');
  });
  Widget app(Widget body, {CvFormat format = CvFormat.tv}) => ChangeNotifierProvider(
    create: (_) => AppState()..api = RadioTestApi()..booting = false,
    child: MaterialApp(theme: cvTheme(format: format), home: body));
  Future<void> key(WidgetTester tester, LogicalKeyboardKey value) async {
    await tester.sendKeyEvent(value); await tester.pump(const Duration(milliseconds: 220));
  }
  String focus() => FocusManager.instance.primaryFocus?.debugLabel ?? '';

  for (final size in [const Size(960, 540), const Size(1280, 720)]) {
    testWidgets('Radio TV $size : plein écran net, commandes visibles et parcours D-pad', (tester) async {
      tester.view.devicePixelRatio = 1; tester.view.physicalSize = size; addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(app(const RadioFullscreen())); await tester.pump(const Duration(milliseconds: 300));
      expect(focus(), 'radio-plein-ecran-lecture');
      final backgrounds = tester.widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage));
      expect(backgrounds.any((image) => (image.memCacheWidth ?? 0) >= 960), isTrue);
      for (final label in ['Déjà joué', 'Autres radios', 'Toutes les radios', 'Minuterie']) {
        final rect = tester.getRect(find.text(label));
        expect(rect.top, greaterThanOrEqualTo(0)); expect(rect.bottom, lessThan(size.height));
      }
      await key(tester, LogicalKeyboardKey.arrowRight); expect(focus(), 'radio-tv-next');
      await key(tester, LogicalKeyboardKey.arrowLeft); expect(focus(), 'radio-plein-ecran-lecture');
      await key(tester, LogicalKeyboardKey.arrowDown); expect(focus(), 'radio-tv-pin');
      await key(tester, LogicalKeyboardKey.arrowRight); expect(focus(), 'radio-tv-timer');
      await key(tester, LogicalKeyboardKey.select); expect(find.text('Minuterie de sommeil'), findsWidgets);
      await tester.binding.handlePopRoute(); await tester.pump(const Duration(milliseconds: 350));
      await key(tester, LogicalKeyboardKey.arrowDown); expect(focus(), 'radio-tv-stations');
      await key(tester, LogicalKeyboardKey.select); await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Radio 2'), findsOneWidget);
      await tester.binding.handlePopRoute(); await tester.pump(const Duration(milliseconds: 400));
      expect(focus(), 'radio-tv-stations');
      await key(tester, LogicalKeyboardKey.arrowUp); await key(tester, LogicalKeyboardKey.arrowUp);
      expect(focus(), 'radio-plein-ecran-lecture');
      await key(tester, LogicalKeyboardKey.arrowUp); expect(focus(), 'radio-tv-music');
      await key(tester, LogicalKeyboardKey.arrowUp); expect(focus(), 'radio-tv-close');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox()); await tester.pump();
    });
  }
  testWidgets('Radio TV : recherche, région, genre et grille entière au D-pad', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540); addTearDown(tester.view.resetPhysicalSize);
    RadioController.instance.station = null;
    await tester.pumpWidget(app(const RadioScreen())); await tester.pump(const Duration(milliseconds: 400));
    expect(focus(), 'radio-tv-search');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(tester.binding.hasScheduledFrame, isTrue, reason: 'Le D-pad doit réveiller une grille immobile sur la vraie TV');
    await tester.pump(const Duration(milliseconds: 220)); expect(focus(), 'radio-tv-station-qa-0');
    await key(tester, LogicalKeyboardKey.arrowRight); expect(focus(), 'radio-tv-station-qa-1');
    for (var i = 0; i < 11; i++) { await key(tester, LogicalKeyboardKey.arrowDown); }
    expect(focus(), 'radio-tv-station-qa-39');
    for (var i = 0; i < 12; i++) { await key(tester, LogicalKeyboardKey.arrowUp); }
    expect(focus(), 'radio-tv-search');
    await key(tester, LogicalKeyboardKey.arrowRight); await key(tester, LogicalKeyboardKey.select);
    expect(find.text('France'), findsWidgets); await tester.binding.handlePopRoute(); await tester.pump(const Duration(milliseconds: 400));
    await key(tester, LogicalKeyboardKey.arrowLeft); await key(tester, LogicalKeyboardKey.select);
    expect(find.text('Rechercher une radio'), findsWidgets);
    await key(tester, LogicalKeyboardKey.select); await key(tester, LogicalKeyboardKey.arrowRight); await key(tester, LogicalKeyboardKey.select);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); await tester.pump();
  });
  testWidgets('Radio téléphone : fond ambiance et commandes tactiles conservés', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(390, 844); addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(app(const RadioFullscreen(), format: CvFormat.phone)); await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage)).any((image) => image.memCacheWidth == 24), isTrue);
    expect(find.byKey(const ValueKey('radio-tv-search')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); await tester.pump();
  });
}
