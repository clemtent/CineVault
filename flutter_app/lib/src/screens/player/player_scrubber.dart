part of '../player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// SCRUBBER (CvScrubber) — DESIGN_SYSTEM §6.19, PUI-03 / PUI-16
// ═══════════════════════════════════════════════════════════════════════════
//
// Piste 4 dp (8 dp au toucher ou au focus, 120 ms), trois couches : piste, TAMPON
// (ce qui est déjà chargé), LU en accent. Repères : fentes de chapitres (2 dp), intro
// et récap teintés, point au début du générique. Pouce visible seulement au toucher ou
// au focus. Aperçu 16:9 au-dessus pendant le glisser ET le repérage à la télécommande
// (jamais de spinner : on garde la vignette précédente). Le widget ne gère AUCUN focus :
// c'est le Focus(_scrubFocus) du lecteur qui porte ←/→ (pas de 10 s, accélération) et
// laisse ↑/↓ à la navigation (plus de piège : l'ancien Slider décalait de 5 %).

class CvScrubber extends StatelessWidget {
  const CvScrubber({
    super.key,
    required this.m,
    required this.position,
    required this.total,
    required this.buffered,
    required this.focused,
    required this.dragging,
    required this.onScrub,
    required this.onScrubEnd,
    this.chapters = const [],
    this.tinted = const [],
    this.creditsAt = 0,
    this.preview,
    this.semanticValue = '',
    this.onIncrease,
    this.onDecrease,
  });

  final PlayerMetrics m;
  final double position; // secondes affichées (glisser / repérage compris)
  final double total; // secondes
  final double buffered; // seconde ABSOLUE jusqu'où le flux est chargé
  final bool focused; // barre focalisée à la télécommande
  final bool dragging; // glisser ou repérage en cours (aperçu affiché)
  final ValueChanged<double> onScrub;
  final ValueChanged<double> onScrubEnd;
  final List<double> chapters; // débuts de chapitres (s)
  final List<(double, double)> tinted; // intro, récap (s)
  final double creditsAt; // début du générique (s), 0 = inconnu
  final Widget Function(double sec)? preview;
  final String semanticValue;
  final VoidCallback? onIncrease, onDecrease;

  double _frac(double s) => total > 0 ? (s / total).clamp(0.0, 1.0) : 0.0;

  @override
  Widget build(BuildContext context) {
    final lit = focused || dragging;
    final dur = CvMotion.of(context, CvMotion.fast);
    return LayoutBuilder(builder: (ctx, c) {
      final w = c.maxWidth;
      double toSec(double dx) => total > 0 ? (dx / w).clamp(0.0, 1.0) * total : 0;
      final bar = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (d) => onScrub(toSec(d.localPosition.dx)),
        onHorizontalDragUpdate: (d) => onScrub(toSec(d.localPosition.dx)),
        onHorizontalDragEnd: (_) => onScrubEnd(position),
        onTapDown: (d) => onScrub(toSec(d.localPosition.dx)),
        onTapUp: (d) => onScrubEnd(toSec(d.localPosition.dx)),
        child: SizedBox(
          height: m.scrubHit,
          width: w,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: lit ? m.trackActive : m.track),
            duration: dur,
            curve: CvMotion.standard,
            builder: (context, th, _) => RepaintBoundary(
              child: CustomPaint(
                painter: _ScrubPainter(
                  played: _frac(position),
                  buffered: max(_frac(buffered), _frac(position)),
                  chapters: [for (final s in chapters) if (s > 1 && s < total - 1) _frac(s)],
                  tinted: [for (final r in tinted) if (r.$2 > r.$1) (_frac(r.$1), _frac(r.$2))],
                  credits: creditsAt > 0 && creditsAt < total ? _frac(creditsAt) : -1,
                  trackH: th,
                  thumb: lit ? m.thumb : 0,
                ),
              ),
            ),
          ),
        ),
      );
      final pv = preview;
      final Widget body = (!dragging || pv == null || total <= 0)
          ? bar
          : Stack(clipBehavior: Clip.none, children: [
              bar,
              Positioned(
                bottom: m.scrubHit + CvSpace.s2,
                left: (_frac(position) * w - m.previewW / 2)
                    .clamp(CvSpace.s2, max(CvSpace.s2, w - m.previewW - CvSpace.s2)),
                child: IgnorePointer(child: pv(position)),
              ),
            ]);
      return Semantics(
        slider: true,
        label: tr('Position de lecture'),
        value: semanticValue,
        onIncrease: onIncrease,
        onDecrease: onDecrease,
        child: body,
      );
    });
  }
}

