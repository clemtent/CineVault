import 'i18n.dart';
import 'models.dart';

class EpisodeSpoilers {
  const EpisodeSpoilers(this.next, {this.revealed = false});

  final Episode? next;
  final bool revealed;

  String get toggleLabel =>
      revealed ? tr('Masquer les spoilers') : tr('Afficher les spoilers');

  bool hides(int season, int episode, {bool watched = false}) {
    if (revealed || watched) return false;
    final boundary = next;
    if (boundary == null) return true;
    // Les hors-séries n'ont pas de place fixe dans l'ordre des saisons.
    if ((season == 0) != (boundary.seasonNumber == 0)) return true;
    return season > boundary.seasonNumber ||
        (season == boundary.seasonNumber && episode > boundary.episodeNumber);
  }
}
