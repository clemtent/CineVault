import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'theme.dart';

export 'design/cv_cards.dart' show PosterCard, TopTenCard;

/// LANGAGE DE FOCUS UNIQUE de l'app (télécommande / clavier / manette) — v3
/// (DESIGN_SYSTEM §7) : ANNEAU BLANC 3 dp détaché de l'élément par un ÉCART SOMBRE
/// OPAQUE 2 dp, halo cyan derrière, zoom 1,06 (TV 1,08 ; contrôles 1,04 / TV 1,06).
/// Pourquoi blanc + écart sombre : un anneau cyan tombe à 1,98:1 sur une affiche claire ;
/// l'écart opaque garde l'anneau lisible sur N'IMPORTE QUELLE image.
/// Mouvement réduit : l'anneau reste, seul le zoom disparaît.
class CvFocusStyle {
  CvFocusStyle._();
  /// Zoom par défaut d'une carte (téléphone/tablette). Format réel : [scaleFor].
  static const double scale = 1.06;
  static const double pressedScale = CvMotion.pressScale; // appui (doigt ou OK enfoncé)
  static const double ringWidth = CvShadows.focusRingWidth; // 3
  static const double ringGap = CvShadows.focusGap;         // 2 = largeur de l'écart sombre
  static const Color ringColor = CvColors.focusRing;        // blanc
  static const Color gapColor = CvColors.focusGap;          // bg, OPAQUE
  static const Color haloColor = CvColors.focusGlow;        // accent @ 40 %
  static const double haloBlur = 24;
  static const Duration duration = CvMotion.fast;           // 120 ms
  static const Curve curve = CvMotion.standard;

  /// Zoom de focus d'une CARTE pour le format courant (1,06 / TV 1,08 ; 1 en
  /// mouvement réduit).
  static double scaleFor(BuildContext context) =>
      CvMotion.scaleOf(context, CvMotion.focusScaleCard(CvTokens.of(context).format));

  /// Zoom de focus d'un CONTRÔLE (bouton, chip, onglet) : 1,04 / TV 1,06.
  static double controlScaleFor(BuildContext context) =>
      CvMotion.scaleOf(context, CvMotion.focusScaleControl(CvTokens.of(context).format));

  /// Repère de focus (anneau blanc + écart sombre) pour qui dessine son propre repère
  /// (ex. Top 10 : l'anneau entoure l'affiche, pas le grand numéro). La boîte se pose à
  /// −(ringGap + ringWidth) autour de l'élément, rayon r + ringGap + ringWidth : la bande
  /// extérieure (3) est l'anneau blanc, la bande intérieure (2) l'écart sombre.
  /// `active` = false → transparent, même géométrie (l'animation reste fluide).
  /// ⚠️ `halo: true` seulement sur une boîte placée DERRIÈRE l'élément : une ombre sur
  /// une boîte transparente posée DEVANT voilerait tout son contenu.
  static Decoration ring({required double radius, required bool active, bool halo = false}) =>
      ShapeDecoration(
        shape: CvFocusRingBorder(
          borderRadius: BorderRadius.circular(radius),
          ringColor: active ? ringColor : Colors.transparent,
          gapColor: active ? gapColor : Colors.transparent,
        ),
        shadows: halo
            ? [BoxShadow(color: active ? haloColor : Colors.transparent, blurRadius: haloBlur)]
            : null,
      );
}

/// Forme « anneau de focus » v3 (à poser dans une ShapeDecoration) : bande EXTÉRIEURE
/// blanche ([ringWidth]) puis bande INTÉRIEURE sombre opaque ([gapWidth]), qui suivent
/// [borderRadius]. Interpolable par AnimatedContainer (ShapeBorder.lerp) : les couleurs
/// se fondent de/vers transparent. (Une BoxBorder personnalisée ne s'interpole PAS dans
/// une BoxDecoration : BoxBorder.lerp n'accepte que Border / BorderDirectional.)
class CvFocusRingBorder extends ShapeBorder {
  const CvFocusRingBorder({
    this.borderRadius = BorderRadius.zero,
    this.ringColor = CvFocusStyle.ringColor,
    this.gapColor = CvFocusStyle.gapColor,
    this.ringWidth = CvFocusStyle.ringWidth,
    this.gapWidth = CvFocusStyle.ringGap,
  });

