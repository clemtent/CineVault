part of '../player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// FEUILLES ET PANNEAUX DU LECTEUR (PlayerSheet) — DESIGN_SYSTEM §6.19, PUI-06/07/13/23
// ═══════════════════════════════════════════════════════════════════════════
//
//  · Téléphone : feuille du bas (rayon xl, poignée 36 × 4, 85 % max, TOUJOURS défilante).
//  · Panneaux flottants arrondis : bas au téléphone, côté sur tablette / TV.
//  · Verre translucide sur tous les formats, flou borné au rectangle du panneau.
//  · Lignes = CvFocusable (règle « ligne » : surface-3 + barre blanche à gauche ; TV :
//    inversion blanche), focus initial sur l'élément sélectionné, Retour ferme.
//  · « Audio et sous-titres » : UN niveau, 2 colonnes, sélection immédiate sans fermer.

extension _MenusX on _PlayerScreenState {
  void _showTitleInfo() {
    final ep = _epIndex >= 0 && _epIndex < _eps.length ? _eps[_epIndex] : null;
    Movie? movie;
    for (final item in _app.movies) {
      if ((_curFile ?? '').isNotEmpty && item.filePath == _curFile) { movie = item; break; }
    }
    final overview = ep != null && ep.overview.isNotEmpty ? ep.overview :
      movie?.overview ?? _seriesDetail?.overview ?? '';
    final genres = movie?.genres ?? _seriesDetail?.genres ?? const <String>[];
    _playerSheet<void>(title: tr('Informations'), scroll: false,
      body: (_, _, _) => CvTvReadingPanel(title: ep?.title ?? movie?.title ?? _curTitle,
        subtitle: ep == null ? (widget.isLiveStream ? tr('En direct') : tr('Film')) :
          '${_seriesDetail?.name ?? widget.seriesName} · ${tr('Saison {s} · Épisode {e}', {'s': ep.seasonNumber, 'e': ep.episodeNumber})}',
        overview: overview,
        facts: [
          if (movie != null && movie.year > 0) (tr('Année'), '${movie.year}'),
          if (genres.isNotEmpty) (tr('Genres'), genres.join(' · ')),
          if (_total > 0) (tr('Durée'), _fmt(_total)),
          if (overview.isEmpty) (tr('Synopsis'), tr('Aucun synopsis disponible pour ce titre.')),
        ]));
  }

  void _showVolume() => _playerSheet<void>(title: tr('Volume du lecteur'),
    body: (_, setSheet, _) => CvTvVolumeControl(value: _volume, onChanged: (value) {
      _volume = value.clamp(0, 1);
      _video?.setVolume(_volume);
      setSheet(() {});
    }));

