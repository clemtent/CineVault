// CinéVault · cv_detail.dart · Design system v3 — briques des FICHES (lot A3).
//
// DESIGN_SYSTEM §6.10 (fiche film), §6.11 (série : À suivre, saisons, épisodes),
// §6.12 (personne), D9 (ligne d'état personnelle), §7.5 (focus initial).
// Utilisé par detail_screen, series_detail_screen, tmdb_detail_screen, actor_screen,
// director_screen, creator_screen. Ne lit QUE les jetons (cv_tokens.dart).
//
//  • DetailScaffold : héros plein cadre lié au défilement (parallaxe, fondu, barre du
//    haut qui apparaît de t = 0,6 à 1), 0 setState au défilement ; TV : héros 84 %.
//  • DetailTitleBlock, DetailMetaLine, StateLine (PersonalStatusLine), ActionRow,
//    SynopsisBlock, FactsList, DetailRail, CastCircle, DetailPosterTile.
//  • SeasonChips (+ SliverSeasonBar collant), EpisodeTile (hauteur FIXE), EpisodeCard
//    (TV, rangée horizontale), UpNextTile.
//  • showDetailActions (feuille d'actions focalisable), DetailBodySkeleton, PersonHeader,
//    CvAdmin (admin détecté par le serveur, plus par le nom du compte).

import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../i18n.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'cv_components.dart';
import 'cv_tv_reading_panel.dart';

export 'cv_components.dart';
export 'cv_tv_reading_panel.dart';

CvFormat _fmt(BuildContext context) => CvTokens.of(context).format;

/// Marge de page des fiches (= départ des rangées), selon la largeur réelle.
double detailGutter(BuildContext context) {
  final CvFormat f = _fmt(context);
  return CvSpace.gutterFor(MediaQuery.sizeOf(context).width, isTv: f.isTv);
}

/// Fiche « empilée » (état, CTA et actions SOUS le héros, une colonne) : téléphone, et
/// tablette trop basse pour un héros à 2 colonnes (téléphone en paysage : 844 × 390 →
/// format tablette, mais le CTA sortait de l'écran sous un héros de 440 dp).
bool detailStacked(BuildContext context) {
  final CvFormat f = _fmt(context);
  if (f.isPhone) return true;
  return f.isTablet && MediaQuery.sizeOf(context).height < 600;
}

/// URL de l'image du héros : backdrop w1280 partout — la bannière COMPLÈTE est montrée
/// en 16:9 à sa taille réelle (≈ 1 170 px de large sur un téléphone, 1 150 sur une TV
/// 1080p) : w780 y était flou, « original » (jusqu'à 4K) inutilement lourd —, sinon
/// l'affiche (w780). '' si rien.
String detailHeroImage(BuildContext context, Api api, String backdrop, String poster) {
  if (backdrop.isNotEmpty) {
    return api.imageUrl(backdrop, size: 'w1280');
  }
  if (poster.isNotEmpty) return api.imageUrl(poster, size: 'w780');
  return '';
}

/// Temps en clair : « 1 h 57 », « 42 min ».
String cvDuration(int seconds) {
  if (seconds <= 0) return '';
  final int m = (seconds / 60).ceil();
  if (m < 60) return '$m min';
  final int h = m ~/ 60, r = m % 60;
  if (CvLang.isEn) return r == 0 ? '${h}h' : '${h}h ${r}m';
  return r == 0 ? '$h h' : '$h h ${r.toString().padLeft(2, '0')}';
}

/// Note en français (« 7,6 »).
String cvRating(double v) => v.toStringAsFixed(1).replaceAll('.', CvLang.isEn ? '.' : ',');

/// Taille renvoyée par le serveur (« 213.7 Go ») → virgule française (« 213,7 Go »).
String cvFrenchSize(String s) => s.replaceAllMapped(RegExp(r'(\d)\.(\d)'), (m) => '${m[1]},${m[2]}');

// ═══════════════════════════════════════════════════════════════════════════
// SQUELETTE DE FICHE
// ═══════════════════════════════════════════════════════════════════════════

/// Héros + barre du haut + contenu (DESIGN_SYSTEM §6.10).
///
/// BANNIÈRE COMPLÈTE : le backdrop n'est plus un fond plein écran recadré derrière le
/// texte (on ne le voyait jamais en entier, « cassé » en portrait et une fois la TV
/// repliée). Il est montré ENTIER, en 16:9, bords fondus vers la page :
///  • PORTRAIT (téléphone, tablette debout) : bannière 16:9 pleine largeur en haut,
///    [heroContent] JUSTE DESSOUS (la fiche, pas l'image, porte le texte) ;
///  • PAYSAGE (tablette couchée, téléphone couché) et TV : image 16:9 calée en haut à
///    droite (bords gauche et bas fondus), [heroContent] en bas à gauche, [heroAside]
///    sous l'image (TV : le synopsis).
/// Au défilement (téléphone / tablette), l'en-tête se replie en BARRE du haut : retour +
/// mini-bannière 16:9 + titre (`SliverPersistentHeader` épinglé, sans setState de
/// l'écran). TV : pas de barre (Retour système) ; le héros de 96 % se réduit à 35 % dès
/// que le focus descend, et y montre la mini-bannière à côté du logo / titre ; le
/// défilement suit le focus.
///
/// [heroContent] : titre + méta sur téléphone ; + état, CTA, actions sur tablette et TV
/// (colonne de 46 à 50 % en paysage, assez large pour CTA + 6 actions).
class DetailScaffold extends StatefulWidget {
  const DetailScaffold({
    super.key,
    required this.title,
    required this.imageUrl,
    required this.heroContent,
    required this.slivers,
    this.ambient,
    this.onBack,
    this.onInfo,
    this.closeIcon = false,
    this.controller,
    this.barActions = const <Widget>[],
    this.tvTabs,
    this.tvCompactHero,
    this.heroAside,
    this.cinematic = false,
    this.posterUrl = '',
    this.backgroundBuilder,
  });

  final String title;
  final String imageUrl;
  final String posterUrl;
  final bool cinematic;
  final Widget Function(bool visible)? backgroundBuilder;
  final Widget heroContent;
  /// Paysage / TV : bloc posé SOUS l'image, à droite de [heroContent] (TV : synopsis).
  /// Focalisable (TV : il compte comme le héros). Ignoré en portrait.
  final Widget? heroAside;
  final List<Widget> slivers;
  /// Couleur dominante de l'affiche (teinte d'ambiance ≤ 12 %, jamais sous le texte).
  final Color? ambient;
  final VoidCallback? onBack;
  final VoidCallback? onInfo;
  /// Vue scindée : ✕ au lieu de ←.
  final bool closeIcon;
  final ScrollController? controller;
  final List<Widget> barActions;
  /// TV seulement (§6.10) : onglets « Épisodes · Similaires · Détails ». Donnés, ils
  /// REMPLACENT [slivers] sur TV (un seul onglet affiché à la fois, sélection au focus).
  /// Les onglets sans contenu sont ignorés. Téléphone / tablette : [slivers].
  final List<DetailTab>? tvTabs;
  /// TV : ce qui reste sur le héros réduit à 35 % (logo ou titre + méta). null = titre.
  final Widget? tvCompactHero;

  @override
  State<DetailScaffold> createState() => _DetailScaffoldState();
}

/// Un onglet de fiche TV (§6.10) : libellé + ses slivers.
class DetailTab {
  const DetailTab(this.label, this.slivers);
  final String label;
  final List<Widget> slivers;
}

/// Synopsis intégral et données existantes, sans requête supplémentaire.
Future<void> showTvTitleInfo(BuildContext context, {required String title,
  String subtitle = '', String overview = '', List<DetailFact> facts = const []}) async {
  final origin = FocusManager.instance.primaryFocus;
  await CvSheet.show<void>(context, title: tr('Informations'), scrollable: false,
    builder: (ctx) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Align(alignment: Alignment.centerRight, child: CvIconButton(icon: Icons.close_rounded,
        tooltip: tr('Fermer'), onPressed: () => Navigator.pop(ctx))),
      Expanded(child: CvTvReadingPanel(title: title, subtitle: subtitle, overview: overview,
        facts: [for (final fact in facts) (fact.label, fact.value)])),
    ]));
  if (context.mounted && origin?.context != null && origin!.canRequestFocus) origin.requestFocus();
}

class _DetailScaffoldState extends State<DetailScaffold> {
  ScrollController? _own;
  ScrollController get _controller => widget.controller ?? (_own ??= ScrollController());

  // TV : le héros passe de 96 % à 35 % dès que le focus DESCEND sous lui (et revient
  // quand il y remonte). Deux nœuds non focalisables observent où est le focus : le
  // héros, et la page entière (une feuille ouverte par-dessus ne doit rien replier).
  final FocusNode _heroNode = FocusNode(debugLabel: 'fiche-héros', canRequestFocus: false, skipTraversal: true);
  // Bloc sous l'image (TV : synopsis) : il fait partie du héros (y aller ne le replie pas).
  final FocusNode _asideNode = FocusNode(debugLabel: 'fiche-héros-côté', canRequestFocus: false, skipTraversal: true);
  final FocusNode _pageNode = FocusNode(debugLabel: 'fiche-page', canRequestFocus: false, skipTraversal: true);
  bool _compact = false;
  FocusNode? _lastHeroFocus;
  String? _tab; // libellé de l'onglet TV choisi (stable si un onglet apparaît plus tard)

  bool get _heroHasFocus => _heroNode.hasFocus || _asideNode.hasFocus;

  @override
  void dispose() {
    _own?.dispose();
    _heroNode.dispose();
    _asideNode.dispose();
    _pageNode.dispose();
    super.dispose();
  }

  void _back() {
    final VoidCallback? cb = widget.onBack;
    if (cb != null) {
      cb();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  /// Remonte la page en haut (saut direct en mouvement réduit : durée nulle).
  Future<void> _toTop(Duration d) async {
    if (!_controller.hasClients) return;
    if (d == Duration.zero) {
      _controller.jumpTo(0);
      return;
    }
    await _controller.animateTo(0, duration: d, curve: CvMotion.standard);
  }

  void _onHeroFocus(bool has) {
    final Duration d = CvMotion.of(context, CvMotion.slow);
    if (has) {
      _lastHeroFocus = FocusManager.instance.primaryFocus;
      if (!_compact) return;
      setState(() => _compact = false);
      // Retour au héros : la page remonte tout en haut (héros entier visible).
      _toTop(d);
      return;
    }
    // Le focus a quitté le héros : on ne replie que s'il est resté DANS la page
    // (pas une feuille d'actions ni un autre écran par-dessus).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _compact || _heroHasFocus || !_pageNode.hasFocus) return;
      setState(() => _compact = true);
      Future<void>.delayed(d, () {
        if (!mounted || !_controller.hasClients) return;
        // Héros réduit : la page repart du haut, puis l'élément focalisé reste entier.
        _toTop(d).then((_) {
          final BuildContext? c = FocusManager.instance.primaryFocus?.context;
          if (!mounted || c == null || !c.mounted || !_pageNode.hasFocus) return;
          Scrollable.ensureVisible(c,
              duration: d,
              curve: CvMotion.standard,
              alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
        });
      });
    });
  }

  List<DetailTab> get _tabs =>
      (widget.tvTabs ?? const <DetailTab>[]).where((t) => t.slivers.isNotEmpty).toList();

  KeyEventResult _pageKey(FocusNode node, KeyEvent event) {
    if (_heroHasFocus) _lastHeroFocus = FocusManager.instance.primaryFocus;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.info && widget.onInfo != null) {
      if (event is KeyDownEvent) widget.onInfo!();
      return KeyEventResult.handled;
    }
    final fromTab = FocusManager.instance.primaryFocus?.debugLabel?.startsWith('onglet ') ?? false;
    if (key == LogicalKeyboardKey.pageUp || (key == LogicalKeyboardKey.arrowUp && fromTab)) {
      if (event is! KeyUpEvent) {
        final target = _lastHeroFocus;
        if (target?.context != null && target!.canRequestFocus) target.requestFocus();
        _toTop(CvMotion.of(context, CvMotion.base));
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final Size size = MediaQuery.sizeOf(context);
    final double padTop = MediaQuery.paddingOf(context).top;
    final double gutter = CvSpace.gutterFor(size.width, isTv: f.isTv);
    final double barH = CvSizes.topBarHeight(f);
    final _HeroGeometry geo =
        _HeroGeometry.of(size, f, gutter: gutter, padTop: padTop, barH: barH, stacked: detailStacked(context), cinematic: widget.cinematic);
    final double heroH = geo.heroH;

    final Widget? aside = widget.heroAside;
    final _HeroLayers hero = _HeroLayers(
      imageUrl: widget.cinematic && size.height > size.width && widget.posterUrl.isNotEmpty ? widget.posterUrl : widget.imageUrl,
      cinematic: widget.cinematic,
      ambient: widget.ambient,
      heroHeight: heroH,
      gutter: gutter,
      geo: geo,
      content: f.isTv
          ? Focus(focusNode: _heroNode, onFocusChange: _onHeroFocus, child: widget.heroContent)
          : widget.heroContent,
      aside: (aside == null || geo.banner)
          ? null
          // TV : le repère « côté du héros » ENVELOPPE le synopsis focalisable (sinon le
          // focus sur le synopsis comptait comme « hors du héros » et le repliait en le cachant).
          : (f.isTv
              ? Focus(focusNode: _asideNode, onFocusChange: _onHeroFocus, child: _TvSynopsisViewport(child: aside))
              : aside),
      compactContent: f.isTv ? (widget.tvCompactHero ?? _CompactTitle(title: widget.title)) : null,
      backgroundBuilder: widget.backgroundBuilder,
    );

    final List<DetailTab> tabs = f.isTv ? _tabs : const <DetailTab>[];
    final DetailTab? tab = tabs.isEmpty
        ? null
        : tabs.firstWhere((t) => t.label == _tab, orElse: () => tabs.first);
    final double compactH = size.height * 0.35;

    final List<Widget> slivers = <Widget>[
      if (f.isTv)
        SliverToBoxAdapter(
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: _compact ? 1 : 0),
            duration: CvMotion.of(context, CvMotion.slow),
            curve: CvMotion.standard,
            builder: (context, k, _) {
              final double h = heroH + (compactH - heroH) * k;
              return SizedBox(height: h, child: hero.withShrink(heroH - h, h, compact: k));
            },
          ),
        )
      else
        SliverPersistentHeader(
          pinned: true,
          delegate: _HeroDelegate(
            maxH: heroH,
            minH: padTop + barH,
            padTop: padTop,
            barH: barH,
            title: widget.title,
            imageUrl: widget.imageUrl,
            hero: hero,
            back: CvIconButton(
              icon: widget.closeIcon ? Icons.close_rounded : Icons.arrow_back_rounded,
              tooltip: widget.closeIcon ? tr('Fermer') : tr('Retour'),
              size: CvButtonSize.sm,
              onPressed: _back,
            ),
            actions: widget.barActions,
            gutter: gutter,
          ),
        ),
      // PORTRAIT : la fiche (titre, méta… ; tablette : + état, CTA, actions) JUSTE SOUS la
      // bannière entière — plus jamais le texte posé sur l'image.
      if (!f.isTv && geo.banner)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(gutter, CvSpace.s3, gutter, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: geo.contentW),
                child: widget.heroContent,
              ),
            ),
          ),
        ),
      if (tab != null) ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(gutter - CvSpace.s1, CvSpace.s4, gutter, 0),
            child: _TvTabBar(
              labels: <String>[for (final DetailTab t in tabs) t.label],
              selected: tab.label,
              onSelected: (String l) {
                if (l != _tab) setState(() => _tab = l);
              },
            ),
          ),
        ),
        ...tab.slivers,
      ] else
        ...widget.slivers,
      SliverToBoxAdapter(
        // TV : réserve assez de hauteur sous le héros réduit pour qu'un onglet court
        // ne fasse pas « sauter » la page quand on change d'onglet.
        child: SizedBox(
            height: CvSpace.sectionGap(f) +
                MediaQuery.paddingOf(context).bottom +
                (tab != null ? size.height * 0.35 : 0)),
      ),
    ];

    final Widget scroll = CustomScrollView(
      controller: _controller,
      slivers: slivers,
    );
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: f.isTv ? Focus(focusNode: _pageNode, onKeyEvent: _pageKey, child: scroll) : scroll,
    );
  }
}

