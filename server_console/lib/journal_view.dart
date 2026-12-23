import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'connection_view.dart';
import 'controller.dart';
import 'i18n.dart';
import 'live_playback.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

class JournalView extends StatefulWidget {
  const JournalView({
    super.key,
    required this.entries,
    required this.snapshot,
    required this.online,
    required this.query,
    required this.onExport,
    this.loading = false,
    this.loadError,
    this.connections = const [],
    this.connectionsSupported = false,
    this.connectionsLoading = false,
    this.connectionsError,
    this.connectionsHasMore = false,
    this.onLoadOlderConnections,
    this.locationAvailable,
    this.controller,
    this.onOpenPlaybacks,
  });

  final List<Json> entries;
  final Json snapshot;
  final bool online;
  final String query;
  final VoidCallback onExport;
  final bool loading;
  final String? loadError;
  final List<Json> connections;
  final bool connectionsSupported;
  final bool connectionsLoading;
  final String? connectionsError;
  final bool connectionsHasMore;
  final VoidCallback? onLoadOlderConnections;
  final bool? locationAvailable;
  final ServerController? controller;
  final VoidCallback? onOpenPlaybacks;

  @override
  State<JournalView> createState() => _JournalViewState();
}

const _pageSize = 20;
const _recent = Duration(minutes: 15);
List<String> get _filters => [
  tr('Tous les niveaux'),
  tr('Erreurs'),
  tr('Alertes'),
  tr('Informations'),
];
List<String> get _periods => [
  tr('Tout l’historique'),
  tr('15 dernières min'),
  tr('Dernière heure'),
  tr('Dernières 24 h'),
];

enum _JournalTab { activity, technical, connections }

class _JournalViewState extends State<JournalView> {
  int _level = 0;
  int _period = 0;
  String? _source;
  int _limit = _pageSize;
  _JournalTab _tab = _JournalTab.activity;
  (List<Json>, DateTime)? _paused;
  String? _expanded;

