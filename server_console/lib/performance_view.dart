import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'controller.dart' show Json, object, objects;
import 'i18n.dart';
import 'regie_theme.dart' as theme;
import 'ui_kit.dart'
    show GraphPainter, NetworkHistoryChart, decimal, diskSpace, laneName, time;

enum _Scope {
  hardware(Icons.memory_rounded),
  network(Icons.swap_vert_rounded),
  disks(Icons.storage_rounded),
  service(Icons.dns_outlined);

  const _Scope(this.icon);
  final IconData icon;

  String get title => switch (this) {
    hardware => tr('Matériel'),
    network => tr('Réseau'),
    disks => tr('Disques'),
    service => tr('Service CinéVault'),
  };
}

class DetailedTelemetry extends StatefulWidget {
  const DetailedTelemetry({super.key, required this.snapshot});

  final Json snapshot;

  @override
  State<DetailedTelemetry> createState() => _DetailedTelemetryState();
}

class _DetailedTelemetryState extends State<DetailedTelemetry> {
  _Scope scope = _Scope.hardware;
  int minutes = 3;

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.snapshot;
    if (snapshot.isEmpty) {
      return _Panel(
        title: tr('Performances de cet ordinateur'),
        icon: Icons.monitor_heart_outlined,
        child: _Note(
          tr('Les mesures apparaîtront quand le serveur sera en ligne.'),
        ),
      );
    }

    final system = object(snapshot['system']);
    final hardware = object(snapshot['hardware']);
    final cpu = object(hardware['cpu']);
    final memory = object(hardware['memory']);
    final host = object(hardware['host']);
    final legacyGpu = object(snapshot['gpu']);
    final adapters = _graphicsAdapters(snapshot['gpus'], legacyGpu);
    final primaryId = _text(legacyGpu['id']);
    final primaryGpu = adapters.isEmpty
        ? const <String, dynamic>{}
        : adapters.firstWhere(
            (adapter) => primaryId != null && adapter['id'] == primaryId,
            orElse: () => adapters.first,
          );
    final http = object(snapshot['http']);
    final localDisk = object(object(snapshot['catalog'])['local_disk']);