/// Titre seul sur le héros TV réduit (repli quand l'écran ne fournit rien).
class _CompactTitle extends StatelessWidget {
  const _CompactTitle({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    return Text(title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: CvType.headline(f).copyWith(shadows: _onImageText));
  }
}

/// Onglets de fiche TV (§6.10) : même matière que les onglets de saisons (sélection
/// blanche unique) ; la sélection SUIT le focus (←/→ change d'onglet sans OK). En
/// ENTRANT dans la barre (↓ depuis le héros, ↑ depuis le contenu), le focus va sur
/// l'onglet CHOISI, jamais sur le plus proche géométriquement.
class _TvTabBar extends StatefulWidget {
  const _TvTabBar({required this.labels, required this.selected, required this.onSelected});
  final List<String> labels;
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  State<_TvTabBar> createState() => _TvTabBarState();
}

class _TvTabBarState extends State<_TvTabBar> {
  final Map<String, FocusNode> _nodes = <String, FocusNode>{};
  String? _current; // onglet focalisé ; null = focus hors de la barre

  FocusNode _node(String l) => _nodes.putIfAbsent(l, () => FocusNode(debugLabel: 'onglet $l'));

  @override
  void dispose() {
    for (final FocusNode n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  void _onFocus(String label, bool v) {
    if (!v) {
      // Déplacement DANS la barre : le nouvel onglet a déjà pris la main ; sinon on sort.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_nodes.values.any((n) => n.hasFocus)) _current = null;
      });
      return;
    }
    final bool entering = _current == null;
    _current = label;
    if (entering && label != widget.selected && widget.labels.contains(widget.selected)) {
      _node(widget.selected).requestFocus();
      return;
    }
    widget.onSelected(label);
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double h = CvSizes.chipHeight(f);
    final double g = CvFocusStyle.ringGap + CvFocusStyle.ringWidth;
    final List<String> labels = widget.labels;
    return FocusTraversalGroup(
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: EdgeInsets.all(g),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (int i = 0; i < labels.length; i++) ...[
              if (i > 0) const SizedBox(width: CvSpace.s2),
              Semantics(
                selected: labels[i] == widget.selected,
                inMutuallyExclusiveGroup: true,
                child: CvFocusable(
                  focusNode: _node(labels[i]),
                  radius: CvRadius.pill,
                  focusScale: CvFocusStyle.controlScaleFor(context),
                  semanticLabel: tr('Onglet {label}', {'label': tr(labels[i])}),
                  onFocusChange: (bool v) => _onFocus(labels[i], v),
                  onTap: () => widget.onSelected(labels[i]),
                  builder: (context, focused) {
                    final bool sel = labels[i] == widget.selected;
                    return AnimatedContainer(
                      duration: CvMotion.of(context, CvMotion.fast),
                      curve: CvMotion.standard,
                      height: h,
                      padding: const EdgeInsets.symmetric(horizontal: CvSizes.chipPadX + CvSpace.s1),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: sel ? CvColors.cta : (focused ? CvColors.surface3 : CvColors.surface2),
                        borderRadius: CvRadius.brPill,
                        border: Border.all(color: sel ? CvColors.cta : CvColors.stroke1),
                      ),
                      // Libellé = identifiant de l'onglet (souvent français) : traduit à l'affichage.
                      child: Text(tr(labels[i]),
                          style: CvType.label(f).copyWith(color: sel ? CvColors.ctaInk : CvColors.text2)),
                    );
                  },
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}

/// Géométrie du héros à BANNIÈRE COMPLÈTE, selon l'écran : l'image garde son 16:9 exact
/// (rien n'est recadré) et le texte ne se pose plus dessus.
///  • [banner] (portrait) : image pleine largeur en haut, [heroH] = sa hauteur ; le
///    contenu va SOUS l'en-tête (colonne de [contentW] max).
///  • sinon (paysage, TV) : colonne de contenu de [contentW] en bas à gauche, image
///    [imgW] × [imgH] calée en haut à droite ; son bord gauche fondu (≈ 25 %) peut passer
///    sous la colonne, jamais plus.
class _HeroGeometry {
  const _HeroGeometry({
    required this.banner,
    required this.heroH,
    required this.imgW,
    required this.imgH,
    required this.contentW,
  });

  final bool banner;
  final double heroH, imgW, imgH, contentW;

  static _HeroGeometry of(Size size, CvFormat f,
      {required double gutter, required double padTop, required double barH, required bool stacked, bool cinematic = false}) {
    final double w = size.width, h = size.height;
    if (cinematic) {
      final portrait = h > w;
      final hero = portrait ? math.max(math.min(w * 1.25, h * .68), padTop + barH + CvSpace.s20 * 2)
          : f.isTv ? h * .96 : math.max(h * .76, CvSpace.s20 * 5.5);
      return _HeroGeometry(banner: false, heroH: hero, imgW: w, imgH: hero,
          contentW: portrait ? w - gutter * 2 : math.min(w * .48, CvSpace.s20 * 7));
    }
    if (!f.isTv && w < h * 1.15) {
      final double imgH = w * 9 / 16;
      return _HeroGeometry(
        banner: true,
        heroH: math.max(imgH, padTop + barH + CvSpace.s12),
        imgW: w,
        imgH: imgH,
        contentW: f.isPhone ? w - 2 * gutter : math.min(w - 2 * gutter, 600),
      );
    }
    // TV : 50 % (CTA + 6 actions rondes y tiennent). Tablette : 46 % (420 à 560).
    // Empilé (téléphone couché) : titre + méta seulement → 42 %.
    final double contentW = f.isTv
        ? w * 0.50
        : (stacked ? (w * 0.42).clamp(280.0, 480.0) : (w * 0.46).clamp(420.0, 560.0));
    double imgW = math.max(math.min(w * 0.70, (w - gutter - contentW) / 0.75), w * 0.45);
    double imgH = imgW * 9 / 16;
    final double maxImgH = h * (f.isTv ? 0.66 : 0.80);
    if (imgH > maxImgH) {
      imgH = maxImgH;
      imgW = imgH * 16 / 9;
    }
    double heroH;
    if (f.isTv) {
      heroH = h * 0.96;   // la première rangée affleure
    } else {
      heroH = math.max(CvSizes.detailHeroHeight(size, f), imgH);
      // Le contenu du héros (tablette : titre, état, CTA, actions) doit tenir.
      if (!stacked && heroH < 440 + padTop) heroH = 440 + padTop;
    }
    return _HeroGeometry(banner: false, heroH: heroH, imgW: imgW, imgH: imgH, contentW: contentW);
  }
}

/// Mini-bannière 16:9 (barre repliée d'une fiche, héros TV réduit) : l'image ENTIÈRE, en
/// petit, à côté du titre — « la bannière en haut, à côté du nom ».
class _MiniBanner extends StatelessWidget {
  const _MiniBanner({required this.url, required this.height});
  final String url;
  final double height;

  @override
  Widget build(BuildContext context) {
    final double w = height * 16 / 9;
    final BorderRadius r = BorderRadius.circular(height >= 80 ? CvRadius.md : CvRadius.xs + 2);
    return ExcludeSemantics(
      child: Container(
        width: w,
        height: height,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(color: CvColors.surface2, borderRadius: r),
        foregroundDecoration: BoxDecoration(borderRadius: r, border: Border.all(color: CvColors.innerOutline)),
        child: url.isEmpty
            ? null
            : CachedNetworkImage(
                imageUrl: url,
                fit: BoxFit.cover,
                memCacheWidth: decodeCap(context, w, maxCap: 780),
                fadeInDuration: CvMotion.of(context, CvMotion.fast),
                placeholder: (_, __) => const SizedBox.shrink(),
                errorWidget: (_, __, ___) => const SizedBox.shrink(),
              ),
      ),
    );
  }
}

/// Couches du héros : image COMPLÈTE (16:9, parallaxe), fondus, teinte d'ambiance,
/// contenu (paysage / TV), bloc sous l'image, héros TV réduit (mini-bannière + titre).
class _HeroLayers extends StatelessWidget {
  const _HeroLayers({
    required this.imageUrl,
    required this.ambient,
    required this.heroHeight,
    required this.gutter,
    required this.geo,
    required this.content,
    this.aside,
    this.compactContent,
    this.shrink = 0,
    this.visible,
    this.compact = 0,
    this.cinematic = false,
    this.backgroundBuilder,
  });

  final String imageUrl;
  final Color? ambient;
  final double heroHeight;
  final double gutter;
  final _HeroGeometry geo;
  final Widget content;
  /// Paysage / TV : bloc sous l'image (TV : synopsis).
  final Widget? aside;
  /// TV : contenu du héros réduit (logo / titre + méta), en fondu selon [compact].
  final Widget? compactContent;
  final double shrink;
  final double? visible;
  /// TV : 0 = héros entier (96 %), 1 = réduit (35 %).
  final double compact;
  final bool cinematic;
  final Widget Function(bool visible)? backgroundBuilder;

  _HeroLayers withShrink(double s, double v, {double compact = 0}) => _HeroLayers(
        imageUrl: imageUrl,
        ambient: ambient,
        heroHeight: heroHeight,
        gutter: gutter,
        geo: geo,
        content: content,
        aside: aside,
        compactContent: compactContent,
        shrink: s,
        visible: v,
        compact: compact,
        cinematic: cinematic,
        backgroundBuilder: backgroundBuilder,
      );

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double width = MediaQuery.sizeOf(context).width;
    final double range = heroHeight - (visible ?? heroHeight);
    // t : 0 = héros entier, 1 = replié (barre du haut seule). TV : pas de voile, le
    // héros se RÉDUIT (compact) au lieu de défiler.
    final double t = (f.isTv || heroHeight <= 0) ? 0 : (shrink / (heroHeight * 0.75)).clamp(0.0, 1.0);
    final double contentOpacity = f.isTv ? (1 - compact * 1.6).clamp(0.0, 1.0) : (1 - t * 1.6).clamp(0.0, 1.0);
    final double compactOpacity = ((compact - 0.4) / 0.6).clamp(0.0, 1.0);
    // TV : la grande image s'efface pendant la réduction (la mini-bannière prend le relais)
    // — plus de bande recadrée au milieu de l'image quand le héros tombe à 35 %.
    final double imageOpacity = f.isTv ? (1 - compact * 1.5).clamp(0.0, 1.0) : 1.0;
    final double bottomPad = f.isTv ? CvSpace.tvSafe.vertical / 2 + CvSpace.s6 : CvSpace.s5;
    final bool banner = geo.banner;

    final Widget picture = Stack(fit: StackFit.expand, children: [
      if (imageUrl.isEmpty)
        const ColoredBox(color: CvColors.surface1)
      else
        CachedNetworkImage(
          imageUrl: imageUrl,
          // Boîte au 16:9 exact : « cover » ne rogne rien d'un backdrop (une affiche de
          // repli, en 2:3, garde son haut).
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          memCacheWidth: decodeCap(context, geo.imgW, maxCap: f.isTv ? 1920 : 1280),
          fadeInDuration: CvMotion.of(context, CvMotion.base),
          placeholder: (_, __) => const ColoredBox(color: CvColors.surface1),
          errorWidget: (_, __, ___) => const ColoredBox(color: CvColors.surface1),
        ),
      if (backgroundBuilder != null) Positioned.fill(child: backgroundBuilder!(compact < .05)),
      if (f.isTv && backgroundBuilder != null)
        Positioned.fill(child: ColoredBox(color: CvColors.bg.withValues(alpha: .48))),
      // Voile court en haut (barre d'état, boutons posés dessus), PUIS les bords fondus
      // vers la page (bas ; + gauche quand l'image est calée à droite) : les fondus
      // recouvrent le voile, aucun coin plus sombre que la page.
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: math.min(geo.imgH * 0.42, 112.0),
        child: const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.bannerTop)),
      ),
      if (cinematic && width > MediaQuery.sizeOf(context).height)
        const DecoratedBox(decoration: BoxDecoration(gradient: CvCinema.pauseVeil))
      else if (!banner && !cinematic)
        const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.bannerLeft)),
      DecoratedBox(decoration: BoxDecoration(gradient: cinematic ? CvCinema.detailVeil : CvGradients.bannerBottom)),
    ]);

