// Déplacement du focus à la télécommande (TV) : règles prévisibles, façon salon.
//
// Le choix « au plus proche » de Flutter cherche dans TOUT l'écran : → au bout des
// boutons du billboard sautait vers un filtre puis une carte d'une autre rangée, et ↑
// pouvait atterrir sur un bouton plus bas ou sur « Recherche » au lieu de la rangée
// du dessus. Ici :
//  • ←/→ restent sur la MÊME ligne (recouvrement vertical) ; en butée, rien ne bouge ;
//  • ↑/↓ passent à la rangée VOISINE (la plus proche dans ce sens), puis prennent
//    l'élément le mieux aligné horizontalement ;
//  • faire demi-tour (↓ puis ↑) ramène exactement sur l'élément de départ ;
//  • la recherche commence dans le groupe le plus proche (rangée, billboard…) et
//    s'élargit seulement s'il n'y a rien dans ce sens.
import 'package:flutter/widgets.dart';

abstract final class CvTvFocus {
  static FocusNode? _lastFrom, _lastTo;
  static TraversalDirection? _lastDir;

  static TraversalDirection _opposite(TraversalDirection d) => switch (d) {
        TraversalDirection.up => TraversalDirection.down,
        TraversalDirection.down => TraversalDirection.up,
        TraversalDirection.left => TraversalDirection.right,
        TraversalDirection.right => TraversalDirection.left,
      };

  static bool _isGroup(FocusNode n) {
    final ctx = n.context;
    if (ctx is! Element) return false;
    var group = false;
    ctx.visitAncestorElements((e) {
      group = e.widget is FocusTraversalGroup;
      return false;
    });
    return group;
  }

  static bool _usable(FocusNode n) =>
      n.context != null && n.canRequestFocus && !n.skipTraversal && n is! FocusScopeNode && !n.rect.isEmpty;

  /// [c] est-il dans la direction [d] par rapport à [r] ?
  static bool _ahead(Rect r, Rect c, TraversalDirection d) => switch (d) {
        TraversalDirection.down => c.center.dy > r.center.dy + 1 && c.top > r.top + 1,
        TraversalDirection.up => c.center.dy < r.center.dy - 1 && c.bottom < r.bottom - 1,
        TraversalDirection.right => c.center.dx > r.center.dx + 1 && c.left > r.left + 1,
        TraversalDirection.left => c.center.dx < r.center.dx - 1 && c.right < r.right - 1,
      };

  static double _overlap(double a0, double a1, double b0, double b1) =>
      (a1 < b1 ? a1 : b1) - (a0 > b0 ? a0 : b0);

  static FocusNode? _pick(Rect r, List<FocusNode> cands, TraversalDirection d) {
    final ahead = <FocusNode>[for (final c in cands) if (_ahead(r, c.rect, d)) c];
    if (ahead.isEmpty) return null;
    if (d == TraversalDirection.left || d == TraversalDirection.right) {
      // Même ligne seulement : recouvrement vertical d'au moins un tiers du plus petit.
      FocusNode? best;
      double bestGap = double.infinity, bestDy = double.infinity;
      for (final c in ahead) {
        final cr = c.rect;
        final minH = cr.height < r.height ? cr.height : r.height;
        if (_overlap(r.top, r.bottom, cr.top, cr.bottom) < minH / 3) continue;
        final gap = d == TraversalDirection.right ? cr.left - r.right : r.left - cr.right;
        final g = gap < 0 ? 0.0 : gap;
        final dy = (cr.center.dy - r.center.dy).abs();
        if (g < bestGap - 0.5 || ((g - bestGap).abs() <= 0.5 && dy < bestDy)) {
          best = c;
          bestGap = g;
          bestDy = dy;
        }
      }
      return best;
    }
    // ↑/↓ : rangée voisine = bord le plus proche dans ce sens (± la moitié de sa hauteur).
    final down = d == TraversalDirection.down;
    FocusNode? edgeNode;
    for (final c in ahead) {
      final e = down ? c.rect.top : c.rect.bottom;
      if (edgeNode == null || (down ? e < edgeNode.rect.top : e > edgeNode.rect.bottom)) edgeNode = c;
    }
    final er = edgeNode!.rect;
    final tol = (er.height / 2).clamp(12.0, 120.0);
    final edge = down ? er.top : er.bottom;
    FocusNode? best;
    double bestScore = double.infinity;
    for (final c in ahead) {
      final cr = c.rect;
      final e = down ? cr.top : cr.bottom;
      if ((e - edge).abs() > tol) continue;
      // Alignement horizontal : recouvrement = 0, sinon écart entre bords ; à égalité,
      // le plus proche du bord de la rangée.
      final ov = _overlap(r.left, r.right, cr.left, cr.right);
      final score = (ov > 0 ? -ov / (cr.width + 1) : (cr.center.dx - r.center.dx).abs()) + (e - edge).abs() / 1000;
      if (score < bestScore) {
        best = c;
        bestScore = score;
      }
    }
    return best;
  }

  /// Déplace le focus depuis [current] dans la direction [d]. false = rien dans ce sens.
  static bool move(FocusNode current, TraversalDirection d) {
    final scope = current.nearestScope;
    if (scope == null || current.context == null) return false;
    final all = <FocusNode>[for (final n in scope.traversalDescendants) if (n != current && _usable(n)) n];
    if (all.isEmpty) return false;
    final r = current.rect;
    // Demi-tour : retour exact sur l'élément de départ s'il est toujours là.
    final back = _lastFrom;
    if (_lastTo == current && _lastDir == _opposite(d) && back != null && all.contains(back) && _ahead(r, back.rect, d)) {
      return _go(current, back, d);
    }
    final containers = <FocusNode>[
      for (final a in current.ancestors)
        if (a == scope) a else if (_isGroup(a)) a,
    ];
    if (containers.isEmpty || containers.last != scope) containers.add(scope);
    for (final container in containers) {
      final cands = container == scope ? all : [for (final n in all) if (n.ancestors.contains(container)) n];
      final found = _pick(r, cands, d);
      if (found != null) return _go(current, found, d);
    }
    return false;
  }

  static bool _go(FocusNode from, FocusNode to, TraversalDirection d) {
    _lastFrom = from;
    _lastTo = to;
    _lastDir = d;
    FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
      to,
      alignmentPolicy: d == TraversalDirection.up || d == TraversalDirection.left
          ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
          : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
    return true;
  }
}

/// Remplace l'action « flèche = focus voisin » de l'application (TV seulement). Les
/// champs de texte gardent le comportement standard.
class CvTvDirectionalFocusAction extends DirectionalFocusAction {
  CvTvDirectionalFocusAction();

  @override
  void invoke(DirectionalFocusIntent intent) {
    final p = primaryFocus;
    if (p == null) return;
    if (p.context?.findAncestorWidgetOfExactType<EditableText>() != null || p.context?.widget is EditableText) {
      super.invoke(intent);
      return;
    }
    CvTvFocus.move(p, intent.direction);
  }
}

/// Pose [CvTvDirectionalFocusAction] pour tout ce qui est dessous (routes comprises
/// quand il enveloppe le Navigator, ex. `MaterialApp.builder`).
class CvTvFocusActions extends StatelessWidget {
  const CvTvFocusActions({super.key, required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => enabled
      ? Actions(actions: <Type, Action<Intent>>{DirectionalFocusIntent: CvTvDirectionalFocusAction()}, child: child)
      : child;
}
