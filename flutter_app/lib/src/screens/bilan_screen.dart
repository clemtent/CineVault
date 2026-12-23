import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../bilan_data.dart';
import '../design/cv_cards.dart' show CvNetworkArt, cvLineHeight;
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../profile_data.dart';
import '../widgets.dart' show CvFocusable;
import 'profile_sections.dart' show ProfileGenres, WatchedPosterTile, openProfileTitle;
import 'wrapped_screen.dart';

/// MON BILAN — période en sélection unique (4 jours · Semaine · Mois · Année ; D-pad : le
/// focus part de la période active), puis :
///  • grande carte « Ton année 2026 » sur le fond du titre phare : heures qui comptent,
///    films · épisodes · séries, et « Voir ma story » (bilan animé plein écran) ;
///  • tuiles : films, épisodes, séries, moyenne par jour, jours actifs, série de jours ;
///  • tes séries (affiches + épisodes vus), tes films (dédoublonnés, « ×N » s'ils ont été
///    revus) — chacun ouvre sa fiche ;
///  • ton rythme : profil horaire (« Oiseau de nuit »…), jours de la semaine, heures ;
///  • tes records : marathon, journée la plus chargée, premier titre de la période ;
///  • tes genres (de la période, sinon de toujours).
/// Données : `/api/me/recap/<période>` + historique daté (contrat H1) — bilan_data.dart.
class BilanScreen extends StatefulWidget {
  const BilanScreen({super.key, this.initialPeriod = 'year', this.data});

  final String initialPeriod;
  /// Bilan déjà calculé pour [initialPeriod] (aperçu) : affiché sans rechargement.
  final BilanData? data;

  @override
  State<BilanScreen> createState() => _BilanScreenState();
}

class _BilanScreenState extends State<BilanScreen> {
  late String _period = kBilanPeriods.containsKey(widget.initialPeriod) ? widget.initialPeriod : 'year';
  final Map<String, BilanData> _cache = {};
  bool _loading = true;
  // Jeton : seule la DERNIÈRE demande s'affiche (changer vite de période laissait une
  // réponse lente d'« Année » écraser celle de « Semaine »).
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    final pre = widget.data;
    if (pre != null && pre.period == _period) {
      _cache[_period] = pre;
      _loading = false;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    final app = context.read<AppState>();
    final api = app.api;
    if (api == null) return;
    final seq = ++_seq;
    final period = _period;
    setState(() => _loading = true);
    final d = await BilanRepo.load(api, period, movies: app.movies, series: app.series);
    if (!mounted || seq != _seq) return;
    setState(() {
      if (d != null) _cache[period] = d;
      _loading = false;
    });
  }

  void _setPeriod(String p) {
    if (p == _period) return;
    setState(() => _period = p);
    _load();
  }

