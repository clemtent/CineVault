import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../design/cv_cards.dart' show LandscapeCard;
import '../design/cv_sections.dart';
import '../i18n.dart';
import 'live_tv_screen.dart' show LiveLogo, LiveProgramImage, liveHm;
import 'player_screen.dart';

/// ENREGISTREMENTS de la TV en direct (contrat serveur /api/livetv/recordings) :
/// liste partagée (guide, onglet « Enregistrements », accueil), actions et lecture.
class LiveRecordings extends ChangeNotifier {
  LiveRecordings._();
  static final LiveRecordings instance = LiveRecordings._();

  List<Map<String, dynamic>> recordings = [];
  List<Map<String, dynamic>> rules = [];
  Map<String, dynamic> limits = {};
  bool available = true;
  bool loaded = false;
  Future<void>? _pending;

  /// Relit la liste (une seule requête à la fois).
  Future<void> load(Api api) => _pending ??= _load(api).whenComplete(() => _pending = null);

  Future<void> _load(Api api) async {
    final r = await api.liveRecordings();
    if (r == null) return;
    apply(r);
  }

  /// Applique une réponse du serveur (liste complète, aussi renvoyée par les actions).
  void apply(Map<String, dynamic> r) {
    if (r['recordings'] is! List) return;
    List<Map<String, dynamic>> maps(Object? l) =>
        [for (final e in (l as List? ?? const [])) if (e is Map) Map<String, dynamic>.from(e)];
    recordings = maps(r['recordings']);
    rules = maps(r['rules']);
    limits = r['limits'] is Map ? Map<String, dynamic>.from(r['limits'] as Map) : {};
    available = r['available'] != false;
    loaded = true;
    notifyListeners();
  }

  static String status(Map r) => '${r['status'] ?? ''}';
  static bool isActive(Map r) => status(r) == 'scheduled' || status(r) == 'recording';

  List<Map<String, dynamic>> byStatus(Set<String> s) =>
      [for (final r in recordings) if (s.contains(status(r))) r];

  /// Enregistrements terminés et lisibles, les plus récents d'abord.
  List<Map<String, dynamic>> get finished =>
      byStatus(const {'done'})..sort((a, b) => _n(b['start']).compareTo(_n(a['start'])));

  /// Enregistrement prévu / en cours pour cette émission de cette chaîne.
  Map<String, dynamic>? forProgram(String cid, Map p) {
    final s = _n(p['start']), e = _n(p['end']);
    for (final r in recordings) {
      if ('${r['cid']}' != cid || !isActive(r)) continue;
      final rs = _n(r['start']), re = _n(r['end']);
      if ((rs - s).abs() <= 600 || (rs < e && re > s && _fold('${r['title']}') == _fold('${p['title']}'))) return r;
    }
    return null;
  }

  /// Règle « toujours enregistrer » pour ce titre sur cette chaîne.
  Map<String, dynamic>? ruleFor(String cid, String title) {
    final t = _fold(title);
    for (final r in rules) {
      if ('${r['cid']}' == cid && _fold('${r['title']}') == t) return r;
    }
    return null;
  }
}

int _n(Object? v) => (v as num?)?.toInt() ?? 0;
String _fold(String s) => s.trim().toLowerCase();

const _months = ['janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', 'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.'];
const _wdays = ['lun.', 'mar.', 'mer.', 'jeu.', 'ven.', 'sam.', 'dim.'];

/// « aujourd’hui », « demain », « sam. 14 déc. ».
String recDay(num sec) {
  final d = DateTime.fromMillisecondsSinceEpoch(sec.toInt() * 1000);
  final now = DateTime.now();
  final diff = DateTime(d.year, d.month, d.day).difference(DateTime(now.year, now.month, now.day)).inDays;
  if (diff == 0) return tr('aujourd’hui');
  if (diff == 1) return tr('demain');
  if (diff == -1) return tr('hier');
  if (CvLang.isEn) return '${cvWeekdayName(d.weekday, short: true)} ${cvMonthName(d.month, short: true)} ${d.day}';
  return '${_wdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';
}

