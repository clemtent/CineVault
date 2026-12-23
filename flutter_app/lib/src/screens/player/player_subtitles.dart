part of '../player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// SOUS-TITRES : apparence réglable + rendu DYNAMIQUE (cri, chuchotement, chanson,
// descriptions sonores, noms de personnages) + animations d'apparition.
// Règles communes web + APK : design/SOUS_TITRES_DYNAMIQUES.md §2-4 et §6 (la détection
// par la VOIX, §5, est réservée au web). Analyse d'une ligne : subtitle_emphasis.dart.
// ═══════════════════════════════════════════════════════════════════════════

/// Contour du texte (spec §6). `outline` = rendu historique (contour noir 3 dp + ombre douce).
enum SubEdge {
  none('Aucun'),
  outline('Contour'),
  thick('Épais'),
  shadow('Ombre'),
  raised('Relief'),
  depressed('Creux'),
  glow('Halo');

  const SubEdge(this.label);
  final String label;
}

/// Fond derrière les sous-titres. `block` = rendu historique « Avec fond ».
enum SubBg {
  none('Aucun'),
  block('Bloc'),
  line('Par ligne'),
  band('Bandeau');

  const SubBg(this.label);
  final String label;
}

/// Descriptions sonores (« [Rires] ») ET étiquettes de tête (« [en criant] »).
enum SubSounds {
  normal('Normal'),
  dim('Estomper'),
  hide('Masquer');

  const SubSounds(this.label);
  final String label;
}

/// Réglages d'apparence des sous-titres (persistés, clés `cv_sub_*`), comparés PAR VALEUR :
/// le calque ne se recompose que si l'un d'eux change. Les défauts = rendu historique
/// (blanc, semi-gras, contour, fond bloc) + sous-titres dynamiques activés.
@immutable
class SubStyle {
  const SubStyle({
    this.color = 0,
    this.textOpacity = 1.0,
    this.weight = 600,
    this.upper = false,
    this.edge = SubEdge.outline,
    this.bg = SubBg.block,
    this.bgOpacity = 0.75,
    this.dyn = true,
    this.intensity = 1,
    this.animate = true,
    this.sounds = SubSounds.dim,
    this.names = true,
  });

  /// Couleur du texte : index de [textColors].
  final int color;
  /// Opacité du texte, contour compris : 1 · 0,85 · 0,7 · 0,5.
  final double textOpacity;
  /// Graisse : 400 normal · 600 semi-gras (défaut) · 700 gras.
  final int weight;
  /// Tout en majuscules — à l'AFFICHAGE seulement (l'analyse lit le texte d'origine).
  final bool upper;
  final SubEdge edge;
  final SubBg bg;
  /// Opacité du fond : 0,25 · 0,5 · 0,75 · 1.
  final double bgOpacity;
  /// Sous-titres dynamiques : taille, graisse, opacité et animation selon la nature de la
  /// ligne. Coupé = rendu classique, texte brut (étiquettes et descriptions telles quelles).
  final bool dyn;
  /// Intensité : 0 subtile · 1 normale · 2 forte.
  final int intensity;
  /// Animations d'apparition (coupées aussi par « Supprimer les animations » d'Android).
  final bool animate;
  final SubSounds sounds;
  /// Noms des personnages (« PAUL : ») en couleur, une teinte par personnage.
  final bool names;

  /// Couleurs du texte (jetons composant) : teintes adoucies, lisibles sur l'image.
  static const List<Color> textColors = <Color>[
    CvColors.cta,       // Blanc (défaut)
    Color(0xFFFFE45C),  // Jaune
    Color(0xFF6FE6FF),  // Cyan
    Color(0xFF7DF29B),  // Vert
    Color(0xFFFF8FCF),  // Rose
  ];
  static const List<String> colorLabels = <String>['Blanc', 'Jaune', 'Cyan', 'Vert', 'Rose'];

  /// Palette des noms de personnages (6 teintes claires, lisibles sur fond sombre).
  static const List<Color> speakerColors = <Color>[
    Color(0xFFFFD166),  // ambre
    Color(0xFF7FDBFF),  // ciel
    Color(0xFFFF9E9E),  // corail
    Color(0xFFA8E6A1),  // vert tendre
    Color(0xFFCDA8FF),  // lavande
    Color(0xFFFFB86B),  // orange
  ];

