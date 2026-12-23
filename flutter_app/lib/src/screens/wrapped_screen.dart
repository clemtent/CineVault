import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../bilan_data.dart';
import '../design/cv_cards.dart' show CvNetworkArt, cvLineHeight;
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../profile_data.dart';
import '../theme.dart' show decodeCap;

/// BILAN EN STORY (« CinéVault Wrapped ») — plein écran, une idée par écran, chiffres qui
/// s'animent, affiches et fonds des titres regardés :
///  ouverture (mosaïque d'affiches) → temps d'écran (+ équivalences) → films (éventail
///  d'affiches, revus) → séries → TA série (marathon) → TON film (culte) → genres (barres)
///  → rythme (profil horaire, jours de la semaine) → records (série de jours, jour le plus
///  chargé, premier titre) → récap final (Revoir / Terminer).
///
/// Téléphone : toucher le tiers gauche = précédent, ailleurs = suivant, glisser = changer,
/// doigt posé = pause. TV / clavier : ← →, OK = suivant, Espace / Lecture = pause,
/// ↑ = fermer. Avance automatique (8 s, barres de progression), coupée en mouvement réduit.
/// Fonctionne sur n'importe quelle période (`last4`, `week`, `month`, `year`).
class WrappedScreen extends StatefulWidget {
  const WrappedScreen({super.key, this.period = 'year', this.data});

  final String period;
  /// Bilan déjà calculé (ouvert depuis « Mon bilan ») : la story démarre sans recharger.
  final BilanData? data;

  @override
  State<WrappedScreen> createState() => _WrappedScreenState();
}

/// Une page de la story : teinte, fond (chemin TMDB), contenu animé, avance auto.
class _Story {
  const _Story({required this.tint, required this.build, this.backdrop = '', this.auto = true, this.mosaic = const []});
  final Color tint;
  final String backdrop;
  final List<String> mosaic;
  final bool auto;
  final Widget Function(BuildContext context, Animation<double> a) build;
}

