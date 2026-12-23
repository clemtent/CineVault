import 'package:cinevault_server/performance_view.dart';
import 'package:cinevault_server/ui_kit.dart' show GraphPainter;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Mesures et détails du PC sur un écran compact', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(440, 840);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _mount(tester, const {
      'ts': 1800000000,
      'uptime': 7200,
      'system': {
        'hostname': 'Salon',
        'cpu': 18,
        'ram_used': 16000000000,
        'ram_total': 32000000000,
        'ram_pct': 50,
        'process_ram': 800000000,
        'threads': 37,
        'upload_bps': 1250000,
        'download_bps': 500000,
      },
      'hardware': {
        'cpu': {
          'model': 'Processeur de test',
          'physical_cores': 2,
          'logical_cores': 4,
          'loads_percent': [0, 12, 55, 7],
          'nominal_mhz': 3200,
        },
        'memory': {'available_bytes': 16000000000, 'swap_total_bytes': 0},
        'host': {'os': 'Windows', 'uptime_seconds': 100800},
      },
      'gpu': {'present': true, 'name': 'GPU de test', 'util': 21, 'enc': 0},
      'disk_read_bps': 5000000,
      'disk_write_bps': 2000000,
      'physical_disks': [
        {
          'name': 'PhysicalDrive0',
          'reads': 120,
          'busy_percent': 25,
          'read_latency_ms': 1.4,
        },
      ],
      'network_interfaces': [
        {'name': 'Ethernet 1', 'up': true, 'link_speed_mbps': 1000},
        {'name': 'Ethernet 2', 'up': false, 'upload_bps': 0, 'download_bps': 0},
      ],
      'http': {'total': 19, 'errors': 0, 'p95_ms': 24.5},
      'processes': [
        {'pid': 17000, 'role': 'server.py', 'cpu': 8},
      ],
    });
    expect(find.text('Salon'), findsOneWidget);
    expect(find.text('1 j 4 h'), findsOneWidget);
    expect(find.text('Processeur de test'), findsOneWidget);
    expect(find.text('3,20 GHz'), findsOneWidget);
    expect(find.text('CPU 4'), findsOneWidget);
    expect(find.text('Aucune configurée'), findsOneWidget);
    expect(find.text('GPU de test'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _select(tester, 'network');
    expect(find.text('Ethernet 2'), findsOneWidget);
    expect(find.text('Déconnectée'), findsOneWidget);
    expect(find.text('1000 Mbit/s'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _select(tester, 'disks');
    expect(find.text('PhysicalDrive0'), findsOneWidget);
    expect(find.text('1,4 ms'), findsOneWidget);
    expect(find.text('25 %'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _select(tester, 'service');
    expect(find.text('24,5 ms'), findsOneWidget);
    expect(find.text('server.py'), findsOneWidget);
    expect(find.text('17000'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Une mesure indisponible reste distincte d’une valeur nulle', (
    tester,
  ) async {
    await _mount(tester, const {
      'system': {'cpu': 0},
    });
    expect(find.text('0 %'), findsNWidgets(2));
    expect(find.textContaining('Mesures GPU indisponibles'), findsOneWidget);
    expect(find.byKey(const ValueKey('perf-chart-gpu')), findsNothing);

    await _mount(tester, const {});
    expect(find.textContaining('serveur sera en ligne'), findsOneWidget);
    expect(find.text('0 %'), findsNothing);
  });

  testWidgets('Distingue les mémoires et les mesures de chaque carte', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(440, 840);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _mount(tester, const {
      'ts': 1800000000,
      'gpu': {'present': true, 'id': 'radeon', 'name': 'Radeon'},
      'gpus': [
        {
          'id': 'intel',
          'name': 'Intel Graphics',
          'source': 'Windows',
          'shared_total_bytes': 8589934592,
        },
        {
          'id': 'radeon',
          'name': 'Radeon',
          'source': 'Windows',
          'util': 0,
          'dedicated_used_bytes': 536870912,
          'dedicated_total_bytes': 4294967296,
          'shared_used_bytes': 0,
          'shared_total_bytes': 8589934592,
        },
      ],
      'history': [
        {'ts': 1799999980, 'gpu': 99, 'gpu_id': 'intel'},
        {'ts': 1799999990, 'gpu': 11, 'gpu_id': 'radeon'},
        {'ts': 1800000000, 'gpu': 0, 'gpu_id': 'radeon'},
      ],
    });

    expect(find.text('Intel Graphics'), findsOneWidget);
    expect(find.text('Radeon'), findsOneWidget);
    expect(find.text('Windows'), findsNWidgets(2));
    expect(find.text('Non mesurée'), findsNWidgets(2));
    expect(find.text('8,0 Gio de capacité'), findsOneWidget);
    expect(find.text('Mémoire dédiée'), findsNWidgets(2));
    expect(find.text('Mémoire partagée'), findsNWidgets(2));
    expect(find.text('512 Mio / 4,0 Gio'), findsOneWidget);
    expect(find.text('0 Mio / 8,0 Gio'), findsOneWidget);
    expect(find.text('Charge graphique · Radeon'), findsOneWidget);
    final graph = find.descendant(
      of: find.byKey(const ValueKey('perf-chart-gpu')),
      matching: find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter is GraphPainter,
      ),
    );
    expect(
      (tester.widget<CustomPaint>(graph).painter! as GraphPainter).values,
      [11, 0],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Conserve l’affichage GPU des anciens serveurs NVIDIA', (
    tester,
  ) async {
    await _mount(tester, const {
      'gpu': {
        'present': true,
        'name': 'GeForce',
        'util': 25,
        'mem_used': 256,
        'mem_total': 4096,
        'enc': 0,
      },
    });
    expect(find.text('GeForce'), findsOneWidget);
    expect(find.text('25 %'), findsOneWidget);
    expect(find.text('256 Mio / 4,0 Gio'), findsOneWidget);
    expect(find.text('Mémoire partagée'), findsNothing);
    expect(find.text('Encodage vidéo'), findsOneWidget);
    expect(find.byKey(const ValueKey('perf-chart-gpu')), findsOneWidget);
    expect(find.byKey(const ValueKey('perf-chart-vram')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('La durée de l’historique suit les horodatages', (tester) async {
    await _mount(tester, const {
      'ts': 1800000000,
      'history': [
        {'ts': 1799999900, 'cpu': 5},
        {'ts': 1799999980, 'cpu': 15},
        {'ts': 1800000000, 'cpu': 22},
      ],
    });

    final cpuChart = find.byKey(const ValueKey('perf-chart-cpu'));
    final graph = find.descendant(
      of: cpuChart,
      matching: find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter is GraphPainter,
      ),
    );
    List<double> samples() =>
        (tester.widget<CustomPaint>(graph).painter! as GraphPainter).values;
    expect(samples(), [5, 15, 22]);

    final minute = find.text('1 min');
    await tester.ensureVisible(minute);
    await tester.tap(minute);
    await tester.pumpAndSettle();
    expect(samples(), [15, 22]);
  });
}

Future<void> _mount(WidgetTester tester, Map<String, dynamic> snapshot) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: DetailedTelemetry(snapshot: snapshot),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _select(WidgetTester tester, String name) async {
  final tab = find.byKey(ValueKey('perf-$name'));
  await tester.ensureVisible(tab);
  await tester.tap(tab);
  await tester.pumpAndSettle();
}
