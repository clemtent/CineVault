import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../api.dart';
import '../app_state.dart';
import '../design/cv_detail.dart';
import '../i18n.dart';
import '../models.dart';
import '../request_actions.dart';
import '../theme.dart' show decodeCap;
import '../trailer.dart';
import '../widgets.dart' show CvFocusable;
import 'actor_screen.dart';
import 'creator_screen.dart';
import 'detail_screen.dart';
import 'director_screen.dart';
import 'series_detail_screen.dart';

/// Fiche TMDB d'un titre ABSENT (ou pas encore relié) de la bibliothèque — l'écran où
/// l'on décide de demander (FICHE-15) : même squelette que les fiches de la biblio
/// (héros, méta, CTA « Demander » qui respecte le statut de MA demande, bande-annonce,
/// synopsis, faits, distribution, séries similaires, saisons demandables).
class TmdbDetailScreen extends StatefulWidget {
  final int tmdbId;
  final String mediaType; // 'movie' | 'tv'
  const TmdbDetailScreen({super.key, required this.tmdbId, required this.mediaType});

  @override
  State<TmdbDetailScreen> createState() => _TmdbDetailScreenState();
}

class _TmdbDetailScreenState extends State<TmdbDetailScreen> with RequestPageUpdates<TmdbDetailScreen> {
  @override
  void refreshRequestState() { _loadRequests(); }

  late final Api _api;
  Map<String, dynamic>? _d;
  bool _loading = true;

  // MES demandes pour CE titre (type + id TMDB), par "saison-épisode" (0-0 = le titre
  // entier) → statut : 'pending' | 'accepted' | 'added' = en cours (bloque un nouveau
  // clic) ; 'refused' / 'not_found' = refusée / introuvable (on peut la refaire).
  final Map<String, String> _reqStatus = {};
  final Map<String, int> _reqIds = {};   // même clé → id de MA demande (« Retirer »)
  final Set<String> _pending = {};
  // Le serveur a répondu « déjà dans la bibliothèque » (400) à une demande du titre entier.
  bool _inLibServer = false;
  final Map<int, List<dynamic>> _eps = {}; // saison -> épisodes
  final Set<int> _expanded = {};
  final Set<int> _loadingSeason = {};
  String? _trailer;                   // null = pas cherchée ; '' = aucune
  List<dynamic> _similar = const [];  // titres similaires (biblio d'abord, puis TMDB)