class _WrappedScreenState extends State<WrappedScreen> with SingleTickerProviderStateMixin {
  final PageController _pc = PageController();
  final FocusNode _rootFocus = FocusNode(debugLabel: 'story');
  final FocusNode _closeFocus = FocusNode(debugLabel: 'story-close');
  final FocusNode _replayFocus = FocusNode(debugLabel: 'story-revoir');
  late final AnimationController _progress = AnimationController(vsync: this, duration: CvMotion.billboard)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) _next(auto: true);
    });
  BilanData? _d;
  bool _loaded = false;
  bool _failed = false;
  bool _paused = false;
  int _page = 0;
  List<_Story> _stories = const [];

  @override
  void initState() {
    super.initState();
    final pre = widget.data;
    if (pre != null && pre.period == widget.period) {
      _d = pre;
      _loaded = true;
      if (pre.hasData) WidgetsBinding.instance.addPostFrameCallback((_) => _restart());
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    _pc.dispose();
    _rootFocus.dispose();
    _closeFocus.dispose();
    _replayFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() { _loaded = false; _failed = false; });
    final app = context.read<AppState>();
    final api = app.api;
    BilanData? d;
    if (api != null) {
      d = await BilanRepo.load(api, widget.period, movies: app.movies, series: app.series);
    }
    if (!mounted) return;
    setState(() { _d = d; _loaded = true; _failed = d == null; });
    if (d != null && d.hasData) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _restart());
    }
  }

  bool get _last => _page >= _stories.length - 1;

  void _restart() {
    if (!mounted) return;
    _progress.stop();
    _progress.value = 0;
    if (CvMotion.reduced(context) || _paused) return;
    if (_page < _stories.length && _stories[_page].auto) _progress.forward();
  }

  void _next({bool auto = false}) {
    if (_stories.isEmpty) return;
    if (_last) {
      if (!auto) Navigator.of(context).maybePop();
      return;
    }
    _goTo(_page + 1);
  }

  void _prev() {
    if (_page <= 0) {
      _restart();
      return;
    }
    _goTo(_page - 1);
  }

  // Mouvement réduit : saut direct (une animation de durée nulle est refusée par PageView).
  void _goTo(int i) {
    final d = CvMotion.of(context, CvMotion.slow);
    if (d == Duration.zero) {
      _pc.jumpToPage(i);
    } else {
      _pc.animateToPage(i, duration: d, curve: CvMotion.standard);
    }
  }

  void _replay() {
    setState(() => _paused = false);
    if (_page == 0) {
      _restart();
    } else {
      _pc.jumpToPage(0);
    }
    _rootFocus.requestFocus();
  }

  void _setPaused(bool p) {
    if (p == _paused) return;
    setState(() => _paused = p);
    if (p) {
      _progress.stop();
    } else if (!CvMotion.reduced(context) && !_last) {
      _progress.forward();
    }
  }

  void _onPage(int i) {
    setState(() => _page = i);
    _restart();
    // Dernière page au D-pad : le focus va sur « Revoir ».
    if (_last && FocusManager.instance.highlightMode == FocusHighlightMode.traditional) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _replayFocus.requestFocus();
      });
    }
  }

  KeyEventResult _onKey(FocusNode n, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.mediaTrackNext) {
      _next();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaTrackPrevious) {
      _prev();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.mediaPlayPause) {
      _setPaused(!_paused);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      _closeFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown && _closeFocus.hasFocus) {
      (_last ? _replayFocus : _rootFocus).requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final d = _d;
    if (!_loaded) return _loading(f);
    if (_failed || d == null || !d.hasData) {
      return Scaffold(
        backgroundColor: CvColors.bg,
        appBar: f.isTv ? null : AppBar(),
        body: _failed || d == null
            ? CvError(message: tr('Ton bilan ne peut pas être préparé pour le moment.'), onRetry: _load)
            : CvEmpty(
                icon: Icons.auto_awesome_outlined,
                title: tr('{title} arrive', {'title': bilanTitle(widget.period, DateTime.now())}),
                message: tr('Regarde quelques films ou épisodes {when} pour débloquer ta story.',
                    {'when': bilanWhen(widget.period)}),
              ),
      );
    }
    final api = context.read<AppState>().api;
    _stories = _buildStories(d, api, f);
    final count = _stories.length;
    final top = MediaQuery.paddingOf(context).top;
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: Focus(
        focusNode: _rootFocus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(children: [
          PageView.builder(
            controller: _pc,
            onPageChanged: _onPage,
            itemCount: count,
            itemBuilder: (ctx, i) => _StoryPage(
              story: _stories[i],
              active: i == _page,
              api: api,
            ),
          ),
          // Zones de geste plein écran (ni boutons ni focus) : tiers gauche = précédent,
          // reste = suivant ; doigt posé = pause.
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, c) => GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTapUp: (t) => t.localPosition.dx < c.maxWidth / 3 ? _prev() : _next(),
                onLongPressStart: (_) => _setPaused(true),
                onLongPressEnd: (_) => _setPaused(false),
              ),
            ),
          ),
          // Barres de progression + pause + fermer.
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                  f.isTv ? CvSpace.tvSafe.left : CvSpace.gutter(f),
                  (f.isTv ? CvSpace.tvSafe.top : top + CvSpace.s2),
                  f.isTv ? CvSpace.tvSafe.right - CvSpace.s2 : CvSpace.s1,
                  0),
              child: Row(children: [
                for (var i = 0; i < count; i++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: ClipRRect(
                        borderRadius: CvRadius.brXs,
                        child: SizedBox(
                          height: 3,
                          child: i == _page
                              ? AnimatedBuilder(
                                  animation: _progress,
                                  builder: (_, __) => LinearProgressIndicator(
                                    value: (CvMotion.reduced(context) || !_stories[i].auto) ? 1 : _progress.value,
                                    backgroundColor: CvColors.progressTrack,
                                    valueColor: const AlwaysStoppedAnimation(CvColors.text1),
                                  ),
                                )
                              : ColoredBox(color: i < _page ? CvColors.text1 : CvColors.progressTrack),
                        ),
                      ),
                    ),
                  ),
                if (_paused) ...[
                  const SizedBox(width: CvSpace.s2),
                  CvStatusPill(tr('En pause'), icon: Icons.pause_rounded),
                ],
                const SizedBox(width: CvSpace.s1),
                CvIconButton(
                  icon: Icons.close_rounded,
                  tooltip: tr('Fermer'),
                  round: false,
                  onImage: true,
                  focusNode: _closeFocus,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ]),
            ),
          ),
          // Fin de story : actions (au-dessus des zones de geste).
          if (_last)
            Positioned(
              left: 0,
              right: 0,
              bottom: MediaQuery.paddingOf(context).bottom + (f.isTv ? CvSpace.tvSafe.bottom : CvSpace.s6),
              child: Center(
                child: Wrap(spacing: CvSpace.s3, runSpacing: CvSpace.s2, alignment: WrapAlignment.center, children: [
                  CvButton.secondary(label: tr('Revoir'), icon: Icons.replay_rounded, focusNode: _replayFocus, onPressed: _replay),
                  CvButton.accent(
                    label: tr('Terminer'),
                    icon: Icons.check_rounded,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ]),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _loading(CvFormat f) => Scaffold(
        backgroundColor: CvColors.bg,
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-0.6, -0.8),
              radius: 1.3,
              colors: [CvColors.accent.withValues(alpha: 0.22), CvColors.bg],
            ),
          ),
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const SizedBox.square(
                  dimension: 40, child: CircularProgressIndicator(color: CvColors.accent, strokeWidth: 3)),
              const SizedBox(height: CvSpace.s5),
              Text(tr('On rembobine {when}…', {'when': bilanWhen(widget.period)}),
                  style: CvType.title(f).copyWith(color: CvColors.text2)),
            ]),
          ),
        ),
      );

  // ═════════════════════════════════════════════════════════════════════════
  // LES PAGES
  // ═════════════════════════════════════════════════════════════════════════

  List<_Story> _buildStories(BilanData d, Api? api, CvFormat f) {
    final out = <_Story>[];
    final posters = <String>[
      for (final m in d.films) if (m.poster.isNotEmpty) m.poster,
      for (final s in d.series) if (s.poster.isNotEmpty) s.poster,
    ];
    final ambient = d.topSeries?.backdrop.isNotEmpty == true
        ? d.topSeries!.backdrop
        : (d.topFilm?.backdrop ?? '');

    // 1. Ouverture
    out.add(_Story(
      tint: CvColors.accent,
      mosaic: posters,
      build: (c, a) => _Col(children: [
        _In(a, 0, 0.35, _Kicker(d.period == 'year' ? tr('Ta rétro CinéVault') : tr('Ton bilan CinéVault'))),
        const SizedBox(height: CvSpace.s5),
        if (d.userName.isNotEmpty || d.userAvatar.isNotEmpty)
          _In(a, 0.08, 0.45, _UserBadge(name: d.userName, avatar: api == null || d.userAvatar.isEmpty ? '' : api.fullUrl(d.userAvatar)),
              scale: true),
        const SizedBox(height: CvSpace.s5),
        _In(a, 0.18, 0.6, Text(d.title, textAlign: TextAlign.center, style: CvType.display(f))),
        const SizedBox(height: CvSpace.s3),
        _In(a, 0.32, 0.75, Text(tr('On rembobine ?'), textAlign: TextAlign.center,
            style: CvType.titleLg(f).copyWith(color: CvColors.text2))),
        const SizedBox(height: CvSpace.s8),
        _In(a, 0.5, 0.9, _Hint(f.isTv ? tr('Appuie sur OK pour avancer') : tr('Touche l\'écran pour avancer'))),
      ]),
    ));

    // 2. Temps d'écran
    if (d.hours > 0 || d.minutes > 0) {
      final small = d.hours < 10;
      out.add(_Story(
        tint: CvColors.gold,
        backdrop: ambient,
        build: (c, a) => _Col(children: [
          _In(a, 0, 0.3, _Kicker(tr('Temps d\'écran'), icon: Icons.schedule_rounded)),
          const SizedBox(height: CvSpace.s4),
          _BigCount(a, value: d.hours >= 1 ? d.hours : d.minutes.toDouble(), decimals: d.hours >= 1 && small ? 1 : 0,
              suffix: d.hours >= 1 ? ' h' : ' min'),
          const SizedBox(height: CvSpace.s2),
          _In(a, 0.35, 0.7, Text(tr('de visionnage {when}', {'when': d.when}), textAlign: TextAlign.center, style: CvType.titleLg(f))),
          const SizedBox(height: CvSpace.s6),
          for (var i = 0; i < d.hourFacts.length; i++)
            _In(a, 0.5 + i * 0.12, 0.85 + i * 0.05, Padding(
              padding: const EdgeInsets.only(bottom: CvSpace.s2),
              child: _Pill(d.hourFacts[i]),
            )),
        ]),
      ));
    }

    // 3. Films
    if (d.movies > 0) {
      final urls = [for (final m in d.films.take(5)) if (m.poster.isNotEmpty && api != null) api.imageUrl(m.poster, size: 'w342')];
      out.add(_Story(
        tint: CvColors.accent,
        backdrop: d.topFilm?.backdrop ?? '',
        build: (c, a) => _Split(
          text: [
            _In(a, 0, 0.3, _Kicker(tr('Au cinéma chez toi'), icon: Icons.movie_outlined)),
            const SizedBox(height: CvSpace.s4),
            _BigCount(a, value: d.movies.toDouble()),
            const SizedBox(height: CvSpace.s2),
            _In(a, 0.35, 0.7, Text(d.movies > 1 ? tr('films terminés') : tr('film terminé'),
                textAlign: TextAlign.center, style: CvType.titleLg(f))),
            if (d.rewatched > 0) ...[
              const SizedBox(height: CvSpace.s3),
              _In(a, 0.5, 0.85, _Pill(d.rewatched > 1 ? tr('dont {n} que tu as revus', {'n': d.rewatched}) : tr('dont 1 que tu as revu'),
                  icon: Icons.replay_rounded)),
            ],
          ],
          visual: urls.isEmpty ? null : _PosterFan(a, urls),
        ),
      ));
    }

    // 4. Séries
    if (d.episodes > 0) {
      final top = d.series.take(4).toList();
      out.add(_Story(
        tint: CvColors.jam2,
        backdrop: d.topSeries?.backdrop ?? '',
        build: (c, a) => _Col(children: [
          _In(a, 0, 0.3, _Kicker(tr('En série'), icon: Icons.live_tv_outlined)),
          const SizedBox(height: CvSpace.s4),
          _BigCount(a, value: d.episodes.toDouble()),
          const SizedBox(height: CvSpace.s2),
          _In(a, 0.35, 0.7, Text(
              '${d.episodes > 1 ? tr('épisodes') : tr('épisode')} · ${cvPlural(d.seriesCount, 'série')}',
              textAlign: TextAlign.center, style: CvType.titleLg(f))),
          if (top.isNotEmpty && api != null) ...[
            const SizedBox(height: CvSpace.s6),
            Wrap(alignment: WrapAlignment.center, spacing: CvSpace.s3, runSpacing: CvSpace.s3, children: [
              for (var i = 0; i < top.length; i++)
                _In(a, 0.45 + i * 0.1, 0.8 + i * 0.05, _PosterCard(
                  url: top[i].poster.isEmpty ? '' : api.imageUrl(top[i].poster, size: 'w342'),
                  title: top[i].title,
                  width: f.isTv ? 120 : (f.isTablet ? 110 : 82),
                  caption: cvPlural(top[i].count, 'ép.', 'ép.'),
                ), scale: true),
            ]),
          ],
        ]),
      ));
    }

    // 5. TA série
    final ts = d.topSeries;
    if (ts != null && api != null) {
      final binge = d.binge;
      final bingeHere = binge != null && binge.$2 == ts.title;
      out.add(_Story(
        tint: CvColors.jam1,
        backdrop: ts.backdrop,
        build: (c, a) => _Split(
          text: [
            _In(a, 0, 0.3, _Kicker(_seriesKicker(d.period), icon: Icons.favorite_rounded)),
            const SizedBox(height: CvSpace.s4),
            _In(a, 0.2, 0.6, Text(ts.title, textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis,
                style: CvType.display(f))),
            const SizedBox(height: CvSpace.s3),
            _In(a, 0.35, 0.7, Text(cvPlural(ts.count, tr('épisode vu'), tr('épisodes vus')), textAlign: TextAlign.center,
                style: CvType.titleLg(f).copyWith(color: CvColors.text2))),
            if (bingeHere) ...[
              const SizedBox(height: CvSpace.s4),
              _In(a, 0.55, 0.9, _Pill(tr('Marathon : {n} épisodes le {date}', {'n': binge.$3, 'date': cvShortDate(binge.$1)}),
                  icon: Icons.bolt_rounded)),
            ],
          ],
          visual: _In(a, 0.1, 0.55, _PosterCard(
            url: ts.poster.isEmpty ? '' : api.imageUrl(ts.poster, size: 'w500'),
            title: ts.title,
            width: f.isTv ? 230 : (f.isTablet ? 220 : 170),
            glow: CvColors.jam1,
          ), scale: true),
        ),
      ));
    }

    // 6. TON film
    final tf = d.topFilm;
    if (tf != null && api != null) {
      final culte = tf.times > 1;
      out.add(_Story(
        tint: CvColors.gold,
        backdrop: tf.backdrop,
        build: (c, a) => _Split(
          text: [
            _In(a, 0, 0.3, _Kicker(culte ? tr('Ton film culte') : tr('Ta dernière séance'), icon: Icons.local_movies_outlined)),
            const SizedBox(height: CvSpace.s4),
            _In(a, 0.2, 0.6, Text(tf.title, textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis,
                style: CvType.display(f))),
            const SizedBox(height: CvSpace.s3),
            _In(a, 0.35, 0.7, Text(
                culte
                    ? tr('Vu {n} fois {when}', {'n': tf.times, 'when': d.when})
                    : (tf.lastAt > 0 ? tr('Vu le {date}', {'date': cvShortDate(cvFromEpoch(tf.lastAt))}) : (tf.year > 0 ? '${tf.year}' : '')),
                textAlign: TextAlign.center,
                style: CvType.titleLg(f).copyWith(color: CvColors.text2))),
          ],
          visual: _In(a, 0.1, 0.55, _PosterCard(
            url: tf.poster.isEmpty ? '' : api.imageUrl(tf.poster, size: 'w500'),
            title: tf.title,
            width: f.isTv ? 230 : (f.isTablet ? 220 : 170),
            glow: CvColors.gold,
            badge: culte ? '×${tf.times}' : null,
          ), scale: true),
        ),
      ));
    }

    // 7. Genres
    if (d.genres.length >= 2) {
      out.add(_Story(
        tint: CvColors.watched,
        build: (c, a) => _Col(maxWidth: 560, children: [
          _In(a, 0, 0.3, _Kicker(tr('Tes genres'), icon: Icons.category_outlined)),
          const SizedBox(height: CvSpace.s4),
          _In(a, 0.1, 0.5, Text(d.genres.first.$1, textAlign: TextAlign.center, style: CvType.display(f))),
          const SizedBox(height: CvSpace.s2),
          _In(a, 0.25, 0.6, Text(
              d.genresAllTime ? tr('ton genre de toujours') : tr('ton genre {when}', {'when': d.when}),
              textAlign: TextAlign.center,
              style: CvType.titleLg(f).copyWith(color: CvColors.text2))),
          const SizedBox(height: CvSpace.s6),
          _GenreBars(a, d.genres.take(5).toList()),
        ]),
      ));
    }

    // 8. Rythme
    final chrono = d.chronotype;
    if (d.hasHistory && d.history.length >= 3) {
      final peakH = d.peakHour, peakD = d.peakWeekday;
      out.add(_Story(
        tint: CvColors.accent,
        build: (c, a) => _Col(maxWidth: 600, children: [
          _In(a, 0, 0.3, _Kicker(tr('Ton rythme'), icon: Icons.nightlight_round)),
          const SizedBox(height: CvSpace.s4),
          if (chrono != null) ...[
            _In(a, 0.1, 0.5, Text(chrono.$1, textAlign: TextAlign.center, style: CvType.display(f))),
            const SizedBox(height: CvSpace.s2),
            _In(a, 0.25, 0.6, Text(chrono.$2, textAlign: TextAlign.center,
                style: CvType.body(f).copyWith(color: CvColors.text2))),
            const SizedBox(height: CvSpace.s6),
          ],
          _In(a, 0.3, 0.6, BilanWeekBars(values: d.weekdays, animation: a, height: f.isPhone ? 120 : 150)),
          const SizedBox(height: CvSpace.s5),
          Wrap(alignment: WrapAlignment.center, spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
            if (peakD >= 0) _In(a, 0.6, 0.9, _Pill(tr('Ton jour : le {day}', {'day': kCvWeekdays[peakD]}), icon: Icons.event_rounded)),
            if (peakH >= 0) _In(a, 0.68, 0.95, _Pill(tr('Heure de pointe : {h}', {'h': bilanHourLabel(peakH)}), icon: Icons.schedule_rounded)),
          ]),
        ]),
      ));
    } else if (d.bestDay != null) {
      out.add(_Story(
        tint: CvColors.accent,
        build: (c, a) => _Col(children: [
          _In(a, 0, 0.3, _Kicker(tr('Ton rendez-vous'), icon: Icons.event_rounded)),
          const SizedBox(height: CvSpace.s4),
          _In(a, 0.15, 0.55, Text(d.bestDay!, textAlign: TextAlign.center, style: CvType.display(f)), scale: true),
          const SizedBox(height: CvSpace.s3),
          _In(a, 0.35, 0.7, Text(tr('c\'est ce jour-là que tu regardes le plus'), textAlign: TextAlign.center,
              style: CvType.titleLg(f).copyWith(color: CvColors.text2))),
        ]),
      ));
    }

    // 9. Records
    final records = <(IconData, String, String)>[
      if (d.longestStreak >= 2)
        (Icons.local_fire_department_outlined, tr('{n} jours d\'affilée', {'n': d.longestStreak}), tr('ta plus longue série de séances')),
      if (d.busiest != null && d.busiest!.$2 >= 2)
        (Icons.emoji_events_outlined, tr('{date} : {titles}', {'date': cvShortDate(d.busiest!.$1), 'titles': cvPlural(d.busiest!.$2, 'titre')}),
            d.busiest!.$3 >= 60 ? tr('{time} de visionnage ce jour-là', {'time': cvSecondsLabel(d.busiest!.$3)}) : tr('ta journée la plus chargée')),
      if (d.binge != null && d.binge!.$3 >= 3 && d.binge!.$2 != d.topSeries?.title)
        (Icons.bolt_rounded, tr('{n} épisodes de {title}', {'n': d.binge!.$3, 'title': d.binge!.$2}),
            tr('en une seule journée, le {date}', {'date': cvShortDate(d.binge!.$1)})),
      if (d.activeDays >= 2) (Icons.calendar_month_outlined, cvPlural(d.activeDays, 'jour actif', 'jours actifs'), tr('avec au moins une séance')),
      if (d.first != null)
        (Icons.flag_outlined, d.first!.headline,
            tr('ton premier titre {when}, le {date}', {'when': d.when, 'date': cvShortDate(d.first!.when)})),
    ];
    if (records.length >= 2) {
      out.add(_Story(
        tint: CvColors.gold,
        build: (c, a) => _Col(maxWidth: 560, children: [
          _In(a, 0, 0.3, _Kicker(tr('Tes records'), icon: Icons.emoji_events_outlined)),
          const SizedBox(height: CvSpace.s5),
          for (var i = 0; i < records.length && i < 4; i++)
            _In(a, 0.15 + i * 0.13, 0.55 + i * 0.1, _RecordCard(icon: records[i].$1, title: records[i].$2, sub: records[i].$3)),
        ]),
      ));
    }

    // 10. Récap final
    out.add(_Story(
      tint: CvColors.accent,
      mosaic: posters,
      auto: false,
      build: (c, a) => _Col(maxWidth: 520, children: [
        _In(a, 0, 0.35, _Kicker(d.title)),
        const SizedBox(height: CvSpace.s4),
        _In(a, 0.1, 0.55, _SummaryCard(data: d, api: api), scale: true),
        const SizedBox(height: CvSpace.s4),
        _In(a, 0.45, 0.8, Text(_seeYou(d.period), textAlign: TextAlign.center,
            style: CvType.title(f).copyWith(color: CvColors.text2))),
        // Réserve pour les boutons Revoir / Terminer (posés au-dessus).
        SizedBox(height: CvSizes.buttonHeight(f) + CvSpace.s8),
      ]),
    ));
    return out;
  }

  static String _seriesKicker(String p) => switch (p) {
        'year' => tr('Ta série de l\'année'),
        'month' => tr('Ta série du mois'),
        'week' => tr('Ta série de la semaine'),
        _ => tr('Ta série du moment'),
      };

  static String _seeYou(String p) => switch (p) {
        'year' => tr('Rendez-vous l\'an prochain'),
        'month' => tr('Rendez-vous le mois prochain'),
        'week' => tr('Rendez-vous la semaine prochaine'),
        _ => tr('À très vite pour la suite'),
      };
}

