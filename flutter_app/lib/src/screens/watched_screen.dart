import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../design/cv_cards.dart';
import '../design/cv_components.dart';
import '../i18n.dart';
import '../models.dart';
import 'detail_screen.dart';
import 'media_menu.dart';
import 'series_detail_screen.dart';

/// « Déjà vu » : films OU séries marqués vus, en grille (§4.3), avec tri et appui long
/// → menu (dont « Marquer non vu », APK-HOME-21). En-tête épinglé et opaque.
/// L'ordre « Récemment vus » demande la date de visionnage côté serveur (non exposée) :
/// en attendant, tri par ajout à la bibliothèque, A → Z ou note.
class WatchedScreen extends StatefulWidget {
  /// true = ouvre sur les séries.
  final bool series;
  const WatchedScreen({super.key, this.series = false});

  @override
  State<WatchedScreen> createState() => _WatchedScreenState();
}

class _WatchedScreenState extends State<WatchedScreen> {
  late bool _series = widget.series;
  String _sort = 'Ajout récent';
  static const List<String> _sorts = ['Ajout récent', 'A → Z', 'Mieux notés'];

  Future<void> _pickSort(BuildContext anchor) async {
    final pick = await CvMenu.show<String>(anchor,
        title: tr('Trier'), selected: _sort, items: [for (final s in _sorts) CvMenuItem(s, tr(s))]);
    if (mounted && pick != null) setState(() => _sort = pick.value);
  }

  // Listes triées mémoïsées (APK-HOME-09) : recalculées seulement si le catalogue, les
  // titres vus ou le tri changent — pas à chaque notification d'AppState.
  Object? _key;
  List<Movie> _movies = const [];
  List<Series> _seriesList = const [];

  void _derive(AppState app) {
    var sig = 0;
    for (final m in app.movies) {
      if (m.watched) sig = Object.hash(sig, m.filePath);
    }
    for (final s in app.series) {
      if (s.watched) sig = Object.hash(sig, s.showKey);
    }
    final key = Object.hash(app.movies, app.series, sig, _sort);
    if (key == _key) return;
    _key = key;
    final movies = app.watchedMovies; // déjà une copie, triée par ajout récent
    final series = app.watchedSeries;
    switch (_sort) {
      case 'A → Z':
        movies.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
        series.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case 'Mieux notés':
        movies.sort((a, b) => b.voteAverage.compareTo(a.voteAverage));
        series.sort((a, b) => b.voteAverage.compareTo(a.voteAverage));
      default:
        break; // watchedMovies est déjà trié par ajout récent
    }
    _movies = movies;
    _seriesList = series;
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    _derive(app);
    final movies = _movies;
    final series = _seriesList;
    final List<Object> items = _series ? series : movies;
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: LayoutBuilder(builder: (context, c) {
        final m = CvCardMetrics.of(context, width: c.maxWidth);
        final f = m.format;
        final cell = m.gridCellWidth();
        final api = app.api;
        return CustomScrollView(slivers: [
          SliverPersistentHeader(
            pinned: true,
            delegate: CvPageHeaderDelegate(
              title: tr('Déjà vu'),
              count: items.isEmpty
                  ? null
                  : CvLang.isEn
                      ? '${items.length} title${items.length == 1 ? '' : 's'}'
                      : '${items.length} titre${items.length > 1 ? 's' : ''}',
              topPad: MediaQuery.paddingOf(context).top,
              format: f,
              gutter: m.gutter,
              actions: [
                Builder(
                  builder: (anchor) => CvIconButton(
                    icon: Icons.swap_vert_rounded,
                    tooltip: tr('Trier : {sort}', {'sort': tr(_sort)}),
                    round: false,
                    onPressed: () => _pickSort(anchor),
                  ),
                ),
              ],
              bottom: CvSegmented<bool>(
                segments: [
                  CvSegment(false, '${tr('Films')} · ${movies.length}'),
                  CvSegment(true, '${tr('Séries')} · ${series.length}'),
                ],
                selected: _series,
                autofocusSelected: f.isTv,
                onChanged: (v) => setState(() => _series = v),
              ),
            ),
          ),
          if (items.isEmpty || api == null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: CvEmpty(
                icon: Icons.visibility_outlined,
                title: _series ? tr('Aucune série vue en entier') : tr('Aucun film vu pour le moment'),
                message: tr('Marque un titre comme vu depuis sa fiche, ou par un appui long sur son affiche.'),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(m.gutter, CvSpace.s4, m.gutter,
                  MediaQuery.paddingOf(context).bottom + CvSpace.rowGap(f)),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: m.cols,
                  crossAxisSpacing: m.gap,
                  mainAxisSpacing: CvCardMetrics.gridGapY,
                  mainAxisExtent: PosterCard.gridExtent(context, cell),
                ),
                delegate: SliverChildBuilderDelegate(
                  (c, i) {
                    final o = items[i];
                    if (o is Movie) {
                      return PosterCard(
                        expand: true,
                        width: cell,
                        imageUrl: api.imageUrl(o.posterPath.isNotEmpty ? o.posterPath : o.backdropPath,
                            size: cvPosterSize(context)),
                        title: o.title,
                        subtitle: o.year > 0 ? '${o.year}' : null,
                        quality: o.quality,
                        watched: true,
                        onTap: () => Navigator.of(context)
                            .push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: o))),
                        onLongPress: () => showMediaMenu(context, movie: o),
                      );
                    }
                    final s = o as Series;
                    return PosterCard(
                      expand: true,
                      width: cell,
                      imageUrl: api.imageUrl(s.posterPath.isNotEmpty ? s.posterPath : s.backdropPath,
                          size: cvPosterSize(context)),
                      title: s.name,
                      subtitle: s.year > 0 ? '${s.year}' : null,
                      watched: true,
                      onTap: () => Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: s))),
                      onLongPress: () => showMediaMenu(context, series: s),
                    );
                  },
                  childCount: items.length,
                ),
              ),
            ),
        ]);
      }),
    );
  }
}
