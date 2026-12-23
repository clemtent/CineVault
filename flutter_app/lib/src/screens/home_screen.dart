import 'dart:async';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../cast.dart';
import '../design/cv_cards.dart';
import '../design/cv_components.dart';
import '../design/cv_rise.dart';
import '../design/cv_media_title.dart';
import '../downloads.dart' show Downloads;
import '../i18n.dart';
import '../models.dart';
import '../now_watching_banner.dart';
import '../radio.dart' show RadioController, RadioStation;
import '../resume_art.dart';
import '../viewing_orders.dart' show UniverseRef;
import 'canal_tv_screen.dart';
import 'catalog_screen.dart';
import 'detail_screen.dart';
import 'discovery_screen.dart';
import 'favorites_screen.dart';
import 'live_recordings.dart';
import 'live_tv_screen.dart';
import 'main_shell.dart' show openRadioScreen, shellBottomInset;
import 'media_menu.dart';
import 'radio_screen.dart' show RadioHomeRow;
import 'search_screen.dart';
import 'series_detail_screen.dart';
import 'tmdb_detail_screen.dart';
import 'tv_guide_screen.dart';
import 'sagas_screen.dart' show showSagaLibrary;
import 'viewing_order_sheet.dart' show showUniverseSheet;

/// ACCUEIL (DESIGN_SYSTEM §5.9, §6.2-6.9, §7) — même ordre de rangées que le web :
/// Billboard → Reprendre (16:9) → Tes radios (épinglées, R2) → Nouveaux épisodes →
/// Nouveautés → Ma liste → Parce que
/// tu as regardé X (2)
/// → Top 10 → Tendances dans ta biblio → Incontournables → Sagas et univers → Séries
/// → 4 à 6 genres (tirage quotidien déterministe, dédoublonnés) → En direct → À demander
/// (toujours la dernière). Sur TV, la reprise reste accessible en tête de page.
///
/// Téléphone / tablette : billboard dans le défilement, barre du haut transparente puis
/// opaque (sans flou), masquée à la descente. TV : billboard FIXE en haut (58 % → 36 %
/// quand le focus descend dans les rangées, il suit alors la carte focalisée), ↑ depuis
/// la 1ʳᵉ rangée le rouvre avec le focus sur Lecture ; pas de barre du haut.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final ScrollController _scroll = ScrollController();
  // Apparition en cascade des premières rangées, à l'ouverture seulement.
  bool _intro = true;
  Timer? _introTimer;
  // La barre du haut et le billboard sont pilotés par ValueNotifier : le défilement ne
  // reconstruit QUE la barre (petit calque), jamais les rangées.
  final ValueNotifier<bool> _barShown = ValueNotifier(true);
  final ValueNotifier<bool> _barSolid = ValueNotifier(false);
  final ValueNotifier<bool> _heroActive = ValueNotifier(true);
  // TV : carte focalisée → zone d'info du billboard (anti-rebond 250 ms).
  final ValueNotifier<CvBillboardItem?> _focusItem = ValueNotifier(null);
  final FocusNode _playNode = FocusNode(debugLabel: 'home-billboard-play');
  final FocusNode _firstResumeNode = FocusNode(debugLabel: 'home-resume-first');
  final FocusNode _rowsNode = FocusNode(debugLabel: 'home-rows', canRequestFocus: false, skipTraversal: true);
  bool _rowsFocused = false;
  Timer? _followDeb;
  double _lastOffset = 0;
  double _heroHeight = 0;

  List<Movie> _essentials = []; // « Incontournables » (TMDB > 7,5 + > 10 k votes, pas vus)
  List<Map<String, dynamic>> _trendMovies = []; // TENDANCES (TMDB, match biblio)
  List<Map<String, dynamic>> _trendShows = [];
  List<Map<String, dynamic>> _universes = []; // Sagas et univers (contrat C7)
  List<Map<String, dynamic>> _newEps = []; // Nouveaux épisodes (/api/home)
  DateTime _extrasAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
    _loadExtras();
    // « Tes radios » (contrat R2) : épingles du compte (copie locale tout de suite, puis
    // le serveur) ; la rangée n'existe que s'il y en a.
    final app = context.read<AppState>();
    final api = app.api;
    if (api != null) {
      RadioController.instance.attach(api, uid: app.user?.id);
      unawaited(RadioController.instance.loadPins());
    }
    _radioPinned = RadioController.instance.pinsN.value.isNotEmpty;
    RadioController.instance.pinsN.addListener(_onRadioPins);
    liveFavsRevision.addListener(_loadLiveFavs);
    // « Mes enregistrements » (TV en direct) : la rangée n'existe que s'il y en a de finis.
    LiveRecordings.instance.addListener(_onRecordings);
    if (api != null) unawaited(LiveRecordings.instance.load(api));
    // « Mes chaînes » : ce qui joue change ; relu toutes les 5 min tant que l'accueil vit.
    _liveTimer = Timer.periodic(const Duration(minutes: 5), (_) { if (_liveFavChannels.isNotEmpty) _loadLiveFavs(); });
  }

  // « Mes chaînes » (TV en direct) : chaînes en favori du compte + émission en cours.
  List<Map<String, dynamic>> _liveFavChannels = [];
  Timer? _liveTimer;
  Future<void> _loadLiveFavs() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    final favs = await api.liveFavorites();
    if (!mounted || favs == null) return; // réseau KO : on garde la rangée affichée
    if (favs.isEmpty) {
      if (_liveFavChannels.isNotEmpty) setState(() => _liveFavChannels = []);
      return;
    }
    final all = await api.liveTvChannels();
    if (!mounted || all.isEmpty) return;
    final byId = {for (final c in all) if (c is Map) '${c['id']}': Map<String, dynamic>.from(c)};
    setState(() => _liveFavChannels = [for (final id in favs) if (byId[id] != null) byId[id]!]);
  }

  void _onRecordings() {
    if (mounted) setState(() {});
  }

  bool _radioPinned = false;
  void _onRadioPins() {
    final bool v = RadioController.instance.pinsN.value.isNotEmpty;
    if (v != _radioPinned && mounted) setState(() => _radioPinned = v);
  }

  @override
  void dispose() {
    RadioController.instance.pinsN.removeListener(_onRadioPins);
    liveFavsRevision.removeListener(_loadLiveFavs);
    LiveRecordings.instance.removeListener(_onRecordings);
    _liveTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _scroll.removeListener(_onScroll);
    _introTimer?.cancel();
    _scroll.dispose();
    _barShown.dispose();
    _barSolid.dispose();
    _heroActive.dispose();
    _focusItem.dispose();
    _playNode.dispose();
    _firstResumeNode.dispose();
    _rowsNode.dispose();
    _followDeb?.cancel();
    super.dispose();
  }

  // Tendances, Incontournables et Sagas : au démarrage, au tirer-pour-rafraîchir et au
  // retour au premier plan (≥ 30 min). Un échec réseau garde ce qui est affiché.
  Future<void> _loadExtras() {
    _extrasAt = DateTime.now();
    return Future.wait([
      _loadEssentials(),
      _loadTrending(),
      _loadUniverses(),
      _loadNewEpisodes(),
      RadioController.instance.loadPins(), // « Tes radios » (changées ailleurs, ex. le web)
      _loadLiveFavs(), // « Mes chaînes » (favoris TV, partagés avec le site)
    ]);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    // « Reprendre » : on a pu regarder sur le web / un autre appareil entre-temps.
    context.read<AppState>().refreshInProgressIfStale();
    if (DateTime.now().difference(_extrasAt) > const Duration(minutes: 30)) _loadExtras();
  }

  Future<void> _loadTrending() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    final d = await api.trending();
    if (!mounted) return;
    final mv = ((d['movies'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final sh = ((d['shows'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    // Réponse vide = le plus souvent un échec réseau : on garde les tendances affichées.
    if (mv.isEmpty && sh.isEmpty && (_trendMovies.isNotEmpty || _trendShows.isNotEmpty)) return;
    setState(() {
      _trendMovies = mv;
      _trendShows = sh;
    });
  }

  Future<void> _loadEssentials() async {
    final app = context.read<AppState>();
    final api = app.api;
    if (api == null) return;
    final l = await api.essentials();
    if (!mounted) return;
    if (l.isEmpty && app.offline) return; // hors ligne = échec réseau, pas « tout est vu »
    setState(() => _essentials = l.map((e) => Movie.fromJson(Map<String, dynamic>.from(e as Map))).toList());
  }

  Future<void> _loadUniverses() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    final l = await api.universes();
    if (!mounted || l == null) return; // null = ancien serveur / réseau : on garde l'actuel
    int n(Map<String, dynamic> u, String k) => ((u['counts'] as Map?)?[k] as num?)?.toInt() ?? 0;
    setState(() => _universes = l.where((u) => n(u, 'in_library') >= 2).take(16).toList());
  }

  Future<void> _loadNewEpisodes() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    final l = await api.homeNewEpisodes();
    if (!mounted || l == null) return; // échec réseau : on garde l'actuel
    setState(() => _newEps = l);
  }

  // ── Défilement : barre du haut (masquée à la descente, opaque après 24 dp) et
  //    rotation du billboard (en pause quand il est à moitié sorti de l'écran). ──
  void _onScroll() {
    if (!_scroll.hasClients) return;
    final off = _scroll.offset;
    var show = _barShown.value;
    if (off <= CvSpace.s10) {
      show = true;
    } else if (off > _lastOffset + CvSpace.s2) {
      show = false;
    } else if (off < _lastOffset - CvSpace.s2) {
      show = true;
    }
    _lastOffset = off;
    _barShown.value = show;
    _barSolid.value = off > CvSpace.s6;
    _heroActive.value = _heroHeight <= 0 || off < _heroHeight * 0.5;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // DÉRIVÉS DU CATALOGUE (APK-HOME-09) : calculés UNE fois par version de la liste
  // (référence `movies` / `series` / `inProgress`) et par jour — plus aucun tri de
  // toute la bibliothèque à chaque notifyListeners (vu, favori, présence, reco…).
  // ═══════════════════════════════════════════════════════════════════════
  List<Movie>? _mRef;
  List<Series>? _sRef;
  List<String>? _mwRef;
  List<InProgress>? _ipRef;
  int _day = -1;
  int _favSig = -1;
  List<Movie> _nouveautes = const [];
  bool _nouveautesRecent = true;
  List<Movie> _topTen = const [];
  bool _topTenByViews = false;
  List<Movie> _favorites = const [];
  List<Series> _favSeries = const [];   // « Ma liste » : séries en favori (C6, Series.favorite)
  List<Series> _topSeries = const [];
  List<MapEntry<String, List<Movie>>> _genreRows = const [];
  List<Object> _heroPool = const []; // Movie | Series
  Map<String, InProgress> _ipByPath = const {};
  Map<String, Movie> _movieByPath = const {};
  Map<String, int> _topRank = const {}; // file_path → rang dans le Top 10 (badge TOP n)

  // NOUVEAU = AJOUTÉ il y a moins de 14 jours (`added_at` ; `cached_at` seulement si le
  // serveur ne l'envoie pas encore — il bouge à chaque réanalyse).
  static bool _recent(Movie m, {int days = 14}) => isRecentEpoch(m.addedTs, days: days);

  void _derive(AppState app) {
    final day = DateTime.now().difference(DateTime(2020)).inDays;
    if (!identical(_ipRef, app.inProgress)) {
      _ipRef = app.inProgress;
      _ipByPath = {for (final ip in app.inProgress) ip.filePath: ip};
    }
    // Signature de « Ma liste » = QUELS films (pas seulement combien) : retirer un favori
    // et en ajouter un autre garde le même compte mais doit rafraîchir la rangée.
    var favSig = 0;
    for (final m in app.movies) {
      if (m.favorite) favSig = Object.hash(favSig, m.filePath);
    }
    for (final s in app.series) {
      if (s.favorite) favSig = Object.hash(favSig, 's:${s.showKey}');
    }
    final moviesChanged = !identical(_mRef, app.movies) || _day != day || !identical(_mwRef, app.mostWatchedPaths);
    final seriesChanged = !identical(_sRef, app.series) || _day != day;
    if (moviesChanged || seriesChanged || favSig != _favSig) {
      _favSig = favSig;
      _favorites = app.favorites;
      _favSeries = app.favoriteSeries;
    }
    if (!moviesChanged && !seriesChanged) return;
    _mRef = app.movies;
    _sRef = app.series;
    _mwRef = app.mostWatchedPaths;
    _day = day;
    int byDay(String a, String b) => cvStableHash('$a|$day').compareTo(cvStableHash('$b|$day'));

    final withImg = app.movies.where((m) => m.hasImage).toList();
    _movieByPath = {for (final m in app.movies) m.filePath: m};
    final byAdded = [...withImg]..sort((a, b) => b.addedTs.compareTo(a.addedTs));

    // Nouveautés : ajoutées il y a moins de 14 jours (sinon les 24 derniers ajouts).
    final fresh = byAdded.where((m) => _recent(m)).take(24).toList();
    _nouveautesRecent = fresh.length >= 6;
    _nouveautes = _nouveautesRecent ? fresh : byAdded.take(24).toList();

    // Top 10 : les plus regardés de la semaine (serveur) ; à défaut les mieux notés
    // parmi les 60 derniers ajouts.
    final mw = app.mostWatchedMovies(limit: 10);
    _topTenByViews = mw.length >= 5;
    _topTen = _topTenByViews
        ? mw
        : ([...byAdded.take(60)]..sort((a, b) => b.voteAverage.compareTo(a.voteAverage))).take(10).toList();
    _topRank = {for (var i = 0; i < _topTen.length; i++) _topTen[i].filePath: i + 1};

    // Billboard : 3 derniers ajouts non vus + 3 bien notés (tirage du jour) + 2 séries.
    final withBd = withImg.where((m) => m.backdropPath.isNotEmpty && m.filePath.isNotEmpty).toList();
    final newest = ([...withBd]..sort((a, b) => b.addedTs.compareTo(a.addedTs)))
        .where((m) => !m.watched)
        .take(3)
        .toList();
    final good = withBd.where((m) => !m.watched && m.voteAverage >= 7.0 && !newest.contains(m)).toList()
      ..sort((a, b) => byDay(a.filePath, b.filePath));
    final goodSeries = app.series.where((s) => s.backdropPath.isNotEmpty && !s.watched && s.voteAverage >= 7.0).toList()
      ..sort((a, b) => byDay(a.showKey, b.showKey));
    final g3 = good.take(3).toList(), s2 = goodSeries.take(2).toList();
    final pool = <Object>[];
    for (var i = 0; i < 3; i++) {
      if (i < newest.length) pool.add(newest[i]);
      if (i < s2.length) pool.add(s2[i]);
      if (i < g3.length) pool.add(g3[i]);
    }
    _heroPool = pool.take(8).toList();

    // Séries (les mieux notées, avec affiche).
    _topSeries = (app.series.where((s) => s.hasImage).toList()..sort((a, b) => b.voteAverage.compareTo(a.voteAverage)))
        .take(20)
        .toList();

    // Genres : 4 à 6 rangées, tirage QUOTIDIEN déterministe, triées par note et
    // dédoublonnées (aucun film déjà montré plus haut en tête de rangée).
    final used = <String>{
      for (final o in _heroPool)
        if (o is Movie) o.filePath,
      ..._nouveautes.take(12).map((m) => m.filePath),
      ..._topTen.map((m) => m.filePath),
    };
    final byGenre = <String, List<Movie>>{};
    for (final m in withImg) {
      for (final g in m.genres) {
        (byGenre[g] ??= <Movie>[]).add(m);
      }
    }
    final genres = byGenre.keys.where((g) => byGenre[g]!.length >= 8).toList()..sort(byDay);
    final rows = <MapEntry<String, List<Movie>>>[];
    for (final g in genres) {
      if (rows.length >= 6) break;
      final list = [...byGenre[g]!]..sort((a, b) => b.voteAverage.compareTo(a.voteAverage));
      final pick = list.where((m) => !used.contains(m.filePath)).take(20).toList();
      if (pick.length < 6) continue;
      used.addAll(pick.take(10).map((m) => m.filePath));
      rows.add(MapEntry(g, pick));
    }
    _genreRows = rows;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // NAVIGATION
  // ═══════════════════════════════════════════════════════════════════════
  void _push(Widget screen) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
  void _openMovie(Movie m) => _push(MovieDetailScreen(movie: m));
  // Retour de la fiche : son « Ma liste » a pu changer → favoris séries resynchronisés
  // (forcé : sans ça, deux fiches ouvertes en moins de 20 s laissaient « Ma liste » en
  // retard ; une seule lecture de /api/series par retour de fiche).
  void _openSeries(Series s) {
    final app = context.read<AppState>();
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: s)))
        .then((_) => app.refreshSeriesFavorites(force: true));
  }

  // Carte tendance : possédée → fiche locale ; absente → fiche TMDB (Demander).
  void _openTrend(Map<String, dynamic> it, bool isShow) {
    final app = context.read<AppState>();
    if (it['in_library'] == true) {
      if (isShow) {
        final key = '${it['show_key'] ?? ''}';
        for (final s in app.series) {
          if (s.showKey == key) return _openSeries(s);
        }
      } else {
        final m = _movieByPath['${it['file_path'] ?? ''}'];
        if (m != null) return _openMovie(m);
      }
    }
    final tid = int.tryParse('${it['tmdb_id']}') ?? 0;
    if (tid > 0) _push(TmdbDetailScreen(tmdbId: tid, mediaType: isShow ? 'tv' : 'movie'));
  }

  // Fiche d'un film reçu sous forme de dictionnaire (reco) : résolu dans la biblio.
  void _openMovieDict(AppState app, Map<String, dynamic> m) {
    final tid = int.tryParse('${m['tmdb_id'] ?? ''}') ?? 0;
    final fp = '${m['file_path'] ?? ''}';
    Movie? mv = fp.isNotEmpty ? _movieByPath[fp] : null;
    if (mv == null && tid > 0) {
      for (final x in app.movies) {
        if (x.tmdbId == tid) {
          mv = x;
          break;
        }
      }
    }
    _openMovie(mv ?? Movie.fromJson(m));
  }

  void _openDiscovery(AppState app) {
    if (app.movies.isEmpty && app.series.isEmpty) return;
    _push(const DiscoveryScreen());
  }

  Future<void> _toggleList(AppState app, Movie m) async {
    await app.toggleFavorite(m);
    if (!mounted) return;
    CvToast.show(context, m.favorite ? tr('Ajouté à Ma liste') : tr('Retiré de Ma liste'),
        kind: CvToastKind.success, action: tr('Annuler'), onAction: () => app.toggleFavorite(m));
  }

  // Menu « ⋯ » de la barre du haut : les actions secondaires (plus de 5 icônes serrées).
  Future<void> _moreMenu(BuildContext anchor, AppState app) async {
    final pick = await CvMenu.show<String>(
      anchor,
      hasSelection: false,
      title: tr('Plus'),
      items: [
        CvMenuItem('discover', tr('Je regarde quoi ?'), icon: Icons.casino_outlined),
        CvMenuItem('list', tr('Ma liste'), icon: Icons.bookmark_border_rounded),
        CvMenuItem('guide', tr('Guide TV'), icon: Icons.live_tv_rounded),
      ],
    );
    if (!mounted || pick == null) return;
    switch (pick.value) {
      case 'discover':
        _openDiscovery(app);
      case 'list':
        _push(const FavoritesScreen());
      case 'guide':
        _push(const TvGuideScreen());
    }
  }

  // ═══════════════════════════════════════════════════════════════════════
  // BILLBOARD : diapos et zone d'info TV
  // ═══════════════════════════════════════════════════════════════════════
  bool _playable(AppState app, String filePath) =>
      !(app.offline || app.serverOffline) || Downloads.instance?.videoPathFor(filePath) != null;

  CvBillboardItem _movieItem(AppState app, Movie mv) {
    final api = app.api!;
    final ip = _ipByPath[mv.filePath];
    final resuming = ip != null && ip.resumeAt > kMinResumeSecs;
    final left = resuming ? cvRemainingLabel(ip.position, ip.duration) : null;
    final ok = mv.filePath.isNotEmpty && _playable(app, mv.filePath);
    return CvBillboardItem(
      id: 'm:${mv.filePath}',
      title: mv.title,
      titleArt: CvMediaTitle(api: api, tmdbId: mv.tmdbId, title: mv.title,
        logoPath: mv.logoPath, maxHeight: CvSpace.s20),
      kicker: _recent(mv) ? tr('Nouveauté · Film') : tr('À la une · Film'),
      posterUrl: api.imageUrl(mv.posterPath, size: 'w780'),
      backdropUrl: api.imageUrl(mv.backdropPath, size: 'w1280'),
      meta: [
        if (mv.year > 0) '${mv.year}',
        if (mv.runtime > 0) cvDurationLabel(mv.runtime),
      ].join(' · '),
      rating: mv.voteAverage,
      tech: mv.quality == '4K' ? const ['4K'] : const [],
      overview: mv.overview,
      playLabel: resuming ? (left == null ? tr('Reprendre') : tr('Reprendre · {left}', {'left': left.toLowerCase()})) : tr('Lecture'),
      onPlay: ok ? () => playMovieSmart(context, mv) : null,
      disabledReason: ok ? null : tr('Indisponible · hors ligne'),
      onInfo: () => _openMovie(mv),
      inList: mv.favorite,
      onToggleList: () => _toggleList(app, mv),
    );
  }

  CvBillboardItem _seriesItem(AppState app, Series s) {
    final api = app.api!;
    InProgress? ip;
    for (final x in app.inProgress) {
      if (x.isEpisode && x.showKey == s.showKey) {
        ip = x;
        break;
      }
    }
    final code = ip == null ? '' : cvEpisodeCode(ip.seasonNumber, ip.episodeNumber);
    final entry = ip;
    return CvBillboardItem(
      id: 's:${s.showKey}',
      title: s.name,
      titleArt: CvMediaTitle(api: api, tmdbId: s.tmdbId, kind: 'tv', title: s.name,
        logoPath: s.logoPath, maxHeight: CvSpace.s20),
      kicker: tr('À la une · Série'),
      posterUrl: api.imageUrl(s.posterPath, size: 'w780'),
      backdropUrl: api.imageUrl(s.backdropPath, size: 'w1280'),
      meta: [
        if (s.year > 0) '${s.year}',
        if (s.numberOfSeasons > 0) trn(s.numberOfSeasons, '{n} saison', '{n} saisons'),
      ].join(' · '),
      rating: s.voteAverage,
      overview: s.overview,
      playLabel: entry == null
          ? tr('Voir la série')
          : (entry.nextEpisode ? tr('Épisode suivant {code}', {'code': code}) : tr('Reprendre {code}', {'code': code})),
      onPlay: entry == null ? () => _openSeries(s) : () => playResumeEntry(context, entry),
      onInfo: () => _openSeries(s),
    );
  }

  CvBillboardItem _resumeItem(AppState app, InProgress ip) {
    final api = app.api!;
    final left = ip.nextEpisode ? null : cvRemainingLabel(ip.position, ip.duration);
    return CvBillboardItem(
      id: 'ip:${ip.filePath}',
      title: ip.title,
      kicker: ip.nextEpisode ? tr('Épisode suivant') : tr('Reprendre'),
      posterUrl: api.imageUrl(ip.posterPath, size: 'w780'),
      backdropUrl: api.imageUrl(ip.backdropPath.isNotEmpty ? ip.backdropPath : ip.posterPath, size: 'w1280'),
      meta: [
        if (ip.isEpisode) cvEpisodeCode(ip.seasonNumber, ip.episodeNumber),
        if (ip.episodeTitle.isNotEmpty) ip.episodeTitle,
        if (left != null) left,
      ].join(' · '),
      playLabel: ip.nextEpisode ? tr('Épisode suivant') : tr('Reprendre la lecture'),
      onPlay: () => playResumeEntry(context, ip),
    );
  }

  CvBillboardItem _dictItem(AppState app, Map<String, dynamic> it) {
    final api = app.api!;
    final va = double.tryParse('${it['vote_average'] ?? 0}') ?? 0;
    final year = '${it['year'] ?? ''}';
    return CvBillboardItem(
      id: 'd:${it['tmdb_id'] ?? it['title']}',
      title: '${it['title'] ?? it['name'] ?? ''}',
      kicker: it['in_library'] == false ? tr('Pas encore dans ta biblio') : '',
      backdropUrl: api.imageUrl('${it['backdrop_path'] ?? it['poster_path'] ?? ''}', size: 'w1280'),
      meta: year.isNotEmpty && year != '0' ? year : '',
      rating: va,
      overview: '${it['overview'] ?? ''}',
    );
  }

  /// Zone d'info TV d'une radio épinglée : station, fréquence · ville, ce qui joue.
  CvBillboardItem _radioItem(RadioStation s) {
    final rc = RadioController.instance;
    final now = rc.isCurrent(s.id) ? rc.now : null;
    return CvBillboardItem(
      id: 'radio:${s.id}',
      title: s.name,
      kicker: tr('Radio · En direct'),
      meta: [
        if (s.subtitle.isNotEmpty) s.subtitle,
        if (now != null && now.known) now.line,
      ].join(' · '),
    );
  }

  /// TV : la carte focalisée devient la zone d'info du billboard (250 ms d'anti-rebond).
  void _follow(CvBillboardItem item) {
    _followDeb?.cancel();
    _followDeb = Timer(CvMotion.focusFollow, () {
      if (mounted) _focusItem.value = item;
    });
  }

  ValueChanged<int>? _follower(bool tv, CvBillboardItem Function(int i) item) =>
      tv ? (i) => _follow(item(i)) : null;

  // ═══════════════════════════════════════════════════════════════════════
  // CARTES
  // ═══════════════════════════════════════════════════════════════════════
  Widget _movieCard(AppState app, Movie mv, double w, {bool? showTitle}) {
    final ip = _ipByPath[mv.filePath];
    return PosterCard(
      // Hors ligne : seuls les films TÉLÉCHARGÉS se lisent → badge NON TÉLÉCHARGÉ sinon.
      cinematic: true,
      titleArt: CvMediaTitle(api: app.api, tmdbId: mv.tmdbId, title: mv.title, logoPath: mv.logoPath, maxHeight: CvCinema.cardLogo),
      rating: mv.voteAverage,
      onPlay: () => playMovieSmart(context, mv),
      playLabel: ip != null && !ip.finished ? tr('Reprendre') : mv.watched ? tr('Revoir') : tr('Regarder'),
      notDownloaded: !_playable(app, mv.filePath),
      imageUrl: app.api!.imageUrl(mv.posterPath.isNotEmpty ? mv.posterPath : mv.backdropPath,
          size: cvPosterSize(context)),
      title: mv.title,
      subtitle: [if (mv.year > 0) '${mv.year}', if (mv.runtime > 0) cvDurationLabel(mv.runtime)].join(' · '),
      width: w,
      quality: mv.quality,
      watched: mv.watched,
      isNew: _recent(mv),
      topRank: _topRank[mv.filePath] ?? 0,
      progress: ip == null || ip.duration <= 0 ? 0 : ip.position / ip.duration,
      showTitle: showTitle,
      onTap: () => _openMovie(mv),
      onLongPress: () => showMediaMenu(context, movie: mv),
    );
  }

  Widget _seriesCard(AppState app, Series s, double w) => PosterCard(
        cinematic: true,
        titleArt: CvMediaTitle(api: app.api, tmdbId: s.tmdbId, kind: 'tv', title: s.name, logoPath: s.logoPath, maxHeight: CvCinema.cardLogo),
        rating: s.voteAverage,
        onPlay: () => _push(SeriesDetailScreen(series: s, startPlayback: true)),
        imageUrl: app.api!.imageUrl(s.posterPath.isNotEmpty ? s.posterPath : s.backdropPath,
            size: cvPosterSize(context)),
        title: s.name,
        subtitle: [if (s.year > 0) '${s.year}', if (s.numberOfSeasons > 0) trn(s.numberOfSeasons, '{n} saison', '{n} saisons')].join(' · '),
        width: w,
        watched: s.watched,
        isNew: s.isNew,
        onTap: () => _openSeries(s),
        onLongPress: () => showMediaMenu(context, series: s),
      );

  Widget _resumeCard(AppState app, InProgress ip, double w, {FocusNode? focusNode}) {
    final next = ip.nextEpisode;
    final p = next || ip.finished
        ? 0.0
        : (ip.duration > 0 ? ip.position / ip.duration : ip.pct / 100);
    String sub;
    if (ip.isEpisode) {
      sub = [cvEpisodeCode(ip.seasonNumber, ip.episodeNumber), if (ip.episodeTitle.isNotEmpty) ip.episodeTitle]
          .join(' · ');
    } else {
      final m = _movieByPath[ip.filePath];
      sub = [if (m != null && m.year > 0) '${m.year}', if (m != null && m.runtime > 0) cvDurationLabel(m.runtime)]
          .join(' · ');
    }
    // Contrat F1 : la frame où l'on s'est arrêté, backdrop pendant le chargement / en repli.
    final art = resumeArt(app.api!, ip);
    return LandscapeCard(
      imageUrl: art.image,
      fallbackImageUrl: art.fallback,
      title: ip.title,
      subtitle: sub,
      remaining: next ? null : cvRemainingLabel(ip.position, ip.duration),
      progress: p,
      badge: next ? tr('Prochain ép.') : null,
      width: w,
      focusNode: focusNode,
      onTap: () => playResumeEntry(context, ip),
      onLongPress: () => showResumeMenu(context, ip),
    );
  }

  Widget _trendCard(AppState app, Map<String, dynamic> it, bool isShow, double w) {
    final owned = it['in_library'] == true;
    final year = int.tryParse('${it['year'] ?? ''}') ?? 0;
    final m = !isShow && owned ? _movieByPath['${it['file_path'] ?? ''}'] : null;
    // Badge TOP n = rang dans NOTRE Top 10 (comme le web), pas le rang TMDB.
    final rank = m == null ? 0 : (_topRank[m.filePath] ?? 0);
    return PosterCard(
      imageUrl: app.api!.imageUrl('${it['poster_path'] ?? ''}', size: cvPosterSize(context)),
      cinematic: true,
      titleArt: CvMediaTitle(api: app.api, tmdbId: int.tryParse('${it['tmdb_id'] ?? it['id'] ?? 0}') ?? 0,
          kind: isShow ? 'tv' : 'movie', title: '${it['title'] ?? it['name'] ?? ''}',
          logoPath: '${it['logo_path'] ?? ''}', maxHeight: CvCinema.cardLogo),
      rating: double.tryParse('${it['vote_average'] ?? 0}') ?? 0,
      onPlay: m == null ? () => _openTrend(it, isShow) : () => playMovieSmart(context, m),
      playLabel: m == null ? tr('Voir la fiche') : tr('Regarder'),
      title: '${it['title'] ?? it['name'] ?? ''}',
      subtitle: year > 0 ? '$year' : null,
      width: w,
      request: !owned,
      topRank: rank,
      watched: m?.watched ?? false,
      onTap: () => _openTrend(it, isShow),
      onLongPress: m == null ? null : () => showMediaMenu(context, movie: m),
    );
  }

  Widget _recoCard(AppState app, Map<String, dynamic> m, double w) {
    final fp = '${m['file_path'] ?? ''}';
    final local = fp.isEmpty ? null : _movieByPath[fp];
    if (local != null) return _movieCard(app, local, w);
    final year = int.tryParse('${m['year'] ?? ''}') ?? 0;
    return PosterCard(
      imageUrl: app.api!.imageUrl('${m['poster_path'] ?? ''}', size: cvPosterSize(context)),
      cinematic: true,
      titleArt: CvMediaTitle(api: app.api, tmdbId: int.tryParse('${m['tmdb_id'] ?? m['id'] ?? 0}') ?? 0,
          title: '${m['title'] ?? ''}', logoPath: '${m['logo_path'] ?? ''}', maxHeight: CvCinema.cardLogo),
      onPlay: () => _openMovieDict(app, m),
      playLabel: tr('Voir la fiche'),
      title: '${m['title'] ?? ''}',
      subtitle: year > 0 ? '$year' : null,
      width: w,
      onTap: () => _openMovieDict(app, m),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════
  // RANGÉES (§5.9)
  // ═══════════════════════════════════════════════════════════════════════
  List<Widget> _rows(BuildContext context, AppState app, CvCardMetrics m, List<InProgress> resume) {
    final out = <Widget>[];
    final tv = m.isTv;
    final api = app.api!;
    final posterH = PosterCard.rowExtent(context, m.cinemaPoster, cinematic: true);
    final landH = LandscapeCard.extent(context, m.landscape);
    final vAlign = tv ? 0.0 : 0.15;
    int idx() => out.length;

    CvRow posterRow(String key, String title, int n, IndexedWidgetBuilder b,
            {VoidCallback? onSeeAll, String? count, ValueChanged<int>? follow}) =>
        CvRow(
          key: ValueKey('home-$key'),
          storageKey: 'home-$key',
          index: idx(),
          title: title,
          count: count,
          itemCount: n,
          itemWidth: m.cinemaPoster,
          itemHeight: posterH,
          seeAllHeight: m.cinemaPoster * 1.5,
          seeAllLabel: onSeeAll == null ? null : tr('Voir tout'),
          onSeeAll: onSeeAll,
          metrics: m,
          verticalAlignment: vAlign,
          onItemFocus: follow,
          itemBuilder: b,
        );

    // 1. Reprendre (16:9)
    if (resume.isNotEmpty) {
      out.add(CvRow(
        key: const ValueKey('home-resume'),
        storageKey: 'home-resume',
        index: idx(),
        title: tv ? tr('Continuer à regarder') : tr('Reprendre'),
        itemCount: resume.length,
        itemWidth: m.landscape,
        itemHeight: landH,
        metrics: m,
        verticalAlignment: vAlign,
        onItemFocus: _follower(tv, (i) => _resumeItem(app, resume[i])),
        itemBuilder: (_, i) => _resumeCard(app, resume[i], m.landscape,
            focusNode: tv && i == 0 ? _firstResumeNode : null),
      ));
    } else if (tv) {
      out.add(Padding(
        key: const ValueKey('home-resume-empty'),
        padding: EdgeInsets.fromLTRB(m.gutter, CvSpace.s3, m.gutter, CvSpace.s4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Continuer à regarder'), style: CvType.titleLg(m.format)),
          const SizedBox(height: CvSpace.s2),
          Row(children: [
            Expanded(child: Text(tr('Aucune lecture en cours'), style: CvType.body(m.format))),
            CvButton.secondary(
              label: tr('Actualiser'),
              icon: Icons.refresh_rounded,
              focusNode: _firstResumeNode,
              onPressed: () => _refreshResume(app),
            ),
          ]),
        ]),
      ));
    }

    // 1 ter. Tes radios (contrat R2) : les 3 radios épinglées au plus, lecture / pause
    //    directe (ce qui joue est relu toutes les 30 s tant que l'accueil est visible).
    if (_radioPinned) {
      out.add(RadioHomeRow(
        key: const ValueKey('home-radios'),
        index: idx(),
        metrics: m,
        verticalAlignment: vAlign,
        onOpenAll: () => openRadioScreen(context),
        onFocusStation: tv ? (RadioStation s) => _follow(_radioItem(s)) : null,
      ));
    }

    // 1 quater. Mes chaînes (TV en direct) : toutes les chaînes en favori, avec l'émission
    //    en cours ; OK = regarder, appui long / Menu = retirer.
    final lf = _liveFavChannels;
    if (lf.isNotEmpty) {
      String onNow(Map ch) => '${liveProgram(ch, 'current_program')?['title'] ?? ''}';
      out.add(CvRow(
        key: const ValueKey('home-live-favs'),
        storageKey: 'home-live-favs',
        index: idx(),
        title: tr('Mes chaînes'),
        itemCount: lf.length,
        itemWidth: m.landscape,
        itemHeight: landH,
        seeAllHeight: m.landscape * 9 / 16,
        seeAllLabel: tr('Toutes les chaînes'),
        onSeeAll: () => _push(const LiveTvScreen()),
        metrics: m,
        verticalAlignment: vAlign,
        onItemFocus: _follower(tv, (i) => CvBillboardItem(
            id: 'livefav:${lf[i]['id']}', title: '${lf[i]['name']}', kicker: tr('TV en direct'), meta: onNow(lf[i]))),
        itemBuilder: (_, i) => LiveChannelCard(
          channel: lf[i],
          width: m.landscape,
          isFav: true,
          onTap: () => playLiveChannel(context, api, lf[i]),
          onLongPress: () => showLiveChannelMenu(context, api, lf[i], true),
        ),
      ));
    }

    // 1 quinquies. Mes enregistrements (TV en direct) : émissions enregistrées et terminées ;
    //    OK = lire (reprise), appui long = menu (depuis le début, supprimer).
    final recs = LiveRecordings.instance.finished;
    if (recs.isNotEmpty) {
      out.add(CvRow(
        key: const ValueKey('home-live-recordings'),
        storageKey: 'home-live-recordings',
        index: idx(),
        title: tr('Mes enregistrements'),
        itemCount: recs.length,
        itemWidth: m.landscape,
        itemHeight: landH,
        seeAllHeight: m.landscape * 9 / 16,
        seeAllLabel: tr('Tous les enregistrements'),
        onSeeAll: () => _push(const LiveTvScreen(initialMode: 'rec')),
        metrics: m,
        verticalAlignment: vAlign,
        onItemFocus: _follower(tv, (i) => CvBillboardItem(
            id: 'liverec:${recs[i]['id']}', title: '${recs[i]['title']}', kicker: tr('Enregistrement'),
            meta: '${recs[i]['channel']} · ${recDay((recs[i]['start'] as num?) ?? 0)}')),
        itemBuilder: (_, i) => RecordingCard(api: api, rec: recs[i], width: m.landscape),
      ));
    }

    // 1 bis. Nouveaux épisodes (16:9, un par série, badge NOUVEL ÉP.) — seulement les
    //    séries encore servies par le catalogue.
    final eps = <(Map<String, dynamic>, Series)>[];
    if (_newEps.isNotEmpty) {
      final byKey = {for (final s in app.series) s.showKey: s};
      for (final e in _newEps) {
        final s = byKey['${e['show_key'] ?? ''}'];
        if (s != null && '${e['file_path'] ?? ''}'.isNotEmpty) eps.add((e, s));
      }
    }
    if (eps.isNotEmpty) {
      int n(Object? v) => int.tryParse('${v ?? ''}') ?? 0;
      out.add(CvRow(
        key: const ValueKey('home-new-episodes'),
        storageKey: 'home-new-episodes',
        index: idx(),
        title: tr('Nouveaux épisodes'),
        itemCount: eps.length,
        itemWidth: m.landscape,
        itemHeight: landH,
        metrics: m,
        verticalAlignment: vAlign,
        onItemFocus: _follower(tv, (i) => _seriesItem(app, eps[i].$2)),
        itemBuilder: (_, i) {
          final e = eps[i].$1, s = eps[i].$2;
          final still = '${e['still_path'] ?? ''}';
          final title = '${e['episode_title'] ?? ''}';
          return LandscapeCard(
            imageUrl: api.imageUrl(
                still.isNotEmpty ? still : (s.backdropPath.isNotEmpty ? s.backdropPath : s.posterPath),
                size: 'w780'),
            title: s.name,
            subtitle: [cvEpisodeCode(n(e['season_number']), n(e['episode_number'])), if (title.isNotEmpty) title]
                .join(' · '),
            badge: tr('Nouvel ép.'),
            width: m.landscape,
            onTap: () => _openSeries(s),
            onLongPress: () => showMediaMenu(context, series: s),
          );
        },
      ));
    }

    // 2. Nouveautés
    final nv = _nouveautes;
    if (nv.isNotEmpty) {
      out.add(posterRow('new', _nouveautesRecent ? tr('Nouveautés') : tr('Ajouts récents'), nv.length,
          (_, i) => _movieCard(app, nv[i], m.cinemaPoster),
          onSeeAll: () => _push(const CatalogScreen(series: false, initialSort: 'Ajout récent', browseAll: true)),
          follow: _follower(tv, (i) => _movieItem(app, nv[i]))));
    }

    // 3. Ma liste (C6) : films PUIS séries en favori pour ce compte.
    final fav = _favorites;
    final favS = _favSeries;
    final nList = fav.length + favS.length;
    if (nList > 0) {
      out.add(posterRow(
          'list',
          tr('Ma liste'),
          nList,
          (_, i) => i < fav.length
              ? _movieCard(app, fav[i], m.cinemaPoster)
              : _seriesCard(app, favS[i - fav.length], m.cinemaPoster),
          count: '$nList',
          onSeeAll: () => _push(const FavoritesScreen()),
          follow: _follower(
              tv, (i) => i < fav.length ? _movieItem(app, fav[i]) : _seriesItem(app, favS[i - fav.length]))));
    }

    // 4. Parce que tu as regardé X (2 rangées au plus)
    var recoShown = 0;
    for (final row in app.recoRows) {
      if (recoShown >= 2) break;
      final mv = ((row['movies'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      if (mv.isEmpty) continue;
      recoShown++;
      out.add(posterRow('reco-${row['seed_title']}', tr('Parce que tu as regardé {title}', {'title': row['seed_title'] ?? ''}), mv.length,
          (_, i) => _recoCard(app, mv[i], m.cinemaPoster),
          follow: _follower(tv, (i) => _dictItem(app, mv[i]))));
    }

    // 5. Top 10 (chiffres en contour or)
    final top = _topTen;
    if (top.length >= 3) {
      out.add(CvRow(
        key: const ValueKey('home-top10'),
        storageKey: 'home-top10',
        index: idx(),
        title: _topTenByViews ? tr('Top 10 de la semaine') : tr('Top 10 des ajouts récents'),
        itemCount: top.length,
        itemWidth: m.top10,
        itemHeight: m.posterHeight,
        metrics: m,
        verticalAlignment: vAlign,
        onItemFocus: _follower(tv, (i) => _movieItem(app, top[i])),
        itemBuilder: (_, i) {
          final mv = top[i];
          final p = _ipByPath[mv.filePath];
          return TopTenCard(
            rank: i + 1,
            posterWidth: m.poster,
            title: mv.title,
            watched: mv.watched,
            progress: p == null || p.duration <= 0 ? 0 : p.position / p.duration,
            imageUrl: api.imageUrl(mv.posterPath.isNotEmpty ? mv.posterPath : mv.backdropPath,
                size: cvPosterSize(context)),
            onTap: () => _openMovie(mv),
            onLongPress: () => showMediaMenu(context, movie: mv),
          );
        },
      ));
    }

    // 6. Tendances dans ta biblio (titres POSSÉDÉS seulement, films et séries mêlés).
    //    Les tendances absentes de la biblio vont dans « À demander », dernière rangée
    //    (même découpage que le web, HOME-13).
    final owned = _trendSplit(true), wanted = _trendSplit(false);
    if (owned.isNotEmpty) {
      out.add(posterRow('trend-owned', tr('Tendances dans ta biblio'), owned.length,
          (_, i) => _trendCard(app, owned[i].$1, owned[i].$2, m.cinemaPoster),
          follow: _follower(tv, (i) => _dictItem(app, owned[i].$1))));
    }

    // 7. Incontournables (note et votes élevés, pas encore vus)
    final ess = _essentials;
    if (ess.isNotEmpty) {
      out.add(posterRow('essentials', tr('Incontournables'), ess.length, (_, i) {
        final local = _movieByPath[ess[i].filePath];
        return _movieCard(app, local ?? ess[i], m.cinemaPoster);
      }, follow: _follower(tv, (i) => _movieItem(app, ess[i]))));
    }

    // 8. Sagas et univers (C7) → feuille « Ordre de visionnage »
    final uv = _universes;
    if (uv.isNotEmpty) {
      int n(Map<String, dynamic> u, String k) => ((u['counts'] as Map?)?[k] as num?)?.toInt() ?? 0;
      out.add(CvRow(
        key: const ValueKey('home-universes'),
        storageKey: 'home-universes',
        index: idx(),
        title: tr('Sagas et univers'),
        itemCount: uv.length,
        onSeeAll: () => showSagaLibrary(context),
        itemWidth: m.landscape,
        itemHeight: landH,
        metrics: m,
        verticalAlignment: vAlign,
        onItemFocus: _follower(
            tv,
            (i) => CvBillboardItem(
                  id: 'u:${uv[i]['id']}',
                  title: '${uv[i]['name'] ?? ''}',
                  kicker: tr('Saga'),
                  backdropUrl: api.imageUrl('${uv[i]['backdrop_path'] ?? ''}', size: 'w1280'),
                  meta: tr('{owned} sur {total} dans ta biblio · {seen} vus', {'owned': n(uv[i], 'in_library'), 'total': n(uv[i], 'total'), 'seen': n(uv[i], 'watched')}),
                )),
        itemBuilder: (_, i) {
          final u = uv[i];
          final total = n(u, 'total'), inLib = n(u, 'in_library'), seen = n(u, 'watched');
          return LandscapeCard(
            imageUrl: api.imageUrl('${u['backdrop_path'] ?? ''}', size: 'w780'),
            title: '${u['name'] ?? ''}',
            subtitle: tr('{owned} sur {total} dans ta biblio', {'owned': inLib, 'total': total}),
            remaining: seen > 0 ? trn(seen, '{n} vu', '{n} vus') : null,
            progress: total > 0 ? seen / total : 0,
            playOnFocus: false,
            width: m.landscape,
            onTap: () => showUniverseSheet(
                context, UniverseRef(id: '${u['id'] ?? ''}', name: '${u['name'] ?? ''}', total: total)),
          );
        },
      ));
    }

    // 9. Séries
    final ser = _topSeries;
    if (ser.isNotEmpty) {
      out.add(posterRow('series', tr('Séries à ne pas manquer'), ser.length, (_, i) => _seriesCard(app, ser[i], m.cinemaPoster),
          onSeeAll: () => _push(const CatalogScreen(series: true, browseAll: true)),
          follow: _follower(tv, (i) => _seriesItem(app, ser[i]))));
    }

    // 10. Genres (tirage du jour)
    for (final e in _genreRows) {
      final list = e.value;
      out.add(posterRow('genre-${e.key}', e.key, list.length, (_, i) => _movieCard(app, list[i], m.cinemaPoster),
          onSeeAll: () => _push(CatalogScreen(series: false, initialGenre: e.key)),
          follow: _follower(tv, (i) => _movieItem(app, list[i]))));
    }

    // 11. En direct (Guide TV, chaînes, Canal)
    final live = <(String, String, IconData, Widget Function())>[
      (tr('Guide TV'), tr('Toutes tes chaînes, heure par heure'), Icons.grid_view_rounded, () => const TvGuideScreen()),
      (tr('TV en direct'), tr('Chaînes françaises et info'), Icons.live_tv_rounded, () => const LiveTvScreen()),
      (tr('Canal CinéVault'), tr('Tes films en continu, par thème'), Icons.theaters_rounded, () => const CanalTvScreen()),
    ];
    out.add(CvRow(
      key: const ValueKey('home-live'),
      storageKey: 'home-live',
      index: idx(),
      title: tr('En direct'),
      itemCount: live.length,
      itemWidth: m.landscape,
      itemHeight: landH,
      metrics: m,
      verticalAlignment: vAlign,
      onItemFocus: _follower(tv, (i) => CvBillboardItem(id: 'live:$i', title: live[i].$1, kicker: tr('En direct'), meta: live[i].$2)),
      itemBuilder: (_, i) => LandscapeCard(
        imageUrl: '',
        title: live[i].$1,
        subtitle: live[i].$2,
        badge: tr('En direct'),
        badgeKind: CvBadgeKind.live,
        fallbackIcon: live[i].$3,
        playOnFocus: false,
        width: m.landscape,
        onTap: () => _push(live[i].$4()),
      ),
    ));

    // 12. À demander (TOUJOURS la dernière rangée) : tendances absentes de la biblio.
    if (wanted.isNotEmpty) {
      out.add(posterRow('trend-request', tr('À demander'), wanted.length,
          (_, i) => _trendCard(app, wanted[i].$1, wanted[i].$2, m.cinemaPoster),
          follow: _follower(tv, (i) => _dictItem(app, wanted[i].$1))));
    }
    return out;
  }

  /// Tendances TMDB possédées ([owned] = true) ou non, films et séries ALTERNÉS
  /// (film, série, film…), 16 au plus ; (dictionnaire, estUneSérie).
  List<(Map<String, dynamic>, bool)> _trendSplit(bool owned) {
    bool keep(Map<String, dynamic> it) => (it['in_library'] == true) == owned;
    final mv = _trendMovies.where(keep).toList(), sh = _trendShows.where(keep).toList();
    final out = <(Map<String, dynamic>, bool)>[];
    for (var i = 0; out.length < 16 && (i < mv.length || i < sh.length); i++) {
      if (i < mv.length) out.add((mv[i], false));
      if (i < sh.length && out.length < 16) out.add((sh[i], true));
    }
    return out;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // CONSTRUCTION
  // ═══════════════════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final f = CvTokens.of(context).format;
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: LayoutBuilder(builder: (context, c) {
        final m = CvCardMetrics.of(context, width: c.maxWidth);
        final resume = app.inProgress.where((entry) => entry.filePath.isNotEmpty && !entry.finished).toList();
        final catalogEmpty = app.movies.isEmpty && app.series.isEmpty;
        if (app.api == null || (app.loadingCatalog && catalogEmpty && resume.isEmpty)) {
          return _skeleton(context, m);
        }
        if (catalogEmpty && resume.isEmpty) {
          return _emptyState(context, app, m);
        }
        _derive(app);
        // Sur TV, la dernière reprise reste sur le premier bouton, y compris lorsque
        // le catalogue et les visuels chargent indépendamment.
        final hero = f.isTv && resume.isNotEmpty
            ? [_resumeItem(app, resume.first)]
            : _heroPool.map((o) => o is Movie ? _movieItem(app, o) : _seriesItem(app, o as Series)).toList();
        final rows = _rows(context, app, m, resume);
        return f.isTv ? _tvLayout(context, app, m, hero, rows) : _touchLayout(context, app, m, hero, rows);
      }),
    );
  }

  bool _refreshingResume = false;

  Future<void> _refreshResume(AppState app) async {
    if (_refreshingResume) return;
    _refreshingResume = true;
    try {
      if (!app.serverReachable) await app.retryConnection();
      await app.refreshInProgress();
      if (!mounted || app.inProgress.isNotEmpty) return;
      CvToast.show(context, app.serverReachable ? tr('Aucune lecture en cours') : tr('Serveur indisponible'),
          kind: app.serverReachable ? CvToastKind.info : CvToastKind.error);
    } finally {
      _refreshingResume = false;
    }
  }

  Widget _offline(AppState app) => (app.offline || app.serverOffline)
      ? CvOfflineBanner(
          message: tr('Hors ligne — seuls les téléchargements sont lisibles'),
          onRetry: app.retryConnection,
          busy: app.reconnecting,
        )
      : const SizedBox.shrink();

  List<Widget> _rising(List<Widget> rows) {
    _introTimer ??= Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _intro = false);
    });
    return [
      for (var i = 0; i < rows.length; i++)
        CvRise(key: rows[i].key, index: i, enabled: _intro, child: rows[i]),
    ];
  }

  // Téléphone et tablette : billboard dans le défilement, barre du haut par-dessus.
  Widget _touchLayout(BuildContext context, AppState app, CvCardMetrics m, List<CvBillboardItem> hero, List<Widget> rows) {
    final size = MediaQuery.sizeOf(context);
    final topPad = MediaQuery.paddingOf(context).top;
    _heroHeight = hero.isEmpty ? 0 : CvSizes.billboardHeight(size, m.format);
    return Stack(children: [
      RefreshIndicator(
        color: CvColors.accent,
        backgroundColor: CvColors.surface2,
        edgeOffset: topPad + CvSizes.topBarHeight(m.format),
        onRefresh: () => Future.wait([app.loadCatalog(), _loadExtras()]),
        child: CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverToBoxAdapter(
              child: hero.isEmpty
                  ? SizedBox(height: topPad + CvSizes.topBarHeight(m.format))
                  : CvBillboard(items: hero, height: _heroHeight, active: _heroActive),
            ),
            SliverToBoxAdapter(child: _offline(app)),
            const SliverToBoxAdapter(child: NowWatchingBanner()),
            SliverList(delegate: SliverChildListDelegate(_rising(rows))),
            SliverToBoxAdapter(child: SizedBox(height: shellBottomInset(context) + CvSpace.rowGap(m.format))),
          ],
        ),
      ),
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: _HomeTopBar(
          shown: _barShown,
          solid: _barSolid,
          gutter: m.gutter,
          onSearch: () => _push(const SearchScreen()),
          onDiscover: () => _openDiscovery(app),
          onMore: (anchor) => _moreMenu(anchor, app),
        ),
      ),
    ]);
  }

  // TV : billboard fixe en haut, rangées dessous ; ↑ depuis la 1ʳᵉ rangée → billboard.
  Widget _tvLayout(BuildContext context, AppState app, CvCardMetrics m, List<CvBillboardItem> hero, List<Widget> rows) {
    final size = MediaQuery.sizeOf(context);
    final reduced = _rowsFocused && hero.isNotEmpty;
    return Column(children: [
      if (hero.isNotEmpty)
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.arrowDown ||
                _firstResumeNode.context == null || !_firstResumeNode.canRequestFocus) {
              return KeyEventResult.ignored;
            }
            _firstResumeNode.requestFocus();
            return KeyEventResult.handled;
          },
          child: CvBillboard(
            items: hero,
            height: CvSizes.billboardHeight(size, m.format, reduced: reduced),
            reduced: reduced,
            focusItem: _focusItem,
            autofocusPlay: true,
            playFocusNode: _playNode,
          ),
        ),
      Expanded(
        child: Focus(
          focusNode: _rowsNode,
          onFocusChange: (has) {
            if (has != _rowsFocused) setState(() => _rowsFocused = has);
            if (!has) {
              _followDeb?.cancel();
              _focusItem.value = null;
            }
          },
          onKeyEvent: _onRowsKey,
          child: CustomScrollView(
            controller: _scroll,
            clipBehavior: Clip.hardEdge,
            slivers: [
              SliverToBoxAdapter(child: _offline(app)),
              const SliverToBoxAdapter(child: NowWatchingBanner()),
              SliverList(delegate: SliverChildListDelegate(rows)),
              SliverToBoxAdapter(child: SizedBox(height: shellBottomInset(context) + CvSpace.tvSafe.bottom)),
            ],
          ),
        ),
      ),
    ]);
  }

  /// TV, ↑ dans les rangées : s'il n'y a plus rien au-dessus DANS les rangées, on rouvre
  /// le billboard (58 %) avec le focus sur Lecture — sinon le parcours par défaut
  /// sauterait vers le rail, en dehors de la colonne.
  KeyEventResult _onRowsKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent || (e.logicalKey != LogicalKeyboardKey.arrowUp &&
        e.logicalKey != LogicalKeyboardKey.pageUp)) { return KeyEventResult.ignored; }
    final pf = FocusManager.instance.primaryFocus;
    if (pf == null || _playNode.context == null) return KeyEventResult.ignored;
    final top = pf.rect.top;
    final above = _rowsNode.traversalDescendants.any((n) => n != pf && n.context != null &&
      n.canRequestFocus && !n.skipTraversal && !n.rect.isEmpty && n.rect.center.dy < top - 2);
    if (above && e.logicalKey != LogicalKeyboardKey.pageUp) return KeyEventResult.ignored;
    setState(() => _rowsFocused = false);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _playNode.requestFocus();
    });
    return KeyEventResult.handled;
  }

  Widget _skeleton(BuildContext context, CvCardMetrics m) {
    final size = MediaQuery.sizeOf(context);
    return ExcludeSemantics(
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        children: [
          CvBillboardSkeleton(height: CvSizes.billboardHeight(size, m.format)),
          const CvRowSkeleton(landscape: true),
          const CvRowSkeleton(),
          const CvRowSkeleton(),
        ],
      ),
    );
  }

  Widget _emptyState(BuildContext context, AppState app, CvCardMetrics m) {
    final failed = app.catalogError || app.serverOffline;
    return SafeArea(
      child: failed
          ? CvError(
              title: tr('Catalogue indisponible'),
              message: tr('Le serveur CinéVault ne répond pas. Vérifie ta connexion, puis réessaie.'),
              onRetry: () => app.serverOffline ? app.retryConnection() : app.loadCatalog(),
            )
          : CvEmpty(
              icon: Icons.video_library_outlined,
              title: tr('Aucun titre pour le moment'),
              message: tr('La bibliothèque est vide. Un administrateur peut lancer un scan dans Paramètres.'),
              actionLabel: tr('Actualiser'),
              actionIcon: Icons.refresh_rounded,
              onAction: () => app.loadCatalog(),
              autofocusAction: m.isTv,
            ),
    );
  }
}

