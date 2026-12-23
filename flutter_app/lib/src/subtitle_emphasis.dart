// ═══════════════════════════════════════════════════════════════════════════
// SOUS-TITRES DYNAMIQUES — ANALYSE D'UNE LIGNE (design/SOUS_TITRES_DYNAMIQUES.md §1-2)
// ═══════════════════════════════════════════════════════════════════════════
//
// Dart PUR (aucun widget, testable seul) : mêmes règles que le client web, pour qu'un film
// se regarde pareil sur le PC et sur la TV. L'emphase se calcule PAR LIGNE (« - Salut ! »
// puis « - NON, ARRÊTE ! » = deux personnes, deux niveaux), sur le texte SANS balises VTT.
// Le rendu (tailles, animations, réglages) est dans screens/player/player_subtitles.dart.

/// Nature d'une ligne de sous-titre (spec §2).
enum SubKind { normal, exclaim, shout, whisper, song, sound }

/// Analyse d'une ligne : sa nature et les repères (index dans la ligne analysée) du nom de
/// personnage et de l'étiquette de tête, pour que le rendu les mette en forme.
class SubLine {
  const SubLine(
    this.kind, {
    this.nameStart = -1,
    this.nameEnd = -1,
    this.tagStart = -1,
    this.tagEnd = -1,
    this.tagCut = -1,
  });

  final SubKind kind;

  /// « PAUL : Viens. » → [nameStart, nameEnd) couvre « PAUL » (-1 : pas de nom).
  final int nameStart, nameEnd;

  /// « [en criant] ATTENDS ! » → [tagStart, tagEnd) couvre « [en criant] », crochets
  /// compris ; [tagCut] = fin de l'étiquette ET des espaces qui la suivent (« Masquer »).
  /// Une ligne `sound` (description sonore ENTIÈRE) n'a pas d'étiquette : c'est toute la ligne.
  final int tagStart, tagEnd, tagCut;

  bool get hasName => nameStart >= 0;
  bool get hasTag => tagStart >= 0;
}

typedef _Parts = ({
  int nameStart,
  int nameEnd,
  int tagStart,
  int tagEnd,
  int tagCut,
  String tagText, // texte de l'étiquette, minuscules sans accents
  String body, // tout après le tiret et le nom
  String text, // après l'étiquette : c'est lui qui compte pour les majuscules et « ! »
});

abstract final class SubEmphasis {
  // Tiret de dialogue en tête : ignoré pour l'analyse, conservé à l'affichage.
  static final RegExp _dash = RegExp(r'\s*(?:[-‐–—]\s*)?');
  // Nom de personnage (sous-titres pour sourds) : « PAUL : », « DR. HOUSE : ».
  static final RegExp _name = RegExp(r"([A-ZÀ-Ý][A-ZÀ-Ý' .-]{1,24})\s*:\s*");
  // Étiquette de tête : « [en criant] », « (chuchotant) ».
  static final RegExp _tag = RegExp(r'(\[[^\]]*\]|\([^)]*\))\s*');
  // Ligne ENTIÈRE de description(s) sonore(s) : « [Rires] », « (musique) », « *soupir* ».
  static final RegExp _soundOnly = RegExp(r'^(?:(?:\[[^\]]*\]|\([^)]*\)|\*[^*]+\*)\s*)+$');
  // Mots des étiquettes (minuscules, sans accents), en DÉBUT de mot : « criant » oui,
  // « écrit » / « description » non. « bas » et « fort » en mots entiers : « effort »,
  // « Sébastien », « bascule » ne comptent pas.
  static final RegExp _whisperWords = RegExp(
      r"\b(?:chuchot|murmur|voix basse|tout bas|doucement|whisper|quietly|softly|under breath|sotto voce)"
      r"|\bbas(?:se)?s?\b");
  static final RegExp _shoutWords = RegExp(
      r"\b(?:cri|hurl|s'ecri|s'exclam|furieu|enrag|shout|yell|scream|exclaim|angrily)"
      r"|\bforte?s?\b");
  // « !! », « ?! », « !? » (espace typographique toléré : « ? ! »).
  static final RegExp _bangs = RegExp(r'!\s*!|\?\s*!|!\s*\?');
  static final RegExp _upper = RegExp(r'\p{Lu}', unicode: true);
  static final RegExp _lower = RegExp(r'\p{Ll}', unicode: true);
  static final RegExp _markup = RegExp(r'<[^>]*>');
  // Fermants ignorés avant le « ! » final : « « Arrête ! » », guillemets, espaces.
  static final RegExp _closers = RegExp('[\\s"\'»”’]+\$');

  static const Map<String, String> _folds = <String, String>{
    'à': 'a', 'â': 'a', 'ä': 'a', 'á': 'a', 'ã': 'a', 'å': 'a', 'ç': 'c',
    'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'î': 'i', 'ï': 'i', 'í': 'i', 'ì': 'i',
    'ô': 'o', 'ö': 'o', 'ó': 'o', 'ò': 'o', 'õ': 'o', 'ù': 'u', 'û': 'u', 'ü': 'u',
    'ú': 'u', 'ÿ': 'y', 'ý': 'y', 'ñ': 'n', 'œ': 'oe', 'æ': 'ae',
    '’': "'", '‘': "'", 'ʼ': "'",
  };

  /// Minuscules, sans accents, apostrophe droite : « S’ÉCRIANT » → « s'ecriant ».
  static String fold(String s) {
    final b = StringBuffer();
    for (final r in s.toLowerCase().runes) {
      final ch = String.fromCharCode(r);
      b.write(_folds[ch] ?? ch);
    }
    return b.toString();
  }

