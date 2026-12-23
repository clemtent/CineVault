import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/journal_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Présente le lieu estimé et copie uniquement l’IP demandée', (
    tester,
  ) async {
    _viewport(tester, const Size(420, 780));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(_screen(events: [_public, _local]));
    await _open(tester);

    expect(find.text('Historique des connexions'), findsOneWidget);
    expect(find.text('Profil de démonstration'), findsOneWidget);
    expect(find.text('Télévision · CinéVault · Android TV'), findsOneWidget);
    expect(
      find.text('Ville fictive, Région fictive, Canada · estimation IP'),
      findsOneWidget,
    );
    expect(find.text('Réseau local'), findsOneWidget);
    expect(find.text('Refusée'), findsOneWidget);
    expect(find.text('Identifiant non vérifié'), findsNothing);
    expect(find.text('Adresse IP · 203.0.113.58'), findsNothing);
    expect(find.text('Exporter le diagnostic'), findsNothing);

    final account = find.text('Profil de démonstration');
    await tester.ensureVisible(account);
    await tester.tap(account);
    await tester.pumpAndSettle();
    expect(find.text('Association TV'), findsOneWidget);
    expect(find.text('Adresse IP · 203.0.113.58'), findsOneWidget);
    final copy = find.text('Copier l’IP');
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(copied, '203.0.113.58');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Filtre le réseau et recherche dans les IP, même repliées', (
    tester,
  ) async {
    _viewport(tester, const Size(1160, 800));
    await tester.pumpWidget(_screen(events: [_public, _local]));
    await _open(tester);
    await tester.tap(find.byTooltip('Réseau'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<int>, 'Réseau public'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Profil de démonstration'), findsOneWidget);
    expect(find.text('Tentative de connexion'), findsNothing);
    await tester.tap(find.text('Effacer les filtres'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      _screen(events: [_public, _local], query: '203.0.113.58'),
    );
    expect(find.text('Profil de démonstration'), findsOneWidget);
    expect(find.text('Tentative de connexion'), findsNothing);
    expect(find.text('Adresse IP · 203.0.113.58'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Distingue un serveur ancien, un historique vide et le chargement suivant',
    (tester) async {
      _viewport(tester, const Size(1160, 800));
      await tester.pumpWidget(_screen(supported: false));
      await _open(tester);
      expect(
        find.text('Historique des connexions indisponible'),
        findsOneWidget,
      );
      await tester.pumpWidget(_screen(locationAvailable: false));
      expect(
        find.text('Aucune tentative enregistrée pour le moment.'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Localisation publique inconnue · base IP locale indisponible',
        ),
        findsOneWidget,
      );

      var requested = false;
      await tester.pumpWidget(
        _screen(events: [_local], loadOlder: () => requested = true),
      );
      await tester.tap(find.text('Charger les connexions précédentes'));
      expect(requested, isTrue);
      await tester.tap(find.text('Activité'));
      await tester.pumpAndSettle();
      expect(find.text('Exporter le diagnostic'), findsOneWidget);
      expect(find.text('Tentative de connexion'), findsNothing);
    },
  );
}

final Json _public = {
  'seq': 4,
  'ts': DateTime.now().millisecondsSinceEpoch / 1000,
  'status': 'success',
  'method': 'tv_pair',
  'account': 'Profil de démonstration',
  'ip': '203.0.113.58',
  'device': 'Télévision',
  'platform': 'Android TV',
  'browser': 'Android TV',
  'app': 'CinéVault',
  'location': {
    'scope': 'public',
    'city': 'Ville fictive',
    'region': 'Région fictive',
    'country': 'Canada',
    'source': 'DB-IP Lite',
  },
};

final Json _local = {
  'seq': 3,
  'ts': DateTime.now().millisecondsSinceEpoch / 1000 - 60,
  'status': 'failure',
  'method': 'password',
  'account': 'Identifiant non vérifié',
  'ip': '192.168.1.100',
  'device': 'Ordinateur',
  'location': {'scope': 'local'},
};

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.text('Connexions'));
  await tester.pumpAndSettle();
}

void _viewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _screen({
  List<Json> events = const [],
  String query = '',
  bool supported = true,
  bool? locationAvailable,
  VoidCallback? loadOlder,
}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: JournalView(
        entries: const [],
        snapshot: const {'journal_supported': true},
        online: true,
        query: query,
        onExport: () {},
        connections: events,
        connectionsSupported: supported,
        locationAvailable: locationAvailable,
        connectionsHasMore: loadOlder != null,
        onLoadOlderConnections: loadOlder,
      ),
    ),
  ),
);