  @override
  void didUpdateWidget(covariant JournalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query) _limit = _pageSize;
  }

  void _filter(VoidCallback update) => setState(() {
    update();
    _limit = _pageSize;
    _expanded = null;
  });

  void _togglePause() => setState(() {
    _paused = _paused == null
        ? (List<Json>.of(widget.entries), DateTime.now())
        : null;
  });

  @override
  Widget build(BuildContext context) {
    final hasActivity = widget.snapshot['journal_supported'] == true;
    final tab = !hasActivity && _tab == _JournalTab.activity
        ? _JournalTab.technical
        : _tab;
    final connectionsSelected = tab == _JournalTab.connections;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(
          _date(widget.snapshot['ts']),
          showCommands: !connectionsSelected,
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            if (hasActivity) _tabChip(tr('Activité'), _JournalTab.activity, tab),
            _tabChip(tr('Journal technique'), _JournalTab.technical, tab),
            _tabChip(tr('Connexions'), _JournalTab.connections, tab),
          ],
        ),
        const SizedBox(height: 16),
        if (connectionsSelected)
          ConnectionHistoryView(
            entries: widget.connections,
            online: widget.online,
            supported: widget.connectionsSupported,
            query: widget.query,
            loading: widget.connectionsLoading,
            error: widget.connectionsError,
            hasMore: widget.connectionsHasMore,
            onLoadOlder: widget.onLoadOlderConnections,
            locationAvailable: widget.locationAvailable,
          )
        else
          _activityFeed(tab == _JournalTab.activity),
      ],
    );
  }

  Widget _tabChip(String label, _JournalTab tab, _JournalTab selected) =>
      ChoiceChip(
        label: Text(label),
        selected: tab == selected,
        onSelected: (_) => _filter(() {
          _tab = tab;
          _source = null;
        }),
      );

  Widget _activityFeed(bool activityOnly) {
    final now = DateTime.now();
    final rows = (_paused?.$1 ?? widget.entries).map(_Event.new).toList()
      ..sort((a, b) {
        final timestamp = b.timestamp.compareTo(a.timestamp);
        return timestamp == 0 ? b.sequence.compareTo(a.sequence) : timestamp;
      });
    final feed = activityOnly
        ? rows
              .where((event) => event.activity || event.severity < 3)
              .toList(growable: false)
        : rows;
    final shownAt = _paused?.$2 ?? now;
    final threshold = switch (_period) {
      1 => shownAt.subtract(_recent),
      2 => shownAt.subtract(const Duration(hours: 1)),
      3 => shownAt.subtract(const Duration(days: 1)),
      _ => null,
    };
    final query = widget.query.trim().toLowerCase();
    final sources = feed.map((event) => event.source).toSet().toList()..sort();
    final source = sources.contains(_source) ? _source : null;
    final filtered = feed
        .where((event) {
          return (_level == 0 || event.severity == _level) &&
              (source == null || event.source == source) &&
              (threshold == null ||
                  (event.date?.isBefore(threshold) == false)) &&
              (query.isEmpty || event.searchText.contains(query));
        })
        .toList(growable: false);
    final timeline = _timeline(
      filtered,
      feed.length,
      sources,
      source,
      query,
      activityOnly,
    );
    final activity = _CurrentActivity(
      snapshot: widget.snapshot,
      online: widget.online,
      controller: widget.controller,
      onOpenPlaybacks: widget.onOpenPlaybacks,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ActivitySummary(events: feed, now: shownAt),
        if (widget.loadError case final message? when message.isNotEmpty) ...[
          const SizedBox(height: 12),
          _notice(message, Icons.error_outline_rounded, warning),
        ],
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, constraints) => constraints.maxWidth >= 850
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: timeline),
                    const SizedBox(width: 16),
                    SizedBox(width: 300, child: activity),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [activity, const SizedBox(height: 16), timeline],
                ),
        ),
      ],
    );
  }

  Widget _header(DateTime? measure, {required bool showCommands}) => Wrap(
    spacing: 8,
    runSpacing: 8,
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Wrap(
        spacing: 12,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          pill(
            widget.online ? tr('Serveur en ligne') : tr('Serveur hors ligne'),
            widget.online ? green : warning,
            icon: widget.online
                ? Icons.sensors_rounded
                : Icons.sensors_off_rounded,
          ),
          if (measure != null)
            Text(
              tr('Dernière mesure · {time}', {'time': _clock(measure)}),
              style: const TextStyle(
                color: muted,
                fontSize: 12,
                fontFeatures: tabular,
              ),
            ),
        ],
      ),
      if (showCommands)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _togglePause,
              icon: Icon(
                _paused == null
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                size: 17,
              ),
              label: Text(
                _paused == null ? tr('Figer le flux') : tr('Reprendre le flux'),
              ),
            ),
            OutlinedButton.icon(
              onPressed: widget.onExport,
              icon: const Icon(Icons.file_download_outlined, size: 17),
              label: Text(tr('Exporter le diagnostic')),
            ),
          ],
        ),
    ],
  );

  Widget _timeline(
    List<_Event> rows,
    int total,
    List<String> sources,
    String? source,
    String query,
    bool activityOnly,
  ) {
    final visible = rows.take(_limit).toList(growable: false);
    final hasFilters = _level != 0 || source != null || _period != 0;
    return box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          section(
            tr('Flux d’événements'),
            (rows.length == 1
                    ? tr('{n} événement', {'n': rows.length})
                    : tr('{n} événements', {'n': rows.length})) +
                (rows.length != total ? tr(' sur {total}', {'total': total}) : '') +
                tr(' · plus récents en premier'),
            trailing: iconBadge(Icons.receipt_long_rounded, blue, size: 32),
          ),
          if (_paused != null) ...[
            const SizedBox(height: 12),
            _notice(
              tr('Flux figé à {time}. Les mesures du serveur continuent.', {
                'time': _clock(_paused!.$2),
              }),
              Icons.pause_circle_outline_rounded,
              warning,
            ),
          ],
          const SizedBox(height: 13),
          Wrap(
            spacing: 8,
            runSpacing: 7,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _menu<int>(tr('Niveau'), _level, [
                for (var i = 0; i < _filters.length; i++) (i, _filters[i]),
              ], (value) => _filter(() => _level = value ?? 0)),
              _menu<String>(tr('Source'), source, [
                (null, tr('Toutes les sources')),
                for (final item in sources) (item, item),
              ], (value) => _filter(() => _source = value)),
              _menu<int>(tr('Période'), _period, [
                for (var i = 0; i < _periods.length; i++) (i, _periods[i]),
              ], (value) => _filter(() => _period = value ?? 0)),
              if (hasFilters)
                TextButton(
                  onPressed: () => _filter(() {
                    _level = 0;
                    _source = null;
                    _period = 0;
                  }),
                  child: Text(tr('Effacer les filtres')),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (widget.loading && total == 0)
            const LinearProgressIndicator(minHeight: 2)
          else if (rows.isEmpty)
            empty(
              hasFilters || query.isNotEmpty
                  ? tr('Aucun événement ne correspond.')
                  : activityOnly
                  ? tr('Aucune activité ni alerte reçue pour le moment.')
                  : tr('Aucun événement reçu pour le moment.'),
              icon: Icons.find_in_page_outlined,
            )
          else ...[
            for (var i = 0; i < visible.length; i++) ...[
              if (i == 0 || visible[i].day != visible[i - 1].day)
                _dayDivider(visible[i].date),
              _TimelineTile(
                key: ValueKey(visible[i].key),
                event: visible[i],
                expanded: _expanded == visible[i].key,
                onToggle: () => setState(
                  () => _expanded = _expanded == visible[i].key
                      ? null
                      : visible[i].key,
                ),
              ),
            ],
            if (visible.length < rows.length) ...[
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: () => setState(() => _limit += _pageSize),
                icon: const Icon(Icons.expand_more_rounded, size: 18),
                label: Text(
                  tr('Afficher {n} événements de plus', {
                    'n': math.min(_pageSize, rows.length - visible.length),
                  }),
                ),
              ),
            ],
          ],
        ],
      ),
      padding: 14,
    );
  }

  Widget _menu<T>(
    String title,
    T? current,
    List<(T?, String)> options,
    ValueChanged<T?> onSelected,
  ) => PopupMenuButton<int>(
    tooltip: tr('Filtrer par {title}', {'title': title.toLowerCase()}),
    onSelected: (index) => onSelected(options[index].$1),
    itemBuilder: (_) => [
      for (var i = 0; i < options.length; i++)
        CheckedPopupMenuItem(
          value: i,
          checked: options[i].$1 == current,
          child: Text(options[i].$2),
        ),
    ],
    child: Container(
      constraints: const BoxConstraints(maxWidth: 230, minHeight: 36),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: raised,
        borderRadius: BorderRadius.circular(radiusSm),
        border: Border.all(color: line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              options.firstWhere((option) => option.$1 == current).$2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 4),
          const Icon(Icons.arrow_drop_down_rounded, size: 16, color: muted),
        ],
      ),
    ),
  );
}