  /// Entités HTML des VTT (même jeu que l'affichage).
  static String unescape(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&quot;', '"');

  /// Texte d'une réplique SANS balises (<i>, <b>, <u>…), entités décodées.
  static String plain(String raw) => unescape(raw.replaceAll(_markup, ''));

  static _Parts _split(String line) {
    var i = _dash.matchAsPrefix(line)?.end ?? 0;
    var ns = -1, ne = -1;
    final nm = _name.matchAsPrefix(line, i);
    if (nm != null) {
      ns = i;
      ne = i + nm.group(1)!.trimRight().length;
      i = nm.end; // les espaces après « : » sont déjà consommés
    }
    final body = line.substring(i).trim();
    var ts = -1, te = -1, tc = -1;
    var tagText = '';
    var text = body;
    final tm = _tag.matchAsPrefix(line, i);
    // Une étiquette SUIVIE d'un texte (seule sur sa ligne, c'est une description sonore).
    if (tm != null && line.substring(tm.end).trim().isNotEmpty) {
      final g = tm.group(1)!;
      ts = i;
      te = i + g.length;
      tc = tm.end;
      tagText = fold(g.substring(1, g.length - 1));
      text = line.substring(tc).trim();
    }
    return (
      nameStart: ns, nameEnd: ne, tagStart: ts, tagEnd: te, tagCut: tc,
      tagText: tagText, body: body, text: text,
    );
  }

  static bool _endsWithBang(String t) => t.replaceFirst(_closers, '').endsWith('!');

  /// Texte EN MAJUSCULES : ≥ 4 lettres et ≥ 80 % de majuscules, ou 2-3 lettres toutes
  /// majuscules suivies de « ! » (« NON ! », « OH ! »). Seules les lettres à casse comptent
  /// (un texte chinois n'est jamais « en majuscules »).
  static bool isCaps(String t) {
    final up = _upper.allMatches(t).length;
    final low = _lower.allMatches(t).length;
    final n = up + low;
    if (n >= 4) return up >= 0.8 * n;
    return n >= 2 && low == 0 && _endsWithBang(t);
  }

  /// Nature d'une ligne SANS balises (voir [plain]). Première règle qui s'applique :
  /// sound → song → whisper → shout → exclaim → normal. [capsFile] (garde-fou, voir
  /// [mostlyCaps]) coupe la règle des majuscules pour un fichier écrit tout en capitales.
  static SubLine analyze(String line, {bool capsFile = false}) {
    final p = _split(line);
    SubLine out(SubKind k) => SubLine(
          k,
          nameStart: p.nameStart,
          nameEnd: p.nameEnd,
          tagStart: k == SubKind.sound ? -1 : p.tagStart,
          tagEnd: k == SubKind.sound ? -1 : p.tagEnd,
          tagCut: k == SubKind.sound ? -1 : p.tagCut,
        );
    final body = p.body;
    if (body.isEmpty) return out(SubKind.normal);
    if (_soundOnly.hasMatch(body)) return out(SubKind.sound);
    if (body.contains('♪') || body.contains('♫') || body.startsWith('#') || body.endsWith('#')) {
      return out(SubKind.song);
    }
    final tag = p.tagText;
    if (tag.isNotEmpty && _whisperWords.hasMatch(tag)) return out(SubKind.whisper);
    final text = p.text;
    if ((tag.isNotEmpty && _shoutWords.hasMatch(tag)) ||
        (!capsFile && isCaps(text)) ||
        _bangs.hasMatch(text)) {
      return out(SubKind.shout);
    }
    if (_endsWithBang(text)) return out(SubKind.exclaim);
    return out(SubKind.normal);
  }

  /// Garde-fou « fichier tout en majuscules » : true si plus de 50 % des lignes (hors
  /// descriptions sonores, noms et étiquettes, ≥ 2 lettres) sont en capitales — certains
  /// sous-titres sont écrits ainsi, et TOUT y crierait. Calculé UNE fois par piste, sur un
  /// échantillon réparti (≤ [sample] répliques) : le coût reste borné sur un long film.
  static bool mostlyCaps(Iterable<String> cueTexts, {int sample = 400}) {
    final texts = cueTexts.toList(growable: false);
    if (texts.isEmpty) return false;
    final step = texts.length > sample ? texts.length / sample : 1.0;
    var lines = 0, caps = 0;
    for (var k = 0.0; k < texts.length; k += step) {
      for (final raw in plain(texts[k.floor()]).split('\n')) {
        final p = _split(raw);
        if (p.body.isEmpty || _soundOnly.hasMatch(p.body)) continue;
        final up = _upper.allMatches(p.text).length;
        final n = up + _lower.allMatches(p.text).length;
        if (n < 2) continue;
        lines++;
        if (up >= 0.8 * n) caps++;
      }
    }
    return lines > 0 && caps * 2 > lines;
  }

  /// Teinte d'un personnage : index stable dans une palette de [count] couleurs, tiré du
  /// nom (même nom → même couleur d'un bout à l'autre du film). Hachage FNV-1a 32 bits sur
  /// les codes UTF-16 du nom en MAJUSCULES, modulo [count]. (Pas « h × 31 + c » : 31 ≡ 1
  /// modulo 6, la teinte ne dépendrait plus que de la somme des lettres.)
  static int nameHue(String name, int count) {
    if (count <= 0) return 0;
    var h = 0x811c9dc5;
    for (final c in name.trim().toUpperCase().codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h % count;
  }
}