    final double asideTop = cinematic ? heroHeight * (f.isTv ? .40 : .65) : geo.imgH + CvSpace.s3;
    final double asideH = heroHeight - bottomPad - asideTop;
    final double miniH = f.isTv ? math.min(120.0, width * 0.125) : 0;

    return ClipRect(
      child: Stack(fit: StackFit.expand, children: [
        if (ambient != null)
          Positioned.fill(
            child: DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroAmbient(ambient!))),
          ),
        // Image : décalée à mi-vitesse du défilement (parallaxe), décodée à la taille affichée.
        // (Calée à DROITE : pleine largeur en portrait, où imgW = largeur de l'écran.)
        Positioned(
          right: 0,
          top: f.isTv ? 0 : -range * 0.5,
          width: geo.imgW,
          height: geo.imgH,
          child: imageOpacity >= 1 ? picture : Opacity(opacity: imageOpacity, child: picture),
        ),
        // Le héros s'efface en montant (couche de fond opaque, sans saveLayer).
        if (t > 0)
          Positioned.fill(
            child: ColoredBox(color: CvColors.bg.withValues(alpha: (t * 0.85).clamp(0.0, 0.85))),
          ),
        // Portrait : le contenu est SOUS l'en-tête (DetailScaffold), pas sur l'image.
        if (!banner)
          Positioned(
            left: gutter,
            bottom: bottomPad,
            width: geo.contentW,
            // TV : arbre STABLE (toujours une Opacity) — sinon le bouton focalisé serait
            // recréé pendant la réduction et perdrait le focus. Même invisible, le contenu
            // reste focalisable : ↑ depuis les onglets y revient et rouvre le héros.
            child: f.isTv
                ? Opacity(opacity: contentOpacity, child: content)
                : IgnorePointer(
                    ignoring: contentOpacity < 0.05,
                    child: contentOpacity >= 1
                        ? content
                        : Opacity(opacity: contentOpacity, child: content),
                  ),
          ),
        // Sous l'image, à droite de la colonne (TV : le synopsis). Hauteur FIXE (calculée
        // sur le héros entier) : la réduction TV le rogne au lieu de l'écraser.
        if (aside != null && asideH > CvSpace.s8)
          Positioned(
            left: math.max(gutter + geo.contentW + CvSpace.s8, width - geo.imgW * 0.82),
            right: gutter,
            top: asideTop,
            height: asideH,
            child: f.isTv ? Opacity(opacity: contentOpacity, child: aside) : ClipRect(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minHeight: 0,
                maxHeight: double.infinity,
                child: f.isTv
                    ? Opacity(opacity: contentOpacity, child: aside)
                    : IgnorePointer(
                        ignoring: contentOpacity < 0.05,
                        child: Opacity(opacity: contentOpacity, child: aside),
                      ),
              ),
            ),
          ),
        // TV réduit : la mini-bannière ENTIÈRE à côté du logo / titre (+ méta).
        if (compactContent != null && compactOpacity > 0)
          Positioned(
            left: gutter,
            right: gutter,
            bottom: CvSpace.s5,
            child: IgnorePointer(
              child: ExcludeFocus(
                child: Opacity(
                  opacity: compactOpacity,
                  child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                    if (imageUrl.isNotEmpty && miniH > 0) ...[
                      _MiniBanner(url: imageUrl, height: miniH),
                      const SizedBox(width: CvSpace.s6),
                    ],
                    Expanded(child: compactContent!),
                  ]),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

class _HeroDelegate extends SliverPersistentHeaderDelegate {
  _HeroDelegate({
    required this.maxH,
    required this.minH,
    required this.padTop,
    required this.barH,
    required this.title,
    required this.imageUrl,
    required this.hero,
    required this.back,
    required this.actions,
    required this.gutter,
  });

  final double maxH, minH, padTop, barH, gutter;
  final String title;
  /// Image du héros : reprise en mini-bannière dans la barre repliée.
  final String imageUrl;
  final _HeroLayers hero;
  final Widget back;
  final List<Widget> actions;

  @override
  double get maxExtent => maxH;
  @override
  double get minExtent => minH;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final CvFormat f = _fmt(context);
    final double visible = (maxH - shrinkOffset).clamp(minH, maxH);
    final double range = (maxH - minH) <= 0 ? 1 : (maxH - minH);
    final double t = (shrinkOffset / range).clamp(0.0, 1.0);
    // Barre du haut : apparaît de t = 0,6 à 1 (titre + fond opaque).
    final double barT = ((t - 0.6) / 0.4).clamp(0.0, 1.0);
    final double btn = CvSizes.iconButton(f, CvButtonSize.sm);
    return Stack(fit: StackFit.expand, children: [
      hero.withShrink(shrinkOffset, visible),
      if (barT > 0)
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: minH,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: CvColors.surfaceOverlay.withValues(alpha: CvColors.surfaceOverlay.a * barT),
              border: Border(
                bottom: BorderSide(color: CvColors.stroke1.withValues(alpha: CvColors.stroke1.a * barT)),
              ),
            ),
          ),
        ),
      // Barre repliée : retour · mini-bannière 16:9 (l'image ENTIÈRE, en petit) · titre.
      if (barT > 0)
        Positioned(
          left: gutter + btn + CvSpace.s3,
          right: gutter + (actions.isEmpty ? 0 : btn * actions.length + CvSpace.s3),
          top: padTop,
          height: barH,
          child: Opacity(
            opacity: barT,
            child: Row(children: [
              if (imageUrl.isNotEmpty) ...[
                _MiniBanner(url: imageUrl, height: barH - CvSpace.s5),
                const SizedBox(width: CvSpace.s3),
              ],
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: CvType.title(f)),
              ),
            ]),
          ),
        ),
      Positioned(
        left: gutter - CvSpace.s1,
        top: padTop + (barH - btn) / 2,
        child: back,
      ),
      if (actions.isNotEmpty)
        Positioned(
          right: gutter - CvSpace.s1,
          top: padTop + (barH - btn) / 2,
          child: Row(mainAxisSize: MainAxisSize.min, children: actions),
        ),
    ]);
  }

  @override
  bool shouldRebuild(covariant _HeroDelegate old) => true;
}

/// Bloc de contenu d'une fiche : marge de page + écart de section au-dessus.
class DetailBlock extends StatelessWidget {
  const DetailBlock({super.key, required this.child, this.top, this.bottom = 0});

  final Widget child;
  /// null = écart de section (32 / 40) ; 0 = collé.
  final double? top;
  final double bottom;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double g = detailGutter(context);
    return SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(g, top ?? CvSpace.sectionGap(f) * 0.75, g, bottom),
        child: child,
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// TITRE, MÉTA, ÉTAT PERSONNEL
// ═══════════════════════════════════════════════════════════════════════════

const List<Shadow> _onImageText = <Shadow>[Shadow(color: CvColors.imageOutline, blurRadius: 16)];

/// Titre de fiche (`headline`) + titre original + ligne de méta, posés sur le héros.
class DetailTitleBlock extends StatelessWidget {
  const DetailTitleBlock({
    super.key,
    required this.title,
    this.kicker,
    this.originalTitle,
    this.meta,
    this.below = const <Widget>[],
    this.logoUrl = '',
  });

  final String title;
  /// Kicker éditorial en or (« SÉRIE », « FILM ») — capitales posées ici.
  final String? kicker;
  final String? originalTitle;
  final Widget? meta;
  /// Suite du bloc (tablette / TV : état, CTA, actions, synopsis).
  final List<Widget> below;
  /// Logo-titre TMDB (`logo_path` via /api/image) : remplace le titre texte quand il
  /// existe (§6.10 point 2) ; '' = titre texte. Échec de chargement = titre texte.
  final String logoUrl;

  /// Hauteur max du logo : 96 téléphone / 120 tablette / 140 large / 120 TV.
  static double logoMaxHeight(BuildContext context) {
    final CvFormat f = _fmt(context);
    if (f.isTv) return 120;
    if (f.isPhone) return 96;
    return MediaQuery.sizeOf(context).width >= CvBreakpoints.expanded ? 140 : 120;
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (kicker != null && kicker!.isNotEmpty) ...[
          Text(kicker!.toUpperCase(),
              style: CvType.overline(f).copyWith(color: CvColors.gold, shadows: _onImageText)),
          const SizedBox(height: CvSpace.s2),
        ],
        if (logoUrl.isNotEmpty)
          DetailTitleLogo(url: logoUrl, title: title, maxHeight: logoMaxHeight(context))
        else
          Semantics(
            header: true,
            child: Text(title,
                maxLines: f.isPhone ? 3 : 2,
                overflow: TextOverflow.ellipsis,
                style: CvType.headline(f).copyWith(shadows: _onImageText)),
          ),
        if (originalTitle != null && originalTitle!.isNotEmpty && originalTitle != title) ...[
          const SizedBox(height: CvSpace.s1),
          Text(originalTitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: CvType.bodySm(f).copyWith(color: CvColors.text2, shadows: _onImageText)),
        ],
        if (meta != null) ...[
          const SizedBox(height: CvSpace.s2),
          meta!,
        ],
        ...below,
      ],
    );
  }
}

/// Logo-titre d'un héros (fiche, héros TV réduit) : image contenue, calée à gauche,
/// hauteur ≤ [maxHeight], largeur ≤ 80 % du bloc ; titre texte pendant le chargement et
/// en cas d'échec. Lu comme un en-tête portant le titre (lecteur d'écran).
class DetailTitleLogo extends StatelessWidget {
  const DetailTitleLogo({super.key, required this.url, required this.title, required this.maxHeight, this.maxLines});
  final String url;
  final String title;
  final double maxHeight;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final Widget text = Text(title,
        maxLines: maxLines ?? (f.isPhone ? 3 : 2),
        overflow: TextOverflow.ellipsis,
        style: CvType.headline(f).copyWith(shadows: _onImageText));
    return Semantics(
      header: true,
      label: title,
      excludeSemantics: true,
      child: LayoutBuilder(builder: (context, c) {
        final double maxW = c.maxWidth.isFinite ? c.maxWidth * 0.8 : 420;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: maxW),
          child: CachedNetworkImage(
            imageUrl: url,
            fit: BoxFit.contain,
            alignment: Alignment.centerLeft,
            memCacheWidth: decodeCap(context, maxW, maxCap: 780),
            fadeInDuration: CvMotion.of(context, CvMotion.base),
            placeholder: (_, __) => text,
            errorWidget: (_, __, ___) => text,
          ),
        );
      }),
    );
  }
}

/// Ligne de méta UNIQUE (« 2011 · 1 h 57 · ★ 6,5 » + badges techniques).
class DetailMetaLine extends StatelessWidget {
  const DetailMetaLine({
    super.key,
    this.parts = const <String>[],
    this.rating = 0,
    this.tech = const <String>[],
    this.trailing = const <Widget>[],
  });

