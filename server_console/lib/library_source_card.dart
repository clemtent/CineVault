import 'package:flutter/material.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

class LibrarySourceCard extends StatefulWidget {
  const LibrarySourceCard({
    super.key,
    required this.title,
    required this.path,
    required this.storage,
    required this.online,
    required this.onBrowse,
    required this.onScan,
    this.indexedCount,
    this.onRemove,
    this.physicalDisks = const [],
  });

  final String title;
  final String path;
  final Json storage;
  final bool online;
  final int? indexedCount;
  final VoidCallback onBrowse;
  final VoidCallback onScan;
  final VoidCallback? onRemove;
  final List<Json> physicalDisks;

  @override
  State<LibrarySourceCard> createState() => _LibrarySourceCardState();
}

class _LibrarySourceCardState extends State<LibrarySourceCard> {
  bool _expanded = false;
  Json get storage => widget.storage;

  @override
  Widget build(BuildContext context) {
    final lastKnown =
        storage.isNotEmpty && (!widget.online || storage['stale'] == true);
    final path = widget.path.replaceAll('/', '\\').toLowerCase();
    final remote = switch (storage['drive_type']) {
      'network' => true,
      'local' || 'removable' => false,
      _ =>
        path.startsWith(r'\\?\unc\') ||
            (path.startsWith(r'\\') &&
                !path.startsWith(r'\\?\') &&
                !path.startsWith(r'\\.\')),
    };
    final disk = remote ? const <String, dynamic>{} : object(storage['disk']);
    final diskHealth = disk['health'] ?? storage['disk_health'];
    final alert = remote
        ? null
        : _diskAlert(diskHealth, _nonNegative(disk['wear_percent']));
    final (status, tone, icon) = switch (storage['status']) {
      'online' => (tr('Accessible'), green, Icons.check_circle_outline),
      'slow' when storage['timed_out'] == true => (
        tr('Délai dépassé'),
        warning,
        Icons.timer_off_outlined,
      ),
      'slow' => (tr('Réponse lente'), warning, Icons.schedule_outlined),
      'offline' => (tr('Inaccessible'), red, Icons.link_off_rounded),
      'denied' => (tr('Accès refusé'), red, Icons.lock_outline),
      _ when storage.isNotEmpty => (
        tr('Mesure en attente'),
        muted,
        Icons.schedule_outlined,
      ),
      _ => (tr('État inconnu'), muted, Icons.help_outline_rounded),
    };

    final volume = _label(storage['volume_name']);
    final identity = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        iconBadge(Icons.folder_copy_outlined, accent, size: 38),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 3),
              SelectableText(
                widget.path,
                style: const TextStyle(color: muted, fontSize: 12),
              ),
              if (volume != null)
                Text(
                  'Volume $volume',
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
            ],
          ),
        ),
      ],
    );
    final actions = Wrap(
      spacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        pill(
          lastKnown
              ? tr('Dernier état · {status}', {'status': status.toLowerCase()})
              : status,
          lastKnown ? muted : tone,
          icon: icon,
        ),
        IconButton(
          tooltip: tr('Explorer ce dossier'),
          onPressed: widget.onBrowse,
          icon: const Icon(Icons.folder_open_outlined, size: 21),
        ),
        IconButton(
          tooltip: tr('Indexer cette catégorie en arrière-plan'),
          onPressed: widget.onScan,
          icon: const Icon(Icons.manage_search, size: 21),
        ),
        if (widget.onRemove != null)
          IconButton(
            tooltip: tr('Retirer la source, sans effacer les fichiers'),
            onPressed: widget.onRemove,
            icon: const Icon(Icons.remove_circle_outline, size: 19),
          ),
      ],
    );

    return box(
      LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 690;
          final header = constraints.maxWidth >= 480
              ? Row(
                  children: [
                    Expanded(child: identity),
                    actions,
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [identity, const SizedBox(height: 5), actions],
                );
          final capacity = _capacity();
          final details = _details(lastKnown, remote, diskHealth);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header,
              const Divider(height: 18, color: lineSoft),
              if (wide)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 3, child: capacity),
                    const SizedBox(width: 24),
                    Expanded(flex: 2, child: details),
                  ],
                )
              else ...[
                capacity,
                const SizedBox(height: 12),
                details,
              ],
              if (alert case final condition?) ...[
                const SizedBox(height: 12),
                _diskNotice(condition.$1, condition.$2),
              ],
              const Divider(height: 20, color: lineSoft),
              TextButton.icon(
                key: ValueKey('disk-details-${widget.path}'),
                onPressed: () => setState(() => _expanded = !_expanded),
                icon: Icon(
                  _expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 18,
                ),
                label: Text(
                  _expanded
                      ? tr('Réduire les détails du disque')
                      : tr('Détails du disque'),
                ),
              ),
              if (_expanded)
                _DiskDetails(
                  disk: disk,
                  health: diskHealth,
                  remote: remote,
                  live: widget.online
                      ? _diskCounters(disk['number'])
                      : const {},
                  online: widget.online,
                ),
            ],
          );
        },
      ),
      padding: 14,
    );
  }

  Widget _capacity() {
    final total = _nonNegative(storage['total_bytes']);
    final reportedUsed = _nonNegative(storage['used_bytes']);
    final reportedFree = _nonNegative(storage['free_bytes']);
    final used =
        reportedUsed ??
        (total != null && reportedFree != null && reportedFree <= total
            ? total - reportedFree
            : null);
    final free =
        reportedFree ??
        (total != null && used != null && used <= total ? total - used : null);
    final fill = total != null && total > 0 && used != null && used <= total
        ? used / total
        : null;
    final tone = switch (fill ?? 0) {
      >= .95 => red,
      >= .85 => warning,
      _ => blue,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(tr('Espace du volume'), style: _caption)),
            if (fill != null)
              Text(
                tr('{pct} % utilisé', {'pct': decimal(fill * 100, 0)}),
                style: TextStyle(
                  color: tone,
                  fontSize: 12,
                  fontFeatures: tabular,
                ),
              ),
          ],
        ),
        if (fill != null) ...[
          const SizedBox(height: 5),
          ExcludeSemantics(child: progress(fill, tone)),
        ],
        const SizedBox(height: 7),
        if (total == null && used == null && free == null)
          Text(tr('Capacité indisponible'), style: _caption)
        else
          Wrap(
            spacing: 18,
            runSpacing: 4,
            children: [
              if (used != null) _measure(tr('{size} utilisés', {'size': diskSpace(used)})),
              if (free != null) _measure(tr('{size} libres', {'size': diskSpace(free)})),
              if (total != null) _measure(tr('{size} au total', {'size': diskSpace(total)})),
            ],
          ),
      ],
    );
  }

  Json _diskCounters(Object? value) {
    if (value is! int || value < 0) return const {};
    final name = 'physicaldrive$value';
    for (final counters in widget.physicalDisks) {
      if (_label(counters['name'])?.toLowerCase() == name) return counters;
    }
    return const {};
  }

  Widget _details(bool lastKnown, bool remote, Object? diskHealth) {
    final fileSystem = _label(storage['filesystem']);
    final driveType = remote
        ? tr('Partage réseau')
        : switch (storage['drive_type']) {
            'local' => tr('Volume local'),
            'removable' => tr('Volume amovible'),
            _ => null,
          };
    final latency = _nonNegative(storage['latency_ms']);
    final checked = _nonNegative(storage['checked_at']);
    final count = widget.indexedCount;
    final volumeHealth = storage['volume_health'];
    final volumeKnown = _healthKnown(volumeHealth);
    return Wrap(
      spacing: 14,
      runSpacing: 6,
      children: [
        if (driveType != null) Text(driveType, style: _caption),
        if (fileSystem != null) Text(fileSystem, style: _caption),
        if (latency != null)
          _measure(
            storage['timed_out'] == true
                ? tr('Délai de {ms} ms', {'ms': decimal(latency, 0)})
                : tr('Réponse en {ms} ms', {'ms': decimal(latency, latency < 10 ? 1 : 0)}),
          ),
        if (checked != null && checked < 253402300800)
          Text(
            lastKnown
                ? tr('Dernière mesure à {time}', {'time': time(checked)})
                : tr('Vérifié à {time}', {'time': time(checked)}),
            style: _caption,
          ),
        if (count != null && count >= 0)
          _measure(
            trn(count, '{n} élément indexé', '{n} éléments indexés'),
          ),
        if (volumeKnown || remote)
          _health(tr('Santé du volume'), volumeHealth, tr('non remontée')),
        if (!remote && (_healthKnown(diskHealth) || !volumeKnown))
          _health(tr('Santé du disque'), diskHealth, tr('non mesurée')),
      ],
    );
  }
}

