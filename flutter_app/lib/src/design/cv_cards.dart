// CinéVault · cv_cards.dart · Design system v3 — cartes, rangées et billboard (lot A2).
//
// Contrat entre agents (DESIGN_SYSTEM §6.2 à §6.9 et §10.3.3) : les NOMS et PARAMÈTRES
// de ces widgets sont figés.
//
//  • PosterCard (v2)  affiche 2:3 qui dit son état SANS survol : 1 badge au repos (A),
//                     4K/HDR au focus seulement (B), disque VU (C), barre « en cours » (D).
//                     Plus de bouton ⋮ sur l'affiche : appui long, touche Menu ou OK long.
//  • LandscapeCard    carte 16:9 (Reprendre, En direct, Sagas) : titre, « S2 · É5 · Titre »,
//                     « Reste 18 min » en accent, badge PROCHAIN ÉP. / EN DIRECT.
//  • TopTenCard       chiffre en CONTOUR dégradé or (CustomPaint) + affiche collée à droite
//                     qui recouvre 12 % du chiffre ; l'anneau n'entoure que l'affiche.
//  • CvRow, CvRowHeader, CvSeeAllCard : rangée plein cadre, aimantée (snap) au doigt ;
//                     au D-pad la carte focalisée est TENUE À LA GOUTTIÈRE (§7.4).
//  • CvBillboard      héros d'accueil : affiche portrait (téléphone), backdrop (tablette,
//                     TV) ; TV : 58 % → 36 % quand le focus descend et suit la carte
//                     focalisée ; ←/→ ne changent JAMAIS de diapo.
//  • CvCardMetrics    formule unique §4.3 (affiche, paysage, Top 10, grille).
//  • CvArtFallback    image absente : dégradé tiré du titre + titre + « C » or (jamais 🎬).
//
// Aucune couleur, taille ou durée en dur : jetons de cv_tokens.dart uniquement.

import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart' show KeyDownEvent, KeyUpEvent, LogicalKeyboardKey;

import '../i18n.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'cv_components.dart';

/// Vrai en navigation clavier / télécommande (D-pad) — pas au doigt.
bool cvKeyboardMode() => FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

/// Taille TMDB d'une affiche (DESIGN_SYSTEM §3.10) : w342 jusqu'à une densité 2,5, sinon w500.
String cvPosterSize(BuildContext context) =>
    MediaQuery.devicePixelRatioOf(context) <= 2.5 ? 'w342' : 'w500';

/// Hachage FNV-1a 32 bits STABLE (identique d'un lancement à l'autre, contrairement à
/// String.hashCode) : couleurs des images absentes, tirage quotidien des genres.
int cvStableHash(String s) {
  var h = 0x811C9DC5;
  for (final c in s.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xFFFFFFFF;
  }
  return h;
}

/// « Reste 42 min » / « Reste 1 h 12 » (temps RESTANT, jamais un pourcentage) ;
/// null si la durée est inconnue ou le titre terminé.
String? cvRemainingLabel(int positionSec, int durationSec) {
  if (durationSec <= 0 || positionSec <= 0) return null;
  final int secs = durationSec - positionSec;
  if (secs <= 0) return null;
  final int min = (secs / 60).ceil();
  final int h = min ~/ 60, mm = min % 60;
  if (CvLang.isEn) {
    final String d = min < 60 ? '$min min' : (mm == 0 ? '${h}h' : '${h}h ${mm}m');
    return tr('Reste {d}', {'d': d});
  }
  if (min < 60) return 'Reste $min min';
  return mm == 0 ? 'Reste $h h' : 'Reste $h h ${mm.toString().padLeft(2, '0')}';
}

/// Durée « 2 h 44 » / « 45 min » (méta du billboard et des fiches).
String cvDurationLabel(int minutes) {
  if (minutes <= 0) return '';
  if (minutes < 60) return '$minutes min';
  final int h = minutes ~/ 60, m = minutes % 60;
  if (CvLang.isEn) return m == 0 ? '${h}h' : '${h}h ${m}m';
  return m == 0 ? '$h h' : '$h h ${m.toString().padLeft(2, '0')}';
}

/// Note « ★ 7,6 » (virgule française ; anglais : « ★ 7.6 ») ; vide si inconnue.
String cvRatingLabel(double v) {
  if (v <= 0) return '';
  final String s = v.toStringAsFixed(1);
  return '★ ${CvLang.isEn ? s : s.replaceAll('.', ',')}';
}

/// Code d'épisode « S2 · É5 » (anglais : « S2 · E5 »).
String cvEpisodeCode(int season, int episode) => tr('S{s} · É{e}', {'s': season, 'e': episode});

/// Hauteur d'une ligne de texte de [style], police système agrandie comprise.
double cvLineHeight(BuildContext context, TextStyle style) {
  final double fs = style.fontSize ?? 14;
  return (MediaQuery.textScalerOf(context).scale(fs) * (style.height ?? 1.2)).ceilToDouble();
}

// ═══════════════════════════════════════════════════════════════════════════
// FORMULE DE GRILLE (§4.3)
// ═══════════════════════════════════════════════════════════════════════════

/// Mesures des cartes pour la largeur de contenu courante — MÊME formule que le web :
/// affiche = (visible − cols × écart) / (cols + 0,3), visible = contenu − gouttière ;
/// paysage = 2 × affiche + écart (téléphone : min(72 % de la largeur, 280)) ;
/// Top 10 = affiche × 1,5. Les colonnes suivent la largeur de l'ÉCRAN (paliers 720 /
/// 1024 / 1280…), la largeur visible celle du CONTENU (rail déduit).
@immutable
class CvCardMetrics {
  const CvCardMetrics._({
    required this.format,
    required this.width,
    required this.gutter,
    required this.gap,
    required this.cols,
    required this.poster,
    required this.landscape,
    required this.radius,
    required this.trackPadY,
    required this.textScale,
  });

  final CvFormat format;
  /// Largeur du contenu (sans le rail).
  final double width;
  final double gutter;
  final double gap;
  final int cols;
  final double poster;
  final double landscape;
  final double radius;
  final double trackPadY;
  final double textScale;

  bool get isTv => format.isTv;
  double get posterHeight => poster * 1.5;
  double get landscapeHeight => landscape * 9 / 16;
  double get top10 => CvSizes.top10Width(poster);
  /// Cartes éditoriales : assez de place pour le logo et une vraie cible de lecture.
  double get cinemaPoster => isTv ? math.max(poster * 1.15, (CvCinema.cardMin + CvSpace.s3) * textScale)
      : math.max(poster, (width * .48).clamp(CvCinema.rowMin, CvCinema.rowMax));
  int get cinemaCols => ((width - 2 * gutter + gap) /
      ((isTv ? (CvCinema.cardMin + CvSpace.s3) * textScale : CvCinema.cardMin) + gap)).floor().clamp(1, cols);

  /// Écart vertical des grilles (--cv-grid-gap-y).
  static const double gridGapY = CvSpace.s5;

  /// Largeur d'une cellule de grille (catalogue, Ma liste, recherche) : [cols] colonnes
  /// pleines entre les gouttières.
  double gridCellWidth({int? columns}) {
    final int c = columns ?? cols;
    return (width - 2 * gutter - (c - 1) * gap) / c;
  }

  static CvCardMetrics of(BuildContext context, {double? width, int densityDelta = 0}) {
    final Size screen = MediaQuery.sizeOf(context);
    final CvFormat f = CvTokens.of(context).format;
    final double w = width ?? screen.width;
    final bool tv = f.isTv;
    final double gutter = CvSpace.gutterFor(screen.width, isTv: tv);
    final double gap = CvSizes.cardGapFor(screen.width, isTv: tv);
    final int cols = CvSizes.cols(screen.width, isTv: tv, densityDelta: densityDelta);
    final double visible = w - gutter;
    final double poster =
        ((visible - cols * gap) / (cols + CvSizes.peek)).clamp(CvSpace.s20, CvSpace.s20 * 3.5).toDouble();
    // Téléphone : min(72 % de la largeur, 280) — même règle que CvSizes.landscapeWidth.
    final double landscape = (!tv && screen.width < CvBreakpoints.medium)
        ? CvSizes.landscapeWidth(w)
        : 2 * poster + gap;
    return CvCardMetrics._(
      format: f,
      width: w,
      gutter: gutter,
      gap: gap,
      cols: cols,
      poster: poster,
      landscape: landscape,
      radius: CvRadius.card(f),
      trackPadY: CvSpace.trackPadY(f),
      textScale: MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.5),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// IMAGES
// ═══════════════════════════════════════════════════════════════════════════

/// Image absente (§6.2) : dégradé 2 teintes tiré du hachage du titre (t1 = hash mod 360,
/// t2 = t1 + 40, saturation 35 %, luminosité 18 → 26 %), titre centré, « C » or à 16 %.
class CvArtFallback extends StatelessWidget {
  const CvArtFallback({super.key, required this.title, this.icon, this.showTitle = true});

  final String title;
  final IconData? icon;
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final double t1 = (cvStableHash(title) % 360).toDouble();
    final double t2 = (t1 + 40) % 360;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            HSLColor.fromAHSL(1, t1, 0.35, 0.18).toColor(),
            HSLColor.fromAHSL(1, t2, 0.35, 0.26).toColor(),
          ],
        ),
      ),
      child: Stack(fit: StackFit.expand, children: [
        if (icon != null)
          Center(child: Icon(icon, size: CvSizes.iconXl, color: CvColors.text2))
        else if (showTitle && title.isNotEmpty)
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
          child: ExcludeSemantics(
            child: Text('C',
                style: CvType.headline(f).copyWith(color: CvColors.gold.withValues(alpha: 0.16))),
          ),
        ),
      ]),
    );
  }
}

