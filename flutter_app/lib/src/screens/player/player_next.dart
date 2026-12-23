part of '../player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// PASSER · ÉPISODE SUIVANT · ÉCRAN DE FIN · BANDEAU POST-GÉNÉRIQUE
// DESIGN_SYSTEM §6.19 — PUI-04 / PUI-11 / PUI-12 / PUI-22
// ═══════════════════════════════════════════════════════════════════════════

/// « Passer l'intro / le récap / le générique » : pilule BLANCHE (19,7:1), barre accent
/// qui se VIDE sur la durée du segment, entrée en glissement + fondu (240 ms), focus
/// automatique sur TV quand les contrôles sont masqués (OK = passer).
class SkipPill extends StatelessWidget {
  const SkipPill({
    super.key,
    required this.m,
    required this.label,
    required this.drain,
    required this.onTap,
    this.focusNode,
  });

  final PlayerMetrics m;
  final String label;
  final double drain; // 1 → 0 sur la durée du segment
  final VoidCallback onTap;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final f = m.f;
    return TweenAnimationBuilder<double>(
      key: ValueKey<String>(label),
      tween: Tween<double>(begin: 0, end: 1),
      duration: CvMotion.of(context, CvMotion.base + const Duration(milliseconds: 40)),
      curve: CvMotion.standard,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset((1 - t) * CvSpace.s4, 0), child: child),
      ),
      child: CvFocusable(
        onTap: onTap,
        focusNode: focusNode,
        radius: m.skipH / 2,
        focusScale: CvFocusStyle.controlScaleFor(context),
        semanticLabel: label,
        child: ClipRRect(
          borderRadius: CvRadius.brPill,
          child: Container(
            height: m.skipH,
            padding: const EdgeInsets.symmetric(horizontal: CvSpace.s6),
            decoration: const BoxDecoration(color: CvColors.cta, boxShadow: CvShadows.e2),
            child: Stack(alignment: Alignment.center, children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                Text(label, style: CvType.title(f).copyWith(color: CvColors.ctaInk, fontWeight: FontWeight.w700)),
                const SizedBox(width: CvSpace.s2),
                Icon(Icons.skip_next_rounded, color: CvColors.ctaInk, size: f.isTv ? CvSizes.iconLg : CvSizes.iconMd),
              ]),
              Positioned(
                left: -CvSpace.s6, right: -CvSpace.s6, bottom: 0, height: PlayerMetrics.drainH,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: drain.clamp(0.0, 1.0),
                    heightFactor: 1,
                    child: const ColoredBox(color: CvColors.accent),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Carte « Épisode suivant » (C5) : still 16:9, « S1 · É5 · Titre », bouton principal
/// BLANC qui se REMPLIT sur 10 s (figé en pause / pendant un seek), « Regarder le
/// générique » en secondaire. Scène post-générique : pas de décompte.
class UpNextCard extends StatelessWidget {
  const UpNextCard({
    super.key,
    required this.m,
    required this.overline,
    required this.title,
    required this.stillUrl,
    required this.fill,
    required this.primaryLabel,
    required this.secondaryLabel,
    required this.onPrimary,
    required this.onSecondary,
    required this.primaryFocus,
    required this.secondaryFocus,
    this.note,
    this.noteIcon,
  });

  final PlayerMetrics m;
  final String overline;
  final String title;
  final String stillUrl;
  final double fill; // 0..1 ; < 0 = pas de décompte
  final String primaryLabel, secondaryLabel;
  final VoidCallback onPrimary, onSecondary;
  final FocusNode primaryFocus, secondaryFocus;
  final String? note;
  final IconData? noteIcon;

  @override
  Widget build(BuildContext context) {
    final f = m.f;
    final sw = m.stillW;
    final bh = CvSizes.buttonHeight(f);
    // Bouton principal BLANC dont le fond part de cta-pressed et se remplit sur 10 s.
    final Widget primary = CvFocusable(
      onTap: onPrimary,
      focusNode: primaryFocus,
      radius: CvRadius.md,
      focusScale: CvFocusStyle.controlScaleFor(context),
      semanticLabel: primaryLabel,
      child: ClipRRect(
        borderRadius: CvRadius.brMd,
        child: SizedBox(
          height: bh,
          child: Stack(fit: StackFit.expand, children: [
            ColoredBox(color: fill >= 0 ? CvColors.ctaPressed : CvColors.cta),
            if (fill > 0)
              Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: fill.clamp(0.0, 1.0),
                  heightFactor: 1,
                  child: const ColoredBox(color: CvColors.cta),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: CvSpace.s3),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(Icons.play_arrow_rounded, color: CvColors.ctaInk, size: CvSizes.buttonIcon(f)),
                const SizedBox(width: CvSpace.s1),
                Flexible(
                  child: Text(primaryLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: CvType.label(f).copyWith(color: CvColors.ctaInk)),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: CvMotion.of(context, CvMotion.slow),
      curve: CvMotion.standard,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, (1 - t) * CvSpace.s4), child: child),
      ),
      child: Container(
        width: m.upNextW,
        padding: EdgeInsets.all(CvSpace.padInner(f)),
        decoration: CvDecorations.player().copyWith(boxShadow: CvShadows.e3),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: CvRadius.brCard(f),
              child: SizedBox(
                width: sw, height: sw * 9 / 16,
                child: stillUrl.isNotEmpty
                    ? CachedNetworkImage(imageUrl: stillUrl, fit: BoxFit.cover,
                        memCacheWidth: decodeCap(context, sw),
                        errorWidget: (c, u, e) => const ColoredBox(color: CvColors.surface2))
                    : const ColoredBox(
                        color: CvColors.surface2,
                        child: Icon(Icons.live_tv_rounded, color: CvColors.text3)),
              ),
            ),
            const SizedBox(width: CvSpace.s3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(overline.toUpperCase(), style: CvType.overline(f)),
                const SizedBox(height: CvSpace.s1),
                Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
              ]),
            ),
          ]),
          if (note != null) ...[
            const SizedBox(height: CvSpace.s2),
            Row(children: [
              if (noteIcon != null) ...[
                Icon(noteIcon, size: CvSizes.iconSm, color: CvColors.accent),
                const SizedBox(width: CvSpace.s1),
              ],
              Flexible(child: Text(note!, style: CvType.caption(f))),
            ]),
          ],
          const SizedBox(height: CvSpace.s3),
          // Carte étroite (téléphone, TV) : boutons l'un sous l'autre, libellés entiers.
          if (m.upNextStacked) ...[
            primary,
            const SizedBox(height: CvSpace.s2),
            CvButton.secondary(label: secondaryLabel, focusNode: secondaryFocus, onPressed: onSecondary, expand: true),
          ] else
            Row(children: [
              Expanded(child: primary),
              const SizedBox(width: CvSpace.s2),
              Flexible(
                child: CvButton.secondary(label: secondaryLabel, focusNode: secondaryFocus, onPressed: onSecondary),
              ),
            ]),
        ]),
      ),
    );
  }
}

