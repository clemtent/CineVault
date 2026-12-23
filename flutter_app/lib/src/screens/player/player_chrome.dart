part of '../player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// CHROME DU LECTEUR (PlayerChrome) — DESIGN_SYSTEM §6.19, PUI-02/06/13/20/23/25
// ═══════════════════════════════════════════════════════════════════════════
//
//  · Scrims SÉPARÉS et non cliquables (haut 22 %, bas 32 %) : plus de voile central qui
//    avalait les gestes (PUI-02) ; aucun flou au-dessus de la vidéo (PUI-14).
//  · Haut : ⌄ Réduire · titre (série + « S1 · É4 · titre ») · pastilles d'état utiles
//    (4K, Compatible, qualité, minuteur…) · Diffuser (UN bouton, état connecté) · PiP · ⚙.
//  · Centre : ⟲10 · Lecture/Pause (icône nue, ombre) · 10⟳ — Précédent/Suivant n'y sont
//    plus (Netflix) : « Épisode suivant » est dans la rangée d'actions.
//  · Bas : temps écoulé | « Fin à 23h14 » · −42:10 (clic = durée totale), scrubber, puis
//    la rangée d'actions : Vitesse · Verrouiller · Épisodes · Audio et sous-titres ·
//    (Passer) · Épisode suivant. Téléphone portrait : icônes seules (infobulles).
//  · Apparition 200 ms / disparition 300 ms + 8 dp de glissement ; masqués = hors du
//    parcours D-pad (ExcludeFocus) et hors du doigt (IgnorePointer).

extension _ChromeX on _PlayerScreenState {
  /// Les contrôles sont-ils réellement affichés ? (masqués par le verrou, « Vous
  /// regardez ? », l'écran de fin, une erreur, et pendant le tout premier chargement.)
  bool get _chromeShown =>
      _controls && !_locked && !_stillWatching && !_endWasVisible && _error == null && (_ready || _reloading);

