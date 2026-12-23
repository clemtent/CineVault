part of '../player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// PANNEAU ÉPISODES — DESIGN_SYSTEM §6.19, PUI-04 / PUI-17
// ═══════════════════════════════════════════════════════════════════════════
//
// Onglets de saison focusables (CvSegmented), liste à HAUTEUR FIXE ouverte sur
// l'épisode en cours (focalisé d'office), vignette 16:9 décodée à sa taille (aucun flou
// par ligne), badge E05, progression (LIVE pour l'épisode en cours), disque VU (par
// compte), « Téléchargé » quand l'épisode est sur l'appareil.

extension _EpisodesX on _PlayerScreenState {
  // Saisons connues : depuis le détail complet si fourni, sinon dérivées des épisodes jouables.
  List<int> get _seasonList {
    final d = _seriesDetail;
    if (d != null && d.seasons.isNotEmpty) return d.seasons;
    final s = _eps.map((e) => e.seasonNumber).toSet().toList()..sort();
    return s;
  }

  List<Episode> _episodesOfSeason(int s) {
    final d = _seriesDetail;
    if (d != null) return d.episodesOf(s);
    return _eps.where((e) => e.seasonNumber == s).toList()
      ..sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
  }

  void _playEpisodeByFile(String fp) {
    final idx = _eps.indexWhere((e) => e.filePath == fp);
    if (idx >= 0) _playEpisode(idx);
  }

  // Progression (position, durée) de chaque épisode JOUABLE de la série, pour CE compte —
  // Api.progressBatch (POST /api/movies/progress-batch, par paquets de 500, accepté aussi
  // pour les épisodes) : passe par le client principal, un 401 déconnecte comme partout.
  Future<Map<String, ProgressInfo>?> _loadEpisodesProgress() async {
    final api = _api;
    if (api == null || _isChannel || _app.offline) return null;
    final paths = _eps.map((e) => e.filePath).where((p) => p.isNotEmpty);
    if (paths.isEmpty) return null;
    return api.progressBatch(paths, timeout: const Duration(seconds: 6));
  }