    final sampledAt = _number(snapshot['ts']);
    final history = [
      for (final row in objects(snapshot['history']))
        if (_number(row['ts']) case final double ts
            when ts > 0 &&
                (sampledAt == null || ts >= sampledAt - minutes * 60))
          row,
    ];
    final free = _number(localDisk['free']);
    final total = _number(localDisk['total']);
    final cores = _number(cpu['logical_cores']);
    final diskName = _text(localDisk['root']);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Panel(
          title: _text(system['hostname']) ?? tr('Cet ordinateur'),
          icon: Icons.monitor_heart_outlined,
          tone: theme.accent,
          subtitle: [
            if (_text(host['os']) case final String os) os,
            if (_text(host['architecture']) case final String arch) arch,
            if (sampledAt != null)
              tr('Mesuré à {time}', {'time': time(sampledAt)}),
          ].join(' · '),
          child: _Facts([
            (tr('PC démarré depuis'), _uptime(host['uptime_seconds'])),
            (tr('Serveur démarré depuis'), _uptime(snapshot['uptime'])),
            (tr('Mémoire du serveur'), _size(system['process_ram'])),
            (tr('Threads du serveur'), _count(system['threads'])),
          ]),
        ),
        const SizedBox(height: 14),
        _Grid(
          desktopColumns: 4,
          tileWidth: 165,
          children: [
            _Summary(
              label: tr('Processeur'),
              value: _percent(system['cpu']),
              detail: cores == null
                  ? tr('Charge totale')
                  : tr('{n} processeurs logiques', {'n': cores.toInt()}),
              icon: Icons.developer_board_outlined,
              tone: theme.accent,
              ratio: _ratio(system['cpu']),
            ),
            _Summary(
              label: tr('Mémoire vive'),
              value: _percent(system['ram_pct']),
              detail:
                  _number(system['ram_used']) != null &&
                      _number(system['ram_total']) != null
                  ? '${_size(system['ram_used'])} / ${_size(system['ram_total'])}'
                  : tr('Utilisation système'),
              icon: Icons.memory_rounded,
              tone: theme.blue,
              ratio: _ratio(system['ram_pct']),
            ),
            _Summary(
              label: tr('Envoi réseau'),
              value: _networkRate(system['upload_bps']),
              detail: tr('↓ {rate} en réception', {
                'rate': _networkRate(system['download_bps']),
              }),
              icon: Icons.arrow_upward_rounded,
              tone: theme.green,
            ),
            _Summary(
              label: tr('Stockage libre'),
              value: _size(localDisk['free']),
              detail: [
                if (diskName != null) diskName,
                if (total != null) tr('sur {total}', {'total': diskSpace(total)}),
              ].join(' · '),
              icon: Icons.storage_rounded,
              tone: theme.blue,
              ratio: free == null || total == null || total == 0
                  ? null
                  : (1 - free / total).clamp(0.0, 1.0),
            ),
          ],
        ),
        const SizedBox(height: 22),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in _Scope.values)
              ChoiceChip(
                key: ValueKey('perf-${option.name}'),
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(option.icon, size: 16),
                    const SizedBox(width: 7),
                    Text(option.title),
                  ],
                ),
                selected: scope == option,
                onSelected: (_) => setState(() => scope = option),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (scope == _Scope.service) ...[
          _charts(history, primaryGpu, http, adapters.length > 1),
          const SizedBox(height: 14),
        ],
        switch (scope) {
          _Scope.hardware => _hardware(system, cpu, memory, adapters),
          _Scope.network => _network(system, history),
          _Scope.disks => _disks(localDisk),
          _Scope.service => _service(http),
        },
        if (scope == _Scope.hardware || scope == _Scope.disks) ...[
          const SizedBox(height: 20),
          _charts(history, primaryGpu, http, adapters.length > 1),
        ],
      ],
    );
  }

  Widget _hardware(Json system, Json cpu, Json memory, List<Json> adapters) {
    final rawLoads = cpu['loads_percent'];
    final loads = <(int, double)>[
      if (rawLoads is List)
        for (final (index, raw) in rawLoads.indexed)
          if (_number(raw) case final double value when value <= 100)
            (index, value),
    ];
    final swapTotal = _number(memory['swap_total_bytes']);
    return _Stack([
      _Panel(
        title: tr('Processeur'),
        icon: Icons.developer_board_outlined,
        subtitle: _text(cpu['model']),
        tone: theme.accent,
        child: _Stack([
          _Facts([
            (tr('Charge globale'), _percent(system['cpu'])),
            (tr('Cœurs physiques'), _count(cpu['physical_cores'])),
            (tr('Processeurs logiques'), _count(cpu['logical_cores'])),
            if (cpu['current_mhz'] != null)
              (tr('Fréquence actuelle'), _frequency(cpu['current_mhz'])),
            if (cpu['nominal_mhz'] != null)
              (tr('Fréquence nominale'), _frequency(cpu['nominal_mhz'])),
            if (cpu['temperature_c'] != null)
              (tr('Température'), _temperature(cpu['temperature_c'])),
          ]),
          if (loads.isNotEmpty)
            ExpansionTile(
              key: const PageStorageKey('perf-core-details'),
              initiallyExpanded: loads.length <= 16,
              tilePadding: EdgeInsets.zero,
              title: Text(
                tr('Charge par processeur logique'),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              children: [
                _Grid(
                  desktopColumns: 6,
                  tileWidth: 130,
                  children: [
                    for (final (index, value) in loads)
                      _CoreMeter(index: index, percent: value),
                  ],
                ),
              ],
            ),
        ], gap: 8),
      ),
      _Grid(
        desktopColumns: 2,
        tileWidth: 320,
        children: [
          _Panel(
            title: tr('Mémoire et pagination'),
            icon: Icons.memory_outlined,
            tone: theme.blue,
            child: _Facts([
              (tr('Utilisée'), _size(system['ram_used'])),
              (tr('Disponible'), _size(memory['available_bytes'])),
              (tr('Totale'), _size(system['ram_total'])),
              (
                tr('Mémoire d’échange'),
                swapTotal == 0
                    ? tr('Aucune configurée')
                    : _pair(_size(memory['swap_used_bytes']), _size(swapTotal)),
              ),
            ], width: 128),
          ),
          if (adapters.isEmpty)
            _Panel(
              title: tr('Carte graphique'),
              icon: Icons.monitor_outlined,
              tone: theme.green,
              child: _Note(tr('Mesures GPU indisponibles sur ce serveur.')),
            )
          else
            for (final (index, gpu) in adapters.indexed)
              _GraphicsPanel(
                gpu: gpu,
                index: index,
                multiple: adapters.length > 1,
              ),
        ],
      ),
    ]);
  }

  Widget _network(Json system, List<Json> history) {
    final interfaces = objects(widget.snapshot['network_interfaces']);
    return _Stack([
      _Panel(
        title: tr('Trafic de cet ordinateur'),
        icon: Icons.swap_vert_rounded,
        tone: theme.green,
        action: _period(),
        child: NetworkHistoryChart(
          history: history,
          upload: system['upload_bps'],
          download: system['download_bps'],
        ),
      ),
      _Panel(
        title: tr('Interfaces réseau'),
        icon: Icons.lan_outlined,
        child: _Rows(
          empty: tr('Aucune interface n’a remonté de mesures.'),
          children: [
            for (final row in interfaces)
              _DetailRow(
                name: _text(row['name']) ?? 'Interface',
                status: switch (row['up']) {
                  true => (tr('Connectée'), theme.green),
                  false => (tr('Déconnectée'), theme.muted),
                  _ => null,
                },
                facts: [
                  (tr('Envoi'), _networkRate(row['upload_bps'])),
                  (tr('Réception'), _networkRate(row['download_bps'])),
                  if (_number(row['link_speed_mbps']) case final double speed
                      when speed > 0)
                    (tr('Lien'), '${cvDecimalText(decimal(speed, 0))} Mbit/s'),
                  if (row['mtu'] != null) ('MTU', _count(row['mtu'])),
                  (tr('Erreurs cumulées'), _count(row['errors'])),
                  (tr('Paquets perdus'), _count(row['drops'])),
                ],
              ),
          ],
        ),
      ),
    ]);
  }

  Widget _disks(Json localDisk) {
    final snapshot = widget.snapshot;
    final physical = objects(snapshot['physical_disks']);
    final free = _number(localDisk['free']);
    final total = _number(localDisk['total']);
    return _Stack([
      _Panel(
        title: tr('Stockage de l’hôte'),
        icon: Icons.storage_rounded,
        subtitle: _text(localDisk['root']),
        tone: theme.blue,
        child: _Facts([
          (tr('Lecture totale'), _diskRate(snapshot['disk_read_bps'])),
          (tr('Écriture totale'), _diskRate(snapshot['disk_write_bps'])),
          (tr('Capacité du volume'), _size(total)),
          (tr('Espace libre'), _size(free)),
          (
            tr('Espace utilisé'),
            _size(free == null || total == null ? null : total - free),
          ),
        ]),
      ),
      _Panel(
        title: tr('Disques physiques'),
        icon: Icons.sd_storage_outlined,
        subtitle: tr('Activité de tous les processus de cet ordinateur'),
        child: _Rows(
          empty: tr('Aucun disque physique n’a remonté de mesures.'),
          children: [
            for (final row in physical)
              _DetailRow(
                name: _text(row['name']) ?? tr('Disque physique'),
                facts: [
                  (_readLabel, _diskRate(row['read_bps'])),
                  (tr('Écriture'), _diskRate(row['write_bps'])),
                  (tr('Lectures par seconde'), _count(row['reads'])),
                  (tr('Écritures par seconde'), _count(row['writes'])),
                  if (row['busy_percent'] != null)
                    (tr('Temps actif'), _percent(row['busy_percent'])),
                  if (row['read_latency_ms'] != null)
                    (tr('Latence lecture'), _milliseconds(row['read_latency_ms'])),
                  if (row['write_latency_ms'] != null)
                    (
                      tr('Latence écriture'),
                      _milliseconds(row['write_latency_ms']),
                    ),
                ],
              ),
          ],
        ),
      ),
    ]);
  }

  Widget _service(Json http) {
    final snapshot = widget.snapshot;
    final processes = objects(snapshot['processes']);
    final pools = objects(snapshot['capacities']);
    final haveHttpSamples = (_number(http['total']) ?? 0) > 0;
    return _Stack([
      _Panel(
        title: tr('Réponses HTTP'),
        icon: Icons.router_outlined,
        tone: theme.accent,
        subtitle: tr('Délai mesuré jusqu’aux en-têtes de réponse'),
        child: _Facts([
          (tr('Requêtes par seconde'), _display(http['rps'])),
          (tr('Total depuis le démarrage'), _count(http['total'])),
          (tr('Erreurs 4xx et 5xx'), _count(http['errors'])),
          (
            tr('Temps médian'),
            _milliseconds(haveHttpSamples ? http['p50_ms'] : null),
          ),
          (
            tr('95ᵉ percentile'),
            _milliseconds(haveHttpSamples ? http['p95_ms'] : null),
          ),
        ]),
      ),
      _Panel(
        title: tr('Files de requêtes'),
        icon: Icons.queue_rounded,
        child: _Rows(
          empty: tr('Aucune file de requêtes n’est mesurée.'),
          children: [
            for (final row in pools)
              _DetailRow(
                name: laneName(_text(row['name']) ?? tr('File de requêtes')),
                facts: [
                  (
                    tr('Places actives / total'),
                    _pair(_count(row['active']), _count(row['threads'])),
                  ),
                  (tr('En attente'), _count(row['waiting'])),
                  (tr('Terminées'), _count(row['completed'])),
                  (tr('Différées'), _count(row['rejected'])),
                  if ((_number(row['completed']) ?? 0) > 0)
                    (tr('Durée de service P95'), _milliseconds(row['p95_ms'])),
                ],
              ),
          ],
        ),
      ),
      _Panel(
        title: tr('Processus CinéVault'),
        icon: Icons.account_tree_outlined,
        subtitle: tr('Serveur et sous-processus suivis par Régie'),
        child: _Rows(
          empty: tr('Aucun processus n’a remonté de mesures.'),
          children: [
            for (final row in processes)
              _DetailRow(
                name:
                    _text(row['role']) ?? _text(row['name']) ?? tr('Processus'),
                facts: [
                  ('PID', _count(row['pid'])),
                  ('CPU', _percent(row['cpu'])),
                  (tr('Mémoire'), _size(row['ram'])),
                  ('Threads', _count(row['threads'])),
                  (_readLabel, _diskRate(row['read_bps'])),
                  (tr('Écriture'), _diskRate(row['write_bps'])),
                  if (row['age'] != null)
                    (tr('Démarré depuis'), _uptime(row['age'])),
                ],
              ),
          ],
        ),
      ),
    ]);
  }

  Widget _period() => Wrap(
    spacing: 6,
    children: [
      for (final period in [1, 3])
        ChoiceChip(
          label: Text('$period min'),
          selected: minutes == period,
          onSelected: (_) => setState(() => minutes = period),
        ),
    ],
  );

  Widget _charts(List<Json> history, Json gpu, Json http, bool multipleGpus) {
    final gpuName = _text(gpu['name']);
    final adapterLabel = multipleGpus && gpuName != null ? ' · $gpuName' : '';
    final gpuId = _text(gpu['id']);
    final metrics = switch (scope) {
      _Scope.hardware => [
        (
          key: 'cpu',
          title: tr('Charge du processeur'),
          tone: theme.accent,
          format: _percent,
          percent: true,
        ),
        (
          key: 'ram',
          title: tr('Mémoire vive'),
          tone: theme.blue,
          format: _percent,
          percent: true,
        ),
        if (_number(gpu['util']) != null)
          (
            key: 'gpu',
            title: tr('Charge graphique{adapter}', {'adapter': adapterLabel}),
            tone: theme.green,
            format: _percent,
            percent: true,
          ),
        if (_number(gpu['dedicated_used_bytes']) != null)
          (
            key: 'vram',
            title: tr('Mémoire vidéo utilisée{adapter}', {
              'adapter': adapterLabel,
            }),
            tone: theme.blue,
            format: _mib,
            percent: false,
          ),
        if (_number(gpu['enc']) != null)
          (
            key: 'encode',
            title: tr('Activité de l’encodeur{adapter}', {
              'adapter': adapterLabel,
            }),
            tone: theme.accent,
            format: _percent,
            percent: true,
          ),
        if (_number(gpu['dec']) != null)
          (
            key: 'decode',
            title: tr('Activité du décodeur{adapter}', {
              'adapter': adapterLabel,
            }),
            tone: theme.green,
            format: _percent,
            percent: true,
          ),
      ],
      _Scope.disks => [
        (
          key: 'disk_read',
          title: tr('Débit de lecture'),
          tone: theme.blue,
          format: _diskRate,
          percent: false,
        ),
        (
          key: 'disk_write',
          title: tr('Débit d’écriture'),
          tone: theme.green,
          format: _diskRate,
          percent: false,
        ),
      ],
      _Scope.service => [
        (
          key: 'rps',
          title: tr('Requêtes par seconde'),
          tone: theme.accent,
          format: _display,
          percent: false,
        ),
        if ((_number(http['total']) ?? 0) > 0)
          (
            key: 'p95',
            title: tr('Temps de réponse HTTP P95'),
            tone: theme.blue,
            format: _milliseconds,
            percent: false,
          ),
        (
          key: 'errors',
          title: tr('Erreurs HTTP par seconde'),
          tone: theme.red,
          format: _display,
          percent: false,
        ),
        (
          key: 'server_ram',
          title: tr('Mémoire du serveur'),
          tone: theme.blue,
          format: _size,
          percent: false,
        ),
        (
          key: 'waiting',
          title: tr('Requêtes en attente'),
          tone: theme.accent,
          format: _count,
          percent: false,
        ),
      ],
      _Scope.network => [],
    };
    return _Panel(
      title: tr('Évolution récente'),
      icon: Icons.stacked_line_chart_rounded,
      action: _period(),
      child: _Grid(
        desktopColumns: 2,
        tileWidth: 290,
        children: [
          for (final metric in metrics)
            _HistoryChart(
              key: ValueKey('perf-chart-${metric.key}'),
              title: metric.title,
              color: metric.tone,
              format: metric.format,
              percent: metric.percent,
              samples: [
                for (final row in history)
                  if (_number(row[metric.key]) case final double value
                      when !const {
                            'gpu',
                            'vram',
                            'encode',
                            'decode',
                          }.contains(metric.key) ||
                          gpuId == null ||
                          row['gpu_id'] == gpuId ||
                          (!multipleGpus && row['gpu_id'] == null))
                    (row['ts'] as num, value),
              ],
            ),
        ],
      ),
    );
  }
}