  final List<String> parts;
  final double rating;
  final List<String> tech;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final TextStyle st = CvType.bodySm(f).copyWith(color: CvColors.text2, shadows: _onImageText);
    final List<String> p = parts.where((s) => s.isNotEmpty).toList();
    return Wrap(
      spacing: CvSpace.s2,
      runSpacing: CvSpace.s2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (p.isNotEmpty) Text(p.join(' · '), style: st),
        if (rating > 0)
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (p.isNotEmpty) Text('· ', style: st),
            Icon(Icons.star_rounded, size: f.isTv ? CvSizes.iconMd : CvSizes.iconSm, color: CvColors.gold),
            const SizedBox(width: 2),
            Text(cvRating(rating), style: st.copyWith(color: CvColors.text1)),
          ]),
        for (final String t in tech) CvBadge(kind: CvBadgeKind.tech, label: t),
        ...trailing,
      ],
    );
  }
}

/// « 14 déc. 2026 » (anglais : « Dec 14, 2026 »).
String _day(int ts) {
  final DateTime d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
  if (CvLang.isEn) return '${cvMonthName(d.month, short: true)} ${d.day}, ${d.year}';
  return '${d.day} ${cvMonthName(d.month, short: true)} ${d.year}';
}

/// « 14 déc. 2026 à 21 h 05 » (anglais : « Dec 14, 2026 at 9:05 PM »).
String _dayTime(int ts) {
  final DateTime d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
  if (CvLang.isEn) return '${_day(ts)} at ${cvTime(d)}';
  return '${_day(ts)} à ${d.hour.toString().padLeft(2, '0')} h ${d.minute.toString().padLeft(2, '0')}';
}

/// Ligne d'état PERSONNELLE (D9, remplace la carte « Mon activité ») :
///  • pas vu → rien (ou « 0/49 vus » pour une série entamée nulle part) ;
///  • en cours → barre 4 × 240 + « Reste 42 min · vu à 63 % » (accent) ;
///  • vu → badge « VU » + « Vu le 12 mars 2026 · 2 fois », touchable → historique ;
///  • série → « 12/49 vus » + mini-barre 80 × 4 (et l'historique au toucher).
class StateLine extends StatefulWidget {
  const StateLine({
    super.key,
    required this.tmdbId,
    required this.type,
    this.progress = 0,
    this.remainingSecs = 0,
    this.watched = false,
    this.seen = 0,
    this.total = 0,
    this.label,
  });

  final int tmdbId;
  final String type; // 'movie' | 'tv'
  final double progress;
  final int remainingSecs;
  final bool watched;
  final int seen, total;
  /// Préfixe d'une reprise d'épisode (« S2 · É4 »).
  final String? label;

  @override
  State<StateLine> createState() => _StateLineState();
}

class _StateLineState extends State<StateLine> {
  int _count = 0;
  List<Map<String, dynamic>> _watches = const <Map<String, dynamic>>[];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant StateLine old) {
    super.didUpdateWidget(old);
    if (old.watched != widget.watched || old.seen != widget.seen || old.tmdbId != widget.tmdbId) _load();
  }

  Future<void> _load() async {
    final Api? api = context.read<AppState>().api;
    if (api == null || widget.tmdbId <= 0) return;
    final bool wanted = widget.watched || widget.seen > 0 || widget.type == 'movie';
    if (!wanted) return;
    final Map<String, dynamic> d = await api.watchActivity(widget.tmdbId, widget.type);
    if (!mounted) return;
    setState(() {
      _count = (d['count'] is num) ? (d['count'] as num).toInt() : 0;
      _watches = ((d['watches'] as List?) ?? const <dynamic>[])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    });
  }

  void _history() {
    if (_watches.isEmpty) return;
    CvSheet.show<void>(
      context,
      title: tr('Historique'),
      builder: (ctx) {
        final CvFormat f = _fmt(ctx);
        return Column(mainAxisSize: MainAxisSize.min, children: [
          for (final Map<String, dynamic> w in _watches)
            SizedBox(
              height: CvSpace.listRowHeight(f),
              child: Row(children: [
                const Icon(Icons.check_circle_rounded, size: CvSizes.iconMd, color: CvColors.watched),
                const SizedBox(width: CvSpace.s3),
                if (((w['season'] as num?) ?? 0) != 0 || ((w['episode'] as num?) ?? 0) != 0) ...[
                  CvBadge(
                    kind: CvBadgeKind.tech,
                    label: tr('S{s} · É{e}',
                        {'s': (w['season'] as num?)?.toInt() ?? 0, 'e': (w['episode'] as num?)?.toInt() ?? 0}),
                  ),
                  const SizedBox(width: CvSpace.s2),
                ],
                Expanded(
                  child: Text(_dayTime((w['watched_at'] as num?)?.toInt() ?? 0),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: CvType.bodySm(f).copyWith(color: CvColors.text1)),
                ),
              ]),
            ),
        ]);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final TextStyle cap = CvType.caption(f).copyWith(fontFeatures: CvType.tabular);
    final double barW = switch (f) { CvFormat.phone => 120, CvFormat.tablet => 200, CvFormat.tv => 240 };
    // En cours (film ou épisode) : la reprise prime sur tout.
    if (widget.progress > 0 && !widget.watched) {
      final String rest = widget.remainingSecs > 0
          ? tr('Reste {d}', {'d': cvDuration(widget.remainingSecs)})
          : tr('En cours');
      final String pct = tr('vu à {p} %', {'p': (widget.progress * 100).round()});
      return Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(width: barW, child: CvProgressBar(value: widget.progress)),
        const SizedBox(width: CvSpace.s3),
        Flexible(
          child: Text(
            [if (widget.label != null) widget.label!, rest, pct].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: cap.copyWith(color: CvColors.accent, shadows: _onImageText),
          ),
        ),
      ]);
    }
    if (widget.total > 0) {
      final double r = widget.seen / widget.total;
      final bool all = widget.seen >= widget.total;
      final Widget line = Row(mainAxisSize: MainAxisSize.min, children: [
        if (all) ...[
          CvBadge(kind: CvBadgeKind.watched, label: tr('Vu')),
          const SizedBox(width: CvSpace.s2),
        ],
        Text(tr('{seen}/{total} vus', {'seen': widget.seen, 'total': widget.total}),
            style: cap.copyWith(color: CvColors.text1, shadows: _onImageText)),
        if (!all && widget.seen > 0) ...[
          const SizedBox(width: CvSpace.s2),
          SizedBox(width: 80, child: CvProgressBar(value: r)),
        ],
        if (_watches.isNotEmpty) ...[
          const SizedBox(width: CvSpace.s2),
          Flexible(
            child: Text(tr('· dernier le {date}', {'date': _day((_watches.first['watched_at'] as num?)?.toInt() ?? 0)}),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: cap.copyWith(shadows: _onImageText)),
          ),
        ],
      ]);
      if (_watches.isEmpty) return line;
      return CvFocusable(
        radius: CvRadius.xs,
        focusScale: 1.0,
        semanticLabel: tr('Historique de visionnage'),
        onTap: _history,
        child: line,
      );
    }
    if (!widget.watched && _count == 0) return const SizedBox.shrink();
    final String when = _watches.isNotEmpty
        ? tr('Vu le {date}', {'date': _day((_watches.first['watched_at'] as num?)?.toInt() ?? 0)})
        : tr('Déjà vu');
    final String times = _count > 1 ? tr(' · {n} fois', {'n': _count}) : '';
    return CvFocusable(
      radius: CvRadius.xs,
      focusScale: 1.0,
      enabled: _watches.isNotEmpty,
      semanticLabel: tr('Historique de visionnage'),
      onTap: _watches.isEmpty ? null : _history,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        CvBadge(kind: CvBadgeKind.watched, label: tr('Vu')),
        const SizedBox(width: CvSpace.s2),
        Flexible(
          child: Text('$when$times',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: CvType.bodySm(f).copyWith(color: CvColors.text2, shadows: _onImageText)),
        ),
        if (_watches.isNotEmpty)
          const Icon(Icons.chevron_right_rounded, size: CvSizes.iconMd, color: CvColors.text2),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// CTA ET ACTIONS
// ═══════════════════════════════════════════════════════════════════════════

/// Taille du CTA de fiche : `lg` pleine largeur sur téléphone.
CvButtonSize detailCtaSize(BuildContext context) => CvButtonSize.lg;

/// Une action de la rangée (bouton rond 48 / TV 56 + légende dessous).
class DetailAction {
  const DetailAction({
    required this.icon,
    required this.label,
    this.onTap,
    this.toggled,
    this.toggledIcon,
    this.toggledColor,
    this.progress,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool? toggled;
  final IconData? toggledIcon;
  final Color? toggledColor;
  final double? progress;
}

/// Rangée d'actions (§6.10 point 5) : Ma liste · Vu · Bande-annonce · Télécharger · ⋯.
/// Téléphone : grille de colonnes égales ; tablette / TV : alignées à gauche.
class ActionRow extends StatelessWidget {
  const ActionRow({super.key, required this.actions});

  final List<DetailAction> actions;

  Widget _item(BuildContext context, DetailAction a, CvFormat f) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      CvIconButton(
        icon: a.icon,
        tooltip: a.label,
        onPressed: a.onTap,
        toggled: a.toggled,
        toggledIcon: a.toggledIcon,
        toggledColor: a.toggledColor,
        progress: a.progress,
        size: CvButtonSize.lg,
      ),
      const SizedBox(height: CvSpace.s2),
      // Le mot sous le rond se touche aussi (le focus reste sur le bouton).
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: a.onTap,
        child: _label(a.label, CvType.caption(f).copyWith(
            color: a.toggled == true ? CvColors.text1 : CvColors.text2, shadows: _onImageText)),
      ),
    ]);
  }

  /// Légende JAMAIS tronquée (« Bande-ann… », « Télécha… » à 3 m) : un libellé sécable
  /// (espace, trait d'union) passe sur 2 lignes ; un mot seul se réduit juste assez.
  static Widget _label(String s, TextStyle st) {
    final bool breakable = s.contains(' ') || s.contains('-');
    final Widget t = Text(s,
        maxLines: breakable ? 2 : 1,
        softWrap: breakable,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: st);
    return breakable ? t : FittedBox(fit: BoxFit.scaleDown, child: t);
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    if (f.isPhone) {
      return FocusTraversalGroup(
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final DetailAction a in actions) Expanded(child: _item(context, a, f)),
        ]),
      );
    }
    // Tablette / TV : toutes les actions sur UNE ligne, largeur partagée selon la
    // colonne réelle (TV : colonne de 55 %, 6 actions).
    final double gap = f.isTv ? CvSpace.s1 : CvSpace.s2;
    final double btn = CvSizes.iconButton(f, CvButtonSize.lg);
    return LayoutBuilder(builder: (context, c) {
      final int n = actions.isEmpty ? 1 : actions.length;
      final double fit = c.maxWidth.isFinite ? (c.maxWidth - gap * (n - 1)) / n : btn + CvSpace.s8;
      final double w = fit.clamp(btn + CvSpace.s2, btn + CvSpace.s8);
      return FocusTraversalGroup(
        child: Wrap(spacing: gap, runSpacing: CvSpace.s3, children: [
          for (final DetailAction a in actions) SizedBox(width: w, child: _item(context, a, f)),
        ]),
      );
    });
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SYNOPSIS, FAITS, TITRES DE SECTION
// ═══════════════════════════════════════════════════════════════════════════

/// Synopsis `body` sur N lignes + « Plus » qui ouvre une FEUILLE (jamais de dépliage
/// en place, §6.10 point 6).
class SynopsisBlock extends StatelessWidget {
  const SynopsisBlock({super.key, required this.text, this.title = 'Synopsis', this.lines, this.onImage = false});

  final String text;
  final String title;
  final int? lines;
  final bool onImage;

  void _open(BuildContext context) {
    CvSheet.show<void>(
      context,
      title: tr(title), // défaut « Synopsis » (= clé) traduit ici
      builder: (ctx) => Padding(
        padding: const EdgeInsets.only(bottom: CvSpace.s4),
        child: Text(text, style: CvType.body(_fmt(ctx)).copyWith(color: CvColors.text1)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    final CvFormat f = _fmt(context);
    final int max = lines ?? (f.isTv ? 3 : 4);
    final TextStyle st = CvType.body(f).copyWith(
        color: CvColors.text2, shadows: onImage ? _onImageText : null);
    if (f.isTv) return Text(text, style: st.copyWith(color: CvColors.text1));
    return LayoutBuilder(builder: (context, c) {
      final TextPainter tp = TextPainter(
        text: TextSpan(text: text, style: st),
        maxLines: max,
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: c.maxWidth);
      final bool over = tp.didExceedMaxLines;
      tp.dispose();
      return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680), // ≈ 65 caractères
          child: Text(text, maxLines: max, overflow: TextOverflow.ellipsis, style: st),
        ),
        if (over)
          Padding(
            padding: const EdgeInsets.only(top: CvSpace.s1),
            child: CvFocusable(
              radius: CvRadius.xs,
              focusScale: 1.0,
              semanticLabel: tr('Lire tout le synopsis'),
              onTap: () => _open(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: CvSpace.s1),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(tr('Plus'), style: CvType.label(f).copyWith(color: CvColors.text1)),
                  const Icon(Icons.chevron_right_rounded, size: CvSizes.iconMd, color: CvColors.text1),
                ]),
              ),
            ),
          ),
      ]);
    });
  }
}

