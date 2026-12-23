import 'dart:async';
import 'dart:collection';

import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/models.dart';
import 'package:flutter_test/flutter_test.dart';

class _ResumeApi extends Api {
  _ResumeApi() : super('http://example.test');

  final pendingMovies = Completer<List<Movie>>();
  final pendingSeries = Completer<List<Series>>();
  final pendingResume = Queue<Completer<List<InProgress>?>>();

  @override
  Future<List<Movie>> movies() => pendingMovies.future;
  @override
  Future<List<Series>> series() => pendingSeries.future;
  @override
  Future<List<InProgress>?> inProgressOrNull() {
    final request = Completer<List<InProgress>?>();
    pendingResume.add(request);
    return request.future;
  }
}

InProgress _item(String title) => InProgress.fromJson({
  'title': title, 'file_path': '/media/$title.mkv', 'type': 'movie',
  'position': 150, 'duration': 3000,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('la reprise atteint les écouteurs avant les catalogues films et séries', () async {
    final api = _ResumeApi();
    final app = AppState()..api = api..serverReachable = true;
    final received = Completer<void>();
    app.addListener(() {
      if (app.inProgress.isNotEmpty && !received.isCompleted) received.complete();
    });
    final load = app.loadCatalog();
    api.pendingResume.removeFirst().complete([_item('Reprise disponible')]);
    await received.future;
    expect(app.loadingCatalog, isTrue);
    expect(app.inProgress.single.title, 'Reprise disponible');
    app.dispose();
    api.pendingMovies.complete([]);
    api.pendingSeries.complete([]);
    await load;
  });

  test('une ancienne réponse de catalogue ne remplace pas une reprise plus récente', () async {
    final api = _ResumeApi();
    final app = AppState()
      ..api = api
      ..token = 'session-test'
      ..user = UserModel(id: 1, username: 'demo', displayName: 'Demo', avatarColor: '')
      ..serverReachable = true;
    final load = app.loadCatalog();
    final older = api.pendingResume.removeFirst();
    final refresh = app.refreshInProgress();
    api.pendingResume.removeFirst().complete([_item('Nouvelle reprise')]);
    await refresh;
    older.complete([_item('Ancienne reprise')]);
    await Future<void>.delayed(Duration.zero);
    expect(app.inProgress.single.title, 'Nouvelle reprise');
    app.dispose();
    api.pendingMovies.complete([]);
    api.pendingSeries.complete([]);
    await load;
  });
}