  Color get fill => textColors[color.clamp(0, textColors.length - 1)];
  FontWeight get fontWeight => _SubFx.weightOf(weight);

  SubStyle copyWith({
    int? color,
    double? textOpacity,
    int? weight,
    bool? upper,
    SubEdge? edge,
    SubBg? bg,
    double? bgOpacity,
    bool? dyn,
    int? intensity,
    bool? animate,
    SubSounds? sounds,
    bool? names,
  }) =>
      SubStyle(
        color: color ?? this.color,
        textOpacity: textOpacity ?? this.textOpacity,
        weight: weight ?? this.weight,
        upper: upper ?? this.upper,
        edge: edge ?? this.edge,
        bg: bg ?? this.bg,
        bgOpacity: bgOpacity ?? this.bgOpacity,
        dyn: dyn ?? this.dyn,
        intensity: intensity ?? this.intensity,
        animate: animate ?? this.animate,
        sounds: sounds ?? this.sounds,
        names: names ?? this.names,
      );

  @override
  bool operator ==(Object other) =>
      other is SubStyle &&
      other.color == color &&
      other.textOpacity == textOpacity &&
      other.weight == weight &&
      other.upper == upper &&
      other.edge == edge &&
      other.bg == bg &&
      other.bgOpacity == bgOpacity &&
      other.dyn == dyn &&
      other.intensity == intensity &&
      other.animate == animate &&
      other.sounds == sounds &&
      other.names == names;

  @override
  int get hashCode => Object.hash(
      color, textOpacity, weight, upper, edge, bg, bgOpacity, dyn, intensity, animate, sounds, names);
}

/// Jetons composant du rendu dynamique (spec §3 et §4). Index d'intensité : 0 subtile ·
/// 1 normale · 2 forte.
abstract final class _SubFx {
  static const List<double> shoutScale = <double>[1.10, 1.22, 1.38];
  static const List<double> exclaimScale = <double>[1.03, 1.06, 1.10];
  static const List<double> whisperScale = <double>[0.94, 0.86, 0.78];
  static const List<double> whisperOpacity = <double>[0.9, 0.78, 0.65];
  static const double soundScale = 0.9, soundOpacity = 0.72;
  // Étiquette de tête en mode « Estomper » : en petit et estompée.
  static const double tagScale = 0.8, tagOpacity = 0.72;
  static const double lineHeight = 1.25;

  // Animations d'apparition (§4) : jamais en boucle, sauf le balancement de la chanson.
  static const Duration punch = Duration(milliseconds: 300); // cri : posé en 220 ms + 3 secousses
  static const double punchFrom = 1.18, punchSettle = 220 / 300, shakePx = 2, shakes = 3;
  static const Duration pop = Duration(milliseconds: 150); // exclamation
  static const double popFrom = 0.9;
  static const Duration fade = Duration(milliseconds: 400); // chuchotement
  static const double fadeRise = 4;
  static const Duration sway = Duration(milliseconds: 2400); // chanson : ±1°
  static const double swayDeg = 1;

  // Contour historique (« Contour ») : 3 dp, 2 dp dans la fenêtre flottante.
  static const double strokeOutline = 3, strokeOutlineCompact = 2;
  static const List<Shadow> softShadow = <Shadow>[
    Shadow(color: CvColors.imageOutline, blurRadius: 4, offset: Offset(0, 1)),
  ];