// ═══════════════════════════════════════════════════════════════════════════
// PAGE (fond + apparition)
// ═══════════════════════════════════════════════════════════════════════════

/// Une page : fond teinté (lueurs + image du titre assombrie, mosaïque d'affiches), et
/// son propre minuteur d'apparition, relancé à CHAQUE arrivée sur la page.
class _StoryPage extends StatefulWidget {
  const _StoryPage({required this.story, required this.active, required this.api});
  final _Story story;
  final bool active;
  final Api? api;

  @override
  State<_StoryPage> createState() => _StoryPageState();
}

class _StoryPageState extends State<_StoryPage> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: CvMotion.hero * 4);

  @override
  void initState() {
    super.initState();
    if (widget.active) WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void didUpdateWidget(covariant _StoryPage old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _start();
    if (!widget.active && old.active) _c.value = 0;
  }

  void _start() {
    if (!mounted) return;
    if (CvMotion.reduced(context)) {
      _c.value = 1;
    } else {
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final s = widget.story;
    final api = widget.api;
    final tint = s.tint;
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    return Stack(fit: StackFit.expand, children: [
      const ColoredBox(color: CvColors.bg),
      if (s.backdrop.isNotEmpty && api != null)
        RepaintBoundary(
          child: AnimatedScale(
            scale: widget.active && !CvMotion.reduced(context) ? 1.04 : 1.0,
            duration: CvMotion.of(context, CvMotion.kenBurns),
            child: CachedNetworkImage(
              imageUrl: api.imageUrl(s.backdrop, size: 'w1280'),
              fit: BoxFit.cover,
              memCacheWidth: decodeCap(context, size.width, maxCap: 1600),
              fadeOutDuration: Duration.zero,
              errorWidget: (_, __, ___) => const SizedBox.shrink(),
              placeholder: (_, __) => const SizedBox.shrink(),
            ),
          ),
        ),
      if (s.mosaic.isNotEmpty && api != null) _Mosaic(api: api, paths: s.mosaic, active: widget.active),
      // Voile : l'image reste une AMBIANCE (texte lisible partout).
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              CvColors.bg.withValues(alpha: 0.72),
              CvColors.bg.withValues(alpha: 0.80),
              CvColors.bg.withValues(alpha: 0.94),
            ],
          ),
        ),
      ),
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(-0.85, -0.9),
            radius: 1.25,
            colors: [tint.withValues(alpha: 0.34), tint.withValues(alpha: 0)],
          ),
        ),
      ),
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0.95, 1.0),
            radius: 1.1,
            colors: [tint.withValues(alpha: 0.16), tint.withValues(alpha: 0)],
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(
          f.isTv ? CvSpace.tvSafe.left : CvSpace.gutter(f) + CvSpace.s2,
          (f.isTv ? CvSpace.tvSafe.top : pad.top) + CvSpace.s10,
          f.isTv ? CvSpace.tvSafe.right : CvSpace.gutter(f) + CvSpace.s2,
          (f.isTv ? CvSpace.tvSafe.bottom : pad.bottom) + CvSpace.s6,
        ),
        child: Center(child: s.build(context, _c)),
      ),
    ]);
  }
}

