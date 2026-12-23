import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/design/cv_cards.dart';
import 'package:cinevault/src/design/cv_detail.dart';
import 'package:cinevault/src/design/cv_media_title.dart';
import 'package:cinevault/src/design/cv_player_pause.dart';
import 'package:cinevault/src/models.dart';

class _LogoApi extends Api {
  _LogoApi() : super('http://cinema.test');
  final batches = <List<String>>[];
  Completer<Map<String, String>>? response;
  @override
  Future<Map<String, String>> titleLogos(Iterable<String> keys) async {
    batches.add(keys.toList());
    return response == null ? {for (final key in keys) key: '/$key.png'} : response!.future;
  }
}

Widget _app(Widget child, {CvFormat format = CvFormat.phone, double textScale = 1}) => MaterialApp(
  theme: ThemeData.dark().copyWith(extensions: [CvTokens(format: format)]),
  builder: (context, content) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)), child: content!),
  home: Scaffold(body: child),
);

void main() {
  testWidgets('Logos : un lot, doublons partagés même pendant la requête, films et séries distincts', (tester) async {
    final api = _LogoApi()..response = Completer();
    final store = CvTitleLogoStore.of(api);
    final a = store.resolve('movie:411'), b = store.resolve('tv:411'), c = store.resolve('movie:411');
    await tester.pump(CvCinema.logoBatchDelay);
    final d = store.resolve('movie:411');
    expect(api.batches, [['movie:411', 'tv:411']]);
    api.response!.complete({'movie:411': '/narnia.png', 'tv:411': '/serie.png'});
    await tester.pump();
    expect(await a, '/narnia.png'); expect(await b, '/serie.png'); expect(await c, await d);
    expect(await store.resolve('movie:411'), '/narnia.png');
    expect(await store.resolve('invalid:0'), '');
    expect(api.batches.length, 1);
  });

  testWidgets('Titre lisible sans logo et sans requête pour un identifiant absent', (tester) async {
    final api = _LogoApi();
    await tester.pumpWidget(_app(CvMediaTitle(api: api, title: 'Le Monde de Narnia', maxHeight: 76)));
    expect(find.text('Le Monde de Narnia'), findsOneWidget);
    await tester.pump(const Duration(seconds: 20));
    expect(api.batches, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  for (final width in [156.0, 200.0, 320.0]) {
    testWidgets('Carte $width : infos au repos ; lire et ouvrir la fiche restent deux actions', (tester) async {
      var played = 0, opened = 0;
      await tester.pumpWidget(_app(Center(child: SizedBox(width: width, child: PosterCard(
        cinematic: true, expand: true, width: width, imageUrl: '', title: 'Le Monde de Narnia',
        subtitle: '2010 · 1 h 55', rating: 6.4, isNew: true, watched: true,
        onTap: () => opened++, onPlay: () => played++,
      )))));
      expect(find.text('2010 · 1 h 55'), findsOneWidget); expect(find.text('★ 6,4'), findsOneWidget);
      expect(find.text('Regarder'), findsOneWidget);
      await tester.tap(find.text('Regarder')); await tester.pump();
      expect(played, 1); expect(opened, 0);
      final card = tester.getRect(find.byType(PosterCard));
      expect(tester.getRect(find.byType(CvWatchedDisc)).bottom, lessThan(card.top + 64));
      await tester.tapAt(card.topCenter + const Offset(0, 30)); await tester.pump();
      expect(opened, 1); expect(played, 1);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in [const Size(360, 800), const Size(844, 390), const Size(960, 540), const Size(1280, 800)]) {
    testWidgets('Pause $size : boutons et texte accessibles sans débordement, seek au relâchement', (tester) async {
      tester.view.physicalSize = size; tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize); addTearDown(tester.view.resetDevicePixelRatio);
      var resumed = 0, restarted = 0, episodes = 0;
      final seeks = <int>[];
      await tester.pumpWidget(_app(CvPlayerPause(
        title: 'Le Monde de Narnia : Le Voyage du Passeur d’Aurore', subtitle: 'Saison 2 · Épisode 3',
        overview: 'Une nouvelle aventure attend les héros, entre mystère et découverte.',
        meta: '2010 · 1 h 55 · ★ 6,4', position: 120, duration: 6900,
        onResume: () => resumed++, onRestart: () => restarted++, onEpisodes: () => episodes++,
        onSeek: seeks.add, insets: const EdgeInsets.fromLTRB(12, 60, 12, 64),
      ), format: size.width == 960 ? CvFormat.tv : size.width > 600 ? CvFormat.tablet : CvFormat.phone,
          textScale: size.width == 360 ? 1.4 : 1));
      await tester.pumpAndSettle(); expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Reprendre')); await tester.tap(find.text('Reprendre')); await tester.pump(); expect(resumed, 1);
      await tester.ensureVisible(find.text('Recommencer')); await tester.tap(find.text('Recommencer')); await tester.pump(); expect(restarted, 1);
      await tester.ensureVisible(find.text('Épisodes')); await tester.tap(find.text('Épisodes')); await tester.pump(); expect(episodes, 1);
      await tester.ensureVisible(find.byType(Slider)); await tester.pumpAndSettle();
      final slider = tester.getRect(find.byType(Slider));
      final gesture = await tester.startGesture(slider.centerLeft + Offset(slider.width * .2, 0));
      await gesture.moveBy(Offset(slider.width * .3, 0)); await tester.pump(); expect(seeks, isEmpty);
      await gesture.up(); await tester.pump(); expect(seeks.length, 1); expect(seeks.single, greaterThan(120));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Pause TV : Reprendre fonctionne au clavier', (tester) async {
    var resumed = 0; final focus = FocusNode(); addTearDown(focus.dispose);
    await tester.pumpWidget(_app(CvPlayerPause(title: 'Film', position: 0, duration: 90,
      resumeFocus: focus, onResume: () => resumed++), format: CvFormat.tv));
    focus.requestFocus(); await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); await tester.pump(); expect(resumed, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Détail cinéma : portrait, paysage et TV, texte agrandi et contenu après le héros', (tester) async {
    for (final size in [const Size(360, 800), const Size(844, 390), const Size(960, 540)]) {
      tester.view.physicalSize = size; tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(_app(DetailScaffold(cinematic: true, title: 'Le Monde de Narnia', imageUrl: '',
        heroContent: const DetailTitleBlock(title: 'Le Monde de Narnia', kicker: 'Film',
          meta: DetailMetaLine(parts: ['2010', '1 h 55'], rating: 6.4)),
        slivers: const [SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(16), child: Text('Synopsis complet')))],
      ), format: size.width == 960 ? CvFormat.tv : CvFormat.phone, textScale: 1.3));
      await tester.pumpAndSettle(); expect(find.text('2010 · 1 h 55'), findsOneWidget); expect(tester.takeException(), isNull);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -300)); await tester.pumpAndSettle();
      expect(find.text('Synopsis complet'), findsOneWidget); expect(tester.takeException(), isNull);
    }
    tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio();
  });

  test('Logos du catalogue conservés dans le cache hors ligne des deux types', () {
    final movie = Movie.fromJson({'title': 'Narnia', 'logo_path': '/film.png'});
    final series = Series.fromJson({'name': 'Une série', 'logo_path': '/serie.png'});
    expect(Movie.fromJson(movie.toJson()).logoPath, '/film.png');
    expect(Series.fromJson(series.toJson()).logoPath, '/serie.png');
    expect(CvPlayerPause.clock(-1), '0:00'); expect(CvPlayerPause.clock(3661), '1:01:01');
  });
}