List<Json> _graphicsAdapters(Object? value, Json legacy) {
  final adapters = objects(
    value,
  ).where((row) => _text(row['name']) != null).toList();
  if (adapters.isNotEmpty || legacy['present'] != true) return adapters;
  final used = _number(legacy['mem_used']);
  final total = _number(legacy['mem_total']);
  return [
    {
      ...legacy,
      if (used != null) 'dedicated_used_bytes': used * 1048576,
      if (total != null) 'dedicated_total_bytes': total * 1048576,
    },
  ];
}

class _GraphicsPanel extends StatelessWidget {
  const _GraphicsPanel({
    required this.gpu,
    required this.index,
    required this.multiple,
  });

  final Json gpu;
  final int index;
  final bool multiple;

  @override
  Widget build(BuildContext context) {
    final name = _text(gpu['name']) ?? tr('Modèle non communiqué');
    final provider = _text(gpu['source']) ?? _text(gpu['provider']);
    final load = _number(gpu['util']);
    final sharedUsed = _number(gpu['shared_used_bytes']);
    final sharedTotal = _number(gpu['shared_total_bytes']);
    final extra = [
      if (_number(gpu['temp']) != null)
        (tr('Température'), _temperature(gpu['temp'])),
      if (_number(gpu['enc']) != null) (tr('Encodage vidéo'), _percent(gpu['enc'])),
      if (_number(gpu['dec']) != null) (tr('Décodage vidéo'), _percent(gpu['dec'])),
    ];
    return _Panel(
      title: multiple
          ? tr('Carte graphique {n}', {'n': index + 1})
          : tr('Carte graphique'),
      icon: Icons.monitor_outlined,
      subtitle: name,
      action: provider == null ? null : _Note(provider),
      tone: theme.green,
      child: _Stack([
        _GpuMetric(
          tr('Charge GPU'),
          load == null ? tr('Non mesurée') : _percent(load),
          ratio: _ratio(load),
        ),
        _GpuMetric.memory(
          tr('Mémoire dédiée'),
          gpu['dedicated_used_bytes'],
          gpu['dedicated_total_bytes'],
          theme.blue,
        ),
        if (sharedUsed != null || sharedTotal != null)
          _GpuMetric.memory(
            tr('Mémoire partagée'),
            sharedUsed,
            sharedTotal,
            theme.accent,
          ),
        if (extra.isNotEmpty) _Facts(extra, width: 128),
      ], gap: 10),
    );
  }
}