  Future<T?> _playerSheet<T>({
    required String title,
    required Widget Function(BuildContext ctx, StateSetter setSheet, PlayerMetrics m) body,
    bool scroll = true,
    bool wide = false,
  }) {
    final m0 = PlayerMetrics.of(context);
    final origin = FocusManager.instance.primaryFocus;
    Future<T?> restore(Future<T?> result) => result.whenComplete(() {
      if (!mounted || !m0.tv) return;
      if (_isTopRoute) _setControls(true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final current = FocusManager.instance.primaryFocus;
        final currentContext = current?.context;
        if (current != null && current is! FocusScopeNode && current.canRequestFocus &&
            currentContext != null && (ModalRoute.of(currentContext)?.isCurrent ?? false) &&
            (current.ancestors.contains(_rootFocus) || current == origin || !_isTopRoute)) { return; }
        final originContext = origin?.context;
        if (originContext != null && origin!.canRequestFocus &&
            (ModalRoute.of(originContext)?.isCurrent ?? false)) {
          origin.requestFocus();
          return;
        }
        if (!_isTopRoute) return;
        _setControls(true, focus: origin?.context != null && origin!.canRequestFocus ? origin : _settingsFocus);
      });
      WidgetsBinding.instance.scheduleFrame();
    });
    Widget header(BuildContext ctx, PlayerMetrics m, {required bool closeBtn}) => Padding(
          padding: EdgeInsets.fromLTRB(CvSpace.padInner(m.f), CvSpace.s3, CvSpace.s2, CvSpace.s2),
          child: Row(children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.titleLg(m.f)),
              ),
            ),
            if (closeBtn)
              CvIconButton(
                icon: Icons.close_rounded,
                tooltip: tr('Fermer'),
                round: false,
                onPressed: () => Navigator.of(ctx).maybePop(),
              ),
          ]),
        );
    if (m0.phone) {
      return showModalBottomSheet<T>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        barrierColor: CvColors.bg.withValues(alpha: 0.10),
        builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
          final m = PlayerMetrics.of(ctx);
          final content = body(ctx, setSheet, m);
          return CvPlayerPanel(format: m.f, size: m.size, safe: m.pad, width: m.size.width,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    const SizedBox(height: CvSpace.s2),
                    Center(
                      child: Container(
                        width: CvSpace.s8 + CvSpace.s1, height: CvSpace.s1,
                        decoration: const BoxDecoration(color: CvColors.stroke3, borderRadius: CvRadius.brXs),
                      ),
                    ),
                    header(ctx, m, closeBtn: true),
                    Flexible(
                      child: scroll
                          ? SingleChildScrollView(
                              padding: const EdgeInsets.only(bottom: CvSpace.s3), child: content)
                          : content,
                    ),
            ]),
          );
        }),
      );
    }
    // Tablette / TV : panneau flottant à droite, focus piégé dans la route.
    return restore(showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: tr('Fermer'),
      barrierColor: CvColors.bg.withValues(alpha: 0.10),
      transitionDuration: CvMotion.of(context, CvMotion.slow),
      pageBuilder: (ctx, a, b) => StatefulBuilder(builder: (ctx, setSheet) {
        final m = PlayerMetrics.of(ctx);
        final w = wide
            ? (m.tv ? m.size.width * 0.55 : min(m.size.width * 0.6, CvSheet.sideWidth * 1.5))
            : m.sideSheetW;
        final content = body(ctx, setSheet, m);
        return CvPlayerPanel(format: m.f, size: m.size, safe: m.pad, width: w,
          child: _playerPanel(m, Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    header(ctx, m, closeBtn: true),
                    if (m.tv) Padding(padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4),
                      child: Text(tr('OK pour choisir · Retour pour fermer'), style: CvType.caption(m.f))),
                    Expanded(
                      child: scroll
                          ? SingleChildScrollView(
                              padding: const EdgeInsets.only(bottom: CvSpace.s4), child: content)
                          : content,
                    ),
          ])),
        );
      }),
      transitionBuilder: (ctx, a, b, child) {
        final motion = CurvedAnimation(parent: a, curve: CvMotion.standard, reverseCurve: CvMotion.exit);
        return FadeTransition(opacity: motion, child: SlideTransition(
          position: Tween<Offset>(begin: const Offset(.08, 0), end: Offset.zero).animate(motion),
          child: ScaleTransition(scale: Tween<double>(begin: .98, end: 1).animate(motion), child: child)));
      },
    ));
  }

  Widget _playerPanel(PlayerMetrics m, Widget child) => m.tv ? Focus(canRequestFocus: false,
    onKeyEvent: (node, event) => [LogicalKeyboardKey.mediaPlay, LogicalKeyboardKey.mediaPause,
      LogicalKeyboardKey.mediaPlayPause].contains(event.logicalKey) ? _onKey(node, event) : KeyEventResult.ignored,
    child: child) : child;

  Widget _sheetSection(PlayerMetrics m, String t) => Padding(
        padding: EdgeInsets.fromLTRB(CvSpace.padInner(m.f), CvSpace.s4, CvSpace.padInner(m.f), CvSpace.s2),
        child: Semantics(header: true, child: Text(t.toUpperCase(), style: CvType.overline(m.f))),
      );

  // ── Qualité ────────────────────────────────────────────────────────────────
  String _qualityLabel(String q) {
    switch (q) {
      case 'native':   return tr('Automatique');
      case 'original': return tr('Originale');
      default:         return q;
    }
  }

  void _setQuality(String q) {
    if (q == _quality) return;
    // Choix EXPLICITE : il prime sur la 1080p imposée par l'appareil (pas de 4K matérielle).
    _rebuild(() {
      _quality = q;
      _autoLowered = false;
      _capByDevice = false;
      if (q == 'original') { _fallbackLevel = 0; _hlsOff = false; }
    });
    _showToast(tr('Qualité : {q}', {'q': _qualityLabel(q)}), icon: Icons.hd_rounded);
    _reloadAt(_absPos);   // recharge le flux à la nouvelle qualité, même position
  }

  // Construit les options depuis /api/quality-tracks : automatique, originale et
  // paliers explicites ≥ 720p (1080p, 720p).
  // Le 480p n'est jamais proposé (minimum 720p demandé).
  List<(String, String, String?)> _qualityOptions() {
    final out = <(String, String, String?)>[
      ('native', tr('Automatique'), tr('Conserve l’image d’origine lorsque le format le permet')),
    ];
    for (final t in _qualityTracks) {
      final mm = Map<String, dynamic>.from(t as Map);
      final id = '${mm['id']}';
      final h = (mm['height'] as num?)?.toInt() ?? 0;
      final label = '${mm['label'] ?? id}';
      final source = mm['source_gb_hour'] as num?;
      final budget = mm['budget_gb_hour'] as num?;
      String rate(num value) => CvLang.isEn
          ? '${value.toStringAsFixed(1)} GB/h'
          : '${value.toStringAsFixed(1).replaceAll('.', CvLang.isEn ? '.' : ',')} ${CvLang.isEn ? 'GB' : 'Go'}/h';
      if (mm['native'] == true) {
        // « native » côté API = résolution SOURCE → on la demande en `original` (sans plafond).
        out.add(('original', label, source != null ? tr('Original estimé · {rate}', {'rate': rate(source)}) :
            (h >= 2160 ? tr('Qualité max · débit élevé') : null)));
      } else if (h >= 720) {
        out.add((id, label, budget != null ? tr('Budget haut estimé · {rate}', {'rate': rate(budget)}) : null));
      }
    }
    return out;
  }

  // ── Affichage / vitesse ────────────────────────────────────────────────────
  void _setFit(_Fit f) {
    final previousSurface = _onSurface;
    _rebuild(() { _fit = f; _scale = 1.0; _offset = Offset.zero; });
    // Sortie vidéo directe (vraie 4K TV) : l'image ne suit ni recadrage ni étirement →
    // retour au rendu classique, à la même position.
    // Le recadrage suspend la sortie directe ; revenir à Normal la rétablit.
    // _surfaceOff est réservé à une véritable erreur de la sortie native.
    if (previousSurface != _wantsSurface) {
      _reloadAt(_absPos);
    }
  }

  void _setSpeed(double s) {
    if (widget.isLiveStream || _waitingForRoomHost) return;
    _syncRel();   // la position avancée à l'ancienne vitesse est d'abord rattrapée
    _rebuild(() => _speed = s);
    try { _video?.setPlaybackSpeed(s); } catch (_) {}
    _publishVideoRoom();
    _showToast(tr('Vitesse : {s}', {'s': _speedLabel(s)}), icon: Icons.speed_rounded);
  }

  static const List<double> _speeds = [0.5, 0.75, 1.0, 1.25, 1.5];

  void _showSpeedSheet() {
    _playerSheet<void>(
      title: tr('Vitesse de lecture'),
      body: (ctx, setSheet, m) => Column(mainAxisSize: MainAxisSize.min, children: [
        for (final s in _speeds)
          _SheetRow(
            m: m,
            radio: true,
            selected: _speed == s,
            autofocus: _speed == s,
            title: s == 1.0 ? tr('Normale (1×)') : _speedLabel(s),
            onTap: () { _setSpeed(s); setSheet(() {}); },
          ),
      ]),
    );
  }

  Future<void> _showFitSheet() => _playerSheet<void>(
    title: tr('Format de l’image'),
    body: (_, setSheet, m) => Column(mainAxisSize: MainAxisSize.min, children: [
      for (final option in const [
        (_Fit.normal, 'Normal', 'Toute l’image, proportions conservées'),
        (_Fit.zoom, 'Zoom', 'Remplir l’écran en recadrant les bords'),
        (_Fit.stretch, 'Étiré', 'Remplir l’écran en adaptant les proportions'),
      ]) _SheetRow(m: m, radio: true, selected: _fit == option.$1,
        autofocus: _fit == option.$1, title: tr(option.$2), subtitle: tr(option.$3),
        onTap: () { _setFit(option.$1); setSheet(() {}); }),
    ]));

  // ── Minuteur de veille ──────────────────────────────────────────────────────
  void _setSleep(String? mode) {
    _rebuild(() {
      _sleepMode = mode;
      if (mode == null || mode == 'episode') {
        _sleepEnd = null;
      } else {
        final mins = int.tryParse(mode) ?? 0;
        _sleepEnd = mins > 0 ? DateTime.now().add(Duration(minutes: mins)) : null;
      }
    });
    final label = mode == null
        ? tr('Minuteur désactivé')
        : (mode == 'episode' ? tr('Pause à la fin de l\'épisode') : tr('Pause dans {d}', {'d': _durLabel(mode)}));
    _showToast(label, icon: Icons.bedtime_rounded);
  }

  // Libellé d'une durée de minuteur en minutes : « 45 min », « 1 h », « 1 h 30 ».
  String _durLabel(String mins) {
    final mm = int.tryParse(mins) ?? 0;
    if (mm < 60) return '$mm min';
    final h = mm ~/ 60, r = mm % 60;
    if (CvLang.isEn) return r == 0 ? '$h h' : '$h h $r min';
    return r == 0 ? '$h h' : '$h h $r';
  }

  void _showSleepMenu() {
    final opts = <(String?, String)>[
      (null, tr('Désactivé')),
      if (_hasEps || widget.isSeries) ('episode', tr('À la fin de l\'épisode')),
      ('15', '15 minutes'), ('30', '30 minutes'), ('45', '45 minutes'), ('60', tr('1 heure')), ('90', tr('1 h 30')),
    ];
    _playerSheet<void>(
      title: tr('Minuteur de veille'),
      body: (ctx, setSheet, m) => Column(mainAxisSize: MainAxisSize.min, children: [
        for (final o in opts)
          _SheetRow(
            m: m,
            radio: true,
            selected: _sleepMode == o.$1,
            autofocus: _sleepMode == o.$1,
            title: o.$2,
            onTap: () { Navigator.pop(ctx); _setSleep(o.$1); },
          ),
      ]),
    );
  }

  // ── Réglages (qualité · affichage · vitesse · pistes · chapitres · veille · infos) ──
  void _showSettings() {
    _playerSheet<void>(
      title: tr('Réglages'),
      body: (ctx, setSheet, m) {
        final pad = EdgeInsets.symmetric(horizontal: CvSpace.padInner(m.f));
        final active = _audioIdx ?? _defaultAudio;
        final audioLbl = active != null && active < _audio.length
            ? '${(_audio[active] as Map)['label'] ?? ''}' : tr('Par défaut');
        final subLbl = _subSel >= 0 && _subSel < _subs.length
            ? '${(_subs[_subSel] as Map)['label'] ?? (_subs[_subSel] as Map)['name'] ?? tr('Activés')}'
            : tr('Désactivés');
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (!_isLocal && !widget.isLiveStream) ...[
            _sheetSection(m, tr('Qualité de lecture')),
            ..._qualityOptions().map((o) => _SheetRow(
                  m: m,
                  radio: true,
                  selected: _quality == o.$1,
                  autofocus: _quality == o.$1,   // télécommande : le focus part de la qualité active
                  title: o.$2,
                  subtitle: o.$3,
                  onTap: () { _setQuality(o.$1); setSheet(() {}); },
                )),
            if (_networkQuality case final preference?)
              _SheetRow(m: m, leading: Icons.bookmark_add_outlined,
                title: tr('Mémoriser la qualité pour cet appareil'),
                subtitle: '${preference.label} · ${_qualityLabel(_quality)}',
                onTap: () async {
                  final api = _api;
                  if (api == null) return;
                  await preference.save(api.baseUrl, _app.user?.id, _quality);
                  if (mounted) _showToast(tr('Qualité retenue pour {x}', {'x': preference.label}), icon: Icons.bookmark_added_rounded);
                }),
          ],
          _sheetSection(m, tr('Affichage')),
          if (m.tv)
            _SheetRow(m: m, leading: Icons.aspect_ratio_rounded, title: tr('Format de l’image'),
              subtitle: switch (_fit) { _Fit.normal => tr('Normal'), _Fit.zoom => tr('Zoom'), _Fit.stretch => tr('Étiré') },
              autofocus: _isLocal || widget.isLiveStream, chevron: true,
              onTap: () async { await _showFitSheet(); if (ctx.mounted) setSheet(() {}); })
          else
          Padding(
            padding: pad,
            child: CvSegmented<_Fit>(
              segments: [
                CvSegment(_Fit.normal, tr('Normal'), icon: Icons.crop_free_rounded),
                CvSegment(_Fit.zoom, tr('Zoom'), icon: Icons.zoom_out_map_rounded),
                CvSegment(_Fit.stretch, tr('Étiré'), icon: Icons.aspect_ratio_rounded),
              ],
              selected: _fit,
              autofocusSelected: _isLocal || widget.isLiveStream,
              onChanged: (f) { _setFit(f); setSheet(() {}); },
            ),
          ),
          if (!widget.isLiveStream && !_isChannel) ...[
            _sheetSection(m, tr('Vitesse')),
            if (m.tv)
              _SheetRow(m: m, leading: Icons.speed_rounded, title: tr('Vitesse de lecture'),
                subtitle: _speedLabel(_speed), chevron: true,
                onTap: () async {
                  // La fiche de réglages reste montée : Retour restitue cette ligne.
                  await _playerSheet<void>(title: tr('Vitesse de lecture'),
                    body: (_, choose, metrics) => Column(mainAxisSize: MainAxisSize.min, children: [
                      for (final speed in _speeds) _SheetRow(m: metrics, radio: true,
                        selected: _speed == speed, autofocus: _speed == speed,
                        title: speed == 1 ? tr('Normale (1×)') : _speedLabel(speed),
                        onTap: () { _setSpeed(speed); choose(() {}); }),
                    ]));
                  if (ctx.mounted) setSheet(() {});
                })
            else
            Padding(
              padding: pad,
              child: CvSegmented<double>(
                segments: [for (final s in _speeds) CvSegment(s, _speedLabel(s))],
                selected: _speed,
                onChanged: (s) { _setSpeed(s); setSheet(() {}); },
              ),
            ),
          ],
          _sheetSection(m, 'Options'),
          if (_audio.length > 1 || _subs.isNotEmpty)
            _SheetRow(
              m: m,
              leading: Icons.subtitles_rounded,
              title: tr('Audio et sous-titres'),
              subtitle: '$audioLbl · $subLbl',
              chevron: true,
              onTap: () { Navigator.pop(ctx); _showAudioSubs(); },
            ),
          if (_chapters.isNotEmpty)
            _SheetRow(
              m: m,
              leading: Icons.format_list_bulleted_rounded,
              title: tr('Chapitres'),
              subtitle: CvLang.isEn && _chapters.length == 1
                  ? tr('{n} chapitre', {'n': 1})
                  : tr('{n} chapitres', {'n': _chapters.length}),
              chevron: true,
              onTap: () { Navigator.pop(ctx); _showChapters(); },
            ),
          _SheetRow(
            m: m,
            leading: _sleepMode != null ? Icons.bedtime_rounded : Icons.bedtime_outlined,
            title: tr('Minuteur de veille'),
            subtitle: _sleepMode == null
                ? tr('Désactivé')
                : (_sleepMode == 'episode' ? tr('Fin d\'épisode') : _durLabel(_sleepMode!)),
            chevron: true,
            onTap: () { Navigator.pop(ctx); _showSleepMenu(); },
          ),
          _SheetRow(
            m: m,
            leading: Icons.graphic_eq_rounded,
            title: tr('Identifier la musique'),
            chevron: true,
            onTap: () { Navigator.pop(ctx); Shazam.identify(context); },
          ),
          _sheetSection(m, tr('Infos de lecture')),
          Padding(padding: pad, child: _playbackInfo(m)),
          if (_canBufferLive) ...[
            _SheetRow(m: m, leading: Icons.history,
              title: _liveDvr ? tr('Désactiver le retour en arrière') : tr('Activer le retour en arrière'),
              onTap: () { Navigator.pop(ctx); _setLiveBuffer(!_liveDvr); }),
            if (_liveDvr) ...[
              _SheetRow(m: m, leading: Icons.replay_30, title: tr('Reculer de 30 secondes'),
                onTap: () { Navigator.pop(ctx); _rewindLive(); }),
              _SheetRow(m: m, leading: Icons.live_tv, title: tr('Revenir au direct'),
                onTap: () { Navigator.pop(ctx); _liveGoLive(); }),
            ],
          ],
          if (_videoRoomAvailable)
            _SheetRow(m: m, leading: Icons.groups_outlined,
              title: tr('Salon vidéo'), chevron: true,
              onTap: () { Navigator.pop(ctx); _showVideoRoomPanel(); }),
          if (_api != null)
            _SheetRow(m: m, leading: Icons.flag_outlined,
              title: tr('Signaler un problème de lecture'),
              onTap: () { Navigator.pop(ctx); _reportPlayback(); }),
        ]);
      },
    );
  }

  /// Infos de lecture (façon Plex « Direct Play / Transcode ») : on sait POURQUOI l'image
  /// est moins nette — mode, résolution source → flux, piste audio, tampon (PUI-23).
  Widget _playbackInfo(PlayerMetrics m) {
    final v = _video;
    final String mode;
    if (_isLocal) {
      mode = tr('Fichier téléchargé (sur l\'appareil)');
    } else if (widget.isLiveStream) {
      mode = tr('Direct TV (HLS)');
    } else if (_fallbackLevel >= 1) {
      mode = tr('Mode compatible (H.264 + AAC, secours)');
    } else if (_useHls) {
      mode = tr('HLS (transcodage segmenté)');
    } else if (_needsTranscode) {
      mode = _hlsOff ? tr('Transcodage (flux de secours)') : tr('Transcodage');
    } else {
      mode = tr('Lecture directe');
    }
    int srcH = _srcH;
    if (srcH <= 0) {
      for (final t in _qualityTracks) {
        if (t is Map && t['native'] == true) srcH = (t['height'] as num?)?.toInt() ?? 0;
      }
    }
    final sz = (v != null && v.value.isInitialized) ? v.value.size : Size.zero;
    final flux = sz.height > 0 ? '${sz.width.round()}×${sz.height.round()}' : '—';
    final dq = _decodedQuality;
    final check = _checkedStream?.$2;
    String hdr(String? value) => switch (value) {
      'sdr' => 'SDR',
      'hdr10' => 'HDR10',
      'hlg' => 'HLG',
      'dolby_vision' => 'Dolby Vision',
      _ => tr('HDR non mesuré'),
    };
    final sourceSignal = srcH > 0 ? '${srcH}p · ${hdr(check?.sourceHdr)}' : tr('Indéterminé');
    final servedHeight = check?.outputHeight ?? 0;
    final servedSignal = servedHeight > 0 ? '${servedHeight}p · ${hdr(check?.outputHdr)}' : tr('Indéterminé');
    final a = _audioIdx ?? _defaultAudio;
    final audio = a != null && a < _audio.length ? '${(_audio[a] as Map)['label'] ?? '—'}' : tr('Piste par défaut');
    final ahead = max(0, (_bufferedEnd() - _absPos).round());
    final rows = <(String, String)>[
      (tr('Mode'), mode),
      (tr('Qualité'), _autoLowered
          ? tr('{q} (réseau lent)', {'q': _qualityLabel(_quality)})
          : (_capByDevice ? tr('{q} (maximum de l\'appareil)', {'q': _qualityLabel(_quality)}) : _qualityLabel(_quality))),
      (tr('Fichier'), sourceSignal),
      if (!_isLocal) (tr('Flux servi'), servedSignal),
      (tr('Image décodée'), '$flux${dq != null ? ' ($dq)' : ''} · ${tr('HDR de sortie non mesuré')}'),
      (tr('Rendu'), _onSurface ? tr('Sortie vidéo directe (4K native)') : tr('Dans l\'interface')),
      (tr('Appareil'), VideoCaps.describe()),
      (tr('Audio'), audio),
      (tr('Tampon'), v != null && v.value.isInitialized ? tr('{n} s d\'avance', {'n': ahead}) : '—'),
    ];
    return Container(
      padding: EdgeInsets.all(CvSpace.padInner(m.f) - CvSpace.s1),
      decoration: CvDecorations.solid(color: CvColors.surface1, radius: CvRadius.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final r in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: CvSpace.s1),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: m.tv ? CvSpace.s20 + CvSpace.s10 : CvSpace.s20 + CvSpace.s4,
                  child: Text(r.$1, style: CvType.caption(m.f))),
              Expanded(child: Text(r.$2, style: CvType.bodySm(m.f))),
            ]),
          ),
      ]),
    );
  }

  // ── Audio et sous-titres (UN niveau, 2 colonnes, sélection immédiate) ────────
  List<String> _audioBadges(Map t) {
    final out = <String>[];
    final lang = '${t['lang'] ?? ''}'.toLowerCase();
    if (lang.isNotEmpty && lang != 'und') out.add(lang.length > 3 ? lang.substring(0, 3).toUpperCase() : lang.toUpperCase());
    final ch = (t['channels'] as num?)?.toInt() ?? 0;
    if (ch >= 8) {
      out.add('7.1');
    } else if (ch >= 6) {
      out.add('5.1');
    } else if (ch == 2) {
      out.add(tr('Stéréo'));
    }
    final codec = '${t['codec'] ?? ''}'.toUpperCase();
    if (codec.contains('TRUEHD') || codec.contains('EAC3') || codec.contains('DTS')) out.add(codec.replaceAll('_', ' '));
    return out;
  }

  List<String> _subBadges(Map s) {
    final out = <String>[];
    final lbl = '${s['label'] ?? s['name'] ?? ''}'.toLowerCase();
    if (lbl.contains('fran') || lbl.contains('french') || RegExp(r'\bfr\b|\bvf\b').hasMatch(lbl)) out.add('FR');
    if (lbl.contains('english') || lbl.contains('anglais') || RegExp(r'\ben\b').hasMatch(lbl)) out.add('EN');
    if (s['forced'] == true || lbl.contains('forc')) out.add(tr('Forcés'));
    if (lbl.contains('sdh') || lbl.contains('malentend')) out.add('SDH');
    if (s['whisper'] == true || lbl.contains('whisper')) out.add('Whisper');
    if (s['ai'] == true) out.add(tr('IA'));   // générés par IA (A1 films / séries, L2 direct)
    return out;
  }

  /// 2e ligne d'une piste de sous-titres générée par IA (null pour les autres).
  String? _subRowSubtitle(int i) {
    final s = _subs[i] as Map;
    if (s['ai'] != true) return null;
    if (s['live'] == true) return tr('Transcrit en direct, avec quelques secondes de retard');
    if (_subSel == i && _aiSubGenerating) {
      final tot = _total;
      final pct = tot > 0 ? (_aiSubUpto * 100 / tot).floor().clamp(0, 99) : 0;
      return pct > 0 ? tr('Génération en cours · {pct} %', {'pct': pct}) : tr('Génération en cours…');
    }
    return _subCache.containsKey(i) ? tr('Transcription de l’audio, prête') : tr('Transcription de l’audio (quelques minutes)');
  }

  void _showAudioSubs() {
    _playerSheet<void>(
      title: tr('Audio et sous-titres'),
      wide: true,
      body: (ctx, setSheet, m) {
        final active = _audioIdx ?? _defaultAudio;
        final unknownDefault = _defaultAudio == null;
        final audioCol = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _sheetSection(m, tr('Audio')),
          if (_audio.isEmpty)
            _SheetRow(m: m, title: widget.isLiveStream ? tr('Son de la chaîne') : tr('Piste du fichier'),
                subtitle: tr('Une seule piste audio'), radio: true, selected: true),
          if (_audio.isNotEmpty && unknownDefault)
            _SheetRow(
              m: m,
              radio: true,
              selected: _audioIdx == null,
              autofocus: _audioIdx == null,
              title: tr('Par défaut'),
              subtitle: tr('Piste principale du fichier'),
              onTap: () { _selectAudio(null); setSheet(() {}); },
            ),
          for (var i = 0; i < _audio.length; i++)
            _SheetRow(
              m: m,
              radio: true,
              selected: active == i,
              autofocus: active == i,
              title: '${(_audio[i] as Map)['label'] ?? tr('Piste {n}', {'n': i + 1})}',
              badges: _audioBadges(_audio[i] as Map),
              onTap: () { _selectAudio(i); setSheet(() {}); },
            ),
        ]);
        final subCol = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _sheetSection(m, tr('Sous-titres')),
          _SheetRow(
            m: m,
            radio: true,
            selected: _subSel < 0,
            autofocus: _audio.length <= 1 && _subSel < 0,
            title: tr('Désactivés'),
            onTap: () { _selectSub(-1); setSheet(() {}); },
          ),
          for (var i = 0; i < _subs.length; i++)
            _SheetRow(
              m: m,
              radio: true,
              selected: _subSel == i,
              autofocus: _audio.length <= 1 && _subSel == i,
              title: '${(_subs[i] as Map)['label'] ?? (_subs[i] as Map)['name'] ?? tr('Sous-titre {n}', {'n': i + 1})}',
              subtitle: _subRowSubtitle(i),
              badges: _subBadges(_subs[i] as Map),
              onTap: () {
                // Sélection IMMÉDIATE (radio à jour) ; le chargement continue ensuite — une
                // piste intégrée à extraire ou des sous-titres IA à générer prennent parfois
                // plusieurs minutes.
                final done = _selectSub(i);
                setSheet(() {});
                done.whenComplete(() { if (ctx.mounted) setSheet(() {}); });
              },
            ),
          // TV en direct : réglage fin du calage (± 0,5 s), retenu pour la chaîne.
          if (_liveSubs != null && _subSel >= 0) _liveSyncRow(m, setSheet),
          // Sous-titres AUTOMATIQUES : trois choix explicites (un simple interrupteur
          // « activé » donnait le mode « si VO » et rien ne s'affichait sur un film en VF).
          _sheetSection(m, tr('Sous-titres automatiques')),
          for (final o in const [
            ('always', 'Toujours', 'Dès le lancement : ta langue d’abord, sinon n’importe quelle langue'),
            ('smart', 'Si la vidéo est en VO', 'Français quand l’audio n’est pas en français'),
            ('off', 'Jamais (par défaut)', 'Tu les choisis toi-même'),
          ])
            _SheetRow(
              m: m,
              radio: true,
              selected: _autoMode == o.$1,
              title: tr(o.$2),
              subtitle: tr(o.$3),
              onTap: () async {
                _rebuild(() => _autoMode = o.$1);
                setSheet(() {});
                final p = await SharedPreferences.getInstance();
                await p.setString('cv_auto_subs3', _autoMode);
                await p.setString('cv_auto_subs2', _autoMode);
                await p.setBool('cv_auto_subs', _autoMode == 'always');
                if (_subSel == -1 && _subs.isNotEmpty && _autoMode != 'off') {
                  if (_autoMode == 'always') {
                    // (sans attendre le chargement : la piste choisie s'affiche tout de suite)
                    final best = _bestSubIdx();
                    if (best >= 0) {
                      _selectSub(best, remember: false)
                          .whenComplete(() { if (ctx.mounted) setSheet(() {}); });
                    }
                  } else {
                    _autoPickSub();
                  }
                  if (ctx.mounted) setSheet(() {});
                } else {
                  _showToast(tr('Sous-titres automatiques : {m}', {'m': tr(o.$2).toLowerCase()}), icon: Icons.subtitles_rounded);
                }
              },
            ),
          _SheetRow(
            m: m,
            leading: Icons.tune_rounded,
            title: tr('Apparence des sous-titres'),
            subtitle: tr('Taille, couleur, contour, fond, sous-titres dynamiques'),
            chevron: true,
            onTap: () { Navigator.pop(ctx); _showSubSettings(); },
          ),
        ]);
        return LayoutBuilder(builder: (c, cons) {
          if (cons.maxWidth >= CvSheet.sideWidth + CvSpace.s12) {
            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: audioCol),
              const SizedBox(width: CvSpace.s2),
              Expanded(child: subCol),
            ]);
          }
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [audioCol, subCol]);
        });
      },
    );
  }

  // ── Apparence des sous-titres (aperçu en direct) ─────────────────────────────
  /// Libellé d'un réglage à l'intérieur d'une section (plus discret que la section).
  Widget _sheetLabel(PlayerMetrics m, String t, {bool enabled = true}) => Padding(
        padding: EdgeInsets.fromLTRB(CvSpace.padInner(m.f), CvSpace.s3, CvSpace.padInner(m.f), CvSpace.s1),
        child: Text(t, style: CvType.caption(m.f).copyWith(color: enabled ? CvColors.text2 : CvColors.textDisabled)),
      );

  // Aperçu FIXE en haut (on voit l'effet de chaque réglage sans remonter), réglages
  // défilants dessous. Télécommande : le focus part de la taille, chaque rangée est un
  // groupe (←/→ dans la rangée, ↑/↓ d'une rangée à l'autre) ; les réglages dynamiques sont
  // grisés — et sautés au D-pad — quand les sous-titres dynamiques sont coupés.
  void _showSubSettings() {
    _playerSheet<void>(
      title: tr('Apparence des sous-titres'),
      scroll: false,
      body: (ctx, setSheet, m) {
        void upd(VoidCallback fn) { setSheet(fn); _rebuild(fn); _saveSubPrefs(); }
        void put(SubStyle s) => upd(() => _subStyle = s);
        final st = _subStyle;
        final dyn = st.dyn;
        final pad = EdgeInsets.symmetric(horizontal: CvSpace.padInner(m.f));
        final ta = _subHAlign < 0 ? TextAlign.left : (_subHAlign > 0 ? TextAlign.right : TextAlign.center);
        // Aperçu à la VRAIE taille : celle des sous-titres sur l'image affichée.
        final previewSize = _subFontPx(_videoRect(m.size).height);
        final reduced = CvMotion.reduced(ctx);
        final isDefault = st == const SubStyle() && _subFontSize == 19 && _subVOffset == 0 && _subHAlign == 0;

        // Rangée de choix : défile d'un bord à l'autre du panneau (marge À L'INTÉRIEUR du
        // défilement) et n'est coupée qu'à gauche et à droite — une rangée plus large que le
        // panneau (« Contour », 7 choix) ne déborde jamais sur la vidéo, et l'anneau de focus
        // garde toute sa hauteur.
        Widget seg<T>(String label, List<CvSegment<T>> segments, T selected, ValueChanged<T>? onChanged,
            {bool autofocus = false}) {
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _sheetLabel(m, label, enabled: onChanged != null),
            ClipRect(
              clipper: const _SideClip(),
              child: CvSegmented<T>(
                segments: segments,
                selected: selected,
                autofocusSelected: autofocus,
                onChanged: onChanged,
                padding: pad,
              ),
            ),
          ]);
        }

        // Interrupteur (même ligne que « Sous-titres automatiques ») : la ligne ENTIÈRE bascule.
        Widget toggle(String title, String subtitle, bool value, ValueChanged<bool>? onChanged) => _SheetRow(
              m: m,
              leading: value ? Icons.toggle_on_rounded : Icons.toggle_off_rounded,
              leadingColor: value && onChanged != null ? CvColors.accent : CvColors.text3,
              title: title,
              subtitle: subtitle,
              dimmed: onChanged == null,
              onTap: onChanged == null ? null : () => onChanged(!value),
            );

        final options = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _sheetSection(m, tr('Texte')),
          seg<double>(tr('Taille'), [
            CvSegment(14.0, tr('Petit')), CvSegment(19.0, tr('Moyen')),
            CvSegment(25.0, tr('Grand')), CvSegment(32.0, tr('Très grand')),
          ], _subFontSize, (v) => upd(() => _subFontSize = v), autofocus: true),
          seg<int>(tr('Couleur'), [
            for (var i = 0; i < SubStyle.colorLabels.length; i++) CvSegment(i, tr(SubStyle.colorLabels[i])),
          ], st.color, (v) => put(st.copyWith(color: v))),
          seg<double>(tr('Opacité du texte'), [
            CvSegment(1.0, tr('{n} %', {'n': 100})), CvSegment(0.85, tr('{n} %', {'n': 85})), CvSegment(0.7, tr('{n} %', {'n': 70})), CvSegment(0.5, tr('{n} %', {'n': 50})),
          ], st.textOpacity, (v) => put(st.copyWith(textOpacity: v))),
          seg<int>(tr('Graisse'), [
            CvSegment(400, tr('Normal')), CvSegment(600, tr('Semi-gras')), CvSegment(700, tr('Gras')),
          ], st.weight, (v) => put(st.copyWith(weight: v))),
          toggle(tr('Tout en majuscules'), tr('Affiche chaque réplique en capitales'), st.upper,
              (v) => put(st.copyWith(upper: v))),

          _sheetSection(m, tr('Contour et fond')),
          seg<SubEdge>(tr('Contour'), [for (final e in SubEdge.values) CvSegment(e, tr(e.label))], st.edge,
              (v) => put(st.copyWith(edge: v))),
          seg<SubBg>(tr('Fond'), [for (final b in SubBg.values) CvSegment(b, tr(b.label))], st.bg,
              (v) => put(st.copyWith(bg: v))),
          seg<double>(tr('Opacité du fond'), [
            CvSegment(0.25, tr('{n} %', {'n': 25})), CvSegment(0.5, tr('{n} %', {'n': 50})), CvSegment(0.75, tr('{n} %', {'n': 75})), CvSegment(1.0, tr('{n} %', {'n': 100})),
          ], st.bgOpacity, st.bg == SubBg.none ? null : (v) => put(st.copyWith(bgOpacity: v))),

          _sheetSection(m, tr('Position')),
          seg<int>(tr('Alignement'), [
            CvSegment(-1, tr('Gauche'), icon: Icons.format_align_left_rounded),
            CvSegment(0, tr('Centre'), icon: Icons.format_align_center_rounded),
            CvSegment(1, tr('Droite'), icon: Icons.format_align_right_rounded),
          ], _subHAlign.sign, (v) => upd(() => _subHAlign = v)),
          _sheetLabel(m, tr('Position verticale')),
          Padding(
            padding: pad,
            child: Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
              CvButton.secondary(label: tr('Plus bas'), icon: Icons.arrow_downward_rounded, size: CvButtonSize.sm,
                  onPressed: () => upd(() => _subVOffset = (_subVOffset - 24).clamp(-40, 320))),
              CvButton.secondary(label: tr('Plus haut'), icon: Icons.arrow_upward_rounded, size: CvButtonSize.sm,
                  onPressed: () => upd(() => _subVOffset = (_subVOffset + 24).clamp(-40, 320))),
              CvButton.ghost(label: tr('Réinitialiser'), size: CvButtonSize.sm,
                  onPressed: _subVOffset == 0 ? null : () => upd(() => _subVOffset = 0)),
            ]),
          ),

          _sheetSection(m, tr('Sous-titres dynamiques')),
          toggle(tr('Sous-titres dynamiques'), tr('Plus grands quand on crie, plus discrets quand on chuchote'), dyn,
              (v) => put(st.copyWith(dyn: v))),
          seg<int>(tr('Intensité'), [
            CvSegment(0, tr('Subtile')), CvSegment(1, tr('Normale')), CvSegment(2, tr('Forte')),
          ], st.intensity, dyn ? (v) => put(st.copyWith(intensity: v)) : null),
          toggle(
            tr('Animations'),
            reduced
                ? tr('Coupées : les animations sont désactivées sur cet appareil')
                : tr('Secousse, pop, fondu ou balancement à l\'apparition'),
            st.animate,
            dyn ? (v) => put(st.copyWith(animate: v)) : null,
          ),
          seg<SubSounds>(tr('Descriptions sonores — [Rires], [en criant]…'),
              [for (final s in SubSounds.values) CvSegment(s, tr(s.label))], st.sounds,
              dyn ? (v) => put(st.copyWith(sounds: v)) : null),
          toggle(tr('Noms des personnages en couleur'), tr('« PAUL : » en couleur, une teinte par personnage'), st.names,
              dyn ? (v) => put(st.copyWith(names: v)) : null),

          const SizedBox(height: CvSpace.s4),
          Padding(
            padding: pad,
            child: Align(
              alignment: Alignment.centerLeft,
              child: CvButton.ghost(
                label: tr('Tout réinitialiser'),
                icon: Icons.restart_alt_rounded,
                size: CvButtonSize.sm,
                onPressed: isDefault
                    ? null
                    : () => upd(() {
                          _subStyle = const SubStyle();
                          _subFontSize = 19;
                          _subVOffset = 0;
                          _subHAlign = 0;
                        }),
              ),
            ),
          ),
        ]);

        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: pad.add(const EdgeInsets.symmetric(vertical: CvSpace.s2)),
            child: _SubPreview(m: m, style: st, fontSize: previewSize, align: ta),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.only(bottom: m.phone ? CvSpace.s3 : CvSpace.s4),
              child: options,
            ),
          ),
        ]);
      },
    );
  }

  // ── Chapitres ──────────────────────────────────────────────────────────────
  // Durée d'un chapitre en texte (« 5 min 29 s », « 1 h 02 »).
  String _chapLen(double secs) {
    final t = secs.round();
    final h = t ~/ 3600, mm = (t % 3600) ~/ 60, s = t % 60;
    if (h > 0) return '$h h ${mm.toString().padLeft(2, '0')}';
    if (mm > 0) return s > 0 ? '$mm min $s s' : '$mm min';
    return '$s s';
  }

  void _showChapters() {
    final cur = _absPos;
    final m0 = PlayerMetrics.of(context);
    final tw = m0.tv ? CvSizes.episodeThumbWidth(CvFormat.tablet) : CvSizes.episodeThumbWidth(CvFormat.phone);
    // (+ 2 : marge verticale de _SheetRow, sinon la vignette est écrasée de 2 dp)
    final extent = tw * 9 / 16 + CvSpace.s4 + 2;
    var activeIdx = 0;
    for (var i = 0; i < _chapters.length; i++) {
      final st = (_chapters[i]['start'] is num) ? (_chapters[i]['start'] as num).toDouble() : 0.0;
      if (cur >= st) activeIdx = i;
    }
    // Liste ouverte sur le chapitre en cours (hauteur de ligne fixe).
    final ctrl = ScrollController(initialScrollOffset: max(0, (activeIdx - 1) * extent));
    _playerSheet<void>(
      title: tr('Chapitres'),
      scroll: false,
      body: (ctx, setSheet, m) {
        return ListView.builder(
          controller: ctrl,
          itemExtent: extent,
          padding: const EdgeInsets.only(bottom: CvSpace.s3),
          itemCount: _chapters.length,
          itemBuilder: (c, i) {
            final ch = _chapters[i];
            final start = (ch['start'] is num) ? (ch['start'] as num).toDouble() : 0.0;
            final end = (ch['end'] is num) ? (ch['end'] as num).toDouble() : 0.0;
            final active = i == activeIdx;
            final raw = '${ch['title'] ?? ''}'.trim();
            final isTs = raw.isEmpty || RegExp(r'^\d{1,2}:\d{2}').hasMatch(raw) || raw.toLowerCase().startsWith('chapt');
            final name = isTs ? tr('Chapitre {n}', {'n': i + 1}) : raw;
            final url = (_curFile != null && _api != null && !_isLocal) ? _api!.frameUrl(_curFile!, start) : '';
            return _SheetRow(
              m: m,
              selected: active,
              autofocus: active,
              title: name,
              subtitle: end > start
                  ? '${_fmt(start.round())} → ${_fmt(end.round())} · ${_chapLen(end - start)}'
                  : _fmt(start.round()),
              thumb: _thumb(url, tw, m, badge: '${i + 1}', current: active),
              onTap: () { Navigator.pop(ctx); _seekToAbs(start.round()); },
            );
          },
        );
      },
      // (libéré après l'animation de fermeture : la liste s'en sert encore un instant)
    ).whenComplete(() => Future.delayed(const Duration(seconds: 1), ctrl.dispose));
  }

  /// Vignette 16:9 (still d'épisode, frame de chapitre) sans flou, décodée à sa taille.
  Widget _thumb(String url, double w, PlayerMetrics m, {String? badge, bool current = false, double progress = 0,
      bool watched = false, bool locked = false}) {
    final h = w * 9 / 16;
    return ClipRRect(
      borderRadius: CvRadius.brCard(m.f),
      child: SizedBox(
        width: w, height: h,
        child: Stack(fit: StackFit.expand, children: [
          const ColoredBox(color: CvColors.surface2),
          if (url.isNotEmpty)
            CachedNetworkImage(
              imageUrl: url, fit: BoxFit.cover, memCacheWidth: decodeCap(context, w),
              fadeInDuration: CvMotion.fast,
              errorWidget: (c, u, e) => const Icon(Icons.movie_creation_outlined, color: CvColors.text3),
            )
          else
            Icon(locked ? Icons.lock_outline_rounded : Icons.live_tv_rounded, color: CvColors.text3),
          if (badge != null)
            Positioned(
              top: CvSpace.s1, left: CvSpace.s1,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: CvSizes.badgePadX, vertical: 2),
                decoration: CvDecorations.badge(CvColors.scrim),
                child: Text(badge, style: CvType.badge(m.f)),
              ),
            ),
          if (current)
            const Center(child: Icon(Icons.equalizer_rounded, color: CvColors.text1, shadows: [
              Shadow(color: CvColors.imageOutline, blurRadius: 8),
            ])),
          if (watched)
            Positioned(top: CvSpace.s1, right: CvSpace.s1, child: CvWatchedDisc(size: m.tv ? CvSizes.watchedDisc(m.f) : CvSizes.iconMd)),
          if (progress > 0)
            Positioned(left: 0, right: 0, bottom: 0, child: CvProgressBar(value: progress, onImage: true)),
        ]),
      ),
    );
  }
}