/// Crédits courts sous le synopsis : « Réalisé par … », « Avec A, B, C ».
class DetailCredits extends StatelessWidget {
  const DetailCredits({super.key, this.director = '', this.creator = '', this.starring = const <String>[]});

  final String director;
  final String creator;
  final List<String> starring;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final List<String> names = starring.where((n) => n.trim().isNotEmpty).take(3).toList();
    final List<String> lines = <String>[
      if (director.isNotEmpty) tr('Réalisé par {noms}', {'noms': director}),
      if (creator.isNotEmpty) tr('Créé par {noms}', {'noms': creator}),
      if (names.isNotEmpty) tr('Avec {noms}', {'noms': names.join(', ')}),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      for (final String line in lines)
        Padding(
          padding: const EdgeInsets.only(bottom: CvSpace.s1),
          child: Text(line,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: CvType.caption(f).copyWith(color: CvColors.text2)),
        ),
    ]);
  }
}

/// Une ligne de faits (`dt` / `dd`).
/// Le texte intégral reste dans la fiche, sans action « Plus ».
class _TvSynopsisViewport extends StatefulWidget {
  const _TvSynopsisViewport({required this.child});
  final Widget child;
  @override
  State<_TvSynopsisViewport> createState() => _TvSynopsisViewportState();
}
class _TvSynopsisViewportState extends State<_TvSynopsisViewport> {
  final _scroll = ScrollController();
  // Arrêt du D-pad SEULEMENT si le texte dépasse (sinon un arrêt qui ne fait rien).
  bool _scrolls = false;
  @override
  void dispose() { _scroll.dispose(); super.dispose(); }
  void _measure() {
    if (!mounted || !_scroll.hasClients) return;
    final s = _scroll.position.maxScrollExtent > 1;
    if (s != _scrolls) setState(() => _scrolls = s);
  }
  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) { WidgetsBinding.instance.addPostFrameCallback((_) => _measure()); return false; },
      child: _focusable(context));
  }
  Widget _focusable(BuildContext context) => Focus(canRequestFocus: false,
    onKeyEvent: (_, event) {
      if (event is KeyUpEvent || !_scroll.hasClients) return KeyEventResult.ignored;
      final down = event.logicalKey == LogicalKeyboardKey.arrowDown;
      if (!down && event.logicalKey != LogicalKeyboardKey.arrowUp) return KeyEventResult.ignored;
      final pos = _scroll.position;
      final next = (pos.pixels + (down ? 1 : -1) * pos.viewportDimension * .65)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if ((next - pos.pixels).abs() < 1) return KeyEventResult.ignored;
      _scroll.animateTo(next, duration: CvMotion.fast, curve: CvMotion.standard);
      return KeyEventResult.handled;
    },
    child: CvFocusable(focusScale: 1, semanticLabel: tr('Synopsis complet'),
      onTap: _scrolls ? () {} : null, radius: CvRadius.sm, child: Padding(padding: const EdgeInsets.all(CvSpace.s2),
        child: SingleChildScrollView(controller: _scroll, child: widget.child))));
}

class DetailFact {
  const DetailFact(this.label, this.value, {this.onTap, this.trailing});
  final String label;
  final String value;
  final VoidCallback? onTap;
  final Widget? trailing;
}

/// Faits (§6.10 point 7) : liste SANS carte ni verre ; une valeur inconnue fait
/// disparaître sa ligne ; valeur touchable = lien (réalisateur, créateur).
class FactsList extends StatelessWidget {
  const FactsList({super.key, required this.facts});

  final List<DetailFact> facts;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final List<DetailFact> list = facts.where((x) => x.value.trim().isNotEmpty || x.trailing != null).toList();
    if (list.isEmpty) return const SizedBox.shrink();
    final double labelW = f.isTv ? 160 : 112;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (int i = 0; i < list.length; i++)
        DecoratedBox(
          decoration: BoxDecoration(
            border: i == 0 ? null : const Border(top: BorderSide(color: CvColors.stroke1)),
          ),
          child: _row(context, list[i], f, labelW),
        ),
    ]);
  }

  Widget _row(BuildContext context, DetailFact x, CvFormat f, double labelW) {
    final bool link = x.onTap != null;
    final Widget body = Padding(
      padding: const EdgeInsets.symmetric(vertical: CvSpace.s3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: labelW,
          child: Text(x.label, style: CvType.caption(f).copyWith(color: CvColors.text3)),
        ),
        Expanded(
          child: x.trailing ??
              Text(x.value,
                  style: CvType.bodySm(f).copyWith(
                      color: link ? CvColors.accent : CvColors.text1,
                      fontWeight: link ? FontWeight.w600 : null)),
        ),
        if (link) const Icon(Icons.chevron_right_rounded, size: CvSizes.iconMd, color: CvColors.accent),
      ]),
    );
    if (!link) return body;
    return CvFocusable(
      radius: CvRadius.xs,
      focusScale: 1.0,
      semanticLabel: '${x.label} : ${x.value}',
      onTap: x.onTap,
      child: body,
    );
  }
}

/// Titre de section (`title-lg`) + compteur discret.
class DetailSectionTitle extends StatelessWidget {
  const DetailSectionTitle(this.title, {super.key, this.count, this.trailing});

  final String title;
  final int? count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      Flexible(
        child: Semantics(
          header: true,
          child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
        ),
      ),
      if (count != null && count! > 0) ...[
        const SizedBox(width: CvSpace.s2),
        Text('$count', style: CvType.caption(f).copyWith(color: CvColors.text3)),
      ],
      if (trailing != null) ...[const Spacer(), trailing!],
    ]);
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// RANGÉES : DISTRIBUTION, SIMILAIRES, SAGA
// ═══════════════════════════════════════════════════════════════════════════

/// Rangée horizontale plein cadre (départ à la gouttière, Clip.none : ni l'anneau ni
/// le zoom de focus ne sont rognés ; mémoire de colonne par PageStorageKey).
class DetailRail extends StatelessWidget {
  const DetailRail({
    super.key,
    required this.title,
    required this.itemCount,
    required this.itemBuilder,
    required this.itemHeight,
    required this.storageKey,
    this.count,
    this.controller,
  });