/// Mosaïque d'affiches inclinée, qui dérive lentement (fond de l'ouverture et du récap).
class _Mosaic extends StatelessWidget {
  const _Mosaic({required this.api, required this.paths, required this.active});
  final Api api;
  final List<String> paths;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final w = f.isTv ? 120.0 : (f.isTablet ? 110.0 : 84.0);
    final list = <String>[];
    while (list.length < 24 && paths.isNotEmpty) {
      list.addAll(paths);
    }
    final reduced = CvMotion.reduced(context);
    return IgnorePointer(
      child: ClipRect(
        child: RepaintBoundary(
          child: AnimatedSlide(
            offset: active && !reduced ? const Offset(-0.03, -0.02) : Offset.zero,
            duration: CvMotion.of(context, CvMotion.kenBurns),
            child: OverflowBox(
              maxWidth: double.infinity,
              maxHeight: double.infinity,
              child: Transform.rotate(
                angle: -0.16,
                child: SizedBox(
                  width: (w + CvSpace.s2) * 8,
                  child: Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
                    for (final p in list.take(32))
                      ClipRRect(
                        borderRadius: CvRadius.brSm,
                        child: SizedBox(
                          width: w,
                          height: w * 1.5,
                          child: CvNetworkArt(url: api.imageUrl(p, size: 'w185'), title: '', logicalWidth: w, maxCap: 400),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// BRIQUES
// ═══════════════════════════════════════════════════════════════════════════

/// Apparition d'un élément sur l'intervalle [from, to] de l'animation de la page :
/// fondu + montée (et léger zoom si [scale]).
class _In extends StatelessWidget {
  const _In(this.a, this.from, this.to, this.child, {this.scale = false});
  final Animation<double> a;
  final double from, to;
  final Widget child;
  final bool scale;

  @override
  Widget build(BuildContext context) {
    final t = a.drive(CurveTween(curve: Interval(from.clamp(0.0, 1.0), to.clamp(0.0, 1.0), curve: CvMotion.standard)));
    Widget w = SlideTransition(position: t.drive(Tween(begin: const Offset(0, 0.18), end: Offset.zero)), child: child);
    if (scale) w = ScaleTransition(scale: t.drive(Tween(begin: 0.86, end: 1.0)), child: w);
    return FadeTransition(opacity: t, child: w);
  }
}

/// Colonne centrée, largeur bornée, qui défile si l'écran est trop petit.
class _Col extends StatelessWidget {
  const _Col({required this.children, this.maxWidth = 640});
  final List<Widget> children;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: children),
        ),
      );
}

/// Texte + visuel : côte à côte en paysage large (tablette, TV), empilés sinon.
class _Split extends StatelessWidget {
  const _Split({required this.text, this.visual});
  final List<Widget> text;
  final Widget? visual;

  @override
  Widget build(BuildContext context) {
    final v = visual;
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth > c.maxHeight && c.maxWidth >= 720;
      if (v == null) return _Col(children: text);
      if (!wide) {
        return _Col(children: [v, const SizedBox(height: CvSpace.s6), ...text]);
      }
      return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Flexible(child: Center(child: v)),
        const SizedBox(width: CvSpace.s10),
        Flexible(child: _Col(maxWidth: 520, children: text)),
      ]);
    });
  }
}

class _Kicker extends StatelessWidget {
  const _Kicker(this.text, {this.icon});
  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (icon != null) ...[
        Icon(icon, size: CvSizes.iconMd, color: CvColors.gold),
        const SizedBox(width: CvSpace.s2),
      ],
      Flexible(
        child: Text(text.toUpperCase(), textAlign: TextAlign.center,
            style: CvType.overline(f).copyWith(color: CvColors.gold)),
      ),
    ]);
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(f.isTv ? Icons.settings_remote_outlined : Icons.touch_app_outlined, size: CvSizes.iconSm, color: CvColors.text3),
      const SizedBox(width: CvSpace.s2),
      Text(text, style: CvType.caption(f).copyWith(color: CvColors.text3)),
    ]);
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.text, {this.icon});
  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4, vertical: CvSpace.s2),
      decoration: BoxDecoration(
        color: CvColors.glassFill,
        borderRadius: CvRadius.brPill,
        border: Border.all(color: CvColors.stroke2),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[
          Icon(icon, size: CvSizes.iconSm, color: CvColors.gold),
          const SizedBox(width: CvSpace.s2),
        ],
        Flexible(
          child: Text(text, textAlign: TextAlign.center, style: CvType.bodySm(f).copyWith(color: CvColors.text1)),
        ),
      ]),
    );
  }
}