/// « 1 h 05 » / « 45 min ».
String recDuration(num seconds) {
  final m = (seconds / 60).round();
  if (m < 60) return '$m min';
  return tr('{h} h {mm}', {'h': m ~/ 60, 'mm': (m % 60).toString().padLeft(2, '0')});
}

String _gb(num bytes) {
  final g = bytes / (1024 * 1024 * 1024);
  if (CvLang.isEn) return g >= 10 ? '${g.round()} GB' : '${g.toStringAsFixed(1)} GB';
  return g >= 10 ? '${g.round()} ${CvLang.isEn ? 'GB' : 'Go'}' : '${g.toStringAsFixed(1).replaceAll('.', CvLang.isEn ? '.' : ',')} ${CvLang.isEn ? 'GB' : 'Go'}';
}

void _toastReply(BuildContext context, Map<String, dynamic> r, String okMsg, {IconData? icon}) {
  if (!context.mounted) return;
  if (r['ok'] == true) {
    LiveRecordings.instance.apply(r);
    CvToast.show(context, okMsg, kind: CvToastKind.success, icon: icon);
  } else {
    CvToast.show(context, '${r['error'] ?? tr('Impossible pour le moment. Réessaie.')}', kind: CvToastKind.error);
  }
}

/// « Enregistrer » une émission (ou toujours cette émission si [series]).
Future<void> recordProgram(BuildContext context, Api api, Map ch, Map p, {bool series = false}) async {
  final r = await api.liveRecord('${ch['id']}', p, series: series);
  if (!context.mounted) return;
  _toastReply(context, r,
      series
          ? tr('« {title} » sera toujours enregistrée sur {channel}', {'title': '${p['title']}', 'channel': '${ch['name']}'})
          : tr('Enregistrement programmé : {title}', {'title': '${p['title']}'}),
      icon: Icons.fiber_manual_record_rounded);
}

/// Annule (prévu), arrête (en cours, garde ce qui est enregistré) ou supprime (terminé).
Future<void> cancelRecording(BuildContext context, Api api, Map rec, {bool confirm = false}) async {
  final st = LiveRecordings.status(rec);
  if (confirm) {
    final ok = await CvConfirm.show(
      context,
      title: st == 'recording' ? tr('Arrêter l’enregistrement ?') : tr('Supprimer l’enregistrement ?'),
      message: st == 'recording'
          ? tr('Ce qui est déjà enregistré de « {title} » est gardé.', {'title': '${rec['title']}'})
          : tr('« {title} » sera effacé du serveur. Cette action est définitive.', {'title': '${rec['title']}'}),
      confirmLabel: st == 'recording' ? tr('Arrêter') : tr('Supprimer'),
      icon: st == 'recording' ? Icons.stop_rounded : Icons.delete_outline_rounded,
    );
    if (!ok || !context.mounted) return;
  }
  final r = await api.liveRecordingDelete('${rec['id']}');
  if (!context.mounted) return;
  _toastReply(
      context,
      r,
      st == 'scheduled'
          ? tr('Enregistrement annulé')
          : st == 'recording'
              ? tr('Enregistrement arrêté')
              : tr('Enregistrement supprimé'));
}

/// Arrête « toujours enregistrer » (les enregistrements déjà faits restent).
Future<void> stopRule(BuildContext context, Api api, Map rule) async {
  final r = await api.liveRuleDelete('${rule['id']}');
  if (!context.mounted) return;
  _toastReply(context, r, tr('« {title} » ne sera plus enregistrée', {'title': '${rule['title']}'}));
}

