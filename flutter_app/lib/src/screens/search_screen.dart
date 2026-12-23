import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart';
import '../app_state.dart';
import '../design/cv_cards.dart';
import '../design/cv_components.dart';
import '../i18n.dart';
import '../models.dart';
import '../music_controller.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'detail_screen.dart';
import 'media_menu.dart';
import 'requests_screen.dart';
import 'series_detail_screen.dart';
import 'sagas_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// REPLI DES ACCENTS ET CLASSEMENT (APK-HOME-14)
// ═══════════════════════════════════════════════════════════════════════════

const Map<String, String> _fold = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'æ': 'ae', //
  'ç': 'c', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', //
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ñ': 'n', //
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'œ': 'oe', //
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ý': 'y', 'ÿ': 'y', 'ß': 'ss', //
};

// Lettre ou chiffre (toutes écritures). Compilée UNE fois : l'index de recherche replie
// des milliers de titres, une RegExp neuve par caractère coûtait des dizaines de ms.
final RegExp _wordChar = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Clé de recherche : minuscules, SANS accents (« Amélie » = « amelie », « Pokémon » =
/// « pokemon »), apostrophes et ponctuation → espace (« L'Été » = « l ete »).
String cvSearchFold(String s) {
  final b = StringBuffer();
  var space = true;
  for (final r in s.toLowerCase().runes) {
    final ch = String.fromCharCode(r);
    final f = _fold[ch] ?? ch;
    final isWord = _wordChar.hasMatch(f);
    if (isWord) {
      b.write(f);
      space = false;
    } else if (!space) {
      b.write(' ');
      space = true;
    }
  }
  return b.toString().trim();
}

/// Rang d'une correspondance : 0 = égalité, 1 = préfixe, 2 = début de mot, 3 = contient,
/// 4 = tous les mots présents ; -1 = aucune.
int _rank(String key, String q, List<String> words) {
  if (key == q) return 0;
  if (key.startsWith(q)) return 1;
  if (key.contains(' $q')) return 2;
  if (key.contains(q)) return 3;
  if (words.length > 1 && words.every(key.contains)) return 4;
  return -1;
}

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode(debugLabel: 'search-field');
  String _q = '';
  List<String> _history = [];
  // Recherche UNIFIÉE : films/séries (catalogue en mémoire) + MUSIQUE (titres/artistes via API).
  Map<String, dynamic> _music = {};
  Timer? _musicDeb;
  Timer? _missingDeb;
  int _missingRequest = 0;
  List<Movie> _missingMovies = const [];
  SpeechToText? _speech;
  bool _listening = false;

  // Index de recherche mémoïsé (clé repliée précalculée une fois par version du catalogue).
  List<Movie>? _mRef;
  List<Series>? _sRef;
  List<(String, Movie)> _mIdx = const [];
  List<(String, Series)> _sIdx = const [];
  List<Movie> _suggest = const [];
  String? _hitQ;
  List<(String, Movie)>? _hitM;
  List<(String, Series)>? _hitS;
  List<Movie> _hitMovies = const [];
  List<Series> _hitSeries = const [];

  // Clé d'historique PAR COMPTE (id de l'utilisateur connecté).
  String get _histKey {
    final id = context.read<AppState>().user?.id ?? 0;
    return 'cv_search_history_$id';
  }

  @override
  void initState() {
    super.initState();
    // ↓ depuis le champ → premier résultat ; Échap vide le champ.
    _focus.onKeyEvent = (node, event) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        FocusScope.of(context).focusInDirection(TraversalDirection.down);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.escape && _ctrl.text.isNotEmpty) {
        _setQuery('');
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };
    _focus.addListener(() {
      if (mounted) setState(() {}); // bordure de focus du champ
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!CvTokens.of(context).isTv) _focus.requestFocus();
      _loadHistory();
    });
  }

  @override
  void dispose() {
    _missingDeb?.cancel();
    _musicDeb?.cancel();
    _ctrl.dispose();
    _focus.dispose();
    try {
      _speech?.stop();
    } catch (_) {}
    super.dispose();
  }

  // ── Historique (par compte) ────────────────────────────────────────────
  Future<void> _loadHistory() async {
    final p = await SharedPreferences.getInstance();
    if (mounted) setState(() => _history = p.getStringList(_histKey) ?? []);
  }

  Future<void> _saveHistory() async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_histKey, _history);
  }

  void _addHistory(String q) {
    q = q.trim();
    if (q.length < 2) return;
    setState(() {
      _history.removeWhere((h) => h.toLowerCase() == q.toLowerCase());
      _history.insert(0, q);
      if (_history.length > 12) _history = _history.sublist(0, 12);
    });
    _saveHistory();
  }

  void _removeHistory(String q) {
    setState(() => _history.remove(q));
    _saveHistory();
  }

  Future<void> _clearHistory() async {
    if (await CvConfirm.show(context,
        title: tr('Effacer tout l’historique ?'),
        message: tr('Tes recherches récentes seront supprimées.'),
        confirmLabel: tr('Tout effacer'),
        cancelLabel: tr('Annuler'))) {
      setState(() => _history = []);
      _saveHistory();
    }
  }

  // ── Saisie ─────────────────────────────────────────────────────────────
  void _setQuery(String v, {bool moveCaret = true}) {
    if (_ctrl.text != v) {
      _ctrl.text = v;
      if (moveCaret) _ctrl.selection = TextSelection.collapsed(offset: v.length);
    }
    setState(() {
      _q = v;
      _missingMovies = const [];
    });
    _searchMissing(v);
    _searchMusic(v);
  }

  // Recherche vocale (micro du champ, touche 🎤 du clavier TV).
  Future<void> _voice() async {
    try {
      final s = _speech ??= SpeechToText();
      if (_listening) {
        await s.stop();
        if (mounted) setState(() => _listening = false);
        return;
      }
      final ok = await s.initialize(
        onStatus: (st) {
          if ((st == 'done' || st == 'notListening') && mounted) setState(() => _listening = false);
        },
        onError: (_) {
          if (mounted) setState(() => _listening = false);
        },
      );
      if (!ok) {
        if (mounted) CvToast.show(context, tr('Micro indisponible sur cet appareil'), kind: CvToastKind.warning);
        return;
      }
      setState(() => _listening = true);
      await s.listen(
        onResult: (r) {
          if (!mounted) return;
          _setQuery(r.recognizedWords);
          if (r.finalResult) _addHistory(r.recognizedWords);
        },
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          localeId: CvLang.isEn ? 'en_US' : 'fr_FR',
          listenFor: const Duration(seconds: 10),
          pauseFor: const Duration(seconds: 3),
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _listening = false);
    }
  }

  // Ouvre un résultat en mémorisant la recherche dans l'historique.
  void _open(Widget screen) {
    _addHistory(_q);
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
  }

  // Titre trouvé → on le joue tout de suite et on revient (le mini-lecteur apparaît).
  void _playTrack(Map<String, dynamic> t) {
    _addHistory(_q);
    MusicController.instance.play([t], 0);
    if (mounted) Navigator.of(context).pop();
  }

  // Artiste trouvé → on lance son MIX (artiste + similaires) et on revient.
  Future<void> _playArtist(String name) async {
    _addHistory(_q);
    final api = context.read<AppState>().api;
    final nav = Navigator.of(context);
    if (api == null) return;
    final q = await api.musicMix('artist', value: name);
    if (q.isNotEmpty) MusicController.instance.play(q, 0);
    if (mounted) nav.pop();
  }

  void _searchMissing(String query) {
    _missingDeb?.cancel();
    final request = ++_missingRequest;
    if (query.trim().length < 2) return;
    _missingDeb = Timer(const Duration(milliseconds: 240), () async {
      final api = context.read<AppState>().api;
      if (api == null) return;
      try {
        final rows = await api.missingMovies(query.trim());
        if (mounted && request == _missingRequest) setState(() => _missingMovies = rows);
      } catch (_) {
        if (mounted && request == _missingRequest) setState(() => _missingMovies = const []);
      }
    });
  }

  // Sagas : chargées une seule fois, à la première vraie recherche.
  List<SagaInfo>? _sagas;
  bool _sagasLoading = false;

  void _loadSagas() {
    if (_sagas != null || _sagasLoading) return;
    final app = context.read<AppState>();
    if (app.api == null) return;
    _sagasLoading = true;
    loadSagas(app).then((list) {
      if (mounted) setState(() => _sagas = list);
    }).catchError((_) {}).whenComplete(() => _sagasLoading = false);
  }

  List<SagaInfo> _matchSagas(String q) {
    final words = q.split(' ').where((w) => w.isNotEmpty).toList();
    return [
      for (final s in _sagas ?? const <SagaInfo>[])
        if (words.every(cvSearchFold(s.ref.name).contains)) s
    ].take(8).toList();
  }

  // Recherche musique (anti-rebond + garde anti-périmé).
  void _searchMusic(String q) {
    _musicDeb?.cancel();
    if (q.trim().length >= 2) _loadSagas();
    if (q.trim().length < 2) {
      setState(() => _music = {});
      return;
    }
    _musicDeb = Timer(const Duration(milliseconds: 280), () async {
      final api = context.read<AppState>().api;
      if (api == null) return;
      final r = await api.musicSearch(q.trim());
      if (mounted && _q.trim() == q.trim()) setState(() => _music = r);
    });
  }

  void _index(AppState app) {
    if (!identical(_mRef, app.movies)) {
      _mRef = app.movies;
      _searchMissing(_q);
      _mIdx = [for (final m in app.movies) if (m.hasImage) (cvSearchFold(m.title), m)];
      _suggest = (app.movies.where((m) => m.hasImage && !m.watched && m.voteAverage >= 7).toList()
            ..sort((a, b) => b.voteAverage.compareTo(a.voteAverage)))
          .take(12)
          .toList();
    }
    if (!identical(_sRef, app.series)) {
      _sRef = app.series;
      _sIdx = [for (final s in app.series) if (s.hasImage) (cvSearchFold(s.name), s)];
    }
  }

  List<T> _match<T>(List<(String, T)> idx, String q, double Function(T) vote, int limit) {
    final words = q.split(' ').where((w) => w.isNotEmpty).toList();
    final hits = <(int, T)>[];
    for (final e in idx) {
      final r = _rank(e.$1, q, words);
      if (r >= 0) hits.add((r, e.$2));
    }
    hits.sort((a, b) {
      final c = a.$1.compareTo(b.$1);
      return c != 0 ? c : vote(b.$2).compareTo(vote(a.$2));
    });
    return hits.take(limit).map((e) => e.$2).toList();
  }

  // ═══════════════════════════════════════════════════════════════════════
  // CONSTRUCTION
  // ═══════════════════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    // Reconstruit quand le CATALOGUE change (chargement tardif, vu, en cours) — pas à
    // chaque notification d'AppState (musique, présence…).
    context.select<AppState, Object>((a) => (a.movies, a.series, a.inProgress));
    final app = context.read<AppState>();
    _index(app);
    final q = cvSearchFold(_q);
    final active = q.length >= 2;
    // Résultats mémoïsés par (requête, index) : le focus du champ, la réponse musique ou
    // l'écoute vocale reconstruisent l'écran sans relancer le classement.
    if (q != _hitQ || !identical(_hitM, _mIdx) || !identical(_hitS, _sIdx)) {
      _hitQ = q;
      _hitM = _mIdx;
      _hitS = _sIdx;
      _hitMovies = active ? _match<Movie>(_mIdx, q, (m) => m.voteAverage, 60) : const <Movie>[];
      _hitSeries = active ? _match<Series>(_sIdx, q, (s) => s.voteAverage, 40) : const <Series>[];
    }
    final movies = _hitMovies;
    final series = _hitSeries;
    final tracks = active ? ((_music['tracks'] as List?) ?? const []) : const [];
    final artists = active ? ((_music['artists'] as List?) ?? const []) : const [];
    final f = CvTokens.of(context).format;
    final sagas = active ? _matchSagas(q) : const <SagaInfo>[];

    return Scaffold(
      backgroundColor: CvColors.bg,
      body: SafeArea(
        child: LayoutBuilder(builder: (context, c) {
          if (f.isTv) {
            return _tvLayout(context, app, c.maxWidth, movies, series, tracks, artists, active, sagas);
          }
          final m = CvCardMetrics.of(context, width: c.maxWidth);
          return Column(children: [
            Padding(
              padding: EdgeInsets.fromLTRB(CvSpace.s1, CvSpace.s2, m.gutter, CvSpace.s2),
              child: Row(children: [
                CvIconButton(
                  icon: Icons.arrow_back_rounded,
                  tooltip: tr('Retour'),
                  round: false,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                const SizedBox(width: CvSpace.s1),
                Expanded(
                  child: CvSearchField(
                    controller: _ctrl,
                    focusNode: _focus,
                    listening: _listening,
                    onChanged: (v) => _setQuery(v, moveCaret: false),
                    onClear: () => _setQuery(''),
                    onVoice: _voice,
                    onSubmitted: (_) {
                      _addHistory(_q);
                      FocusScope.of(context).focusInDirection(TraversalDirection.down);
                    },
                  ),
                ),
              ]),
            ),
            Expanded(
              child: _results(context, app, m, movies, series, tracks, artists, active, sagas),
            ),
          ]);
        }),
      ),
    );
  }

  // ── Résultats (téléphone, tablette) : listes PARESSEUSES en slivers ─────
  Widget _results(BuildContext context, AppState app, CvCardMetrics m, List<Movie> movies, List<Series> series,
      List tracks, List artists, bool active, List<SagaInfo> sagas) {
    final f = m.format;
    final api = app.api;
    if (api == null) return const SizedBox.shrink();
    final pad = EdgeInsets.symmetric(horizontal: m.gutter);
    final slivers = <Widget>[];

    if (!active) {
      if (_history.isNotEmpty) {
        slivers.add(SliverPadding(
          padding: pad.copyWith(top: CvSpace.s6),
          sliver: SliverToBoxAdapter(
            child: Row(children: [
              Expanded(child: Text(tr('RECHERCHES RÉCENTES'), style: CvType.overline(f))),
              CvButton.ghost(label: tr('Tout effacer'), size: CvButtonSize.sm, onPressed: _clearHistory),
            ]),
          ),
        ));
        slivers.add(SliverPadding(
          padding: pad.copyWith(top: CvSpace.s2),
          sliver: SliverToBoxAdapter(
            child: Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
              for (final h in _history.take(8))
                _HistoryChip(label: h, onTap: () => _setQuery(h), onRemove: () => _removeHistory(h)),
            ]),
          ),
        ));
      }
      if (_suggest.isNotEmpty) {
        slivers.add(_sectionTitle(tr('À découvrir dans ta biblio'), m));
        slivers.add(_posterGrid(context, app, m, _suggest));
      }
    } else if (movies.isEmpty && series.isEmpty && tracks.isEmpty && artists.isEmpty && sagas.isEmpty &&
        _missingMovies.isEmpty) {
      slivers.add(SliverFillRemaining(
        hasScrollBody: false,
        child: CvEmpty(
          icon: Icons.search_off_rounded,
          title: tr('Aucun résultat pour « {q} »', {'q': _q.trim()}),
          message: tr('Essaie le titre original, ou demande ce titre à l’admin.'),
          actionLabel: tr('Demander « {q} »', {'q': _q.trim()}),
          actionIcon: Icons.add_circle_outline_rounded,
          onAction: () => _open(const RequestsScreen()),
        ),
      ));
    } else {
      final total =
          movies.length + series.length + tracks.length + artists.length + sagas.length + _missingMovies.length;
      slivers.add(SliverPadding(
        padding: pad,
        sliver: SliverToBoxAdapter(
          child: Text(trn(total, '{n} résultat', '{n} résultats'),
              style: CvType.bodySm(f).copyWith(color: CvColors.text3)),
        ),
      ));
      // Meilleur résultat : carte paysage large (le 1er film ou la 1re série).
      final Object? best = movies.isNotEmpty ? movies.first : (series.isNotEmpty ? series.first : null);
      if (best != null) {
        slivers.add(_sectionTitle(tr('Meilleur résultat'), m));
        final w = (m.width - 2 * m.gutter).clamp(0.0, CvSizes.playMinWidth * 3.5);
        slivers.add(SliverPadding(
          padding: pad,
          sliver: SliverToBoxAdapter(
            child: Align(alignment: Alignment.centerLeft, child: _bestCard(app, best, w)),
          ),
        ));
      }
      final restMovies = movies.length > 1 ? movies.sublist(1) : const <Movie>[];
      final restSeries = best is Series ? series.sublist(1) : series;
      if (restMovies.isNotEmpty) {
        slivers.add(_sectionTitle(tr('Films'), m));
        slivers.add(_posterGrid(context, app, m, restMovies));
      }
      if (_missingMovies.isNotEmpty) {
        slivers.add(_sectionTitle(tr('Films disparus'), m));
        slivers.add(_posterGrid(context, app, m, _missingMovies));
      }
      if (restSeries.isNotEmpty) {
        slivers.add(_sectionTitle(tr('Séries'), m));
        slivers.add(_posterGrid(context, app, m, restSeries));
      }
      if (sagas.isNotEmpty) {
        slivers.add(_sectionTitle(tr('Sagas'), m));
        slivers.add(sagaSliverGrid(context, sagas, small: true, gutter: m.gutter));
      }
      if (artists.isNotEmpty) {
        slivers.add(_sectionTitle(tr('Artistes'), m));
        slivers.add(SliverToBoxAdapter(child: _artistRow(app, m, artists)));
      }
      if (tracks.isNotEmpty) {
        slivers.add(_sectionTitle(tr('Musique'), m));
        slivers.add(SliverPadding(
          padding: pad,
          sliver: SliverFixedExtentList(
            itemExtent: CvSpace.listRowHeight(f) + CvSpace.s1,
            delegate: SliverChildBuilderDelegate(
              (c, i) => _trackRow(app, Map<String, dynamic>.from(tracks[i] as Map), f),
              childCount: tracks.length,
            ),
          ),
        ));
      }
    }
    slivers.add(SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + CvSpace.s12)));
    return CustomScrollView(slivers: slivers);
  }

  SliverToBoxAdapter _sectionTitle(String t, CvCardMetrics m) => SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(m.gutter, CvSpace.s6, m.gutter, CvSpace.s3),
          child: Semantics(header: true, child: Text(t, style: CvType.titleLg(m.format))),
        ),
      );

  Widget _posterGrid(BuildContext context, AppState app, CvCardMetrics m, List<Object> items,
      {int? columns, double? gutter}) {
    final cols = columns ?? m.cols;
    final g = gutter ?? m.gutter;
    final cell = (m.width - 2 * g - (cols - 1) * m.gap) / cols;
    final ipByPath = {for (final ip in app.inProgress) ip.filePath: ip};
    final api = app.api!;
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: g),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          crossAxisSpacing: m.gap,
          mainAxisSpacing: CvCardMetrics.gridGapY,
          mainAxisExtent: PosterCard.gridExtent(context, cell),
        ),
        delegate: SliverChildBuilderDelegate(
          (c, i) {
            final o = items[i];
            if (o is Movie) {
              final ip = ipByPath[o.filePath];
              return PosterCard(
                expand: true,
                width: cell,
                imageUrl: api.imageUrl(o.posterPath.isNotEmpty ? o.posterPath : o.backdropPath,
                    size: cvPosterSize(context)),
                title: o.title,
                subtitle: [tr('Film'), if (o.year > 0) '${o.year}'].join(' · '),
                quality: o.quality,
                watched: o.watched,
                progress: ip == null || ip.duration <= 0 ? 0 : ip.position / ip.duration,
                remaining: ip == null ? null : cvRemainingLabel(ip.position, ip.duration),
                onTap: () => _open(MovieDetailScreen(movie: o)),
                onLongPress: () => showMediaMenu(context, movie: o),
              );
            }
            final s = o as Series;
            return PosterCard(
              expand: true,
              width: cell,
              imageUrl: api.imageUrl(s.posterPath.isNotEmpty ? s.posterPath : s.backdropPath,
                  size: cvPosterSize(context)),
              title: s.name,
              subtitle: [tr('Série'), if (s.year > 0) '${s.year}'].join(' · '),
              watched: s.watched,
              onTap: () => _open(SeriesDetailScreen(series: s)),
              onLongPress: () => showMediaMenu(context, series: s),
            );
          },
          childCount: items.length,
        ),
      ),
    );
  }

  Widget _bestCard(AppState app, Object o, double w) {
    final api = app.api!;
    if (o is Movie) {
      InProgress? ip;
      for (final x in app.inProgress) {
        if (x.filePath == o.filePath) {
          ip = x;
          break;
        }
      }
      return LandscapeCard(
        imageUrl: api.imageUrl(o.backdropPath.isNotEmpty ? o.backdropPath : o.posterPath, size: 'w780'),
        title: o.title,
        subtitle: [
          tr('Film'),
          if (o.year > 0) '${o.year}',
          if (o.runtime > 0) cvDurationLabel(o.runtime),
          if (o.voteAverage > 0) cvRatingLabel(o.voteAverage),
        ].join(' · '),
        remaining: ip == null ? null : cvRemainingLabel(ip.position, ip.duration),
        progress: ip == null || ip.duration <= 0 ? 0 : ip.position / ip.duration,
        width: w,
        playOnFocus: false,
        onTap: () => _open(MovieDetailScreen(movie: o)),
      );
    }
    final s = o as Series;
    return LandscapeCard(
      imageUrl: api.imageUrl(s.backdropPath.isNotEmpty ? s.backdropPath : s.posterPath, size: 'w780'),
      title: s.name,
      subtitle: [
        tr('Série'),
        if (s.year > 0) '${s.year}',
        if (s.numberOfSeasons > 0) trn(s.numberOfSeasons, '{n} saison', '{n} saisons'),
      ].join(' · '),
      width: w,
      playOnFocus: false,
      onTap: () => _open(SeriesDetailScreen(series: s)),
    );
  }

  Widget _artistRow(AppState app, CvCardMetrics m, List artists) {
    final f = m.format;
    final d = CvSizes.personDiameter(f);
    final lineH = cvLineHeight(context, CvType.bodySm(f)) * 2 + cvLineHeight(context, CvType.caption(f));
    return SizedBox(
      height: d + CvSpace.s2 + lineH + 2 * m.trackPadY,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: EdgeInsets.symmetric(horizontal: m.gutter, vertical: m.trackPadY),
        itemCount: artists.length,
        separatorBuilder: (_, __) => SizedBox(width: m.gap + CvSpace.s2),
        itemBuilder: (c, i) {
          final a = Map<String, dynamic>.from(artists[i] as Map);
          final name = '${a['name'] ?? ''}';
          final n = (a['tracks'] as num?)?.toInt() ?? 0;
          return SizedBox(
            width: d + CvSpace.s4,
            child: Column(children: [
              CvFocusable(
                onTap: () => _playArtist(name),
                radius: d / 2,
                semanticLabel: tr('Écouter le mix de {name}', {'name': name}),
                child: ClipOval(
                  child: SizedBox(
                    width: d,
                    height: d,
                    child: CvNetworkArt(url: app.api!.musicArtistImgUrl(name), title: name, logicalWidth: d),
                  ),
                ),
              ),
              const SizedBox(height: CvSpace.s2),
              ExcludeSemantics(
                child: Text(name,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
              ),
              if (n > 0)
                ExcludeSemantics(
                  child: Text(trn(n, '{n} titre', '{n} titres'),
                      style: CvType.caption(f).copyWith(color: CvColors.text3)),
                ),
            ]),
          );
        },
      ),
    );
  }

  Widget _trackRow(AppState app, Map<String, dynamic> t, CvFormat f) {
    final cov = t['has_cover'] == 1 ? '${t['id']}' : '${t['cover_id'] ?? t['id']}';
    final title = '${t['title'] ?? ''}';
    final artist = '${t['artist'] ?? ''}';
    final cover = CvSpace.s10;
    return Padding(
      padding: const EdgeInsets.only(bottom: CvSpace.s1),
      child: CvFocusable(
        onTap: () => _playTrack(t),
        radius: CvRadius.md,
        focusScale: 1,
        semanticLabel: tr('Écouter {title}, {artist}', {'title': title, 'artist': artist}),
        builder: (context, focused) => Container(
          decoration: BoxDecoration(
            color: focused ? CvColors.surface3 : CvColors.surface1,
            borderRadius: CvRadius.brMd,
            border: focused
                ? const Border(left: BorderSide(color: CvColors.focusRing, width: 3))
                : Border.all(color: CvColors.stroke1),
          ),
          padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2),
          child: Row(children: [
            ClipRRect(
              borderRadius: CvRadius.brSm,
              child: SizedBox(
                width: cover,
                height: cover,
                child: CachedNetworkImage(
                  imageUrl: app.api!.musicCoverUrl(cov),
                  fit: BoxFit.cover,
                  memCacheWidth: decodeCap(context, cover),
                  placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
                  errorWidget: (_, __, ___) => CvArtFallback(title: title, showTitle: false),
                ),
              ),
            ),
            const SizedBox(width: CvSpace.s3),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
                  Text(artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f)),
                ],
              ),
            ),
            const Icon(Icons.play_arrow_rounded, color: CvColors.text2, size: CvSizes.iconLg),
          ]),
        ),
      ),
    );
  }

  // ── TV : clavier à l'écran 6 × 6 à gauche, résultats à droite (§6.13) ────
  Widget _tvLayout(BuildContext context, AppState app, double width, List<Movie> movies, List<Series> series, List tracks,
      List artists, bool active, List<SagaInfo> sagas) {
    final f = CvTokens.of(context).format;
    final kb = CvTvKeyboard.widthFor(f);
    final gutter = CvSpace.tvSafe.left;
    final rightW = width - kb - 2 * gutter - CvSpace.s8;
    final m = CvCardMetrics.of(context, width: rightW);
    final List<Object> results = active ? <Object>[...movies, ...series] : _suggest;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: CvSpace.s5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: gutter),
        SizedBox(
          width: kb,
          child: FocusTraversalGroup(
            child: SingleChildScrollView(
              clipBehavior: Clip.none,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Semantics(
                  header: true,
                  label: tr('Rechercher'),
                  child: Container(
                  height: CvSizes.searchHeight(f),
                  padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4),
                  decoration: BoxDecoration(
                    color: CvColors.surface2,
                    borderRadius: CvRadius.brPill,
                    border: Border.all(color: _listening ? CvColors.accent : CvColors.stroke1),
                  ),
                  child: Row(children: [
                    Icon(_listening ? Icons.mic_rounded : Icons.search_rounded,
                        color: _listening ? CvColors.accent : CvColors.text3, size: CvSizes.iconLg),
                    const SizedBox(width: CvSpace.s3),
                    Expanded(
                      child: Text(
                        _q.isEmpty ? (_listening ? tr('Je t’écoute…') : tr('Films, séries, musique…')) : _q,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: CvType.titleLg(f).copyWith(color: _q.isEmpty ? CvColors.text3 : CvColors.text1),
                      ),
                    ),
                  ]),
                  ),
                ),
                const SizedBox(height: CvSpace.s3),
                CvTvKeyboard(
                  onKey: (k) => _setQuery(_q + k),
                  onBackspace: () => _setQuery(_q.isEmpty ? '' : _q.substring(0, _q.length - 1)),
                  onClear: () => _setQuery(''),
                  onVoice: _voice,
                  listening: _listening,
                ),
              ]),
            ),
          ),
        ),
        const SizedBox(width: CvSpace.s8),
        Expanded(
          child: FocusTraversalGroup(
            child: CustomScrollView(clipBehavior: Clip.none, slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: CvSpace.s4),
                  child: Text(
                    !active
                        ? tr('À découvrir dans ta biblio')
                        : (results.isEmpty && tracks.isEmpty && artists.isEmpty && sagas.isEmpty && _missingMovies.isEmpty
                            ? tr('Aucun résultat pour « {q} »', {'q': _q.trim()})
                            : _resultCount(
                                results.length + tracks.length + artists.length + sagas.length + _missingMovies.length)),
                    style: CvType.titleLg(f),
                  ),
                ),
              ),
              if (results.isNotEmpty)
                _posterGrid(context, app, m, results,
                  columns: ((rightW + m.gap) / (120 + m.gap)).floor().clamp(3, 8), gutter: 0),
              if (active && _missingMovies.isNotEmpty) ...[
                _sectionTitle(tr('Films disparus'), m),
                _posterGrid(context, app, m, _missingMovies,
                    columns: ((rightW + m.gap) / (120 + m.gap)).floor().clamp(3, 8), gutter: 0),
              ],
              if (sagas.isNotEmpty) ...[
                _sectionTitle(tr('Sagas'), m),
                sagaSliverGrid(context, sagas, small: true, gutter: 0),
              ],
              if (active && tracks.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: CvSpace.s6, bottom: CvSpace.s3),
                    child: Text(tr('Musique'), style: CvType.titleLg(f)),
                  ),
                ),
                SliverFixedExtentList(
                  itemExtent: CvSpace.listRowHeight(f) + CvSpace.s1,
                  delegate: SliverChildBuilderDelegate(
                    (c, i) => _trackRow(app, Map<String, dynamic>.from(tracks[i] as Map), f),
                    childCount: tracks.length,
                  ),
                ),
              ],
              if (active && results.isEmpty && tracks.isEmpty && artists.isEmpty && sagas.isEmpty && _missingMovies.isEmpty)
                SliverToBoxAdapter(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: CvButton.accent(
                      label: tr('Demander « {q} »', {'q': _q.trim()}),
                      icon: Icons.add_circle_outline_rounded,
                      onPressed: () => _open(const RequestsScreen()),
                    ),
                  ),
                ),
            ]),
          ),
        ),
        SizedBox(width: gutter),
      ]),
    );
  }
}

