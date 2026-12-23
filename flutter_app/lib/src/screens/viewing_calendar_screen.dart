import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../i18n.dart';
import '../design/cv_sections.dart';
import 'profile_sections.dart' show openProfileTitle;
import 'requests_screen.dart';

class ViewingCalendarScreen extends StatefulWidget {
  const ViewingCalendarScreen({super.key});

  @override
  State<ViewingCalendarScreen> createState() => _ViewingCalendarScreenState();
}

class _ViewingCalendarScreenState extends State<ViewingCalendarScreen> {
  static const _months = [
    'janvier', 'février', 'mars', 'avril', 'mai', 'juin',
    'juillet', 'août', 'septembre', 'octobre', 'novembre', 'décembre',
  ];
  final _followed = <int>{};
  final _groups = <DateTime, List<Map<String, dynamic>>>{};
  bool _loading = true;
  bool _loadingDates = false;
  bool _failed = false;
  bool _fetched = false;
  bool _inFlight = false;
  int _polls = 0;
  Timer? _retry;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  Future<void> _load({bool refresh = false}) async {
    if (_inFlight) return;
    _inFlight = true;
    _retry?.cancel();
    if (refresh) _polls = 0;
    if (!_fetched) setState(() { _loading = true; _failed = false; });
    try {
      final api = context.read<AppState>().api;
      if (api == null) throw StateError('Serveur injoignable');
      final data = await api.viewingCalendar();
      if (!mounted) return;
      final groups = <DateTime, List<Map<String, dynamic>>>{};
      for (final raw in data['items'] as List? ?? const []) {
        if (raw is! Map) continue;
        final event = Map<String, dynamic>.from(raw);
        final date = DateTime.tryParse('${event['date'] ?? ''}');
        if (date != null) groups.putIfAbsent(date, () => []).add(event);
      }
      setState(() {
        _groups..clear()..addAll(groups);
        _followed..clear()..addAll((data['followed'] as List? ?? const []).whereType<int>());
        _loadingDates = data['loading'] == true;
        _loading = false;
        _failed = false;
        _fetched = true;
      });
      if (_loadingDates && _polls++ < 5) {
        _retry = Timer(const Duration(seconds: 7), () => _load());
      }
    } catch (_) {
      if (mounted) setState(() { _loading = false; _loadingDates = false; _failed = true; });
    } finally {
      _inFlight = false;
    }
  }

  String _dateLabel(DateTime date) {
    final today = DateUtils.dateOnly(DateTime.now());
    if (date == today) return tr('Aujourd’hui');
    if (CvLang.isEn) return cvDateLong(date, year: date.year != today.year);
    final day = '${date.day} ${_months[date.month - 1]}';
    return date.year == today.year ? day : '$day ${date.year}';
  }

  Widget _event(Map<String, dynamic> event) {
    final title = '${event['title'] ?? ''}';
    final episode = event['kind'] == 'episode';
    final tmdbId = event['tmdb_id'] as int? ?? 0;
    final String subtitle;
    if (episode) {
      final s = event['season'];
      final e = event['episode'];
      final name = '${event['episode_title'] ?? ''}';
      subtitle = [if (s != null && e != null) tr('Saison {s} · Épisode {e}', {'s': s, 'e': e}), if (name.isNotEmpty) name,
        if (_followed.contains(tmdbId)) tr('Série suivie')].join(' · ');
    } else {
      subtitle = event['status'] == 'added' ? tr('Demande ajoutée à la bibliothèque') : tr('Demande acceptée');
    }
    return CvSettingTile(icon: episode ? Icons.live_tv_rounded : Icons.inbox_outlined,
      title: title, subtitle: subtitle, onTap: () {
        if (episode) {
          openProfileTitle(context, series: true, tmdbId: tmdbId, title: title);
        } else {
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RequestsScreen()));
        }
      });
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return CvPage(title: tr('Mon calendrier'), subtitle: tr('Épisodes et demandes'), maxWidth: 900,
      actions: [CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Actualiser'),
        onPressed: () => _load(refresh: true))],
      children: [
        if (_loading) const Center(child: CircularProgressIndicator())
        else if (_failed && _groups.isEmpty)
          CvError(title: tr('Calendrier indisponible'), message: tr('Le calendrier n’a pas pu être chargé.'),
            onRetry: () => _load(refresh: true))
        else if (_groups.isEmpty && !_loadingDates)
          CvEmpty(icon: Icons.event_note_outlined, title: tr('Aucun événement prévu'),
            message: tr('Ouvre une fiche série puis choisis « Suivre dans le calendrier » dans Plus.')),
        if (_loadingDates) Padding(padding: const EdgeInsets.only(bottom: CvSpace.s3),
          child: Text(tr('Recherche des dates de diffusion…'), style: CvType.bodySm(f))),
        for (final entry in _groups.entries)
          CvGroupCard(title: _dateLabel(entry.key), children: [for (final event in entry.value) _event(event)]),
      ]);
  }
}
