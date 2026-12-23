import '../i18n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'cv_components.dart';

/// Le volume propre au lecteur ; les touches volume de la TV restent natives.
class CvTvVolumeControl extends StatefulWidget {
  const CvTvVolumeControl({
    super.key,
    required this.value,
    required this.onChanged,
  });
  final double value;
  final ValueChanged<double> onChanged;

  @override
  State<CvTvVolumeControl> createState() => _CvTvVolumeControlState();
}

class _CvTvVolumeControlState extends State<CvTvVolumeControl> {
  late double _level = widget.value;

  @override
  void didUpdateWidget(CvTvVolumeControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _level = widget.value;
  }

  void _change(double next) {
    setState(() => _level = next.clamp(0, 1));
    widget.onChanged(_level);
  }

  @override
  Widget build(BuildContext context) {
    final value = _level;
    return Padding(
      padding: const EdgeInsets.all(CvSpace.s5),
      child: Focus(
        autofocus: true,
        debugLabel: 'volume du lecteur',
        onKeyEvent: (_, event) {
          final key = event.logicalKey;
          if (key != LogicalKeyboardKey.arrowLeft &&
              key != LogicalKeyboardKey.arrowRight) {
            return KeyEventResult.ignored;
          }
          if (event is! KeyUpEvent) {
            _change(
              _level + (key == LogicalKeyboardKey.arrowRight ? .05 : -.05),
            );
          }
          return KeyEventResult.handled;
        },
        child: Semantics(
          label: tr('Volume du lecteur'),
          value: '${(value * 100).round()} %',
          increasedValue: '${((value + .05).clamp(0, 1) * 100).round()} %',
          decreasedValue: '${((value - .05).clamp(0, 1) * 100).round()} %',
          onIncrease: () => _change(_level + .05),
          onDecrease: () => _change(_level - .05),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${(value * 100).round()} %',
                textAlign: TextAlign.center,
                style: CvType.headline(CvFormat.tv),
              ),
              const SizedBox(height: CvSpace.s5),
              LinearProgressIndicator(
                value: value,
                minHeight: CvSpace.s2,
                borderRadius: CvRadius.brPill,
                color: CvColors.text1,
                backgroundColor: CvColors.stroke2,
              ),
              const SizedBox(height: CvSpace.s4),
              Text(
                '← Diminuer · Augmenter →',
                textAlign: TextAlign.center,
                style: CvType.bodySm(CvFormat.tv),
              ),
              const SizedBox(height: CvSpace.s2),
              Text(
                tr('Niveau du lecteur, en complément du volume de ta télévision.'),
                textAlign: TextAlign.center,
                style: CvType.caption(CvFormat.tv),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
