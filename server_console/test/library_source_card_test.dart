import 'package:cinevault_server/library_source_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('A narrow network source keeps its measurements and actions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(370, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var browsed = false;
    var scanned = false;
    var removed = false;
    const path = r'\\bibliotheque\maison\un-long-dossier-de-films-4k';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LibrarySourceCard(
              title: 'Films',
              path: path,
              online: true,
              indexedCount: 123,
              storage: const {
                'status': 'slow',
                'latency_ms': 600,
                'total_bytes': 10000000000000,
                'free_bytes': 1000000000000,
                'volume_health': 'warning',
              },
              onBrowse: () => browsed = true,
              onScan: () => scanned = true,
              onRemove: () => removed = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text(path), findsOneWidget);
    expect(find.text('Réponse lente'), findsOneWidget);
    expect(find.text('Partage réseau'), findsOneWidget);
    expect(find.text('Réponse en 600 ms'), findsOneWidget);
    expect(find.text('90 % utilisé'), findsOneWidget);
    expect(find.text('9,0 To utilisés'), findsOneWidget);
    expect(find.text('1,0 To libres'), findsOneWidget);
    expect(find.text('123 éléments indexés'), findsOneWidget);
    expect(
      find.text('Santé du volume · à surveiller', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('Santé du disque', findRichText: true),
      findsNothing,
    );

    await tester.tap(find.byTooltip('Explorer ce dossier'));
    await tester.tap(find.byTooltip('Indexer cette catégorie en arrière-plan'));
    await tester.tap(
      find.byTooltip('Retirer la source, sans effacer les fichiers'),
    );
    expect(browsed && scanned && removed, isTrue);
    final details = find.text('Détails du disque');
    await tester.ensureVisible(details);
    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(
      find.text(
        'La santé du disque physique dépend du serveur qui héberge ce partage.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Missing capacity and disconnected snapshots stay explicit', (
    tester,
  ) async {
    Future<void> showCard(Map<String, dynamic> storage) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibrarySourceCard(
            title: 'Films',
            path: 'D:/',
            online: false,
            storage: storage,
            onBrowse: () {},
            onScan: () {},
          ),
        ),
      ),
    );

    await showCard({});
    expect(find.text('État inconnu'), findsOneWidget);
    expect(find.text('Capacité indisponible'), findsOneWidget);
    expect(
      find.text('Santé du disque · non mesurée', findRichText: true),
      findsOneWidget,
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);

    await showCard({
      'status': 'online',
      'total_bytes': 10000000000000,
      'free_bytes': 3000000000000,
      'checked_at': 1786315450,
    });
    await tester.pumpAndSettle();
    expect(find.text('Dernier état · accessible'), findsOneWidget);
    expect(find.textContaining('Dernière mesure à'), findsOneWidget);
    expect(find.text('70 % utilisé'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Associe uniquement les débits du disque identifié et garde le détail ouvert',
    (tester) async {
      tester.view.physicalSize = const Size(390, 650);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Future<void> show({int bps = 80000000, bool online = true}) =>
          tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: LibrarySourceCard(
                    key: const ValueKey('stable-local-drive'),
                    title: 'Films',
                    path: r'\\?\D:\Films',
                    online: online,
                    storage: const {
                      'status': 'online',
                      'drive_type': 'local',
                      'total_bytes': 1000000000000,
                      'free_bytes': 300000000000,
                      'volume_health': 'healthy',
                      'disk': {
                        'number': 0,
                        'model': 'Disque exemple',
                        'bus': 'NVMe',
                        'health': 'healthy',
                        'temperature_c': 39,
                        'power_on_hours': 9000,
                        'wear_percent': 96,
                        'read_errors_uncorrected': 2,
                        'active_percent': 44,
                      },
                    },
                    physicalDisks: [
                      {'name': 'PhysicalDrive10', 'read_bps': 999000000},
                      {
                        'name': 'physicaldrive0',
                        'read_bps': bps,
                        'write_bps': 12000000,
                        'reads': 12.5,
                        'writes': 4,
                      },
                    ],
                    onBrowse: _nothing,
                    onScan: _nothing,
                  ),
                ),
              ),
            ),
          );

      await show();
      expect(find.textContaining('Usure élevée'), findsOneWidget);
      expect(
        find.text('Santé du volume · bon état', findRichText: true),
        findsOneWidget,
      );
      final details = find.text('Détails du disque');
      await tester.ensureVisible(details);
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(
        find.text('Disque physique 0 · Disque exemple · NVMe'),
        findsOneWidget,
      );
      expect(find.text('39 °C'), findsOneWidget);
      expect(find.text('9000 h'), findsOneWidget);
      expect(find.text('96 %'), findsOneWidget);
      expect(find.textContaining('erreurs non corrigées'), findsOneWidget);
      expect(find.text('80,0 Mo/s'), findsOneWidget);
      expect(find.text('999,0 Mo/s'), findsNothing);
      expect(find.text('12,5 IOPS'), findsOneWidget);
      expect(find.text('4 IOPS'), findsOneWidget);
      expect(find.text('44 %'), findsOneWidget);

      await show(bps: 35000000);
      await tester.pumpAndSettle();
      expect(find.text('Réduire les détails du disque'), findsOneWidget);
      expect(find.text('35,0 Mo/s'), findsOneWidget);
      await show(online: false);
      await tester.pumpAndSettle();
      expect(find.text('35,0 Mo/s'), findsNothing);
      expect(find.text('Dernière occupation mesurée'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

void _nothing() {}
