// Parcours télécommande de bout en bout sur la vraie coque TV (données fictives) :
// à chaque touche, le focus doit exister, rester à l'écran, ne pas passer sous la
// barre du haut, et ↓/↑ doivent changer de rangée dans le bon sens.
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/downloads.dart';
import 'package:cinevault/src/models.dart';
import 'package:cinevault/src/theme.dart';
import 'package:cinevault/src/responsive.dart' show DeviceProfile;
import 'package:cinevault/src/design/cv_tv_navigation.dart';
import 'package:cinevault/src/design/cv_tv_focus.dart';
import 'package:cinevault/src/screens/main_shell.dart';
import '../tools/android_tv_preview.dart' show TvFixtureState;

class _Api extends Api {
  _Api() : super('http://tv-fixture.invalid');
  @override
  Future<List<Movie>> missingMovies(String q) async => const [];
  @override
  Future<Map<String, dynamic>> movieDetail(String filePath) async => {
        'title': 'Film fiche', 'file_path': filePath, 'year': 2020, 'runtime': 100, 'tmdb_id': 0,
        'overview': 'Synopsis fictif pour la navigation à la télécommande.', 'genres': ['Action'],
        'poster_path': '/p.jpg', 'backdrop_path': '/b.jpg', 'vote_average': 7.1,
      };
  @override
  Future<Map<String, dynamic>> seriesDetailJson(String showKey) async => {
        'name': 'Série fiche', 'overview': 'Synopsis fictif.', 'seasons': [1, 2],
        'episodes': [
          for (var s = 1; s <= 2; s++)
            for (var n = 1; n <= 8; n++)
              {'file_path': 'ep-$s-$n.mp4', 'season_number': s, 'episode_number': n,
               'title': 'Épisode $n', 'overview': 'Résumé $n', 'runtime': 42},
        ],
        'next_up': {'file_path': 'ep-1-2.mp4', 'season': 1, 'episode': 2},
      };
  @override
  Future<Map<String, dynamic>> seriesMissing(String showKey) async => {};
}

