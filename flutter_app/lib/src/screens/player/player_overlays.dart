part of '../player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// CALQUES DU LECTEUR : vidéo, gestes, sous-titres, états (chargement, tampon, erreur),
// toast, « Vous regardez ? », « Toujours là ? », PiP — DESIGN_SYSTEM §6.19
// PUI-05 / 08 / 09 / 13 / 15 / 18 / 19 / 22 / 24
// ═══════════════════════════════════════════════════════════════════════════

// Modes du glisser à un doigt (hors zoom).
const int _dragNone = 0, _dragPinch = 1, _dragSwipe = 2, _dragBright = 3, _dragVolume = 4, _dragIgnore = 5;

extension _OverlaysX on _PlayerScreenState {
  // ── Vue complète (hors PiP) ─────────────────────────────────────────────────
  Widget _fullView(PlayerMetrics m) {
    final ready = _ready;
    return Stack(fit: StackFit.expand, children: [
      if (_error == null) _videoLayer(m),
      // Luminosité logicielle (glissement vertical à gauche) : voile, jamais de flou.
      if (_error == null)
        ValueListenableBuilder<int>(
          valueListenable: _tick,
          builder: (context, _, __) => _dim <= 0
              ? const SizedBox.shrink()
              : IgnorePointer(child: ColoredBox(color: CvColors.bg.withValues(alpha: _dim))),
        ),
      // Gestes : tap = contrôles (immédiat) · double-tap gauche/droite = ±10 s cumulables ·
      // glissement vertical = luminosité / volume · glisser vers le haut depuis le bas =
      // épisodes · pincer = zoom. (Pas sur l'écran d'erreur ni sur l'écran de fin.)
      if (_error == null && !_endWasVisible) Positioned.fill(child: _gestureLayer(m)),
      // Sortie toujours disponible pendant le PREMIER chargement.
      if (!ready && !_reloading && _error == null)
        Positioned(
          top: m.insets.top, left: m.insets.left,
          child: _PBtn(m: m, icon: Icons.arrow_back_rounded, label: tr('Quitter la lecture'), onTap: _exitPlayer),
        ),
      if (_error == null) _chrome(m),
      // Calques qui suivent la position (4 Hz) : tampon, sous-titres, Passer, suivant, fin…
      if (_error == null)
        ValueListenableBuilder<int>(
          valueListenable: _tick,
          builder: (context, _, __) => _dynamicLayer(m),
        ),
      if (_locked && _error == null) _lockLayer(m),
      if (_error != null) _errorPanel(m),
      _toastLayer(m),
      if (_sleepPrompted && _error == null) _sleepOverlay(m),
    ]);
  }

  Widget _dynamicLayer(PlayerMetrics m) {
    final ready = _ready;
    final v = _video;
    final end = _endWasVisible;
    final seg = _skipSeg;
    final card = _cardVisible && !_locked && !end && !_pauseSceneVisible;
    final skip = _skipVisible && seg != null && !_locked && !end && !_pauseSceneVisible;
    final cue = _curCue;
    final buffering = ready && (v?.value.isBuffering ?? false) && !_chromeShown && !end;
    final banner = ready && _hasPostCredit && !_pcDismissed && !_locked && !end && _total > 0 &&
        _absPos >= (_creditsStart > 0 ? _creditsStart : _total - 180);
    return Stack(fit: StackFit.expand, children: [
      if (buffering) _bufferingRing(m),
      if (_stillWatching) _stillWatchingView(m),
      if (end) _endScreen(m),
      if (cue.isNotEmpty && !end && !_stillWatching && !_pauseSceneVisible) _subtitleLayer(m, cue, card: card, skip: skip),
      if (skip) _skipPill(m, seg),
      if (card) _upNextCard(m),
      if (banner) _postCreditBanner(m),
      if (_seekRipple != 0) _rippleOverlay(m),
      if (_gaugeKind != _dragNone) _gaugeOverlay(m),
    ]);
  }