/// Image réseau d'une carte : fond surface-2 tant qu'elle n'est pas décodée, fondu de
/// 200 ms, décodée à la taille AFFICHÉE (decodeCap), repli [CvArtFallback] si absente.
/// [fallbackUrl] (ex. carte « Reprendre », contrat F1 : frame à la position de reprise,
/// repli sur le backdrop) : image montrée PENDANT le chargement de [url] et si elle échoue.
class CvNetworkArt extends StatelessWidget {
  const CvNetworkArt({
    super.key,
    required this.url,
    required this.title,
    required this.logicalWidth,
    this.alignment = Alignment.center,
    this.maxCap = 1000,
    this.fallbackIcon,
    this.fallbackUrl,
  });

  final String url;
  final String title;
  final double logicalWidth;
  final Alignment alignment;
  final int maxCap;
  final IconData? fallbackIcon;
  final String? fallbackUrl;

  Widget _image(BuildContext context, String src, {required Widget Function() onLoad, required Widget Function() onError}) =>
      CachedNetworkImage(
        imageUrl: src,
        fit: BoxFit.cover,
        alignment: alignment,
        width: double.infinity,
        height: double.infinity,
        memCacheWidth: decodeCap(context, logicalWidth, maxCap: maxCap),
        fadeInDuration: CvMotion.of(context, CvMotion.base),
        fadeOutDuration: Duration.zero,
        placeholder: (_, __) => onLoad(),
        errorWidget: (_, __, ___) => onError(),
      );

  @override
  Widget build(BuildContext context) {
    Widget art() => CvArtFallback(title: title, icon: fallbackIcon);
    Widget surface() => const ColoredBox(color: CvColors.surface2);
    final String fb = fallbackUrl ?? '';
    // Image de repli (backdrop) : elle-même avec son propre repli titre + couleur.
    Widget fallback() =>
        (fb.isEmpty || fb == url) ? art() : _image(context, fb, onLoad: surface, onError: art);
    if (url.isEmpty) return fallback();
    return _image(context, url, onLoad: fb.isEmpty ? surface : fallback, onError: fallback);
  }
}

/// Filet intérieur blanc .06 qui détache une affiche sombre du fond (--cv-inner-outline).
class _InnerOutline extends StatelessWidget {
  const _InnerOutline({required this.radius});
  final double radius;

  @override
  Widget build(BuildContext context) => Positioned.fill(
        child: IgnorePointer(
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: CvColors.innerOutline),
            ),
          ),
        ),
      );
}

/// Niveaux de gris assombris (≈ grayscale(1) + opacité .55) SANS saveLayer d'opacité :
/// affiche INDISPONIBLE (disque absent) ou NON TÉLÉCHARGÉE (hors ligne).
const ColorFilter _unavailableFilter = ColorFilter.matrix(<double>[
  0.1169, 0.3934, 0.0397, 0, 0, //
  0.1169, 0.3934, 0.0397, 0, 0, //
  0.1169, 0.3934, 0.0397, 0, 0, //
  0, 0, 0, 1, 0, //
]);

// ═══════════════════════════════════════════════════════════════════════════
// AFFICHE 2:3 — PosterCard v2 (§6.2)
// ═══════════════════════════════════════════════════════════════════════════

/// Affiche 2:3. État lisible SANS survol et à 3 m :
///  A (haut-gauche) : UN badge au repos, priorité INDISPONIBLE / NON TÉLÉCHARGÉ > NOUVEAU
///    > +N ÉP. > DEMANDER > TOP n ;
///  B (haut-droite) : 4K / HDR au FOCUS seulement ;
///  C (bas-droite) : disque VU ; D (bas) : barre « en cours » si 2 % < p < 92 %.
/// Titre sous l'affiche : grille = 2 lignes + méta (ou « Reste 42 min » en accent) ;
/// rangée tactile = 1 ligne ; TV = aucun (zone d'info du billboard).
/// [rating] n'est plus affiché sur l'affiche (conservé pour compatibilité).
class PosterCard extends StatelessWidget {
  final bool cinematic;
  final Widget? titleArt;
  final VoidCallback? onPlay;
  final String playLabel;
  final String imageUrl;
  final String title;
  final String? subtitle;
  final double width;
  final double progress; // 0..1
  final double rating; // conservé (compatibilité) — la note vit sur la fiche
  final bool expand; // grille : titre 2 lignes + méta
  final VoidCallback onTap;
  final VoidCallback? onLongPress; // appui long / touche Menu → menu contextuel
  final bool watched;
  final bool isNew;
  final String quality; // « 4K », « HDR »… (badge B au focus)
  final int newEpisodes; // +N ÉP.
  final String? newEpisodeLabel; // « Nouvel ép. », « À suivre »…
  final bool unavailable;
  final bool notDownloaded;
  final bool request; // titre absent de la biblio → ⊕ DEMANDER
  final int topRank; // TOP n (hors rangée Top 10)
  final String? remaining; // « Reste 42 min » (grille)
  final bool? showTitle; // null = auto (grille / tactile oui, TV non)
  final bool autofocus;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;

  const PosterCard({
    super.key,
    required this.imageUrl,
    required this.title,
    required this.width,
    required this.onTap,
    this.subtitle,
    this.progress = 0,
    this.rating = 0,
    this.expand = false,
    this.onLongPress,
    this.watched = false,
    this.isNew = false,
    this.quality = '',
    this.newEpisodes = 0,
    this.newEpisodeLabel,
    this.unavailable = false,
    this.notDownloaded = false,
    this.request = false,
    this.topRank = 0,
    this.remaining,
    this.showTitle,
    this.autofocus = false,
    this.focusNode,
    this.onFocusChange,
    this.cinematic = false,
    this.titleArt,
    this.onPlay,
    this.playLabel = 'Regarder',
  });

  /// Titre visible sous l'affiche pour ce format ?
  static bool titledFor(CvFormat f, {bool grid = false, bool? showTitle}) =>
      showTitle ?? (grid || !f.isTv);

  /// Hauteur totale d'une carte de RANGÉE (affiche + titre éventuel).
  static double rowExtent(BuildContext context, double width, {bool? showTitle, bool cinematic = false}) {
    if (cinematic) return width * 1.5;
    final CvFormat f = CvTokens.of(context).format;
    final double art = width * 1.5;
    if (!titledFor(f, showTitle: showTitle)) return art;
    return art + CvSpace.s2 + cvLineHeight(context, CvType.caption(f));
  }

  /// Hauteur d'une cellule de GRILLE (affiche + 2 lignes de titre + méta).
  static double gridExtent(BuildContext context, double width, {bool cinematic = false}) {
    if (cinematic) return width * 1.5;
    final CvFormat f = CvTokens.of(context).format;
    return width * 1.5 +
        CvSpace.s2 +
        2 * cvLineHeight(context, CvType.bodySm(f)) +
        cvLineHeight(context, CvType.caption(f)) +
        CvSpace.s1;
  }

  bool get _showProgress {
    final double p = progress.isNaN ? 0 : progress;
    return p > 0.02 && p < 0.92;
  }

  String get _semantics {
    final parts = <String>[title];
    if (subtitle != null && subtitle!.isNotEmpty) parts.add(subtitle!);
    if (unavailable) parts.add(tr('indisponible'));
    if (notDownloaded) parts.add(tr('non téléchargé'));
    if (isNew) parts.add(tr('nouveau'));
    if (watched) parts.add(tr('vu'));
    if (_showProgress) parts.add(remaining ?? tr('en cours'));
    return parts.join(', ');
  }

  Widget? _badgeA() {
    if (unavailable) return const CvBadge(kind: CvBadgeKind.unavailable, onImage: true);
    if (notDownloaded) return const CvBadge(kind: CvBadgeKind.notDownloaded, onImage: true);
    if (isNew) return const CvBadge(kind: CvBadgeKind.newBadge, onImage: true);
    if (newEpisodes > 0 || newEpisodeLabel != null) {
      return CvBadge(
          kind: CvBadgeKind.newEpisode,
          label: newEpisodeLabel ?? (newEpisodes > 1 ? tr('+{n} ép.', {'n': newEpisodes}) : tr('Nouvel ép.')),
          onImage: true);
    }
    if (request) return const CvBadge(kind: CvBadgeKind.request, onImage: true);
    if (topRank > 0) return CvBadge(kind: CvBadgeKind.top, label: 'Top $topRank', onImage: true);
    return null;
  }

