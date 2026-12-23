// Univers / sagas (contrat C7) : modèle + REPLI HORS LIGNE.
//
// La source de vérité est le serveur (`/api/universes*`, `app/core/universes.py`) :
// univers curés (Marvel, Star Wars…) + univers automatiques issus des collections
// TMDB de toute la bibliothèque, films ET séries, avec vu / progression / demande
// par compte. Les listes locales en bas de ce fichier ne servent QUE quand le
// serveur n'a pas encore la route (ancien serveur pas relancé) : l'app reste utile.

import 'i18n.dart';

/// Libellé (langue de l'interface) d'un ordre renvoyé par le serveur.
String universeOrderLabel(String order) {
  switch (order) {
    case 'release':
      return tr('Sortie');
    case 'chronological':
      return tr('Chronologique');
    default:
      return order.isEmpty ? order : order[0].toUpperCase() + order.substring(1);
  }
}

int _int(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
String _str(dynamic v) => v == null ? '' : '$v';
bool _bool(dynamic v) => v == true || v == 1 || v == '1' || v == 'true';
double _dbl(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

/// « Fait partie de … » : un univers qui contient le titre affiché.
class UniverseRef {
  final String id;      // identifiant serveur ; vide = univers local (voir [local])
  final String name;
  final int position;   // rang du titre dans l'ordre de sortie (1 = premier)
  final int total;      // nombre d'entrées de l'univers
  final Universe? local; // repli hors ligne (ancien serveur)
  const UniverseRef({required this.id, required this.name, this.position = 0, this.total = 0, this.local});

  factory UniverseRef.fromJson(Map<String, dynamic> j) => UniverseRef(
        id: _str(j['id']),
        name: _str(j['name']),
        position: _int(j['position']),
        total: _int(j['total']),
      );
}

/// Une entrée (film, série ou saison de série) d'un univers, dans un ordre donné.
class UniverseEntry {
  final int position;
  final int tmdbId;
  final int season;
  final String mediaType; // 'movie' | 'tv'
  final String title;
  final int year;
  final String date;      // AAAA-MM-JJ (sortie)
  final String posterPath;
  final String backdropPath;
  final String overview;
  final String label;     // « Phase 4 », « Saison 1 », « Spécial »…
  final bool inLibrary;
  final String filePath;  // film en bibliothèque
  final String showKey;   // série en bibliothèque
  final bool watched;
  final double progress;  // 0..1
  final bool finished;
  final String? requested; // 'pending' | 'accepted' | 'refused' | null
  final bool upcoming;     // serveur : pas encore sorti (date future OU inconnue)

  const UniverseEntry({
    required this.position,
    required this.tmdbId,
    this.season = 0,
    required this.mediaType,
    required this.title,
    this.year = 0,
    this.date = '',
    this.posterPath = '',
    this.backdropPath = '',
    this.overview = '',
    this.label = '',
    this.inLibrary = false,
    this.filePath = '',
    this.showKey = '',
    this.watched = false,
    this.progress = 0,
    this.finished = false,
    this.requested,
    this.upcoming = false,
  });

  bool get isTv => mediaType == 'tv';
  /// Clé d'unicité (un film et une série peuvent partager un id TMDB).
  String get key => '$mediaType:$tmdbId';
  /// Vu pour ce compte (règle C4 : terminé = vu).
  bool get seen => watched || finished;
  /// Entamé mais pas terminé → barre « en cours ».
  bool get inProgress => !seen && progress > 0.005;
  /// Pas encore sorti → rien à demander, hors des compteurs « possédés ». Le drapeau
  /// `upcoming` du serveur fait foi (il couvre aussi une date encore inconnue) ; en
  /// repli local, seule l'année est connue.
  bool get unreleased {
    if (upcoming) return true;
    final d = DateTime.tryParse(date);
    if (d != null) return d.isAfter(DateTime.now());
    return year > DateTime.now().year;
  }

  factory UniverseEntry.fromJson(Map<String, dynamic> j) {
    final req = j['requested'];
    final date = _str(j['date']);
    var year = _int(j['year']);
    if (year <= 0 && date.length >= 4) year = int.tryParse(date.substring(0, 4)) ?? 0;
    final type = _str(j['media_type']);
    return UniverseEntry(
      position: _int(j['position']),
      tmdbId: _int(j['tmdb_id']),
      season: _int(j['season']),
      mediaType: (type == 'tv' || type == 'series' || type == 'show') ? 'tv' : 'movie',
      title: _str(j['title']),
      year: year,
      date: date,
      posterPath: _str(j['poster_path']),
      backdropPath: _str(j['backdrop_path']),
      overview: _str(j['overview']),
      label: _str(j['label']),
      inLibrary: _bool(j['in_library']),
      filePath: _str(j['file_path']),
      showKey: _str(j['show_key']),
      watched: _bool(j['watched']),
      progress: _dbl(j['progress']).clamp(0.0, 1.0).toDouble(),
      finished: _bool(j['finished']),
      requested: (req == null || '$req'.isEmpty) ? null : '$req',
      upcoming: _bool(j['upcoming']),
    );
  }

  UniverseEntry copyWith({
    String? title, int? year, String? date, String? posterPath, String? backdropPath,
    String? overview, bool? inLibrary, String? filePath, String? showKey, bool? watched,
    double? progress, bool? finished, String? requested, bool clearRequested = false,
  }) =>
      UniverseEntry(
        position: position,
        tmdbId: tmdbId,
        season: season,
        mediaType: mediaType,
        title: title ?? this.title,
        year: year ?? this.year,
        date: date ?? this.date,
        posterPath: posterPath ?? this.posterPath,
        backdropPath: backdropPath ?? this.backdropPath,
        overview: overview ?? this.overview,
        label: label,
        inLibrary: inLibrary ?? this.inLibrary,
        filePath: filePath ?? this.filePath,
        showKey: showKey ?? this.showKey,
        watched: watched ?? this.watched,
        progress: progress ?? this.progress,
        finished: finished ?? this.finished,
        requested: clearRequested ? null : (requested ?? this.requested),
        upcoming: upcoming,
      );
}

/// Un univers complet dans UN ordre (réponse de `/api/universes/<id>?order=`).
class UniverseData {
  final String id;
  final String name;
  final String emoji;
  final String backdropPath;
  final List<String> orders;
  final List<UniverseEntry> entries;
  const UniverseData({
    required this.id,
    required this.name,
    this.emoji = '',
    this.backdropPath = '',
    this.orders = const ['release'],
    this.entries = const [],
  });

  factory UniverseData.fromJson(Map<String, dynamic> j) {
    final orders = <String>[
      for (final o in (j['orders'] is List ? j['orders'] as List : const []))
        if ('$o'.isNotEmpty) '$o',
    ];
    return UniverseData(
      id: _str(j['id']),
      name: _str(j['name']),
      emoji: _str(j['logo_emoji']),
      backdropPath: _str(j['backdrop_path']),
      orders: orders.isEmpty ? const ['release'] : orders,
      entries: [
        for (final e in (j['entries'] as List? ?? const []))
          if (e is Map) UniverseEntry.fromJson(Map<String, dynamic>.from(e)),
      ],
    );
  }

  UniverseData withEntries(List<UniverseEntry> e) => UniverseData(
      id: id, name: name, emoji: emoji, backdropPath: backdropPath, orders: orders, entries: e);

  /// Titres DISTINCTS déjà sortis (une série découpée en saisons ne compte qu'une
  /// fois ; les titres à venir sont exclus, comme `counts.total` côté serveur).
  int get distinct => {for (final e in entries) if (!e.unreleased) e.key}.length;
  int get upcomingCount =>
      {for (final e in entries) if (e.unreleased) e.key}.difference(
          {for (final e in entries) if (!e.unreleased) e.key}).length;
  int get owned => {for (final e in entries) if (e.inLibrary) e.key}.length;
  int get seenCount => {for (final e in entries) if (e.seen) e.key}.length;
}

// ═══════════════════════════════════════════════════════════════════════════
// REPLI HORS LIGNE — utilisé seulement si le serveur n'a pas `/api/universes`.
// Films listés dans l'ORDRE DE SORTIE (= ordre « Sortie ») ; `chrono` = timeline
// interne. Les id TMDB sont ceux de l'API TMDB (film ≠ série).
// ═══════════════════════════════════════════════════════════════════════════

class OrderFilm {
  final int tmdbId;
  final String title;
  final int year;
  final String type;  // 'movie' | 'tv'
  final String label; // « Phase 1 », « Prélogie »…
  const OrderFilm(this.tmdbId, this.title, this.year, [this.type = 'movie', this.label = '']);
}

class Universe {
  final String key;
  final String name;
  final String emoji;
  final List<OrderFilm> films; // ordre de sortie
  final List<int> chrono;      // ordre chronologique (vide = pas de sens → Sortie seul)
  final bool curated;          // false = saga TMDB construite à la volée
  const Universe({
    required this.key,
    required this.name,
    required this.emoji,
    required this.films,
    this.chrono = const [],
    this.curated = true,
  });

  List<String> get orders => chrono.isEmpty ? const ['release'] : const ['release', 'chronological'];

  OrderFilm? film(int id, [String? type]) {
    for (final f in films) {
      if (f.tmdbId == id && (type == null || f.type == type)) return f;
    }
    return null;
  }

  /// Entrées de base (titre, année, libellé) dans l'ordre demandé ; l'appelant les
  /// enrichit (affiche, biblio, vu…). Tout titre oublié par `chrono` est ajouté à la
  /// fin : une liste incomplète ne fait jamais DISPARAÎTRE un film.
  List<UniverseEntry> entries(String order) {
    final seq = <OrderFilm>[];
    if (order == 'chronological' && chrono.isNotEmpty) {
      final used = <int>{};
      for (final id in chrono) {
        final f = film(id);
        if (f != null && used.add(id)) seq.add(f);
      }
      for (final f in films) {
        if (used.add(f.tmdbId)) seq.add(f);
      }
    } else {
      seq.addAll(films);
    }
    return [
      for (var i = 0; i < seq.length; i++)
        UniverseEntry(
          position: i + 1,
          tmdbId: seq[i].tmdbId,
          mediaType: seq[i].type,
          title: tr(seq[i].title),
          year: seq[i].year,
          label: tr(seq[i].label), // « Prélogie »… (repli local, traduit à la lecture)
        ),
    ];
  }

  UniverseData toData(String order) => UniverseData(
      id: '', name: name, emoji: emoji, orders: orders, entries: entries(order));
}

/// Ordre de visionnage construit depuis une saga/collection TMDB (Fast & Furious,
/// Harry Potter…) : ordre de sortie uniquement.
Universe universeFromCollection(String name, List<OrderFilm> films) {
  final sorted = [...films]..sort((a, b) {
      final c = a.year.compareTo(b.year);
      return c != 0 ? c : a.title.compareTo(b.title);
    });
  return Universe(key: 'collection', name: name, emoji: '🎬', films: sorted, curated: false);
}

const _p1 = 'Phase 1', _p2 = 'Phase 2', _p3 = 'Phase 3', _p4 = 'Phase 4', _p5 = 'Phase 5', _p6 = 'Phase 6';

const _marvel = Universe(
  key: 'marvel', name: 'Marvel Cinematic Universe', emoji: '🦸',
  films: [
    // Saga de l'Infini
    OrderFilm(1726, 'Iron Man', 2008, 'movie', _p1),
    OrderFilm(1724, 'L\'Incroyable Hulk', 2008, 'movie', _p1),
    OrderFilm(10138, 'Iron Man 2', 2010, 'movie', _p1),
    OrderFilm(10195, 'Thor', 2011, 'movie', _p1),
    OrderFilm(1771, 'Captain America : First Avenger', 2011, 'movie', _p1),
    OrderFilm(24428, 'Avengers', 2012, 'movie', _p1),
    OrderFilm(68721, 'Iron Man 3', 2013, 'movie', _p2),
    OrderFilm(76338, 'Thor : Le Monde des ténèbres', 2013, 'movie', _p2),
    OrderFilm(100402, 'Captain America : Le Soldat de l\'hiver', 2014, 'movie', _p2),
    OrderFilm(118340, 'Les Gardiens de la Galaxie', 2014, 'movie', _p2),
    OrderFilm(99861, 'Avengers : L\'Ère d\'Ultron', 2015, 'movie', _p2),
    OrderFilm(102899, 'Ant-Man', 2015, 'movie', _p2),
    OrderFilm(271110, 'Captain America : Civil War', 2016, 'movie', _p3),
    OrderFilm(284052, 'Doctor Strange', 2016, 'movie', _p3),
    OrderFilm(283995, 'Les Gardiens de la Galaxie Vol. 2', 2017, 'movie', _p3),
    OrderFilm(315635, 'Spider-Man : Homecoming', 2017, 'movie', _p3),
    OrderFilm(284053, 'Thor : Ragnarok', 2017, 'movie', _p3),
    OrderFilm(284054, 'Black Panther', 2018, 'movie', _p3),
    OrderFilm(299536, 'Avengers : Infinity War', 2018, 'movie', _p3),
    OrderFilm(363088, 'Ant-Man et la Guêpe', 2018, 'movie', _p3),
    OrderFilm(299537, 'Captain Marvel', 2019, 'movie', _p3),
    OrderFilm(299534, 'Avengers : Endgame', 2019, 'movie', _p3),
    OrderFilm(429617, 'Spider-Man : Far From Home', 2019, 'movie', _p3),
    // Saga du Multivers (films + séries Disney+)
    OrderFilm(85271, 'WandaVision', 2021, 'tv', _p4),
    OrderFilm(88396, 'Falcon et le Soldat de l\'Hiver', 2021, 'tv', _p4),
    OrderFilm(84958, 'Loki', 2021, 'tv', _p4),
    OrderFilm(497698, 'Black Widow', 2021, 'movie', _p4),
    OrderFilm(91363, 'What If...?', 2021, 'tv', _p4),
    OrderFilm(566525, 'Shang-Chi et la Légende des Dix Anneaux', 2021, 'movie', _p4),
    OrderFilm(524434, 'Les Éternels', 2021, 'movie', _p4),
    OrderFilm(88329, 'Hawkeye', 2021, 'tv', _p4),
    OrderFilm(634649, 'Spider-Man : No Way Home', 2021, 'movie', _p4),
    OrderFilm(92749, 'Moon Knight', 2022, 'tv', _p4),
    OrderFilm(453395, 'Doctor Strange in the Multiverse of Madness', 2022, 'movie', _p4),
    OrderFilm(92782, 'Miss Marvel', 2022, 'tv', _p4),
    OrderFilm(616037, 'Thor : Love and Thunder', 2022, 'movie', _p4),
    OrderFilm(92783, 'She-Hulk : Avocate', 2022, 'tv', _p4),
    OrderFilm(894205, 'Werewolf by Night', 2022, 'movie', _p4),
    OrderFilm(505642, 'Black Panther : Wakanda Forever', 2022, 'movie', _p4),
    OrderFilm(774752, 'Les Gardiens de la Galaxie : Joyeuses Fêtes', 2022, 'movie', _p4),
    OrderFilm(640146, 'Ant-Man et la Guêpe : Quantumania', 2023, 'movie', _p5),
    OrderFilm(447365, 'Les Gardiens de la Galaxie Vol. 3', 2023, 'movie', _p5),
    OrderFilm(114472, 'Secret Invasion', 2023, 'tv', _p5),
    OrderFilm(609681, 'The Marvels', 2023, 'movie', _p5),
    OrderFilm(122226, 'Echo', 2024, 'tv', _p5),
    OrderFilm(533535, 'Deadpool & Wolverine', 2024, 'movie', _p5),
    OrderFilm(138501, 'Agatha All Along', 2024, 'tv', _p5),
    OrderFilm(822119, 'Captain America : Brave New World', 2025, 'movie', _p5),
    OrderFilm(202555, 'Daredevil : Born Again', 2025, 'tv', _p5),
    OrderFilm(986056, 'Thunderbolts*', 2025, 'movie', _p5),
    OrderFilm(617126, 'Les 4 Fantastiques : Premiers Pas', 2025, 'movie', _p6),
  ],
  // Timeline interne (First Avenger 1943, Captain Marvel 1995, puis l'ère moderne).
  chrono: [
    1771, 299537, 1726, 10138, 1724, 10195, 24428, 76338, 68721, 100402, 118340, 283995,
    99861, 102899, 271110, 497698, 284054, 315635, 284052, 284053, 363088, 299536, 299534,
    84958, 91363, 85271, 88396, 566525, 524434, 429617, 634649, 453395, 88329, 92749,
    505642, 92783, 92782, 616037, 894205, 774752, 640146, 447365, 114472, 609681, 122226,
    138501, 533535, 822119, 202555, 986056, 617126,
  ],
);

const _starWars = Universe(
  key: 'starwars', name: 'Star Wars', emoji: '🌌',
  films: [
    OrderFilm(11, 'Épisode IV — Un nouvel espoir', 1977, 'movie', 'Trilogie originale'),
    OrderFilm(1891, 'Épisode V — L\'Empire contre-attaque', 1980, 'movie', 'Trilogie originale'),
    OrderFilm(1892, 'Épisode VI — Le Retour du Jedi', 1983, 'movie', 'Trilogie originale'),
    OrderFilm(1893, 'Épisode I — La Menace fantôme', 1999, 'movie', 'Prélogie'),
    OrderFilm(1894, 'Épisode II — L\'Attaque des clones', 2002, 'movie', 'Prélogie'),
    OrderFilm(1895, 'Épisode III — La Revanche des Sith', 2005, 'movie', 'Prélogie'),
    OrderFilm(12180, 'The Clone Wars', 2008, 'movie', 'Animation'),
    OrderFilm(4194, 'Star Wars : The Clone Wars', 2008, 'tv', 'Série'),
    OrderFilm(60554, 'Star Wars Rebels', 2014, 'tv', 'Série'),
    OrderFilm(140607, 'Épisode VII — Le Réveil de la Force', 2015, 'movie', 'Postlogie'),
    OrderFilm(330459, 'Rogue One', 2016, 'movie', 'Anthologie'),
    OrderFilm(181808, 'Épisode VIII — Les Derniers Jedi', 2017, 'movie', 'Postlogie'),
    OrderFilm(348350, 'Solo', 2018, 'movie', 'Anthologie'),
    OrderFilm(82856, 'The Mandalorian', 2019, 'tv', 'Série'),
    OrderFilm(181812, 'Épisode IX — L\'Ascension de Skywalker', 2019, 'movie', 'Postlogie'),
    OrderFilm(105971, 'The Bad Batch', 2021, 'tv', 'Série'),
    OrderFilm(115036, 'Le Livre de Boba Fett', 2021, 'tv', 'Série'),
    OrderFilm(92830, 'Obi-Wan Kenobi', 2022, 'tv', 'Série'),
    OrderFilm(83867, 'Andor', 2022, 'tv', 'Série'),
    OrderFilm(114461, 'Ahsoka', 2023, 'tv', 'Série'),
  ],
  chrono: [
    1893, 1894, 12180, 4194, 1895, 105971, 348350, 92830, 83867, 60554, 330459,
    11, 1891, 1892, 82856, 115036, 114461, 140607, 181808, 181812,
  ],
);

const _alien = Universe(
  key: 'alien', name: 'Alien', emoji: '👽',
  films: [
    OrderFilm(348, 'Alien, le huitième passager', 1979),
    OrderFilm(679, 'Aliens, le retour', 1986),
    OrderFilm(8077, 'Alien 3', 1992),
    OrderFilm(8078, 'Alien, la résurrection', 1997),
    OrderFilm(70981, 'Prometheus', 2012),
    OrderFilm(126889, 'Alien: Covenant', 2017),
    OrderFilm(945961, 'Alien: Romulus', 2024),
  ],
  chrono: [70981, 126889, 348, 945961, 679, 8077, 8078],
);

const kUniverses = [_marvel, _starWars, _alien];

/// L'univers local contenant ce titre, ou null.
Universe? universeForTmdb(int tmdbId, [String type = 'movie']) {
  if (tmdbId <= 0) return null;
  for (final u in kUniverses) {
    if (u.film(tmdbId, type) != null) return u;
  }
  return null;
}

/// Équivalent local de `/api/universes/for` (repli ancien serveur).
List<UniverseRef> localUniverseRefs(int tmdbId, String type) {
  final out = <UniverseRef>[];
  if (tmdbId <= 0) return out;
  for (final u in kUniverses) {
    final i = u.films.indexWhere((f) => f.tmdbId == tmdbId && f.type == type);
    if (i >= 0) out.add(UniverseRef(id: '', name: u.name, position: i + 1, total: u.films.length, local: u));
  }
  return out;
}
