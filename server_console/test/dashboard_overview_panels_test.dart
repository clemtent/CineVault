import 'dart:ui' show PointerDeviceKind;

import 'package:cinevault_server/account_avatar.dart';
import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/dashboard_overview_panels.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Le volume de l’ancien serveur reste lisible sur une carte compacte',
    (tester) async {
      final controller = ServerController()
        ..online = true
        ..snapshot = {
          'catalog': {
            'Films': 1200,
            'Séries': 0,
            'Titres': 2500,
            'local_disk': {
              'root': r'D:\',
              'total': 5000000000,
              'free': 1000000000,
            },
          },
        };
      addTearDown(controller.dispose);
      var opens = 0;
      final widget = DashboardStoragePanel(
        controller: controller,
        onOpen: () => opens++,
      );
      for (final width in [330.0, 744.0]) {
        await _mount(tester, widget, width);
        expect(find.byKey(const ValueKey('dashboard-volume')), findsOneWidget);
        expect(find.text('80 %'), findsOneWidget);
        expect(find.text('4,0 Go'), findsOneWidget);
        expect(find.text('1,0 Go'), findsOneWidget);
        expect(find.text('5,0 Go'), findsOneWidget);
        expect(
          find.byTooltip('4\u202f000\u202f000\u202f000 octets'),
          findsOneWidget,
        );
        expect(find.text('1\u202f200'), findsOneWidget);
        expect(find.text('0'), findsOneWidget);
        expect(find.text('2\u202f500'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('Bibliothèques'));
      expect(opens, 1);
    },
  );

  testWidgets(
    'L’inventaire déploie tous les volumes sans dupliquer le disque système',
    (tester) async {
      final controller = ServerController()
        ..online = true
        ..snapshot = {
          'catalog': {
            'local_disk': {
              'root': r'C:\',
              'total': 15000000000,
              'free': 5000000000,
            },
            'volumes': [
              {
                'root': r'C:\',
                'label': 'Windows',
                'type': 'local',
                'total': 10000000000,
                'free': 6000000000,
              },
              {
                'root': r'D:\',
                'label': 'Films',
                'type': 'local',
                'total': 30000000000,
                'free': 0,
              },
              {'root': r'R:\', 'type': 'network'},
              {
                'root': r'E:\',
                'label': 'Archives',
                'type': 'local',
                'total': 20000000000,
                'free': 8000000000,
              },
              {
                'root': r'P:\',
                'label': 'Sauvegarde',
                'type': 'removable',
                'total': 7000000000,
                'free': 2000000000,
              },
              {
                'root': r'V:\',
                'label': 'Vidéos',
                'type': 'local',
                'mounts': [r'X:\'],
              },
              {'root': r'c:\', 'label': 'Doublon système'},
            ],
          },
        };
      addTearDown(controller.dispose);
      await _mount(
        tester,
        DashboardStoragePanel(controller: controller, onOpen: () {}),
        744,
      );
      expect(find.text('6 volumes montés'), findsOneWidget);
      expect(find.text('Windows'), findsOneWidget);
      expect(find.text('Doublon système'), findsNothing);
      expect(find.text('100 %'), findsOneWidget);
      expect(find.text('Capacité indisponible'), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey(r'dashboard-volume-P:\')),
        findsOneWidget,
      );
      await tester.tap(find.text('Réduire la liste'));
      await tester.pumpAndSettle();
      expect(find.text('Capacité indisponible'), findsOneWidget);
      expect(find.byKey(const ValueKey(r'dashboard-volume-P:\')), findsNothing);
      await tester.tap(find.text('Voir les 6 volumes'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey(r'dashboard-volume-P:\')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey(r'dashboard-volume-V:\')),
        findsOneWidget,
      );
      expect(find.byTooltip('${r'V:\'}\n${r'X:\'}'), findsOneWidget);
      expect(find.text('Capacité indisponible'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Le catalogue reste disponible quand la mesure disque manque', (
    tester,
  ) async {
    final controller = ServerController()
      ..online = true
      ..snapshot = {
        'catalog': {
          'Films': 7,
          'local_disk': {'root': r'D:\', 'total': 500, 'free': 900},
        },
      };
    addTearDown(controller.dispose);
    Widget panel() =>
        DashboardStoragePanel(controller: controller, onOpen: () {});
    await _mount(tester, panel(), 330);
    expect(find.text('Mesures du disque indisponibles.'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
    expect(find.byKey(const ValueKey('dashboard-volume')), findsNothing);
    controller.online = false;
    await _mount(tester, panel(), 330);
    expect(find.text('En attente du serveur.'), findsOneWidget);
    expect(find.text('7'), findsNothing);
  });

  testWidgets('Un glisser-déposer place le volume en tête de la grille', (
    tester,
  ) async {
    final controller = _volumeController();
    addTearDown(controller.dispose);
    var order = <String>[];
    final changes = <List<String>>[];
    await _mount(
      tester,
      StatefulBuilder(
        builder: (_, refresh) => DashboardStoragePanel(
          controller: controller,
          onOpen: () {},
          volumeOrder: order,
          onOrderChanged: (next) async {
            changes.add(next);
            refresh(() => order = next);
          },
        ),
      ),
      744,
    );
    final systemCard = find.byKey(const ValueKey(r'dashboard-volume-C:\'));
    final filmsCard = find.byKey(const ValueKey(r'dashboard-volume-P:\'));
    final firstSlot = tester.getTopLeft(systemCard);
    expect(tester.getTopLeft(filmsCard).dy, greaterThan(firstSlot.dy));

    await tester.tap(find.byKey(const ValueKey('dashboard-reorder-volumes')));
    await tester.pumpAndSettle();
    final grip = find.byKey(const ValueKey(r'dashboard-volume-drag-P:\'));
    final target = tester.getRect(
      find.byKey(const ValueKey(r'dashboard-volume-target-C:\')),
    );
    final drag = await tester.startGesture(
      tester.getCenter(grip),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(-16, -2));
    await tester.pump();
    await drag.moveTo(Offset(target.left + 28, target.center.dy));
    await tester.pump();
    expect(changes, isEmpty);
    await drag.up();
    await tester.pumpAndSettle();

    expect(changes, [
      [r'p:\', r'c:\', r'd:\', r'e:\'],
    ]);
    final newFirst = tester.getTopLeft(filmsCard);
    final newSecond = tester.getTopLeft(systemCard);
    expect(newFirst.dy, newSecond.dy);
    expect(newFirst.dx, lessThan(newSecond.dx));
    expect(tester.takeException(), isNull);
  });

  testWidgets('L’ordre lu place les volumes connus avant les nouveaux', (
    tester,
  ) async {
    final controller = _volumeController();
    addTearDown(controller.dispose);
    final order = [r'p:\', r'z:\', r'c:\'];
    Widget panel() => DashboardStoragePanel(
      controller: controller,
      onOpen: () {},
      volumeOrder: order,
    );
    final filmsCard = find.byKey(const ValueKey(r'dashboard-volume-P:\'));
    final systemCard = find.byKey(const ValueKey(r'dashboard-volume-C:\'));
    final otherCard = find.byKey(const ValueKey(r'dashboard-volume-D:\'));

    for (final width in [744.0, 370.0]) {
      await _mount(tester, panel(), width);
      final films = tester.getTopLeft(filmsCard);
      final system = tester.getTopLeft(systemCard);
      if (width == 744) {
        expect(films.dy, system.dy);
        expect(films.dx, lessThan(system.dx));
      } else {
        expect(films.dy, lessThan(system.dy));
      }
      expect(system.dy, lessThan(tester.getTopLeft(otherCard).dy));
      expect(find.byKey(const ValueKey(r'dashboard-volume-Z:\')), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'Le foyer présente trois comptes et le raccourci d’administration',
    (tester) async {
      final controller = ServerController(demo: true)
        ..online = true
        ..accountsLoaded = true
        ..accountSummaries = [
          {
            'display_name': 'Camille Roy',
            'role': 'admin',
            'library_access': {'movies': true, 'music': false},
          },
          {'display_name': 'Malik', 'role': 'member'},
          {'display_name': 'Noémie', 'role': 'member'},
          {'display_name': 'Quatrième membre', 'role': 'member'},
        ];
      addTearDown(controller.dispose);
      var opens = 0;
      Widget panel() =>
          DashboardAccountsPanel(controller: controller, onOpen: () => opens++);
      await _mount(tester, panel(), 330);
      expect(find.byType(AccountAvatar), findsNWidgets(3));
      expect(find.text('4 profils'), findsOneWidget);
      expect(find.text('Camille Roy'), findsOneWidget);
      expect(find.text('Administrateur'), findsOneWidget);
      expect(find.text('1 accès'), findsOneWidget);
      expect(find.text('Quatrième membre'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Gérer'));
      expect(opens, 1);

      controller
        ..ownerSetupRequired = true
        ..accountSummaries = [];
      await _mount(tester, panel(), 330);
      expect(
        find.text('Crée le premier compte administrateur.'),
        findsOneWidget,
      );
      expect(find.text('Configurer'), findsOneWidget);
    },
  );
}

ServerController _volumeController() => ServerController()
  ..online = true
  ..snapshot = {
    'catalog': {
      'volumes': [
        {'root': r'C:\', 'label': 'Windows'},
        {'root': r'D:\', 'label': 'Films 2'},
        {'root': r'E:\', 'label': 'Archives'},
        {'root': r'P:\', 'label': 'Films 4'},
      ],
    },
  };

Future<void> _mount(WidgetTester tester, Widget panel, double width) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: panel),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