  // Fond de l'aperçu : une « image » claire → sombre, pour JUGER le contour et le fond (sur
  // un aperçu noir, un contour noir ne se voit pas).
  static const LinearGradient previewScene = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0xFFC9D3DE), Color(0xFF6E7C8E), Color(0xFF171B23)],
    stops: <double>[0, 0.45, 1],
  );

  static FontWeight weightOf(int w) => FontWeight.values[(w ~/ 100 - 1).clamp(0, 8)];

  /// Graisse d'un cri : toujours plus grasse que la base (« gras », « extra-gras »).
  static FontWeight bolder(FontWeight base, int plus, int floor) =>
      weightOf(max(base.value + plus, floor));

  /// Contour : épaisseur du trait (0 = pas de trait) et ombres du remplissage.
  static ({double stroke, List<Shadow> shadows}) edge(SubEdge e, double size, bool compact) {
    final k = (size / 24).clamp(0.6, 2.5);
    const ink = CvColors.bg;
    switch (e) {
      case SubEdge.none:
        return (stroke: 0, shadows: const <Shadow>[]);
      case SubEdge.outline:
        return (stroke: compact ? strokeOutlineCompact : strokeOutline, shadows: softShadow);
      case SubEdge.thick:
        return (stroke: compact ? 3.5 : (size * 0.2).clamp(4.5, 9.0), shadows: softShadow);
      case SubEdge.shadow:
        return (stroke: 0, shadows: <Shadow>[
          Shadow(color: ink.withValues(alpha: 0.9), blurRadius: 3 * k, offset: Offset(2 * k, 2 * k)),
        ]);
      case SubEdge.raised:
        return (stroke: 0, shadows: <Shadow>[
          Shadow(color: ink, offset: Offset(k, k)),
          Shadow(color: ink, offset: Offset(2 * k, 2 * k)),
          Shadow(color: ink.withValues(alpha: 0.6), blurRadius: k, offset: Offset(3 * k, 3 * k)),
        ]);
      case SubEdge.depressed:
        return (stroke: 0, shadows: <Shadow>[
          Shadow(color: ink, offset: Offset(-k, -k)),
          Shadow(color: CvColors.cta.withValues(alpha: 0.35), offset: Offset(k, k)),
        ]);
      case SubEdge.glow:
        return (stroke: 0, shadows: <Shadow>[
          Shadow(color: ink.withValues(alpha: 0.9), blurRadius: 4 * k),
          Shadow(color: ink.withValues(alpha: 0.7), blurRadius: 10 * k),
        ]);
    }
  }

  static Paint strokePaint(double width, double alpha) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeJoin = StrokeJoin.round
    ..color = CvColors.bg.withValues(alpha: alpha);
}

/// Garde-fou « fichier tout en majuscules » (spec §2) : calculé UNE fois par piste, au
/// chargement (_parseVtt), et rangé AVEC sa liste de répliques — le cache des pistes
/// (_subCache) la réutilise telle quelle, sans recalcul.
final Expando<bool> _capsTracks = Expando<bool>('piste en majuscules');

// ── Découpage d'une réplique ─────────────────────────────────────────────────

/// Morceau homogène d'une ligne (italique / gras / souligné des balises VTT).
class _SubRun {
  const _SubRun(this.text, this.italic, this.bold, this.underline);
  final String text;
  final bool italic, bold, underline;
}

/// Une ligne prête à rendre : ses morceaux, son texte nu (= morceaux mis bout à bout, les
/// repères de l'analyse y renvoient) et son analyse.
class _SubLineData {
  const _SubLineData(this.runs, this.plain, this.info);
  final List<_SubRun> runs;
  final String plain;
  final SubLine info;
}

final RegExp _subTagRe = RegExp(r'<(/?)([ibu])>', caseSensitive: false);

/// Découpe une réplique en LIGNES (spec §1). Les balises <i>, <b>, <u> sont suivies d'une
/// ligne à l'autre (une voix off en italique sur deux lignes le reste), puis chaque ligne
/// est analysée sur son texte nu.
List<_SubLineData> _subParse(String text, bool capsFile) {
  final lines = <List<_SubRun>>[<_SubRun>[]];
  var italic = false, bold = false, under = false;
  void add(String s) {
    final parts = s.split('\n');
    for (var k = 0; k < parts.length; k++) {
      if (k > 0) lines.add(<_SubRun>[]);
      final t = SubEmphasis.unescape(parts[k]);
      if (t.isNotEmpty) lines.last.add(_SubRun(t, italic, bold, under));
    }
  }

  var i = 0;
  for (final mt in _subTagRe.allMatches(text)) {
    add(text.substring(i, mt.start));
    final open = mt.group(1) != '/';
    switch (mt.group(2)!.toLowerCase()) {
      case 'i':
        italic = open;
      case 'b':
        bold = open;
      default:
        under = open;
    }
    i = mt.end;
  }
  add(text.substring(i));
  final out = <_SubLineData>[];
  for (final runs in lines) {
    final plain = runs.map((r) => r.text).join();
    if (plain.trim().isEmpty) continue;
    out.add(_SubLineData(runs, plain, SubEmphasis.analyze(plain, capsFile: capsFile)));
  }
  return out;
}

