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
import 'package:cinevault/src/widgets.dart';
import 'package:cinevault/src/design/cv_nav.dart';
import 'package:cinevault/src/design/cv_tv_navigation.dart';
import 'package:cinevault/src/design/cv_player_pause.dart';
import 'package:cinevault/src/screens/search_screen.dart';
import 'package:cinevault/src/screens/player_screen.dart';
import 'package:cinevault/src/screens/catalog_screen.dart';
import 'package:cinevault/src/screens/main_shell.dart';
import 'package:cinevault/src/screens/settings_screen.dart';
import '../tools/android_tv_preview.dart' show TvFixtureState;

class _SearchApi extends Api {
  final List<Movie> archived;
  _SearchApi({this.archived = const []}) : super('http://tv-fixture.invalid');
  @override
  Future<List<Movie>> missingMovies(String q) async => q == 'ab' ? archived : const [];
  @override
  Future<Map<String, dynamic>> musicSearch(String q) async => {'tracks': [], 'artists': []};
}

Widget tvApp(Widget body, {double textScale = 1}) => MaterialApp(
  theme: cvTheme(format: CvFormat.tv),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)), child: child!),
  home: Scaffold(body: body),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('cinevault/device'), (_) async => {'isTv': true, 'touchscreen': false, 'lowRam': false});
    await DeviceProfile.load();
    SharedPreferences.setMockInitialValues({});
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  });
  for (final width in [960.0, 1280.0]) {
    testWidgets('Navigation TV $width : focus stable, OK et descente sans débordement', (tester) async {
      tester.view.devicePixelRatio = 1; tester.view.physicalSize = Size(width, 540);
      addTearDown(tester.view.resetPhysicalSize);
      final nodes = List.generate(8, (i) => FocusNode(debugLabel: 'tv-$i'));
      var activated = -1, entered = 0;
      final ids = ['search', 'sec0', 'sec1', 'sec2', 'sec6', 'sec5', 'more', 'sec4'];
      final labels = ['Recherche', 'Accueil', 'Films', 'Séries', 'Ma liste', 'Musique', 'Plus', 'Profil'];
      await tester.pumpWidget(tvApp(Column(children: [
        CvTvNavigation(onEnterContent: () => entered++, entries: [
          for (var i = 0; i < ids.length; i++) CvRailEntry(id: ids[i],
            destination: CvNavDestination(icon: Icons.movie_outlined, label: labels[i]),
            selected: i == 1, focusNode: nodes[i], onSelect: () => activated = i),
        ]),
      ]), textScale: 1.2));
      nodes[1].requestFocus(); await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pumpAndSettle();
      expect(nodes[2].hasPrimaryFocus, isTrue);
      expect(activated, -1, reason: 'Le survol du menu ne doit pas changer de section');
      await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pump();
      expect(activated, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); await tester.pump();
      expect(entered, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      for (final node in nodes) { node.dispose(); }
    });
  }
  testWidgets('Télécommande : OK maintenu et Menu ne doublent pas les actions', (tester) async {
    var taps = 0, menus = 0;
    await tester.pumpWidget(tvApp(Center(child: CvFocusable(
      autofocus: true, onTap: () => taps++, onLongPress: () => menus++,
      child: const SizedBox(width: 180, height: 80, child: Text('Film')),
    ))));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select); await tester.pump();
    expect(menus, 1); expect(taps, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pump();
    expect(taps, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu); await tester.pump();
    expect(menus, 2);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Recherche TV réelle : clavier, déplacement et résultats sans écran tactile', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final app = AppState()..api = _SearchApi()..booting = false
      ..movies = [Movie.fromJson({'title': 'Narnia', 'file_path': 'fixture.mp4'})];
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider<AppState>.value(value: app),
      ChangeNotifierProvider(create: (_) => Downloads()),
    ], child: tvApp(const SearchScreen())));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('ab'), findsOneWidget);
    expect(find.textContaining('Aucun résultat'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); app.dispose();
  });
  testWidgets('Film disparu sur TV avec un catalogue vide', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final movie = Movie.fromJson({'title': 'Abîme', 'file_path': 'absent.mkv'});
    final app = AppState()..api = _SearchApi(archived: [movie])..booting = false;
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider<AppState>.value(value: app),
      ChangeNotifierProvider(create: (_) => Downloads()),
    ], child: tvApp(const SearchScreen())));
    await tester.pumpAndSettle();
    expect(find.text('Films disparus'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Films disparus'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is PosterCard && w.title == 'Abîme'), findsOneWidget);
    expect(app.movies, isEmpty);
    await tester.pumpWidget(const SizedBox());
    app.dispose();
  });
  testWidgets('Carte TV : Menu depuis son bouton enfant ouvre les actions de la carte', (tester) async {
    var parent = 0, child = 0, menus = 0;
    await tester.pumpWidget(tvApp(Center(child: CvFocusable(
      onTap: () => parent++, onLongPress: () => menus++,
      child: CvFocusable(autofocus: true, onTap: () => child++,
        child: const SizedBox(width: 200, height: 80, child: Text('Regarder'))),
    ))));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu); await tester.pump();
    expect(menus, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pump();
    expect(parent, 0); expect(child, 1);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('Pause TV : reprendre et déplacer la tête de lecture au D-pad', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final focus = FocusNode(); var resumed = 0, seek = -1;
    await tester.pumpWidget(tvApp(CvPlayerPause(title: 'Film de test', position: 40,
      duration: 120, resumeFocus: focus, onResume: () => resumed++, onSeek: (value) => seek = value)));
    focus.requestFocus(); await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pump();
    expect(resumed, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp); await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pump();
    expect(seek, greaterThan(40));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); focus.dispose();
  });
  for (final label in ['Passer le récap', 'Passer l’intro', 'Passer le générique']) {
    testWidgets('TV : $label reçoit OK sans débordement', (tester) async {
      tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
      addTearDown(tester.view.resetPhysicalSize);
      final focus = FocusNode(); var skips = 0;
      await tester.pumpWidget(tvApp(Builder(builder: (context) => Align(alignment: Alignment.bottomRight,
        child: SkipPill(m: PlayerMetrics.of(context), label: label, drain: .5,
          focusNode: focus, onTap: () => skips++))), textScale: 1.2));
      focus.requestFocus(); await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pump();
      expect(skips, 1); expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox()); focus.dispose();
    });
  }
  testWidgets('TV : épisode suivant, annuler le décompte et focus à la télécommande', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final next = FocusNode(), cancel = FocusNode(); var started = 0, cancelled = 0;
    await tester.pumpWidget(tvApp(Builder(builder: (context) => Align(alignment: Alignment.bottomRight,
      child: UpNextCard(m: PlayerMetrics.of(context), overline: 'À suivre',
        title: 'S2 · É12 · Un long titre d’épisode pour vérifier la lisibilité à la télévision',
        stillUrl: '', fill: .4, primaryLabel: 'Épisode suivant', secondaryLabel: 'Regarder le générique',
        primaryFocus: next, secondaryFocus: cancel, onPrimary: () => started++, onSecondary: () => cancelled++))), textScale: 1.2));
    next.requestFocus(); await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); await tester.pumpAndSettle();
    expect(cancel.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pump(); expect(cancelled, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp); await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pump(); expect(started, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); next.dispose(); cancel.dispose();
  });
  testWidgets('Catalogue TV : descendre depuis Reprendre atteint la rangée suivante', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final app = AppState()..api = _SearchApi()..booting = false
      ..movies = List.generate(24, (i) => Movie.fromJson({'title': 'Film TV $i',
        'file_path': 'film-$i.mp4', 'poster_path': '/qa-$i.jpg', 'genres': ['Aventure']}))
      ..inProgress = [InProgress.fromJson({'title': 'Reprise TV', 'type': 'movie',
        'file_path': 'film-0.mp4', 'position': 15, 'duration': 120})];
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider<AppState>.value(value: app), ChangeNotifierProvider(create: (_) => Downloads()),
    ], child: tvApp(const CatalogScreen(series: false))));
    await tester.pumpAndSettle();
    final semantics = find.byWidgetPredicate((w) => w is Semantics && (w.properties.label ?? '').startsWith('Reprise TV,'));
    final node = tester.widgetList<Focus>(find.descendant(of: semantics, matching: find.byType(Focus)))
      .map((w) => w.focusNode).whereType<FocusNode>().firstWhere((n) => n.canRequestFocus);
    node.requestFocus(); await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); await tester.pumpAndSettle();
    var label = '';
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((element) {
      if (element.widget is Semantics) { label = (element.widget as Semantics).properties.label ?? ''; return false; }
      return true;
    });
    expect(label, startsWith('Film TV'), reason: 'La flèche bas doit atteindre une carte, pas remonter aux filtres');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); app.dispose();
  });
  testWidgets('Menu TV : OK sur l’onglet actif entre immédiatement dans son contenu', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final app = TvFixtureState()..api = _SearchApi()..booting = false
      ..movies = List.generate(8, (i) => Movie.fromJson({'title': 'Film TV $i',
        'file_path': 'film-$i.mp4', 'poster_path': '/qa-$i.jpg', 'genres': ['Aventure']}));
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider<AppState>.value(value: app), ChangeNotifierProvider(create: (_) => Downloads()),
    ], child: tvApp(const MainShell())));
    await tester.pumpAndSettle();
    final films = tester.widgetList<Focus>(find.byType(Focus)).map((w) => w.focusNode)
      .whereType<FocusNode>().firstWhere((n) => n.debugLabel == 'rail-sec1');
    for (var i = 0; i < 2; i++) {
      films.requestFocus(); await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pumpAndSettle();
      expect(films.hasPrimaryFocus, isFalse, reason: 'OK doit entrer sans attendre le diaporama ou une donnée réseau');
      expect(FocusManager.instance.primaryFocus?.debugLabel, isNotNull);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); app.dispose();
  });
  testWidgets('Barre TV : gauche et droite restent sur la rangée de navigation', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final search = FocusNode(), home = FocusNode(), more = FocusNode(), below = FocusNode();
    var entered = 0;
    await tester.pumpWidget(tvApp(Stack(children: [
      Positioned(top: 30, right: 0, child: CvFocusable(focusNode: below, onTap: () {},
        child: const SizedBox(width: 25, height: 40))),
      Positioned(top: 0, left: 0, right: 0, child: CvTvNavigation(onEnterContent: () => entered++, entries: [
        CvRailEntry(id: 'search', destination: const CvNavDestination(icon: Icons.search, label: 'Recherche'), focusNode: search, onSelect: () {}),
        CvRailEntry(id: 'sec0', destination: const CvNavDestination(icon: Icons.home, label: 'Accueil'), focusNode: home, onSelect: () {}),
        CvRailEntry(id: 'more', destination: const CvNavDestination(icon: Icons.more_horiz, label: 'Plus'), focusNode: more, onSelect: () {}),
      ])),
    ])));
    more.requestFocus(); await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pump();
    expect(more.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); await tester.pump();
    expect(home.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); await tester.pump();
    expect(search.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); await tester.pump();
    expect(entered, 1);
    await tester.pumpWidget(const SizedBox());
    for (final node in [search, home, more, below]) { node.dispose(); }
  });
  testWidgets('Plus TV : Guide, Radio et Paramètres accessibles au D-pad, retour sur Plus', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final app = TvFixtureState()..api = _SearchApi()..booting = false;
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider<AppState>.value(value: app), ChangeNotifierProvider(create: (_) => Downloads()),
    ], child: tvApp(const MainShell())));
    await tester.pumpAndSettle();
    final more = tester.widgetList<Focus>(find.byType(Focus)).map((w) => w.focusNode)
      .whereType<FocusNode>().firstWhere((n) => n.debugLabel == 'rail-more');
    more.requestFocus(); await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pumpAndSettle();
    for (final label in ['Guide TV', 'Radio', 'Paramètres']) {
      expect(find.text(label), findsOneWidget);
    }
    String? selected() {
      String? label;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((element) {
        final widget = element.widget;
        if (widget is Semantics && widget.properties.label != null) {
          label = widget.properties.label;
          return false;
        }
        return true;
      });
      return label;
    }
    for (var step = 0; step < 30 && selected() != 'Paramètres'; step++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); await tester.pumpAndSettle();
    }
    expect(selected(), 'Paramètres');
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    await tester.binding.handlePopRoute(); await tester.pumpAndSettle();
    expect(more.hasPrimaryFocus, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); app.dispose();
  });
  testWidgets('Pause TV : le repérage garde le focus et OK valide sans reprendre', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final resume = FocusNode(), timeline = FocusNode(); var resumed = 0, steps = 0, commits = 0;
    await tester.pumpWidget(tvApp(CvPlayerPause(title: 'Épisode', position: 30, duration: 120,
      resumeFocus: resume, timelineFocus: timeline, onResume: () => resumed++, onSeek: (_) {},
      onTimelineKey: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.arrowRight) { steps++; return KeyEventResult.handled; }
        if (event.logicalKey == LogicalKeyboardKey.select) { commits++; return KeyEventResult.handled; }
        return KeyEventResult.ignored;
      })));
    resume.requestFocus(); await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp); await tester.pumpAndSettle();
    expect(timeline.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pump();
    expect(steps, 1); expect(commits, 1); expect(resumed, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); resume.dispose(); timeline.dispose();
  });
  testWidgets('TV : les sections cachées ne capturent aucune flèche et gardent leur état', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final app = TvFixtureState()..api = _SearchApi()..booting = false
      ..movies = List.generate(8, (i) => Movie.fromJson({'title': 'Film TV $i',
        'file_path': 'film-$i.mp4', 'poster_path': '/qa-$i.jpg', 'backdrop_path': '/qa-$i.jpg',
        'year': 2024, 'runtime': 2, 'vote_average': 7, 'genres': ['Aventure']}));
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider<AppState>.value(value: app), ChangeNotifierProvider(create: (_) => Downloads()),
    ], child: tvApp(const MainShell())));
    await tester.pumpAndSettle();
    FocusNode node(String label) => tester.widgetList<Focus>(find.byType(Focus)).map((w) => w.focusNode)
      .whereType<FocusNode>().firstWhere((n) => n.debugLabel == label);
    final home = node('home-billboard-play'); expect(home.canRequestFocus, isTrue);
    node('rail-sec1').requestFocus(); await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pumpAndSettle();
    expect(home.canRequestFocus, isFalse);
    final film = node('catalog-billboard-play'); expect(film.canRequestFocus, isTrue);
    node('rail-sec0').requestFocus(); await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pumpAndSettle();
    expect(home.canRequestFocus, isTrue); expect(film.canRequestFocus, isFalse);
    expect(node('home-billboard-play'), same(home)); expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); app.dispose();
  });
  testWidgets('Catalogue TV : le tri focalisé reste sous la navigation transparente', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final app = TvFixtureState()..api = _SearchApi()..booting = false
      ..movies = List.generate(20, (i) => Movie.fromJson({'title': 'Film TV $i', 'file_path': 'film-$i.mp4',
        'poster_path': '/qa-$i.jpg', 'genres': ['Aventure']}));
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider<AppState>.value(value: app), ChangeNotifierProvider(create: (_) => Downloads()),
    ], child: tvApp(const MainShell())));
    await tester.pumpAndSettle();
    final films = tester.widgetList<Focus>(find.byType(Focus)).map((w) => w.focusNode)
      .whereType<FocusNode>().firstWhere((n) => n.debugLabel == 'rail-sec1');
    films.requestFocus(); await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pumpAndSettle();
    final sort = find.byWidgetPredicate((w) => w is Semantics && (w.properties.label ?? '').startsWith('Trier :'));
    final node = tester.widgetList<Focus>(find.descendant(of: sort, matching: find.byType(Focus)))
      .map((w) => w.focusNode).whereType<FocusNode>().firstWhere((n) => n.canRequestFocus);
    final position = Scrollable.of(node.context!, axis: Axis.vertical).position;
    position.jumpTo(350); await tester.pump();
    node.requestFocus(); await tester.pumpAndSettle();
    expect(node.hasPrimaryFocus, isTrue);
    expect(node.rect.top, greaterThanOrEqualTo(CvTvNavigation.height + CvSpace.s2 - 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); app.dispose();
  });
}
