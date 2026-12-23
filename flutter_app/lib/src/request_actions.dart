import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../main.dart' show routeObserver;
import 'api.dart';
import 'app_state.dart';
import 'design/cv_components.dart';
import 'i18n.dart';
import 'models.dart';
import 'screens/detail_screen.dart';
import 'screens/series_detail_screen.dart';

// Demandes de films / séries (contrat R1) — ce qui est COMMUN aux écrans qui portent un
// bouton « Demander » (fiche TMDB, page Demander, acteur, scan de pochette, épisodes
// manquants d'une série) :
//  • après une demande réussie, le bouton devient « Déjà demandé ✓ » (inactif) ;
//  • « Retirer ma demande » (confirmation) → DELETE /api/requests/<id> ;
//  • 409 = déjà demandé → même état ; 400 « déjà dans la bibliothèque » → « Déjà dans ta
//    bibliothèque » + ouverture de la fiche quand le titre est dans le catalogue.

/// Les demandes peuvent changer sur une autre fiche ou sur un autre appareil.
mixin RequestPageUpdates<T extends StatefulWidget> on State<T> implements RouteAware {
  late final AppLifecycleListener _lifecycle;
  void refreshRequestState();

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: refreshRequestState);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) routeObserver.subscribe(this, route);
  }

  @override
  void didPopNext() => refreshRequestState();
  @override
  void didPushNext() {}
  @override
  void didPush() {}
  @override
  void didPop() {}

  @override
  void dispose() {
    routeObserver.unsubscribe(this);
    _lifecycle.dispose();
    super.dispose();
  }
}

/// Libellé du statut d'une demande (pastilles, filtres, lignes) — en français (= clé) :
/// le traduire à l'affichage avec tr().
const Map<String, String> kRequestStatusFr = {
  'pending': 'En attente',
  'accepted': 'Acceptée',
  'added': 'Ajoutée',
  'refused': 'Refusée',
  'not_found': 'Introuvable',
};

/// Statut normalisé (anciennes valeurs « rejected » / « cancelled » = refusée).
String normRequestStatus(Object? s) {
  final st = '${s ?? 'pending'}'.trim();
  if (st.isEmpty) return 'pending';
  if (st == 'rejected' || st == 'cancelled') return 'refused';
  return st;
}

/// Type TMDB normalisé (« series » / « show » = « tv »).
String normMediaType(Object? t) {
  final s = '${t ?? 'movie'}';
  return (s == 'tv' || s == 'series' || s == 'show') ? 'tv' : 'movie';
}

/// Demande appartenant au compte connecté ? (l'admin reçoit celles de TOUT le monde).
bool isMyRequest(Map r, int? myId) {
  if (r['mine'] is bool) return r['mine'] as bool;
  if (myId == null) return false;
  final uid = int.tryParse('${r['user_id'] ?? ''}');
  return uid == myId;
}

/// MA demande la plus récente pour ce titre (type + id TMDB + saison/épisode) dans une
/// réponse de GET /api/requests — une demande active l'emporte sur un ancien refus.
Map<String, dynamic>? findMyRequest(Map<String, dynamic> res, int? myId,
    {required int tmdbId, required String mediaType, int season = 0, int episode = 0}) {
  Map<String, dynamic>? best;
  for (final r in (res['requests'] as List?) ?? const []) {
    if (r is! Map) continue;
    if ((int.tryParse('${r['tmdb_id'] ?? ''}') ?? 0) != tmdbId) continue;
    if (normMediaType(r['media_type']) != normMediaType(mediaType)) continue;
    if ((int.tryParse('${r['season'] ?? 0}') ?? 0) != season) continue;
    if ((int.tryParse('${r['episode'] ?? 0}') ?? 0) != episode) continue;
    if (!isMyRequest(r, myId)) continue;
    final m = Map<String, dynamic>.from(r);
    final active = Api.activeRequestStatuses.contains(normRequestStatus(m['status']));
    if (best == null) {
      best = m;
    } else if (active && !Api.activeRequestStatuses.contains(normRequestStatus(best['status']))) {
      best = m;
    }
  }
  return best;
}