class _ScrubPainter extends CustomPainter {
  _ScrubPainter({
    required this.played,
    required this.buffered,
    required this.chapters,
    required this.tinted,
    required this.credits,
    required this.trackH,
    required this.thumb,
  });

  final double played, buffered, credits, trackH, thumb;
  final List<double> chapters;
  final List<(double, double)> tinted;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, cy = size.height / 2;
    final r = Radius.circular(trackH / 2);
    RRect bar(double a, double b) => RRect.fromLTRBR(a * w, cy - trackH / 2, b * w, cy + trackH / 2, r);
    final p = Paint();
    canvas.drawRRect(bar(0, 1), p..color = CvColors.progressTrack);
    if (buffered > 0) canvas.drawRRect(bar(0, buffered), p..color = CvColors.progressBuffer);
    for (final t in tinted) {
      canvas.drawRect(
          Rect.fromLTRB(t.$1 * w, cy - trackH / 2, t.$2 * w, cy + trackH / 2), p..color = CvColors.fill3);
    }
    if (played > 0) canvas.drawRRect(bar(0, played), p..color = CvColors.accent);
    // Fentes de chapitres : 2 dp « découpés » dans la piste (couleur du fond).
    for (final c in chapters) {
      canvas.drawRect(
          Rect.fromLTWH(c * w - 1, cy - trackH / 2 - 0.5, 2, trackH + 1), p..color = CvColors.bg);
    }
    // Début du générique : point de 4 dp.
    if (credits >= 0) {
      canvas.drawCircle(Offset(credits * w, cy), CvSpace.s1 / 2 + trackH / 4, p..color = CvColors.text1);
    }
    if (thumb > 0) {
      final c = Offset((played * w).clamp(thumb / 2, w - thumb / 2), cy);
      canvas.drawCircle(c, thumb / 2 + 1, p..color = CvColors.imageOutline);
      canvas.drawCircle(c, thumb / 2, p..color = CvColors.cta);
    }
  }

  @override
  bool shouldRepaint(_ScrubPainter o) =>
      o.played != played ||
      o.buffered != buffered ||
      o.trackH != trackH ||
      o.thumb != thumb ||
      o.credits != credits ||
      !_same(o.chapters, chapters) ||
      !_same(o.tinted, tinted);

  // Comparaison des VALEURS (pas seulement du nombre) : un récap ou une intro affinés
  // après coup (_repollSegments) gardent le même nombre de repères mais bougent.
  static bool _same<T>(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

extension _ScrubberX on _PlayerScreenState {
  /// Fin (seconde ABSOLUE) de la plage tamponnée qui contient la position courante.
  double _bufferedEnd() {
    final v = _video;
    if (v == null || !v.value.isInitialized) return 0;
    final cur = v.value.position;
    double best = 0;
    for (final r in v.value.buffered) {
      if (r.start <= cur + const Duration(seconds: 1) && r.end >= cur) {
        best = max(best, r.end.inMilliseconds / 1000.0);
      }
    }
    return best <= 0 ? 0 : _base + best;
  }

  /// Nom du chapitre qui contient `sec` (chapitres MKV nommés), sinon null.
  String? _chapterAt(double sec) {
    for (var i = 0; i < _chapters.length; i++) {
      final c = _chapters[i];
      final start = (c['start'] is num) ? (c['start'] as num).toDouble() : 0.0;
      final end = (c['end'] is num) ? (c['end'] as num).toDouble() : 0.0;
      if (sec >= start && (end <= 0 || sec < end)) {
        final raw = '${c['title'] ?? ''}'.trim();
        final auto = raw.isEmpty || RegExp(r'^\d{1,2}:\d{2}').hasMatch(raw) ||
            raw.toLowerCase().startsWith('chapt');
        return auto ? null : raw;
      }
    }
    return null;
  }

  /// Aperçu 16:9 (vignette /api/frame préchargée) + heure + nom du chapitre.
  Widget _scrubPreview(double secD, PlayerMetrics m) {
    final sec = secD.round();
    final bucket = (sec / _frameStep).round() * _frameStep; // = pas du prefetch → cache chaud
    final url = (_curFile != null && _api != null && !_isLocal)
        ? _api!.frameUrl(_curFile!, bucket.toDouble())
        : '';
    // Vignette précédente : affichée pendant le chargement → jamais de spinner.
    final prevUrl = _lastFramePreviewUrl;
    if (url.isNotEmpty) _lastFramePreviewUrl = url;
    final pw = m.previewW;
    final cap = decodeCap(context, pw);
    Widget fallback() => prevUrl != null && prevUrl != url
        ? CachedNetworkImage(imageUrl: prevUrl, fit: BoxFit.cover, memCacheWidth: cap,
            placeholder: (c, u) => const SizedBox(), errorWidget: (c, u, e) => const SizedBox())
        : const SizedBox();
    final chap = _chapterAt(secD);
    return SizedBox(
      width: pw,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: pw,
          height: pw * 9 / 16,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: CvColors.bg,
            borderRadius: CvRadius.brSm,
            border: Border.all(color: CvColors.cta, width: 2),
            boxShadow: CvShadows.e2,
          ),
          child: url.isEmpty
              ? null
              : CachedNetworkImage(
                  imageUrl: url, fit: BoxFit.cover, memCacheWidth: cap,
                  fadeInDuration: CvMotion.instant,
                  placeholder: (c, u) => fallback(),
                  errorWidget: (c, u, e) => fallback(),
                ),
        ),
        const SizedBox(height: CvSpace.s1),
        Text(_fmt(sec), style: CvType.playerTime(m.f).copyWith(fontWeight: FontWeight.w700, shadows: m.iconShadows)),
        if (chap != null)
          Padding(
            padding: const EdgeInsets.only(top: CvSpace.s1),
            child: Text(chap, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                style: CvType.caption(m.f).copyWith(color: CvColors.text1, shadows: m.iconShadows)),
          ),
      ]),
    );
  }

  /// Barre + temps (reconstruits à la cadence de la position, 4 Hz, et seulement eux).
  Widget _scrubberBlock(PlayerMetrics m) {
    return ValueListenableBuilder<int>(
      valueListenable: _tick,
      builder: (context, _, __) {
        final total = _total;
        final pos = _dragValue?.round() ?? _absPos;
        final remain = max(0, total - pos);
        final timeStyle = CvType.playerTime(m.f).copyWith(shadows: m.iconShadows);
        final end = total > pos && total > 0 ? endEstimateShort(remain) : '';
        final lit = _scrubFocus.hasFocus && FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Text(_fmt(pos), style: timeStyle),
            const Spacer(),
            if (end.isNotEmpty) ...[
              // « fin à 22 h 10 » → « Fin à 22 h 10 » (« ends at … » → « Ends at … »).
              Text(end[0].toUpperCase() + end.substring(1),
                  style: CvType.caption(m.f).copyWith(shadows: m.iconShadows)),
              const SizedBox(width: CvSpace.s3),
            ],
            // Temps RESTANT (clic = durée totale), façon Netflix.
            Semantics(
              button: true,
              label: _showRemaining
                  ? tr('Temps restant, afficher la durée totale')
                  : tr('Durée totale, afficher le temps restant'),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _rebuild(() => _showRemaining = !_showRemaining),
                child: Text(total <= 0 ? '--:--' : (_showRemaining ? '−${_fmt(remain)}' : _fmt(total)),
                    style: timeStyle),
              ),
            ),
          ]),
          const SizedBox(height: CvSpace.s1),
          Focus(
            focusNode: _scrubFocus,
            onKeyEvent: _onScrubKey,
            onFocusChange: (_) => _bump(),
            child: CvScrubber(
              m: m,
              position: pos.toDouble(),
              total: total.toDouble(),
              buffered: _bufferedEnd(),
              focused: lit,
              dragging: _dragValue != null,
              chapters: [
                for (final c in _chapters)
                  if (c['start'] is num) (c['start'] as num).toDouble(),
              ],
              tinted: [
                if (_introEnd > _introStart) (_introStart.toDouble(), _introEnd.toDouble()),
                if (_recapEnd > _recapStart) (_recapStart.toDouble(), _recapEnd.toDouble()),
              ],
              creditsAt: _creditsStart.toDouble(),
              preview: (s) => _scrubPreview(s, m),
              semanticValue: tr('{pos} sur {total}', {'pos': _fmt(pos), 'total': _fmt(total)}),
              onIncrease: () => _skip(10),
              onDecrease: () => _skip(-10),
              onScrub: (val) {
                _keySeekCommit?.cancel();
                _keySeekTarget = null;
                _dragValue = val;
                _hideTimer?.cancel();
                _bump();
              },
              onScrubEnd: (val) {
                // (la dernière valeur du glisser fait foi : le widget peut avoir une image de retard)
                final target = (_dragValue ?? val).round();
                _dragValue = null;
                _bump();
                _seekToAbs(target);
                _armHide();
              },
            ),
          ),
        ]);
      },
    );
  }
}
