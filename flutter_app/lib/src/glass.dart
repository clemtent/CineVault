import 'package:flutter/material.dart';
import 'design/cv_components.dart';
import 'i18n.dart';
import 'theme.dart';
import 'widgets.dart' show CvFocusable, CvFocusStyle;

/// Conteneur "liquid glass" : flou d'arrière-plan + dégradé translucide + bordure claire.
class Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  final double blur;
  final EdgeInsetsGeometry? padding;
  final Color? tint;
  final VoidCallback? onTap;

  const Glass({
    super.key,
    required this.child,
    this.radius = 22,
    this.blur = 24,
    this.padding,
    this.tint,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    Widget content = ClipRRect(
      borderRadius: r,
      child: GlassBlur(sigma: blur,
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: r,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: tint != null
                  ? [tint!.withValues(alpha: 0.22), tint!.withValues(alpha: 0.05)]
                  : CV.glassFill,
            ),
            border: Border.all(color: CV.glassBorder, width: 1),
            boxShadow: const [
              BoxShadow(color: Color(0x66000000), blurRadius: 30, offset: Offset(0, 18)),
            ],
          ),
          child: child,
        ),
      ),
    );
    if (onTap != null) {
      content = Material(
        color: Colors.transparent,
        child: InkWell(borderRadius: r, onTap: onTap, child: content),
      );
    }
    return content;
  }
}

/// Notification courte — ADAPTATEUR (même signature qu'avant) de [CvToast.show]
/// (design system v3, §6.16) : toast dans l'Overlay racine, visible aussi depuis une
/// feuille. La couleur libre d'avant est traduite en TYPE (succès / info /
/// avertissement / erreur) : plus de couleur arbitraire, l'icône d'origine est gardée.
void glassSnack(BuildContext context, String message,
    {IconData icon = Icons.check_circle_rounded, Color? color}) {
  CvToast.show(context, message, kind: _toastKindFor(icon, color), icon: icon);
}

/// Type de toast déduit de l'ancienne couleur (ou, à défaut, de l'icône).
CvToastKind _toastKindFor(IconData icon, Color? color) {
  if (color != null) {
    final hsl = HSLColor.fromColor(color);
    if (hsl.saturation > 0.35) {
      final h = hsl.hue;
      if (h < 15 || h >= 330) return CvToastKind.error;   // rouges
      if (h < 55) return CvToastKind.warning;              // orangés, ambres
      if (h >= 90 && h < 170) return CvToastKind.success;  // verts
    }
    return CvToastKind.info;
  }
  if (icon == Icons.error_rounded || icon == Icons.error_outline_rounded ||
      icon == Icons.error_outline) {
    return CvToastKind.error;
  }
  if (icon == Icons.warning_amber_rounded || icon == Icons.warning_rounded ||
      icon == Icons.cloud_off_rounded || icon == Icons.wifi_off_rounded) {
    return CvToastKind.warning;
  }
  if (icon == Icons.check_circle_rounded || icon == Icons.check_rounded ||
      icon == Icons.done_rounded || icon == Icons.done_all_rounded) {
    return CvToastKind.success;
  }
  return CvToastKind.info;
}

/// Confirmation d'action destructive — ADAPTATEUR (même signature qu'avant) de
/// [CvConfirm.show] : [Annuler] (fantôme, focus initial) / [Confirmer] (danger si
/// `danger`, sinon accent). Feuille du bas sur téléphone, dialogue sur tablette / TV.
/// Renvoie true si l'utilisateur confirme. Évite les suppressions par fat-finger.
Future<bool> confirmGlass(
  BuildContext context, {
  required String title,
  String? message,
  String? confirmLabel,
  IconData icon = Icons.warning_amber_rounded,
  bool danger = true,
}) =>
    CvConfirm.show(
      context,
      title: title,
      message: message,
      confirmLabel: confirmLabel ?? tr('Confirmer'),
      icon: icon,
      destructive: danger,
    );

/// Texte repliable avec bouton « Voir plus / Voir moins » (synopsis).
class ExpandableText extends StatefulWidget {
  final String text;
  final int trimLines;
  final TextStyle? style;
  const ExpandableText(this.text, {super.key, this.trimLines = 4, this.style});

  @override
  State<ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<ExpandableText> {
  bool _exp = false;

  @override
  Widget build(BuildContext context) {
    final style = widget.style ?? const TextStyle(color: CV.text2, height: 1.6, fontSize: 14);
    return LayoutBuilder(builder: (ctx, c) {
      final tp = TextPainter(
        text: TextSpan(text: widget.text, style: style),
        maxLines: widget.trimLines,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: c.maxWidth);
      final overflows = tp.didExceedMaxLines;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          alignment: Alignment.topCenter,
          child: Text(
            widget.text,
            style: style,
            maxLines: _exp ? null : widget.trimLines,
            overflow: _exp ? TextOverflow.visible : TextOverflow.ellipsis,
          ),
        ),
        if (overflows)
          // Focalisable : « Voir plus » atteignable au D-pad (TV), anneau sans zoom.
          CvFocusable(
            onTap: () => setState(() => _exp = !_exp),
            radius: 8,
            focusScale: 1.0,
            semanticLabel: _exp ? tr('Voir moins') : tr('Voir plus'),
            child: Padding(
              padding: const EdgeInsets.only(top: 7, bottom: 2),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(_exp ? tr('Voir moins') : tr('Voir plus'),
                    style: const TextStyle(color: CV.accent, fontWeight: FontWeight.w800, fontSize: 13)),
                Icon(_exp ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: CV.accent, size: 18),
              ]),
            ),
          ),
      ]);
    });
  }
}

