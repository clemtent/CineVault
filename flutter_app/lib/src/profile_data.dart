// CinéVault · profile_data.dart — données des PROFILS (contrat H1, design/CONTRATS_V3.md).
//
//  • Historique DATÉ : quel film, quel épisode, quand, combien de fois (`times`), et les
//    « Marqué vu » posés à la main (`source: manual`), datés du moment du marquage.
//  • Profil complet (/api/me/profile-full, /api/users/<uid>/profile-full) : chiffres,
//    films vus DÉDOUBLONNÉS (×N), séries avec progression, genres.
//  • REPLI tant que le serveur n'est pas relancé (404) : anciennes routes /api/me/stats et
//    /api/users/<uid>/stats, dédoublonnées ici (bug « 4 fois Thunderbolts »).
//  • Petits formats de dates en français (« Aujourd'hui », « Hier », « lundi 22 sept. »).

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'i18n.dart';

/// Signal « l'historique a changé » (marquer vu / non vu, fin de lecture) : les profils
/// ouverts se rechargent — un « Marquer comme vu » apparaît aussitôt, daté.
abstract final class WatchHistory {
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// À appeler après un marquage accepté par le serveur ou au retour du lecteur.
  static void changed() => revision.value++;
}

int _int(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
double _dbl(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}'.replaceAll(',', '.')) ?? 0;
String _str(dynamic v) {
  if (v == null) return '';
  final s = '$v';
  return s == 'null' ? '' : s;
}

Map<String, dynamic> _map(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
List<Map<String, dynamic>> _maps(dynamic v) =>
    v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];

// ═══════════════════════════════════════════════════════════════════════════
// MODÈLES
// ═══════════════════════════════════════════════════════════════════════════

/// Une ligne d'historique : un visionnage (ou un marquage « vu ») daté.
@immutable
class HistoryEntry {
  const HistoryEntry({
    required this.id,
    required this.isEpisode,
    required this.title,
    required this.seriesTitle,
    required this.episodeTitle,
    required this.showKey,
    required this.posterPath,
    required this.backdropPath,
    required this.stillPath,
    required this.year,
    required this.tmdbId,
    required this.season,
    required this.episode,
    required this.watchedAt,
    required this.duration,
    required this.times,
    required this.manual,
  });

  final int id;
  final bool isEpisode;
  final String title, seriesTitle, episodeTitle, showKey;
  final String posterPath, backdropPath, stillPath;
  final int year, tmdbId, season, episode;
  /// Horodatage unix (s) du visionnage ou du marquage.
  final int watchedAt;
  /// Durée du titre (s), 0 = inconnue.
  final int duration;
  /// Nombre de fois où CE film / CET épisode a été vu par ce compte (≥ 1).
  final int times;
  /// « Marqué vu » à la main (pas un visionnage).
  final bool manual;

  /// Ligne du contrat H1 (ou ligne `recent` des anciennes stats : media_type au lieu de kind).
  factory HistoryEntry.fromJson(Map<String, dynamic> j) {
    final kind = _str(j['kind']).isNotEmpty ? _str(j['kind']) : _str(j['media_type']);
    final isEp = kind == 'episode' || kind == 'tv';
    final series = _str(j['series_title']);
    final rawTitle = _str(j['title']);
    var epTitle = _str(j['episode_title']);
    // Anciennes lignes : `title` = titre de l'ÉPISODE, `series_title` = la série.
    if (isEp && epTitle.isEmpty && rawTitle.isNotEmpty && rawTitle != series) epTitle = rawTitle;
    return HistoryEntry(
      id: _int(j['id']),
      isEpisode: isEp,
      title: rawTitle,
      seriesTitle: series,
      episodeTitle: epTitle,
      showKey: _str(j['show_key']),
      posterPath: _str(j['poster_path']).isNotEmpty ? _str(j['poster_path']) : _str(j['poster']),
      backdropPath: _str(j['backdrop_path']),
      stillPath: _str(j['still_path']),
      year: _int(j['year']),
      tmdbId: _int(j['tmdb_id']),
      season: _int(j['season']),
      episode: _int(j['episode']),
      watchedAt: _int(j['watched_at']),
      duration: _int(j['duration']) > 0 ? _int(j['duration']) : _int(j['duration_total']),
      times: _int(j['times']) > 0 ? _int(j['times']) : 1,
      manual: _str(j['source']) == 'manual',
    );
  }

  HistoryEntry withTimes(int n) => HistoryEntry(
        id: id, isEpisode: isEpisode, title: title, seriesTitle: seriesTitle, episodeTitle: episodeTitle,
        showKey: showKey, posterPath: posterPath, backdropPath: backdropPath, stillPath: stillPath,
        year: year, tmdbId: tmdbId, season: season, episode: episode, watchedAt: watchedAt,
        duration: duration, times: n, manual: manual);

  /// Titre principal : le film, ou la SÉRIE pour un épisode.
  String get headline => isEpisode ? (seriesTitle.isNotEmpty ? seriesTitle : title) : title;

  /// « S1 · É3 » (vide si la saison / l'épisode sont inconnus).
  String get code => (isEpisode && (season > 0 || episode > 0))
      ? tr('S{s} · É{e}', {'s': season, 'e': episode})
      : '';

  /// « S1 · É3 — Monk a un adversaire de taille ».
  String get episodeLine {
    if (!isEpisode) return '';
    final c = code;
    if (c.isEmpty) return episodeTitle;
    return episodeTitle.isEmpty ? c : '$c — $episodeTitle';
  }

  DateTime get when => cvFromEpoch(watchedAt);

  /// Clé d'un TITRE (dédoublonnage) : film = id TMDB sinon titre + année ; épisode =
  /// série + saison + épisode.
  String get titleKey => isEpisode
      ? 'e:${(showKey.isNotEmpty ? showKey : seriesTitle).toLowerCase()}:$season:$episode'
      : (tmdbId > 0 ? 'm:$tmdbId' : 'm:${title.toLowerCase().trim()}:$year');

  /// Image paysage (vignette d'épisode, sinon fond du titre).
  String get landscapePath => stillPath.isNotEmpty ? stillPath : backdropPath;
}

/// Un film vu (dédoublonné) : « ×4 », dernière date.
@immutable
class WatchedTitle {
  const WatchedTitle({
    required this.tmdbId,
    required this.title,
    required this.year,
    required this.posterPath,
    required this.backdropPath,
    required this.times,
    required this.lastWatchedAt,
  });

  final int tmdbId;
  final String title;
  final int year;
  final String posterPath, backdropPath;
  final int times;
  final int lastWatchedAt;

  factory WatchedTitle.fromJson(Map<String, dynamic> j) => WatchedTitle(
        tmdbId: _int(j['tmdb_id']),
        title: _str(j['title']),
        year: _int(j['year']),
        posterPath: _str(j['poster_path']).isNotEmpty ? _str(j['poster_path']) : _str(j['poster']),
        backdropPath: _str(j['backdrop_path']),
        times: _int(j['times']) > 0 ? _int(j['times']) : 1,
        lastWatchedAt: _int(j['last_watched_at']) > 0 ? _int(j['last_watched_at']) : _int(j['watched_at']),
      );

  String get key => tmdbId > 0 ? 'm:$tmdbId' : 'm:${title.toLowerCase().trim()}:$year';
}

/// Une série suivie : épisodes vus / total, dernier épisode vu.
@immutable
class SeriesProgress {
  const SeriesProgress({
    required this.showKey,
    required this.title,
    required this.tmdbId,
    required this.posterPath,
    required this.backdropPath,
    required this.watched,
    required this.total,
    required this.lastSeason,
    required this.lastEpisode,
    required this.lastTitle,
    required this.lastAt,
  });

  final String showKey, title;
  final int tmdbId;
  final String posterPath, backdropPath;
  final int watched, total;
  final int lastSeason, lastEpisode;
  final String lastTitle;
  final int lastAt;

  factory SeriesProgress.fromJson(Map<String, dynamic> j) {
    final last = _map(j['last']);
    return SeriesProgress(
      showKey: _str(j['show_key']),
      title: _str(j['series_title']).isNotEmpty ? _str(j['series_title']) : _str(j['title']),
      tmdbId: _int(j['tmdb_id']),
      posterPath: _str(j['poster_path']).isNotEmpty ? _str(j['poster_path']) : _str(j['poster']),
      backdropPath: _str(j['backdrop_path']),
      watched: _int(j['episodes_watched']) > 0 ? _int(j['episodes_watched']) : _int(j['ep_count']),
      total: _int(j['episodes_total']),
      lastSeason: _int(last['season']),
      lastEpisode: _int(last['episode']),
      lastTitle: _str(last['title']),
      lastAt: _int(last['watched_at']),
    );
  }

  /// 0..1 (0 si le total est inconnu).
  double get ratio => total > 0 ? (watched / total).clamp(0.0, 1.0) : 0;
  bool get finished => total > 0 && watched >= total;
  bool get hasLast => lastSeason > 0 || lastEpisode > 0;
  String get lastCode => hasLast ? tr('S{s} · É{e}', {'s': lastSeason, 'e': lastEpisode}) : '';
}

/// Profil complet d'un membre (ou le mien).
class ProfileBundle {
  ProfileBundle({
    required this.user,
    required this.moviesCount,
    required this.episodesCount,
    required this.seriesCount,
    required this.totalHours,
    required this.watchedHoursReal,
    required this.markedHours,
    required this.streakDays,
    required this.lastActivityAt,
    required this.avgRating,
    required this.seriesInProgress,
    required this.topGenres,
    required this.topMovies,
    required this.topSeries,
    required this.recent,
    required this.legacy,
  });

  /// Fiche du membre (id, username, display_name, avatar(_url), created_at, bio…).
  final Map<String, dynamic> user;
  final int moviesCount, episodesCount, seriesCount;
  final double totalHours, watchedHoursReal, markedHours;
  final int streakDays;
  final int lastActivityAt;
  final double avgRating; // sur 5 (0 = inconnue)
  final int seriesInProgress;
  final List<(String, int)> topGenres;
  final List<WatchedTitle> topMovies;
  final List<SeriesProgress> topSeries;
  final List<HistoryEntry> recent;
  /// Construit depuis les ANCIENNES routes (serveur pas relancé) : historique partiel.
  final bool legacy;

  String get displayName {
    for (final k in const ['display_name', 'username']) {
      final v = _str(user[k]).trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  String get username => _str(user['username']);
  String get avatarPath => _str(user['avatar_url']).isNotEmpty ? _str(user['avatar_url']) : _str(user['avatar']);
  String get coverPath => _str(user['profile_backdrop']);
  String get bio => _str(user['bio']).trim();
  int get createdAt => _int(user['created_at']);

  /// La série EN COURS la plus récente (épisodes vus < total), sinon null.
  SeriesProgress? get currentSeries {
    SeriesProgress? best;
    for (final s in topSeries) {
      if (s.finished || s.watched <= 0) continue;
      if (best == null || s.lastAt > best.lastAt) best = s;
    }
    return best;
  }

  /// Image d'ambiance de l'en-tête : fond perso, sinon celui du dernier titre regardé.
  String get ambientBackdrop {
    for (final h in recent) {
      if (h.backdropPath.isNotEmpty) return h.backdropPath;
    }
    final cs = currentSeries;
    if (cs != null && cs.backdropPath.isNotEmpty) return cs.backdropPath;
    for (final m in topMovies) {
      if (m.backdropPath.isNotEmpty) return m.backdropPath;
    }
    for (final s in topSeries) {
      if (s.backdropPath.isNotEmpty) return s.backdropPath;
    }
    return '';
  }

  /// Contrat H1.
  factory ProfileBundle.fromFull(Map<String, dynamic> d) {
    final st = _map(d['stats']);
    return ProfileBundle(
      user: _map(d['user']),
      moviesCount: _int(st['movies_count']),
      episodesCount: _int(st['episodes_count']),
      seriesCount: _int(st['series_count']),
      totalHours: _dbl(st['total_hours']),
      watchedHoursReal: _dbl(st['watched_hours_real']),
      markedHours: _dbl(st['marked_hours']),
      streakDays: _int(st['streak_days']),
      lastActivityAt: _int(st['last_activity_at']),
      avgRating: _dbl(st['avg_rating']),
      seriesInProgress: _int(st['series_in_progress']),
      topGenres: [
        for (final g in _maps(st['top_genres']))
          if (_str(g['name']).isNotEmpty) (_str(g['name']), _int(g['count'])),
      ],
      topMovies: dedupeMovies(_maps(d['top_movies']).map(WatchedTitle.fromJson)),
      topSeries: _maps(d['top_series']).map(SeriesProgress.fromJson).where((s) => s.title.isNotEmpty).toList(),
      recent: _maps(d['recent']).map(HistoryEntry.fromJson).toList(),
      legacy: false,
    );
  }

  /// Anciennes routes : {user, stats} (+ genres pour « moi »). Dédoublonné ici.
  factory ProfileBundle.fromLegacy(Map<String, dynamic> d, {List<dynamic> genres = const []}) {
    final st = _map(d['stats']);
    final recent = countTimes(_maps(st['recent']).map(HistoryEntry.fromJson).toList());
    var last = 0;
    for (final h in recent) {
      if (h.watchedAt > last) last = h.watchedAt;
    }
    final lw = _map(st['last_watched']);
    if (_int(lw['watched_at']) > last) last = _int(lw['watched_at']);
    return ProfileBundle(
      user: _map(d['user']),
      moviesCount: _int(st['movies_count']),
      episodesCount: _int(st['episodes_count']),
      seriesCount: _int(st['series_count']),
      totalHours: _dbl(st['total_hours']),
      watchedHoursReal: 0,
      markedHours: 0,
      streakDays: _int(st['streak_days']),
      lastActivityAt: last,
      avgRating: _dbl(st['avg_rating']),
      seriesInProgress: _int(st['series_in_progress']),
      topGenres: [
        for (final g in genres.whereType<Map>())
          if (_str(g['name']).isNotEmpty) (_str(g['name']), _int(g['count'])),
      ],
      topMovies: dedupeMovies(_maps(st['top_movies']).map(WatchedTitle.fromJson)),
      topSeries: _maps(st['top_series']).map(SeriesProgress.fromJson).where((s) => s.title.isNotEmpty).toList(),
      recent: recent,
      legacy: true,
    );
  }
}

/// Dédoublonne des films (même id TMDB, sinon même titre + année) : UNE entrée, `times`
/// additionnés, dernière date gardée — plus jamais « 4 fois Thunderbolts ».
List<WatchedTitle> dedupeMovies(Iterable<WatchedTitle> list) {
  final byKey = <String, WatchedTitle>{};
  final order = <String>[];
  for (final m in list) {
    final k = m.key;
    final prev = byKey[k];
    if (prev == null) {
      byKey[k] = m;
      order.add(k);
      continue;
    }
    // Une route déjà dédoublonnée donne `times` ; une ancienne donne une ligne par visionnage.
    byKey[k] = WatchedTitle(
      tmdbId: prev.tmdbId > 0 ? prev.tmdbId : m.tmdbId,
      title: prev.title.isNotEmpty ? prev.title : m.title,
      year: prev.year > 0 ? prev.year : m.year,
      posterPath: prev.posterPath.isNotEmpty ? prev.posterPath : m.posterPath,
      backdropPath: prev.backdropPath.isNotEmpty ? prev.backdropPath : m.backdropPath,
      times: prev.times + m.times,
      lastWatchedAt: prev.lastWatchedAt > m.lastWatchedAt ? prev.lastWatchedAt : m.lastWatchedAt,
    );
  }
  return [for (final k in order) byKey[k]!];
}

/// Anciennes lignes sans `times` : compte les visionnages d'un même titre dans la liste.
List<HistoryEntry> countTimes(List<HistoryEntry> list) {
  final n = <String, int>{};
  for (final h in list) {
    n[h.titleKey] = (n[h.titleKey] ?? 0) + 1;
  }
  return [for (final h in list) (n[h.titleKey] ?? 1) > h.times ? h.withTimes(n[h.titleKey]!) : h];
}

/// Une page d'historique.
class HistoryPage {
  HistoryPage(this.items, this.nextBefore, {this.legacy = false});
  final List<HistoryEntry> items;
  /// Horodatage à passer en `before` pour la page suivante ; null = fin.
  final int? nextBefore;
  /// Repli sur les anciennes stats (20 derniers visionnages, sans pagination).
  final bool legacy;
}

// ═══════════════════════════════════════════════════════════════════════════
// CHARGEMENT (avec repli)
// ═══════════════════════════════════════════════════════════════════════════

abstract final class ProfileRepo {
  /// Profil complet ; [uid] null = le mien. null = rien n'a répondu (réseau KO).
  static Future<ProfileBundle?> load(Api api, {int? uid}) async {
    final full = await api.profileFull(uid: uid);
    if (full != null) return ProfileBundle.fromFull(full);
    // Serveur pas encore relancé : anciennes routes (+ genres pour moi).
    final res = await Future.wait<Object?>([
      api.statsFor(uid: uid),
      uid == null ? api.genreStats() : Future<List<dynamic>>.value(const []),
    ]);
    final legacy = res[0] as Map<String, dynamic>?;
    if (legacy == null) return null;
    return ProfileBundle.fromLegacy(legacy, genres: (res[1] as List<dynamic>?) ?? const []);
  }

  /// Une page d'historique (60 lignes), filtrée par [kind] (all | movie | episode).
  /// Repli : les 20 derniers visionnages des anciennes stats (une seule page).
  static Future<HistoryPage?> history(Api api, {int? uid, int? before, String kind = 'all', int limit = 60}) async {
    final d = await api.watchHistory(uid: uid, before: before, kind: kind, limit: limit);
    if (d != null) {
      final items = _maps(d['items']).map(HistoryEntry.fromJson).toList();
      final nb = _int(d['next_before']);
      return HistoryPage(items, (nb > 0 && items.isNotEmpty) ? nb : null);
    }
    if (before != null) return HistoryPage(const [], null, legacy: true);
    final legacy = await api.statsFor(uid: uid);
    if (legacy == null) return null;
    var items = countTimes(_maps(_map(legacy['stats'])['recent']).map(HistoryEntry.fromJson).toList());
    if (kind == 'movie') items = items.where((h) => !h.isEpisode).toList();
    if (kind == 'episode') items = items.where((h) => h.isEpisode).toList();
    return HistoryPage(items, null, legacy: true);
  }

  /// Tout l'historique depuis [since] (unix s), page après page (plafond [maxItems]) —
  /// pour le bilan d'une période. null = route H1 absente.
  static Future<List<HistoryEntry>?> since(Api api, int since, {int maxItems = 1200}) async {
    final out = <HistoryEntry>[];
    int? before;
    while (out.length < maxItems) {
      final d = await api.watchHistory(before: before, limit: 200);
      if (d == null) return out.isEmpty ? null : out;
      final items = _maps(d['items']).map(HistoryEntry.fromJson).toList();
      var older = false;
      for (final h in items) {
        if (h.watchedAt >= since) {
          out.add(h);
        } else {
          older = true;
        }
      }
      final nb = _int(d['next_before']);
      if (older || items.isEmpty || nb <= 0 || nb == before) break;
      before = nb;
    }
    return out;
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// DATES (français, ou anglais selon la langue de l'interface — voir i18n.dart)
// ═══════════════════════════════════════════════════════════════════════════

/// « janv. » … « déc. » (anglais : « Jan » … « Dec »). Lu à l'affichage (langue active).
List<String> get kCvMonthsShort => [for (var m = 1; m <= 12; m++) cvMonthName(m, short: true)];
/// « janvier » … « décembre » (anglais : « January » … « December »).
List<String> get kCvMonths => [for (var m = 1; m <= 12; m++) cvMonthName(m)];
/// « lundi » … « dimanche » (anglais : « Monday » … « Sunday »).
List<String> get kCvWeekdays => [for (var d = 1; d <= 7; d++) cvWeekdayName(d)];

DateTime cvFromEpoch(int s) => DateTime.fromMillisecondsSinceEpoch(s * 1000);
DateTime cvDayOf(DateTime d) => DateTime(d.year, d.month, d.day);
String _cap(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

/// « 22 sept. » (+ l'année si ce n'est pas l'année en cours).
String cvShortDate(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  if (CvLang.isEn) {
    final base = '${cvMonthName(d.month, short: true)} ${d.day}';
    return d.year == n.year ? base : '$base, ${d.year}';
  }
  final base = '${d.day} ${cvMonthName(d.month, short: true)}';
  return d.year == n.year ? base : '$base ${d.year}';
}

/// En-tête de jour : « Aujourd'hui », « Hier », « Lundi 22 sept. » (+ année si besoin).
String cvDayLabel(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final diff = cvDayOf(n).difference(cvDayOf(d)).inDays;
  if (diff == 0) return tr('Aujourd\'hui');
  if (diff == 1) return tr('Hier');
  if (CvLang.isEn) return '${cvWeekdayName(d.weekday)}, ${cvShortDate(d, now: n)}';
  return _cap('${cvWeekdayName(d.weekday)} ${cvShortDate(d, now: n)}');
}

/// Heure « 21:04 » (anglais : « 9:04 PM »).
String cvClock(DateTime d) => CvLang.isEn
    ? cvTime(d)
    : '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// « à l'instant », « il y a 12 min », « il y a 3 h », « hier », « il y a 4 j », « le 2 mars ».
String cvAgo(int epochSec, {DateTime? now}) {
  if (epochSec <= 0) return '';
  final n = now ?? DateTime.now();
  final d = cvFromEpoch(epochSec);
  final diff = n.difference(d);
  if (diff.inMinutes < 1) return tr('à l\'instant');
  if (diff.inMinutes < 60) return tr('il y a {n} min', {'n': diff.inMinutes});
  if (diff.inHours < 24 && cvDayOf(n) == cvDayOf(d)) return tr('il y a {n} h', {'n': diff.inHours});
  final days = cvDayOf(n).difference(cvDayOf(d)).inDays;
  if (days <= 1) return tr('hier');
  if (days < 7) return tr('il y a {n} j', {'n': days});
  return tr('le {date}', {'date': cvShortDate(d, now: n)});
}

/// « mars 2026 ».
String cvMonthYear(DateTime d) => '${cvMonthName(d.month)} ${d.year}';

/// Heures « 64 h », « 12,5 h », « 45 min » (moins d'une heure).
String cvHoursLabel(num h) {
  if (h <= 0) return '0 h';
  if (h < 1) return '${(h * 60).round()} min';
  if (h >= 100 || h % 1 == 0) return '${h.round()} h';
  final v = h.toStringAsFixed(1);
  return '${CvLang.isEn ? v : v.replaceAll('.', ',')} h';
}

/// Durée « 2 h 06 » / « 42 min » à partir de secondes.
String cvSecondsLabel(int s) {
  if (s <= 0) return '';
  final min = (s / 60).round();
  if (min < 60) return '$min min';
  final h = min ~/ 60, m = min % 60;
  if (CvLang.isEn) return m == 0 ? '${h}h' : '${h}h ${m}m';
  return m == 0 ? '$h h' : '$h h ${m.toString().padLeft(2, '0')}';
}

/// « 1 film » / « 3 films » (pluriel français simple : 0 et 1 au singulier).
/// En anglais : seulement 1 au singulier, et le MOT passe par le dictionnaire
/// (« film » → « movie », « films » → « movies »).
String cvPlural(int n, String one, [String? many]) {
  final plural = CvLang.isEn ? n != 1 : n > 1;
  return '$n ${trIf(plural ? (many ?? '${one}s') : one)}';
}
