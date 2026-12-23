// CinéVault · bilan_data.dart — données des BILANS (Mon bilan + story « Wrapped »).
//
// Source principale : /api/me/recap/<period> (heures réellement regardées, films,
// épisodes, séries, jour préféré, séries du podium). Enrichi, quand le serveur expose
// l'historique daté (contrat H1), par les VISIONNAGES de la période : films revus, jours
// actifs, plus longue série de jours, marathon d'une série, heure de pointe, genres de la
// période (via le catalogue). Sans historique, le bilan reste complet sur les chiffres du
// récap. Les « Marqué vu » posés à la main n'entrent pas dans un bilan (pas de visionnage).

import 'api.dart';
import 'i18n.dart';
import 'models.dart';
import 'profile_data.dart';

/// Périodes du bilan (identifiants serveur → libellé court, dans la langue active).
Map<String, String> get kBilanPeriods => <String, String>{
  'last4': tr('4 jours'),
  'week': tr('Semaine'),
  'month': tr('Mois'),
  'year': tr('Année'),
};

/// Début de la période (unix s) — même règle que le serveur (get_recap).
int bilanSince(String period, DateTime now) {
  final DateTime d;
  switch (period) {
    case 'last4':
      d = now.subtract(const Duration(days: 4));
    case 'week':
      d = now.subtract(const Duration(days: 7));
    case 'month':
      d = DateTime(now.year, now.month);
    default:
      d = DateTime(now.year);
  }
  return d.millisecondsSinceEpoch ~/ 1000;
}

/// « Ton année 2026 », « Ton mois de septembre », « Ta semaine », « Tes 4 derniers jours ».
String bilanTitle(String period, DateTime now) => switch (period) {
      'last4' => tr('Tes 4 derniers jours'),
      'week' => tr('Ta semaine'),
      'month' => tr('Ton mois de {month}', {'month': cvMonthName(now.month)}),
      _ => tr('Ton année {year}', {'year': now.year}),
    };

/// Complément « cette année / ce mois-ci / cette semaine / ces 4 jours ».
String bilanWhen(String period) => switch (period) {
      'last4' => tr('ces 4 derniers jours'),
      'week' => tr('cette semaine'),
      'month' => tr('ce mois-ci'),
      _ => tr('cette année'),
    };

