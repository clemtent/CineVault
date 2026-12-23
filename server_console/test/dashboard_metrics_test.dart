import 'package:cinevault_server/dashboard_metrics.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _fixture = <String, dynamic>{
  'ts': 100,
  'system': {
    'cpu': 0,
    'ram_pct': 44,
    'ram_used': 14000000000,
    'ram_total': 32000000000,
    'upload_bps': 4600000,
    'download_bps': 1700000,
  },
  'gpus': [
    {'name': 'GPU A', 'id': 'a', 'util': 31},
    {'name': 'GPU B', 'id': 'b', 'util': 24},
  ],
  'history': [
    {
      'ts': 96,
      'gpu_id': 'b',
      'gpu': 80,
      'cpu': 5,
      'ram': 43,
      'upload': 1200000,
    },
    {
      'ts': 98,
      'gpu_id': 'b',
      'gpu': 40,
      'cpu': 8,
      'ram': 45,
      'upload': 4200000,
    },
    {
      'ts': 100,
      'gpu_id': 'b',
      'gpu': 24,
      'cpu': 0,
      'ram': 44,
      'upload': 4600000,
    },
  ],
};

void main() {
  testWidgets('Mesures actives et historique isolé par carte graphique', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    var openPerformance = 0;
    await tester.pumpWidget(
      _frame(
        926,
        DashboardMetrics(
          snapshot: _fixture,
          online: true,
          onPerformance: () => openPerformance++,
          onLibraries: () {},
        ),
      ),
    );
    expect(find.text('0 %'), findsOneWidget);
    expect(find.text('44 %'), findsOneWidget);
    expect(find.text('14,0 Go / 32,0 Go'), findsOneWidget);
    expect(find.text('36,8 Mbit/s'), findsOneWidget);
    expect(find.text('13,6 Mbit/s en réception'), findsOneWidget);
    expect(find.text('31 %'), findsOneWidget);
    expect(find.text('GPU A'), findsOneWidget);
    expect(find.byKey(const ValueKey('dashboard-spark-cpu')), findsOneWidget);
    expect(find.byKey(const ValueKey('dashboard-spark-gpu')), findsNothing);
    expect(
      tester.getTopLeft(_metric('cpu')).dy,
      tester.getTopLeft(_metric('gpu')).dy,
    );
    await tester.tap(_metric('gpu'));
    expect(openPerformance, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Le stockage remplace le GPU absent et garde son lien', (
    tester,
  ) async {
    var openLibraries = 0;
    await tester.pumpWidget(
      _frame(
        410,
        DashboardMetrics(
          snapshot: {
            'catalog': {
              'local_disk': {'root': 'D:', 'free': 0, 'total': 2000000000000},
            },
          },
          online: true,
          onPerformance: () {},
          onLibraries: () => openLibraries++,
        ),
      ),
    );
    expect(find.text('Stockage libre'), findsOneWidget);
    expect(find.text('0 o'), findsOneWidget);
    expect(find.text('D: · 2,0 To au total'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      1,
    );
    expect(
      tester.getTopLeft(_metric('cpu')).dy,
      tester.getTopLeft(_metric('ram')).dy,
    );
    expect(
      tester.getTopLeft(_metric('network')).dy,
      greaterThan(tester.getTopLeft(_metric('ram')).dy),
    );
    await tester.tap(_metric('storage'));
    expect(openLibraries, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Le mode hors ligne masque les valeurs et les courbes', (
    tester,
  ) async {
    await tester.pumpWidget(
      _frame(
        300,
        DashboardMetrics(
          snapshot: _fixture,
          online: false,
          onPerformance: () {},
          onLibraries: () {},
        ),
      ),
    );
    expect(find.text('—'), findsNWidgets(4));
    expect(find.byKey(const ValueKey('dashboard-spark-cpu')), findsNothing);
    expect(
      tester.getTopLeft(_metric('ram')).dy,
      greaterThan(tester.getTopLeft(_metric('cpu')).dy),
    );
    expect(tester.takeException(), isNull);
  });
}

Finder _metric(String id) => find.byKey(ValueKey('dashboard-metric-$id'));

Widget _frame(double width, Widget child) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Center(
        child: SizedBox(width: width, child: child),
      ),
    ),
  ),
);
