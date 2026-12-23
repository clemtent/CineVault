import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'i18n.dart';
import 'live_playback.dart' show playbackArtworkUri;
import 'regie_theme.dart';
import 'ui_kit.dart';

/// Pages « médiathèque » façon Plex Media Server : historique de lecture,
/// correction des correspondances TMDB, tâches planifiées et accès à distance.
/// Chaque page lit le canal privé du serveur ; un serveur plus ancien qui ne
/// connaît pas la route affiche simplement un message clair.

const _slow = Duration(seconds: 20);

String _relative(String? iso) {
  final at = iso == null ? null : DateTime.tryParse(iso)?.toLocal();
  if (at == null) return '—';
  final diff = DateTime.now().difference(at);
  if (diff.inSeconds < 0) {
    final ahead = at.difference(DateTime.now());
    if (ahead.inMinutes < 60) return tr('dans {n} min', {'n': ahead.inMinutes.clamp(1, 59)});
    if (ahead.inHours < 24) return tr('dans {n} h', {'n': ahead.inHours});
    return tr('dans {n} j', {'n': ahead.inDays});
  }
  if (diff.inMinutes < 1) return tr('à l’instant');
  if (diff.inMinutes < 60) return tr('il y a {n} min', {'n': diff.inMinutes});
  if (diff.inHours < 24) return tr('il y a {n} h', {'n': diff.inHours});
  if (diff.inDays < 7) return tr('il y a {n} j', {'n': diff.inDays});
  if (RegieLang.isEn) return '${cvMonthName(at.month, short: true)} ${at.day}, ${at.year}';
  return '${at.day.toString().padLeft(2, '0')}/${at.month.toString().padLeft(2, '0')}/${at.year}';
}

String _errorText(Object error) {
  if (error is ConsoleRequestError) {
    return error.statusCode == 404
        ? tr('Redémarre le serveur pour activer cette page (mise à jour du serveur requise).')
        : error.message;
  }
  if (error is TimeoutException) return tr('Le serveur met trop de temps à répondre.');
  return tr('Serveur injoignable pour le moment.');
}

int _port(ServerController c) => (c.snapshot['port'] as num?)?.toInt() ?? c.port;

Widget _poster(ServerController c, Object? path, {double width = 42}) {
  final uri = playbackArtworkUri(path, _port(c));
  final placeholder = Container(
    width: width,
    height: width * 1.5,
    decoration: BoxDecoration(
      color: raised,
      borderRadius: BorderRadius.circular(radiusXs + 2),
    ),
    child: const Icon(Icons.movie_outlined, size: 18, color: subtle),
  );
  if (uri == null) return placeholder;
  return ClipRRect(
    borderRadius: BorderRadius.circular(radiusXs + 2),
    child: Image.network(
      uri.toString(),
      width: width,
      height: width * 1.5,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => placeholder,
      frameBuilder: (_, child, frame, sync) => sync
          ? child
          : AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: motionStandard,
              curve: motionCurve,
              child: child,
            ),
    ),
  );
}

/// Petite entrée en fondu + glissement, coupée si l'utilisateur réduit les animations.
class FadeSlideIn extends StatelessWidget {
  const FadeSlideIn({super.key, required this.child, this.index = 0});
  final Widget child;
  final int index;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final delay = (index.clamp(0, 8)) * 30;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 260 + delay),
      curve: Interval(delay / (260 + delay), 1, curve: motionCurve),
      builder: (_, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, 8 * (1 - t)), child: child),
      ),
      child: child,
    );
  }
}

Widget _loadState({
  required bool loading,
  required String? error,
  required VoidCallback onRetry,
}) {
  if (error != null) {
    return notice(
      error,
      action: TextButton(onPressed: onRetry, child: Text(tr('Réessayer'))),
    );
  }
  if (loading) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 40),
      child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
    );
  }
  return const SizedBox.shrink();
}