  final BorderRadius borderRadius;
  final Color ringColor;
  final Color gapColor;
  final double ringWidth;
  final double gapWidth;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(ringWidth + gapWidth);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(borderRadius.toRRect(rect));

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(borderRadius.toRRect(rect).deflate(ringWidth + gapWidth));

  @override
  CvFocusRingBorder scale(double t) => CvFocusRingBorder(
      borderRadius: borderRadius * t,
      ringColor: ringColor,
      gapColor: gapColor,
      ringWidth: ringWidth * t,
      gapWidth: gapWidth * t);

  static CvFocusRingBorder _lerp(CvFocusRingBorder a, CvFocusRingBorder b, double t) =>
      CvFocusRingBorder(
        borderRadius: BorderRadius.lerp(a.borderRadius, b.borderRadius, t)!,
        ringColor: Color.lerp(a.ringColor, b.ringColor, t)!,
        gapColor: Color.lerp(a.gapColor, b.gapColor, t)!,
        ringWidth: a.ringWidth + (b.ringWidth - a.ringWidth) * t,
        gapWidth: a.gapWidth + (b.gapWidth - a.gapWidth) * t,
      );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) =>
      a is CvFocusRingBorder ? _lerp(a, this, t) : super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) =>
      b is CvFocusRingBorder ? _lerp(this, b, t) : super.lerpTo(b, t);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (ringColor.a == 0 && gapColor.a == 0) return; // hors focus : rien à peindre
    final RRect outer = borderRadius.toRRect(rect);
    final RRect mid = outer.deflate(ringWidth);
    final Paint p = Paint()..isAntiAlias = true;
    if (ringColor.a > 0) canvas.drawDRRect(outer, mid, p..color = ringColor);
    if (gapColor.a > 0 && gapWidth > 0) {
      canvas.drawDRRect(mid, mid.deflate(gapWidth), p..color = gapColor);
    }
  }

  @override
  bool operator ==(Object other) =>
      other is CvFocusRingBorder &&
      other.borderRadius == borderRadius &&
      other.ringColor == ringColor &&
      other.gapColor == gapColor &&
      other.ringWidth == ringWidth &&
      other.gapWidth == gapWidth;

  @override
  int get hashCode => Object.hash(borderRadius, ringColor, gapColor, ringWidth, gapWidth);
}

/// Touches qui « valident » l'élément focalisé : OK/centre du D-pad (select), Entrée,
/// Entrée du pavé, Espace, bouton A de manette.
final Set<LogicalKeyboardKey> _cvActivateKeys = {
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.space,
  LogicalKeyboardKey.gameButtonA,
};

