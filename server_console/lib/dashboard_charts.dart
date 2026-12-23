import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

class DashboardTelemetry extends StatefulWidget {
  const DashboardTelemetry({
    super.key,
    required this.snapshot,
    required this.online,
    required this.onOpenPerformance,
    this.loadHistory,
  });

  final Json snapshot;
  final bool online;
  final VoidCallback onOpenPerformance;
  final Future<Json> Function(int minutes)? loadHistory;

  @override
  State<DashboardTelemetry> createState() => _DashboardTelemetryState();
}

class _DashboardTelemetryState extends State<DashboardTelemetry> {
  _ChartScope _scope = _ChartScope.network;
  int _minutes = 3;
  double? _hoverTime;
  double? _selectedTime;
  final _plotFocus = FocusNode(debugLabel: 'Historique du serveur');
  final _history = <int, Json>{};
  final _requestedAt = <int, double>{};
  final _loading = <int>{};
  final _failed = <int>{};
  int _generation = 0;

  @override
  void didUpdateWidget(covariant DashboardTelemetry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.online != widget.online ||
        oldWidget.snapshot['pid'] != widget.snapshot['pid'] ||
        (oldWidget.loadHistory == null) != (widget.loadHistory == null)) {
      _history.clear();
      _requestedAt.clear();
      _loading.clear();
      _failed.clear();
      _clearSelection();
      _generation++;
    }
    _requestHistory(_minutes);
  }

  Future<void> _requestHistory(int minutes, {bool retry = false}) async {
    final load = widget.loadHistory;
    if (minutes <= 3 ||
        !widget.online ||
        load == null ||
        _loading.contains(minutes)) {
      return;
    }
    final now =
        _timestamp(widget.snapshot['ts']) ??
        DateTime.now().millisecondsSinceEpoch / 1000;
    final last = _requestedAt[minutes];
    final refresh = minutes <= 15
        ? 30
        : minutes <= 60
        ? 60
        : 120;
    if (!retry && last != null && now >= last && now - last < refresh) return;

    final generation = _generation;
    setState(() {
      _requestedAt[minutes] = now;
      _loading.add(minutes);
      _failed.remove(minutes);
    });
    try {
      final payload = await load(minutes);
      if (payload['items'] is! List ||
          _timestamp(payload['start_ts']) == null ||
          _timestamp(payload['end_ts']) == null ||
          _reading(payload['bucket_s']) == null ||
          _reading(payload['bucket_s']) == 0) {
        throw const FormatException('Historique incomplet');
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        _history[minutes] = payload;
        _loading.remove(minutes);
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading.remove(minutes);
        _failed.add(minutes);
      });
    }
  }

  void _selectRange(int minutes) {
    if (_minutes == minutes) return;
    setState(() {
      _minutes = minutes;
      _clearSelection();
    });
    _requestHistory(minutes);
  }

  @override
  void dispose() {
    _plotFocus.dispose();
    super.dispose();
  }

  void _clearSelection() {
    _hoverTime = null;
    _selectedTime = null;
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.online ? widget.snapshot : <String, dynamic>{};
    final retained = widget.online ? _history[_minutes] : null;
    final window = _TelemetryWindow.from(snapshot, _scope, _minutes, retained);
    final highlighted = window.nearest(_hoverTime ?? _selectedTime);
    final firstPoint = highlighted ?? window.peak(first: true);
    final secondPoint = highlighted ?? window.peak(first: false);
    final firstReading = window.extended
        ? firstPoint?.firstPeak
        : highlighted == null
        ? window.firstNow
        : highlighted.first;
    final secondReading = window.extended
        ? secondPoint?.secondPeak
        : highlighted == null
        ? window.secondNow
        : highlighted.second;
    final memory = window.extended
        ? secondPoint?.peakMemory
        : highlighted == null
        ? window.memoryNow
        : highlighted.memory;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: panel,
        border: Border.all(color: line),
        borderRadius: BorderRadius.circular(radiusLg),
      ),
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                iconBadge(Icons.show_chart_rounded, accent, size: 34),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    tr('Activité du serveur'),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey('dashboard-detailed-performance'),
                  onPressed: widget.onOpenPerformance,
                  style: TextButton.styleFrom(foregroundColor: gold),
                  icon: const Icon(Icons.arrow_outward_rounded, size: 14),
                  label: Text(tr('Performances')),
                ),
              ],
            ),
            const SizedBox(height: 11),
            _chartControls(window),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _legend(
                    '${window.scope.first}${window.extended ? tr(' · pic') : ''}',
                    window.scope.format(firstReading),
                    window.scope.primary,
                    at: window.extended ? firstPoint?.firstPeakAt : null,
                  ),
                ),
                Expanded(
                  child: _legend(
                    '${window.scope.second}${window.extended ? tr(' · pic') : ''}',
                    window.scope.format(secondReading),
                    window.scope.secondary,
                    at: window.extended ? secondPoint?.secondPeakAt : null,
                    memory: memory,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 13),
            _chart(window, highlighted),
            if (widget.online && window.extended && retained != null) ...[
              const SizedBox(height: 8),
              _historyCaption(window),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chartControls(_TelemetryWindow window) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 10,
    runSpacing: 7,
    children: [
      Wrap(
        spacing: 5,
        runSpacing: 4,
        children: [
          for (final scope in _ChartScope.values)
            if (scope != _ChartScope.graphics || window.hasGpu)
              _filter(
                ValueKey('dashboard-chart-${scope.name}'),
                scope.label,
                selected: window.scope == scope,
                change: () => setState(() {
                  _scope = scope;
                  _clearSelection();
                }),
              ),
        ],
      ),
      Wrap(
        spacing: 3,
        runSpacing: 4,
        children: [
          for (final minutes in const [1, 3, 15, 60, 1440])
            _filter(
              ValueKey('dashboard-range-$minutes'),
              _rangeLabel(minutes),
              selected: _minutes == minutes,
              change: () => _selectRange(minutes),
            ),
        ],
      ),
    ],
  );

  Widget _filter(
    Key key,
    String label, {
    required bool selected,
    required VoidCallback change,
  }) => ChoiceChip(
    key: key,
    selected: selected,
    showCheckmark: false,
    visualDensity: VisualDensity.compact,
    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    padding: const EdgeInsets.symmetric(horizontal: 5),
    labelPadding: const EdgeInsets.symmetric(horizontal: 4),
    labelStyle: TextStyle(
      color: selected ? gold : muted,
      fontSize: 12,
      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
    ),
    selectedColor: gold.withValues(alpha: .12),
    backgroundColor: ink.withValues(alpha: .28),
    side: BorderSide(color: selected ? gold.withValues(alpha: .26) : lineSoft),
    label: Text(label),
    onSelected: (_) => change(),
  );

  Widget _legend(
    String label,
    String value,
    Color color, {
    double? at,
    _MemoryReading? memory,
  }) => Padding(
    padding: const EdgeInsets.only(right: 6),
    child: Row(
      children: [
        Container(
          width: 3,
          height: 32,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(radiusXs),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(color: muted, fontSize: 11)),
              const SizedBox(height: 2),
              Text(
                memory?.amount ?? value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: memory != null ? 16 : 18,
                  fontWeight: FontWeight.w700,
                  fontFeatures: tabular,
                ),
              ),
              if (memory != null && (value != '—' || memory.remaining != null))
                Text(
                  [if (value != '—') value, ?memory.remaining].join(' · '),
                  style: _axisStyle,
                ),
              if (at != null)
                Text(
                  tr('à {time}', {'time': _highResolutionTime(at, _minutes)}),
                  style: _axisStyle,
                ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _historyCaption(_TelemetryWindow window) {
    final bucket = window.bucket;
    final interval = bucket >= 60
        ? '${(bucket / 60).round()} min'
        : '${bucket.round()} s';
    final known = window.knownSince;
    return Wrap(
      spacing: 12,
      runSpacing: 5,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          tr('Min. et pics par intervalle de {interval}', {
            'interval': interval,
          }),
          style: _axisStyle,
        ),
        if (known != null && known > window.from + bucket)
          Text(
            tr('Données depuis {time}', {'time': _axisTime(known, _minutes)}),
            style: _axisStyle,
          ),
        if (_failed.contains(_minutes))
          Text(
            tr('Dernière actualisation indisponible'),
            style: _axisStyle.copyWith(color: gold),
          ),
      ],
    );
  }

  Widget _emptyChart(_TelemetryWindow window) {
    final long = window.extended;
    final canLoad = widget.loadHistory != null;
    final failed = _failed.contains(_minutes);
    final loading = _loading.contains(_minutes);
    final message = !widget.online
        ? tr('Serveur hors ligne')
        : !long
        ? tr('En attente de mesures.')
        : !canLoad
        ? tr('Historique prolongé disponible après mise à jour du serveur.')
        : failed
        ? tr('Chargement de l’historique impossible.')
        : loading
        ? tr('Chargement de l’historique…')
        : tr('Aucune mesure enregistrée pour cette période.');
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (long && widget.online && loading) ...[
            const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(height: 9),
          ],
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: muted, fontSize: 13),
          ),
          if (long && widget.online && canLoad && failed)
            TextButton(
              onPressed: () => _requestHistory(_minutes, retry: true),
              child: Text(tr('Réessayer')),
            ),
        ],
      ),
    );
  }

  Widget _chart(_TelemetryWindow window, _TelemetrySample? highlighted) {
    return Container(
      height: 219,
      decoration: BoxDecoration(
        color: ink.withValues(alpha: .40),
        borderRadius: BorderRadius.circular(radiusSm),
        border: Border.all(color: lineSoft),
      ),
      padding: const EdgeInsets.fromLTRB(7, 8, 9, 7),
      child: window.samples.isEmpty
          ? _emptyChart(window)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      SizedBox(
                        width: 34,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            for (var index = 4; index >= 0; index--)
                              Text(window.axisLabel(index), style: _axisStyle),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: _interactivePlot(window, highlighted)),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.only(left: 42),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_axisTime(window.from, _minutes), style: _axisStyle),
                      if (highlighted != null)
                        Flexible(
                          child: Text(
                            window.extended
                                ? '${_axisTime(window.bucketStart(highlighted.at), _minutes)} – '
                                      '${_axisTime(window.bucketEnd(highlighted.at), _minutes)}'
                                : tr('Relevé {time}', {
                                    'time': time(highlighted.at),
                                  }),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: _axisStyle.copyWith(color: foreground),
                          ),
                        ),
                      Text(_axisTime(window.to, _minutes), style: _axisStyle),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _interactivePlot(
    _TelemetryWindow window,
    _TelemetrySample? highlighted,
  ) => LayoutBuilder(
    builder: (context, constraints) {
      double timestamp(double dx) =>
          window.from +
          (window.to - window.from) *
              (constraints.maxWidth > 0
                  ? (dx / constraints.maxWidth).clamp(0.0, 1.0)
                  : 1.0);
      return FocusableActionDetector(
        focusNode: _plotFocus,
        mouseCursor: SystemMouseCursors.precise,
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.arrowLeft): _StepSample(-1),
          SingleActivator(LogicalKeyboardKey.arrowRight): _StepSample(1),
          SingleActivator(LogicalKeyboardKey.escape): _StepSample(0),
        },
        actions: {
          _StepSample: CallbackAction<_StepSample>(
            onInvoke: (intent) {
              setState(() {
                _hoverTime = null;
                _selectedTime = intent.step == 0
                    ? null
                    : window.step(highlighted, intent.step).at;
              });
              return null;
            },
          ),
        },
        child: MouseRegion(
          onHover: (event) {
            final next = window.nearest(timestamp(event.localPosition.dx))?.at;
            if (next != _hoverTime) setState(() => _hoverTime = next);
          },
          onExit: (_) => setState(() => _hoverTime = null),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (event) {
              _plotFocus.requestFocus();
              setState(() {
                _selectedTime = window
                    .nearest(timestamp(event.localPosition.dx))
                    ?.at;
              });
            },
            child: Semantics(
              label: tr('{scope}, historique sur {range}', {
                'scope': window.scope.label,
                'range': _rangeLabel(_minutes),
              }),
              hint: tr('Parcourir les mesures avec les flèches gauche et droite'),
              value: highlighted == null
                  ? null
                  : window.extended
                  ? [
                      tr('Intervalle {start} à {end}', {
                        'start': _axisTime(
                          window.bucketStart(highlighted.at),
                          _minutes,
                        ),
                        'end': _axisTime(
                          window.bucketEnd(highlighted.at),
                          _minutes,
                        ),
                      }),
                      tr('pic {name} {value}', {
                        'name': window.scope.first,
                        'value': window.scope.format(highlighted.firstPeak),
                      }),
                      if (highlighted.firstPeakAt case final peak?)
                        tr('à {time}', {
                          'time': _highResolutionTime(peak, _minutes),
                        }),
                      tr('pic {name} {value}', {
                        'name': window.scope.second,
                        'value':
                            highlighted.peakMemory?.amount ??
                            window.scope.format(highlighted.secondPeak),
                      }),
                      if (highlighted.secondPeakAt case final peak?)
                        tr('à {time}', {
                          'time': _highResolutionTime(peak, _minutes),
                        }),
                    ].join(', ')
                  : '${time(highlighted.at)}, ${window.scope.first} ${window.scope.format(highlighted.first)}, '
                        '${window.scope.second} ${highlighted.memory?.amount ?? window.scope.format(highlighted.second)}',
              child: RepaintBoundary(
                child: CustomPaint(
                  key: const ValueKey('dashboard-telemetry-plot'),
                  painter: _TelemetryPainter(window, highlighted),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

const _axisStyle = TextStyle(
  color: subtle,
  fontSize: 10,
  fontFeatures: tabular,
);

String _rangeLabel(int minutes) =>
    minutes >= 60 ? '${minutes ~/ 60} h' : '$minutes min';

String _axisTime(double ts, int minutes) {
  if (minutes <= 3) return time(ts);
  final date = DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
  final clock = '${_pad(date.hour)}:${_pad(date.minute)}';
  return minutes >= 1440 ? '${_dayMonth(date)} $clock' : clock;
}

String _highResolutionTime(double ts, int minutes) {
  if (minutes < 1440) return time(ts);
  final date = DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
  return '${_dayMonth(date)} ${time(ts)}';
}

String _pad(int value) => value.toString().padLeft(2, '0');

/// « 14/12 » en français ; « Dec 14 » en anglais (pas d'ambiguïté jour/mois).
String _dayMonth(DateTime date) => RegieLang.isEn
    ? '${cvMonthName(date.month, short: true)} ${date.day}'
    : '${_pad(date.day)}/${_pad(date.month)}';

class _StepSample extends Intent {
  const _StepSample(this.step);
  final int step;
}

enum _ChartScope {
  network('Mbit/s', accent, blue),
  system('%', accent, green),
  disks('Mo/s', blue, accent),
  graphics('%', green, blue);

  const _ChartScope(this.unit, this.primary, this.secondary);
  final String unit;
  final Color primary;
  final Color secondary;

  String get label => switch (this) {
    network => tr('Réseau'),
    system => tr('Système'),
    disks => tr('Disques'),
    graphics => 'GPU',
  };

  String get first => switch (this) {
    network => tr('Envoi'),
    system => tr('Processeur'),
    // « Lecture » = lecture disque ici (pas la lecture d'un média) : anglais explicite.
    disks => RegieLang.isEn ? 'Read' : 'Lecture',
    graphics => tr('Charge GPU'),
  };

  String get second => switch (this) {
    network => tr('Réception'),
    system => tr('Mémoire vive'),
    disks => tr('Écriture'),
    graphics => tr('Mémoire dédiée'),
  };

  bool get isPercent => unit == '%';

  (String, String) get keys => switch (this) {
    network => ('upload', 'download'),
    system => ('cpu', 'ram'),
    disks => ('disk_read', 'disk_write'),
    graphics => ('gpu', 'vram'),
  };

  String format(double? value) =>
      value == null
      ? '—'
      : isPercent && RegieLang.isEn
      ? '${decimal(value, 0)}%'
      : '${decimal(value, isPercent ? 0 : 1)} ${cvUnit(unit)}';

  (double?, double?) latest(Json snapshot, Json gpu, double? memory) {
    final systemData = object(snapshot['system']);
    return switch (this) {
      network => (
        _megabits(systemData['upload_bps']),
        _megabits(systemData['download_bps']),
      ),
      system => (
        _percentage(systemData['cpu']),
        _percentage(systemData['ram_pct']),
      ),
      disks => (
        _megabytes(snapshot['disk_read_bps']),
        _megabytes(snapshot['disk_write_bps']),
      ),
      graphics => (_percentage(gpu['util']), _ratio(memory, _usedVram(gpu))),
    };
  }

  (double?, double?) sample(Json measure, double? memory) => switch (this) {
    network => (_megabits(measure['upload']), _megabits(measure['download'])),
    system => (_percentage(measure['cpu']), _percentage(measure['ram'])),
    disks => (
      _megabytes(measure['disk_read']),
      _megabytes(measure['disk_write']),
    ),
    graphics => (
      _percentage(measure['gpu']),
      _ratio(memory, _reading(measure['vram'])),
    ),
  };

  _MemoryReading? currentMemory(Json snapshot, Json gpu, double? capacity) {
    final host = object(snapshot['system']);
    final available = object(
      object(snapshot['hardware'])['memory'],
    )['available_bytes'];
    return switch (this) {
      system => _MemoryReading.read(
        _reading(host['ram_used']),
        _reading(host['ram_total']),
        available: _reading(available) ?? _reading(host['ram_available']),
      ),
      graphics => _MemoryReading.video(_usedVram(gpu), capacity),
      _ => null,
    };
  }

  _MemoryReading? sampleMemory(Json row, double? gpuCapacity) => switch (this) {
    system => _MemoryReading.read(
      _reading(row['ram_used']),
      _reading(row['ram_total']),
      available: _reading(row['ram_available']),
      estimatedRate: _percentage(row['ram']),
    ),
    graphics => _MemoryReading.video(_reading(row['vram']), gpuCapacity),
    _ => null,
  };

  _MemoryReading? peakMemory(
    Json row,
    Json low,
    Json high,
    Json peaks,
    double? gpuCapacity,
  ) {
    if (this == graphics) {
      return _MemoryReading.video(_reading(high['vram']), gpuCapacity);
    }
    if (this != system) return null;
    final ramPeakAt = _timestamp(peaks['ram']);
    if (ramPeakAt == null) return null;
    final sampled = object(row['value_ts']);
    final capacity = _reading(row['ram_total']);
    final constantCapacity =
        capacity != null &&
        low['ram_total'] == capacity &&
        high['ram_total'] == capacity;
    final total =
        constantCapacity || _timestamp(sampled['ram_total']) == ramPeakAt
        ? capacity
        : null;
    final used = ramPeakAt == _timestamp(peaks['ram_used'])
        ? _reading(high['ram_used'])
        : ramPeakAt == _timestamp(sampled['ram_used'])
        ? _reading(row['ram_used'])
        : null;
    final available = ramPeakAt == _timestamp(sampled['ram_available'])
        ? _reading(row['ram_available'])
        : null;
    return _MemoryReading.read(
      used,
      total,
      available: available,
      estimatedRate: _percentage(high['ram']),
    );
  }
}

class _MemoryReading {
  const _MemoryReading(
    this.used,
    this.total,
    this.available, {
    required this.gpu,
    required this.estimated,
  });

  static _MemoryReading? read(
    double? used,
    double? total, {
    double? available,
    double? estimatedRate,
  }) {
    final estimated = used == null && total != null && estimatedRate != null;
    final amount = used ?? (estimated ? total * estimatedRate / 100 : null);
    if (amount == null) return null;
    return _MemoryReading(
      amount,
      total,
      available,
      gpu: false,
      estimated: estimated,
    );
  }

  static _MemoryReading? video(double? usedMiB, double? totalMiB) {
    if (usedMiB == null) return null;
    final used = usedMiB * 1048576;
    final total = totalMiB == null ? null : totalMiB * 1048576;
    final available = total == null || total <= 0
        ? null
        : math.max(0.0, total - used);
    return _MemoryReading(used, total, available, gpu: true, estimated: false);
  }

  final double used;
  final double? total;
  final double? available;
  final bool gpu;
  final bool estimated;

  String _format(double amount) =>
      gpu ? cvDecimalText(bytes(amount).replaceAll('.', ',')) : diskSpace(amount);

  String get amount {
    final capacity = total;
    final usage = '${estimated ? '≈ ' : ''}${_format(used)}';
    return capacity == null ? usage : '$usage / ${_format(capacity)}';
  }

  String? get remaining {
    final remaining = available;
    return remaining == null
        ? null
        : gpu
        ? tr('{amount} libres', {'amount': _format(remaining)})
        : tr('{amount} disponibles', {'amount': _format(remaining)});
  }
}

double? _reading(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value.toDouble() : null;

double? _timestamp(Object? value) {
  final stamp = _reading(value);
  return stamp != null && stamp > 0 && stamp < 253402300800 ? stamp : null;
}

double? _percentage(Object? value) => _reading(value)?.clamp(0.0, 100.0);
double? _megabits(Object? value) => _scaled(value, 125000);
double? _megabytes(Object? value) => _scaled(value, 1000000);

double? _usedVram(Json gpu) =>
    _reading(gpu['mem_used']) ?? _mib(gpu['dedicated_used_bytes']);
double? _mib(Object? value) => _scaled(value, 1048576);

double? _scaled(Object? value, double divisor) {
  final valid = _reading(value);
  return valid == null ? null : valid / divisor;
}

double? _ratio(double? capacity, double? usage) =>
    capacity == null || capacity <= 0 || usage == null
    ? null
    : (usage / capacity * 100).clamp(0.0, 100.0);

class _TelemetrySample {
  const _TelemetrySample({
    required this.at,
    this.first,
    this.second,
    this.firstLow,
    this.secondLow,
    this.firstPeak,
    this.secondPeak,
    this.firstPeakAt,
    this.secondPeakAt,
    this.memory,
    this.peakMemory,
  });

  final double at;
  final double? first;
  final double? second;
  final double? firstLow;
  final double? secondLow;
  final double? firstPeak;
  final double? secondPeak;
  final double? firstPeakAt;
  final double? secondPeakAt;
  final _MemoryReading? memory;
  final _MemoryReading? peakMemory;

  bool get visible =>
      first != null ||
      second != null ||
      firstPeak != null ||
      secondPeak != null ||
      memory != null ||
      peakMemory != null;
}

class _TelemetryWindow {
  const _TelemetryWindow({
    required this.scope,
    required this.hasGpu,
    required this.samples,
    required this.from,
    required this.to,
    required this.firstNow,
    required this.secondNow,
    required this.memoryNow,
    required this.ceiling,
    required this.extended,
    required this.bucket,
    required this.knownSince,
  });

  factory _TelemetryWindow.from(
    Json snapshot,
    _ChartScope selected,
    int minutes,
    Json? retained,
  ) {
    final extended = minutes > 3;
    final gpu =
        objects(snapshot['gpus']).firstOrNull ?? object(snapshot['gpu']);
    final memory =
        _reading(gpu['mem_total']) ?? _mib(gpu['dedicated_total_bytes']);
    final recent = objects(snapshot['history']);
    final records = extended ? objects(retained?['items']) : recent;
    final bucket = _reading(retained?['bucket_s']) ?? 0;
    final gpuId = gpu['id'];
    bool sameGpu(Json row) => gpuId == null || row['gpu_id'] == gpuId;
    final (gpuLoad, vram) = _ChartScope.graphics.latest(snapshot, gpu, memory);
    final hasGpu =
        gpuLoad != null ||
        vram != null ||
        _usedVram(gpu) != null ||
        [...recent, if (extended) ...records].any(
          (row) =>
              sameGpu(row) &&
              (_percentage(row['gpu']) != null ||
                  _reading(row['vram']) != null),
        );
    final scope = !hasGpu && selected == _ChartScope.graphics
        ? _ChartScope.network
        : selected;
    final (firstNow, secondNow) = scope.latest(snapshot, gpu, memory);
    final end =
        _timestamp(retained?['end_ts']) ??
        recent.fold<double>(_timestamp(snapshot['ts']) ?? 0, (a, row) {
          return math.max(a, _timestamp(row['ts']) ?? 0);
        });
    final start =
        _timestamp(retained?['start_ts']) ?? math.max(0.0, end - minutes * 60);
    final points = <double, _TelemetrySample>{};
    for (final record in records) {
      final at = _timestamp(record['ts']);
      if (at == null ||
          at < start ||
          at > end ||
          (scope == _ChartScope.graphics && !sameGpu(record))) {
        continue;
      }
      final measuredCapacity = _reading(record['vram_total']) ?? memory;
      final (first, second) = scope.sample(record, measuredCapacity);
      final low = object(record['min']);
      final high = object(record['max']);
      final peaks = object(record['peak_ts']);
      final (firstLow, secondLow) = scope.sample(low, measuredCapacity);
      final (firstPeak, secondPeak) = scope.sample(high, measuredCapacity);
      final (firstKey, secondKey) = scope.keys;
      points[at] = _TelemetrySample(
        at: at,
        first: first,
        second: second,
        firstLow: firstLow,
        secondLow: secondLow,
        firstPeak: firstPeak,
        secondPeak: secondPeak,
        firstPeakAt: _timestamp(peaks[firstKey]),
        secondPeakAt: _timestamp(peaks[secondKey]),
        memory: scope.sampleMemory(record, measuredCapacity),
        peakMemory: scope.peakMemory(
          record,
          low,
          high,
          peaks,
          measuredCapacity,
        ),
      );
    }
    final samples = points.values.toList()
      ..sort((a, b) => a.at.compareTo(b.at));
    final maxValue = samples.fold<double>(
      0,
      (maxValue, point) => math.max(
        maxValue,
        math.max(
          point.firstPeak ?? point.first ?? 0,
          point.secondPeak ?? point.second ?? 0,
        ),
      ),
    );
    return _TelemetryWindow(
      scope: scope,
      hasGpu: hasGpu,
      samples: samples.any((sample) => sample.visible) ? samples : const [],
      from: start,
      to: end,
      firstNow: firstNow,
      secondNow: secondNow,
      memoryNow: scope.currentMemory(snapshot, gpu, memory),
      ceiling: scope.isPercent ? 100 : _niceCeiling(maxValue),
      extended: extended,
      bucket: bucket,
      knownSince: _timestamp(retained?['known_since']),
    );
  }

  final _ChartScope scope;
  final bool hasGpu;
  final List<_TelemetrySample> samples;
  final double from;
  final double to;
  final double? firstNow;
  final double? secondNow;
  final _MemoryReading? memoryNow;
  final double ceiling;
  final bool extended;
  final double bucket;
  final double? knownSince;

  double bucketStart(double at) =>
      bucket <= 0 ? at : math.max(from, (at / bucket).floor() * bucket);
  double bucketEnd(double at) =>
      bucket <= 0 ? at : math.min(to, ((at / bucket).floor() + 1) * bucket);

  _TelemetrySample? peak({required bool first}) {
    if (!extended) return null;
    _TelemetrySample? maximum;
    double? maximumReading;
    for (final sample in samples) {
      final peak = first
          ? sample.firstPeak
          : scope == _ChartScope.graphics
          ? sample.peakMemory?.used
          : sample.secondPeak;
      if (peak == null) continue;
      if (maximumReading == null || peak >= maximumReading) {
        maximum = sample;
        maximumReading = peak;
      }
    }
    return maximum;
  }

  String axisLabel(int tick) {
    if (tick == 0) return '0';
    final step = ceiling / 4;
    final value = step * tick;
    if (value >= 1000) {
      return '${decimal(value / 1000, value % 1000 == 0 ? 0 : 1)} k';
    }
    if (value % 1 == 0) return decimal(value, 0);
    final digits = step <= 0
        ? 1
        : (1 - (math.log(step) / math.ln10).floor()).clamp(1, 4);
    return decimal(value, digits);
  }

  _TelemetrySample? nearest(double? at) {
    if (at == null || at < from || at > to) return null;
    _TelemetrySample? closest;
    for (final sample in samples) {
      if (!sample.visible) continue;
      if (extended) {
        if (bucketStart(at) == bucketStart(sample.at)) return sample;
        continue;
      }
      if (closest == null ||
          (sample.at - at).abs() <= (closest.at - at).abs()) {
        closest = sample;
      }
    }
    return closest;
  }

  _TelemetrySample step(_TelemetrySample? current, int delta) {
    final visible = samples.where((sample) => sample.visible).toList();
    final index = current == null
        ? visible.length
        : visible.indexOf(current) + delta;
    return visible[index.clamp(0, visible.length - 1)];
  }
}

double _niceCeiling(double peak) {
  if (peak <= 0) return 1;
  final target = peak / 4;
  if (target <= 0) return 1;
  final scale = math.pow(10, (math.log(target) / math.ln10).floor()).toDouble();
  for (final step in const [1.0, 2.0, 2.5, 5.0, 10.0]) {
    if (step * scale >= target) return step * scale * 4;
  }
  return peak;
}

class _TelemetryPainter extends CustomPainter {
  const _TelemetryPainter(this.window, this.highlighted);

  final _TelemetryWindow window;
  final _TelemetrySample? highlighted;

  @override
  void paint(Canvas canvas, Size size) {
    const inset = 6.0;
    if (size.height < inset * 2 ||
        size.width <= 0 ||
        window.to <= window.from) {
      return;
    }
    final chart = Rect.fromLTRB(0, inset, size.width, size.height - inset);
    final grid = Paint()..color = lineSoft;
    final faintGrid = Paint()..color = lineSoft.withValues(alpha: .60);
    for (var tick = 0; tick <= 4; tick++) {
      final y = chart.top + chart.height * tick / 4;
      final x = chart.width * tick / 4;
      canvas.drawLine(Offset(0, y), Offset(chart.right, y), grid);
      canvas.drawLine(Offset(x, chart.top), Offset(x, chart.bottom), faintGrid);
    }

    double xAt(double at) =>
        chart.width * (at - window.from) / (window.to - window.from);
    double yAt(double value) =>
        chart.bottom - value / window.ceiling * chart.height;

    canvas.save();
    canvas.clipRect(chart.inflate(3));
    void drawEnvelope(
      Color color,
      double? Function(_TelemetrySample) lower,
      double? Function(_TelemetrySample) upper,
    ) {
      if (!window.extended) return;
      final fill = Paint()..color = color.withValues(alpha: .16);
      final peak = Paint()..color = color.withValues(alpha: .70);
      for (final sample in window.samples) {
        final high = upper(sample);
        if (high == null) continue;
        final low = lower(sample);
        final left = xAt(window.bucketStart(sample.at));
        final right = xAt(window.bucketEnd(sample.at));
        final top = yAt(high);
        final bottom = low == null ? top : yAt(low);
        if (bottom > top) {
          canvas.drawRect(Rect.fromLTRB(left, top, right, bottom), fill);
        }
        canvas.drawLine(Offset(left, top), Offset(right, top), peak);
      }
    }

    void drawSeries(Color color, double? Function(_TelemetrySample) value) {
      final path = Path();
      final fill = Path();
      final singles = <Offset>[];
      Offset? previous;
      double? previousTime;
      var length = 0;
      void finish() {
        if (previous == null) return;
        if (length >= 2) {
          fill.lineTo(previous!.dx, chart.bottom);
          fill.close();
        } else {
          singles.add(previous!);
        }
        previous = null;
        previousTime = null;
        length = 0;
      }

      for (final sample in window.samples) {
        final measurement = value(sample);
        if (measurement == null) {
          finish();
          continue;
        }
        if (previousTime != null) {
          final gap = window.extended
              ? window.bucketStart(sample.at) -
                        window.bucketStart(previousTime!) >
                    window.bucket * 1.5
              : sample.at - previousTime! > 12;
          if (gap) finish();
        }
        final point = Offset(xAt(sample.at), yAt(measurement));
        if (previous == null) {
          path.moveTo(point.dx, point.dy);
          fill.moveTo(point.dx, chart.bottom);
        } else {
          path.lineTo(point.dx, point.dy);
        }
        fill.lineTo(point.dx, point.dy);
        previous = point;
        previousTime = sample.at;
        length++;
      }
      finish();
      canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              color.withValues(alpha: window.extended ? .07 : .23),
              color.withValues(alpha: .015),
            ],
          ).createShader(chart),
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = 1.8
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      final dot = Paint()..color = color;
      for (final point in singles) {
        canvas.drawCircle(point, 2, dot);
      }
    }

    drawEnvelope(
      window.scope.secondary,
      (row) => row.secondLow,
      (row) => row.secondPeak,
    );
    drawEnvelope(
      window.scope.primary,
      (row) => row.firstLow,
      (row) => row.firstPeak,
    );
    drawSeries(window.scope.secondary, (row) => row.second);
    drawSeries(window.scope.primary, (row) => row.first);
    if (highlighted case final point?) {
      if (window.extended) {
        final left = xAt(window.bucketStart(point.at));
        final right = xAt(window.bucketEnd(point.at));
        canvas.drawRect(
          Rect.fromLTRB(left, chart.top, right, chart.bottom),
          Paint()..color = muted.withValues(alpha: .17),
        );
      } else {
        final x = xAt(point.at);
        canvas.drawLine(
          Offset(x, chart.top),
          Offset(x, chart.bottom),
          Paint()..color = muted,
        );
      }
      for (final (value, at, color) in [
        (
          window.extended ? point.firstPeak : point.first,
          point.firstPeakAt,
          window.scope.primary,
        ),
        (
          window.extended ? point.secondPeak : point.second,
          point.secondPeakAt,
          window.scope.secondary,
        ),
      ]) {
        if (value == null) continue;
        final center = Offset(xAt(at ?? point.at), yAt(value));
        canvas.drawCircle(center, 4.5, Paint()..color = ink);
        canvas.drawCircle(center, 3, Paint()..color = color);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TelemetryPainter oldDelegate) =>
      oldDelegate.window != window || oldDelegate.highlighted != highlighted;
}
