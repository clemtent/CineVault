import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../i18n.dart';
import '../widgets.dart' show CvFocusable;
import 'cv_components.dart';

/// Saisons et liste virtualisée TV : ↓ entre dans les épisodes, ↑ revient aux saisons.
class CvTvEpisodeBrowser extends StatefulWidget {
  const CvTvEpisodeBrowser({
    super.key,
    required this.seasons,
    required this.season,
    required this.onSeason,
    required this.enabled,
    required this.itemExtent,
    required this.itemBuilder,
    this.initialIndex = 0,
  });
  final List<int> seasons;
  final int season, initialIndex;
  final ValueChanged<int> onSeason;
  final List<bool> enabled;
  final double itemExtent;
  final Widget Function(BuildContext, int, FocusNode) itemBuilder;

  @override
  State<CvTvEpisodeBrowser> createState() => _CvTvEpisodeBrowserState();
}

class _CvTvEpisodeBrowserState extends State<CvTvEpisodeBrowser> {
  late final ScrollController _scroll = ScrollController(
    initialScrollOffset:
        (widget.initialIndex - 1).clamp(0, widget.enabled.length) *
        widget.itemExtent,
  );
  final _seasons = <int, FocusNode>{}, _episodes = <String, FocusNode>{};
  int _generation = 0;
  int? _pendingSeason;
  bool _enterAfterSeason = false;
  FocusNode _season(int value) => _seasons.putIfAbsent(
    value,
    () => FocusNode(debugLabel: 'episodes-saison-$value'),
  );
  FocusNode _episode(int index) => _episodes.putIfAbsent(
    '${widget.season}:$index',
    () => FocusNode(debugLabel: 'episodes-${widget.season}-$index'),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusEpisode(widget.initialIndex.clamp(0, widget.enabled.length));
      }
    });
  }

  @override
  void didUpdateWidget(CvTvEpisodeBrowser old) {
    super.didUpdateWidget(old);
    if (old.season != widget.season) {
      _generation++;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_scroll.hasClients) _scroll.jumpTo(0);
        _pendingSeason = null;
        if (_enterAfterSeason) { _enterAfterSeason = false; _focusEpisode(0); }
      });
    }
  }

  void _focusEpisode(int index) {
    if (index < 0 || index >= widget.enabled.length) return;
    if (!widget.enabled[index]) {
      final next = widget.enabled.indexOf(true, index);
      if (next < 0) {
        _season(widget.season).requestFocus();
        return;
      }
      index = next;
    }
    final target = _episode(index), generation = ++_generation;
    if (_scroll.hasClients) {
      final pos = _scroll.position;
      final top = index * widget.itemExtent, bottom = top + widget.itemExtent;
      if (top < pos.pixels || bottom > pos.pixels + pos.viewportDimension) {
        _scroll.jumpTo(
          (top - widget.itemExtent).clamp(
            pos.minScrollExtent,
            pos.maxScrollExtent,
          ),
        );
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _generation && target.context != null) {
        target.requestFocus();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  KeyEventResult _rowKey(int index, KeyEvent event) {
    final up = event.logicalKey == LogicalKeyboardKey.arrowUp,
        down = event.logicalKey == LogicalKeyboardKey.arrowDown;
    if (!up && !down) return KeyEventResult.ignored;
    if (event is KeyUpEvent) return KeyEventResult.handled;
    var next = index + (down ? 1 : -1);
    while (next >= 0 && next < widget.enabled.length && !widget.enabled[next]) {
      next += down ? 1 : -1;
    }
    if (next < 0) {
      if (widget.seasons.length <= 1) return KeyEventResult.ignored;
      _season(widget.season).requestFocus();
    } else if (next < widget.enabled.length) {
      _focusEpisode(next);
    }
    return KeyEventResult.handled;
  }

  KeyEventResult _seasonKey(int value, KeyEvent event) {
    final key = event.logicalKey;
    if (![
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
    ].contains(key)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) return KeyEventResult.handled;
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_pendingSeason != null && _pendingSeason != widget.season) {
        _enterAfterSeason = true; // OK puis Bas reçus avant la nouvelle frame.
      } else { _focusEpisode(0); }
    } else {
      final index =
          (widget.seasons.indexOf(value) +
                  (key == LogicalKeyboardKey.arrowRight ? 1 : -1))
              .clamp(0, widget.seasons.length - 1);
      final node = _season(widget.seasons[index]);
      node.requestFocus();
      if (node.context != null) {
        Scrollable.ensureVisible(node.context!, duration: CvMotion.fast);
      }
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _scroll.dispose();
    for (final node in [..._seasons.values, ..._episodes.values]) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (widget.seasons.length > 1)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(
            horizontal: CvSpace.s5,
            vertical: CvSpace.s2,
          ),
          child: Row(
            children: [
              for (final season in widget.seasons)
                Padding(
                  padding: const EdgeInsets.only(right: CvSpace.s2),
                  child: Focus(
                    canRequestFocus: false,
                    onKeyEvent: (_, event) => _seasonKey(season, event),
                    child: CvFocusable(
                      focusNode: _season(season),
                      focusScale: 1,
                      halo: false,
                      showRing: false,
                      semanticLabel: season == 0
                          ? tr('Spéciaux')
                          : tr('Saison {s}', {'s': season}),
                      onTap: () {
                        _pendingSeason = season;
                        _enterAfterSeason = false;
                        widget.onSeason(season);
                      },
                      builder: (_, focused) => Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: CvSpace.s4,
                          vertical: CvSpace.s2,
                        ),
                        decoration: BoxDecoration(
                          color: focused
                              ? CvColors.cta
                              : season == widget.season
                              ? CvColors.accentSoft
                              : CvColors.fill1,
                          borderRadius: CvRadius.brPill,
                          border: Border.all(
                            color: season == widget.season
                                ? CvColors.accent
                                : CvColors.stroke2,
                          ),
                        ),
                        child: Text(
                          season == 0 ? tr('Spéciaux') : tr('Saison {s}', {'s': season}),
                          style: CvType.label(CvFormat.tv).copyWith(
                            color: focused ? CvColors.ctaInk : CvColors.text1,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(
          CvSpace.s5,
          CvSpace.s2,
          CvSpace.s5,
          CvSpace.s3,
        ),
        child: Text(
          CvLang.isEn && widget.enabled.length == 1
              ? tr('1 épisode · Saison {s}', {'s': widget.season})
              : tr('{n} épisodes · Saison {s}', {'n': widget.enabled.length, 's': widget.season}),
          style: CvType.caption(CvFormat.tv),
        ),
      ),
      Expanded(
        child: widget.enabled.isEmpty
            ? Center(
                child: Text(tr('Aucun épisode'), style: CvType.bodySm(CvFormat.tv)),
              )
            : ListView.builder(
                controller: _scroll,
                primary: false,
                itemExtent: widget.itemExtent,
                cacheExtent: widget.itemExtent * 3,
                padding: const EdgeInsets.only(bottom: CvSpace.s3),
                itemCount: widget.enabled.length,
                itemBuilder: (context, index) => Focus(
                  canRequestFocus: false,
                  onKeyEvent: (_, event) => _rowKey(index, event),
                  child: widget.itemBuilder(context, index, _episode(index)),
                ),
              ),
      ),
    ],
  );
}