  // La story reprend le bilan déjà calculé : elle démarre tout de suite.
  void _openStory() => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => WrappedScreen(period: _period, data: _cache[_period])));

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final d = _cache[_period];
    return CvPage(
      title: tr('Mon bilan'),
      maxWidth: 1000,
      onRefresh: _load,
      children: [
        CvSegmented<String>(
          segments: [for (final e in kBilanPeriods.entries) CvSegment(e.key, e.value)],
          selected: _period,
          autofocusSelected: f.isTv,
          onChanged: _setPeriod,
        ),
        const SizedBox(height: CvSpace.s5),
        if (d == null && _loading)
          ..._skeleton(f)
        else if (d == null)
          CvError(message: tr('Ton bilan ne peut pas être calculé pour le moment.'), onRetry: _load)
        else if (!d.hasData)
          CvEmpty(
            icon: Icons.insights_outlined,
            title: tr('Pas encore assez d\'activité'),
            message: tr('Regarde quelques films ou épisodes {when} pour voir ton bilan.', {'when': bilanWhen(_period)}),
            actionLabel: _period == 'year' ? null : tr('Voir l\'année'),
            onAction: _period == 'year' ? null : () => _setPeriod('year'),
          )
        else
          ..._content(d, f),
      ],
    );
  }

  List<Widget> _skeleton(CvFormat f) => [
        CvSkeleton(height: f.isPhone ? 260 : 300, radius: CvRadius.xl),
        SizedBox(height: CvSpace.cardGap(f)),
        Row(children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) SizedBox(width: CvSpace.cardGap(f)),
            const Expanded(child: CvSkeleton(height: 88, radius: CvRadius.lg)),
          ],
        ]),
      ];

  List<Widget> _content(BilanData d, CvFormat f) {
    final api = context.read<AppState>().api;
    final tiles = <Widget>[
      CvStatTile(value: '${d.movies}', label: trn(d.movies, 'Film vu', 'Films vus'), icon: Icons.movie_outlined),
      CvStatTile(value: '${d.episodes}', label: trn(d.episodes, 'Épisode', 'Épisodes'), icon: Icons.video_library_outlined),
      CvStatTile(value: '${d.seriesCount}', label: trn(d.seriesCount, 'Série', 'Séries'), icon: Icons.live_tv_outlined),
      CvStatTile(
          value: CvLang.isEn
              ? d.avgPerDay.toStringAsFixed(1).replaceAll('.0', '')
              : d.avgPerDay.toStringAsFixed(1).replaceAll('.', CvLang.isEn ? '.' : ',').replaceAll(RegExp(r'[.,]0$'), ''),
          label: tr('Titres par jour'), icon: Icons.today_outlined),
      if (d.hasHistory) CvStatTile(value: '${d.activeDays}', label: tr('Jours actifs'), icon: Icons.calendar_month_outlined),
      if (d.longestStreak >= 2)
        CvStatTile(value: tr('{n} j', {'n': d.longestStreak}), label: tr('D\'affilée'), icon: Icons.local_fire_department_outlined),
    ];
    final cols = f.isPhone ? 2 : 3;
    final films = [
      for (final m in d.films)
        WatchedTitle(tmdbId: m.tmdbId, title: m.title, year: m.year, posterPath: m.poster, backdropPath: m.backdrop,
            times: m.times, lastWatchedAt: m.lastAt),
    ];
    final records = _records(d);
    final chrono = d.chronotype;
    return [
      _BilanHero(data: d, api: api, onStory: _openStory),
      SizedBox(height: CvSpace.cardGap(f) + CvSpace.s1),
      LayoutBuilder(builder: (context, c) {
        final gap = CvSpace.cardGap(f);
        final w = (c.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(spacing: gap, runSpacing: gap, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
      }),
      if (d.series.isNotEmpty && api != null) ...[
        CvSectionTitle(tr('Tes séries'), subtitle: tr('Les plus regardées {when}', {'when': d.when})),
        _Rail(
          count: d.series.length,
          width: f.isTv ? 150.0 : 112.0,
          builder: (i, w) => _SeriesPoster(series: d.series[i], api: api, width: w),
          extent: (w) => w * 1.5 + CvSpace.s2 + 2 * cvLineHeight(context, CvType.caption(f)),
        ),
      ],
      if (films.isNotEmpty) ...[
        CvSectionTitle(tr('Tes films'),
            subtitle: d.rewatched > 0
                ? tr('Dont {n} · ×N = nombre de visionnages', {'n': cvPlural(d.rewatched, 'revu', 'revus')})
                : null),
        _Rail(
          count: films.length,
          width: f.isTv ? 150.0 : 112.0,
          builder: (i, w) => WatchedPosterTile(movie: films[i], width: w),
          extent: (w) => WatchedPosterTile.extent(context, w),
        ),
      ],
      if (d.hasHistory && d.history.length >= 3) ...[
        CvSectionTitle(tr('Ton rythme')),
        CvGroupCard(
          margin: EdgeInsets.zero,
          padding: EdgeInsets.all(CvSpace.padInner(f)),
          children: [
            if (chrono != null) ...[
              Text(chrono.$1, style: CvType.titleLg(f)),
              const SizedBox(height: 2),
              Text(chrono.$2, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
              const SizedBox(height: CvSpace.s5),
            ],
            BilanWeekBars(values: d.weekdays, height: f.isTv ? 150 : 130),
            const SizedBox(height: CvSpace.s5),
            _HourStrip(values: d.hoursOfDay),
          ],
        ),
      ],
      if (records.isNotEmpty) ...[
        CvSectionTitle(tr('Tes records')),
        CvGroupCard(margin: EdgeInsets.zero, children: [
          for (final r in records) CvSettingTile(icon: r.$1, title: r.$2, subtitle: r.$3),
        ]),
      ],
      if (d.genres.isNotEmpty) ...[
        CvSectionTitle(tr('Tes genres'),
            subtitle: d.genresAllTime ? tr('Sur l\'ensemble de tes visionnages') : tr('Films {when}', {'when': d.when})),
        ProfileGenres(genres: d.genres),
      ],
    ];
  }

  List<(IconData, String, String)> _records(BilanData d) => [
        if (d.binge != null && d.binge!.$3 >= 2)
          (Icons.bolt_rounded, tr('Marathon : {n} épisodes de {title}', {'n': d.binge!.$3, 'title': d.binge!.$2}),
              tr('Le {date}', {'date': cvShortDate(d.binge!.$1)})),
        if (d.busiest != null && d.busiest!.$2 >= 2)
          (Icons.emoji_events_outlined, tr('Journée record : {titles}', {'titles': cvPlural(d.busiest!.$2, 'titre')}),
              [
                tr('Le {date}', {'date': cvShortDate(d.busiest!.$1)}),
                if (d.busiest!.$3 >= 60) tr('{time} de visionnage', {'time': cvSecondsLabel(d.busiest!.$3)}),
              ].join(' · ')),
        if (d.longestStreak >= 2)
          (Icons.local_fire_department_outlined, tr('{n} jours d\'affilée', {'n': d.longestStreak}),
              tr('Ta plus longue série de séances')),
        if (d.first != null)
          (Icons.flag_outlined, tr('Premier titre : {title}', {'title': d.first!.headline}),
              tr('Le {date} à {time}', {'date': cvShortDate(d.first!.when), 'time': cvClock(d.first!.when)})),
      ];
}

// ═══════════════════════════════════════════════════════════════════════════
// BRIQUES
// ═══════════════════════════════════════════════════════════════════════════

/// Grande carte de la période : fond du titre phare, heures qui comptent, « Voir ma story ».
class _BilanHero extends StatelessWidget {
  const _BilanHero({required this.data, required this.api, required this.onStory});
  final BilanData data;
  final Api? api;
  final VoidCallback onStory;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final d = data;
    final bg = d.topSeries?.backdrop.isNotEmpty == true ? d.topSeries!.backdrop : (d.topFilm?.backdrop ?? '');
    final summary = [
      cvPlural(d.movies, 'film'),
      cvPlural(d.episodes, 'épisode'),
      cvPlural(d.seriesCount, 'série'),
    ].join(' · ');
    final value = d.hours >= 1 ? d.hours : d.minutes.toDouble();
    final decimals = d.hours >= 1 && d.hours < 10 ? 1 : 0;
    final unit = d.hours >= 1 ? ' h' : ' min';
    return ClipRRect(
      borderRadius: CvRadius.brXl,
      child: Container(
        constraints: BoxConstraints(minHeight: f.isPhone ? 260 : 300),
        decoration: BoxDecoration(
          color: CvColors.surface1,
          borderRadius: CvRadius.brXl,
          border: Border.all(color: CvColors.stroke1),
        ),
        child: Stack(children: [
          if (bg.isNotEmpty && api != null)
            Positioned.fill(
              child: CachedNetworkImage(
                imageUrl: api!.imageUrl(bg, size: 'w1280'),
                fit: BoxFit.cover,
                alignment: const Alignment(0.4, -0.2),
                fadeOutDuration: Duration.zero,
                placeholder: (_, __) => const SizedBox.shrink(),
                errorWidget: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          const Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroLeft))),
          const Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroBottom))),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.9, -0.9),
                  radius: 1.2,
                  colors: [CvColors.gold.withValues(alpha: 0.18), CvColors.gold.withValues(alpha: 0)],
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.all(CvSpace.padInner(f) + CvSpace.s2),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(d.title.toUpperCase(), style: CvType.overline(f).copyWith(color: CvColors.gold)),
              const SizedBox(height: CvSpace.s3),
              SizedBox(
                height: f.isPhone ? 80 : 104,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: TweenAnimationBuilder<double>(
                    key: ValueKey<String>('${d.period}:$value'),
                    tween: Tween(begin: CvMotion.reduced(context) ? value : 0, end: value),
                    duration: CvMotion.of(context, CvMotion.hero * 2),
                    curve: CvMotion.standard,
                    builder: (_, v, __) => Text(
                      '${decimals > 0 ? (CvLang.isEn ? v.toStringAsFixed(1) : v.toStringAsFixed(1).replaceAll('.', ',')) : v.round()}$unit',
                      style: CvType.numeral(f).copyWith(color: CvColors.text1, fontFeatures: CvType.tabular),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: CvSpace.s2),
              Text(tr('de visionnage {when}', {'when': d.when}), style: CvType.titleLg(f)),
              const SizedBox(height: CvSpace.s1),
              Text(summary, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
              if (d.topSeries != null || d.topFilm != null) ...[
                const SizedBox(height: CvSpace.s1),
                Text(
                  [
                    if (d.topSeries != null) tr('Série phare : {title}', {'title': d.topSeries!.title}),
                    if (d.topFilm != null && d.topFilm!.times > 1) tr('Film culte : {title}', {'title': d.topFilm!.title}),
                  ].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(color: CvColors.text2),
                ),
              ],
              const SizedBox(height: CvSpace.s5),
              CvButton.play(label: tr('Voir ma story'), icon: Icons.auto_awesome_rounded, onPressed: onStory),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Piste horizontale simple (dans la largeur de lecture de la page), focalisable.
class _Rail extends StatelessWidget {
  const _Rail({required this.count, required this.width, required this.builder, required this.extent});
  final int count;
  final double width;
  final Widget Function(int i, double w) builder;
  final double Function(double w) extent;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return SizedBox(
      height: extent(width) + 2 * CvSpace.trackPadY(f),
      child: FocusTraversalGroup(
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: EdgeInsets.symmetric(vertical: CvSpace.trackPadY(f)),
          itemCount: count,
          separatorBuilder: (_, __) => SizedBox(width: CvSpace.cardGap(f)),
          itemBuilder: (_, i) => Align(alignment: Alignment.topLeft, child: builder(i, width)),
        ),
      ),
    );
  }
}

/// Affiche d'une série de la période : « 12 épisodes ».
class _SeriesPoster extends StatelessWidget {
  const _SeriesPoster({required this.series, required this.api, required this.width});
  final BilanSeries series;
  final Api api;
  final double width;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final s = series;
    final r = CvRadius.card(f);
    return SizedBox(
      width: width,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          width: width,
          height: width * 1.5,
          child: CvFocusable(
            radius: r,
            semanticLabel: '${s.title}, ${cvPlural(s.count, 'épisode')}',
            onTap: () => openProfileTitle(context, series: true, tmdbId: s.tmdbId, showKey: s.showKey, title: s.title),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(r),
              child: CvNetworkArt(
                url: s.poster.isEmpty ? '' : api.imageUrl(s.poster, size: 'w342'),
                title: s.title,
                logicalWidth: width,
              ),
            ),
          ),
        ),
        const SizedBox(height: CvSpace.s2),
        Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: CvType.caption(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text1)),
        Text(cvPlural(s.count, tr('épisode')), maxLines: 1,
            style: CvType.caption(f).copyWith(color: CvColors.text3, fontFeatures: CvType.tabular)),
      ]),
    );
  }
}