// « 12 résultats » (toujours au pluriel en français, comme avant ; anglais : 1 result).
String _resultCount(int n) =>
    CvLang.isEn ? trn(n, '{n} résultat', '{n} résultats') : tr('{n} résultats', {'n': n});

/// Pastille d'historique supprimable (le ✕ retire la recherche).
class _HistoryChip extends StatelessWidget {
  const _HistoryChip({required this.label, required this.onTap, required this.onRemove});
  final String label;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Container(
      height: CvSizes.chipHeight(f),
      decoration: BoxDecoration(
        color: CvColors.surface2,
        borderRadius: CvRadius.brPill,
        border: Border.all(color: CvColors.stroke1),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        CvFocusable(
          onTap: onTap,
          radius: CvRadius.pill,
          focusScale: CvFocusStyle.controlScaleFor(context),
          semanticLabel: tr('Rechercher {q}', {'q': label}),
          child: Padding(
            padding: const EdgeInsets.only(left: CvSizes.chipPadX, right: CvSpace.s1),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.history_rounded, size: CvSizes.iconSm, color: CvColors.text3),
              const SizedBox(width: CvSpace.s1 + 2),
              Text(label, style: CvType.label(f).copyWith(color: CvColors.text2)),
            ]),
          ),
        ),
        CvFocusable(
          onTap: onRemove,
          radius: CvRadius.pill,
          focusScale: CvFocusStyle.controlScaleFor(context),
          semanticLabel: tr('Retirer la recherche {q}', {'q': label}),
          child: const SizedBox(
            width: CvSpace.s8,
            height: CvSpace.s8,
            child: Icon(Icons.close_rounded, size: CvSizes.iconSm, color: CvColors.text3),
          ),
        ),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// CHAMP DE RECHERCHE ET CLAVIER TV (registre §10.3.3 : CvSearchField, CvTvKeyboard)
