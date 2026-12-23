import 'dart:io';

import 'package:cinevault_server/alert_center.dart';
import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/first_run_wizard.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contrôleur réel (non démo) dont on pilote l'état à la main.
ServerController _controller(Directory folder) =>
    ServerController(settingsFolder: folder, autoStartOnInitialize: false);

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('cv-alerts-'));
  tearDown(() => folder.deleteSync(recursive: true));

  test('les alertes ignorent l’état de départ puis signalent les nouveautés', () async {
    final c = _controller(folder);
    final sent = <String>[];
    final center = AlertCenter(c, poll: false, notifier: (title, body) async => sent.add(title));
    c
      ..online = true
      ..incidentsLoaded = true
      ..alerts = [
        {'kind': 'Stockage', 'detail': r'E:\', 'status': 'offline'},
      ]
      ..reports = [
        {'id': 1, 'title': 'Alien', 'account': 'bob'},
      ];
    center.evaluate();
    expect(center.events, isEmpty, reason: 'la situation au lancement sert de référence');

    c.alerts = [
      ...c.alerts,
      {'kind': 'Sauvegarde hebdomadaire', 'detail': 'disque plein', 'status': 'Échec'},
      {'kind': 'stream', 'detail': 'bruit des journaux', 'status': 'warn'},
    ];
    c.reports = [
      ...c.reports,
      {'id': 2, 'title': 'Lost', 'account': 'alice'},
    ];
    center.evaluate();
    expect(center.events.map((e) => e.rule), ['playback', 'maintenance']);
    expect(center.unread, 2);
    expect(sent, hasLength(2));

    center.markRead();
    expect(center.unread, 0);
    center.dispose();
  });

  test('une règle désactivée ne prévient pas, et l’espace disque suit le seuil', () async {
    final c = _controller(folder);
    final center = AlertCenter(c, poll: false, notifier: (_, _) async {});
    c.config = {
      'alerts': {'playback': false, 'diskPercent': 10},
    };
    c
      ..online = true
      ..snapshot = {
        'catalog': {
          'volumes': [
            {'root': r'D:\', 'total': 1000, 'free': 500},
          ],
        },
      };
    center.evaluate();
    c.snapshot = {
      'catalog': {
        'volumes': [
          {'root': r'D:\', 'total': 1000, 'free': 50},
        ],
      },
    };
    center.evaluate();
    center.evaluate();
    expect(center.events.map((e) => e.rule), ['disk'], reason: 'une seule alerte tant que le disque reste bas');
    c
      ..incidentsLoaded = true
      ..reports = [];
    center.evaluate();
    c.reports = [
      {'id': 9, 'title': 'X'},
    ];
    center.evaluate();
    expect(center.events.where((e) => e.rule == 'playback'), isEmpty);
    center.dispose();
  });

  test('l’assistant ne s’affiche qu’à une vraie première installation', () {
    final c = _controller(folder)
      ..online = true
      ..accountsLoaded = true
      ..sourcesLoaded = true
      ..ownerSetupRequired = false
      ..sources = [
        {'kind': 'youtube', 'path': r'C:\media\YouTube'},
      ];
    expect(firstRunNeeded(c), isTrue, reason: 'aucun dossier de films, séries ou musique');
    c.sources = [
      ...c.sources,
      {'kind': 'movies', 'path': r'D:\Films'},
    ];
    expect(firstRunNeeded(c), isFalse, reason: 'installation existante');
    c.ownerSetupRequired = true;
    expect(firstRunNeeded(c), isTrue);
    c.config = {'firstRunDone': true};
    expect(firstRunNeeded(c), isFalse);
    c
      ..config = {}
      ..sourcesLoaded = false;
    expect(firstRunNeeded(c), isFalse, reason: 'on attend de connaître les dossiers');
  });
}
