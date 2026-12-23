import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app_state.dart';
import '../design/cv_cards.dart';
import '../design/cv_components.dart';
import '../design/cv_media_title.dart';
import '../design/cv_glass_surface.dart';
import '../design/cv_tv_navigation.dart' show CvTvNavigation;
import '../downloads.dart' show Downloads;
import '../i18n.dart';
import '../models.dart';
import '../resume_art.dart';
import 'detail_screen.dart';
import 'main_shell.dart' show shellBottomInset;
import 'media_menu.dart';
import 'search_screen.dart';
import 'series_detail_screen.dart';
import 'watched_screen.dart';

/// CATALOGUE Films / Séries (DESIGN_SYSTEM §4.3, §6.6-6.8).
///
/// En-tête ÉPINGLÉ et OPAQUE (titre `headline` + « 1 597 titres » + Trier + Filtres +
/// Recherche, puis la barre de chips) : plus rien ne passe par-dessus les affiches.
/// « À la une » = rangées (Reprendre 16:9, Nouveautés, Ma liste, genres, Déjà vu) ;
/// « Tous » ou un genre = GRILLE plein écran (formule §4.3 : 3 → 9 colonnes, TV 5)
/// triée (Ajout récent, Mieux notés, Année, A → Z) et filtrée. Plus de colonne de 360 dp
/// en « split-view » : un titre ouvre sa fiche plein écran (APK-HOME-08).
/// Les séries ont enfin leurs genres, leurs nouveautés et le tri (facettes serveur).
class CatalogScreen extends StatefulWidget {
  final bool series; // true = séries, false = films
  /// Page poussée depuis l'accueil (« Tout voir ») : genre ou tri de départ.
  final String? initialGenre;
  final String? initialSort;
  final bool browseAll;
  const CatalogScreen({
    super.key,
    required this.series,
    this.initialGenre,
    this.initialSort,
    this.browseAll = false,
  });
  @override
  State<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends State<CatalogScreen> {
  final _scroll = ScrollController();
  final _pageFocus = FocusNode(canRequestFocus: false, skipTraversal: true);
  final _spotlightPlay = FocusNode(debugLabel: 'catalog-billboard-play');

  @override
  void dispose() {
    _scroll.dispose(); _pageFocus.dispose(); _spotlightPlay.dispose(); super.dispose();
  }

  KeyEventResult _tvKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || (event.logicalKey != LogicalKeyboardKey.arrowUp &&
        event.logicalKey != LogicalKeyboardKey.pageUp)) { return KeyEventResult.ignored; }
    final focused = FocusManager.instance.primaryFocus;
    if (focused == null || !_scroll.hasClients) return KeyEventResult.ignored;
    final above = _pageFocus.traversalDescendants.any((n) => n != focused && n.context != null &&
      n.canRequestFocus && !n.skipTraversal && !n.rect.isEmpty && n.rect.center.dy < focused.rect.top - 2);
    if (above && event.logicalKey != LogicalKeyboardKey.pageUp) return KeyEventResult.ignored;
    if (_scroll.offset <= 1) return KeyEventResult.ignored;
    // Déjà sur la rangée de boutons du billboard (ex. « Plus d’infos ») : on remonte
    // la page sans déplacer le focus vers « Lecture ».
    final inHero = _spotlightPlay.context != null && !_spotlightPlay.rect.isEmpty &&
        (focused.rect.center.dy - _spotlightPlay.rect.center.dy).abs() < 8;
    _scroll.animateTo(0, duration: CvMotion.base, curve: CvMotion.standard).then((_) {
      if (!mounted) return;
      if (inHero && focused.context != null && focused.canRequestFocus) { focused.requestFocus(); return; }
      if (_spotlightPlay.context != null) { _spotlightPlay.requestFocus(); return; }
      final nodes = _pageFocus.traversalDescendants.where((n) => n.canRequestFocus && !n.skipTraversal &&
        n.context != null && !n.rect.isEmpty).toList()..sort((a, b) => a.rect.top.compareTo(b.rect.top));
      if (nodes.isNotEmpty) nodes.first.requestFocus();
    });
    return KeyEventResult.handled;
  }
  // Vue : _kHome (rangées), _kAll (grille complète) ou un nom de genre (grille filtrée).
  static const String _kHome = '\u0000home';
  static const String _kAll = '\u0000all';
  static const List<String> _sorts = ['Ajout récent', 'Mieux notés', 'Année', 'A → Z'];
  static const _trackFilters = {
    'vfq': 'Audio québécois (VFQ)',
    'french_subtitles': 'Sous-titres français intégrés',
    'dolby_vision': 'Dolby Vision',
    'surround': 'Son 5.1 ou plus',
    '4k_hdr': '4K HDR',
  };
  static const _sortKeys = {'Ajout récent': 'recent', 'Mieux notés': 'rating', 'Année': 'year', 'A → Z': 'az'};

  late String _view;
  late String _sort;
  // Filtres avancés
  int _year = 0; // 0 = toutes
  double _minRating = 0;
  String _fQuality = 'Toutes'; // films seulement
  String _fWatched = 'Tous'; // Tous / Non vus / Vus
  int _maxRuntime = 0;
  int _decade = 0;
  String _titleQuery = '';
  String _source = '';
  bool _cinema = false;
  final _tracks = <String>{};
  final _matchingPaths = <String>{};
  int _scanSeq = 0, _scanDone = 0, _scanTotal = 0, _scanUnavailable = 0;
  bool _scanning = false, _scanPaused = false, _scanError = false;

  bool get _filtersActive =>
      _year > 0 || _decade > 0 || _minRating > 0 || _titleQuery.isNotEmpty ||
      (!widget.series && (_fQuality != 'Toutes' || _maxRuntime > 0 || _tracks.isNotEmpty || _source.isNotEmpty)) ||
      _fWatched != 'Tous';
  bool get _standalone => widget.initialGenre != null || widget.initialSort != null || widget.browseAll;

  @override
  void initState() {
    super.initState();
    _view = widget.initialGenre ?? (widget.browseAll || widget.initialSort != null ? _kAll : _kHome);
    _sort = _sorts.contains(widget.initialSort) ? widget.initialSort! : 'Ajout récent';
    SharedPreferences.getInstance().then((prefs) {
      if (mounted && (prefs.getBool('cv_catalog_cinema') ?? false)) setState(() => _cinema = true);
    });
  }

  void _clearFilterValues() {
    _year = _decade = _maxRuntime = 0;
    _minRating = 0;
    _fQuality = 'Toutes';
    _fWatched = 'Tous';
    _titleQuery = _source = '';
    _tracks.clear();
  }

  void _resetFilters() {
    setState(_clearFilterValues);
    _scanTracks();
  }

  void _toggleLayout() {
    setState(() => _cinema = !_cinema);
    SharedPreferences.getInstance().then((prefs) => prefs.setBool('cv_catalog_cinema', _cinema));
  }

  bool _yearMatches(int year) => (_year == 0 || _year == year) &&
      (_decade == 0 || (_decade == 1 ? year > 0 && year < 1990 : year >= _decade && year < _decade + 10));

  bool _titleMatches(String title) => _titleQuery.toLowerCase().split(RegExp(r'\s+'))
      .every((part) => title.toLowerCase().contains(part));

  bool _movieMatches(Movie movie, AppState app) =>
      (_view == _kAll || _view == _kHome || movie.genres.contains(_view)) &&
      _yearMatches(movie.year) && movie.voteAverage >= _minRating && _titleMatches(movie.title) &&
      (_source.isEmpty || movie.sourceName == _source) &&
      (_fQuality == 'Toutes' || movie.quality == _fQuality) &&
      (_fWatched != 'Vus' || movie.watched) && (_fWatched != 'Non vus' || !movie.watched) &&
      (_fWatched != 'En cours' || app.inProgress.any((item) => item.filePath == movie.filePath && !item.finished)) &&
      (_maxRuntime == 0 || movie.runtime > 0 && movie.runtime < _maxRuntime);

  Future<void> _scanTracks() async {
    final app = context.read<AppState>();
    final api = app.api;
    final sequence = ++_scanSeq;
    final flags = Set<String>.of(_tracks);
    final paths = flags.isEmpty || api == null ? <String>[] :
        _fAll.where((movie) => _movieMatches(movie, app)).map((movie) => movie.filePath).where((p) => p.isNotEmpty).toList();
    final userId = app.user?.id;
    bool current() => mounted && sequence == _scanSeq && app.user?.id == userId;
    setState(() {
      _scanDone = _scanUnavailable = 0;
      _scanTotal = paths.length;
      _matchingPaths.clear();
      _scanError = _scanPaused = false;
      _scanning = paths.isNotEmpty;
      _gridKey = null;
    });
    if (api == null || paths.isEmpty) return;
    try {
      for (var offset = 0; offset < paths.length && current(); offset += 48) {
        final batch = paths.sublist(offset, math.min(paths.length, offset + 48));
        int? cursor = 0;
        while (cursor != null && current()) {
          final result = await api.catalogueTracks(batch, flags, cursor);
          if (!current()) return;
          cursor = (result['next_cursor'] as num?)?.toInt();
          final wait = (result['retry_after'] as num?)?.toInt() ?? 0;
          setState(() {
            _matchingPaths.addAll((result['matches'] as List).whereType<String>());
            _scanDone = offset + (cursor ?? batch.length);
            _scanUnavailable += (result['unchecked'] as num?)?.toInt() ?? 0;
            _scanPaused = wait > 0;
            _gridKey = null;
          });
          if (wait > 0) await Future<void>.delayed(Duration(seconds: wait));
        }
      }
    } catch (_) {
      if (current()) setState(() => _scanError = true);
    } finally {
      if (current()) setState(() => _scanning = false);
    }
  }

  Map<String, dynamic> _pinnedSpec(String name) => {
    'name': name,
    'kind': widget.series ? 'show' : 'movie',
    'sort': _sortKeys[_sort],
    'filters': {
      'genre': _view == _kHome || _view == _kAll ? '' : _view,
      'year': _year, 'decade': _decade, 'minRating': _minRating.toInt(),
      'quality': _fQuality == 'Toutes' ? '' : _fQuality,
      'watched': const {'Vus': 'watched', 'Non vus': 'unwatched', 'En cours': 'inprogress'}[_fWatched],
      'tracks': _tracks.toList(), 'maxRuntime': _maxRuntime, 'search': _titleQuery, 'source': _source,
    },
  };

  void _restorePin(Map<String, dynamic> pin) {
    final f = pin['filters'] as Map? ?? const {};
    setState(() {
      _view = f['genre'] as String? ?? _kAll;
      _sort = _sortKeys.entries.where((entry) => entry.value == pin['sort']).firstOrNull?.key ?? 'A → Z';
      _year = (f['year'] as num?)?.toInt() ?? 0;
      _decade = (f['decade'] as num?)?.toInt() ?? 0;
      _minRating = (f['minRating'] as num?)?.toDouble() ?? 0;
      _maxRuntime = (f['maxRuntime'] as num?)?.toInt() ?? 0;
      _fQuality = f['quality'] as String? ?? 'Toutes';
      _fWatched = const {'watched': 'Vus', 'unwatched': 'Non vus', 'inprogress': 'En cours'}[f['watched']] ?? 'Tous';
      _titleQuery = f['search'] as String? ?? '';
      _source = f['source'] as String? ?? '';
      _tracks..clear()..addAll((f['tracks'] as List? ?? const []).whereType<String>());
    });
    _scanTracks();
  }

  Future<void> _openPins() async {
    final app = context.read<AppState>();
    final api = app.api;
    final user = app.user?.id;
    if (api == null || user == null) return;
    final kind = widget.series ? 'show' : 'movie';
    try {
      final pins = (await api.catalogueSearches(user)).where((p) => p['kind'] == kind).toList();
      if (!mounted || app.user?.id != user) return;
      final selected = await CvSheet.show<Map<String, dynamic>>(
        context, title: tr('Recherches épinglées'),
        builder: (ctx) => StatefulBuilder(builder: (ctx, updateSheet) => Column(
          mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (pins.isEmpty) Text(tr('Épingle une recherche depuis les filtres.')),
            for (final pin in pins) Row(children: [
              Expanded(child: CvButton.secondary(label: '${pin['name']}', onPressed: () => Navigator.pop(ctx, pin))),
              CvIconButton(icon: Icons.delete_outline_rounded, tooltip: tr('Retirer {name}', {'name': '${pin['name']}'}), onPressed: () async {
                try {
                  await api.catalogueSearches(user, remove: '${pin['id']}');
                  if (ctx.mounted) updateSheet(() => pins.remove(pin));
                } catch (_) {
                  if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(tr('Impossible de retirer la recherche.'))));
                }
              }),
            ]),
          ],
        )),
      );
      if (mounted && selected != null && app.user?.id == user) _restorePin(selected);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Recherches épinglées indisponibles.'))));
    }
  }

  // ═══════════════════════════════════════════════════════════════════════
  // DÉRIVÉS MÉMOÏSÉS (APK-HOME-09) : rien n'est re-trié tant que la liste, la vue,
  // le tri ou les filtres ne changent pas.
  // ═══════════════════════════════════════════════════════════════════════
  List<Movie>? _fRef;
  List<Movie> _fAll = const [];
  List<Movie> _fNew = const [];
  bool _fNewRecent = true;
  List<String> _fGenres = const [];
  Map<String, List<Movie>> _fGenreRows = const {};
  Object? _gridKey;
  List<Object> _grid = const [];

  List<Series>? _sRef;
  List<Series> _sAll = const [];
  Map<String, Map<String, dynamic>>? _facets; // show_key → genres, cached_at, favorite
  Object? _facetsFor;
  bool _facetsLoading = false;
  List<String> _sGenres = const [];
  Map<String, List<Series>> _sGenreRows = const {};
  List<Series> _sNew = const [];
  List<Series> _sTop = const [];
  List<Series> _sFav = const [];

  static DateTime? _date(String s) => s.isEmpty ? null : DateTime.tryParse(s);
  static bool _recentDate(String s) {
    final d = _date(s);
    return d != null && DateTime.now().difference(d).inDays < 14;
  }

  List<String> _topGenres(Iterable<List<String>> genreLists, {int min = 5}) {
    final count = <String, int>{};
    for (final gl in genreLists) {
      for (final g in gl) {
        count[g] = (count[g] ?? 0) + 1;
      }
    }
    final e = count.entries.where((x) => x.value >= min).toList()..sort((a, b) => b.value.compareTo(a.value));
    return e.take(14).map((x) => x.key).toList();
  }

  void _deriveFilms(List<Movie> movies) {
    if (identical(_fRef, movies)) return;
    _fRef = movies;
    _gridKey = null;
    _fAll = movies.where((m) => m.hasImage).toList();
    _fGenres = _topGenres(_fAll.map((m) => m.genres));
    final byAdded = _fAll.where((m) => m.cachedAt.isNotEmpty).toList()..sort((a, b) => b.cachedAt.compareTo(a.cachedAt));
    final fresh = byAdded.where((m) => _recentDate(m.cachedAt)).take(20).toList();
    _fNewRecent = fresh.length >= 6;
    _fNew = _fNewRecent ? fresh : byAdded.take(20).toList();
    _fGenreRows = {
      for (final g in _fGenres)
        g: (_fAll.where((m) => m.genres.contains(g)).toList()..sort((a, b) => b.voteAverage.compareTo(a.voteAverage)))
            .take(18)
            .toList(),
    };
  }

  List<String> _sGenresOf(Series s) => ((_facets?[s.showKey]?['genres'] as List?) ?? const []).cast<String>();
  String _sAdded(Series s) => '${_facets?[s.showKey]?['cached_at'] ?? ''}';

  void _deriveSeries(List<Series> series) {
    final facetsChanged = !identical(_facetsFor, _facets);
    if (identical(_sRef, series) && !facetsChanged) return;
    _sRef = series;
    _facetsFor = _facets;
    _gridKey = null;
    _sAll = series.where((s) => s.hasImage).toList();
    _sTop = ([..._sAll]..sort((a, b) => b.voteAverage.compareTo(a.voteAverage))).take(20).toList();
    if (_facets == null) {
      _sGenres = const [];
      _sGenreRows = const {};
      _sNew = const [];
      _sFav = const [];
      return;
    }
    _sGenres = _topGenres(_sAll.map(_sGenresOf), min: 3);
    _sGenreRows = {
      for (final g in _sGenres)
        g: (_sAll.where((s) => _sGenresOf(s).contains(g)).toList()
              ..sort((a, b) => b.voteAverage.compareTo(a.voteAverage)))
            .take(18)
            .toList(),
    };
    _sNew = (_sAll.where((s) => _sAdded(s).isNotEmpty).toList()..sort((a, b) => _sAdded(b).compareTo(_sAdded(a))))
        .take(18)
        .toList();
    _sFav = _sAll.where((s) => _facets?[s.showKey]?['favorite'] == true).toList();
  }

  Future<void> _loadFacets(AppState app) async {
    if (_facetsLoading || app.api == null) return;
    _facetsLoading = true;
    final f = await app.api!.seriesFacets();
    _facetsLoading = false;
    if (!mounted || f == null) return;
    setState(() => _facets = f);
  }

  List<Series>? _facetsTriedFor;

  // « Ma liste » et « Déjà vu » mémoïsés (APK-HOME-09) : app.favorites et
  // app.watchedMovies refiltrent (et retrient) TOUTE la biblio à chaque appel.
  Object? _listsKey;
  List<Movie> _fFav = const [];
  List<Movie> _fSeen = const [];
  List<Series> _sSeen = const [];

  void _deriveLists(AppState app, int watchedSig) {
    var favSig = 0;
    if (!widget.series) {
      for (final m in app.movies) {
        if (m.favorite) favSig = Object.hash(favSig, m.filePath);
      }
    }
    final key = Object.hash(widget.series ? app.series : app.movies, watchedSig, favSig);
    if (key == _listsKey) return;
    _listsKey = key;
    if (widget.series) {
      _sSeen = app.watchedSeries;
    } else {
      _fFav = app.favorites;
      _fSeen = app.watchedMovies;
    }
  }

  int _cmpMovie(Movie a, Movie b) => switch (_sort) {
        'Mieux notés' => b.voteAverage.compareTo(a.voteAverage),
        'Année' => b.year.compareTo(a.year),
        'A → Z' => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        _ => b.cachedAt.compareTo(a.cachedAt),
      };

  int _cmpSeries(Series a, Series b) => switch (_sort) {
        'Mieux notés' => b.voteAverage.compareTo(a.voteAverage),
        'Année' => b.year.compareTo(a.year),
        'A → Z' => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        _ => _facets == null ? b.year.compareTo(a.year) : _sAdded(b).compareTo(_sAdded(a)),
      };

  /// Grille courante (mémoïsée par vue + tri + filtres + nombre de « vus »).
  List<Object> _gridItems(AppState app, int watchedSig) {
    final key = Object.hash(widget.series ? _sRef : _fRef, _facets, _view, _sort, _year, _minRating, _fQuality,
        _fWatched, _titleQuery, _source, _decade, _maxRuntime, Object.hashAll(_tracks), watchedSig);
    if (key == _gridKey) return _grid;
    _gridKey = key;
    if (widget.series) {
      var l = _view == _kAll || _view == _kHome ? [..._sAll] : _sAll.where((s) => _sGenresOf(s).contains(_view)).toList();
      l = l.where((s) {
        if (!_yearMatches(s.year) || !_titleMatches(s.name)) return false;
        if (_minRating > 0 && s.voteAverage < _minRating) return false;
        if (_fWatched == 'Vus' && !s.watched) return false;
        if (_fWatched == 'Non vus' && s.watched) return false;
        return true;
      }).toList()
        ..sort(_cmpSeries);
      _grid = l;
    } else {
      final l = _fAll.where((m) => _movieMatches(m, app) && (_tracks.isEmpty || _matchingPaths.contains(m.filePath))).toList()
        ..sort(_cmpMovie);
      _grid = l;
    }
    return _grid;
  }

  // ═══════════════════════════════════════════════════════════════════════
  // ACTIONS
  // ═══════════════════════════════════════════════════════════════════════
  void _push(Widget screen) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
  void _openMovie(Movie m) => _push(MovieDetailScreen(movie: m));
  void _openSeries(Series s) => _push(SeriesDetailScreen(series: s));

  Future<void> _pickSort(BuildContext anchor) async {
    final pick = await CvMenu.show<String>(
      anchor,
      title: tr('Trier'),
      selected: _sort,
      items: [
        for (final s in _sorts)
          CvMenuItem(s, tr(s),
              icon: switch (s) {
                'Mieux notés' => Icons.star_outline_rounded,
                'Année' => Icons.calendar_today_rounded,
                'A → Z' => Icons.sort_by_alpha_rounded,
                _ => Icons.schedule_rounded,
              }),
      ],
    );
    if (!mounted || pick == null) return;
    setState(() {
      _sort = pick.value;
      if (_view == _kHome) _view = _kAll; // trier = parcourir tout le catalogue
    });
  }

  Future<void> _openFilters(List<int> years, List<String> quals) async {
    final app = context.read<AppState>();
    final user = app.user?.id;
    await CvSheet.show<void>(
      context,
      title: tr('Filtres'),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final f = CvTokens.of(ctx).format;
        void upd(VoidCallback fn) {
          setState(fn);
          setSheet(() {});
        }

        Widget label(String t) => Padding(
              padding: const EdgeInsets.only(top: CvSpace.s4, bottom: CvSpace.s2),
              child: Text(t.toUpperCase(), style: CvType.overline(f)),
            );
        Widget chips<T>(List<(T, String)> opts, T value, ValueChanged<T> on) => Wrap(
              spacing: CvSpace.s2,
              runSpacing: CvSpace.s2,
              children: [
                for (final o in opts) CvChip(label: o.$2, selected: o.$1 == value, onSelected: (_) => upd(() => on(o.$1))),
              ],
            );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (user != null)
              CvButton.secondary(label: tr('Recherches épinglées'), icon: Icons.push_pin_outlined,
                onPressed: _openPins),
            label(tr('Titre')),
            TextFormField(
              initialValue: _titleQuery,
              decoration: InputDecoration(hintText: tr('Chercher dans le catalogue')),
              onChanged: (value) => setState(() => _titleQuery = value.trim()),
            ),
            label(tr('Année')),
            // Menu v3 (§6.14, remplace GlassDropdown) : la liste des années passe en feuille
            // sur téléphone et TV dès qu'elle dépasse 5 entrées.
            Builder(
              builder: (anchor) => CvButton.secondary(
                label: _year > 0 ? '$_year' : tr('Toutes les années'),
                icon: Icons.calendar_today_rounded,
                size: CvButtonSize.sm,
                onPressed: () async {
                  final pick = await CvMenu.show<int>(
                    anchor,
                    title: tr('Année'),
                    selected: _year,
                    items: [CvMenuItem(0, tr('Toutes')), for (final y in years) CvMenuItem(y, '$y')],
                  );
                  if (pick != null && ctx.mounted && mounted) upd(() => _year = pick.value);
                },
              ),
            ),
            label(tr('Note minimale')),
            chips<double>([
              (0.0, tr('Toutes')),
              for (final n in [5.0, 6.0, 7.0, 8.0]) (n, '${n.toInt()}+ ★'),
            ], _minRating, (v) => _minRating = v),
            if (quals.isNotEmpty) ...[
              label(tr('Qualité')),
              chips<String>([('Toutes', tr('Toutes')), ...quals.map((q) => (q, q))], _fQuality, (v) => _fQuality = v),
            ],
            if (!widget.series) ...[
              label(tr('Durée')),
              chips<int>([(0, tr('Toutes')), (90, tr('Moins de 90 min')), (120, tr('Moins de 2 h'))],
                  _maxRuntime, (value) => _maxRuntime = value),
              label(tr('Pistes et image du fichier')),
              Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
                for (final filter in _trackFilters.entries)
                  CvChip(
                    label: tr(filter.value), selected: _tracks.contains(filter.key),
                    onSelected: (selected) => upd(() {
                      if (selected) { _tracks.add(filter.key); } else { _tracks.remove(filter.key); }
                    }),
                  ),
              ]),
            ],
            label(CvLang.isEn ? 'Watch status' : tr('Visionnage')),
            chips<String>([('Tous', tr('Tous')), ('Non vus', tr('Non vus')), ('Vus', tr('Vus'))], _fWatched,
                (v) => _fWatched = v),
            const SizedBox(height: CvSpace.s6),
            if (user != null)
              TextFormField(
                decoration: InputDecoration(labelText: tr('Nom de la recherche'), suffixIcon: const Icon(Icons.push_pin_outlined)),
                maxLength: 80,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (value) async {
                  final name = value.trim();
                  if (name.isEmpty || app.user?.id != user) return;
                  try {
                    await app.api!.catalogueSearches(user, pin: _pinnedSpec(name));
                    if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(tr('Recherche épinglée.'))));
                  } catch (_) {
                    if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(tr('Impossible d’épingler la recherche.'))));
                  }
                },
              ),
            Wrap(alignment: WrapAlignment.end, spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
              if (_filtersActive)
                CvButton.ghost(
                  label: tr('Effacer les filtres'),
                  icon: Icons.close_rounded,
                  onPressed: () => upd(_clearFilterValues),
                ),
              CvButton.accent(label: tr('Voir les résultats'), onPressed: () => Navigator.of(ctx).pop()),
            ]),
          ],
        );
      }),
    );
    if (!mounted) return;
    if (_filtersActive && _view == _kHome) setState(() => _view = _kAll);
    _scanTracks();
  }

  // ═══════════════════════════════════════════════════════════════════════
  // CONSTRUCTION
  // ═══════════════════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    if (widget.series) {
      // Facettes relues UNE fois par version de la liste des séries (même en cas
      // d'échec : pas de nouvelle requête à chaque image).
      if (!identical(_facetsTriedFor, app.series)) {
        _facetsTriedFor = app.series;
        if (app.series.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _loadFacets(app);
          });
        }
      }
      _deriveSeries(app.series);
    } else {
      _deriveFilms(app.movies);
    }
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: LayoutBuilder(builder: (context, c) {
        final m = CvCardMetrics.of(context, width: c.maxWidth);
        return _body(context, app, m);
      }),
    );
  }

  Widget _body(BuildContext context, AppState app, CvCardMetrics m) {
    final f = m.format;
    final series = widget.series;
    final total = series ? _sAll.length : _fAll.length;
    final genres = series ? _sGenres : _fGenres;
    final loading = app.loadingCatalog && total == 0;
    // Signature des « vus » = QUELS titres (un compte seul raterait « vu A, non-vu B »).
    var watchedSig = 0;
    if (series) {
      for (final s in _sAll) {
        if (s.watched) watchedSig = Object.hash(watchedSig, s.showKey);
      }
    } else {
      for (final x in _fAll) {
        if (x.watched) watchedSig = Object.hash(watchedSig, x.filePath);
      }
    }
    _deriveLists(app, watchedSig);
    final grid = _view != _kHome || _filtersActive;
    final items = grid ? _gridItems(app, watchedSig) : const <Object>[];

    // Valeurs réellement présentes (filtres).
    final years = <int>{
      for (final y in (series ? _sAll.map((s) => s.year) : _fAll.map((x) => x.year)))
        if (y >= 1900) y,
    }.toList()
      ..sort((a, b) => b.compareTo(a));
    const qOrder = ['4K', '1440p', '1080p', '720p', '480p', 'SD'];
    final quals = series
        ? const <String>[]
        : (_fAll.map((x) => x.quality).where((q) => q.isNotEmpty).toSet().toList()
          ..sort((a, b) => qOrder.indexOf(a).compareTo(qOrder.indexOf(b))));

    final chips = <(String, String)>[
      (_kHome, tr('À la une')),
      (_kAll, series ? tr('Toutes les séries') : tr('Tous les films')),
      for (final g in genres) (g, g),
    ];
    final countLabel = grid ? _countLabel(items.length) : _countLabel(total);

    final slivers = <Widget>[
      if (f.isTv && (grid || loading || total == 0))
        const SliverToBoxAdapter(child: SizedBox(height: CvTvNavigation.height)),
      if (f.isTv && !grid && !loading && total > 0)
        SliverToBoxAdapter(child: _tvSpotlight(app)),
      SliverPersistentHeader(
        pinned: !f.isTv,
        delegate: _CatalogHeader(
          topPad: MediaQuery.paddingOf(context).top,
          format: f,
          gutter: m.gutter,
          title: app.libraryLabel(series ? 'series' : 'movies', series ? tr('Séries') : tr('Films')),
          count: countLabel,
          sort: _sort,
          filtersActive: _filtersActive,
          showBack: _standalone,
          chips: chips,
          selected: _view,
          onSelect: (v) {
            setState(() => _view = v);
            _scanTracks();
          },
          onSort: _pickSort,
          onFilter: () => _openFilters(years, quals),
          onSearch: () => _push(const SearchScreen()),
        ),
      ),
    ];

    if (loading) {
      slivers.add(SliverToBoxAdapter(
        child: ExcludeSemantics(
          child: Column(children: const [CvRowSkeleton(landscape: true), CvRowSkeleton(), CvRowSkeleton()]),
        ),
      ));
    } else if (grid) {
      slivers.addAll(_gridSlivers(context, app, m, items));
    } else {
      final rows = series ? _seriesRows(context, app, m) : _filmRows(context, app, m);
      if (rows.isEmpty) {
        slivers.add(SliverFillRemaining(
          hasScrollBody: false,
          child: CvEmpty(
            icon: series ? Icons.live_tv_outlined : Icons.movie_outlined,
            title: series ? tr('Aucune série pour le moment') : tr('Aucun film pour le moment'),
            message: tr('La bibliothèque est vide ou le serveur ne répond pas.'),
            actionLabel: tr('Actualiser'),
            actionIcon: Icons.refresh_rounded,
            onAction: () => app.loadCatalog(),
          ),
        ));
      } else {
        slivers.add(SliverList(delegate: SliverChildListDelegate(rows)));
      }
    }
    slivers.add(SliverToBoxAdapter(child: SizedBox(height: shellBottomInset(context) + CvSpace.rowGap(f))));

    // À la télécommande, la rangée suivante doit déjà avoir ses nœuds de focus.
    // Le cache tactile de 250 dp est plus petit qu'une affiche TV : ↓ pouvait
    // revenir sur les filtres, faute de carte construite sous la rangée courante.
    Widget scroll = CustomScrollView(controller: _scroll, cacheExtent: f.isTv ? MediaQuery.sizeOf(context).height * 2 : null,
      slivers: slivers);
    if (!f.isTv) {
      scroll = RefreshIndicator(
        color: CvColors.accent,
        backgroundColor: CvColors.surface2,
        edgeOffset: _CatalogHeader.extentFor(MediaQuery.paddingOf(context).top, f),
        onRefresh: () => app.loadCatalog(),
        child: scroll,
      );
    }
    return f.isTv ? Focus(focusNode: _pageFocus, onKeyEvent: _tvKey, child: scroll) : scroll;
  }

  Widget _tvSpotlight(AppState app) {
    final api = app.api!;
    final Object item = widget.series ? _sAll.first : _fAll.first;
    final movie = item is Movie ? item : null;
    final series = item is Series ? item : null;
    final title = movie?.title ?? series!.name;
    final poster = movie?.posterPath ?? series!.posterPath;
    final backdrop = movie?.backdropPath ?? series!.backdropPath;
    final year = movie?.year ?? series!.year;
    final logo = movie?.logoPath ?? series!.logoPath;
    final tmdb = movie?.tmdbId ?? series!.tmdbId;
    return CvBillboard(
      playFocusNode: _spotlightPlay,
      height: MediaQuery.sizeOf(context).height * .54,
      items: [CvBillboardItem(
        id: movie?.filePath ?? series!.showKey, title: title,
        titleArt: CvMediaTitle(api: api, tmdbId: tmdb, title: title,
          kind: movie != null ? 'movie' : 'tv', logoPath: logo, maxHeight: CvSpace.s20),
        kicker: widget.series ? tr('À découvrir · Série') : tr('La sélection cinéma'),
        backdropUrl: api.imageUrl(backdrop.isNotEmpty ? backdrop : poster, size: 'w1280'),
        posterUrl: api.imageUrl(poster, size: 'w780'),
        meta: [
          if (year > 0) '$year',
          if (movie != null && movie.runtime > 0) cvDurationLabel(movie.runtime),
          if (series != null && series.numberOfSeasons > 0)
            CvLang.isEn
                ? trn(series.numberOfSeasons, '{n} saison', '{n} saisons')
                : tr('{n} saisons', {'n': series.numberOfSeasons}),
        ].join(' · '),
        rating: movie?.voteAverage ?? series!.voteAverage,
        overview: movie?.overview ?? series!.overview,
        onPlay: movie != null ? () => playMovieSmart(context, movie)
            : () => _push(SeriesDetailScreen(series: series!, startPlayback: true)),
        onInfo: movie != null ? () => _openMovie(movie) : () => _openSeries(series!),
      )],
    );
  }

  static String _countLabel(int n) {
    final s = n.toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(CvLang.isEn ? ',' : ' ');
      b.write(s[i]);
    }
    // « titres » = films / séries ici (en musique, la même clé veut dire « tracks »).
    if (CvLang.isEn) return n == 1 ? '$b title' : '$b titles';
    return '$b titre${n > 1 ? 's' : ''}';
  }

  // ── Grille (vue « Tous » ou genre) ─────────────────────────────────────
  List<Widget> _gridSlivers(BuildContext context, AppState app, CvCardMetrics m, List<Object> items) {
    final f = m.format;
    final out = <Widget>[];
    out.add(SliverToBoxAdapter(child: Padding(
      padding: EdgeInsets.fromLTRB(m.gutter, CvSpace.s3, m.gutter, 0),
      child: Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
        CvButton.secondary(label: _cinema ? tr('Vue cinéma') : tr('Vue compacte'),
          icon: _cinema ? Icons.view_agenda_outlined : Icons.grid_view_rounded,
          size: CvButtonSize.sm, onPressed: _toggleLayout),
        if (app.user != null)
          CvButton.ghost(label: tr('Épinglées'), icon: Icons.push_pin_outlined,
            size: CvButtonSize.sm, onPressed: _openPins),
      ]),
    )));
    if (_tracks.isNotEmpty && (_scanning || _scanError || _scanUnavailable > 0)) {
      out.add(SliverToBoxAdapter(child: Padding(
        padding: EdgeInsets.fromLTRB(m.gutter, CvSpace.s3, m.gutter, 0),
        child: _scanError
          ? CvButton.secondary(label: tr('Réessayer la vérification des pistes'), onPressed: _scanTracks)
          : Text(_scanPaused && _scanning ? tr('Vérification en pause pendant les lectures.')
              : _scanning ? tr('Pistes vérifiées : {done} sur {total}', {'done': _scanDone, 'total': _scanTotal})
              : tr('{n} titres non vérifiés', {'n': _scanUnavailable})),
      )));
    }
    // Résumé des filtres actifs (chips supprimables) + « Effacer les filtres ».
    if (_filtersActive) {
      out.add(SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(m.gutter, CvSpace.s3, m.gutter, 0),
          child: Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (_year > 0) CvChip(label: '$_year', selected: true, removable: true, onRemove: () => setState(() => _year = 0)),
            if (_minRating > 0)
              CvChip(
                  label: '${_minRating.toInt()}+ ★',
                  selected: true,
                  removable: true,
                  onRemove: () => setState(() => _minRating = 0)),
            if (!widget.series && _fQuality != 'Toutes')
              CvChip(
                  label: _fQuality, selected: true, removable: true, onRemove: () => setState(() => _fQuality = 'Toutes')),
            if (_fWatched != 'Tous')
              CvChip(label: tr(_fWatched), selected: true, removable: true, onRemove: () => setState(() => _fWatched = 'Tous')),
            for (final track in _tracks)
              CvChip(label: tr(_trackFilters[track] ?? track), selected: true, removable: true, onRemove: () {
                setState(() => _tracks.remove(track));
                _scanTracks();
              }),
            CvButton.ghost(label: tr('Effacer les filtres'), size: CvButtonSize.sm, onPressed: _resetFilters),
          ]),
        ),
      ));
    }
    if (items.isEmpty) {
      if (_scanning || _scanError) return out;
      out.add(SliverFillRemaining(
        hasScrollBody: false,
        child: CvEmpty(
          icon: Icons.filter_alt_off_outlined,
          title: widget.series ? tr('Aucune série pour ces filtres') : tr('Aucun film pour ces filtres'),
          message: tr('Élargis la recherche ou reviens à tout le catalogue.'),
          actionLabel: tr('Effacer les filtres'),
          onAction: () {
            setState(() => _view = _kAll);
            _resetFilters();
          },
          autofocusAction: f.isTv,
        ),
      ));
      return out;
    }
    final columns = _cinema ? math.max(1, math.min(m.cinemaCols, m.cols - 1)) : m.cols;
    final cell = m.gridCellWidth(columns: columns);
    final ipByPath = {for (final ip in app.inProgress) ip.filePath: ip};
    final api = app.api!;
    final size = cvPosterSize(context);
    out.add(SliverPadding(
      padding: EdgeInsets.fromLTRB(m.gutter, CvSpace.s4, m.gutter, 0),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: m.gap,
          mainAxisSpacing: CvCardMetrics.gridGapY,
          mainAxisExtent: PosterCard.gridExtent(context, cell, cinematic: _cinema),
        ),
        delegate: SliverChildBuilderDelegate(
          (c, i) {
            final o = items[i];
            if (o is Movie) {
              final ip = ipByPath[o.filePath];
              return PosterCard(
                cinematic: _cinema,
                titleArt: _movieTitle(app, o, cell),
                onPlay: () => playMovieSmart(context, o),
                playLabel: ip != null && !ip.finished ? tr('Reprendre') : o.watched ? tr('Revoir') : tr('Regarder'),
                rating: o.voteAverage,
                expand: true,
                width: cell,
                notDownloaded: _notDownloaded(app, o.filePath),
                imageUrl: api.imageUrl(o.posterPath.isNotEmpty ? o.posterPath : o.backdropPath, size: size),
                title: o.title,
                subtitle: [if (o.year > 0) '${o.year}', if (o.runtime > 0) cvDurationLabel(o.runtime)].join(' · '),
                quality: o.quality,
                watched: o.watched,
                isNew: _recentDate(o.cachedAt),
                progress: ip == null || ip.duration <= 0 ? 0 : ip.position / ip.duration,
                remaining: ip == null ? null : cvRemainingLabel(ip.position, ip.duration),
                onTap: () => _openMovie(o),
                onLongPress: () => showMediaMenu(context, movie: o),
              );
            }
            final s = o as Series;
            return PosterCard(
              cinematic: _cinema,
              titleArt: _seriesTitle(app, s, cell),
              onPlay: () => _push(SeriesDetailScreen(series: s, startPlayback: true)),
              rating: s.voteAverage,
              expand: true,
              width: cell,
              imageUrl: api.imageUrl(s.posterPath.isNotEmpty ? s.posterPath : s.backdropPath, size: size),
              title: s.name,
              subtitle: [
                if (s.year > 0) '${s.year}',
                if (s.numberOfSeasons > 0) trn(s.numberOfSeasons, '{n} saison', '{n} saisons'),
              ].join(' · '),
              watched: s.watched,
              isNew: _recentDate(_sAdded(s)),
              onTap: () => _openSeries(s),
              onLongPress: () => showMediaMenu(context, series: s),
            );
          },
          childCount: items.length,
        ),
      ),
    ));
    return out;
  }

  // ── Rangées « À la une » ───────────────────────────────────────────────
  CvRow _row(BuildContext context, CvCardMetrics m, int index, String key, String title, int n, IndexedWidgetBuilder b,
          {VoidCallback? onSeeAll, String? count, int? seeAllTotal}) =>
      CvRow(
        key: ValueKey('cat-${widget.series ? 's' : 'f'}-$key'),
        storageKey: 'cat-${widget.series ? 's' : 'f'}-$key',
        index: index,
        title: title,
        count: count,
        itemCount: n,
        itemWidth: m.cinemaPoster,
        itemHeight: PosterCard.rowExtent(context, m.cinemaPoster, cinematic: true),
        seeAllHeight: m.cinemaPoster * 1.5,
        seeAllLabel: seeAllTotal == null ? tr('Voir tout') : tr('Voir les {count}', {'count': _countLabel(seeAllTotal)}),
        onSeeAll: onSeeAll,
        metrics: m,
        itemBuilder: b,
      );

  Widget? _resumeRow(BuildContext context, AppState app, CvCardMetrics m, {required bool episodes}) {
    final items = app.inProgress.where((ip) => ip.isEpisode == episodes).toList();
    if (items.isEmpty) return null;
    final api = app.api!;
    return CvRow(
      key: ValueKey('cat-resume-$episodes'),
      storageKey: 'cat-resume-$episodes',
      index: 0,
      title: tr('Reprendre'),
      itemCount: items.length,
      itemWidth: m.landscape,
      itemHeight: LandscapeCard.extent(context, m.landscape),
      metrics: m,
      itemBuilder: (_, i) {
        final ip = items[i];
        final next = ip.nextEpisode;
        // Contrat F1 : la frame où l'on s'est arrêté, backdrop pendant le chargement / en repli.
        final art = resumeArt(api, ip);
        return LandscapeCard(
          imageUrl: art.image,
          fallbackImageUrl: art.fallback,
          title: ip.title,
          subtitle: ip.isEpisode
              ? [cvEpisodeCode(ip.seasonNumber, ip.episodeNumber), if (ip.episodeTitle.isNotEmpty) ip.episodeTitle]
                  .join(' · ')
              : _movieMeta(app, ip.filePath),
          remaining: next ? null : cvRemainingLabel(ip.position, ip.duration),
          progress: next || ip.finished ? 0 : (ip.duration > 0 ? ip.position / ip.duration : ip.pct / 100),
          badge: next ? tr('Prochain ép.') : null,
          width: m.landscape,
          // Position FRAÎCHE relue au tap + rangée rafraîchie au retour du lecteur.
          onTap: () => playResumeEntry(context, ip),
          onLongPress: () => showResumeMenu(context, ip),
        );
      },
    );
  }

  // « 2019 · 1 h 42 » d'un film en cours (ligne 2 de la carte Reprendre).
  String _movieMeta(AppState app, String filePath) {
    for (final m in _fAll) {
      if (m.filePath == filePath) {
        return [if (m.year > 0) '${m.year}', if (m.runtime > 0) cvDurationLabel(m.runtime)].join(' · ');
      }
    }
    return '';
  }

  // Hors ligne : seuls les films téléchargés sont lisibles (badge NON TÉLÉCHARGÉ sinon).
  static bool _notDownloaded(AppState app, String filePath) =>
      (app.offline || app.serverOffline) && Downloads.instance?.videoPathFor(filePath) == null;

  Widget _movieCard(AppState app, Movie x, double w, Map<String, InProgress> ipByPath) {
    final ip = ipByPath[x.filePath];
    return PosterCard(
      cinematic: true,
      titleArt: _movieTitle(app, x, w),
      onPlay: () => playMovieSmart(context, x),
      playLabel: ip != null && !ip.finished ? tr('Reprendre') : x.watched ? tr('Revoir') : tr('Regarder'),
      rating: x.voteAverage,
      notDownloaded: _notDownloaded(app, x.filePath),
      imageUrl: app.api!.imageUrl(x.posterPath.isNotEmpty ? x.posterPath : x.backdropPath, size: cvPosterSize(context)),
      title: x.title,
      subtitle: [if (x.year > 0) '${x.year}', if (x.runtime > 0) cvDurationLabel(x.runtime)].join(' · '),
      width: w,
      showTitle: true,
      quality: x.quality,
      watched: x.watched,
      isNew: _recentDate(x.cachedAt),
      progress: ip == null || ip.duration <= 0 ? 0 : ip.position / ip.duration,
      onTap: () => _openMovie(x),
      onLongPress: () => showMediaMenu(context, movie: x),
    );
  }

  Widget _movieTitle(AppState app, Movie movie, double width) => CvMediaTitle(
      api: app.api, tmdbId: movie.tmdbId, logoPath: movie.logoPath, title: movie.title,
      maxHeight: width < CvCinema.rowMin ? CvCinema.compactLogo : CvCinema.cardLogo);
  Widget _seriesTitle(AppState app, Series series, double width) => CvMediaTitle(
      api: app.api, tmdbId: series.tmdbId, kind: 'tv', logoPath: series.logoPath, title: series.name,
      maxHeight: width < CvCinema.rowMin ? CvCinema.compactLogo : CvCinema.cardLogo);

  Widget _seriesCard(AppState app, Series s, double w) => PosterCard(
        cinematic: true,
        titleArt: _seriesTitle(app, s, w),
        onPlay: () => _push(SeriesDetailScreen(series: s, startPlayback: true)),
        rating: s.voteAverage,
        imageUrl: app.api!.imageUrl(s.posterPath.isNotEmpty ? s.posterPath : s.backdropPath, size: cvPosterSize(context)),
        title: s.name,
        subtitle: [if (s.year > 0) '${s.year}', if (s.numberOfSeasons > 0) trn(s.numberOfSeasons, '{n} saison', '{n} saisons')].join(' · '),
        width: w,
        showTitle: true,
        watched: s.watched,
        isNew: _recentDate(_sAdded(s)),
        onTap: () => _openSeries(s),
        onLongPress: () => showMediaMenu(context, series: s),
      );

  List<Widget> _filmRows(BuildContext context, AppState app, CvCardMetrics m) {
    final out = <Widget>[];
    final ipByPath = {for (final ip in app.inProgress) ip.filePath: ip};
    final resume = _resumeRow(context, app, m, episodes: false);
    if (resume != null) out.add(resume);
    if (_fNew.isNotEmpty) {
      final l = _fNew;
      out.add(_row(context, m, out.length, 'new', _fNewRecent ? tr('Nouveautés') : tr('Ajouts récents'), l.length,
          (_, i) => _movieCard(app, l[i], m.cinemaPoster, ipByPath),
          onSeeAll: () => setState(() {
                _sort = 'Ajout récent';
                _view = _kAll;
              }),
          seeAllTotal: _fAll.length));
    }
    final fav = _fFav;
    if (fav.isNotEmpty) {
      out.add(_row(context, m, out.length, 'list', tr('Ma liste'), fav.length, (_, i) => _movieCard(app, fav[i], m.cinemaPoster, ipByPath),
          count: '${fav.length}'));
    }
    for (final g in _fGenres) {
      final l = _fGenreRows[g] ?? const <Movie>[];
      if (l.length < 4) continue;
      out.add(_row(context, m, out.length, 'g-$g', g, l.length, (_, i) => _movieCard(app, l[i], m.cinemaPoster, ipByPath),
          onSeeAll: () => setState(() => _view = g)));
    }
    final seen = _fSeen;
    if (seen.isNotEmpty) {
      final l = seen.take(24).toList();
      out.add(_row(context, m, out.length, 'watched', tr('Déjà vu'), l.length, (_, i) => _movieCard(app, l[i], m.cinemaPoster, ipByPath),
          count: '${seen.length}', onSeeAll: () => _push(const WatchedScreen()), seeAllTotal: seen.length));
    }
    return out;
  }

  List<Widget> _seriesRows(BuildContext context, AppState app, CvCardMetrics m) {
    final out = <Widget>[];
    final resume = _resumeRow(context, app, m, episodes: true);
    if (resume != null) out.add(resume);
    if (_sNew.isNotEmpty) {
      final l = _sNew;
      out.add(_row(context, m, out.length, 'new', tr('Ajoutées récemment'), l.length, (_, i) => _seriesCard(app, l[i], m.cinemaPoster),
          onSeeAll: () => setState(() {
                _sort = 'Ajout récent';
                _view = _kAll;
              }),
          seeAllTotal: _sAll.length));
    }
    if (_sFav.isNotEmpty) {
      final l = _sFav;
      out.add(_row(context, m, out.length, 'list', tr('Ma liste'), l.length, (_, i) => _seriesCard(app, l[i], m.cinemaPoster),
          count: '${l.length}'));
    }
    if (_sTop.isNotEmpty) {
      final l = _sTop;
      out.add(_row(context, m, out.length, 'top', tr('Les mieux notées'), l.length, (_, i) => _seriesCard(app, l[i], m.cinemaPoster),
          onSeeAll: () => setState(() {
                _sort = 'Mieux notés';
                _view = _kAll;
              }),
          seeAllTotal: _sAll.length));
    }
    for (final g in _sGenres) {
      final l = _sGenreRows[g] ?? const <Series>[];
      if (l.length < 4) continue;
      out.add(_row(context, m, out.length, 'g-$g', g, l.length, (_, i) => _seriesCard(app, l[i], m.cinemaPoster),
          onSeeAll: () => setState(() => _view = g)));
    }
    final seen = _sSeen;
    if (seen.isNotEmpty) {
      final l = seen.take(24).toList();
      out.add(_row(context, m, out.length, 'watched', tr('Déjà vu'), l.length, (_, i) => _seriesCard(app, l[i], m.cinemaPoster),
          count: '${seen.length}',
          onSeeAll: () => _push(const WatchedScreen(series: true)),
          seeAllTotal: seen.length));
    }
    // Aucune facette (serveur injoignable) : on garde une grille complète accessible.
    if (_facets == null && _sAll.isNotEmpty && out.length <= 2) {
      final l = ([..._sAll]..sort((a, b) => b.year.compareTo(a.year))).take(20).toList();
      out.add(_row(context, m, out.length, 'recent', tr('Récentes'), l.length, (_, i) => _seriesCard(app, l[i], m.cinemaPoster),
          onSeeAll: () => setState(() => _view = _kAll), seeAllTotal: _sAll.length));
    }
    return out;
  }
}