/// Grand nombre qui compte jusqu'à [value] (chiffres tabulaires, ajusté à la largeur).
class _BigCount extends StatelessWidget {
  const _BigCount(this.a, {required this.value, this.decimals = 0, this.suffix = ''});
  final Animation<double> a;
  final double value;
  final int decimals;
  final String suffix;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final t = a.drive(CurveTween(curve: const Interval(0.08, 0.72, curve: Curves.easeOutCubic)));
    return FadeTransition(
      opacity: a.drive(CurveTween(curve: const Interval(0, 0.2))),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: AnimatedBuilder(
          animation: t,
          builder: (_, __) {
            final v = value * t.value;
            final s = decimals > 0
                ? (CvLang.isEn ? v.toStringAsFixed(decimals) : v.toStringAsFixed(decimals).replaceAll('.', ','))
                : v.round().toString();
            return Text('$s$suffix',
                maxLines: 1,
                style: CvType.numeral(f).copyWith(color: CvColors.text1, fontFeatures: CvType.tabular));
          },
        ),
      ),
    );
  }
}

class _UserBadge extends StatelessWidget {
  const _UserBadge({required this.name, required this.avatar});
  final String name, avatar;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final size = f.isTv ? 96.0 : 80.0;
    final initial = name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase();
    Widget fallback() => Container(
          color: CvColors.accentSoft,
          alignment: Alignment.center,
          child: Text(initial, style: CvType.headline(f).copyWith(color: CvColors.accent)),
        );
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: size + 8,
        height: size + 8,
        padding: const EdgeInsets.all(3),
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(colors: [CvColors.accent, CvColors.gold]),
          boxShadow: CvShadows.e2,
        ),
        child: ClipOval(
          child: avatar.isEmpty
              ? fallback()
              : CachedNetworkImage(imageUrl: avatar, fit: BoxFit.cover, memCacheWidth: decodeCap(context, size),
                  errorWidget: (_, __, ___) => fallback()),
        ),
      ),
      if (name.isNotEmpty) ...[
        const SizedBox(height: CvSpace.s3),
        Text(name, style: CvType.title(f)),
      ],
    ]);
  }
}