/// Animation d'apparition d'une ligne (§4).
enum _SubAnim { none, punch, pop, fade, sway }

/// Rendu d'UNE ligne selon sa nature et l'intensité (spec §3).
class _SubLook {
  const _SubLook(this.scale, this.weight, this.italic, this.opacity, this.anim);
  final double scale;
  final FontWeight weight;
  final bool italic;
  /// Opacité de la ligne, contour compris (× opacité du texte réglée).
  final double opacity;
  final _SubAnim anim;

  /// null = ligne masquée (description sonore en mode « Masquer »).
  static _SubLook? of(SubLine info, SubStyle st) {
    final base = st.fontWeight;
    final op = st.textOpacity;
    if (!st.dyn) return _SubLook(1, base, false, op, _SubAnim.none);
    final lv = st.intensity.clamp(0, 2);
    switch (info.kind) {
      case SubKind.sound:
        if (st.sounds == SubSounds.hide) return null;
        if (st.sounds == SubSounds.dim) {
          return _SubLook(_SubFx.soundScale, base, true, op * _SubFx.soundOpacity, _SubAnim.none);
        }
      case SubKind.song:
        return _SubLook(1, base, true, op, _SubAnim.sway);
      case SubKind.whisper:
        return _SubLook(_SubFx.whisperScale[lv], base, true, op * _SubFx.whisperOpacity[lv], _SubAnim.fade);
      case SubKind.shout:
        // « gras » (subtile, normale) / « extra-gras » (forte), toujours au-dessus de la base.
        final w = lv == 2 ? _SubFx.bolder(base, 300, 800) : _SubFx.bolder(base, 200, 700);
        return _SubLook(_SubFx.shoutScale[lv], w, false, op, _SubAnim.punch);
      case SubKind.exclaim:
        return _SubLook(_SubFx.exclaimScale[lv], base, false, op, _SubAnim.pop);
      case SubKind.normal:
        break;
    }
    return _SubLook(1, base, false, op, _SubAnim.none);
  }
}

// Rôle de chaque caractère d'une ligne pour le rendu.
const int _rText = 0, _rName = 1, _rTag = 2, _rHidden = 3, _rNote = 4;

// ── Réplique ─────────────────────────────────────────────────────────────────

/// Réplique de sous-titre (une ou plusieurs lignes). Rendu historique par défaut : graisse
/// 600, CONTOUR noir 3 dp + ombre légère, fond, italiques / gras / soulignés des VTT
/// conservés. En mode DYNAMIQUE, chaque ligne prend sa taille, sa graisse et son opacité
/// selon sa nature (cri, chuchotement…) et s'anime à SON apparition.
///
/// Recomposée seulement si le texte ou un réglage change : le calque est reconstruit
/// 4 fois par seconde (position), il renvoie alors le MÊME arbre — aucun travail, aucune
/// animation relancée. Les lignes sont clées par leur texte : une réplique qui s'ajoute
/// (deux personnages) n'anime que SA ligne.
class SubtitleText extends StatefulWidget {
  const SubtitleText({
    super.key,
    required this.text,
    required this.fontSize,
    this.style = const SubStyle(),
    this.align = TextAlign.center,
    this.compact = false,
    this.capsFile = false,
    this.bandInset = 0,
  });

  final String text;
  /// Taille de base (px logiques) ; une ligne dynamique la multiplie (×0,78 → ×1,38).
  final double fontSize;
  final SubStyle style;
  final TextAlign align;
  /// Fenêtre flottante (PiP) : contour plus fin, jamais d'animation.
  final bool compact;
  /// Piste écrite « tout en majuscules » : la règle des capitales est coupée (spec §2).
  final bool capsFile;
  /// Bandeau : marge intérieure horizontale minimale (le texte reste dans la zone sûre).
  final double bandInset;

  @override
  State<SubtitleText> createState() => _SubtitleTextState();
}

class _SubtitleTextState extends State<SubtitleText> {
  SubtitleText? _for; // widget pour lequel [_built] a été composé
  bool _reduced = false;
  Widget? _built;
  List<_SubLineData> _lines = const <_SubLineData>[];

