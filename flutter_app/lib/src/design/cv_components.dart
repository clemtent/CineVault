// CinéVault · cv_components.dart · Design system v3 — composants de base (lot 0, A0).
//
// Contrat entre agents (DESIGN_SYSTEM §6 et §10.3.3) : les NOMS et PARAMÈTRES de ces
// widgets sont figés. Ils ne lisent QUE les jetons (cv_tokens.dart) : aucune couleur,
// taille ou durée en dur ici.
//
//  • CvButton.play / secondary / accent / ghost / danger
//  • CvIconButton (rond en verre peint, ou nu)
//  • CvBadge(kind: CvBadgeKind.…), CvWatchedDisc, CvProgressBar
//  • CvChip (filtre multi-sélection), CvSegmented<T> (sélection unique)
//  • CvSkeleton (+ CvSkeletonScope, UN seul contrôleur d'animation pour toute l'app)
//  • CvEmpty, CvError, CvOfflineBanner (états transverses)
//
// Focus : TOUS passent par CvFocusable (widgets.dart) = anneau blanc + écart sombre +
// halo cyan ; sur TV, les contrôles non blancs s'INVERSENT (fond blanc, encre sombre).
// Un seul import suffit aux écrans : il ré-exporte les jetons et cv_feedback.dart.

import 'package:flutter/material.dart';

import '../i18n.dart';
import '../theme.dart' show PerfMode;
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'cv_tokens.dart';

export 'cv_feedback.dart';
export 'cv_tokens.dart';

CvFormat _formatOf(BuildContext context) => CvTokens.of(context).format;

/// Opacité « désactivé » (.38) appliquée aux COULEURS (pas de widget Opacity → pas de
/// saveLayer, DESIGN_SYSTEM §9.3).
Color _dim(Color c, bool disabled) => disabled ? c.withValues(alpha: c.a * 0.38) : c;

void _noop() {}

// ═══════════════════════════════════════════════════════════════════════════
// BOUTONS
// ═══════════════════════════════════════════════════════════════════════════

enum CvButtonVariant { play, secondary, accent, ghost, danger }

/// Bouton rectangulaire (DESIGN_SYSTEM §6.1).
///
///  • `CvButton.play` : Lecture / Reprendre / Revoir — BLANC, encre sombre. UN par écran.
///  • `CvButton.secondary` : Plus d'infos, Bande-annonce… (TV : s'inverse au focus).
///  • `CvButton.accent` : Demander, Enregistrer, Appliquer.
///  • `CvButton.ghost` : actions tertiaires, « Annuler » des dialogues.
///  • `CvButton.danger` : Supprimer, Se déconnecter (texte rouge, jamais de blanc sur rouge).
///
/// `onPressed == null` = désactivé (hors du parcours D-pad) ; `disabledReason` s'affiche
/// alors À LA PLACE du libellé (« Indisponible · disque hors ligne ») : un bouton
/// désactivé dit pourquoi. `loading` : spinner à la place de l'icône, largeur figée,
/// le bouton garde le focus mais ignore l'appui. `expand` : pleine largeur (fiche mobile).
class CvButton extends StatefulWidget {
  const CvButton({
    super.key,
    required this.label,
    this.variant = CvButtonVariant.secondary,
    this.icon,
    this.onPressed,
    this.size = CvButtonSize.md,
    this.loading = false,
    this.autofocus = false,
    this.focusNode,
    this.disabledReason,
    this.expand = false,
    this.minWidth,
    this.onFocusChange,
    this.semanticLabel,
  });

  const CvButton.play({
    super.key,
    required this.label,
    this.icon = Icons.play_arrow_rounded,
    this.onPressed,
    this.size = CvButtonSize.md,
    this.loading = false,
    this.autofocus = false,
    this.focusNode,
    this.disabledReason,
    this.expand = false,
    this.minWidth,
    this.onFocusChange,
    this.semanticLabel,
  }) : variant = CvButtonVariant.play;

  const CvButton.secondary({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.size = CvButtonSize.md,
    this.loading = false,
    this.autofocus = false,
    this.focusNode,
    this.disabledReason,
    this.expand = false,
    this.minWidth,
    this.onFocusChange,
    this.semanticLabel,
  }) : variant = CvButtonVariant.secondary;

  const CvButton.accent({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.size = CvButtonSize.md,
    this.loading = false,
    this.autofocus = false,
    this.focusNode,
    this.disabledReason,
    this.expand = false,
    this.minWidth,
    this.onFocusChange,
    this.semanticLabel,
  }) : variant = CvButtonVariant.accent;

  const CvButton.ghost({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.size = CvButtonSize.md,
    this.loading = false,
    this.autofocus = false,
    this.focusNode,
    this.disabledReason,
    this.expand = false,
    this.minWidth,
    this.onFocusChange,
    this.semanticLabel,
  }) : variant = CvButtonVariant.ghost;

  const CvButton.danger({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.size = CvButtonSize.md,
    this.loading = false,
    this.autofocus = false,
    this.focusNode,
    this.disabledReason,
    this.expand = false,
    this.minWidth,
    this.onFocusChange,
    this.semanticLabel,
  }) : variant = CvButtonVariant.danger;

