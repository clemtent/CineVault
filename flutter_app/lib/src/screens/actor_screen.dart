import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../api.dart';
import '../app_state.dart';
import '../design/cv_detail.dart';
import '../i18n.dart';
import '../models.dart';
import '../request_actions.dart';
import 'detail_screen.dart';
import 'series_detail_screen.dart';
import 'tmdb_detail_screen.dart';

/// Page PERSONNE « acteur » (DESIGN_SYSTEM §6.12) : portrait net, nom, dates, biographie
/// (5 lignes + feuille), onglets « Dans ta biblio · Filmographie · Séries » en grilles
/// d'affiches. Un titre absent porte le badge DEMANDER et ouvre la fiche TMDB (jamais
/// de demande directe au toucher) ; appui long = demande rapide d'un film, ou « Retirer
/// ma demande » s'il est déjà demandé (contrat R1).
class ActorScreen extends StatefulWidget {
  final String name;
  final int? actorId;
  final String? profilePath;
  const ActorScreen({super.key, required this.name, this.actorId, this.profilePath});
  @override
  State<ActorScreen> createState() => _ActorScreenState();
}

enum _Tab { library, films, shows }

class _ActorScreenState extends State<ActorScreen> with RequestPageUpdates<ActorScreen> {
  @override
  void refreshRequestState() { _loadRequests(); }