  // ── Vidéo (zoom, écran de fin qui la réduit à 40 %) ────────────────────────
  Widget _videoWidget(VideoPlayerController v) {
    final s = v.value.size;
    switch (_fit) {
      case _Fit.normal:
        return Center(child: AspectRatio(aspectRatio: v.value.aspectRatio, child: VideoPlayer(v)));
      case _Fit.zoom:
        return SizedBox.expand(
          child: ClipRect(
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(width: s.width, height: s.height, child: VideoPlayer(v)),
            ),
          ),
        );
      case _Fit.stretch:
        return SizedBox.expand(
          child: FittedBox(
            fit: BoxFit.fill,
            child: SizedBox(width: s.width, height: s.height, child: VideoPlayer(v)),
          ),
        );
    }
  }

  Widget _videoLayer(PlayerMetrics m) {
    final v = _video;
    final Widget content;
    if (_ready) {
      content = RepaintBoundary(
        child: Transform(
          alignment: Alignment.center,
          transform: Matrix4.identity()
            ..translateByDouble(_offset.dx, _offset.dy, 0, 1)
            ..scaleByDouble(_scale, _scale, 1, 1),
          child: _videoWidget(v!),
        ),
      );
    } else if (_reloading) {
      content = _reloadPreview(m);   // image de la cible (façon scrub Netflix) au lieu du noir
    } else {
      content = _PlayerLoading(
        m: m,
        imageUrl: _loadingImage(),
        title: (widget.isSeries && _seriesName.isNotEmpty) ? _seriesName : _curTitle,
        subtitle: (widget.isSeries && _epIndex >= 0 && _epIndex < _eps.length) ? _epLine(_eps[_epIndex]) : '',
      );
    }
    final end = _endWasVisible && _ready;
    return Positioned.fill(
      child: LayoutBuilder(builder: (ctx, c) {
        final w = c.maxWidth, h = c.maxHeight;
        return Stack(children: [
          AnimatedPositioned(
            duration: CvMotion.of(context, CvMotion.slow),
            curve: CvMotion.standard,
            left: end ? m.insets.left : 0,
            top: end ? m.insets.top : 0,
            width: end ? w * PlayerMetrics.endVideoFrac : w,
            height: end ? h * PlayerMetrics.endVideoFrac : h,
            child: end
                // Écran de fin : toucher la vidéo réduite = « Regarder le générique ».
                ? GestureDetector(
                    onTap: () => _rebuild(() => _endScreenDismissed = true),
                    child: ClipRRect(borderRadius: CvRadius.brLg, child: ColoredBox(color: CvColors.bg, child: content)),
                  )
                : content,
          ),
        ]);
      }),
    );
  }

  /// Image du chargement : backdrop du titre, sinon vignette de la position de reprise.
  String _loadingImage() {
    final api = _api;
    if (api == null) return '';
    final key = _curFile ?? '';
    if (_loadingImgKey == key) return _loadingImg;
    String url = '';
    final sd = _seriesDetail;
    if (widget.isSeries && sd != null && sd.backdropPath.isNotEmpty) {
      url = api.imageUrl(sd.backdropPath, size: 'w780');
    } else if (!widget.isSeries && key.isNotEmpty) {
      for (final mv in _app.movies) {
        if (mv.filePath == key) {
          if (mv.backdropPath.isNotEmpty) url = api.imageUrl(mv.backdropPath, size: 'w780');
          break;
        }
      }
    }
    if (url.isEmpty && widget.isSeries && _epIndex >= 0 && _epIndex < _eps.length && _eps[_epIndex].stillPath.isNotEmpty) {
      url = api.imageUrl(_eps[_epIndex].stillPath, size: 'w780');
    }
    if (url.isEmpty && key.isNotEmpty && _anchor > 0 && !_isLocal) {
      url = api.frameUrl(key, _anchor.toDouble());
    }
    _loadingImgKey = key;
    _loadingImg = url;
    return url;
  }

  // Pendant un rechargement (seek ou reprise remux) : image d'aperçu de la CIBLE en plein
  // cadre + anneau — l'image gèle puis la vidéo prend le relais.
  Widget _reloadPreview(PlayerMetrics m) {
    String url = '';
    // Cible = le repère (position absolue visée), valable aussi en HLS où _base vaut 0.
    final target = _anchor;
    if (_curFile != null && _api != null && target > 0 && !_isLocal) {
      final bucket = _frameStep > 0 ? ((target / _frameStep).round() * _frameStep) : target;
      url = _api!.frameUrl(_curFile!, bucket.toDouble());
    }
    return Stack(fit: StackFit.expand, children: [
      const ColoredBox(color: CvColors.bg),
      if (url.isNotEmpty)
        CachedNetworkImage(imageUrl: url, fit: BoxFit.contain, fadeInDuration: CvMotion.instant,
            placeholder: (c, u) => const SizedBox(), errorWidget: (c, u, e) => const SizedBox()),
      if (!_chromeShown)
        const Center(
          child: SizedBox.square(
            dimension: CvSpace.s10,
            child: CircularProgressIndicator(strokeWidth: 3, color: CvColors.accent),
          ),
        ),
    ]);
  }

  Widget _bufferingRing(PlayerMetrics m) {
    final since = _bufferingSince;
    final slow = since != null && DateTime.now().difference(since) > const Duration(seconds: 5);
    return IgnorePointer(
      child: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox.square(
            dimension: CvSpace.s10,
            child: CircularProgressIndicator(strokeWidth: 3, color: CvColors.accent),
          ),
          if (slow)
            Padding(
              padding: const EdgeInsets.only(top: CvSpace.s3),
              child: Text(_autoLowered ? tr('Connexion lente — qualité ajustée') : tr('Connexion lente…'),
                  style: CvType.bodySm(m.f).copyWith(shadows: m.iconShadows)),
            ),
        ]),
      ),
    );
  }

  // ── Gestes ─────────────────────────────────────────────────────────────────
  Widget _gestureLayer(PlayerMetrics m) => LayoutBuilder(builder: (ctx, c) {
        final size = c.biggest;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          // Pas de onDoubleTap : il retardait CHAQUE tap simple de 300 ms (PUI-18). Le
          // double-tap est reconnu à la main dans _onTap.
          onTapUp: (d) => _onTap(d.localPosition, size),
          onScaleStart: (d) {
            _baseScale = _scale;
            _baseOffset = _offset;
            _swipeAccum = 0;
            _dragStart = d.localFocalPoint;
            _dragMode = _dragNone;
          },
          onScaleUpdate: (d) => _onScaleUpdate(d, size),
          onScaleEnd: (d) {
            if (_dragMode == _dragSwipe && _swipeAccum < -70 && _hasEps) _showEpisodes();
            if (_dragMode == _dragBright || _dragMode == _dragVolume) {
              _gaugeTimer?.cancel();
              _gaugeTimer = Timer(const Duration(milliseconds: 700), () {
                _gaugeKind = _dragNone;
                _bump();
              });
            }
            _dragMode = _dragNone;
          },
        );
      });

  void _onTap(Offset pos, Size size) {
    if (DateTime.now().isBefore(_swallowTapUntil)) {
      _swallowTapUntil = DateTime.fromMillisecondsSinceEpoch(0);
      return;
    }
    if (_locked) { _showToast(tr('Appui long sur le cadenas pour déverrouiller'), icon: Icons.lock_rounded); return; }
    final now = DateTime.now();
    final third = size.width / 3;
    final zone = pos.dx < third ? -1 : (pos.dx > size.width - third ? 1 : 0);
    // Rafale YouTube en cours : chaque tap simple du même côté ajoute 10 s.
    if (_seekRipple != 0 && zone != 0 && (zone > 0) == _rippleRight) {
      HapticFeedback.selectionClick();
      _doubleTapSeek(zone > 0);
      return;
    }
    final last = _lastTapAt;
    if (last != null && now.difference(last) < const Duration(milliseconds: 300) && zone == _lastTapZone) {
      // Double-tap : on annule la bascule du 1er tap, puis on agit.
      _lastTapAt = null;
      if (_controls != _controlsBeforeTap) _setControls(_controlsBeforeTap);
      if (zone != 0) {
        HapticFeedback.selectionClick();
        _doubleTapSeek(zone > 0);
      } else if (_scale > 1.05) {
        _resetZoom();
      } else {
        _toggleZoomFit();   // Normal ↔ Zoom seulement (jamais « Étiré » par accident)
      }
      return;
    }
    _lastTapAt = now;
    _lastTapZone = zone;
    _controlsBeforeTap = _controls;
    _toggleControls();   // tout de suite, sans attendre un éventuel 2e tap
  }

  /// 2e tap d'un double-tap tombé sur un bouton du chrome que le 1er tap vient de faire
  /// apparaître (Lecture/Pause au centre, ⟲10 / 10⟳ sur un téléphone en portrait) : on le
  /// traite comme le double-tap du calque de gestes (zoom au centre, ±10 s sur les côtés)
  /// au lieu de mettre en pause par accident. Renvoie true si le tap a été absorbé.
  bool _secondTapOfDouble() {
    final last = _lastTapAt;
    if (last == null || _controlsBeforeTap || _keyMode) return false;
    if (DateTime.now().difference(last) >= const Duration(milliseconds: 300)) return false;
    final zone = _lastTapZone;
    _lastTapAt = null;
    _setControls(false);   // on annule la bascule du 1er tap, comme dans _onTap
    if (zone != 0) {
      HapticFeedback.selectionClick();
      _doubleTapSeek(zone > 0);
    } else if (_scale > 1.05) {
      _resetZoom();
    } else {
      _toggleZoomFit();
    }
    return true;
  }

  void _onScaleUpdate(ScaleUpdateDetails d, Size size) {
    if (_locked) return;
    if (d.pointerCount >= 2) {
      // Pincer → zoom (ancré au centre), puis on borne le déplacement.
      _dragMode = _dragPinch;
      final ns = (_baseScale * d.scale).clamp(1.0, 4.0);
      _rebuild(() {
        _scale = ns;
        _offset = _clampOffset(_offset, size);
      });
      return;
    }
    if (_scale > 1.05) {
      // Un doigt + zoomé → déplacement (pan).
      _rebuild(() => _offset = _clampOffset(_baseOffset + d.focalPointDelta, size));
      _baseOffset = _offset;
      return;
    }
    if (_dragMode == _dragPinch || _dragMode == _dragIgnore) return;
    _swipeAccum += d.focalPointDelta.dy;
    if (_dragMode == _dragNone) {
      final delta = d.localFocalPoint - _dragStart;
      final dx = delta.dx.abs(), dy = delta.dy.abs();
      if (dy > CvSpace.s3 && dy > dx * 1.5) {
        // Depuis le bas de l'écran vers le haut = panneau Épisodes ; ailleurs = jauges.
        if (_dragStart.dy > size.height * 0.72 && delta.dy < 0 && _hasEps) {
          _dragMode = _dragSwipe;
        } else {
          _dragMode = _dragStart.dx < size.width / 2 ? _dragBright : _dragVolume;
          _gaugeTimer?.cancel();
          _gaugeKind = _dragMode;
          // Le volume système a pu bouger (touches du téléphone) depuis le dernier geste.
          if (_dragMode == _dragVolume && _sysVol != null) {
            _NativeAv.volume().then((v) { if (v != null) _sysVol = v.clamp(0.0, 1.0); });
          }
        }
      } else if (dx > CvSpace.s6) {
        _dragMode = _dragIgnore;   // glisser horizontal : réservé (pas de seek accidentel)
      }
      return;
    }
    if (_dragMode == _dragBright || _dragMode == _dragVolume) {
      final step = -d.focalPointDelta.dy / (size.height * 0.6);
      if (_dragMode == _dragBright) {
        final sb = _sysBright;
        if (sb != null) {
          // Vraie luminosité de la fenêtre (natif) : éclaircir ET assombrir.
          final nb = (sb + step).clamp(0.02, 1.0);
          _sysBright = nb;
          if ((nb - _sentBright).abs() >= 0.01) {
            _sentBright = nb;
            _brightTouched = true;
            unawaited(_NativeAv.setBrightness(nb));
          }
        } else {
          final b = ((1 - _dim / PlayerMetrics.dimMax) + step).clamp(0.0, 1.0);
          _dim = (1 - b) * PlayerMetrics.dimMax;
        }
      } else {
        final sv = _sysVol;
        if (sv != null) {
          // Volume SYSTÈME (média), comme les touches du téléphone.
          final nv = (sv + step).clamp(0.0, 1.0);
          _sysVol = nv;
          if ((nv - _sentVol).abs() >= 0.01 || nv == 0 || nv == 1) {
            _sentVol = nv;
            unawaited(_NativeAv.setVolume(nv));
          }
        } else {
          _volume = (_volume + step).clamp(0.0, 1.0);
          try { _video?.setVolume(_volume); } catch (_) {}
        }
      }
      _gaugeKind = _dragMode;
      _bump();
    }
  }

  Offset _clampOffset(Offset o, Size size) {
    final mx = (_scale - 1) * size.width / 2;
    final my = (_scale - 1) * size.height / 2;
    return Offset(o.dx.clamp(-mx, mx), o.dy.clamp(-my, my));
  }

  void _resetZoom() {
    _rebuild(() { _scale = 1.0; _offset = Offset.zero; });
    _showToast(tr('Zoom réinitialisé'), icon: Icons.zoom_out_map_rounded);
  }

  void _toggleZoomFit() {
    final f = _fit == _Fit.zoom ? _Fit.normal : _Fit.zoom;
    _setFit(f);
    _showToast(f == _Fit.zoom ? tr('Zoom · remplir l\'écran') : tr('Affichage normal'), icon: Icons.aspect_ratio_rounded);
    _armHide();
  }

  // ── Retours visuels : double-tap et jauges ─────────────────────────────────
  Widget _rippleOverlay(PlayerMetrics m) {
    final secs = _seekRipple.abs();
    final r = min(PlayerMetrics.rippleR, m.size.height * 0.45);
    final right = _rippleRight;
    return Positioned(
      top: m.size.height / 2 - r,
      width: 2 * r,
      height: 2 * r,
      left: right ? null : -r,
      right: right ? -r : null,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: const BoxDecoration(color: CvColors.fill3, shape: BoxShape.circle),
          child: Align(
            alignment: Alignment(right ? -0.5 : 0.5, 0),
            child: TweenAnimationBuilder<double>(
              key: ValueKey<int>(_seekRipple),
              tween: Tween<double>(begin: 0, end: 1),
              duration: CvMotion.of(context, CvMotion.slow + CvMotion.fast),
              builder: (context, t, _) => Column(mainAxisSize: MainAxisSize.min, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  // Chevrons en cascade (dans le sens du saut).
                  for (var i = 0; i < 3; i++)
                    Opacity(
                      opacity: (0.35 + 0.65 * ((t * 3 - (right ? i : 2 - i)).clamp(0.0, 1.0))),
                      child: Icon(right ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
                          color: CvColors.text1, size: m.actionIcon),
                    ),
                ]),
                Text(tr('{n} secondes', {'n': secs}), style: CvType.label(m.f).copyWith(shadows: m.iconShadows)),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _gaugeOverlay(PlayerMetrics m) {
    final bright = _gaugeKind == _dragBright;
    final val = bright
        ? (_sysBright ?? (1 - _dim / PlayerMetrics.dimMax)).clamp(0.0, 1.0)
        : (_sysVol ?? _volume).clamp(0.0, 1.0);
    final icon = bright
        ? Icons.brightness_6_rounded
        : (val <= 0 ? Icons.volume_off_rounded : (val < 0.5 ? Icons.volume_down_rounded : Icons.volume_up_rounded));
    return Positioned(
      top: 0, bottom: 0,
      left: bright ? m.insets.left + CvSpace.s6 : null,
      right: bright ? null : m.insets.right + CvSpace.s6,
      child: IgnorePointer(
        child: Center(
          child: Semantics(
            liveRegion: true,
            label: '${bright ? tr('Luminosité') : tr('Volume')} ${tr('{n} %', {'n': (val * 100).round()})}',
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: CvSpace.s3, vertical: CvSpace.s3),
              decoration: CvDecorations.player(radius: CvRadius.pill),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, color: CvColors.text1, size: CvSizes.iconLg),
                const SizedBox(height: CvSpace.s2),
                SizedBox(
                  width: PlayerMetrics.gaugeW,
                  height: PlayerMetrics.gaugeH,
                  child: ClipRRect(
                    borderRadius: CvRadius.brXs,
                    child: Stack(fit: StackFit.expand, children: [
                      const ColoredBox(color: CvColors.stroke3),
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: FractionallySizedBox(
                          heightFactor: val,
                          widthFactor: 1,
                          child: const ColoredBox(color: CvColors.cta),
                        ),
                      ),
                    ]),
                  ),
                ),
                const SizedBox(height: CvSpace.s2),
                Text('${(val * 100).round()}', style: CvType.caption(m.f).copyWith(
                    color: CvColors.text1, fontFeatures: CvType.tabular)),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  // ── Sous-titres (taille proportionnelle, position stable) ───────────────────
  /// Part de la hauteur vidéo selon le réglage (Petit / Moyen / Grand / Très grand).
  double _subFrac() {
    if (_subFontSize <= 14) return 0.045;
    if (_subFontSize <= 19) return 0.055;
    if (_subFontSize <= 25) return 0.065;
    return 0.08;
  }

  double _subFontPx(double videoH) => (videoH * _subFrac()).clamp(CvSpace.s3, CvSpace.s16);

  /// Rectangle de l'image affichée (bandes noires exclues en mode Normal).
  Rect _videoRect(Size screen) {
    final full = Offset.zero & screen;
    final v = _video;
    if (v == null || !v.value.isInitialized || _fit != _Fit.normal) return full;
    final a = v.value.aspectRatio;
    if (a <= 0 || !a.isFinite) return full;
    var w = screen.width, h = w / a;
    if (h > screen.height) {
      h = screen.height;
      w = h * a;
    }
    return Rect.fromCenter(center: screen.center(Offset.zero), width: w, height: h);
  }

  Widget _subtitleLayer(PlayerMetrics m, String cue, {required bool card, required bool skip}) {
    final vr = _videoRect(m.size);
    // À 8 % du bas de l'IMAGE ; remonte (200 ms) au-dessus des contrôles, de « Passer » et de
    // la carte « suivant » quand ils sont affichés.
    var bottom = max(m.size.height - vr.bottom, m.insets.bottom) + vr.height * 0.08;
    final base = _chromeShown ? m.bottomChrome + CvSpace.s3 : m.insets.bottom;
    // La grande carte TV n'occupe que la droite. Remonter les sous-titres de
    // toute sa hauteur les envoyait hors écran quand le chrome était visible.
    final besideCard = m.tv && card;
    if (_chromeShown) bottom = max(bottom, base);
    if (skip) bottom = max(bottom, base + m.skipH + CvSpace.s3);
    if (card && !besideCard) bottom = max(bottom, base + _upNextHeight(m) + CvSpace.s3);
    bottom += _subVOffset.toDouble();
    final align = _subHAlign < 0
        ? Alignment.centerLeft
        : (_subHAlign > 0 ? Alignment.centerRight : Alignment.center);
    final ta = _subHAlign < 0 ? TextAlign.left : (_subHAlign > 0 ? TextAlign.right : TextAlign.center);
    // Bandeau : toute la largeur de l'IMAGE ; le texte, lui, reste dans les marges.
    final band = _subStyle.bg == SubBg.band;
    final imgLeft = vr.left, imgRight = m.size.width - vr.right;
    return AnimatedPositioned(
      // Clé : le calque garde son état (animations des lignes affichées) quand un autre
      // calque (tampon, Passer…) apparaît ou disparaît avant lui dans la pile.
      key: const ValueKey<String>('cv-sous-titres'),
      duration: CvMotion.of(context, CvMotion.base),
      curve: CvMotion.standard,
      left: band ? imgLeft : m.insets.left,
      right: besideCard ? m.insets.right + m.upNextW + CvSpace.s6 : band ? imgRight : m.insets.right,
      bottom: bottom,
      child: IgnorePointer(
        child: Align(
          alignment: align,
          child: RepaintBoundary(
            child: SubtitleText(
              text: cue,
              fontSize: _subFontPx(vr.height),
              style: _subStyle,
              capsFile: _subsAllCaps,
              align: ta,
              bandInset: max(0.0, max(m.insets.left - imgLeft, m.insets.right - imgRight)),
            ),
          ),
        ),
      ),
    );
  }

  // ── PiP : la vidéo seule + sous-titres réduits (PUI-05) ───────────────────────
  Widget _pipView(PlayerMetrics m) {
    final v = _video;
    return Stack(fit: StackFit.expand, children: [
      if (v != null && v.value.isInitialized) _videoWidget(v) else const ColoredBox(color: CvColors.bg),
      ValueListenableBuilder<int>(
        valueListenable: _tick,
        builder: (context, _, __) {
          final cue = _curCue;
          if (cue.isEmpty) return const SizedBox.shrink();
          final h = m.size.height;
          return Positioned(
            left: CvSpace.s1, right: CvSpace.s1, bottom: h * 0.05,
            child: IgnorePointer(
              child: Center(
                child: SubtitleText(text: cue, fontSize: max(h * 0.05, CvSpace.s2 + 2), style: _subStyle,
                    capsFile: _subsAllCaps, align: TextAlign.center, compact: true),
              ),
            ),
          );
        },
      ),
    ]);
  }

  // ── Toast : pilule en haut, fondu + glissement, icône Material, sans flou ─────
  Widget _toastLayer(PlayerMetrics m) {
    final msg = _toast;
    final Widget child = msg == null
        ? const SizedBox.shrink(key: ValueKey<String>('toast-none'))
        : Semantics(
            key: ValueKey<int>(_toastSeq),
            liveRegion: true,
            label: msg,
            child: Container(
              constraints: BoxConstraints(maxWidth: min(CvSheet.sideWidth, m.size.width - 2 * m.margin)),
              padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4, vertical: CvSpace.s2 + 2),
              decoration: CvDecorations.player(radius: CvRadius.pill).copyWith(boxShadow: CvShadows.e2),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(_toastIcon ?? Icons.info_outline_rounded, size: CvSizes.iconMd, color: CvColors.accent),
                const SizedBox(width: CvSpace.s2),
                Flexible(
                  child: ExcludeSemantics(
                    child: Text(msg, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: CvType.bodySm(m.f).copyWith(fontWeight: FontWeight.w600)),
                  ),
                ),
              ]),
            ),
          );
    final switcher = AnimatedSwitcher(
      duration: CvMotion.of(context, CvMotion.base),
      switchInCurve: CvMotion.standard,
      switchOutCurve: CvMotion.exit,
      transitionBuilder: (c, a) => FadeTransition(
        opacity: a,
        child: SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, -0.25), end: Offset.zero).animate(a),
          child: c,
        ),
      ),
      child: child,
    );
    if (m.tv) {
      return Positioned(top: m.insets.top, right: m.insets.right, child: IgnorePointer(child: switcher));
    }
    return Positioned(
      top: (_chromeShown ? m.topChrome : m.insets.top) + CvSpace.s2,
      left: 0, right: 0,
      child: IgnorePointer(child: Center(child: switcher)),
    );
  }

  // ── « Vous regardez ? » (après 10 s de pause) ────────────────────────────────
  Widget _stillWatchingView(PlayerMetrics m) {
    final ep = (_epIndex >= 0 && _epIndex < _eps.length && !_isChannel) ? _eps[_epIndex] : null;
    final title = (widget.isSeries && _seriesName.isNotEmpty) ? _seriesName : _curTitle;
    var synopsis = ep?.overview ?? '';
    if (synopsis.isEmpty && !widget.isSeries && _curFile != null) {
      for (final mv in _app.movies) {
        if (mv.filePath == _curFile) { synopsis = mv.overview; break; }
      }
    }
    final ins = m.insets;
    return Positioned.fill(
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: const BoxDecoration(gradient: CvGradients.stillWatching),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: m.iconsOnly ? 0.9 : PlayerMetrics.stillWatchingFrac,
              child: Padding(
                padding: EdgeInsets.fromLTRB(ins.left, ins.top, 0, ins.bottom),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr('VOUS REGARDEZ'), style: CvType.overline(m.f)),
                  const SizedBox(height: CvSpace.s2),
                  Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.headline(m.f)),
                  if (ep != null) ...[
                    const SizedBox(height: CvSpace.s1),
                    Text(_epLine(ep), maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.title(m.f)),
                  ],
                  if (synopsis.isNotEmpty) ...[
                    const SizedBox(height: CvSpace.s3),
                    Text(synopsis, maxLines: 3, overflow: TextOverflow.ellipsis,
                        style: CvType.body(m.f).copyWith(color: CvColors.text2)),
                  ],
                  const SizedBox(height: CvSpace.s4),
                  Text(m.tv ? tr('Appuie sur une touche pour reprendre la main') : tr('Touche l\'écran pour reprendre la main'),
                      style: CvType.caption(m.f)),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── « Toujours là ? » (endormissement détecté) : carte OPAQUE, « Reprendre » focalisé,
  // « Quitter la lecture » qui QUITTE vraiment le lecteur (PUI-24). ──────────────
  Widget _sleepOverlay(PlayerMetrics m) {
    final t = DateTime.now();
    final hhmm = CvLang.isEn ? cvTime(t) : '${t.hour}h${t.minute.toString().padLeft(2, '0')}';
    final w = min(CvSheet.sideWidth - CvSpace.s12, m.size.width - 2 * m.margin);
    return Positioned.fill(
      child: ColoredBox(
        color: CvColors.veil,
        child: Center(
          child: Container(
            width: w,
            padding: const EdgeInsets.fromLTRB(CvSpace.s6, CvSpace.s6, CvSpace.s6, CvSpace.s5),
            decoration: CvDecorations.solid(color: CvColors.surface2, radius: CvRadius.xl).copyWith(boxShadow: CvShadows.e3),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.bedtime_rounded, color: CvColors.accent, size: CvSpace.s10),
              const SizedBox(height: CvSpace.s3),
              Text(tr('Toujours là ?'), style: CvType.titleLg(m.f)),
              const SizedBox(height: CvSpace.s2),
              Text(tr('On a mis en pause à {time}.\nTu sembles endormi·e.', {'time': hhmm}),
                  textAlign: TextAlign.center, style: CvType.body(m.f).copyWith(color: CvColors.text2)),
              const SizedBox(height: CvSpace.s5),
              Row(children: [
                Expanded(child: CvButton.ghost(label: CvLang.isEn ? 'Exit' : tr('Quitter'), expand: true, onPressed: _exitPlayer,
                    semanticLabel: tr('Quitter la lecture'))),
                const SizedBox(width: CvSpace.s2),
                Expanded(child: CvButton.play(label: tr('Reprendre'), expand: true, focusNode: _sleepFocus,
                    autofocus: true, onPressed: _dismissSleep)),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  // Code d'erreur : il reste en FRANÇAIS dans l'état (testé ci-dessous par startsWith),
  // traduit seulement à l'affichage (« Erreur 404 » → « Error 404 »).
  String _errorCodeLabel(String code) {
    final http = RegExp(r'^Erreur (\d+)$').firstMatch(code);
    if (http != null) return tr('Erreur {code}', {'code': http.group(1)});
    return tr(code);
  }

  // ── Écran d'erreur (PUI-08) : QUEL titre, POURQUOI, un code discret, de vraies issues ──
  Widget _errorPanel(PlayerMetrics m) {
    final ep = (_epIndex >= 0 && _epIndex < _eps.length && !_isChannel) ? _eps[_epIndex] : null;
    final title = (ep != null && _seriesName.isNotEmpty) ? '$_seriesName · ${_epLine(ep)}' : _curTitle;
    final next = _nextEp;
    final offline = _errorCode.startsWith('Hors') || _errorCode.startsWith('Réseau');
    // « Mode compatible » : seulement quand c'est un souci de lecture (pas disque/accès/réseau).
    final canCompat = !_isLocal && !_isChannel && !widget.isLiveStream && _curFile != null &&
        _fallbackLevel < 1 && !offline && !_errorCode.startsWith('Erreur');
    final w = min(CvSheet.sideWidth + CvSpace.s5, m.size.width - 2 * m.margin);
    return Positioned.fill(
      child: ColoredBox(
        color: CvColors.bg,
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.all(m.margin),
              child: Container(
                width: w,
                padding: const EdgeInsets.all(CvSpace.s6),
                decoration: CvDecorations.solid(color: CvColors.surface2, radius: CvRadius.xl),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(offline ? Icons.cloud_off_rounded : Icons.error_outline_rounded,
                      color: offline ? CvColors.warning : CvColors.danger, size: CvSpace.s10),
                  const SizedBox(height: CvSpace.s3),
                  Semantics(
                    header: true,
                    child: Text(tr('Impossible de lire ce titre'), textAlign: TextAlign.center, style: CvType.titleLg(m.f)),
                  ),
                  const SizedBox(height: CvSpace.s1),
                  Text(title, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: CvType.bodySm(m.f).copyWith(color: CvColors.text2)),
                  const SizedBox(height: CvSpace.s4),
                  Text(_error ?? '', textAlign: TextAlign.center,
                      style: CvType.body(m.f).copyWith(color: CvColors.text2)),
                  if (_errorCode.isNotEmpty) ...[
                    const SizedBox(height: CvSpace.s2),
                    Text('Code ${_errorCodeLabel(_errorCode)}', textAlign: TextAlign.center,
                        style: CvType.caption(m.f).copyWith(color: CvColors.text3)),
                  ],
                  const SizedBox(height: CvSpace.s5),
                  Wrap(alignment: WrapAlignment.center, spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
                    CvButton.play(label: tr('Réessayer'), icon: Icons.refresh_rounded, focusNode: _retryFocus, onPressed: _retry),
                    if (canCompat)
                      CvButton.secondary(label: tr('Mode compatible'), icon: Icons.healing_rounded, onPressed: _retryCompat),
                    if (next != null && next.filePath.isNotEmpty)
                      CvButton.secondary(label: _isChannel ? tr('Titre suivant') : tr('Épisode suivant'),
                          icon: Icons.skip_next_rounded, onPressed: _playNext),
                    if (_api != null)
                      CvButton.secondary(label: tr('Signaler le problème'), icon: Icons.flag_outlined, onPressed: _reportPlayback),
                    CvButton.ghost(label: tr('Retour'), icon: Icons.arrow_back_rounded, onPressed: _exitPlayer),
                  ]),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// (La réplique de sous-titre — SubtitleText, rendu dynamique et animations — est dans
// player_subtitles.dart.)

/// Écran de chargement : backdrop du titre assombri à 50 % (image fixe, aucun flou
/// animé), titre en bas à gauche, anneau accent après 250 ms, puis « Préparation du
/// flux… » après 3 s (PUI-09).
class _PlayerLoading extends StatefulWidget {
  const _PlayerLoading({required this.m, required this.imageUrl, required this.title, required this.subtitle});
  final PlayerMetrics m;
  final String imageUrl;
  final String title;
  final String subtitle;

  @override
  State<_PlayerLoading> createState() => _PlayerLoadingState();
}

class _PlayerLoadingState extends State<_PlayerLoading> {
  bool _spin = false, _slow = false;
  Timer? _t1, _t2;

  @override
  void initState() {
    super.initState();
    _t1 = Timer(CvMotion.playerSpinnerDelay, () { if (mounted) setState(() => _spin = true); });
    _t2 = Timer(const Duration(seconds: 3), () { if (mounted) setState(() => _slow = true); });
  }

  @override
  void dispose() {
    _t1?.cancel();
    _t2?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.m;
    final ins = m.insets;
    return Stack(fit: StackFit.expand, children: [
      const ColoredBox(color: CvColors.bg),
      if (widget.imageUrl.isNotEmpty)
        CachedNetworkImage(
          imageUrl: widget.imageUrl, fit: BoxFit.cover,
          memCacheWidth: decodeCap(context, m.size.width),
          fadeInDuration: CvMotion.base,
          placeholder: (c, u) => const SizedBox(), errorWidget: (c, u, e) => const SizedBox(),
        ),
      ColoredBox(color: CvColors.bg.withValues(alpha: 0.5)),
      const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.playerBottom)),
      if (_spin)
        const Center(
          child: SizedBox.square(
            dimension: CvSpace.s10,
            child: CircularProgressIndicator(strokeWidth: 3, color: CvColors.accent),
          ),
        ),
      Positioned(
        left: ins.left, right: ins.right, bottom: ins.bottom + CvSpace.s4,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.headline(m.f)),
          if (widget.subtitle.isNotEmpty)
            Text(widget.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.title(m.f).copyWith(color: CvColors.text2)),
          const SizedBox(height: CvSpace.s2),
          Semantics(
            liveRegion: true,
            child: Text(_slow ? tr('Préparation du flux…') : tr('Chargement…'), style: CvType.caption(m.f)),
          ),
        ]),
      ),
    ]);
  }
}