class _DiskDetails extends StatelessWidget {
  const _DiskDetails({
    required this.disk,
    required this.health,
    required this.remote,
    required this.live,
    required this.online,
  });

  final Json disk;
  final Object? health;
  final bool remote;
  final Json live;
  final bool online;

  @override
  Widget build(BuildContext context) {
    if (remote) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 9),
        child: Text(
          tr('La santé du disque physique dépend du serveur qui héberge ce partage.'),
          style: _caption,
        ),
      );
    }

    final number = disk['number'];
    final model = _label(disk['model']);
    final bus = _label(disk['bus']);
    final temperature = disk['temperature_c'];
    final hours = _nonNegative(disk['power_on_hours']);
    final wear = _nonNegative(disk['wear_percent']);
    final readErrors = _nonNegative(disk['read_errors_uncorrected']);
    final writeErrors = _nonNegative(disk['write_errors_uncorrected']);
    final checkedAt = _nonNegative(disk['checked_at']);
    final read = _nonNegative(live['read_bps']);
    final write = _nonNegative(live['write_bps']);
    final readIops = _nonNegative(live['reads']);
    final writeIops = _nonNegative(live['writes']);
    final active = _nonNegative(disk['active_percent']);
    final readWrite = <(String, String)>[
      if (read != null) (tr('Débit de lecture'), '${diskSpace(read)}/s'),
      if (write != null) (tr('Débit d’écriture'), '${diskSpace(write)}/s'),
      if (readIops != null)
        (tr('Opérations de lecture'), '${_rate(readIops)} IOPS'),
      if (writeIops != null)
        (tr('Opérations d’écriture'), '${_rate(writeIops)} IOPS'),
    ];
    final reliability = <(String, String)>[
      if (temperature is num && temperature.isFinite)
        (tr('Température'), '${decimal(temperature.toDouble(), 0)} °C'),
      if (hours != null) (tr('Heures de fonctionnement'), '${decimal(hours, 0)} h'),
      if (wear != null) (tr('Usure remontée'), tr('{pct} %', {'pct': decimal(wear, 0)})),
      if (readErrors != null)
        (tr('Erreurs de lecture non corrigées'), decimal(readErrors, 0)),
      if (writeErrors != null)
        (tr('Erreurs d’écriture non corrigées'), decimal(writeErrors, 0)),
    ];
    final name = [
      if (number is int && number >= 0) tr('Disque physique {n}', {'n': number}),
      if (model != null) model,
      if (bus != null) bus,
    ].join(' · ');
    final validActive = active != null && active <= 100;
    final historyError = (readErrors ?? 0) > 0 || (writeErrors ?? 0) > 0;

    return box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (name.isNotEmpty) _measure(name),
          if (checkedAt != null && checkedAt > 0 && checkedAt < 253402300800)
            Text(tr('Mesures Windows à {time}', {'time': time(checkedAt)}), style: _caption),
          if (name.isEmpty && reliability.isEmpty && !_healthKnown(health))
            Text(
              tr('Données du disque physique indisponibles pour cette source.'),
              style: _caption,
            ),
          if (reliability.isNotEmpty) ...[
            const SizedBox(height: 10),
            _diskValues(reliability),
          ],
          if (historyError) ...[
            const SizedBox(height: 10),
            _diskNotice(
              tr('Des erreurs non corrigées ont déjà été enregistrées.'),
              warning,
            ),
          ],
          if (readWrite.isNotEmpty || validActive) ...[
            const Divider(height: 22, color: lineSoft),
            if (readWrite.isNotEmpty) _diskValues(readWrite),
            if (validActive) ...[
              if (readWrite.isNotEmpty) const SizedBox(height: 10),
              _diskValues([
                (
                  online ? tr('Occupation mesurée') : tr('Dernière occupation mesurée'),
                  tr('{pct} %', {'pct': decimal(active, 0)}),
                ),
              ]),
              const SizedBox(height: 5),
              ExcludeSemantics(child: progress(active / 100, blue)),
            ],
          ],
        ],
      ),
      padding: 12,
      color: raised,
      border: lineSoft,
    );
  }
}