  final String title;
  final int? count;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double itemHeight;
  final String storageKey;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double g = detailGutter(context);
    final double padY = CvSpace.trackPadY(f);
    return Padding(
      padding: EdgeInsets.only(top: CvSpace.sectionGap(f) * 0.75),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: g),
          child: DetailSectionTitle(title, count: count),
        ),
        SizedBox(height: CvSpace.rowHeadGap(f) - padY < 0 ? 0 : CvSpace.rowHeadGap(f) - padY),
        SizedBox(
          height: itemHeight + padY * 2,
          child: FocusTraversalGroup(
            child: ListView.separated(
              key: PageStorageKey<String>(storageKey),
              controller: controller,
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              padding: EdgeInsets.symmetric(horizontal: g, vertical: padY),
              itemCount: itemCount,
              separatorBuilder: (_, __) => SizedBox(width: CvSpace.cardGap(f)),
              itemBuilder: (c, i) => RepaintBoundary(child: itemBuilder(c, i)),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Couleur de repli tirée d'un texte (initiales, affiche absente) : teinte = hash.
Color cvHashColor(String s, {double lightness = 0.22}) {
  int h = 0;
  for (final int c in s.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return HSLColor.fromAHSL(1, (h % 360).toDouble(), 0.35, lightness).toColor();
}

String _initials(String name) {
  final List<String> w = name.trim().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
  if (w.isEmpty) return '?';
  if (w.length == 1) return w.first.substring(0, 1).toUpperCase();
  return (w.first.substring(0, 1) + w.last.substring(0, 1)).toUpperCase();
}

/// Cercle de personne (§6.4) : portrait w185, nom (2 lignes), rôle ; focus = anneau
/// circulaire sur le portrait seulement.
class CastCircle extends StatelessWidget {
  const CastCircle({super.key, required this.name, this.role = '', this.imageUrl = '', this.onTap});

  final String name;
  final String role;
  final String imageUrl;
  final VoidCallback? onTap;

  static double diameter(CvFormat f) => CvSizes.personDiameter(f);
  /// Hauteur totale (portrait + 2 lignes de nom + rôle), pour la rangée.
  static double height(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double k = MediaQuery.textScalerOf(context).scale(1);
    return diameter(f) + CvSpace.s2 + (f.isTv ? 70 : 56) * k;
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double d = diameter(f);
    return SizedBox(
      width: d + CvSpace.s4,
      child: Column(children: [
        CvFocusable(
          radius: d / 2,
          semanticLabel: role.isEmpty ? name : '$name, $role',
          onTap: onTap,
          child: ClipOval(
            child: SizedBox.square(
              dimension: d,
              child: imageUrl.isEmpty
                  ? ColoredBox(
                      color: cvHashColor(name),
                      child: Center(
                        child: Text(_initials(name), style: CvType.title(f).copyWith(color: CvColors.text1)),
                      ),
                    )
                  : CachedNetworkImage(
                      imageUrl: imageUrl,
                      fit: BoxFit.cover,
                      memCacheWidth: decodeCap(context, d),
                      placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
                      errorWidget: (_, __, ___) => ColoredBox(
                        color: cvHashColor(name),
                        child: Center(child: Text(_initials(name), style: CvType.title(f))),
                      ),
                    ),
            ),
          ),
        ),
        const SizedBox(height: CvSpace.s2),
        Text(name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text1)),
        if (role.isNotEmpty)
          Text(role,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: CvType.caption(f).copyWith(color: CvColors.text3)),
      ]),
    );
  }
}

/// Affiche d'une rangée de fiche (similaires, saga, filmographie) : focus sur l'IMAGE
/// seulement, badge « DEMANDER » si absent de la biblio (§6.10 point 10), disque VU.
class DetailPosterTile extends StatelessWidget {
  const DetailPosterTile({
    super.key,
    required this.title,
    required this.imageUrl,
    required this.width,
    this.subtitle = '',
    this.inLibrary = true,
    this.watched = false,
    this.requested = false,
    this.requestTmdbId = 0,
    this.requestMediaType = 'movie',
    this.onTap,
    this.onLongPress,
    this.expand = false,
  });

  final String title;
  final String subtitle;
  final String imageUrl;
  final double width;
  final bool inLibrary;
  final bool watched;
  /// Demande déjà faite (absente de la biblio) → badge « DEMANDÉ ».
  final bool requested;
  final int requestTmdbId;
  final String requestMediaType;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  /// Grille : l'affiche remplit la cellule (ratio 2:3) au lieu d'une largeur fixe.
  final bool expand;

  Widget _requestBadge(BuildContext context) {
    Widget badge(bool active) => CvBadge(
      kind: active ? CvBadgeKind.progress : CvBadgeKind.request,
      label: active ? tr('Déjà demandé') : tr('Demander'),
      onImage: true,
    );
    if (requestTmdbId <= 0) return badge(requested);
    final api = context.read<AppState>().api;
    if (api == null) return badge(requested);
    return ValueListenableBuilder(
      valueListenable: api.household,
      builder: (_, index, _) => badge(index.status(requestTmdbId, requestMediaType) != null),
    );
  }

  /// Hauteur totale pour une rangée (affiche + titre + sous-titre).
  static double heightFor(BuildContext context, double width) {
    final double k = MediaQuery.textScalerOf(context).scale(1);
    // 2 lignes de légende (titre + année) : 12 × 1,35 ; TV 15 × 1,35 (débordait de 4 dp).
    return width * 1.5 + CvSpace.s2 + (_fmt(context).isTv ? 44 : 36) * k;
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double r = CvRadius.card(f);
    final Widget art = ClipRRect(
      borderRadius: BorderRadius.circular(r),
      child: Stack(fit: StackFit.expand, children: [
        if (imageUrl.isEmpty)
          _PosterFallback(title: title)
        else
          CachedNetworkImage(
            imageUrl: imageUrl,
            fit: BoxFit.cover,
            memCacheWidth: decodeCap(context, width),
            placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
            errorWidget: (_, __, ___) => _PosterFallback(title: title),
          ),
        if (!inLibrary)
          Positioned(
            left: CvSpace.s1 + 2,
            top: CvSpace.s1 + 2,
            right: CvSpace.s1 + 2,
            child: Align(
              alignment: Alignment.topLeft,
              child: _requestBadge(context),
            ),
          ),
        if (watched)
          const Positioned(right: CvSpace.s1 + 2, bottom: CvSpace.s1 + 2, child: CvWatchedDisc()),
      ]),
    );
    final Widget focusable = CvFocusable(
      radius: r,
      semanticLabel: [title, if (subtitle.isNotEmpty) subtitle, if (!inLibrary) tr('à demander')].join(', '),
      onTap: onTap,
      onLongPress: onLongPress,
      child: expand ? AspectRatio(aspectRatio: 2 / 3, child: art) : SizedBox(width: width, height: width * 1.5, child: art),
    );
    return SizedBox(
      width: expand ? null : width,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        focusable,
        const SizedBox(height: CvSpace.s2),
        GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: ExcludeSemantics(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(
                      fontWeight: FontWeight.w600, color: inLibrary ? CvColors.text1 : CvColors.text2)),
              if (subtitle.isNotEmpty)
                Text(subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: CvType.caption(f).copyWith(color: CvColors.text3)),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// Image absente : dégradé 2 teintes tiré du titre + titre centré + « C » or discret.
class _PosterFallback extends StatelessWidget {
  const _PosterFallback({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [cvHashColor(title, lightness: 0.18), cvHashColor('$title+', lightness: 0.26)],
        ),
      ),
      child: Stack(children: [
        Center(
          child: Padding(
            padding: const EdgeInsets.all(CvSpace.s2),
            child: Text(title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: CvType.label(f).copyWith(color: CvColors.text1)),
          ),
        ),
        Positioned(
          right: CvSpace.s2,
          bottom: CvSpace.s1,
          child: Text('C',
              style: CvType.title(f).copyWith(color: CvColors.gold.withValues(alpha: 0.16))),
        ),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SAISONS
// ═══════════════════════════════════════════════════════════════════════════

/// Onglets de saisons (§6.11) : sélection UNIQUE blanche, « Saison 1 · 8/10 » ;
/// saison entièrement vue = coche verte ; saison en cours = point accent.
/// « Hors-série » (saison 0) en DERNIER.
class SeasonChips extends StatelessWidget {
  const SeasonChips({
    super.key,
    required this.seasons,
    required this.selected,
    required this.onChanged,
    this.counts = const <int, (int, int)>{},
    this.inProgress = const <int>{},
  });

  final List<int> seasons;
  final int selected;
  final ValueChanged<int> onChanged;
  /// saison → (vus, total).
  final Map<int, (int, int)> counts;
  final Set<int> inProgress;

  static List<int> ordered(List<int> seasons) =>
      <int>[...seasons.where((s) => s != 0).toList()..sort(), ...seasons.where((s) => s == 0)];

  static String labelOf(int s) => s == 0 ? tr('Hors-série') : tr('Saison {s}', {'s': s});

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final List<int> list = ordered(seasons);
    final double h = CvSizes.chipHeight(f);
    final double g = CvFocusStyle.ringGap + CvFocusStyle.ringWidth;
    // Au-delà de 8 saisons (4 sur téléphone) : un seul bouton « Saison 3 ▾ » qui ouvre
    // la liste (§6.11) au lieu d'une rangée interminable.
    if (list.length > (f.isPhone ? 4 : 8)) return _menuButton(context, f, list, h, g);
    return SizedBox(
      height: h + 2 * g,
      child: _EdgeFade(
       child: FocusTraversalGroup(
        child: ListView.separated(
          key: const PageStorageKey<String>('season-chips'),
          scrollDirection: Axis.horizontal,
          // Rognée à droite (bouton « Marquer la saison vue ») ; la réserve g garde
          // l'anneau de focus entier.
          clipBehavior: Clip.hardEdge,
          padding: EdgeInsets.all(g),
          itemCount: list.length,
          separatorBuilder: (_, __) => const SizedBox(width: CvSpace.s2),
          itemBuilder: (c, i) {
            final int s = list[i];
            final bool sel = s == selected;
            final (int, int)? cnt = counts[s];
            final bool all = cnt != null && cnt.$2 > 0 && cnt.$1 >= cnt.$2;
            return CvFocusable(
              radius: CvRadius.pill,
              focusScale: CvFocusStyle.controlScaleFor(c),
              semanticLabel: '${labelOf(s)}'
                  '${cnt != null ? ', ${tr('{a} vus sur {b}', {'a': cnt.$1, 'b': cnt.$2})}' : ''}'
                  '${sel ? ', ${tr('sélectionnée')}' : ''}',
              onTap: () => onChanged(s),
              builder: (context, focused) {
                final Color bg = sel ? CvColors.cta : (focused ? CvColors.surface3 : CvColors.surface2);
                final Color fg = sel ? CvColors.ctaInk : CvColors.text2;
                return AnimatedContainer(
                  duration: CvMotion.of(context, CvMotion.fast),
                  curve: CvMotion.standard,
                  height: h,
                  padding: const EdgeInsets.symmetric(horizontal: CvSizes.chipPadX),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: CvRadius.brPill,
                    border: Border.all(color: sel ? CvColors.cta : CvColors.stroke1),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (all) ...[
                      Icon(Icons.check_circle_rounded,
                          size: CvSizes.iconSm, color: sel ? CvColors.ctaInk : CvColors.watched),
                      const SizedBox(width: CvSpace.s1),
                    ] else if (inProgress.contains(s)) ...[
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                            color: sel ? CvColors.ctaInk : CvColors.accent, shape: BoxShape.circle),
                      ),
                      const SizedBox(width: CvSpace.s2),
                    ],
                    Text(labelOf(s), style: CvType.label(f).copyWith(color: fg)),
                    if (cnt != null && cnt.$2 > 0) ...[
                      const SizedBox(width: CvSpace.s2),
                      Text('${cnt.$1}/${cnt.$2}',
                          style: CvType.caption(f).copyWith(
                              color: sel ? CvColors.ctaInk : CvColors.text3, fontFeatures: CvType.tabular)),
                    ],
                  ]),
                );
              },
            );
          },
        ),
       ),
      ),
    );
  }

  Widget _menuButton(BuildContext context, CvFormat f, List<int> list, double h, double g) {
    final (int, int)? cnt = counts[selected];
    void open() => showDetailActions(context, title: tr('Saisons'), entries: [
          for (final int s in list)
            () {
              final (int, int)? c = counts[s];
              final bool all = c != null && c.$2 > 0 && c.$1 >= c.$2;
              return DetailMenuEntry(
                s == selected
                    ? Icons.radio_button_checked_rounded
                    : (all
                        ? Icons.check_circle_rounded
                        : (inProgress.contains(s) ? Icons.play_circle_outline_rounded : Icons.radio_button_unchecked_rounded)),
                labelOf(s),
                () => onChanged(s),
                subtitle: c != null && c.$2 > 0
                    ? '${tr('{seen}/{total} vus', {'seen': c.$1, 'total': c.$2})}${s == selected ? ' · ${tr('affichée')}' : ''}'
                    : (s == selected ? tr('Affichée') : null),
                color: s == selected ? CvColors.text1 : (all ? CvColors.watched : (inProgress.contains(s) ? CvColors.accent : null)),
              );
            }(),
        ]);
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.all(g),
        child: CvFocusable(
          radius: CvRadius.pill,
          focusScale: CvFocusStyle.controlScaleFor(context),
          semanticLabel: '${labelOf(selected)}'
              '${cnt != null ? ', ${tr('{a} vus sur {b}', {'a': cnt.$1, 'b': cnt.$2})}' : ''}, '
              '${tr('choisir parmi {n} saisons', {'n': list.length})}',
          onTap: open,
          builder: (context, focused) => AnimatedContainer(
            duration: CvMotion.of(context, CvMotion.fast),
            curve: CvMotion.standard,
            height: h,
            padding: const EdgeInsets.only(left: CvSizes.chipPadX, right: CvSpace.s2),
            decoration: BoxDecoration(
              color: focused ? CvColors.surface3 : CvColors.surface2,
              borderRadius: CvRadius.brPill,
              border: Border.all(color: focused ? CvColors.stroke3 : CvColors.stroke2),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(labelOf(selected), style: CvType.label(f).copyWith(color: CvColors.text1)),
              if (cnt != null && cnt.$2 > 0) ...[
                const SizedBox(width: CvSpace.s2),
                Text('${cnt.$1}/${cnt.$2}',
                    style: CvType.caption(f).copyWith(color: CvColors.text3, fontFeatures: CvType.tabular)),
              ],
              const SizedBox(width: CvSpace.s1),
              const Icon(Icons.arrow_drop_down_rounded, size: CvSizes.iconMd, color: CvColors.text2),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Fondu vers le fond au bord droit d'une rangée qui déborde (onglets de saisons) : la
/// coupe nette « Hor| » devient une invitation à défiler. Rien quand tout tient.
class _EdgeFade extends StatefulWidget {
  const _EdgeFade({required this.child});
  final Widget child;

  @override
  State<_EdgeFade> createState() => _EdgeFadeState();
}

class _EdgeFadeState extends State<_EdgeFade> {
  bool _more = false;

  bool _onMetrics(ScrollMetrics m) {
    final bool v = m.axis == Axis.horizontal && m.extentAfter > 1;
    if (v != _more && mounted) setState(() => _more = v);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => n.depth == 0 && _onMetrics(n.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => n.depth == 0 && _onMetrics(n.metrics),
        child: Stack(children: [
          Positioned.fill(child: widget.child),
          if (_more)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: CvSpace.s8,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: [CvColors.bg.withValues(alpha: 0), CvColors.bg]),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Barre de saisons COLLANTE sous la barre de la fiche (SliverPersistentHeader épinglé).
class SliverSeasonBar extends StatelessWidget {
  const SliverSeasonBar({super.key, required this.child, required this.height, this.pinned = true});

  final Widget child;
  final double height;
  final bool pinned;

  @override
  Widget build(BuildContext context) =>
      SliverPersistentHeader(pinned: pinned, delegate: _BarDelegate(child: child, height: height));
}

class _BarDelegate extends SliverPersistentHeaderDelegate {
  _BarDelegate({required this.child, required this.height});
  final Widget child;
  final double height;

  @override
  double get maxExtent => height;
  @override
  double get minExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final bool stuck = overlapsContent || shrinkOffset > 0;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: CvColors.bg,
        border: Border(bottom: BorderSide(color: stuck ? CvColors.stroke1 : CvColors.bg)),
      ),
      child: child,
    );
  }

  @override
  bool shouldRebuild(covariant _BarDelegate old) => true;
}

// ═══════════════════════════════════════════════════════════════════════════
// ÉPISODES
// ═══════════════════════════════════════════════════════════════════════════

/// Données d'affichage d'un épisode (communes à la ligne et à la carte TV).
class EpisodeView {
  const EpisodeView({
    required this.number,
    required this.title,
    this.thumbUrl = '',
    this.meta = '',
    this.overview = '',
    this.progress = 0,
    this.remainingSecs = 0,
    this.watched = false,
    this.isNext = false,
    this.available = true,
    this.downloaded = false,
    this.durationLabel = '',
  });

  final int number;
  final String title;
  final String thumbUrl;
  /// « 58 min · 12 févr. 2017 ».
  final String meta;
  final String overview;
  final double progress;
  final int remainingSecs;
  final bool watched;
  final bool isNext;
  final bool available;
  final bool downloaded;
  final String durationLabel;

  bool get inProgress => progress > 0 && !watched;
}

/// Vignette 16:9 d'un épisode : plaque « É4 », barre de progression, disque VU,
/// « À SUIVRE », niveaux de gris si indisponible, ▶ facultatif.
class _EpisodeThumb extends StatelessWidget {
  const _EpisodeThumb({required this.ep, required this.width, this.onPlay, this.showPlay = true});
  final EpisodeView ep;
  final double width;
  final VoidCallback? onPlay;
  final bool showPlay;

  static const ColorFilter _grey = ColorFilter.matrix(<double>[
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0, 0, 0, 1, 0,
  ]);

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double r = CvRadius.card(f);
    // Sans vignette : aplat seul si le ▶ occupe déjà le centre (pas d'icônes superposées).
    Widget img = ep.thumbUrl.isEmpty
        ? ColoredBox(
            color: CvColors.surface2,
            child: (showPlay && ep.available)
                ? null
                : const Center(child: Icon(Icons.live_tv_rounded, color: CvColors.text3, size: CvSizes.iconLg)),
          )
        : CachedNetworkImage(
            imageUrl: ep.thumbUrl,
            fit: BoxFit.cover,
            memCacheWidth: decodeCap(context, width),
            placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
            errorWidget: (_, __, ___) => const ColoredBox(color: CvColors.surface2),
          );
    if (!ep.available) img = ColorFiltered(colorFilter: _grey, child: img);
    final double play = f.isTv ? 48 : 36;
    return ClipRRect(
      borderRadius: BorderRadius.circular(r),
      child: SizedBox(
        width: width,
        height: width * 9 / 16,
        child: Stack(fit: StackFit.expand, children: [
          img,
          // Vu : vignette assombrie (équivalent de brightness(.75), sans filtre coûteux).
          if (ep.watched) ColoredBox(color: CvColors.bg.withValues(alpha: 0.28)),
          Positioned(
            left: CvSpace.s1 + 2,
            top: CvSpace.s1 + 2,
            child: CvBadge(kind: CvBadgeKind.tech, label: tr('É{n}', {'n': ep.number}), onImage: true),
          ),
          if (ep.isNext && !ep.watched)
            // Avec le ▶ central (listes), le badge passe en haut à droite : en bas à
            // gauche, le bouton le recouvrait sur les vignettes 128 × 72 du téléphone.
            Positioned(
              left: showPlay ? null : CvSpace.s1 + 2,
              right: showPlay ? CvSpace.s1 + 2 : null,
              top: showPlay ? CvSpace.s1 + 2 : null,
              bottom: showPlay ? null : (ep.inProgress ? CvSpace.s3 : CvSpace.s1 + 2),
              child: CvBadge(kind: CvBadgeKind.newEpisode, label: tr('À suivre'), onImage: true),
            ),
          if (ep.watched)
            Positioned(
              right: CvSpace.s1 + 2,
              bottom: CvSpace.s1 + 2,
              child: CvWatchedDisc(size: f.isTv ? 26 : 20),
            ),
          if (showPlay && ep.available)
            Center(
              child: Semantics(
                button: true,
                label: tr('Lire l\'épisode {n}', {'n': ep.number}),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onPlay,
                  child: Container(
                    width: play,
                    height: play,
                    decoration: BoxDecoration(
                      color: CvColors.bg.withValues(alpha: 0.55),
                      shape: BoxShape.circle,
                      border: Border.all(color: CvColors.text1, width: 2),
                    ),
                    child: Icon(Icons.play_arrow_rounded, color: CvColors.text1, size: play * 0.6),
                  ),
                ),
              ),
            ),
          if (ep.inProgress)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: CvProgressBar(value: ep.progress, onImage: true),
            ),
        ]),
      ),
    );
  }
}

/// Ligne d'épisode (téléphone, tablette) — HAUTEUR FIXE ([extentFor]) pour une liste
/// `SliverFixedExtentList` (jamais IntrinsicHeight). Toucher : fiche de l'épisode
/// ([onOpen]) ; ▶ sur la vignette : lecture ; ⋯ / appui long / touche Menu : actions.
/// Focus : règle « ligne » (fond surface-3 + barre blanche à gauche, sans zoom).
class EpisodeTile extends StatelessWidget {
  const EpisodeTile({
    super.key,
    required this.ep,
    required this.onPlay,
    required this.onOpen,
    required this.onMenu,
    this.focusNode,
    this.autofocus = false,
  });

  final EpisodeView ep;
  final VoidCallback onPlay;
  final VoidCallback onOpen;
  final VoidCallback onMenu;
  final FocusNode? focusNode;
  final bool autofocus;

  /// Hauteur fixe d'une ligne (grandit avec la taille de police système).
  static double extentFor(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double k = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.3);
    return switch (f) {
      CvFormat.phone => 164 + 44 * (k - 1),
      CvFormat.tablet => 132 + 36 * (k - 1),
      CvFormat.tv => 170,
    };
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double thumbW = CvSizes.episodeThumbWidth(f);
    final double g = detailGutter(context);
    final TextStyle titleSt = CvType.title(f).copyWith(color: ep.watched ? CvColors.text2 : CvColors.text1);
    final TextStyle metaSt = CvType.bodySm(f).copyWith(color: CvColors.text3);
    final Widget metaLine = Text.rich(
      TextSpan(children: [
        TextSpan(text: ep.meta),
        if (!ep.available) ...[
          // Indisponible = orange + icône cloud_off, jamais la couleur seule (§6.17, D13).
          if (ep.meta.isNotEmpty) const TextSpan(text: ' · '),
          const WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: EdgeInsets.only(right: CvSpace.s1),
              child: Icon(Icons.cloud_off_rounded, size: CvSizes.iconSm, color: CvColors.warning),
            ),
          ),
          TextSpan(text: tr('Fichier indisponible'), style: const TextStyle(color: CvColors.warning)),
        ] else if (ep.inProgress && ep.remainingSecs > 0)
          TextSpan(
            text: '${ep.meta.isEmpty ? '' : ' · '}${tr('Reste {d}', {'d': cvDuration(ep.remainingSecs)})}',
            style: const TextStyle(color: CvColors.accent, fontFeatures: CvType.tabular),
          ),
        if (ep.downloaded) TextSpan(text: tr(' · Téléchargé'), style: const TextStyle(color: CvColors.watched)),
      ]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: metaSt,
    );
    final Widget more = Tooltip(
      message: tr('Actions'),
      child: Semantics(
        button: true,
        label: tr('Actions de l\'épisode {n}', {'n': ep.number}),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onMenu,
          child: const SizedBox(
            width: 44,
            height: 44,
            child: Icon(Icons.more_horiz_rounded, color: CvColors.text2, size: CvSizes.iconLg),
          ),
        ),
      ),
    );
    final Widget header = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _EpisodeThumb(ep: ep, width: thumbW, onPlay: ep.available ? onPlay : null),
      const SizedBox(width: CvSpace.s3),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${ep.number}. ${ep.title}', maxLines: 2, overflow: TextOverflow.ellipsis, style: titleSt),
          const SizedBox(height: CvSpace.s1),
          metaLine,
          if (!f.isPhone && ep.overview.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s1),
            Text(ep.overview,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
          ],
        ]),
      ),
      more,
    ]);

    return CvFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      radius: 0,
      focusScale: 1.0,
      showRing: false,
      halo: false,
      semanticLabel: '${tr('Épisode {n}', {'n': ep.number})}, ${ep.title}'
          '${ep.watched ? ', ${tr('vu')}' : ''}${ep.inProgress ? ', ${tr('en cours')}' : ''}',
      onTap: onOpen,
      onLongPress: onMenu,
      builder: (context, focused) {
        final Color bg = focused
            ? CvColors.surface3
            : (ep.inProgress ? CvColors.accentSoft.withValues(alpha: 0.5) : CvColors.bg);
        final Color? bar = focused ? CvColors.focusRing : (ep.inProgress ? CvColors.accent : null);
        return AnimatedContainer(
          duration: CvMotion.of(context, CvMotion.fast),
          curve: CvMotion.standard,
          color: bg,
          child: Stack(children: [
            if (bar != null)
              Positioned(left: 0, top: CvSpace.s3, bottom: CvSpace.s3, width: 3, child: ColoredBox(color: bar)),
            Padding(
              padding: EdgeInsets.fromLTRB(g, CvSpace.s3, g - CvSpace.s2, CvSpace.s3),
              child: f.isPhone
                  ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      header,
                      if (ep.overview.isNotEmpty) ...[
                        const SizedBox(height: CvSpace.s2),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(right: CvSpace.s2),
                            child: Text(ep.overview,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
                          ),
                        ),
                      ],
                    ])
                  : header,
            ),
          ]),
        );
      },
    );
  }
}