/// Affiche avec ombre, lueur teintée, légende et badge facultatifs.
class _PosterCard extends StatelessWidget {
  const _PosterCard({required this.url, required this.title, required this.width, this.caption, this.glow, this.badge});
  final String url, title;
  final double width;
  final String? caption;
  final Color? glow;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return SizedBox(
      width: width,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: width,
          height: width * 1.5,
          decoration: BoxDecoration(
            borderRadius: CvRadius.brMd,
            boxShadow: [
              ...CvShadows.e3,
              if (glow != null) BoxShadow(color: glow!.withValues(alpha: 0.35), blurRadius: 48),
            ],
          ),
          child: ClipRRect(
            borderRadius: CvRadius.brMd,
            child: Stack(fit: StackFit.expand, children: [
              CvNetworkArt(url: url, title: title, logicalWidth: width, maxCap: 900),
              if (badge != null)
                Positioned(
                  top: CvSpace.s2,
                  left: CvSpace.s2,
                  child: CvBadge(kind: CvBadgeKind.top, label: badge, onImage: true),
                ),
            ]),
          ),
        ),
        if (caption != null) ...[
          const SizedBox(height: CvSpace.s2),
          Text(caption!, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: CvType.caption(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular)),
        ],
      ]),
    );
  }
}

/// Éventail d'affiches (jusqu'à 5), qui s'ouvre carte après carte.
class _PosterFan extends StatelessWidget {
  const _PosterFan(this.a, this.urls);
  final Animation<double> a;
  final List<String> urls;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final w = f.isTv ? 150.0 : (f.isTablet ? 140.0 : 108.0);
    final n = urls.length;
    final mid = (n - 1) / 2;
    return SizedBox(
      width: w + (n - 1) * w * 0.42 + w * 0.3,
      height: w * 1.5 + w * 0.35,
      child: Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
        for (var i = 0; i < n; i++)
          AnimatedBuilder(
            animation: a,
            builder: (_, child) {
              final t = CvMotion.standard.transform(Interval((0.25 + i * 0.08).clamp(0.0, 1.0), (0.7 + i * 0.06).clamp(0.0, 1.0))
                  .transform(a.value));
              final dx = (i - mid) * w * 0.42 * t;
              final angle = (i - mid) * 0.12 * t;
              final dy = (i - mid).abs() * w * 0.06 * t;
              return Opacity(
                opacity: t.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(dx, dy),
                  child: Transform.rotate(angle: angle, child: child),
                ),
              );
            },
            child: _PosterCard(url: urls[i], title: '', width: w),
          ),
      ]),
    );
  }
}