/// Lecture d'un enregistrement dans le lecteur habituel (pas en mode direct) : reprise à
/// la position sauvegardée (sauf [fromStart]) et sauvegarde de la position.
Future<void> playRecording(BuildContext context, Api api, Map rec, {bool fromStart = false}) async {
  final play = '${rec['play'] ?? ''}';
  if (play.isEmpty) {
    CvToast.show(context, tr('Cet enregistrement n’est pas encore lisible.'), kind: CvToastKind.warning);
    return;
  }
  final id = '${rec['id']}';
  final dur = _n(rec['end']) - _n(rec['start']);
  final pos = _n(rec['position']);
  final start = fromStart || LiveRecordings.status(rec) == 'recording' || (dur > 0 && pos > dur - 60) ? 0 : pos;
  await Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlayerScreen(
      streamUrl: api.liveRecordingUrl(play),
      title: '${rec['title']}',
      startAt: start,
      durationHint: dur > 0 ? dur : 0,
      onPositionSave: (s) => unawaited(api.liveRecordingProgress(id, s)),
    ),
  ));
  unawaited(LiveRecordings.instance.load(api));
}

/// Menu d'un enregistrement (OK / toucher / appui long).
Future<void> showRecordingMenu(BuildContext context, Api api, Map rec) async {
  final st = LiveRecordings.status(rec);
  final pos = _n(rec['position']);
  final pick = await CvMenu.show<String>(context, title: '${rec['title']}', hasSelection: false, items: [
    if (st == 'done') ...[
      CvMenuItem('play', pos > 30 ? (CvLang.isEn ? 'Resume' : 'Reprendre') : tr('Lire'), icon: Icons.play_arrow_rounded),
      if (pos > 30) CvMenuItem('start', tr('Lire depuis le début'), icon: Icons.replay_rounded),
    ],
    if (st == 'recording') ...[
      CvMenuItem('start', tr('Regarder depuis le début'), icon: Icons.play_arrow_rounded),
      CvMenuItem('del', tr('Arrêter l’enregistrement'), icon: Icons.stop_rounded, destructive: true),
    ],
    if (st == 'scheduled') CvMenuItem('del', tr('Annuler l’enregistrement'), icon: Icons.close_rounded, destructive: true),
    if (st == 'done' || st == 'failed' || st == 'processing')
      CvMenuItem('del', tr('Supprimer'), icon: Icons.delete_outline_rounded, destructive: true),
  ]);
  if (pick == null || !context.mounted) return;
  switch (pick.value) {
    case 'play':
      await playRecording(context, api, rec);
    case 'start':
      await playRecording(context, api, rec, fromStart: true);
    case 'del':
      await cancelRecording(context, api, rec, confirm: st != 'scheduled');
  }
}

/// Carte 16:9 d'un enregistrement terminé (accueil, onglet Enregistrements).
class RecordingCard extends StatelessWidget {
  const RecordingCard({super.key, required this.api, required this.rec, required this.width});
  final Api api;
  final Map<String, dynamic> rec;
  final double width;

  @override
  Widget build(BuildContext context) {
    final dur = _n(rec['end']) - _n(rec['start']);
    final pos = _n(rec['position']);
    return LandscapeCard(
      imageUrl: '${rec['image'] ?? ''}'.isNotEmpty ? '${rec['image']}' : '${rec['logo'] ?? ''}',
      fallbackImageUrl: '${rec['logo'] ?? ''}',
      fallbackIcon: Icons.fiber_manual_record_rounded,
      title: '${rec['title']}',
      subtitle: '${rec['channel']} · ${recDay(_n(rec['start']))} · ${recDuration(dur)}',
      width: width,
      progress: dur > 0 && pos > 30 ? pos / dur : 0,
      onTap: () => playRecording(context, api, rec),
      onLongPress: () => showRecordingMenu(context, api, rec),
    );
  }
}

/// Onglet « Enregistrements » de la TV en direct : en cours, à venir, séries suivies,
/// terminés et place utilisée.
class LiveRecordingsPanel extends StatefulWidget {
  const LiveRecordingsPanel({super.key, required this.api});
  final Api api;
  @override
  State<LiveRecordingsPanel> createState() => _LiveRecordingsPanelState();
}