/// Carte d'épisode TV (§6.11, rangée horizontale) : vignette 16:9 focalisable ; SOUS LA
/// CARTE FOCALISÉE seulement, « 4. Titre », durée et synopsis 2 lignes, dans un espace
/// RÉSERVÉ sous chaque carte (la rangée ne saute pas quand le focus se déplace).
/// OK = lecture directe ; appui long / touche Menu = actions.
class EpisodeCard extends StatefulWidget {
  const EpisodeCard({
    super.key,
    required this.ep,
    required this.width,
    required this.onPlay,
    required this.onMenu,
    this.focusNode,
    this.autofocus = false,
  });

  final EpisodeView ep;
  final double width;
  final VoidCallback onPlay;
  final VoidCallback onMenu;
  final FocusNode? focusNode;
  final bool autofocus;

  static double heightFor(BuildContext context, double width) {
    final double k = MediaQuery.textScalerOf(context).scale(1);
    return width * 9 / 16 + CvSpace.s3 + 110 * k;
  }

  @override
  State<EpisodeCard> createState() => _EpisodeCardState();
}

class _EpisodeCardState extends State<EpisodeCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final EpisodeView ep = widget.ep;
    return SizedBox(
      width: widget.width,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CvFocusable(
          focusNode: widget.focusNode,
          autofocus: widget.autofocus,
          radius: CvRadius.card(f),
          semanticLabel: '${tr('Épisode {n}', {'n': ep.number})}, ${ep.title}'
              '${ep.watched ? ', ${tr('vu')}' : ''}${ep.inProgress ? ', ${tr('en cours')}' : ''}'
              '${!ep.available ? ', ${tr('fichier indisponible')}' : ''}',
          onTap: ep.available ? widget.onPlay : null,
          onLongPress: widget.onMenu,
          onFocusChange: (bool v) {
            if (v != _focused && mounted) setState(() => _focused = v);
            if (!v) return;
            // Le focus ne révèle que la vignette : on amène aussi le texte réservé dessous
            // (carte ENTIÈRE à l'écran, sans recentrer la page).
            final Duration d = CvMotion.of(context, CvMotion.base);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              Scrollable.ensureVisible(context,
                  duration: d, curve: CvMotion.standard, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
            });
          },
          child: _EpisodeThumb(ep: ep, width: widget.width, showPlay: false),
        ),
        const SizedBox(height: CvSpace.s3),
        // Espace réservé : le texte n'apparaît (en fondu) que sous la carte focalisée.
        Expanded(
          child: ExcludeSemantics(
            child: AnimatedOpacity(
              opacity: _focused ? 1 : 0,
              duration: CvMotion.of(context, CvMotion.fast),
              curve: CvMotion.standard,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${ep.number}. ${ep.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: CvType.title(f).copyWith(color: ep.watched ? CvColors.text2 : CvColors.text1)),
                const SizedBox(height: 2),
                Row(children: [
                  if (!ep.available) ...[
                    // Indisponible : orange + icône cloud_off (§6.17, D13).
                    const Icon(Icons.cloud_off_rounded, size: CvSizes.iconSm, color: CvColors.warning),
                    const SizedBox(width: CvSpace.s1),
                  ],
                  Flexible(
                    child: Text(
                      [
                        if (ep.durationLabel.isNotEmpty) ep.durationLabel,
                        if (ep.inProgress && ep.remainingSecs > 0) tr('Reste {d}', {'d': cvDuration(ep.remainingSecs)}),
                        if (!ep.available) tr('Fichier indisponible'),
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: CvType.caption(f).copyWith(
                          color: !ep.available ? CvColors.warning : (ep.inProgress ? CvColors.accent : CvColors.text2)),
                    ),
                  ),
                ]),
                const SizedBox(height: CvSpace.s1),
                Expanded(
                  child: Text(ep.overview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
                ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Carte « À suivre » sous le CTA de série (§6.11) : vignette 128 × 72 + « S2 · É5 ·
/// Titre » + durée ; toucher = lecture.
class UpNextTile extends StatelessWidget {
  const UpNextTile({
    super.key,
    required this.kicker,
    required this.title,
    required this.subtitle,
    required this.thumbUrl,
    required this.onTap,
    this.progress = 0,
  });

  final String kicker;
  final String title;
  final String subtitle;
  final String thumbUrl;
  final VoidCallback onTap;
  final double progress;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double w = f.isTv ? 176 : 128;
    return CvFocusable(
      radius: CvRadius.md,
      focusScale: CvFocusStyle.controlScaleFor(context),
      semanticLabel: '$kicker : $title',
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(CvSpace.s2),
        decoration: CvDecorations.solid(color: CvColors.surface1, radius: CvRadius.md),
        child: Row(children: [
          _PlainThumb(url: thumbUrl, width: w, progress: progress),
          const SizedBox(width: CvSpace.s3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(kicker.toUpperCase(), style: CvType.overline(f).copyWith(color: CvColors.accent)),
              const SizedBox(height: 2),
              Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
              if (subtitle.isNotEmpty)
                Text(subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: CvType.caption(f).copyWith(fontFeatures: CvType.tabular)),
            ]),
          ),
          const Padding(
            padding: EdgeInsets.only(left: CvSpace.s2, right: CvSpace.s1),
            child: Icon(Icons.play_circle_rounded, color: CvColors.text1, size: CvSizes.iconXl),
          ),
        ]),
      ),
    );
  }
}

/// Vignette sans plaque « É » (carte À suivre : le numéro est dans le titre).
class _PlainThumb extends StatelessWidget {
  const _PlainThumb({required this.url, required this.width, this.progress = 0});
  final String url;
  final double width;
  final double progress;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(CvRadius.card(f)),
      child: SizedBox(
        width: width,
        height: width * 9 / 16,
        child: Stack(fit: StackFit.expand, children: [
          if (url.isEmpty)
            const ColoredBox(color: CvColors.surface2)
          else
            CachedNetworkImage(
              imageUrl: url,
              fit: BoxFit.cover,
              memCacheWidth: decodeCap(context, width),
              placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
              errorWidget: (_, __, ___) => const ColoredBox(color: CvColors.surface2),
            ),
          if (progress > 0)
            Positioned(left: 0, right: 0, bottom: 0, child: CvProgressBar(value: progress, onImage: true)),
        ]),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// FEUILLE D'ACTIONS (menus ⋯, appui long, touche Menu)
// ═══════════════════════════════════════════════════════════════════════════

/// Une entrée de feuille d'actions.
class DetailMenuEntry {
  const DetailMenuEntry(this.icon, this.label, this.onTap, {this.subtitle, this.destructive = false, this.color});
  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback onTap;
  final bool destructive;
  /// Couleur d'icône signifiante (vu = watched…) ; défaut text-2.
  final Color? color;
}

/// Feuille d'actions (§6.14-6.15) : feuille du bas (téléphone), panneau latéral
/// (tablette, TV) ; lignes 56 / 64 TV, focus « ligne », premier élément focalisé.
/// L'action part APRÈS la fermeture de la feuille (le contexte appelant reste valable).
Future<void> showDetailActions(BuildContext context,
    {required String title, required List<DetailMenuEntry> entries}) async {
  final DetailMenuEntry? pick = await CvSheet.show<DetailMenuEntry>(
    context,
    title: title,
    builder: (ctx) {
      final CvFormat f = _fmt(ctx);
      final double h = CvSpace.listRowHeight(f);
      return Column(mainAxisSize: MainAxisSize.min, children: [
        for (int i = 0; i < entries.length; i++)
          CvFocusable(
            autofocus: i == 0,
            radius: CvRadius.md,
            focusScale: 1.0,
            showRing: false,
            halo: false,
            semanticLabel: entries[i].label,
            onTap: () => Navigator.of(ctx).pop(entries[i]),
            builder: (context, focused) {
              final DetailMenuEntry e = entries[i];
              final bool inv = focused && f.isTv;
              final Color fg = inv ? CvColors.ctaInk : (e.destructive ? CvColors.danger : CvColors.text1);
              return AnimatedContainer(
                duration: CvMotion.of(context, CvMotion.fast),
                constraints: BoxConstraints(minHeight: h),
                padding: const EdgeInsets.symmetric(horizontal: CvSpace.s3, vertical: CvSpace.s2),
                decoration: BoxDecoration(
                  color: inv ? CvColors.cta : (focused ? CvColors.surface3 : Colors.transparent),
                  borderRadius: CvRadius.brMd,
                  border: focused && !inv ? const Border(left: BorderSide(color: CvColors.focusRing, width: 3)) : null,
                ),
                child: Row(children: [
                  Icon(e.icon,
                      size: CvSizes.iconMd,
                      color: inv ? CvColors.ctaInk : (e.destructive ? CvColors.danger : (e.color ?? CvColors.text2))),
                  const SizedBox(width: CvSpace.s4),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text(e.label, style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: fg)),
                      if (e.subtitle != null && e.subtitle!.isNotEmpty)
                        Text(e.subtitle!,
                            style: CvType.caption(f).copyWith(color: inv ? CvColors.ctaInk : CvColors.text3)),
                    ]),
                  ),
                ]),
              );
            },
          ),
      ]);
    },
  );
  pick?.onTap();
}

