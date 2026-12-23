import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cinevault/main.dart' show routeObserver;
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/design/cv_detail.dart';
import 'package:cinevault/src/design/cv_tv_detail_preview.dart';
import 'package:cinevault/src/responsive.dart' show DeviceProfile;
import 'package:cinevault/src/video_caps.dart';
import 'package:cinevault/src/widgets.dart' show CvFocusable;

class _PreviewApi extends Api {
  _PreviewApi() : super('http://fixture.invalid');
  final calls = <String>[];
  Completer<List<String>>? pending;
  @override
  Future<List<String>> trailerKeys(int id, String type, String title) async {
    calls.add('$id/$type/$title'); return pending == null ? [] : pending!.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('cinevault/device'), (call) async => call.method == 'videoCaps'
        ? {'hevc': {'hw': true, 'uhd': true, 'main10': true}, 'displayW': 3840, 'displayH': 2160}
        : {'isTv': true, 'touchscreen': false});
    await DeviceProfile.load();
  });

  Widget preview(_PreviewApi api, {bool visible = true, String kind = 'movie'}) => MaterialApp(
    navigatorObservers: [routeObserver], home: Scaffold(body: CvTvDetailPreview(
      api: api, tmdbId: 42, kind: kind, title: 'Fiche fictive', visible: visible)));

  for (final kind in ['movie', 'tv']) {
    testWidgets('Aperçu $kind : attendre 6 secondes, une seule recherche', (tester) async {
      final api = _PreviewApi();
      await tester.pumpWidget(preview(api, kind: kind));
      await tester.pump(const Duration(seconds: 5)); expect(api.calls, isEmpty);
      await tester.pump(const Duration(seconds: 1)); await tester.pump();
      expect(api.calls, ['42/$kind/Fiche fictive']);
      await tester.pump(const Duration(seconds: 20)); expect(api.calls.length, 1);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('Aperçu : quitter avant le délai ne lance aucune recherche', (tester) async {
    final api = _PreviewApi();
    await tester.pumpWidget(preview(api)); await tester.pump(const Duration(seconds: 4));
    await tester.pumpWidget(const SizedBox()); await tester.pump(const Duration(seconds: 20));
    expect(api.calls, isEmpty); expect(tester.takeException(), isNull);
  });
  testWidgets('Aperçu : héros réduit annule le délai', (tester) async {
    final api = _PreviewApi();
    await tester.pumpWidget(preview(api)); await tester.pump(const Duration(seconds: 4));
    await tester.pumpWidget(preview(api, visible: false));
    await tester.pump(const Duration(seconds: 10)); expect(api.calls, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Aperçu : préférence désactivée ne sollicite pas le serveur', (tester) async {
    SharedPreferences.setMockInitialValues({'cv_tv_trailer_autoplay': false});
    final api = _PreviewApi(); await tester.pumpWidget(preview(api));
    await tester.pump(const Duration(seconds: 8)); await tester.pump();
    expect(api.calls, isEmpty); await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Aperçu : réponse tardive après sortie ignorée sans erreur', (tester) async {
    final api = _PreviewApi()..pending = Completer<List<String>>();
    await tester.pumpWidget(preview(api)); await tester.pump(const Duration(seconds: 6));
    await tester.pump(); await tester.pumpWidget(const SizedBox());
    api.pending!.complete(['cvQaVideo01']); await tester.pump();
    expect(tester.takeException(), isNull);
  });
  testWidgets('Synopsis TV : texte entier sans ellipse ni bouton Plus', (tester) async {
    final text = List.filled(40, 'Toute la description est disponible.').join(' ');
    await tester.pumpWidget(MaterialApp(theme: cvTheme(format: CvFormat.tv), home: Scaffold(
      body: SingleChildScrollView(child: SizedBox(width: 420, child: SynopsisBlock(text: text, lines: 3))))));
    final widget = tester.widget<Text>(find.text(text));
    expect(widget.maxLines, isNull); expect(widget.overflow, isNot(TextOverflow.ellipsis));
    expect(find.text('Plus'), findsNothing); expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  test('APK UHD : même définition source pour stream, HLS et les paliers explicites', () async {
    await VideoCaps.load();
    final api = Api('http://fixture.invalid');
    expect(Uri.parse(api.streamUrl('film.mkv')).queryParameters['quality'], 'original');
    expect(Uri.parse(api.hlsUrl('film.mkv')).queryParameters['quality'], 'original');
    expect(Uri.parse(api.streamUrl('film.mkv', quality: '720p')).queryParameters['quality'], '720p');
    expect(VideoCaps.playbackQuality('native', compat: true), 'native');
    expect(VideoCaps.playbackQuality('1080p'), '1080p');
    expect(Uri.parse(api.streamUrl('film.mkv', compat: true)).queryParameters['hevc'], isNull);
  });
  testWidgets('Synopsis long de la fiche : toute la fin défile au D-pad puis remonte', (tester) async {
    tester.view.physicalSize = const Size(960,540); tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    final text = '${List.filled(60, "Une histoire suffisamment longue pour dépasser la zone initiale.").join(" ")} FIN DU SYNOPSIS';
    await tester.pumpWidget(MaterialApp(theme: cvTheme(format: CvFormat.tv), home: DetailScaffold(
      cinematic: true, title: 'Film', imageUrl: '', heroContent: CvFocusable(
        autofocus: true, onTap: () {}, child: const Text('Lecture')),
      heroAside: SynopsisBlock(text: text), slivers: const [])));
    await tester.pumpAndSettle();
    final semantic = find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Synopsis complet');
    final node = tester.widgetList<Focus>(find.descendant(of: semantic, matching: find.byType(Focus)))
      .map((w) => w.focusNode).whereType<FocusNode>().firstWhere((n) => n.canRequestFocus);
    node.requestFocus(); await tester.pumpAndSettle();
    final scroll = tester.widget<SingleChildScrollView>(find.descendant(of: semantic,
      matching: find.byType(SingleChildScrollView))).controller!;
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    for (var i=0;i<50;i++) { await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); await tester.pumpAndSettle(); }
    expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, .1));
    for (var i=0;i<50;i++) { await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp); await tester.pumpAndSettle(); }
    expect(scroll.offset, 0); expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