  late final Api _api;
  Map<String, dynamic>? _data; // /api/actor (films)
  Map<String, dynamic> _detail = {}; // /api/actor-detail (bio/photo)
  bool _loading = true;
  _Tab? _tab;
  // Demandes ACTIVES (en attente / acceptée / ajoutée) par clé « type:tmdb_id » — les
  // ids TMDB films et séries sont deux espaces distincts. Une demande REFUSÉE ne compte
  // plus : on peut la refaire (avant : « Demandé ✓ » à vie).
  final Set<int> _pending = {};
  final Map<String, int> _requestIds = {};   // clé → id de MA demande active (« Retirer »)
  static String _rk(String type, int tid) => '$type:$tid';

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
  }

  Future<void> _load() async {
    // Les demandes se chargent À PART : un incident sur /api/requests ne doit plus faire
    // croire que l'acteur n'existe pas (« Aucun résultat » alors que tout était arrivé).
    _loadRequests();
    if (!_loading) setState(() => _loading = true);
    Map<String, dynamic>? data;
    Map<String, dynamic> detail = const {};
    await Future.wait([
      _api.actor(widget.name).then((v) => data = v).catchError((_) => <String, dynamic>{}),
      _api.actorDetail(widget.name, id: widget.actorId).then((v) => detail = v).catchError((_) => <String, dynamic>{}),
    ]);
    if (!mounted) return;
    setState(() {
      _data = data;
      _detail = detail;
      _loading = false;
    });
  }

  Future<void> _loadRequests() async {
    try {
      final res = await _api.requests();
      if (!mounted) return;
      final me = context.read<AppState>().user?.id;
      final ids = <String, int>{};
      for (final r in (res['requests'] as List? ?? const []).whereType<Map>()) {
        if (!isMyRequest(r, me) || !Api.activeRequestStatuses.contains(r['status'])) continue;
        if ('${r['season'] ?? 0}' != '0' || '${r['episode'] ?? 0}' != '0') continue;
        final tid = int.tryParse('${r['tmdb_id']}') ?? 0;
        final key = _rk(normMediaType(r['media_type']), tid);
        ids.putIfAbsent(key, () => int.tryParse('${r['id']}') ?? 0);
      }
      setState(() {
        _requestIds..clear()..addAll(ids);
      });
    } catch (_) {}   // demandes inconnues → les affiches restent simplement « à demander »
  }

  // Film de la bibliothèque : par tmdb_id (le chemin change aux migrations de partages),
  // puis par chemin ; introuvable localement → fiche TMDB plutôt qu'un tap muet.
  void _openDetail(Map<String, dynamic> m) {
    final tid = int.tryParse('${m['tmdb_id'] ?? ''}') ?? 0;
    final fp = '${m['file_path'] ?? ''}';
    final mv = _localMovie(tid, fp);
    if (mv != null) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: mv)));
    } else if (tid > 0) {
      Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => TmdbDetailScreen(tmdbId: tid, mediaType: 'movie')));
    }
  }

  Movie? _localMovie(int tid, String fp) {
    final app = context.read<AppState>();
    if (tid > 0) {
      for (final x in app.movies) {
        if (x.tmdbId == tid) return x;
      }
    }
    if (fp.isNotEmpty) {
      for (final x in app.movies) {
        if (x.filePath == fp) return x;
      }
    }
    return null;
  }

  /// Demande rapide (appui long sur un film absent) : l'affiche passe en « Demandé ».
  Future<void> _demander(Map<String, dynamic> m) async {
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final key = _rk('movie', tid);
    if (tid == 0 || _api.household.value.status(tid, 'movie') != null || _pending.contains(tid)) return;
    setState(() => _pending.add(tid));
    final o = await _api.sendRequest({
      'tmdb_id': tid,
      'media_type': 'movie',
      'title': m['title'] ?? '',
      'year': m['year'] ?? 0,
      'poster_path': m['poster_path'] ?? '',
      'overview': m['overview'] ?? '',
    });
    if (!mounted) return;
    setState(() {
      _pending.remove(tid);
      // Créée, ou déjà demandée (409) : l'affiche passe en « Demandé ».
      if (o.ok || o.alreadyRequested) {
        if (o.requestId > 0) _requestIds[key] = o.requestId;
      }
    });
    showRequestOutcome(context, o, title: '${m['title'] ?? ''}');
  }

  /// « Retirer ma demande » (appui long sur un film déjà demandé), avec confirmation.
  Future<void> _retirer(Map<String, dynamic> m) async {
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final key = _rk('movie', tid);
    final id = _requestIds[key] ?? 0;
    final title = '${m['title'] ?? ''}';
    final bool done;
    if (id > 0) {
      done = await withdrawRequest(context, id: id, title: title);
    } else {
      // Identifiant inconnu (demande faite ailleurs) : relu dans mes demandes.
      done = await withdrawMyRequestFor(context, tmdbId: tid, mediaType: 'movie', title: title);
    }
    if (!done || !mounted) return;
    setState(() {
      _requestIds.remove(key);
    });
    _loadRequests();
  }

  void _openSeries(Map<String, dynamic> m) {
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final app = context.read<AppState>();
    final s = app.series
        .where((x) => x.tmdbId == tid)
        .cast<Series?>()
        .firstWhere((x) => x != null, orElse: () => null);
    if (s != null) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: s)));
    } else if (tid > 0) {
      // Série « dans ta biblio » mais absente du catalogue chargé → fiche TMDB (plus de tap muet).
      Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => TmdbDetailScreen(tmdbId: tid, mediaType: 'tv')));
    }
  }

  static const _months = ['janvier', 'février', 'mars', 'avril', 'mai', 'juin', 'juillet', 'août',
      'septembre', 'octobre', 'novembre', 'décembre'];

  String _fmtDate(String iso) {
    final p = iso.split('-');
    if (p.length != 3) return iso;
    final m = int.tryParse(p[1]) ?? 0;
    if (m < 1 || m > 12) return iso;
    if (CvLang.isEn) return '${cvMonthName(m)} ${int.tryParse(p[2]) ?? p[2]}, ${p[0]}';
    return '${int.tryParse(p[2]) ?? p[2]} ${_months[m - 1]} ${p[0]}';
  }

  /// « 12 mars 1975 (50 ans) · Paris, France » (âge au décès le cas échéant).
  String _facts() {
    final birthday = '${_detail['birthday'] ?? ''}';
    final death = '${_detail['deathday'] ?? ''}';
    final place = '${_detail['place_of_birth'] ?? ''}';
    final parts = <String>[];
    final b = DateTime.tryParse(birthday);
    if (b != null) {
      final end = DateTime.tryParse(death) ?? DateTime.now();
      var age = end.year - b.year;
      if (end.month < b.month || (end.month == b.month && end.day < b.day)) age--;
      parts.add(death.isNotEmpty && death != 'null'
          ? tr('{from} – {to} ({age} ans)', {'from': _fmtDate(birthday), 'to': _fmtDate(death), 'age': age})
          : tr('Né·e le {date} ({age} ans)', {'date': _fmtDate(birthday), 'age': age}));
    }
    if (place.isNotEmpty && place != 'null') parts.add(place);
    return parts.join(' · ');
  }

  String get _role {
    final dept = '${_detail['known_for_department'] ?? ''}';
    return switch (dept) {
      'Acting' => tr('Interprète'),
      'Directing' => tr('Réalisation'),
      'Writing' => tr('Scénario'),
      'Production' => tr('Production'),
      '' => tr('Interprète'),
      _ => dept,
    };
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final movies = ((_data?['movies'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final shows = ((_data?['shows'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final inLib = movies.where((m) => m['in_library'] == true).toList();
    final ask = movies.where((m) => m['in_library'] != true).toList();
    final photo = (widget.profilePath?.isNotEmpty ?? false) ? widget.profilePath! : '${_detail['profile_path'] ?? ''}';
    final bio = '${_detail['biography'] ?? ''}'.trim();
    final g = detailGutter(context);

    final tabs = <CvSegment<_Tab>>[
      if (inLib.isNotEmpty) CvSegment(_Tab.library, tr('Dans ta biblio · {n}', {'n': inLib.length})),
      if (ask.isNotEmpty) CvSegment(_Tab.films, tr('Filmographie · {n}', {'n': ask.length})),
      if (shows.isNotEmpty) CvSegment(_Tab.shows, tr('Séries · {n}', {'n': shows.length})),
    ];
    final tab = tabs.any((t) => t.value == _tab) ? _tab! : (tabs.isEmpty ? _Tab.library : tabs.first.value);
    final list = switch (tab) { _Tab.library => inLib, _Tab.films => ask, _Tab.shows => shows };

    final slivers = <Widget>[
      SliverToBoxAdapter(
        child: PersonHeader(
          name: widget.name,
          imageUrl: photo.isNotEmpty ? _api.imageUrl(photo, size: 'w342') : '',
          role: _role,
          facts: _facts(),
        ),
      ),
      if (bio.isNotEmpty)
        DetailBlock(top: 0, child: SynopsisBlock(text: bio, title: tr('Biographie'), lines: 5)),
      if (_loading)
        const SliverToBoxAdapter(child: DetailBodySkeleton(rows: 3, cta: false))
      else if (_data == null)
        SliverToBoxAdapter(
          child: CvError(
            title: tr('Filmographie indisponible'),
            message: tr('Le serveur ne répond pas. Vérifie la connexion puis réessaie.'),
            onRetry: _load,
          ),
        )
      else if (tabs.isEmpty)
        SliverToBoxAdapter(
          child: CvEmpty(
            icon: Icons.movie_filter_outlined,
            title: tr('Aucun titre trouvé'),
            message: tr('Rien de cette personne dans la bibliothèque ni sur TMDB.'),
          ),
        )
      else ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(g, CvSpace.s6, g, CvSpace.s4),
            child: CvSegmented<_Tab>(
              segments: tabs,
              selected: tab,
              onChanged: (t) => setState(() => _tab = t),
            ),
          ),
        ),
        PersonPosterGrid(
          itemCount: list.length,
          itemBuilder: (c, i, w) => _card(list[i], w, isShow: tab == _Tab.shows),
        ),
      ],
    ];

    return Scaffold(
      backgroundColor: CvColors.bg,
      body: CustomScrollView(slivers: [
        ...slivers,
        SliverToBoxAdapter(child: SizedBox(height: CvSpace.sectionGap(f) + MediaQuery.paddingOf(context).bottom)),
      ]),
    );
  }

  Widget _card(Map<String, dynamic> m, double width, {bool isShow = false}) {
    final pp = '${m['poster_path'] ?? ''}';
    final inLib = m['in_library'] == true;
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final rkey = _rk(isShow ? 'tv' : 'movie', tid);
    final requested = _api.household.value.status(tid, isShow ? 'tv' : 'movie') != null;
    final title = isShow ? '${m['name'] ?? ''}' : '${m['title'] ?? ''}';
    final year = '${m['year'] ?? ''}';
    final character = '${m['character'] ?? ''}';
    final local = (!isShow && inLib) ? _localMovie(tid, '${m['file_path'] ?? ''}') : null;

    // Tap sur l'affiche = on CONSULTE la fiche (synopsis, bande-annonce, bouton Demander).
    void onTap() {
      if (inLib) {
        isShow ? _openSeries(m) : _openDetail(m);
      } else if (tid > 0) {
        Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => TmdbDetailScreen(tmdbId: tid, mediaType: isShow ? 'tv' : 'movie')));
      }
    }

    return DetailPosterTile(
      title: title,
      subtitle: [
        if (year.isNotEmpty && year != '0') year,
        if (character.isNotEmpty) character,
      ].join(' · '),
      imageUrl: pp.isNotEmpty ? _api.imageUrl(pp, size: 'w342') : '',
      width: width,
      expand: true,
      inLibrary: inLib,
      requested: requested || _pending.contains(tid),
      watched: local?.watched ?? false,
      onTap: onTap,
      // Demande rapide d'un film absent (appui long / touche Menu), sans quitter la page ;
      // déjà demandé → « Retirer ma demande » (confirmation).
      onLongPress: (!inLib && !isShow) ? (requested ? ((_requestIds[rkey] ?? 0) > 0 ? () => _retirer(m) : null) : () => _demander(m)) : null,
    );
  }
}