/// Film du catalogue chargé (par id TMDB), ou null.
Movie? libraryMovieFor(AppState app, int tmdbId) {
  if (tmdbId <= 0) return null;
  for (final m in app.movies) {
    if (m.tmdbId == tmdbId) return m;
  }
  return null;
}

/// Série du catalogue chargé (par id TMDB), ou null.
Series? librarySeriesFor(AppState app, int tmdbId) {
  if (tmdbId <= 0) return null;
  for (final s in app.series) {
    if (s.tmdbId == tmdbId) return s;
  }
  return null;
}

/// Le titre est-il dans le catalogue chargé (donc ouvrable) ?
bool hasLibraryTitle(AppState app, int tmdbId, String mediaType) => normMediaType(mediaType) == 'tv'
    ? librarySeriesFor(app, tmdbId) != null
    : libraryMovieFor(app, tmdbId) != null;

/// Ouvre la fiche du titre s'il est dans le catalogue. false = pas (encore) trouvé.
bool openLibraryTitle(BuildContext context, {required int tmdbId, required String mediaType}) {
  final app = context.read<AppState>();
  if (normMediaType(mediaType) == 'tv') {
    final s = librarySeriesFor(app, tmdbId);
    if (s == null) return false;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: s)));
    return true;
  }
  final m = libraryMovieFor(app, tmdbId);
  if (m == null) return false;
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: m)));
  return true;
}

/// Toast adapté à la réponse d'une demande.
void showRequestOutcome(BuildContext context, RequestOutcome o, {String title = ''}) {
  if (o.ok) {
    CvToast.show(context, title.isEmpty ? tr('Demande envoyée') : tr('Demande envoyée : {title}', {'title': title}),
        kind: CvToastKind.success);
  } else if (o.alreadyRequested) {
    CvToast.show(context, tr('Déjà demandé dans le foyer'), kind: CvToastKind.info,
        icon: Icons.check_circle_outline_rounded);
  } else if (o.inLibrary) {
    CvToast.show(context, tr('Déjà dans ta bibliothèque'), kind: CvToastKind.info,
        icon: Icons.video_library_outlined);
  } else {
    CvToast.show(context, o.error.isNotEmpty ? o.error : tr("La demande n'a pas pu être envoyée."),
        kind: CvToastKind.warning);
  }
}

/// « Retirer ma demande » : confirmation (Annuler a le focus), puis DELETE. true = retirée.
Future<bool> withdrawRequest(BuildContext context, {required int id, String title = ''}) async {
  final api = context.read<AppState>().api;
  if (api == null || id <= 0) return false;
  final ok = await CvConfirm.show(
    context,
    title: tr('Retirer ta demande ?'),
    message: title.isEmpty
        ? tr("L'admin ne la verra plus. Tu pourras la refaire plus tard.")
        : tr("« {title} » ne sera plus demandé à l'admin. Tu pourras le redemander plus tard.", {'title': title}),
    confirmLabel: tr('Retirer'),
    icon: Icons.remove_circle_outline_rounded,
  );
  if (!ok || !context.mounted) return false;
  final done = await api.deleteRequest(id);
  if (context.mounted) {
    CvToast.show(context, done ? tr('Demande retirée') : tr('Impossible de retirer la demande — réessaie.'),
        kind: done ? CvToastKind.success : CvToastKind.error);
  }
  return done;
}

/// « Retirer ma demande » quand on ne connaît PAS son identifiant (épisodes manquants,
/// affiches) : relit mes demandes pour le retrouver, puis [withdrawRequest].
Future<bool> withdrawMyRequestFor(BuildContext context,
    {required int tmdbId, required String mediaType, int season = 0, int episode = 0, String title = ''}) async {
  final app = context.read<AppState>();
  final api = app.api;
  if (api == null) return false;
  final res = await api.requests();
  final r = findMyRequest(res, app.user?.id,
      tmdbId: tmdbId, mediaType: mediaType, season: season, episode: episode);
  final id = int.tryParse('${r?['id'] ?? ''}') ?? 0;
  if (!context.mounted) return false;
  if (id <= 0 || r == null || !Api.activeRequestStatuses.contains(normRequestStatus(r['status']))) {
    CvToast.show(context, tr('Aucune demande de ta part à retirer.'), kind: CvToastKind.info);
    return false;
  }
  return withdrawRequest(context, id: id, title: title);
}
