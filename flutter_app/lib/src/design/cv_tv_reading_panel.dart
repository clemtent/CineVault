import '../i18n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'cv_tokens.dart';

/// Texte long lisible à la télécommande ; le bord haut rend la main à Fermer.
class CvTvReadingPanel extends StatefulWidget {
  const CvTvReadingPanel({
    super.key,
    required this.title,
    this.subtitle = '',
    this.overview = '',
    this.facts = const [],
  });
  final String title, subtitle, overview;
  final List<(String, String)> facts;
  @override
  State<CvTvReadingPanel> createState() => _CvTvReadingPanelState();
}

class _CvTvReadingPanelState extends State<CvTvReadingPanel> {
  final _scroll = ScrollController();
  final _focus = FocusNode(debugLabel: 'lecture des informations');
  bool _focused = false;
  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (![
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowDown,
          LogicalKeyboardKey.pageUp,
          LogicalKeyboardKey.pageDown,
        ].contains(key) ||
        !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final up =
        key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.pageUp;
    if (up && _scroll.offset <= 1) return KeyEventResult.ignored;
    if (event is! KeyUpEvent) {
      final step =
          key == LogicalKeyboardKey.pageDown || key == LogicalKeyboardKey.pageUp
          ? _scroll.position.viewportDimension * .8
          : 80.0;
      _scroll.animateTo(
        (_scroll.offset + (up ? -step : step)).clamp(
          0,
          _scroll.position.maxScrollExtent,
        ),
        duration: CvMotion.of(context, CvMotion.fast),
        curve: CvMotion.standard,
      );
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _focus,
    autofocus: true,
    onKeyEvent: _key,
    onFocusChange: (value) => setState(() => _focused = value),
    child: AnimatedContainer(
      duration: CvMotion.of(context, CvMotion.fast),
      margin: const EdgeInsets.all(CvSpace.s3),
      decoration: BoxDecoration(
        borderRadius: CvRadius.brMd,
        border: Border.all(
          color: _focused ? CvColors.stroke3 : CvColors.stroke1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(CvSpace.s3),
            child: Text(
              tr('↑ ↓ Faire défiler · Retour Fermer'),
              style: CvType.caption(CvFormat.tv),
            ),
          ),
          Expanded(
            child: Scrollbar(
              controller: _scroll,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(
                  CvSpace.s4,
                  0,
                  CvSpace.s5,
                  CvSpace.s5,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.title, style: CvType.titleLg(CvFormat.tv)),
                    if (widget.subtitle.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: CvSpace.s2),
                        child: Text(
                          widget.subtitle,
                          style: CvType.bodySm(CvFormat.tv),
                        ),
                      ),
                    if (widget.overview.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: CvSpace.s5),
                        child: Text(
                          widget.overview,
                          style: CvType.body(CvFormat.tv),
                        ),
                      ),
                    for (final fact in widget.facts.where(
                      (fact) => fact.$2.trim().isNotEmpty,
                    ))
                      Padding(
                        padding: const EdgeInsets.only(top: CvSpace.s4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(fact.$1, style: CvType.caption(CvFormat.tv)),
                            const SizedBox(height: CvSpace.s1),
                            Text(fact.$2, style: CvType.body(CvFormat.tv)),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
