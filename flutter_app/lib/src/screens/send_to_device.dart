import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../device_hub.dart';
import '../i18n.dart';
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import '../design/cv_sections.dart';
import '../theme.dart' show decodeCap;

IconData deviceIcon(String kind) {
  switch (kind) {
    case 'tv':
      return Icons.tv_rounded;
    case 'tablet':
      return Icons.tablet_mac_rounded;
    case 'web':
      return Icons.language_rounded;
    case 'pc':
      return Icons.desktop_windows_rounded;
    default:
      return Icons.smartphone_rounded;
  }
}

String kindLabel(String kind) {
  switch (kind) {
    case 'tv':
      return tr('Télé');
    case 'tablet':
      return tr('Tablette');
    case 'web':
      return tr('Navigateur');
    case 'pc':
      return 'PC';
    default:
      return tr('Téléphone');
  }
}

/// Feuille « Envoyer sur… » : liste les autres écrans du foyer en ligne et envoie
/// la lecture. En cas de succès, ouvre la télécommande. `overVideo: true` depuis le
/// lecteur (surface opaque, jamais de flou au-dessus d'une vidéo).
typedef ActivePlaybackTransfer = ({
  Map<String, dynamic> Function() snapshot,
  bool Function() current,
  Future<void> Function() hold,
  void Function() restore,
});

Future<Map<String, dynamic>?> showSendToDeviceSheet(BuildContext context,
    {required Map<String, dynamic> media, int position = 0, bool overVideo = false,
      ActivePlaybackTransfer? transfer}) {
  return CvSheet.show<Map<String, dynamic>>(
    context,
    title: tr('Envoyer sur un écran'),
    overVideo: overVideo,
    builder: (_) => _SendSheet(media: media, position: position, transfer: transfer),
  );
}

class _SendSheet extends StatefulWidget {
  final Map<String, dynamic> media;
  final int position;
  final ActivePlaybackTransfer? transfer;
  const _SendSheet({required this.media, required this.position, this.transfer});
  @override
  State<_SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends State<_SendSheet> {
  List<Map<String, dynamic>> _devices = [];
  bool _loading = true;
  String? _sending;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    List<Map<String, dynamic>> all = const [];
    try { all = await DeviceHub.instance.fetchDevices(); } catch (_) {}
    final me = DeviceHub.instance.deviceId;
    if (!mounted) return;
    setState(() {
      _devices = all.where((d) => d['online'] == true && d['device'] != me &&
          (widget.transfer != null ? d['is_self'] == true && d['handoff'] == true
              : d['kind'] != 'pc' && d['kind'] != 'web')).toList();
      _loading = false;
    });
  }

