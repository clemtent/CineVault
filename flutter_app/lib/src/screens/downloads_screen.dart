import 'dart:async';
import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../downloads.dart';
import '../i18n.dart';
import '../music_controller.dart';
import '../theme.dart' show decodeCap;
import 'player_screen.dart';

/// TÉLÉCHARGEMENTS (APK-SEC-11) — en-tête espace utilisé / libre + jauge, onglets
/// Vidéos | Musique, taille par élément, « Reprendre à … », états (en attente, %, échec
/// + Réessayer, terminé), épisodes groupés par série, suppression avec Annuler (musique)
/// ou confirmation (vidéo), état vide avec action.
class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  int _tab = -1;                          // 0 vidéos · 1 musique (-1 = choix auto)
  final Map<String, int> _sizes = {};     // octets par élément terminé (lu une fois, hors build)
  final Map<String, int> _resume = {};    // position de reprise locale (s) par vidéo
  final Set<String> _hidden = {};         // suppressions en attente (toast « Annuler »)
  final Set<String> _openGroups = {};     // groupes musicaux dépliés
  int? _freeBytes;                        // espace libre du stockage (null = inconnu)
  String _doneSig = '';

  static bool _opening = false;   // anti double-tap pendant la lecture de la position (≤ 3 s)

  // Recalcule tailles / reprise / espace libre quand l'ensemble des éléments TERMINÉS change.
  void _refreshMeta(List<DownloadItem> all) {
    final done = all.where((i) => i.status == DlStatus.done && i.localPath.isNotEmpty).toList();
    final sig = done.map((i) => i.key).join('|');
    if (sig == _doneSig) return;
    _doneSig = sig;
    () async {
      for (final it in done) {
        if (!_sizes.containsKey(it.key)) {
          try { _sizes[it.key] = await File(it.localPath).length(); } catch (_) { _sizes[it.key] = 0; }
        }
        if (it.kind == 'video') {
          try { _resume[it.key] = await OfflineProgress.resumeAt(it.progressKey); } catch (_) {}
        }
      }
      if (done.isNotEmpty) _freeBytes = await _freeSpace(File(done.first.localPath).parent.path);
      if (mounted) setState(() {});
    }();
  }

  /// Espace libre (octets) du volume qui contient `dir`, via `df` (toybox Android).
  static Future<int?> _freeSpace(String dir) async {
    try {
      final r = await Process.run('df', ['-k', dir]).timeout(const Duration(seconds: 3));
      final lines = '${r.stdout}'.trim().split('\n');
      if (lines.length < 2) return null;
      final cols = lines.last.trim().split(RegExp(r'\s+'));
      if (cols.length < 4) return null;
      final kb = int.tryParse(cols[3]);
      return kb == null ? null : kb * 1024;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final dl = context.watch<Downloads>();
    final f = CvTokens.of(context).format;
    final videos = dl.videoItems.where((i) => !_hidden.contains(i.key)).toList();
    final music = dl.musicItems.where((i) => !_hidden.contains(i.key)).toList();
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _refreshMeta(dl.items); });
    final tab = _tab >= 0 ? _tab : (videos.isEmpty && music.isNotEmpty ? 1 : 0);
    final used = _sizes.entries.where((e) => !_hidden.contains(e.key)).fold<int>(0, (a, e) => a + e.value);

    return CvPage(
      title: tr('Téléchargements'),
      maxWidth: 900,
      actions: [
        CvIconButton(
          icon: Icons.tune_rounded,
          tooltip: tr('Réglages de téléchargement'),
          round: false,
          onPressed: () => _openSettings(context),
        ),
      ],
      children: (videos.isEmpty && music.isEmpty)
          ? [
              const SizedBox(height: CvSpace.s12),
              CvEmpty(
                icon: Icons.download_for_offline_outlined,
                title: tr('Aucun téléchargement'),
                message: tr('Télécharge un film, un épisode ou de la musique depuis sa fiche pour en profiter hors ligne.'),
                actionLabel: tr('Parcourir la bibliothèque'),
                actionIcon: Icons.explore_outlined,
                autofocusAction: f.isTv,
                onAction: () => Navigator.of(context).popUntil((r) => r.isFirst),
              ),
            ]
          : [
              _spaceHeader(f, used),
              const SizedBox(height: CvSpace.s4),
              CvSegmented<int>(
                segments: [
                  CvSegment(0, videos.isEmpty ? tr('Vidéos') : tr('Vidéos · {n}', {'n': videos.length}), icon: Icons.movie_outlined),
                  CvSegment(1, music.isEmpty ? tr('Musique') : tr('Musique · {n}', {'n': music.length}), icon: Icons.music_note_outlined),
                ],
                selected: tab,
                onChanged: (v) => setState(() => _tab = v),
              ),
              const SizedBox(height: CvSpace.s4),
              if (tab == 0) ..._videoSection(context, dl, videos, f) else ..._musicSection(context, dl, music, f),
            ],
    );
  }

  // ── En-tête : espace utilisé / libre ─────────────────────────────────────────
  Widget _spaceHeader(CvFormat f, int used) {
    final free = _freeBytes;
    final total = free == null ? 0 : used + free;
    return Container(
      padding: EdgeInsets.all(CvSpace.padInner(f)),
      decoration: BoxDecoration(
        color: CvColors.surface1,
        borderRadius: CvRadius.brLg,
        border: Border.all(color: CvColors.stroke1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(cvBytes(used), style: CvType.titleLg(f)),
          const SizedBox(width: CvSpace.s2),
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(tr('utilisés par CinéVault'), style: CvType.caption(f).copyWith(color: CvColors.text2)),
          ),
          const Spacer(),
          if (free != null)
            Text(tr('{size} libres', {'size': cvBytes(free)}), style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
        ]),
        if (total > 0) ...[
          const SizedBox(height: CvSpace.s3),
          CvMeter(value: used / total, color: CvColors.accent),
        ],
      ]),
    );
  }

  // ── RÉGLAGES : qualité audio + emplacement de stockage ──────────────────────
  Future<void> _openSettings(BuildContext context) async {
    final dl = context.read<Downloads>();
    final sd = await dl.sdAvailable();
    if (!context.mounted) return;
    await CvSheet.show<void>(
      context,
      title: tr('Réglages de téléchargement'),
      builder: (ctx) => Consumer<Downloads>(builder: (c, dl, _) {
        final f = CvTokens.of(c).format;
        Widget head(String t) => Padding(
              padding: const EdgeInsets.only(top: CvSpace.s4, bottom: CvSpace.s2),
              child: Text(t.toUpperCase(), style: CvType.overline(f).copyWith(color: CvColors.text2)),
            );
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          head(tr('Qualité audio')),
          CvChoiceTile(title: tr('Haute (originale)'), subtitle: tr('Qualité maximale · fichiers plus gros'),
              selected: dl.quality == 'high', onTap: () => dl.setQuality('high')),
          CvChoiceTile(title: tr('Normale (~128 kbit/s)'), subtitle: tr('Bon compromis · environ 2 fois plus léger'),
              selected: dl.quality == 'normal', onTap: () => dl.setQuality('normal')),
          CvChoiceTile(title: tr('Basse (~96 kbit/s)'), subtitle: tr('Le plus léger'),
              selected: dl.quality == 'low', onTap: () => dl.setQuality('low')),
          head(tr('Emplacement')),
          CvChoiceTile(title: tr('Stockage interne'), subtitle: tr("Sur l'appareil"),
              selected: dl.location == 'internal', onTap: () => dl.setLocation('internal')),
          if (sd)
            CvChoiceTile(title: tr('Carte SD'), subtitle: tr('Stockage externe'),
                selected: dl.location == 'sd', onTap: () => dl.setLocation('sd'))
          else
            CvSettingTile(icon: Icons.sd_card_alert_outlined, title: tr('Aucune carte SD détectée')),
          head(tr('Automatique')),
          if (!f.isTv) ...[
            CvSwitchTile(icon: Icons.bolt_outlined, title: tr('Téléchargements intelligents'),
              subtitle: tr('Prépare les prochains épisodes de tes séries sur Wi-Fi non facturé et retire les épisodes automatiques déjà vus.'),
              value: dl.smartEpisodes, onChanged: dl.setSmartEpisodes),
            if (dl.smartEpisodes) ...[
              head(tr('Limite pour les prochains épisodes')),
              for (final quota in Downloads.smartQuotas)
                CvChoiceTile(title: tr('{n} Go', {'n': quota}), selected: dl.smartQuota == quota,
                  onTap: () => dl.setSmartQuota(quota)),
            ],
          ],
          CvSwitchTile(
            icon: Icons.favorite_border_rounded,
            title: tr('Garder les Titres likés hors ligne'),
            subtitle: tr('Télécharge tes coups de cœur automatiquement'),
            value: dl.autoDownloadLikes,
            onChanged: (v) => _toggleAutoLikes(c, v),
          ),
          const SizedBox(height: CvSpace.s3),
          Text(tr("Les réglages s'appliquent aux prochains téléchargements."),
              style: CvType.caption(f).copyWith(color: CvColors.text3)),
        ]);
      }),
    );
  }

  // Active/désactive « garder les Titres likés hors-ligne ». À l'activation, télécharge d'un coup
  // tous les coups de cœur actuels (les suivants partent auto au moment du ♥, cf music_screen).
  Future<void> _toggleAutoLikes(BuildContext context, bool v) async {
    final dl = context.read<Downloads>();
    final api = context.read<AppState>().api;   // lu AVANT tout await (pas de context traversant)
    await dl.setAutoDownloadLikes(v);
    if (!v || api == null) return;
    final liked = await api.musicLiked();
    for (final t in liked) {
      if (t is! Map) continue;
      final id = '${t['id'] ?? ''}';
      if (id.isEmpty) continue;
      final cov = '${t['has_cover'] == 1 ? id : (t['cover_id'] ?? id)}';
      final url = dl.quality == 'high' ? api.musicStreamUrl(id) : api.musicDownloadUrl(id, dl.quality);
      dl.enqueueMusic(trackId: id, streamUrl: url, title: '${t['title'] ?? ''}', artist: '${t['artist'] ?? ''}',
          coverUrl: api.musicCoverUrl(cov), coverId: cov, group: 'Titres likés');
    }
  }

  // Vignette d'un élément : fichier LOCAL (hors-ligne) d'abord, sinon réseau.
  Widget _thumb(BuildContext context, DownloadItem it, double w, double h, IconData ph) {
    Widget fallback() => Container(color: CvColors.surface2, alignment: Alignment.center,
        child: Icon(ph, color: CvColors.text3, size: CvSizes.iconLg));
    Widget img;
    // (coverExists vérifié UNE fois au chargement : pas d'accès disque dans build.)
    if (it.coverExists && it.coverPath.isNotEmpty) {
      img = Image.file(File(it.coverPath), fit: BoxFit.cover, cacheWidth: decodeCap(context, w),
          errorBuilder: (c, e, s) => fallback());
    } else if (it.posterUrl.isNotEmpty) {
      img = CachedNetworkImage(imageUrl: it.posterUrl, fit: BoxFit.cover, memCacheWidth: decodeCap(context, w),
          errorWidget: (c, u, e) => fallback());
    } else {
      img = fallback();
    }
    return ClipRRect(borderRadius: CvRadius.brSm, child: SizedBox(width: w, height: h, child: img));
  }

  /// Ligne d'état (progression, attente, échec, taille, reprise).
  Widget _statusLine(CvFormat f, DownloadItem it, {String? doneText}) {
    switch (it.status) {
      case DlStatus.downloading:
        final pct = (it.progress * 100).round();
        return Row(children: [
          Expanded(child: CvProgressBar(value: it.progress > 0 ? it.progress : 0)),
          const SizedBox(width: CvSpace.s2),
          Text(it.progress > 0 ? '$pct %' : '…',
              style: CvType.caption(f).copyWith(color: CvColors.text2,
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ]);
      case DlStatus.queued:
        return Text(tr('En attente…'), style: CvType.caption(f).copyWith(color: CvColors.text3));
      case DlStatus.error:
        return Row(children: [
          const Icon(Icons.error_outline_rounded, size: CvSizes.iconSm, color: CvColors.danger),
          const SizedBox(width: CvSpace.s1),
          Expanded(child: Text(it.error.isNotEmpty ? tr('Échec · {error}', {'error': it.error}) : tr('Échec du téléchargement'),
              maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.danger))),
        ]);
      case DlStatus.done:
        final size = _sizes[it.key];
        return Row(children: [
          const Icon(Icons.offline_pin_rounded, size: CvSizes.iconSm, color: CvColors.watched),
          const SizedBox(width: CvSpace.s1),
          Flexible(child: Text([doneText ?? tr('Hors ligne'), if (size != null && size > 0) cvBytes(size)].join(' · '),
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: CvType.caption(f).copyWith(color: CvColors.text2))),
        ]);
    }
  }

  // ── Suppression avec « Annuler » (5 s) : l'élément disparaît tout de suite, les
  // fichiers ne sont effacés qu'à l'expiration du toast.
  void _removeWithUndo(Downloads dl, List<DownloadItem> items, String label) {
    final keys = items.map((i) => i.key).toList();
    setState(() => _hidden.addAll(keys));
    var undone = false;
    CvToast.show(context, label, action: tr('Annuler'), icon: Icons.delete_outline_rounded, onAction: () {
      undone = true;
      if (mounted) setState(() => _hidden.removeAll(keys));
    });
    Timer(CvMotion.toastWithAction + const Duration(milliseconds: 300), () {
      if (undone) return;
      for (final k in keys) {
        dl.remove(k);
      }
      if (mounted) setState(() => _hidden.removeAll(keys));
    });
  }

  // Groupes musicaux : « Titres » (sans groupe) et « Titres likés » sont des valeurs internes
  // gardées en français ; seul leur affichage est traduit (albums et playlists : tels quels).
  String _groupLabel(String name) => (name == 'Titres' || name == 'Titres likés') ? tr(name) : name;

  // ── MUSIQUE : regroupée par album / artiste / playlist, repliable ─────────────
  List<Widget> _musicSection(BuildContext context, Downloads dl, List<DownloadItem> music, CvFormat f) {
    if (music.isEmpty) {
      return [
        CvEmpty(icon: Icons.library_music_outlined, title: tr('Aucune musique hors ligne'),
            message: tr('Télécharge un album, une playlist ou tes Titres likés depuis la Musique.')),
      ];
    }
    final groups = <String, List<DownloadItem>>{};
    for (final it in music) {
      groups.putIfAbsent(it.group.isEmpty ? 'Titres' : it.group, () => []).add(it);
    }
    final done = music.where((i) => i.status == DlStatus.done).length;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: CvSpace.s3),
        child: Text(done < music.length ? tr('{done}/{total} titres · téléchargement en cours', {'done': done, 'total': music.length})
            : trn(music.length, '{n} titre hors ligne', '{n} titres hors ligne'),
            style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
      ),
      for (final entry in groups.entries) _musicGroup(context, dl, entry.key, entry.value, f),
    ];
  }

  Widget _musicGroup(BuildContext context, Downloads dl, String name, List<DownloadItem> tracks, CvFormat f) {
    final done = tracks.where((i) => i.status == DlStatus.done).toList();
    final open = _openGroups.contains(name) || tracks.length <= 4;
    final size = tracks.fold<int>(0, (a, t) => a + (_sizes[t.key] ?? 0));
    return CvGroupCard(
      title: _groupLabel(name),
      description: size > 0
          ? trn(tracks.length, '{n} titre · {size}', '{n} titres · {size}', {'size': cvBytes(size)})
          : trn(tracks.length, '{n} titre', '{n} titres'),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (done.isNotEmpty) ...[
          CvIconButton(icon: Icons.play_arrow_rounded, tooltip: tr('Tout lire'), round: false,
              onPressed: () => MusicController.instance.play(done.map(_toTrack).toList(), 0)),
          CvIconButton(icon: Icons.shuffle_rounded, tooltip: tr('Aléatoire'), round: false,
              onPressed: () {
                final l = done.map(_toTrack).toList()..shuffle();
                MusicController.instance.play(l, 0);
              }),
        ],
        CvIconButton(
          icon: Icons.delete_outline_rounded,
          tooltip: tr('Supprimer le groupe'),
          round: false,
          onPressed: () async {
            if (await CvConfirm.show(context,
                title: tr('Supprimer « {name} » ?', {'name': _groupLabel(name)}),
                message: tr('Les {n} titre(s) hors ligne de ce groupe seront effacés de cet appareil.', {'n': tracks.length}),
                confirmLabel: tr('Supprimer'))) {
              dl.removeGroup(name == 'Titres' ? '' : name);
            }
          },
        ),
      ]),
      children: [
        for (final it in (open ? tracks : tracks.take(4))) _musicRow(context, dl, it, done, f),
        if (!open)
          CvSettingTile(
            icon: Icons.expand_more_rounded,
            title: tr('Afficher les {n} titres', {'n': tracks.length}),
            chevron: false,
            onTap: () => setState(() => _openGroups.add(name)),
          ),
      ],
    );
  }

  Widget _musicRow(BuildContext context, Downloads dl, DownloadItem it, List<DownloadItem> playable, CvFormat f) {
    final isDone = it.status == DlStatus.done;
    return CvListRow(
      padding: EdgeInsets.symmetric(horizontal: CvSpace.padInner(f), vertical: CvSpace.s2),
      leading: _thumb(context, it, 48, 48, Icons.music_note_rounded),
      title: it.title,
      subtitleWidget: isDone
          ? _statusLine(f, it, doneText: it.subtitle.isEmpty ? tr('Hors ligne') : it.subtitle)
          : _statusLine(f, it),
      onTap: isDone
          ? () {
              final idx = playable.indexOf(it);
              MusicController.instance.play(playable.map(_toTrack).toList(), idx < 0 ? 0 : idx);
            }
          : null,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (dl.canRetry(it.key))
          CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Réessayer'), round: false, onPressed: () => dl.retry(it.key)),
        CvIconButton(
          icon: Icons.close_rounded,
          tooltip: tr('Supprimer'),
          round: false,
          onPressed: () => _removeWithUndo(dl, [it], tr('« {title} » supprimé', {'title': it.title})),
        ),
      ]),
    );
  }

  // ── VIDÉOS : films, puis épisodes groupés par série ─────────────────────────
  List<Widget> _videoSection(BuildContext context, Downloads dl, List<DownloadItem> videos, CvFormat f) {
    if (videos.isEmpty) {
      return [
        CvEmpty(icon: Icons.movie_outlined, title: tr('Aucune vidéo hors ligne'),
            message: tr('Le bouton Télécharger des fiches film et épisode les ajoute ici.')),
      ];
    }
    final films = videos.where((v) => !v.isSeries || v.showKey.isEmpty).toList();
    final shows = <String, List<DownloadItem>>{};
    for (final v in videos.where((v) => v.isSeries && v.showKey.isNotEmpty)) {
      shows.putIfAbsent(v.showKey, () => []).add(v);
    }
    return [
      if (films.isNotEmpty)
        CvGroupCard(
          title: tr('Films'),
          description: trn(films.length, '{n} film', '{n} films'),
          children: [for (final it in films) _videoRow(context, dl, it, f)],
        ),
      for (final e in shows.entries)
        CvGroupCard(
          title: e.key,
          description: trn(e.value.length, '{n} épisode', '{n} épisodes'),
          children: [for (final it in e.value) _videoRow(context, dl, it, f)],
        ),
    ];
  }

  String _fmtMin(int s) {
    final h = s ~/ 3600, m = (s % 3600) ~/ 60;
    if (CvLang.isEn) return h > 0 ? '${h}h ${m}m' : '$m min';
    return h > 0 ? '$h h ${m.toString().padLeft(2, '0')}' : '$m min';
  }

  Widget _videoRow(BuildContext context, Downloads dl, DownloadItem it, CvFormat f) {
    final done = it.status == DlStatus.done;
    final resume = _resume[it.key] ?? 0;
    final dur = it.durationHint;
    final resumeText = done && resume > 60 ? tr('Reprendre à {time}', {'time': _fmtMin(resume)}) : null;
    return CvListRow(
      height: 104,
      padding: EdgeInsets.symmetric(horizontal: CvSpace.padInner(f), vertical: CvSpace.s2),
      leading: _thumb(context, it, 56, 84, Icons.movie_outlined),
      title: it.title,
      subtitleWidget: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        _statusLine(f, it, doneText: resumeText),
        if (done && resume > 60 && dur > 0) ...[
          const SizedBox(height: CvSpace.s2),
          SizedBox(width: 160, child: CvProgressBar(value: resume / dur)),
        ],
      ]),
      onTap: done ? () => _playVideo(context, it) : null,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (done)
          CvIconButton(icon: Icons.play_arrow_rounded, tooltip: resumeText ?? tr('Lire'), onPressed: () => _playVideo(context, it)),
        if (dl.canRetry(it.key))
          CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Réessayer'), round: false, onPressed: () => dl.retry(it.key)),
        CvIconButton(
          icon: Icons.delete_outline_rounded,
          tooltip: tr('Supprimer'),
          round: false,
          onPressed: () async {
            if (await CvConfirm.show(context,
                title: tr('Supprimer ce téléchargement ?'),
                message: _sizes[it.key] != null
                    ? tr('« {title} » sera effacé de cet appareil ({size} libérés).', {'title': it.title, 'size': cvBytes(_sizes[it.key]!)})
                    : tr('« {title} » sera effacé de cet appareil.', {'title': it.title}),
                confirmLabel: tr('Supprimer'))) {
              dl.remove(it.key);
            }
          },
        ),
      ]),
    );
  }

  // Lecture d'une vidéo TÉLÉCHARGÉE : reprend à la position la plus fraîche (téléphone ou
  // serveur si joignable ; 0 si le titre est terminé — C4), et le lecteur, qui connaît
  // l'identité serveur du fichier, sauvegarde en local + pousse au serveur au retour en
  // ligne. Au retour : « Reprendre » relu une fois la dernière sauvegarde écrite.
  Future<void> _playVideo(BuildContext context, DownloadItem it) async {
    if (_opening) return;
    _opening = true;
    try {
      final app = context.read<AppState>();
      final nav = Navigator.of(context);
      final start = await app.startPositionForDownload(it);
      if (!context.mounted) return;
      await nav.push(MaterialPageRoute(
        builder: (_) => PlayerScreen(
          streamUrl: '',
          localPath: it.localPath,
          filePath: it.filePath.isEmpty ? null : it.filePath,
          isSeries: it.isSeries,
          showKey: it.showKey.isEmpty ? null : it.showKey,
          tmdbId: it.tmdbId,
          durationHint: it.durationHint,
          startAt: start,
          title: it.title,
        ),
      ));
      try { await app.afterPlayback(); } catch (_) {}   // hors-ligne : sans effet
      // Position de reprise relue (la ligne affiche « Reprendre à … » à jour).
      try { _resume[it.key] = await OfflineProgress.resumeAt(it.progressKey); } catch (_) {}
      if (mounted) setState(() {});
    } finally {
      _opening = false;
    }
  }

  // DownloadItem → objet titre jouable par le MusicController (l'audio vient du fichier LOCAL,
  // la pochette de la même image que d'habitude via cover_id).
  Map<String, dynamic> _toTrack(DownloadItem it) =>
      {'id': it.itemId, 'title': it.title, 'artist': it.subtitle, 'cover_id': it.coverId, 'has_cover': 0};
}
