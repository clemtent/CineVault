import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../design/cv_cards.dart';
import '../design/cv_components.dart';
import '../i18n.dart';
import '../models.dart';
import 'detail_screen.dart';
import 'main_shell.dart' show shellBottomInset;
import 'media_menu.dart';
import 'series_detail_screen.dart';

/// « Ma liste » (C6, favoris PAR COMPTE) : films ET séries, en grille (§4.3), en-tête
/// épinglé opaque. Appui long → menu (dont « Retirer de ma liste », retrait immédiat).
/// Les séries en favori viennent du modèle (`Series.favorite`, lu dans /api/series),
/// resynchronisé à l'ouverture et au retour d'une fiche série.
class FavoritesScreen extends StatefulWidget {
  const FavoritesScreen({super.key});

  @override
  State<FavoritesScreen> createState() => _FavoritesScreenState();
}

class _FavoritesScreenState extends State<FavoritesScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => context.read<AppState>().refreshSeriesFavorites(force: true));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final List<Object> items = [
      ...app.favorites,
      ...app.favoriteSeries,
    ];
    final ipByPath = {for (final ip in app.inProgress) ip.filePath: ip};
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
              title: tr('Ma liste'),
              count: items.isEmpty
                  ? null
                  : CvLang.isEn
                      ? '${items.length} title${items.length == 1 ? '' : 's'}'
                      : '${items.length} titre${items.length > 1 ? 's' : ''}',
              topPad: MediaQuery.paddingOf(context).top,
              format: f,
              gutter: m.gutter,
            ),
          ),
          if (items.isEmpty || api == null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: CvEmpty(
                icon: Icons.bookmark_border_rounded,
                title: tr('Ta liste est vide'),
                message: tr('Ajoute un film ou une série avec « + Ma liste » sur sa fiche ou sur l’accueil.'),
              ),
            )
          else
            SliverPadding(
              // Onglet de la coque (rail tablette / TV) ou page poussée depuis « Plus » :
              // shellBottomInset réserve la barre d'onglets / le mini-lecteur selon le cas.
              padding: EdgeInsets.fromLTRB(m.gutter, CvSpace.s4, m.gutter,
                  shellBottomInset(context) + CvSpace.rowGap(f)),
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
                      final ip = ipByPath[o.filePath];
                      return PosterCard(
                        expand: true,
                        width: cell,
                        imageUrl: api.imageUrl(o.posterPath.isNotEmpty ? o.posterPath : o.backdropPath,
                            size: cvPosterSize(context)),
                        title: o.title,
                        subtitle: o.year > 0 ? '${o.year}' : null,
                        quality: o.quality,
                        watched: o.watched,
                        isNew: o.isNew,
                        progress: ip == null || ip.duration <= 0 ? 0 : ip.position / ip.duration,
                        remaining: ip == null ? null : cvRemainingLabel(ip.position, ip.duration),
                        onTap: () => Navigator.of(context)
                            .push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: o))),
                        // Appui long → menu (dont « Retirer de ma liste ») ; retrait réel + immédiat.
                        onLongPress: () => showMediaMenu(context, movie: o, showDetails: false),
                      );
                    }
                    final s = o as Series;
                    return PosterCard(
                      expand: true,
                      width: cell,
                      imageUrl: api.imageUrl(s.posterPath.isNotEmpty ? s.posterPath : s.backdropPath,
                          size: cvPosterSize(context)),
                      title: s.name,
                      subtitle: '${tr('Série')}${s.year > 0 ? ' · ${s.year}' : ''}',
                      watched: s.watched,
                      isNew: s.isNew,
                      // Retour de la fiche : le favori a pu y être retiré → resynchronisé.
                      onTap: () => Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: s)))
                          .then((_) => app.refreshSeriesFavorites(force: true)),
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