extension _NextX on _PlayerScreenState {
  void _doSkip((String, int, int) seg) {
    HapticFeedback.selectionClick();
    _seekToAbs(seg.$2);
    _armHide();
  }

  /// Bouton « Passer » (au-dessus de la barre si elle est visible, sinon à la marge).
  Widget _skipPill(PlayerMetrics m, (String, int, int) seg) {
    final pos = _absPos;
    final len = seg.$2 - seg.$3;
    final drain = len > 0 ? (seg.$2 - pos) / len : 1.0;
    return AnimatedPositioned(
      duration: CvMotion.of(context, CvMotion.base),
      curve: CvMotion.standard,
      right: m.insets.right,
      bottom: _chromeShown ? m.bottomChrome + CvSpace.s3 : m.insets.bottom,
      child: SkipPill(m: m, label: seg.$1, drain: drain, focusNode: _skipFocus, onTap: () => _doSkip(seg)),
    );
  }

  /// Carte « épisode suivant » pendant le générique, ou carte de FIN sans compte à
  /// rebours quand l'enchaînement a été annulé et que le fichier est fini (EP-10).
  Widget _upNextCard(PlayerMetrics m) {
    final ep = _nextEp!;
    final endMode = !_showAutoAdv;
    final vv = _video?.value;
    final paused = !(vv?.isPlaying ?? false);
    final seeking = _dragValue != null || _keySeekTarget != null || _seekRipple != 0 || _reloading ||
        (_seekDebounce?.isActive ?? false) || (vv?.isBuffering ?? false);
    String? note;
    IconData? noteIcon;
    double fill;
    String overline;
    if (endMode) {
      overline = _isChannel ? tr('Programme terminé') : tr('Épisode terminé');
      fill = -1;
    } else if (_hasPostCredits) {
      // Une scène suit le générique : on n'enchaîne PAS tout seul (pas de faux décompte).
      overline = _isChannel ? tr('À suivre') : tr('Épisode suivant');
      note = tr('Scène après le générique — reste jusqu\'au bout');
      noteIcon = Icons.theaters_rounded;
      fill = -1;
    } else {
      overline = _isChannel ? tr('À suivre') : tr('Épisode suivant');
      fill = 1 - (_autoAdvLeftMs / (_PlayerScreenState._autoAdvSecs * 1000)).clamp(0.0, 1.0);
      if (paused) {
        note = tr('Décompte en pause');
        noteIcon = Icons.pause_rounded;
      } else if (seeking) {
        note = tr('Décompte en attente');
        noteIcon = Icons.hourglass_empty_rounded;
      }
    }
    final title = _isChannel
        ? ep.label
        : '${tr('S{s} · É{e}', {'s': ep.seasonNumber, 'e': ep.episodeNumber})} · ${ep.label}';
    final still = (ep.stillPath.isNotEmpty && _api != null) ? _api!.imageUrl(ep.stillPath, size: 'w300') : '';
    return AnimatedPositioned(
      duration: CvMotion.of(context, CvMotion.base),
      curve: CvMotion.standard,
      right: m.insets.right,
      bottom: _chromeShown ? m.bottomChrome + CvSpace.s3 : m.insets.bottom,
      child: UpNextCard(
        m: m,
        overline: overline,
        title: title,
        stillUrl: still,
        fill: fill,
        note: note,
        noteIcon: noteIcon,
        primaryLabel: _isChannel ? tr('Titre suivant') : tr('Épisode suivant'),
        secondaryLabel: endMode ? tr('Fermer') : tr('Regarder le générique'),
        primaryFocus: _nextFocus,
        secondaryFocus: _cancelFocus,
        onPrimary: _playNext,
        onSecondary: () {
          // « Regarder le générique » = la carte disparaît pour CET épisode ; « Épisode
          // suivant » reste dans la rangée d'actions.
          _rebuild(() {
            if (endMode) {
              _endCardClosed = true;
            } else {
              _autoAdvCancelled = true;
            }
          });
          _requestFocusSafe(_controls ? _scrubFocus : _rootFocus);
        },
      ),
    );
  }

