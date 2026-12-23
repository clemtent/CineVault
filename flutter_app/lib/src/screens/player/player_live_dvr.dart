part of '../player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// TV EN DIRECT « DÉCODEUR » : pause, ◀◀ 30 s, ▶▶ 30 s, « Direct »
// ═══════════════════════════════════════════════════════════════════════════
//
// Le serveur capte la chaîne sur disque (jusqu'à ~2 h) et sert une playlist live longue
// (`?dvr=1`). ExoPlayer y lit une FENÊTRE : sa position est relative au début de la
// fenêtre et sa durée n'est connue qu'au démarrage. Le retard sur le direct est donc
// suivi ici : il augmente pendant une pause, bouge de ±30 s à chaque saut et revient à 0
// au retour au direct (rechargement = bord du direct).

extension _LiveDvrX on _PlayerScreenState {
  /// Mémoire maximale du serveur (réglage par défaut : 120 min).
  static const double _liveWindowMax = 120 * 60;

  /// Retard actuel sur le direct, en secondes.
  double get _liveBehind {
    final p = _livePauseStart;
    return _liveBehindBase + (p == null ? 0 : DateTime.now().difference(p).inMilliseconds / 1000);
  }

  /// Mémoire disponible (estimation) : fenêtre annoncée par ExoPlayer à l'ouverture du flux
  /// (la capture a pu commencer avant, pour un autre spectateur) + le temps écoulé depuis,
  /// bornée à la mémoire maximale du serveur.
  double get _liveWindow {
    final d = _video?.value.duration.inSeconds ?? 0;
    final since = DateTime.now().difference(d > 0 ? _openedAt : _liveOpenedAt).inSeconds;
    return min(_liveWindowMax, (d > 0 ? d : 12) + since.toDouble());
  }

  void _liveMarkPause() {
    if (widget.isLiveStream) _livePauseStart ??= DateTime.now();
  }

  void _liveMarkResume() {
    if (_livePauseStart != null) {
      _liveBehindBase = _liveBehind;
      _livePauseStart = null;
    }
  }

  /// « −12:34 » (ou « −1:02:10 »).
  String _liveBehindText(double behind) => '−${_fmt(behind.round())}';

  /// Saut de [delta] secondes dans la mémoire du direct (négatif = en arrière).
  Future<void> _liveSeek(int delta) async {
    final v = _video;
    if (v == null || !v.value.isInitialized || _reloading || _error != null) return;
    if (!_liveDvr) {
      _showToast(tr('Retour en arrière indisponible pour cette chaîne'), icon: Icons.info_outline_rounded);
      return;
    }
    final behind = _liveBehind;
    if (delta > 0 && behind <= delta + 3) {
      await _liveGoLive();
      return;
    }
    final pos = await v.position;
    if (!mounted || _video != v || pos == null) return;
    final cur = pos.inMilliseconds / 1000;
    final target = max(0.5, cur + delta);
    final moved = target - cur;
    if (delta < 0 && moved > -1) {
      _showToast(tr('Début de la mémoire du direct'), icon: Icons.history_rounded);
      return;
    }
    // Pas v.seekTo : il borne à la durée connue à l'OUVERTURE, alors que la fenêtre du
    // direct grandit (on ne pourrait plus avancer après quelques minutes).
    await VideoPlayerPlatform.instance.seekTo(v.playerId, Duration(milliseconds: (target * 1000).round()));
    _liveBehindBase = max(0, behind - moved);
    if (_livePauseStart != null) _livePauseStart = DateTime.now();
    _bump();
    _armHide();
    _showToast(delta < 0 ? '−${delta.abs()} s · ${_liveBehindText(_liveBehind)}' : '+$delta s · ${_liveBehindText(_liveBehind)}',
        icon: delta < 0 ? Icons.replay_30_rounded : Icons.forward_30_rounded);
  }

  /// Retour au direct (bord de la capture) : on recharge la chaîne, lecture reprise.
  Future<void> _liveGoLive() async {
    if (_reloading) return;
    if (_liveBehind < 4 && !_paused) {
      _showToast(tr('Tu es déjà en direct'), icon: Icons.live_tv_rounded);
      return;
    }
    _rebuild(() => _paused = false);
    await _reloadAt(0);
    if (mounted) _showToast(tr('En direct'), icon: Icons.live_tv_rounded);
  }

  /// Bas du lecteur en direct : retard, mémoire disponible et bouton « Direct ».
  Widget _liveBar(PlayerMetrics m) {
    return ValueListenableBuilder<int>(
      valueListenable: _tick,
      builder: (context, _, __) {
        final behind = _liveBehind;
        final window = max(_liveWindow, behind + 1);
        final atLive = behind < 5;
        final timeStyle = CvType.playerTime(m.f).copyWith(shadows: m.iconShadows);
        final frac = (1 - behind / window).clamp(0.0, 1.0).toDouble();
        final barH = m.tv ? 6.0 : 4.0;
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Semantics(
              liveRegion: true,
              label: atLive ? tr('En direct') : tr('En différé de {t}', {'t': _fmt(behind.round())}),
              child: Text(atLive ? tr('En direct') : _liveBehindText(behind),
                  style: timeStyle.copyWith(color: atLive ? CvColors.liveText : null)),
            ),
            const SizedBox(width: CvSpace.s3),
            Flexible(
              child: Text(
                atLive
                    ? tr('Pause et ◀◀ pour revenir en arrière')
                    : tr('Mémoire du direct : {t}', {'t': _fmt(window.round())}),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: CvType.caption(m.f).copyWith(color: CvColors.text2, shadows: m.iconShadows),
              ),
            ),
            const Spacer(),
            _PBtn(
              m: m,
              icon: Icons.live_tv_rounded,
              label: atLive ? tr('Déjà en direct') : tr('Revenir au direct'),
              text: tr('Direct'),
              tint: atLive ? null : CvColors.liveText,
              focusNode: _scrubFocus,
              iconSize: m.actionIcon,
              onTap: () { _liveGoLive(); _armHide(); },
            ),
          ]),
          const SizedBox(height: CvSpace.s1),
          ClipRRect(
            borderRadius: CvRadius.brPill,
            child: SizedBox(
              height: barH,
              child: Stack(children: [
                Positioned.fill(child: ColoredBox(color: CvColors.stroke2)),
                FractionallySizedBox(
                  widthFactor: frac,
                  heightFactor: 1,
                  child: ColoredBox(color: atLive ? CvColors.liveText : CvColors.accent),
                ),
              ]),
            ),
          ),
        ]);
      },
    );
  }
}