  String? get _tech {
    final q = quality.toUpperCase();
    if (q == '4K' || q == '2160P') return '4K';
    if (q.contains('HDR') || q == 'DV') return q;
    return null;
  }

  Widget _art(BuildContext context, CvFormat f, double r, bool focused) {
    final double inset = f.isTv ? CvSpace.s2 : CvSpace.s1 + 2;
    final Widget? a = _badgeA();
    final String? tech = focused ? _tech : null;
    final bool prog = _showProgress;
    Widget img = CvNetworkArt(url: imageUrl, title: title, logicalWidth: width, maxCap: 800);
    if (unavailable || notDownloaded) img = ColorFiltered(colorFilter: _unavailableFilter, child: img);
    return ClipRRect(
      borderRadius: BorderRadius.circular(r),
      child: Stack(fit: StackFit.expand, children: [
        const ColoredBox(color: CvColors.surface2),
        img,
        // Affiche nette ; titre et lecture seulement quand l'image manque.
        if (cinematic && imageUrl.isEmpty) ...[
          const DecoratedBox(decoration: BoxDecoration(gradient: CvCinema.posterVeil)),
          Positioned(left: CvSpace.s3, right: CvSpace.s3, bottom: prog ? CvSpace.s5 : CvSpace.s3,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              titleArt ?? Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: CvType.title(f).copyWith(shadows: const [Shadow(color: CvColors.bg, blurRadius: 12)])),
              const SizedBox(height: CvSpace.s1),
              Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s1, children: [
                if (subtitle?.isNotEmpty == true) Text(subtitle!, style: CvType.caption(f).copyWith(color: CvColors.text2)),
                if (rating > 0) Text(cvRatingLabel(rating), style: CvType.caption(f).copyWith(color: CvColors.gold)),
              ]),
              // TV : un seul arrêt par carte (OK = fiche, touche Lecture = lire) ; un
              // bouton intérieur doublait chaque rangée au D-pad (↑ tombait dedans).
              if (!f.isTv) ...[
                const SizedBox(height: CvSpace.s2),
                CvButton.play(label: tr(playLabel), size: CvButtonSize.md,
                    onPressed: unavailable || notDownloaded ? null : onPlay,
                    semanticLabel: '${tr(playLabel)} $title'),
              ],
            ])),
        ],
        _InnerOutline(radius: r),
        if (a != null)
          Positioned(
            top: inset,
            left: inset,
            right: tech != null ? null : inset,
            child: Align(alignment: Alignment.topLeft, child: a),
          ),
        if (tech != null)
          Positioned(top: inset, right: inset, child: CvBadge(kind: CvBadgeKind.tech, label: tech, onImage: true)),
        if (watched)
          Positioned(
            right: inset,
            top: cinematic ? inset + (tech != null ? CvSpace.s8 : 0) : null,
            bottom: cinematic ? null : prog ? inset + CvSizes.progressHeight + CvSpace.s1 : inset,
            child: const CvWatchedDisc(),
          ),
        if (prog)
          Positioned(
            left: inset,
            right: inset,
            bottom: inset,
            child: CvProgressBar(value: progress, onImage: true),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final double r = CvRadius.card(f);
    final bool titled = !cinematic && titledFor(f, grid: expand, showTitle: showTitle);
    Widget art = CvFocusable(
      onTap: onTap,
      onLongPress: onLongPress,
      autofocus: autofocus,
      focusNode: focusNode,
      onFocusChange: onFocusChange,
      radius: r,
      semanticLabel: _semantics,
      builder: (ctx, focused) => _art(ctx, f, r, focused),
    );
    final VoidCallback? play = unavailable || notDownloaded ? null : onPlay;
    if (f.isTv && play != null) {
      art = Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, e) {
          final k = e.logicalKey;
          if (k != LogicalKeyboardKey.mediaPlay && k != LogicalKeyboardKey.mediaPlayPause) return KeyEventResult.ignored;
          if (e is KeyDownEvent) play();
          return KeyEventResult.handled;
        },
        child: art,
      );
    }
    final List<Widget> texts = <Widget>[];
    if (titled && expand) {
      texts
        ..add(const SizedBox(height: CvSpace.s2))
        ..add(Text(title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text1)));
      final String? meta = (remaining != null && _showProgress) ? remaining : subtitle;
      if (meta != null && meta.isNotEmpty) {
        final bool accent = meta == remaining;
        texts.add(Text(meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: CvType.caption(f).copyWith(
                color: accent ? CvColors.accent : CvColors.text3,
                fontFeatures: accent ? CvType.tabular : null)));
      }
    } else if (titled) {
      texts
        ..add(const SizedBox(height: CvSpace.s2))
        ..add(Text(title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: CvType.caption(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text2)));
    }
    return RepaintBoundary(
      child: SizedBox(
        width: expand ? null : width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (expand) AspectRatio(aspectRatio: 2 / 3, child: art) else SizedBox(width: width, height: width * 1.5, child: art),
            if (texts.isNotEmpty) ExcludeSemantics(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: texts,
            )),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// CARTE PAYSAGE 16:9 — LandscapeCard (§6.3)
// ═══════════════════════════════════════════════════════════════════════════

/// Carte 16:9 : image (still d'épisode ou backdrop), barre 4 dp collée au bord bas,
/// badge A (PROCHAIN ÉP., EN DIRECT…) ; dessous : titre (1 ligne) puis « S2 · É5 ·
/// Titre » + « Reste 18 min » en accent (temps RESTANT, jamais un pourcentage).
/// Focus : disque de lecture 48 (TV 56) au centre. Menu ⋯ : appui long / touche Menu,
/// et bouton ⋯ visible sur téléphone et tablette.
class LandscapeCard extends StatelessWidget {
  const LandscapeCard({
    super.key,
    required this.imageUrl,
    required this.title,
    required this.width,
    required this.onTap,
    this.subtitle,
    this.remaining,
    this.progress = 0,
    this.badge,
    this.badgeKind = CvBadgeKind.newEpisode,
    this.onLongPress,
    this.showMenuButton,
    this.fallbackIcon,
    this.unavailable = false,
    this.playOnFocus = true,
    this.autofocus = false,
    this.focusNode,
    this.onFocusChange,
    this.fallbackImageUrl,
  });

  final String imageUrl;
  final String title;
  final double width;
  final VoidCallback onTap;
  final String? subtitle;
  final String? remaining;
  final double progress;
  final String? badge;
  final CvBadgeKind badgeKind;
  final VoidCallback? onLongPress;
  final bool? showMenuButton;
  final IconData? fallbackIcon;
  /// Image montrée pendant le chargement de [imageUrl] et si elle échoue (carte
  /// « Reprendre » : backdrop sous la frame de reprise, contrat F1).
  final String? fallbackImageUrl;
  final bool unavailable;
  final bool playOnFocus;
  final bool autofocus;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;

  /// Hauteur totale (image + 2 lignes de texte).
  static double extent(BuildContext context, double width) {
    final CvFormat f = CvTokens.of(context).format;
    return width * 9 / 16 +
        CvSpace.s2 +
        math.max(cvLineHeight(context, CvType.title(f)), f.isTv ? 0 : CvSpace.s6) +
        CvSpace.s1 / 2 +
        cvLineHeight(context, CvType.caption(f));
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final double r = CvRadius.card(f);
    final double inset = f.isTv ? CvSpace.s2 : CvSpace.s1 + 2;
    final double p = progress.isNaN ? 0 : progress.clamp(0.0, 1.0);
    final bool menu = (showMenuButton ?? !f.isTv) && onLongPress != null;
    final double disc = f.isTv ? CvSizes.iconButton(f) : CvSizes.iconButton(f, CvButtonSize.lg);
    final String sem = [
      title,
      if (subtitle != null && subtitle!.isNotEmpty) subtitle!,
      if (remaining != null && remaining!.isNotEmpty) remaining!,
      if (badge != null) badge!,
    ].join(', ');

    final Widget art = CvFocusable(
      onTap: onTap,
      onLongPress: onLongPress,
      autofocus: autofocus,
      focusNode: focusNode,
      onFocusChange: onFocusChange,
      radius: r,
      semanticLabel: sem,
      builder: (ctx, focused) {
        Widget img = CvNetworkArt(
            url: imageUrl,
            title: title,
            logicalWidth: width,
            maxCap: 1100,
            fallbackIcon: fallbackIcon,
            fallbackUrl: fallbackImageUrl);
        if (unavailable) img = ColorFiltered(colorFilter: _unavailableFilter, child: img);
        return ClipRRect(
          borderRadius: BorderRadius.circular(r),
          child: Stack(fit: StackFit.expand, children: [
            const ColoredBox(color: CvColors.surface2),
            img,
            _InnerOutline(radius: r),
            if (unavailable)
              Positioned(top: inset, left: inset, child: const CvBadge(kind: CvBadgeKind.unavailable, onImage: true))
            else if (badge != null)
              Positioned(top: inset, left: inset, child: CvBadge(kind: badgeKind, label: badge, onImage: true)),
            if (focused && playOnFocus)
              Center(
                child: Container(
                  width: disc,
                  height: disc,
                  decoration: BoxDecoration(
                    color: CvColors.bg.withValues(alpha: 0.55),
                    shape: BoxShape.circle,
                    border: Border.all(color: CvColors.focusRing, width: 2),
                  ),
                  child: Icon(Icons.play_arrow_rounded, color: CvColors.text1, size: disc * 0.55),
                ),
              ),
            if (p > 0.0)
              Positioned(left: 0, right: 0, bottom: 0, child: CvProgressBar(value: p, onImage: true)),
          ]),
        );
      },
    );

    return RepaintBoundary(
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(width: width, height: width * 9 / 16, child: art),
            const SizedBox(height: CvSpace.s2),
            Row(children: [
              Expanded(
                child: ExcludeSemantics(
                  child: Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: CvType.title(f)),
                ),
              ),
              if (menu)
                CvFocusable(
                  onTap: onLongPress,
                  radius: CvRadius.pill,
                  focusScale: CvFocusStyle.controlScaleFor(context),
                  semanticLabel: tr('Plus d’options : {title}', {'title': title}),
                  child: const SizedBox(
                    width: CvSpace.s8,
                    height: CvSpace.s6,
                    child: Icon(Icons.more_horiz_rounded, size: CvSizes.iconMd, color: CvColors.text2),
                  ),
                ),
            ]),
            const SizedBox(height: CvSpace.s1 / 2),
            ExcludeSemantics(
              child: Row(children: [
                Expanded(
                  child: Text(subtitle ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: CvType.caption(f).copyWith(color: CvColors.text2)),
                ),
                if (remaining != null && remaining!.isNotEmpty) ...[
                  const SizedBox(width: CvSpace.s2),
                  Text(remaining!,
                      maxLines: 1,
                      style: CvType.caption(f).copyWith(
                          color: CvColors.accent, fontWeight: FontWeight.w600, fontFeatures: CvType.tabular)),
                ],
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// TOP 10 — TopTenCard (§6.2)
// ═══════════════════════════════════════════════════════════════════════════

/// Cellule Top 10 (largeur = affiche × 1,5) : chiffre `numeral` haut de toute l'affiche,
/// en CONTOUR dégradé or (gold-hi → gold) sur remplissage bg, derrière l'affiche collée à
/// droite qui en recouvre 12 %. Pas de médailles. L'anneau de focus entoure l'affiche seule.
class TopTenCard extends StatelessWidget {
  final int rank;
  final String imageUrl;
  final double posterWidth;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final String title;
  final bool watched;
  final double progress;
  final bool autofocus;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;

  const TopTenCard({
    super.key,
    required this.rank,
    required this.imageUrl,
    required this.posterWidth,
    required this.onTap,
    this.onLongPress,
    this.title = '',
    this.watched = false,
    this.progress = 0,
    this.autofocus = false,
    this.focusNode,
    this.onFocusChange,
  });

  /// Largeur de la cellule pour une affiche de [posterWidth].
  static double cellWidth(double posterWidth) => CvSizes.top10Width(posterWidth);

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final double r = CvRadius.card(f);
    final double pw = posterWidth;
    final double h = pw * 1.5;
    final double cell = cellWidth(pw);
    // Colonne du chiffre : l'espace libre à gauche de l'affiche + 15 % de l'affiche
    // qui passe DESSUS (le chiffre est derrière) — assez large pour un chiffre haut.
    final double numW = (cell - pw) + pw * 0.15;
    final double g = CvFocusStyle.ringGap + CvFocusStyle.ringWidth;
    final double inset = f.isTv ? CvSpace.s2 : CvSpace.s1 + 2;
    final bool prog = progress > 0.02 && progress < 0.92;
    return RepaintBoundary(
      child: CvFocusable(
        onTap: onTap,
        onLongPress: onLongPress,
        autofocus: autofocus,
        focusNode: focusNode,
        onFocusChange: onFocusChange,
        showRing: false,
        radius: r,
        semanticLabel: title.isEmpty
            ? tr('Numéro {rank}', {'rank': rank})
            : '${tr('Numéro {rank}', {'rank': rank})}, $title${watched ? ', ${tr('vu')}' : ''}',
        builder: (context, focused) => SizedBox(
          width: cell,
          height: h,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: numW,
              child: CustomPaint(
                painter: _NumeralPainter(
                  text: '$rank',
                  style: CvType.numeral(f),
                  strokeWidth: f.isTv ? 4 : 3,
                ),
              ),
            ),
            Positioned(
              right: 0,
              top: 0,
              width: pw,
              height: h,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(r),
                child: Stack(fit: StackFit.expand, children: [
                  const ColoredBox(color: CvColors.surface2),
                  CvNetworkArt(url: imageUrl, title: title, logicalWidth: pw, maxCap: 800),
                  _InnerOutline(radius: r),
                  if (watched)
                    Positioned(
                      right: inset,
                      bottom: prog ? inset + CvSizes.progressHeight + CvSpace.s1 : inset,
                      child: const CvWatchedDisc(),
                    ),
                  if (prog)
                    Positioned(
                        left: inset, right: inset, bottom: inset, child: CvProgressBar(value: progress, onImage: true)),
                ]),
              ),
            ),
            // Repère de focus (écart sombre + anneau blanc) autour de l'AFFICHE seule.
            Positioned(
              right: -g,
              top: -g,
              width: pw + 2 * g,
              height: h + 2 * g,
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: CvMotion.of(context, CvFocusStyle.duration),
                  curve: CvFocusStyle.curve,
                  decoration: CvFocusStyle.ring(radius: r + g, active: focused),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Chiffre du Top 10 : taille calculée pour remplir la hauteur (et la largeur pour
/// « 10 »), aligné en bas à droite ; remplissage bg puis contour en dégradé or.
class _NumeralPainter extends CustomPainter {
  _NumeralPainter({required this.text, required this.style, required this.strokeWidth});

  final String text;
  final TextStyle style;
  final double strokeWidth;

  // Hauteur des capitales / chiffres d'Inter ≈ 0,727 em.
  static const double _capRatio = 0.727;
  // Condensation horizontale maximale des chiffres trop larges (« 10 »).
  static const double _minSqueeze = 0.62;

  TextStyle _at(double fs, {Color? color, Paint? foreground}) => TextStyle(
        fontFamily: style.fontFamily,
        fontFamilyFallback: style.fontFamilyFallback,
        fontWeight: style.fontWeight,
        fontSize: fs,
        height: 1,
        letterSpacing: fs * -0.04,
        color: color,
        foreground: foreground,
      );

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    const double base = 100;
    final TextPainter probe = TextPainter(
      text: TextSpan(text: text, style: _at(base, color: CvColors.bg)),
      textDirection: TextDirection.ltr,
    )..layout();
    final double probeW = probe.width;
    probe.dispose();
    // Taille visée : chiffres HAUTS DE TOUTE L'AFFICHE. S'ils sont trop larges pour la
    // colonne, on les CONDENSE horizontalement (jusqu'à 62 %, façon affiche de cinéma)
    // avant de réduire le corps : un « 1 » reste aussi haut que l'affiche.
    double fs = (size.height * 0.98) / _capRatio;
    final double avail = size.width - strokeWidth;
    double squeeze = avail / (probeW * fs / base);
    if (squeeze < _minSqueeze) {
      squeeze = _minSqueeze;
      fs = avail / (probeW / base * _minSqueeze);
    }
    if (squeeze > 1) squeeze = 1;
    final TextPainter fill = TextPainter(
      text: TextSpan(text: text, style: _at(fs, color: CvColors.bg)),
      textDirection: TextDirection.ltr,
    )..layout();
    final double baseline = fill.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    final double capH = fs * _capRatio;
    final Rect glyphs = Rect.fromLTWH(0, baseline - capH, fill.width, capH);
    final Paint stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth / squeeze // trait constant après la condensation
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true
      ..shader = CvGradients.top10.createShader(glyphs);
    final TextPainter outline = TextPainter(
      text: TextSpan(text: text, style: _at(fs, foreground: stroke)),
      textDirection: TextDirection.ltr,
    )..layout();
    canvas.save();
    // Aligné en bas à droite de la colonne (l'affiche en recouvre le bord droit).
    canvas.translate(size.width - fill.width * squeeze, size.height - baseline);
    canvas.scale(squeeze, 1);
    fill.paint(canvas, Offset.zero);
    outline.paint(canvas, Offset.zero);
    canvas.restore();
    fill.dispose();
    outline.dispose();
  }

  @override
  bool shouldRepaint(_NumeralPainter old) =>
      old.text != text || old.strokeWidth != strokeWidth || old.style != style;
}

// ═══════════════════════════════════════════════════════════════════════════
// RANGÉE — CvRowHeader, CvSeeAllCard, CvRow (§6.7)
// ═══════════════════════════════════════════════════════════════════════════

/// Titre de rangée : `title-lg` + compteur facultatif + « Tout voir › » (tactile,
/// tablette). Sur TV, « Tout voir » devient la dernière carte ([CvSeeAllCard]).
/// Aucune icône ni emoji devant le titre.
class CvRowHeader extends StatelessWidget {
  const CvRowHeader({super.key, required this.title, this.count, this.onSeeAll, this.gutter});

  final String title;
  final String? count;
  final VoidCallback? onSeeAll;
  final double? gutter;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final double g = gutter ?? CvCardMetrics.of(context).gutter;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: g),
      child: Row(children: [
        // Expanded (et pas Flexible + Spacer, qui se partageraient la place) : le titre
        // prend toute la largeur libre et « Tout voir » reste collé à droite.
        Expanded(
          child: Row(children: [
            Flexible(
              child: Semantics(
                header: true,
                child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
              ),
            ),
            if (count != null && count!.isNotEmpty) ...[
              const SizedBox(width: CvSpace.s2),
              Text(count!, style: CvType.caption(f).copyWith(color: CvColors.text3)),
            ],
          ]),
        ),
        if (onSeeAll != null && !f.isTv)
          CvFocusable(
            onTap: onSeeAll,
            radius: CvRadius.md,
            focusScale: CvFocusStyle.controlScaleFor(context),
            semanticLabel: tr('Tout voir : {title}', {'title': title}),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: CvSpace.s1, vertical: CvSpace.s2),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(tr('Tout voir'), style: CvType.label(f).copyWith(color: CvColors.text2)),
                const Icon(Icons.chevron_right_rounded, size: CvSizes.iconMd, color: CvColors.text2),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// Dernière carte d'une rangée sur TV : « Voir les 124 titres » + flèche.
class CvSeeAllCard extends StatelessWidget {
  const CvSeeAllCard({super.key, required this.width, required this.height, required this.label, required this.onTap});

  final double width;
  final double height;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final double r = CvRadius.card(f);
    return SizedBox(
      width: width,
      height: height,
      child: CvFocusable(
        onTap: onTap,
        radius: r,
        semanticLabel: label,
        builder: (context, focused) => Container(
          decoration: BoxDecoration(
            color: focused ? CvColors.surface3 : CvColors.surface2,
            borderRadius: BorderRadius.circular(r),
            border: Border.all(color: CvColors.stroke1),
          ),
          padding: const EdgeInsets.all(CvSpace.s3),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.arrow_forward_rounded, size: CvSizes.iconXl - 4, color: CvColors.text1),
            const SizedBox(height: CvSpace.s2),
            Text(label,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: CvType.title(f)),
          ]),
        ),
      ),
    );
  }
}

/// Aimantation au doigt : la rangée s'arrête toujours avec une carte sur la gouttière
/// (équivalent de `scroll-snap-type: x mandatory`). Le lancer garde son élan (friction)
/// puis se cale sur la carte la plus proche.
class CvSnapPhysics extends ScrollPhysics {
  const CvSnapPhysics({required this.extent, super.parent});

  final double extent;

  @override
  CvSnapPhysics applyTo(ScrollPhysics? ancestor) => CvSnapPhysics(extent: extent, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if (extent <= 0 ||
        (velocity <= 0.0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0.0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    final Tolerance tol = toleranceFor(position);
    final double projected = velocity.abs() < tol.velocity
        ? position.pixels
        : FrictionSimulation(0.135, position.pixels, velocity).finalX;
    final double target =
        ((projected / extent).roundToDouble() * extent).clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((target - position.pixels).abs() < tol.distance) return null;
    return ScrollSpringSimulation(spring, position.pixels, target, velocity, tolerance: tol);
  }
}

/// Entrée des 3 premières rangées (`cv-rise-in`) : opacité + translateY 12 → 0 en 300 ms,
/// une seule fois, décalage 40 ms plafonné à 200 ms. Rien en mouvement réduit.
class CvRiseIn extends StatefulWidget {
  const CvRiseIn({super.key, required this.child, this.index = 0, this.enabled = true});

  final Widget child;
  final int index;
  final bool enabled;

  @override
  State<CvRiseIn> createState() => _CvRiseInState();
}

class _CvRiseInState extends State<CvRiseIn> with SingleTickerProviderStateMixin {
  AnimationController? _c;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_c == null && widget.enabled && !CvMotion.reduced(context)) {
      final c = AnimationController(vsync: this, duration: CvMotion.slow);
      _c = c;
      final int delay = math.min(widget.index * 40, 200);
      Future<void>.delayed(Duration(milliseconds: delay), () {
        if (mounted) c.forward();
      });
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null) return widget.child;
    return AnimatedBuilder(
      animation: c,
      child: widget.child,
      builder: (context, child) {
        if (c.isCompleted) return child!;
        final double t = CvMotion.standard.transform(c.value);
        return Opacity(
          opacity: t,
          child: Transform.translate(offset: Offset(0, CvSpace.s3 * (1 - t)), child: child),
        );
      },
    );
  }
}

/// Rangée plein cadre (§6.7) : titre + piste horizontale qui démarre sur la gouttière et
/// laisse voir 30 % de la carte suivante. `ListView.builder` (paresseux), `itemExtent`
/// fixe, `Clip.none` + réserve verticale pour le zoom du focus, `PageStorageKey`
/// (mémoire de position), `FocusTraversalGroup`. Au D-pad, la carte focalisée est TENUE
/// À LA GOUTTIÈRE (défilement 250 ms) et la rangée remonte à [verticalAlignment] de
/// l'écran (titre visible). Sur TV, [onSeeAll] devient une dernière carte « Voir les N ».
class CvRow extends StatefulWidget {
  const CvRow({
    super.key,
    required this.title,
    required this.itemCount,
    required this.itemBuilder,
    required this.itemWidth,
    required this.itemHeight,
    this.count,
    this.onSeeAll,
    this.seeAllLabel,
    this.seeAllHeight,
    this.storageKey,
    this.index = 99,
    this.onItemFocus,
    this.verticalAlignment = 0.15,
    this.metrics,
  });

  final String title;
  final String? count;
  final VoidCallback? onSeeAll;
  /// Libellé de la carte TV (« Voir les 124 titres »).
  final String? seeAllLabel;
  /// Hauteur de la carte TV « Voir tout » (défaut : [itemHeight]).
  final double? seeAllHeight;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double itemWidth;
  final double itemHeight;
  final String? storageKey;
  /// Rang de la rangée dans la page (les 3 premières s'animent à l'entrée).
  final int index;
  final ValueChanged<int>? onItemFocus;
  final double verticalAlignment;
  final CvCardMetrics? metrics;

  @override
  State<CvRow> createState() => _CvRowState();
}

class _CvRowState extends State<CvRow> {
  final ScrollController _ctrl = ScrollController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  int _focused = -1;

  // D-pad (§7.4) : en butée à droite, → ne fait RIEN (pas de saut vers une autre
  // rangée, ni de bouclage).
  KeyEventResult _onKey(FocusNode node, KeyEvent e, int count) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.arrowRight && _focused >= count - 1) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onItemFocus(int i, double extent) {
    _focused = i;
    widget.onItemFocus?.call(i);
    if (!cvKeyboardMode()) return;
    final Duration d = CvMotion.of(context, CvMotion.focusFollow);
    // Carte TENUE À LA GOUTTIÈRE : l'élément i commence à gouttière + i × pas dans le
    // contenu défilé → décalage i × pas (borné) = carte collée à la gouttière.
    if (_ctrl.hasClients) {
      final ScrollPosition pos = _ctrl.position;
      final double target = (i * extent).clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if ((pos.pixels - target).abs() > 0.5) {
        if (d == Duration.zero) {
          _ctrl.jumpTo(target);
        } else {
          _ctrl.animateTo(target, duration: d, curve: CvMotion.inOut);
        }
      }
    }
    // Vertical : la rangée remonte sous le haut de l'écran (titre visible).
    Scrollable.ensureVisible(context,
        alignment: widget.verticalAlignment, duration: d, curve: CvMotion.inOut);
  }

  @override
  Widget build(BuildContext context) {
    final CvCardMetrics m = widget.metrics ?? CvCardMetrics.of(context);
    final CvFormat f = m.format;
    final bool tvMore = f.isTv && widget.onSeeAll != null;
    final int n = widget.itemCount + (tvMore ? 1 : 0);
    final double extent = widget.itemWidth + m.gap;
    final double top = math.max(0, CvSpace.rowGap(f) - m.trackPadY);
    return CvRiseIn(
      index: widget.index,
      enabled: widget.index < 3,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(height: top),
          CvRowHeader(
            title: widget.title,
            count: widget.count,
            onSeeAll: widget.onSeeAll,
            gutter: m.gutter,
          ),
          SizedBox(
            height: widget.itemHeight + 2 * m.trackPadY,
            child: FocusTraversalGroup(
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (node, e) => _onKey(node, e, n),
                child: ListView.builder(
                key: widget.storageKey == null ? null : PageStorageKey<String>('row:${widget.storageKey}'),
                controller: _ctrl,
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                physics: CvSnapPhysics(extent: extent),
                padding: EdgeInsets.symmetric(horizontal: m.gutter, vertical: m.trackPadY),
                itemExtent: extent,
                itemCount: n,
                itemBuilder: (ctx, i) {
                  final bool more = tvMore && i == widget.itemCount;
                  final Widget child = more
                      ? CvSeeAllCard(
                          width: widget.itemWidth,
                          height: widget.seeAllHeight ?? widget.itemHeight,
                          label: widget.seeAllLabel ?? tr('Voir tout'),
                          onTap: widget.onSeeAll!,
                        )
                      : widget.itemBuilder(ctx, i);
                  return Padding(
                    padding: EdgeInsets.only(right: m.gap),
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Focus(
                        canRequestFocus: false,
                        skipTraversal: true,
                        onFocusChange: (has) {
                          if (has) _onItemFocus(i, extent);
                        },
                        child: child,
                      ),
                    ),
                  );
                },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// EN-TÊTE DE PAGE ÉPINGLÉ (Ma liste, Déjà vu…)
// ═══════════════════════════════════════════════════════════════════════════

/// En-tête de page épinglé et OPAQUE (§6.18) : ← retour, titre `headline`, compteur
/// `body-sm` text-3, actions à droite, puis une ligne facultative ([bottom], ex. une
/// sélection unique). Fond `bg`, puis `surface-overlay` + filet quand le contenu passe
/// dessous. Aucun flou.
class CvPageHeaderDelegate extends SliverPersistentHeaderDelegate {
  CvPageHeaderDelegate({
    required this.title,
    required this.topPad,
    required this.format,
    required this.gutter,
    this.count,
    this.actions = const <Widget>[],
    this.bottom,
    this.showBack = true,
  });

  final String title;
  final double topPad;
  final CvFormat format;
  final double gutter;
  final String? count;
  final List<Widget> actions;
  final Widget? bottom;
  final bool showBack;

  double get _top => format.isTv ? CvSpace.tvSafe.top : topPad;
  double get _bar => format.isTv ? CvSpace.s16 + CvSpace.s2 : CvSizes.topBarHeight(format);
  double get _bottomH => bottom == null ? 0 : CvSizes.chipHeight(format) + 2 * (CvSpace.s2 + CvSpace.s1);

  @override
  double get maxExtent => _top + _bar + _bottomH;
  @override
  double get minExtent => maxExtent;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final CvFormat f = format;
    final bool under = overlapsContent || shrinkOffset > 0;
    return AnimatedContainer(
      duration: CvMotion.of(context, CvMotion.base),
      // Filet en AVANT-PLAN : une bordure de décoration ajouterait 1 dp de hauteur
      // (débordement de l'en-tête à hauteur fixe).
      decoration: BoxDecoration(color: under ? CvColors.surfaceOverlay : CvColors.bg),
      foregroundDecoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: under ? CvColors.stroke1 : CvColors.bg)),
      ),
      padding: EdgeInsets.only(top: _top),
      child: Column(children: [
        SizedBox(
          height: _bar,
          child: Row(children: [
            SizedBox(width: showBack ? CvSpace.s1 : gutter),
            if (showBack) ...[
              CvIconButton(
                icon: Icons.arrow_back_rounded,
                tooltip: tr('Retour'),
                round: false,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: CvSpace.s1),
            ],
            Expanded(
              child: Row(children: [
                Flexible(
                  child: Semantics(
                    header: true,
                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
                  ),
                ),
                if (count != null && count!.isNotEmpty) ...[
                  const SizedBox(width: CvSpace.s3),
                  Padding(
                    padding: const EdgeInsets.only(top: CvSpace.s2),
                    child: Text(count!,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.bodySm(f).copyWith(color: CvColors.text3)),
                  ),
                ],
              ]),
            ),
            ...actions,
            SizedBox(width: math.max(CvSpace.s1, gutter - CvSpace.s3)),
          ]),
        ),
        if (bottom != null)
          SizedBox(
            height: _bottomH,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Padding(padding: EdgeInsets.symmetric(horizontal: gutter), child: bottom),
            ),
          ),
      ]),
    );
  }

  @override
  bool shouldRebuild(CvPageHeaderDelegate old) => true;
}

// ═══════════════════════════════════════════════════════════════════════════
// SQUELETTES DE CHARGEMENT (billboard + rangées)
// ═══════════════════════════════════════════════════════════════════════════

/// Squelette d'une rangée : barre de titre 160 × 20 + cols + 1 affiches.
class CvRowSkeleton extends StatelessWidget {
  const CvRowSkeleton({super.key, this.landscape = false});
  final bool landscape;

  @override
  Widget build(BuildContext context) {
    final CvCardMetrics m = CvCardMetrics.of(context);
    final double w = landscape ? m.landscape : m.poster;
    final double h = landscape ? m.landscapeHeight : m.posterHeight;
    return Padding(
      padding: EdgeInsets.only(top: CvSpace.rowGap(m.format)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: m.gutter),
          child: const CvSkeleton.line(width: 160, height: CvSpace.s5),
        ),
        SizedBox(height: m.trackPadY),
        SizedBox(
          height: h,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: m.gutter),
            itemCount: m.cols + 1,
            separatorBuilder: (_, __) => SizedBox(width: m.gap),
            itemBuilder: (_, __) => CvSkeleton(width: w, height: h, radius: m.radius),
          ),
        ),
      ]),
    );
  }
}

/// Squelette du billboard : bloc surface-1, kicker 80 × 10, titre 60 % × 48, 2 lignes,
/// 2 boutons 148 × 52.
class CvBillboardSkeleton extends StatelessWidget {
  const CvBillboardSkeleton({super.key, required this.height});
  final double height;

  @override
  Widget build(BuildContext context) {
    final CvCardMetrics m = CvCardMetrics.of(context);
    final bool phone = m.format.isPhone;
    final double w = m.width - 2 * m.gutter;
    return Container(
      height: height,
      color: CvColors.surface1,
      padding: EdgeInsets.fromLTRB(m.gutter, 0, m.gutter, CvSpace.s10),
      alignment: phone ? Alignment.bottomCenter : Alignment.bottomLeft,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: phone ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          const CvSkeleton.line(width: 80, height: 10),
          const SizedBox(height: CvSpace.s3),
          CvSkeleton(width: w * 0.6, height: CvSpace.s12, radius: CvRadius.xs),
          const SizedBox(height: CvSpace.s3),
          CvSkeleton.line(width: w * 0.5),
          const SizedBox(height: CvSpace.s2),
          CvSkeleton.line(width: w * 0.4),
          const SizedBox(height: CvSpace.s5),
          Row(mainAxisSize: MainAxisSize.min, children: [
            CvSkeleton(
                width: CvSizes.playMinWidth,
                height: CvSizes.buttonHeight(m.format, CvButtonSize.lg),
                radius: CvRadius.md),
            const SizedBox(width: CvSpace.s3),
            CvSkeleton(
                width: CvSizes.playMinWidth,
                height: CvSizes.buttonHeight(m.format, CvButtonSize.lg),
                radius: CvRadius.md),
          ]),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// BILLBOARD — CvBillboard (§6.9)
// ═══════════════════════════════════════════════════════════════════════════

/// Synopsis du billboard : la liste « légère » du catalogue le coupe au caractère près
/// (« …elles o »). Texte coupé = on revient au dernier mot entier et on ajoute « … ».
String _cutOverview(String s) {
  final String t = s.trim();
  if (t.isEmpty || '.!?…»")'.contains(t[t.length - 1])) return t;
  final int i = t.lastIndexOf(' ');
  final String head = i > 40 ? t.substring(0, i) : t;
  return '${head.replaceAll(RegExp(r'[\s,;:–—-]+$'), '')}…';
}

/// Une diapo du billboard (ou la carte focalisée sur TV).
@immutable
class CvBillboardItem {
  const CvBillboardItem({
    required this.id,
    required this.title,
    this.titleArt,
    this.kicker = '',
    this.posterUrl = '',
    this.backdropUrl = '',
    this.meta = '',
    this.rating = 0,
    this.tech = const <String>[],
    this.overview = '',
    this.playLabel = 'Lecture',
    this.playIcon = Icons.play_arrow_rounded,
    this.onPlay,
    this.disabledReason,
    this.onInfo,
    this.inList,
    this.onToggleList,
  });

  final String id;
  final String title;
  final Widget? titleArt;
  /// Kicker éditorial or (« À la une · Film », « Nouveauté ») — mis en capitales ici.
  final String kicker;
  /// Téléphone : affiche portrait w780. Tablette / TV : backdrop w1280.
  final String posterUrl;
  final String backdropUrl;
  /// « 2017 · 2 h 44 » (la note est à part : [rating]).
  final String meta;
  /// Note TMDB : étoile OR + valeur (pas de pastille), 0 = masquée.
  final double rating;
  /// Badges techniques (4K, HDR…).
  final List<String> tech;
  final String overview;
  final String playLabel;
  final IconData playIcon;
  final VoidCallback? onPlay;
  final String? disabledReason;
  final VoidCallback? onInfo;
  final bool? inList;
  final VoidCallback? onToggleList;
}

/// Billboard d'accueil (et de catalogue). Plein cadre, sans marge ni rayon ; passe sous
/// la barre du haut. Rotation toutes les 8 s (barre de pagination remplie linéairement),
/// en pause si le focus est dedans, si un doigt est posé, si [active] est faux (défilé
/// hors écran), si la page est recouverte (TickerMode), en mouvement réduit, ou sur TV
/// quand le focus est dans les rangées. Glisser ←/→ au doigt change de diapo ; sur TV
/// les flèches ne changent JAMAIS de diapo (elles passent d'un bouton à l'autre).
/// TV : [reduced] = hauteur réduite et contenu de [focusItem] (carte focalisée).
class CvBillboard extends StatefulWidget {
  const CvBillboard({
    super.key,
    required this.items,
    required this.height,
    this.active,
    this.focusItem,
    this.reduced = false,
    this.autofocusPlay = false,
    this.playFocusNode,
    this.onFocusInside,
    this.topRight,
  });

  final List<CvBillboardItem> items;
  final double height;
  final ValueListenable<bool>? active;
  final ValueListenable<CvBillboardItem?>? focusItem;
  final bool reduced;
  final bool autofocusPlay;
  final FocusNode? playFocusNode;
  final ValueChanged<bool>? onFocusInside;
  /// Raccourcis posés en haut à droite (TV : pas de barre du haut).
  final Widget? topRight;

  @override
  State<CvBillboard> createState() => _CvBillboardState();
}

class _CvBillboardState extends State<CvBillboard> with SingleTickerProviderStateMixin {
  late final AnimationController _cycle = AnimationController(vsync: this, duration: CvMotion.billboard)
    ..addStatusListener(_onCycle);
  int _index = 0;
  bool _focusInside = false;
  bool _pointerDown = false;

  @override
  void initState() {
    super.initState();
    widget.active?.addListener(_sync);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  @override
  void didUpdateWidget(covariant CvBillboard old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) {
      old.active?.removeListener(_sync);
      widget.active?.addListener(_sync);
    }
    if (_index >= widget.items.length) _index = 0;
    _sync();
  }

  @override
  void dispose() {
    widget.active?.removeListener(_sync);
    _cycle.dispose();
    super.dispose();
  }

  bool get _shouldRun =>
      mounted &&
      widget.items.length > 1 &&
      !_focusInside &&
      !_pointerDown &&
      !widget.reduced &&
      (widget.active?.value ?? true) &&
      !CvMotion.reduced(context);

  void _sync() {
    if (!mounted) return;
    if (_shouldRun) {
      if (!_cycle.isAnimating) _cycle.forward();
    } else if (_cycle.isAnimating) {
      _cycle.stop();
    }
  }

  void _onCycle(AnimationStatus s) {
    if (s == AnimationStatus.completed) _go(1);
  }

  void _go(int delta) {
    final int n = widget.items.length;
    if (n < 2 || !mounted) return;
    setState(() => _index = (_index + delta) % n); // % de Dart : toujours ≥ 0
    _cycle.value = 0;
    _sync();
  }

  void _goTo(int i) {
    if (i == _index || !mounted) return;
    setState(() => _index = i);
    _cycle.value = 0;
    _sync();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final CvCardMetrics m = CvCardMetrics.of(context);
    final CvFormat f = m.format;
    final Widget body = widget.focusItem == null
        ? _frame(context, m, widget.items[_index.clamp(0, widget.items.length - 1)])
        : ValueListenableBuilder<CvBillboardItem?>(
            valueListenable: widget.focusItem!,
            builder: (context, fi, _) => _frame(
                context, m, (widget.reduced && fi != null) ? fi : widget.items[_index.clamp(0, widget.items.length - 1)]),
          );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (has) {
        _focusInside = has;
        widget.onFocusInside?.call(has);
        _sync();
      },
      child: Listener(
        onPointerDown: (_) {
          _pointerDown = true;
          _sync();
        },
        onPointerUp: (_) {
          _pointerDown = false;
          _sync();
        },
        onPointerCancel: (_) {
          _pointerDown = false;
          _sync();
        },
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragEnd: f.isTv || widget.items.length < 2
              ? null
              : (d) {
                  final double v = d.primaryVelocity ?? 0;
                  if (v < -CvSpace.s20 * 2) _go(1);
                  if (v > CvSpace.s20 * 2) _go(-1);
                },
          child: AnimatedContainer(
            duration: CvMotion.of(context, CvMotion.slow),
            curve: CvMotion.inOut,
            height: widget.height,
            child: ClipRect(child: body),
          ),
        ),
      ),
    );
  }

  Widget _frame(BuildContext context, CvCardMetrics m, CvBillboardItem item) {
    final CvFormat f = m.format;
    final bool phone = f.isPhone;
    final String url = phone
        ? (item.posterUrl.isNotEmpty ? item.posterUrl : item.backdropUrl)
        : (item.backdropUrl.isNotEmpty ? item.backdropUrl : item.posterUrl);
    final Size screen = MediaQuery.sizeOf(context);
    return Stack(fit: StackFit.expand, children: [
      const ColoredBox(color: CvColors.bg),
      // Couche image : fondu enchaîné de 450 ms entre deux diapos.
      AnimatedSwitcher(
        duration: CvMotion.of(context, CvMotion.hero),
        layoutBuilder: (cur, prev) => Stack(fit: StackFit.expand, children: [...prev, if (cur != null) cur]),
        child: KeyedSubtree(
          key: ValueKey<String>('img:$url'),
          child: CvNetworkArt(
            url: url,
            title: item.title,
            logicalWidth: screen.width,
            maxCap: phone ? 1000 : 1600,
            alignment: phone ? Alignment.topCenter : Alignment.centerRight,
          ),
        ),
      ),
      // Dégradés (bas partout ; gauche sur tablette et TV ; haut sous la barre du haut).
      const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroBottom)),
      // Téléphone : l'affiche porte souvent son propre titre en bas → voile plus haut
      // (45 % inférieurs) pour que le nôtre reste lisible.
      if (phone)
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: <Color>[CvColors.bg, CvColors.scrim, CvColors.bg.withValues(alpha: 0)],
              stops: const <double>[0, 0.30, 0.58],
            ),
          ),
        ),
      if (!phone) const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroLeft)),
      if (!f.isTv)
        const Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: CvSpace.s20 * 1.5,
            width: double.infinity,
            child: DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroTop)),
          ),
        ),
      if (phone) _phoneContent(context, m, item) else _wideContent(context, m, item),
      if (widget.topRight != null)
        Positioned(top: CvSpace.tvSafe.top, right: m.gutter, child: widget.topRight!),
    ]);
  }

  Widget _texts(BuildContext context, CvFormat f, CvBillboardItem item, {required bool center}) {
    final TextAlign align = center ? TextAlign.center : TextAlign.start;
    final bool tvReduced = f.isTv && widget.reduced;
    return AnimatedSwitcher(
      duration: CvMotion.of(context, CvMotion.base),
      layoutBuilder: (cur, prev) => Stack(
        alignment: center ? Alignment.bottomCenter : Alignment.bottomLeft,
        children: [...prev, if (cur != null) cur],
      ),
      child: Column(
        key: ValueKey<String>('txt:${item.id}'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          if (item.kicker.isNotEmpty) ...[
            Text(item.kicker.toUpperCase(),
                textAlign: align, style: CvType.overline(f).copyWith(color: CvColors.gold)),
            const SizedBox(height: CvSpace.s2),
          ],
          // TV : une seule ligne (la hauteur du billboard est comptée, 58 % / 36 %) ; un
          // titre trop long pour `display` passe en `headline` avant d'être tronqué.
          if (f.isTv && item.titleArt != null)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: tvReduced ? CvSpace.s10 : CvCinema.compactLogo),
              child: item.titleArt,
            )
          else LayoutBuilder(builder: (context, c) {
            TextStyle st = tvReduced ? CvType.headline(f) : CvType.display(f);
            if (f.isTv && !tvReduced && c.hasBoundedWidth) {
              final TextPainter tp = TextPainter(
                text: TextSpan(text: item.title, style: st),
                textDirection: TextDirection.ltr,
                textScaler: MediaQuery.textScalerOf(context),
                maxLines: 1,
              )..layout();
              if (tp.didExceedMaxLines || tp.width > c.maxWidth) st = CvType.headline(f);
              tp.dispose();
            }
            return Text(item.title,
                maxLines: f.isTv ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                textAlign: align,
                style: st);
          }),
          if (item.meta.isNotEmpty || item.tech.isNotEmpty || item.rating > 0) ...[
            const SizedBox(height: CvSpace.s2),
            Wrap(
              alignment: center ? WrapAlignment.center : WrapAlignment.start,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: CvSpace.s2,
              runSpacing: CvSpace.s1,
              children: [
                if (item.meta.isNotEmpty)
                  Text(item.meta, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
                if (item.rating > 0)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.star_rounded, size: CvSizes.iconSm, color: CvColors.gold),
                    const SizedBox(width: CvSpace.s1 / 2),
                    Text(item.rating.toStringAsFixed(1).replaceAll('.', CvLang.isEn ? '.' : ','),
                        style: CvType.bodySm(f).copyWith(color: CvColors.text1, fontFeatures: CvType.tabular)),
                  ]),
                for (final t in item.tech) CvBadge(kind: CvBadgeKind.tech, label: t),
              ],
            ),
          ],
          if (!f.isPhone && !tvReduced && item.overview.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s3),
            Text(_cutOverview(item.overview),
                maxLines: f.isTv ? 1 : 3,
                overflow: TextOverflow.ellipsis,
                style: CvType.body(f).copyWith(color: CvColors.text2)),
          ],
        ],
      ),
    );
  }

  Widget _playButton(CvBillboardItem item, {bool expand = false}) => CvButton.play(
        label: tr(item.playLabel), // défaut français (= clé) traduit ici
        icon: item.playIcon,
        size: CvButtonSize.lg,
        expand: expand,
        onPressed: item.onPlay,
        disabledReason: item.disabledReason,
        autofocus: widget.autofocusPlay,
        focusNode: widget.playFocusNode,
      );

  Widget _phoneContent(BuildContext context, CvCardMetrics m, CvBillboardItem item) {
    final CvFormat f = m.format;
    final bool pager = widget.items.length > 1;
    return Positioned(
      left: m.gutter,
      right: m.gutter,
      bottom: CvSpace.s4,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        _texts(context, f, item, center: true),
        const SizedBox(height: CvSpace.s4),
        Row(children: [
          Expanded(child: _playButton(item, expand: true)),
          if (item.onToggleList != null) ...[
            const SizedBox(width: CvSpace.s2),
            CvIconButton(
              icon: Icons.add_rounded,
              toggledIcon: Icons.check_rounded,
              toggled: item.inList ?? false,
              tooltip: (item.inList ?? false) ? tr('Retirer de Ma liste') : tr('Ajouter à Ma liste'),
              size: CvButtonSize.lg,
              onPressed: item.onToggleList,
            ),
          ],
          if (item.onInfo != null) ...[
            const SizedBox(width: CvSpace.s2),
            CvIconButton(
              icon: Icons.info_outline_rounded,
              tooltip: tr('Plus d’infos'),
              size: CvButtonSize.lg,
              onPressed: item.onInfo,
            ),
          ],
        ]),
        if (pager) ...[
          const SizedBox(height: CvSpace.s4),
          _Pager(count: widget.items.length, index: _index, cycle: _cycle, onPick: _goTo),
        ],
      ]),
    );
  }

  Widget _wideContent(BuildContext context, CvCardMetrics m, CvBillboardItem item) {
    final CvFormat f = m.format;
    final bool tv = f.isTv;
    // Colonne de texte : 42 % sur TV, 60 % (560 au plus) ailleurs ; la rangée de boutons
    // peut déborder de cette colonne (elle ne rétrécit jamais les boutons).
    final double maxW = tv ? m.width * 0.55 : math.min(560.0, m.width * 0.6);
    final bool showActions = !(tv && widget.reduced);
    final double bottom = tv
        ? (showActions ? CvSpace.tvSafe.vertical / 2 + CvSpace.s2 : CvSpace.s4)
        : CvSpace.s12;
    // Pagination à droite des boutons SEULEMENT s'il y a la place : sur une tablette en
    // portrait (~600 dp de contenu), les 9 barres recouvraient « Plus d’infos ». Sinon elle
    // passe SOUS les boutons, alignée à gauche. Largeur des boutons estimée large
    // (Lecture 180 + Ma liste 52 + Plus d’infos 180 + écarts), mise à l'échelle du texte.
    final int n = widget.items.length;
    final double pagerW = n <= 1 ? 0 : (n - 1) * (CvSpace.s6 + CvSpace.s1) + CvSpace.s10 + CvSpace.s1;
    final double actionsW = MediaQuery.textScalerOf(context).scale(180 * 2 + 52 + 2 * CvSpace.s3);
    // m.width = largeur d'ÉCRAN : le rail (tablette / TV) est retiré pour avoir la place réelle.
    final double room = m.width - CvSizes.railWidth(f) - 2 * m.gutter;
    final bool pagerBeside = room >= actionsW + pagerW + CvSpace.s6;
    return Stack(children: [
      Positioned(
        left: m.gutter,
        right: m.gutter,
        bottom: bottom,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxW),
            child: _texts(context, f, item, center: false),
          ),
          // Les boutons restent MONTÉS (le focus survit au changement de diapo) ; sur TV
          // réduit, ils sont masqués ET retirés du parcours du focus (Visibility).
          Visibility(
            visible: showActions,
            maintainState: true,
            child: Padding(
              padding: const EdgeInsets.only(top: CvSpace.s5),
              child: FocusTraversalGroup(
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  _playButton(item),
                  if (item.onToggleList != null) ...[
                    const SizedBox(width: CvSpace.s3),
                    CvIconButton(
                      icon: Icons.add_rounded,
                      toggledIcon: Icons.check_rounded,
                      toggled: item.inList ?? false,
                      tooltip: (item.inList ?? false) ? tr('Retirer de Ma liste') : tr('Ajouter à Ma liste'),
                      size: CvButtonSize.lg,
                      onPressed: item.onToggleList,
                    ),
                  ],
                  if (item.onInfo != null) ...[
                    const SizedBox(width: CvSpace.s3),
                    CvButton.secondary(
                      label: tr('Plus d’infos'),
                      icon: Icons.info_outline_rounded,
                      size: CvButtonSize.lg,
                      onPressed: item.onInfo,
                    ),
                  ],
                ]),
              ),
            ),
          ),
          if (n > 1 && showActions && !pagerBeside) ...[
            const SizedBox(height: CvSpace.s3),
            _Pager(count: n, index: _index, cycle: _cycle, onPick: _goTo),
          ],
        ]),
      ),
      if (n > 1 && showActions && pagerBeside)
        Positioned(
          right: m.gutter,
          bottom: bottom + CvSpace.s5,
          child: _Pager(count: widget.items.length, index: _index, cycle: _cycle, onPick: _goTo),
        ),
    ]);
  }
}

