import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import '../theme.dart' show PerfMode;
import 'cv_tokens.dart';

/// Verre des panneaux du lecteur et de la navigation TV ; flou toujours borné.
class CvGlassSurface extends StatelessWidget {
  const CvGlassSurface({super.key, required this.child, this.panel = false});
  final Widget child;
  final bool panel;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: PerfMode.on,
    builder: (context, performance, _) {
      final surface = DecoratedBox(
        decoration: BoxDecoration(
          gradient: panel ? CvGradients.tvPanel : CvGradients.tvGlass,
          border: Border(
            bottom: BorderSide(color: CvColors.sheen),
            left: panel
                ? const BorderSide(color: CvColors.sheen)
                : BorderSide.none,
          ),
        ),
        child: child,
      );
      // Le mode performance garde la transparence et supprime seulement le flou.
      return ClipRect(
        child: performance
            ? surface
            : BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: panel ? 10 : 7,
                  sigmaY: panel ? 10 : 7,
                ),
                child: surface,
              ),
      );
    },
  );
}
