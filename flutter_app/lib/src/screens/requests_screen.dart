import 'dart:async';
import 'dart:math' as math;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../profile_data.dart' show cvPlural;
import '../request_actions.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'detail_screen.dart';
import 'series_detail_screen.dart';
import 'tmdb_detail_screen.dart';

/// Statuts d'une demande : libellé, tonalité de la pastille, ordre des sections.
const _statusFr = kRequestStatusFr;
const _sectionFr = {
  'pending': 'En attente',
  'accepted': 'Acceptées',
  'added': 'Ajoutées',
  'refused': 'Refusées',
  'not_found': 'Introuvables',
};
/// Ordre des sections en tri « Par statut ».
const _statusOrder = ['pending', 'accepted', 'added', 'refused', 'not_found'];

/// Ordre de la liste des demandes (mémorisé : cv_requests_order).
enum _Order { recent, oldest, title, status }

const _orderFr = {
  _Order.recent: 'Plus récentes',
  _Order.oldest: 'Plus anciennes',
  _Order.title: 'Titre A→Z',
  _Order.status: 'Par statut',
};
const _orderIcon = {
  _Order.recent: Icons.south_rounded,
  _Order.oldest: Icons.north_rounded,
  _Order.title: Icons.sort_by_alpha_rounded,
  _Order.status: Icons.view_agenda_outlined,
};
const _statusTone = {
  'pending': CvTone.warning,
  'accepted': CvTone.accent,
  'added': CvTone.success,
  'refused': CvTone.danger,
  'not_found': CvTone.neutral,
};

/// DEMANDER UN FILM OU UNE SÉRIE — recherche TMDB en tête (autofocus sur TV), résultats
/// en affiches focalisables avec leur état (Regarder / Déjà demandé ✓ + Retirer / Demander),
/// puis les demandes : puces de filtre par statut (avec compteurs) et ordre au choix
/// (récentes, anciennes, titre, par statut), tous deux mémorisés. « Retirer ma demande »
/// sur chacune des miennes (confirmation). Admin : menu ⋮ de statut, refus avec motif
/// facultatif et confirmation.
class RequestsScreen extends StatefulWidget {
  const RequestsScreen({super.key});
  @override
  State<RequestsScreen> createState() => _RequestsScreenState();
}

class _RequestsScreenState extends State<RequestsScreen> with RequestPageUpdates<RequestsScreen> {
  @override
  void refreshRequestState() { _loadRequests(); }

  late final Api _api;
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  List<dynamic> _results = [];
  List<dynamic> _requests = [];
  final Map<String, int> _requestedIds = {};   // titres demandés ICI → id (0 = inconnu)
  final Set<String> _inLibKeys = {};           // le serveur a dit « déjà dans la bibliothèque »
  final Set<String> _sending = {};             // demandes en cours d'envoi (anti double-tap)
  bool _isAdmin = false;
  bool _searching = false;
  bool _searchFailed = false;
  bool _loadingRequests = true;
  bool _requestsFailed = false;
  int _searchSeq = 0;   // jeton : seule la DERNIÈRE recherche lancée affiche ses résultats
  int _reqSeq = 0;      // idem pour la liste des demandes
  // Filtre (statut, null = toutes) et ordre de la liste — mémorisés entre les visites.
  String? _filter;
  _Order _order = _Order.recent;

