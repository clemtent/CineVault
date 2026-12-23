import '../i18n.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../glass.dart';
import '../theme.dart';

/// Feuille ADMIN « Corriger la fiche » : cherche le bon titre sur TMDB, l'admin
/// choisit → le serveur ré-enrichit (nom, année, affiche, synopsis, épisodes).
Future<void> showFixMatchSheet(
  BuildContext context, {
  required String kind,        // 'movie' | 'series'
  required String matchKey,    // file_path (film) | show_key (série)
  required String currentName,
  VoidCallback? onFixed,
}) {
  return showModalBottomSheet(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => _FixMatchSheet(kind: kind, matchKey: matchKey, currentName: currentName, onFixed: onFixed),
  );
}

class _FixMatchSheet extends StatefulWidget {
  final String kind, matchKey, currentName;
  final VoidCallback? onFixed;
  const _FixMatchSheet({required this.kind, required this.matchKey, required this.currentName, this.onFixed});
  @override
  State<_FixMatchSheet> createState() => _FixMatchSheetState();
}

class _FixMatchSheetState extends State<_FixMatchSheet> {
  late final TextEditingController _ctrl;
  List<dynamic> _results = const [];
  bool _loading = false;
  int? _applying;

  String get _type => widget.kind == 'series' ? 'tv' : 'movie';

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.currentName);
    _search();
  }

  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }

  Future<void> _search() async {
    final q = _ctrl.text.trim();
    if (q.isEmpty) return;
    setState(() => _loading = true);
    final api = context.read<AppState>().api;
    final res = await api?.adminTmdbSearch(q, _type) ?? const [];
    if (mounted) setState(() { _results = res; _loading = false; });
  }

  Future<void> _apply(Map<String, dynamic> c) async {
    final id = int.tryParse('${c['tmdb_id'] ?? ''}') ?? 0;
    if (id == 0) return;
    setState(() => _applying = id);
    final api = context.read<AppState>().api;
    final res = await api?.adminFixMatch(widget.kind, widget.matchKey, id) ?? {'ok': false};
    if (!mounted) return;
    setState(() => _applying = null);
    if (res['ok'] == true) {
      Navigator.pop(context);
      final extra = res['episodes_updated'] != null ? tr(' ({res} épisodes)', {'res': res['episodes_updated']}) : '';
      glassSnack(context, tr('Fiche corrigée : {res}{extra}', {'res': res['name'] ?? '', 'extra': extra}),
          icon: Icons.check_circle_rounded, color: const Color(0xFF34D399));
      widget.onFixed?.call();
    } else {
      glassSnack(context, tr('Échec : {res}', {'res': res['error'] ?? 'erreur'}), icon: Icons.error_outline_rounded);
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = context.read<AppState>().api;
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
      child: GlassBlur(sigma: 30,
        child: Container(
          height: MediaQuery.of(context).size.height * 0.82,
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                colors: [Colors.white.withValues(alpha: 0.08), const Color(0xF20A1018)]),
            border: const Border(top: BorderSide(color: Color(0x33FFFFFF))),
          ),
          child: SafeArea(
            top: false,
            child: Column(children: [
              const SizedBox(height: 10),
              Container(width: 44, height: 4, decoration: BoxDecoration(color: CV.text3, borderRadius: BorderRadius.circular(2))),
              Padding(
                padding: EdgeInsets.fromLTRB(20, 14, 20, 4),
                child: Align(alignment: Alignment.centerLeft,
                    child: Text(tr('Corriger la fiche (admin)'), style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17))),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      style: const TextStyle(color: CV.text),
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _search(),
                      decoration: InputDecoration(
                        hintText: tr('Chercher le bon titre…'),
                        hintStyle: const TextStyle(color: CV.text3),
                        filled: true, fillColor: Colors.white.withValues(alpha: 0.06),
                        prefixIcon: const Icon(Icons.search, color: CV.text3),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                        contentPadding: const EdgeInsets.symmetric(vertical: 0),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Material(
                    color: CV.accent, borderRadius: BorderRadius.circular(12),
                    child: InkWell(borderRadius: BorderRadius.circular(12), onTap: _search,
                      child: const Padding(padding: EdgeInsets.all(13), child: Icon(Icons.search, color: Color(0xFF04121C)))),
                  ),
                ]),
              ),
              if (_loading) const Padding(padding: EdgeInsets.all(20), child: CircularProgressIndicator()),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 16),
                  itemCount: _results.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (c, i) {
                    final m = Map<String, dynamic>.from(_results[i] as Map);
                    final pp = '${m['poster_path'] ?? ''}';
                    final id = int.tryParse('${m['tmdb_id'] ?? ''}') ?? 0;
                    return Material(
                      color: Colors.white.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(13),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(13),
                        onTap: _applying == null ? () => _apply(m) : null,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Row(children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: SizedBox(width: 52, height: 78,
                                child: pp.isNotEmpty && api != null
                                    ? CachedNetworkImage(imageUrl: api.imageUrl(pp, size: 'w185'), fit: BoxFit.cover,
                                        errorWidget: (a, b, e) => Container(color: CV.surface))
                                    : Container(color: CV.surface, child: const Icon(Icons.movie, color: CV.text3))),
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Row(children: [
                                  Expanded(child: Text('${m['name'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14))),
                                  if ('${m['year'] ?? ''}'.isNotEmpty)
                                    Text('${m['year']}', style: const TextStyle(color: CV.accent, fontWeight: FontWeight.w700, fontSize: 12.5)),
                                ]),
                                const SizedBox(height: 2),
                                Text('${m['vote_count'] ?? 0} votes', style: const TextStyle(color: CV.text3, fontSize: 10.5)),
                                const SizedBox(height: 3),
                                Text('${m['overview'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: CV.text2, fontSize: 11.5, height: 1.3)),
                              ]),
                            ),
                            if (_applying == id)
                              const Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                            else
                              const Icon(Icons.chevron_right_rounded, color: CV.text3),
                          ]),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
