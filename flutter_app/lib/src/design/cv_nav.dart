// CinéVault · cv_nav.dart · Design system v3 — coque de navigation (lot A1).
//
// Contrat entre agents (DESIGN_SYSTEM §5 et §10.3.3) : les NOMS et PARAMÈTRES de ces
// widgets sont figés.
//
//  • CvTabBar     barre d'onglets bord à bord en bas (téléphone < 600 dp), verre vivant ;
//                 le mini-lecteur peut s'y loger (`header`) → UNE seule surface floutée.
//  • CvRail       rail latéral : `CvRailMode.tablet` (80 dp, opaque) ou `CvRailMode.tv`
//                 (72 ↔ 260 dp, se DÉPLIE quand il a le focus, opaque, jamais de flou).
//  • CvTopBar     barre du haut des pages de section (56 / 64 dp), transparente sur le
//                 héros puis verre après défilement ; aucune sur TV.
//  • CvMoreSheet  feuille « Plus » (téléphone : feuille du bas ; tablette / TV : panneau).
//  • CvMiniPlayer mini-lecteur UNIQUE (musique OU vidéo minimisée) : intégré à la barre
//                 d'onglets (téléphone), carte opaque (tablette), pilule focalisable (TV).
//
// Règles : jetons uniquement (cv_tokens.dart) ; flou seulement via GlassBlur (respecte
// PerfMode) et jamais sur TV ni sur le rail ; focus = CvFocusable (anneau blanc + écart
// sombre ; sur TV, élément de rail focalisé = pastille BLANCHE pleine).

import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:video_player/video_player.dart';

import '../i18n.dart';
import '../music_controller.dart';
import '../radio.dart';
import '../theme.dart' show GlassBlur, decodeCap;
import '../video_service.dart';
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'cv_components.dart';
import 'cv_track_transition.dart';

CvFormat _fmt(BuildContext context) => CvTokens.of(context).format;

/// Surface active derrière l'icône (onglet, rail tablette) : 56 × 32.
const double _pillW = CvSpace.s12 + CvSpace.s2; // 56
const double _pillH = CvSpace.s8; // 32
/// Recul de l'anneau de focus dessiné autour d'une pastille (écart 2 + anneau 3).
const double _ringOut = CvShadows.focusGap + CvShadows.focusRingWidth;

BoxDecoration _destinationDecoration(bool selected, CvFormat f) => BoxDecoration(
  color: selected ? CvSelected.fill(f) : Colors.transparent,
  borderRadius: CvRadius.brMd,
  border: Border.all(color: selected
      ? CvSelected.fill(f, CvColors.accent.withValues(alpha: .26))
      : Colors.transparent),
);

/// Une destination de navigation (onglet, entrée de rail).
@immutable
class CvNavDestination {
  const CvNavDestination({
    required this.icon,
    IconData? activeIcon,
    required this.label,
    this.badge = 0,
  }) : activeIcon = activeIcon ?? icon;

  /// Icône « contour » au repos.
  final IconData icon;

  /// Icône « pleine » quand la destination est active.
  final IconData activeIcon;
  final String label;

  /// Compteur (Demandes, Idées…) : 0 = aucun badge.
  final int badge;
}

/// Petit compteur accent (18 × 18) posé en haut à droite d'une icône.
class _CountBadge extends StatelessWidget {
  const _CountBadge(this.count);
  final int count;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    // Taille au plus juste (18 × 18 minimum) : jamais étiré par la ligne qui le contient.
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: CvSpace.s4 + CvSpace.s1 / 2,
        minHeight: CvSpace.s4 + CvSpace.s1 / 2,
      ),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: CvColors.accent,
          borderRadius: CvRadius.brPill,
          boxShadow: CvShadows.onImage,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: CvSpace.s1),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Text(
              count > 99 ? '99+' : '$count',
              style: CvType.badge(f).copyWith(color: CvColors.accentInk),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// BARRE D'ONGLETS (téléphone)
// ═══════════════════════════════════════════════════════════════════════════

/// Barre d'onglets bord à bord (DESIGN_SYSTEM §5.2) : hauteur 64 + zone sûre, verre
/// vivant (repli opaque en Mode performance, sur TV ou sous une feuille), bord haut
/// `stroke2`, rayon 0. Onglet actif = pastille `accentSoft` 56 × 32 + icône pleine
/// `accent` + libellé `text1`. `index` = -1 : aucun onglet actif.
/// `header` (mini-lecteur) est posé DANS le même verre : une seule surface floutée.
class CvTabBar extends StatelessWidget {
  const CvTabBar({
    super.key,
    required this.index,
    required this.destinations,
    required this.onSelect,
    this.header,
  });

  final int index;
  final List<CvNavDestination> destinations;
  final ValueChanged<int> onSelect;
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final double safe = MediaQuery.viewPaddingOf(context).bottom;
    // Sous une feuille ou une route non opaque (lecteur musique…), la coque repasse en
    // repli opaque : le budget de flou (≤ 2 surfaces) reste tenu (§3.8).
    final bool covered = ModalRoute.of(context)?.isCurrent == false;
    final bool glass = !covered && cvGlassAllowed(context);
    Widget bar = DecoratedBox(
      decoration: BoxDecoration(
        color: glass ? null : CvColors.surface1,
        gradient: glass ? CvGradients.navigation : null,
        border: const Border(top: BorderSide(color: CvColors.stroke2)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (header != null) ...[
            header!,
            const Divider(height: 1, thickness: 1, color: CvColors.stroke1),
          ],
          SizedBox(
            height: CvSizes.tabBarHeight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: CvSpace.s1),
              child: Row(children: [
                for (int i = 0; i < destinations.length; i++)
                  Expanded(
                    child: _TabItem(
                      destination: destinations[i],
                      active: i == index,
                      onTap: () => onSelect(i),
                    ),
                  ),
              ]),
            ),
          ),
          SizedBox(height: safe),
        ],
      ),
    );
    if (glass) {
      // sigma 16 pour la barre seule, 20 quand le mini-lecteur y est logé (§3.8).
      bar = ClipRect(
        child: GlassBlur(sigma: header != null ? 20 : 16, child: bar),
      );
    }
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: tr('Navigation principale'),
      child: FocusTraversalGroup(
        child: Material(type: MaterialType.transparency, child: bar),
      ),
    );
  }
}