  final String label;
  final CvButtonVariant variant;
  final IconData? icon;
  final VoidCallback? onPressed;
  final CvButtonSize size;
  final bool loading;
  final bool autofocus;
  final FocusNode? focusNode;
  final String? disabledReason;
  final bool expand;
  /// Largeur minimale (Lecture : CvSizes.playMinWidth 148 sur un billboard,
  /// CvSizes.playMinWidthDetail 180 sur une fiche large). null = hauteur du bouton.
  final double? minWidth;
  final ValueChanged<bool>? onFocusChange;
  final String? semanticLabel;

  @override
  State<CvButton> createState() => _CvButtonState();
}

class _CvButtonState extends State<CvButton> {
  bool _hover = false;
  bool _pressed = false;

  bool get _disabled => widget.onPressed == null;

  /// Le contrôle s'INVERSE au focus sur TV (fond blanc) au lieu d'un anneau.
  bool _invertsOnTv(CvFormat f) =>
      f.isTv && (widget.variant == CvButtonVariant.secondary || widget.variant == CvButtonVariant.ghost);

  ({Color bg, Color fg, Color? border}) _colors(CvFormat f, bool focused) {
    final bool d = _disabled;
    final bool hp = _hover || _pressed;
    switch (widget.variant) {
      case CvButtonVariant.play:
        if (d) return (bg: CvColors.ctaDisabled, fg: CvColors.textDisabled, border: null);
        return (
          bg: _pressed ? CvColors.ctaPressed : (_hover ? CvColors.ctaHover : CvColors.cta),
          fg: CvColors.ctaInk,
          border: null,
        );
      case CvButtonVariant.secondary:
        if (!d && f.isTv && focused) return (bg: CvColors.cta, fg: CvColors.ctaInk, border: null);
        return (
          bg: _dim(hp && !d ? CvColors.fill3 : CvColors.fill2, d),
          fg: _dim(CvColors.text1, d),
          border: _dim(CvColors.stroke2, d),
        );
      case CvButtonVariant.accent:
        return (
          bg: _dim(_pressed ? CvColors.accentPressed : (_hover ? CvColors.accentHover : CvColors.accent), d),
          fg: _dim(CvColors.accentInk, d),
          border: null,
        );
      case CvButtonVariant.ghost:
        if (!d && f.isTv && focused) return (bg: CvColors.cta, fg: CvColors.ctaInk, border: null);
        return (
          bg: hp && !d ? CvColors.fill1 : Colors.transparent,
          fg: _dim((hp || focused) ? CvColors.text1 : CvColors.text2, d),
          border: null,
        );
      case CvButtonVariant.danger:
        return (
          bg: (hp || focused) && !d ? CvColors.dangerSoft : Colors.transparent,
          fg: _dim(CvColors.danger, d),
          border: _dim(CvColors.stroke2, d),
        );
    }
  }

  void _setHover(bool v) {
    if (_hover != v && mounted) setState(() => _hover = v);
  }

  void _setPressed(bool v) {
    if (_pressed != v && mounted) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _formatOf(context);
    final bool inverts = _invertsOnTv(f);
    final String text =
        _disabled && widget.disabledReason != null ? widget.disabledReason! : widget.label;
    return CvFocusable(
      onTap: _disabled ? null : (widget.loading ? _noop : widget.onPressed),
      enabled: !_disabled,
      autofocus: widget.autofocus,
      focusNode: widget.focusNode,
      radius: CvRadius.md,
      focusScale: CvFocusStyle.controlScaleFor(context),
      showRing: !inverts,
      halo: !inverts,
      onFocusChange: widget.onFocusChange,
      semanticLabel: widget.semanticLabel ?? text,
      builder: (context, focused) {
        final c = _colors(f, focused);
        final double h = CvSizes.buttonHeight(f, widget.size);
        final double iconSize = CvSizes.buttonIcon(f);
        final Widget? lead = widget.loading
            ? SizedBox.square(
                dimension: iconSize - 2,
                child: CircularProgressIndicator(strokeWidth: 2, color: c.fg),
              )
            : (widget.icon != null ? Icon(widget.icon, size: iconSize, color: c.fg) : null);
        final Widget label = Text(
          text,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: CvType.label(f).copyWith(color: c.fg),
        );
        Widget body = AnimatedContainer(
          duration: CvMotion.of(context, CvMotion.fast),
          curve: CvMotion.standard,
          constraints: BoxConstraints(minHeight: h, minWidth: widget.minWidth ?? h),
          padding: EdgeInsets.symmetric(horizontal: CvSizes.buttonPadX(f, widget.size)),
          decoration: BoxDecoration(
            color: c.bg,
            borderRadius: CvRadius.brMd,
            border: c.border != null ? Border.all(color: c.border!) : null,
          ),
          child: Row(
            mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (lead != null) ...[lead, const SizedBox(width: CvSpace.s2)],
              // Flexible (lâche) même hors `expand` : dans une place bornée (Expanded d'une
              // Row serrée, colonne étroite) le libellé s'ellipse au lieu de déborder ;
              // en largeur infinie (Row nue, défilement horizontal) il garde sa taille.
              Flexible(child: label),
            ],
          ),
        );
        if (widget.expand) body = SizedBox(width: double.infinity, child: body);
        return Semantics(
          // Chargement : « occupé » annoncé, le libellé reste lu.
          value: widget.loading ? tr('Chargement') : null,
          child: MouseRegion(
            onEnter: (_) => _setHover(true),
            onExit: (_) => _setHover(false),
            child: Listener(
              onPointerDown: (_) => _setPressed(true),
              onPointerUp: (_) => _setPressed(false),
              onPointerCancel: (_) => _setPressed(false),
              child: body,
            ),
          ),
        );
      },
    );
  }
}