String _label(FocusNode? n) {
  if (n == null) return '<aucun>';
  var label = n.debugLabel ?? '';
  n.context?.visitAncestorElements((e) {
    final w = e.widget;
    if (w is Semantics && w.properties.label != null) {
      label = '${label.isEmpty ? '' : '$label / '}${w.properties.label}';
      return false;
    }
    return true;
  });
  return label;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    if (!const bool.fromEnvironment('CV_SHOTS')) return;
    for (final family in ['Inter', 'InterDisplay']) {
      await (FontLoader(family)..addFont(File('C:/Windows/Fonts/segoeui.ttf').readAsBytes().then(ByteData.sublistView))).load();
    }
    await (FontLoader('MaterialIcons')..addFont(File('C:/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf')
        .readAsBytes().then(ByteData.sublistView))).load();
  });
  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('cinevault/device'), (_) async => {'isTv': true, 'touchscreen': false, 'lowRam': false});
    await DeviceProfile.load();
    SharedPreferences.setMockInitialValues({});
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  });

  for (final section in ['rail-sec0', 'rail-sec1', 'rail-sec2', 'fiche-sec1', 'fiche-sec2']) {
    testWidgets('Parcours D-pad complet : $section', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 540);
      addTearDown(tester.view.resetPhysicalSize);
      final app = TvFixtureState()
        ..api = _Api()
        ..booting = false
        ..movies = List.generate(40, (i) => Movie.fromJson({
              'title': 'Film $i', 'file_path': 'f-$i.mp4', 'year': 2000 + i % 25, 'runtime': 100,
              'poster_path': '/p$i.jpg', 'backdrop_path': '/b$i.jpg', 'tmdb_id': 1000 + i,
              'genres': [['Action', 'Drame', 'Comédie', 'Aventure'][i % 4]], 'vote_average': 6 + (i % 4),
              'added_at': '2026-11-${(i % 28 + 1).toString().padLeft(2, '0')}T12:00:00',
            }))
        ..series = List.generate(12, (i) => Series.fromJson({
              'show_key': 's::$i', 'name': 'Série $i', 'title': 'Série $i', 'year': 2020, 'episodes_count': 3,
              'poster_path': '/sp$i.jpg', 'backdrop_path': '/sb$i.jpg', 'genres': ['Drame'],
            }))
        ..inProgress = [
          for (var i = 0; i < 5; i++)
            InProgress.fromJson({'type': 'movie', 'title': 'Film $i', 'file_path': 'f-$i.mp4',
              'position': 600, 'duration': 6000, 'poster_path': '/p$i.jpg', 'backdrop_path': '/b$i.jpg', 'pct': 10}),
        ];
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: app),
          ChangeNotifierProvider(create: (_) => Downloads()),
        ],
        child: MaterialApp(theme: cvTheme(format: CvFormat.tv),
            builder: (_, child) => CvTvFocusActions(enabled: true, child: child!), home: const MainShell()),
      ));
      await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 20));
      final log = StringBuffer();
      final problems = <String>[];
      FocusNode node(String label) => tester.widgetList<Focus>(find.byType(Focus))
          .map((w) => w.focusNode).whereType<FocusNode>().firstWhere((n) => n.debugLabel == label);
      final fiche = section.startsWith('fiche-');
      node(fiche ? section.replaceFirst('fiche-', 'rail-') : section).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle(const Duration(milliseconds: 50), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));

      Future<void> press(LogicalKeyboardKey k, String name) async {
        final before = FocusManager.instance.primaryFocus;
        await tester.sendKeyEvent(k);
        await tester.pumpAndSettle(const Duration(milliseconds: 50), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
        // Les deux rectangles mesurés APRÈS le défilement (même repère).
        final rb = before?.context != null ? before!.rect : Rect.zero;
        final after = FocusManager.instance.primaryFocus;
        final ra = after?.context != null ? after!.rect : Rect.zero;
        final inNav = after?.debugLabel?.startsWith('rail-') ?? false;
        final line = '$name  ${_label(before)} → ${_label(after)}  '
            '[${ra.left.toStringAsFixed(0)},${ra.top.toStringAsFixed(0)} ${ra.width.toStringAsFixed(0)}x${ra.height.toStringAsFixed(0)}]';
        log.writeln(line);
        if (after == null || after.context == null || after is FocusScopeNode) problems.add('FOCUS PERDU: $line');
        if (ra.bottom > 540 + 1 || ra.top < -1 || ra.right > 960 + 40 || ra.left < -40) problems.add('HORS ÉCRAN: $line');
        if (!inNav && ra.top < CvTvNavigation.height - 4 && ra.height > 0) problems.add('SOUS LA BARRE: $line');
        if (before != null && after != null && before != after && !inNav) {
          if (k == LogicalKeyboardKey.arrowDown && ra.center.dy < rb.center.dy - 2) problems.add('↓ REMONTE: $line');
          if (k == LogicalKeyboardKey.arrowUp && ra.center.dy > rb.center.dy + 2 && !(before.debugLabel?.startsWith('rail-') ?? false)) {
            problems.add('↑ DESCEND: $line');
          }
          if ((k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) && (ra.center.dy - rb.center.dy).abs() > 30) {
            problems.add('←→ CHANGE DE RANGÉE: $line');
          }
        }
        expect(tester.takeException(), isNull, reason: line);
      }

      if (fiche) {
        // Descendre jusqu'à une affiche, l'ouvrir, parcourir la fiche, revenir.
        for (var i = 0; i < 8; i++) {
          await press(LogicalKeyboardKey.arrowDown, '↓');
          final l = _label(FocusManager.instance.primaryFocus);
          if ((l.contains('Film ') || l.contains('Série ')) && !l.contains('Reste')) break;
        }
        final card = FocusManager.instance.primaryFocus;
        log.writeln('OUVRE ${_label(card)}');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle(const Duration(milliseconds: 50), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
        log.writeln('FICHE → ${_label(FocusManager.instance.primaryFocus)}');
        if (FocusManager.instance.primaryFocus is FocusScopeNode) problems.add('FICHE SANS FOCUS');
        if (const bool.fromEnvironment('CV_SHOTS')) {
          await expectLater(find.byType(MaterialApp), matchesGoldenFile('../build/tv_walk/$section-0.png'));
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle(const Duration(milliseconds: 50), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
          await expectLater(find.byType(MaterialApp), matchesGoldenFile('../build/tv_walk/$section-1.png'));
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await tester.pumpAndSettle(const Duration(milliseconds: 50), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
        }
        for (var i = 0; i < 4; i++) { await press(LogicalKeyboardKey.arrowRight, '→'); }
        for (var i = 0; i < 8; i++) { await press(LogicalKeyboardKey.arrowDown, '↓'); }
        for (var i = 0; i < 3; i++) { await press(LogicalKeyboardKey.arrowRight, '→'); }
        for (var i = 0; i < 10; i++) { await press(LogicalKeyboardKey.arrowUp, '↑'); }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle(const Duration(milliseconds: 50), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
        log.writeln('RETOUR FICHE → ${_label(FocusManager.instance.primaryFocus)}');
        if (FocusManager.instance.primaryFocus != card) problems.add('RETOUR : focus pas rendu à la carte (${_label(FocusManager.instance.primaryFocus)})');
      }
      if (!fiche && const bool.fromEnvironment('CV_SHOTS')) {
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('../build/tv_walk/$section-0.png'));
      }
      for (var i = 0; i < (fiche ? 0 : 4); i++) { await press(LogicalKeyboardKey.arrowRight, '→'); }
      for (var i = 0; i < (fiche ? 0 : 14); i++) {
        await press(LogicalKeyboardKey.arrowDown, '↓');
        if (i % 3 == 1) {
          for (var j = 0; j < 3; j++) { await press(LogicalKeyboardKey.arrowRight, '→'); }
        }
        if (i == 2 && const bool.fromEnvironment('CV_SHOTS')) {
          await expectLater(find.byType(MaterialApp), matchesGoldenFile('../build/tv_walk/$section-1.png'));
        }
      }
      for (var i = 0; i < (fiche ? 0 : 18); i++) { await press(LogicalKeyboardKey.arrowUp, '↑'); }
      await press(LogicalKeyboardKey.arrowDown, '↓');
      await press(LogicalKeyboardKey.arrowDown, '↓');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle(const Duration(milliseconds: 50), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
      log.writeln('RETOUR → ${_label(FocusManager.instance.primaryFocus)}');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle(const Duration(milliseconds: 50), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
      log.writeln('RETOUR → ${_label(FocusManager.instance.primaryFocus)}');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle(const Duration(milliseconds: 50), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
      log.writeln('RETOUR → ${_label(FocusManager.instance.primaryFocus)}');
      final out = Directory('build/tv_walk')..createSync(recursive: true);
      File('${out.path}/$section.txt').writeAsStringSync('${problems.join('\n')}\n----\n$log');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 2)); // minuteries différées des fiches
      app.dispose();
      expect(problems, isEmpty, reason: problems.join('\n'));
    });
  }
}