  bool get _isTv => widget.mediaType == 'tv';

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
  }

  Future<void> _load() async {
    // Les demandes sont chargées À PART : un incident sur /api/requests ne doit ni
    // retarder ni faire échouer la fiche elle-même.
    _loadRequests();
    if (mounted && !_loading) setState(() => _loading = true);
    try {
      final d = await _api.tmdbDetail(widget.mediaType, widget.tmdbId);
      if (mounted) setState(() { _d = d; _loading = false; });
      final title = '${d['title'] ?? ''}';
      _api.trailerKey(widget.tmdbId, widget.mediaType, title).then((k) {
        if (mounted) setState(() => _trailer = k ?? '');
      });
      // Similaires (FICHE-15) : GET /api/movies/similar pour les films (biblio d'abord,
      // puis recommandations TMDB) ; séries : route historique, la nouvelle en repli.
      if (_isTv) {
        _api.seriesSimilar(widget.tmdbId).then((s) async {
          if (!mounted) return;
          if (s.isNotEmpty) {
            setState(() => _similar = s);
            return;
          }
          final l = await _api.similar(widget.tmdbId, 'tv');
          if (mounted && l != null && l.isNotEmpty) setState(() => _similar = l);
        });
      } else {
        _api.similar(widget.tmdbId, 'movie').then((l) {
          if (mounted && l != null && l.isNotEmpty) setState(() => _similar = l);
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Demande « en cours » (bloque un nouveau clic) pour cette saison/épisode.
  String? _activeStatus(String key) {
    final parts = key.split('-');
    return _api.household.value.status(widget.tmdbId, _isTv ? 'tv' : 'movie',
        season: int.parse(parts.first), episode: int.parse(parts.last));
  }
  bool _isRequested(String key) => _activeStatus(key) != null;

  /// Ma dernière demande pour cette saison/épisode a été refusée ou déclarée introuvable
  /// (et rien d'actif) : on peut la refaire.
  bool _isRefused(String key) {
    final st = _reqStatus[key];
    return st == 'refused';
  }

  Future<void> _loadRequests() async {
    final res = await _api.requests();   // ne lève jamais (liste vide si échec)
    if (!mounted) return;
    final me = context.read<AppState>().user?.id;
    // Clé type + id TMDB : un film et une série peuvent partager le même id TMDB.
    final prefix = '${_isTv ? 'tv' : 'movie'}:${widget.tmdbId}:';
    final out = <String, String>{};
    final ids = <String, int>{};
    for (final r in (res['requests'] as List?) ?? const []) {
      if (r is! Map) continue;
      final k = Api.requestKey(r);
      if (!k.startsWith(prefix)) continue;
      // Seul le membre qui a fait la demande peut la retirer depuis une fiche.
      if (!isMyRequest(r, me)) continue;
      final sub = k.substring(prefix.length);   // "saison-épisode"
      final st = normRequestStatus(r['status']);
      final cur = out[sub];
      // Une demande active l'emporte toujours sur un ancien refus (liste : récentes d'abord).
      if (cur == null ||
          (!Api.activeRequestStatuses.contains(cur) && Api.activeRequestStatuses.contains(st))) {
        out[sub] = st;
        ids[sub] = int.tryParse('${r['id'] ?? ''}') ?? 0;
      }
    }
    setState(() {
      _reqStatus
        ..clear()
        ..addAll(out);
      _reqIds
        ..clear()
        ..addAll(ids);
    });
  }

  String _fmtDate(String iso) {
    final p = iso.split('-');
    if (p.length != 3) return iso;
    const mois = ['janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', 'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.'];
    final m = int.tryParse(p[1]) ?? 0;
    if (m < 1 || m > 12) return iso;
    if (CvLang.isEn) return '${cvMonthName(m, short: true)} ${int.tryParse(p[2]) ?? p[2]}, ${p[0]}';
    return '${int.tryParse(p[2]) ?? p[2]} ${mois[m - 1]} ${p[0]}';
  }

  /// Libellé d'une demande pour les messages (« Dune — saison 2 », « … — S2 · É4 »).
  String _reqLabel(int season, int episode) {
    final t = '${_d?['title'] ?? ''}';
    if (season <= 0) return t;
    return episode > 0
        ? tr('{title} — S{s} · É{e}', {'title': t, 's': season, 'e': episode})
        : tr('{title} — saison {s}', {'title': t, 's': season});
  }

  Future<void> _req({int season = 0, int episode = 0}) async {
    final key = '$season-$episode';
    if (_isRequested(key) || _pending.contains(key)) return;
    setState(() => _pending.add(key));
    final d = _d!;
    // sendRequest ne lève jamais (réseau coupé → status 0) : le bouton ne reste plus
    // bloqué sur son sablier.
    final o = await _api.sendRequest({
      'tmdb_id': widget.tmdbId,
      'media_type': widget.mediaType,
      'title': d['title'],
      'year': d['year'],
      'poster_path': d['poster_path'],
      'overview': d['overview'],
      'season': season,
      'episode': episode,
    });
    if (!mounted) return;
    setState(() {
      _pending.remove(key);
      if (o.ok || o.alreadyRequested) {
        // Créée, ou déjà demandée (409) : le bouton devient « Déjà demandé ✓ ».
        _reqStatus[key] = o.ok ? 'pending' : normRequestStatus(o.request?['status']);
        if (o.requestId > 0) _reqIds[key] = o.requestId;
      } else if (o.inLibrary && season == 0 && episode == 0) {
        _inLibServer = true;   // « Déjà dans ta bibliothèque » (+ Regarder si trouvé)
      }
    });
    showRequestOutcome(context, o, title: _reqLabel(season, episode));
    // Sans identifiant renvoyé (ancien serveur) : relit mes demandes pour pouvoir la retirer.
    if ((o.ok || o.alreadyRequested) && o.requestId <= 0) _loadRequests();
  }

  /// « Retirer ma demande » (confirmation) pour cette saison/épisode (« 0-0 » = le titre).
  Future<void> _withdraw([String key = '0-0']) async {
    var id = _reqIds[key] ?? 0;
    if (id <= 0) {
      await _loadRequests();
      id = _reqIds[key] ?? 0;
    }
    if (!mounted) return;
    if (id <= 0) {
      CvToast.show(context, tr('Demande introuvable sur le serveur — réessaie dans un instant.'),
          kind: CvToastKind.warning);
      return;
    }
    final p = key.split('-');
    final done = await withdrawRequest(context,
        id: id, title: _reqLabel(int.tryParse(p.first) ?? 0, int.tryParse(p.last) ?? 0));
    if (!done || !mounted) return;
    setState(() {
      _reqStatus.remove(key);
      _reqIds.remove(key);
    });
    await _loadRequests();
  }

  Future<void> _toggleSeason(int sn) async {
    if (_expanded.contains(sn)) {
      setState(() => _expanded.remove(sn));
      return;
    }
    setState(() => _expanded.add(sn));
    if (!_eps.containsKey(sn)) {
      setState(() => _loadingSeason.add(sn));
      final eps = await _api.tmdbSeason(widget.tmdbId, sn);
      if (!mounted) return;
      setState(() { _eps[sn] = eps; _loadingSeason.remove(sn); });
    }
  }

  void _watch() {
    final app = context.read<AppState>();
    if (_isTv) {
      final s = app.series.where((x) => x.tmdbId == widget.tmdbId).cast<Series?>().firstWhere((x) => x != null, orElse: () => null);
      if (s != null) {
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: s)));
        return;
      }
    } else {
      final m = app.movies.where((x) => x.tmdbId == widget.tmdbId).cast<Movie?>().firstWhere((x) => x != null, orElse: () => null);
      if (m != null) {
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: m)));
        return;
      }
    }
    CvToast.show(context, tr('Introuvable en bibliothèque'), kind: CvToastKind.warning);
  }

  // Bande-annonce dans le lecteur de l'app : le serveur la PRÉPARE d'abord (trailer.dart),
  // vidéo suivante si YouTube bloque la première, message clair sinon.
  Future<void> _playTrailer() async {
    final exists = await playTrailer(context,
        tmdbId: widget.tmdbId,
        type: widget.mediaType,
        title: '${_d?['title'] ?? ''}',
        knownKey: _trailer);
    if (!exists && mounted) setState(() => _trailer = '');   // aucune : bouton masqué
  }

  // ── CTA : Regarder (en biblio) ou Demander selon le STATUT de ma demande ────
  // Contrat R1 : après une demande, le bouton devient « Déjà demandé ✓ » (inactif) et
  // « Retirer ma demande » apparaît ; « déjà dans la bibliothèque » (400) → Regarder si le
  // titre est dans le catalogue de l'app, sinon « Déjà dans ta bibliothèque ✓ ».

  Widget _cta(CvFormat f, bool inLib) {
    final List<Widget> buttons = [];
    // Le 1er bouton prend-il le focus initial (TV) ? Sinon, il passe au suivant.
    var primaryFocusable = true;
    if (inLib || _inLibServer) {
      final canOpen = hasLibraryTitle(context.read<AppState>(), widget.tmdbId, widget.mediaType);
      if (canOpen) {
        buttons.add(CvButton.play(
          label: tr('Regarder'),
          size: CvButtonSize.lg,
          expand: f.isPhone,
          minWidth: f.isPhone ? null : CvSizes.playMinWidthDetail,
          autofocus: f.isTv,
          onPressed: _watch,
        ));
      } else {
        // Le serveur l'a, mais le catalogue de l'app pas encore (scan en cours, cache).
        primaryFocusable = false;
        buttons.add(CvButton.secondary(
          label: tr('Déjà dans ta bibliothèque ✓'),
          size: CvButtonSize.lg,
          expand: f.isPhone,
          onPressed: null,
        ));
      }
    } else {
      final st = _activeStatus('0-0') ?? _reqStatus['0-0'];
      final busy = _pending.contains('0-0');
      if (_isRequested('0-0')) {
        // Demande active : état affiché, bouton INACTIF (pas de double demande).
        primaryFocusable = false;
        buttons.add(CvButton.secondary(
          label: tr('Déjà demandé ✓'),
          size: CvButtonSize.lg,
          expand: f.isPhone,
          onPressed: null,
        ));
        if (st != 'added' && (_reqIds['0-0'] ?? 0) > 0 && Api.activeRequestStatuses.contains(_reqStatus['0-0'])) {
          buttons.add(CvButton.ghost(
            label: tr('Retirer ma demande'),
            icon: Icons.remove_circle_outline_rounded,
            size: CvButtonSize.lg,
            expand: f.isPhone,
            // TV : le focus initial va à la bande-annonce si elle existe (jamais d'abord
            // sur une action qui retire quelque chose).
            autofocus: f.isTv && _trailer == '',
            onPressed: () => _withdraw(),
          ));
        }
      } else {
        final retry = _isRefused('0-0');
        buttons.add(CvButton.accent(
          label: retry
              ? (st == 'not_found' ? tr('Introuvable · redemander') : tr('Refusée · redemander'))
              : (_isTv ? tr('Demander toute la série') : tr('Demander ce film')),
          icon: retry ? Icons.replay_rounded : Icons.add_circle_outline_rounded,
          size: CvButtonSize.lg,
          expand: f.isPhone,
          loading: busy,
          autofocus: f.isTv,
          onPressed: () => _req(),
        ));
      }
    }
    if (_trailer != '') {
      buttons.add(CvButton.secondary(
        label: tr('Bande-annonce'),
        icon: Icons.movie_outlined,
        size: CvButtonSize.lg,
        expand: f.isPhone,
        autofocus: f.isTv && !primaryFocusable,
        onPressed: _playTrailer,
      ));
    }
    if (f.isPhone) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (int i = 0; i < buttons.length; i++) ...[
          if (i > 0) const SizedBox(height: CvSpace.s2),
          buttons[i],
        ],
      ]);
    }
    return FocusTraversalGroup(
      child: Wrap(spacing: CvSpace.s3, runSpacing: CvSpace.s3, children: buttons),
    );
  }

  Widget _statusLine(CvFormat f) {
    final st = _activeStatus('0-0') ?? (_isRefused('0-0') ? 'refused' : null);
    if (st == null) return const SizedBox.shrink();
    final (CvBadgeKind kind, String label, String text) = switch (st) {
      'accepted' => (CvBadgeKind.watched, tr('Acceptée'), tr("L'admin va l'ajouter à la bibliothèque")),
      'added' => (CvBadgeKind.watched, tr('Ajouté'), tr('Il arrive dans la bibliothèque')),
      'refused' => (CvBadgeKind.unavailable, tr('Refusée'), tr('Ta demande a été refusée · tu peux la refaire')),
      'not_found' => (CvBadgeKind.unavailable, tr('Introuvable'), tr("L'admin n'a pas encore trouvé ce titre")),
      _ => (CvBadgeKind.progress, tr('Demandé'), tr("En attente de l'admin")),
    };
    return Row(mainAxisSize: MainAxisSize.min, children: [
      CvBadge(kind: kind, label: label),
      const SizedBox(width: CvSpace.s2),
      Flexible(
        child: Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
      ),
    ]);
  }

  Widget _nextEpisodeBanner(Map<String, dynamic> n, CvFormat f) {
    final s = n['season_number'], e = n['episode_number'];
    final ad = '${n['air_date'] ?? ''}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4, vertical: CvSpace.s3),
      decoration: const BoxDecoration(
        color: CvColors.accentSoft,
        borderRadius: CvRadius.brMd,
        border: Border(left: BorderSide(color: CvColors.accent, width: 3)),
      ),
      child: Row(children: [
        const Icon(Icons.event_rounded, color: CvColors.accent, size: CvSizes.iconMd),
        const SizedBox(width: CvSpace.s3),
        Expanded(
          child: Text(
            ad.isNotEmpty
                ? tr('Prochain épisode : S{s} · É{e} · le {date}', {'s': s, 'e': e, 'date': _fmtDate(ad)})
                : tr('Prochain épisode : S{s} · É{e}', {'s': s, 'e': e}),
            style: CvType.bodySm(f).copyWith(color: CvColors.text1),
          ),
        ),
      ]),
    );
  }

  List<DetailFact> _facts(Map<String, dynamic> d) {
    final director = '${d['director'] ?? ''}';
    final first = director.split(',').first.trim();
    final runtime = (d['runtime'] as num?)?.toInt() ?? 0;
    final rd = '${d['release_date'] ?? ''}';
    return [
      if (first.isNotEmpty)
        DetailFact(_isTv ? tr('Création') : tr('Réalisation'), director,
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => _isTv ? CreatorScreen(name: first) : DirectorScreen(name: first)))),
      DetailFact(tr('Genres'), ((d['genres'] as List?) ?? const []).join(', ')),
      if (rd.isNotEmpty) DetailFact(tr('Sortie'), _fmtDate(rd)),
      if (runtime > 0) DetailFact(tr('Durée'), cvDuration(runtime * 60)),
      if (_isTv && '${d['status'] ?? ''}'.isNotEmpty) DetailFact(tr('Statut'), _statusFr('${d['status']}')),
      DetailFact(tr('Pays'), ((d['countries'] as List?) ?? const []).join(', ')),
      DetailFact(tr('Studio'), ((d['companies'] as List?) ?? const []).join(', ')),
    ];
  }

  String _statusFr(String s) => switch (s) {
        'Returning Series' => tr('En cours de diffusion'),
        'Ended' => tr('Terminée'),
        'Canceled' => tr('Annulée'),
        'In Production' => tr('En production'),
        'Planned' => tr('Prévue'),
        _ => s,
      };

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final d = _d;
    final g = detailGutter(context);

    if (d == null) {
      // Chargement (squelette, retour toujours visible) ou erreur (Réessayer).
      return DetailScaffold(
        title: '',
        imageUrl: '',
        heroContent: const SizedBox.shrink(),
        slivers: [
          SliverToBoxAdapter(
            child: _loading
                ? const DetailBodySkeleton(rows: 2)
                : CvError(
                    title: tr('Fiche indisponible'),
                    message: tr('Impossible de joindre TMDB pour le moment. Réessaie dans un instant.'),
                    onRetry: _load,
                  ),
          ),
        ],
      );
    }

    final inLib = d['in_library'] == true;
    final seasons = (d['seasons'] as List?) ?? [];
    final next = d['next_episode'];
    final cast = (d['cast'] as List?) ?? const [];
    final title = '${d['title'] ?? ''}';
    final nSeasons = (d['number_of_seasons'] as num?)?.toInt() ?? 0;
    final runtime = (d['runtime'] as num?)?.toInt() ?? 0;
    final meta = DetailMetaLine(
      parts: [
        if ((d['year'] ?? 0) != 0) '${d['year']}',
        if (!_isTv && runtime > 0) cvDuration(runtime * 60),
        if (_isTv && nSeasons > 0) trn(nSeasons, '{n} saison', '{n} saisons'),
      ],
      rating: (d['vote_average'] as num?)?.toDouble() ?? 0,
    );
    final tagline = '${d['tagline'] ?? ''}';
    final overview = '${d['overview'] ?? ''}';
    // Téléphone, ou tablette trop basse (paysage) : état et CTA sous le héros.
    final stacked = detailStacked(context);

    final logo = '${d['logo_path'] ?? ''}';
    final logoUrl = logo.isNotEmpty ? _api.imageUrl(logo, size: 'w500') : '';
    final hero = DetailTitleBlock(
      title: title,
      logoUrl: logoUrl,
      kicker: inLib ? (_isTv ? tr('Série · dans ta biblio') : tr('Film · dans ta biblio')) : (_isTv ? tr('Série') : tr('Film')),
      meta: meta,
      below: [
        if (!stacked) ...[
          const SizedBox(height: CvSpace.s3),
          _statusLine(f),
          // (TV : le synopsis est posé SOUS la bannière, à droite — heroAside.)
          const SizedBox(height: CvSpace.s5),
          _cta(f, inLib),
        ],
      ],
    );

    final railW = CvSizes.posterWidth(MediaQuery.sizeOf(context).width, isTv: f.isTv);
    final List<Widget> seasonSlivers = [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(g, CvSpace.s3, g, 0),
        sliver: SliverList.builder(
          itemCount: seasons.length,
          itemBuilder: (c, i) => _seasonTile(Map<String, dynamic>.from(seasons[i] as Map), inLib, f),
        ),
      ),
    ];
    final Widget castRail = _castRail(cast);
    final List<Widget> similarRails = _similarRails(railW);
    final List<Widget> body = [
      if (stacked)
        DetailBlock(
          top: CvSpace.s2,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _statusLine(f),
            if (_reqStatus['0-0'] != null) const SizedBox(height: CvSpace.s4),
            _cta(f, inLib),
          ]),
        ),
      if (_isTv && next is Map)
        DetailBlock(top: CvSpace.s5, child: _nextEpisodeBanner(Map<String, dynamic>.from(next), f)),
      if (!f.isTv)
        DetailBlock(
          top: CvSpace.s6,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (tagline.isNotEmpty) ...[
              Text(tagline, style: CvType.title(f).copyWith(color: CvColors.text1, fontStyle: FontStyle.italic)),
              const SizedBox(height: CvSpace.s2),
            ],
            SynopsisBlock(text: overview, title: title),
          ]),
        ),
      if (_isTv && seasons.isNotEmpty) ...[
        DetailBlock(child: DetailSectionTitle(tr('Saisons'), count: seasons.length)),
        ...seasonSlivers,
      ],
      if (cast.isNotEmpty) castRail,
      ...similarRails,
      DetailBlock(child: DetailSectionTitle(tr('Détails'))),
      DetailBlock(top: CvSpace.s3, child: FactsList(facts: _facts(d))),
    ];

    return DetailScaffold(
      title: title,
      imageUrl: detailHeroImage(context, _api, '${d['backdrop_path'] ?? ''}', '${d['poster_path'] ?? ''}'),
      heroContent: hero,
      // TV : synopsis sous la bannière (à droite de la colonne titre / CTA).
      heroAside: f.isTv ? SynopsisBlock(text: overview, title: title, lines: 3) : null,
      slivers: body,
      // TV (§6.10) : ↓ réduit le héros et fait apparaître les onglets.
      tvTabs: f.isTv
          ? [
              if (_isTv && seasons.isNotEmpty) DetailTab(tr('Saisons'), [const SliverToBoxAdapter(child: SizedBox(height: CvSpace.s2)), ...seasonSlivers]),
              DetailTab(tr('Similaires'), similarRails),
              DetailTab(tr('Détails'), [
                if (_isTv && next is Map)
                  DetailBlock(top: CvSpace.s4, child: _nextEpisodeBanner(Map<String, dynamic>.from(next), f)),
                if (tagline.isNotEmpty)
                  DetailBlock(
                      top: CvSpace.s4,
                      child: Text(tagline,
                          style: CvType.title(f).copyWith(color: CvColors.text1, fontStyle: FontStyle.italic))),
                DetailBlock(top: CvSpace.s3, child: SynopsisBlock(text: overview, title: title, lines: 3)),
                if (cast.isNotEmpty) castRail,
                DetailBlock(child: FactsList(facts: _facts(d))),
              ]),
            ]
          : null,
      tvCompactHero: f.isTv
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              if (logoUrl.isNotEmpty)
                DetailTitleLogo(url: logoUrl, title: title, maxHeight: 64, maxLines: 1)
              else
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
              const SizedBox(height: CvSpace.s2),
              meta,
            ])
          : null,
    );
  }

  /// Rangées « Séries similaires » / « Films similaires » : possédés d'abord.
  List<Widget> _similarRails(double railW) {
    if (_similar.isEmpty) return const [];
    final l = _similar.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    l.sort((a, b) => (b['in_library'] == true ? 1 : 0) - (a['in_library'] == true ? 1 : 0));
    return [
      SliverToBoxAdapter(
        child: DetailRail(
          title: _isTv ? tr('Séries similaires') : tr('Films similaires'),
          storageKey: 'tmdb-similar-${widget.mediaType}-${widget.tmdbId}',
          itemCount: l.length,
          itemHeight: DetailPosterTile.heightFor(context, railW),
          itemBuilder: (c, i) => _similarTile(l[i], railW),
        ),
      ),
    ];
  }

  Widget _castRail(List<dynamic> cast) => SliverToBoxAdapter(
        child: DetailRail(
          title: tr('Distribution'),
          storageKey: 'tmdb-cast-${widget.mediaType}-${widget.tmdbId}',
          itemCount: cast.length,
          itemHeight: CastCircle.height(context),
          itemBuilder: (c, i) {
            final m = Map<String, dynamic>.from(cast[i] as Map);
            final pp = '${m['profile_path'] ?? ''}';
            final n = '${m['name'] ?? ''}';
            return CastCircle(
              name: n,
              role: '${m['character'] ?? ''}',
              imageUrl: pp.isNotEmpty ? _api.imageUrl(pp, size: 'w185') : '',
              onTap: n.isEmpty
                  ? null
                  : () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => ActorScreen(name: n, profilePath: pp))),
            );
          },
        ),
      );

  /// Affiche d'un titre similaire : en biblio → sa fiche ; sinon sa fiche TMDB (qui
  /// porte « Demander »). Film ou série selon `media_type` (défaut : le type de la fiche).
  Widget _similarTile(Map<String, dynamic> m, double width) {
    final pp = '${m['poster_path'] ?? ''}';
    final inLib = m['in_library'] == true;
    final tid = int.tryParse('${m['tmdb_id'] ?? m['id'] ?? ''}') ?? 0;
    final type = '${m['media_type'] ?? widget.mediaType}' == 'tv' ? 'tv' : 'movie';
    final showKey = '${m['show_key'] ?? ''}';
    final fp = '${m['file_path'] ?? ''}';
    final app = context.read<AppState>();
    Series? series;
    Movie? movie;
    if (inLib) {
      if (type == 'tv') {
        for (final x in app.series) {
          if ((tid > 0 && x.tmdbId == tid) || (showKey.isNotEmpty && x.showKey == showKey)) { series = x; break; }
        }
      } else {
        for (final x in app.movies) {
          if ((tid > 0 && x.tmdbId == tid) || (fp.isNotEmpty && x.filePath == fp)) { movie = x; break; }
        }
      }
    }
    final year = '${m['year'] ?? ''}';
    return DetailPosterTile(
      requestTmdbId: tid,
      requestMediaType: type,
      title: '${m['title'] ?? m['name'] ?? ''}',
      subtitle: year == '0' ? '' : year,
      imageUrl: pp.isNotEmpty ? _api.imageUrl(pp, size: 'w342') : '',
      width: width,
      inLibrary: inLib,
      watched: series?.watched ?? movie?.watched ?? false,
      onTap: () {
        if (inLib && type == 'tv') {
          final sr = series ?? Series.fromJson(<String, dynamic>{...m, if (m['name'] == null) 'name': m['title']});
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: sr)));
          return;
        }
        if (inLib) {
          final mv = movie ?? Movie.fromJson(Map<String, dynamic>.from(m));
          if (mv.filePath.isNotEmpty) {
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: mv)));
            return;
          }
        }
        if (tid > 0) {
          Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => TmdbDetailScreen(tmdbId: tid, mediaType: type)));
        }
      },
    );
  }

  // ── Saisons (séries) : ligne focalisable + épisodes demandables ─────────────

  Widget _requestChip(String key, VoidCallback onTap) {
    final reqDone = _isRequested(key);
    final refused = !reqDone && _isRefused(key);
    if (reqDone) {
      final st = _activeStatus(key);
      final badge = CvBadge(
        kind: st == 'accepted' || st == 'added' ? CvBadgeKind.watched : CvBadgeKind.progress,
        label: tr('Déjà demandé'),
      );
      if (st == 'added' || (_reqIds[key] ?? 0) <= 0 || !Api.activeRequestStatuses.contains(_reqStatus[key])) return badge;
      // « Retirer ma demande » (confirmation) à côté de l'état — focalisable au D-pad.
      return Row(mainAxisSize: MainAxisSize.min, children: [
        badge,
        CvIconButton(
          icon: Icons.remove_circle_outline_rounded,
          tooltip: tr('Retirer ma demande'),
          round: false,
          size: CvButtonSize.sm,
          onPressed: () => _withdraw(key),
        ),
      ]);
    }
    return CvButton.accent(
      label: refused ? tr('Redemander') : tr('Demander'),
      icon: refused ? Icons.replay_rounded : Icons.add_rounded,
      size: CvButtonSize.sm,
      loading: _pending.contains(key),
      onPressed: onTap,
      semanticLabel: refused ? tr('Refusée, redemander') : tr('Demander'),
    );
  }

  Widget _seasonTile(Map<String, dynamic> s, bool inLib, CvFormat f) {
    final sn = (s['season_number'] as num?)?.toInt() ?? 0;
    final epCount = (s['episode_count'] as num?)?.toInt() ?? 0;
    final released = s['released'] == true;
    final air = '${s['air_date'] ?? ''}';
    final expanded = _expanded.contains(sn);

    final sub = released
        ? '${trn(epCount, '{n} épisode', '{n} épisodes')}${air.length >= 4 ? ' · ${air.substring(0, 4)}' : ''}'
        : (air.isNotEmpty ? tr('À venir · {date}', {'date': _fmtDate(air)}) : tr('À venir'));
    return Padding(
      padding: const EdgeInsets.only(bottom: CvSpace.s2),
      child: DecoratedBox(
        decoration: CvDecorations.solid(radius: CvRadius.lg),
        child: Column(children: [
          Row(children: [
            Expanded(
              child: CvFocusable(
                radius: CvRadius.lg,
                focusScale: 1.0,
                showRing: false,
                halo: false,
                semanticLabel: '${SeasonChips.labelOf(sn)}, $sub${expanded ? ', ${tr('ouverte')}' : ''}',
                onTap: () => _toggleSeason(sn),
                builder: (context, focused) => AnimatedContainer(
                  duration: CvMotion.of(context, CvMotion.fast),
                  constraints: BoxConstraints(minHeight: CvSpace.listRowHeight(f)),
                  padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4, vertical: CvSpace.s3),
                  decoration: BoxDecoration(
                    color: focused ? CvColors.surface3 : Colors.transparent,
                    borderRadius: CvRadius.brLg,
                    border: focused ? const Border(left: BorderSide(color: CvColors.focusRing, width: 3)) : null,
                  ),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(SeasonChips.labelOf(sn), style: CvType.title(f)),
                        Text(sub,
                            style: CvType.caption(f).copyWith(color: released ? CvColors.text3 : CvColors.accent)),
                      ]),
                    ),
                    Icon(expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: CvColors.text2),
                  ]),
                ),
              ),
            ),
            if (!inLib && released)
              Padding(
                padding: const EdgeInsets.only(right: CvSpace.s3),
                child: _requestChip('$sn-0', () => _req(season: sn)),
              ),
          ]),
          if (expanded)
            _loadingSeason.contains(sn)
                ? const Padding(
                    padding: EdgeInsets.all(CvSpace.s4),
                    child: CvSkeletonScope(child: CvSkeleton.line(width: double.infinity, height: 14)),
                  )
                : Column(children: [
                    for (final e in (_eps[sn] ?? const []))
                      _episodeRow(Map<String, dynamic>.from(e as Map), sn, inLib, f),
                  ]),
        ]),
      ),
    );
  }

  Widget _episodeRow(Map<String, dynamic> e, int sn, bool inLib, CvFormat f) {
    final en = (e['episode_number'] as num?)?.toInt() ?? 0;
    final released = e['released'] == true;
    final air = '${e['air_date'] ?? ''}';
    final key = '$sn-$en';
    final still = '${e['still_path'] ?? ''}';
    final thumbW = f.isTv ? 160.0 : 96.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(CvSpace.s4, 0, CvSpace.s3, CvSpace.s3),
      child: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(CvRadius.card(f)),
          child: SizedBox(
            width: thumbW,
            height: thumbW * 9 / 16,
            child: still.isNotEmpty
                ? CachedNetworkImage(
                    imageUrl: _api.imageUrl(still, size: 'w300'),
                    fit: BoxFit.cover,
                    memCacheWidth: decodeCap(context, thumbW),
                    errorWidget: (c, u, ex) => const ColoredBox(color: CvColors.surface2))
                : const ColoredBox(
                    color: CvColors.surface2,
                    child: Icon(Icons.live_tv_rounded, color: CvColors.text3, size: CvSizes.iconMd)),
          ),
        ),
        const SizedBox(width: CvSpace.s3),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$en. ${e['name'] ?? ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text1)),
            Text(
              released ? (air.isNotEmpty ? _fmtDate(air) : tr('Sorti')) : (air.isNotEmpty ? tr('À venir · {date}', {'date': _fmtDate(air)}) : tr('À venir')),
              style: CvType.caption(f).copyWith(color: released ? CvColors.text3 : CvColors.accent),
            ),
          ]),
        ),
        const SizedBox(width: CvSpace.s2),
        if (inLib)
          const SizedBox.shrink()
        else if (!released)
          const Icon(Icons.lock_clock_rounded, color: CvColors.text3, size: CvSizes.iconMd)
        else
          _requestChip(key, () => _req(season: sn, episode: en)),
      ]),
    );
  }
}