/// Pagination du billboard : barres 24 × 3, l'active 40 × 3 remplie linéairement pendant
/// les 8 s de la diapo. Cibles tactiles ; jamais focalisables sur TV (←/→ ne changent
/// pas de diapo).
class _Pager extends StatelessWidget {
  const _Pager({required this.count, required this.index, required this.cycle, required this.onPick});

  final int count;
  final int index;
  final AnimationController cycle;
  final ValueChanged<int> onPick;

  // Barres de 3 dp (DESIGN_SYSTEM §6.9) : 24 au repos, 40 pour la diapo active.
  static const double _barH = 3;

  @override
  Widget build(BuildContext context) {
    final bool tv = CvTokens.of(context).isTv;
    // ExcludeFocus : cibles au doigt seulement ; au D-pad les flèches passent d'un bouton
    // à l'autre et ne changent jamais de diapo.
    return ExcludeFocus(
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (int i = 0; i < count; i++)
          Semantics(
            selected: i == index,
            child: CvFocusable(
              onTap: tv ? null : () => onPick(i),
              showRing: false,
              halo: false,
              focusScale: 1,
              radius: CvRadius.xs,
              semanticLabel: tr('Diapo {i} sur {n}', {'i': i + 1, 'n': count}),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: CvSpace.s1 / 2, vertical: CvSpace.s3 - 1),
                child: AnimatedContainer(
                  duration: CvMotion.of(context, CvMotion.base),
                  curve: CvMotion.standard,
                  width: i == index ? CvSpace.s10 : CvSpace.s6,
                  height: _barH,
                  decoration: const BoxDecoration(color: CvColors.fill3, borderRadius: CvRadius.brXs),
                  alignment: Alignment.centerLeft,
                  child: i == index
                      ? AnimatedBuilder(
                          animation: cycle,
                          builder: (context, _) => FractionallySizedBox(
                            widthFactor: CvMotion.reduced(context) ? 1 : cycle.value.clamp(0.0, 1.0),
                            heightFactor: 1,
                            child: const DecoratedBox(
                                decoration: BoxDecoration(color: CvColors.text1, borderRadius: CvRadius.brXs)),
                          ),
                        )
                      : null,
                ),
              ),
            ),
          ),
      ]),
    );
  }
}
