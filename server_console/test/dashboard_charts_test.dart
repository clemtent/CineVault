import 'dart:async';

import 'package:cinevault_server/dashboard_charts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _fixture = <String, dynamic>{
  'ts': 1800000000,
  'system': {
    'upload_bps': 1000000,
    'download_bps': 325000,
    'cpu': 20,
    'ram_pct': 50,
  },
  'disk_read_bps': 2500000,
  'disk_write_bps': 900000,
  'gpu': {'id': 'gpu1', 'util': 20, 'mem_used': 2048, 'mem_total': 4096},
  'history': [
    {'ts': 1799999890, 'upload': 125000, 'cpu': 20},
    {'ts': 1799999945, 'upload': 0, 'download': 250000, 'cpu': 5, 'ram': 0},
    {
      'ts': 1799999998,
      'upload': 250000,
      'cpu': 11,
      'ram': 15,
      'disk_read': 1200000,
    },
    {'ts': 1799999999, 'gpu': 99, 'vram': 4096, 'gpu_id': 'other'},
  ],
};

void main() {
  for (final width in [420.0, 720.0]) {
    testWidgets('Historique et changement de mesure à $width px', (
      tester,
    ) async {
      var opened = false;
      await tester.pumpWidget(
        _host(width, _fixture, onOpen: () => opened = true),
      );
      expect(find.text('8,0 Mbit/s'), findsOneWidget);
      expect(find.text('2,6 Mbit/s'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('dashboard-range-1')));
      await tester.pumpAndSettle();
      final plot = find.byKey(const ValueKey('dashboard-telemetry-plot'));
      final bounds = tester.getRect(plot);
      await tester.tapAt(Offset(bounds.right - 2, bounds.center.dy));
      await tester.pumpAndSettle();
      expect(find.text('2,0 Mbit/s'), findsOneWidget);
      expect(find.text('—'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.text('0,0 Mbit/s'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.text('1,0 Mbit/s'), findsNothing);
      expect(find.text('0,0 Mbit/s'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('dashboard-chart-system')));
      await tester.pumpAndSettle();
      expect(find.text('20 %'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('dashboard-chart-disks')));
      await tester.pumpAndSettle();
      expect(find.text('2,5 Mo/s'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('dashboard-chart-graphics')));
      await tester.pumpAndSettle();
      expect(find.text('2,0 Gio / 4,0 Gio'), findsOneWidget);
      expect(find.text('50 % · 2,0 Gio libres'), findsOneWidget);
      expect(find.text('En attente de mesures.'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('dashboard-detailed-performance')),
      );
      expect(opened, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('La vue hors ligne masque les mesures mises en cache', (
    tester,
  ) async {
    await tester.pumpWidget(_host(420, _fixture, online: false));
    expect(find.text('Serveur hors ligne'), findsOneWidget);
    expect(find.text('8,0 Mbit/s'), findsNothing);
    expect(
      find.byKey(const ValueKey('dashboard-chart-graphics')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Les durées longues conservent les pics et leur couverture', (
    tester,
  ) async {
    final requests = <int>[];
    final initial = Completer<Map<String, dynamic>>();
    await tester.pumpWidget(
      _host(
        420,
        _fixture,
        loadHistory: (minutes) async {
          requests.add(minutes);
          return minutes == 15 ? initial.future : _retained(minutes);
        },
      ),
    );
    expect(requests, isEmpty);
    await tester.tap(find.byKey(const ValueKey('dashboard-range-15')));
    await tester.pump();
    expect(find.text('Chargement de l’historique…'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dashboard-range-1440')));
    await tester.pumpAndSettle();
    expect(find.text('400,0 Mbit/s'), findsOneWidget);
    expect(find.text('Min. et pics par intervalle de 5 min'), findsOneWidget);
    expect(find.textContaining('Données depuis'), findsOneWidget);
    initial.complete(_retained(15));
    await tester.pumpAndSettle();
    expect(find.text('400,0 Mbit/s'), findsOneWidget);
    expect(find.text('Min. et pics par intervalle de 5 min'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dashboard-range-60')));
    await tester.pumpAndSettle();
    expect(find.text('80,0 Mbit/s'), findsOneWidget);
    expect(find.text('Min. et pics par intervalle de 20 s'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dashboard-range-15')));
    await tester.pumpAndSettle();
    expect(find.text('40,0 Mbit/s'), findsOneWidget);
    expect(requests, [15, 1440, 60]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Les légendes de mémoire montrent les capacités et les espaces disponibles réels',
    (tester) async {
      final snapshot = <String, dynamic>{
        ..._fixture,
        'system': {
          'ram_pct': 50,
          'ram_used': 8000000000,
          'ram_total': 16000000000,
        },
        'hardware': {
          'memory': {'available_bytes': 7200000000},
        },
      };
      await tester.pumpWidget(
        _host(
          720,
          snapshot,
          loadHistory: (minutes) async => _retained(minutes),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('dashboard-chart-system')));
      await tester.pumpAndSettle();
      expect(find.text('8,0 Go / 16,0 Go'), findsOneWidget);
      expect(find.text('50 % · 7,2 Go disponibles'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('dashboard-range-15')));
      await tester.pumpAndSettle();
      expect(find.text('12,0 Go / 16,0 Go'), findsOneWidget);
      expect(find.text('75 %'), findsOneWidget);
      expect(find.textContaining('7,2 Go disponibles'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('dashboard-chart-graphics')));
      await tester.pumpAndSettle();
      expect(find.text('3,0 Gio / 4,0 Gio'), findsOneWidget);
      expect(find.text('75 % · 1,0 Gio libres'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

Map<String, dynamic> _retained(int minutes) {
  const end = 1800000000;
  final bucket = minutes == 15
      ? 5
      : minutes == 60
      ? 20
      : 300;
  final sample = end - 2;
  final peak = end - bucket + 1;
  return {
    'start_ts': end - minutes * 60,
    'end_ts': end,
    'bucket_s': bucket,
    'known_since': end - 600,
    'items': [
      {
        'ts': sample,
        'upload': 125000,
        'ram': 50,
        'vram': 2048,
        'vram_total': 4096,
        'gpu_id': 'gpu1',
        'ram_total': 16000000000,
        'value_ts': {'ram_total': sample},
        'min': {'upload': 0, 'ram': 50, 'ram_total': 16000000000, 'vram': 2048},
        'max': {
          'upload': switch (minutes) {
            15 => 5000000,
            60 => 10000000,
            _ => 50000000,
          },
          'ram': 75,
          'ram_used': 12000000000,
          'ram_total': 16000000000,
          'vram': 3072,
        },
        'peak_ts': {
          'upload': peak,
          'ram': peak,
          'ram_used': peak,
          'vram': peak,
        },
      },
    ],
  };
}

Widget _host(
  double width,
  Map<String, dynamic> snapshot, {
  bool online = true,
  VoidCallback? onOpen,
  Future<Map<String, dynamic>> Function(int)? loadHistory,
}) => MaterialApp(
  theme: ThemeData.dark(),
  home: Scaffold(
    body: SingleChildScrollView(
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: width,
          child: DashboardTelemetry(
            snapshot: snapshot,
            online: online,
            onOpenPerformance: onOpen ?? () {},
            loadHistory: loadHistory,
          ),
        ),
      ),
    ),
  ),
);