/// Coupe à gauche et à droite seulement (rangée défilante d'une feuille) : le halo et
/// l'anneau de focus, qui débordent en haut et en bas, restent entiers.
class _SideClip extends CustomClipper<Rect> {
  const _SideClip();

  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, -size.height, size.width, size.height * 2);

  @override
  bool shouldReclip(covariant _SideClip oldClipper) => false;
}

/// Ligne de feuille du lecteur (menu, réglage, piste, chapitre, épisode). Règle
/// « ligne » (DESIGN_SYSTEM §7.1) : focus = surface-3 + barre blanche de 3 à gauche, sans
/// zoom ; TV = inversion (fond blanc, encre sombre). Sélection = radio accent.
class _SheetRow extends StatelessWidget {
  const _SheetRow({
    required this.m,
    required this.title,
    this.subtitle,
    this.leading,
    this.leadingColor,
    this.radio = false,
    this.selected = false,
    this.badges = const [],
    this.chevron = false,
    this.thumb,
    this.extra,
    this.onTap,
    this.autofocus = false,
    this.dimmed = false,
    this.focusNode,
  });

  final PlayerMetrics m;
  final String title;
  final String? subtitle;
  final IconData? leading;
  final Color? leadingColor;
  final bool radio, selected, chevron, autofocus, dimmed;
  final FocusNode? focusNode;
  final List<String> badges;
  final Widget? thumb;
  final Widget? extra; // 3e ligne (synopsis d'épisode)
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final f = m.f;
    return CvFocusable(
      onTap: onTap,
      enabled: onTap != null,
      autofocus: autofocus,
      focusNode: focusNode,
      radius: CvRadius.md,
      focusScale: 1.0,
      showRing: false,
      halo: false,
      semanticLabel: selected ? tr('{t}, sélectionné', {'t': title}) : title,
      builder: (context, focused) {
        final inv = m.tv && focused;
        final white = inv || (selected && !m.tv); // « choisi » : pastille blanche
        final Color fg = white ? CvColors.ctaInk : (dimmed ? CvColors.text3 : CvColors.text1);
        final Color fg2 = white ? CvColors.ctaInk : CvColors.text2;
        final Color bg = white ? CvColors.cta : (focused ? CvColors.surface3 : (selected && !radio ? CvColors.accentSoft : Colors.transparent));
        final lead = radio
            ? Icon(selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                size: CvSizes.iconMd, color: white ? CvColors.ctaInk : (selected ? CvColors.accent : CvColors.text3))
            : (leading != null
                ? Icon(leading, size: f.isTv ? CvSizes.iconLg : CvSizes.iconMd, color: white ? CvColors.ctaInk : (leadingColor ?? CvColors.text2))
                : null);
        final row = AnimatedContainer(
          duration: CvMotion.of(context, CvMotion.fast),
          curve: CvMotion.standard,
          constraints: BoxConstraints(minHeight: CvSpace.listRowHeight(f)),
          margin: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: 1),
          padding: EdgeInsets.symmetric(horizontal: CvSpace.padInner(f) - CvSpace.s2, vertical: CvSpace.s2),
          decoration: BoxDecoration(color: bg, borderRadius: CvRadius.brMd),
          child: Row(children: [
            if (thumb != null) ...[thumb!, const SizedBox(width: CvSpace.s3)],
            if (lead != null) ...[lead, const SizedBox(width: CvSpace.s3)],
            Expanded(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, maxLines: (thumb != null && extra == null) ? 2 : 1, overflow: TextOverflow.ellipsis,
                    style: CvType.bodySm(f).copyWith(
                        color: selected && !white ? CvColors.accent : fg,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w600)),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: CvType.caption(f).copyWith(color: fg2)),
                  ),
                if (extra != null) extra!,
              ]),
            ),
            for (final b in badges)
              Container(
                margin: const EdgeInsets.only(left: CvSpace.s1),
                padding: const EdgeInsets.symmetric(horizontal: CvSizes.badgePadX, vertical: 2),
                decoration: CvDecorations.badgeSoft(white ? CvColors.cta : CvColors.surface3, white ? CvColors.ctaInk : CvColors.stroke2),
                child: Text(b, style: CvType.badge(f).copyWith(color: white ? CvColors.ctaInk : CvColors.text2)),
              ),
            if (chevron) Icon(Icons.chevron_right_rounded, color: fg2, size: CvSizes.iconMd),
          ]),
        );
        return Stack(children: [
          row,
          if (focused && !inv)
            Positioned(
              left: CvSpace.s2, top: CvSpace.s2, bottom: CvSpace.s2,
              child: Container(
                width: CvShadows.focusRingWidth,
                decoration: const BoxDecoration(color: CvColors.focusRing, borderRadius: CvRadius.brXs),
              ),
            ),
        ]);
      },
    );
  }
}