class _TabItem extends StatelessWidget {
  const _TabItem({
    required this.destination,
    required this.active,
    required this.onTap,
  });
  final CvNavDestination destination;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final Duration d = CvMotion.of(context, CvMotion.base);
    return Semantics(
      selected: active,
      child: CvFocusable(
        onTap: onTap,
        radius: CvRadius.md,
        focusScale: 1.0,
        showRing: false, // l'anneau entoure la PASTILLE, pas toute la cellule
        halo: false,
        semanticLabel: destination.badge > 0
            ? tr('{label}, {n} nouveautés', {'label': destination.label, 'n': destination.badge})
            : destination.label,
        builder: (context, focused) => Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                AnimatedContainer(
                  duration: d,
                  curve: CvMotion.standard,
                  width: _pillW,
                  height: _pillH,
                  alignment: Alignment.center,
                  decoration: _destinationDecoration(active, f),
                  child: Icon(
                    active ? destination.activeIcon : destination.icon,
                    size: CvSizes.iconLg,
                    color: active ? CvSelected.ink(f) : CvColors.text2,
                  ),
                ),
                Positioned(
                  left: -_ringOut,
                  top: -_ringOut,
                  right: -_ringOut,
                  bottom: -_ringOut,
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      duration: CvMotion.of(context, CvMotion.fast),
                      decoration: CvFocusStyle.ring(
                        radius: CvRadius.md,
                        active: focused,
                      ),
                    ),
                  ),
                ),
                if (destination.badge > 0)
                  Positioned(
                    top: -CvSpace.s1,
                    right: CvSpace.s2,
                    child: _CountBadge(destination.badge),
                  ),
              ],
            ),
            const SizedBox(height: CvSpace.s1),
            AnimatedDefaultTextStyle(
              duration: d,
              curve: CvMotion.standard,
              style: CvType.tab(f).copyWith(
                color: active ? (f.isTv ? CvColors.accent : CvColors.text1) : CvColors.text2,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
              child: Text(destination.label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// RAIL (tablette 80 dp, TV 72 ↔ 260 dp)
// ═══════════════════════════════════════════════════════════════════════════

enum CvRailMode { tablet, tv }

/// Entrée de rail. `selected` = section courante ; `leading` remplace l'icône (avatar).
@immutable
class CvRailEntry {
  const CvRailEntry({
    required this.id,
    required this.destination,
    required this.onSelect,
    this.selected = false,
    this.focusNode,
    this.leading,
  });

  final String id;
  final CvNavDestination destination;
  final VoidCallback onSelect;
  final bool selected;
  final FocusNode? focusNode;
  final Widget? leading;
}

/// Rail latéral (DESIGN_SYSTEM §5.4 et §5.6).
///  • tablette : 80 dp, `surface1` OPAQUE, bord droit `stroke1`, éléments 56 × 56
///    (pastille active 56 × 32 + libellé dessous), entrées groupées en haut, `footer` en bas ;
///  • TV : 72 dp replié, DÉPLIÉ à 260 dp dès qu'une entrée a le focus (libellés `title`
///    en fondu), opaque, jamais de flou. Entrée focalisée = pastille BLANCHE pleine, encre
///    sombre ; entrée active non focalisée = barre accent 4 × 24 à gauche.
/// Focus : en ENTRANT dans le rail (← depuis le contenu), le focus se pose sur l'entrée
/// active ; → depuis le rail appelle `onExitRight` (la coque rend le focus au contenu).
class CvRail extends StatefulWidget {
  const CvRail({
    super.key,
    required this.mode,
    required this.entries,
    this.footer = const <CvRailEntry>[],
    this.onExitRight,
    this.onExpandedChanged,
  });

  final CvRailMode mode;
  final List<CvRailEntry> entries;
  final List<CvRailEntry> footer;
  final VoidCallback? onExitRight;
  final ValueChanged<bool>? onExpandedChanged;

  @override
  State<CvRail> createState() => _CvRailState();
}

class _CvRailState extends State<CvRail> {
  bool _open = false;

  Iterable<CvRailEntry> get _all => widget.entries.followedBy(widget.footer);

  void _onFocusChange(bool has) {
    if (has) {
      // Focus venu du CONTENU : il se pose sur la section courante (et non sur l'entrée
      // la plus proche géométriquement), comme Google TV / Netflix.
      if (!_open) {
        final CvRailEntry? sel = _all.where((e) => e.selected).firstOrNull;
        final FocusNode? n = sel?.focusNode;
        final FocusNode? pf = FocusManager.instance.primaryFocus;
        if (n != null && pf != n && n.canRequestFocus && n.context != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) n.requestFocus();
          });
        }
      }
    }
    if (widget.mode == CvRailMode.tv && has != _open) {
      setState(() => _open = has);
      widget.onExpandedChanged?.call(has);
    } else {
      _open = has;
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowRight &&
        widget.onExitRight != null) {
      widget.onExitRight!.call();
      return KeyEventResult.handled;
    }
    // ← dans le rail : on reste (pas de sortie par la gauche de l'écran).
    if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final Widget rail = widget.mode == CvRailMode.tv
        ? _buildTv(context)
        : _buildTablet(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _onFocusChange,
      onKeyEvent: _onKey,
      child: FocusTraversalGroup(
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          label: tr('Navigation principale'),
          child: rail,
        ),
      ),
    );
  }

  // ── Tablette ──────────────────────────────────────────────────────────────
  Widget _buildTablet(BuildContext context) {
    final double left = MediaQuery.paddingOf(context).left;
    return Container(
      width: CvSizes.railWidth(CvFormat.tablet) + left,
      padding: EdgeInsets.only(left: left),
      decoration: const BoxDecoration(
        color: CvColors.surface1,
        border: Border(right: BorderSide(color: CvColors.stroke1)),
      ),
      child: SafeArea(
        left: false,
        right: false,
        // TOUTES les entrées (dont « Plus ») doivent se voir sans faire défiler le rail :
        // tablette 8" en paysage = ~630 dp utiles, soit 1 ligne de trop avec le logo.
        // Place insuffisante → logo retiré (il est déjà dans la barre du haut), puis
        // lignes resserrées (56 au lieu de 64, cible tactile toujours ≥ 48).
        child: LayoutBuilder(
          builder: (context, c) {
            final int n = widget.entries.length + widget.footer.length;
            const double row = _pillW + 2 * CvSpace.s1;
            const double chrome = 2 * CvSpace.s1 + CvSpace.s3;
            const double logoH = 2 * CvSpace.s4 + CvSizes.iconXl;
            final double avail = c.maxHeight;
            final bool logo =
                !avail.isFinite || avail >= n * row + chrome + logoH;
            final bool dense =
                !logo &&
                avail.isFinite &&
                avail < n * row + chrome + CvSpace.s2;
            return Column(
              children: [
                if (logo) ...[
                  const SizedBox(height: CvSpace.s4),
                  Image.asset(
                    'assets/cinevault-mark.png',
                    height: CvSizes.iconXl,
                    semanticLabel: 'CinéVault',
                  ),
                  const SizedBox(height: CvSpace.s4),
                ] else
                  const SizedBox(height: CvSpace.s2),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: CvSpace.s1),
                    child: Column(
                      children: [
                        for (final e in widget.entries)
                          _TabletRailItem(entry: e, dense: dense),
                      ],
                    ),
                  ),
                ),
                for (final e in widget.footer)
                  _TabletRailItem(entry: e, dense: dense),
                const SizedBox(height: CvSpace.s3),
              ],
            );
          },
        ),
      ),
    );
  }

  // ── TV ────────────────────────────────────────────────────────────────────
  Widget _buildTv(BuildContext context) {
    final double w = _open
        ? CvSizes.railWidthOpen(CvFormat.tv)
        : CvSizes.railWidth(CvFormat.tv);
    return AnimatedContainer(
      duration: CvMotion.of(context, CvMotion.slow),
      curve: CvMotion.standard,
      width: w,
      decoration: BoxDecoration(
        color: CvColors.surface1,
        border: const Border(right: BorderSide(color: CvColors.stroke1)),
        boxShadow: _open ? CvShadows.e3 : CvShadows.e0,
      ),
      child: ClipRect(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: CvSpace.tvSafe.top),
          // TOUTES les entrées doivent tenir à l'écran (une box 1080p = 540 dp de haut, zone
          // sûre ôtée = 486) : hauteur de ligne calculée, logo seulement s'il reste la place.
          child: LayoutBuilder(
            builder: (context, c) => _tvColumn(context, c.maxHeight),
          ),
        ),
      ),
    );
  }

  Widget _tvColumn(BuildContext context, double avail) {
    const CvFormat f = CvFormat.tv;
    final int n = widget.entries.length + widget.footer.length;
    const double gap = CvSpace.s1; // 2 × 2 dp de marge verticale par ligne
    const double minRow =
        CvSizes.iconLg * 2 - CvSpace.s1; // 44 : pastille lisible à 3 m
    final double maxRow = CvSizes.hitMin(f);
    final double logoH = CvSizes.hitMin(f) + CvSpace.s2;
    final bool logo = !avail.isFinite || avail - logoH >= n * (minRow + gap);
    final double rowH = n == 0 || !avail.isFinite
        ? maxRow
        : ((avail - (logo ? logoH : 0)) / n - gap)
              .clamp(minRow, maxRow)
              .toDouble();
    return Column(
      children: [
        // Logo « C » or en tête (+ « CinéVault » déplié), s'il reste la place.
        if (logo) ...[
          SizedBox(
            height: CvSizes.hitMin(CvFormat.tv),
            child: Row(
              children: [
                // Logo centré dans la largeur repliée (72) : rien ne déborde replié.
                SizedBox(
                  width: CvSizes.railWidth(CvFormat.tv) - 1,
                  child: Center(
                    child: Image.asset(
                      'assets/cinevault-mark.png',
                      height: CvSizes.iconXl,
                      semanticLabel: 'CinéVault',
                    ),
                  ),
                ),
                Expanded(
                  child: AnimatedOpacity(
                    opacity: _open ? 1 : 0,
                    duration: CvMotion.of(context, CvMotion.fast),
                    child: Text(
                      'CinéVault',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.clip,
                      style: CvType.title(
                        CvFormat.tv,
                      ).copyWith(color: CvColors.gold),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: CvSpace.s2),
        ],
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              children: [
                for (final e in widget.entries)
                  _TvRailItem(entry: e, open: _open, height: rowH),
              ],
            ),
          ),
        ),
        for (final e in widget.footer)
          _TvRailItem(entry: e, open: _open, height: rowH),
      ],
    );
  }
}

class _TabletRailItem extends StatelessWidget {
  const _TabletRailItem({required this.entry, this.dense = false});
  final CvRailEntry entry;

  /// Rail trop court (tablette en paysage) : plus de marge verticale entre les lignes.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    const CvFormat f = CvFormat.tablet;
    final bool sel = entry.selected;
    final CvNavDestination d = entry.destination;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: dense ? 0 : CvSpace.s1),
      child: Semantics(
        selected: sel,
        child: Tooltip(
          message: d.label,
          excludeFromSemantics: true,
          child: CvFocusable(
            focusNode: entry.focusNode,
            onTap: entry.onSelect,
            radius: CvRadius.md,
            focusScale: CvFocusStyle.controlScaleFor(context),
            halo: false,
            semanticLabel: d.label,
            builder: (context, focused) => SizedBox(
              width: CvSizes.railWidth(CvFormat.tablet) - CvSpace.s2,
              height: _pillW,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      AnimatedContainer(
                        duration: CvMotion.of(context, CvMotion.base),
                        curve: CvMotion.standard,
                        width: _pillW,
                        height: _pillH,
                        alignment: Alignment.center,
                        decoration: _destinationDecoration(sel, f),
                        child:
                            entry.leading ??
                            Icon(
                              sel ? d.activeIcon : d.icon,
                              size: CvSizes.iconLg,
                              color: sel ? CvSelected.ink(f) : CvColors.text2,
                            ),
                      ),
                      if (d.badge > 0)
                        Positioned(
                          top: -CvSpace.s1,
                          right: CvSpace.s1,
                          child: _CountBadge(d.badge),
                        ),
                    ],
                  ),
                  const SizedBox(height: CvSpace.s1),
                  Text(
                    d.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: CvType.tab(
                      f,
                    ).copyWith(color: sel ? CvColors.text1 : CvColors.text2),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TvRailItem extends StatelessWidget {
  const _TvRailItem({
    required this.entry,
    required this.open,
    required this.height,
  });
  final CvRailEntry entry;
  final bool open;

  /// Hauteur de la pastille (44 à 56 dp) : calculée par le rail pour que tout tienne.
  final double height;

  @override
  Widget build(BuildContext context) {
    const CvFormat f = CvFormat.tv;
    final bool sel = entry.selected;
    final CvNavDestination d = entry.destination;
    final double h = height;
    // Pastille : 72 − 2 × 8 = 56 de large replié ; icône 28 centrée (14 de part et d'autre).
    const double iconTv = CvSizes.iconLg + CvSpace.s1; // 28
    final double iconPad = (CvSizes.railWidth(f) - 2 * CvSpace.s2 - iconTv) / 2;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: CvSpace.s2,
        vertical: CvSpace.s1 / 2,
      ),
      child: Semantics(
        selected: sel,
        child: CvFocusable(
          focusNode: entry.focusNode,
          onTap: entry.onSelect,
          radius: CvRadius.md,
          focusScale: 1.0,
          showRing:
              false, // TV : l'élément focalisé devient une pastille BLANCHE (§5.6)
          halo: false,
          semanticLabel: d.label,
          builder: (context, focused) {
            final Color fg = focused
                ? CvColors.ctaInk
                : (sel ? CvColors.text1 : CvColors.text2);
            return AnimatedContainer(
              duration: CvMotion.of(context, CvMotion.fast),
              curve: CvMotion.standard,
              height: h,
              decoration: BoxDecoration(
                color: focused ? CvColors.cta : Colors.transparent,
                borderRadius: CvRadius.brMd,
              ),
              child: Stack(
                alignment: AlignmentDirectional.centerStart,
                children: [
                  // Section courante (non focalisée) : barre accent 4 × 24 à gauche.
                  if (sel && !focused)
                    Positioned(
                      left: 0,
                      top: (h - CvSpace.s6) / 2,
                      child: Container(
                        width: CvSpace.s1,
                        height: CvSpace.s6,
                        decoration: const BoxDecoration(
                          color: CvColors.accent,
                          borderRadius: CvRadius.brXs,
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      SizedBox(width: iconPad),
                      SizedBox(
                        width: iconTv,
                        height: iconTv,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Center(
                              child:
                                  entry.leading ??
                                  Icon(
                                    sel || focused ? d.activeIcon : d.icon,
                                    size: iconTv,
                                    color: fg,
                                  ),
                            ),
                            // Compteur sur l'icône (visible replié comme déplié).
                            if (d.badge > 0)
                              Positioned(
                                top: -CvSpace.s2,
                                right: -CvSpace.s3,
                                child: _CountBadge(d.badge),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: AnimatedOpacity(
                          opacity: open ? 1 : 0,
                          duration: CvMotion.of(context, CvMotion.fast),
                          // L'écart icône → libellé est DANS la zone extensible : replié (56),
                          // la ligne tient sans débordement.
                          child: Padding(
                            padding: const EdgeInsets.only(left: CvSpace.s4),
                            child: Text(
                              d.label,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.fade,
                              style: CvType.title(f).copyWith(
                                color: fg,
                                fontWeight: sel || focused
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// BARRE DU HAUT (pages de section)
// ═══════════════════════════════════════════════════════════════════════════

/// Barre du haut (DESIGN_SYSTEM §5.7) : 56 dp (téléphone) / 64 dp (tablette) + zone
/// sûre, rayon 0. Transparente sur le héros (dégradé `heroTop` dessous), puis VERRE
/// après défilement (`scrolled`, repli opaque en Mode performance) ; `hidden` la fait
/// glisser hors de l'écran (défilement vers le bas). Aucune barre sur TV (rend un vide).
/// À gauche : `leading`, puis logo « C » (`showLogo`) ou `title` ; à droite : `actions`
/// (CvIconButton nus, tooltip obligatoire). Hors de l'arbre de focus quand masquée.
class CvTopBar extends StatelessWidget {
  const CvTopBar({
    super.key,
    this.title,
    this.showLogo = false,
    this.leading,
    this.actions = const <Widget>[],
    this.scrolled = false,
    this.hidden = false,
  });

  final String? title;
  final bool showLogo;
  final Widget? leading;
  final List<Widget> actions;
  final bool scrolled;
  final bool hidden;

  /// Hauteur totale (zone sûre comprise) — pour réserver la place sous la barre.
  static double heightOf(BuildContext context) {
    final CvFormat f = _fmt(context);
    if (f.isTv) return 0;
    return CvSizes.topBarHeight(f) + MediaQuery.paddingOf(context).top;
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    if (f.isTv) return const SizedBox.shrink();
    final double top = MediaQuery.paddingOf(context).top;
    final bool glass = scrolled && cvGlassAllowed(context);
    final Duration d = CvMotion.of(context, CvMotion.base);
    final double gutter = CvSpace.gutter(f);

    Widget surface = AnimatedOpacity(
      opacity: scrolled ? 1 : 0,
      duration: d,
      curve: CvMotion.standard,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: glass ? null : CvColors.surface1,
          gradient: glass ? CvGradients.navigation : null,
          border: const Border(bottom: BorderSide(color: CvColors.stroke1)),
        ),
        child: const SizedBox.expand(),
      ),
    );
    // On anime l'OPACITÉ du calque flouté, jamais le rayon du flou (§9.2).
    if (glass) surface = ClipRect(child: GlassBlur(sigma: 16, child: surface));

    final Widget bar = SizedBox(
      height: CvSizes.topBarHeight(f) + top,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(gradient: CvGradients.heroTop),
          ),
          surface,
          Padding(
            padding: EdgeInsets.only(
              top: top,
              left: gutter - (leading != null ? CvSpace.s3 : 0),
              right: gutter - CvSpace.s2,
            ),
            child: Row(
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: CvSpace.s1),
                ],
                if (showLogo)
                  Expanded(
                    child: Row(children: [
                      Image.asset('assets/cinevault-mark.png', height: CvSpace.s6 + CvSpace.s1,
                          excludeFromSemantics: true),
                      const SizedBox(width: CvSpace.s2),
                      Flexible(child: Text('CinéVault', maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: CvType.title(f).copyWith(fontWeight: FontWeight.w700))),
                    ]),
                  ),
                // Le titre prend TOUTE la place libre (Expanded) : avec Flexible + Spacer, la
                // place était partagée en deux et les actions s'arrêtaient au milieu de la barre.
                if (!showLogo && title != null)
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Semantics(
                        header: true,
                        child: Text(
                          title!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: CvType.titleLg(f),
                        ),
                      ),
                    ),
                  )
                else if (!showLogo)
                  const Spacer(),
                for (int i = 0; i < actions.length; i++) ...[
                  if (i > 0) const SizedBox(width: CvSpace.s1),
                  actions[i],
                ],
              ],
            ),
          ),
        ],
      ),
    );

    return ExcludeFocus(
      excluding: hidden,
      child: AnimatedSlide(
        offset: hidden ? const Offset(0, -1) : Offset.zero,
        duration: d,
        curve: hidden ? CvMotion.exit : CvMotion.standard,
        child: Material(type: MaterialType.transparency, child: bar),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// FEUILLE « PLUS »
// ═══════════════════════════════════════════════════════════════════════════

/// Ligne de la feuille « Plus ».
@immutable
class CvMoreItem {
  const CvMoreItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.count = 0,
    this.selected = false,
  });

  final IconData icon;
  final String label;

  /// Exécuté APRÈS la fermeture de la feuille (la page poussée ne s'ouvre pas dessous).
  final VoidCallback onTap;
  final int count;
  final bool selected;
}

/// Groupe titré de la feuille « Plus » (Regarder, Communauté, Compte…).
@immutable
class CvMoreGroup {
  const CvMoreGroup(this.title, this.items);
  final String title;
  final List<CvMoreItem> items;
}

/// Feuille « Plus » (DESIGN_SYSTEM §5.3) : feuille du bas (téléphone), panneau latéral
/// droit (tablette, TV — opaque sur TV, focus piégé, Retour ferme). Lignes 56 (TV 64) :
/// icône 24 `text2` + libellé `body` 600 + compteur éventuel. Focus initial = ligne
/// sélectionnée, sinon la première (§7.5). `header` : ex. champ « Rechercher ».
abstract final class CvMoreSheet {
  static Future<void> show(
    BuildContext context, {
    required List<CvMoreGroup> groups,
    Widget Function(VoidCallback close)? header,
    String title = 'Plus',
  }) async {
    VoidCallback? chosen;
    await CvSheet.show<void>(
      context,
      title: tr(title), // défaut « Plus » (= clé) traduit ici
      builder: (ctx) {
        void pick(VoidCallback cb) {
          chosen = cb;
          Navigator.of(ctx).pop();
        }

        return _MoreList(
          groups: groups,
          header: header == null ? null : header(() => Navigator.of(ctx).pop()),
          onPick: pick,
        );
      },
    );
    chosen?.call();
  }
}

class _MoreList extends StatelessWidget {
  const _MoreList({required this.groups, required this.onPick, this.header});
  final List<CvMoreGroup> groups;
  final Widget? header;
  final void Function(VoidCallback) onPick;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final bool anySelected = groups.any((g) => g.items.any((i) => i.selected));
    bool first = true;
    final List<Widget> children = <Widget>[
      if (header != null) ...[header!, const SizedBox(height: CvSpace.s2)],
    ];
    for (final g in groups) {
      if (g.items.isEmpty) continue;
      children.add(
        Padding(
          padding: EdgeInsets.fromLTRB(
            CvSpace.s1,
            children.isEmpty ? 0 : CvSpace.s4,
            0,
            CvSpace.s2,
          ),
          child: Semantics(
            header: true,
            child: Text(
              g.title.toUpperCase(),
              style: CvType.overline(f).copyWith(color: CvColors.text3),
            ),
          ),
        ),
      );
      // Téléphone : des tuiles (tout tient à l'écran). Tablette et TV : des lignes.
      final List<Widget> entries = <Widget>[];
      for (final it in g.items) {
        final bool auto = anySelected ? it.selected : first;
        first = false;
        void tap() => onPick(it.onTap);
        entries.add(
          f == CvFormat.phone
              ? _MoreTile(item: it, autofocus: auto && header == null, onTap: tap)
              : _MoreRow(item: it, autofocus: auto && header == null, onTap: tap),
        );
      }
      if (f != CvFormat.phone) {
        children.addAll(entries);
        continue;
      }
      final double textScale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
      for (var i = 0; i < entries.length; i += 3) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: CvSpace.s2),
            child: SizedBox(
              height: 56 + 36 * textScale,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var j = i; j < i + 3; j++) ...[
                    if (j > i) const SizedBox(width: CvSpace.s2),
                    Expanded(child: j < entries.length ? entries[j] : const SizedBox.shrink()),
                  ],
                ],
              ),
            ),
          ),
        );
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
}

/// Tuile de la feuille « Plus » sur téléphone : icône, libellé sur deux lignes, compteur.
class _MoreTile extends StatelessWidget {
  const _MoreTile({required this.item, required this.onTap, this.autofocus = false});
  final CvMoreItem item;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    return Semantics(
      selected: item.selected,
      child: CvFocusable(
        onTap: onTap,
        autofocus: autofocus,
        radius: CvRadius.lg,
        halo: false,
        semanticLabel: item.count > 0 ? '${item.label}, ${item.count}' : item.label,
        builder: (context, focused) => Container(
          padding: const EdgeInsets.symmetric(horizontal: CvSpace.s1),
          decoration: BoxDecoration(
            color: item.selected ? CvSelected.fill(f) : (focused ? CvColors.surface3 : CvColors.surface2),
            borderRadius: CvRadius.brLg,
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(item.icon, size: CvSizes.iconLg, color: item.selected ? CvSelected.ink(f) : CvColors.text1),
                    const SizedBox(height: CvSpace.s2),
                    Text(
                      item.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: CvType.caption(f).copyWith(color: item.selected ? CvSelected.ink(f, CvColors.text1) : CvColors.text1, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
              if (item.count > 0) Positioned(top: CvSpace.s2, right: CvSpace.s1, child: _CountBadge(item.count)),
            ],
          ),
        ),
      ),
    );
  }
}

class _MoreRow extends StatelessWidget {
  const _MoreRow({
    required this.item,
    required this.onTap,
    this.autofocus = false,
  });
  final CvMoreItem item;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    return Semantics(
      selected: item.selected,
      child: CvFocusable(
        onTap: onTap,
        autofocus: autofocus,
        radius: CvRadius.md,
        focusScale: 1.0, // règle « ligne » : aucune échelle
        showRing: false,
        halo: false,
        semanticLabel: item.count > 0
            ? '${item.label}, ${item.count}'
            : item.label,
        builder: (context, focused) {
          // Focus « ligne » (§7.1) : fond surface-3 + barre blanche 3 à gauche ; TV :
          // inversion (fond blanc, encre sombre).
          final bool inv = focused && f.isTv;
          final Color fg = inv ? CvColors.ctaInk : (item.selected ? CvSelected.ink(f, CvColors.text1) : CvColors.text1);
          final Color iconC = inv
              ? CvColors.ctaInk
              : (item.selected ? CvSelected.ink(f) : CvColors.text2);
          return AnimatedContainer(
            duration: CvMotion.of(context, CvMotion.fast),
            curve: CvMotion.standard,
            height: CvSpace.listRowHeight(f),
            padding: const EdgeInsets.symmetric(horizontal: CvSpace.s3),
            decoration: BoxDecoration(
              color: inv
                  ? CvColors.cta
                  : focused && !item.selected
                  ? CvColors.surface3
                  : (item.selected ? CvSelected.fill(f) : Colors.transparent),
              borderRadius: CvRadius.brMd,
              border: focused && !inv
                  ? const Border(
                      left: BorderSide(
                        color: CvColors.focusRing,
                        width: CvShadows.focusRingWidth,
                      ),
                    )
                  : null,
            ),
            child: Row(
              children: [
                Icon(
                  item.icon,
                  size: f.isTv ? CvSizes.iconLg + CvSpace.s1 : CvSizes.iconLg,
                  color: iconC,
                ),
                const SizedBox(width: CvSpace.s4),
                Expanded(
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: CvType.body(
                      f,
                    ).copyWith(color: fg, fontWeight: FontWeight.w600),
                  ),
                ),
                if (item.count > 0) ...[
                  _CountBadge(item.count),
                  const SizedBox(width: CvSpace.s2),
                ],
                Icon(
                  item.selected
                      ? Icons.check_rounded
                      : Icons.chevron_right_rounded,
                  size: CvSizes.iconMd,
                  color: inv
                      ? CvColors.ctaInk
                      : (item.selected ? CvSelected.ink(f) : CvColors.text3),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// MINI-LECTEUR (musique OU vidéo minimisée)
// ═══════════════════════════════════════════════════════════════════════════

enum CvMiniPlayerStyle {
  /// Téléphone : logé dans le verre de CvTabBar (aucune surface propre).
  embedded,

  /// Tablette : carte opaque `surface1`, rayon `r-lg`, ancrée en bas du contenu.
  card,

  /// TV : pilule en bas à droite, focalisable (↓ depuis la dernière rangée), OK = plein écran.
  tv,
}

/// Rebâtit `builder` seulement quand `select()` change (le VideoService notifie à chaque
/// événement du contrôleur vidéo : on ne reconstruit pas le mini-lecteur pour autant).
class _Select<T> extends StatefulWidget {
  const _Select({
    required this.listenable,
    required this.select,
    required this.builder,
  });
  final Listenable listenable;
  final T Function() select;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<_Select<T>> createState() => _SelectState<T>();
}

class _SelectState<T> extends State<_Select<T>> {
  late T _v = widget.select();

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_on);
  }

  @override
  void didUpdateWidget(covariant _Select<T> old) {
    super.didUpdateWidget(old);
    if (old.listenable != widget.listenable) {
      old.listenable.removeListener(_on);
      widget.listenable.addListener(_on);
    }
    _v = widget.select();
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_on);
    super.dispose();
  }

  void _on() {
    final T v = widget.select();
    if (v != _v && mounted) setState(() => _v = v);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _v);
}

/// Mini-lecteur unique (DESIGN_SYSTEM §5.8) : hauteur 64, pochette 48 (`r-sm`), titre
/// `bodySm` 600 + sous-titre `caption`, lecture/pause 44, suivant 44 (musique) ou
/// fermer (vidéo), progression 2 dp `accent` en haut. Toucher = plein écran ; glisser
/// ←/→ = titre suivant / précédent (musique). Vide si rien ne joue.
/// La progression est PEINTE (CustomPaint + repaint) : zéro reconstruction par tick.
class CvMiniPlayer extends StatelessWidget {
  const CvMiniPlayer({
    super.key,
    this.style = CvMiniPlayerStyle.card,
    this.padding = EdgeInsets.zero,
  });

  final CvMiniPlayerStyle style;

  /// Marge autour du mini-lecteur, appliquée SEULEMENT quand il est visible.
  final EdgeInsets padding;

  /// Branchements posés par la coque (main_shell.dart) : la couche design n'importe
  /// aucun écran. `openMusic` ouvre le lecteur musique plein écran ; `localCover`
  /// dessine la pochette d'un titre « Sur cet appareil ».
  static void Function(BuildContext context)? openMusic;
  static Widget Function(Map<String, dynamic> track, double size)? localCover;

  /// Ouvre le plein écran radio « En écoute » (posé par la coque).
  static void Function(BuildContext context)? openRadio;

  /// Un titre joue (musique), une radio est choisie ou un film est minimisé.
  static bool get visible =>
      MusicController.instance.track != null ||
      VideoService.instance.active ||
      RadioController.instance.active;

  /// À écouter pour savoir quand `visible` change.
  static Listenable get listenable => Listenable.merge(<Listenable>[
    MusicController.instance,
    VideoService.instance,
    RadioController.instance,
  ]);

  @override
  Widget build(BuildContext context) {
    final MusicController mc = MusicController.instance;
    final VideoService vs = VideoService.instance;
    final RadioController rc = RadioController.instance;
    return _Select<
      (
        bool,
        String,
        bool,
        Map<String, dynamic>?,
        bool,
        RadioStation?,
        RadioPhase,
        bool,
        RadioNow?,
      )
    >(
      listenable: listenable,
      select: () => (
        vs.active,
        vs.title,
        vs.playing,
        mc.track,
        mc.playing,
        rc.station,
        rc.phase,
        rc.buffering,
        rc.now,
      ),
      builder: (context, s) {
        // Priorité : film minimisé > radio (lancer une musique l'arrête) > musique.
        final Widget? mini = s.$1
            ? _VideoMini(style: style)
            : s.$6 != null
            ? _RadioMini(style: style, station: s.$6!)
            : (s.$4 != null
                  ? _MusicMini(style: style, track: s.$4!, playing: s.$5)
                  : null);
        if (mini == null) return const SizedBox.shrink();
        return padding == EdgeInsets.zero
            ? mini
            : Padding(padding: padding, child: mini);
      },
    );
  }
}

class _MusicMini extends StatelessWidget {
  const _MusicMini({
    required this.style,
    required this.track,
    required this.playing,
  });
  final CvMiniPlayerStyle style;
  final Map<String, dynamic> track;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final MusicController mc = MusicController.instance;
    final bool local = mc.isLocal(track);
    final String cover = local ? '' : mc.coverUrl(track);
    const double art = CvSpace.s12; // 48
    final Widget artwork = ClipRRect(
      borderRadius: CvRadius.brSm,
      child: SizedBox.square(
        dimension: art,
        child: local && CvMiniPlayer.localCover != null
            ? CvMiniPlayer.localCover!(track, art)
            : (cover.isEmpty
                  ? const ColoredBox(
                      color: CvColors.surface2,
                      child: Icon(
                        Icons.music_note_rounded,
                        color: CvColors.text3,
                      ),
                    )
                  : CachedNetworkImage(
                      imageUrl: cover,
                      fit: BoxFit.cover,
                      memCacheWidth: decodeCap(context, art, maxCap: 160),
                      placeholder: (_, __) =>
                          const ColoredBox(color: CvColors.surface2),
                      errorWidget: (_, __, ___) =>
                          const ColoredBox(color: CvColors.surface2),
                    )),
      ),
    );
    final String title = '${track['title'] ?? ''}';
    return CvMusicMiniGestures(
      trackId: '${track['id']}',
      onNext: () => mc.next(),
      onPrevious: () => mc.prev(),
      onLike: () async {
        if (local) {
          CvToast.show(
            context,
            tr('Les titres likés sont enregistrés dans la bibliothèque du serveur.'),
          );
          return;
        }
        await mc.api.musicFeedback('${track['id']}', 'like');
        if (context.mounted) {
          CvToast.show(
            context,
            tr('Ajouté aux titres likés'),
            icon: Icons.favorite_rounded,
            kind: CvToastKind.success,
          );
        }
      },
      onClose: () => mc.stop(),
      child: _MiniFrame(
        style: style,
        semanticLabel: tr('Ouvrir le lecteur : {title}', {'title': title}),
        onOpen: () => CvMiniPlayer.openMusic?.call(context),
        progress: _ProgressLine(
          repaint: mc.positionN,
          value: () {
            final int dur = mc.duration.inMilliseconds;
            return dur > 0 ? mc.positionN.value.inMilliseconds / dur : 0;
          },
        ),
        artwork: artwork,
        title: title,
        subtitle: '${track['artist'] ?? ''}',
        trackId: '${track['id'] ?? ''}',
        trackForward: mc.trackForward,
        actions: <Widget>[
          CvIconButton(
            icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            tooltip: playing ? tr('Pause') : tr('Lecture'),
            round: true,
            toggled: playing,
            onPressed: () => mc.toggle(),
          ),
          CvIconButton(
            icon: Icons.skip_next_rounded,
            tooltip: tr('Titre suivant'),
            round: false,
            onPressed: () => mc.next(),
          ),
        ],
      ),
    );
  }
}

/// Les gestes se distinguent par la DISTANCE, même si un grand glissement est lent.
/// Les mouvements verticaux restent au défilement de la page.
class CvMusicMiniGestures extends StatefulWidget {
  const CvMusicMiniGestures({
    super.key,
    required this.trackId,
    required this.child,
    required this.onNext,
    required this.onPrevious,
    required this.onLike,
    required this.onClose,
  });
  final String trackId;
  final Widget child;
  final VoidCallback onNext, onPrevious, onLike, onClose;
  @override
  State<CvMusicMiniGestures> createState() => _CvMusicMiniGesturesState();
}

class _CvMusicMiniGesturesState extends State<CvMusicMiniGestures> {
  double _distance = 0;
  bool _dragging = false;

  @override
  void didUpdateWidget(CvMusicMiniGestures oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackId != widget.trackId) {
      _distance = 0;
      _dragging = false;
    }
  }

  void _reset() => setState(() {
    _distance = 0;
    _dragging = false;
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (_fmt(context).isTv) return widget.child;
      final width = box.maxWidth;
      final short = (width * .13).clamp(40.0, 72.0);
      final long = (width * .45).clamp(140.0, 240.0);
      final left = _distance < 0;
      final ready = _distance.abs() >= long;
      final approaching = _distance.abs() >= long * .68;
      final label = ready
          ? (left ? tr('Aimer') : tr('Fermer'))
          : approaching
          ? (left ? tr('Encore pour aimer') : tr('Encore pour fermer'))
          : (left ? tr('Suivant') : tr('Précédent'));
      final color = !left && approaching ? CvColors.danger : CvColors.accent;
      return Semantics(
        customSemanticsActions: {
          CustomSemanticsAction(label: tr('Titre suivant')): widget.onNext,
          CustomSemanticsAction(label: tr('Titre précédent')):
              widget.onPrevious,
          CustomSemanticsAction(label: tr('Aimer ce titre')): widget.onLike,
          CustomSemanticsAction(label: tr('Fermer le lecteur')):
              widget.onClose,
        },
        child: GestureDetector(
          key: const ValueKey('music-mini-swipe'),
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) => setState(() {
            _dragging = true;
            _distance = 0;
          }),
          onHorizontalDragUpdate: (d) => setState(
            () => _distance = (_distance + d.delta.dx).clamp(
              -width * .9,
              width * .9,
            ),
          ),
          onHorizontalDragCancel: _reset,
          onHorizontalDragEnd: (d) {
            final distance = _distance;
            final moved = distance.abs();
            _reset();
            if (moved >= long) {
              (distance < 0 ? widget.onLike : widget.onClose)();
            } else if (moved >= short ||
                (moved >= 20 && (d.primaryVelocity ?? 0).abs() >= 450)) {
              (distance < 0 ? widget.onNext : widget.onPrevious)();
            }
          },
          child: ClipRect(
            child: Stack(
              children: [
                if (_dragging)
                  Positioned.fill(
                    child: ColoredBox(
                      color: color.withValues(alpha: ready ? .22 : .10),
                      child: Align(
                        alignment: left
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: CvSpace.s3,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                ready || approaching
                                    ? (left
                                          ? Icons.favorite_rounded
                                          : Icons.close_rounded)
                                    : (left
                                          ? Icons.skip_next_rounded
                                          : Icons.skip_previous_rounded),
                                color: color,
                                size: CvSizes.iconMd,
                              ),
                              Text(
                                label,
                                style: CvType.caption(
                                  _fmt(context),
                                ).copyWith(color: color),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                AnimatedContainer(
                  duration: _dragging
                      ? Duration.zero
                      : CvMotion.of(context, CvMotion.base),
                  curve: CvMotion.standard,
                  transform: Matrix4.translationValues(_distance * .42, 0, 0),
                  child: ColoredBox(
                    color: _dragging ? CvColors.surface2 : Colors.transparent,
                    child: widget.child,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Mini-lecteur de la RADIO : logo (plaque claire, égaliseur quand le son sort), morceau
/// en cours (sinon la station), « artiste · station » ; lecture/pause et ✕ (arrêter).
/// Un direct n'a pas de barre de progression. Toucher = plein écran « En écoute ».
class _RadioMini extends StatelessWidget {
  const _RadioMini({required this.style, required this.station});
  final CvMiniPlayerStyle style;
  final RadioStation station;

  @override
  Widget build(BuildContext context) {
    final RadioController rc = RadioController.instance;
    final RadioNow? n = rc.now;
    final RadioNow? t = (n != null && n.known) ? n : null;
    const double art = CvSpace.s12; // 48
    final Widget artwork = SizedBox.square(
      dimension: art,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: CvRadius.brSm,
            child: RadioLogo(station: station),
          ),
          if (rc.playing && !rc.buffering)
            Positioned(
              right: CvSpace.s1 / 2,
              bottom: CvSpace.s1 / 2,
              child: Container(
                padding: const EdgeInsets.all(CvSpace.s1 - 1),
                decoration: const BoxDecoration(
                  color: CvColors.imageOutline,
                  borderRadius: CvRadius.brXs,
                ),
                child: const RadioEqualizer(active: true, size: CvSpace.s3),
              ),
            ),
        ],
      ),
    );
    final String subtitle = switch (rc.phase) {
      RadioPhase.connecting => tr('Connexion à {name}…', {'name': station.name}),
      RadioPhase.error => rc.error ?? tr('Radio indisponible pour le moment'),
      _ =>
        t != null
            ? (t.artist.isNotEmpty
                  ? '${t.artist} · ${station.name}'
                  : station.name)
            : [
                rc.phase == RadioPhase.paused ? tr('En pause') : tr('En direct'),
                if (station.subtitle.isNotEmpty) station.subtitle,
              ].join(' · '),
    };
    final bool engaged = rc.engaged;
    return _MiniFrame(
      style: style,
      semanticLabel: tr('Ouvrir la radio en plein écran : {name}', {'name': station.name}),
      onOpen: () => CvMiniPlayer.openRadio?.call(context),
      progress: const SizedBox.shrink(), // direct : pas de progression
      artwork: artwork,
      title: t != null ? t.headline : station.name,
      subtitle: subtitle,
      actions: <Widget>[
        CvIconButton(
          icon: engaged ? Icons.pause_rounded : Icons.play_arrow_rounded,
          tooltip: engaged ? tr('Pause') : tr('Écouter'),
          round: false,
          onPressed: () => rc.toggle(),
        ),
        CvIconButton(
          icon: Icons.close_rounded,
          tooltip: tr('Arrêter la radio'),
          round: false,
          onPressed: () => rc.stop(),
        ),
      ],
    );
  }
}

class _VideoMini extends StatelessWidget {
  const _VideoMini({required this.style});
  final CvMiniPlayerStyle style;

  void _expand(BuildContext context) {
    final Widget? w = VideoService.instance.expand();
    if (w != null) {
      Navigator.of(
        context,
        rootNavigator: true,
      ).push(MaterialPageRoute<void>(builder: (_) => w));
    }
  }

  @override
  Widget build(BuildContext context) {
    final VideoService vs = VideoService.instance;
    final VideoPlayerController? ctrl = vs.controller;
    const double h = CvSpace.s12; // 48
    const double w = h * 16 / 9;
    final Widget artwork = ClipRRect(
      borderRadius: CvRadius.brSm,
      child: SizedBox(
        width: w,
        height: h,
        child:
            ctrl != null &&
                ctrl.value.isInitialized &&
                ctrl.value.size.width > 0
            ? FittedBox(
                fit: BoxFit.cover,
                clipBehavior: Clip.hardEdge,
                child: SizedBox(
                  width: ctrl.value.size.width,
                  height: ctrl.value.size.height,
                  child: VideoPlayer(ctrl),
                ),
              )
            : const ColoredBox(
                color: CvColors.bg,
                child: Icon(Icons.movie_rounded, color: CvColors.text3),
              ),
      ),
    );
    final bool tv = style == CvMiniPlayerStyle.tv;
    return _MiniFrame(
      style: style,
      semanticLabel: tr('Agrandir la vidéo : {title}', {'title': vs.title}),
      onOpen: () => _expand(context),
      progress: _ProgressLine(repaint: vs, value: () => vs.progress),
      artwork: artwork,
      title: vs.title.isEmpty ? tr('Lecture') : vs.title,
      subtitle: tv ? tr('OK pour agrandir') : tr('Touche pour agrandir'),
      actions: <Widget>[
        CvIconButton(
          icon: vs.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          tooltip: vs.playing ? tr('Pause') : tr('Lecture'),
          round: false,
          onPressed: () => vs.togglePlay(),
        ),
        CvIconButton(
          icon: Icons.close_rounded,
          tooltip: tr('Fermer la vidéo'),
          round: false,
          onPressed: () => vs.close(),
        ),
      ],
    );
  }
}

/// Gabarit commun des deux mini-lecteurs.
class _MiniFrame extends StatelessWidget {
  const _MiniFrame({
    required this.style,
    required this.semanticLabel,
    required this.onOpen,
    required this.progress,
    required this.artwork,
    required this.title,
    required this.subtitle,
    required this.actions,
    this.trackId,
    this.trackForward = true,
  });

  final CvMiniPlayerStyle style;
  final String semanticLabel;
  final VoidCallback onOpen;
  final Widget progress;
  final Widget artwork;
  final String title;
  final String subtitle;
  final List<Widget> actions;
  final String? trackId;
  final bool trackForward;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final bool tv = style == CvMiniPlayerStyle.tv;
    final double radius = switch (style) {
      CvMiniPlayerStyle.embedded => 0,
      CvMiniPlayerStyle.card => CvRadius.lg,
      CvMiniPlayerStyle.tv => CvRadius.pill,
    };
    final Widget texts = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CvTrackTitle(
          title,
          style: CvType.bodySm(
            f,
          ).copyWith(fontWeight: FontWeight.w600, color: CvColors.text1),
        ),
        if (subtitle.isNotEmpty)
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: CvType.caption(f),
          ),
      ],
    );
    Widget withTrackMotion(Widget child) {
      final id = trackId;
      return id == null
          ? child
          : CvTrackTransition(trackId: id, forward: trackForward, child: child);
    }
    final double padX = tv ? CvSpace.s3 : CvSpace.s2;
    Widget body = SizedBox(
      height: tv
          ? CvSizes.miniPlayerHeight + CvSpace.s2
          : CvSizes.miniPlayerHeight,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: EdgeInsets.only(left: padX, right: CvSpace.s1),
            child: Row(
              children: [
                withTrackMotion(artwork),
                const SizedBox(width: CvSpace.s3),
                Expanded(child: withTrackMotion(texts)),
                ...actions,
              ],
            ),
          ),
          // Le filet reste sous la pochette centrée ; retrait sur la pilule TV.
          Positioned(
            left: tv ? CvSpace.s8 : 0,
            right: tv ? CvSpace.s8 : 0,
            bottom: tv ? CvSpace.s1 : 0,
            height: 2,
            child: progress,
          ),
        ],
      ),
    );

    if (style != CvMiniPlayerStyle.embedded) {
      // Tablette et TV : surface OPAQUE (rien ne défile dessous), jamais de flou (§5.8).
      body = DecoratedBox(
        decoration: BoxDecoration(
          color: tv ? CvColors.surface2 : CvColors.surface1,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: tv ? CvColors.stroke2 : CvColors.stroke1),
          boxShadow: tv ? CvShadows.e2 : CvShadows.e0,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: body,
        ),
      );
    }

    // Toute la surface ouvre le plein écran (CvFocusable → joignable au D-pad ; OK sur
    // ⏯ / ⏭ reste à ces boutons). Pas de halo sur le verre (il le voilerait en cyan).
    return CvFocusable(
      onTap: onOpen,
      radius: radius,
      focusScale: tv ? CvFocusStyle.controlScaleFor(context) : 1.0,
      halo: tv,
      semanticLabel: semanticLabel,
      child: Material(type: MaterialType.transparency, child: body),
    );
  }
}

/// Filet de progression de 2 dp, repeint (pas reconstruit) à chaque tick.
class _ProgressLine extends StatelessWidget {
  const _ProgressLine({required this.repaint, required this.value});
  final Listenable repaint;
  final double Function() value;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      painter: _LinePainter(repaint, value),
      size: Size.infinite,
    ),
  );
}

class _LinePainter extends CustomPainter {
  _LinePainter(this.listenable, this.value) : super(repaint: listenable);
  final Listenable listenable;
  final double Function() value;

  @override
  void paint(Canvas canvas, Size size) {
    final double v = value().clamp(0.0, 1.0).toDouble();
    final Paint track = Paint()..color = CvColors.progressTrack;
    canvas.drawRect(Offset.zero & size, track);
    if (v <= 0) return;
    final Paint fill = Paint()..color = CvColors.progress;
    canvas.drawRect(
      Rect.fromLTWH(0, 0, math.max(size.height, size.width * v), size.height),
      fill,
    );
  }

  @override
  bool shouldRepaint(covariant _LinePainter old) =>
      old.listenable != listenable;
}