int _int(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
double _dbl(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
String _str(dynamic v) => (v == null || '$v' == 'null') ? '' : '$v';

/// Une série de la période : épisodes vus, affiche, fond.
class BilanSeries {
  const BilanSeries(this.title, this.count, this.poster, this.backdrop, {this.tmdbId = 0, this.showKey = ''});
  final String title;
  final int count;
  final String poster, backdrop;
  final int tmdbId;
  final String showKey;
}

/// Un film de la période : vu `times` fois.
class BilanFilm {
  const BilanFilm(this.title, this.year, this.times, this.poster, this.backdrop, this.tmdbId, this.lastAt);
  final String title;
  final int year, times;
  final String poster, backdrop;
  final int tmdbId, lastAt;
}

/// Bilan calculé d'une période.
class BilanData {
  BilanData({
    required this.period,
    required this.now,
    required this.label,
    required this.hours,
    required this.minutes,
    required this.movies,
    required this.episodes,
    required this.seriesCount,
    required this.items,
    required this.avgPerDay,
    required this.bestDay,
    required this.userName,
    required this.userAvatar,
    required this.series,
    required this.films,
    required this.history,
    required this.weekdays,
    required this.hoursOfDay,
    required this.activeDays,
    required this.longestStreak,
    required this.binge,
    required this.busiest,
    required this.first,
    required this.genres,
    required this.genresAllTime,
    required this.hasData,
  });

  final String period;
  final DateTime now;
  /// Libellé serveur (« 2026 », « Septembre 2026 », « Cette semaine »…).
  final String label;
  final double hours;
  final int minutes;
  final int movies, episodes, seriesCount, items;
  final double avgPerDay;
  /// « Samedi » (null si inconnu).
  final String? bestDay;
  final String userName, userAvatar;
  final List<BilanSeries> series;
  final List<BilanFilm> films;
  /// Visionnages datés de la période (vide = serveur sans historique H1).
  final List<HistoryEntry> history;
  /// Visionnages par jour de la semaine (lundi → dimanche).
  final List<int> weekdays;
  /// Visionnages par heure (0 → 23).
  final List<int> hoursOfDay;
  final int activeDays;
  final int longestStreak;
  /// Marathon : (jour, série, épisodes ce jour-là).
  final (DateTime, String, int)? binge;
  /// Jour le plus chargé : (jour, titres, secondes).
  final (DateTime, int, int)? busiest;
  /// Premier titre de la période.
  final HistoryEntry? first;
  final List<(String, int)> genres;
  /// Genres de toujours (la période n'a pas assez de films pour les siens).
  final bool genresAllTime;
  final bool hasData;

  bool get hasHistory => history.isNotEmpty;
  String get title => bilanTitle(period, now);
  String get when => bilanWhen(period);
  BilanFilm? get topFilm => films.isEmpty ? null : films.first;
  BilanSeries? get topSeries => series.isEmpty ? null : series.first;
  int get rewatched => films.where((f) => f.times > 1).length;

  /// Heure de pointe (0-23), -1 si inconnue.
  int get peakHour {
    var best = -1, n = 0;
    for (var h = 0; h < 24; h++) {
      if (hoursOfDay[h] > n) {
        n = hoursOfDay[h];
        best = h;
      }
    }
    return best;
  }

  /// Jour de pointe (0 = lundi), -1 si inconnu.
  int get peakWeekday {
    var best = -1, n = 0;
    for (var d = 0; d < 7; d++) {
      if (weekdays[d] > n) {
        n = weekdays[d];
        best = d;
      }
    }
    return best;
  }

  /// Profil horaire : (titre, phrase) — « Oiseau de nuit », « Cinéphile du soir »…
  (String, String)? get chronotype {
    final total = hoursOfDay.fold<int>(0, (s, v) => s + v);
    if (total < 3) return null;
    int sum(int from, int to) {
      var s = 0;
      for (var h = from; h != to; h = (h + 1) % 24) {
        s += hoursOfDay[h];
      }
      return s;
    }
    final night = sum(22, 5), morning = sum(5, 12), afternoon = sum(12, 18), evening = sum(18, 22);
    int pct(int v) => (v * 100 / total).round();
    final best = [night, morning, afternoon, evening].reduce((a, b) => a > b ? a : b);
    if (best == night) {
      return (tr('Oiseau de nuit'), tr('{p} % de tes séances commencent après 22 h', {'p': pct(night)}));
    }
    if (best == evening) {
      return (tr('Cinéphile du soir'), tr('{p} % de tes séances entre 18 h et 22 h', {'p': pct(evening)}));
    }
    if (best == afternoon) {
      return (tr('Adepte de l\'après-midi'), tr('{p} % de tes séances entre midi et 18 h', {'p': pct(afternoon)}));
    }
    return (tr('Lève-tôt'), tr('{p} % de tes séances avant midi', {'p': pct(morning)}));
  }

  /// Équivalences amusantes du temps passé.
  List<String> get hourFacts {
    final out = <String>[];
    if (hours >= 24) {
      final days = (hours / 24).toStringAsFixed(1);
      out.add(tr('Soit {d} jours complets devant l\'écran',
          {'d': CvLang.isEn ? days : days.replaceAll('.', ',')}));
    } else if (minutes > 0) {
      out.add(tr('Soit {n} minutes devant l\'écran', {'n': minutes}));
    }
    if (hours >= 4) out.add(tr('L\'équivalent de {n} films de 2 h', {'n': (hours / 2).round()}));
    if (activeDays > 0) out.add(tr('Réparties sur {days} de visionnage', {'days': cvPlural(activeDays, 'jour')}));
    return out;
  }

  /// Calcule le bilan à partir du récap serveur, de l'historique de la période et du catalogue.
  factory BilanData.compute({
    required String period,
    required DateTime now,
    required Map<String, dynamic> recap,
    required List<HistoryEntry> history,
    required List<dynamic> allTimeGenres,
    List<Movie> catalog = const [],
    List<Series> catalogSeries = const [],
  }) {
    final plays = history.where((h) => !h.manual).toList()..sort((a, b) => a.watchedAt.compareTo(b.watchedAt));
    final user = recap['user'] is Map ? Map<String, dynamic>.from(recap['user'] as Map) : const <String, dynamic>{};
    final name = _str(user['display_name']).isNotEmpty ? _str(user['display_name']) : _str(user['username']);

    // ── Séries : historique (plus riche) sinon podium du récap ──
    final seriesByName = <String, Series>{for (final s in catalogSeries) s.name.toLowerCase().trim(): s};
    String seriesBackdrop(String title, String fromHistory) {
      if (fromHistory.isNotEmpty) return fromHistory;
      return seriesByName[title.toLowerCase().trim()]?.backdropPath ?? '';
    }
    final series = <BilanSeries>[];
    final eps = plays.where((h) => h.isEpisode && h.headline.isNotEmpty).toList();
    if (eps.isNotEmpty) {
      final counts = <String, int>{};
      final any = <String, HistoryEntry>{};
      for (final e in eps) {
        counts[e.headline] = (counts[e.headline] ?? 0) + 1;
        final prev = any[e.headline];
        if (prev == null || (prev.backdropPath.isEmpty && e.backdropPath.isNotEmpty)) any[e.headline] = e;
      }
      final names = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
      for (final n in names.take(6)) {
        final e = any[n]!;
        final cat = seriesByName[n.toLowerCase().trim()];
        series.add(BilanSeries(n, counts[n]!, e.posterPath.isNotEmpty ? e.posterPath : (cat?.posterPath ?? ''),
            seriesBackdrop(n, e.backdropPath), tmdbId: e.tmdbId, showKey: e.showKey));
      }
    } else {
      for (final raw in (recap['top_series'] as List? ?? const []).whereType<Map>()) {
        final t = _str(raw['title']);
        if (t.isEmpty) continue;
        final cat = seriesByName[t.toLowerCase().trim()];
        series.add(BilanSeries(t, _int(raw['count']), _str(raw['poster']).isNotEmpty ? _str(raw['poster']) : (cat?.posterPath ?? ''),
            seriesBackdrop(t, ''), tmdbId: cat?.tmdbId ?? 0, showKey: cat?.showKey ?? ''));
      }
    }

    // ── Films : dédoublonnés, les plus revus d'abord ──
    final byId = <int, Movie>{for (final m in catalog) if (m.tmdbId > 0) m.tmdbId: m};
    final films = <BilanFilm>[];
    final movieRows = plays.where((h) => !h.isEpisode).toList();
    if (movieRows.isNotEmpty) {
      final groups = <String, List<HistoryEntry>>{};
      for (final h in movieRows) {
        (groups[h.titleKey] ??= <HistoryEntry>[]).add(h);
      }
      for (final g in groups.values) {
        final last = g.last;
        final cat = last.tmdbId > 0 ? byId[last.tmdbId] : null;
        films.add(BilanFilm(
          last.title,
          last.year,
          g.length,
          last.posterPath.isNotEmpty ? last.posterPath : (cat?.posterPath ?? ''),
          last.backdropPath.isNotEmpty ? last.backdropPath : (cat?.backdropPath ?? ''),
          last.tmdbId,
          last.watchedAt,
        ));
      }
      films.sort((a, b) => b.times != a.times ? b.times.compareTo(a.times) : b.lastAt.compareTo(a.lastAt));
    } else {
      final seen = <String>{};
      for (final raw in (recap['top_movies'] as List? ?? const []).whereType<Map>()) {
        final t = _str(raw['title']);
        final id = _int(raw['tmdb_id']);
        if (t.isEmpty || !seen.add(id > 0 ? '$id' : t.toLowerCase())) continue;
        final cat = id > 0 ? byId[id] : null;
        films.add(BilanFilm(t, _int(raw['year']), 1, _str(raw['poster_path']).isNotEmpty ? _str(raw['poster_path']) : (cat?.posterPath ?? ''),
            cat?.backdropPath ?? '', id, _int(raw['watched_at'])));
      }
    }

    // ── Rythme : jours de la semaine, heures, jours actifs, séries de jours ──
    final weekdays = List<int>.filled(7, 0);
    final hoursOfDay = List<int>.filled(24, 0);
    final days = <DateTime, List<HistoryEntry>>{};
    for (final h in plays) {
      final w = h.when;
      weekdays[w.weekday - 1]++;
      hoursOfDay[w.hour]++;
      (days[cvDayOf(w)] ??= <HistoryEntry>[]).add(h);
    }
    final dayList = days.keys.toList()..sort();
    var longest = 0, run = 0;
    DateTime? prev;
    for (final d in dayList) {
      run = (prev != null && d.difference(prev).inHours <= 26 && d.difference(prev).inHours >= 22) ? run + 1 : 1;
      if (run > longest) longest = run;
      prev = d;
    }
    (DateTime, String, int)? binge;
    (DateTime, int, int)? busiest;
    days.forEach((d, list) {
      final per = <String, int>{};
      var secs = 0;
      for (final h in list) {
        secs += h.duration;
        if (h.isEpisode) per[h.headline] = (per[h.headline] ?? 0) + 1;
      }
      per.forEach((s, n) {
        if (n >= 2 && (binge == null || n > binge!.$3)) binge = (d, s, n);
      });
      if (busiest == null || list.length > busiest!.$2 || (list.length == busiest!.$2 && secs > busiest!.$3)) {
        busiest = (d, list.length, secs);
      }
    });

    // ── Genres de la période (films du catalogue), sinon genres de toujours ──
    final gc = <String, int>{};
    var filmsWithGenres = 0;
    for (final h in movieRows) {
      final m = h.tmdbId > 0 ? byId[h.tmdbId] : null;
      if (m == null || m.genres.isEmpty) continue;
      filmsWithGenres++;
      for (final g in m.genres) {
        gc[g] = (gc[g] ?? 0) + 1;
      }
    }
    final List<(String, int)> genres;
    final bool allTime;
    if (filmsWithGenres >= 3) {
      final names = gc.keys.toList()..sort((a, b) => gc[b]!.compareTo(gc[a]!));
      genres = [for (final n in names.take(6)) (n, gc[n]!)];
      allTime = false;
    } else {
      genres = [
        for (final g in allTimeGenres.whereType<Map>())
          if (_str(g['name']).isNotEmpty) (_str(g['name']), _int(g['count'])),
      ].take(6).toList();
      allTime = true;
    }

    return BilanData(
      period: period,
      now: now,
      label: _str(recap['label']),
      hours: _dbl(recap['total_hours']),
      minutes: _int(recap['total_minutes']),
      movies: _int(recap['movies_count']),
      episodes: _int(recap['episodes_count']),
      seriesCount: _int(recap['series_count']),
      items: _int(recap['items_count']),
      avgPerDay: _dbl(recap['avg_per_day']),
      bestDay: _str(recap['best_day']).isEmpty ? null : _str(recap['best_day']),
      userName: name,
      userAvatar: _str(user['avatar_url']),
      series: series,
      films: films,
      history: plays,
      weekdays: weekdays,
      hoursOfDay: hoursOfDay,
      activeDays: days.length,
      longestStreak: longest,
      binge: binge,
      busiest: busiest,
      first: plays.isEmpty ? null : plays.first,
      genres: genres,
      genresAllTime: allTime,
      hasData: recap['has_data'] == true,
    );
  }
}

abstract final class BilanRepo {
  /// Bilan d'une période. null = le récap ne répond pas (réseau KO).
  static Future<BilanData?> load(Api api, String period,
      {List<Movie> movies = const [], List<Series> series = const []}) async {
    final now = DateTime.now();
    final res = await Future.wait<Object?>([
      api.recap(period),
      // Pages de 200 lues à la suite : plafond pour garder un bilan rapide (les chiffres
      // du récap restent exacts ; seuls les faits calculés ici porteraient sur ce plafond).
      ProfileRepo.since(api, bilanSince(period, now), maxItems: period == 'year' ? 1400 : 800),
      api.genreStats(),
    ]);
    final recap = res[0] as Map<String, dynamic>?;
    if (recap == null) return null;
    return BilanData.compute(
      period: period,
      now: now,
      recap: recap,
      history: (res[1] as List<HistoryEntry>?) ?? const <HistoryEntry>[],
      allTimeGenres: (res[2] as List<dynamic>?) ?? const <dynamic>[],
      catalog: movies,
      catalogSeries: series,
    );
  }
}

/// Jour de la semaine en toutes lettres, capitalisé (0 = lundi).
String bilanWeekday(int i) {
  final s = kCvWeekdays[i.clamp(0, 6)];
  return '${s[0].toUpperCase()}${s.substring(1)}';
}
