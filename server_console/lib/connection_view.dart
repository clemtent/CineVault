import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

class ConnectionHistoryView extends StatefulWidget {
  const ConnectionHistoryView({
    super.key,
    required this.entries,
    required this.online,
    required this.supported,
    required this.query,
    this.loading = false,
    this.error,
    this.locationAvailable,
    this.hasMore = false,
    this.onLoadOlder,
  });

  final List<Json> entries;
  final bool online;
  final bool supported;
  final String query;
  final bool loading;
  final String? error;
  final bool? locationAvailable;
  final bool hasMore;
  final VoidCallback? onLoadOlder;

  @override
  State<ConnectionHistoryView> createState() => _ConnectionHistoryViewState();
}

const _pageSize = 20;

enum _Result { success, failure, unknown }

enum _Network { local, public, unknown }

enum _Period { day, week }

class _ConnectionHistoryViewState extends State<ConnectionHistoryView> {
  _Result? _result;
  _Network? _network;
  _Period? _period;
  int _limit = _pageSize;
  (int, num, String)? _expanded;

  @override
  void didUpdateWidget(covariant ConnectionHistoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query) {
      _limit = _pageSize;
      _expanded = null;
    }
  }

  void _filter(VoidCallback update) => setState(() {
    update();
    _limit = _pageSize;
    _expanded = null;
  });

  @override
  Widget build(BuildContext context) {
    if (!widget.supported && widget.entries.isEmpty) {
      return _status(
        tr('Historique des connexions indisponible'),
        widget.loading
            ? tr('Lecture du journal privé du serveur…')
            : widget.error ??
                  (widget.online
                      ? tr('Le serveur doit charger la mise à jour pour enregistrer les nouvelles connexions.')
                      : tr('Reconnecte Régie au serveur pour consulter son historique.')),
        Icons.history_rounded,
      );
    }

    final events = widget.entries.map(_Connection.new).toList()
      ..sort((a, b) {
        final timeOrder = b.timestamp.compareTo(a.timestamp);
        return timeOrder != 0 ? timeOrder : b.sequence.compareTo(a.sequence);
      });
    final query = widget.query.trim().toLowerCase();
    final now = DateTime.now();
    final after = switch (_period) {
      _Period.day => now.subtract(const Duration(days: 1)),
      _Period.week => now.subtract(const Duration(days: 7)),
      null => null,
    };
    final filtered = events
        .where((entry) {
          return (_result == null || entry.result == _result) &&
              (_network == null || entry.network == _network) &&
              (after == null || (entry.date?.isBefore(after) == false)) &&
              (query.isEmpty || entry.searchText.contains(query));
        })
        .toList(growable: false);
    final sources = filtered
        .map((entry) => entry.locationSource)
        .where((source) => source.isNotEmpty)
        .toSet();
    final visible = filtered.take(_limit).toList(growable: false);
    final hasFilters = _result != null || _network != null || _period != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _summary(events),
        if (widget.error case final error? when error.isNotEmpty) ...[
          const SizedBox(height: 12),
          _notice(error, Icons.error_outline_rounded, warning),
        ] else if (!widget.online && events.isNotEmpty) ...[
          const SizedBox(height: 12),
          _notice(
            tr('Serveur hors ligne · dernier historique reçu'),
            Icons.sync_problem_rounded,
            warning,
          ),
        ],
        if (widget.locationAvailable == false) ...[
          const SizedBox(height: 12),
          _notice(
            tr('Localisation publique inconnue · base IP locale indisponible'),
            Icons.location_off_outlined,
            blue,
          ),
        ],
        const SizedBox(height: 16),
        box(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              section(
                tr('Dernières tentatives'),
                (filtered.length == 1
                        ? tr('{n} entrée', {'n': filtered.length})
                        : tr('{n} entrées', {'n': filtered.length})) +
                    (filtered.length == events.length
                        ? ''
                        : tr(' sur {total}', {'total': events.length})) +
                    tr(' · plus récentes en premier'),
                trailing: iconBadge(
                  Icons.manage_history_rounded,
                  blue,
                  size: 34,
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _menu<_Result>(tr('Résultat'), _result, [
                    (null, tr('Tous les résultats')),
                    (_Result.success, tr('Réussies')),
                    (_Result.failure, tr('Refusées')),
                  ], (value) => _filter(() => _result = value)),
                  _menu<_Network>(tr('Réseau'), _network, [
                    (null, tr('Tous les réseaux')),
                    (_Network.local, tr('Réseau local')),
                    (_Network.public, tr('Réseau public')),
                    (_Network.unknown, tr('Réseau inconnu')),
                  ], (value) => _filter(() => _network = value)),
                  _menu<_Period>(tr('Période'), _period, [
                    (null, tr('Tout l’historique')),
                    (_Period.day, tr('Dernières 24 h')),
                    (_Period.week, tr('Derniers 7 jours')),
                  ], (value) => _filter(() => _period = value)),
                  if (hasFilters)
                    TextButton(
                      onPressed: () => _filter(() {
                        _result = null;
                        _network = null;
                        _period = null;
                      }),
                      child: Text(tr('Effacer les filtres')),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (visible.isEmpty)
                _empty(events.isEmpty, hasFilters || query.isNotEmpty)
              else
                for (var i = 0; i < visible.length; i++) ...[
                  if (i == 0 || !_sameDay(visible[i - 1].date, visible[i].date))
                    Padding(
                      padding: const EdgeInsets.fromLTRB(0, 8, 0, 6),
                      child: Text(
                        _day(visible[i].date) ?? tr('Date inconnue'),
                        style: const TextStyle(
                          color: muted,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 7),
                    child: _ConnectionTile(
                      entry: visible[i],
                      expanded: _expanded == visible[i].key,
                      onTap: () => setState(() {
                        final key = visible[i].key;
                        _expanded = _expanded == key ? null : key;
                      }),
                    ),
                  ),
                ],
              if (visible.length < filtered.length)
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () => setState(() => _limit += _pageSize),
                    icon: const Icon(Icons.expand_more_rounded, size: 17),
                    label: Text(tr('Afficher plus')),
                  ),
                )
              else if (widget.hasMore)
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: widget.loading ? null : widget.onLoadOlder,
                    icon: const Icon(Icons.history_rounded, size: 17),
                    label: Text(
                      widget.loading
                          ? tr('Chargement…')
                          : tr('Charger les connexions précédentes'),
                    ),
                  ),
                ),
              if (sources.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  tr('Géolocalisation IP · {sources}', {
                    'sources': sources
                        .map((source) => source == 'DB-IP Lite' ? 'DB-IP.com (Lite)' : source)
                        .join(', '),
                  }),
                  style: const TextStyle(color: muted, fontSize: 11),
                ),
              ],
            ],
          ),
          padding: 16,
        ),
      ],
    );
  }

  Widget _summary(List<_Connection> events) {
    final successful = events
        .where((entry) => entry.result == _Result.success)
        .length;
    final failures = events
        .where((entry) => entry.result == _Result.failure)
        .length;
    final public = events
        .where((entry) => entry.network == _Network.public)
        .length;
    return box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          section(
            tr('Historique des connexions'),
            tr('Tentatives chargées · localisation IP approximative'),
          ),
          const SizedBox(height: 13),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              _metric(
                tr('Réussies'),
                successful,
                green,
                Icons.check_circle_outline_rounded,
              ),
              _metric(tr('Refusées'), failures, red, Icons.block_rounded),
              _metric(tr('Réseau public'), public, blue, Icons.public_rounded),
            ],
          ),
        ],
      ),
      padding: 16,
    );
  }

  Widget _empty(bool noEvents, bool filtered) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Text(
      filtered
          ? tr('Aucune tentative ne correspond à ces filtres.')
          : widget.loading && noEvents
          ? tr('Chargement des connexions…')
          : tr('Aucune tentative enregistrée pour le moment.'),
      style: const TextStyle(color: muted),
    ),
  );
}

