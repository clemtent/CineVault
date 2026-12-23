import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'glass.dart';
import 'i18n.dart';
import 'theme.dart';

String _fmtDate(int ts) {
  final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
  if (CvLang.isEn) {
    return '${cvMonthName(dt.month, short: true)} ${dt.day}, ${dt.year} at ${cvTime(dt)}';
  }
  final h = dt.hour.toString().padLeft(2, '0');
  final m = dt.minute.toString().padLeft(2, '0');
  return '${dt.day} ${cvMonthName(dt.month, short: true)} ${dt.year} à $h:$m';
}

String _fmtDay(int ts) {
  final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
  if (CvLang.isEn) return '${cvMonthName(dt.month, short: true)} ${dt.day}, ${dt.year}';
  return '${dt.day} ${cvMonthName(dt.month, short: true)} ${dt.year}';
}

String _relative(int ts) {
  final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ts * 1000));
  if (d.inMinutes < 1) return tr('à l\'instant');
  if (d.inMinutes < 60) return tr('il y a {n} min', {'n': d.inMinutes});
  if (d.inHours < 24) return tr('il y a {n} h', {'n': d.inHours});
  if (d.inDays < 30) return tr('il y a {n} j', {'n': d.inDays});
  if (d.inDays < 365) return tr('il y a {n} mois', {'n': (d.inDays / 30).floor()});
  final y = (d.inDays / 365).floor();
  return trn(y, 'il y a {n} an', 'il y a {n} ans');
}

/// Pluriel du compteur (français : 0 et 1 au singulier ; anglais : seulement 1).
bool _many(int n) => CvLang.isEn ? n != 1 : n > 1;

/// Carte « Mon activité » (glass) : nb de visionnages d'un titre par l'utilisateur.
/// Au clic → feuille listant chaque date de visionnage.
class WatchActivityCard extends StatefulWidget {
  final int tmdbId;
  final String type; // 'movie' | 'tv'
  const WatchActivityCard({super.key, required this.tmdbId, required this.type});

  @override
  State<WatchActivityCard> createState() => _WatchActivityCardState();
}

class _WatchActivityCardState extends State<WatchActivityCard> {
  int _count = 0;
  List<Map<String, dynamic>> _watches = [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = context.read<AppState>().api;
    if (api == null || widget.tmdbId <= 0) {
      setState(() => _loaded = true);
      return;
    }
    final d = await api.watchActivity(widget.tmdbId, widget.type);
    if (!mounted) return;
    setState(() {
      _count = (d['count'] is num) ? (d['count'] as num).toInt() : 0;
      _watches = ((d['watches'] as List?) ?? [])
          .whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      _loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const SizedBox.shrink();
    final isTv = widget.type == 'tv';
    final seen = _count > 0;
    final title = !seen
        ? tr('Pas encore vu')
        : isTv
            ? trn(_count, '{n} épisode vu', '{n} épisodes vus')
            : (_count == 1 ? tr('Vu 1 fois') : tr('Vu {n} fois', {'n': _count}));
    final sub = seen && _watches.isNotEmpty
        ? tr('Dernier : {date}', {'date': _fmtDate((_watches.first['watched_at'] as num).toInt())})
        : (isTv ? tr('Aucun épisode terminé') : tr('Tu ne l’as pas encore terminé'));
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 2),
      child: Glass(
        radius: 16,
        blur: 18,
        onTap: seen ? _showHistory : null,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(children: [
          Container(
            width: 42, height: 42,
            decoration: BoxDecoration(
              color: (seen ? CV.accent : CV.text3).withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(seen ? Icons.history_rounded : Icons.visibility_off_rounded,
                color: seen ? CV.accent : CV.text3, size: 22),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('MON ACTIVITÉ'),
                  style: const TextStyle(color: CV.text3, fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.8)),
              const SizedBox(height: 3),
              Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: CV.text3, fontSize: 12)),
            ]),
          ),
          if (seen) const Icon(Icons.chevron_right, color: CV.text3),
        ]),
      ),
    );
  }

  void _showHistory() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        child: GlassBlur(sigma: 30,
          child: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                  colors: [Colors.white.withValues(alpha: 0.08), const Color(0xFF0A1018).withValues(alpha: 0.62)]),
              border: const Border(top: BorderSide(color: Color(0x40FFFFFF))),
            ),
            child: SafeArea(top: false, child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox(height: 10),
                Center(child: Container(width: 44, height: 4,
                    decoration: BoxDecoration(color: CV.text3, borderRadius: BorderRadius.circular(2)))),
                // En-tête résumé (gradient) : compteur + période couverte.
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                          colors: [Color(0xFF1A2980), Color(0xFF26D0CE)]),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Row(children: [
                      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${_watches.length}',
                            style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w900, height: 1)),
                        Text(widget.type == 'tv'
                                ? (_many(_watches.length) ? tr('épisodes vus') : tr('épisode vu'))
                                : (_many(_watches.length) ? tr('visionnages') : tr('visionnage')),
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                      ]),
                      const Spacer(),
                      if (_watches.isNotEmpty)
                        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Text(tr('Dernière fois'), style: TextStyle(fontSize: 11, color: Colors.white.withValues(alpha: 0.8))),
                          Text(_relative((_watches.first['watched_at'] as num).toInt()),
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          Text(tr('Depuis le {date}', {'date': _fmtDay((_watches.last['watched_at'] as num).toInt())}),
                              style: TextStyle(fontSize: 10.5, color: Colors.white.withValues(alpha: 0.8))),
                        ]),
                    ]),
                  ),
                ),
                Flexible(child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(20, 0, 18, 22),
                  itemCount: _watches.length,
                  itemBuilder: (c, i) {
                    final w = _watches[i];
                    final ts = (w['watched_at'] as num?)?.toInt() ?? 0;
                    final season = (w['season'] is num) ? (w['season'] as num).toInt() : 0;
                    final ep = (w['episode'] is num) ? (w['episode'] as num).toInt() : 0;
                    final isEp = season != 0 || ep != 0;
                    final code = isEp
                        ? 'S${season.toString().padLeft(2, '0')}E${ep.toString().padLeft(2, '0')}'
                        : '';
                    final last = i == _watches.length - 1;
                    return IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      // Ligne de temps (point + trait)
                      Column(children: [
                        Container(width: 11, height: 11, margin: const EdgeInsets.only(top: 3),
                          decoration: BoxDecoration(
                            color: const Color(0xFF34D399), shape: BoxShape.circle,
                            border: Border.all(color: const Color(0xFF34D399).withValues(alpha: 0.3), width: 3))),
                        if (!last) Expanded(child: Container(width: 2, color: const Color(0x2234D399))),
                      ]),
                      const SizedBox(width: 13),
                      Expanded(child: Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            if (code.isNotEmpty) ...[
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(color: CV.accent.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(6)),
                                child: Text(code, style: const TextStyle(color: CV.accent, fontSize: 11, fontWeight: FontWeight.w800))),
                              const SizedBox(width: 8),
                            ],
                            Text(_relative(ts), style: const TextStyle(color: CV.text3, fontSize: 11.5, fontWeight: FontWeight.w600)),
                          ]),
                          const SizedBox(height: 2),
                          Text(_fmtDate(ts), style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                        ]),
                      )),
                    ]));
                  },
                )),
              ]),
            )),
          ),
        ),
      ),
    );
  }
}