class _LiveRecordingsPanelState extends State<LiveRecordingsPanel> {
  final _store = LiveRecordings.instance;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _store.load(widget.api);
    // l'état (prévu → en cours → terminé) bouge tout seul : relu chaque minute
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => _store.load(widget.api));
  }

  @override
  void dispose() {
    _timer?.cancel();
    _store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    if (!_store.loaded) return const CvSkeletonList(rows: 4, leading: 96);
    if (!_store.available) {
      return CvEmpty(
        icon: Icons.fiber_manual_record_rounded,
        title: tr('Enregistrements indisponibles'),
        message: tr('Le serveur n’a pas de dossier d’enregistrement configuré.'),
      );
    }
    final rec = _store.byStatus(const {'recording'});
    final next = _store.byStatus(const {'scheduled'})..sort((a, b) => _n(a['start']).compareTo(_n(b['start'])));
    final done = _store.finished;
    final other = _store.byStatus(const {'processing', 'failed'});
    final rules = _store.rules;
    final empty = rec.isEmpty && next.isEmpty && done.isEmpty && other.isEmpty && rules.isEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _gauge(f),
      if (empty)
        CvEmpty(
          icon: Icons.fiber_manual_record_rounded,
          title: tr('Aucun enregistrement'),
          message: f.isTv
              ? tr('Dans le Guide TV, choisis une émission à venir puis « Enregistrer ».')
              : tr('Dans le Guide TV, touche une émission puis « Enregistrer ».'),
        ),
      if (rec.isNotEmpty) ...[
        CvSectionTitle(tr('En cours d’enregistrement'), subtitle: '${rec.length}'),
        for (final r in rec) _row(r, f),
      ],
      if (next.isNotEmpty) ...[
        CvSectionTitle(tr('À venir'), subtitle: '${next.length}'),
        for (final r in next) _row(r, f),
      ],
      if (rules.isNotEmpty) ...[
        CvSectionTitle(tr('Toujours enregistrées'), subtitle: '${rules.length}'),
        for (final r in rules) _ruleRow(r, f),
      ],
      if (done.isNotEmpty) ...[
        CvSectionTitle(tr('Mes enregistrements'), subtitle: '${done.length}'),
        _grid(done, f),
      ],
      if (other.isNotEmpty) ...[
        CvSectionTitle(tr('En préparation ou échoués'), subtitle: '${other.length}'),
        for (final r in other) _row(r, f),
      ],
      const SizedBox(height: CvSpace.s8),
    ]);
  }

  Widget _gauge(CvFormat f) {
    final l = _store.limits;
    final used = _n(l['used_bytes']), quota = _n(l['quota_bytes']);
    final maxN = _n(l['max_per_user']), sched = _n(l['scheduled']);
    final frac = quota > 0 ? (used / quota).clamp(0.0, 1.0).toDouble() : 0.0;
    return Container(
      margin: const EdgeInsets.only(bottom: CvSpace.s4),
      padding: const EdgeInsets.all(CvSpace.s3),
      decoration: BoxDecoration(
        color: CvColors.surface1,
        borderRadius: CvRadius.brMd,
        border: Border.all(color: CvColors.stroke1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.storage_rounded, size: CvSizes.iconMd, color: CvColors.text2),
          const SizedBox(width: CvSpace.s2),
          Expanded(
            child: Text(
              quota > 0
                  ? tr('Espace utilisé : {used} sur {quota}', {'used': _gb(used), 'quota': _gb(quota)})
                  : tr('Espace utilisé : {used}', {'used': _gb(used)}),
              style: CvType.label(f),
            ),
          ),
          if (maxN > 0 && !f.isPhone)
            Text(tr('{a} / {b} programmés', {'a': sched, 'b': maxN}), style: CvType.caption(f).copyWith(color: CvColors.text2)),
        ]),
        if (maxN > 0 && f.isPhone) ...[
          const SizedBox(height: CvSpace.s1),
          Text(tr('{a} / {b} enregistrements programmés', {'a': sched, 'b': maxN}),
              style: CvType.caption(f).copyWith(color: CvColors.text2)),
        ],
        if (quota > 0) ...[
          const SizedBox(height: CvSpace.s2),
          ClipRRect(
            borderRadius: CvRadius.brPill,
            child: LinearProgressIndicator(
              value: frac,
              minHeight: 6,
              color: frac > .9 ? CvColors.warning : CvColors.progress,
              backgroundColor: CvColors.stroke1,
            ),
          ),
        ],
        if (_n(l['timeshift_minutes']) > 0) ...[
          const SizedBox(height: CvSpace.s2),
          Text(tr('Retour en arrière sur le direct : jusqu’à {n} min', {'n': _n(l['timeshift_minutes'])}),
              style: CvType.caption(f).copyWith(color: CvColors.text3)),
        ],
      ]),
    );
  }

  Widget _art(Map r, double w) {
    final img = '${r['image'] ?? ''}';
    return ClipRRect(
      borderRadius: CvRadius.brSm,
      child: SizedBox(
        width: w,
        height: w * 9 / 16,
        child: Stack(fit: StackFit.expand, children: [
          LiveLogo('${r['logo'] ?? ''}', width: w, height: w * 9 / 16),
          if (img.isNotEmpty) LiveProgramImage(img, width: w),
        ]),
      ),
    );
  }

  Widget _row(Map<String, dynamic> r, CvFormat f) {
    final st = LiveRecordings.status(r);
    final s = _n(r['start']), e = _n(r['end']);
    final when = '${recDay(s)} · ${liveHm(s)} – ${liveHm(e)}';
    final (String label, CvTone tone) = switch (st) {
      'recording' => (tr('Enregistre'), CvTone.danger),
      'scheduled' => (tr('Prévu'), CvTone.neutral),
      'processing' => (tr('En préparation'), CvTone.warning),
      'failed' => (tr('Échec'), CvTone.danger),
      _ => ('', CvTone.neutral),
    };
    final err = '${r['error'] ?? ''}';
    return CvListRow(
      height: f.isTv ? 96 : 88,
      radius: CvRadius.sm,
      padding: const EdgeInsets.symmetric(vertical: CvSpace.s1),
      leading: _art(r, f.isTv ? 128 : 104),
      title: '${r['title']}',
      subtitleWidget: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text('${r['channel']} · $when',
            maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text2)),
        if (st == 'failed' && err.isNotEmpty)
          Text(err, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text3)),
        if (r['rule'] != null && '${r['rule']}'.isNotEmpty && st == 'scheduled')
          Text(tr('Toujours enregistrée'), style: CvType.caption(f).copyWith(color: CvColors.text3)),
      ]),
      trailing: label.isEmpty ? null : CvStatusPill(label, tone: tone, icon: st == 'recording' ? Icons.fiber_manual_record_rounded : null),
      onTap: () => st == 'recording' ? playRecording(context, widget.api, r, fromStart: true) : showRecordingMenu(context, widget.api, r),
      onLongPress: () => showRecordingMenu(context, widget.api, r),
    );
  }

  Widget _ruleRow(Map<String, dynamic> r, CvFormat f) => CvListRow(
        height: f.isTv ? 72 : 68,
        radius: CvRadius.sm,
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s1),
        leading: LiveLogo('${r['logo'] ?? ''}', width: 72, height: 44),
        title: '${r['title']}',
        subtitle: '${r['channel']} · ${tr('chaque diffusion')}',
        trailing: const Icon(Icons.repeat_rounded, color: CvColors.text3),
        onTap: () async {
          final ok = await CvConfirm.show(
            context,
            title: tr('Ne plus enregistrer « {title} » ?', {'title': '${r['title']}'}),
            message: tr('Les diffusions à venir ne seront plus enregistrées. Ce qui est déjà enregistré est gardé.'),
            confirmLabel: tr('Arrêter'),
            icon: Icons.repeat_rounded,
          );
          if (ok && mounted) await stopRule(context, widget.api, r);
        },
      );

  Widget _grid(List<Map<String, dynamic>> list, CvFormat f) {
    final cols = f.isTv ? 4 : (f.isTablet ? 3 : 2);
    return LayoutBuilder(builder: (context, c) {
      final gap = CvSpace.cardGap(f);
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(spacing: gap, runSpacing: gap + CvSpace.s2, children: [
        for (final r in list)
          SizedBox(
            width: w,
            height: LandscapeCard.extent(context, w),
            child: RecordingCard(api: widget.api, rec: r, width: w),
          ),
      ]);
    });
  }
}
