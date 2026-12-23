import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'cv_tokens.dart';
import 'cv_glass_surface.dart';

/// Même panneau flottant pour tous les lecteurs APK : bas au téléphone, côté ailleurs.
class CvPlayerPanel extends StatelessWidget {
  const CvPlayerPanel({
    super.key,
    required this.format,
    required this.size,
    required this.safe,
    required this.width,
    required this.child,
  });
  final CvFormat format;
  final Size size;
  final EdgeInsets safe;
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bottom = format.isPhone;
    final margin = format.isTv
        ? CvSpace.s6
        : bottom
        ? CvSpace.s3
        : CvSpace.s4;
    final insets = safe.add(EdgeInsets.all(margin));
    final available = math.max(0.0, size.height - insets.vertical);
    final panelWidth = math.min(
      width,
      math.max(0.0, size.width - insets.horizontal),
    );
    final height = bottom ? math.min(available, size.height * .85) : available;
    return Padding(
      padding: insets,
      child: Align(
        alignment: bottom ? Alignment.bottomCenter : Alignment.centerRight,
        heightFactor: bottom ? 1 : null,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: panelWidth,
            maxWidth: panelWidth,
            minHeight: bottom ? 0 : height,
            maxHeight: height,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: CvRadius.brXl,
              boxShadow: CvShadows.e3,
            ),
            child: ClipRRect(
              borderRadius: CvRadius.brXl,
              child: CvGlassSurface(
                panel: true,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: CvRadius.brXl,
                    border: Border.all(color: CvColors.stroke2),
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