  /// Hauteur réservée par la carte « suivant » (les sous-titres passent au-dessus).
  double _upNextHeight(PlayerMetrics m) =>
      m.stillW * 9 / 16 + CvSizes.buttonHeight(m.f) * (m.upNextStacked ? 2 : 1) +
      (m.upNextStacked ? CvSpace.s2 : 0) + CvSpace.padInner(m.f) * 2 + CvSpace.s3 + CvSpace.s8;

  // ── Écran de fin (film ou dernier épisode) ───────────────────────────────────
  bool get _endScreenVisible {
    if (!_ready || _error != null || _isChannel || widget.isLiveStream || _endScreenDismissed) return false;
    if (_curFile == null || _nextEp != null) return false;   // série avec suite : carte « suivant »
    final tot = _total;
    if (tot < 600) return false;                             // bande-annonce, clip : rien à proposer
    final postScene = _hasPostCredit || _hasPostCredits;
    final trig = postScene ? tot - 2 : _creditsTrigger(tot);
    return trig > 0 && _absPos >= trig;
  }

  Future<void> _loadSuggestions() async {
    _suggestionsAsked = true;
    final fp = _curFile;
    if (widget.isSeries || fp == null || _api == null || _app.offline) return;
    try {
      final d = await _api!.movieDetail(fp);
      final list = (d['similar'] as List?) ?? const [];
      final picks = list
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((e) => e['in_library'] == true && '${e['poster_path'] ?? ''}'.isNotEmpty)
          .take(3)
          .toList();
      if (_curFile == fp) _rebuild(() => _suggestions = picks);
    } catch (_) {}
  }

