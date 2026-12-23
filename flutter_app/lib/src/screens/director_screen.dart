import '../i18n.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_detail.dart';
import '../models.dart';
import 'detail_screen.dart';
import 'tmdb_detail_screen.dart';

/// Page RÉALISATEUR (page personne, DESIGN_SYSTEM §6.12) : ses films en bibliothèque
/// + bio + 3 réalisateurs au STYLE SIMILAIRE (cosine genres+thèmes) — découverte
/// transversale absente de TMDB.
class DirectorScreen extends StatefulWidget {
  final String name;
  const DirectorScreen({super.key, required this.name});
  @override
  State<DirectorScreen> createState() => _DirectorScreenState();
}

class _DirectorScreenState extends State<DirectorScreen> {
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
    try { d = await _api.director(widget.name); } catch (_) {}
    if (mounted) setState(() { _data = d; _loading = false; });
  }

  void _openFilm(Map<String, dynamic> m) {
    final fp = '${m['file_path'] ?? ''}';
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final mv = _local(tid, fp);
    if (mv != null) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: mv)));
    } else if (tid > 0) {
      Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => TmdbDetailScreen(tmdbId: tid, mediaType: 'movie')));
    }
  }

  // Par chemin puis par tmdb_id (les chemins changent aux migrations de partages).
  Movie? _local(int tid, String fp) {
    final app = context.read<AppState>();
    if (fp.isNotEmpty) {
      for (final x in app.movies) {
        if (x.filePath == fp) return x;
      }
    }
    if (tid > 0) {
      for (final x in app.movies) {
        if (x.tmdbId == tid) return x;
      }
    }
    return null;
  }

  Widget _poster(Map<String, dynamic> m, double width, {bool expand = false}) {
    final p = '${m['poster_path'] ?? ''}';
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final local = _local(tid, '${m['file_path'] ?? ''}');
    final year = '${m['year'] ?? ''}';
    return DetailPosterTile(
      title: '${m['title'] ?? ''}',
      subtitle: year.isNotEmpty && year != '0' ? year : '',
      imageUrl: p.isNotEmpty ? _api.imageUrl(p, size: 'w342') : '',
      width: width,
      expand: expand,
      watched: local?.watched ?? false,
      onTap: () => _openFilm(m),
    );
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final films = (_data['films'] as List?) ?? const [];
    final similar = (_data['similar'] as List?) ?? const [];
    final bio = '${_data['biography'] ?? ''}'.trim();
    final photo = '${_data['profile_path'] ?? ''}';
    final n = films.length;

    return Scaffold(
      backgroundColor: CvColors.bg,
      body: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: PersonHeader(
            name: widget.name,
            imageUrl: photo.isNotEmpty ? _api.imageUrl(photo, size: 'w342') : '',
            role: 'Réalisation',
            facts: _loading ? '' : tr('{n} film{s} dans ta bibliothèque', {'n': n, 's': n > 1 ? 's' : ''}),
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
        else if (films.isEmpty && similar.isEmpty)
          // Réponse reçue mais rien à montrer : on le DIT (pas une page vide).
          SliverToBoxAdapter(
            child: CvEmpty(
              icon: Icons.movie_filter_outlined,
              title: tr('Aucun film dans ta bibliothèque'),
              message: tr('Rien de cette personne sur le serveur pour le moment.'),
            ),
          )
        else ...[
          if (films.isNotEmpty) ...[
            DetailBlock(child: DetailSectionTitle(tr('Ses films chez toi'), count: n)),
            SliverToBoxAdapter(child: SizedBox(height: CvSpace.rowHeadGap(f))),
            PersonPosterGrid(
              itemCount: films.length,
              itemBuilder: (c, i, w) => _poster(Map<String, dynamic>.from(films[i] as Map), w, expand: true),
            ),
          ],
          if (similar.isNotEmpty) ...[
            DetailBlock(child: DetailSectionTitle(tr('Réalisateurs au style similaire'))),
            DetailBlock(
              top: CvSpace.s1,
              child: Text(tr('Si tu aimes {name}, tu aimeras peut-être :', {'name': widget.name}),
                  style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
            ),
            SliverList.builder(
              itemCount: similar.length,
              itemBuilder: (c, i) => SimilarPersonCard(
                data: Map<String, dynamic>.from(similar[i] as Map),
                listKey: 'films',
                posterBuilder: (m, w) => _poster(m, w),
                onOpen: (name) => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => DirectorScreen(name: name))),
              ),
            ),
          ],
        ],
        SliverToBoxAdapter(child: SizedBox(height: CvSpace.sectionGap(f) + MediaQuery.paddingOf(context).bottom)),
      ]),
    );
  }
}