// ═══════════════════════════════════════════════════════════════════════════
// Historique de lecture
// ═══════════════════════════════════════════════════════════════════════════
class WatchHistoryView extends StatefulWidget {
  const WatchHistoryView({super.key, required this.controller, this.query = ''});
  final ServerController controller;
  final String query;

  @override
  State<WatchHistoryView> createState() => _WatchHistoryViewState();
}

class _WatchHistoryViewState extends State<WatchHistoryView> {
  int days = 30;
  Json data = {};
  bool loading = true;
  String? error;

  ServerController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final reply = await c.request('/watch-history?days=$days&limit=300', timeout: _slow);
      if (!mounted) return;
      setState(() {
        data = reply;
        loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = _errorText(e);
        loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final needle = widget.query.trim().toLowerCase();
    final items = objects(data['items']).where((row) {
      if (needle.isEmpty) return true;
      return '${row['title']} ${row['series']} ${row['user']}'.toLowerCase().contains(needle);
    }).toList();
    final users = objects(data['users']);
    final perDay = objects(data['per_day']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                tr('Tout ce qui a été regardé sur ce serveur, par membre. La bibliothèque privée n’y figure jamais.'),
                style: const TextStyle(color: muted, fontSize: 13),
              ),
            ),
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: 7, label: Text(tr('7 jours'))),
                ButtonSegment(value: 30, label: Text(tr('30 jours'))),
                ButtonSegment(value: 90, label: Text(tr('90 jours'))),
              ],
              selected: {days},
              onSelectionChanged: (value) {
                setState(() => days = value.first);
                unawaited(load());
              },
            ),
            const SizedBox(width: 6),
            IconButton(
              tooltip: tr('Actualiser'),
              onPressed: loading ? null : load,
              icon: const Icon(Icons.refresh_rounded, size: 19),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _loadState(loading: loading && data.isEmpty, error: error, onRetry: load),
        if (data.isNotEmpty) ...[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              _stat(tr('Lectures'), '${data['total'] ?? 0}', Icons.play_circle_outline_rounded, accent),
              _stat(tr('Heures regardées'), decimal(number(data['hours'])), Icons.schedule_rounded, blue),
              _stat(tr('Membres actifs'), '${users.length}', Icons.group_outlined, green),
            ],
          ),
          const SizedBox(height: 16),
          if (perDay.isNotEmpty) box(_DayBars(rows: perDay, days: days), padding: 16),
          if (users.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final user in users)
                  pill('${user['name']} · ${user['count']}', muted, icon: Icons.person_outline_rounded),
              ],
            ),
          ],
          const SizedBox(height: 18),
          section(tr('Lectures récentes'), trn(items.length, '{n} élément', '{n} éléments')),
          const SizedBox(height: 10),
          if (items.isEmpty)
            empty(tr('Aucune lecture sur cette période.'), icon: Icons.history_rounded)
          else
            box(
              Column(
                children: [
                  for (final (index, row) in items.indexed) ...[
                    if (index > 0) const Divider(height: 1, color: lineSoft),
                    FadeSlideIn(index: index, child: _historyRow(row)),
                  ],
                ],
              ),
              padding: 6,
            ),
        ],
      ],
    );
  }

  Widget _stat(String label, String value, IconData icon, Color tone) => SizedBox(
    width: 220,
    child: box(
      Row(
        children: [
          iconBadge(icon, tone, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, fontFeatures: tabular),
                ),
                Text(label, style: const TextStyle(color: muted, fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
      padding: 14,
    ),
  );

  Widget _historyRow(Json row) {
    final episode = row['kind'] == 'episode';
    final season = number(row['season']).toInt(), ep = number(row['episode']).toInt();
    final title = episode && '${row['series']}'.isNotEmpty
        ? '${row['series']} · ${season > 0 ? 'S${season.toString().padLeft(2, '0')}E${ep.toString().padLeft(2, '0')} · ' : ''}${row['title']}'
        : '${row['title']}${number(row['year']) > 0 ? ' (${number(row['year']).toInt()})' : ''}';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      child: Row(
        children: [
          _poster(c, row['poster_path'], width: 34),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                const SizedBox(height: 3),
                Text(
                  '${row['user']} · ${_relative(row['at'] as String?)}${number(row['duration']) > 0 ? ' · ${duration(number(row['duration']))}' : ''}',
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
              ],
            ),
          ),
          row['completed'] == true
              ? pill(tr('Terminé'), green, icon: Icons.check_rounded)
              : pill(tr('En partie'), subtle),
        ],
      ),
    );
  }
}

