import '../i18n.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_detail.dart';
import '../models.dart';
import 'series_detail_screen.dart';
import 'tmdb_detail_screen.dart';

/// Page CRÉATEUR de série (page personne, DESIGN_SYSTEM §6.12) : ses séries en
/// bibliothèque + bio + 3 créateurs au STYLE SIMILAIRE (cosine genres) — équivalent
/// séries de la page Réalisateur.
class CreatorScreen extends StatefulWidget {
  final String name;
  const CreatorScreen({super.key, required this.name});
  @override
  State<CreatorScreen> createState() => _CreatorScreenState();
}

class _CreatorScreenState extends State<CreatorScreen> {
  late final Api _api;
  Map<String, dynamic> _data = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
  }

  Future<void> _load() async {
    if (!_loading) setState(() => _loading = true);
    Map<String, dynamic> d = const {};
    try { d = await _api.seriesCreator(widget.name); } catch (_) {}
    if (mounted) setState(() { _data = d; _loading = false; });
  }

  Series? _local(Map<String, dynamic> m) {
    final key = '${m['show_key'] ?? ''}';
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final app = context.read<AppState>();
    for (final x in app.series) {
      if ((key.isNotEmpty && x.showKey == key) || (tid > 0 && x.tmdbId == tid)) return x;
    }
    return null;
  }

  void _openSeries(Map<String, dynamic> m) {
    final key = '${m['show_key'] ?? ''}';
    final s = _local(m);
    if (s != null) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: s)));
      return;
    }
    // Repli : la série n'est pas (encore) en cache local → on la reconstruit depuis le pack.
    if (key.isNotEmpty) {
      final fa = '${m['year'] ?? ''}';
      final built = Series.fromJson({
        'name': m['name'], 'show_key': key, 'poster_path': m['poster_path'],
        'backdrop_path': m['backdrop_path'], 'overview': m['overview'],
        'first_air_date': fa.length == 4 ? '$fa-01-01' : '',
        'tmdb_id': m['tmdb_id'], 'number_of_seasons': 0, 'vote_average': m['vote_average'],
      });
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: built)));
      return;
    }
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    if (tid > 0) {
      Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => TmdbDetailScreen(tmdbId: tid, mediaType: 'tv')));
    }
  }

  Widget _poster(Map<String, dynamic> m, double width, {bool expand = false}) {
    final p = '${m['poster_path'] ?? ''}';
    final year = '${m['year'] ?? ''}';
    return DetailPosterTile(
      title: '${m['name'] ?? ''}',
      subtitle: year.isNotEmpty && year != '0' ? year : '',
      imageUrl: p.isNotEmpty ? _api.imageUrl(p, size: 'w342') : '',
      width: width,
      expand: expand,
      watched: _local(m)?.watched ?? false,
      onTap: () => _openSeries(m),
    );
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final series = (_data['series'] as List?) ?? const [];
    final similar = (_data['similar'] as List?) ?? const [];
    final bio = '${_data['biography'] ?? ''}'.trim();
    final photo = '${_data['profile_path'] ?? ''}';
    final n = series.length;

    return Scaffold(
      backgroundColor: CvColors.bg,
      body: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: PersonHeader(
            name: widget.name,
            imageUrl: photo.isNotEmpty ? _api.imageUrl(photo, size: 'w342') : '',
            role: 'Création',
            facts: _loading ? '' : tr('{n} série{s} dans ta bibliothèque', {'n': n, 's': n > 1 ? 's' : ''}),
          ),
        ),
        if (bio.isNotEmpty) DetailBlock(top: 0, child: SynopsisBlock(text: bio, title: tr('Biographie'), lines: 5)),
        if (_loading)
          const SliverToBoxAdapter(child: DetailBodySkeleton(rows: 3, cta: false))
        else if (_data.isEmpty)
          SliverToBoxAdapter(
            child: CvError(
              title: tr('Page indisponible'),
              message: tr('Le serveur ne répond pas. Vérifie la connexion puis réessaie.'),
              onRetry: _load,
            ),
          )
        else if (series.isEmpty && similar.isEmpty)
          // Réponse reçue mais rien à montrer : on le DIT (pas une page vide).
          SliverToBoxAdapter(
            child: CvEmpty(
              icon: Icons.live_tv_rounded,
              title: tr('Aucune série dans ta bibliothèque'),
              message: tr('Rien de cette personne sur le serveur pour le moment.'),
            ),
          )
        else ...[
          if (series.isNotEmpty) ...[
            DetailBlock(child: DetailSectionTitle(tr('Ses séries chez toi'), count: n)),
            SliverToBoxAdapter(child: SizedBox(height: CvSpace.rowHeadGap(f))),
            PersonPosterGrid(
              itemCount: series.length,
              itemBuilder: (c, i, w) => _poster(Map<String, dynamic>.from(series[i] as Map), w, expand: true),
            ),
          ],
          if (similar.isNotEmpty) ...[
            DetailBlock(child: DetailSectionTitle(tr('Créateurs au style similaire'))),
            DetailBlock(
              top: CvSpace.s1,
              child: Text(tr('Si tu aimes {name}, tu aimeras peut-être :', {'name': widget.name}),
                  style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
            ),
            SliverList.builder(
              itemCount: similar.length,
              itemBuilder: (c, i) => SimilarPersonCard(
                data: Map<String, dynamic>.from(similar[i] as Map),
                listKey: 'series',
                posterBuilder: (m, w) => _poster(m, w),
                onOpen: (name) => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => CreatorScreen(name: name))),
              ),
            ),
          ],
        ],
        SliverToBoxAdapter(child: SizedBox(height: CvSpace.sectionGap(f) + MediaQuery.paddingOf(context).bottom)),
      ]),
    );
  }
}
