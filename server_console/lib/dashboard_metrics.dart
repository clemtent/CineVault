import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'ui_kit.dart' show decimal, diskSpace, iconBadge, tabular;

class DashboardMetrics extends StatelessWidget {
  const DashboardMetrics({
    super.key,
    required this.snapshot,
    required this.online,
    required this.onPerformance,
    required this.onLibraries,
  });

  final Json snapshot;
  final bool online;
  final VoidCallback onPerformance;
  final VoidCallback onLibraries;

  @override
  Widget build(BuildContext context) {
    final system = online ? object(snapshot['system']) : <String, dynamic>{};
    final hardware = object(snapshot['hardware']);
    final cpu = object(hardware['cpu']);
    final gpu = _primaryGraphics(snapshot);
    final history = online ? _recentHistory(snapshot) : const <Json>[];
    final used = _measure(system['ram_used']);
    final total = _measure(system['ram_total']);
    final inRate = _rate(system['download_bps']);
    final gpuLoad = online ? _percent(gpu['util']) : null;
    final gpuId = _nonempty(gpu['id']);

    List<_Sample> series(String key, double? Function(Object?) measure) => [
      for (final sample in history)
        (
          time: _measure(sample['ts'])!,
          value: key == 'gpu' && gpuId != null && sample['gpu_id'] != gpuId
              ? null
              : measure(sample[key]),
        ),
    ];

    final tiles = [
      _MetricTile(
        id: 'cpu',
        label: tr('Processeur'),
        icon: Icons.memory_outlined,
        tone: gold,
        value: _formatPercent(_percent(system['cpu'])),
        detail: _nonempty(cpu['model']),
        samples: series('cpu', _percent),
        peak: 100,
        actionLabel: tr('Ouvrir les performances'),
        onOpen: onPerformance,
      ),
      _MetricTile(
        id: 'ram',
        label: tr('Mémoire vive'),
        icon: Icons.developer_board_outlined,
        tone: blue,
        value: _formatPercent(_percent(system['ram_pct'])),
        detail: switch ((used, total)) {
          (final double value, final double capacity) when capacity > 0 =>
            '${diskSpace(value)} / ${diskSpace(capacity)}',
          (final double value, _) =>
            tr('{value} utilisés', {'value': diskSpace(value)}),
          _ => null,
        },
        samples: series('ram', _percent),
        peak: 100,
        actionLabel: tr('Ouvrir les performances'),
        onOpen: onPerformance,
      ),
      _MetricTile(
        id: 'network',
        label: tr('Envoi réseau'),
        icon: Icons.wifi_outlined,
        tone: green,
        value: _formatRate(_rate(system['upload_bps'])),
        detail: inRate == null
            ? null
            : tr('{rate} en réception', {'rate': _formatRate(inRate)}),
        samples: series('upload', _rate),
        actionLabel: tr('Ouvrir les performances'),
        onOpen: onPerformance,
      ),
      if (gpu.isNotEmpty)
        _MetricTile(
          id: 'gpu',
          label: tr('Carte graphique'),
          icon: Icons.monitor_outlined,
          tone: goldDeep,
          value: _formatPercent(gpuLoad),
          detail: _nonempty(gpu['name']),
          samples: series('gpu', _percent),
          peak: 100,
          actionLabel: tr('Ouvrir les performances'),
          onOpen: onPerformance,
        )
      else
        _storageTile(),
    ];

    return LayoutBuilder(
      builder: (context, bounds) {
        const gap = 12.0;
        final columns = switch (bounds.maxWidth) {
          >= 890 => 4,
          >= 350 => 2,
          _ => 1,
        };
        final tileWidth = (bounds.maxWidth - (columns - 1) * gap) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final tile in tiles) SizedBox(width: tileWidth, child: tile),
          ],
        );
      },
    );
  }

  Widget _storageTile() {
    final disk = online
        ? object(object(snapshot['catalog'])['local_disk'])
        : <String, dynamic>{};
    final free = _measure(disk['free']);
    final total = _measure(disk['total']);
    final usedRatio =
        free != null && total != null && total > 0 && free <= total
        ? (total - free) / total
        : null;
    final root = _nonempty(disk['root']);
    final detail = switch ((total, root)) {
      (final double capacity, final String volume) when capacity > 0 =>
        tr('{volume} · {total} au total', {
          'volume': volume,
          'total': diskSpace(capacity),
        }),
      (final double capacity, _) when capacity > 0 =>
        tr('{total} au total', {'total': diskSpace(capacity)}),
      (_, final String volume) => volume,
      _ => null,
    };
    return _MetricTile(
      id: 'storage',
      label: tr('Stockage libre'),
      icon: Icons.storage_rounded,
      tone: usedRatio != null && usedRatio >= .9 ? warning : blue,
      value: free == null ? '—' : diskSpace(free),
      detail: detail,
      ratio: usedRatio,
      actionLabel: tr('Ouvrir les bibliothèques'),
      onOpen: onLibraries,
    );
  }
}