class _GpuMetric extends StatelessWidget {
  const _GpuMetric(
    this.label,
    this.value, {
    this.ratio,
    this.tone = theme.green,
  });

  factory _GpuMetric.memory(
    String label,
    Object? usedValue,
    Object? totalValue,
    Color tone,
  ) {
    final used = _number(usedValue);
    final total = _number(totalValue);
    final detail = switch ((used, total)) {
      (final double current, final double capacity) =>
        '${_gpuSize(current)} / ${_gpuSize(capacity)}',
      (final double current, null) => tr('{value} utilisés', {
        'value': _gpuSize(current),
      }),
      (null, final double capacity) => tr('{value} de capacité', {
        'value': _gpuSize(capacity),
      }),
      (null, null) => tr('Non mesurée'),
    };
    return _GpuMetric(
      label,
      detail,
      ratio: used != null && total != null && total > 0
          ? (used / total).clamp(0.0, 1.0)
          : null,
      tone: tone,
    );
  }

  final String label;
  final String value;
  final double? ratio;
  final Color tone;

  @override
  Widget build(BuildContext context) => _Stack([
    Wrap(
      spacing: 8,
      runSpacing: 3,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Text(label, style: _small),
        Text(
          value,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ],
    ),
    if (ratio case final double progress) _Meter(value: progress, color: tone),
  ], gap: 5);
}

