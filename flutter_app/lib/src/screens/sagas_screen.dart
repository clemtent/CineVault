import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../design/cv_components.dart';
import '../design/cv_rise.dart';
import '../i18n.dart';
import '../theme.dart' show decodeCap;
import '../viewing_orders.dart';
import '../widgets.dart' show CvFocusable;
import 'viewing_order_sheet.dart' show showUniverseSheet;

/// Ouvre la liste de toutes les sagas.
Future<void> showSagaLibrary(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SagasScreen()));

class SagaInfo {
  const SagaInfo({required this.ref, this.backdrop = '', this.total = 0, this.owned = 0, this.watched = 0});
  final UniverseRef ref;
  final String backdrop;
  final int total, owned, watched;
}

/// Toutes les sagas du serveur ; ancien serveur sans `/api/universes` → univers locaux.
Future<List<SagaInfo>> loadSagas(AppState app) async {
  final api = app.api;
  final raw = api == null ? null : await api.universes();
  List<SagaInfo> items;
  if (raw == null) {
    // Repli (ancien serveur) : l'image et le compte « possédés » viennent des films de
    // la bibliothèque qui appartiennent à l'univers (le plus récent donne l'image).
    SagaInfo local(Universe u) {
      final ids = {for (final f in u.films) if (f.type == 'movie') f.tmdbId};
      final tvIds = {for (final f in u.films) if (f.type == 'tv') f.tmdbId};
      final owned = app.movies.where((m) => m.tmdbId > 0 && ids.contains(m.tmdbId)).toList()
        ..sort((a, b) => b.year.compareTo(a.year));
      final ownedTv = app.series.where((s) => s.tmdbId > 0 && tvIds.contains(s.tmdbId)).toList();
      final withArt = owned.where((m) => m.backdropPath.isNotEmpty);
      return SagaInfo(
        ref: UniverseRef(id: '', name: u.name, total: u.films.length, local: u),
        backdrop: withArt.isEmpty ? '' : withArt.first.backdropPath,
        total: u.films.length,
        owned: {for (final m in owned) m.tmdbId}.length + {for (final s in ownedTv) s.tmdbId}.length,
        watched: {for (final m in owned) if (m.watched) m.tmdbId}.length +
            {for (final s in ownedTv) if (s.watched) s.tmdbId}.length,
      );
    }
    items = [for (final u in kUniverses) local(u)]..sort((a, b) => b.owned.compareTo(a.owned));
  } else {
    int n(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
    items = [
      for (final j in raw)
        if ('${j['id'] ?? ''}'.isNotEmpty)
          SagaInfo(
            ref: UniverseRef(
                id: '${j['id']}', name: '${j['name'] ?? ''}', total: n((j['counts'] as Map?)?['total'])),
            backdrop: '${j['backdrop_path'] ?? ''}',
            total: n((j['counts'] as Map?)?['total']),
            owned: n((j['counts'] as Map?)?['in_library']),
            watched: n((j['counts'] as Map?)?['watched']),
          ),
    ];
  }
  return items;
}

/// Sagas et univers : « Tes sagas » (au moins un titre en bibliothèque) puis
/// « À découvrir », en tuiles paysage. Une tuile ouvre l'ordre de visionnage.
/// Ancien serveur sans `/api/universes` → univers locaux.
class SagasScreen extends StatefulWidget {
  const SagasScreen({super.key});
  @override
  State<SagasScreen> createState() => _SagasScreenState();
}

class _SagasScreenState extends State<SagasScreen> {
  List<SagaInfo>? _items;
  // L'apparition en cascade ne joue qu'à l'ouverture, pas en remontant la liste.
  bool _intro = true;
  Timer? _introTimer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _introTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final items = await loadSagas(context.read<AppState>());
    if (!mounted) return;
    setState(() => _items = items);
    _introTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _intro = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final items = _items;
    final Widget body;
    if (items != null && items.isEmpty) {
      body = CvEmpty(
        icon: Icons.collections_bookmark_outlined,
        title: tr('Aucune saga pour l’instant'),
        message: tr('Les sagas apparaissent dès que la bibliothèque contient plusieurs films d’une même collection.'),
      );
    } else {
      final mine = [for (final s in items ?? const <SagaInfo>[]) if (s.owned > 0) s];
      final discover = [for (final s in items ?? const <SagaInfo>[]) if (s.owned == 0) s];
      body = CustomScrollView(slivers: [
        if (items == null) sagaSliverGrid(context, const [], small: false, skeletons: 6),
        if (mine.isNotEmpty) ...[_title(f, tr('Tes sagas'), mine.length), sagaSliverGrid(context, mine, small: false, intro: _intro)],
        if (discover.isNotEmpty) ...[
          _title(f, tr('À découvrir'), discover.length),
          sagaSliverGrid(context, discover, small: true, intro: _intro),
        ],
        SliverToBoxAdapter(child: SizedBox(height: CvSpace.s8 + MediaQuery.paddingOf(context).bottom)),
      ]);
    }
    return Scaffold(
      appBar: AppBar(title: Text(tr('Sagas et univers'))),
      body: body,
    );
  }

  Widget _title(CvFormat f, String label, int count) => SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(CvSpace.gutter(f), CvSpace.s5, CvSpace.gutter(f), 0),
          child: Semantics(
            header: true,
            child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
              Text(label, style: CvType.titleLg(f)),
              const SizedBox(width: CvSpace.s2),
              Text('$count', style: CvType.caption(f)),
            ]),
          ),
        ),
      );
}