/// ÉLÉMENT CLIQUABLE ACCESSIBLE À LA TÉLÉCOMMANDE — à utiliser À LA PLACE de
/// `GestureDetector(onTap: …)` pour tout ce qui se touche (un GestureDetector nu n'est
/// PAS focalisable : au D-pad, l'élément est sauté).
///
///  • Focalisable (parcours directionnel), `autofocus` / `focusNode` au choix.
///  • OK / Entrée / A → [onTap]. Si [onLongPress] est fourni : appui LONG sur OK
///    (≥ 550 ms) ou touche Menu → [onLongPress] (comme Android TV), appui court → [onTap]
///    au relâchement.
///  • Repère visuel unique ([CvFocusStyle]) : zoom + anneau + halo, UNIQUEMENT en
///    navigation clavier/télécommande (au doigt, rien ne reste « allumé » après un tap).
///  • Retour tactile : léger enfoncement au toucher.
///  • Sémantique « bouton » (TalkBack) + curseur main à la souris.
///
/// `builder` reçoit l'état focalisé pour adapter le rendu (fond plus clair…) ;
/// sinon `child`. `showRing: false` = zoom seul (l'enfant dessine son propre repère).
class CvFocusable extends StatefulWidget {
  final Widget? child;
  final Widget Function(BuildContext context, bool focused)? builder;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool autofocus;
  final FocusNode? focusNode;
  final bool enabled;
  /// Rayon des coins de l'ÉLÉMENT (l'anneau suit, décalé de [ringGap]).
  final double radius;
  /// Zoom au focus. null (défaut) = zoom CARTE du format courant (1,06 / TV 1,08) ;
  /// contrôles : `CvFocusStyle.controlScaleFor(context)`. Toujours 1 en mouvement réduit.
  final double? focusScale;
  final bool showRing;
  final double ringGap;
  final bool halo;
  final bool pressFeedback;
  final ValueChanged<bool>? onFocusChange;
  final String? semanticLabel;
  final HitTestBehavior behavior;

  const CvFocusable({
    super.key,
    this.child,
    this.builder,
    this.onTap,
    this.onLongPress,
    this.autofocus = false,
    this.focusNode,
    this.enabled = true,
    this.radius = 12,
    this.focusScale,
    this.showRing = true,
    this.ringGap = CvFocusStyle.ringGap,
    this.halo = true,
    this.pressFeedback = true,
    this.onFocusChange,
    this.semanticLabel,
    this.behavior = HitTestBehavior.opaque,
  }) : assert(child != null || builder != null, 'CvFocusable : child ou builder requis');

  @override
  State<CvFocusable> createState() => _CvFocusableState();
}

class _CvFocusableState extends State<CvFocusable> {
  FocusNode? _ownNode;
  FocusNode get _node => widget.focusNode ?? (_ownNode ??= FocusNode(debugLabel: 'CvFocusable'));

  bool _focused = false;
  bool _hover = false;
  bool _pressed = false;
  // Repère visible seulement en mode « clavier » (D-pad, manette, clavier) — pas au doigt.
  bool _keyboardMode = FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
  // Appui OK en cours DANS cet élément (un relâchement venu d'un appui commencé ailleurs,
  // ex. sur l'écran précédent qui vient d'ouvrir celui-ci, est ignoré).
  bool _keyDown = false;
  Timer? _longTimer;