  static bool _same(SubtitleText a, SubtitleText b) =>
      a.text == b.text &&
      a.fontSize == b.fontSize &&
      a.style == b.style &&
      a.align == b.align &&
      a.compact == b.compact &&
      a.capsFile == b.capsFile &&
      a.bandInset == b.bandInset;

  @override
  Widget build(BuildContext context) {
    final reduced = CvMotion.reduced(context);
    final prev = _for, built = _built;
    if (built != null && prev != null && reduced == _reduced && _same(prev, widget)) return built;
    if (prev == null || prev.text != widget.text || prev.capsFile != widget.capsFile) {
      _lines = _subParse(widget.text, widget.capsFile);
    }
    _for = widget;
    _reduced = reduced;
    return _built = _compose(reduced);
  }

  Widget _compose(bool reduced) {
    final w = widget;
    final st = w.style;
    final bgColor = Colors.black.withValues(alpha: st.bgOpacity);
    final left = w.align == TextAlign.left, right = w.align == TextAlign.right;
    final origin = left ? Alignment.centerLeft : (right ? Alignment.centerRight : Alignment.center);
    final animOn = st.dyn && st.animate && !reduced && !w.compact;
    final shake = _SubFx.shakePx * (w.fontSize / 22).clamp(1.0, 2.0);
    final lines = <Widget>[];
    final seen = <String, int>{};
    for (final l in _lines) {
      final look = _SubLook.of(l.info, st);
      if (look == null) continue;
      final body = _lineBody(l, look, bgColor);
      if (body == null) continue;
      // Clé = texte (+ rang s'il se répète) : stable quand une autre réplique arrive ou part.
      final n = seen[l.plain] = (seen[l.plain] ?? 0) + 1;
      final anim = animOn ? look.anim : _SubAnim.none;
      lines.add(_SubLineView(
        key: ValueKey<String>('${l.plain}#$n'),
        anim: anim,
        origin: origin,
        shake: shake,
        // Ligne animée : sa peinture est gardée, seule la transformation change par image.
        child: anim == _SubAnim.none ? body : RepaintBoundary(child: body),
      ));
    }
    if (lines.isEmpty) return const SizedBox.shrink();
    // TOUJOURS une colonne (même pour une ligne) : une 2e ligne qui arrive ne déplace pas
    // la 1re dans l'arbre (elle garderait sinon de relancer son animation).
    final Widget col = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: left ? CrossAxisAlignment.start : (right ? CrossAxisAlignment.end : CrossAxisAlignment.center),
      children: lines,
    );
    switch (st.bg) {
      case SubBg.block:
        return Container(
          padding: EdgeInsets.symmetric(horizontal: w.fontSize * 0.5, vertical: w.fontSize * 0.2),
          decoration: BoxDecoration(color: bgColor, borderRadius: CvRadius.brSm),
          child: col,
        );
      case SubBg.band:
        return Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(horizontal: max(w.bandInset, w.fontSize * 0.5), vertical: w.fontSize * 0.25),
          color: bgColor,
          child: col,
        );
      case SubBg.none:
      case SubBg.line:
        return col;
    }
  }

  List<int> _roles(_SubLineData l, SubStyle st) {
    final roles = List<int>.filled(l.plain.length, _rText);
    if (!st.dyn) return roles; // classique : texte brut, étiquettes comprises
    final info = l.info;
    if (info.hasName) roles.fillRange(info.nameStart, info.nameEnd, _rName);
    if (info.hasTag) {
      if (st.sounds == SubSounds.hide) {
        roles.fillRange(info.tagStart, info.tagCut, _rHidden);
      } else if (st.sounds == SubSounds.dim) {
        roles.fillRange(info.tagStart, info.tagEnd, _rTag);
      }
    }
    if (info.kind == SubKind.song) {
      // ♪ / ♫ (et le « # » des chansons notées au dièse) en couleur d'accent.
      for (var k = 0; k < roles.length; k++) {
        final c = l.plain.codeUnitAt(k);
        if ((c == 0x266A || c == 0x266B || c == 0x23) && roles[k] == _rText) roles[k] = _rNote;
      }
    }
    return roles;
  }

  /// Une ligne rendue (contour + remplissage, fond « par ligne »), sans son animation.
  /// null = rien à afficher (étiquette seule, masquée).
  Widget? _lineBody(_SubLineData l, _SubLook look, Color bgColor) {
    final w = widget;
    final st = w.style;
    final roles = _roles(l, st);
    if (roles.contains(_rHidden)) {
      final vis = StringBuffer();
      for (var k = 0; k < roles.length; k++) {
        if (roles[k] != _rHidden) vis.writeCharCode(l.plain.codeUnitAt(k));
      }
      if (vis.toString().replaceAll(RegExp(r'^[\s\-‐–—]+'), '').trim().isEmpty) return null;
    }
    final size = w.fontSize * look.scale;
    final fx = _SubFx.edge(st.edge, size, w.compact);
    final base = TextStyle(
      fontFamily: CvType.family,
      fontFamilyFallback: CvType.fallback,
      fontSize: size,
      fontWeight: look.weight,
      fontStyle: look.italic ? FontStyle.italic : FontStyle.normal,
      height: _SubFx.lineHeight,
    );
    Widget layer({required bool stroke}) => Text.rich(
          TextSpan(children: _spans(l, roles, look, size, stroke: stroke)),
          textAlign: w.align,
          textScaler: TextScaler.noScaling,
          style: stroke
              ? base.copyWith(foreground: _SubFx.strokePaint(fx.stroke, 1))
              : base.copyWith(color: st.fill, shadows: fx.shadows),
        );
    Widget body = fx.stroke > 0 ? Stack(children: [layer(stroke: true), layer(stroke: false)]) : layer(stroke: false);
    // Opacité de la LIGNE (chuchotement, description, réglage) : contour et remplissage
    // ensemble — un remplissage seul translucide laisserait voir le trait à travers.
    if (look.opacity < 0.999) body = Opacity(opacity: look.opacity, child: body);
    if (st.bg == SubBg.line) {
      body = Container(
        margin: const EdgeInsets.symmetric(vertical: 1),
        padding: EdgeInsets.symmetric(horizontal: size * 0.35, vertical: size * 0.06),
        decoration: BoxDecoration(color: bgColor, borderRadius: CvRadius.brXs),
        child: body,
      );
    }
    return body;
  }

  /// Morceaux stylés d'une ligne, pour le calque de remplissage ou de contour (mêmes
  /// tailles et graisses : les deux calques doivent se superposer au pixel près).
  List<InlineSpan> _spans(_SubLineData l, List<int> roles, _SubLook look, double size, {required bool stroke}) {
    final st = widget.style;
    final info = l.info;
    final Color? nameColor = info.hasName && st.names && st.dyn
        ? SubStyle.speakerColors[SubEmphasis.nameHue(
            l.plain.substring(info.nameStart, info.nameEnd), SubStyle.speakerColors.length)]
        : null;
    final Paint? dimStroke = stroke && roles.contains(_rTag) ? _SubFx.strokePaint(_SubFx.edge(st.edge, size, widget.compact).stroke, _SubFx.tagOpacity) : null;
    final fill = st.fill;
    final out = <InlineSpan>[];
    var o = 0;
    for (final run in l.runs) {
      final t = run.text;
      var a = 0;
      while (a < t.length) {
        final role = roles[o + a];
        var b = a + 1;
        while (b < t.length && roles[o + b] == role) {
          b++;
        }
        if (role != _rHidden) {
          final piece = st.upper ? t.substring(a, b).toUpperCase() : t.substring(a, b);
          FontWeight? fw = run.bold ? _SubFx.bolder(look.weight, 200, 800) : null;
          FontStyle? fs = run.italic ? FontStyle.italic : null;
          double? fsz;
          Color? color;
          Paint? fg;
          switch (role) {
            case _rName:
              fw = _SubFx.bolder(look.weight, 200, 800); // nom en gras…
              if (!stroke) color = nameColor; //          …et en couleur
            case _rTag:
              fsz = size * _SubFx.tagScale; // étiquette : en petit et estompée
              fs = FontStyle.italic;
              if (stroke) {
                fg = dimStroke;
              } else {
                color = fill.withValues(alpha: fill.a * _SubFx.tagOpacity);
              }
            case _rNote:
              if (!stroke) color = CvColors.accent;
          }
          final under = run.underline;
          out.add(TextSpan(
            text: piece,
            style: TextStyle(
              fontWeight: fw,
              fontStyle: fs,
              fontSize: fsz,
              color: color,
              foreground: fg,
              // Couleur du trait EXPLICITE : sinon celle du thème (encre sombre) → invisible.
              // Calque de contour : trait sombre plus épais, sous le trait du texte.
              decoration: under ? TextDecoration.underline : null,
              decorationColor: under ? (stroke ? CvColors.bg : (color ?? fill)) : null,
              decorationThickness: under && stroke ? 3 : null,
            ),
          ));
        }
        a = b;
      }
      o += t.length;
    }
    return out;
  }
}