class _Panel extends StatelessWidget {
  const _Panel({
    required this.title,
    required this.icon,
    required this.child,
    this.subtitle,
    this.action,
    this.tone = theme.blue,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final String? subtitle;
  final Widget? action;
  final Color tone;

  @override
  Widget build(BuildContext context) {
    final detail = subtitle;
    return DecoratedBox(
      decoration: _surface(),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _Mark(icon, tone),
                    const SizedBox(width: 10),
                    Flexible(child: Text(title, style: _heading)),
                  ],
                ),
                if (action != null) action!,
              ],
            ),
            if (detail != null && detail.isNotEmpty) ...[
              const SizedBox(height: 7),
              _Note(detail),
            ],
            const SizedBox(height: 13),
            child,
          ],
        ),
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({
    required this.label,
    required this.value,
    required this.detail,
    required this.icon,
    required this.tone,
    this.ratio,
  });

  final String label;
  final String value;
  final String detail;
  final IconData icon;
  final Color tone;
  final double? ratio;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: _surface(),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Mark(icon, tone),
              const SizedBox(width: 8),
              Flexible(child: Text(label, style: _small)),
            ],
          ),
          const SizedBox(height: 8),
          Text(value, style: _figure),
          const SizedBox(height: 3),
          Text(
            detail,
            style: _small,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 10),
          if (ratio case final double progress)
            _Meter(value: progress, color: tone)
          else
            const SizedBox(height: 4),
        ],
      ),
    ),
  );
}

