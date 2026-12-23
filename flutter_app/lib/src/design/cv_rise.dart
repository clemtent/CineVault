import 'package:flutter/material.dart';
import 'cv_tokens.dart';

/// Apparition douce (fondu + légère montée), décalée selon [index].
/// Seuls les premiers éléments s'animent ; rien en « mouvement réduit ».
/// L'arbre garde la même forme avec ou sans animation : le focus et l'état de
/// [child] survivent quand [enabled] change.
class CvRise extends StatelessWidget {
  const CvRise({super.key, required this.child, this.index = 0, this.enabled = true});
  final Widget child;
  final int index;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final animate = enabled && index < 10 && !CvMotion.reduced(context);
    final wait = animate ? index * 40 : 0;
    final total = 340 + wait;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: animate ? 0 : 1, end: 1),
      duration: Duration(milliseconds: total),
      curve: Interval(wait / total, 1, curve: Curves.easeOutCubic),
      builder: (_, v, c) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset(0, 14 * (1 - v)), child: c),
      ),
      child: child,
    );
  }
}
