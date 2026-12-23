import '../i18n.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';

/// Avancement de l'analyse audio des génériques (intro / fin / scène post-générique).
/// Données via /api/admin/segments-status. Se rafraîchit tout seul toutes les 3 s.
class SegmentsStatusScreen extends StatefulWidget {
  const SegmentsStatusScreen({super.key});
  @override
  State<SegmentsStatusScreen> createState() => _SegmentsStatusScreenState();
}

class _SegmentsStatusScreenState extends State<SegmentsStatusScreen> {
  late final Api _api;
  Map<String, dynamic> _data = {};
  bool _loading = true;
  bool _inFlight = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _load(silent: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (_inFlight) return;
    _inFlight = true;
    if (!silent) setState(() => _loading = true);
    Map<String, dynamic> d = const {};
    try { d = await _api.segmentsStatus(); } catch (_) {}
    _inFlight = false;
    if (!mounted) return;
    // Sondage silencieux raté : on garde les derniers chiffres affichés.
    if (silent && d.isEmpty) return;
    setState(() { _data = d; _loading = false; });
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final total   = (_data['episodes_total'] as num?)?.toInt() ?? 0;
    final done    = (_data['episodes_analysed'] as num?)?.toInt() ?? 0;
    final percent = (_data['percent'] as num?)?.toDouble() ?? 0.0;
    final stats   = Map<String, dynamic>.from(_data['stats'] ?? {});
    final worker  = Map<String, dynamic>.from(_data['worker'] ?? {});
    final running = worker['running'] == true;
    final current = (worker['current'] ?? '').toString();

    return CvPage(
      title: tr('Analyse des génériques'),
      maxWidth: 820,
      actions: [
        CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Actualiser'), round: false, onPressed: () => _load()),
      ],
      children: _loading && _data.isEmpty
          ? [const CvSkeleton(height: 120, radius: CvRadius.lg), const SizedBox(height: CvSpace.s4),
              const CvSkeleton(height: 96, radius: CvRadius.lg)]
          : _data.isEmpty
              ? [
                  CvError(
                    title: tr('Progression indisponible'),
                    message: tr('Le serveur ne renvoie pas l\'état de l\'analyse. Il doit peut-être être relancé.'),
                    onRetry: () => _load(),
                  ),
                ]
              : [
                  _progressCard(done, total, percent, running, current, f),
                  _statsGrid(stats, f),
                  _sessionCard(worker, f),
                  _explain(f),
                ],
    );
  }

  Widget _progressCard(int done, int total, double percent, bool running, String current, CvFormat f) {
    return CvGroupCard(
      padding: EdgeInsets.all(CvSpace.padInner(f)),
      children: [
        Row(children: [
          Icon(running ? Icons.graphic_eq_rounded : Icons.check_circle_outline_rounded,
              color: running ? CvColors.accent : CvColors.watched, size: CvSizes.iconLg),
          const SizedBox(width: CvSpace.s3),
          Expanded(child: Text(running ? 'Analyse en cours' : 'En veille', style: CvType.title(f))),
          Text('${percent.toStringAsFixed(1).replaceAll('.', CvLang.isEn ? '.' : ',')} %',
              style: CvType.titleLg(f).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
        const SizedBox(height: CvSpace.s4),
        CvMeter(value: total > 0 ? done / total : 0, height: 8, color: CvColors.accent),
        const SizedBox(height: CvSpace.s3),
        Text(tr('{done} / {total} épisodes analysés', {'done': done, 'total': total}), style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
        if (running && current.isNotEmpty) ...[
          const SizedBox(height: CvSpace.s1),
          Text(tr('En ce moment : {current}', {'current': current}), maxLines: 2, overflow: TextOverflow.ellipsis,
              style: CvType.caption(f).copyWith(color: CvColors.text3)),
        ],
      ],
    );
  }

  Widget _statsGrid(Map<String, dynamic> s, CvFormat f) {
    final tiles = [
      CvStatTile(value: '${(s['intro'] as num?)?.toInt() ?? 0}', label: tr('Intros'), icon: Icons.first_page_rounded, compact: true),
      CvStatTile(value: '${(s['credits'] as num?)?.toInt() ?? 0}', label: tr('Génériques'), icon: Icons.last_page_rounded, compact: true),
      CvStatTile(value: '${(s['post_credits'] as num?)?.toInt() ?? 0}', label: tr('Scènes cachées'), icon: Icons.movie_filter_outlined, compact: true),
      CvStatTile(value: '${(s['recap'] as num?)?.toInt() ?? 0}', label: tr('Récaps'), icon: Icons.replay_rounded, compact: true),
    ];
    final cols = f.isPhone ? 2 : 4;
    return Padding(
      padding: EdgeInsets.only(bottom: CvSpace.rowGap(f) / 2),
      child: LayoutBuilder(builder: (context, c) {
        final gap = CvSpace.cardGap(f);
        final w = (c.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(spacing: gap, runSpacing: gap, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
      }),
    );
  }

  Widget _sessionCard(Map<String, dynamic> w, CvFormat f) {
    String n(dynamic v) => '${(v as num?)?.toInt() ?? 0}';
    return CvGroupCard(
      title: tr('Depuis le démarrage du serveur'),
      children: [
        CvSettingTile(title: tr('Saisons traitées'), value: n(w['seasons'])),
        CvSettingTile(title: tr('Épisodes traités'), value: n(w['episodes'])),
        CvSettingTile(title: tr('Segments trouvés'), value: n(w['segments'])),
        CvSettingTile(title: tr('Ignorés (saison trop courte)'), value: n(w['skipped'])),
        CvSettingTile(title: tr('Erreurs'), value: n(w['errors'])),
      ],
    );
  }

  Widget _explain(CvFormat f) => CvGroupCard(
        title: tr('Comment ça marche'),
        padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), 0, CvSpace.padInner(f), CvSpace.padInner(f)),
        children: [
          Text(tr('L\'app écoute le son des épisodes d\'une même saison et repère ce qui est identique entre eux : c\'est le générique. L\'analyse tourne en fond, sans jamais gêner la lecture, et chaque fichier n\'est analysé qu\'une seule fois. Les nouveaux épisodes sont pris automatiquement.'),
              style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
          const SizedBox(height: CvSpace.s3),
          Text(tr('Les séries sans vrai générique récurrent restent sans bouton « Passer » : il n\'y a rien à sauter.'),
              style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
        ],
      );
}