class _HistoryChart extends StatefulWidget {
  const _HistoryChart({
    super.key,
    required this.title,
    required this.color,
    required this.format,
    required this.percent,
    required this.samples,
  });

  final String title;
  final Color color;
  final String Function(Object?) format;
  final bool percent;
  final List<(num, double)> samples;

  @override
  State<_HistoryChart> createState() => _HistoryChartState();
}

class _HistoryChartState extends State<_HistoryChart> {
  double? pointer;

  @override
  Widget build(BuildContext context) {
    final samples = widget.samples;
    final index = samples.isEmpty
        ? null
        : ((pointer ?? 1) * (samples.length - 1)).round();
    final value = index == null ? null : samples[index].$2;
    return DecoratedBox(
      decoration: _surface(theme.raised),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: _Stack([
          Row(
            children: [
              Expanded(child: Text(widget.title, style: _small)),
              Icon(Icons.show_chart_rounded, color: widget.color, size: 17),
            ],
          ),
          Text(widget.format(value), style: _heading),
          if (samples.length >= 2)
            LayoutBuilder(
              builder: (context, bounds) => MouseRegion(
                onHover: (event) => setState(() {
                  pointer = (event.localPosition.dx / bounds.maxWidth).clamp(
                    0.0,
                    1.0,
                  );
                }),
                onExit: (_) => setState(() => pointer = null),
                child: CustomPaint(
                  size: Size(bounds.maxWidth, 64),
                  painter: GraphPainter(
                    [for (final sample in samples) sample.$2],
                    widget.color,
                    percent: widget.percent,
                  ),
                ),
              ),
            )
          else
            SizedBox(
              height: 64,
              child: Center(child: _Note(tr('En attente d’échantillons'))),
            ),
          if (index != null) _Note(time(samples[index].$1.toDouble())),
        ], gap: 5),
      ),
    );
  }
}