// ── Ligne animée ─────────────────────────────────────────────────────────────

/// Une ligne et SON animation d'apparition (§4) : un seul contrôleur, créé seulement si la
/// ligne s'anime, libéré avec elle. Cri = « coup de poing » (×1,18 → posé en 220 ms, 3
/// secousses ±2 px) ; exclamation = « pop » ; chuchotement = fondu lent avec montée de
/// 4 px ; chanson = balancement ±1° tant qu'elle est affichée.
class _SubLineView extends StatefulWidget {
  const _SubLineView({
    super.key,
    required this.anim,
    required this.origin,
    required this.shake,
    required this.child,
  });

  final _SubAnim anim;
  final Alignment origin; // point fixe du zoom (côté de l'alignement)
  final double shake; // amplitude des secousses (px)
  final Widget child;

  @override
  State<_SubLineView> createState() => _SubLineViewState();
}

class _SubLineViewState extends State<_SubLineView> with SingleTickerProviderStateMixin {
  AnimationController? _c;
  _SubAnim _mode = _SubAnim.none;

  @override
  void initState() {
    super.initState();
    _mode = widget.anim;
    _run(appear: true);
  }

  // Une ligne ne s'anime qu'à SON apparition : un réglage changé pendant qu'elle est
  // affichée la pose directement dans son état final (sauf le balancement, continu).
  void _run({required bool appear}) {
    if (_mode == _SubAnim.none) {
      _c?.stop();
      return;
    }
    final c = _c ??= AnimationController(vsync: this);
    c.duration = switch (_mode) {
      _SubAnim.punch => _SubFx.punch,
      _SubAnim.pop => _SubFx.pop,
      _SubAnim.fade => _SubFx.fade,
      _SubAnim.sway || _SubAnim.none => _SubFx.sway,
    };
    if (_mode == _SubAnim.sway) {
      c.repeat();
    } else if (appear) {
      c.forward(from: 0);
    } else {
      c.value = 1;
    }
  }

