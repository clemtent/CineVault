import '../i18n.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../theme.dart' show decodeCap;

/// Tableau de bord SANTÉ de la bibliothèque (admin), version COMPLÈTE : espace par
/// DISQUE (NAS), filtre par disque, doublons, fichiers disparus (disque hors ligne),
/// basse qualité (films + épisodes), non reconnus TMDB (corrigeables), affiches &
/// thèmes manquants — chaque élément montre SUR QUEL DISQUE il est + son chemin.
/// Données via /api/admin/library-health. Actions : rescan + corriger le match TMDB.
class LibraryHealthScreen extends StatefulWidget {
  const LibraryHealthScreen({super.key});
  @override
  State<LibraryHealthScreen> createState() => _LibraryHealthScreenState();
}

class _LibraryHealthScreenState extends State<LibraryHealthScreen> {
  late final Api _api;
  Map<String, dynamic> _data = {};
  bool _loading = true;
  bool _scanning = false;
  String _scanPhase = '';
  String _diskFilter = '';   // '' = tous les disques
  final Set<String> _open = {'gone'};   // sections dépliées

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    Map<String, dynamic> d = const {};
    try { d = await _api.libraryHealth(); } catch (_) {}
    if (mounted) setState(() { _data = d; _loading = false; });
  }

  // ── Rescan de la bibliothèque (avec suivi de progression) ────────────────────
  Future<void> _rescan() async {
    if (_scanning) return;
    setState(() { _scanning = true; _scanPhase = tr('Démarrage…'); });
    try { await _api.adminScan(); } catch (_) {}
    bool finished = false;
    for (var i = 0; i < 600; i++) {
      await Future.delayed(const Duration(seconds: 2));
      if (!mounted) return;
      Map<String, dynamic> s = const {};
      try { s = await _api.adminScanStatus(); } catch (_) {}
      if (!mounted) return;
      final running = s['running'] == true;
      setState(() => _scanPhase = tr('{s} · {s2} films · {s3} séries', {'s': s['phase'] ?? '', 's2': s['movies'] ?? 0, 's3': s['series'] ?? 0}));
      if (!running) { finished = true; break; }
    }
    if (!mounted) return;
    setState(() { _scanning = false; _scanPhase = ''; });
    await _load();
    if (mounted) {
      CvToast.show(context, finished ? tr('Bibliothèque analysée de nouveau') : tr('Le scan continue sur le serveur…'),
          kind: finished ? CvToastKind.success : CvToastKind.info);
    }
  }

  String _sz(num b) => b <= 0 ? '—' : cvBytes(b);

  // Filtre une liste d'éléments selon le disque sélectionné.
  List<Map<String, dynamic>> _filt(List raw) {
    final items = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    if (_diskFilter.isEmpty) return items;
    return items.where((e) => '${e['disk'] ?? ''}' == _diskFilter).toList();
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final counts = Map<String, dynamic>.from(_data['counts'] ?? {});
    final storage = Map<String, dynamic>.from(_data['storage'] ?? {});
    final disks = ((_data['disks'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final dups = _filt((_data['duplicates'] as List?) ?? const []);
    final lowq = _filt((_data['low_quality'] as List?) ?? const []);
    final unm = _filt((_data['unmatched'] as List?) ?? const []);
    final miss = _filt((_data['missing_posters'] as List?) ?? const []);
    final gone = _filt((_data['missing_files'] as List?) ?? const []);

    return CvPage(
      title: tr('Santé de la bibliothèque'),
      maxWidth: 900,
      onRefresh: _load,
      actions: [
        CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Actualiser'), round: false,
            onPressed: (_loading || _scanning) ? null : _load),
      ],
      children: _loading
          ? [
              const CvSkeleton(height: 150, radius: CvRadius.lg),
              const SizedBox(height: CvSpace.s4),
              const CvSkeletonList(rows: 5, leading: 36),
            ]
          : _data.isEmpty
              ? [
                  CvError(
                    title: tr('Tableau de bord indisponible'),
                    message: tr('Le serveur ne renvoie pas l\'état de la bibliothèque. Il est peut-être en cours de redémarrage.'),
                    onRetry: _load,
                  ),
                ]
              : [
                  _overview(counts, storage, f),
                  _rescanTile(f),
                  // ── DISQUES ──
                  if (disks.isNotEmpty) ...[
                    CvSectionTitle('Disques', subtitle: 'NAS ${storage['server'] ?? ''}'),
                    CvGroupCard(children: [for (final d in disks) _diskRow(d, f)]),
                  ],
                  // ── FILTRE PAR DISQUE ──
                  if (disks.length > 1) ...[
                    const CvSectionTitle('Filtrer par disque'),
                    CvSegmented<String>(
                      segments: [const CvSegment('', 'Tous'), for (final d in disks) CvSegment('${d['name']}', '${d['name']}')],
                      selected: _diskFilter,
                      onChanged: (v) => setState(() => _diskFilter = v),
                    ),
                  ],
                  // ── PROBLÈMES ──
                  CvSectionTitle(tr('À corriger')),
                  if (((_data['missing_files'] as List?) ?? const []).isNotEmpty)
                    _section('gone', tr('Fichiers disparus (disque hors ligne)'), gone.length, Icons.report_gmailerrorred_rounded,
                        CvTone.danger, [for (final g in gone) _fileRow(g, f)], f),
                  _section('dups', tr('Doublons (même film, plusieurs fichiers)'), dups.length, Icons.content_copy_rounded,
                      CvTone.warning, [for (final d in dups) _dupRow(d, f)], f),
                  _section('lowq', tr('Fichiers basse qualité'), lowq.length, Icons.sd_outlined,
                      CvTone.warning, [for (final l in lowq) _lowRow(l, f)], f),
                  _section('unm', 'Non reconnus (TMDB) · corrigeables', unm.length, Icons.help_outline_rounded,
                      CvTone.accent, [for (final u in unm) _unmatchedRow(u, f)], f),
                  _section('miss', 'Affiches manquantes', miss.length, Icons.image_not_supported_outlined,
                      CvTone.neutral, [for (final m in miss) _posterRow(m, f)], f),
                  if ((counts['missing_themes'] ?? 0) > 0)
                    _hint(tr('Thèmes musicaux manquants : {counts} génériques. Relance « python prefetch_themes.py » côté serveur pour les télécharger.', {'counts': counts['missing_themes']}), f),
                ],
    );
  }

  // ── Vue d'ensemble : compteurs + stockage global ─────────────────────────────
  Widget _overview(Map counts, Map storage, CvFormat f) {
    final used = (storage['used'] as num?) ?? 0;
    final total = (storage['total'] as num?) ?? 0;
    final pct = ((storage['pct'] as num?) ?? 0).toDouble();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: CvStatTile(value: '${counts['movies'] ?? 0}', label: tr('Films'), icon: Icons.movie_outlined, compact: true)),
        SizedBox(width: CvSpace.cardGap(f)),
        Expanded(child: CvStatTile(value: '${counts['episodes'] ?? 0}', label: tr('Épisodes'), icon: Icons.video_library_outlined, compact: true)),
        SizedBox(width: CvSpace.cardGap(f)),
        Expanded(child: CvStatTile(value: '${counts['series'] ?? 0}', label: tr('Séries'), icon: Icons.live_tv_outlined, compact: true)),
      ]),
      if (total > 0) ...[
        SizedBox(height: CvSpace.cardGap(f)),
        CvGroupCard(
          padding: EdgeInsets.all(CvSpace.padInner(f)),
          children: [
            Row(children: [
              Text(tr('Stockage total'), style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
              const Spacer(),
              Text(tr('{used} / {total} · {storage}/{storage2} en ligne', {'used': _sz(used), 'total': _sz(total), 'storage': storage['online_count'] ?? 0, 'storage2': storage['disk_count'] ?? 0}),
                  style: CvType.caption(f).copyWith(color: CvColors.text2)),
            ]),
            const SizedBox(height: CvSpace.s3),
            CvMeter(value: pct / 100, height: 8),
          ],
        ),
      ],
    ]);
  }

  Widget _rescanTile(CvFormat f) => CvGroupCard(children: [
        CvSettingTile(
          icon: Icons.sync_rounded,
          title: _scanning ? 'Scan en cours' : tr('Analyser de nouveau la bibliothèque'),
          subtitle: _scanning ? _scanPhase : tr('Films et séries : nouveaux fichiers, disparus, associations'),
          trailing: _scanning
              ? const SizedBox.square(dimension: CvSizes.iconMd,
                  child: CircularProgressIndicator(strokeWidth: 2, color: CvColors.accent))
              : null,
          onTap: _scanning ? null : _rescan,
        ),
      ]);

  // ── Ligne d'un disque (espace + éléments + statut) ───────────────────────────
  Widget _diskRow(Map d, CvFormat f) {
    final online = d['online'] == true;
    final pct = ((d['pct'] as num?) ?? 0).toDouble();
    final series = d['kind'] == 'series';
    return Padding(
      padding: EdgeInsets.all(CvSpace.padInner(f)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(online ? Icons.storage_rounded : Icons.cloud_off_rounded, size: CvSizes.iconMd,
              color: online ? CvColors.text2 : CvColors.warning),
          const SizedBox(width: CvSpace.s2),
          Text('${d['name']}', style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(width: CvSpace.s2),
          CvStatusPill(series ? 'Séries' : 'Films'),
          const Spacer(),
          Text(tr('{d} éléments', {'d': d['count'] ?? 0}), style: CvType.caption(f).copyWith(color: CvColors.text2)),
        ]),
        if (online && (d['total'] as num? ?? 0) > 0) ...[
          const SizedBox(height: CvSpace.s3),
          CvMeter(value: pct / 100),
          const SizedBox(height: CvSpace.s2),
          Text(tr('{d} utilisés · {d2} libres · {d3} ({pct} %)', {'d': _sz(d['used'] as num? ?? 0), 'd2': _sz(d['free'] as num? ?? 0), 'd3': _sz(d['total'] as num? ?? 0), 'pct': pct.round()}),
              style: CvType.caption(f).copyWith(color: CvColors.text2)),
        ] else if (!online)
          Padding(
            padding: const EdgeInsets.only(top: CvSpace.s2),
            child: Text(tr('Hors ligne · disque débranché ou inaccessible'),
                style: CvType.caption(f).copyWith(color: CvColors.warning)),
          ),
      ]),
    );
  }

  // Badge « sur quel disque ».
  Widget _diskBadge(String disk) => disk.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(right: CvSpace.s2),
          child: CvStatusPill(disk, tone: CvTone.accent, icon: Icons.storage_rounded),
        );

  IconData _typeIcon(String? t) => t == 'series' ? Icons.video_library_outlined
      : t == 'episode' ? Icons.tv_rounded : Icons.movie_outlined;

  // Section repliable : en-tête focalisable (compteur) + éléments.
  Widget _section(String id, String title, int count, IconData ic, CvTone tone, List<Widget> children, CvFormat f) {
    final open = _open.contains(id);
    return CvGroupCard(children: [
      CvSettingTile(
        icon: ic,
        title: title,
        chevron: false,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          CvStatusPill('$count', tone: count == 0 ? CvTone.neutral : tone),
          const SizedBox(width: CvSpace.s2),
          Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: CvColors.text2),
        ]),
        onTap: () => setState(() => open ? _open.remove(id) : _open.add(id)),
      ),
      if (open)
        Padding(
          padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), 0, CvSpace.padInner(f), CvSpace.s3),
          child: children.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: CvSpace.s3),
                  child: Text(tr('Rien à signaler'), style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
                )
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
    ]);
  }

  // Chemin complet, discret, sur une ligne.
  Widget _path(String p, CvFormat f) => p.isEmpty ? const SizedBox.shrink() : Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(p, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: CvType.caption(f).copyWith(color: CvColors.text3)),
      );

  String _titleYear(Map<String, dynamic> m) =>
      '${m['title']}${(m['year'] != null && '${m['year']}' != '') ? ' (${m['year']})' : ''}';

  Widget _dupRow(Map<String, dynamic> d, CvFormat f) {
    final files = (d['files'] as List?) ?? const [];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: CvSpace.s2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${_titleYear(d)} · ${d['count']} fichiers', style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: CvSpace.s1),
        for (final f0 in files)
          Padding(
            padding: const EdgeInsets.only(left: CvSpace.s2, top: CvSpace.s1),
            child: Row(children: [
              _diskBadge('${(f0 as Map)['disk'] ?? ''}'),
              Expanded(child: Text('${f0['name']} · ${f0['size_mb']} Mo', maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(color: CvColors.text2))),
            ]),
          ),
      ]),
    );
  }

  Widget _lowRow(Map<String, dynamic> l, CvFormat f) => Padding(
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s2),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(_typeIcon('${l['type']}'), color: CvColors.text2, size: CvSizes.iconSm),
            const SizedBox(width: CvSpace.s2),
            Expanded(child: Text(_titleYear(l), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600))),
          ]),
          const SizedBox(height: CvSpace.s1),
          Row(children: [
            _diskBadge('${l['disk'] ?? ''}'),
            Expanded(child: Text('${l['reason']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.caption(f).copyWith(color: CvColors.warning))),
          ]),
          _path('${l['path'] ?? ''}', f),
        ]),
      );

  Widget _fileRow(Map<String, dynamic> g, CvFormat f) => Padding(
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s2),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(_typeIcon('${g['type']}'), color: CvColors.danger, size: CvSizes.iconSm),
            const SizedBox(width: CvSpace.s2),
            Expanded(child: Text('${g['title']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600))),
          ]),
          const SizedBox(height: CvSpace.s1),
          Row(children: [
            _diskBadge('${g['disk'] ?? ''}'),
            Expanded(child: Text('${g['name'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.caption(f).copyWith(color: CvColors.text2))),
          ]),
          _path('${g['path'] ?? ''}', f),
        ]),
      );

  Widget _posterRow(Map<String, dynamic> m, CvFormat f) => Padding(
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s2),
        child: Row(children: [
          Icon(_typeIcon('${m['type']}'), color: CvColors.text2, size: CvSizes.iconSm),
          const SizedBox(width: CvSpace.s2),
          _diskBadge('${m['disk'] ?? ''}'),
          Expanded(child: Text('${m['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.bodySm(f))),
        ]),
      );

  // Non reconnu : ligne + bouton « Corriger » (recherche TMDB → applique le match).
  Widget _unmatchedRow(Map<String, dynamic> u, CvFormat f) => Padding(
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s2),
        child: Row(children: [
          Icon(_typeIcon('${u['type']}'), color: CvColors.text2, size: CvSizes.iconSm),
          const SizedBox(width: CvSpace.s2),
          _diskBadge('${u['disk'] ?? ''}'),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${u['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.bodySm(f)),
            _path('${u['path'] ?? ''}', f),
          ])),
          const SizedBox(width: CvSpace.s2),
          CvButton.secondary(label: tr('Corriger'), size: CvButtonSize.sm, onPressed: () => _fixMatch(u)),
        ]),
      );

  // ── Feuille : recherche TMDB + application du bon match ─────────────────────
  Future<void> _fixMatch(Map<String, dynamic> item) async {
    final isSeries = item['type'] == 'series';
    final key = isSeries ? '${item['name']}' : '${item['path']}';   // show_key ou file_path
    final ctrl = TextEditingController(text: '${item['title'] ?? ''}');
    List<dynamic> results = [];
    bool searching = false, applying = false, searched = false;

    await CvSheet.show<void>(
      context,
      title: tr('Corriger le match TMDB'),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final f = CvTokens.of(ctx).format;
        Future<void> doSearch() async {
          setSheet(() => searching = true);
          List<dynamic> r = const [];
          try { r = await _api.adminTmdbSearch(ctrl.text.trim(), isSeries ? 'tv' : 'movie'); } catch (_) {}
          if (!ctx.mounted) return;               // feuille fermée pendant la recherche
          setSheet(() { results = r; searching = false; searched = true; });
        }
        Future<void> apply(int tmdbId) async {
          setSheet(() => applying = true);
          Map<String, dynamic> res = const {};
          try { res = await _api.adminFixMatch(isSeries ? 'series' : 'movie', key, tmdbId); } catch (_) {}
          if (ctx.mounted) Navigator.pop(ctx);
          if (mounted) {
            final nm = '${res['name'] ?? res['title'] ?? ''}';   // fix-match renvoie « name »
            CvToast.show(context, res['ok'] == true ? tr('Associé à « {nm} »', {'nm': nm}) : tr('La correction a échoué'),
                kind: res['ok'] == true ? CvToastKind.success : CvToastKind.error);
            _load();
          }
        }
        return CvKeyboardInset(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(isSeries ? tr('Série') : 'Film', style: CvType.caption(f).copyWith(color: CvColors.text2)),
          const SizedBox(height: CvSpace.s2),
          Row(children: [
            Expanded(child: TextField(
              controller: ctrl, autofocus: true, textInputAction: TextInputAction.search,
              onSubmitted: (_) => doSearch(),
              decoration: InputDecoration(hintText: tr('Titre à rechercher…'), prefixIcon: Icon(Icons.search_rounded)),
            )),
            const SizedBox(width: CvSpace.s2),
            CvButton.accent(label: tr('Chercher'), loading: searching, onPressed: doSearch),
          ]),
          const SizedBox(height: CvSpace.s3),
          if (results.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: CvSpace.s6),
              child: Text(searching ? tr('Recherche…') : (searched ? tr('Aucune proposition TMDB') : tr('Lance une recherche pour voir les propositions TMDB.')),
                  textAlign: TextAlign.center, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
            )
          else
            for (final raw in results)
              Builder(builder: (_) {
                final r = Map<String, dynamic>.from(raw as Map);
                final poster = '${r['poster_path'] ?? ''}';
                return CvListRow(
                  height: 76,
                  enabled: !applying,
                  onTap: () => apply((r['tmdb_id'] as num?)?.toInt() ?? 0),
                  leading: ClipRRect(
                    borderRadius: CvRadius.brXs,
                    child: SizedBox(width: 40, height: 60,
                      child: poster.isEmpty
                          ? const ColoredBox(color: CvColors.surface3, child: Icon(Icons.image_outlined, color: CvColors.text3, size: CvSizes.iconSm))
                          : CachedNetworkImage(imageUrl: _api.imageUrl(poster, size: 'w154'), fit: BoxFit.cover,
                              memCacheWidth: decodeCap(ctx, 40),
                              errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface3))),
                  ),
                  title: '${r['name'] ?? ''}${r['year'] != null && r['year'] != '' ? ' (${r['year']})' : ''}',
                  subtitle: '${r['overview'] ?? ''}',
                  trailing: const Icon(Icons.check_circle_outline_rounded, color: CvColors.accent),
                );
              }),
        ]));
      }),
    );
    ctrl.dispose();
  }

  Widget _hint(String t, CvFormat f) => Padding(
        padding: const EdgeInsets.only(top: CvSpace.s1, bottom: CvSpace.s4),
        child: ClipRRect(
          borderRadius: CvRadius.brMd,
          child: ColoredBox(
            color: CvColors.accentSoft,
            child: IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const SizedBox(width: 3, child: ColoredBox(color: CvColors.accent)),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(CvSpace.s3),
                    child: Row(children: [
                      const Icon(Icons.lightbulb_outline_rounded, color: CvColors.accent, size: CvSizes.iconMd),
                      const SizedBox(width: CvSpace.s3),
                      Expanded(child: Text(t, style: CvType.bodySm(f).copyWith(color: CvColors.text1))),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
        ),
      );
}
