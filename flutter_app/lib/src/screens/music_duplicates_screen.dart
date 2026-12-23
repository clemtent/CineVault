import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable;

/// GESTION DES DOUBLONS MUSICAUX (admin). On liste les VRAIS doublons audio
/// (même titre + même artiste principal — jamais les mêmes titres d'artistes
/// différents, jamais les clips vidéo). Pour chaque groupe on peut COMPARER les
/// versions (pochette, paroles, durée, taille) et choisir quoi GARDER / SUPPRIMER
/// — un fichier à la fois ou en lot. La suppression efface le fichier du disque
/// (pour libérer de l'espace) : elle est donc toujours manuelle et confirmée, et une
/// DEUXIÈME confirmation est demandée si un titre disparaîtrait en entier (APK-SEC-27).
class MusicDuplicatesScreen extends StatefulWidget {
  const MusicDuplicatesScreen({super.key});
  @override
  State<MusicDuplicatesScreen> createState() => _MusicDuplicatesScreenState();
}

class _MusicDuplicatesScreenState extends State<MusicDuplicatesScreen> {
  late final Api _api;
  List<Map<String, dynamic>> _groups = [];
  final Set<String> _del = {}; // ids marqués « à supprimer »
  bool _loading = true;
  bool _failed = false;
  bool _busy = false; // suppression en cours

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
  }

  Future<void> _load({bool keepSelection = false}) async {
    setState(() => _loading = true);
    Map<String, dynamic> d = const {};
    try { d = await _api.musicDuplicates(); } catch (_) {}
    final groups = ((d['groups'] as List?) ?? const [])
        .map((g) => Map<String, dynamic>.from(g as Map))
        .toList();
    // RIEN n'est présélectionné : tout est « à garder » au départ (aucune suppression
    // par défaut) ; « Garder la meilleure » coche alors réellement les autres versions.
    if (mounted) {
      setState(() {
        _groups = groups;
        _failed = d.isEmpty;
        if (!keepSelection) _del.clear();
        _loading = false;
      });
    }
  }

  // ── helpers d'affichage ────────────────────────────────────────────────────
  String _fmtSize(num b) => b <= 0 ? '—' : cvBytes(b);

  String _fmtDur(num s) {
    final t = s.round();
    if (t <= 0) return '—';
    final m = t ~/ 60, sec = t % 60;
    return '$m:${sec.toString().padLeft(2, '0')}';
  }

  int get _selCount => _del.length;
  num get _selSize {
    num tot = 0;
    for (final g in _groups) {
      for (final it in (g['items'] as List)) {
        final m = Map<String, dynamic>.from(it as Map);
        if (_del.contains('${m['id']}')) tot += (m['size'] as num? ?? 0);
      }
    }
    return tot;
  }

  void _toggle(String id) => setState(() {
        _del.contains(id) ? _del.remove(id) : _del.add(id);
      });

  // Sur un groupe : ne garder QUE la meilleure (les autres → à supprimer).
  void _keepBestIn(Map<String, dynamic> g) => setState(() {
        for (final it in (g['items'] as List)) {
          final m = Map<String, dynamic>.from(it as Map);
          if (m['best'] == true) {
            _del.remove('${m['id']}');
          } else {
            _del.add('${m['id']}');
          }
        }
      });

  // Sur un groupe : tout garder (rien à supprimer).
  void _keepAllIn(Map<String, dynamic> g) => setState(() {
        for (final it in (g['items'] as List)) {
          _del.remove('${Map<String, dynamic>.from(it as Map)['id']}');
        }
      });

  void _selectAllNonBest() => setState(() {
        _del.clear();
        for (final g in _groups) {
          for (final it in (g['items'] as List)) {
            final m = Map<String, dynamic>.from(it as Map);
            if (m['best'] != true) _del.add('${m['id']}');
          }
        }
      });

  void _clearAll() => setState(() => _del.clear());

  Future<void> _confirmDelete() async {
    if (_del.isEmpty || _busy) return;
    // Groupes qui se retrouveraient entièrement supprimés (0 version gardée).
    int wiped = 0;
    for (final g in _groups) {
      final ids = (g['items'] as List)
          .map((it) => '${Map<String, dynamic>.from(it as Map)['id']}')
          .toList();
      if (ids.isNotEmpty && ids.every(_del.contains)) wiped++;
    }
    final ok = await CvConfirm.show(
      context,
      title: trn(_selCount, 'Supprimer {n} fichier ?', 'Supprimer {n} fichiers ?'),
      message: tr('Les fichiers audio seront effacés du disque ({size} libérés). Cette action est définitive.', {'size': _fmtSize(_selSize)}),
      confirmLabel: tr('Supprimer'),
      icon: Icons.delete_forever_rounded,
    );
    if (!ok || !mounted) return;
    // DEUXIÈME confirmation : un ou plusieurs titres disparaîtraient en ENTIER.
    if (wiped > 0) {
      final again = await CvConfirm.show(
        context,
        title: trn(wiped, '{n} titre supprimé en entier', '{n} titres supprimés en entier'),
        message: wiped > 1
            ? tr('Aucune version ne sera gardée pour ces titres : ils disparaîtront de la bibliothèque. Continuer ?')
            : tr('Aucune version ne sera gardée pour ce titre : il disparaîtra de la bibliothèque. Continuer ?'),
        confirmLabel: tr('Supprimer définitivement'),
        icon: Icons.warning_amber_rounded,
      );
      if (!again || !mounted) return;
    }
    setState(() => _busy = true);
    Map<String, dynamic> res = const {};
    try { res = await _api.musicDeleteTracks(_del.toList()); } catch (_) {}
    if (!mounted) return;
    final success = res['ok'] == true;
    final n = res['deleted'] ?? 0;
    final freed = res['freed'] as num? ?? 0;
    // La sélection n'est vidée qu'en cas de SUCCÈS (une erreur la conserve pour réessayer).
    if (success) _del.clear();
    CvToast.show(context,
        success ? tr('{n} fichier(s) supprimé(s) · {size} libérés', {'n': n, 'size': _fmtSize(freed)})
            : tr('Suppression impossible : {error}', {'error': res['error'] ?? tr('le serveur ne répond pas')}),
        kind: success ? CvToastKind.success : CvToastKind.error);
    await _load(keepSelection: !success); // recharge la vérité serveur (_busy reste vrai jusqu'ici)
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final extra = _groups.fold<int>(0, (a, g) => a + ((g['count'] as int? ?? 1) - 1));
    return CvPage(
      title: tr('Doublons musicaux'),
      maxWidth: 900,
      onRefresh: () => _load(),
      actions: [
        CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Actualiser'), round: false,
            onPressed: _loading ? null : () => _load()),
      ],
      bottomBar: _selCount == 0 ? null : _deleteBar(f),
      children: _loading
          ? [const CvSkeleton(height: 96, radius: CvRadius.lg), const SizedBox(height: CvSpace.s4),
              const CvSkeletonList(rows: 6, leading: 52)]
          : _failed
              ? [CvError(message: tr('La liste des doublons ne répond pas.'), onRetry: () => _load())]
              : _groups.isEmpty
                  ? [CvEmpty(icon: Icons.verified_outlined, title: tr('Aucun doublon'),
                      message: tr('Ta bibliothèque musicale est propre.'))]
                  : [
                      CvGroupCard(
                        title: trn(_groups.length, '{n} titre en double', '{n} titres en double'),
                        description: trn(extra, '{n} fichier en trop', '{n} fichiers en trop'),
                        padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.s2, CvSpace.padInner(f), CvSpace.padInner(f)),
                        children: [
                          Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
                            CvButton.secondary(label: tr('Garder la meilleure partout'), icon: Icons.auto_awesome_outlined,
                                size: CvButtonSize.sm, onPressed: _selectAllNonBest),
                            CvButton.ghost(label: tr('Tout désélectionner'), icon: Icons.deselect_rounded,
                                size: CvButtonSize.sm, onPressed: _selCount == 0 ? null : _clearAll),
                          ]),
                        ],
                      ),
                      for (final g in _groups) _groupCard(g, f),
                    ],
    );
  }

  Widget _groupCard(Map<String, dynamic> g, CvFormat f) {
    final items = (g['items'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    return CvGroupCard(
      title: '${g['title']}',
      description: '${g['artist']} · ${items.length} versions',
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(CvSpace.padInner(f) - CvSpace.s2, 0, CvSpace.padInner(f), CvSpace.s2),
          child: Wrap(spacing: CvSpace.s1, children: [
            CvButton.ghost(label: tr('Garder la meilleure'), icon: Icons.auto_awesome_outlined, size: CvButtonSize.sm,
                onPressed: () => _keepBestIn(g)),
            CvButton.ghost(label: tr('Tout garder'), icon: Icons.restore_rounded, size: CvButtonSize.sm,
                onPressed: () => _keepAllIn(g)),
          ]),
        ),
        for (final m in items) _versionTile(m, f),
      ],
    );
  }

  Widget _versionTile(Map<String, dynamic> m, CvFormat f) {
    final id = '${m['id']}';
    final marked = _del.contains(id); // à supprimer
    final best = m['best'] == true;
    final hasCover = (m['has_cover'] ?? 0) == 1;
    final coverUrl = hasCover ? _api.musicCoverUrl(id) : '';
    Widget ph() => const ColoredBox(color: CvColors.surface2,
        child: Center(child: Icon(Icons.music_note_rounded, color: CvColors.text3, size: CvSizes.iconMd)));
    final meta = [
      _fmtDur(m['duration'] as num? ?? 0),
      _fmtSize(m['size'] as num? ?? 0),
      if (hasCover) tr('pochette'),
      if ((m['has_lrc'] ?? 0) == 1) tr('paroles'),
    ].join(' · ');
    return CvFocusable(
      onTap: () => _toggle(id),
      focusScale: 1.0,
      showRing: false,
      halo: false,
      radius: 0,
      semanticLabel: '${m['album'] ?? ''} ${marked ? tr('à supprimer') : tr('à garder')}',
      builder: (ctx, focused) {
        final inv = focused && f.isTv;
        return AnimatedContainer(
          duration: CvMotion.of(ctx, CvMotion.fast),
          padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.s3, CvSpace.padInner(f), CvSpace.s3),
          color: inv ? CvColors.cta : (focused ? CvColors.surface3 : (marked ? CvColors.dangerSoft : Colors.transparent)),
          child: Row(children: [
            ClipRRect(
              borderRadius: CvRadius.brSm,
              child: SizedBox(
                width: 52,
                height: 52,
                child: coverUrl.isEmpty
                    ? ph()
                    : CachedNetworkImage(imageUrl: coverUrl, fit: BoxFit.cover,
                        memCacheWidth: decodeCap(ctx, 52), placeholder: (_, __) => ph(), errorWidget: (_, __, ___) => ph()),
              ),
            ),
            const SizedBox(width: CvSpace.s3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(
                    child: Text((m['album'] as String?)?.isNotEmpty == true ? '${m['album']}' : tr('Album inconnu'),
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: inv ? CvColors.ctaInk : CvColors.text1)),
                  ),
                  if (best) ...[const SizedBox(width: CvSpace.s2), CvStatusPill(tr('Meilleure'), tone: CvTone.gold)],
                  if (m['exists'] == false) ...[const SizedBox(width: CvSpace.s2), CvStatusPill(tr('Fichier absent'), tone: CvTone.warning)],
                ]),
                const SizedBox(height: 2),
                Text(meta, maxLines: 1, style: CvType.caption(f).copyWith(color: inv ? CvColors.ctaInk : CvColors.text2)),
                Text('${m['path']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: CvType.caption(f).copyWith(color: inv ? CvColors.ctaInk : CvColors.text3)),
              ]),
            ),
            const SizedBox(width: CvSpace.s2),
            _stateToggle(marked, f),
          ]),
        );
      },
    );
  }

  // État garder / supprimer (jamais de blanc sur rouge : icône danger sur fond doux).
  Widget _stateToggle(bool marked, CvFormat f) => Column(mainAxisSize: MainAxisSize.min, children: [
        AnimatedContainer(
          duration: CvMotion.of(context, CvMotion.fast),
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: marked ? CvColors.dangerSoft : CvColors.watchedSoft,
            border: Border.all(color: marked ? CvColors.danger : CvColors.watched, width: 2),
          ),
          child: Icon(marked ? Icons.delete_outline_rounded : Icons.check_rounded,
              color: marked ? CvColors.danger : CvColors.watched, size: CvSizes.iconMd),
        ),
        const SizedBox(height: 2),
        Text(marked ? tr('Supprimer') : tr('Garder'), style: CvType.caption(f).copyWith(color: marked ? CvColors.danger : CvColors.watched)),
      ]);

  Widget _deleteBar(CvFormat f) => SafeArea(
        top: false,
        child: Container(
          padding: EdgeInsets.fromLTRB(CvSpace.gutter(f), CvSpace.s3, CvSpace.gutter(f), CvSpace.s3),
          decoration: const BoxDecoration(
            color: CvColors.surface2,
            border: Border(top: BorderSide(color: CvColors.stroke2)),
          ),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(tr('{n} à supprimer', {'n': _selCount}), style: CvType.title(f)),
                Text(tr('≈ {size} libérés', {'size': _fmtSize(_selSize)}), style: CvType.caption(f).copyWith(color: CvColors.text2)),
              ]),
            ),
            CvButton.danger(
              label: _busy ? tr('Suppression…') : tr('Supprimer'),
              icon: Icons.delete_outline_rounded,
              loading: _busy,
              onPressed: _busy ? null : _confirmDelete,
            ),
          ]),
        ),
      );
}