  @override
  void didUpdateWidget(covariant _SubLineView old) {
    super.didUpdateWidget(old);
    if (widget.anim != _mode) {
      _mode = widget.anim;
      _run(appear: false);
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null || _mode == _SubAnim.none) return widget.child;
    switch (_mode) {
      case _SubAnim.punch:
        return AnimatedBuilder(
          animation: c,
          child: widget.child,
          builder: (context, child) {
            final t = c.value;
            final settle = Curves.easeOutCubic.transform((t / _SubFx.punchSettle).clamp(0.0, 1.0));
            final s = _SubFx.punchFrom + (1 - _SubFx.punchFrom) * settle;
            final dx = widget.shake * sin(t * _SubFx.shakes * 2 * pi) * (1 - t);
            return Transform.translate(
              offset: Offset(dx, 0),
              child: Transform.scale(scale: s, alignment: widget.origin, child: child),
            );
          },
        );
      case _SubAnim.pop:
        return ScaleTransition(
          scale: c.drive(Tween<double>(begin: _SubFx.popFrom, end: 1).chain(CurveTween(curve: Curves.easeOutBack))),
          alignment: widget.origin,
          child: widget.child,
        );
      case _SubAnim.fade:
        return FadeTransition(
          opacity: c.drive(CurveTween(curve: Curves.easeOut)),
          child: AnimatedBuilder(
            animation: c,
            child: widget.child,
            builder: (context, child) => Transform.translate(
              offset: Offset(0, _SubFx.fadeRise * (1 - Curves.easeOutCubic.transform(c.value))),
              child: child,
            ),
          ),
        );
      case _SubAnim.sway:
        return AnimatedBuilder(
          animation: c,
          child: widget.child,
          builder: (context, child) => Transform.rotate(
            angle: sin(c.value * 2 * pi) * _SubFx.swayDeg * pi / 180,
            child: child,
          ),
        );
      case _SubAnim.none:
        return widget.child;
    }
  }
}