  void _showEpisodes() {
    final seasons = _seasonList;
    final curSeason = _epIndex >= 0 && _epIndex < _eps.length
        ? _eps[_epIndex].seasonNumber
        : (seasons.isNotEmpty ? seasons.first : 1);
    _panelSeason = seasons.contains(curSeason) ? curSeason : (seasons.isNotEmpty ? seasons.first : 1);
    // Barres de progression : « Reprendre » ne garde QU'UN épisode par série → on complète
    // avec la progression de TOUS les épisodes (un seul appel groupé, rafraîchi à l'ouverture).
    final ipByPath = {
      for (final ip in _app.inProgress)
        ip.filePath: ProgressInfo(position: ip.position, duration: ip.duration, finished: ip.finished),
    };
    var progress = ipByPath;
    var showSpoilers = false;
    // Épisodes présents sur l'appareil (lecture locale, hors-ligne) — lu une fois, pas au build.
    final dl = Downloads.instance;
    final local = <String>{
      if (dl != null)
        for (final e in _eps)
          if (e.filePath.isNotEmpty && dl.videoItemFor(e.filePath) != null) e.filePath,
    };
    StateSetter? sheetSet;
    _loadEpisodesProgress().then((loaded) {
      if (!mounted || loaded == null) return;
      progress = {...ipByPath, ...loaded};
      sheetSet?.call(() {});
    });
    final m0 = PlayerMetrics.of(context);
    final tw = m0.tv ? CvSpace.s16 * 2 : m0.episodeThumbW;
    final extent = tw * 9 / 16 + CvSpace.s4 + 2;
    // La liste s'ouvre CENTRÉE sur l'épisode en cours (focalisé d'office à la télécommande).
    final openSeason = _panelSeason;
    final curIdx = _episodesOfSeason(_panelSeason).indexWhere((e) => e.filePath == _curFile);
    final listCtrl = ScrollController(initialScrollOffset: curIdx > 1 ? (curIdx - 1) * extent : 0);

    _playerSheet<void>(
      title: _seriesName.isNotEmpty ? _seriesName : tr('Épisodes'),
      scroll: false,
      wide: true,
      body: (ctx, setSheet, m) {
        sheetSet = setSheet;
        final eps = _episodesOfSeason(_panelSeason);
        final curInSeason = eps.any((e) => e.filePath == _curFile);
        final currentEpisode = _epIndex >= 0 && _epIndex < _eps.length ? _eps[_epIndex] : null;
        final isSeries = widget.isSeries && !_isChannel;
        final spoilers = EpisodeSpoilers(_nextEp ?? currentEpisode, revealed: !isSeries || showSpoilers);
        final toggle = Padding(
          padding: EdgeInsets.symmetric(horizontal: CvSpace.padInner(m.f)),
          child: Align(
            alignment: Alignment.centerLeft,
            child: CvButton.ghost(
              label: spoilers.toggleLabel,
              icon: showSpoilers ? Icons.visibility_off_outlined : Icons.visibility_outlined,
              size: CvButtonSize.sm,
              onPressed: () => setSheet(() => showSpoilers = !showSpoilers),
            ),
          ),
        );
        if (m.tv) {
          final current = eps.indexWhere((e) => e.filePath == _curFile);
          final scale = MediaQuery.textScalerOf(ctx).scale(1).clamp(1.0, 1.5);
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (isSeries) toggle,
            Expanded(child: CvTvEpisodeBrowser(seasons: seasons, season: _panelSeason,
              onSeason: (season) => setSheet(() => _panelSeason = season),
              enabled: [for (final ep in eps) ep.filePath.isNotEmpty],
              initialIndex: max(0, current), itemExtent: (CvSpace.s20 + CvSpace.s3) * scale,
              itemBuilder: (_, index, node) => _episodeRow(ctx, eps[index], progress, m, tw, local, spoilers,
                  focusNode: node))),
          ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (isSeries) toggle,
          if (seasons.length > 1)
            Padding(
              padding: EdgeInsets.fromLTRB(CvSpace.padInner(m.f), 0, CvSpace.padInner(m.f), CvSpace.s2),
              child: CvSegmented<int>(
                segments: [for (final s in seasons) CvSegment(s, s == 0 ? tr('Spéciaux') : tr('Saison {s}', {'s': s}))],
                selected: _panelSeason,
                autofocusSelected: !curInSeason,
                onChanged: (s) => setSheet(() => _panelSeason = s),
              ),
            ),
          Expanded(
            child: eps.isEmpty
                ? Center(child: Text(tr('Aucun épisode'), style: CvType.bodySm(m.f).copyWith(color: CvColors.text2)))
                // Changement de saison en fondu enchaîné ; seule la saison ouverte au départ
                // garde le contrôleur centré sur l'épisode en cours (les autres partent du haut).
                : AnimatedSwitcher(
                    duration: CvMotion.of(context, CvMotion.base),
                    child: ListView.builder(
                      key: ValueKey<int>(_panelSeason),
                      controller: _panelSeason == openSeason ? listCtrl : null,
                      primary: false,
                      itemExtent: extent,
                      padding: const EdgeInsets.only(top: CvSpace.s1, bottom: CvSpace.s3),
                      itemCount: eps.length,
                      itemBuilder: (c, i) => _episodeRow(ctx, eps[i], progress, m, tw, local, spoilers),
                    ),
                  ),
          ),
        ]);
      },
    ).whenComplete(() {
      sheetSet = null;
      // Le futur se termine au pop, AVANT la fin de l'animation de fermeture : la liste
      // utilise encore le contrôleur quelques centaines de ms → libération différée.
      Future.delayed(const Duration(seconds: 1), listCtrl.dispose);
    });
  }

  Widget _episodeRow(BuildContext sheetCtx, Episode ep, Map<String, ProgressInfo> progressByPath,
      PlayerMetrics m, double tw, Set<String> local, EpisodeSpoilers spoilers, {FocusNode? focusNode}) {
    final playable = ep.filePath.isNotEmpty;
    final cur = playable && ep.filePath == _curFile;
    final ip = progressByPath[ep.filePath];
    final prog = (ip != null && ip.duration > 0) ? (ip.position / ip.duration).clamp(0.0, 1.0) : 0.0;
    final watched = ep.watched || (ip?.finished ?? false);
    final hidden = spoilers.hides(ep.seasonNumber, ep.episodeNumber, watched: watched || cur);
    final meta = <String>[
      if (ep.runtime > 0) fmtMinutes(ep.runtime),
      if (ep.airDate.length >= 4) ep.airDate.substring(0, 4),
    ].join(' · ');
    final still = !hidden && ep.stillPath.isNotEmpty && _api != null
        ? _api!.imageUrl(ep.stillPath, size: 'w300') : '';
    final badge = 'E${ep.episodeNumber.toString().padLeft(2, '0')}';
    final Widget thumb = cur
        // Épisode en cours : progression LIVE (position / durée), à la cadence du lecteur.
        ? ValueListenableBuilder<int>(
            valueListenable: _tick,
            builder: (context, _, __) => _thumb(still, tw, m, badge: badge, current: true,
                progress: _total > 0 ? (_absPos / _total).clamp(0.0, 1.0) : 0),
          )
        : _thumb(still, tw, m, badge: badge, progress: watched ? 0 : prog, watched: watched, locked: !playable);
    final String sub;
    if (!playable) {
      sub = ep.airDate.isNotEmpty ? tr('À venir · {date}', {'date': ep.airDate}) : tr('Indisponible');
    } else if (cur) {
      sub = meta.isEmpty ? tr('En cours') : tr('En cours · {meta}', {'meta': meta});
    } else {
      sub = meta;
    }
    return _SheetRow(
      m: m,
      title: hidden ? tr('Épisode {n}', {'n': ep.episodeNumber}) : ep.label,
      subtitle: sub,
      thumb: thumb,
      selected: cur,
      autofocus: focusNode == null && cur,
      focusNode: focusNode,
      dimmed: !playable,
      badges: local.contains(ep.filePath) ? [tr('Téléchargé')] : const [],
      extra: hidden || ep.overview.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: CvSpace.s1),
              child: Text(ep.overview, maxLines: m.phone || m.tv ? 1 : 2, overflow: TextOverflow.ellipsis,
                  style: CvType.caption(m.f).copyWith(color: cur && !m.tv ? CvColors.ctaInk : null)),
            ),
      onTap: playable
          ? () { Navigator.pop(sheetCtx); if (!cur) _playEpisodeByFile(ep.filePath); }
          : null,
    );
  }
}
