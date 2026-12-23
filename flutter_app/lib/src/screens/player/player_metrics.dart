part of '../player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// MÉTRIQUES DU LECTEUR PAR FORMAT + BOUTON DU LECTEUR (DESIGN_SYSTEM §6.19, §7.3)
// ═══════════════════════════════════════════════════════════════════════════
//
// Le lecteur ne suit PAS la largeur seule : un téléphone en paysage fait ~850 dp de
// large et serait classé « tablette ». Ici : TV = décision du système (DeviceProfile),
// sinon le PLUS PETIT côté (< 600 dp = téléphone). Les tailles propres au lecteur
// (icônes de transport, jauge, aperçu…) sont des jetons COMPOSANT regroupés ici, jamais
// des nombres semés dans les widgets.

class PlayerMetrics {
  PlayerMetrics._(this.f, this.size, this.pad);

  final CvFormat f;
  final Size size;
  final EdgeInsets pad; // zone système (encoche, barre de gestes) — viewPadding

  factory PlayerMetrics.of(BuildContext c) {
    final size = MediaQuery.sizeOf(c);
    final tv = CvTokens.of(c).isTv || DeviceProfile.isTv;
    final f = tv
        ? CvFormat.tv
        : (size.shortestSide < CvBreakpoints.medium ? CvFormat.phone : CvFormat.tablet);
    return PlayerMetrics._(f, size, MediaQuery.viewPaddingOf(c));
  }

  // ── Jetons composant du lecteur (DESIGN_SYSTEM §6.19 / spec apk-lecteur-ui) ──
  static const double _seekIconPhone = 36, _seekIconTablet = 40, _seekIconTv = 36;
  static const double _playIconPhone = 56, _playIconTablet = 64, _playIconTv = 64;
  static const double _thumbTouch = 14, _thumbTv = 14;           // pouce du scrubber
  static const double _previewMin = 160, _previewMax = 320;      // aperçu 16:9
  static const double _upNextMin = 320, _upNextMax = 520;        // carte Épisode suivant
  static const double _stillPhone = 128, _stillTv = 112;         // vignette de la carte
  static const double gaugeW = CvSpace.s1, gaugeH = 120;         // jauge luminosité / volume
  static const double rippleR = 160;                             // demi-disque du double-tap
  static const double drainH = 3;                                // barre qui se vide (Passer)
  static const double stillWatchingFrac = 0.42;                  // colonne « Vous regardez »
  static const double endVideoFrac = 0.40;                       // vidéo réduite (écran de fin)
  static const double dimMax = 0.75;                             // luminosité logicielle mini

  bool get tv => f.isTv;
  bool get phone => f.isPhone;
  bool get tablet => f.isTablet;
  bool get portrait => size.height > size.width;

  /// Téléphone en portrait : la rangée d'actions n'affiche que les icônes (infobulle).
  bool get iconsOnly => phone && portrait;

  /// Marge du format, EN PLUS de la zone système (TV : zone sûre 5 %).
  double get margin => switch (f) {
        CvFormat.phone => CvSpace.s4,
        CvFormat.tablet => CvSpace.s6,
        CvFormat.tv => CvSpace.s12,
      };

  /// Encarts de tous les calques d'interface (haut, bas, Passer, carte, toast…).
  EdgeInsets get insets => tv
      ? CvSpace.tvSafe
      : EdgeInsets.fromLTRB(
          pad.left + margin,
          pad.top + (phone ? CvSpace.s2 : CvSpace.s4),
          pad.right + margin,
          pad.bottom + (phone ? CvSpace.s2 : CvSpace.s4),
        );

  double get hit => CvSizes.hitMin(f);
  double get topIcon => CvSizes.iconLg;
  double get seekIcon => switch (f) {
        CvFormat.phone => _seekIconPhone,
        CvFormat.tablet => _seekIconTablet,
        CvFormat.tv => _seekIconTv,
      };
  double get playIcon => switch (f) {
        CvFormat.phone => _playIconPhone,
        CvFormat.tablet => _playIconTablet,
        CvFormat.tv => _playIconTv,
      };
  double get transportGap => switch (f) {
        CvFormat.phone => CvSpace.s10,
        CvFormat.tablet => CvSpace.s12,
        CvFormat.tv => CvSpace.s10,
      };
  double get actionIcon => tv ? CvSizes.iconMd : CvSizes.iconLg;
  double get actionGap => switch (f) {
        CvFormat.phone => iconsOnly ? CvSpace.s2 : CvSpace.s4,
        CvFormat.tablet => CvSpace.s8,
        CvFormat.tv => CvSpace.s4,
      };

  // Scrubber
  double get scrubHit => tv ? CvSpace.s10 : CvSpace.s8;
  double get track => CvSizes.progressHeight; // 4
  double get trackActive => CvSpace.s2; // 8 au toucher / focus
  double get thumb => tv ? _thumbTv : _thumbTouch;
  double get previewW => (size.width * 0.22).clamp(_previewMin, _previewMax);

  // Passer / Épisode suivant
  double get skipH => CvSpace.s12;
  double get upNextW => tv
      // TV (960 dp) : 32 % ne suffit pas aux tailles 10-foot → carte plus large.
      ? (size.width * 0.36).clamp(_upNextMin, _upNextMax)
      : (size.width * 0.32).clamp(_upNextMin, _upNextMax).clamp(0.0, size.width - 2 * margin);