  bool get _interactive => widget.enabled && (widget.onTap != null || widget.onLongPress != null);

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_onHighlightMode);
    _node.addListener(_onNodeChange);
  }

  @override
  void didUpdateWidget(covariant CvFocusable old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      (old.focusNode ?? _ownNode)?.removeListener(_onNodeChange);
      _node.addListener(_onNodeChange);
      _onNodeChange();
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_onHighlightMode);
    _node.removeListener(_onNodeChange);
    _longTimer?.cancel();
    _ownNode?.dispose();
    super.dispose();
  }

  // Repère = focus PROPRE de l'élément (hasPrimaryFocus), pas celui d'un descendant :
  // un mini-lecteur focalisable qui contient ses propres boutons (⏮ ⏯ ⏭) ne doit pas
  // s'allumer en entier quand c'est « lecture/pause » qui a le focus.
  void _onNodeChange() {
    final f = _node.hasPrimaryFocus;
    if (f != _focused && mounted) setState(() => _focused = f);
  }

  void _onHighlightMode(FocusHighlightMode m) {
    final k = m == FocusHighlightMode.traditional;
    if (k != _keyboardMode && mounted) setState(() => _keyboardMode = k);
  }

  void _setPressed(bool v) {
    if (_pressed != v && mounted) setState(() => _pressed = v);
  }

  void _activate() {
    if (!_interactive) return;
    widget.onTap?.call();
  }

  void _long() {
    if (!_interactive || widget.onLongPress == null) return;
    HapticFeedback.mediumImpact();
    widget.onLongPress!.call();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (!_interactive) return KeyEventResult.ignored;
    // Les touches REMONTENT la chaîne de focus : un OK pressé sur un bouton ENFANT
    // (ex. ⏯ du mini-lecteur) arriverait ici et ouvrirait l'élément parent à sa place.
    final k = e.logicalKey;
    // MENU concerne aussi la carte quand son bouton « Regarder » a le focus.
    // Le premier parent qui possède des actions l'intercepte une seule fois.
    if (k == LogicalKeyboardKey.contextMenu && widget.onLongPress != null) {
      if (e is KeyDownEvent) _long();
      return KeyEventResult.handled;
    }
    // OK reste réservé au bouton qui possède réellement le focus.
    if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
    if (!_cvActivateKeys.contains(k)) return KeyEventResult.ignored;
    if (e is KeyDownEvent) {
      _keyDown = true;
      _setPressed(true);
      if (widget.onLongPress == null) {
        // Pas d'appui long possible → on valide TOUT DE SUITE (réactivité native).
        _activate();
      } else {
        _longTimer?.cancel();
        _longTimer = Timer(const Duration(milliseconds: 550), () {
          _longTimer = null;
          _setPressed(false);
          _long();
        });
      }
      return KeyEventResult.handled;
    }
    if (e is KeyRepeatEvent) return KeyEventResult.handled; // OK maintenu : pas de rafale
    if (e is KeyUpEvent) {
      if (!_keyDown) return KeyEventResult.ignored;
      _keyDown = false;
      _setPressed(false);
      final t = _longTimer;
      if (t != null && t.isActive) {
        t.cancel();
        _longTimer = null;
        _activate(); // appui COURT (l'appui long n'a pas eu le temps de partir)
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final active = _focused && _keyboardMode && _interactive;
    final reduced = CvMotion.reduced(context);
    final focusScale = reduced ? 1.0 : (widget.focusScale ?? CvFocusStyle.scaleFor(context));
    // Élément « sans zoom » (lignes de menu, de réglage : focusScale 1) → pas de zoom au
    // survol non plus (règle « ligne », DESIGN_SYSTEM §7.1).
    final hoverScale = (widget.focusScale != null && widget.focusScale! <= 1.0) ? 1.0 : 1.03;
    final scale = active
        ? focusScale
        : (_pressed && widget.pressFeedback && !reduced)
            ? CvFocusStyle.pressedScale
            : (_hover && _interactive && !reduced ? hoverScale : 1.0);
    final dur = reduced ? Duration.zero : CvFocusStyle.duration;

    Widget content = widget.builder != null ? widget.builder!(context, active) : widget.child!;

    if (widget.showRing) {
      // Recette v3 (DESIGN_SYSTEM §7.3) : halo cyan DERRIÈRE, puis une seule boîte DEVANT
      // posée à −(écart + anneau) : bande intérieure sombre opaque (l'écart, `ringGap`)
      // + bande extérieure blanche de 3 dp. Visible sur une affiche blanche comme noire.
      final g = widget.ringGap + CvFocusStyle.ringWidth;
      content = Stack(
        clipBehavior: Clip.none,
        children: [
          // Halo DERRIÈRE l'élément (ne voile jamais son contenu), qui part de l'anneau.
          if (widget.halo)
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: dur,
                  curve: CvFocusStyle.curve,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(widget.radius),
                    boxShadow: [
                      BoxShadow(
                        color: active ? CvFocusStyle.haloColor : Colors.transparent,
                        blurRadius: CvFocusStyle.haloBlur,
                        spreadRadius: g,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          content,
          // Écart sombre + anneau blanc DEVANT, détachés du bord.
          Positioned(
            left: -g,
            top: -g,
            right: -g,
            bottom: -g,
            child: IgnorePointer(
              child: AnimatedContainer(
                duration: dur,
                curve: CvFocusStyle.curve,
                decoration: ShapeDecoration(
                  shape: CvFocusRingBorder(
                    borderRadius: BorderRadius.circular(widget.radius + g),
                    ringColor: active ? CvFocusStyle.ringColor : Colors.transparent,
                    gapColor: active ? CvFocusStyle.gapColor : Colors.transparent,
                    gapWidth: widget.ringGap,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    content = AnimatedScale(
      scale: scale,
      duration: dur,
      curve: CvFocusStyle.curve,
      child: content,
    );

    return Semantics(
      container: true, // un nœud par élément (deux boutons voisins ne fusionnent pas)
      button: true,
      enabled: _interactive,
      label: widget.semanticLabel,
      onTap: _interactive && widget.onTap != null ? _activate : null,
      onLongPress: _interactive && widget.onLongPress != null ? _long : null,
      child: Actions(
        // Invocation programmatique (Actions.invoke / accessibilité clavier).
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
            _activate();
            return null;
          }),
        },
        child: Focus(
          focusNode: _node,
          autofocus: widget.autofocus,
          canRequestFocus: _interactive,
          skipTraversal: !_interactive,
          onKeyEvent: _onKey,
          onFocusChange: (f) {
            if (!f) {
              // Perte du focus pendant un appui : on annule proprement.
              _keyDown = false;
              _longTimer?.cancel();
              _longTimer = null;
              _pressed = false;
            }
            // (_focused suit hasPrimaryFocus via _onNodeChange ; ici on rafraîchit l'appui.)
            if (mounted) setState(() {});
            widget.onFocusChange?.call(f);
          },
          child: MouseRegion(
            cursor: _interactive ? SystemMouseCursors.click : MouseCursor.defer,
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            child: GestureDetector(
              behavior: widget.behavior,
              onTap: _interactive && widget.onTap != null ? _activate : null,
              onLongPress: _interactive && widget.onLongPress != null ? _long : null,
              onTapDown: _interactive ? (_) => _setPressed(true) : null,
              onTapUp: _interactive ? (_) => _setPressed(false) : null,
              onTapCancel: _interactive ? () => _setPressed(false) : null,
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}

// PosterCard (v2) et TopTenCard (contour or) vivent désormais dans design/cv_cards.dart
// (lot A2, DESIGN_SYSTEM §6.2) : ré-exportés ici pour que les écrans qui importent
// widgets.dart continuent de compiler sans changement (mêmes noms, paramètres
// compatibles : `rating` est accepté mais ne s'affiche plus sur l'affiche, le bouton ⋮
// disparaît au profit de l'appui long / touche Menu).

/// Animation d'entrée : fondu + léger glissement vers le haut au montage.
class FadeInUp extends StatefulWidget {
  final Widget child;
  final int delayMs;
  const FadeInUp({super.key, required this.child, this.delayMs = 0});
  @override
  State<FadeInUp> createState() => _FadeInUpState();
}

class _FadeInUpState extends State<FadeInUp> {
  bool _shown = false;
  @override
  void initState() {
    super.initState();
    Future.delayed(Duration(milliseconds: widget.delayMs), () {
      if (mounted) setState(() => _shown = true);
    });
  }

  @override
  Widget build(BuildContext context) => AnimatedSlide(
        // Plus d'AnimatedOpacity : le fondu forçait un saveLayer PAR rangée → burst de
        // compositing quand ~50 rangées d'accueil se montent ensemble (jank au 1er paint sur
        // GPU faible). Le glissé seul (Transform.translate) ne coûte pas de saveLayer.
        offset: _shown ? Offset.zero : const Offset(0, 0.10),
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
        child: widget.child,
      );
}

class SectionTitle extends StatelessWidget {
  final String text;
  const SectionTitle(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12, top: 4),
        child: Text(text,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: CV.text)),
      );
}
