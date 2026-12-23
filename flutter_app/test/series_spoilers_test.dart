import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/design/cv_detail.dart';
import 'package:cinevault/src/downloads.dart';
import 'package:cinevault/src/episode_spoilers.dart';
import 'package:cinevault/src/models.dart';
import 'package:cinevault/src/screens/series_detail_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FixtureApi extends Api {
  _FixtureApi() : super('http://fixture.invalid');

  @override
  Future<Map<String, dynamic>> seriesDetailJson(String showKey) async => {
    'name': 'Série de test',
    'seasons': [1],
    'episodes': [
      for (var n = 1; n <= 4; n++)
        {
          'file_path': 'fixture/episode-$n.mp4',
          'season_number': 1,
          'episode_number': n,
          'title': 'Titre $n',
          'overview': 'Synopsis $n',
          if (n == 3) 'still_path': '/test-episode-3.jpg',
          if (n == 1 || n == 4) 'watch_status': 'watched',
        },
    ],
    'next_up': {
      'file_path': 'fixture/episode-2.mp4',
      'season': 1,
      'episode': 2,
    },
  };

  @override
  Future<Map<String, dynamic>> seriesMissing(String showKey) async => {};

  @override
  Future<Map<String, ProgressInfo>?> progressBatch(
    Iterable<String> paths, {
    Duration timeout = const Duration(seconds: 8),
  }) async => {};

  @override
  Future<String?> trailerKey(int tmdbId, String type, String title) async =>
      null;

  @override
  Future<Map<String, dynamic>> requests() async => {'is_admin': false};
}

void main() {
  test('The cutoff includes the next episode and separates specials', () {
    final next = Episode.fromJson({'season_number': 2, 'episode_number': 1});
    final spoilers = EpisodeSpoilers(next);
    expect(spoilers.hides(1, 99), isFalse);
    expect(spoilers.hides(2, 1), isFalse);
    expect(spoilers.hides(2, 2), isTrue);
    expect(spoilers.hides(3, 1), isTrue);
    expect(spoilers.hides(3, 1, watched: true), isFalse);
    expect(spoilers.hides(0, 1), isTrue);
    expect(EpisodeSpoilers(next, revealed: true).hides(2, 2), isFalse);
  });

  testWidgets('Series details mask, reveal, and hide future episode metadata', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'cv_bo_autoplay': false});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(440, 1600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final series = Series.fromJson({
      'show_key': 'fixture',
      'name': 'Série de test',
    });
    final app = AppState()..api = _FixtureApi();
    addTearDown(app.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: app),
          ChangeNotifierProvider(create: (_) => Downloads()),
        ],
        child: MaterialApp(home: SeriesDetailScreen(series: series)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    EpisodeView row(int number) => tester
        .widgetList<EpisodeTile>(find.byType(EpisodeTile))
        .singleWhere((tile) => tile.ep.number == number)
        .ep;

    expect(row(1).title, 'Titre 1');
    expect(row(2).title, 'Titre 2');
    expect(row(3).title, 'Épisode 3');
    expect(row(3).thumbUrl, isEmpty);
    expect(row(3).overview, isEmpty);
    expect(row(3).available, isTrue);
    expect(row(4).title, 'Titre 4');

    await tester.tap(find.text('Afficher les spoilers'));
    await tester.pump();
    expect(row(3).title, 'Titre 3');
    expect(row(3).thumbUrl, contains('test-episode-3.jpg'));
    expect(row(3).overview, 'Synopsis 3');

    await tester.tap(find.text('Masquer les spoilers'));
    await tester.pumpAndSettle();
    expect(row(3).title, 'Épisode 3');
    expect(row(3).thumbUrl, isEmpty);
    expect(row(3).overview, isEmpty);
  });
}
