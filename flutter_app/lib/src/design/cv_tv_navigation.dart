// Navigation de salon : destinations toujours visibles, aucun panneau qui recouvre les films.
import '../i18n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets.dart' show CvFocusable;
import 'cv_nav.dart' show CvRailEntry;
import 'cv_tokens.dart';
import 'cv_glass_surface.dart';

class CvTvNavigation extends StatelessWidget {
  const CvTvNavigation({super.key, required this.entries, required this.onEnterContent});
  final List<CvRailEntry> entries;
  final VoidCallback onEnterContent;
  static const double height = 76; // capsule 52 dp + 12 dp au-dessus et au-dessous

  @override
  Widget build(BuildContext context) {
    final byId = {for (final entry in entries) entry.id: entry};
    final primary = ['sec0', 'sec1', 'sec2', 'sec6', 'sec5']
        .where(byId.containsKey).map((id) => byId[id]!).toList();
    return Semantics(
      label: tr('Navigation principale'), container: true,
      child: FocusTraversalGroup(
        policy: ReadingOrderTraversalPolicy(),
        child: Focus(
          skipTraversal: true, canRequestFocus: false,
          onKeyEvent: (node, event) {
            if (event is KeyUpEvent) return KeyEventResult.ignored;
            final key = event.logicalKey;
            if (key == LogicalKeyboardKey.arrowDown) {
              if (event is KeyDownEvent) onEnterContent();
            } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
              final buttons = node.traversalDescendants
                  .where((candidate) => candidate.context != null && candidate.canRequestFocus)
                  .toList()..sort((a, b) => a.rect.left.compareTo(b.rect.left));
              final index = buttons.indexWhere((button) => button.hasPrimaryFocus);
              final next = index + (key == LogicalKeyboardKey.arrowLeft ? -1 : 1);
              if (index >= 0 && next >= 0 && next < buttons.length) buttons[next].requestFocus();
            } else if (key != LogicalKeyboardKey.arrowUp) {
              return KeyEventResult.ignored;
            }
            return KeyEventResult.handled;
          },
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: CvSpace.s6, vertical: CvSpace.s3),
            child: DecoratedBox(decoration: BoxDecoration(borderRadius: CvRadius.brPill, boxShadow: CvShadows.e2),
              child: ClipRRect(borderRadius: CvRadius.brPill, child: CvGlassSurface(child: Container(
            height: height - 2 * CvSpace.s3,
            padding: const EdgeInsets.symmetric(horizontal: CvSpace.s6),
            child: Row(children: [
              ExcludeSemantics(child: DecoratedBox(
                decoration: CvDecorations.badgeSoft(CvColors.accentSoft, CvColors.stroke2),
                child: Padding(
                  padding: const EdgeInsets.all(CvSpace.s1),
                  child: Image.asset('assets/cinevault-mark.png', height: CvSpace.s5),
                ),
              )),
              const SizedBox(width: CvSpace.s3),
              if (byId['search'] != null) _entry(context, byId['search']!, iconOnly: true),
              const SizedBox(width: CvSpace.s3),
              for (final entry in primary) Expanded(child: _entry(context, entry)),
              const SizedBox(width: CvSpace.s3),
              if (byId['more'] != null) _entry(context, byId['more']!, iconOnly: true),
              const SizedBox(width: CvSpace.s2),
              if (byId['sec4'] != null) _entry(context, byId['sec4']!, iconOnly: true),
            ]),
          ))))),
        ),
      ),
    );
  }

  Widget _entry(BuildContext context, CvRailEntry entry, {bool iconOnly = false}) {
    const f = CvFormat.tv;
    final destination = entry.destination;
    return Semantics(selected: entry.selected, child: CvFocusable(
      key: ValueKey('tv-nav-${entry.id}'),
      focusNode: entry.focusNode, onTap: entry.onSelect,
      semanticLabel: destination.label, radius: CvRadius.sm,
      focusScale: 1, halo: false, showRing: false,
      builder: (context, focused) => AnimatedContainer(
        duration: CvMotion.of(context, CvMotion.fast), curve: CvMotion.standard,
        height: CvSpace.s10,
        padding: const EdgeInsets.symmetric(horizontal: CvSpace.s3),
        decoration: BoxDecoration(
          color: focused ? CvColors.focusRing
              : entry.selected ? CvColors.accentSoft : Colors.transparent,
          borderRadius: CvRadius.brSm,
          border: Border.all(color: !focused && entry.selected
              ? CvColors.accent.withValues(alpha: .3) : Colors.transparent),
        ),
        child: Stack(alignment: Alignment.center, children: [
          Center(child: iconOnly
          ? (entry.leading ?? Icon(destination.icon, size: CvSizes.iconMd,
              color: focused ? CvColors.accentInk : CvColors.text1))
          : FittedBox(fit: BoxFit.scaleDown, child: Text(destination.label,
              style: CvType.bodySm(f).copyWith(
                fontWeight: entry.selected || focused ? FontWeight.w700 : FontWeight.w500,
                color: focused ? CvColors.accentInk : entry.selected ? CvColors.accent : CvColors.text2))),
          ),
          if (entry.selected && !focused)
            Positioned(bottom: CvSpace.s1 - 1, child: Container(
              width: CvSpace.s4, height: 2,
              decoration: const BoxDecoration(color: CvColors.accent, borderRadius: CvRadius.brPill))),
        ]),
      ),
    ));
  }
}