/// Bouton icône (DESIGN_SYSTEM §6.1) : ROND en verre peint (actions de fiche : Ma liste,
/// Vu, Partager…) ou NU (`round: false` : barres, lecteur, retour).
///
///  • `tooltip` OBLIGATOIRE (infobulle + libellé TalkBack).
///  • `toggled` : bascule (Ma liste, Vu) → icône `toggledIcon` en `toggledColor`
///    (accent par défaut ; CvColors.watched pour « Vu »).
///  • `progress` (0..1) : anneau de progression accent (téléchargement).
///  • `onImage` (bouton nu posé sur une image) : ombre sombre sous l'icône.
class CvIconButton extends StatefulWidget {
  const CvIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.toggled,
    this.toggledIcon,
    this.toggledColor,
    this.round = true,
    this.progress,
    this.size = CvButtonSize.md,
    this.onImage = false,
    this.autofocus = false,
    this.focusNode,
    this.onFocusChange,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool? toggled;
  final IconData? toggledIcon;
  final Color? toggledColor;
  final bool round;
  final double? progress;
  final CvButtonSize size;
  final bool onImage;
  final bool autofocus;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;

  @override
  State<CvIconButton> createState() => _CvIconButtonState();
}

class _CvIconButtonState extends State<CvIconButton> {
  bool _hover = false;
  bool _pressed = false;

  void _setHover(bool v) {
    if (_hover != v && mounted) setState(() => _hover = v);
  }