class _ConnectionTile extends StatelessWidget {
  const _ConnectionTile({
    required this.entry,
    required this.expanded,
    required this.onTap,
  });

  final _Connection entry;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hue = switch (entry.result) {
      _Result.success => green,
      _Result.failure => red,
      _Result.unknown => muted,
    };
    return Material(
      color: raised,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radiusSm),
        side: BorderSide(
          color: expanded ? blue.withValues(alpha: .5) : lineSoft,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  iconBadge(entry.icon, hue, size: 31),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 9,
                          runSpacing: 5,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (entry.date != null)
                              Text(
                                _clock(entry.date!),
                                style: _subtle.copyWith(fontFeatures: tabular),
                              ),
                            Text(
                              entry.resultLabel,
                              style: TextStyle(
                                color: hue,
                                fontWeight: FontWeight.w600,
                                fontSize: 12,
                              ),
                            ),
                            Text(
                              entry.identity,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 14,
                          runSpacing: 5,
                          children: [
                            Text(entry.deviceLabel, style: _subtle),
                            Text(entry.locationLabel, style: _subtle),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: muted,
                    size: 18,
                  ),
                ],
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 12),
                  Wrap(
                    spacing: 15,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (entry.method.isNotEmpty)
                        Text(entry.method, style: _subtle),
                      SelectableText(
                        entry.ip.isEmpty
                            ? tr('Adresse IP indisponible')
                            : tr('Adresse IP · {ip}', {'ip': entry.ip}),
                        style: _subtle.copyWith(fontFeatures: tabular),
                      ),
                      if (entry.ip.isNotEmpty)
                        TextButton.icon(
                          icon: const Icon(
                            Icons.content_copy_outlined,
                            size: 15,
                          ),
                          label: Text(tr('Copier l’IP')),
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: entry.ip),
                            );
                            if (!context.mounted) return;
                            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                              SnackBar(
                                content: Text(tr('Adresse IP copiée')),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Connection {
  _Connection(this.data) : location = object(data['location']);

  final Json data;
  final Json location;

  int get sequence => data['seq'] is int ? data['seq'] as int : 0;
  num get timestamp => data['ts'] is num ? data['ts'] as num : 0;
  DateTime? get date {
    final seconds = timestamp;
    if (!seconds.isFinite || seconds <= 0 || seconds > 253402300799) {
      return null;
    }
    return DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
  }

  (int, num, String) get key => (sequence, timestamp, ip);
  String get ip => _value(data['ip']);
  String get locationSource => _value(location['source']);
  _Result get result => switch (data['status']) {
    'success' => _Result.success,
    'failure' => _Result.failure,
    _ => _Result.unknown,
  };
  _Network get network => switch (location['scope']) {
    'local' => _Network.local,
    'public' => _Network.public,
    _ => _Network.unknown,
  };
  String get identity => switch (result) {
    _Result.success =>
      _value(data['account']).isNotEmpty
          ? _value(data['account'])
          : tr('Compte non identifié'),
    _Result.failure => tr('Tentative de connexion'),
    _Result.unknown => tr('Connexion'),
  };
  String get resultLabel => switch (result) {
    _Result.success => tr('Réussie'),
    _Result.failure => tr('Refusée'),
    _Result.unknown => tr('Résultat inconnu'),
  };
  IconData get icon => switch (result) {
    _Result.success => Icons.login_rounded,
    _Result.failure => Icons.block_rounded,
    _Result.unknown => Icons.help_outline_rounded,
  };
  String get method => switch (data['method']) {
    'password' => tr('Mot de passe'),
    'tv_pair' => tr('Association TV'),
    'registration' => tr('Création de compte'),
    _ => '',
  };
  String get deviceLabel {
    final parts = _distinct([
      _value(data['device']),
      _value(data['app']),
      _value(data['browser']),
      _value(data['platform']),
    ]);
    return parts.isEmpty ? tr('Appareil non identifié') : parts.join(' · ');
  }

  String get locationLabel {
    if (network == _Network.local) return tr('Réseau local');
    if (network == _Network.unknown) return tr('Réseau inconnu');
    final place = _distinct([
      _value(location['city']),
      _value(location['region']),
      _value(location['country']),
    ]);
    return place.isEmpty
        ? tr('Réseau public · lieu non déterminé')
        : tr('{place} · estimation IP', {'place': place.join(', ')});
  }

  String get searchText => [
    identity,
    resultLabel,
    deviceLabel,
    locationLabel,
    method,
    ip,
    if (date case final value?) ...[_day(value)!, _clock(value)],
  ].join(' ').toLowerCase();
}

const _subtle = TextStyle(color: muted, fontSize: 12);

String _value(dynamic value) => value is String ? value.trim() : '';

List<String> _distinct(List<String> parts) {
  final seen = <String>{};
  return parts
      .where((part) => part.isNotEmpty && seen.add(part.toLowerCase()))
      .toList(growable: false);
}

String _two(int value) => value.toString().padLeft(2, '0');
String _clock(DateTime date) =>
    '${_two(date.hour)}:${_two(date.minute)}:${_two(date.second)}';
String? _day(DateTime? date) => date == null
    ? null
    : RegieLang.isEn
    ? cvDateLong(date)
    : '${_two(date.day)}/${_two(date.month)}/${date.year}';
bool _sameDay(DateTime? a, DateTime? b) => _day(a) == _day(b);

Widget _notice(String text, IconData icon, Color color) => box(
  Row(
    children: [
      Icon(icon, size: 17, color: color),
      const SizedBox(width: 8),
      Expanded(child: Text(text, style: _subtle)),
    ],
  ),
  padding: 12,
);

Widget _status(String title, String message, IconData icon) => box(
  section(title, message, trailing: iconBadge(icon, blue, size: 34)),
  padding: 16,
);

Widget _metric(String label, int count, Color tint, IconData icon) => Container(
  constraints: const BoxConstraints(minWidth: 134),
  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
  decoration: BoxDecoration(
    color: raised,
    borderRadius: BorderRadius.circular(radiusSm),
    border: Border.all(color: lineSoft),
  ),
  child: Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, color: tint, size: 16),
      const SizedBox(width: 7),
      Text(
        '$count',
        style: TextStyle(
          color: tint,
          fontWeight: FontWeight.w700,
          fontFeatures: tabular,
        ),
      ),
      const SizedBox(width: 7),
      Text(label, style: _subtle),
    ],
  ),
);

Widget _menu<T>(
  String title,
  T? value,
  List<(T?, String)> choices,
  ValueChanged<T?> onSelected,
) => PopupMenuButton<int>(
  tooltip: title,
  onSelected: (index) => onSelected(choices[index].$1),
  itemBuilder: (context) => [
    for (var i = 0; i < choices.length; i++)
      CheckedPopupMenuItem<int>(
        checked: choices[i].$1 == value,
        value: i,
        child: Text(choices[i].$2),
      ),
  ],
  child: Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: raised,
      border: Border.all(color: line),
      borderRadius: BorderRadius.circular(radiusSm),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          choices.firstWhere((choice) => choice.$1 == value).$2,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 4),
        const Icon(Icons.arrow_drop_down_rounded, size: 16),
      ],
    ),
  ),
);
