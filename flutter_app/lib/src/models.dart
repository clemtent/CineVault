import 'i18n.dart';

/// Formate une durée en minutes : « 1h45 », « 2h », « 45 min » (anglais : « 1h 45m »).
/// Au-delà de 59 min on affiche les heures (au lieu de « 145 min »).
String fmtMinutes(int minutes) {
  if (minutes <= 0) return '';
  if (minutes < 60) return '$minutes min';
  final h = minutes ~/ 60, m = minutes % 60;
  if (CvLang.isEn) return m == 0 ? '${h}h' : '${h}h ${m}m';
  return m == 0 ? '${h}h' : '${h}h${m.toString().padLeft(2, '0')}';
}

int _toInt(dynamic v) => v is int ? v : (v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0);
double _toDouble(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
String _toStr(dynamic v) => v == null ? '' : '$v';
bool _toBool(dynamic v) => v == true || v == 1 || v == '1' || v == 'true';

/// RÈGLE UNIQUE « terminé » (contrat C4) — même valeur que FINISHED_RATIO côté serveur.
/// Les clients ne l'utilisent QUE s'ils doivent décider eux-mêmes (fin de lecture,
/// hors-ligne) ; sinon ils lisent le champ `finished` renvoyé par le serveur.
const double kFinishedRatio = 0.92;

/// Vrai si [position] atteint 92 % de [duration], ou le début du générique s'il est connu.
bool isFinishedAt(num position, num duration, {num creditsStart = 0}) {
  if (position <= 0) return false;
  if (creditsStart > 0 && position >= creditsStart) return true;
  return duration > 0 && position >= duration * kFinishedRatio;
}

/// Horodatage serveur (epoch s, epoch ms ou ISO) → epoch SECONDES, 0 si inconnu.
int parseEpochSec(dynamic v) {
  if (v == null) return 0;
  if (v is num) return v > 100000000000 ? (v / 1000).round() : v.round();
  final s = '$v'.trim();
  if (s.isEmpty) return 0;
  final n = num.tryParse(s);
  if (n != null) return parseEpochSec(n);
  final d = DateTime.tryParse(s);
  return d == null ? 0 : d.millisecondsSinceEpoch ~/ 1000;
}

/// Badge NOUVEAU (`--cv-new`) : titre ajouté il y a moins de 14 jours.
const int kNewDays = 14;

/// Instant d'AJOUT d'un titre (epoch s) : `added_at` du serveur (première fois que le
/// fichier a été vu, rattrapé sur la date du fichier) ; à défaut SEULEMENT `cached_at`
/// (ancien serveur) — qui, lui, bouge à chaque réanalyse (d'où des NOUVEAU partout).
int addedEpoch(int addedAt, String cachedAt) => addedAt > 0 ? addedAt : parseEpochSec(cachedAt);

/// Vrai si l'instant d'ajout [epochSec] date de moins de [days] jours.
bool isRecentEpoch(int epochSec, {int days = kNewDays}) {
  if (epochSec <= 0) return false;
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return now - epochSec < days * 86400;
}

/// Progression d'UN fichier pour le compte courant (GET /api/movies|series/progress).
/// `updatedAt` = 0 si le serveur ne l'expose pas encore (ancienne version).
class ProgressInfo {
  final int position, duration, updatedAt;
  final bool finished;
  const ProgressInfo({this.position = 0, this.duration = 0, this.updatedAt = 0, this.finished = false});

  factory ProgressInfo.fromJson(Map<String, dynamic> j) {
    final pos = _toInt(j['position']);
    final dur = _toInt(j['duration']);
    return ProgressInfo(
      position: pos,
      duration: dur,
      updatedAt: parseEpochSec(j['updated_at']),
      // Serveur récent : champ `finished` (C4). Ancien serveur : même règle calculée ici.
      finished: j.containsKey('finished') ? _toBool(j['finished']) : isFinishedAt(pos, dur),
    );
  }

  /// Position à laquelle REPRENDRE : 0 si le titre est terminé (« Revoir » repart du début).
  int get resumeAt => finished ? 0 : position;
}

/// « Épisode suivant » d'une série (contrat C5) : `next_up` de la fiche / de /api/in-progress.
class NextUp {
  final String filePath, title;
  final int season, episode, position;
  const NextUp({required this.filePath, this.title = '', this.season = 0, this.episode = 0, this.position = 0});

  static NextUp? fromJson(dynamic j) {
    if (j is! Map) return null;
    final fp = _toStr(j['file_path']);
    if (fp.isEmpty) return null;
    return NextUp(
      filePath: fp,
      title: _toStr(j['title']),
      season: _toInt(j['season'] ?? j['season_number']),
      episode: _toInt(j['episode'] ?? j['episode_number']),
      position: _toInt(j['position']),
    );
  }

  String get code =>
      'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}';
}

class Movie {
  final String logoPath;
  final String title, filePath, posterPath, backdropPath, overview, cachedAt, quality;
  final String sourceName;
  final int year, tmdbId, runtime;
  final double voteAverage;
  final List<String> genres;
  /// `added_at` du serveur (epoch s, 0 = ancien serveur) : date d'AJOUT réelle.
  final int addedAt;
  bool favorite;
  String watchStatus; // modifiable (« marquer vu » depuis le menu appui long)

  Movie({
    required this.title,
    required this.filePath,
    required this.posterPath,
    required this.backdropPath,
    required this.overview,
    required this.year,
    required this.tmdbId,
    required this.runtime,
    required this.voteAverage,
    required this.genres,
    this.cachedAt = '',
    this.quality = '',
    this.watchStatus = '',
    this.favorite = false,
    this.addedAt = 0,
    this.logoPath = '',
    this.sourceName = '',
  });

  factory Movie.fromJson(Map<String, dynamic> j) {
    final g = j['genres'];
    final genres = <String>[];
    if (g is List) {
      for (final e in g) {
        if (e is String) {
          genres.add(e);
        } else if (e is Map && e['name'] != null) {
          genres.add('${e['name']}');
        }
      }
    }
    return Movie(
      title: _toStr(j['title']).isNotEmpty ? _toStr(j['title']) : _toStr(j['title_guess']),
      filePath: _toStr(j['file_path']),
      posterPath: _toStr(j['poster_path']),
      backdropPath: _toStr(j['backdrop_path']),
      overview: _toStr(j['overview']),
      year: _toInt(j['year']),
      tmdbId: _toInt(j['tmdb_id']),
      runtime: _toInt(j['runtime']),
      voteAverage: _toDouble(j['vote_average']),
      genres: genres,
      cachedAt: _toStr(j['cached_at']),
      quality: _toStr(j['quality']),
      watchStatus: _toStr(j['watch_status']),
      favorite: j['favorite'] == true || j['favorite'] == 1,
      addedAt: parseEpochSec(j['added_at']),
      logoPath: _toStr(j['logo_path']),
      sourceName: _toStr(j['source_name']),
    );
  }

  bool get hasImage => posterPath.isNotEmpty || backdropPath.isNotEmpty;
  bool get watched => watchStatus == 'watched';
  /// Instant d'ajout (epoch s) : `added_at`, sinon `cached_at` (ancien serveur). Calculé une
  /// seule fois (lazy) — lu pour chaque PosterCard et pour trier les Nouveautés.
  late final int addedTs = addedEpoch(addedAt, cachedAt);
  /// Ajouté il y a moins de 14 jours → badge « NOUVEAU » (disparaît tout seul après).
  bool get isNew => isRecentEpoch(addedTs);

  // Sérialisation pour le cache offline.
  Map<String, dynamic> toJson() => {
        'title': title, 'file_path': filePath, 'poster_path': posterPath,
        'backdrop_path': backdropPath, 'overview': overview, 'year': year,
        'tmdb_id': tmdbId, 'runtime': runtime, 'vote_average': voteAverage,
        'genres': genres, 'cached_at': cachedAt, 'quality': quality,
        'source_name': sourceName,
        if (logoPath.isNotEmpty) 'logo_path': logoPath,
        'watch_status': watchStatus, 'favorite': favorite,
        if (addedAt > 0) 'added_at': addedAt,
      };
}

class Series {
  final String logoPath;
  final String name, showKey, posterPath, backdropPath, overview, firstAirDate;
  final int tmdbId, numberOfSeasons;
  final double voteAverage;
  final String cachedAt;
  /// `added_at` du serveur (epoch s, 0 = ancien serveur).
  final int addedAt;
  bool watched; // toutes les épisodes vues (calculé côté serveur)
  /// « Ma liste » (C6, favori PAR COMPTE), lu dans /api/series ; modifiable (optimiste).
  bool favorite;

  Series({
    required this.name,
    required this.showKey,
    required this.posterPath,
    required this.backdropPath,
    required this.overview,
    required this.firstAirDate,
    required this.tmdbId,
    required this.numberOfSeasons,
    required this.voteAverage,
    this.watched = false,
    this.favorite = false,
    this.cachedAt = '',
    this.addedAt = 0,
    this.logoPath = '',
  });

  factory Series.fromJson(Map<String, dynamic> j) => Series(
        name: _toStr(j['name']),
        showKey: _toStr(j['show_key']),
        posterPath: _toStr(j['poster_path']),
        backdropPath: _toStr(j['backdrop_path']),
        overview: _toStr(j['overview']),
        firstAirDate: _toStr(j['first_air_date']),
        tmdbId: _toInt(j['tmdb_id']),
        numberOfSeasons: _toInt(j['number_of_seasons']),
        voteAverage: _toDouble(j['vote_average']),
        watched: j['watched'] == true || j['watched'] == 1,
        favorite: j['favorite'] == true || j['favorite'] == 1,
        cachedAt: _toStr(j['cached_at']),
        addedAt: parseEpochSec(j['added_at']),
        logoPath: _toStr(j['logo_path']),
      );

  bool get hasImage => posterPath.isNotEmpty || backdropPath.isNotEmpty;
  /// Instant d'ajout (epoch s) : `added_at`, sinon `cached_at`.
  late final int addedTs = addedEpoch(addedAt, cachedAt);
  /// Ajoutée il y a moins de 14 jours → badge « NOUVEAU ».
  bool get isNew => isRecentEpoch(addedTs);
  int get year => firstAirDate.length >= 4 ? (int.tryParse(firstAirDate.substring(0, 4)) ?? 0) : 0;

  Map<String, dynamic> toJson() => {
        'name': name, 'show_key': showKey, 'poster_path': posterPath,
        'backdrop_path': backdropPath, 'overview': overview,
        'first_air_date': firstAirDate, 'tmdb_id': tmdbId,
        'number_of_seasons': numberOfSeasons, 'vote_average': voteAverage,
        if (logoPath.isNotEmpty) 'logo_path': logoPath,
        'watched': watched, 'favorite': favorite,
        if (cachedAt.isNotEmpty) 'cached_at': cachedAt,
        if (addedAt > 0) 'added_at': addedAt,
      };
}

class InProgress {
  final String filePath, type, showKey, title, posterPath, episodeTitle;
  final int position, duration, seasonNumber, episodeNumber;
  final double pct;
  final bool nextEpisode; // « prochain épisode » (fin de saison → S(n+1)E01), pas une reprise
  final bool finished;    // C4 : terminé (≥ 92 % ou générique) → « Revoir », reprise à 0
  final String backdropPath;
  final int tmdbId;
  final int updatedAt;    // epoch s (0 si le serveur ne l'expose pas)

  InProgress({
    required this.filePath,
    required this.type,
    required this.showKey,
    required this.title,
    required this.posterPath,
    required this.episodeTitle,
    required this.position,
    required this.duration,
    required this.seasonNumber,
    required this.episodeNumber,
    required this.pct,
    this.nextEpisode = false,
    this.finished = false,
    this.backdropPath = '',
    this.tmdbId = 0,
    this.updatedAt = 0,
  });

  factory InProgress.fromJson(Map<String, dynamic> j) {
    final pos = _toInt(j['position']);
    final dur = _toInt(j['duration']);
    return InProgress(
      filePath: _toStr(j['file_path']),
      type: _toStr(j['type']),
      showKey: _toStr(j['show_key']),
      title: _toStr(j['title']),
      posterPath: _toStr(j['poster_path']),
      episodeTitle: _toStr(j['episode_title']),
      position: pos,
      duration: dur,
      seasonNumber: _toInt(j['season_number']),
      episodeNumber: _toInt(j['episode_number']),
      pct: _toDouble(j['pct']),
      nextEpisode: _toBool(j['next_episode']),
      finished: j.containsKey('finished') ? _toBool(j['finished']) : isFinishedAt(pos, dur),
      backdropPath: _toStr(j['backdrop_path']),
      tmdbId: _toInt(j['tmdb_id']),
      updatedAt: parseEpochSec(j['updated_at']),
    );
  }

  /// Copie avec une nouvelle position (mise à jour optimiste au retour du lecteur).
  InProgress withPosition(int position, int duration) {
    final d = duration > 0 ? duration : this.duration;
    return InProgress(
      filePath: filePath, type: type, showKey: showKey, title: title,
      posterPath: posterPath, episodeTitle: episodeTitle,
      position: position, duration: d,
      seasonNumber: seasonNumber, episodeNumber: episodeNumber,
      pct: d > 0 ? (position * 100.0 / d).clamp(0, 100).toDouble() : pct,
      nextEpisode: false,
      finished: isFinishedAt(position, d),
      backdropPath: backdropPath, tmdbId: tmdbId,
      updatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
  }

  bool get isEpisode => type == 'episode';

  /// Position à laquelle reprendre (0 si terminé ou « prochain épisode »).
  int get resumeAt => (finished || nextEpisode) ? 0 : position;
}

class Episode {
  final String filePath, title, overview, stillPath, airDate;
  final int seasonNumber, episodeNumber, runtime;
  final double voteAverage;
  String watchStatus; // modifiable (« marquer épisode vu »)

  Episode({
    required this.filePath,
    required this.title,
    required this.overview,
    required this.stillPath,
    required this.airDate,
    required this.seasonNumber,
    required this.episodeNumber,
    required this.runtime,
    required this.voteAverage,
    this.watchStatus = '',
  });

  factory Episode.fromJson(Map<String, dynamic> j) => Episode(
        filePath: _toStr(j['file_path']),
        title: _toStr(j['title']),
        overview: _toStr(j['overview']),
        stillPath: _toStr(j['still_path']),
        airDate: _toStr(j['air_date']),
        seasonNumber: _toInt(j['season_number']),
        episodeNumber: _toInt(j['episode_number']),
        runtime: _toInt(j['runtime']),
        voteAverage: _toDouble(j['vote_average']),
        watchStatus: _toStr(j['watch_status']),
      );

  bool get watched => watchStatus == 'watched';
  String get code =>
      'S${seasonNumber.toString().padLeft(2, '0')}E${episodeNumber.toString().padLeft(2, '0')}';
  String get label => title.isNotEmpty ? title : tr('Épisode {n}', {'n': episodeNumber});
}

class SeriesDetail {
  final String name, posterPath, backdropPath, overview;
  final int tmdbId;
  final List<int> seasons;
  final List<Episode> episodes;
  final List<String> genres;
  final List<String> creators; // créateur(s)/showrunner(s) — « Créé par X »
  final NextUp? nextUp;        // C5 : épisode à lancer sur « Lire » (null = ancien serveur)

  SeriesDetail({
    required this.name,
    required this.posterPath,
    required this.backdropPath,
    required this.overview,
    required this.tmdbId,
    required this.seasons,
    required this.episodes,
    required this.genres,
    this.creators = const [],
    this.nextUp,
  });

  factory SeriesDetail.fromJson(Map<String, dynamic> j) {
    final eps = <Episode>[];
    if (j['episodes'] is List) {
      for (final e in (j['episodes'] as List)) {
        if (e is Map) eps.add(Episode.fromJson(Map<String, dynamic>.from(e)));
      }
    }
    final seasons = <int>[];
    if (j['seasons'] is List) {
      for (final s in (j['seasons'] as List)) {
        seasons.add(_toInt(s));
      }
    }
    final genres = <String>[];
    if (j['genres'] is List) {
      for (final g in (j['genres'] as List)) {
        if (g is String) {
          genres.add(g);
        } else if (g is Map && g['name'] != null) {
          genres.add('${g['name']}');
        }
      }
    }
    final creators = <String>[];
    if (j['creators'] is List) {
      for (final c in (j['creators'] as List)) {
        if (c is String && c.isNotEmpty) {
          creators.add(c);
        } else if (c is Map && c['name'] != null && '${c['name']}'.isNotEmpty) {
          creators.add('${c['name']}');
        }
      }
    }
    return SeriesDetail(
      name: _toStr(j['name']),
      posterPath: _toStr(j['poster_path']),
      backdropPath: _toStr(j['backdrop_path']),
      overview: _toStr(j['overview']),
      tmdbId: _toInt(j['tmdb_id']),
      seasons: seasons.isEmpty ? eps.map((e) => e.seasonNumber).toSet().toList() : seasons,
      episodes: eps,
      genres: genres,
      creators: creators,
      nextUp: NextUp.fromJson(j['next_up']),
    );
  }

  List<Episode> episodesOf(int season) =>
      episodes.where((e) => e.seasonNumber == season).toList()
        ..sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
}

class UserModel {
  final int id;
  final String username, displayName, avatarColor, avatarUrl;
  /// Droit administrateur décidé par le SERVEUR (`is_admin` de /api/auth/me), jamais
  /// déduit d'un nom de compte. false tant que le serveur ne l'a pas dit.
  final bool isAdmin;
  /// Bibliothèques permises à ce compte, décidées par le SERVEUR (films, séries, musique, clips, youtube,
  /// other). null = serveur ancien : tout le public, jamais « Autre ».
  final List<String>? libraries;
  UserModel({required this.id, required this.username, required this.displayName, required this.avatarColor,
      this.avatarUrl = '', this.isAdmin = false, this.libraries});

  factory UserModel.fromJson(Map<String, dynamic> j) => UserModel(
        id: _toInt(j['id']),
        username: _toStr(j['username']),
        displayName: _toStr(j['display_name']).isNotEmpty ? _toStr(j['display_name']) : _toStr(j['username']),
        avatarColor: _toStr(j['avatar_color']).isNotEmpty ? _toStr(j['avatar_color']) : '#4FC3FF',
        avatarUrl: _toStr(j['avatar_url']),
        isAdmin: _toBool(j['is_admin']),
        libraries: j['libraries'] is List ? [for (final e in j['libraries'] as List) '$e'] : null,
      );

  /// Copie avec le droit admin lu À CÔTÉ de l'utilisateur : /api/auth/me le renvoie à la
  /// racine de la réponse, pas dans `user`.
  UserModel withAdmin(bool admin) => admin == isAdmin
      ? this
      : UserModel(id: id, username: username, displayName: displayName, avatarColor: avatarColor,
          avatarUrl: avatarUrl, isAdmin: admin, libraries: libraries);

  /// Copie avec la liste des bibliothèques permises (lue à la racine de /api/auth/me).
  UserModel withLibraries(List<String>? libs) => UserModel(id: id, username: username, displayName: displayName,
      avatarColor: avatarColor, avatarUrl: avatarUrl, isAdmin: isAdmin, libraries: libs);

  // Sérialisation : utilisateur gardé en cache pour démarrer HORS-LIGNE (téléchargements).
  Map<String, dynamic> toJson() => {
        'id': id, 'username': username, 'display_name': displayName,
        'avatar_color': avatarColor, 'avatar_url': avatarUrl, 'is_admin': isAdmin, 'libraries': libraries,
      };
}
