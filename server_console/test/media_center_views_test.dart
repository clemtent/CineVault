import 'dart:convert';
import 'dart:io';

import 'package:cinevault_server/alert_center.dart';
import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/first_run_wizard.dart';
import 'package:cinevault_server/media_center.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Faux canal privé : répond comme le serveur aux nouvelles routes.
Future<HttpServer> _channel(List<String> seen) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    seen.add('${request.method} ${request.uri}');
    final now = DateTime.now().toIso8601String();
    final Object body = switch (request.uri.path) {
      '/watch-history' => {
        'days': 30,
        'total': 2,
        'hours': 1.7,
        'users': [
          {'name': 'Alice', 'count': 2},
        ],
        'per_day': [
          {'day': now.substring(0, 10), 'count': 2},
        ],
        'items': [
          {'kind': 'movie', 'title': 'Alien', 'year': 1979, 'user': 'Alice', 'at': now, 'duration': 6000, 'completed': true},
          {'kind': 'episode', 'title': 'Pilote', 'series': 'Lost', 'season': 1, 'episode': 1, 'user': 'Alice', 'at': now, 'completed': false},
        ],
      },
      '/match/search' => {
        'items': [
          {'kind': 'movie', 'key': r'D:\Films\Alien.mkv', 'title': 'Alien', 'year': 1979, 'tmdb_id': 348, 'file': 'Alien.mkv'},
        ],
      },
      '/schedule' => {
        'scan_hours': 6,
        'choices': [0, 1, 3, 6, 12, 24],
        'tasks': [
          {'id': 'scan', 'label': 'Analyse des bibliothèques', 'detail': 'Ajoute les nouveautés.', 'when': 'Toutes les 6 h', 'last': now, 'next': now, 'ok': true},
          {'id': 'weekly', 'label': 'Sauvegarde de l’index', 'detail': 'Copie vérifiée.', 'when': 'Chaque dimanche vers 3 h', 'ok': false, 'error': 'disque plein', 'last': now},
          {'id': 'hls', 'label': 'Nettoyage du cache vidéo', 'detail': 'Retire les segments.', 'when': 'Toutes les 2 h', 'running': true},
        ],
      },
      '/remote' => {
        'public_ip': '203.0.113.7',
        'public_url': 'http://203.0.113.7:5174',
        'port': 5174,
        'local_ips': ['192.168.1.20'],
        'remote_connections': 3,
        'upnp': {},
      },
      _ => {'error': 'Route inconnue'},
    };
    request.response
      ..statusCode = body is Map && body['error'] != null ? 404 : 200
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await request.response.close();
  });
  return server;
}

class _RealHttp extends HttpOverrides {}

void main() {
  late Directory folder;
  late HttpServer server;
  late ServerController c;
  final seen = <String>[];

  HttpOverrides? previous;
  setUp(() async {
    previous = HttpOverrides.current;
    HttpOverrides.global = _RealHttp();
    folder = Directory.systemTemp.createTempSync('cv-views-');
    server = await _channel(seen);
    c = ServerController(settingsFolder: folder, autoStartOnInitialize: false)
      ..online = true
      ..connection = {'port': server.port, 'token': 'test'};
  });
  tearDown(() async {
    HttpOverrides.global = previous;
    await server.close(force: true);
    folder.deleteSync(recursive: true);
  });

  /// Laisse le vrai HTTP aboutir, puis dessine sans attendre un indicateur infini.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pump(const Duration(milliseconds: 400));
    }
  }

  Future<void> show(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(24), child: page)),
    ));
    await settle(tester);
  }

  testWidgets('historique de lecture', (tester) async {
    await show(tester, WatchHistoryView(controller: c));
    expect(find.text('Lectures'), findsOneWidget);
    expect(find.text('Alien (1979)'), findsOneWidget);
    expect(find.text('Lost · S01E01 · Pilote'), findsOneWidget);
    expect(find.text('Terminé'), findsOneWidget);
  });

  testWidgets('correspondances', (tester) async {
    await show(tester, MatchFixView(controller: c));
    await tester.enterText(find.byType(TextField), 'alien');
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('Alien (1979)'), findsOneWidget);
    expect(seen.any((r) => r.contains('/match/search?q=alien')), isTrue);
  });

  testWidgets('tâches planifiées', (tester) async {
    await show(tester, ScheduleView(controller: c));
    expect(find.text('Analyse des bibliothèques'), findsOneWidget);
    expect(find.text('disque plein'), findsOneWidget);
    expect(find.text('Toutes les 6 h'), findsWidgets);
    expect(find.text('Lancer'), findsNWidgets(2), reason: 'la tâche en cours affiche un indicateur');
  });

  testWidgets('accès à distance', (tester) async {
    await show(tester, RemoteAccessView(controller: c));
    expect(find.text('203.0.113.7'), findsOneWidget);
    expect(find.text('http://192.168.1.20:5174'), findsOneWidget);
    expect(find.text('Tester'), findsOneWidget);
  });

  testWidgets('page des alertes', (tester) async {
    final center = AlertCenter(c, poll: false, notifier: (_, _) async {});
    addTearDown(center.dispose);
    await show(tester, AlertsView(center: center, onOpenIncidents: () {}));
    expect(find.text('Serveur arrêté'), findsOneWidget);
    expect(find.text('Rien à signaler. Tout roule.'), findsOneWidget);
  });

  testWidgets('assistant de premier lancement', (tester) async {
    c
      ..accountsLoaded = true
      ..sourcesLoaded = true
      ..ownerSetupRequired = true;
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(body: FirstRunWizard(controller: c, onDone: () {})),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Bienvenue'), findsWidgets);
    await tester.tap(find.text('Commencer'));
    await tester.pumpAndSettle();
    expect(find.text('Ton compte administrateur'), findsOneWidget);
    await tester.tap(find.text('Créer le compte'));
    await tester.pumpAndSettle();
    expect(find.text('Au moins 2 caractères.'), findsOneWidget);
  });
}