class _Mark extends StatelessWidget {
  const _Mark(this.icon, this.color);

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 28,
    height: 28,
    decoration: BoxDecoration(
      color: color.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(theme.radiusSm),
    ),
    child: Icon(icon, size: 16, color: color),
  );
}

class _Meter extends StatelessWidget {
  const _Meter({required this.value, required this.color});

  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) => LinearProgressIndicator(
    value: value,
    backgroundColor: theme.lineSoft,
    color: color,
    minHeight: 4,
    borderRadius: BorderRadius.circular(4),
    semanticsValue: _percent(value * 100),
  );
}

class _CoreMeter extends StatelessWidget {
  const _CoreMeter({required this.index, required this.percent});

  final int index;
  final double percent;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: _surface(theme.raised),
    child: Padding(
      padding: const EdgeInsets.all(10),
      child: _Stack([
        Row(
          children: [
            Expanded(child: Text('CPU ${index + 1}', style: _small)),
            Text(
              _percent(percent),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        _Meter(value: percent / 100, color: theme.accent),
      ], gap: 7),
    ),
  );
}

class _Facts extends StatelessWidget {
  const _Facts(this.facts, {this.width = 151});

  final List<(String, String)> facts;
  final double width;

  @override
  Widget build(BuildContext context) => _Grid(
    desktopColumns: 6,
    tileWidth: width,
    gap: 12,
    children: [
      for (final (label, value) in facts)
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: _small),
            const SizedBox(height: 3),
            Text(
              value,
              style: TextStyle(
                fontSize: 13,
                color: value == '—' ? theme.subtle : theme.foreground,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
    ],
  );
}

class _Rows extends StatelessWidget {
  const _Rows({required this.children, required this.empty});

  final List<Widget> children;
  final String empty;

  @override
  Widget build(BuildContext context) =>
      children.isEmpty ? _Note(empty) : _Stack(children, gap: 8);
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.name, required this.facts, this.status});

  final String name;
  final List<(String, String)> facts;
  final (String, Color)? status;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: _surface(theme.raised),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: _Stack([
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [
            Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
            if (status case (final text, final color))
              Text(text, style: TextStyle(color: color, fontSize: 12)),
          ],
        ),
        _Facts(facts, width: 124),
      ], gap: 8),
    ),
  );
}