/// Une option d'un [GlassDropdown].
class GlassDropdownItem<T> {
  final T value;
  final String label;
  const GlassDropdownItem(this.value, this.label);
}

/// Menu déroulant — ADAPTATEUR (même signature qu'avant) du menu v3 [CvMenu] :
/// déclencheur « liste déroulante » + menu opaque ancré (s'ouvre vers le bas ou le haut
/// selon la place disponible ; feuille d'actions sur téléphone au-delà de 5 options).
///
/// Le menu est une VRAIE route (PopupRoute) et non plus un OverlayEntry : il a son
/// propre FocusScope (parcours au D-pad, l'option choisie prend le focus), le bouton
/// Retour le FERME au lieu de quitter la page, et sa position est bornée à l'écran
/// (plus de libellés rognés au bord droit).
class GlassDropdown<T> extends StatefulWidget {
  final T value;
  final List<GlassDropdownItem<T>> items;
  final ValueChanged<T> onChanged;
  final double menuMaxHeight;
  final bool autofocus;
  final FocusNode? focusNode;
  const GlassDropdown({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.menuMaxHeight = 320,
    this.autofocus = false,
    this.focusNode,
  });

  @override
  State<GlassDropdown<T>> createState() => _GlassDropdownState<T>();
}

class _GlassDropdownState<T> extends State<GlassDropdown<T>> {
  bool _open = false;

  String get _selectedLabel {
    for (final it in widget.items) {
      if (it.value == widget.value) return it.label;
    }
    return widget.items.isNotEmpty ? widget.items.first.label : '';
  }

  Future<void> _show() async {
    if (_open || widget.items.isEmpty) return;
    setState(() => _open = true);
    // Menu v3 (CvMenu) : ancré sous le déclencheur et borné à l'écran ; téléphone / TV
    // avec plus de 5 options → feuille d'actions. `context` = celui du déclencheur.
    final pick = await CvMenu.show<T>(
      context,
      items: [for (final it in widget.items) CvMenuItem<T>(it.value, it.label)],
      selected: widget.value,
      maxHeight: widget.menuMaxHeight,
    );
    if (!mounted) return;
    setState(() => _open = false);
    if (pick != null) widget.onChanged(pick.value);
  }

  @override
  Widget build(BuildContext context) {
    // Déclencheur façon « liste déroulante » v3 (§6.18) : champ surface-2, bord stroke-2,
    // chevron. Focus = anneau blanc + écart sombre (CvFocusable), TV : inversion blanche.
    final f = CvTokens.of(context).format;
    return CvFocusable(
      onTap: _show,
      radius: CvRadius.md,
      focusScale: CvFocusStyle.controlScaleFor(context),
      showRing: !f.isTv,
      halo: !f.isTv,
      autofocus: widget.autofocus,
      focusNode: widget.focusNode,
      semanticLabel: _selectedLabel,
      builder: (context, focused) {
        final inverted = f.isTv && focused;
        return AnimatedContainer(
          duration: CvMotion.of(context, CvMotion.fast),
          curve: CvMotion.standard,
          constraints: BoxConstraints(minHeight: CvSizes.buttonHeight(f)),
          padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4),
          decoration: BoxDecoration(
            color: inverted ? CvColors.cta : CvColors.surface2,
            borderRadius: CvRadius.brMd,
            border: Border.all(color: inverted ? CvColors.cta : CvColors.stroke2),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  _selectedLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: CvType.body(f).copyWith(
                      color: inverted ? CvColors.ctaInk : CvColors.text1, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: CvSpace.s2),
              AnimatedRotation(
                turns: _open ? 0.5 : 0,
                duration: CvMotion.of(context, CvMotion.base),
                child: Icon(Icons.expand_more_rounded,
                    color: inverted ? CvColors.ctaInk : CvColors.text2, size: CvSizes.iconMd),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Bouton principal / secondaire — ADAPTATEUR (même signature qu'avant) du bouton v3 :
/// `filled: true` → [CvButton.play] (BLANC, encre sombre : Lire, Reprendre…) ;
/// `filled: false` → [CvButton.secondary] (s'inverse en blanc au focus sur TV).
/// Focus : anneau blanc + écart sombre + halo (CvFocusable). Désactivé (`onTap == null`)
/// = estompé et hors du parcours au D-pad. `autofocus: true` sur l'action principale
/// d'un écran TV. Code neuf : CvButton directement.
class AccentButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool filled;
  final bool autofocus;
  final FocusNode? focusNode;
  const AccentButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.filled = true,
    this.autofocus = false,
    this.focusNode,
  });

  @override
  Widget build(BuildContext context) => filled
      ? CvButton.play(
          label: label,
          icon: icon,
          onPressed: onTap,
          autofocus: autofocus,
          focusNode: focusNode,
        )
      : CvButton.secondary(
          label: label,
          icon: icon,
          onPressed: onTap,
          autofocus: autofocus,
          focusNode: focusNode,
        );
}