/// Barres de genres (part de chaque genre, animées).
class _GenreBars extends StatelessWidget {
  const _GenreBars(this.a, this.genres);
  final Animation<double> a;
  final List<(String, int)> genres;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final total = genres.fold<int>(0, (s, g) => s + g.$2);
    final max = genres.isEmpty ? 1 : genres.map((g) => g.$2).reduce(math.max);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < genres.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: CvSpace.s3),
          child: AnimatedBuilder(
            animation: a,
            builder: (_, __) {
              final t = CvMotion.standard.transform(
                  Interval((0.35 + i * 0.07).clamp(0.0, 1.0), (0.8 + i * 0.04).clamp(0.0, 1.0)).transform(a.value));
              return Opacity(
                opacity: t,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(
                      child: Text(genres[i].$1, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w700, color: CvColors.text1)),
                    ),
                    Text(total > 0 ? '${(genres[i].$2 * 100 / total).round()}${CvLang.isEn ? '%' : ' %'}' : '',
                        style: CvType.caption(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular)),
                  ]),
                  const SizedBox(height: CvSpace.s1 + 2),
                  CvMeter(value: max > 0 ? genres[i].$2 / max * t : 0, height: 8,
                      color: i == 0 ? CvColors.gold : CvColors.watched),
                ]),
              );
            },
          ),
        ),
    ]);
  }
}

class _RecordCard extends StatelessWidget {
  const _RecordCard({required this.icon, required this.title, required this.sub});
  final IconData icon;
  final String title, sub;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Container(
      margin: const EdgeInsets.only(bottom: CvSpace.s3),
      padding: EdgeInsets.all(CvSpace.padInner(f)),
      decoration: BoxDecoration(
        color: CvColors.glassFill,
        borderRadius: CvRadius.brLg,
        border: Border.all(color: CvColors.stroke2),
      ),
      child: Row(children: [
        Container(
          width: 44,
          height: 44,
          decoration: const BoxDecoration(color: CvColors.goldSoft, shape: BoxShape.circle),
          child: Icon(icon, color: CvColors.gold, size: CvSizes.iconLg),
        ),
        const SizedBox(width: CvSpace.s4),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
            const SizedBox(height: 2),
            Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text2)),
          ]),
        ),
      ]),
    );
  }
}