  void _setPressed(bool v) {
    if (_pressed != v && mounted) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _formatOf(context);
    final bool disabled = widget.onPressed == null;
    final bool on = widget.toggled == true;
    final double dim = widget.round ? CvSizes.iconButton(f, widget.size) : CvSizes.hitMin(f);
    final double iconSize = widget.round ? (f.isTv ? 28 : 22) : (f.isTv ? CvSizes.iconXl : CvSizes.iconLg);
    return Tooltip(
      message: widget.tooltip,
      excludeFromSemantics: true,
      child: CvFocusable(
        onTap: widget.onPressed,
        enabled: !disabled,
        autofocus: widget.autofocus,
        focusNode: widget.focusNode,
        radius: dim / 2,
        focusScale: CvFocusStyle.controlScaleFor(context),
        showRing: !f.isTv,
        halo: !f.isTv,
        onFocusChange: widget.onFocusChange,
        semanticLabel: widget.tooltip,
        builder: (context, focused) {
          final bool inverted = f.isTv && focused && !disabled;
          final bool hp = (_hover || _pressed) && !disabled;
          final Color bg = inverted
              ? CvColors.cta
              : widget.round
                  ? (hp ? CvColors.surface3 : CvColors.surface1)
                  : (hp ? CvColors.fill2 : Colors.transparent);
          final Color fg = inverted
              ? CvColors.ctaInk
              : _dim(on ? (widget.toggledColor ?? CvColors.accent) : CvColors.text1, disabled);
          final double? p = widget.progress;
          return MouseRegion(
            onEnter: (_) => _setHover(true),
            onExit: (_) => _setHover(false),
            child: Listener(
              onPointerDown: (_) => _setPressed(true),
              onPointerUp: (_) => _setPressed(false),
              onPointerCancel: (_) => _setPressed(false),
              child: AnimatedContainer(
                duration: CvMotion.of(context, CvMotion.fast),
                curve: CvMotion.standard,
                width: dim,
                height: dim,
                decoration: BoxDecoration(
                  color: widget.round ? _dim(bg, disabled && !inverted) : bg,
                  shape: BoxShape.circle,
                  border: widget.round && !inverted
                      ? Border.all(color: _dim(CvColors.stroke2, disabled))
                      : null,
                ),
                child: Stack(alignment: Alignment.center, children: [
                  if (p != null)
                    Positioned.fill(
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: CircularProgressIndicator(
                          value: p.clamp(0.0, 1.0),
                          strokeWidth: 2,
                          color: CvColors.accent,
                          backgroundColor: Colors.transparent,
                        ),
                      ),
                    ),
                  Icon(
                    on ? (widget.toggledIcon ?? widget.icon) : widget.icon,
                    size: iconSize,
                    color: fg,
                    shadows: widget.onImage && !widget.round
                        ? const [Shadow(color: CvColors.imageOutline, blurRadius: 8, offset: Offset(0, 1))]
                        : null,
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// BADGES, DISQUE VU, BARRE DE PROGRESSION
// ═══════════════════════════════════════════════════════════════════════════

/// Types de badges (DESIGN_SYSTEM §6.5).
enum CvBadgeKind {
  newBadge, // NOUVEAU (or) — ajouté il y a moins de 14 jours
  newEpisode, // +3 ÉP. / NOUVEL ÉP. / À SUIVRE / PROCHAIN ÉP. (accent)
  top, // TOP 3 (contour or)
  watched, // « VU » en texte (fiche, ligne d'épisode) — sur affiche : CvWatchedDisc
  progress, // EN COURS
  tech, // 4K · HDR · DV · ATMOS · 5.1 · VF · VOSTFR
  rating, // 12+ · 16+
  live, // EN DIRECT
  unavailable, // INDISPONIBLE (disque absent) — orange + cloud_off, jamais rouge
  offline, // HORS LIGNE
  notDownloaded, // NON TÉLÉCHARGÉ
  request, // ⊕ DEMANDER
}

/// Badge en CAPITALES (la mise en capitales est faite ici, jamais dans la chaîne).
/// `label` null = libellé par défaut du type. `onImage` : contour sombre 2 dp (lisible
/// sur une affiche blanche).
class CvBadge extends StatelessWidget {
  const CvBadge({super.key, required this.kind, this.label, this.onImage = false});

  final CvBadgeKind kind;
  final String? label;
  final bool onImage;

  /// Libellé par défaut, dans la langue de l'interface.
  static String defaultLabel(CvBadgeKind k) => switch (k) {
        CvBadgeKind.newBadge => tr('Nouveau'),
        CvBadgeKind.newEpisode => tr('Nouvel ép.'),
        CvBadgeKind.top => 'Top',
        CvBadgeKind.watched => tr('Vu'),
        CvBadgeKind.progress => tr('En cours'),
        CvBadgeKind.tech => '4K',
        CvBadgeKind.rating => tr('Tous publics'),
        CvBadgeKind.live => tr('En direct'),
        CvBadgeKind.unavailable => tr('Indisponible'),
        CvBadgeKind.offline => tr('Hors ligne'),
        CvBadgeKind.notDownloaded => tr('Non téléchargé'),
        CvBadgeKind.request => tr('Demander'),
      };

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _formatOf(context);
    // Libellé fourni en français (= clé) : traduit ici aussi ; déjà traduit : inchangé.
    final String text = (label != null ? tr(label!) : defaultLabel(kind)).toUpperCase();
    final double iconSize = f.isTv ? CvSizes.iconSm : 12;

    late final Color bg;
    late final Color fg;
    Color? border;
    IconData? icon;
    bool dot = false;
    switch (kind) {
      case CvBadgeKind.newBadge:
        bg = CvColors.newBadge;
        fg = CvColors.newBadgeInk;
      case CvBadgeKind.newEpisode:
        bg = CvColors.newEpisode;
        fg = CvColors.newEpisodeInk;
      case CvBadgeKind.top:
        bg = CvColors.goldSoft;
        fg = CvColors.gold;
        border = CvColors.gold;
      case CvBadgeKind.watched:
        bg = CvColors.watchedSoft;
        fg = CvColors.watched;
      case CvBadgeKind.progress:
        bg = CvColors.accentSoft;
        fg = CvColors.accent;
      case CvBadgeKind.tech:
        bg = CvColors.imageOutline; // fond sombre .72 : ≥ 9,3:1 même sur image blanche
        fg = CvColors.text1;
        border = CvColors.stroke3;
      case CvBadgeKind.rating:
        bg = Colors.transparent;
        fg = CvColors.text1;
        border = CvColors.text2;
      case CvBadgeKind.live:
        bg = CvColors.live;
        fg = CvColors.liveInk;
        dot = true;
      case CvBadgeKind.unavailable:
      case CvBadgeKind.offline:
      case CvBadgeKind.notDownloaded:
        bg = CvColors.warningSoft;
        fg = CvColors.warning;
        border = CvColors.warning;
        icon = Icons.cloud_off_rounded;
      case CvBadgeKind.request:
        bg = CvColors.accentSoft;
        fg = CvColors.accent;
        icon = Icons.add_circle_outline_rounded;
    }

    return Semantics(
      label: label ?? defaultLabel(kind),
      excludeSemantics: true,
      child: Container(
        height: CvSizes.badgeHeight(f),
        padding: const EdgeInsets.symmetric(horizontal: CvSizes.badgePadX),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: CvRadius.brXs,
          border: border != null ? Border.all(color: border) : null,
          boxShadow: onImage ? CvShadows.onImage : null,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (dot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(color: CvColors.liveInk, shape: BoxShape.circle),
            ),
            const SizedBox(width: CvSpace.s1),
          ],
          if (icon != null) ...[
            Icon(icon, size: iconSize, color: fg),
            const SizedBox(width: CvSpace.s1),
          ],
          Text(text,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: CvType.badge(f).copyWith(color: fg)),
        ]),
      ),
    );
  }
}

/// Disque « VU » posé en bas à droite d'une affiche (§6.2, emplacement C) :
/// vert + coche encre, contour sombre sur image.
class CvWatchedDisc extends StatelessWidget {
  const CvWatchedDisc({super.key, this.size, this.onImage = true});

  final double? size;
  final bool onImage;

  @override
  Widget build(BuildContext context) {
    final double d = size ?? CvSizes.watchedDisc(_formatOf(context));
    return Semantics(
      label: tr('Vu'),
      child: Container(
        width: d,
        height: d,
        decoration: BoxDecoration(
          color: CvColors.watched,
          shape: BoxShape.circle,
          boxShadow: onImage ? CvShadows.onImage : null,
        ),
        child: Icon(Icons.check_rounded, size: d * 0.64, color: CvColors.watchedInk),
      ),
    );
  }
}

/// Barre de progression « en cours » (4 dp, remplissage accent). `onImage` : piste
/// sombre (posée sur une affiche ou une vignette), sinon piste blanche .25.
/// Le temps s'exprime ailleurs en temps RESTANT, jamais en pourcentage.
class CvProgressBar extends StatelessWidget {
  const CvProgressBar({
    super.key,
    required this.value,
    this.onImage = false,
    this.height = CvSizes.progressHeight,
  });

  final double value;
  final bool onImage;
  final double height;

  @override
  Widget build(BuildContext context) {
    final double v = value.isNaN ? 0 : value.clamp(0.0, 1.0);
    final BorderRadius r = BorderRadius.circular(height / 2);
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: onImage ? CvColors.progressTrackOnImage : CvColors.progressTrack,
        borderRadius: r,
      ),
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: v,
        heightFactor: 1,
        child: DecoratedBox(decoration: BoxDecoration(color: CvColors.progress, borderRadius: r)),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// CHIPS ET SÉLECTION UNIQUE
// ═══════════════════════════════════════════════════════════════════════════

/// Chip de FILTRE, multi-sélection (DESIGN_SYSTEM §6.6). Sélectionné = fond accent
/// doux + bord accent + coche en tête (« cyan = ce que je filtre »).
/// `removable` : ✕ en fin de chip (filtre actif résumé) ; l'appui appelle alors
/// `onRemove` (sinon `onSelected(false)`). `count` : compteur discret après le libellé.
class CvChip extends StatefulWidget {
  const CvChip({
    super.key,
    required this.label,
    this.selected = false,
    this.onSelected,
    this.removable = false,
    this.onRemove,
    this.count,
    this.icon,
    this.autofocus = false,
    this.focusNode,
  });

  final String label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final bool removable;
  final VoidCallback? onRemove;
  final int? count;
  final IconData? icon;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  State<CvChip> createState() => _CvChipState();
}

class _CvChipState extends State<CvChip> {
  bool _hover = false;

  VoidCallback? get _action {
    if (widget.removable) {
      return widget.onRemove ?? (widget.onSelected != null ? () => widget.onSelected!(false) : null);
    }
    return widget.onSelected != null ? () => widget.onSelected!(!widget.selected) : null;
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _formatOf(context);
    final VoidCallback? action = _action;
    final bool disabled = action == null;
    final bool sel = widget.selected;
    final double iconSize = f.isTv ? CvSizes.iconMd : CvSizes.iconSm;
    return CvFocusable(
      onTap: action,
      enabled: !disabled,
      autofocus: widget.autofocus,
      focusNode: widget.focusNode,
      radius: CvSizes.chipHeight(f) / 2,
      focusScale: CvFocusStyle.controlScaleFor(context),
      showRing: !f.isTv,
      halo: !f.isTv,
      semanticLabel: widget.removable ? tr('Retirer le filtre {label}', {'label': widget.label}) : widget.label,
      builder: (context, focused) {
        final bool inverted = f.isTv && focused && !disabled;
        final Color bg = inverted
            ? CvColors.cta
            : sel
                ? CvSelected.fill(f)
                : (_hover && !disabled ? CvColors.surface3 : CvColors.surface2);
        final Color fg = inverted
            ? CvColors.ctaInk
            : _dim(sel ? CvSelected.ink(f, CvColors.text1) : (_hover ? CvColors.text1 : CvColors.text2), disabled);
        final Color border = inverted
            ? CvColors.cta
            : sel
                ? CvSelected.fill(f, CvColors.accent.withValues(alpha: 0.55))
                : CvColors.stroke1;
        final Color check = inverted ? CvColors.ctaInk : CvSelected.ink(f);
        return MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: AnimatedContainer(
            duration: CvMotion.of(context, CvMotion.fast),
            curve: CvMotion.standard,
            height: CvSizes.chipHeight(f),
            padding: const EdgeInsets.symmetric(horizontal: CvSizes.chipPadX),
            decoration: BoxDecoration(
              color: _dim(bg, disabled && !inverted),
              borderRadius: CvRadius.brPill,
              border: Border.all(color: border),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (sel && !widget.removable) ...[
                Icon(Icons.check_rounded, size: iconSize, color: check),
                const SizedBox(width: CvSpace.s1 + 2),
              ] else if (widget.icon != null) ...[
                Icon(widget.icon, size: iconSize, color: fg),
                const SizedBox(width: CvSpace.s1 + 2),
              ],
              Text(widget.label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: CvType.label(f).copyWith(color: fg)),
              if (widget.count != null) ...[
                const SizedBox(width: CvSpace.s1 + 2),
                Text('${widget.count}',
                    style: CvType.caption(f).copyWith(
                        color: inverted ? CvColors.ctaInk : (sel ? CvSelected.ink(f, CvColors.text3) : CvColors.text3),
                        fontFeatures: CvType.tabular)),
              ],
              if (widget.removable) ...[
                const SizedBox(width: CvSpace.s1 + 2),
                Icon(Icons.close_rounded, size: iconSize, color: fg),
              ],
            ]),
          ),
        );
      },
    );
  }
}

/// Un segment de [CvSegmented].
class CvSegment<T> {
  const CvSegment(this.value, this.label, {this.icon});
  final T value;
  final String label;
  final IconData? icon;
}

/// Sélection UNIQUE (saisons, périodes du Bilan, onglets de Profil / Admin) :
/// l'élément actif = fond BLANC + encre sombre (« blanc = où je suis »), les autres
/// surface-2. Défile horizontalement si trop large.
///
/// Écart assumé avec §7.1 : sur TV, un segment NON actif focalisé ne s'inverse pas en
/// blanc (il serait indiscernable du segment actif) ; il prend l'anneau + surface-3.
class CvSegmented<T> extends StatelessWidget {
  const CvSegmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.autofocusSelected = false,
    this.padding = EdgeInsets.zero,
  });

  final List<CvSegment<T>> segments;
  final T selected;
  final ValueChanged<T>? onChanged;
  final bool autofocusSelected;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _formatOf(context);
    final double g = CvFocusStyle.ringGap + CvFocusStyle.ringWidth;
    return FocusTraversalGroup(
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          // Réserve pour l'anneau de focus (il déborde de 5 dp).
          padding: padding.add(EdgeInsets.symmetric(vertical: g)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (int i = 0; i < segments.length; i++) ...[
              if (i > 0) const SizedBox(width: CvSpace.s2),
              _SegmentItem<T>(
                segment: segments[i],
                selected: segments[i].value == selected,
                format: f,
                autofocus: autofocusSelected && segments[i].value == selected,
                onTap: onChanged == null ? null : () => onChanged!(segments[i].value),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}

class _SegmentItem<T> extends StatelessWidget {
  const _SegmentItem({
    required this.segment,
    required this.selected,
    required this.format,
    required this.autofocus,
    required this.onTap,
  });

  final CvSegment<T> segment;
  final bool selected;
  final CvFormat format;
  final bool autofocus;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = format;
    final bool disabled = onTap == null;
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: CvFocusable(
        onTap: onTap,
        enabled: !disabled,
        autofocus: autofocus,
        radius: CvSizes.chipHeight(f) / 2,
        focusScale: CvFocusStyle.controlScaleFor(context),
        semanticLabel: segment.label,
        builder: (context, focused) {
          final Color bg = selected
              ? CvColors.cta
              : (focused ? CvColors.surface3 : CvColors.surface2);
          final Color fg = selected ? CvColors.ctaInk : (focused ? CvColors.text1 : CvColors.text2);
          return AnimatedContainer(
            duration: CvMotion.of(context, CvMotion.fast),
            curve: CvMotion.standard,
            height: CvSizes.chipHeight(f),
            padding: const EdgeInsets.symmetric(horizontal: CvSizes.chipPadX),
            decoration: BoxDecoration(
              color: _dim(bg, disabled && !selected),
              borderRadius: CvRadius.brPill,
              border: Border.all(color: selected ? CvColors.cta : CvColors.stroke1),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (segment.icon != null) ...[
                Icon(segment.icon, size: f.isTv ? CvSizes.iconMd : CvSizes.iconSm, color: fg),
                const SizedBox(width: CvSpace.s1 + 2),
              ],
              Text(segment.label,
                  maxLines: 1,
                  softWrap: false,
                  style: CvType.label(f).copyWith(color: _dim(fg, disabled))),
            ]),
          );
        },
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SQUELETTE (un seul contrôleur pour toute l'app)
// ═══════════════════════════════════════════════════════════════════════════

/// Porte l'UNIQUE contrôleur d'animation des squelettes (DESIGN_SYSTEM §6.17, §9.3).
/// Posé une fois au-dessus du Navigator (MaterialApp.builder, main.dart). Le contrôleur
/// ne tourne QUE tant qu'au moins un [CvSkeleton] est monté : zéro image par seconde
/// consommée le reste du temps.
class CvSkeletonScope extends StatefulWidget {
  const CvSkeletonScope({super.key, required this.child});
  final Widget child;

  @override
  State<CvSkeletonScope> createState() => _CvSkeletonScopeState();
}

class _CvSkeletonScopeState extends State<CvSkeletonScope> with SingleTickerProviderStateMixin {
  // Créé au PREMIER squelette seulement (aucun ticker tant qu'aucun n'a été affiché).
  AnimationController? _ctrl;
  AnimationController get _c =>
      _ctrl ??= AnimationController(vsync: this, duration: CvMotion.shimmer);
  int _users = 0;

  void _attach() {
    if (_users++ == 0) _c.repeat();
  }

  void _detach() {
    if (_users > 0 && --_users == 0) _ctrl?.stop();
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _CvSkeletonInherited(state: this, child: widget.child);
}

class _CvSkeletonInherited extends InheritedWidget {
  const _CvSkeletonInherited({required this.state, required super.child});
  final _CvSkeletonScopeState state;

  @override
  bool updateShouldNotify(_CvSkeletonInherited old) => old.state != state;
}

/// Bloc squelette à la FORME exacte du contenu attendu (affiche, ligne de texte,
/// cercle…). Reflet `surface-2 → surface-3 → surface-2` en 1,2 s ; aplat `surface-2`
/// en mouvement réduit ou hors d'un [CvSkeletonScope].
class CvSkeleton extends StatefulWidget {
  const CvSkeleton({
    super.key,
    this.width,
    this.height,
    this.radius = CvRadius.sm,
    this.circle = false,
    this.aspectRatio,
  });

  /// Ligne de texte (barre de 12 dp par défaut, rayon xs).
  const CvSkeleton.line({super.key, this.width, this.height = 12})
      : radius = CvRadius.xs,
        circle = false,
        aspectRatio = null;

  /// Affiche 2:3 (largeur imposée par le parent si [width] est null).
  const CvSkeleton.poster({super.key, this.width})
      : height = null,
        radius = CvRadius.sm,
        circle = false,
        aspectRatio = 2 / 3;

  /// Vignette 16:9.
  const CvSkeleton.landscape({super.key, this.width})
      : height = null,
        radius = CvRadius.sm,
        circle = false,
        aspectRatio = 16 / 9;

  /// Cercle (acteur, avatar).
  const CvSkeleton.circle({super.key, required double size})
      : width = size,
        height = size,
        radius = 0,
        circle = true,
        aspectRatio = null;

  final double? width;
  final double? height;
  final double radius;
  final bool circle;
  final double? aspectRatio;

  @override
  State<CvSkeleton> createState() => _CvSkeletonState();
}

class _CvSkeletonState extends State<CvSkeleton> {
  _CvSkeletonScopeState? _scope;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool animate = !CvMotion.reduced(context);
    final _CvSkeletonScopeState? s = animate
        ? context.dependOnInheritedWidgetOfExactType<_CvSkeletonInherited>()?.state
        : null;
    if (!identical(s, _scope)) {
      _scope?._detach();
      _scope = s;
      _scope?._attach();
    }
  }

  @override
  void dispose() {
    _scope?._detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final BorderRadius? br = widget.circle ? null : BorderRadius.circular(widget.radius);
    final BoxShape shape = widget.circle ? BoxShape.circle : BoxShape.rectangle;
    final _CvSkeletonScopeState? scope = _scope;
    Widget box;
    if (scope == null) {
      box = DecoratedBox(decoration: BoxDecoration(color: CvColors.surface2, borderRadius: br, shape: shape));
    } else {
      box = AnimatedBuilder(
        animation: scope._c,
        builder: (context, _) => DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: br,
            shape: shape,
            gradient: LinearGradient(
              colors: CvGradients.skeleton.colors,
              stops: CvGradients.skeleton.stops,
              transform: _SkeletonSlide(scope._c.value),
            ),
          ),
        ),
      );
    }
    box = RepaintBoundary(child: box);
    if (widget.aspectRatio != null) {
      box = AspectRatio(aspectRatio: widget.aspectRatio!, child: box);
    }
    return ExcludeSemantics(
      child: SizedBox(width: widget.width, height: widget.height, child: box),
    );
  }
}

/// Fait glisser le reflet de −100 % à +100 % de la largeur.
class _SkeletonSlide extends GradientTransform {
  const _SkeletonSlide(this.t);
  final double t;

  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(bounds.width * (t * 2 - 1), 0, 0);
}

// ═══════════════════════════════════════════════════════════════════════════
// ÉTATS TRANSVERSES : VIDE, ERREUR, HORS LIGNE
// ═══════════════════════════════════════════════════════════════════════════

/// État VIDE (« Ta liste est vide », « Aucun film pour ces filtres »…) : icône contour,
/// titre, une phrase, UNE action facultative. Ne jamais l'utiliser quand la requête a
/// ÉCHOUÉ (→ [CvError]).
class CvEmpty extends StatelessWidget {
  const CvEmpty({
    super.key,
    required this.title,
    this.message,
    this.icon = Icons.inbox_outlined,
    this.actionLabel,
    this.onAction,
    this.actionIcon,
    this.autofocusAction = false,
  });

  final String title;
  final String? message;
  final IconData icon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final IconData? actionIcon;
  final bool autofocusAction;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _formatOf(context);
    return _StateBlock(
      format: f,
      icon: icon,
      iconColor: CvColors.text3,
      title: title,
      message: message,
      action: actionLabel != null && onAction != null
          ? CvButton.secondary(
              label: actionLabel!,
              icon: actionIcon,
              onPressed: onAction,
              autofocus: autofocusAction,
            )
          : null,
    );
  }
}

/// État d'ERREUR : message HUMAIN (« Le disque qui contient ce fichier ne répond pas »),
/// [Réessayer] (focus automatique sur TV), détail technique repliable réservé aux admins
/// (`details` : ne le passer QUE pour un compte admin).
class CvError extends StatefulWidget {
  const CvError({
    super.key,
    this.title = 'Impossible de charger',
    required this.message,
    this.onRetry,
    this.retryLabel = 'Réessayer',
    this.details,
    this.icon = Icons.cloud_off_rounded,
  });

  final String title;
  final String message;
  final VoidCallback? onRetry;
  final String retryLabel;
  final String? details;
  final IconData icon;

  @override
  State<CvError> createState() => _CvErrorState();
}

class _CvErrorState extends State<CvError> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _formatOf(context);
    final String? details = widget.details;
    return Semantics(
      liveRegion: true,
      child: _StateBlock(
        format: f,
        icon: widget.icon,
        iconColor: CvColors.danger,
        // Défauts en français (= clés) : traduits à l'affichage.
        title: tr(widget.title),
        message: widget.message,
        action: widget.onRetry != null
            ? CvButton.secondary(
                label: tr(widget.retryLabel),
                icon: Icons.refresh_rounded,
                onPressed: widget.onRetry,
                autofocus: f.isTv,
              )
            : null,
        extra: details == null || details.isEmpty
            ? null
            : Column(children: [
                CvButton.ghost(
                  label: _open ? tr('Masquer le détail') : tr('Détail technique'),
                  size: CvButtonSize.sm,
                  icon: _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  onPressed: () => setState(() => _open = !_open),
                ),
                if (_open)
                  Container(
                    margin: const EdgeInsets.only(top: CvSpace.s2),
                    padding: const EdgeInsets.all(CvSpace.s3),
                    decoration: CvDecorations.solid(color: CvColors.surface2, radius: CvRadius.md),
                    child: SelectableText(details,
                        style: CvType.caption(f).copyWith(
                            color: CvColors.text2,
                            fontFamily: 'monospace',
                            fontFamilyFallback: const ['Roboto Mono', 'monospace'])),
                  ),
              ]),
      ),
    );
  }
}

/// Gabarit commun de [CvEmpty] et [CvError].
class _StateBlock extends StatelessWidget {
  const _StateBlock({
    required this.format,
    required this.icon,
    required this.iconColor,
    required this.title,
    this.message,
    this.action,
    this.extra,
  });

  final CvFormat format;
  final IconData icon;
  final Color iconColor;
  final String title;
  final String? message;
  final Widget? action;
  final Widget? extra;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = format;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: CvSpace.gutter(f), vertical: CvSpace.s8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: f.isTv ? 56 : 48, color: iconColor),
            const SizedBox(height: CvSpace.s4),
            Text(title, textAlign: TextAlign.center, style: CvType.title(f)),
            if (message != null && message!.isNotEmpty) ...[
              const SizedBox(height: CvSpace.s2),
              Text(message!,
                  textAlign: TextAlign.center,
                  style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
            ],
            if (action != null) ...[const SizedBox(height: CvSpace.s6), action!],
            if (extra != null) ...[const SizedBox(height: CvSpace.s3), extra!],
          ]),
        ),
      ),
    );
  }
}