/// 24 barres (une par heure) : quand tu lances tes séances ; heure de pointe en or.
class _HourStrip extends StatelessWidget {
  const _HourStrip({required this.values});
  final List<int> values;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    var max = 0, peak = -1;
    for (var h = 0; h < values.length; h++) {
      if (values[h] > max) {
        max = values[h];
        peak = h;
      }
    }
    const barH = 44.0;
    return Semantics(
      label: peak >= 0
          ? tr('Heure de pointe : {h}', {'h': CvLang.isEn ? bilanHourLabel(peak) : '$peak heures'})
          : tr('Heures de visionnage'),
      excludeSemantics: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Text(tr('Heures'), style: CvType.caption(f).copyWith(color: CvColors.text2)),
          const Spacer(),
          if (peak >= 0)
            Text(tr('Pointe à {h}', {'h': bilanHourLabel(peak)}),
                style: CvType.caption(f).copyWith(color: CvColors.gold, fontFeatures: CvType.tabular)),
        ]),
        const SizedBox(height: CvSpace.s2),
        SizedBox(
          height: barH,
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (var h = 0; h < 24 && h < values.length; h++)
              Expanded(
                child: Container(
                  height: max > 0 ? (barH * values[h] / max).clamp(2.0, barH).toDouble() : 2.0,
                  margin: const EdgeInsets.symmetric(horizontal: 1),
                  decoration: BoxDecoration(
                    color: h == peak ? CvColors.gold : CvColors.accent.withValues(alpha: values[h] > 0 ? 0.6 : 0.18),
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(2)),
                  ),
                ),
              ),
          ]),
        ),
        const SizedBox(height: CvSpace.s1),
        // Repères aux VRAIS quarts de la journée (0 h, 6 h, 12 h, 18 h, 24 h).
        SizedBox(
          height: cvLineHeight(context, CvType.caption(f)),
          child: Stack(children: [
            for (var q = 0; q <= 4; q++)
              Align(
                alignment: Alignment(-1 + q / 2, 0),
                child: Text(CvLang.isEn ? const ['12 AM', '6 AM', '12 PM', '6 PM', '12 AM'][q] : '${q * 6} h',
                    style: CvType.caption(f).copyWith(color: CvColors.text3, fontFeatures: CvType.tabular)),
              ),
          ]),
        ),
      ]),
    );
  }
}
