import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_state.dart';
import 'design/cv_components.dart';
import 'i18n.dart';
import 'screens/player_screen.dart';

// BANDE-ANNONCE dans l'app (fiches film / série / TMDB, découverte) — lecteur NATIF, via
// le serveur, jamais un lecteur YouTube embarqué :
//  1. /api/trailer → clé YouTube + candidates (vidéos officielles TMDB d'abord) ;
//  2. /api/yt-stream/<clé> PRÉPARE le flux côté serveur (yt-dlp : 5 à 20 s la 1re fois,
//     gardé 2 h ensuite). C'était LA panne : le lecteur ouvrait tout de suite
//     /api/trailer-proxy, qui ne répond qu'une fois yt-dlp fini — ExoPlayer abandonne au
//     bout de 8 s sans réponse, puis le « secours » relançait la même extraction → échec,
//     avec un message de fichier illisible ;
//  3. vidéo bloquée par YouTube pour le serveur → candidate suivante ;
//  4. lecture de /api/trailer-proxy/<clé> (fMP4, 1080p max, `tk=` compris).
// Rien d'exploitable → message clair + « Ouvrir dans YouTube ».

/// Message du lecteur si le flux de la bande-annonce casse en cours de route.
String get kTrailerFailure => tr(
    "La bande-annonce n'a pas pu être lue : YouTube ne la fournit pas au serveur pour le moment. Réessaie plus tard, ou ouvre-la dans YouTube.");

class _Pick {
  const _Pick(this.key, {this.blocked = false});
  final String? key;       // clé à lire (null = rien)
  final bool blocked;      // des vidéos existent, mais YouTube les refuse au serveur
}

bool _busy = false;   // une préparation à la fois (double appui, télécommande)

/// Lance la bande-annonce de [title] ([type] : 'movie' | 'tv'). [knownKey] : clé déjà
/// trouvée par la fiche (évite un aller-retour). [onStart] : appelé juste avant d'ouvrir le
/// lecteur (couper la musique d'ambiance de la fiche…). Renvoie false quand ce titre n'a
/// AUCUNE bande-annonce connue (la fiche peut alors masquer son bouton).
Future<bool> playTrailer(
  BuildContext context, {
  required int tmdbId,
  required String type,
  required String title,
  String? knownKey,
  VoidCallback? onStart,
}) async {
  final api = context.read<AppState>().api;
  if (api == null || _busy) return true;
  _busy = true;
  try {
    final status = ValueNotifier<String>(tr('Préparation de la bande-annonce…'));
    var cancelled = false;

    Future<_Pick> prepare() async {
      final keys = <String>[
        if (knownKey != null && knownKey.isNotEmpty) knownKey,
      ];
      try {
        for (final k in await api.trailerKeys(tmdbId, type, title)) {
          if (!keys.contains(k)) keys.add(k);
        }
        if (keys.isEmpty) return const _Pick(null);
        var refused = 0;
        for (final k in keys.take(4)) {
          if (cancelled) return const _Pick(null);
          final ok = await api.trailerPrepare(k);
          if (ok != false) return _Pick(k);   // prête, ou inconnu (ancien serveur) → on tente
          refused++;
          status.value = tr('Cette vidéo est bloquée par YouTube — essai d’une autre…');
        }
        return _Pick(keys.first, blocked: refused > 0);
      } catch (_) {
        // Imprévu : on tente quand même la 1re clé connue (le lecteur dira s'il échoue).
        return keys.isEmpty ? const _Pick(null) : _Pick(keys.first);
      }
    }

    final job = prepare();
    // Clé déjà prête côté serveur (cas courant) : pas de feuille qui clignote.
    _Pick? pick = await Future.any<_Pick?>([
      job,
      Future<_Pick?>.delayed(const Duration(milliseconds: 450), () => null),
    ]);
    if (pick == null) {
      if (!context.mounted) return true;
      pick = await CvSheet.show<_Pick>(
        context,
        title: tr('Bande-annonce'),
        builder: (_) => _TrailerWait(job: job, status: status),
      );
      if (pick == null) {
        cancelled = true;   // « Annuler » / Retour : on n'ouvre rien
        return true;
      }
    }
    if (!context.mounted) return pick.key != null;
    final key = pick.key;
    if (key == null || pick.blocked) {
      _unavailable(context, key, noTrailer: key == null);
      return key != null;
    }
    onStart?.call();
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayerScreen(
        streamUrl: api.trailerProxyUrl(key),
        title: title.isEmpty ? tr('Bande-annonce') : tr('Bande-annonce — {title}', {'title': title}),
        failureMessage: kTrailerFailure,
      ),
    ));
    return true;
  } finally {
    _busy = false;
  }
}

/// Aucune bande-annonce jouable : on le DIT (et YouTube reste accessible si une clé existe).
void _unavailable(BuildContext context, String? key, {required bool noTrailer}) {
  if (noTrailer) {
    CvToast.show(context, tr('Aucune bande-annonce trouvée pour ce titre.'),
        kind: CvToastKind.info, icon: Icons.movie_outlined);
    return;
  }
  CvToast.show(
    context,
    tr('Bande-annonce indisponible : YouTube la refuse au serveur pour le moment.'),
    kind: CvToastKind.warning,
    icon: Icons.movie_outlined,
    action: 'YouTube',
    onAction: () => openTrailerOnYouTube(key!),
  );
}

/// Ouvre la vidéo dans l'app YouTube (téléphone, TV) ou le navigateur.
Future<void> openTrailerOnYouTube(String key) async {
  try {
    await launchUrl(Uri.parse('https://www.youtube.com/watch?v=$key'),
        mode: LaunchMode.externalApplication);
  } catch (_) {}
}

/// Feuille d'attente pendant que le serveur prépare la vidéo : [Annuler] a le focus
/// (télécommande) ; se ferme d'elle-même avec le résultat.
class _TrailerWait extends StatefulWidget {
  const _TrailerWait({required this.job, required this.status});
  final Future<_Pick> job;
  final ValueListenable<String> status;

  @override
  State<_TrailerWait> createState() => _TrailerWaitState();
}

class _TrailerWaitState extends State<_TrailerWait> {
  @override
  void initState() {
    super.initState();
    widget.job.then((p) {
      // Après l'image en cours : jamais de pop pendant la construction de la route.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop(p);
      });
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        const SizedBox.square(
          dimension: CvSizes.iconLg,
          child: CircularProgressIndicator(strokeWidth: 2.5, color: CvColors.accent),
        ),
        const SizedBox(width: CvSpace.s4),
        Expanded(
          child: ValueListenableBuilder<String>(
            valueListenable: widget.status,
            builder: (_, s, __) => Text(s, style: CvType.body(f).copyWith(color: CvColors.text1)),
          ),
        ),
      ]),
      const SizedBox(height: CvSpace.s2),
      Text(tr('La première ouverture peut prendre une quinzaine de secondes.'),
          style: CvType.caption(f).copyWith(color: CvColors.text3)),
      const SizedBox(height: CvSpace.s6),
      Align(
        alignment: Alignment.centerRight,
        child: CvButton.ghost(label: tr('Annuler'), autofocus: true, onPressed: () => Navigator.of(context).pop()),
      ),
    ]);
  }
}