  Widget _chrome(PlayerMetrics m) {
    final show = _chromeShown;
    final dur = CvMotion.of(context, show ? CvMotion.base : CvMotion.slow);
    final curve = show ? CvMotion.standard : CvMotion.exit;
    final h = m.size.height;
    final ins = m.insets;
    return IgnorePointer(
      ignoring: !show,
      child: ExcludeFocus(
        excluding: !show || _sleepPrompted,
        child: AnimatedOpacity(
          opacity: show ? 1 : 0,
          duration: dur,
          curve: curve,
          child: Stack(fit: StackFit.expand, children: [
            // Scrims décoratifs : ils ne captent AUCUN geste.
            Positioned(
              top: 0, left: 0, right: 0, height: max(CvSpace.s20 * 2, h * 0.22),
              child: const IgnorePointer(
                  child: DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.playerTop))),
            ),
            Positioned(
              bottom: 0, left: 0, right: 0, height: max(CvSpace.s20 * 3, h * 0.32),
              child: const IgnorePointer(
                  child: DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.playerBottom))),
            ),
            if (_pauseSceneVisible) Positioned.fill(child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1), duration: CvMotion.of(context, CvMotion.slow), curve: CvMotion.standard,
              child: _pauseScene(m), builder: (_, t, child) => Opacity(opacity: t,
                child: Transform.translate(offset: Offset(-CvSpace.s3 * (1 - t), 0), child: child)))),
            // ── Haut ──
            Positioned(
              top: 0, left: 0, right: 0,
              child: AnimatedSlide(
                offset: Offset(0, show ? 0 : -0.12),
                duration: dur,
                curve: curve,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(ins.left, ins.top, ins.right, 0),
                  child: _topBar(m),
                ),
              ),
            ),
            // ── Centre ──
            if (!_pauseSceneVisible) Center(child: _transport(m)),
            // ── Bas ──
            Positioned(
              left: 0, right: 0, bottom: 0,
              child: AnimatedSlide(
                offset: Offset(0, show ? 0 : 0.06),
                duration: dur,
                curve: curve,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(ins.left, 0, ins.right, ins.bottom),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!widget.isLiveStream && !_pauseSceneVisible) _scrubberBlock(m),
                      if (widget.isLiveStream && _liveDvr && !_pauseSceneVisible) _liveBar(m),
                      const SizedBox(height: CvSpace.s2),
                      ValueListenableBuilder<int>(
                        valueListenable: _tick,
                        builder: (context, _, __) => _actionsRow(m),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  // ── Barre du haut ──────────────────────────────────────────────────────────
  Widget _topBar(PlayerMetrics m) {
    final connected = !_isLocal && castConnected;
    return Row(children: [
      _PBtn(
        m: m,
        icon: m.tv ? Icons.arrow_back_rounded : Icons.keyboard_arrow_down_rounded,
        label: m.tv ? tr('Retour à la fiche') : tr('Réduire le lecteur'),
        focusNode: _exitFocus,
        iconSize: m.topIcon + CvSpace.s1,
        onTap: m.tv ? _exitPlayer : _minimize,
      ),
      const SizedBox(width: CvSpace.s2),
      // Téléphone en portrait (vidéo verticale) : 360 dp ne suffisent pas au titre + 3
      // boutons + pastilles sur une ligne → les pastilles passent SOUS le titre (Wrap),
      // plutôt que de déborder ou d'écraser le titre à zéro.
      Expanded(
        child: _pauseSceneVisible ? const SizedBox.shrink() : m.iconsOnly
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                _topTitle(m),
                ValueListenableBuilder<int>(
                  valueListenable: _tick,
                  builder: (context, _, __) {
                    final pills = _statusPills(m);
                    if (pills.isEmpty) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: CvSpace.s1),
                      child: Wrap(runSpacing: CvSpace.s1, children: pills),
                    );
                  },
                ),
              ])
            : _topTitle(m),
      ),
      // Pastilles d'état (minuteur en minutes → reconstruites avec la position).
      if (!m.iconsOnly)
        ValueListenableBuilder<int>(
          valueListenable: _tick,
          builder: (context, _, __) => Row(mainAxisSize: MainAxisSize.min, children: _statusPills(m)),
        ),
      if (!_isLocal && !m.tv)
        _PBtn(
          m: m,
          icon: connected ? Icons.cast_connected_rounded : Icons.cast_rounded,
          label: connected ? tr('Diffuser (connecté)') : tr('Diffuser'),
          tint: connected ? CvColors.accent : null,
          onTap: () { _showCastSheet(); _armHide(); },
        ),
      if (_pipSupported && !m.tv)
        _PBtn(
          m: m,
          icon: Icons.picture_in_picture_alt_rounded,
          label: tr("Image dans l'image"),
          onTap: _enterPip,
        ),
      if (m.tv) _PBtn(m: m, icon: Icons.info_outline_rounded,
        label: tr('Informations du titre'), focusNode: _infoFocus, onTap: _showTitleInfo),
      _PBtn(
        m: m,
        icon: Icons.settings_rounded,
        label: tr('Réglages de lecture'),
        focusNode: _settingsFocus,
        onTap: () { _showSettings(); _armHide(); },
      ),
    ]);
  }

  /// Titre : série en `title`, puis « S1 · É4 · Titre de l'épisode » en `body-sm` text-2.
  /// Film / direct / canal : une seule ligne.
  Widget _topTitle(PlayerMetrics m) {
    final ep = (_epIndex >= 0 && _epIndex < _eps.length) ? _eps[_epIndex] : null;
    final showEp = ep != null && !_isChannel && !widget.isLiveStream && _seriesName.isNotEmpty;
    final t1 = CvType.title(m.f).copyWith(shadows: m.iconShadows);
    if (!showEp) {
      return Semantics(
        header: true,
        child: Text(_curTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: t1),
      );
    }
    final line2 = _epLine(ep);
    return Semantics(
      header: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(_seriesName, maxLines: 1, overflow: TextOverflow.ellipsis, style: t1),
        Text(line2, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: CvType.bodySm(m.f).copyWith(color: CvColors.text2, shadows: m.iconShadows)),
      ]),
    );
  }

  /// « S1 · É4 · Titre » (DESIGN_SYSTEM §6.19).
  String _epLine(Episode ep) {
    final base = tr('S{s} · É{e}', {'s': ep.seasonNumber, 'e': ep.episodeNumber});
    final t = ep.title.trim();
    return t.isEmpty ? base : '$base · $t';
  }

  List<Widget> _statusPills(PlayerMetrics m) {
    final out = <Widget>[];
    if (_subLoading) {
      out.add(Padding(
        padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2),
        child: SizedBox.square(
          dimension: CvSizes.iconSm,
          child: const CircularProgressIndicator(strokeWidth: 2, color: CvColors.accent),
        ),
      ));
    }
    // Sous-titres GÉNÉRÉS PAR IA (A1) en cours de génération : part déjà traitée du film.
    if (_aiSubGenerating) {
      final tot = _total;
      final pct = tot > 0 ? (_aiSubUpto * 100 / tot).floor().clamp(0, 99) : 0;
      out.add(_StatusPill(m: m, icon: Icons.auto_awesome_rounded,
          text: pct > 0 ? tr('Sous-titres IA · {pct} %', {'pct': pct}) : tr('Sous-titres IA…'), color: CvColors.accent));
    }
    if (widget.isLiveStream) {
      final behind = _liveDvr ? _liveBehind : 0.0;
      out.add(behind >= 5
          ? _StatusPill(m: m, icon: Icons.history_rounded,
              text: tr('Différé {t}', {'t': _liveBehindText(behind)}), color: CvColors.warning)
          : _StatusPill(m: m, icon: Icons.circle, text: tr('En direct'), color: CvColors.liveText));
    }
    if (_isLocal) {
      out.add(_StatusPill(m: m, icon: Icons.download_done_rounded, text: tr('Téléchargé')));
    }
    // Définition RÉELLEMENT décodée (taille de l'image du lecteur) : la pastille dit ce que
    // l'on voit vraiment — jamais « 4K » d'après le nom ou la définition du fichier.
    final decoded = _decodedQuality;
    // Mode DÉGRADÉ visible (PUI-23) : on dit pourquoi l'image est moins nette. (Pas pour un
    // flux sans fichier serveur — bande-annonce, clip — qui n'a pas de « mode compatible ».)
    if (_fallbackLevel >= 1 && _curFile != null) {
      final q = decoded ?? (_quality == 'native' ? '1080p' : _qualityLabel(_quality));
      out.add(_StatusPill(m: m, icon: Icons.healing_rounded, text: tr('Compatible · {q}', {'q': q}), color: CvColors.warning));
    } else if (_autoLowered) {
      out.add(_StatusPill(m: m, icon: Icons.signal_cellular_alt_rounded,
          text: tr('Réseau lent · {q}', {'q': decoded ?? _qualityLabel(_quality)}), color: CvColors.warning));
    } else if (_capByDevice) {
      // Pas de décodeur matériel 4K sur cet appareil : 1080p demandée d'emblée.
      out.add(_StatusPill(m: m, icon: Icons.hd_rounded, text: tr('{q} · max. appareil', {'q': decoded ?? '1080p'})));
    } else if (decoded == '4K') {
      out.add(_StatusPill(m: m, icon: Icons.four_k_rounded, text: '4K'));
    } else if (_quality != 'native') {
      out.add(_StatusPill(m: m, icon: Icons.hd_rounded, text: decoded ?? _qualityLabel(_quality)));
    } else if (decoded != null && _sourceAboveHd) {
      // Source au-delà de la 1080p servie plus bas (à distance, « Automatique » est plafonné
      // à 1080p par le serveur) : on l'affiche au lieu de laisser croire à de la 4K.
      out.add(_StatusPill(m: m, icon: Icons.hd_rounded, text: tr('{q} · source 4K', {'q': decoded})));
    }
    if (_speed != 1.0) out.add(_StatusPill(m: m, icon: Icons.speed_rounded, text: _speedLabel(_speed)));
    if (_sleepMode != null) out.add(_StatusPill(m: m, icon: Icons.bedtime_rounded, text: _sleepLeftLabel()));
    return out;
  }

  /// Temps restant du minuteur de veille (« 42 min », « 1h05 », « fin ép. »).
  String _sleepLeftLabel() {
    if (_sleepMode == 'episode') return tr("Fin d'épisode");
    final end = _sleepEnd;
    if (end == null) return '';
    final r = end.difference(DateTime.now());
    final tm = (r.inSeconds / 60).ceil();
    if (tm >= 60) {
      final h = tm ~/ 60, mm = tm % 60;
      return mm == 0 ? (CvLang.isEn ? '${h}h' : '$h h') : '${h}h${mm.toString().padLeft(2, '0')}';
    }
    if (tm >= 1) return '$tm min';
    return '${r.inSeconds.clamp(0, 59)} s';
  }

  // ── Centre : ⟲10 · Lecture/Pause · 10⟳ ──────────────────────────────────────
  Widget _transport(PlayerMetrics m) {
    final v = _video;
    // Pendant un rechargement, l'ancien contrôleur est en pause : l'icône suit l'INTENTION
    // (_paused), sinon elle basculait sur « Lecture » à chaque seek d'un flux remux.
    final playing = m.tv ? !_paused : (_ready && !_reloading) ? (v?.value.isPlaying ?? false) : !_paused;
    final waiting = _reloading || (_ready && (v?.value.isBuffering ?? false));
    final live = widget.isLiveStream;
    final dvr = live && _liveDvr;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (dvr) ...[
        _PBtn(
          m: m,
          icon: Icons.replay_30_rounded,
          label: tr('Reculer de 30 secondes'),
          focusNode: _rewindFocus,
          iconSize: m.seekIcon,
          onTap: () { if (!_secondTapOfDouble()) _liveSeek(-30); },
        ),
        SizedBox(width: m.transportGap),
      ],
      if (!live) ...[
        _PBtn(
          m: m,
          icon: Icons.replay_10_rounded,
          label: tr('Reculer de 10 secondes'),
          focusNode: _rewindFocus,
          iconSize: m.seekIcon,
          onTap: () { if (!_secondTapOfDouble()) _skip(-10); },
        ),
        SizedBox(width: m.transportGap),
      ],
      Stack(alignment: Alignment.center, children: [
        // Tampon / rechargement : anneau fin AUTOUR du bouton (pas de voile, pas de 2e anneau).
        if (waiting)
          SizedBox.square(
            dimension: m.playIcon + CvSpace.s4,
            child: const CircularProgressIndicator(strokeWidth: 3, color: CvColors.accent),
          ),
        _PBtn(
          m: m,
          icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          label: playing ? tr('Pause') : tr('Lecture'),
          iconSize: m.playIcon,
          focusNode: _playFocus,   // OK télécommande, contrôles masqués → focus ici (§7.4.8)
          onTap: () {
            if (_secondTapOfDouble()) return;   // double-tap central = zoom, pas pause
            _togglePlay();
            _armHide();
          },
        ),
      ]),
      if (dvr) ...[
        SizedBox(width: m.transportGap),
        _PBtn(
          m: m,
          icon: Icons.forward_30_rounded,
          label: tr('Avancer de 30 secondes'),
          focusNode: _forwardFocus,
          iconSize: m.seekIcon,
          onTap: () { if (!_secondTapOfDouble()) _liveSeek(30); },
        ),
      ],
      if (!live) ...[
        SizedBox(width: m.transportGap),
        _PBtn(
          m: m,
          icon: Icons.forward_10_rounded,
          label: tr('Avancer de 10 secondes'),
          focusNode: _forwardFocus,
          iconSize: m.seekIcon,
          onTap: () { if (!_secondTapOfDouble()) _skip(10); },
        ),
      ],
    ]);
  }

  // ── Rangée d'actions ───────────────────────────────────────────────────────
  Widget _actionsRow(PlayerMetrics m) {
    final items = <(IconData, String, VoidCallback?, bool)>[];
    final live = widget.isLiveStream;
    if (!live && !_isChannel) {
      items.add((Icons.speed_rounded, tr('Vitesse · {s}', {'s': _speedLabel(_speed)}), _showSpeedSheet, false));
    }
    if (m.tv) items.add((Icons.volume_up_rounded, tr('Volume'), _showVolume, false));
    if (!m.tv) items.add((Icons.lock_outline_rounded, tr('Verrouiller'), _lock, false));
    if (_hasEps) items.add((Icons.video_library_rounded, _isChannel ? tr('Programme') : tr('Épisodes'), _showEpisodes, false));
    if (_audio.length > 1 || _subs.isNotEmpty) {
      items.add((Icons.subtitles_rounded, tr('Audio et sous-titres'), _showAudioSubs, _subSel >= 0));
    }
    // « Passer » effacé au bout de 8 s : il reste disponible ici (DESIGN_SYSTEM §6.19).
    final seg = _skipSeg;
    if (seg != null && !_skipVisible && !_cardVisible) {
      items.add((Icons.skip_next_rounded, seg.$1, () => _doSkip(seg), false));
    }
    if (_hasEps) {
      if (m.tv && _epIndex > 0) {
        items.add((Icons.skip_previous_rounded,
          _isChannel ? tr('Titre précédent') : tr('Épisode précédent'), () => _playEpisode(_epIndex - 1), false));
      }
      items.add((Icons.skip_next_rounded, _isChannel ? tr('Titre suivant') : tr('Épisode suivant'),
          _nextEp != null ? _playNext : null, false));
    }
    var first = true;
    final children = <Widget>[];
    final nodes = <FocusNode>[];
    for (final it in items) {
      if (children.isNotEmpty) children.add(SizedBox(width: m.actionGap));
      final enabled = it.$3 != null;
      final focus = first && enabled ? _actionsFocus :
        _actionNodes.putIfAbsent(it.$2, () => FocusNode(debugLabel: 'action ${it.$2}'));
      if (enabled) nodes.add(focus);
      children.add(_PBtn(
        key: ValueKey(it.$2),
        m: m,
        icon: it.$1,
        label: it.$2,
        text: m.iconsOnly ? null : it.$2,
        iconSize: m.actionIcon,
        active: it.$4,
        focusNode: focus,
        onTap: it.$3 == null ? null : () { it.$3!(); _armHide(); },
      ));
      if (enabled) first = false;
    }
    if (children.isEmpty) return SizedBox(height: m.hit);
    return Center(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        child: Focus(canRequestFocus: false, onKeyEvent: (_, event) => _actionRowKey(event, nodes),
          child: Row(mainAxisSize: MainAxisSize.min, children: children)),
      ),
    );
  }

  KeyEventResult _actionRowKey(KeyEvent event, List<FocusNode> nodes) {
    if (!CvTokens.of(context).isTv || nodes.isEmpty) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (![LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowRight,
          LogicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowDown].contains(key)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) return KeyEventResult.handled;
    _keyMode = true; _lastMove = DateTime.now();
    if (_paused) _pausedAt = DateTime.now();
    _armHide();
    if (key == LogicalKeyboardKey.arrowUp) {
      _requestFocusSafe(_pauseSceneVisible ? _playFocus : CvTvPlayerFocus.timelineOrPlay(_scrubFocus, _playFocus));
    } else if (key != LogicalKeyboardKey.arrowDown) {
      final current = nodes.indexWhere((node) => node.hasPrimaryFocus);
      if (current >= 0) {
        final target = nodes[(current + (key == LogicalKeyboardKey.arrowRight ? 1 : -1)).clamp(0, nodes.length - 1)];
        target.requestFocus();
        if (target.context != null) {
          Scrollable.ensureVisible(target.context!, duration: CvMotion.fast,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
        }
      }
    }
    return KeyEventResult.handled;
  }

  String _speedLabel(double s) {
    final t = s == s.roundToDouble() ? s.toStringAsFixed(0) : (CvLang.isEn ? s.toString() : s.toString().replaceAll('.', ','));
    return '$t×';
  }

  // ── Verrouillage (anti-toucher : enfants, poche) ─────────────────────────────
  void _lock() {
    HapticFeedback.selectionClick();
    _rebuild(() { _locked = true; _controls = false; });
    _hideTimer?.cancel();
    _showToast(tr('Écran verrouillé — appui long sur le cadenas pour déverrouiller'), icon: Icons.lock_rounded);
  }

  void _unlock() {
    HapticFeedback.selectionClick();
    _rebuild(() => _locked = false);
    _setControls(true);
    _showToast(tr('Écran déverrouillé'), icon: Icons.lock_open_rounded);
  }

  Widget _lockLayer(PlayerMetrics m) => Positioned(
        top: m.insets.top,
        left: m.insets.left,
        child: _LockButton(
          m: m,
          onUnlock: _unlock,
          onHint: () => _showToast(tr('Appui long sur le cadenas pour déverrouiller'), icon: Icons.lock_rounded),
        ),
      );

  // ── Diffuser : UN seul bouton (Chromecast ou un appareil CinéVault) ─────────
  void _showCastSheet() {
    _playerSheet<void>(
      title: tr('Diffuser'),
      body: (ctx, setSheet, m) => Column(mainAxisSize: MainAxisSize.min, children: [
        _SheetRow(
          m: m,
          leading: castConnected ? Icons.cast_connected_rounded : Icons.cast_rounded,
          title: 'Chromecast',
          subtitle: castConnected ? tr('Connecté — lancer la diffusion') : tr('Téléviseur ou enceinte Google Cast'),
          autofocus: true,
          onTap: () {
            Navigator.pop(ctx);
            showCastPicker(context, url: _castUrlAt(_absPos), title: _curTitle,
                startAbs: _absPos, total: _total, image: _castImage, urlAt: _castUrlBuilder(),
                onStarted: (dev) => _onCastStarted());
          },
        ),
        _SheetRow(
          m: m,
          leading: Icons.devices_rounded,
          title: tr('Appareils CinéVault'),
          subtitle: tr('Continuer sur la TV, la tablette ou un autre téléphone du foyer'),
          onTap: () { Navigator.pop(ctx); _sendToScreen(); },
        ),
      ]),
    );
  }
}