class _ActivitySummary extends StatelessWidget {
  const _ActivitySummary({required this.events, required this.now});

  final List<_Event> events;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final first = now.subtract(_recent);
    final buckets = List.generate(15, (_) => [0, 0, 0]);
    for (final event in events) {
      final date = event.date;
      if (date == null || date.isBefore(first) || date.isAfter(now)) continue;
      final index = date.difference(first).inMinutes.clamp(0, 14);
      buckets[index][event.severity - 1] += 1;
    }
    final errors = buckets.fold<int>(0, (total, count) => total + count[0]);
    final alerts = buckets.fold<int>(0, (total, count) => total + count[1]);
    final infos = buckets.fold<int>(0, (total, count) => total + count[2]);
    final span = buckets
        .map((counts) => counts.reduce((a, b) => a + b))
        .reduce(math.max);
    final stats = Wrap(
      spacing: 22,
      runSpacing: 10,
      children: [
        _stat(tr('Événements reçus'), errors + alerts + infos, blue),
        _stat(tr('Alertes'), alerts, warning),
        _stat(tr('Erreurs'), errors, red),
      ],
    );
    final chart = Semantics(
      label: tr('Volume des événements reçus, minute par minute'),
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 42,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final counts in buckets)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Tooltip(
                        message: tr(
                          '{info} informations · {warn} alertes · {err} erreurs',
                          {'info': counts[2], 'warn': counts[1], 'err': counts[0]},
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final (value, tint) in [
                              (counts[0], red),
                              (counts[1], warning),
                              (counts[2], blue),
                            ])
                              if (value > 0)
                                Container(
                                  height: (38 * value / span),
                                  color: tint,
                                ),
                            if (counts.every((value) => value == 0))
                              const SizedBox(
                                height: 2,
                                child: ColoredBox(color: lineSoft),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 5),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(tr('Il y a 15 min'), style: _small),
              Text(tr('Fin de la période'), style: _small),
            ],
          ),
        ],
      ),
    );
    return box(
      LayoutBuilder(
        builder: (context, constraints) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr('Activité des 15 dernières minutes'),
              style: _sectionTitle,
            ),
            const SizedBox(height: 13),
            if (constraints.maxWidth >= 600)
              Row(
                children: [
                  Expanded(flex: 3, child: stats),
                  const SizedBox(width: 28),
                  Expanded(flex: 4, child: chart),
                ],
              )
            else ...[
              stats,
              const SizedBox(height: 12),
              chart,
            ],
          ],
        ),
      ),
      padding: 14,
    );
  }

  Widget _stat(String label, int count, Color color) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        '$count',
        style: TextStyle(
          color: color,
          fontSize: 23,
          fontWeight: FontWeight.w700,
          fontFeatures: tabular,
          height: 1.1,
        ),
      ),
      const SizedBox(height: 3),
      Text(label, style: _small),
    ],
  );
}

