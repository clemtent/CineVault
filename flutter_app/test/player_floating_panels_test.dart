import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault/src/design/cv_components.dart';
import 'package:cinevault/src/design/cv_player_panel.dart';
import 'package:cinevault/src/design/cv_tv_episode_browser.dart';
import 'package:cinevault/src/theme.dart';
import 'package:cinevault/src/widgets.dart' show CvFocusable;

void main() {
  for (final entry in <(CvFormat, Size)>[
    (CvFormat.phone, const Size(320, 568)),
    (CvFormat.phone, const Size(844, 390)),
    (CvFormat.tablet, const Size(1024, 768)),
    (CvFormat.tv, const Size(960, 540)),
  ]) {
    testWidgets(
      'Panneau flottant ${entry.$1.name} ${entry.$2} : marges, arrondis et défilement',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = entry.$2;
        addTearDown(tester.view.resetPhysicalSize);
        const safe = EdgeInsets.only(bottom: 24);
        await tester.pumpWidget(
          MaterialApp(
            theme: cvTheme(format: entry.$1),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.2)),
              child: child!,
            ),
            home: Scaffold(
              body: CvPlayerPanel(
                format: entry.$1,
                size: entry.$2,
                safe: safe,
                width: entry.$1.isPhone ? entry.$2.width : 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Réglages', style: CvType.title(entry.$1)),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: 30,
                        itemBuilder: (_, i) =>
                            SizedBox(height: 48, child: Text('Option $i')),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final clip = find.descendant(
          of: find.byType(CvPlayerPanel),
          matching: find.byType(ClipRRect),
        );
        expect(tester.widget<ClipRRect>(clip).borderRadius, CvRadius.brXl);
        final rect = tester.getRect(clip);
        expect(rect.left, greaterThan(0));
        expect(rect.right, lessThan(entry.$2.width));
        expect(rect.top, greaterThan(0));
        expect(rect.bottom, lessThan(entry.$2.height - safe.bottom));
        final scroll = find.descendant(
          of: find.byType(CvPlayerPanel),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.text('Option 29'),
          260,
          scrollable: scroll,
        );
        await tester.pumpAndSettle();
        expect(find.text('Option 29').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'Épisodes TV : saut des indisponibles, saisons et ouverture au D-pad',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 540);
      addTearDown(tester.view.resetPhysicalSize);
      var season = 1, played = -1;
      await tester.pumpWidget(
        MaterialApp(
          theme: cvTheme(format: CvFormat.tv),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => CvPlayerPanel(
                format: CvFormat.tv,
                size: const Size(960, 540),
                safe: EdgeInsets.zero,
                width: 528,
                child: CvTvEpisodeBrowser(
                  seasons: const [1, 2],
                  season: season,
                  onSeason: (value) => setState(() => season = value),
                  enabled: season == 1
                      ? const [true, false, true]
                      : const [true, true, true],
                  itemExtent: 92,
                  itemBuilder: (_, index, node) => CvFocusable(
                    focusNode: node,
                    enabled: season != 1 || index != 1,
                    onTap: () => played = index,
                    child: Text('Épisode ${index + 1}'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'episodes-1-0');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'episodes-1-2');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'episodes-saison-1',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(season, 2);
      expect(played, -1);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'episodes-2-0');
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(played, 0);
    // Retour rapide : OK et Bas arrivent avant que la nouvelle saison soit peinte.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(season, 1);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'episodes-1-0');
    },
  );
  testWidgets(
    'Épisodes TV : navigation après les éléments construits et mémoire de reprise',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 540);
      addTearDown(tester.view.resetPhysicalSize);
      var built = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: cvTheme(format: CvFormat.tv),
          home: Scaffold(
            body: CvPlayerPanel(
              format: CvFormat.tv,
              size: const Size(960, 540),
              safe: EdgeInsets.zero,
              width: 528,
              child: CvTvEpisodeBrowser(
                seasons: const [1],
                season: 1,
                onSeason: (_) {},
                initialIndex: 20,
                enabled: List.filled(50, true),
                itemExtent: 92,
                itemBuilder: (_, index, node) {
                  built++;
                  return CvFocusable(
                    focusNode: node,
                    onTap: () {},
                    child: Text('Épisode $index'),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'episodes-1-20');
      expect(
        built,
        lessThan(30),
        reason: 'La saison complète ne doit pas être construite',
      );
      for (var i = 0; i < 20; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
      }
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'episodes-1-40');
      final node = FocusManager.instance.primaryFocus!;
      expect(node.rect.top, greaterThan(0));
      expect(node.rect.bottom, lessThan(540));
      expect(tester.takeException(), isNull);
    },
  );
}
