import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault_server/account_avatar.dart';
import 'package:cinevault_server/main.dart';
import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/library_management.dart';

void main() {
  setUpAll(() async {
    final font = FontLoader('Segoe UI');
    font.addFont(
      File(
        r'C:\Windows\Fonts\segoeui.ttf',
      ).readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
    );
    await font.load();
    final icons = FontLoader('MaterialIcons');
    icons.addFont(
      File(
        r'C:\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf',
      ).readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
    );
    await icons.load();
  });
  test(
    'L’ordre des volumes est relu au lancement et garde les disques absents',
    () async {
      final folder = await Directory.systemTemp.createTemp('cv-volume-order-');
      final c = ServerController(settingsFolder: folder);
      final reopened = ServerController(settingsFolder: folder);
      addTearDown(() async {
        c.dispose();
        reopened.dispose();
        await folder.delete(recursive: true);
      });
      await c.loadLocalConfiguration();
      expect(c.dashboardVolumeOrder, isEmpty);
      await c.saveDashboardVolumeOrder([r'P:\', r'C:\', r'D:\', r'p:\']);
      await Future.wait([
        c.saveDashboardVolumeOrder([r'D:\', r'C:\', r'F:\']),
        c.save({'startFullscreen': true}),
      ]);
      await reopened.loadLocalConfiguration();
      expect(reopened.dashboardVolumeOrder, [r'p:\', r'd:\', r'c:\', r'f:\']);
      expect(reopened.startFullscreen, isTrue);
    },
  );
  testWidgets('Renomme, masque, retire et rétablit une bibliothèque', (
    tester,
  ) async {
    final c = ServerController(demo: true)
      ..libraryDefinitions = [
        {
          'id': 'music',
          'label': 'Musique',
          'default_label': 'Musique',
          'present': true,
          'enabled': true,
        },
      ]
      ..sources = [
        {'kind': 'music', 'path': r'F:\Musique'},
      ];
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (context, child) => LibraryManagementPanel(
              controller: c,
              selected: 'all',
              onSelect: (_) {},
              onAddFolder: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Gérer Musique'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Renommer'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Ma musique');
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(find.text('Ma musique'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('library-visibility-music')));
    await tester.pumpAndSettle();
    expect(find.text('1 dossier · Masquée'), findsOneWidget);
    await tester.tap(find.byTooltip('Gérer Ma musique'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retirer la bibliothèque'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retirer la bibliothèque'));
    await tester.pumpAndSettle();
    expect(find.text('Ma musique'), findsNothing);
    await tester.tap(find.text('Restaurer une bibliothèque (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restaurer'));
    await tester.pumpAndSettle();
    expect(find.text('Ma musique'), findsOneWidget);
    expect(find.text('1 dossier · Visible'), findsOneWidget);
  });
  testWidgets('Crée deux bibliothèques de photos au-delà des six initiales', (
    tester,
  ) async {
    final c = ServerController(demo: true);
    c.libraryDefinitions = [
      for (final id in [
        'movies',
        'series',
        'music',
        'clips',
        'youtube',
        'other',
      ])
        {'id': id, 'label': id, 'present': true, 'enabled': true},
    ];
    addTearDown(c.dispose);
    String selected = '';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: c,
              builder: (_, _) => LibraryManagementPanel(
                controller: c,
                selected: selected,
                onSelect: (id) => selected = id,
                onAddFolder: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    final created = <String>{};
    for (final name in ['Albums famille', 'Paysages']) {
      await tester.tap(find.text('Ajouter une bibliothèque'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), name);
      await tester.tap(find.text('Créer'));
      await tester.pumpAndSettle();
      final row = c.libraryDefinitions.singleWhere((r) => r['id'] == selected);
      expect(row['label'], name);
      expect(row['kind'], 'photos');
      expect(row['private'], true);
      created.add(selected);
    }
    expect(created, hasLength(2));
    expect(c.libraryDefinitions, hasLength(8));
  });
  for (final size in [const Size(1440, 940), const Size(960, 660)]) {
    testWidgets('Sections et rendu ${size.width}', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      final c = ServerController(demo: true);
      final key = GlobalKey();
      Future<void> capture(String name) async {
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final picture = await boundary.toImage();
          final png = await picture.toByteData(format: ui.ImageByteFormat.png);
          picture.dispose();
          await Directory(
            '../logs/server-console/regie',
          ).create(recursive: true);
          await File(
            '../logs/server-console/regie/$name.png',
          ).writeAsBytes(png!.buffer.asUint8List());
        });
      }

      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: ConsoleApp(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Régie du serveur'), findsOneWidget);
      expect(find.text('Comptes du foyer'), findsOneWidget);
      expect(find.text('À surveiller'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('dashboard-metric-cpu')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('dashboard-telemetry-plot')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      if (size.width == 1440) {
        await capture('dashboard');
        final system = find.byKey(const ValueKey('dashboard-chart-system'));
        await tester.tap(system);
        await tester.pumpAndSettle();
        expect(tester.widget<ChoiceChip>(system).selected, isTrue);
        await capture('dashboard-systeme');
      }
      final performance = find.byKey(
        const ValueKey('dashboard-detailed-performance'),
      );
      await tester.ensureVisible(performance);
      await tester.tap(performance);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('perf-hardware')), findsOneWidget);
      expect(tester.takeException(), isNull);
      for (final (index, title) in [
        (1, 'Lectures en direct'),
        (2, 'Téléchargements'),
        (3, 'Performances'),
        (4, 'Tâches de fond'),
        (5, 'Journaux'),
        (6, 'Paramètres'),
        (7, 'Bibliothèques'),
        (8, 'Demandes'),
        (9, 'Incidents'),
        (10, 'Comptes'),
      ]) {
        final destination = find.byKey(ValueKey('nav-$index'));
        await tester.ensureVisible(destination);
        await tester.tap(destination);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$title / $size');
        if (title == 'Incidents') {
          expect(find.text('Redémarrer après les lectures'), findsOneWidget);
          expect(find.text('Signalements de lecture'), findsOneWidget);
        }
        if (title == 'Comptes') {
          final member = find.text('Malik Roy');
          await tester.ensureVisible(member);
          await tester.tap(member);
          await tester.pumpAndSettle();
          expect(find.text('Supprimer le membre'), findsOneWidget);
          expect(find.text('2 sur 6 autorisées'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        if (size.width == 1440 &&
            [
              'Performances',
              'Bibliothèques',
              'Demandes',
              'Journaux',
            ].contains(title)) {
          await capture(title);
          if (title == 'Journaux') {
            await tester.tap(find.text('Connexions'));
            await tester.pumpAndSettle();
            await capture('Connexions');
          }
          if (title == 'Bibliothèques') {
            final details = find.byKey(const ValueKey(r'disk-details-E:\'));
            await tester.ensureVisible(details);
            await tester.tap(details);
            await tester.pumpAndSettle();
            await capture('Détails des disques');
          }
          expect(tester.takeException(), isNull, reason: title);
        }
      }
      c.dispose();
    });
  }

  testWidgets('Aperçu Comptes avec deux images de profil servies en HTTP', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 940);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final frame = GlobalKey();

    await tester.runAsync(() async {
      const ownerAvatar = '/static/uploads/avatars/avatar_1_fixture.png';
      const memberAvatar = '/static/uploads/avatars/avatar_2_fixture.png';
      final portraits = {
        ownerAvatar: await _portrait(
          const Color(0xffc8894a),
          const Color(0xff402642),
        ),
        memberAvatar: await _portrait(
          const Color(0xff4a89ab),
          const Color(0xff253c4d),
        ),
      };
      final requests = <String>[];
      final frontend = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final control = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      frontend.listen((request) async {
        expect(request.headers.value(HttpHeaders.authorizationHeader), isNull);
        final path = request.uri.path;
        requests.add(path);
        final portrait = portraits[path];
        if (portrait == null) {
          request.response.statusCode = HttpStatus.notFound;
        } else {
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.contentLength = portrait.length;
          request.response.add(portrait);
        }
        await request.response.close();
      });
      control.listen((request) async {
        expect(request.uri.path, '/accounts');
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer fixture-only',
        );
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'accounts': [
              {
                'id': 1,
                'username': 'admin-test',
                'display_name': 'Administrateur exemple',
                'role': 'admin',
                'avatar_url': ownerAvatar,
                'library_access': {'movies': true, 'series': true},
              },
              {
                'id': 2,
                'username': 'membre-test',
                'display_name': 'Membre exemple',
                'role': 'member',
                'avatar_url': memberAvatar,
                'created_at':
                    DateTime.utc(2025, 11, 12, 12).millisecondsSinceEpoch ~/
                    1000,
                'library_access': {'movies': true, 'series': false},
              },
              {
                'id': 3,
                'username': 'profil-sans-photo',
                'display_name': 'Profil sans photo',
                'role': 'member',
                'library_access': {'movies': true, 'series': true},
              },
            ],
            'libraries': [
              {'id': 'movies', 'label': 'Films'},
              {'id': 'series', 'label': 'Séries'},
            ],
            'member_deletion_supported': true,
          }),
        );
        await request.response.close();
      });
      final controller = _AccountsPreviewController(
        frontend.port,
        control.port,
      );
      try {
        await HttpOverrides.runZoned(() async {
          await tester.pumpWidget(
            RepaintBoundary(
              key: frame,
              child: ConsoleApp(controller: controller),
            ),
          );
          await tester.tap(find.byKey(const ValueKey('nav-10')));
          await tester.pump();
          final member = find.text('Membre exemple');
          for (
            var attempt = 0;
            attempt < 50 && member.evaluate().isEmpty;
            attempt++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(member, findsOneWidget);
          await tester.tap(member);
          await tester.pumpAndSettle();

          final avatarImages = find.descendant(
            of: find.byType(AccountAvatar),
            matching: find.byType(Image),
          );
          for (
            var attempt = 0;
            attempt < 50 && avatarImages.evaluate().length != 3;
            attempt++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            await tester.pump();
          }
          expect(avatarImages, findsNWidgets(3));
          for (final element in avatarImages.evaluate()) {
            Object? decodeError;
            await precacheImage(
              (element.widget as Image).image,
              element,
              onError: (error, _) => decodeError = error,
            ).timeout(const Duration(seconds: 5));
            expect(decodeError, isNull);
          }
          await tester.pump();
          final decoded = find.descendant(
            of: find.byType(AccountAvatar),
            matching: find.byWidgetPredicate(
              (widget) => widget is RawImage && widget.image != null,
            ),
          );
          expect(decoded, findsNWidgets(3));
          expect(requests, unorderedEquals([ownerAvatar, memberAvatar]));
          expect(find.text('Supprimer le membre'), findsOneWidget);

          final boundary =
              frame.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final picture = await boundary.toImage();
          final png = await picture.toByteData(format: ui.ImageByteFormat.png);
          picture.dispose();
          await Directory(
            '../logs/server-console/regie',
          ).create(recursive: true);
          await File(
            '../logs/server-console/regie/Comptes.png',
          ).writeAsBytes(png!.buffer.asUint8List());
        }, createHttpClient: _ActualHttpOverrides().createHttpClient);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        await Future.wait([
          frontend.close(force: true),
          control.close(force: true),
        ]);
      }
    });
    expect(tester.takeException(), isNull);
  });

  test('Conversions de mesures', () {
    expect(bytes(1048576), '1.0 Mio');
    expect(duration(125), '2:05');
    expect(laneName('events'), 'Événements en direct');
  });

  test('Régie supprime le membre choisi sur le canal privé', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _ActualHttpOverrides();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final accounts = <Json>[
      {'id': 1, 'username': 'proprietaire', 'role': 'admin'},
      {'id': 2, 'username': 'membre-2', 'role': 'member'},
      {'id': 3, 'username': 'membre-été', 'role': 'member'},
    ];
    var supported = false;
    var deletions = 0;
    server.listen((request) async {
      expect(request.headers.value('Authorization'), 'Bearer fixture-only');
      request.response.headers.contentType = ContentType.json;
      if (request.method == 'POST') {
        expect(request.uri.path, '/accounts/delete');
        final body = await request.expand((chunk) => chunk).toList();
        expect(request.contentLength, body.length);
        expect(request.headers.chunkedTransferEncoding, isFalse);
        final input = object(jsonDecode(utf8.decode(body)));
        final id = input['id'];
        expect(input['username'], id == 3 ? 'membre-été' : 'membre-$id');
        accounts.removeWhere((item) => item['id'] == id);
        deletions++;
        if (id == 2) {
          request.response.statusCode = HttpStatus.notFound;
          request.response.write(jsonEncode({'error': 'Compte déjà supprimé'}));
        } else {
          request.response.write(jsonEncode({'ok': true, 'id': id}));
        }
      } else {
        expect(request.uri.path, '/accounts');
        request.response.write(
          jsonEncode({
            'accounts': accounts,
            'libraries': <Json>[],
            if (supported) 'member_deletion_supported': true,
          }),
        );
      }
      await request.response.close();
    });
    final c = ServerController()
      ..online = true
      ..ownedPid = 123
      ..connection = {'port': server.port, 'token': 'fixture-only'};
    try {
      await c.listAccounts();
      expect(c.memberDeletionSupported, isFalse);
      await expectLater(
        c.deleteMember(id: 2, username: 'membre-2'),
        throwsA(isA<ConsoleRequestError>()),
      );
      supported = true;
      await c.listAccounts();
      expect(c.memberDeletionSupported, isTrue);
      await expectLater(
        c.deleteMember(id: 1, username: 'proprietaire'),
        throwsA(isA<ConsoleRequestError>()),
      );
      await expectLater(
        c.deleteMember(id: 2, username: 'ancien-identifiant'),
        throwsA(isA<ConsoleRequestError>()),
      );
      expect(deletions, 0);
      await c.deleteMember(id: 2, username: 'membre-2');
      expect(c.accountSummaries.map((item) => item['id']), [1, 3]);
      await c.deleteMember(id: 3, username: 'membre-été');
      expect(c.accountSummaries.single['id'], 1);
      expect(deletions, 2);
    } finally {
      c.dispose();
      await server.close(force: true);
      HttpOverrides.global = previous;
    }
  });

  test('Canal local, journaux incrémentaux et réglages persistants', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _ActualHttpOverrides();
    final temp = await Directory.systemTemp.createTemp('cv-console-test-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final root = temp.path;
    var logsCalls = 0;
    var logsUnavailable = false;
    var activityUnavailable = false;
    final journalCursors = <String?>[];
    final connectionCursors = <(String?, String?)>[];
    final historyRanges = <String?>[];
    server.listen((request) async {
      expect(request.headers.value('Authorization'), 'Bearer test-only');
      request.response.headers.contentType = ContentType.json;
      if (request.uri.path == '/snapshot') {
        request.response.write(
          jsonEncode({
            'pid': 123,
            'ts': DateTime.now().millisecondsSinceEpoch / 1000,
            'system': {},
            'history': [],
            'journal_supported': true,
            'connections_supported': true,
          }),
        );
      } else if (request.uri.path == '/sources') {
        request.response.write(
          jsonEncode({
            'sources': [
              {
                'kind': 'movies',
                'path': r'D:\',
                'storage': {'status': 'online', 'free_bytes': 2800000000000},
              },
              {'kind': 'series', 'path': r'E:\'},
            ],
            'drives': [r'D:\', r'E:\'],
          }),
        );
      } else if (request.uri.path == '/requests') {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        request.response.write(jsonEncode({'error': 'Demandes indisponibles'}));
      } else if (request.uri.path == '/journal') {
        final since = request.uri.queryParameters['since'];
        journalCursors.add(since);
        if (activityUnavailable) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
          request.response.write(jsonEncode({'error': 'Fil indisponible'}));
        } else {
          request.response.write(
            jsonEncode({
              'items': [
                if (since == '0')
                  {
                    'seq': 1,
                    'origin': 'activity',
                    'level': 'info',
                    'tag': 'playback',
                    'msg': 'Lecture démarrée',
                  },
              ],
              'last_seq': 1,
            }),
          );
        }
      } else if (request.uri.path == '/history') {
        historyRanges.add(request.uri.queryParameters['minutes']);
        request.response.write(
          jsonEncode({'items': [], 'retention_hours': 48}),
        );
      } else if (request.uri.path == '/connections') {
        final since = request.uri.queryParameters['since'];
        final before = request.uri.queryParameters['before'];
        connectionCursors.add((since, before));
        final sequences = switch ((since, before)) {
          (null, '2') => [1],
          ('3', null) => [4],
          _ => [3, 2],
        };
        request.response.write(
          jsonEncode({
            'items': [
              for (final seq in sequences)
                {
                  'seq': seq,
                  'ts': DateTime.now().millisecondsSinceEpoch / 1000,
                  'ip': '192.0.2.42',
                },
            ],
            'last_seq': since == '3' ? 4 : 3,
            'has_more': since == null && before == null,
            'next_before': since == null && before == null ? 2 : null,
            'location_available': true,
            'retention_days': 30,
          }),
        );
      } else {
        logsCalls++;
        final since =
            int.tryParse(request.uri.queryParameters['since'] ?? '') ?? 0;
        if (logsUnavailable) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
          request.response.write(
            jsonEncode({'error': 'Journaux indisponibles'}),
          );
        } else {
          request.response.write(
            jsonEncode({
              'items': since < 1
                  ? [
                      {'seq': 1, 'msg': 'test'},
                    ]
                  : [],
              'last_seq': 1,
            }),
          );
        }
      }
      await request.response.close();
    });
    final c = ServerController(
      settingsFolder: temp,
      processControlScript: File(
        '../tools/server_process_control.py',
      ).absolute.path,
    );
    await File('$root/settings.json').writeAsString(
      jsonEncode({'root': root, 'autoStart': false, 'port': server.port}),
    );
    await File('$root/connection.json').writeAsString(
      jsonEncode({
        'pid': 123,
        'port': server.port,
        'root': root,
        'token': 'test-only',
      }),
    );
    try {
      await c.initialize();
      expect(c.online, true);
      expect(c.ownedPid, 123);
      expect(c.logs.length, 1);
      await c.refresh();
      expect(c.logs.length, 1);
      expect(logsCalls, 2);
      expect(journalCursors, isEmpty);
      await c.loadJournal();
      await c.loadJournal();
      expect(journalCursors, ['0', '1']);
      expect(c.journalEntries.map((row) => row['msg']), [
        'test',
        'Lecture démarrée',
      ]);
      logsUnavailable = true;
      await c.refresh();
      expect(c.online, isTrue);
      expect(c.journalError, contains('technique'));
      activityUnavailable = true;
      await c.loadJournal();
      expect(c.online, isTrue);
      expect(c.journalEntries, hasLength(2));
      expect(c.journalError, contains('fil d’activité'));
      expect(connectionCursors, isEmpty);
      await c.loadConnections();
      expect(c.connections.map((row) => row['seq']), [3, 2]);
      expect(c.connectionLocationAvailable, isTrue);
      expect(c.connectionsHasMore, isTrue);
      await c.loadConnections(older: true);
      expect(c.connectionsHasMore, isFalse);
      await c.loadConnections(force: true);
      expect(c.connections.map((row) => row['seq']), [4, 3, 2, 1]);
      expect(connectionCursors, [(null, null), (null, '2'), ('3', null)]);
      final retained = await c.loadDashboardHistory(1440);
      expect(retained['retention_hours'], 48);
      expect(historyRanges, ['1440']);
      await c.loadManagement();
      expect(c.drives, [r'D:\', r'E:\']);
      expect(c.sources.first['storage']['free_bytes'], 2800000000000);
      expect(c.sources.last['storage'], isNull);
      expect(c.error, contains('Demandes indisponibles'));
      await Future.wait([
        c.save({'autoStart': false}),
        c.save({'startFullscreen': true}),
        c.save({'closeToTray': false}),
        c.save({'downloadMib': 12}),
        c.saveDefaultInvitationAccess('movies', false),
        c.saveDefaultInvitationAccess('other', true),
      ]);
      final saved = object(jsonDecode(await c.settings.readAsString()));
      expect(saved['closeToTray'], false);
      expect(saved['downloadMib'], 12);
      expect(c.autoStart, false);
      expect(c.startFullscreen, true);
      expect(c.defaultInvitationAccess['movies'], false);
      expect(c.defaultInvitationAccess['other'], true);
      final launch = ServerController(settingsFolder: temp);
      try {
        await launch.loadLocalConfiguration();
        expect(launch.startFullscreen, true);
      } finally {
        launch.dispose();
      }
      final diagnostic = object(
        jsonDecode(await File(await c.export()).readAsString()),
      );
      expect(diagnostic.containsKey('token'), false);
      expect(diagnostic.containsKey('connection'), false);
      expect(diagnostic.containsKey('connections'), false);
      expect(jsonEncode(diagnostic), isNot(contains('192.0.2.42')));
      expect(diagnostic['activity'], hasLength(1));
      expect(diagnostic['version'], consoleVersion);
    } finally {
      c.dispose();
      await server.close(force: true);
      await temp.delete(recursive: true);
      HttpOverrides.global = previous;
    }
  });
  test(
    'Lancement et arrêt d’un faux serveur Python isolé',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = _ActualHttpOverrides();
      final temp = await Directory.systemTemp.createTemp('cv-launch-fixture-');
      final reserved = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = reserved.port;
      await reserved.close();
      final configuredPython = Platform.environment['CV_CONSOLE_TEST_PYTHON'];
      final python =
          configuredPython ??
          '${(await Process.run('where.exe', ['python'])).stdout}'
              .trim()
              .split(RegExp(r'[\r\n]+'))
              .first;
      expect(
        python.isNotEmpty &&
            File(python).isAbsolute &&
            File(python).existsSync(),
        isTrue,
        reason: 'Fournis le chemin Python avec CV_CONSOLE_TEST_PYTHON.',
      );
      await File('${temp.path}/server.py').writeAsString('''
import json, os, sys, time, threading
from pathlib import Path
from http.server import BaseHTTPRequestHandler, HTTPServer
root=Path(__file__).parent
class Handler(BaseHTTPRequestHandler):
 def log_message(self,*args): pass
 def do_GET(self):
  data={'pid':os.getpid(),'ts':time.time(),'system':{},'history':[],
        'launch_options':{key:os.environ.get(key) for key in ('CV_NO_HWENC','CV_NVENC_MAX','CV_ACCESS_LOG')}} if self.path=='/snapshot' else {'items':[],'last_seq':0}
  raw=json.dumps(data).encode()
  self.send_response(200); self.send_header('Content-Length',str(len(raw))); self.end_headers(); self.wfile.write(raw)
server=HTTPServer(('127.0.0.1',int(sys.argv[1])),Handler)
(root/'connection.json').write_text(json.dumps({'pid':os.getpid(),'port':server.server_port,'root':str(root),'token':'fixture-only'}))
threading.Timer(60,lambda:os._exit(0)).start()
server.serve_forever()
''');
      await File('${temp.path}/settings.json').writeAsString(
        jsonEncode({
          'root': temp.path,
          'python': python,
          'port': port,
          'autoStart': false,
        }),
      );
      final c = ServerController(
        settingsFolder: temp,
        processControlScript: File(
          '../tools/server_process_control.py',
        ).absolute.path,
      );
      try {
        await c.initialize();
        expect(c.online, false);
        await Future.wait([
          c.saveRuntimeSetting('hardwareAcceleration', false),
          c.saveRuntimeSetting('gpuSessions', 3),
          c.saveRuntimeSetting('httpAccessLog', true),
        ]);
        await expectLater(
          c.saveRuntimeSetting('gpuSessions', 0),
          throwsFormatException,
        );
        await c.start();
        expect(c.ownedPid, isNotNull, reason: c.error);
        for (var i = 0; i < 30 && !c.online; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await c.refresh();
        }
        expect(c.online, true, reason: c.error);
        expect(c.snapshot['launch_options'], {
          'CV_NO_HWENC': '1',
          'CV_NVENC_MAX': '3',
          'CV_ACCESS_LOG': '1',
        });
        final pid = c.ownedPid;
        expect(await c.configuredProcessExists(pid!), true);
        await c.start();
        expect(
          c.ownedPid,
          pid,
          reason: 'Un port occupé ne doit pas lancer de doublon',
        );
        await c.restart();
        final nextPid = c.ownedPid;
        expect(nextPid, isNot(pid), reason: c.error);
        for (var i = 0; i < 30 && !c.online; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await c.refresh();
        }
        expect(c.online, true, reason: c.error);
        await c.stop();
        expect(c.ownedPid, isNull, reason: c.error);
        expect(c.online, false);
        // Un lancement externe et un canal absent ne doivent plus bloquer Arrêter.
        final manual = await Process.start(
          python,
          ['server.py', '$port'],
          workingDirectory: temp.path,
          mode: ProcessStartMode.detached,
        );
        for (var i = 0; i < 30 && !await c.occupied(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        c.ownedPid = null;
        c.online = false;
        await c.stop();
        expect(c.error, isEmpty, reason: 'Arrêt externe PID ${manual.pid}');
        expect(await c.occupied(), false);
      } finally {
        if (c.ownedPid != null) await c.stop();
        c.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await temp.delete(recursive: true);
        HttpOverrides.global = previous;
      }
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}

class _ActualHttpOverrides extends HttpOverrides {}

class _AccountsPreviewController extends ServerController {
  _AccountsPreviewController(this.frontendPort, this.controlPort);

  final int frontendPort;
  final int controlPort;

  @override
  Future<void> initialize() async {
    config = {'root': 'fixture', 'port': frontendPort, 'autoStart': false};
    connection = {'port': controlPort, 'token': 'fixture-only'};
    snapshot = {
      'pid': 1,
      'port': frontendPort,
      'system': {'hostname': 'Profils fictifs'},
    };
    online = true;
    status = 'Aperçu · images de test';
    notifyListeners();
  }

  @override
  Future<bool> startupEnabled() async => false;
}

Future<Uint8List> _portrait(Color background, Color clothes) async {
  const side = 160.0;
  const skin = Color(0xffedbb9b);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint();
  const tile = Rect.fromLTWH(0, 0, side, side);
  canvas.drawRect(tile, paint..color = background);
  canvas.drawCircle(
    const Offset(80, 75),
    62,
    paint..color = const Color(0xffeec58a).withAlpha(65),
  );
  canvas.drawOval(
    const Rect.fromLTWH(22, 109, 116, 91),
    paint..color = clothes,
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(65, 89, 30, 37),
      const Radius.circular(10),
    ),
    paint..color = skin,
  );
  canvas.drawOval(const Rect.fromLTWH(49, 32, 62, 67), paint..color = clothes);
  canvas.drawOval(const Rect.fromLTWH(54, 46, 52, 58), paint..color = skin);
  canvas.drawCircle(const Offset(70, 69), 3, paint..color = clothes);
  canvas.drawCircle(const Offset(90, 69), 3, paint);
  canvas.drawArc(
    const Rect.fromLTWH(72, 77, 16, 11),
    .25,
    2.64,
    false,
    Paint()
      ..color = clothes
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(side.toInt(), side.toInt());
  picture.dispose();
  final bytes = (await image.toByteData(
    format: ui.ImageByteFormat.png,
  ))!.buffer.asUint8List();
  image.dispose();
  return bytes;
}