  Future<void> _sendTo(Map<String, dynamic> dev) async {
    setState(() => _sending = '${dev['device']}');
    final transfer = widget.transfer;
    final ok = transfer != null
        ? await DeviceHub.instance.sendHandoff('${dev['device']}', transfer.snapshot(),
            current: () => mounted && transfer.current(), hold: transfer.hold, restore: transfer.restore)
        : await DeviceHub.instance.sendCommand('${dev['device']}', {
      'action': 'play',
      'media': widget.media,
      'position': widget.position,
    });
    if (!mounted) return;
    final nav = Navigator.of(context);
    if (transfer != null) {
      if (ok) {
        nav.pop(dev);
      } else {
        CvToast.show(context, tr("Impossible de transférer la lecture sur cet écran"), kind: CvToastKind.error);
        setState(() => _sending = null);
      }
      return;
    }
    nav.pop();
    if (ok) {
      CvToast.show(context, tr('Lancé sur {name}', {'name': dev['name']}), kind: CvToastKind.success, icon: Icons.cast_connected_rounded);
      nav.push(MaterialPageRoute(builder: (_) => RemoteScreen(target: dev)));
    } else {
      CvToast.show(context, tr("Impossible : l'appareil ne répond pas"), kind: CvToastKind.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    if (_loading) return const CvSkeletonList(rows: 3, leading: 40, circle: true);
    if (_devices.isEmpty) {
      return CvEmpty(
        icon: Icons.devices_other_outlined,
        title: tr('Aucun autre écran en ligne'),
        message: tr('Ouvre CinéVault avec le même compte sur ton autre écran.'),
      );
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [
      for (var i = 0; i < _devices.length; i++)
        Builder(builder: (_) {
          final d = _devices[i];
          final busy = _sending == '${d['device']}';
          final now = d['now'] is Map ? Map<String, dynamic>.from(d['now'] as Map) : null;
          return CvListRow(
            autofocus: i == 0,
            radius: CvRadius.md,
            onTap: _sending != null ? null : () => _sendTo(d),
            leading: Container(
              width: 40, height: 40,
              decoration: const BoxDecoration(color: CvColors.surface3, shape: BoxShape.circle),
              child: Icon(deviceIcon('${d['kind']}'), color: CvColors.text1, size: CvSizes.iconMd),
            ),
            title: '${d['name']}',
            subtitle: now != null && '${now['title'] ?? ''}'.isNotEmpty
                ? tr('En cours : {title}', {'title': now['title']})
                : tr('{kind} · disponible', {'kind': kindLabel('${d['kind']}')}),
            trailing: Padding(
              padding: const EdgeInsets.only(right: CvSpace.s2),
              child: busy
                  ? const SizedBox.square(dimension: CvSizes.iconMd,
                      child: CircularProgressIndicator(strokeWidth: 2, color: CvColors.accent))
                  : Icon(Icons.play_arrow_rounded, color: CvColors.text2, size: f.isTv ? CvSizes.iconXl : CvSizes.iconLg),
            ),
          );
        }),
    ]);
  }
}

/// Télécommande : pilote un autre écran (lecture/pause, ±10 s, scrubber, suivant,
/// arrêt) en interrogeant son état toutes les 2 s.
class RemoteScreen extends StatefulWidget {
  final Map<String, dynamic> target;
  const RemoteScreen({super.key, required this.target});
  @override
  State<RemoteScreen> createState() => _RemoteScreenState();
}

class _RemoteScreenState extends State<RemoteScreen> {
  Timer? _poll;
  Map<String, dynamic> _dev = {};
  double? _dragValue;

  @override
  void initState() {
    super.initState();
    _dev = Map<String, dynamic>.from(widget.target);
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
    _refresh();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final all = await DeviceHub.instance.fetchDevices();
    final id = '${widget.target['device']}';
    final found = all.where((d) => d['device'] == id).toList();
    if (!mounted || found.isEmpty) return;
    setState(() => _dev = found.first);
  }

  Future<void> _cmd(Map<String, dynamic> c) =>
      DeviceHub.instance.sendCommand('${widget.target['device']}', c);

  Map<String, dynamic>? get _now =>
      _dev['now'] is Map ? Map<String, dynamic>.from(_dev['now'] as Map) : null;

  String _fmt(int s) {
    final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final now = _now;
    final playing = now?['playing'] == true;
    final pos = (now?['position'] as num?)?.toInt() ?? 0;
    final dur = (now?['duration'] as num?)?.toInt() ?? 0;
    final title = '${now?['title'] ?? '—'}';
    final poster = '${now?['poster'] ?? ''}';
    final online = _dev['online'] == true;
    final art = f.isTv ? 200.0 : 160.0;

    return Scaffold(
      backgroundColor: CvColors.bg,
      appBar: AppBar(
        title: Row(children: [
          Icon(deviceIcon('${_dev['kind']}'), color: CvColors.text2, size: CvSizes.iconMd),
          const SizedBox(width: CvSpace.s2),
          Expanded(child: Text('${_dev['name'] ?? tr('Écran')}', maxLines: 1, overflow: TextOverflow.ellipsis)),
        ]),
        actions: [
          CvIconButton(
            icon: Icons.chat_bubble_outline_rounded,
            tooltip: tr('Envoyer un message'),
            round: false,
            onPressed: online ? _sendMessage : null,
          ),
          SizedBox(width: CvSpace.gutter(f) - CvSpace.s2),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: CvSpace.gutter(f) + CvSpace.s2),
              child: Column(children: [
                const Spacer(),
                ClipRRect(
                  borderRadius: CvRadius.brLg,
                  child: poster.isNotEmpty
                      ? CachedNetworkImage(imageUrl: poster, width: art, height: art,
                          fit: BoxFit.cover, memCacheWidth: decodeCap(context, art),
                          errorWidget: (a, b, c) => _posterFallback(art))
                      : _posterFallback(art),
                ),
                const SizedBox(height: CvSpace.s6),
                Text(title, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: CvType.titleLg(f)),
                const SizedBox(height: CvSpace.s2),
                online
                    ? CvStatusPill(playing ? tr('En lecture') : tr('En pause'), tone: playing ? CvTone.accent : CvTone.neutral)
                    : CvStatusPill(tr('Hors ligne'), tone: CvTone.warning, icon: Icons.cloud_off_rounded),
                const SizedBox(height: CvSpace.s5),
                // Barre de position (seek au relâchement)
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    thumbShape: RoundSliderThumbShape(enabledThumbRadius: f.isTv ? 9 : 7),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
                    activeTrackColor: CvColors.accent,
                    inactiveTrackColor: CvColors.progressTrack,
                    thumbColor: CvColors.text1,
                  ),
                  child: Slider(
                    value: (_dragValue ?? (dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0)),
                    onChanged: dur > 0 ? (v) => setState(() => _dragValue = v) : null,
                    onChangeEnd: dur > 0
                        ? (v) {
                            _cmd({'action': 'seek', 'position': (v * dur).round()});
                            setState(() => _dragValue = null);
                          }
                        : null,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2),
                  child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text(_fmt(pos), style: CvType.playerTime(f).copyWith(color: CvColors.text2)),
                    Text(dur > 0 ? _fmt(dur) : '--:--', style: CvType.playerTime(f).copyWith(color: CvColors.text2)),
                  ]),
                ),
                const SizedBox(height: CvSpace.s4),
                // Contrôles 48 / 64 / 48
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  CvIconButton(icon: Icons.replay_10_rounded, tooltip: tr('Reculer de 10 s'), round: false, size: CvButtonSize.lg,
                      onPressed: () => _cmd({'action': 'seek', 'position': (pos - 10).clamp(0, dur == 0 ? 1 << 30 : dur)})),
                  CvIconButton(icon: Icons.skip_previous_rounded, tooltip: tr('Précédent'), round: false, size: CvButtonSize.lg,
                      onPressed: () => _cmd({'action': 'prev'})),
                  _bigCtrl(playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      () => _cmd({'action': playing ? 'pause' : 'resume'}), f),
                  CvIconButton(icon: Icons.skip_next_rounded, tooltip: tr('Suivant'), round: false, size: CvButtonSize.lg,
                      onPressed: () => _cmd({'action': 'next'})),
                  CvIconButton(icon: Icons.forward_10_rounded, tooltip: tr('Avancer de 10 s'), round: false, size: CvButtonSize.lg,
                      onPressed: () => _cmd({'action': 'seek', 'position': pos + 10})),
                ]),
                const SizedBox(height: CvSpace.s6),
                CvButton.danger(
                  label: tr('Arrêter la lecture'),
                  icon: Icons.stop_rounded,
                  onPressed: () async {
                    final ok = await CvConfirm.show(context, title: tr('Arrêter la lecture ?'),
                        message: tr("La lecture s'arrête sur {name}.", {'name': _dev['name'] ?? tr('cet écran')}), confirmLabel: tr('Arrêter'));
                    if (!ok) return;
                    _cmd({'action': 'stop'});
                    if (context.mounted) Navigator.of(context).maybePop();
                  },
                ),
                const Spacer(),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _posterFallback(double s) => Container(
        width: s, height: s, color: CvColors.surface2,
        child: const Icon(Icons.movie_outlined, color: CvColors.text3, size: 48),
      );

  // Lecture / pause : bouton BLANC 64 (action principale), focus initial.
  Widget _bigCtrl(IconData icon, VoidCallback onTap, CvFormat f) => CvFocusable(
        onTap: onTap,
        autofocus: true,
        radius: 40,
        focusScale: CvFocusStyle.controlScaleFor(context),
        semanticLabel: icon == Icons.pause_rounded ? tr('Pause') : tr('Lecture'),
        child: Container(
          width: f.isTv ? 80 : 64, height: f.isTv ? 80 : 64,
          decoration: const BoxDecoration(color: CvColors.cta, shape: BoxShape.circle),
          child: Icon(icon, color: CvColors.ctaInk, size: f.isTv ? 44 : 36),
        ),
      );

  Future<void> _sendMessage() async {
    final ctrl = TextEditingController();
    final text = await CvSheet.show<String>(
      context,
      title: tr("Message à l'écran"),
      builder: (c) => CvKeyboardInset(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: ctrl,
            autofocus: true,
            textInputAction: TextInputAction.send,
            onSubmitted: (v) => Navigator.of(c).pop(v),
            decoration: InputDecoration(hintText: tr('Ex. : Le souper est prêt !')),
          ),
          const SizedBox(height: CvSpace.s4),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            CvButton.ghost(label: tr('Annuler'), onPressed: () => Navigator.of(c).pop()),
            const SizedBox(width: CvSpace.s2),
            CvButton.accent(label: tr('Envoyer'), icon: Icons.send_rounded, onPressed: () => Navigator.of(c).pop(ctrl.text)),
          ]),
        ]),
      ),
    );
    ctrl.dispose();
    if (text != null && text.trim().isNotEmpty) {
      await _cmd({'action': 'message', 'text': text.trim(), 'seconds': 10});
      if (mounted) CvToast.show(context, tr('Message envoyé'), kind: CvToastKind.success);
    }
  }
}