class _CurrentActivity extends StatelessWidget {
  const _CurrentActivity({
    required this.snapshot,
    required this.online,
    this.controller,
    this.onOpenPlaybacks,
  });

  final Json snapshot;
  final bool online;
  final ServerController? controller;
  final VoidCallback? onOpenPlaybacks;

  @override
  Widget build(BuildContext context) {
    final devices = currentPlaybacks(snapshot);
    final downloads = objects(
      snapshot['downloads'],
    ).where((row) => row['status'] == 'running').toList(growable: false);
    final tasks = objects(
      snapshot['tasks'],
    ).where(_isWorking).toList(growable: false);
    final waiting = objects(
      snapshot['downloads'],
    ).where((row) => row['status'] == 'queued').length;
    final known =
        snapshot['devices'] is List ||
        snapshot['downloads'] is List ||
        snapshot['tasks'] is List;
    final entries = [
      for (final row in downloads)
        _LiveRow(
          Icons.download_rounded,
          accent,
          _read(row['title'], tr('Téléchargement')),
          _read(row['phase'], tr('Téléchargement en cours')),
          _percent(row['pct']),
        ),
      for (final row in tasks)
        _LiveRow(
          Icons.tune_rounded,
          muted,
          _read(row['name'], tr('Tâche de fond')),
          _read(row['phase'], _read(row['current'], tr('En cours'))),
          null,
        ),
    ];
    return box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          section(
            tr('En cours'),
            online && devices.isNotEmpty
                ? (devices.length == 1
                      ? tr('{n} lecture active', {'n': devices.length})
                      : tr('{n} lectures actives', {'n': devices.length}))
                : tr('Activité du serveur'),
            trailing: online && devices.isNotEmpty && onOpenPlaybacks != null
                ? TextButton(
                    onPressed: onOpenPlaybacks,
                    child: Text(tr('Tout voir')),
                  )
                : null,
          ),
          const SizedBox(height: 12),
          if (!online)
            Text(tr('Activité en direct indisponible.'), style: _small)
          else if (!known)
            Text(
              tr('Les mesures d’activité ne sont pas encore reçues.'),
              style: _small,
            )
          else if (entries.isEmpty && devices.isEmpty)
            Text(
              tr('Aucune lecture, aucun téléchargement ni tâche de fond signalés.'),
              style: _small,
            )
          else ...[
            for (final device in devices.take(2))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: LivePlaybackCard(device: device, controller: controller),
              ),
            if (devices.length > 2)
              Text(
                devices.length == 3
                    ? tr('{n} autre lecture', {'n': devices.length - 2})
                    : tr('{n} autres lectures', {'n': devices.length - 2}),
                style: _small,
              ),
            if (entries.isNotEmpty && devices.isNotEmpty) ...[
              const SizedBox(height: 6),
              const Divider(height: 1),
              const SizedBox(height: 12),
            ],
            for (final entry in entries.take(3)) entry,
            if (entries.length > 3)
              Text(
                tr('{n} autres tâches ou téléchargements', {'n': entries.length - 3}),
                style: _small,
              ),
          ],
          if (online && waiting > 0) ...[
            const SizedBox(height: 9),
            Text(
              waiting == 1
                  ? tr('{n} téléchargement en attente', {'n': waiting})
                  : tr('{n} téléchargements en attente', {'n': waiting}),
              style: _small,
            ),
          ],
        ],
      ),
      padding: 14,
    );
  }
}