/// En-tête ÉPINGLÉ du catalogue : fond opaque `bg` (puis `surface-overlay` + filet quand
/// du contenu passe dessous), ligne titre (+ compteur, Trier, Filtres, Recherche) et
/// barre de chips à sélection. Aucun flou (§3.8, APK-HOME-07/10).
class _CatalogHeader extends SliverPersistentHeaderDelegate {
  _CatalogHeader({
    required this.topPad,
    required this.format,
    required this.gutter,
    required this.title,
    required this.count,
    required this.sort,
    required this.filtersActive,
    required this.showBack,
    required this.chips,
    required this.selected,
    required this.onSelect,
    required this.onSort,
    required this.onFilter,
    required this.onSearch,
  });

  final double topPad;
  final CvFormat format;
  final double gutter;
  final String title;
  final String count;
  final String sort;
  final bool filtersActive;
  final bool showBack;
  final List<(String, String)> chips;
  final String selected;
  final ValueChanged<String> onSelect;
  final ValueChanged<BuildContext> onSort;
  final VoidCallback onFilter;
  final VoidCallback onSearch;

  static double barHeight(CvFormat f) => f.isTv ? CvSpace.s12 : CvSizes.topBarHeight(f);
  static double chipBarHeight(CvFormat f) => CvSizes.chipHeight(f) + 2 * (CvSpace.s2 + CvSpace.s1);
  static double extentFor(double topPad, CvFormat f) =>
      (f.isTv ? CvSpace.s2 : topPad) + barHeight(f) + chipBarHeight(f);