String _rate(double value) =>
    decimal(value, value == value.roundToDouble() ? 0 : 1);

Widget _diskValues(List<(String, String)> values) => Wrap(
  spacing: 20,
  runSpacing: 10,
  children: [
    for (final (label, value) in values)
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: _caption),
          _measure(value),
        ],
      ),
  ],
);

(String, Color)? _diskAlert(Object? health, double? wear) {
  if (health == 'unhealthy') {
    return (
      tr('Windows signale un disque dégradé. Sauvegarde les données et prévois le remplacement.'),
      red,
    );
  }
  if (wear != null && wear >= 100) {
    return (
      tr('Limite d’endurance atteinte. Sauvegarde les données et prévois le remplacement.'),
      red,
    );
  }
  if (wear != null && wear >= 90) {
    return (
      tr('Usure élevée. Vérifie les sauvegardes et prévois le remplacement.'),
      warning,
    );
  }
  return null;
}

Widget _diskNotice(String message, Color color) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
  decoration: BoxDecoration(
    color: color.withValues(alpha: .09),
    borderRadius: BorderRadius.circular(radiusSm),
  ),
  child: Row(
    children: [
      Icon(Icons.warning_amber_rounded, color: color, size: 17),
      const SizedBox(width: 7),
      Expanded(child: Text(message, style: const TextStyle(fontSize: 12))),
    ],
  ),
);

const _caption = TextStyle(color: muted, fontSize: 12);

Widget _measure(String value) => Text(
  value,
  style: const TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w600,
    fontFeatures: tabular,
  ),
);

bool _healthKnown(Object? status) =>
    const {'healthy', 'warning', 'unhealthy'}.contains(status);

Widget _health(String label, Object? status, String unknown) {
  final (value, color) = switch (status) {
    'healthy' => (tr('bon état'), green),
    'warning' => (tr('à surveiller'), warning),
    'unhealthy' => (tr('dégradée'), red),
    _ => (unknown, muted),
  };
  return Text.rich(
    TextSpan(
      children: [
        TextSpan(text: '$label · '),
        TextSpan(
          text: value,
          style: TextStyle(color: color, fontWeight: FontWeight.w600),
        ),
      ],
    ),
    style: _caption,
  );
}

double? _nonNegative(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value.toDouble() : null;

String? _label(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;