// ── Aperçu de la feuille « Apparence des sous-titres » ────────────────────────

/// Aperçu EN DIRECT : des exemples défilent (réplique normale, cri, chuchotement, chanson,
/// nom de personnage, description sonore) — chaque exemple qui APPARAÎT joue son animation,
/// et un réglage changé rejoue l'exemple affiché. Fond « image » clair → sombre.
class _SubPreview extends StatefulWidget {
  const _SubPreview({required this.m, required this.style, required this.fontSize, required this.align});

  final PlayerMetrics m;
  final SubStyle style;
  final double fontSize;
  final TextAlign align;

  @override
  State<_SubPreview> createState() => _SubPreviewState();
}

class _SubPreviewState extends State<_SubPreview> {
  static const List<(String, String)> _samples = <(String, String)>[
    ('Je reviens tout de suite.', 'Réplique normale'),
    ('[en criant] ATTENDS-MOI !', 'Cri'),
    ('[chuchotant] Ne fais pas de bruit…', 'Chuchotement'),
    ('♪ Joyeux anniversaire ♪', 'Chanson'),
    ("LÉA : C'est <i>incroyable</i> !", 'Nom du personnage'),
    ('[Porte qui claque]', 'Description sonore'),
  ];
  static const Duration _every = Duration(milliseconds: 2600);

  int _i = 0;
  int _replay = 0; // relance l'exemple affiché (réglage changé)
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  void _arm() {
    _timer?.cancel();
    _timer = Timer.periodic(_every, (_) {
      if (mounted) setState(() => _i = (_i + 1) % _samples.length);
    });
  }

  @override
  void didUpdateWidget(covariant _SubPreview old) {
    super.didUpdateWidget(old);
    // Réglage changé : on REJOUE l'exemple affiché, et on lui laisse le temps d'être vu.
    if (old.style != widget.style || old.fontSize != widget.fontSize || old.align != widget.align) {
      _replay++;
      _arm();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.style;
    final fs = widget.fontSize;
    // Exemple traduit à l'affichage (la détection lit aussi « [shouting] », « [whispering] »).
    final (sampleFr, labelFr) = _samples[_i];
    final text = tr(sampleFr);
    final label = tr(labelFr);
    final hidden = st.dyn &&
        st.sounds == SubSounds.hide &&
        SubEmphasis.analyze(SubEmphasis.plain(text)).kind == SubKind.sound;
    final band = st.bg == SubBg.band;
    // Hauteur FIXE (2 lignes à la plus grande échelle) : la liste des réglages ne saute pas
    // à chaque exemple (focus et défilement stables à la télécommande).
    final h = max(fs * _SubFx.lineHeight * _SubFx.shoutScale.last * 2 + CvSpace.s10, CvSpace.s20 + CvSpace.s4);
    final alignment = widget.align == TextAlign.left
        ? Alignment.centerLeft
        : (widget.align == TextAlign.right ? Alignment.centerRight : Alignment.center);
    return ExcludeSemantics(
      child: Container(
        height: h,
        clipBehavior: Clip.hardEdge,
        decoration: BoxDecoration(
          gradient: _SubFx.previewScene,
          borderRadius: CvRadius.brMd,
          border: Border.all(color: CvColors.stroke1),
        ),
        child: Stack(children: [
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: band ? 0 : CvSpace.s3, vertical: CvSpace.s2),
              child: Align(
                alignment: alignment,
                child: KeyedSubtree(
                  key: ValueKey<String>('$_i·$_replay'),
                  child: SubtitleText(text: text, fontSize: fs, style: st, align: widget.align, bandInset: CvSpace.s3),
                ),
              ),
            ),
          ),
          if (st.dyn)
            Positioned(
              left: CvSpace.s2,
              top: CvSpace.s2,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: CvSizes.badgePadX, vertical: 2),
                decoration: CvDecorations.badge(CvColors.scrim, onImage: false),
                child: Text(
                  (hidden ? tr('{label} · masquée', {'label': label}) : label).toUpperCase(),
                  style: CvType.badge(widget.m.f),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}
