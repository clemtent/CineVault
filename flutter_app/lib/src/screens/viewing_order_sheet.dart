import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:provider/provider.dart';
import '../api.dart';
import '../app_state.dart';
import '../design/cv_detail.dart';
import '../design/cv_rise.dart';
import '../i18n.dart';
import '../models.dart';
import '../music_controller.dart';
import '../request_actions.dart';
import '../soundtrack.dart';
import '../theme.dart' show decodeCap;
import '../viewing_orders.dart';
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'detail_screen.dart';
import 'series_detail_screen.dart';
import 'tmdb_detail_screen.dart';

/// Ouvre l'ordre de visionnage d'un univers : page pleine avec grand en-tête
/// (téléphone, tablette), panneau latéral opaque sur TV (focus piégé, Retour ferme).
/// [focusTmdbId]/[focusType] = le titre de la fiche d'où l'on vient (mis en avant).
Future<void> showUniverseSheet(BuildContext context, UniverseRef ref,
    {int focusTmdbId = 0, String focusType = 'movie', bool openSoundtrack = false}) {
  if (!CvTokens.of(context).isTv) {
    return Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => Scaffold(
      backgroundColor: CvColors.bg,
      body: ViewingOrderSheet(universe: ref, focusTmdbId: focusTmdbId, focusType: focusType,
          openSoundtrack: openSoundtrack, sidePanel: true, page: true))));
  }
  return CvSheet.show<void>(
    context,
    scrollable: false,
    builder: (_) => ViewingOrderSheet(
      universe: ref,
      focusTmdbId: focusTmdbId,
      focusType: focusType,
      openSoundtrack: openSoundtrack,
      sidePanel: true,
    ),
  );
}

/// Feuille « Ordre de visionnage » (contrat C7) : onglets Sortie / Chronologique
/// fournis par le serveur, films ET séries, état PAR COMPTE (Vu, En cours, À demander,
/// Demandé, Indisponible), en-tête « 12 / 34 possédés · 9 vus », bandeau « Prochain à
/// voir » (FICHE-22). Ancien serveur sans `/api/universes` → mêmes écrans à partir des
/// listes locales de viewing_orders.dart. Contenu seul : le cadre vient de [CvSheet].
class ViewingOrderSheet extends StatefulWidget {
  final UniverseRef universe;
  final int focusTmdbId;
  final String focusType;
  final bool sidePanel;
  final bool openSoundtrack;
  final bool page;
  const ViewingOrderSheet({
    super.key,
    required this.universe,
    this.focusTmdbId = 0,
    this.focusType = 'movie',
    this.sidePanel = false,
    this.openSoundtrack = false,
    this.page = false,
  });

  @override
  State<ViewingOrderSheet> createState() => _ViewingOrderSheetState();
}

class _ViewingOrderSheetState extends State<ViewingOrderSheet> {
  // Hauteur FIXE d'une ligne (+ écart) : défilement direct jusqu'au titre de la fiche.
  // Grandit avec la taille de police système (texte agrandi → pas de ligne rognée).
  static const double _rowGap = CvSpace.s2;
  double get _rowH {
    final k = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    final tv = CvTokens.of(context).isTv;
    return (tv || _rich ? 128 : 104) + 40 * (k - 1);
  }

  /// Page large (tablette) : les lignes montrent aussi le résumé.
  bool get _rich => widget.page && !CvTokens.of(context).format.isPhone;

  Api? _api;
  late AppState _app;
  final ScrollController _scroll = ScrollController();
  final Map<String, UniverseData> _cache = {}; // par ordre
  final GlobalKey _headKey = GlobalKey();
  bool _intro = true;
  Timer? _introTimer;
  List<String> _orders = const ['release'];
  String _order = 'release';
  bool _loading = true;
  bool _error = false;
  bool _scrolledToFocus = false;
  bool _openSoundtrackPending = false;
  // Demandes faites DEPUIS cette feuille (le serveur ne le saura qu'au rechargement).
  final Set<String> _reqBusy = {};
  final Set<String> _reqFailed = {};
  // Repli local : détails TMDB + mes demandes, chargés une seule fois.
  Map<String, Map<String, dynamic>>? _localDetails;
  Map<String, String> _localRequests = const {};
  // Nœuds de focus ligne / bouton « Demander » (clé = ligne) : le bouton est DANS la
  // ligne focalisable, donc hors d'atteinte du parcours directionnel (→ exige un centre
  // à droite du bord droit de la ligne). On fait le pont à la main : → / ←.
  final Map<String, FocusNode> _rowNodes = {};
  final Map<String, FocusNode> _btnNodes = {};

  Universe? get _local => widget.universe.local;

  String _rowKey(UniverseEntry e) => '${e.position}:${e.key}';
  FocusNode _nodeFor(Map<String, FocusNode> m, String k) =>
      m.putIfAbsent(k, () => FocusNode(debugLabel: 'univers $k'));

  @override
  void initState() {
    super.initState();
    _app = context.read<AppState>();
    _openSoundtrackPending = widget.openSoundtrack;
    _api = _app.api;
    if (_local != null) _orders = _local!.orders;
    _load();
  }

  @override
  void dispose() {
    _introTimer?.cancel();
    _scroll.dispose();
    for (final n in [..._rowNodes.values, ..._btnNodes.values]) {
      n.dispose();
    }
    super.dispose();
  }