typedef _Sample = ({double time, double? value});

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.id,
    required this.label,
    required this.icon,
    required this.tone,
    required this.value,
    required this.detail,
    required this.actionLabel,
    required this.onOpen,
    this.samples = const [],
    this.peak,
    this.ratio,
  });

  final String id;
  final String label;
  final IconData icon;
  final Color tone;
  final String value;
  final String? detail;
  final String actionLabel;
  final VoidCallback onOpen;
  final List<_Sample> samples;
  final double? peak;
  final double? ratio;

  @override
  Widget build(BuildContext context) {
    const corners = BorderRadius.all(Radius.circular(radiusMd));
    final hasHistory = samples.any((sample) => sample.value != null);
    final usage = ratio;
    return Tooltip(
      message: actionLabel,
      child: Material(
        key: ValueKey('dashboard-metric-$id'),
        color: panel,
        borderRadius: corners,
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [tone.withValues(alpha: .075), Colors.transparent],
            ),
            borderRadius: corners,
            border: Border.all(color: lineSoft),
          ),
          child: InkWell(
            onTap: onOpen,
            mouseCursor: SystemMouseCursors.click,
            hoverColor: tone.withValues(alpha: .045),
            focusColor: tone.withValues(alpha: .14),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      iconBadge(icon, tone, size: 28),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.arrow_outward_rounded,
                        size: 13,
                        color: subtle,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFeatures: tabular,
                      color: foreground,
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -.6,
                      height: 1.05,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (detail case final description?)
                    Text(
                      description,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: subtle, fontSize: 12),
                    )
                  else
                    SizedBox(
                      height: MediaQuery.textScalerOf(context).scale(14),
                    ),
                  const SizedBox(height: 7),
                  if (usage != null)
                    SizedBox(
                      height: 29,
                      child: Center(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(radiusXs),
                          child: LinearProgressIndicator(
                            semanticsLabel: tr('Espace disque utilisé'),
                            value: usage,
                            minHeight: 4,
                            color: tone,
                            backgroundColor: lineSoft,
                          ),
                        ),
                      ),
                    )
                  else if (hasHistory)
                    ExcludeSemantics(
                      child: SizedBox(
                        width: double.infinity,
                        height: 29,
                        child: CustomPaint(
                          key: ValueKey('dashboard-spark-$id'),
                          painter: _SparkPainter(samples, tone, peak),
                        ),
                      ),
                    )
                  else
                    const SizedBox(height: 29),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SparkPainter extends CustomPainter {
  const _SparkPainter(this.samples, this.color, this.peak);

  final List<_Sample> samples;
  final Color color;
  final double? peak;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 5 || size.height < 5 || samples.isEmpty) return;
    final plot = Rect.fromLTRB(2, 2, size.width - 2, size.height - 2);
    final start = samples.first.time;
    final span = samples.last.time - start;
    final maxValue =
        peak ??
        samples.fold(1.0, (max, point) => math.max(max, point.value ?? 0)) *
            1.15;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final shade = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [color.withValues(alpha: .17), color.withValues(alpha: .015)],
      ).createShader(plot);
    final dot = Paint()..color = color;
    final segment = <Offset>[];
    void drawSegment() {
      if (segment.isEmpty) return;
      if (segment.length == 1) {
        canvas.drawCircle(segment.first, 1.6, dot);
      } else {
        final curve = Path()..addPolygon(segment, false);
        final area = Path.from(curve)
          ..lineTo(segment.last.dx, plot.bottom)
          ..lineTo(segment.first.dx, plot.bottom)
          ..close();
        canvas.drawPath(area, shade);
        canvas.drawPath(curve, stroke);
      }
      segment.clear();
    }

    double? lastTime;
    for (final sample in samples) {
      final value = sample.value;
      if (value == null || (lastTime != null && sample.time - lastTime > 8)) {
        drawSegment();
      }
      if (value != null) {
        final x = span <= 0
            ? plot.right
            : plot.left + plot.width * (sample.time - start) / span;
        final y =
            plot.bottom - plot.height * (value / maxValue).clamp(0.0, 1.0);
        segment.add(Offset(x, y));
      }
      lastTime = sample.time;
    }
    drawSegment();
  }

  @override
  bool shouldRepaint(_SparkPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.peak != peak ||
      !listEquals(oldDelegate.samples, samples);
}

List<Json> _recentHistory(Json snapshot) {
  final valid = objects(
    snapshot['history'],
  ).where((row) => _measure(row['ts']) != null).toList();
  if (valid.isEmpty) return valid;
  valid.sort((a, b) => (a['ts'] as num).compareTo(b['ts'] as num));
  final latest = _measure(snapshot['ts']) ?? _measure(valid.last['ts'])!;
  return valid
      .where((row) {
        final time = row['ts'] as num;
        return time >= latest - 60 && time <= latest;
      })
      .toList(growable: false);
}

Json _primaryGraphics(Json snapshot) {
  final modern = objects(snapshot['gpus']).where((row) => row.isNotEmpty);
  if (modern.isNotEmpty) return modern.first;
  final legacy = object(snapshot['gpu']);
  return legacy['present'] == true ? legacy : {};
}

double? _measure(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value.toDouble() : null;

double? _percent(Object? value) {
  final amount = _measure(value);
  return amount != null && amount <= 100 ? amount : null;
}

double? _rate(Object? value) {
  final amount = _measure(value);
  return amount == null ? null : amount / 125000;
}

String? _nonempty(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

String _formatPercent(double? value) =>
    value == null
        ? '—'
        : RegieLang.isEn
        ? '${decimal(value, 0)}%'
        : '${decimal(value, 0)} %';

String _formatRate(double? value) =>
    value == null ? '—' : '${decimal(value)} Mbit/s';