// ═══════════════════════════════════════════════════════════════════════════
// ÉTATS : CHARGEMENT, ERREUR
// ═══════════════════════════════════════════════════════════════════════════

/// Squelette du corps d'une fiche (le héros, lui, s'affiche tout de suite avec les
/// données connues) : CTA, actions, 2 lignes, puis [rows] lignes d'épisode.
class DetailBodySkeleton extends StatelessWidget {
  const DetailBodySkeleton({super.key, this.rows = 3, this.cta = true});

  final int rows;
  final bool cta;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double g = detailGutter(context);
    return CvSkeletonScope(
      child: Padding(
        padding: EdgeInsets.fromLTRB(g, CvSpace.s4, g, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (cta) ...[
            CvSkeleton(height: CvSizes.buttonHeight(f, CvButtonSize.lg), radius: CvRadius.md),
            const SizedBox(height: CvSpace.s5),
          ],
          const CvSkeleton.line(width: double.infinity, height: 14),
          const SizedBox(height: CvSpace.s2),
          const CvSkeleton.line(width: 220, height: 14),
          const SizedBox(height: CvSpace.s6),
          for (int i = 0; i < rows; i++) ...[
            Row(children: [
              CvSkeleton(width: CvSizes.episodeThumbWidth(f), aspectRatio: 16 / 9, radius: CvRadius.card(f)),
              const SizedBox(width: CvSpace.s3),
              const Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  CvSkeleton.line(width: 160, height: 14),
                  SizedBox(height: CvSpace.s2),
                  CvSkeleton.line(width: 100, height: 12),
                ]),
              ),
            ]),
            const SizedBox(height: CvSpace.s4),
          ],
        ]),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// PAGE PERSONNE (acteur, réalisateur, créateur)
// ═══════════════════════════════════════════════════════════════════════════

/// En-tête de page personne (§6.12) : portrait rond net 120 / 160 / 200, nom
/// `headline`, ligne de dates `body-sm`, rôle ; fond = portrait flouté UNE fois
/// (image basse définition, sans BackdropFilter).
class PersonHeader extends StatelessWidget {
  const PersonHeader({
    super.key,
    required this.name,
    this.imageUrl = '',
    this.role = '',
    this.facts = '',
    this.onBack,
  });

  final String name;
  final String imageUrl;
  final String role;
  /// « Né le 12 mars 1975 (50 ans) · Lieu ».
  final String facts;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double d = switch (f) { CvFormat.phone => 120, CvFormat.tablet => 160, CvFormat.tv => 200 };
    final double padTop = MediaQuery.paddingOf(context).top;
    final double g = detailGutter(context);
    final Widget portrait = Container(
      width: d,
      height: d,
      decoration: const BoxDecoration(shape: BoxShape.circle, boxShadow: CvShadows.e2),
      child: ClipOval(
        child: imageUrl.isEmpty
            ? ColoredBox(
                color: cvHashColor(name),
                child: Center(child: Text(_initials(name), style: CvType.headline(f))),
              )
            : CachedNetworkImage(
                imageUrl: imageUrl,
                fit: BoxFit.cover,
                memCacheWidth: decodeCap(context, d),
                placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
                errorWidget: (_, __, ___) => ColoredBox(color: cvHashColor(name)),
              ),
      ),
    );
    final Widget text = Column(
      crossAxisAlignment: f.isPhone ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (role.isNotEmpty)
          Text(role.toUpperCase(), style: CvType.overline(f).copyWith(color: CvColors.gold)),
        if (role.isNotEmpty) const SizedBox(height: CvSpace.s1),
        Semantics(
          header: true,
          child: Text(name,
              textAlign: f.isPhone ? TextAlign.center : TextAlign.start,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: CvType.headline(f)),
        ),
        if (facts.isNotEmpty) ...[
          const SizedBox(height: CvSpace.s2),
          Text(facts,
              textAlign: f.isPhone ? TextAlign.center : TextAlign.start,
              style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
        ],
      ],
    );
    return Stack(children: [
      // Fond : portrait flouté une seule fois (w185, ImageFiltered dans un RepaintBoundary).
      if (imageUrl.isNotEmpty)
        Positioned.fill(
          child: RepaintBoundary(
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 40, sigmaY: 40, tileMode: TileMode.decal),
              child: CachedNetworkImage(
                imageUrl: imageUrl,
                fit: BoxFit.cover,
                memCacheWidth: 240,
                errorWidget: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      const Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [CvColors.scrim, CvColors.bg],
            ),
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(
            g, padTop + (f.isTv ? CvSpace.tvSafe.top : CvSizes.topBarHeight(f)), g, CvSpace.s6),
        child: f.isPhone
            ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [portrait, const SizedBox(height: CvSpace.s4), text]))
            : Row(children: [portrait, const SizedBox(width: CvSpace.s8), Expanded(child: text)]),
      ),
      if (!f.isTv)
        Positioned(
          left: g - CvSpace.s1,
          top: padTop + (CvSizes.topBarHeight(f) - CvSizes.iconButton(f, CvButtonSize.sm)) / 2,
          child: CvIconButton(
            icon: Icons.arrow_back_rounded,
            tooltip: tr('Retour'),
            size: CvButtonSize.sm,
            onPressed: onBack ?? () => Navigator.of(context).maybePop(),
          ),
        ),
    ]);
  }
}

/// Grille d'affiches d'une page personne (colonnes selon la largeur, formule §4.3).
class PersonPosterGrid extends StatelessWidget {
  const PersonPosterGrid({super.key, required this.itemCount, required this.itemBuilder});

  final int itemCount;
  final Widget Function(BuildContext context, int index, double width) itemBuilder;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double w = MediaQuery.sizeOf(context).width;
    final double g = detailGutter(context);
    final int cols = CvSizes.cols(w, isTv: f.isTv) + (f.isPhone ? 0 : 1);
    final double gap = CvSpace.cardGap(f);
    final double cell = (w - 2 * g - (cols - 1) * gap) / cols;
    final double k = MediaQuery.textScalerOf(context).scale(1);
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: g),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          crossAxisSpacing: gap,
          mainAxisSpacing: CvSpace.s5,
          mainAxisExtent: cell * 1.5 + CvSpace.s2 + 36 * k,
        ),
        delegate: SliverChildBuilderDelegate(
          (c, i) => RepaintBoundary(child: itemBuilder(c, i, cell)),
          childCount: itemCount,
        ),
      ),
    );
  }
}

/// Ligne focalisable (règle « ligne », §7.1) : fond surface-3 + barre blanche à gauche
/// au focus, sans zoom ; inversion blanche sur TV.
class DetailRowFocus extends StatelessWidget {
  const DetailRowFocus({super.key, required this.child, required this.label, this.onTap});
  final Widget child;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return CvFocusable(
      radius: CvRadius.md,
      focusScale: 1.0,
      showRing: false,
      halo: false,
      semanticLabel: label,
      onTap: onTap,
      builder: (context, focused) => AnimatedContainer(
        duration: CvMotion.of(context, CvMotion.fast),
        padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s2),
        decoration: BoxDecoration(
          color: focused ? CvColors.surface3 : Colors.transparent,
          borderRadius: CvRadius.brMd,
          border: focused ? const Border(left: BorderSide(color: CvColors.focusRing, width: 3)) : null,
        ),
        child: child,
      ),
    );
  }
}

/// Carte « personne au style similaire » (réalisateur, créateur) : nom (lien), genres
/// communs, puis ses titres en rangée d'affiches.
class SimilarPersonCard extends StatelessWidget {
  const SimilarPersonCard({
    super.key,
    required this.data,
    required this.listKey,
    required this.posterBuilder,
    required this.onOpen,
  });

  final Map<String, dynamic> data;
  /// Clé de la liste des titres dans [data] ('films' / 'series').
  final String listKey;
  final Widget Function(Map<String, dynamic> m, double width) posterBuilder;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double g = detailGutter(context);
    final String name = '${data['name'] ?? ''}';
    final List<String> shared = (data['shared'] as List?)?.map((e) => '$e').toList() ?? const <String>[];
    final List<dynamic> items = (data[listKey] as List?) ?? const <dynamic>[];
    final double w = f.isTv ? 120 : 92;
    final double padY = CvSpace.trackPadY(f);
    return Padding(
      padding: const EdgeInsets.only(top: CvSpace.s5),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: g - CvSpace.s2),
          child: DetailRowFocus(
            label: name,
            onTap: name.isEmpty ? null : () => onOpen(name),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, style: CvType.title(f)),
                  if (shared.isNotEmpty)
                    Text(tr('Style proche · {genres}', {'genres': shared.join(' · ')}),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: CvType.caption(f).copyWith(color: CvColors.accent)),
                ]),
              ),
              const Icon(Icons.chevron_right_rounded, color: CvColors.text2),
            ]),
          ),
        ),
        if (items.isNotEmpty)
          SizedBox(
            height: DetailPosterTile.heightFor(context, w) + 2 * padY,
            child: FocusTraversalGroup(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                padding: EdgeInsets.symmetric(horizontal: g, vertical: padY),
                itemCount: items.length,
                separatorBuilder: (_, __) => SizedBox(width: CvSpace.cardGap(f)),
                itemBuilder: (c, i) =>
                    RepaintBoundary(child: posterBuilder(Map<String, dynamic>.from(items[i] as Map), w)),
              ),
            ),
          ),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// ADMIN, FAVORIS SÉRIE (réseau)
// ═══════════════════════════════════════════════════════════════════════════

/// Compte admin : décidé par le SERVEUR (`is_admin` de /api/requests), plus par le nom
/// du compte (FICHE-21). Mis en cache par compte ; repli sur l'ancien test tant que la
/// réponse n'est pas arrivée.
abstract final class CvAdmin {
  static final Map<int, bool> _cache = <int, bool>{};

  /// Valeur connue tout de suite (cache, sinon repli sur le nom historique).
  static bool quick(AppState app) {
    final int id = app.user?.id ?? -1;
    return _cache[id] ?? false;
  }

  /// Valeur du serveur (mise en cache).
  static Future<bool> check(AppState app) async {
    final int id = app.user?.id ?? -1;
    final bool? c = _cache[id];
    if (c != null) return c;
    final Api? api = app.api;
    if (api == null) return quick(app);
    try {
      final Map<String, dynamic> r = await api.requests();
      if (r.containsKey('is_admin')) {
        final bool v = r['is_admin'] == true;
        _cache[id] = v;
        return v;
      }
    } catch (_) {}
    return quick(app);
  }
}

// Fiche série brute et « Ma liste » de série : passent par l'Api (client principal,
// 401 uniformes). Ces deux fonctions restent pour les appelants existants.

/// Fiche série BRUTE (/api/series/detail) : le modèle + le champ `favorite` du compte
/// (C6) et `logo_path`, que SeriesDetail ne garde pas. Lève en cas d'échec.
Future<Map<String, dynamic>> fetchSeriesDetailJson(Api api, String showKey) =>
    api.seriesDetailJson(showKey);

/// « Ma liste » d'une série (POST /api/series/favorite). false = refusé / réseau.
Future<bool> setSeriesFavorite(Api api, String showKey, bool favorite) =>
    api.setSeriesFavorite(showKey, favorite);