class _LiveRow extends StatelessWidget {
  const _LiveRow(
    this.icon,
    this.tint,
    this.title,
    this.description,
    this.fraction,
  );
  final IconData icon;
  final Color tint;
  final String title;
  final String description;
  final double? fraction;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        iconBadge(icon, tint, size: 28),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _rowTitle,
              ),
              const SizedBox(height: 3),
              Text(
                description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: _small,
              ),
              if (fraction case final value?) ...[
                const SizedBox(height: 6),
                Semantics(
                  label: tr('Progression : {p} %', {'p': (value * 100).round()}),
                  child: progress(value, tint),
                ),
              ],
            ],
          ),
        ),
      ],
    ),
  );
}

class _TimelineTile extends StatelessWidget {
  const _TimelineTile({
    super.key,
    required this.event,
    required this.expanded,
    required this.onToggle,
  });

  final _Event event;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final (label, tint, icon) = switch (event.severity) {
      1 => (tr('Erreur'), red, Icons.error_outline_rounded),
      2 => (tr('Alerte'), warning, Icons.warning_amber_rounded),
      _ => (tr('Info'), blue, Icons.info_outline_rounded),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: expanded ? raised : rail,
          border: Border.all(color: expanded ? line : lineSoft),
          borderRadius: BorderRadius.circular(radiusSm),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(radiusSm),
                onTap: onToggle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      iconBadge(icon, tint, size: 27),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 7,
                              runSpacing: 3,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  event.date == null
                                      ? tr('Heure inconnue')
                                      : _clock(event.date!),
                                  style: const TextStyle(
                                    color: muted,
                                    fontSize: 11,
                                    fontFeatures: tabular,
                                  ),
                                ),
                                Text(
                                  label,
                                  style: TextStyle(
                                    color: tint,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(event.source, style: _small),
                                if (event.activity)
                                  Text(
                                    tr('Activité'),
                                    style: const TextStyle(
                                      color: green,
                                      fontSize: 11,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              event.summary,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: _rowTitle,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 19,
                        color: muted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (expanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 9),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Divider(height: 10),
                    SelectableText(
                      event.copyText,
                      style: const TextStyle(
                        color: muted,
                        fontFamily: monoFamily,
                        fontFamilyFallback: monoFallback,
                        fontSize: 12,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 5),
                    TextButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(
                          ClipboardData(text: event.copyText),
                        );
                        if (context.mounted) {
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            SnackBar(content: Text(tr('Événement copié'))),
                          );
                        }
                      },
                      icon: const Icon(Icons.copy_rounded, size: 15),
                      label: Text(tr('Copier l’événement')),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Event {
  _Event(this.row);
  final Json row;
  DateTime? get date => _date(row['ts']);
  double get timestamp => number(row['ts']).isFinite ? number(row['ts']) : 0;
  double get sequence => number(row['seq']);
  bool get activity => row['origin'] == 'activity';
  String get tag => _read(row['tag']);
  String get key =>
      '${activity ? 'activity' : 'log'}-${row['seq']}-$timestamp-${row['msg'].hashCode}';
  String get day =>
      date == null ? '' : '${date!.year}-${date!.month}-${date!.day}';
  int get severity => switch ('${row['level']}'.toLowerCase()) {
    'fatal' || 'critical' || 'error' => 1,
    'warn' || 'warning' => 2,
    _ => 3,
  };

  String get source => switch (tag.toLowerCase()) {
    'playback' || 'lecture' || 'stream' || 'hls' || 'ffmpeg' => tr('Lecture'),
    'download' || 'downloads' || 'ytdl' || 'youtube' => tr('Téléchargements'),
    'scan' || 'library' || 'catalogue' || 'indexation' => tr('Bibliothèques'),
    'tasks' ||
    'task' ||
    'autopilot' ||
    'maintenance' ||
    'segments' => tr('Tâches de fond'),
    'storage' || 'stockage' => tr('Stockage'),
    'req' || 'http' || 'access' || 'waitress' => tr('Requêtes HTTP'),
    'accounts' || 'auth' || 'comptes' => tr('Comptes'),
    'server' || 'serveur' || '' => tr('Serveur'),
    _ => tag,
  };

  String get summary {
    final message = _read(row['msg'], tr('Événement du serveur'));
    final prefix = '[$tag]';
    return tag.isNotEmpty &&
            message.startsWith(prefix) &&
            message.length > prefix.length
        ? message.substring(prefix.length).trimLeft()
        : message;
  }

  String get copyText {
    final detail = _read(row['detail']);
    return [
      if (date case final time?) '${_calendarDay(time)} · ${_clock(time)}',
      _joined([source, if (tag.isNotEmpty && tag != source) tag]),
      _read(row['msg'], tr('Événement du serveur')),
      if (detail.isNotEmpty && detail != summary) detail,
    ].join('\n');
  }

  String get searchText => '$copyText ${_filters[severity]}'.toLowerCase();
}

const _sectionTitle = TextStyle(fontSize: 15, fontWeight: FontWeight.w700);
const _rowTitle = TextStyle(
  fontSize: 13,
  fontWeight: FontWeight.w600,
  height: 1.25,
);
const _small = TextStyle(color: muted, fontSize: 11, height: 1.3);
final _secret = RegExp(
  r'''\b(api[_-]?key|authorization|password|passwd|secret|token|tk)["']?\s*([:=])\s*(?:(?:basic|bearer)\s+)?("[^"\r\n]*"|'[^'\r\n]*'|[^\s,&;]+)''',
  caseSensitive: false,
);
final _bearer = RegExp(r'\bbearer\s+[^\s,;&]+', caseSensitive: false);
final _credentials = RegExp(
  r'(https?://)[^/@\s]+:[^/@\s]+@',
  caseSensitive: false,
);

String _read(Object? value, [String fallback = '']) {
  if (value is! String || value.trim().isEmpty) return fallback;
  return value
      .trim()
      .replaceAllMapped(_secret, (match) => '${match[1]}${match[2]}${tr('[masqué]')}')
      .replaceAll(_bearer, 'Bearer ${tr('[masqué]')}')
      .replaceAllMapped(_credentials, (match) => '${match[1]}${tr('[masqué]')}@');
}

String _joined(Iterable<String> parts) =>
    parts.where((part) => part.isNotEmpty).join(' · ');

DateTime? _date(Object? seconds) {
  if (seconds is! num ||
      !seconds.isFinite ||
      seconds <= 0 ||
      seconds >= 253402300800) {
    return null;
  }
  return DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
}

String _pad(int number) => '$number'.padLeft(2, '0');
String _clock(DateTime date) =>
    '${_pad(date.hour)}:${_pad(date.minute)}:${_pad(date.second)}';
String _calendarDay(DateTime date) => RegieLang.isEn
    ? cvDateLong(date)
    : '${_pad(date.day)}/${_pad(date.month)}/${date.year}';

Widget _dayDivider(DateTime? date) => Padding(
  padding: const EdgeInsets.only(top: 4, bottom: 7),
  child: Text(
    date == null ? tr('Date inconnue') : _calendarDay(date),
    style: const TextStyle(
      color: muted,
      fontSize: 11,
      fontWeight: FontWeight.w700,
      fontFeatures: tabular,
    ),
  ),
);

Widget _notice(String message, IconData icon, Color tint) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
  decoration: BoxDecoration(
    color: tint.withValues(alpha: .09),
    borderRadius: BorderRadius.circular(radiusSm),
  ),
  child: Row(
    children: [
      Icon(icon, size: 16, color: tint),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          _read(message),
          style: const TextStyle(fontSize: 12, color: foreground),
        ),
      ),
    ],
  ),
);

double? _percent(Object? value) =>
    value is num && value.isFinite ? (value / 100).clamp(0.0, 1.0) : null;

bool _isWorking(Json task) {
  if (task['running'] != true && task['in_progress'] != true) return false;
  final phase = _read(task['phase']).toLowerCase();
  if (_read(task['name']).toLowerCase() == 'pilote automatique') {
    return phase.startsWith('indexation');
  }
  return !phase.contains('attente') && !phase.contains('pause');
}
