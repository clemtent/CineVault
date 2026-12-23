import 'package:flutter/material.dart';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault/src/design/cv_cards.dart';
import 'package:cinevault/src/design/cv_glass_surface.dart';
import 'package:cinevault/src/design/cv_tv_player_focus.dart';
import 'package:cinevault/src/screens/player_screen.dart';
import 'package:cinevault/src/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // Les métriques Ahem du banc ne représentent pas une police d'interface.
    final font = FontLoader(CvType.family)
      ..addFont(
        File(
          'test/fixtures/InterUI-Bold.ttf',
        ).readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
      );
    await font.load();
  });
  test('Les nouvelles dimensions restent limitées à la TV', () {
    expect(CvSizes.buttonHeight(CvFormat.phone, CvButtonSize.sm), 36);
    expect(CvSizes.buttonHeight(CvFormat.phone, CvButtonSize.lg), 52);
    expect(CvSizes.buttonHeight(CvFormat.tablet), 44);
    expect(CvType.display(CvFormat.phone).fontSize, 32);
    expect(CvType.body(CvFormat.tablet).fontSize, 15);
    expect(
      CvSizes.buttonHeight(CvFormat.tv, CvButtonSize.sm),
      lessThan(CvSizes.buttonHeight(CvFormat.tv)),
    );
    expect(CvSizes.buttonHeight(CvFormat.tv), lessThan(48));
  });
  for (final width in [960.0, 1280.0]) {
    testWidgets('TV $width : davantage de cartes sans agrandir les commandes', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 540);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          theme: cvTheme(format: CvFormat.tv),
          home: Builder(
            builder: (context) {
              final cards = CvCardMetrics.of(context),
                  player = PlayerMetrics.of(context);
              expect(cards.cols, greaterThanOrEqualTo(6));
              expect(cards.cinemaPoster, lessThan(210));
              expect(player.playIcon, 64);
              expect(player.actionIcon, 20);
              expect(player.bottomChrome, lessThan(145));
              return const SizedBox();
            },
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }
  for (final scale in [1.0, 1.2]) {
    testWidgets('Carte TV : un seul arrêt au D-pad, touche Lecture = lire (texte $scale)', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 540);
      addTearDown(tester.view.resetPhysicalSize);
      var played = 0, opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: cvTheme(format: CvFormat.tv),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Center(
              child: PosterCard(
                cinematic: true,
                autofocus: true,
                width: CvCardMetrics.of(context).cinemaPoster,
                title: 'Un film au titre long',
                imageUrl: '',
                playLabel: 'Regarder',
                onTap: () => opened++,
                onPlay: () => played++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Plus de bouton intérieur : il doublait chaque rangée au D-pad.
      expect(find.text('Regarder'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(played, 1);
      expect(opened, 1);
      expect(tester.takeException(), isNull);
    });
  }
  for (final paused in [false, true]) {
    testWidgets(
      'D-pad ${paused ? "pause" : "lecture"} : atteindre les réglages puis redescendre',
      (tester) async {
        final nodes = List.generate(
          10,
          (i) => FocusNode(debugLabel: 'commande-$i'),
        );
        final settings = nodes[0],
            exit = nodes[1],
            play = nodes[2],
            rewind = nodes[3],
            forward = nodes[4],
            scrub = nodes[5],
            actions = nodes[6],
            restart = nodes[7],
            episodes = nodes[8];
        await tester.pumpWidget(
          MaterialApp(
            home: Focus(
              canRequestFocus: false,
              onKeyEvent: (_, event) =>
                  event is KeyDownEvent &&
                      CvTvPlayerFocus.move(
                        event.logicalKey,
                        paused: paused,
                        settings: settings,
                        exit: exit,
                        play: play,
                        rewind: rewind,
                        forward: forward,
                        scrub: scrub,
                        actions: actions,
                        restart: restart,
                        episodes: episodes,
                      )
                  ? KeyEventResult.handled
                  : KeyEventResult.ignored,
              // L'ordre de montage volontairement différent interdit de réussir par hasard.
              child: Column(
                children: [
                  for (final i in [4, 7, 2, 8, 5, 6, 0, 1, 3, 9])
                    Focus(
                      focusNode: nodes[i],
                      child: const SizedBox(width: 40, height: 20),
                    ),
                ],
              ),
            ),
          ),
        );
        play.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        if (paused) {
          expect(scrub.hasPrimaryFocus, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pump();
        }
        expect(settings.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(exit.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(settings.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect((paused ? scrub : play).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect((paused ? play : scrub).hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect((paused ? restart : actions).hasPrimaryFocus, isTrue);
        if (paused) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          expect(episodes.hasPrimaryFocus, isTrue);
        } else {
          play.requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          expect(forward.hasPrimaryFocus, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await tester.pump();
          expect(play.hasPrimaryFocus, isTrue);
        }
        await tester.pumpWidget(const SizedBox());
        for (final node in nodes) {
          node.dispose();
        }
      },
    );
  }
  testWidgets('TV direct : absence de barre et de saut ne piège pas le focus', (
    tester,
  ) async {
    final nodes = List.generate(9, (_) => FocusNode());
    bool move(LogicalKeyboardKey key) => CvTvPlayerFocus.move(
      key,
      paused: false,
      settings: nodes[0],
      exit: nodes[1],
      play: nodes[2],
      rewind: nodes[3],
      forward: nodes[4],
      scrub: nodes[5],
      actions: nodes[6],
      restart: nodes[7],
      episodes: nodes[8],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            for (final i in [0, 1, 2, 6])
              Focus(focusNode: nodes[i], child: const SizedBox(height: 40)),
          ],
        ),
      ),
    );
    nodes[2].requestFocus();
    await tester.pump();
    expect(move(LogicalKeyboardKey.arrowRight), isTrue);
    await tester.pump();
    expect(nodes[2].hasPrimaryFocus, isTrue);
    move(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(nodes[6].hasPrimaryFocus, isTrue);
    move(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(nodes[2].hasPrimaryFocus, isTrue);
    expect(CvTvPlayerFocus.timelineOrPlay(nodes[5], nodes[2]), same(nodes[2]));
    move(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(nodes[0].hasPrimaryFocus, isTrue);
    await tester.pumpWidget(const SizedBox());
    for (final node in nodes) {
      node.dispose();
    }
  });
  testWidgets('Verre TV : transparence conservée quand le flou est désactivé', (
    tester,
  ) async {
    final before = PerfMode.on.value;
    addTearDown(() => PerfMode.on.value = before);
    PerfMode.on.value = false;
    await tester.pumpWidget(
      const MaterialApp(
        home: CvGlassSurface(panel: true, child: SizedBox.expand()),
      ),
    );
    expect(find.byType(BackdropFilter), findsOneWidget);
    final decoration = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byType(CvGlassSurface),
        matching: find.byType(DecoratedBox),
      ),
    );
    expect(
      (decoration.decoration as BoxDecoration).gradient!.colors.every(
        (color) => color.a < 1,
      ),
      isTrue,
    );
    PerfMode.on.value = true;
    await tester.pump();
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byType(CvGlassSurface), findsOneWidget);
  });
}