/// Barre du haut de l'accueil (téléphone, tablette) : logo à gauche, 3 actions de 44 dp
/// (Diffuser, Rechercher, Plus ⋯ ; tablette : + « Je regarde quoi ? »). Transparente sur
/// le billboard, OPAQUE (surface-overlay, sans flou) après 24 dp, masquée à la descente et
/// retirée du parcours du focus quand elle est cachée.
class _HomeTopBar extends StatelessWidget {
  const _HomeTopBar({
    required this.shown,
    required this.solid,
    required this.gutter,
    required this.onSearch,
    required this.onDiscover,
    required this.onMore,
  });

  final ValueListenable<bool> shown;
  final ValueListenable<bool> solid;
  final double gutter;
  final VoidCallback onSearch;
  final VoidCallback onDiscover;
  final ValueChanged<BuildContext> onMore;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final top = MediaQuery.paddingOf(context).top;
    final bar = ValueListenableBuilder<bool>(
      valueListenable: solid,
      builder: (context, isSolid, child) => AnimatedContainer(
        duration: CvMotion.of(context, CvMotion.base),
        curve: CvMotion.standard,
        padding: EdgeInsets.only(top: top),
        decoration: BoxDecoration(
          color: isSolid ? CvColors.surfaceOverlay : CvColors.surfaceOverlay.withValues(alpha: 0),
          border: Border(bottom: BorderSide(color: isSolid ? CvColors.stroke1 : CvColors.stroke1.withValues(alpha: 0))),
        ),
        child: child,
      ),
      child: SizedBox(
        height: CvSizes.topBarHeight(f),
        child: Row(children: [
          SizedBox(width: gutter),
          Semantics(
            label: 'CinéVault',
            header: true,
            child: Image.asset('assets/cinevault-mark.png', height: CvSizes.iconXl - 4),
          ),
          const SizedBox(width: CvSpace.s2),
          Expanded(
            child: ExcludeSemantics(
              child: Text('CinéVault', maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
            ),
          ),
          if (!f.isPhone) ...[
            CvIconButton(icon: Icons.casino_outlined, tooltip: tr('Je regarde quoi ?'), round: false, onImage: true, onPressed: onDiscover),
            const SizedBox(width: CvSpace.s1),
          ],
          AnimatedBuilder(
            animation: CastController.instance,
            builder: (context, _) => CvIconButton(
              icon: CastController.instance.casting ? Icons.cast_connected_rounded : Icons.cast_rounded,
              tooltip: CastController.instance.casting ? tr('Diffusion en cours') : tr('Diffuser sur un écran'),
              round: false,
              onImage: true,
              onPressed: () => CastController.instance.casting
                  ? Navigator.of(context).push(NowCastingScreen.route())
                  : showCastPicker(context),
            ),
          ),
          const SizedBox(width: CvSpace.s1),
          CvIconButton(icon: Icons.search_rounded, tooltip: tr('Rechercher'), round: false, onImage: true, onPressed: onSearch),
          const SizedBox(width: CvSpace.s1),
          Builder(
            builder: (anchor) => CvIconButton(
              icon: Icons.more_horiz_rounded,
              tooltip: tr('Plus'),
              round: false,
              onImage: true,
              onPressed: () => onMore(anchor),
            ),
          ),
          SizedBox(width: gutter - CvSpace.s2),
        ]),
      ),
    );
    return ValueListenableBuilder<bool>(
      valueListenable: shown,
      builder: (context, show, child) => Stack(children: [
        // Barre masquée à la descente : un voile opaque reste SOUS la barre d'état, sinon
        // l'heure et les icônes système se posaient directement sur les affiches.
        if (top > 0)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: top,
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: show ? 0 : 1,
                duration: CvMotion.of(context, CvMotion.base),
                curve: CvMotion.standard,
                child: const ColoredBox(color: CvColors.surfaceOverlay),
              ),
            ),
          ),
        IgnorePointer(
          ignoring: !show,
          child: ExcludeFocus(
            excluding: !show,
            child: AnimatedSlide(
              offset: show ? Offset.zero : const Offset(0, -1),
              duration: CvMotion.of(context, CvMotion.base),
              curve: show ? CvMotion.standard : CvMotion.exit,
              child: child,
            ),
          ),
        ),
      ]),
      child: bar,
    );
  }
}
