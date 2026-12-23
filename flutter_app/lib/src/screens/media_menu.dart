import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../design/cv_detail.dart';
import '../i18n.dart';
import '../models.dart';
import 'admin_fix_match.dart';
import 'detail_screen.dart';
import 'series_detail_screen.dart';
import 'send_to_device.dart';

// Menus contextuels des cartes et des fiches (DESIGN_SYSTEM §6.14-6.15) : feuille
// d'actions du design system (feuille du bas sur téléphone, panneau latéral sur
// tablette et TV, lignes focalisables, premier élément focalisé, Retour ferme).
// Retours par toast (« Annuler » pour les actions réversibles), plus de couleurs en dur.

/// Menu contextuel d'une carte « Reprendre » (accueil / Films / Séries) :
/// Reprendre · Envoyer sur un écran · Marquer comme vu · Retirer de « Reprendre ».
void showResumeMenu(BuildContext context, InProgress ip) {
  final app = context.read<AppState>();
  showDetailActions(context, title: ip.title, entries: [
    // Même chemin que la carte : position FRAÎCHE (0 si terminé), copie
    // téléchargée si présente, « Reprendre » rafraîchi au retour.
    DetailMenuEntry(Icons.play_arrow_rounded, tr('Reprendre'), () => playResumeEntry(context, ip)),
    DetailMenuEntry(Icons.cast_connected_rounded, tr('Envoyer sur un écran'), () async {
      if (ip.filePath.isEmpty) return;
      // Position relue au serveur (la carte peut dater d'avant une lecture ailleurs).
      final at = await app.resumePositionFor(ip.filePath, isSeries: ip.isEpisode, fallback: ip.resumeAt);
      if (!context.mounted) return;
      showSendToDeviceSheet(context, media: {
        'kind': ip.isEpisode ? 'episode' : 'movie',
        'file_path': ip.filePath, 'title': ip.title,
        'is_series': ip.isEpisode, 'show_key': ip.isEpisode ? ip.showKey : '',
        'poster': '',
      }, position: at);
    }, subtitle: tr('Reprendre sur la TV ou une tablette')),
    DetailMenuEntry(Icons.check_circle_outline_rounded, tr('Marquer comme vu'), () async {
      await app.markResumeWatched(ip);
      if (context.mounted) CvToast.show(context, tr('Marqué comme vu'), kind: CvToastKind.success);
    }, subtitle: tr('Retiré de « Reprendre »'), color: CvColors.watched),
    DetailMenuEntry(Icons.remove_circle_outline_rounded, tr('Retirer de « Reprendre »'), () async {
      await app.removeFromResume(ip);
      if (context.mounted) CvToast.show(context, tr('Retiré de la reprise'), kind: CvToastKind.info);
    }),
  ]);
}