/// Cadenas du mode verrouillé : appui long 1 s (anneau de progression) pour déverrouiller.
class _LockButton extends StatefulWidget {
  const _LockButton({required this.m, required this.onUnlock, required this.onHint});
  final PlayerMetrics m;
  final VoidCallback onUnlock;
  final VoidCallback onHint;

  @override
  State<_LockButton> createState() => _LockButtonState();
}

class _LockButtonState extends State<_LockButton> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 1))
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) {
        _c.value = 0;
        widget.onUnlock();
      }
    });

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _release() {
    if (_c.value < 0.15 && _c.isAnimating) widget.onHint();
    _c.stop();
    _c.animateBack(0, duration: CvMotion.fast);
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.m;
    final d = m.hit + CvSpace.s2;
    return Semantics(
      button: true,
      label: tr('Écran verrouillé. Appui long pour déverrouiller'),
      onLongPress: widget.onUnlock,
      child: Listener(
        onPointerDown: (_) => _c.forward(from: 0),
        onPointerUp: (_) => _release(),
        onPointerCancel: (_) => _release(),
        child: SizedBox.square(
          dimension: d,
          child: Stack(alignment: Alignment.center, children: [
            Container(
              width: d,
              height: d,
              decoration: const BoxDecoration(color: CvColors.surfacePlayer, shape: BoxShape.circle),
            ),
            AnimatedBuilder(
              animation: _c,
              builder: (context, _) => SizedBox.square(
                dimension: d - CvSpace.s1,
                child: CircularProgressIndicator(
                  value: _c.value,
                  strokeWidth: 3,
                  color: CvColors.accent,
                  backgroundColor: CvColors.stroke2,
                ),
              ),
            ),
            Icon(Icons.lock_rounded, color: CvColors.text1, size: m.topIcon),
          ]),
        ),
      ),
    );
  }
}