class _DayBars extends StatelessWidget {
  const _DayBars({required this.rows, required this.days});
  final List<Json> rows;
  final int days;

  @override
  Widget build(BuildContext context) {
    final counts = {for (final r in rows) '${r['day']}': number(r['count'])};
    final today = DateTime.now();
    final span = days > 30 ? 30 : days;
    final keys = [
      for (var i = span - 1; i >= 0; i--)
        today.subtract(Duration(days: i)).toIso8601String().substring(0, 10),
    ];
    final peak = keys.map((k) => counts[k] ?? 0).fold<double>(1, (a, b) => b > a ? b : a);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          days > 30 ? tr('Lectures par jour (30 derniers jours)') : tr('Lectures par jour'),
          style: const TextStyle(color: muted, fontSize: 12),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 64,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final key in keys)
                Expanded(
                  child: Tooltip(
                    message: tr('{date} · {n} lecture(s)', {
                      'date': RegieLang.isEn
                          ? '${key.substring(5, 7)}/${key.substring(8)}'
                          : '${key.substring(8)}/${key.substring(5, 7)}',
                      'n': (counts[key] ?? 0).toInt(),
                    }),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: (counts[key] ?? 0) / peak),
                        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 420),
                        curve: motionCurve,
                        builder: (_, v, _) => Container(
                          height: 4 + 60 * v,
                          decoration: BoxDecoration(
                            color: (counts[key] ?? 0) > 0 ? accent.withValues(alpha: .85) : raisedHi,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Corriger une correspondance (film ou série mal reconnu)
// ═══════════════════════════════════════════════════════════════════════════
class MatchFixView extends StatefulWidget {
  const MatchFixView({super.key, required this.controller});
  final ServerController controller;

  @override
  State<MatchFixView> createState() => _MatchFixViewState();
}

class _MatchFixViewState extends State<MatchFixView> {
  final search = TextEditingController();
  Timer? debounce;
  List<Json> results = [];
  bool searching = false;
  String? error;
  Json? selected;

  ServerController get c => widget.controller;

  @override
  void dispose() {
    debounce?.cancel();
    search.dispose();
    super.dispose();
  }

  void _queue(String value) {
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 320), () => unawaited(find(value)));
  }

  Future<void> find(String value) async {
    final q = value.trim();
    if (q.isEmpty) {
      setState(() {
        results = [];
        error = null;
      });
      return;
    }
    setState(() {
      searching = true;
      error = null;
    });
    try {
      final reply = await c.request('/match/search?q=${Uri.encodeQueryComponent(q)}', timeout: _slow);
      if (!mounted || search.text.trim() != q) return;
      setState(() {
        results = objects(reply['items']);
        searching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = _errorText(e);
        searching = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        tr('Un film ou une série affiche la mauvaise affiche ou le mauvais titre ? Retrouve la fiche, puis choisis la bonne œuvre sur TMDB. Le statut vu et les favoris sont conservés.'),
        style: const TextStyle(color: muted, fontSize: 13, height: 1.4),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: search,
        autofocus: true,
        onChanged: _queue,
        onSubmitted: find,
        decoration: InputDecoration(
          hintText: tr('Titre ou nom de fichier dans ta bibliothèque…'),
          prefixIcon: const Icon(Icons.search_rounded, size: 19),
          suffixIcon: searching
              ? const Padding(
                  padding: EdgeInsets.all(13),
                  child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                )
              : null,
        ),
      ),
      const SizedBox(height: 14),
      if (error != null) notice(error!),
      if (error == null && search.text.trim().isNotEmpty && !searching && results.isEmpty)
        empty(tr('Aucune fiche ne correspond.'), icon: Icons.search_off_rounded),
      if (results.isNotEmpty)
        box(
          Column(
            children: [
              for (final (index, row) in results.indexed) ...[
                if (index > 0) const Divider(height: 1, color: lineSoft),
                FadeSlideIn(
                  index: index,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(radiusSm),
                    onTap: () => _openFix(row),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                      child: Row(
                        children: [
                          _poster(c, row['poster_path'], width: 34),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${row['title']}${number(row['year']) > 0 ? ' (${number(row['year']).toInt()})' : ''}',
                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${row['file']}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: muted, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                          pill(row['kind'] == 'series' ? tr('Série') : tr('Film'), row['kind'] == 'series' ? blue : accent),
                          const SizedBox(width: 8),
                          const Icon(Icons.chevron_right_rounded, color: subtle),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          padding: 6,
        ),
    ],
  );

  Future<void> _openFix(Json row) async {
    final applied = await showDialog<Json>(
      context: context,
      builder: (_) => _MatchDialog(controller: c, item: row),
    );
    if (applied == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(tr('Fiche corrigée : {name}', {'name': applied['name'] ?? row['title']}))),
    );
    unawaited(find(search.text));
  }
}

class _MatchDialog extends StatefulWidget {
  const _MatchDialog({required this.controller, required this.item});
  final ServerController controller;
  final Json item;

  @override
  State<_MatchDialog> createState() => _MatchDialogState();
}

class _MatchDialogState extends State<_MatchDialog> {
  late final query = TextEditingController(text: '${widget.item['title']}');
  List<Json> candidates = [];
  bool loading = false, applying = false;
  String? error;

  @override
  void initState() {
    super.initState();
    unawaited(find());
  }

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  Future<void> find() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final reply = await widget.controller.request(
        '/match/tmdb?kind=${widget.item['kind']}&q=${Uri.encodeQueryComponent(query.text.trim())}',
        timeout: _slow,
      );
      if (!mounted) return;
      setState(() {
        candidates = objects(reply['results']);
        loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = _errorText(e);
        loading = false;
      });
    }
  }

  Future<void> apply(Json candidate) async {
    setState(() {
      applying = true;
      error = null;
    });
    try {
      final reply = await widget.controller.request(
        '/match/apply',
        data: {'kind': widget.item['kind'], 'key': widget.item['key'], 'tmdb_id': candidate['tmdb_id']},
        timeout: const Duration(seconds: 60),
      );
      if (!mounted) return;
      if (reply['ok'] == true) {
        Navigator.pop(context, reply);
      } else {
        setState(() {
          error = '${reply['error'] ?? tr('Correction refusée.')}';
          applying = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = _errorText(e);
        applying = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = number(widget.item['tmdb_id']).toInt();
    return AlertDialog(
      title: Text(tr('Corriger « {title} »', {'title': widget.item['title']})),
      content: SizedBox(
        width: 560,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: query,
              onSubmitted: (_) => find(),
              decoration: InputDecoration(
                labelText: tr('Rechercher sur TMDB'),
                suffixIcon: IconButton(
                  tooltip: tr('Rechercher'),
                  onPressed: loading ? null : find,
                  icon: const Icon(Icons.search_rounded),
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (error != null) ...[notice(error!), const SizedBox(height: 10)],
            if (loading || applying) const LinearProgressIndicator(minHeight: 2),
            const SizedBox(height: 6),
            Expanded(
              child: candidates.isEmpty && !loading
                  ? empty(tr('Aucun résultat sur TMDB. Essaie le titre original.'), icon: Icons.travel_explore_rounded)
                  : ListView.separated(
                      itemCount: candidates.length,
                      separatorBuilder: (_, _) => const Divider(height: 1, color: lineSoft),
                      itemBuilder: (_, index) {
                        final row = candidates[index];
                        final isCurrent = number(row['tmdb_id']).toInt() == current && current > 0;
                        return FadeSlideIn(
                          index: index,
                          child: ListTile(
                            enabled: !applying,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            leading: _poster(widget.controller, row['poster_path'], width: 36),
                            title: Text('${row['name']}${'${row['year']}'.isNotEmpty ? ' (${row['year']})' : ''}'),
                            subtitle: Text('${row['overview']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: muted)),
                            trailing: isCurrent
                                ? pill(tr('Actuelle'), green)
                                : FilledButton.tonal(onPressed: applying ? null : () => apply(row), child: Text(tr('Choisir'))),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: applying ? null : () => Navigator.pop(context), child: Text(tr('Fermer')))],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Tâches planifiées
// ═══════════════════════════════════════════════════════════════════════════
class ScheduleView extends StatefulWidget {
  const ScheduleView({super.key, required this.controller});
  final ServerController controller;

  @override
  State<ScheduleView> createState() => _ScheduleViewState();
}

class _ScheduleViewState extends State<ScheduleView> {
  Json data = {};
  bool loading = true;
  String? error;
  Timer? poll;

  ServerController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(load());
    poll = Timer.periodic(const Duration(seconds: 5), (_) {
      if (objects(data['tasks']).any((t) => t['running'] == true)) unawaited(load(quiet: true));
    });
  }

  @override
  void dispose() {
    poll?.cancel();
    super.dispose();
  }

  Future<void> load({bool quiet = false}) async {
    if (!quiet) {
      setState(() {
        loading = true;
        error = null;
      });
    }
    try {
      final reply = await c.request('/schedule', timeout: const Duration(seconds: 6));
      if (!mounted) return;
      setState(() {
        data = reply;
        loading = false;
        error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (!quiet) error = _errorText(e);
        loading = false;
      });
    }
  }

  Future<void> _post(String path, Json body, String done) async {
    try {
      final reply = await c.request(path, data: body, timeout: const Duration(seconds: 6));
      if (!mounted) return;
      if (reply['tasks'] != null) setState(() => data = reply);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
      unawaited(load(quiet: true));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_errorText(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final hours = number(data['scan_hours']).toInt();
    final raw = data['choices'];
    final choices = raw is List && raw.isNotEmpty
        ? raw.whereType<num>().map((n) => n.toInt()).toList()
        : const [0, 1, 3, 6, 12, 24];
    final tasks = objects(data['tasks']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _loadState(loading: loading && data.isEmpty, error: error, onRetry: load),
        if (data.isNotEmpty) ...[
          box(
            Row(
              children: [
                iconBadge(Icons.radar_rounded, accent),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr('Analyse automatique des bibliothèques'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                      const SizedBox(height: 3),
                      Text(
                        tr('Complète la surveillance des dossiers : utile pour les disques réseau qui ne signalent pas leurs changements.'),
                        style: const TextStyle(color: muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                DropdownButton<int>(
                  value: choices.contains(hours) ? hours : 0,
                  underline: const SizedBox.shrink(),
                  borderRadius: BorderRadius.circular(radiusSm),
                  items: [
                    for (final h in choices)
                      DropdownMenuItem(value: h, child: Text(h == 0 ? tr('Désactivée') : h == 24 ? tr('Chaque jour') : tr('Toutes les {h} h', {'h': h}))),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    unawaited(_post('/schedule', {'scan_hours': value},
                        value == 0 ? tr('Analyse automatique désactivée') : tr('Analyse planifiée enregistrée')));
                  },
                ),
              ],
            ),
            padding: 16,
          ),
          const SizedBox(height: 20),
          section(tr('Tâches du serveur'), tr('Elles tournent seules ; tu peux aussi les lancer tout de suite.'),
              trailing: IconButton(tooltip: tr('Actualiser'), onPressed: load, icon: const Icon(Icons.refresh_rounded, size: 19))),
          const SizedBox(height: 10),
          box(
            Column(
              children: [
                for (final (index, task) in tasks.indexed) ...[
                  if (index > 0) const Divider(height: 1, color: lineSoft),
                  FadeSlideIn(index: index, child: _taskRow(task)),
                ],
              ],
            ),
            padding: 6,
          ),
        ],
      ],
    );
  }

  Widget _taskRow(Json task) {
    final running = task['running'] == true;
    final ok = task['ok'];
    final Color tone = running ? blue : ok == false ? red : ok == true ? green : subtle;
    final icon = switch (task['id']) {
      'scan' => Icons.radar_rounded,
      'housekeeping' => Icons.cleaning_services_outlined,
      'weekly' => Icons.backup_outlined,
      'monthly' => Icons.inventory_2_outlined,
      'hls' => Icons.layers_clear_outlined,
      _ => Icons.task_alt_rounded,
    };
    final status = running
        ? tr('En cours…')
        : ok == false
            ? tr('Échec {when}', {'when': _relative(task['last'] as String?)})
            : task['last'] != null
                ? tr('Réussie {when}', {'when': _relative(task['last'] as String?)})
                : tr('Pas encore exécutée');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
      child: Row(
        children: [
          iconBadge(icon, tone, size: 36),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${task['label']}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                const SizedBox(height: 3),
                Text('${task['detail'] ?? ''}', style: const TextStyle(color: muted, fontSize: 12)),
                if (ok == false && '${task['error'] ?? ''}'.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text('${task['error']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: red, fontSize: 11)),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 190,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('${task['when'] ?? ''}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(
                  task['next'] != null && !running
                      ? tr('{status} · prochaine {when}', {'status': status, 'when': _relative(task['next'] as String?)})
                      : status,
                  textAlign: TextAlign.end,
                  style: TextStyle(color: tone, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          AnimatedSwitcher(
            duration: motionStandard,
            child: running
                ? const SizedBox(
                    key: ValueKey('running'),
                    width: 92,
                    child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                  )
                : SizedBox(
                    key: const ValueKey('idle'),
                    width: 92,
                    child: OutlinedButton(
                      onPressed: () => _post('/schedule/run', {'task': task['id']}, tr('« {label} » lancée', {'label': task['label']})),
                      child: Text(tr('Lancer')),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Accès à distance
// ═══════════════════════════════════════════════════════════════════════════
class RemoteAccessView extends StatefulWidget {
  const RemoteAccessView({super.key, required this.controller});
  final ServerController controller;

  @override
  State<RemoteAccessView> createState() => _RemoteAccessViewState();
}

class _RemoteAccessViewState extends State<RemoteAccessView> {
  Json data = {};
  Json? test;
  Json? upnp;
  bool loading = true, testing = false, opening = false;
  String? error;

  ServerController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final reply = await c.request('/remote', timeout: const Duration(seconds: 6));
      if (!mounted) return;
      setState(() {
        data = reply;
        upnp ??= object(reply['upnp']).isEmpty ? null : object(reply['upnp']);
        loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = _errorText(e);
        loading = false;
      });
    }
  }

  Future<void> runTest() async {
    setState(() => testing = true);
    try {
      final reply = await c.request('/remote/test', data: {}, timeout: _slow);
      if (mounted) setState(() => test = reply);
    } catch (e) {
      if (mounted) setState(() => test = {'reachable': false, 'message': _errorText(e)});
    } finally {
      if (mounted) setState(() => testing = false);
    }
  }

  Future<void> openPort() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Ouvrir le port automatiquement ?')),
        content: Text(
          tr('CinéVault va demander à ton routeur (UPnP) de rediriger le port {port} vers ce PC. Ton serveur sera joignable depuis Internet ; seuls les comptes de ton foyer peuvent s’y connecter.', {'port': data['port'] ?? c.port}),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Annuler'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Ouvrir le port'))),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => opening = true);
    try {
      final reply = await c.request('/remote/upnp', data: {}, timeout: _slow);
      if (mounted) setState(() => upnp = reply);
    } catch (e) {
      if (mounted) setState(() => upnp = {'ok': false, 'message': _errorText(e)});
    } finally {
      if (mounted) setState(() => opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ip = '${data['public_ip'] ?? ''}';
    final url = '${data['configured_url'] ?? ''}'.isNotEmpty ? '${data['configured_url']}' : '${data['public_url'] ?? ''}';
    final reachable = test?['reachable'];
    final localIps = (data['local_ips'] is List ? data['local_ips'] as List : const []).map((e) => '$e').toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _loadState(loading: loading && data.isEmpty, error: error, onRetry: load),
        if (data.isNotEmpty) ...[
          FadeSlideIn(
            child: box(
              Row(
                children: [
                  AnimatedContainer(
                    duration: motionStandard,
                    curve: motionCurve,
                    child: iconBadge(
                      reachable == true ? Icons.public_rounded : Icons.public_off_rounded,
                      reachable == true ? green : reachable == false ? warning : subtle,
                      size: 48,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          reachable == true
                              ? tr('Accessible depuis l’extérieur')
                              : reachable == false
                                  ? tr('Pas joignable depuis l’extérieur')
                                  : data['tunnel'] == true
                                      ? tr('Tunnel sécurisé actif')
                                      : tr('Accès hors de la maison'),
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          test?['message'] as String? ??
                              tr('Teste la connexion pour savoir si tes proches peuvent regarder hors de la maison.'),
                          style: const TextStyle(color: muted, fontSize: 12, height: 1.35),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: testing ? null : runTest,
                    icon: testing
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.network_check_rounded, size: 18),
                    label: Text(tr('Tester')),
                  ),
                ],
              ),
              padding: 18,
            ),
          ),
          const SizedBox(height: 16),
          FadeSlideIn(
            index: 1,
            child: box(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  section(tr('Adresses'), tr('À partager avec ton foyer selon l’endroit où il se trouve.')),
                  const SizedBox(height: 8),
                  _copyRow(tr('Adresse publique'), ip.isEmpty ? tr('Inconnue pour le moment') : ip, copy: ip),
                  _copyRow(tr('Lien hors maison'), url.isEmpty ? tr('Indisponible') : url, copy: url),
                  _copyRow(tr('Port du serveur'), '${data['port'] ?? c.port}', copy: '${data['port'] ?? c.port}'),
                  for (final local in localIps) _copyRow(tr('Réseau local'), 'http://$local:${data['port'] ?? c.port}', copy: 'http://$local:${data['port'] ?? c.port}'),
                  keyValue(tr('Dernière connexion distante'), data['last_remote'] == null ? tr('Aucune récemment') : _relative('${data['last_remote']}')),
                  keyValue(tr('Connexions distantes récentes'), '${data['remote_connections'] ?? 0}'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          FadeSlideIn(
            index: 2,
            child: box(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  section(tr('Ouvrir le port'), tr('Si le test échoue, le routeur bloque l’entrée. CinéVault peut lui demander d’ouvrir le port (UPnP).')),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: opening ? null : openPort,
                        icon: opening
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.router_outlined, size: 18),
                        label: Text(tr('Ouvrir automatiquement (UPnP)')),
                      ),
                      const SizedBox(width: 12),
                      if (upnp != null)
                        Expanded(
                          child: Text(
                            '${upnp!['message'] ?? ''}',
                            style: TextStyle(color: upnp!['ok'] == true ? green : warning, fontSize: 12),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    tr('Sinon, dans l’interface de ta box : redirige le port TCP ci-dessus vers l’adresse locale de ce PC.'),
                    style: const TextStyle(color: subtle, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _copyRow(String label, String value, {required String copy}) => Row(
    children: [
      Expanded(child: keyValue(label, value)),
      if (copy.isNotEmpty)
        IconButton(
          tooltip: tr('Copier'),
          iconSize: 16,
          onPressed: () {
            Clipboard.setData(ClipboardData(text: copy));
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Copié'))));
          },
          icon: const Icon(Icons.copy_rounded),
        ),
    ],
  );
}