class SagaCard extends StatelessWidget {
  const SagaCard({super.key, required this.saga, this.small = false, this.autofocus = false});
  final SagaInfo saga;
  final bool small;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final api = context.read<AppState>().api;
    const radius = CvRadius.md;
    final String counts = saga.owned > 0
        ? tr('{owned} sur {total} dans ta biblio', {'owned': saga.owned, 'total': saga.total})
        : (saga.total > 0 ? (CvLang.isEn ? '${saga.total} titles' : '${saga.total} titres') : '');
    final done = saga.owned > 0 && saga.watched >= saga.owned;
    final String seen = done
        ? tr('Tout vu')
        : (saga.watched > 0 ? trn(saga.watched, '{n} vu', '{n} vus') : '');
    final Widget fallback = DecoratedBox(
      decoration: const BoxDecoration(gradient: CvGradients.painted),
      child: Center(
        child: Image.asset('assets/cinevault-mark.png',
            height: CvSpace.s10, opacity: const AlwaysStoppedAnimation<double>(0.35)),
      ),
    );
    return RepaintBoundary(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: CvFocusable(
            onTap: () => showUniverseSheet(context, saga.ref),
            autofocus: autofocus,
            radius: radius,
            semanticLabel: [saga.ref.name, counts, seen].where((s) => s.isNotEmpty).join(', '),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: LayoutBuilder(builder: (context, c) {
                return Stack(fit: StackFit.expand, children: [
                  if (saga.backdrop.isNotEmpty && api != null)
                    CachedNetworkImage(
                      imageUrl: api.imageUrl(saga.backdrop, size: 'w780'),
                      fit: BoxFit.cover,
                      memCacheWidth: decodeCap(context, c.maxWidth, maxCap: 780),
                      placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
                      errorWidget: (_, __, ___) => fallback,
                    )
                  else
                    fallback,
                  // « À découvrir » : image un peu en retrait.
                  if (small && saga.owned == 0) ColoredBox(color: CvColors.bg.withValues(alpha: 0.28)),
                  const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.card)),
                  Positioned(
                    left: CvSpace.s3,
                    right: CvSpace.s3,
                    bottom: CvSpace.s2,
                    child: Text(saga.ref.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: (small ? CvType.title(f) : CvType.titleLg(f)).copyWith(color: CvColors.text1)),
                  ),
                ]);
              }),
            ),
          ),
        ),
        const SizedBox(height: CvSpace.s2),
        ExcludeSemantics(
          child: Row(children: [
            Expanded(child: Text(counts, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f))),
            if (seen.isNotEmpty) ...[
              const SizedBox(width: CvSpace.s2),
              Text(seen, style: CvType.caption(f).copyWith(color: done ? CvColors.accent : CvColors.text3)),
            ],
          ]),
        ),
        if (saga.owned > 0 && saga.total > 0) ...[
          const SizedBox(height: CvSpace.s1),
          CvProgressBar(value: saga.watched / saga.total),
        ],
      ]),
    );
  }
}

/// Tuiles paysage des sagas, en grille adaptée à la largeur.
Widget sagaSliverGrid(BuildContext context, List<SagaInfo> list,
    {required bool small, int skeletons = 0, bool intro = false, double? gutter}) {
  final f = CvTokens.of(context).format;
  final side = gutter ?? CvSpace.gutter(f);
  final gap = CvSpace.cardGap(f) * 1.5;
  final textScale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
  return SliverPadding(
    padding: EdgeInsets.fromLTRB(side, CvSpace.s3, side, 0),
    sliver: SliverLayoutBuilder(builder: (context, c) {
      final width = c.crossAxisExtent;
      // Largeur visée d'une tuile ; la version dense sert à « À découvrir » et à la recherche.
      final target = f.isTv ? (small ? 250.0 : 340.0) : (small ? 230.0 : 380.0);
      final cols = (width / target).ceil().clamp(small ? 2 : 1, 8);
      final tileW = (width - (cols - 1) * gap) / cols;
      return SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          crossAxisSpacing: gap,
          mainAxisSpacing: CvSpace.s4,
          mainAxisExtent: tileW * 9 / 16 + 34 * textScale,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, i) => skeletons > 0
              ? const Align(
                  alignment: Alignment.topCenter,
                  child: AspectRatio(aspectRatio: 16 / 9, child: CvSkeleton(radius: CvRadius.md)),
                )
              : CvRise(
                  index: i,
                  enabled: intro,
                  child: SagaCard(saga: list[i], small: small, autofocus: !small && i == 0 && f.isTv),
                ),
          childCount: skeletons > 0 ? skeletons : list.length,
        ),
      );
    }),
  );
}
