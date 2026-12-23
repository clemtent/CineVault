import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/models.dart';
import 'package:cinevault/src/request_index.dart';
import 'package:cinevault/src/screens/requests_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RequestsApi extends Api {
  _RequestsApi() : super('http://test.invalid');
  final other = {'tmdb_id': 45, 'media_type': 'movie', 'status': 'pending'};
  final own = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> requests() async {
    final data = {'requests': [...own], 'household': [other, ...own]};
    household.value = HouseholdRequests.fromResponse(data);
    return data;
  }

  @override
  Future<List<dynamic>> tmdbSearch(String q) async => [
    {'tmdb_id': q == 'Foyer' ? 45 : 46, 'media_type': 'movie', 'title': q},
  ];

  @override
  Future<RequestOutcome> sendRequest(Map<String, dynamic> data) async {
    final row = {...data, 'status': 'pending', 'id': 7, 'user_id': 1};
    own.add(row);
    await requests();
    return RequestOutcome(ok: true, request: row, status: 200);
  }
}

void main() {
  test('Portées du foyer, type TMDB et disponibilité actuelle', () {
    final index = HouseholdRequests.fromResponse({
      'requests': [{'tmdb_id': 1, 'media_type': 'movie', 'status': 'added'}],
      'household': [
        {'tmdb_id': 1, 'media_type': 'tv', 'season': 1, 'status': 'not_found'},
        {'tmdb_id': 1, 'media_type': 'tv', 'season': 2, 'episode': 4, 'status': 'pending'},
        {'tmdb_id': 2, 'media_type': 'tv', 'status': 'added'},
        {'tmdb_id': 3, 'media_type': 'tv', 'status': 'accepted'},
      ],
    });
    expect(index.status(1, 'movie'), isNull);
    expect(index.status(1, 'tv'), isNull);
    expect(index.status(1, 'tv', season: 1, episode: 4), 'not_found');
    expect(index.status(1, 'tv', season: 2, episode: 4), 'pending');
    expect(index.status(1, 'tv', season: 2, episode: 5), isNull);
    expect(index.status(2, 'tv'), 'added');
    expect(index.status(2, 'tv', season: 1), isNull);
    expect(index.status(3, 'tv', season: 1, episode: 1), 'accepted');
  });

  testWidgets('Une demande du foyer est bloquée et la mienne apparaît après envoi', (tester) async {
    SharedPreferences.setMockInitialValues({'cv_requests_filter': 'refused'});
    final api = _RequestsApi();
    final app = AppState()
      ..api = api
      ..user = UserModel.fromJson({'id': 1, 'username': 'test'});
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: app, child: const MaterialApp(home: Scaffold(body: RequestsScreen())),
    ));
    await tester.pumpAndSettle();
    Future<void> search(String q) async {
      await tester.enterText(find.byType(TextField), q);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
    }
    await search('Foyer');
    expect(find.text('Déjà demandé'), findsOneWidget);
    expect(find.text('Retirer'), findsNothing);
    await search('Nouveau');
    await tester.ensureVisible(find.text('Demander'));
    await tester.tap(find.text('Demander'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    expect(find.text('Nouveau'), findsOneWidget);
    expect(find.text('Aucune demande'), findsNothing);
    expect(api.own, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4)); // laisse expirer le message éphémère
  });
}