  @override
  double get maxExtent => extentFor(topPad, format);
  @override
  double get minExtent => maxExtent;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final f = format;
    final phone = f.isPhone;
    final under = overlapsContent || shrinkOffset > 0;
    final header = AnimatedContainer(
      duration: CvMotion.of(context, CvMotion.base),
      // Filet en AVANT-PLAN : une bordure de décoration ajouterait 1 dp de hauteur
      // (débordement de l'en-tête à hauteur fixe).
      decoration: BoxDecoration(color: f.isTv ? Colors.transparent : under ? CvColors.surfaceOverlay : CvColors.bg),
      foregroundDecoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: under ? CvColors.stroke1 : CvColors.bg)),
      ),
      padding: EdgeInsets.only(top: f.isTv ? CvSpace.s2 : topPad),
      child: Column(children: [
        SizedBox(
          height: barHeight(f),
          child: Row(children: [
            SizedBox(width: showBack ? CvSpace.s1 : gutter),
            if (showBack) ...[
              CvIconButton(
                icon: Icons.arrow_back_rounded,
                tooltip: tr('Retour'),
                round: false,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: CvSpace.s1),
            ],
            // Expanded (pas Flexible + Spacer, qui se partageraient la place libre) :
            // les actions restent collées à droite.
            Expanded(
              child: Row(children: [
                Flexible(
                  child: Semantics(
                    header: true,
                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
                  ),
                ),
                const SizedBox(width: CvSpace.s3),
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.only(top: CvSpace.s2),
                    child: Text(count,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: CvType.bodySm(f).copyWith(color: CvColors.text3)),
                  ),
                ),
              ]),
            ),
            Builder(
              builder: (anchor) => phone
                  ? CvIconButton(
                      icon: Icons.swap_vert_rounded,
                      tooltip: tr('Trier : {sort}', {'sort': tr(sort)}),
                      round: false,
                      onPressed: () => onSort(anchor),
                    )
                  : CvButton.ghost(
                      label: tr('Trier : {sort}', {'sort': tr(sort)}),
                      icon: Icons.swap_vert_rounded,
                      size: CvButtonSize.sm,
                      onPressed: () => onSort(anchor),
                    ),
            ),
            const SizedBox(width: CvSpace.s1),
            phone
                ? CvIconButton(
                    icon: Icons.tune_rounded,
                    tooltip: filtersActive ? tr('Filtres (actifs)') : tr('Filtres'),
                    round: false,
                    toggled: filtersActive,
                    toggledColor: CvColors.accent,
                    onPressed: onFilter,
                  )
                : CvButton.ghost(
                    label: filtersActive ? tr('Filtres •') : tr('Filtres'),
                    icon: Icons.tune_rounded,
                    size: CvButtonSize.sm,
                    onPressed: onFilter,
                  ),
            const SizedBox(width: CvSpace.s1),
            CvIconButton(icon: Icons.search_rounded, tooltip: tr('Rechercher'), round: false, onPressed: onSearch),
            SizedBox(width: math.max(CvSpace.s1, gutter - CvSpace.s3)),
          ]),
        ),
        SizedBox(
          height: chipBarHeight(f),
          child: Stack(children: [
            FocusTraversalGroup(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                padding: EdgeInsets.symmetric(horizontal: gutter, vertical: CvSpace.s2 + CvSpace.s1),
                itemCount: chips.length,
                separatorBuilder: (_, __) => const SizedBox(width: CvSpace.s2),
                itemBuilder: (_, i) => CvChip(
                  label: chips[i].$2,
                  selected: chips[i].$1 == selected,
                  autofocus: f.isTv && chips[i].$1 == selected,
                  onSelected: (_) => onSelect(chips[i].$1),
                ),
              ),
            ),
            // Fondu de 24 dp à droite : on devine qu'il y a d'autres genres.
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: CvSpace.s6,
              child: IgnorePointer(
                child: DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.rowEdgeEnd)),
              ),
            ),
          ]),
        ),
      ]),
    );
    return f.isTv ? CvGlassSurface(child: header) : header;
  }

  @override
  bool shouldRebuild(_CatalogHeader old) =>
      old.topPad != topPad ||
      old.format != format ||
      old.gutter != gutter ||
      old.title != title ||
      old.count != count ||
      old.sort != sort ||
      old.filtersActive != filtersActive ||
      old.showBack != showBack ||
      old.selected != selected ||
      old.chips.length != chips.length ||
      !_sameChips(old.chips, chips);

  static bool _sameChips(List<(String, String)> a, List<(String, String)> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