/// Carte-souvenir de fin : avatar, chiffres clés, titres phares, genre favori.
class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.data, required this.api});
  final BilanData data;
  final Api? api;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final d = data;
    final stats = <(String, String)>[
      (cvHoursLabel(d.hours), tr('visionnage')),
      ('${d.movies}', d.movies > 1 ? tr('films') : tr('film')),
      ('${d.episodes}', d.episodes > 1 ? tr('épisodes') : tr('épisode')),
      ('${d.seriesCount}', d.seriesCount > 1 ? tr('séries') : tr('série')),
    ];
    final picks = <(String, String)>[
      if (d.topSeries != null && d.topSeries!.poster.isNotEmpty) (d.topSeries!.poster, d.topSeries!.title),
      if (d.topFilm != null && d.topFilm!.poster.isNotEmpty) (d.topFilm!.poster, d.topFilm!.title),
    ];
    return Container(
      padding: EdgeInsets.all(CvSpace.padInner(f) + CvSpace.s1),
      decoration: BoxDecoration(
        gradient: CvGradients.painted,
        borderRadius: CvRadius.brXl,
        border: Border.all(color: CvColors.stroke2),
        boxShadow: CvShadows.e3,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          const Icon(Icons.auto_awesome_rounded, color: CvColors.gold, size: CvSizes.iconLg),
          const SizedBox(width: CvSpace.s2),
          Expanded(
            child: Text(d.userName.isEmpty ? 'CinéVault' : d.userName, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.title(f)),
          ),
          Text(d.label.isEmpty ? '' : d.label, style: CvType.caption(f).copyWith(color: CvColors.text3)),
        ]),
        const SizedBox(height: CvSpace.s4),
        Row(children: [
          for (var i = 0; i < stats.length; i++) ...[
            if (i > 0) const SizedBox(width: CvSpace.s2),
            Expanded(
              child: Column(children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(stats[i].$1, maxLines: 1,
                      style: CvType.headline(f).copyWith(fontFeatures: CvType.tabular)),
                ),
                Text(stats[i].$2, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: CvType.caption(f).copyWith(color: CvColors.text2)),
              ]),
            ),
          ],
        ]),
        if (picks.isNotEmpty && api != null) ...[
          const SizedBox(height: CvSpace.s4),
          const Divider(height: 1, color: CvColors.stroke1),
          const SizedBox(height: CvSpace.s4),
          Row(children: [
            for (var i = 0; i < picks.length; i++) ...[
              if (i > 0) const SizedBox(width: CvSpace.s3),
              ClipRRect(
                borderRadius: CvRadius.brSm,
                child: SizedBox(
                  width: 48,
                  height: 72,
                  child: CvNetworkArt(url: api!.imageUrl(picks[i].$1, size: 'w185'), title: picks[i].$2, logicalWidth: 48),
                ),
              ),
            ],
            const SizedBox(width: CvSpace.s3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (d.topSeries != null)
                  Text(tr('Série : {title}', {'title': d.topSeries!.title}), maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: CvType.bodySm(f).copyWith(color: CvColors.text1)),
                if (d.topFilm != null)
                  Text(tr('Film : {title}', {'title': d.topFilm!.title}), maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: CvType.bodySm(f).copyWith(color: CvColors.text1)),
                if (d.genres.isNotEmpty)
                  Text(tr('Genre : {genre}', {'genre': d.genres.first.$1}), maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
              ]),
            ),
          ]),
        ],
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// GRAPHIQUE PARTAGÉ (story + Mon bilan)
// ═══════════════════════════════════════════════════════════════════════════

/// Heure du jour : « 21 h » (anglais : « 9 PM »).
String bilanHourLabel(int h) =>
    CvLang.isEn ? '${h % 12 == 0 ? 12 : h % 12} ${h < 12 ? 'AM' : 'PM'}' : '$h h';

/// Visionnages par jour de la semaine (L M M J V S D) : barres qui montent, jour de pointe
/// en or. [animation] null = statique.
class BilanWeekBars extends StatelessWidget {
  const BilanWeekBars({super.key, required this.values, this.animation, this.height = 140});

  final List<int> values;
  final Animation<double>? animation;
  final double height;

  static const List<String> _labels = ['L', 'M', 'M', 'J', 'V', 'S', 'D'];
  static const List<String> _labelsEn = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final max = values.isEmpty ? 0 : values.reduce(math.max);
    var peak = -1;
    for (var i = 0; i < values.length; i++) {
      if (values[i] == max && max > 0) peak = i;
    }
    // Place des barres = hauteur − (chiffre + jour) aux VRAIES hauteurs de ligne (TV comprise).
    final line = cvLineHeight(context, CvType.caption(f));
    final room = math.max(8.0, height - 2 * line - CvSpace.s1 - CvSpace.s2 - 2);
    Widget bars(double t) => Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (var i = 0; i < 7 && i < values.length; i++)
            Expanded(
              child: Semantics(
                label: tr('{day} : {n}', {'day': kCvWeekdays[i], 'n': values[i]}),
                excludeSemantics: true,
                child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                  Text(values[i] > 0 ? '${values[i]}' : '',
                      style: CvType.caption(f).copyWith(
                          color: i == peak ? CvColors.gold : CvColors.text3, fontFeatures: CvType.tabular)),
                  const SizedBox(height: CvSpace.s1),
                  Container(
                    height: math.max(4.0, room * (max > 0 ? values[i] / max : 0) * t),
                    margin: const EdgeInsets.symmetric(horizontal: CvSpace.s1 + 2),
                    decoration: BoxDecoration(
                      color: i == peak ? CvColors.gold : CvColors.accent.withValues(alpha: 0.55),
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(CvRadius.xs)),
                    ),
                  ),
                  const SizedBox(height: CvSpace.s2),
                  Text(CvLang.isEn ? _labelsEn[i] : _labels[i],
                      style: CvType.caption(f).copyWith(
                          color: i == peak ? CvColors.text1 : CvColors.text2, fontWeight: FontWeight.w700)),
                ]),
              ),
            ),
        ]);
    final a = animation;
    return SizedBox(
      height: height,
      child: a == null
          ? bars(1)
          : AnimatedBuilder(
              animation: a,
              builder: (_, __) => bars(CvMotion.standard.transform(const Interval(0.3, 0.8).transform(a.value))),
            ),
    );
  }
}