/// Menu contextuel partagé (catalogue + fiches).
/// Actions : Lire · Envoyer · Détails · Ma liste · Vu · Recommencer · Corriger (admin) ·
/// Signaler un problème.
/// [showDetails] = false quand la carte est déjà dans une liste qui mène à la fiche.
/// [inDetail] = true depuis le bouton ⋯ d'une fiche : Lire, Ma liste et Vu (déjà sur la
/// page) disparaissent ; [extra] ajoute des entrées propres à l'écran (Bande originale…).
void showMediaMenu(BuildContext context, {
  Movie? movie,
  Series? series,
  bool showDetails = true,
  bool inDetail = false,
  List<DetailMenuEntry> extra = const [],
  VoidCallback? onFixed,
}) {
  final app = context.read<AppState>();
  final isMovie = movie != null;
  final title = movie?.title ?? series?.name ?? '';
  final poster = movie?.posterPath ?? series?.posterPath ?? '';
  final admin = CvAdmin.quick(app);
  final entries = <DetailMenuEntry>[
    if (isMovie && !inDetail)
      // Reprend s'il est entamé, 0 s'il est terminé (C4) ; copie locale si téléchargé.
      DetailMenuEntry(Icons.play_arrow_rounded, tr('Lire'), () => playMovieSmart(context, movie)),
    ...extra,
    if (isMovie)
      DetailMenuEntry(Icons.cast_connected_rounded, tr('Envoyer sur un écran'), () async {
        var fallback = 0;
        for (final ip in app.inProgress) {
          if (ip.filePath == movie.filePath) { fallback = ip.resumeAt; break; }
        }
        // Position FRAÎCHE de ce compte (0 si terminé : « Revoir » depuis le début).
        final startAt = await app.resumePositionFor(movie.filePath, fallback: fallback);
        if (!context.mounted) return;
        showSendToDeviceSheet(context, media: {
          'kind': 'movie', 'file_path': movie.filePath, 'title': movie.title,
          'is_series': false, 'tmdb_id': movie.tmdbId,
          'poster': app.api!.imageUrl(poster),
        }, position: startAt);
      }, subtitle: tr('Lire sur la TV ou une tablette')),
    if (showDetails && !inDetail)
      DetailMenuEntry(Icons.info_outline_rounded, tr('Voir la fiche'), () {
        if (isMovie) {
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: movie)));
        } else if (series != null) {
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: series)));
        }
      }),
    if (isMovie && !inDetail)
      DetailMenuEntry(movie.favorite ? Icons.check_rounded : Icons.add_rounded,
          movie.favorite ? tr('Retirer de ma liste') : tr('Ajouter à ma liste'), () async {
        final was = movie.favorite;
        await app.toggleFavorite(movie);
        if (!context.mounted) return;
        // Réversible : pas de confirmation, un toast « Annuler » (§6.15).
        CvToast.show(context, was ? tr('Retiré de ta liste') : tr('Ajouté à ta liste'),
            kind: CvToastKind.success, action: tr('Annuler'), onAction: () => app.toggleFavorite(movie));
      }, color: movie.favorite ? CvColors.accent : null),
    if (isMovie && !inDetail)
      DetailMenuEntry(movie.watched ? Icons.remove_done_rounded : Icons.check_circle_outline_rounded,
          movie.watched ? tr('Marquer non vu') : tr('Marquer vu'), () async {
        final wasWatched = movie.watched;
        // Mise à jour optimiste : AppState revient en arrière si le serveur refuse.
        final ok = await app.setWatched(movie, !wasWatched);
        if (!context.mounted) return;
        if (ok) {
          CvToast.show(context, wasWatched ? tr('Marqué non vu') : tr('Marqué comme vu'),
              kind: CvToastKind.success, action: tr('Annuler'), onAction: () => app.setWatched(movie, wasWatched));
        } else {
          CvToast.show(context, tr('Échec — serveur injoignable, réessaie.'), kind: CvToastKind.error);
        }
      }, color: movie.watched ? null : CvColors.watched),
    if (isMovie && app.inProgress.any((ip) => ip.filePath == movie.filePath))
      // Sur la fiche, « Lire depuis le début » existe déjà : ici on ne fait qu'effacer.
      DetailMenuEntry(inDetail ? Icons.history_toggle_off_rounded : Icons.restart_alt_rounded,
          inDetail ? tr('Effacer la progression') : tr('Recommencer depuis le début'), () async {
        await app.api!.resetProgress(movie.filePath);
        // refreshInProgress notifie AppState : la fiche ouverte se resynchronise
        // d'elle-même (son empreinte « Reprendre » change → CTA « Lecture »).
        await app.refreshInProgress();
        if (context.mounted) CvToast.show(context, tr('Progression remise à zéro'), kind: CvToastKind.info);
      }, subtitle: inDetail ? null : tr('Remet la progression à zéro')),
    if (admin)
      DetailMenuEntry(Icons.auto_fix_high_rounded, tr('Corriger la fiche'), () {
        showFixMatchSheet(context,
            kind: isMovie ? 'movie' : 'series',
            matchKey: isMovie ? movie.filePath : series!.showKey,
            currentName: title,
            onFixed: onFixed ?? () => app.loadCatalog());
      }, subtitle: tr('Admin · mauvaise correspondance TMDB')),
    DetailMenuEntry(Icons.report_gmailerrorred_rounded, tr('Signaler un problème'),
        () => reportBrokenMedia(context, movie: movie, series: series),
        subtitle: tr('Ne se lance pas, mauvaise langue…')),
  ];
  showDetailActions(context, title: title, entries: entries);
}

/// Raisons proposées pour un fichier « cassé » (FICHE-23) : plus de signalement en un
/// seul toucher, la raison part avec la demande.
const List<(IconData, String)> kBrokenReasons = [
  (Icons.block_rounded, 'Ne se lance pas'),
  (Icons.translate_rounded, 'Mauvaise langue ou sous-titres'),
  (Icons.content_cut_rounded, 'Coupé ou incomplet'),
  (Icons.hd_rounded, 'Mauvaise qualité d\'image'),
  (Icons.sync_problem_rounded, 'Son décalé'),
];

/// Choisit une raison de signalement (feuille). null = annulé.
Future<String?> pickBrokenReason(BuildContext context, String title) async {
  String? picked;
  await showDetailActions(context, title: tr('Signaler · {title}', {'title': title}), entries: [
    // L'étiquette est traduite ; la raison envoyée au serveur reste en français.
    for (final r in kBrokenReasons) DetailMenuEntry(r.$1, tr(r.$2), () => picked = r.$2),
  ]);
  return picked;
}

/// « Redemander (fichier cassé) » d'un film ou d'une série, avec la raison choisie.
/// [season]/[episode] ciblent un épisode précis.
Future<void> reportBrokenMedia(BuildContext context,
    {Movie? movie, Series? series, int season = 0, int episode = 0, String? episodeTitle}) async {
  final app = context.read<AppState>();
  final api = app.api;
  if (api == null) return;
  final title = movie?.title ?? series?.name ?? '';
  final code = (season > 0 || episode > 0)
      ? ' — S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}'
          '${episodeTitle != null && episodeTitle.isNotEmpty ? ' · $episodeTitle' : ''}'
      : '';
  final reason = await pickBrokenReason(context, '$title$code');
  if (reason == null || !context.mounted) return;
  Map<String, dynamic> res;
  try {
    res = await api.createRequest({
      'tmdb_id': movie?.tmdbId ?? series?.tmdbId ?? 0,
      'media_type': movie != null ? 'movie' : 'tv',
      'title': '$title$code [cassé · $reason]',
      'year': movie?.year ?? series?.year ?? 0,
      'poster_path': movie?.posterPath ?? series?.posterPath ?? '',
      if (season > 0 || episode > 0) 'season': season,
      if (season > 0 || episode > 0) 'episode': episode,
      'broken': true,
    });
  } catch (_) {
    res = {'ok': false, 'error': tr('Serveur injoignable — réessaie.')};
  }
  if (!context.mounted) return;
  final ok = res['ok'] == true;
  CvToast.show(context, ok ? tr("Signalement envoyé à l'admin") : '${res['error'] ?? tr('Erreur')}',
      kind: ok ? CvToastKind.success : CvToastKind.error);
}
