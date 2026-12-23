// Pause éditoriale du web : colonne sur l'image figée, sans flouter la vidéo.
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../i18n.dart';
import 'cv_cards.dart';
import 'cv_components.dart';

class CvPlayerPause extends StatelessWidget {
  const CvPlayerPause({super.key, required this.title, required this.onResume,
    required this.position, required this.duration, this.artUrl = '', this.titleArt,
    this.meta = '', this.subtitle = '', this.overview = '', this.kind = 'Film',
    this.onSeek, this.onRestart, this.onEpisodes, this.resumeFocus, this.timelineFocus,
    this.onTimelineKey, this.restartFocus, this.episodesFocus, this.insets = EdgeInsets.zero});
  final String title, artUrl, meta, subtitle, overview, kind;
  final Widget? titleArt;
  final int position, duration;
  final VoidCallback onResume;
  final VoidCallback? onRestart, onEpisodes;
  final ValueChanged<int>? onSeek;
  final FocusNode? resumeFocus;
  final FocusNode? timelineFocus;
  final FocusOnKeyEventCallback? onTimelineKey;
  final FocusNode? restartFocus, episodesFocus;
  final EdgeInsets insets;

  static String clock(int seconds) {
    final v = math.max(0, seconds), h = v ~/ 3600, m = (v % 3600) ~/ 60, s = v % 60;
    return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}' : '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
    final f = CvTokens.of(context).format;
    final compact = box.maxHeight < CvBreakpoints.medium;
    final portrait = box.maxHeight > box.maxWidth;
    final horizontal = compact && box.maxWidth >= CvBreakpoints.medium;
    final pad = f.isTv ? CvSpace.s6 : CvSpace.s4;
    final artW = compact ? CvCinema.pauseArtCompact : CvCinema.pauseArt;
    final gap = compact ? CvSpace.s3 : CvSpace.s5;
    final contentW = horizontal ? box.maxWidth - insets.horizontal - 2 * pad
        : math.min(portrait ? box.maxWidth : box.maxWidth * .46, CvCinema.pauseColumn);
    final header = Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      if (artUrl.isNotEmpty) ...[
        SizedBox(width: artW, height: artW * 1.5, child: ClipRRect(borderRadius: CvRadius.brSm,
          child: CvNetworkArt(url: artUrl, title: title, logicalWidth: artW))),
        SizedBox(width: gap),
      ],
      Expanded(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('{kind} · EN PAUSE', {'kind': tr(kind)}).toUpperCase(), style: CvType.overline(f).copyWith(color: CvColors.accent)),
        const SizedBox(height: CvSpace.s2),
        titleArt ?? Text(title, maxLines: compact ? 2 : 3, overflow: TextOverflow.ellipsis, style: CvCinema.pauseTitle(f)),
        if (meta.isNotEmpty) ...[const SizedBox(height: CvSpace.s2), Text(meta, style: CvType.bodySm(f).copyWith(color: CvColors.text2))],
        if (subtitle.isNotEmpty) ...[const SizedBox(height: CvSpace.s2), Text(subtitle,
          maxLines: compact ? 2 : 3, overflow: TextOverflow.ellipsis, style: CvType.title(f))],
      ])),
    ]);
    final actions = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (duration > 0) ...[
        _PauseTimeline(position: position, duration: duration, onSeek: onSeek,
          focusNode: timelineFocus, onKeyEvent: onTimelineKey),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(clock(position), style: CvType.caption(f)),
          Text(clock(duration), style: CvType.caption(f)),
        ]),
        const SizedBox(height: CvSpace.s1),
        Align(alignment: Alignment.centerRight, child: Text(tr('Reste {d}', {'d': cvDurationLabel(((duration - position).clamp(0, duration) / 60).ceil())}),
            style: CvType.caption(f).copyWith(color: CvColors.text2))),
        SizedBox(height: gap),
      ],
      CvButton.play(label: tr('Reprendre'), size: compact ? CvButtonSize.md : CvButtonSize.lg,
        expand: true, onPressed: onResume, focusNode: resumeFocus, semanticLabel: tr('Reprendre {title}', {'title': title})),
      const SizedBox(height: CvSpace.s2),
      Wrap(spacing: CvSpace.s4, runSpacing: CvSpace.s1, children: [
        if (onRestart != null) CvButton.ghost(label: tr('Recommencer'), icon: Icons.replay_rounded,
          size: CvButtonSize.sm, focusNode: restartFocus, onPressed: onRestart),
        if (onEpisodes != null) CvButton.ghost(label: tr('Épisodes'), icon: Icons.video_library_outlined,
          size: CvButtonSize.sm, focusNode: episodesFocus, onPressed: onEpisodes),
      ]),
    ]);
    return DecoratedBox(decoration: BoxDecoration(gradient: portrait ? CvGradients.playerBottom : CvCinema.pauseVeil),
      child: Padding(padding: insets.add(EdgeInsets.all(pad)),
        child: Align(alignment: portrait ? Alignment.bottomLeft : Alignment.centerLeft,
          child: SizedBox(width: contentW, child: SingleChildScrollView(
            child: horizontal ? Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              Expanded(flex: 6, child: header), const SizedBox(width: CvSpace.s8), Expanded(flex: 5, child: actions),
            ]) : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              header,
              if (overview.isNotEmpty) ...[SizedBox(height: gap), Text(overview, maxLines: compact ? 2 : 4,
                overflow: TextOverflow.ellipsis, style: CvType.bodySm(f).copyWith(color: CvColors.text2))],
              SizedBox(height: gap), actions,
            ]),
          )))));
  });
}

/// Le glissement reste local ; le flux ne reçoit qu'un seul seek au relâchement.
class _PauseTimeline extends StatefulWidget {
  const _PauseTimeline({required this.position, required this.duration, this.onSeek, this.focusNode, this.onKeyEvent});
  final int position, duration;
  final ValueChanged<int>? onSeek;
  final FocusNode? focusNode;
  final FocusOnKeyEventCallback? onKeyEvent;
  @override
  State<_PauseTimeline> createState() => _PauseTimelineState();
}
class _PauseTimelineState extends State<_PauseTimeline> {
  double? _draft;
  bool _focused = false;
  @override
  Widget build(BuildContext context) {
    Widget slider = SliderTheme(
    data: SliderTheme.of(context).copyWith(trackHeight: _focused ? CvSpace.s2 : CvSpace.s1, activeTrackColor: CvColors.accent,
      inactiveTrackColor: CvColors.fill3, thumbColor: CvColors.accent, overlayShape: SliderComponentShape.noOverlay,
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: _focused ? CvSpace.s2 : CvSpace.s1 + 1)),
    child: Slider(value: (_draft ?? widget.position.toDouble()).clamp(0, widget.duration.toDouble()), max: widget.duration.toDouble(),
      semanticFormatterCallback: (v) => CvPlayerPause.clock(v.round()),
      onChanged: widget.onSeek == null ? null : (value) => setState(() => _draft = value),
      onChangeEnd: widget.onSeek == null ? null : (value) { setState(() => _draft = null); widget.onSeek!(value.round()); }),
    );
    if (widget.focusNode != null) {
      slider = Focus(focusNode: widget.focusNode, onKeyEvent: widget.onKeyEvent,
        onFocusChange: (value) => setState(() => _focused = value),
        child: ExcludeFocus(child: slider));
    }
    return slider;
  }
}