/// Bandeau HORS LIGNE (§6.17) : collant sous la barre du haut, fond orange doux, barre
/// orange 3 dp à gauche, icône cloud_off (jamais rouge, jamais sans icône), texte, et
/// actions fantômes (Réessayer, et une action secondaire facultative, ex. Téléchargements).
class CvOfflineBanner extends StatelessWidget {
  const CvOfflineBanner({
    super.key,
    this.message = 'Hors ligne — seuls les téléchargements sont lisibles',
    this.onRetry,
    this.busy = false,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final VoidCallback? onRetry;
  /// Reconnexion en cours : spinner à la place de « Réessayer ».
  final bool busy;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _formatOf(context);
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        constraints: BoxConstraints(minHeight: CvSizes.hitMin(f)),
        decoration: const BoxDecoration(
          color: CvColors.warningSoft,
          border: Border(left: BorderSide(color: CvColors.warning, width: 3)),
        ),
        padding: EdgeInsets.only(left: CvSpace.s3, right: CvSpace.s1, top: CvSpace.s1, bottom: CvSpace.s1),
        child: Row(children: [
          Icon(Icons.cloud_off_rounded, size: CvSizes.iconMd, color: CvColors.warning),
          const SizedBox(width: CvSpace.s3),
          Expanded(
            child: Text(tr(message), // défaut français (= clé) traduit ici
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: CvType.bodySm(f).copyWith(color: CvColors.text1)),
          ),
          if (actionLabel != null && onAction != null)
            CvButton.ghost(label: actionLabel!, size: CvButtonSize.sm, onPressed: onAction),
          if (busy)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4),
              child: SizedBox.square(
                dimension: CvSizes.iconSm,
                child: const CircularProgressIndicator(strokeWidth: 2, color: CvColors.accent),
              ),
            )
          else if (onRetry != null)
            CvButton.ghost(label: tr('Réessayer'), size: CvButtonSize.sm, onPressed: onRetry),
        ]),
      ),
    );
  }
}

/// Matériau d'une surface flottante (toast, feuille, menu) selon le budget de flou :
/// TV → toujours opaque ; PerfMode → repli opaque ; sinon verre vivant.
/// (Utilitaire partagé avec cv_feedback.dart.)
bool cvGlassAllowed(BuildContext context) => !_formatOf(context).isTv && !PerfMode.on.value;
