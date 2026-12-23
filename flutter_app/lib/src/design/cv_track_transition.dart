import 'package:flutter/material.dart';

import 'cv_tokens.dart';

/// Moves the artwork or metadata with the playback direction.
class CvTrackTransition extends StatefulWidget {
  const CvTrackTransition({
    super.key,
    required this.trackId,
    required this.forward,
    required this.child,
  });

  final String trackId;
  final bool forward;
  final Widget child;

  @override
  State<CvTrackTransition> createState() => _CvTrackTransitionState();
}

class _CvTrackTransitionState extends State<CvTrackTransition>
    with SingleTickerProviderStateMixin {
  late final AnimationController _progress;
  Widget? _outgoing;
  double _direction = 1;

  @override
  void initState() {
    super.initState();
    _progress = AnimationController(vsync: this, duration: CvMotion.slow)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed && _outgoing != null) {
          setState(() => _outgoing = null);
        }
      });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (CvMotion.reduced(context)) {
      _progress.stop();
      _outgoing = null;
    }
  }

  @override
  void didUpdateWidget(covariant CvTrackTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.trackId == oldWidget.trackId || CvMotion.reduced(context)) {
      return;
    }
    _outgoing = oldWidget.child;
    _direction = widget.forward ? 1 : -1;
    _progress.forward(from: 0);
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final outgoing = _outgoing;
    if (outgoing == null) return widget.child;
    final motion = _progress.drive(CurveTween(curve: CvMotion.standard));
    final offset = .18 * _direction;
    return ClipRect(
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          ExcludeSemantics(
            child: ExcludeFocus(
              child: IgnorePointer(
                child: SlideTransition(
                  position: motion.drive(
                    Tween(begin: Offset.zero, end: Offset(-offset, 0)),
                  ),
                  child: FadeTransition(
                    opacity: ReverseAnimation(motion),
                    child: outgoing,
                  ),
                ),
              ),
            ),
          ),
          SlideTransition(
            position: motion.drive(
              Tween(begin: Offset(offset, 0), end: Offset.zero),
            ),
            child: FadeTransition(opacity: motion, child: widget.child),
          ),
        ],
      ),
    );
  }
}

/// Keeps the full title available when it exceeds its allotted lines.
class CvTrackTitle extends StatelessWidget {
  const CvTrackTitle(this.title, {super.key, this.style, this.maxLines = 1});

  final String title;
  final TextStyle? style;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      title,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        if (!bounds.hasBoundedWidth || title.isEmpty) return text;
        final measure = TextPainter(
          text: TextSpan(
            text: title,
            style: DefaultTextStyle.of(context).style.merge(style),
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: maxLines,
          ellipsis: '\u2026',
        )..layout(maxWidth: bounds.maxWidth);
        final overflow = measure.didExceedMaxLines;
        measure.dispose();
        return overflow
            ? Tooltip(
                message: title,
                waitDuration: CvMotion.hero,
                excludeFromSemantics: true,
                child: text,
              )
            : text;
      },
    );
  }
}