class _Grid extends StatelessWidget {
  const _Grid({
    required this.children,
    required this.desktopColumns,
    required this.tileWidth,
    this.gap = 10,
  });

  final List<Widget> children;
  final int desktopColumns;
  final double tileWidth;
  final double gap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final columns = math.min(
        math.min(desktopColumns, math.max(1, children.length)),
        math.max(1, ((bounds.maxWidth + gap) / (tileWidth + gap)).floor()),
      );
      final width = (bounds.maxWidth - (columns - 1) * gap) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final child in children) SizedBox(width: width, child: child),
        ],
      );
    },
  );
}

class _Stack extends StatelessWidget {
  const _Stack(this.children, {this.gap = 14});

  final List<Widget> children;
  final double gap;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: gap,
    children: children,
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(text, style: _small);
}

const _small = TextStyle(color: theme.muted, fontSize: 12);
const _heading = TextStyle(fontSize: 16, fontWeight: FontWeight.w700);
const _figure = TextStyle(fontSize: 27, fontWeight: FontWeight.w700);

BoxDecoration _surface([Color color = theme.panel]) => BoxDecoration(
  color: color,
  border: Border.all(color: theme.line),
  borderRadius: BorderRadius.circular(theme.radiusMd),
);

String? _text(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;
double? _number(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value.toDouble() : null;
double? _ratio(Object? value) => switch (_number(value)) {
  final double amount => amount.clamp(0.0, 100.0) / 100,
  null => null,
};
String _with(Object? value, String unit, [int digits = 1]) =>
    switch (_number(value)) {
      final double amount =>
        '${cvDecimalText(decimal(amount, digits))}${_unit(unit)}',
      null => '—',
    };

/// Unité avec son espace : identique en français ; « 42% », « MiB », « GiB » en anglais.
String _unit(String unit) {
  if (!RegieLang.isEn || unit.isEmpty) return unit;
  if (unit == ' %') return '%';
  return ' ${cvUnit(unit.trimLeft())}';
}

/// « Lecture » d'un disque (pas la lecture d'un média) : anglais explicite.
String get _readLabel => RegieLang.isEn ? 'Read' : 'Lecture';
String _display(Object? value) => _with(value, '');
String _count(Object? value) => _with(value, '', 0);
String _percent(Object? value) => _with(value, ' %', 0);
String _milliseconds(Object? value) => _with(value, ' ms');
String _temperature(Object? value) => _with(value, ' °C', 0);
String _frequency(Object? value) => switch (_number(value)) {
  final double mhz when mhz > 0 => _with(mhz / 1000, ' GHz', 2),
  _ => '—',
};
String _mib(Object? value) => _with(value, ' Mio', 0);
String _gpuSize(double bytes) => bytes >= 1073741824
    ? _with(bytes / 1073741824, ' Gio')
    : _with(bytes / 1048576, ' Mio', bytes >= 1048576 || bytes == 0 ? 0 : 2);
String _size(Object? value) => switch (_number(value)) {
  final double amount => diskSpace(amount),
  null => '—',
};
String _diskRate(Object? value) => switch (_number(value)) {
  final double amount => '${diskSpace(amount)}/s',
  null => '—',
};
String _networkRate(Object? value) {
  final bps = _number(value);
  return _with(bps == null ? null : bps * 8 / 1000000, ' Mbit/s');
}

String _pair(String first, String second) =>
    first == '—' && second == '—' ? '—' : '$first / $second';

String _uptime(Object? value) {
  final seconds = _number(value)?.toInt();
  if (seconds == null) return '—';
  final hours = seconds ~/ 3600;
  final minutes = seconds ~/ 60 % 60;
  if (hours >= 24) {
    return tr('{d} j {h} h', {'d': hours ~/ 24, 'h': hours % 24});
  }
  if (hours > 0) return '$hours h $minutes min';
  return minutes == 0 ? '$seconds s' : '$minutes min';
}