  // ── Données ─────────────────────────────────────────────────────────────
  Future<void> _load({bool silent = false}) async {
    final order = _order;
    if (!silent) setState(() { _loading = !_cache.containsKey(order); _error = false; });
    final requests = _api?.requests();
    UniverseData? data;
    if (_local != null) {
      data = await _loadLocal(order);
    } else if (_api != null && widget.universe.id.isNotEmpty) {
      final j = await _api!.universe(widget.universe.id, order: order);
      if (j != null) data = UniverseData.fromJson(j);
    }
    await requests;
    if (!mounted || order != _order) return;
    setState(() {
      _loading = false;
      if (data == null) {
        // Rechargement silencieux raté : on garde la liste affichée.
        if (!_cache.containsKey(order)) _error = true;
        return;
      }
      _cache[order] = data;
      if (data.orders.isNotEmpty) _orders = data.orders;
    });
    _scrollToFocus();
    if (_openSoundtrackPending && _cache[order] != null) {
      _openSoundtrackPending = false;
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _soundtracks(); });
    }
    if (_intro) {
      _introTimer ??= Timer(const Duration(milliseconds: 900), () {
        if (mounted) setState(() => _intro = false);
      });
    }
  }

  /// Repli hors ligne : entrées locales enrichies (affiches TMDB, biblio, vu, demandes).
  Future<UniverseData> _loadLocal(String order) async {
    final u = _local!;
    final api = _api;
    if (_localDetails == null && api != null) {
      final res = await Future.wait([
        api.tmdbDetailsBatch([for (final f in u.films) {'id': f.tmdbId, 'type': f.type}]),
        api.requests(),
      ]);
      // Indexé par « type:id » : un film et une série peuvent partager un id TMDB.
      final det = <String, Map<String, dynamic>>{};
      for (final d in res[0] as List<Map<String, dynamic>>) {
        final id = (d['tmdb_id'] is num) ? (d['tmdb_id'] as num).toInt() : 0;
        if (id > 0) det['${d['type'] == 'tv' ? 'tv' : 'movie'}:$id'] = d;
      }
      final reqs = <String, String>{};
      final rq = (res[1] as Map<String, dynamic>)['requests'];
      if (rq is List) {
        for (final r in rq.whereType<Map>()) {
          if ('${r['season'] ?? 0}' != '0' || '${r['episode'] ?? 0}' != '0') continue;
          var t = '${r['media_type'] ?? 'movie'}';
          if (t == 'series' || t == 'show') t = 'tv';
          var st = '${r['status'] ?? 'pending'}';
          if (st == 'rejected' || st == 'cancelled') st = 'refused';
          // Liste servie de la plus récente à la plus ancienne : la 1ʳᵉ vue l'emporte.
          reqs.putIfAbsent('$t:${r['tmdb_id']}', () => st);
        }
      }
      _localDetails = det;
      _localRequests = reqs;
    }
    final det = _localDetails ?? const {};
    final entries = <UniverseEntry>[];
    for (final e in u.entries(order)) {
      final d = det[e.key];
      var x = e.copyWith(
        title: '${d?['title'] ?? ''}'.isNotEmpty ? '${d!['title']}' : null,
        posterPath: '${d?['poster_path'] ?? ''}',
        backdropPath: '${d?['backdrop_path'] ?? ''}',
        overview: '${d?['overview'] ?? ''}',
        date: '${d?['release_date'] ?? d?['first_air_date'] ?? ''}',
        requested: _localRequests[e.key],
      );
      if (e.isTv) {
        final s = _app.series.where((s) => s.tmdbId == e.tmdbId).firstOrNull;
        if (s != null) x = x.copyWith(inLibrary: true, showKey: s.showKey, watched: s.watched);
      } else {
        final m = _app.movies.where((m) => m.tmdbId == e.tmdbId).firstOrNull;
        if (m != null) {
          final ip = _app.inProgress.where((p) => p.filePath == m.filePath).firstOrNull;
          x = x.copyWith(
            inLibrary: true,
            filePath: m.filePath,
            watched: m.watchStatus == 'watched',
            finished: ip?.finished ?? false,
            progress: (ip != null && ip.duration > 0) ? ip.position / ip.duration : 0,
          );
        }
      }
      entries.add(x);
    }
    return u.toData(order).withEntries(entries);
  }

  void _setOrder(String o) {
    if (o == _order) return;
    setState(() { _order = o; _scrolledToFocus = false; });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _load();
  }

  /// Amène le titre de la fiche d'origine à l'écran (2ᵉ ligne visible).
  void _scrollToFocus() {
    if (_scrolledToFocus || widget.focusTmdbId <= 0) return;
    final data = _cache[_order];
    if (data == null) return;
    final i = data.entries.indexWhere(_isFocus);
    _scrolledToFocus = true;
    if (i <= 1) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final head = _headKey.currentContext?.size?.height ?? 0;
      final target = head + (i - 1) * (_rowH + _rowGap);
      _scroll.jumpTo(target.clamp(0.0, _scroll.position.maxScrollExtent));
    });
  }

  bool _isFocus(UniverseEntry e) => e.tmdbId == widget.focusTmdbId && e.mediaType == widget.focusType;

  // ── Actions ─────────────────────────────────────────────────────────────
  Movie? _movieOf(UniverseEntry e) {
    for (final x in _app.movies) {
      if ((e.filePath.isNotEmpty && x.filePath == e.filePath) || (x.tmdbId == e.tmdbId && e.tmdbId > 0)) return x;
    }
    if (e.inLibrary && e.filePath.isNotEmpty) {
      return Movie(
        title: e.title, filePath: e.filePath, posterPath: e.posterPath, backdropPath: e.backdropPath,
        overview: e.overview, year: e.year, tmdbId: e.tmdbId, runtime: 0, voteAverage: 0, genres: const [],
      );
    }
    return null;
  }

  Future<void> _open(UniverseEntry e, {bool autoplay = false}) async {
    final nav = Navigator.of(context);
    // Le titre de la fiche d'où l'on vient : on referme simplement la feuille.
    if (_isFocus(e) && !autoplay) { nav.pop(); return; }
    Widget page;
    if (e.isTv) {
      Series? s;
      for (final x in _app.series) {
        if ((e.showKey.isNotEmpty && x.showKey == e.showKey) || (x.tmdbId == e.tmdbId && e.tmdbId > 0)) { s = x; break; }
      }
      if (s == null && e.inLibrary && e.showKey.isNotEmpty) {
        s = Series(
          name: e.title, showKey: e.showKey, posterPath: e.posterPath, backdropPath: e.backdropPath,
          overview: e.overview, firstAirDate: e.date, tmdbId: e.tmdbId, numberOfSeasons: 0, voteAverage: 0,
        );
      }
      page = s != null ? SeriesDetailScreen(series: s, startPlayback: autoplay) : TmdbDetailScreen(tmdbId: e.tmdbId, mediaType: 'tv');
    } else {
      final m = _movieOf(e);
      page = m != null ? MovieDetailScreen(movie: m) : TmdbDetailScreen(tmdbId: e.tmdbId, mediaType: 'movie');
    }
    // La feuille reste ouverte dessous : Retour ramène à l'ordre de visionnage.
    await nav.push(MaterialPageRoute(builder: (_) => page));
    if (!mounted) return;
    _refreshAfterVisit();
  }

  /// Vu / progression / demande ont pu changer pendant la visite.
  void _refreshAfterVisit() {
    _cache.removeWhere((k, _) => k != _order);
    if (_local != null) _localDetails = null;
    _load(silent: true);
  }

  /// « Prochain à voir » : un film se LANCE directement (reprise comprise), une série
  /// ouvre sa fiche (le CTA y choisit l'épisode).
  Future<void> _playNext(UniverseEntry e) async {
    if (!e.isTv) {
      final m = _movieOf(e);
      if (m != null && m.filePath.isNotEmpty) {
        await playMovieSmart(context, m);
        if (mounted) _refreshAfterVisit();
        return;
      }
    }
    await _open(e, autoplay: e.isTv);
  }

  String? _requestStatus(UniverseEntry e) => _api?.household.value.status(e.tmdbId, e.mediaType, season: e.season)
      ?? (e.requested == 'refused' ? 'refused' : null);

  Future<void> _request(UniverseEntry e) async {
    final api = _api;
    if (api == null || _reqBusy.contains(e.key) || Api.activeRequestStatuses.contains(_requestStatus(e))) return;
    // Le bouton devient inactif puis disparaît (« Demandé ») : on rend le focus à sa
    // ligne tout de suite, sinon la télécommande se retrouve sans repère.
    final rk = _rowKey(e);
    if (_btnNodes[rk]?.hasPrimaryFocus ?? false) _rowNodes[rk]?.requestFocus();
    setState(() => _reqBusy.add(e.key));
    // Contrat R1 : 409 = déjà demandé (même état que si on venait de le faire) ; 400 « déjà
    // dans la bibliothèque » n'est PAS une demande (avant : pris pour « Demandé »).
    final o = await api.sendRequest({
      'tmdb_id': e.tmdbId,
      'media_type': e.mediaType,
      'title': e.title,
      'year': e.year,
      'poster_path': e.posterPath,
      'overview': e.overview,
      'season': e.season,
      'episode': 0,
    });
    if (!mounted) return;
    final ok = o.ok || o.alreadyRequested;
    setState(() {
      _reqBusy.remove(e.key);
      if (ok) {
        _reqFailed.remove(e.key);
      } else if (!o.inLibrary) {
        _reqFailed.add(e.key);
      }
    });
    showRequestOutcome(context, o, title: e.title);
    if (o.inLibrary) _load(silent: true);   // relit l'univers : le titre passe « en biblio »
  }

  // ── Rendu ───────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final data = _cache[_order];
    if (widget.page) return _page(f);
    final next = data?.entries.where((e) => e.inLibrary && !e.seen).firstOrNull;
    return Column(
      mainAxisSize: widget.sidePanel ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(f),
        if (data != null && _api != null) ...[
          const SizedBox(height: CvSpace.s3),
          Align(
            alignment: Alignment.centerLeft,
            child: CvButton.ghost(
                label: tr('Bandes originales'), icon: Icons.music_note_rounded,
                size: CvButtonSize.sm, onPressed: _soundtracks),
          ),
        ],
        if (next != null && !_isFocus(next)) ...[
          const SizedBox(height: CvSpace.s3),
          _nextBanner(next, f),
        ],
        if (_orders.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: CvSpace.s3, bottom: CvSpace.s3),
            child: CvSegmented<String>(
              segments: [for (final o in _orders) CvSegment(o, tr(universeOrderLabel(o)))],
              selected: _order,
              autofocusSelected: widget.focusTmdbId <= 0 && next == null,
              onChanged: _setOrder,
            ),
          )
        else
          const SizedBox(height: CvSpace.s3),
        Flexible(fit: widget.sidePanel ? FlexFit.tight : FlexFit.loose, child: _body(f)),
      ],
    );
  }

  Widget _page(CvFormat f) {
    final data = _cache[_order];
    final gutter = CvSpace.gutter(f);
    final ready = data != null && data.entries.isNotEmpty;
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverToBoxAdapter(
          child: Column(key: _headKey, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _hero(f),
            if (_orders.length > 1)
              Padding(
                padding: EdgeInsets.fromLTRB(gutter, CvSpace.s2, gutter, CvSpace.s3),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: CvSegmented<String>(
                    segments: [for (final o in _orders) CvSegment(o, tr(universeOrderLabel(o)))],
                    selected: _order,
                    onChanged: _setOrder,
                  ),
                ),
              ),
          ]),
        ),
        if (!ready)
          SliverToBoxAdapter(
            child: Padding(padding: EdgeInsets.symmetric(horizontal: gutter), child: _body(f)),
          )
        else
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            sliver: SliverFixedExtentList(
              itemExtent: _rowH + _rowGap,
              delegate: SliverChildBuilderDelegate(
                (context, i) => Padding(
                  padding: const EdgeInsets.only(bottom: _rowGap),
                  child: CvRise(index: i, enabled: _intro, child: _row(data.entries[i], f)),
                ),
                childCount: data.entries.length,
              ),
            ),
          ),
        SliverToBoxAdapter(child: SizedBox(height: CvSpace.s8 + MediaQuery.paddingOf(context).bottom)),
      ],
    );
  }

  /// Grand en-tête : image, titre, progression, « Continuer » et bandes originales.
  Widget _hero(CvFormat f) {
    final data = _cache[_order];
    final api = _api;
    final gutter = CvSpace.gutter(f);
    final name = data?.name.isNotEmpty == true ? data!.name : widget.universe.name;
    final art = data == null
        ? ''
        : (data.backdropPath.isNotEmpty
            ? data.backdropPath
            : (data.entries.where((e) => e.backdropPath.isNotEmpty).firstOrNull?.backdropPath ?? ''));
    final next = data?.entries.where((e) => e.inLibrary && !e.seen && !e.unreleased).firstOrNull;
    final ratio = (data != null && data.distinct > 0) ? data.seenCount / data.distinct : 0.0;
    final screen = MediaQuery.sizeOf(context);
    String stats = '';
    if (data != null && data.entries.isNotEmpty) {
      stats = '${tr('{owned} / {total} possédés', {'owned': data.owned, 'total': data.distinct})} · ${trn(data.seenCount, '{n} vu', '{n} vus')}';
      if (data.upcomingCount > 0) stats += ' · ${tr('{n} à venir', {'n': data.upcomingCount})}';
    }
    final play = next == null
        ? null
        : CvButton.play(
            label: '${next.inProgress ? tr('Reprendre') : tr('Continuer')} · ${next.title}',
            expand: f.isPhone,
            onPressed: () => _playNext(next),
          );
    final music = data == null || api == null
        ? null
        : CvButton.secondary(
            label: tr('Bandes originales'), icon: Icons.music_note_rounded,
            expand: f.isPhone, onPressed: _soundtracks);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: (screen.height * 0.5).clamp(320.0, 520.0)),
      child: Stack(children: [
        if (art.isNotEmpty && api != null)
          Positioned.fill(
            child: CachedNetworkImage(
              imageUrl: api.imageUrl(art, size: 'w1280'),
              memCacheWidth: decodeCap(context, screen.width, maxCap: 1280),
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              errorWidget: (_, __, ___) => const ColoredBox(color: CvColors.surface2),
            ),
          ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0, 0.35, 0.72, 1],
                colors: [
                  CvColors.bg.withValues(alpha: 0.45),
                  CvColors.bg.withValues(alpha: 0.2),
                  CvColors.bg.withValues(alpha: 0.82),
                  CvColors.bg,
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, MediaQuery.paddingOf(context).top + CvSpace.s2, gutter, CvSpace.s3),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Align(
              alignment: Alignment.centerLeft,
              child: CvIconButton(
                  icon: Icons.arrow_back_rounded, tooltip: tr('Retour'), onImage: true,
                  onPressed: () => Navigator.maybePop(context)),
            ),
            SizedBox(height: (screen.height * 0.16).clamp(72.0, 180.0)),
            Text(tr('ORDRE DE VISIONNAGE'), style: CvType.overline(f).copyWith(color: CvColors.gold)),
            const SizedBox(height: CvSpace.s1),
            Semantics(
              header: true,
              child: Text(name, maxLines: 3, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
            ),
            if (stats.isNotEmpty) ...[
              const SizedBox(height: CvSpace.s2),
              Text(stats, style: CvType.bodySm(f).copyWith(fontFeatures: CvType.tabular)),
              const SizedBox(height: CvSpace.s2),
              Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: CvProgressBar(value: ratio),
                ),
              ),
            ],
            const SizedBox(height: CvSpace.s4),
            if (f.isPhone) ...[
              if (play != null) play,
              if (play != null && music != null) const SizedBox(height: CvSpace.s2),
              if (music != null) music,
            ] else
              Wrap(spacing: CvSpace.s3, runSpacing: CvSpace.s2, children: [
                if (play != null) play,
                if (music != null) music,
              ]),
          ]),
        ),
      ]),
    );
  }

  /// Les morceaux de la saga dans la bibliothèque musicale du serveur.
  Future<void> _soundtracks() async {
    final api = _api;
    if (api == null) return;
    final data = _cache[_order];
    final name = data?.name.isNotEmpty == true ? data!.name : widget.universe.name;
    await CvSheet.show<void>(context, builder: (_) => _SagaSoundtracks(api: api, name: name));
  }

  Widget _header(CvFormat f) {
    final data = _cache[_order];
    final name = data?.name.isNotEmpty == true ? data!.name : widget.universe.name;
    String sub;
    if (data != null && data.entries.isNotEmpty) {
      sub = '${tr('{owned} / {total} possédés', {'owned': data.owned, 'total': data.distinct})} · ${trn(data.seenCount, '{n} vu', '{n} vus')}';
      final soon = data.upcomingCount;
      if (soon > 0) sub += ' · ${tr('{n} à venir', {'n': soon})}';
    } else if (widget.universe.total > 0) {
      // « titres » = films/séries ici (la clé « {n} titres » est prise par la musique : songs).
      sub = CvLang.isEn
          ? (widget.universe.total == 1 ? '1 title' : '${widget.universe.total} titles')
          : tr('{n} titres', {'n': widget.universe.total});
    } else {
      sub = tr('Ordre de visionnage');
    }
    final ratio = (data != null && data.distinct > 0) ? data.seenCount / data.distinct : 0.0;
    return Row(children: [
      Container(
        width: 44,
        height: 44,
        alignment: Alignment.center,
        decoration: const BoxDecoration(color: CvColors.accentSoft, borderRadius: CvRadius.brMd),
        child: const Icon(Icons.auto_awesome_motion_rounded, color: CvColors.accent, size: CvSizes.iconLg),
      ),
      const SizedBox(width: CvSpace.s3),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('ORDRE DE VISIONNAGE'), style: CvType.overline(f).copyWith(color: CvColors.gold)),
          const SizedBox(height: 2),
          Semantics(
            header: true,
            child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
          ),
          const SizedBox(height: CvSpace.s1),
          Row(children: [
            Flexible(
              child: Text(sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(fontFeatures: CvType.tabular)),
            ),
            if (ratio > 0) ...[
              const SizedBox(width: CvSpace.s2),
              SizedBox(width: 80, child: CvProgressBar(value: ratio)),
            ],
          ]),
        ]),
      ),
    ]);
  }

  /// Bandeau « Prochain à voir » : le 1ᵉʳ titre possédé et pas encore vu, dans l'ordre.
  Widget _nextBanner(UniverseEntry e, CvFormat f) {
    final api = _api;
    return Container(
      padding: const EdgeInsets.all(CvSpace.s3),
      decoration: CvDecorations.solid(color: CvColors.surface2, radius: CvRadius.lg),
      child: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(CvRadius.card(f)),
          child: SizedBox(
            width: 40,
            height: 60,
            child: (e.posterPath.isNotEmpty && api != null)
                ? CachedNetworkImage(
                    imageUrl: api.imageUrl(e.posterPath, size: 'w185'),
                    memCacheWidth: decodeCap(context, 40),
                    fit: BoxFit.cover,
                    errorWidget: (_, __, ___) => const ColoredBox(color: CvColors.surface3),
                  )
                : const ColoredBox(color: CvColors.surface3),
          ),
        ),
        const SizedBox(width: CvSpace.s3),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('PROCHAIN À VOIR · N° {n}', {'n': e.position}), style: CvType.overline(f).copyWith(color: CvColors.accent)),
            Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
            if (e.inProgress)
              Text(tr('En cours · vu à {p} %', {'p': (e.progress * 100).round()}),
                  style: CvType.caption(f).copyWith(color: CvColors.accent)),
          ]),
        ),
        const SizedBox(width: CvSpace.s2),
        CvButton.play(
          label: e.inProgress ? tr('Reprendre') : (e.isTv ? tr('Voir') : tr('Lecture')),
          size: CvButtonSize.sm,
          autofocus: widget.focusTmdbId <= 0,
          onPressed: () => _playNext(e),
        ),
      ]),
    );
  }

  Widget _body(CvFormat f) {
    final data = _cache[_order];
    if (data == null && _error) return _errorState();
    if (data == null || (_loading && data.entries.isEmpty)) return _skeleton(f);
    if (data.entries.isEmpty) {
      return CvEmpty(
        icon: Icons.auto_awesome_motion_outlined,
        title: CvLang.isEn ? 'No titles' : tr('Aucun titre'),
        message: tr('Aucun titre dans cet univers pour le moment.'),
      );
    }
    // Focus initial (§7.5) : le titre de la fiche d'origine ; sinon le bandeau
    // « Prochain » ou l'onglet actif ; sans onglets ni bandeau, la première ligne.
    var focusIdx = widget.focusTmdbId > 0 ? data.entries.indexWhere(_isFocus) : -1;
    if (focusIdx < 0 && _orders.length <= 1 && !data.entries.any((e) => e.inLibrary && !e.seen)) focusIdx = 0;
    return FocusTraversalGroup(
      child: ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.only(bottom: CvSpace.s6),
        itemExtent: _rowH + _rowGap,
        itemCount: data.entries.length,
        itemBuilder: (c, i) => Padding(
          padding: const EdgeInsets.only(bottom: _rowGap),
          child: _row(data.entries[i], f, autofocus: i == focusIdx),
        ),
      ),
    );
  }

  Widget _skeleton(CvFormat f) => CvSkeletonScope(
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: CvSpace.s6),
          physics: const NeverScrollableScrollPhysics(),
          shrinkWrap: true,
          itemCount: 5,
          itemBuilder: (_, __) => Container(
            height: 104,
            margin: const EdgeInsets.only(bottom: _rowGap),
            padding: const EdgeInsets.all(CvSpace.s2),
            decoration: CvDecorations.solid(radius: CvRadius.lg, bordered: false),
            child: const Row(children: [
              SizedBox(width: 30),
              CvSkeleton(width: 58, height: 87),
              SizedBox(width: CvSpace.s3),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                  CvSkeleton.line(width: 90, height: 10),
                  SizedBox(height: CvSpace.s2),
                  CvSkeleton.line(width: 170, height: 14),
                  SizedBox(height: CvSpace.s2),
                  CvSkeleton.line(width: 70, height: 18),
                ]),
              ),
            ]),
          ),
        ),
      );

  Widget _errorState() => CvError(
        title: tr('Impossible de charger cet univers'),
        message: tr('Le serveur ne répond pas. Vérifie la connexion puis réessaie.'),
        onRetry: _load,
      );

  // Ligne (§7.1) : focus = fond surface-3 + barre blanche à gauche, sans zoom.
  Widget _row(UniverseEntry e, CvFormat f, {bool autofocus = false}) {
    final k = _rowKey(e);
    final rowNode = _nodeFor(_rowNodes, k);
    // Pont D-pad ligne ⇄ bouton « Demander » (voir _rowNodes). Le Focus englobant ne
    // prend jamais le focus lui-même : il voit seulement passer les touches.
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, ev) {
        if (ev is! KeyDownEvent) return KeyEventResult.ignored;
        final btn = _btnNodes[k];
        if (btn == null || btn.context == null) return KeyEventResult.ignored;
        if (ev.logicalKey == LogicalKeyboardKey.arrowRight && rowNode.hasPrimaryFocus && btn.canRequestFocus) {
          btn.requestFocus();
          return KeyEventResult.handled;
        }
        if (ev.logicalKey == LogicalKeyboardKey.arrowLeft && btn.hasPrimaryFocus) {
          rowNode.requestFocus();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: _rowTile(e, rowNode, autofocus, f),
    );
  }

  Widget _rowTile(UniverseEntry e, FocusNode rowNode, bool autofocus, CvFormat f) {
    final here = _isFocus(e);
    final next = _cache[_order]?.entries.where((x) => x.inLibrary && !x.seen && !x.unreleased).firstOrNull;
    final upNext = next != null && next.position == e.position && next.key == e.key;
    return CvFocusable(
      focusNode: rowNode,
      radius: CvRadius.lg,
      focusScale: 1.0,
      showRing: false,
      halo: false,
      autofocus: autofocus,
      semanticLabel: '${e.position}. ${e.title}',
      onTap: () => _open(e),
      builder: (context, focused) => AnimatedContainer(
        duration: CvMotion.of(context, CvMotion.fast),
        curve: CvMotion.standard,
        decoration: BoxDecoration(
          color: focused ? CvColors.surface3 : (here || upNext ? CvColors.accentSoft : CvColors.surface1),
          borderRadius: CvRadius.brLg,
          border: Border.all(color: here || upNext ? CvColors.accent.withValues(alpha: 0.55) : CvColors.stroke1),
        ),
        child: Stack(children: [
          if (focused)
            Positioned(
              left: 0,
              top: CvSpace.s3,
              bottom: CvSpace.s3,
              child: Container(
                width: 3,
                decoration: const BoxDecoration(color: CvColors.focusRing, borderRadius: CvRadius.brXs),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(0, CvSpace.s2, CvSpace.s3, CvSpace.s2),
            child: Row(children: [
              SizedBox(
                width: 36,
                child: Text('${e.position}',
                    textAlign: TextAlign.center,
                    style: CvType.title(f).copyWith(
                        color: e.inLibrary ? CvColors.text1 : CvColors.text3, fontFeatures: CvType.tabular)),
              ),
              _poster(e, f),
              const SizedBox(width: CvSpace.s3),
              Expanded(child: _info(e, here, upNext, f)),
              if (widget.page && e.inLibrary && !e.unreleased) ...[
                const SizedBox(width: CvSpace.s2),
                CvIconButton(
                    icon: Icons.play_arrow_rounded,
                    tooltip: tr('Lecture : {title}', {'title': e.title}),
                    onPressed: () => _playNext(e)),
              ],
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _poster(UniverseEntry e, CvFormat f) {
    final api = _api;
    final w = f.isTv ? 72.0 : 58.0;
    final fallback = ColoredBox(
      color: CvColors.surface2,
      child: Center(
        child: Icon(e.isTv ? Icons.tv_rounded : Icons.movie_rounded, color: CvColors.text3, size: CvSizes.iconMd),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(CvRadius.card(f)),
      child: SizedBox(
        width: w,
        height: w * 1.5,
        child: Stack(fit: StackFit.expand, children: [
          if (e.posterPath.isNotEmpty && api != null)
            CachedNetworkImage(
              imageUrl: api.imageUrl(e.posterPath, size: 'w185'),
              memCacheWidth: decodeCap(context, w),
              fit: BoxFit.cover,
              placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
              errorWidget: (_, __, ___) => fallback,
            )
          else
            fallback,
          // Titre absent de la biblio : affiche atténuée (lecture « pas chez nous » à 3 m).
          if (!e.inLibrary) ColoredBox(color: CvColors.bg.withValues(alpha: 0.4)),
          if (e.seen)
            const Positioned(right: CvSpace.s1, bottom: CvSpace.s1, child: CvWatchedDisc(size: 18)),
          if (e.inProgress)
            Positioned(left: 0, right: 0, bottom: 0, child: CvProgressBar(value: e.progress, onImage: true)),
        ]),
      ),
    );
  }

  Widget _info(UniverseEntry e, bool here, bool upNext, CvFormat f) {
    final meta = <String>[
      e.isTv ? tr('Série') : tr('Film'),
      if (e.year > 0) '${e.year}',
      if (e.label.isNotEmpty) e.label,
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(children: [
          if (upNext) ...[
            Text(tr('À suivre'), style: CvType.caption(f).copyWith(color: CvColors.accent, fontWeight: FontWeight.w700)),
            const SizedBox(width: CvSpace.s2),
          ],
          Flexible(
            child: Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f)),
          ),
          if (here) ...[
            const SizedBox(width: CvSpace.s2),
            CvBadge(kind: CvBadgeKind.newEpisode, label: tr('Cette fiche')),
          ],
        ]),
        const SizedBox(height: 2),
        Text(e.title,
            maxLines: _rich ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w700, color: CvColors.text1)),
        if (_rich && e.overview.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(e.overview, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: CvType.caption(f).copyWith(color: CvColors.text3)),
        ],
        if (!(widget.page && e.inLibrary && !e.seen && !e.inProgress && !e.unreleased)) ...[
          const SizedBox(height: CvSpace.s1 + 2),
          _status(e, f),
        ],
      ],
    );
  }

  /// État PAR COMPTE : Vu › En cours › Disponible (biblio) ; hors biblio :
  /// Demandé › Accepté › Indisponible (pas encore sorti) › Refusé + Redemander › Demander.
  Widget _status(UniverseEntry e, CvFormat f) {
    final req = _requestStatus(e);
    if (e.seen) return CvBadge(kind: CvBadgeKind.watched, label: tr('Vu'));
    if (e.inLibrary && e.inProgress) {
      return Text(tr('En cours · vu à {p} %', {'p': (e.progress * 100).round()}),
          style: CvType.caption(f).copyWith(color: CvColors.accent, fontFeatures: CvType.tabular));
    }
    if (e.inLibrary) return CvBadge(kind: CvBadgeKind.tech, label: tr('Disponible'));
    if (Api.activeRequestStatuses.contains(req)) return CvBadge(kind: CvBadgeKind.progress, label: tr('Déjà demandé'));
    if (e.unreleased) {
      return CvBadge(kind: CvBadgeKind.unavailable, label: e.year > 0 ? tr('Sortie {year}', {'year': e.year}) : tr('Pas encore sorti'));
    }
    if (req == 'refused') {
      return Row(children: [
        CvBadge(kind: CvBadgeKind.unavailable, label: tr('Refusé')),
        const SizedBox(width: CvSpace.s2),
        _requestButton(e, tr('Redemander'), f),
      ]);
    }
    // Échec du dernier envoi : le libellé le dit (le toast peut être masqué par la feuille).
    return _requestButton(e, _reqFailed.contains(e.key) ? tr('Échec · réessayer') : tr('Demander'), f);
  }

  // Bouton « ⊕ Demander » (§6.5 request) : focusable à part dans la ligne (→ au D-pad).
  Widget _requestButton(UniverseEntry e, String label, CvFormat f) {
    final busy = _reqBusy.contains(e.key);
    return CvFocusable(
      focusNode: _nodeFor(_btnNodes, _rowKey(e)),
      radius: CvRadius.xs,
      focusScale: CvFocusStyle.controlScaleFor(context),
      enabled: !busy,
      semanticLabel: '$label ${e.title}',
      onTap: () => _request(e),
      builder: (context, focused) {
        final inv = focused && f.isTv;
        final fg = inv ? CvColors.ctaInk : CvColors.accent;
        return Container(
          height: CvSizes.badgeHeight(f) + 6,
          padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2),
          decoration: BoxDecoration(
            color: inv ? CvColors.cta : CvColors.accentSoft,
            borderRadius: CvRadius.brXs,
            border: Border.all(color: inv ? CvColors.cta : CvColors.accent.withValues(alpha: 0.45)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            busy
                ? SizedBox.square(
                    dimension: CvSizes.iconSm - 3,
                    child: CircularProgressIndicator(strokeWidth: 2, color: fg))
                : Icon(Icons.add_circle_outline_rounded, size: CvSizes.iconSm - 2, color: fg),
            const SizedBox(width: CvSpace.s1),
            Text(label.toUpperCase(), style: CvType.badge(f).copyWith(color: fg)),
          ]),
        );
      },
    );
  }
}

class _SagaSoundtracks extends StatefulWidget {
  const _SagaSoundtracks({required this.api, required this.name});
  final Api api;
  final String name;
  @override
  State<_SagaSoundtracks> createState() => _SagaSoundtracksState();
}

class _SagaSoundtracksState extends State<_SagaSoundtracks> {
  late final Future<Map<String, dynamic>> _search = widget.api.musicSearch(widget.name);

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return FutureBuilder<Map<String, dynamic>>(
      future: _search,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SizedBox(height: 180, child: Center(child: CircularProgressIndicator()));
        }
        final tracks = [
          for (final t in (snap.data?['tracks'] as List? ?? const []))
            if (t is Map) Map<String, dynamic>.from(t),
        ];
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('Bandes originales').toUpperCase(), style: CvType.overline(f).copyWith(color: CvColors.gold)),
          const SizedBox(height: 2),
          Text(widget.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
          const SizedBox(height: CvSpace.s3),
          if (tracks.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: CvSpace.s4),
              child: Text(tr('Aucun titre de ta musique ne correspond à cette saga.'), style: CvType.bodySm(f)),
            )
          else ...[
            Align(
              alignment: Alignment.centerLeft,
              child: CvButton.play(
                  label: tr('Tout lire'), size: CvButtonSize.sm, autofocus: f.isTv,
                  onPressed: () => MusicController.instance.play(tracks, 0)),
            ),
            const SizedBox(height: CvSpace.s2),
            for (var i = 0; i < tracks.length && i < 60; i++) _track(tracks, i, f),
          ],
          const SizedBox(height: CvSpace.s3),
          Align(
            alignment: Alignment.centerLeft,
            child: CvButton.ghost(
                label: tr('Écouter la bande originale'), icon: Icons.open_in_new_rounded,
                size: CvButtonSize.sm, onPressed: () => Soundtrack.pick(context, widget.name)),
          ),
        ]);
      },
    );
  }

  Widget _track(List<Map<String, dynamic>> tracks, int i, CvFormat f) {
    final t = tracks[i];
    final cover = t['has_cover'] == 1 ? '${t['id']}' : '${t['cover_id'] ?? t['id']}';
    final title = '${t['title'] ?? ''}';
    final artist = '${t['artist'] ?? ''}';
    return CvFocusable(
      onTap: () => MusicController.instance.play(tracks, i),
      radius: CvRadius.md,
      focusScale: 1,
      semanticLabel: tr('Écouter {title}, {artist}', {'title': title, 'artist': artist}),
      builder: (context, focused) => Container(
        color: focused ? CvColors.surface3 : Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s1),
        child: Row(children: [
          ClipRRect(
            borderRadius: CvRadius.brSm,
            child: SizedBox(
              width: CvSpace.s10,
              height: CvSpace.s10,
              child: CachedNetworkImage(
                imageUrl: widget.api.musicCoverUrl(cover),
                memCacheWidth: decodeCap(context, CvSpace.s10),
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) => const ColoredBox(color: CvColors.surface3),
              ),
            ),
          ),
          const SizedBox(width: CvSpace.s3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: CvType.bodySm(f).copyWith(color: CvColors.text1, fontWeight: FontWeight.w600)),
              if (artist.isNotEmpty) Text(artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f)),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Carte « Fait partie de : univers (n° 7 sur 34) » des fiches film et série.
/// Interroge `/api/universes/for` ; ancien serveur → univers locaux, puis
/// [collectionFallback] (saga TMDB construite par la fiche film).
class UniverseMembership extends StatefulWidget {
  final int tmdbId;
  final String type; // 'movie' | 'tv'
  final Universe? collectionFallback;
  final EdgeInsetsGeometry padding;
  const UniverseMembership({
    super.key,
    required this.tmdbId,
    required this.type,
    this.collectionFallback,
    this.padding = const EdgeInsets.only(top: 8, bottom: 2),
  });

  @override
  State<UniverseMembership> createState() => _UniverseMembershipState();
}

class _UniverseMembershipState extends State<UniverseMembership> {
  List<UniverseRef>? _refs;
  bool _serverOk = true;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void didUpdateWidget(covariant UniverseMembership old) {
    super.didUpdateWidget(old);
    if (old.tmdbId != widget.tmdbId || old.type != widget.type) _fetch();
  }

  Future<void> _fetch() async {
    final id = widget.tmdbId, type = widget.type;
    final api = context.read<AppState>().api;
    final r = api == null ? null : await api.universesFor(id, type);
    if (!mounted || id != widget.tmdbId || type != widget.type) return;
    setState(() {
      _serverOk = r != null;
      _refs = r == null
          ? localUniverseRefs(id, type)
          : [for (final j in r) UniverseRef.fromJson(j)].where((u) => u.id.isNotEmpty).toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    var refs = _refs ?? const <UniverseRef>[];
    final fb = widget.collectionFallback;
    if (_refs != null && !_serverOk && refs.isEmpty && fb != null) {
      final i = fb.films.indexWhere((f) => f.tmdbId == widget.tmdbId);
      refs = [UniverseRef(id: '', name: fb.name, position: i + 1, total: fb.films.length, local: fb)];
    }
    if (refs.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: widget.padding,
      child: Column(children: [
        for (int i = 0; i < refs.length && i < 2; i++)
          Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : CvSpace.s2), child: _card(refs[i])),
      ]),
    );
  }

  Widget _card(UniverseRef r) {
    final f = CvTokens.of(context).format;
    final where = (r.position > 0 && r.total > 0)
        ? tr("N° {n} sur {total} · voir l'ordre de visionnage", {'n': r.position, 'total': r.total})
        : tr("Voir l'ordre de visionnage");
    return CvFocusable(
      radius: CvRadius.lg,
      focusScale: CvFocusStyle.controlScaleFor(context),
      semanticLabel: tr('Fait partie de {name}, {where}', {'name': r.name, 'where': where}),
      onTap: () => showUniverseSheet(context, r, focusTmdbId: widget.tmdbId, focusType: widget.type),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4, vertical: CvSpace.s3),
        decoration: CvDecorations.solid(radius: CvRadius.lg),
        child: Row(children: [
          Container(
            width: 42,
            height: 42,
            alignment: Alignment.center,
            decoration: const BoxDecoration(color: CvColors.accentSoft, borderRadius: CvRadius.brMd),
            child: const Icon(Icons.auto_awesome_motion_rounded, color: CvColors.accent, size: CvSizes.iconMd),
          ),
          const SizedBox(width: CvSpace.s3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('FAIT PARTIE DE'), style: CvType.overline(f).copyWith(color: CvColors.gold)),
              const SizedBox(height: 2),
              Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
              Text(where, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f)),
            ]),
          ),
          const Icon(Icons.chevron_right_rounded, color: CvColors.text2),
        ]),
      ),
    );
  }
}
