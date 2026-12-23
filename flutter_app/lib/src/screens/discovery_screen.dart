import '../i18n.dart';
import 'dart:math';
import 'dart:ui' show ImageFilter;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../design/cv_cards.dart';
import '../design/cv_components.dart';
import '../models.dart';
import '../trailer.dart';
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'actor_screen.dart';
import 'detail_screen.dart';
import 'series_detail_screen.dart';

/// « Je regarde quoi ? » — pioche un titre NON VU de la bibliothèque (tirage pondéré par
/// la note), carte au milieu (affiche + nom + note + genres + résumé). Glisser → droite =
/// regarder (ouvre la fiche), gauche = passer. « Afficher plus » déplie la carte (acteurs,
/// synopsis complet) ; « Bande-annonce » la lance.
/// TV : la carte a le focus ; ← passer, → regarder, OK = ouvrir la fiche.
/// Fond : l'affiche en basse définition floutée UNE fois (ImageFiltered), plus aucun
/// BackdropFilter plein écran recalculé à chaque image du glisser (APK-HOME-10/22).
class DiscoveryScreen extends StatefulWidget {
  const DiscoveryScreen({super.key});
  @override
  State<DiscoveryScreen> createState() => _DiscoveryScreenState();
}

class _DiscoveryScreenState extends State<DiscoveryScreen> with SingleTickerProviderStateMixin {
  List<Object> _pool = const []; // Movie ou Series
  int _idx = 0;
  Offset _drag = Offset.zero;
  bool _expanded = false;
  bool _cardFocused = false;
  List<Map<String, dynamic>> _cast = [];
  int _runtime = 0;
  late final AnimationController _fly = AnimationController(vsync: this, duration: CvMotion.slow);
  Animation<Offset>? _flyAnim;

  @override
  void initState() {
    super.initState();
    _buildPool();
    _loadDetails();
  }

  @override
  void dispose() {
    _fly.dispose();
    super.dispose();
  }

