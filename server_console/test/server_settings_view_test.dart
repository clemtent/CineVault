import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/main.dart';
import 'package:cinevault_server/regie_masthead.dart';
import 'package:cinevault_server/server_runtime_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Les catégories de Régie restent utilisables à deux largeurs', (
    tester,
  ) async {
    final controller = ServerController(demo: true);
    addTearDown(controller.dispose);
    await _mount(tester, controller, const Size(1440, 940));
    await _openPage(tester, 6);

    for (final size in const [Size(1440, 940), Size(960, 660)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'Redimensionnement $size');
      for (final (category, label) in const [
        ('general', 'Démarrer en plein écran'),
        ('network', 'Connecter les lecteurs'),
        ('household', 'Foyer et invitations'),
        ('libraries', 'Affiches et fiches (TMDB)'),
        ('transcoding', 'Moteur de transcodage'),
        ('maintenance', 'Sauvegardes et cache'),
        ('diagnostics', 'Diagnostic complet'),
      ]) {
        await _openCategory(tester, category);
        expect(find.text(label), findsOneWidget);
        expect(tester.takeException(), isNull, reason: '$category $size');
      }
    }
  });

  testWidgets('Le lien Communauté est dans la barre du haut et les paramètres', (
    tester,
  ) async {
    // Fenêtre étroite : pas d'icône (la barre du haut est pleine), rien ne déborde.
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 660);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RegieMasthead(
            serverName: 'Maison',
            status: 'En ligne',
            statusColor: Colors.green,
            port: 5174,
            onOpen: () {},
            onCommunity: () {},
            serverActions: const SizedBox(width: 40),
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('masthead-community')), findsNothing);
    expect(tester.takeException(), isNull);

    final controller = ServerController(demo: true);
    addTearDown(controller.dispose);
    await _mount(tester, controller, const Size(1440, 940));
    expect(find.byKey(const ValueKey('masthead-community')), findsOneWidget);
    expect(
      find.byTooltip('Rejoindre la communauté sur lenavireclem.com'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await _openPage(tester, 6);
    await _openCategory(tester, 'general');
    expect(find.text('Communauté CinéVault'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-community')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Le transcodage présente le moteur et les compteurs du serveur', (
    tester,
  ) async {
    final controller = ServerController()..online = true;
    addTearDown(controller.dispose);
    Future<void> show(int vendor, List<String> encoders, String hdr) async {
      controller.snapshot = {
        'gpus': [
          {
            'vendor_id': vendor,
            'name': vendor == 0x1002
                ? 'Radeon RX550/550 Series'
                : 'GeForce RTX',
          },
        ],
        'transcoding': {
          'status': 'ready',
          'hardware_enabled': true,
          'hardware_encoders': encoders,
          'software_verified': true,
          'hdr': hdr,
          'sessions': {
            'hardware': {'active': 0, 'limit': 6},
            'software': {'active': 1, 'limit': 2},
            'hdr': {'active': 0, 'limit': 2},
          },
        },
      };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TranscodingSettings(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(0x1002, ['h264_amf', 'hevc_amf'], 'unavailable');
    expect(find.text('Radeon RX550/550 Series'), findsOneWidget);
    expect(find.text('Sessions AMD AMF'), findsOneWidget);
    expect(find.text('Sessions NVIDIA NVENC'), findsNothing);
    expect(find.text('Sessions HDR vers SDR'), findsNothing);
    expect(find.text('0 en cours · Plafond actuel 6'), findsOneWidget);
    expect(find.text('1 en cours · Plafond actuel 2'), findsOneWidget);

    await show(0x10de, ['h264_nvenc', 'hevc_nvenc'], 'available');
    expect(find.text('Sessions NVIDIA NVENC'), findsOneWidget);
    expect(find.text('Sessions AMD AMF'), findsNothing);
    expect(find.text('Sessions HDR vers SDR'), findsOneWidget);

    await show(0x1002, [], 'unavailable');
    expect(find.text('Aucun encodeur utilisé'), findsOneWidget);
    expect(find.text('Sessions AMD AMF'), findsNothing);
    expect(find.text('0 en cours · Plafond actuel 6'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Un réglage peut être validé, enregistré et rétabli', (
    tester,
  ) async {
    final controller = ServerController(demo: true);
    addTearDown(controller.dispose);
    await _mount(tester, controller, const Size(1440, 940));
    await _openPage(tester, 6);
    await _openCategory(tester, 'network');
    final trigger = find.byKey(const ValueKey('runtime-setting-apiThreads'));
    await tester.ensureVisible(trigger);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('runtime-setting-input'));
    await tester.enterText(input, '65');
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(find.text('Entre un nombre entier de 4 à 64.'), findsOneWidget);
    expect(controller.runtimeSettings, isEmpty);

    await tester.enterText(input, '24');
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(find.text('24'), findsOneWidget);
    expect(controller.runtimeSettings['apiThreads'], 24);

    await tester.ensureVisible(trigger);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Par défaut'),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.runtimeSettings, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Les demandes et les invitations ouvrent leurs réglages', (
    tester,
  ) async {
    final controller = _NotLinkedController();
    addTearDown(controller.dispose);
    await _mount(tester, controller, const Size(1440, 940));

    await _openPage(tester, 10);
    await tester.tap(find.text('Invitations'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Modifier l’adresse publique'));
    await tester.pumpAndSettle();
    expect(find.text('Foyer et invitations'), findsOneWidget);
    expect(find.byKey(const ValueKey('invitation-origin')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _NotLinkedController extends ServerController {
  _NotLinkedController() : super(demo: true);

}

Future<void> _mount(
  WidgetTester tester,
  ServerController controller,
  Size size,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(ConsoleApp(controller: controller));
  await tester.pumpAndSettle();
}

Future<void> _openPage(WidgetTester tester, int index) async {
  final page = find.byKey(ValueKey('nav-$index'));
  await tester.ensureVisible(page);
  await tester.tap(page);
  await tester.pumpAndSettle();
}

Future<void> _openCategory(WidgetTester tester, String category) async {
  await tester.tap(find.byKey(ValueKey('settings-section-$category')));
  await tester.pumpAndSettle();
}
