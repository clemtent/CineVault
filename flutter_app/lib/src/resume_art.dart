import 'api.dart';
import 'models.dart';

/// Image d'une carte « Reprendre » (contrat F1) : la FRAME du film / de l'épisode à
/// l'instant où l'on s'est arrêté (`/api/frame?path=…&t=…&w=480`, `tk=` compris hors LAN,
/// cache disque côté serveur ET dans l'app), avec REPLI sur le backdrop pendant le
/// chargement et si elle échoue (à passer en `fallbackImageUrl` de LandscapeCard).
///
/// Épisode suivant, titre terminé ou tout début (< 20 s, image souvent noire) → le
/// backdrop directement. La position est arrondie à 10 s : l'URL — donc l'image en
/// cache — ne change pas à chaque sauvegarde de progression (toutes les ~8 s).
({String image, String fallback}) resumeArt(Api api, InProgress ip, {String backdropSize = 'w780'}) {
  final base = ip.backdropPath.isNotEmpty ? ip.backdropPath : ip.posterPath;
  final backdrop = base.isEmpty ? '' : api.imageUrl(base, size: backdropSize);
  final useFrame = ip.filePath.isNotEmpty && !ip.nextEpisode && !ip.finished && ip.position >= 20;
  if (!useFrame) return (image: backdrop, fallback: backdrop);
  final t = (ip.position ~/ 10) * 10;
  return (image: api.frameUrl(ip.filePath, t.toDouble(), w: 480), fallback: backdrop);
}