  /// Titres NON VUS avec image, tirage pondéré par la note (Efraimidis-Spirakis :
  /// clé = u^(1/poids), poids = 1 + note au-delà de 5). Si tout a été vu, on repioche
  /// dans toute la bibliothèque plutôt que d'afficher une impasse.
  void _buildPool() {
    final app = context.read<AppState>();
    final rnd = Random();
    List<Object> pick(bool unseenOnly) => [
          ...app.movies.where((m) => m.hasImage && (!unseenOnly || !m.watched)),
          ...app.series.where((s) => s.hasImage && (!unseenOnly || !s.watched)),
        ];
    var list = pick(true);
    if (list.isEmpty) list = pick(false);
    double vote(Object o) => o is Movie ? o.voteAverage : (o as Series).voteAverage;
    final keyed = [
      for (final o in list) (pow(rnd.nextDouble(), 1 / (1 + max(0.0, vote(o) - 5))).toDouble(), o),
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    _pool = [for (final e in keyed) e.$2];
    _idx = 0;
  }

  Object? get _current => _idx < _pool.length ? _pool[_idx] : null;

  Future<void> _loadDetails() async {
    final cur = _current;
    if (cur == null) return;
    setState(() {
      _cast = [];
      _runtime = 0;
    });
    final api = context.read<AppState>().api;
    if (api == null) return;
    final myIdx = _idx;
    try {
      List? cast;
      int runtime = 0;
      if (cur is Movie && cur.filePath.isNotEmpty) {
        final d = await api.movieDetail(cur.filePath);
        cast = d['cast'] as List?;
        runtime = (d['runtime'] is num) ? (d['runtime'] as num).toInt() : cur.runtime;
      } else if (cur is Series) {
        final d = await api.seriesDetail(cur.showKey);
        // SeriesDetail n'expose pas le casting → pas de cercles pour les séries.
        if (d.episodes.isNotEmpty) runtime = d.episodes.first.runtime;
      }
      final list = (cast ?? [])
          .whereType<Map>()
          .map((c) => Map<String, dynamic>.from(c))
          .where((c) => '${c['name'] ?? ''}'.isNotEmpty)
          .take(12)
          .toList();
      if (mounted && myIdx == _idx) {
        setState(() {
          _cast = list;
          _runtime = runtime;
        });
      }
    } catch (_) {}
  }

  void _next() {
    setState(() {
      _idx++;
      _drag = Offset.zero;
      _cast = [];
      _runtime = 0;
      _expanded = false;
    });
    if (_current != null) _loadDetails();
  }

  void _reshuffle() {
    setState(_buildPool);
    _loadDetails();
  }

  // Ouvre la fiche (pour regarder) — la découverte reste dessous (retour = continuer).
  void _watch(Object item) {
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => item is Series ? SeriesDetailScreen(series: item) : MovieDetailScreen(movie: item as Movie)));
  }

  // Bande-annonce dans le lecteur de l'app, préparée d'abord par le serveur (trailer.dart).
  Future<void> _playTrailer(Object o) async {
    final m = _meta(o);
    final tmdbId = o is Movie ? o.tmdbId : (o as Series).tmdbId;
    await playTrailer(context, tmdbId: tmdbId, type: o is Series ? 'tv' : 'movie', title: m.title);
  }

  void _openActor(Map<String, dynamic> c) {
    final n = '${c['name'] ?? ''}';
    if (n.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ActorScreen(
        name: n,
        actorId: int.tryParse('${c['id'] ?? ''}'),
        profilePath: '${c['profile_path'] ?? ''}',
      ),
    ));
  }

  /// Éjection animée de la carte (AnimationController synchronisé à l'écran, plus de
  /// Future.delayed image par image), puis titre suivant ; « regarder » ouvre la fiche.
  Future<void> _swipe(bool accept) async {
    final cur = _current;
    if (_fly.isAnimating || cur == null) return;
    final w = MediaQuery.sizeOf(context).width;
    if (!CvMotion.reduced(context)) {
      _flyAnim = Tween<Offset>(begin: _drag, end: Offset(accept ? w * 1.4 : -w * 1.4, _drag.dy))
          .animate(CurvedAnimation(parent: _fly, curve: CvMotion.exit));
      await _fly.forward(from: 0);
      if (!mounted) return;
      _fly.reset();
      _flyAnim = null;
    }
    _next();
    if (accept) _watch(cur);
  }

  Future<void> _settle() async {
    if (CvMotion.reduced(context)) {
      setState(() => _drag = Offset.zero);
      return;
    }
    _flyAnim = Tween<Offset>(begin: _drag, end: Offset.zero)
        .animate(CurvedAnimation(parent: _fly, curve: CvMotion.standard));
    _drag = Offset.zero;
    await _fly.forward(from: 0);
    if (!mounted) return;
    _fly.reset();
    _flyAnim = null;
  }

  // Méta de l'élément courant.
  ({String poster, String title, int year, double rating, List<String> genres, String overview}) _meta(Object o) {
    if (o is Movie) {
      return (
        poster: o.posterPath.isNotEmpty ? o.posterPath : o.backdropPath,
        title: o.title,
        year: o.year,
        rating: o.voteAverage,
        genres: o.genres,
        overview: o.overview,
      );
    }
    final s = o as Series;
    return (
      poster: s.posterPath.isNotEmpty ? s.posterPath : s.backdropPath,
      title: s.name,
      year: s.year,
      rating: s.voteAverage,
      genres: const <String>[],
      overview: s.overview,
    );
  }

  // TV : la carte focalisée → ← passer, → regarder.
  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (!_cardFocused || e is! KeyDownEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _swipe(false);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
      _swipe(true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final cur = _current;
    final api = context.read<AppState>().api;
    final f = CvTokens.of(context).format;
    final bgPoster = cur != null ? _meta(cur).poster : '';
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: Stack(children: [
        // Fond : affiche w185 floutée UNE fois (RepaintBoundary) sous un voile.
        if (bgPoster.isNotEmpty && api != null)
          Positioned.fill(
            child: RepaintBoundary(
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: CvSpace.s10, sigmaY: CvSpace.s10),
                child: CachedNetworkImage(
                  imageUrl: api.imageUrl(bgPoster, size: 'w185'),
                  fit: BoxFit.cover,
                  memCacheWidth: 240,
                  errorWidget: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        const Positioned.fill(child: ColoredBox(color: CvColors.scrim)),
        SafeArea(
          child: Column(children: [
            SizedBox(
              height: CvSizes.topBarHeight(f) == 0 ? CvSpace.s16 : CvSizes.topBarHeight(f),
              child: Row(children: [
                const SizedBox(width: CvSpace.s1),
                CvIconButton(
                  icon: Icons.arrow_back_rounded,
                  tooltip: tr('Retour'),
                  round: false,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                const SizedBox(width: CvSpace.s2),
                Expanded(child: Text(tr('Je regarde quoi ?'), style: CvType.titleLg(f))),
              ]),
            ),
            Expanded(
              child: cur == null
                  ? CvEmpty(
                      icon: Icons.casino_outlined,
                      title: tr('Tu as fait le tour !'),
                      message: tr('Plus de titre non vu à te proposer pour l’instant.'),
                      actionLabel: tr('Mélanger à nouveau'),
                      actionIcon: Icons.shuffle_rounded,
                      onAction: _reshuffle,
                      autofocusAction: f.isTv,
                    )
                  : Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: _onKey,
                      child: Column(children: [
                        Expanded(
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(CvSpace.s4, CvSpace.s1, CvSpace.s4, CvSpace.s2),
                              child: _card(cur, f),
                            ),
                          ),
                        ),
                        _actions(cur, f),
                        const SizedBox(height: CvSpace.s4),
                      ]),
                    ),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _card(Object o, CvFormat f) {
    final api = context.read<AppState>().api;
    final m = _meta(o);
    final isSeries = o is Series;
    return LayoutBuilder(builder: (ctx, c) {
      var w = c.maxWidth.clamp(0.0, CvSizes.playMinWidth * 2.5);
      var h = w * 1.5;
      if (h > c.maxHeight) {
        h = c.maxHeight;
        w = h / 1.5;
      }
      final card = CvFocusable(
        autofocus: true,
        radius: CvRadius.xl,
        onTap: () => _watch(o),
        onFocusChange: (v) => _cardFocused = v,
        semanticLabel: tr('{title}. Gauche pour passer, droite pour regarder.', {'title': m.title}),
        child: SizedBox(
          width: w,
          height: h,
          child: DecoratedBox(
            decoration: const BoxDecoration(borderRadius: CvRadius.brXl, boxShadow: CvShadows.e3),
            child: ClipRRect(
              borderRadius: CvRadius.brXl,
              child: Stack(fit: StackFit.expand, children: [
                if (api != null)
                  CvNetworkArt(url: api.imageUrl(m.poster, size: 'w500'), title: m.title, logicalWidth: w)
                else
                  CvArtFallback(title: m.title),
                const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroBottom)),
                // Panneau bas (voile, 0 flou) — s'agrandit en mode « afficher plus ».
                Positioned(left: 0, right: 0, bottom: 0, child: _panel(o, m, isSeries, f, h, api)),
                _stamps(),
              ]),
            ),
          ),
        ),
      );
      return GestureDetector(
        onPanUpdate: _expanded
            ? null
            : (d) {
                if (!_fly.isAnimating) setState(() => _drag += d.delta);
              },
        onPanEnd: _expanded
            ? null
            : (d) {
                final dx = _drag.dx;
                final v = d.velocity.pixelsPerSecond.dx;
                if (dx > w * 0.3 || v > 900) {
                  _swipe(true);
                } else if (dx < -w * 0.3 || v < -900) {
                  _swipe(false);
                } else {
                  _settle();
                }
              },
        child: AnimatedBuilder(
          animation: _fly,
          child: card,
          builder: (context, child) {
            final off = _flyAnim?.value ?? _drag;
            return Transform.translate(
              offset: off,
              child: Transform.rotate(angle: off.dx * 0.0009, child: child),
            );
          },
        ),
      );
    });
  }

  Widget _stamps() => AnimatedBuilder(
        animation: _fly,
        builder: (context, _) {
          final off = _flyAnim?.value ?? _drag;
          final accept = (off.dx / 140).clamp(-1.0, 1.0);
          final f = CvTokens.of(context).format;
          Widget stamp(String t, Color c, double angle) => Transform.rotate(
                angle: angle,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: CvSpace.s3, vertical: CvSpace.s1 + 2),
                  decoration: BoxDecoration(
                    color: CvColors.scrim,
                    border: Border.all(color: c, width: 3),
                    borderRadius: CvRadius.brMd,
                  ),
                  child: Text(t, style: CvType.titleLg(f).copyWith(color: c, letterSpacing: 1)),
                ),
              );
          return Stack(children: [
            if (accept > 0.15)
              Positioned(
                top: CvSpace.s6,
                left: CvSpace.s5,
                child: Opacity(opacity: accept, child: stamp('REGARDER', CvColors.watched, -0.2)),
              ),
            if (accept < -0.15)
              Positioned(
                top: CvSpace.s6,
                right: CvSpace.s5,
                child: Opacity(opacity: -accept, child: stamp('PASSER', CvColors.danger, 0.2)),
              ),
          ]);
        },
      );

  Widget _panel(Object o, ({String poster, String title, int year, double rating, List<String> genres, String overview}) m,
      bool isSeries, CvFormat f, double h, dynamic api) {
    final meta = [
      isSeries ? 'Série' : 'Film',
      if (m.year > 0) '${m.year}',
      if (_runtime > 0) cvDurationLabel(_runtime),
      if (m.rating > 0) cvRatingLabel(m.rating),
    ].join(' · ');
    return Container(
      constraints: BoxConstraints(maxHeight: _expanded ? h * 0.94 : h * 0.6),
      decoration: BoxDecoration(
        color: _expanded ? CvColors.scrim : null,
        border: const Border(top: BorderSide(color: CvColors.stroke1)),
      ),
      padding: EdgeInsets.fromLTRB(CvSpace.s4, CvSpace.s3, CvSpace.s4, _expanded ? CvSpace.s5 : CvSpace.s4),
      child: SingleChildScrollView(
        physics: _expanded ? const ClampingScrollPhysics() : const NeverScrollableScrollPhysics(),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(meta, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
          const SizedBox(height: CvSpace.s1),
          Text(m.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
          if (m.genres.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s1),
            Text(m.genres.take(3).join(' · '), style: CvType.caption(f).copyWith(color: CvColors.text2)),
          ],
          const SizedBox(height: CvSpace.s3),
          Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
            CvButton.secondary(
              label: tr('Bande-annonce'),
              icon: Icons.movie_outlined,
              size: CvButtonSize.sm,
              onPressed: () => _playTrailer(o),
            ),
            CvButton.ghost(
              label: _expanded ? tr('Afficher moins') : tr('Afficher plus'),
              icon: _expanded ? Icons.expand_more_rounded : Icons.expand_less_rounded,
              size: CvButtonSize.sm,
              onPressed: () => setState(() => _expanded = !_expanded),
            ),
          ]),
          if (!_expanded && m.overview.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s3),
            Text(m.overview,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
          ],
          if (_expanded) ...[
            if (_cast.isNotEmpty) ...[
              const SizedBox(height: CvSpace.s4),
              Text(tr('Têtes d’affiche'), style: CvType.label(f)),
              const SizedBox(height: CvSpace.s2),
              _castCircles(api, f),
            ],
            if (m.overview.isNotEmpty) ...[
              const SizedBox(height: CvSpace.s4),
              Text(tr('Synopsis'), style: CvType.label(f)),
              const SizedBox(height: CvSpace.s1),
              Text(m.overview, style: CvType.body(f).copyWith(color: CvColors.text2)),
            ],
          ],
        ]),
      ),
    );
  }

  // Rangée de cercles d'acteurs (photo + nom), cliquables → fiche acteur.
  Widget _castCircles(dynamic api, CvFormat f) {
    final d = CvSizes.personDiameter(f) * 0.78;
    return SizedBox(
      height: d + CvSpace.s2 + cvLineHeight(context, CvType.caption(f)) + 2 * CvSpace.s2,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s2),
        itemCount: _cast.length,
        separatorBuilder: (_, __) => const SizedBox(width: CvSpace.s3),
        itemBuilder: (c, i) {
          final m = _cast[i];
          final pp = '${m['profile_path'] ?? ''}';
          final name = '${m['name'] ?? ''}';
          return SizedBox(
            width: d + CvSpace.s2,
            child: Column(children: [
              CvFocusable(
                onTap: () => _openActor(m),
                radius: d / 2,
                semanticLabel: name,
                child: ClipOval(
                  child: SizedBox(
                    width: d,
                    height: d,
                    child: (pp.isNotEmpty && api != null)
                        ? CvNetworkArt(url: api.imageUrl(pp, size: 'w185'), title: name, logicalWidth: d)
                        : CvArtFallback(title: name, icon: Icons.person_rounded),
                  ),
                ),
              ),
              const SizedBox(height: CvSpace.s1),
              ExcludeSemantics(
                child: Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: CvType.caption(f).copyWith(color: CvColors.text1)),
              ),
            ]),
          );
        },
      ),
    );
  }

  Widget _actions(Object cur, CvFormat f) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            CvIconButton(
              icon: Icons.close_rounded,
              tooltip: tr('Passer'),
              size: CvButtonSize.lg,
              onPressed: () => _swipe(false),
            ),
            const SizedBox(width: CvSpace.s4),
            CvButton.play(
              label: tr('Regarder'),
              size: CvButtonSize.lg,
              onPressed: () => _swipe(true),
            ),
          ]),
          const SizedBox(height: CvSpace.s2),
          Text(
            f.isTv ? tr('Sur la carte : ← passer · → regarder · OK pour la fiche') : tr('Glisse à gauche pour passer, à droite pour regarder'),
            style: CvType.caption(f),
            textAlign: TextAlign.center,
          ),
          // Espace réservé à l'anneau de focus (zoom des boutons).
          SizedBox(height: CvFocusStyle.ringGap + CvFocusStyle.ringWidth),
        ]),
      );
}