  static const _kFilterPref = 'cv_requests_filter';
  static const _kOrderPref = 'cv_requests_order';

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _loadPrefs();
    _loadRequests();
  }

  Future<void> _loadPrefs() async {
    try {
      final p = await SharedPreferences.getInstance();
      final f = p.getString(_kFilterPref) ?? '';
      final o = p.getString(_kOrderPref) ?? '';
      if (!mounted) return;
      setState(() {
        _filter = _statusOrder.contains(f) ? f : null;
        _order = _Order.values.firstWhere((x) => x.name == o, orElse: () => _Order.recent);
      });
    } catch (_) {}
  }

  void _setFilter(String? f) {
    if (f == _filter) return;
    setState(() => _filter = f);
    SharedPreferences.getInstance().then((p) => p.setString(_kFilterPref, f ?? '')).catchError((_) => false);
  }

  void _setOrder(_Order o) {
    if (o == _order) return;
    setState(() => _order = o);
    SharedPreferences.getInstance().then((p) => p.setString(_kOrderPref, o.name)).catchError((_) => false);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRequests() async {
    final seq = ++_reqSeq;
    try {
      final d = await _api.requests();
      if (!mounted || seq != _reqSeq) return;   // écran fermé / réponse dépassée
      setState(() {
        _isAdmin = d['is_admin'] == true;
        _requests = (d['requests'] as List?) ?? [];
        _requestsFailed = d['error'] == true;
        _loadingRequests = false;
        if (d['error'] != true && d['stale'] != true) _requestedIds.clear();
      });
    } catch (_) {
      if (mounted && seq == _reqSeq) setState(() { _requestsFailed = true; _loadingRequests = false; });
    }
  }

  void _onSearch(String q) {
    _debounce?.cancel();
    if (q.trim().length < 2) {
      _searchSeq++;   // une réponse encore en vol ne doit plus remplir la liste
      setState(() { _results = []; _searching = false; _searchFailed = false; });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      // Jeton de requête : la réponse à « Dune » ne peut plus écraser celle à « Dune 2 ».
      final seq = ++_searchSeq;
      if (!mounted) return;
      setState(() { _searching = true; _searchFailed = false; });
      List<dynamic>? r;
      try {
        r = await _api.tmdbSearch(q.trim());
      } catch (_) {}
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        if (r != null) _results = r;
        _searchFailed = r == null;
        _searching = false;
      });
    });
  }

  // Clé d'un résultat (pour savoir s'il est déjà demandé → « Déjà demandé ✓ »).
  String _reqKey(Map it) => '${it['tmdb_id']}:${normMediaType(it['media_type'])}';

  int _tid(Map it) => int.tryParse('${it['tmdb_id'] ?? ''}') ?? 0;

  /// MA demande active (en attente / acceptée / ajoutée) du titre entier, ou null. L'admin
  /// reçoit celles de tout le monde : seules les SIENNES comptent ici (on ne retire pas la
  /// demande d'un autre membre depuis une affiche).
  Map<String, dynamic>? _myActiveRequest(Map it) {
    final r = findMyRequest({'requests': _requests}, context.read<AppState>().user?.id,
        tmdbId: _tid(it), mediaType: '${it['media_type'] ?? 'movie'}');
    if (r == null || !Api.activeRequestStatuses.contains(normRequestStatus(r['status'])) ||
        _api.household.value.status(_tid(it), normMediaType(it['media_type'])) == null) {
      return null;
    }
    return r;
  }

  // Vrai si ce titre a déjà une demande active de ma part (cette session OU dans la liste).
  bool _isRequested(Map it) => _requestedIds.containsKey(_reqKey(it)) || _api.household.value.status(_tid(it), normMediaType(it['media_type'])) != null;

  /// Identifiant de ma demande pour ce titre (0 = inconnu).
  int _requestIdFor(Map it) {
    final fromList = int.tryParse('${_myActiveRequest(it)?['id'] ?? ''}') ?? 0;
    return fromList > 0 ? fromList : (_requestedIds[_reqKey(it)] ?? 0);
  }

  Future<void> _request(Map it) async {
    final key = _reqKey(it);
    if (_isRequested(it) || _sending.contains(key)) return;
    setState(() => _sending.add(key));
    final o = await _api.sendRequest({
      'tmdb_id': it['tmdb_id'],
      'media_type': it['media_type'],
      'title': it['title'],
      'year': it['year'],
      'poster_path': it['poster_path'],
      'overview': it['overview'],
    });
    if (!mounted) return;
    setState(() {
      _sending.remove(key);
      // Créée, ou déjà demandée (409) → le bouton passe tout de suite à « Déjà demandé ✓ ».
      if (o.ok || o.alreadyRequested) _requestedIds[key] = o.requestId;
      // « Déjà dans la bibliothèque » (400) → « Regarder » (ou « Déjà dans ta bibliothèque »).
      if (o.inLibrary) _inLibKeys.add(key);
      if (o.ok && o.request != null) {
        _requests = [o.request!, ..._requests.whereType<Map>().where((r) => r['id'] != o.requestId)];
      }
    });
    if (o.ok) {
      _searchCtrl.clear();
      _onSearch('');
      if (_filter != null && _filter != 'pending') _setFilter('pending');
      FocusManager.instance.primaryFocus?.unfocus();
    }
    showRequestOutcome(context, o, title: '${it['title'] ?? ''}');
    _loadRequests();
  }

  /// « Retirer ma demande » depuis une affiche de résultat (confirmation).
  Future<void> _withdrawResult(Map it) async {
    final key = _reqKey(it);
    var id = _requestIdFor(it);
    if (id <= 0) {
      await _loadRequests();
      if (!mounted) return;
      id = _requestIdFor(it);
    }
    if (id <= 0) {
      CvToast.show(context, tr('Demande introuvable sur le serveur — réessaie dans un instant.'),
          kind: CvToastKind.warning);
      return;
    }
    final done = await withdrawRequest(context, id: id, title: '${it['title'] ?? ''}');
    if (!done || !mounted) return;
    setState(() => _requestedIds.remove(key));
    _loadRequests();
  }

  /// « Retirer ma demande » depuis la liste (confirmation).
  Future<void> _withdrawRow(Map<String, dynamic> r) async {
    final id = int.tryParse('${r['id'] ?? ''}') ?? 0;
    final done = await withdrawRequest(context, id: id, title: '${r['title'] ?? ''}');
    if (!done || !mounted) return;
    final tid = int.tryParse('${r['tmdb_id'] ?? ''}') ?? 0;
    setState(() {
      _requestedIds.remove('$tid:${normMediaType(r['media_type'])}');
      _requests = _requests.where((x) => '${(x as Map)['id']}' != '${r['id']}').toList();
    });
    _loadRequests();
  }

  // « Ajoutée » → ouvre le film/série en bibliothèque pour le regarder (par id TMDB, sinon
  // par `show_key` / `file_path` que le serveur joint aux demandes trouvées — contrat R1).
  void _openAdded(Map<String, dynamic> r) {
    final app = context.read<AppState>();
    final tid = (r['tmdb_id'] is num) ? (r['tmdb_id'] as num).toInt() : int.tryParse('${r['tmdb_id']}') ?? 0;
    final isTv = normMediaType(r['media_type']) == 'tv';
    final showKey = '${r['show_key'] ?? ''}';
    final filePath = '${r['file_path'] ?? ''}';
    if (isTv) {
      for (final s in app.series) {
        if ((tid > 0 && s.tmdbId == tid) || (showKey.isNotEmpty && s.showKey == showKey)) {
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: s)));
          return;
        }
      }
    } else {
      for (final m in app.movies) {
        if ((tid > 0 && m.tmdbId == tid) || (filePath.isNotEmpty && m.filePath == filePath)) {
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: m)));
          return;
        }
      }
    }
    CvToast.show(context, tr('Pas encore visible — un scan du serveur est nécessaire'),
        kind: CvToastKind.warning, icon: Icons.hourglass_bottom_rounded);
  }

  Future<void> _setStatus(int id, String status, {String? note}) async {
    await _api.updateRequest(id, {'status': status, if (note != null && note.isNotEmpty) 'admin_note': note});
    if (!mounted) return;
    CvToast.show(context, tr('Demande marquée « {status} »', {'status': tr(_statusFr[status] ?? status)}), kind: CvToastKind.success);
    _loadRequests();
  }

  // Admin : menu ⋮ de statut (Refuser = confirmation + motif facultatif).
  Future<void> _adminMenu(BuildContext anchor, Map<String, dynamic> r) async {
    final id = (r['id'] as num?)?.toInt() ?? 0;
    if (id <= 0) return;
    final cur = '${r['status'] ?? 'pending'}';
    final pick = await CvMenu.show<String>(
      anchor,
      title: tr('Statut de la demande'),
      selected: cur,
      items: [
        CvMenuItem('pending', tr('En attente'), icon: Icons.hourglass_empty_rounded),
        CvMenuItem('accepted', tr('Acceptée'), icon: Icons.thumb_up_alt_outlined),
        CvMenuItem('added', tr('Ajoutée à la bibliothèque'), icon: Icons.check_circle_outline_rounded),
        CvMenuItem('not_found', tr('Introuvable'), icon: Icons.search_off_rounded),
        CvMenuItem('refused', tr('Refuser…'), icon: Icons.block_rounded, destructive: true),
      ],
    );
    if (pick == null || !mounted || pick.value == cur) return;
    if (pick.value == 'refused') {
      final note = await _askRefusal('${r['title'] ?? ''}');
      if (note == null || !mounted) return;
      await _setStatus(id, 'refused', note: note);
    } else {
      await _setStatus(id, pick.value);
    }
  }

  /// Refus : motif facultatif, [Annuler] (focus) [Refuser]. null = annulé.
  Future<String?> _askRefusal(String title) async {
    final ctrl = TextEditingController();
    final res = await CvSheet.show<String>(
      context,
      title: tr('Refuser « {title} » ?', {'title': title}),
      builder: (ctx) {
        final f = CvTokens.of(ctx).format;
        return CvKeyboardInset(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Le membre verra ce motif avec sa demande.'), style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
          const SizedBox(height: CvSpace.s3),
          TextField(controller: ctrl, maxLines: 2, decoration: InputDecoration(hintText: tr('Motif (facultatif)'))),
          const SizedBox(height: CvSpace.s6),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            CvButton.ghost(label: tr('Annuler'), autofocus: true, onPressed: () => Navigator.of(ctx).pop()),
            const SizedBox(width: CvSpace.s2),
            CvButton.danger(label: tr('Refuser'), icon: Icons.block_rounded,
                onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim())),
          ]),
        ]));
      },
    );
    ctrl.dispose();
    return res;
  }

  Future<void> _openTmdb(Map<String, dynamic> it) async {
    final id = it['tmdb_id'];
    if (id == null) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => TmdbDetailScreen(
        tmdbId: (id is num) ? id.toInt() : int.tryParse('$id') ?? 0,
        mediaType: '${it['media_type'] ?? 'movie'}',
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final q = _searchCtrl.text.trim();
    return CvPage(
      title: tr('Demander un film ou une série'),
      maxWidth: 1100,
      onRefresh: _loadRequests,
      slivers: [
        SliverToBoxAdapter(child: _searchField(f)),
        if (q.length >= 2) ..._resultSlivers(f, q),
        SliverToBoxAdapter(
          child: CvSectionTitle(_isAdmin ? tr('Toutes les demandes') : tr('Mes demandes'),
              subtitle: _requests.isEmpty ? null : trn(_requests.length, '{n} demande', '{n} demandes')),
        ),
        // Filtre par statut (compteurs) + ordre choisi — mémorisés.
        if (!_loadingRequests && _requests.isNotEmpty) SliverToBoxAdapter(child: _listControls(f)),
        ..._requestSlivers(f),
      ],
    );
  }

  Widget _searchField(CvFormat f) => Padding(
        padding: const EdgeInsets.only(top: CvSpace.s2),
        child: TextField(
          controller: _searchCtrl,
          onChanged: (v) { setState(() {}); _onSearch(v); },
          autofocus: f.isTv,
          textInputAction: TextInputAction.search,
          style: CvType.body(f),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _searching
                ? const Padding(
                    padding: EdgeInsets.all(CvSpace.s3),
                    child: SizedBox.square(dimension: CvSizes.iconSm,
                        child: CircularProgressIndicator(strokeWidth: 2, color: CvColors.accent)))
                : (_searchCtrl.text.isNotEmpty
                    ? IconButton(
                        tooltip: tr('Effacer'),
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () { _searchCtrl.clear(); setState(() {}); _onSearch(''); },
                      )
                    : null),
            hintText: tr('Un film ou une série à demander…'),
          ),
        ),
      );

  List<Widget> _resultSlivers(CvFormat f, String q) {
    if (_searchFailed) {
      return [
        SliverToBoxAdapter(
          child: CvError(message: tr('La recherche TMDB ne répond pas.'), onRetry: () => _onSearch(_searchCtrl.text)),
        ),
      ];
    }
    if (_results.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: _searching
              ? Padding(
                  padding: const EdgeInsets.only(top: CvSpace.s6),
                  child: _posterSkeletonRow(f),
                )
              : CvEmpty(icon: Icons.search_off_rounded, title: tr('Aucun résultat'), message: tr('Essaie un autre titre ou le titre original.')),
        ),
      ];
    }
    final gap = CvSpace.cardGap(f);
    final tile = f.isTv ? 170.0 : (f.isTablet ? 150.0 : 124.0);
    // Un titre déjà demandé porte DEUX actions (« Déjà demandé ✓ » inactif + « Retirer ») :
    // la hauteur des cellules les prévoit dès qu'un résultat en a besoin.
    final twoRows = _results.any((r) => r is Map && !_inLibrary(r) && _isRequested(r));
    return [
      SliverToBoxAdapter(child: CvSectionTitle(tr('Résultats'), subtitle: cvPlural(_results.length, 'titre'))),
      SliverLayoutBuilder(builder: (context, c) {
        // Hauteur de cellule CALCULÉE (affiche 2:3 + 2 lignes + bouton(s)) : jamais de débordement.
        final w0 = c.crossAxisExtent;
        final cols = ((w0 + gap) / (tile + gap)).ceil().clamp(2, 12);
        final w = (w0 - gap * (cols - 1)) / cols;
        final cap = CvType.caption(f);
        final textH = 2 * (cap.fontSize ?? 12) * (cap.height ?? 1.35) + CvSpace.s2;
        final h = w * 1.5 + textH + CvSpace.s2 + _actionHeight(f, twoRows) + CvSpace.s1;
        return SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: gap + CvSpace.s2,
            crossAxisSpacing: gap,
            mainAxisExtent: h,
          ),
          delegate: SliverChildBuilderDelegate(
            (c, i) => _resultCard(Map<String, dynamic>.from(_results[i] as Map), f),
            childCount: _results.length,
          ),
        );
      }),
    ];
  }

  Widget _posterSkeletonRow(CvFormat f) => Row(children: [
        for (var i = 0; i < (f.isPhone ? 3 : 6); i++) ...[
          if (i > 0) SizedBox(width: CvSpace.cardGap(f)),
          const Expanded(child: CvSkeleton.poster()),
        ],
      ]);

  /// Dans la bibliothèque : d'après la recherche TMDB, ou la réponse 400 du serveur.
  bool _inLibrary(Map it) => it['in_library'] == true || _inLibKeys.contains(_reqKey(it));

  /// Hauteur réservée aux actions sous l'affiche (1 ou 2 rangées).
  double _actionHeight(CvFormat f, bool twoRows) {
    final one = math.max(CvSizes.buttonHeight(f, CvButtonSize.sm), CvSizes.iconButton(f, CvButtonSize.sm));
    return twoRows ? one * 2 + CvSpace.s1 : one;
  }

  /// Action(s) d'un résultat : Regarder / Déjà dans ta bibliothèque ✓ · Déjà demandé ✓ +
  /// Retirer ma demande · Demander.
  Widget _resultActions(Map<String, dynamic> it, CvFormat f, {required bool inLib, required bool requested}) {
    final tid = _tid(it);
    final type = normMediaType(it['media_type']);
    if (inLib) {
      if (hasLibraryTitle(context.read<AppState>(), tid, type)) {
        return CvButton.secondary(
          label: tr('Regarder'),
          icon: Icons.play_arrow_rounded,
          size: CvButtonSize.sm,
          expand: true,
          onPressed: () => openLibraryTitle(context, tmdbId: tid, mediaType: type),
        );
      }
      return CvButton.secondary(
        label: f.isPhone ? tr('Dans ta biblio ✓') : tr('Déjà dans ta bibliothèque ✓'),
        size: CvButtonSize.sm,
        expand: true,
        onPressed: null,
      );
    }
    if (requested) {
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        CvButton.secondary(
          label: tr('Déjà demandé'),
          size: CvButtonSize.sm,
          expand: true,
          onPressed: null,
          semanticLabel: tr('Déjà demandé'),
        ),
        if (_requestIdFor(it) > 0) ...[
        const SizedBox(height: CvSpace.s1),
        CvButton.ghost(
          label: tr('Retirer'),
          icon: Icons.remove_circle_outline_rounded,
          size: CvButtonSize.sm,
          expand: true,
          semanticLabel: tr('Retirer ma demande'),
          onPressed: () => _withdrawResult(it),
        ),
        ],
      ]);
    }
    return CvButton.accent(
      label: tr('Demander'),
      icon: Icons.add_rounded,
      size: CvButtonSize.sm,
      expand: true,
      loading: _sending.contains(_reqKey(it)),
      onPressed: () => _request(it),
    );
  }

  Widget _resultCard(Map<String, dynamic> it, CvFormat f) {
    final poster = '${it['poster_path'] ?? ''}';
    final inLib = _inLibrary(it);
    final requested = !inLib && _isRequested(it);
    final year = '${it['year'] ?? ''}';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AspectRatio(
        aspectRatio: 2 / 3,
        child: CvFocusable(
          onTap: () => _openTmdb(it),
          radius: CvRadius.card(f),
          semanticLabel: '${it['title'] ?? ''}',
          child: ClipRRect(
            borderRadius: CvRadius.brCard(f),
            child: Stack(fit: StackFit.expand, children: [
              poster.isNotEmpty
                  ? CachedNetworkImage(imageUrl: _api.imageUrl(poster), fit: BoxFit.cover,
                      memCacheWidth: decodeCap(context, 170),
                      errorWidget: (c, u, e) => _posterFallback())
                  : _posterFallback(),
              if (inLib || requested)
                Positioned(
                  left: CvSpace.s2,
                  top: CvSpace.s2,
                  child: inLib
                      ? CvStatusPill(tr('Disponible'), tone: CvTone.success, icon: Icons.check_rounded)
                      : CvStatusPill(tr('Demandé'), tone: CvTone.accent, icon: Icons.check_rounded),
                ),
            ]),
          ),
        ),
      ),
      const SizedBox(height: CvSpace.s2),
      Text('${it['title'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
          style: CvType.caption(f).copyWith(color: CvColors.text1, fontWeight: FontWeight.w600)),
      Text([if (year.isNotEmpty && year != 'null') year, it['media_type'] == 'tv' ? tr('Série') : tr('Film')].join(' · '),
          maxLines: 1, style: CvType.caption(f).copyWith(color: CvColors.text3)),
      const SizedBox(height: CvSpace.s2),
      _resultActions(it, f, inLib: inLib, requested: requested),
    ]);
  }

  Widget _posterFallback() => Container(
        color: CvColors.surface2,
        alignment: Alignment.center,
        child: const Icon(Icons.movie_outlined, color: CvColors.text3, size: CvSizes.iconXl),
      );

  List<Widget> _requestSlivers(CvFormat f) {
    if (_loadingRequests) return [const SliverToBoxAdapter(child: CvSkeletonList(rows: 4, leading: 48))];
    if (_requestsFailed && _requests.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: CvError(message: tr('Impossible de charger les demandes. Le serveur ne répond pas.'),
              onRetry: () { setState(() => _loadingRequests = true); _loadRequests(); }),
        ),
      ];
    }
    if (_requests.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: CvEmpty(icon: Icons.inbox_outlined, title: tr('Aucune demande'),
              message: tr('Cherche un titre ci-dessus pour le demander.')),
        ),
      ];
    }
    final all = [for (final r in _requests.whereType<Map>()) Map<String, dynamic>.from(r)];
    final items = _filter == null
        ? all
        : all.where((r) => normRequestStatus(r['status']) == _filter).toList();
    if (items.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: CvEmpty(
            icon: Icons.filter_alt_off_outlined,
            title: tr('Aucune demande « {status} »', {'status': tr(_sectionFr[_filter] ?? '')}),
            message: tr('Choisis un autre filtre pour voir les autres demandes.'),
            actionLabel: tr('Tout afficher'),
            onAction: () => _setFilter(null),
          ),
        ),
      ];
    }
    final out = <Widget>[];
    if (_order == _Order.status) {
      // Groupes par statut (ordre du parcours d'une demande), récentes d'abord dans chacun.
      for (final st in _statusOrder) {
        final group = _sorted(items.where((r) => normRequestStatus(r['status']) == st).toList(), _Order.recent);
        if (group.isEmpty) continue;
        out.add(SliverToBoxAdapter(
          child: CvGroupCard(
            title: tr(_sectionFr[st] ?? st),
            trailing: Padding(
              padding: const EdgeInsets.only(right: CvSpace.s2),
              child: CvStatusPill('${group.length}', tone: _statusTone[st] ?? CvTone.neutral),
            ),
            children: [for (final r in group) _requestRow(r, f, grouped: true)],
          ),
        ));
      }
      return out;
    }
    // Liste unique dans l'ordre choisi ; chaque ligne porte alors sa pastille de statut.
    out.add(SliverToBoxAdapter(
      child: CvGroupCard(
        children: [for (final r in _sorted(items, _order)) _requestRow(r, f, grouped: false)],
      ),
    ));
    return out;
  }

  /// Horodatage de création (secondes ; 0 si inconnu → l'id sert de repli).
  static double _createdAt(Map r) {
    final v = r['created_at'];
    if (v is num) return v.toDouble();
    final s = '${v ?? ''}';
    final n = double.tryParse(s);
    if (n != null) return n;
    final d = DateTime.tryParse(s);
    return d == null ? 0 : d.millisecondsSinceEpoch / 1000;
  }

  /// Titre replié pour le tri (casse et accents ignorés : « Élite » avec les E).
  static String _fold(String s) {
    const from = 'àâäáãåçéèêëíìîïñóòôöõúùûüýÿœæ';
    const to = 'aaaaaaceeeeiiiinooooouuuuyyoa';
    final b = StringBuffer();
    for (final ch in s.toLowerCase().trim().split('')) {
      final i = from.indexOf(ch);
      b.write(i >= 0 ? to[i] : ch);
    }
    return b.toString();
  }

  List<Map<String, dynamic>> _sorted(List<Map<String, dynamic>> l, _Order o) {
    int byDate(Map a, Map b) {
      final c = _createdAt(a).compareTo(_createdAt(b));
      if (c != 0) return c;
      return (int.tryParse('${a['id'] ?? ''}') ?? 0).compareTo(int.tryParse('${b['id'] ?? ''}') ?? 0);
    }
    final out = [...l];
    switch (o) {
      case _Order.recent:
      case _Order.status:
        out.sort((a, b) => byDate(b, a));
      case _Order.oldest:
        out.sort(byDate);
      case _Order.title:
        out.sort((a, b) => _fold('${a['title'] ?? ''}').compareTo(_fold('${b['title'] ?? ''}')));
    }
    return out;
  }

  /// Puces de filtre par statut (avec compteurs ; les vides sont masquées sauf si choisies)
  /// + bouton d'ordre. Tout au D-pad : puces et bouton sont focalisables.
  Widget _listControls(CvFormat f) {
    final counts = <String, int>{};
    for (final r in _requests.whereType<Map>()) {
      final st = normRequestStatus(r['status']);
      counts[st] = (counts[st] ?? 0) + 1;
    }
    final g = CvFocusStyle.ringGap + CvFocusStyle.ringWidth;
    final statuses = [for (final s in _statusOrder) if ((counts[s] ?? 0) > 0 || _filter == s) s];
    // Puces sur plusieurs lignes (jamais de puce choisie cachée hors écran), puis l'ordre.
    return Padding(
      padding: EdgeInsets.fromLTRB(g, g, g, CvSpace.s2),
      child: FocusTraversalGroup(
        child: Wrap(
          spacing: CvSpace.s2,
          runSpacing: CvSpace.s2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            CvChip(
              label: tr('Toutes'),
              count: _requests.length,
              selected: _filter == null,
              onSelected: (_) => _setFilter(null),
            ),
            for (final s in statuses)
              CvChip(
                label: tr(_sectionFr[s] ?? s),
                count: counts[s] ?? 0,
                selected: _filter == s,
                onSelected: (v) => _setFilter(v ? s : null),
              ),
            Builder(
              builder: (anchor) => CvButton.ghost(
                label: tr('Ordre : {order}', {'order': tr(_orderFr[_order]!)}),
                icon: Icons.swap_vert_rounded,
                size: CvButtonSize.sm,
                semanticLabel: tr('Changer l\'ordre des demandes, actuellement {order}', {'order': tr(_orderFr[_order]!)}),
                onPressed: () => _pickOrder(anchor),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickOrder(BuildContext anchor) async {
    final pick = await CvMenu.show<_Order>(
      anchor,
      title: tr('Afficher en premier'),
      selected: _order,
      items: [
        for (final o in _Order.values) CvMenuItem(o, tr(_orderFr[o]!), icon: _orderIcon[o]),
      ],
    );
    if (pick == null || !mounted) return;
    _setOrder(pick.value);
  }

  Widget _requestRow(Map<String, dynamic> r, CvFormat f, {bool grouped = true}) {
    final status = normRequestStatus(r['status']);
    final poster = '${r['poster_path'] ?? ''}';
    // « Ajoutée », ou déjà trouvée dans la bibliothèque par le serveur (`in_library`, R1) :
    // on peut la regarder tout de suite.
    final added = status == 'added' || r['in_library'] == true;
    final note = '${r['admin_note'] ?? ''}'.trim();
    final me = context.read<AppState>().user?.id;
    final mine = isMyRequest(r, me);
    final sub = [
      if (_isAdmin) tr('par {name}', {'name': r['username'] ?? '?'}),
      if ('${r['year'] ?? ''}'.isNotEmpty && '${r['year']}' != 'null' && '${r['year']}' != '0') '${r['year']}',
      if (note.isNotEmpty) tr('« {note} »', {'note': note}),
    ].join(' · ');
    return CvListRow(
      height: 96,
      padding: EdgeInsets.symmetric(horizontal: CvSpace.padInner(f), vertical: CvSpace.s2),
      leading: ClipRRect(
        borderRadius: CvRadius.brSm,
        child: SizedBox(
          width: 48,
          height: 72,
          child: poster.isNotEmpty
              ? CachedNetworkImage(imageUrl: _api.imageUrl(poster, size: 'w185'), fit: BoxFit.cover,
                  memCacheWidth: decodeCap(context, 48), errorWidget: (c, u, e) => _posterFallback())
              : _posterFallback(),
        ),
      ),
      title: '${r['title'] ?? ''}',
      // Groupé par statut : le statut est le titre du groupe (pas de pastille répétée).
      // Liste unique (récentes, anciennes, titre) : pastille de statut sur la ligne.
      subtitleWidget: (grouped && sub.isEmpty)
          ? null
          : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              if (!grouped) ...[
                const SizedBox(height: CvSpace.s1),
                CvStatusPill(tr(_statusFr[status] ?? status), tone: _statusTone[status] ?? CvTone.neutral),
              ],
              if (sub.isNotEmpty) ...[
                if (!grouped) const SizedBox(height: CvSpace.s1),
                Text(sub, maxLines: grouped ? 2 : 1, overflow: TextOverflow.ellipsis,
                    style: CvType.caption(f).copyWith(color: CvColors.text2)),
              ],
            ]),
      onTap: added ? () => _openAdded(r) : null,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (added)
          CvIconButton(icon: Icons.play_arrow_rounded, tooltip: tr('Regarder'), round: false, onPressed: () => _openAdded(r)),
        // « Retirer ma demande » (confirmation) : mes demandes encore utiles à retirer.
        if (mine && !added)
          CvIconButton(
            icon: Icons.remove_circle_outline_rounded,
            tooltip: tr('Retirer ma demande'),
            round: false,
            onPressed: () => _withdrawRow(r),
          ),
        if (_isAdmin)
          Builder(builder: (anchor) => CvIconButton(
                icon: Icons.more_vert_rounded,
                tooltip: tr('Changer le statut'),
                round: false,
                onPressed: () => _adminMenu(anchor, r),
              )),
      ]),
    );
  }
}
