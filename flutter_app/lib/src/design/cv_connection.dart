import 'package:flutter/material.dart';

import 'cv_feedback.dart' show CvSheet;
import 'cv_tokens.dart';

/// Marque commune à la navigation et aux écrans de connexion.
class CvConnectionMark extends StatelessWidget {
  const CvConnectionMark({super.key});

  @override
  Widget build(BuildContext context) {
    final format = CvTokens.of(context).format;
    return Row(
      children: [
        Container(
          width: CvSpace.s10,
          height: CvSpace.s10,
          padding: const EdgeInsets.all(CvSpace.s2),
          decoration: CvDecorations.solid(
            color: CvColors.accentSoft,
            radius: CvRadius.md,
          ),
          child: Image.asset(
            'assets/cinevault-mark.png',
            excludeFromSemantics: true,
          ),
        ),
        const SizedBox(width: CvSpace.s3),
        Flexible(
          child: Text(
            'CinéVault',
            style: CvType.titleLg(format).copyWith(color: CvColors.text1),
          ),
        ),
      ],
    );
  }
}

class CvConnectionCard extends StatelessWidget {
  const CvConnectionCard({super.key, required this.child, this.backdrop});

  final Widget child;
  final Widget? backdrop;

  @override
  Widget build(BuildContext context) {
    final format = CvTokens.of(context).format;
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (backdrop case final art?)
            ExcludeSemantics(child: RepaintBoundary(child: art)),
          const DecoratedBox(
            decoration: BoxDecoration(gradient: CvGradients.connection),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.all(CvSpace.gutter(format)),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: CvSheet.sideWidth + CvSpace.s10,
                  ),
                  child: DecoratedBox(
                    decoration: CvDecorations.solid(radius: CvRadius.xl)
                        .copyWith(
                          border: Border.all(color: CvColors.stroke2),
                          boxShadow: CvShadows.e3,
                          gradient: CvGradients.painted,
                        ),
                    child: Padding(
                      padding: EdgeInsets.all(
                        format.isPhone ? CvSpace.s6 : CvSpace.s8,
                      ),
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