  /// Carte « suivant » trop étroite pour deux boutons côte à côte (libellés tronqués).
  bool get upNextStacked => upNextW < _upNextMax - CvSpace.s10 || tv;
  double get stillW => tv ? _stillTv : _stillPhone;

  // Panneaux
  double get sideSheetW => tv ? (size.width * 0.39).clamp(360.0, 480.0) : CvSheet.sideWidth;
  double get episodesSheetW => tv ? max(size.width * 0.5, CvSheet.sideWidth) : CvSheet.sideWidth;
  double get episodeThumbW => CvSizes.episodeThumbWidth(f);

  /// Hauteur occupée par le bas des contrôles (temps + barre + actions) : les
  /// sous-titres, « Passer » et la carte « suivant » se placent AU-DESSUS.
  double get bottomChrome =>
      insets.bottom +
      CvType.playerTime(f).fontSize! + CvSpace.s2 + // temps
      scrubHit + // barre
      CvSpace.s2 + hit; // rangée d'actions

  /// Hauteur de la barre du haut (sous la zone système).
  double get topChrome => insets.top + hit;

  List<Shadow> get iconShadows => const [
        Shadow(color: CvColors.imageOutline, blurRadius: 8, offset: Offset(0, 1)),
      ];
}

/// Bouton du lecteur (DESIGN_SYSTEM §6.19) : icône NUE avec ombre (jamais de disque
/// blanc), utilisable au doigt comme à la télécommande. Repos opacité .88 ; focus =
/// anneau + 1.08 (TV : inversion blanche + 1.08, sans anneau) ; désactivé .35 ; activé
/// (sous-titres) = point accent sous l'icône. `text` : libellé à côté (rangée d'actions).
/// Tous portent un libellé TalkBack et, au toucher, une infobulle (PUI-20).
class _PBtn extends StatelessWidget {
  const _PBtn({
    super.key,
    required this.icon,
    required this.label,
    required this.m,
    this.onTap,
    this.iconSize,
    this.focusNode,
    this.text,
    this.active = false,
    this.tint,
  });

  final IconData icon;
  final String label;
  final PlayerMetrics m;
  final VoidCallback? onTap;
  final double? iconSize;
  final FocusNode? focusNode;
  final String? text;
  final bool active;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final disabled = onTap == null;
    final size = iconSize ?? m.topIcon;
    final hit = max(m.hit, size + CvSpace.s3);
    Widget w = CvFocusable(
      onTap: onTap,
      enabled: !disabled,
      focusNode: focusNode,
      radius: text == null ? hit / 2 : CvRadius.pill,
      focusScale: CvMotion.scaleOf(context, CvMotion.focusScaleCard(CvFormat.tv)),
      showRing: !m.tv,
      halo: !m.tv,
      semanticLabel: label,
      builder: (context, focused) {
        final inverted = m.tv && focused && !disabled;
        final Color base = tint ?? CvColors.text1;
        final Color fg = inverted
            ? CvColors.ctaInk
            : disabled
                ? base.withValues(alpha: 0.35)
                : (focused ? base : base.withValues(alpha: 0.88));
        final shadows = inverted ? null : m.iconShadows;
        final Widget glyph = Icon(icon, size: size, color: fg, shadows: shadows);
        final Widget body = text == null
            ? glyph
            : Row(mainAxisSize: MainAxisSize.min, children: [
                glyph,
                const SizedBox(width: CvSpace.s2),
                Text(text!,
                    maxLines: 1,
                    softWrap: false,
                    style: CvType.label(m.f).copyWith(color: fg, shadows: shadows)),
              ]);
        return AnimatedContainer(
          duration: CvMotion.of(context, CvMotion.fast),
          curve: CvMotion.standard,
          constraints: BoxConstraints(minWidth: hit, minHeight: hit),
          padding: text == null ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: CvSpace.s3),
          decoration: BoxDecoration(
            color: inverted ? CvColors.cta : Colors.transparent,
            borderRadius: CvRadius.brPill,
          ),
          child: Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
            body,
            if (active)
              Positioned(
                bottom: CvSpace.s1,
                child: Container(
                  width: CvSpace.s1,
                  height: CvSpace.s1,
                  decoration: BoxDecoration(
                    color: inverted ? CvColors.ctaInk : CvColors.accent,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
          ]),
        );
      },
    );
    if (!m.tv) w = Tooltip(message: label, excludeFromSemantics: true, child: w);
    return w;
  }
}

/// Pastille d'état discrète de la barre du haut (qualité, mode compatible, minuteur…).
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.icon, required this.text, required this.m, this.color});
  final IconData icon;
  final String text;
  final PlayerMetrics m;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? CvColors.text2;
    return Semantics(
      label: text,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: CvSpace.s1),
        padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s1),
        decoration: CvDecorations.player(radius: CvRadius.pill),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: m.tv ? CvSizes.iconMd : CvSizes.iconSm, color: c),
          const SizedBox(width: CvSpace.s1),
          Text(text, style: CvType.caption(m.f).copyWith(color: CvColors.text1, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }
}