// ═══════════════════════════════════════════════════════════════════════════

/// Champ de recherche (§6.13) : pilule `surface-2` + filet, loupe 20 `text-3`, texte
/// 16 minimum, ✕ « Effacer » (cible 44) quand il y a du texte, micro sinon. Focus :
/// bordure accent + halo 4 dp, SANS zoom.
class CvSearchField extends StatelessWidget {
  const CvSearchField({
    super.key,
    required this.controller,
    this.focusNode,
    this.onChanged,
    this.onSubmitted,
    this.onClear,
    this.onVoice,
    this.listening = false,
    this.hint = 'Films, séries, musique…',
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onClear;
  final VoidCallback? onVoice;
  final bool listening;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final focused = focusNode?.hasFocus ?? false;
    final text = CvType.body(f).copyWith(fontSize: f.isPhone ? CvSpace.s4 : null);
    return AnimatedContainer(
      duration: CvMotion.of(context, CvMotion.fast),
      height: CvSizes.searchHeight(f),
      padding: const EdgeInsets.only(left: CvSpace.s4, right: CvSpace.s1),
      decoration: BoxDecoration(
        color: CvColors.surface2,
        borderRadius: CvRadius.brPill,
        border: Border.all(color: focused || listening ? CvColors.accent : CvColors.stroke1, width: focused ? 2 : 1),
        boxShadow: focused ? const [BoxShadow(color: CvColors.focusGlow, spreadRadius: CvSpace.s1 - 1)] : null,
      ),
      child: Row(children: [
        const Icon(Icons.search_rounded, color: CvColors.text3, size: CvSizes.iconMd),
        const SizedBox(width: CvSpace.s3),
        Expanded(
          child: TextField(
            controller: controller,
            focusNode: focusNode,
            style: text.copyWith(color: CvColors.text1),
            cursorColor: CvColors.accent,
            textInputAction: TextInputAction.search,
            onChanged: onChanged,
            onSubmitted: onSubmitted,
            // Toutes les bordures à « aucune » : la pilule porte seule l'état de focus
            // (sinon le thème dessinait un 2e cadre à l'intérieur).
            decoration: InputDecoration(
              hintText: listening ? tr('Je t’écoute…') : tr(hint),
              hintStyle: text.copyWith(color: CvColors.text3),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
              errorBorder: InputBorder.none,
              focusedErrorBorder: InputBorder.none,
              filled: false,
              isCollapsed: true,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, v, _) {
            if (v.text.isNotEmpty && onClear != null) {
              return _FieldIcon(icon: Icons.close_rounded, label: tr('Effacer'), onTap: onClear!);
            }
            if (onVoice != null) {
              return _FieldIcon(
                icon: listening ? Icons.mic_rounded : Icons.mic_none_rounded,
                label: listening ? tr('Arrêter l’écoute') : tr('Recherche vocale'),
                color: listening ? CvColors.accent : CvColors.text2,
                onTap: onVoice!,
              );
            }
            return const SizedBox.shrink();
          },
        ),
      ]),
    );
  }
}

class _FieldIcon extends StatelessWidget {
  const _FieldIcon({required this.icon, required this.label, required this.onTap, this.color = CvColors.text3});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color color;

  @override
  Widget build(BuildContext context) => CvFocusable(
        onTap: onTap,
        radius: CvRadius.pill,
        focusScale: CvFocusStyle.controlScaleFor(context),
        semanticLabel: label,
        child: SizedBox(
          width: CvSizes.iconButton(CvTokens.of(context).format),
          height: CvSizes.iconButton(CvTokens.of(context).format),
          child: Icon(icon, color: color, size: CvSizes.iconMd),
        ),
      );
}

/// Clavier à l'écran TV (§6.13) : grille 6 × 6 (A-Z puis 0-9, touches 56 dp, focus =
/// inversion blanche), puis [Espace] [⌫] [Effacer] [micro]. Focus initial : « A ».
class CvTvKeyboard extends StatelessWidget {
  const CvTvKeyboard({
    super.key,
    required this.onKey,
    required this.onBackspace,
    required this.onClear,
    this.onVoice,
    this.listening = false,
    this.autofocus = true,
  });

  final ValueChanged<String> onKey;
  final VoidCallback onBackspace;
  final VoidCallback onClear;
  final VoidCallback? onVoice;
  final bool listening;
  final bool autofocus;

  static const String _keys = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

  static double keySize(CvFormat f) => CvSizes.hitMin(f);
  static const double gap = CvSpace.s1 + 2;
  static double widthFor(CvFormat f) => 6 * keySize(f) + 5 * gap;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final k = keySize(f);
    Widget key(String label, VoidCallback onTap, {IconData? icon, double? width, bool first = false, bool on = false}) =>
        CvFocusable(
          onTap: onTap,
          autofocus: autofocus && first,
          radius: CvRadius.md,
          showRing: false,
          focusScale: CvFocusStyle.controlScaleFor(context),
          semanticLabel: label,
          builder: (context, focused) => AnimatedContainer(
            duration: CvMotion.of(context, CvMotion.fast),
            width: width ?? k,
            height: k,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: focused ? CvColors.cta : (on ? CvColors.accentSoft : CvColors.surface2),
              borderRadius: CvRadius.brMd,
              border: Border.all(color: focused ? CvColors.cta : CvColors.stroke1),
            ),
            child: icon != null
                ? Icon(icon, size: CvSizes.iconLg, color: focused ? CvColors.ctaInk : (on ? CvColors.accent : CvColors.text1))
                : Text(label, style: CvType.title(f).copyWith(color: focused ? CvColors.ctaInk : CvColors.text1)),
          ),
        );
    final wide = (widthFor(f) - 3 * gap) / 4;
    return FocusTraversalGroup(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        for (int r = 0; r < 6; r++) ...[
          if (r > 0) const SizedBox(height: gap),
          Row(mainAxisSize: MainAxisSize.min, children: [
            for (int c = 0; c < 6; c++) ...[
              if (c > 0) const SizedBox(width: gap),
              key(_keys[r * 6 + c], () => onKey(_keys[r * 6 + c].toLowerCase()), first: r == 0 && c == 0),
            ],
          ]),
        ],
        const SizedBox(height: gap),
        Row(mainAxisSize: MainAxisSize.min, children: [
          key(tr('Espace'), () => onKey(' '), icon: Icons.space_bar_rounded, width: wide),
          const SizedBox(width: gap),
          key(tr('Effacer une lettre'), onBackspace, icon: Icons.backspace_outlined, width: wide),
          const SizedBox(width: gap),
          key(tr('Tout effacer'), onClear, icon: Icons.clear_all_rounded, width: wide),
          const SizedBox(width: gap),
          key(listening ? tr('Arrêter l’écoute') : tr('Recherche vocale'), onVoice ?? () {},
              icon: listening ? Icons.mic_rounded : Icons.mic_none_rounded, width: wide, on: listening),
        ]),
      ]),
    );
  }
}