  void _openSuggestion(Map<String, dynamic> s) {
    final tid = int.tryParse('${s['tmdb_id'] ?? s['id'] ?? ''}') ?? 0;
    final fp = '${s['file_path'] ?? ''}';
    Movie? mv;
    for (final x in _app.movies) {
      if ((tid > 0 && x.tmdbId == tid) || (fp.isNotEmpty && x.filePath == fp)) { mv = x; break; }
    }
    mv ??= Movie.fromJson(s);
    final target = mv;
    if (target.filePath.isEmpty) return;
    _cancelKeySeek();
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: target)));
  }

  void _replay() {
    _rebuild(() => _endScreenDismissed = false);
    _seekToAbs(0);
    if (_paused) _resumeVideo();
    _setControls(true);
  }

  Widget _endScreen(PlayerMetrics m) {
    final ins = m.insets;
    final landscape = !m.portrait;
    final vw = m.size.width * PlayerMetrics.endVideoFrac, vh = m.size.height * PlayerMetrics.endVideoFrac;
    final left = landscape ? ins.left + vw + CvSpace.s8 : ins.left;
    final top = landscape ? ins.top : ins.top + vh + CvSpace.s6;
    final f = m.f;
    final ep = (_epIndex >= 0 && _epIndex < _eps.length) ? _eps[_epIndex] : null;
    final title = (widget.isSeries && _seriesName.isNotEmpty) ? _seriesName : _curTitle;
    final atEnd = _total > 0 && _absPos >= _total - 2;
    final posterW = min(f.isTv ? CvSpace.s20 * 2 + CvSpace.s10 : CvSpace.s20 + CvSpace.s10,
        (m.size.width - left - ins.right - 2 * CvSpace.s4) / 3);
    return Positioned(
      left: left, top: top, right: ins.right, bottom: ins.bottom,
      child: FocusTraversalGroup(
        child: SingleChildScrollView(
          clipBehavior: Clip.none,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text((widget.isSeries ? tr('Fin de la série') : tr('Vous avez regardé')).toUpperCase(),
                style: CvType.overline(f)),
            const SizedBox(height: CvSpace.s1),
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
            if (ep != null && widget.isSeries)
              Text(_epLine(ep), maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
            const SizedBox(height: CvSpace.s4),
            Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
              CvButton.secondary(label: tr('Revoir'), icon: Icons.replay_rounded, focusNode: _endFocus, onPressed: _replay),
              CvButton.ghost(label: tr('Retour à la fiche'), icon: Icons.arrow_back_rounded, onPressed: _exitPlayer),
              if (!atEnd)
                CvButton.ghost(
                  label: tr('Regarder le générique'),
                  icon: Icons.subject_rounded,
                  onPressed: () => _rebuild(() => _endScreenDismissed = true),
                ),
            ]),
            if (_suggestions.isNotEmpty) ...[
              const SizedBox(height: CvSpace.s6),
              Text(tr('À découvrir'), style: CvType.title(f)),
              const SizedBox(height: CvSpace.s3),
              Row(children: [
                for (var i = 0; i < _suggestions.length; i++) ...[
                  if (i > 0) const SizedBox(width: CvSpace.s4),
                  _suggestionPoster(_suggestions[i], posterW, m),
                ],
              ]),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _suggestionPoster(Map<String, dynamic> s, double w, PlayerMetrics m) {
    final pp = '${s['poster_path'] ?? ''}';
    final title = '${s['title'] ?? s['name'] ?? ''}';
    return CvFocusable(
      radius: CvRadius.card(m.f),
      semanticLabel: title,
      onTap: () => _openSuggestion(s),
      child: ClipRRect(
        borderRadius: CvRadius.brCard(m.f),
        child: SizedBox(
          width: w, height: w * 1.5,
          child: pp.isEmpty || _api == null
              ? const ColoredBox(color: CvColors.surface2)
              : CachedNetworkImage(
                  imageUrl: _api!.imageUrl(pp, size: 'w342'), fit: BoxFit.cover,
                  memCacheWidth: decodeCap(context, w),
                  errorWidget: (c, u, e) => const ColoredBox(color: CvColors.surface2)),
        ),
      ),
    );
  }

  // ── Bandeau « scène cachée dans le générique » (en haut : jamais sur les répliques) ──
  Widget _postCreditBanner(PlayerMetrics m) {
    final n = _postCreditCount;
    final String msg;
    if (n > 1) {
      msg = tr('{n} scènes cachées dans le générique', {'n': n});
    } else if (_pcDuring && !_pcAfter) {
      msg = tr('Scène cachée au milieu du générique');
    } else {
      msg = tr('Scène cachée après le générique');
    }
    return Positioned(
      top: _chromeShown ? m.topChrome + CvSpace.s2 : m.insets.top,
      left: m.insets.left, right: m.insets.right,
      child: Center(
        child: Container(
          padding: const EdgeInsets.fromLTRB(CvSpace.s4, CvSpace.s1, CvSpace.s1, CvSpace.s1),
          decoration: CvDecorations.player(radius: CvRadius.pill).copyWith(boxShadow: CvShadows.e2),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.theaters_rounded, color: CvColors.accent, size: CvSizes.iconMd),
            const SizedBox(width: CvSpace.s2),
            Flexible(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(msg, style: CvType.bodySm(m.f).copyWith(fontWeight: FontWeight.w700)),
                Text(tr('Reste jusqu\'au bout !'), style: CvType.caption(m.f)),
              ]),
            ),
            CvIconButton(
              icon: Icons.close_rounded,
              tooltip: tr('Masquer l\'alerte'),
              round: false,
              onPressed: () => _rebuild(() => _pcDismissed = true),
            ),
          ]),
        ),
      ),
    );
  }
}
