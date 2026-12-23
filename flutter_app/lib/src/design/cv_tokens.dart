// CinéVault · cv_tokens.dart · Design system v3 (base « Hybride » + greffes).
//
// Fichier AUTONOME : n'importe que package:flutter/material.dart.
// Destination : flutter_app/lib/src/design/cv_tokens.dart
// Référence complète : DESIGN_SYSTEM.md. Miroir exact de static/css/tokens.css
// (web) : même nom, même valeur. `--cv-surface-1` ⇄ `CvColors.surface1`,
// `--cv-sp-4` ⇄ `CvSpace.s4`, `--cv-r-md` ⇄ `CvRadius.md`, `--cv-dur-fast` ⇄
// `CvMotion.fast`, `--cv-e2` ⇄ `CvShadows.e2`, `--cv-fs-body` ⇄
// `CvType.body(f).fontSize`.
//
// Règles :
//  • Unité = dp logique Flutter = px CSS du web. Android TV 1080p = 960 × 540 dp.
//  • Aucun écran nouveau ou migré n'écrit `Color(0x…)`, `fontSize:` ni une durée
//    en dur : il passe par ces classes (compteurs CI, DESIGN_SYSTEM §9.4).
//  • Le CTA Lecture reste blanc. L'ambre signale les actions, la sélection et la progression.
//  • Le focus est un anneau ambre clair détaché par un écart sombre opaque.
//  • Source de vérité cible : design/tokens.json → tools/gen_tokens.py.

import 'package:flutter/material.dart';

// ═══════════════════════════════════════════════════════════════════════════
// FORMATS ET POINTS DE RUPTURE
// ═══════════════════════════════════════════════════════════════════════════

/// Format d'affichage. Miroir 1:1 de `FormFactor` (responsive.dart) :
/// `CvFormat.values.byName(Responsive.of(context).factor.name)`.
enum CvFormat {
  phone,
  tablet,
  tv;

  /// TV = décision du SYSTÈME (DeviceProfile.isTv), jamais la seule largeur.
  static CvFormat resolve({required double width, required bool isTv}) {
    if (isTv) return CvFormat.tv;
    return width >= CvBreakpoints.medium ? CvFormat.tablet : CvFormat.phone;
  }

  bool get isTv => this == CvFormat.tv;
  bool get isPhone => this == CvFormat.phone;
  bool get isTablet => this == CvFormat.tablet;
}

/// Points de rupture (largeur de fenêtre en dp) — identiques au web :
/// compact < 600 ≤ medium < 1024 ≤ expanded < 1440 ≤ large.
/// (Les paliers de colonnes sont dans [CvSizes.colSteps].)
abstract final class CvBreakpoints {
  static const double medium = 600;
  static const double expanded = 1024;
  static const double large = 1440;

  /// Écran de référence Android TV 1080p (xhdpi) en dp.
  static const Size tvReference = Size(960, 540);
}

// ═══════════════════════════════════════════════════════════════════════════
// COULEURS
// ═══════════════════════════════════════════════════════════════════════════

abstract final class CvColors {
  // ── Fonds et surfaces (opaques, « nuit de salle ») ──
  static const Color bg = Color(0xFF000000);
  static const Color surface1 = Color(0xFF0C0C0D);
  static const Color surface2 = Color(0xFF161618);
  static const Color surface3 = Color(0xFF232326);
  static const Color surfaceOverlay = Color(0xEB000000); // .92 — repli du verre
  static const Color surfacePlayer = Color(0xF00C0C0D); // .94 — au-dessus d'une vidéo
  static const Color glassFill = Color(0xC70C0C0D); // .78 — remplissage du verre vivant
  static const Color fill1 = Color(0x0FFFFFFF); // .06
  static const Color fill2 = Color(0x1FFFFFFF); // .12
  static const Color fill3 = Color(0x2EFFFFFF); // .18
  static const Color stroke1 = Color(0x14FFFFFF); // .08
  static const Color stroke2 = Color(0x24FFFFFF); // .14
  static const Color stroke3 = Color(0xFF333336);
  static const Color scrim = Color(0xD9000000); // .85 — sous le texte posé sur image
  static const Color veil = Color(0xB8000000); // .72 — derrière une modale, sans flou

  // ── Texte (opaque) ──
  static const Color text1 = Color(0xFFF2F3F5);
  static const Color text2 = Color(0xFFBFC2CA);
  static const Color text3 = Color(0xFF9DA2AD); // à réserver aux surfaces unies
  static const Color textDisabled = Color(0xFF787C87);
  static const Color textOnLight = Color(0xFF000000);

  // ── Action principale : BLANC ──
  static const Color cta = Color(0xFFFFFFFF);
  static const Color ctaHover = Color(0xFFE6E8EC);
  static const Color ctaPressed = Color(0xFFD5D8DE);
  static const Color ctaInk = Color(0xFF000000);
  static const Color ctaDisabled = Color(0x3DFFFFFF); // .24

  // ── Accent ambre ──
  static const Color accent = Color(0xFFFFC583);
  static const Color accentHover = Color(0xFFFFD69E);
  static const Color accentPressed = Color(0xFFEAA866);
  static const Color accentInk = Color(0xFF2A1707);
  static const Color accentSoft = Color(0xFF382F28);

  // ── Or de marque (logo « C ») — jamais un fond de bouton ──
  static const Color gold = Color(0xFFE8B84B); // 10,7:1 sur bg
  static const Color goldHi = Color(0xFFF8E880);
  static const Color goldDeep = Color(0xFFC8A030);
  static const Color goldInk = Color(0xFF1A1204);
  static const Color goldSoft = Color(0xFF282318);

  // ── États de bibliothèque et signaux ──
  static const Color watched = Color(0xFF8ADDB2);
  static const Color watchedInk = Color(0xFF091C14);
  static const Color watchedSoft = Color(0xFF25342D);
  static const Color progress = accent;
  static const Color progressTrack = Color(0x40FFFFFF); // .25 — sur surface unie
  static const Color progressTrackOnImage = Color(0xBF000000); // .75 — sur une image
  static const Color progressBuffer = Color(0x73FFFFFF); // .45
  static const Color newBadge = gold; // NOUVEAU
  static const Color newBadgeInk = goldInk;
  static const Color newEpisode = accent; // +3 ÉP. / NOUVEL ÉP. / À SUIVRE
  static const Color newEpisodeInk = accentInk;
  static const Color live = Color(0xFFB0223B); // fond EN DIRECT, texte blanc
  static const Color liveInk = Color(0xFFFFFFFF);
  static const Color liveText = Color(0xFFFF9DAA); // point/texte direct sur fond sombre
  static const Color danger = Color(0xFFFF9DAA);
  static const Color dangerInk = Color(0xFF2A1018);
  static const Color dangerSoft = Color(0xFF38272D);
  static const Color warning = Color(0xFFF3BB72); // hors ligne : identifiée aussi par son icône
  static const Color warningInk = Color(0xFF26170E);
  static const Color warningSoft = Color(0xFF382D24);
  static const Color success = watched;
  static const Color info = accent;
  static const Color jam1 = Color(0xFFFF6BA8); // Jam
  static const Color jam2 = Color(0xFFA06BFF);

  // ── Focus ──
  static const Color focusRing = Color(0xFFFFD69E);
  static const Color focusGap = bg;
  static const Color focusGlow = Color(0x66FFC583); // accent .40

  // ── Liserés ──
  static const Color sheen = Color(0x24FFFFFF); // reflet haut du verre .14
  static const Color innerOutline = Color(0x0FFFFFFF); // contour d'affiche .06
  static const Color imageOutline = Color(0xB8000000); // badge/disque sur image .72 (2 dp)
}

/// « Choisi » = pastille blanche, encre noire, sur téléphone et tablette. Sur TV le
/// blanc montre où est la télécommande : la sélection y garde la teinte ambre.
abstract final class CvSelected {
  static Color fill(CvFormat f, [Color tv = CvColors.accentSoft]) => f.isTv ? tv : CvColors.cta;
  static Color ink(CvFormat f, [Color tv = CvColors.accent]) => f.isTv ? tv : CvColors.ctaInk;
}

/// Dégradés partagés (mêmes arrêts que le web).
abstract final class CvGradients {
  static const LinearGradient tvGlass = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
    colors: [Color(0xC7161618), Color(0xAD0A0A0B)]);
  static const LinearGradient tvPanel = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
    colors: [Color(0xDA161618), Color(0xBD0A0A0B)]);
  static const LinearGradient navigation = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xF00A0A0B), Color(0xEB000000)],
  );
  static const RadialGradient connection = RadialGradient(
    center: Alignment(-.72, -.68),
    radius: 1.2,
    colors: [Color(0xE51B1B1D), Color(0xD90C0C0D), CvColors.bg],
    stops: [0, .53, 1],
  );
  static const LinearGradient heroBottom = LinearGradient(
    begin: Alignment.bottomCenter,
    end: Alignment.topCenter,
    colors: <Color>[CvColors.bg, Color(0xD9000000), Color(0x00000000)],
    stops: <double>[0, 0.22, 0.60],
  );
  static const LinearGradient heroLeft = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: <Color>[Color(0xE0000000), Color(0x8C000000), Color(0x00000000)],
    stops: <double>[0, 0.32, 0.60],
  );
  static const LinearGradient heroTop = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[Color(0x9E000000), Color(0x00000000)],
  );

  // ── Bannière de fiche COMPLÈTE (16:9 entière, jamais un fond recadré) ──
  /// Fondu COURT du bas de la bannière vers la page (l'image reste visible en entier).
  static const LinearGradient bannerBottom = LinearGradient(
    begin: Alignment.bottomCenter,
    end: Alignment.topCenter,
    colors: <Color>[CvColors.bg, Color(0x99000000), Color(0x00000000)],
    stops: <double>[0, 0.09, 0.30],
  );
  /// Bannière calée à droite (paysage, TV) : fondu du bord GAUCHE vers la page.
  static const LinearGradient bannerLeft = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: <Color>[CvColors.bg, Color(0x99000000), Color(0x00000000)],
    stops: <double>[0, 0.10, 0.28],
  );
  /// Voile léger du haut de la bannière (barre d'état, bouton retour posé dessus).
  static const LinearGradient bannerTop = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[Color(0x80000000), Color(0x00000000)],
  );

  /// Teinte d'ambiance d'une fiche : couleur dominante du backdrop, alpha ≤ 0,12.
  static LinearGradient heroAmbient(Color dominant) {
    final double a = dominant.a > 0.12 ? 0.12 : dominant.a;
    return LinearGradient(
      begin: Alignment.bottomCenter,
      end: Alignment.topCenter,
      colors: <Color>[dominant.withValues(alpha: a), const Color(0x00000000)],
      stops: const <double>[0, 0.60],
    );
  }

  static const LinearGradient card = LinearGradient(
    begin: Alignment.bottomCenter,
    end: Alignment.topCenter,
    colors: <Color>[Color(0xD9000000), Color(0x00000000)],
    stops: <double>[0, 0.60],
  );
  static const LinearGradient rowEdgeStart = LinearGradient(
    colors: <Color>[Color(0xD9000000), Color(0x00000000)],
  );
  static const LinearGradient rowEdgeEnd = LinearGradient(
    begin: Alignment.centerRight,
    end: Alignment.centerLeft,
    colors: <Color>[Color(0xD9000000), Color(0x00000000)],
  );
  static const LinearGradient chipBar = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[CvColors.bg, Color(0x00000000)],
    // Opaque jusque SOUS les chips (centrées, elles finissent à ~80 % de la barre) :
    // à 0,70 les pochettes défilaient visiblement entre les chips.
    stops: <double>[0.86, 1],
  );
  static const LinearGradient playerTop = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[Color(0xB3000000), Color(0x00000000)],
  );
  static const LinearGradient playerBottom = LinearGradient(
    begin: Alignment.bottomCenter,
    end: Alignment.topCenter,
    colors: <Color>[Color(0xD9000000), Color(0x00000000)],
  );
  static const LinearGradient stillWatching = LinearGradient(
    colors: <Color>[Color(0xEB000000), Color(0xD9000000), Color(0x66000000)],
    stops: <double>[0, 0.45, 1],
  );
  static const LinearGradient top10 = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[CvColors.goldHi, CvColors.gold],
  );
  static const LinearGradient jam = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[CvColors.jam1, CvColors.jam2],
  );

  /// Verre peint (0 flou) : surface-1 + reflet 7 % → 2 %, pré-mélangé (opaque).
  static const LinearGradient painted = LinearGradient(
    begin: Alignment(-0.34, -0.94), // ≈ 160°
    end: Alignment(0.34, 0.94),
    colors: <Color>[CvColors.surface2, CvColors.surface1],
  );
  static const LinearGradient skeleton = LinearGradient(
    colors: <Color>[CvColors.surface2, CvColors.surface3, CvColors.surface2],
    stops: <double>[0, 0.5, 1],
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// ESPACEMENTS
// ═══════════════════════════════════════════════════════════════════════════

/// Composants cinéma communs au catalogue et à la pause éditoriale.
abstract final class CvCinema {
  static const double cardMin = 156, rowMin = 200, rowMax = 320;
  static const double cardLogo = 76, compactLogo = 56, pauseLogo = 100;
  static const double pauseColumn = 440, pauseArt = 104, pauseArtCompact = 64;
  static const Duration logoBatchDelay = Duration(milliseconds: 60);
  static const Duration logoMissTtl = Duration(seconds: 2), logoTtl = Duration(days: 7);
  static const List<Duration> logoRetry = [Duration(seconds: 2), Duration(seconds: 5), Duration(seconds: 10)];
  static const LinearGradient posterVeil = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Color(0x00000000), Color(0x15000000), Color(0xCC000000), CvColors.bg], stops: [0, .4, .78, 1]);
  static const LinearGradient pauseVeil = LinearGradient(colors: [Color(0xFA000000), Color(0xD9000000), Color(0x00000000)], stops: [0, .36, .85]);
  static const LinearGradient detailVeil = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Color(0x00000000), Color(0x00000000), Color(0xE6000000), CvColors.bg], stops: [0, .48, .9, 1]);
  static TextStyle pauseTitle(CvFormat f) => CvType.headline(f).copyWith(fontFamily: 'serif', fontWeight: FontWeight.w400, height: 1.08);
}

abstract final class CvSpace {
  static const double s0 = 0;
  static const double s1 = 4;
  static const double s2 = 8;
  static const double s3 = 12;
  static const double s4 = 16;
  static const double s5 = 20;
  static const double s6 = 24;
  static const double s8 = 32;
  static const double s10 = 40;
  static const double s12 = 48;
  static const double s16 = 64;
  static const double s20 = 80;

  /// Marge de page = départ des rangées. Tablette paysage ≥ 1024 dp : voir [gutterFor].
  static double gutter(CvFormat f) => switch (f) {
        CvFormat.phone => 16,
        CvFormat.tablet => 32,
        CvFormat.tv => 48,
      };

  /// Marge de page selon la LARGEUR (identique au web) :
  /// < 600 → 16 ; < 1024 → 32 ; sinon clamp(3,5 % de la largeur, 40, 72) ; TV → 48.
  static double gutterFor(double width, {bool isTv = false}) {
    if (isTv) return 48;
    if (width < CvBreakpoints.medium) return 16;
    if (width < CvBreakpoints.expanded) return 32;
    return (width * 0.035).clamp(40.0, 72.0);
  }

  /// Écart entre cartes d'une rangée.
  static double cardGap(CvFormat f) => switch (f) {
        CvFormat.phone => 8,
        CvFormat.tablet => 12,
        CvFormat.tv => 16,
      };

  /// Écart vertical entre rangées.
  static double rowGap(CvFormat f) => switch (f) {
        CvFormat.phone => 28,
        CvFormat.tablet => 32,
        CvFormat.tv => 28,
      };

  /// Écart entre blocs d'une fiche.
  static double sectionGap(CvFormat f) => switch (f) {
        CvFormat.phone => 32,
        CvFormat.tablet => 40,
        CvFormat.tv => 32,
      };

  /// Padding interne des cartes, feuilles, menus.
  static double padInner(CvFormat f) => f.isTv ? 20 : 16;

  /// Titre de rangée → piste.
  static double rowHeadGap(CvFormat f) => f.isTv ? 12 : 8;

  /// Réserve verticale de la piste pour l'échelle de focus (Clip.none).
  static double trackPadY(CvFormat f) => f.isTv ? 16 : 12;

  /// Hauteur d'une ligne de liste (réglages, menus, résultats).
  static double listRowHeight(CvFormat f) => f.isTv ? 48 : 56;

  /// Zone sûre TV (5 % de 960 × 540).
  static const EdgeInsets tvSafe = EdgeInsets.symmetric(horizontal: 48, vertical: 27);

  static EdgeInsets page(CvFormat f) => EdgeInsets.symmetric(horizontal: gutter(f));
}

// ═══════════════════════════════════════════════════════════════════════════
// RAYONS
// ═══════════════════════════════════════════════════════════════════════════

abstract final class CvRadius {
  static const double xs = 4; // badges, extrémités de barres
  static const double sm = 8; // affiches, vignettes 16:9
  static const double smTv = 10; // affiches sur TV
  static const double md = 12; // boutons, champs, menus, toasts
  static const double lg = 16; // panneaux, mini-lecteur, cartes
  static const double xl = 24; // feuilles (haut), modales
  static const double pill = 999; // chips, recherche, boutons ronds

  static double card(CvFormat f) => f.isTv ? smTv : sm;

  static const BorderRadius brXs = BorderRadius.all(Radius.circular(xs));
  static const BorderRadius brSm = BorderRadius.all(Radius.circular(sm));
  static const BorderRadius brMd = BorderRadius.all(Radius.circular(md));
  static const BorderRadius brLg = BorderRadius.all(Radius.circular(lg));
  static const BorderRadius brXl = BorderRadius.all(Radius.circular(xl));
  static const BorderRadius brPill = BorderRadius.all(Radius.circular(pill));
  static const BorderRadius sheetTop = BorderRadius.vertical(top: Radius.circular(xl));
  static BorderRadius brCard(CvFormat f) => BorderRadius.circular(card(f));
}

// ═══════════════════════════════════════════════════════════════════════════
// DIMENSIONS DE COMPOSANTS ET DE GRILLE
// ═══════════════════════════════════════════════════════════════════════════

enum CvButtonSize { sm, md, lg }

abstract final class CvSizes {
  // ── Boutons ──
  static double buttonHeight(CvFormat f, [CvButtonSize s = CvButtonSize.md]) {
    if (f.isTv) {
      return switch (s) {
        CvButtonSize.sm => 36,
        CvButtonSize.md => 42,
        CvButtonSize.lg => 46,
      };
    }
    return switch (s) {
      CvButtonSize.sm => 36,
      CvButtonSize.md => 44,
      CvButtonSize.lg => 52,
    };
  }

  static double buttonPadX(CvFormat f, [CvButtonSize s = CvButtonSize.md]) {
    if (f.isTv) return s == CvButtonSize.sm ? 16 : 20;
    return switch (s) {
      CvButtonSize.sm => 14,
      CvButtonSize.md => 20,
      CvButtonSize.lg => 24,
    };
  }

  static double iconButton(CvFormat f, [CvButtonSize s = CvButtonSize.md]) {
    if (f.isTv) return s == CvButtonSize.lg ? 48 : 40;
    return switch (s) {
      CvButtonSize.sm => 40,
      CvButtonSize.md => 44,
      CvButtonSize.lg => 48,
    };
  }

  static const double playMinWidth = 148;
  static const double playMinWidthDetail = 180;
  static double buttonIcon(CvFormat f) => 20;

  // ── Petits éléments ──
  static double chipHeight(CvFormat f) => f.isTv ? 34 : 36;
  static const double chipPadX = 14;
  static double badgeHeight(CvFormat f) => switch (f) {
        CvFormat.phone => 18,
        CvFormat.tablet => 20,
        CvFormat.tv => 24,
      };
  static const double badgePadX = 6;
  static double watchedDisc(CvFormat f) => f.isTv ? 26 : 22;
  static const double progressHeight = 4;
  static double hitMin(CvFormat f) => f.isTv ? 40 : 48;
  static double searchHeight(CvFormat f) => switch (f) {
        CvFormat.phone => 48,
        CvFormat.tablet => 44,
        CvFormat.tv => 44,
      };
  static const double iconSm = 16;
  static const double iconMd = 20;
  static const double iconLg = 24;
  static const double iconXl = 32;
  static const double avatarSm = 32;
  static const double avatarMd = 40;
  static double personDiameter(CvFormat f) => switch (f) {
        CvFormat.phone => 72,
        CvFormat.tablet => 88,
        CvFormat.tv => 88,
      };
  static double episodeThumbWidth(CvFormat f) => switch (f) {
        CvFormat.phone => 128,
        CvFormat.tablet => 176,
        CvFormat.tv => 176,
      };

  /// Tuile carrée musique (album, playlist, mix) : 140 / 164 (180 si ≥ 1024 dp) / 200.
  static double tileWidth(CvFormat f, {double width = 0}) => switch (f) {
        CvFormat.phone => 140,
        CvFormat.tablet => width >= CvBreakpoints.expanded ? 180 : 164,
        CvFormat.tv => 164,
      };

  // ── Coque ──
  static const double tabBarHeight = 64;
  static const double miniPlayerHeight = 64;
  static double topBarHeight(CvFormat f) => switch (f) {
        CvFormat.phone => 56,
        CvFormat.tablet => 64,
        CvFormat.tv => 0,
      };

  /// Largeur du rail replié (0 = barre d'onglets en bas).
  static double railWidth(CvFormat f) => switch (f) {
        CvFormat.phone => 0,
        CvFormat.tablet => 80,
        CvFormat.tv => 72,
      };

  /// Largeur du rail déplié (TV : quand il a le focus).
  static double railWidthOpen(CvFormat f) => f.isTv ? 260 : 240;

  // ── Cartes et grilles (formule identique au web) ──
  /// Fraction de la carte suivante visible au bord droit.
  static const double peek = 0.3;

  /// Paliers de colonnes (largeur de fenêtre en dp) — identiques au web.
  static const List<double> colSteps = <double>[720, 1024, 1280, 1440, 1760, 2200];

  /// Colonnes pleines visibles dans une rangée (et colonnes d'une grille) :
  /// 3 (< 720), 4, 5 (≥ 1024), 6 (≥ 1280), 7 (≥ 1440), 8 (≥ 1760), 9 (≥ 2200) ; TV : 5.
  /// Affiche obtenue ≈ 97 → 211 dp de 360 à 1759 dp de large.
  static int cols(double width, {bool isTv = false, int densityDelta = 0}) {
    int base = 3;
    if (isTv) {
      base = width >= 1280 ? 7 : 6;
    } else {
      for (final double step in colSteps) {
        if (width >= step) base++;
      }
    }
    final int c = base + densityDelta;
    return c < 2 ? 2 : c;
  }

  /// Écart entre cartes selon la largeur (8 / 12 / 16 TV).
  static double cardGapFor(double width, {bool isTv = false}) {
    if (isTv) return 16;
    return width < CvBreakpoints.medium ? 8 : 12;
  }

  /// Largeur d'une affiche 2:3 dans une rangée :
  /// (visible − cols × écart) / (cols + 0,3), visible = largeur − nav − gouttière.
  /// [navWidth] : largeur qui pousse le contenu (rail : 80 tablette, 72 TV ; 0 téléphone).
  static double posterWidth(double viewportWidth,
      {bool isTv = false, double navWidth = 0, int densityDelta = 0}) {
    final double gutter = CvSpace.gutterFor(viewportWidth, isTv: isTv);
    final double gap = cardGapFor(viewportWidth, isTv: isTv);
    final int c = cols(viewportWidth, isTv: isTv, densityDelta: densityDelta);
    final double visible = viewportWidth - navWidth - gutter;
    return (visible - c * gap) / (c + peek);
  }

  /// Carte paysage 16:9 = 2 affiches + 1 écart (mêmes colonnes que les affiches).
  /// Exception téléphone : min(72 % de la largeur, 280).
  static double landscapeWidth(double viewportWidth,
      {bool isTv = false, double navWidth = 0, int densityDelta = 0}) {
    if (!isTv && viewportWidth < CvBreakpoints.medium) {
      final double w = viewportWidth * 0.72;
      return w < 280 ? w : 280;
    }
    final double p = posterWidth(viewportWidth,
        isTv: isTv, navWidth: navWidth, densityDelta: densityDelta);
    return 2 * p + cardGapFor(viewportWidth, isTv: isTv);
  }

  /// Cellule Top 10 = affiche × 1,5 (chiffre + affiche collée).
  static double top10Width(double posterWidth) => posterWidth * 1.5;

  /// Hauteur du billboard d'accueil / de catalogue.
  static double billboardHeight(Size screen, CvFormat f, {bool reduced = false}) {
    switch (f) {
      case CvFormat.tv:
        return screen.height * (reduced ? 0.36 : 0.58);
      case CvFormat.tablet:
        if (screen.width >= CvBreakpoints.expanded) {
          final double a = screen.width * 0.5625;
          final double b = screen.height * 0.80;
          return a < b ? a : b;
        }
        return screen.height * 0.60;
      case CvFormat.phone:
        final double h = screen.height * 0.70;
        return h < 560 ? h : 560;
    }
  }

  /// Hauteur du héros de fiche.
  static double detailHeroHeight(Size screen, CvFormat f) {
    switch (f) {
      case CvFormat.tv:
        return screen.height;
      case CvFormat.tablet:
        if (screen.width >= CvBreakpoints.expanded) {
          final double a = screen.width * 0.5625;
          final double b = screen.height * 0.72;
          return a < b ? a : b;
        }
        return screen.height * 0.60;
      case CvFormat.phone:
        final double h = screen.height * 0.56;
        return h > 360 ? h : 360;
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// TYPOGRAPHIE
// ═══════════════════════════════════════════════════════════════════════════

/// Inter 4 en instances STATIQUES (pubspec.yaml, DESIGN_SYSTEM §3.4 et §10.3.2) :
///  • famille 'Inter' : 400, 500, 600, 700 ;
///  • famille 'InterDisplay' : 800 (display, headline), 900 (chiffre Top 10).
/// Tant que les TTF ne sont pas dans assets/fonts, Flutter retombe sur Roboto
/// (le rendu reste correct) : aucune requête réseau.
abstract final class CvType {
  static const String family = 'Inter';
  static const String familyDisplay = 'InterDisplay';
  static const List<String> fallback = <String>[
    'Inter',
    'Roboto',
    'Noto Sans',
    'Noto Sans CJK SC',
    'Noto Sans CJK KR',
  ];
  static const List<FontFeature> tabular = <FontFeature>[FontFeature.tabularFigures()];

  static TextStyle _style({
    required double size,
    required FontWeight weight,
    required double height,
    required double trackingEm,
    Color color = CvColors.text1,
    String fontFamily = family,
    List<FontFeature>? features,
  }) {
    return TextStyle(
      fontFamily: fontFamily,
      fontFamilyFallback: fallback,
      fontSize: size,
      fontWeight: weight,
      height: height,
      letterSpacing: trackingEm * size,
      color: color,
      leadingDistribution: TextLeadingDistribution.even,
      fontFeatures: features,
    );
  }

  static double _pick(CvFormat f, double phone, double tablet, double tv) => switch (f) {
        CvFormat.phone => phone,
        CvFormat.tablet => tablet,
        CvFormat.tv => tv,
      };

  /// Titre de héros sans logo. 32 / 40 / 48 · 800 · 1,05 · −0,02 em.
  static TextStyle display(CvFormat f) => _style(
      size: _pick(f, 32, 40, 40),
      weight: FontWeight.w800,
      height: 1.05,
      trackingEm: -0.02,
      fontFamily: familyDisplay);

  /// Titre de fiche, titre de page. 26 / 30 / 36 · 800 · 1,15 · −0,015 em.
  static TextStyle headline(CvFormat f) => _style(
      size: _pick(f, 26, 30, 30),
      weight: FontWeight.w800,
      height: 1.15,
      trackingEm: -0.015,
      fontFamily: familyDisplay);

  /// Titre de rangée. 18 / 20 / 24 · 700 · 1,25 · −0,01 em.
  static TextStyle titleLg(CvFormat f) =>
      _style(size: _pick(f, 18, 20, 20), weight: FontWeight.w700, height: 1.25, trackingEm: -0.01);

  /// Épisode, carte large, feuille. 16 / 16 / 20 · 700 · 1,3.
  static TextStyle title(CvFormat f) =>
      _style(size: _pick(f, 16, 16, 18), weight: FontWeight.w700, height: 1.3, trackingEm: 0);

  /// Synopsis, paragraphes (max 65 caractères). 15 / 15 / 18 · 400 · 1,5.
  static TextStyle body(CvFormat f) =>
      _style(size: _pick(f, 15, 15, 16), weight: FontWeight.w400, height: 1.5, trackingEm: 0);

  /// Méta, lignes de liste. 13 / 13 / 16 · 500 · 1,4.
  static TextStyle bodySm(CvFormat f) =>
      _style(size: _pick(f, 13, 13, 14), weight: FontWeight.w500, height: 1.4, trackingEm: 0);

  /// Boutons, onglets, chips. 14 / 14 / 18 · 700 · 1,2 · +0,01 em.
  static TextStyle label(CvFormat f) =>
      _style(size: _pick(f, 14, 14, 15), weight: FontWeight.w700, height: 1.2, trackingEm: 0.01);

  /// Sous-titre de carte, temps restant. 12 / 12 / 15 · 500 · 1,35.
  static TextStyle caption(CvFormat f) => _style(
      size: _pick(f, 12, 12, 13),
      weight: FontWeight.w500,
      height: 1.35,
      trackingEm: 0,
      color: CvColors.text2);

  /// Kicker éditorial (EN CAPITALES, mise en capitales par le widget). 11 / 11 / 14 · 700.
  static TextStyle overline(CvFormat f) => _style(
      size: _pick(f, 11, 11, 12),
      weight: FontWeight.w700,
      height: 1.3,
      trackingEm: 0.12,
      color: CvColors.text2);

  /// Badge (EN CAPITALES). 11 / 11 / 13 · 700 · +0,04 em. Plancher 11.
  static TextStyle badge(CvFormat f) =>
      _style(size: _pick(f, 11, 11, 13), weight: FontWeight.w700, height: 1.0, trackingEm: 0.04);

  /// Libellé de la barre d'onglets et du rail replié. 11 / 12 / 15 · 600.
  static TextStyle tab(CvFormat f) =>
      _style(size: _pick(f, 11, 12, 13), weight: FontWeight.w600, height: 1.2, trackingEm: 0);

  /// Chiffre du Top 10 (contour dégradé or, jamais en aplat). 96 / 120 / 140 · 900.
  static TextStyle numeral(CvFormat f) => _style(
      size: _pick(f, 96, 120, 116),
      weight: FontWeight.w900,
      height: 0.8,
      trackingEm: -0.04,
      fontFamily: familyDisplay);

  /// Temps du lecteur, durées, compteurs (chiffres tabulaires). 13 / 14 / 20 · 600.
  static TextStyle playerTime(CvFormat f) => _style(
      size: _pick(f, 13, 14, 15),
      weight: FontWeight.w600,
      height: 1.0,
      trackingEm: 0,
      features: tabular);

  /// Correspondance des rôles CinéVault avec le TextTheme Material 3.
  static TextTheme textTheme(CvFormat f) => TextTheme(
        displayLarge: display(f),
        displayMedium: display(f),
        displaySmall: headline(f),
        headlineLarge: headline(f),
        headlineMedium: titleLg(f),
        headlineSmall: titleLg(f),
        titleLarge: titleLg(f),
        titleMedium: title(f),
        titleSmall: label(f),
        bodyLarge: body(f),
        bodyMedium: bodySm(f).copyWith(color: CvColors.text1),
        bodySmall: caption(f),
        labelLarge: label(f),
        labelMedium: tab(f),
        labelSmall: overline(f),
      );
}

// ═══════════════════════════════════════════════════════════════════════════
// MOUVEMENT
// ═══════════════════════════════════════════════════════════════════════════

/// Veille APK : fond profond, lumière de pochette et mouvement lent, sans pulsation.
abstract final class CvAmbient {
  static const slide = Duration(seconds: 18);
  static const drift = Duration(seconds: 32);
  static const dissolve = Duration(milliseconds: 1400);
  static const scrim = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
    colors: [Color(0x50000000), Color(0x20000000), Color(0xED000000)], stops: [0, .4, 1]);
  static const musicVeil = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
    colors: [Color(0xB8000000), Color(0xC9000000), Color(0xF5000000)]);
  static const halo = RadialGradient(center: Alignment(-.65, -.3), radius: 1.2,
    colors: [CvColors.accentSoft, CvColors.bg]);
}

abstract final class CvMotion {
  static const Duration instant = Duration(milliseconds: 80); // appui
  static const Duration fast = Duration(milliseconds: 120); // survol, focus
  static const Duration base = Duration(milliseconds: 180); // états, toasts, contrôles
  static const Duration slow = Duration(milliseconds: 240); // feuilles, modales, pages
  static const Duration hero = Duration(milliseconds: 450); // fondu du billboard
  static const Duration shimmer = Duration(milliseconds: 1200);
  static const Duration billboard = Duration(seconds: 8); // rotation
  static const Duration kenBurns = Duration(seconds: 20); // échelle ≤ 1,04
  static const Duration upNext = Duration(seconds: 10); // décompte Épisode suivant
  static const Duration spinnerDelay = Duration(milliseconds: 600);
  static const Duration playerSpinnerDelay = Duration(milliseconds: 250);
  static const Duration quickActionsDelay = Duration(milliseconds: 600);
  static const Duration railIntent = Duration(milliseconds: 150);
  static const Duration controlsHide = Duration(seconds: 3); // TV / tactile : 4 s
  static const Duration controlsHideTouch = Duration(seconds: 4);
  static const Duration skipHide = Duration(seconds: 8);
  static const Duration stillWatching = Duration(seconds: 10);
  static const Duration focusFollow = Duration(milliseconds: 250); // debounce billboard TV
  static const Duration longPress = Duration(milliseconds: 500);
  static const Duration toast = Duration(seconds: 3);
  static const Duration toastWithAction = Duration(seconds: 5);

  static const Curve standard = Cubic(0.2, 0, 0, 1); // entrées
  static const Curve exit = Cubic(0.3, 0, 1, 1); // sorties
  static const Curve inOut = Cubic(0.4, 0, 0.2, 1); // déplacements, défilement de rangée
  static const Curve sheet = Cubic(0.32, 0.72, 0, 1); // feuilles du bas

  static const double pressScale = 0.97;
  static const double pressScaleIcon = 0.94;
  static const double hoverScaleCard = 1.04;
  static const double focusScaleThumb = 1.04;

  static double focusScaleCard(CvFormat f) => f.isTv ? 1.08 : 1.06;
  static double focusScaleControl(CvFormat f) => f.isTv ? 1.06 : 1.04;

  /// Mouvement réduit : système OU réglage de l'app (injecter
  /// `MediaQuery(disableAnimations: true)` dans MaterialApp.builder).
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// Durée effective : Duration.zero en mouvement réduit.
  static Duration of(BuildContext context, Duration d) => reduced(context) ? Duration.zero : d;

  /// Échelle effective : 1 en mouvement réduit (le focus garde l'anneau).
  static double scaleOf(BuildContext context, double scale) => reduced(context) ? 1.0 : scale;
}

// ═══════════════════════════════════════════════════════════════════════════
// OMBRES ET FOCUS
// ═══════════════════════════════════════════════════════════════════════════

/// Ombres. ⚠️ Flutter peint `boxShadow` dans l'ORDRE de la liste (le 1er est
/// dessous) ; le CSS fait l'inverse (le 1er est dessus).
abstract final class CvShadows {
  static const List<BoxShadow> e0 = <BoxShadow>[];
  static const List<BoxShadow> e1 = <BoxShadow>[
    BoxShadow(color: Color(0x66000000), blurRadius: 2, offset: Offset(0, 1)),
  ];
  static const List<BoxShadow> e2 = <BoxShadow>[
    BoxShadow(color: Color(0x73000000), blurRadius: 24, offset: Offset(0, 8)),
  ];
  static const List<BoxShadow> e3 = <BoxShadow>[
    BoxShadow(color: Color(0x99000000), blurRadius: 64, offset: Offset(0, 24)),
  ];

  /// Écart sombre et anneau blanc (dp), identiques sur tous les formats.
  static const double focusGap = 2;
  static const double focusRingWidth = 3;

  /// Anneau de focus « rapide » posé en ombres sur la boîte de l'élément :
  /// halo cyan (dessous) → anneau blanc (écart + 3) → écart sombre (2).
  /// Pour un anneau aux coins parfaits, préférer la recette en Stack
  /// (DESIGN_SYSTEM §7.3) : boîte d'écart à −2 (rayon r+2) + boîte d'anneau
  /// à −5 (rayon r+5).
  static List<BoxShadow> focusRing({bool glow = true, bool elevated = true}) => <BoxShadow>[
        if (elevated) ...e2,
        if (glow)
          const BoxShadow(
              color: CvColors.focusGlow,
              blurRadius: 24,
              spreadRadius: focusGap + focusRingWidth),
        const BoxShadow(color: CvColors.focusRing, spreadRadius: focusGap + focusRingWidth),
        const BoxShadow(color: CvColors.focusGap, spreadRadius: focusGap),
      ];

  /// Contour d'un badge ou d'un disque posé sur une image : 2 dp sombres à 72 %
  /// (8,2:1 contre une affiche blanche).
  static const List<BoxShadow> onImage = <BoxShadow>[
    BoxShadow(color: CvColors.imageOutline, spreadRadius: 2),
  ];
}

/// Décorations de matériaux (le flou lui-même passe TOUJOURS par GlassBlur de
/// theme.dart, qui respecte PerfMode ; ces décorations en sont le remplissage).
abstract final class CvDecorations {
  /// Verre vivant (à placer DANS GlassBlur(sigma: 16 nav / 20 mini-lecteur / 24 feuille)).
  static BoxDecoration glass({double radius = CvRadius.lg}) => BoxDecoration(
        color: CvColors.glassFill,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: CvColors.stroke2),
      );

  /// Repli du verre (PerfMode, TV, réduction de transparence) : opaque, même bord.
  static BoxDecoration glassFallback({double radius = CvRadius.lg}) => BoxDecoration(
        color: CvColors.surfaceOverlay,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: CvColors.stroke2),
      );

  /// Verre peint : même reflet, 0 flou (boutons de fiche, rail TV, panneaux).
  static BoxDecoration painted({double radius = CvRadius.md}) => BoxDecoration(
        gradient: CvGradients.painted,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: CvColors.stroke1),
      );

  /// Panneau au-dessus d'une vidéo (lecteur) : jamais de flou.
  static BoxDecoration player({double radius = CvRadius.lg}) => BoxDecoration(
        color: CvColors.surfacePlayer,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: CvColors.stroke1),
      );

  /// Surface pleine (listes, cartes de réglages).
  static BoxDecoration solid(
          {Color color = CvColors.surface1, double radius = CvRadius.lg, bool bordered = true}) =>
      BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
        border: bordered ? Border.all(color: CvColors.stroke1) : null,
      );

  /// Boîte de focus « rapide » (voir [CvShadows.focusRing]).
  static BoxDecoration focus({required double radius, bool glow = true}) => BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: CvShadows.focusRing(glow: glow),
      );

  /// Badge plein (NOUVEAU, À SUIVRE, EN DIRECT) ; [onImage] ajoute le contour sombre.
  static BoxDecoration badge(Color background, {bool onImage = true}) => BoxDecoration(
        color: background,
        borderRadius: CvRadius.brXs,
        boxShadow: onImage ? CvShadows.onImage : null,
      );

  /// Badge « doux » avec bordure (HORS LIGNE, INDISPONIBLE, VU texte, TOP n).
  static BoxDecoration badgeSoft(Color background, Color border) => BoxDecoration(
        color: background,
        borderRadius: CvRadius.brXs,
        border: Border.all(color: border),
      );
}

// ═══════════════════════════════════════════════════════════════════════════
// BOUTONS (styles Material ; la norme reste CvFocusable + ces styles)
// ═══════════════════════════════════════════════════════════════════════════

/// Styles de bouton. Le focus « officiel » (écart sombre + anneau blanc +
/// échelle) est dessiné par CvFocusable ; le `side` au focus ci-dessous n'est
/// qu'un REPLI visible pour un bouton Material posé sans CvFocusable.
abstract final class CvButtonStyles {
  static bool _has(Set<WidgetState> s, WidgetState x) => s.contains(x);

  static const BorderSide _focusSide = BorderSide(
      color: CvColors.focusRing,
      width: CvShadows.focusRingWidth,
      strokeAlign: BorderSide.strokeAlignOutside);

  static ButtonStyle _base(CvFormat f, CvButtonSize size, {double? minWidth}) => ButtonStyle(
        minimumSize: WidgetStatePropertyAll<Size>(
            Size(minWidth ?? CvSizes.buttonHeight(f, size), CvSizes.buttonHeight(f, size))),
        padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
            EdgeInsets.symmetric(horizontal: CvSizes.buttonPadX(f, size))),
        shape: const WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(borderRadius: CvRadius.brMd)),
        textStyle: WidgetStatePropertyAll<TextStyle>(CvType.label(f)),
        iconSize: WidgetStatePropertyAll<double>(CvSizes.buttonIcon(f)),
        elevation: const WidgetStatePropertyAll<double>(0),
        shadowColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        surfaceTintColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        animationDuration: CvMotion.fast,
        splashFactory: f.isTv ? NoSplash.splashFactory : InkRipple.splashFactory,
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.padded,
      );

  /// Lecture / Reprendre / Revoir : BLANC, encre sombre (19,7:1).
  static ButtonStyle play(CvFormat f, [CvButtonSize size = CvButtonSize.md]) =>
      _base(f, size, minWidth: CvSizes.playMinWidth).copyWith(
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.disabled)) return CvColors.ctaDisabled;
          if (_has(s, WidgetState.pressed)) return CvColors.ctaPressed;
          if (_has(s, WidgetState.hovered)) return CvColors.ctaHover;
          return CvColors.cta;
        }),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) =>
            _has(s, WidgetState.disabled) ? CvColors.textDisabled : CvColors.ctaInk),
        iconColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) =>
            _has(s, WidgetState.disabled) ? CvColors.textDisabled : CvColors.ctaInk),
        overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        // Repli : un anneau blanc collé à un bouton blanc serait invisible → cyan.
        side: WidgetStateProperty.resolveWith<BorderSide?>((Set<WidgetState> s) =>
            _has(s, WidgetState.focused)
                ? const BorderSide(
                    color: CvColors.accent,
                    width: CvShadows.focusRingWidth,
                    strokeAlign: BorderSide.strokeAlignOutside)
                : null),
      );

  /// Secondaire (Plus d'infos, Depuis le début) : remplissage translucide + bord.
  /// TV : s'INVERSE au focus (fond blanc, encre sombre).
  static ButtonStyle secondary(CvFormat f, [CvButtonSize size = CvButtonSize.md]) =>
      _base(f, size).copyWith(
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.disabled)) return CvColors.fill1;
          if (f.isTv && _has(s, WidgetState.focused)) return CvColors.cta;
          if (_has(s, WidgetState.hovered) || _has(s, WidgetState.pressed)) return CvColors.fill3;
          return CvColors.fill2;
        }),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.disabled)) return CvColors.textDisabled;
          if (f.isTv && _has(s, WidgetState.focused)) return CvColors.ctaInk;
          return CvColors.text1;
        }),
        overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        side: WidgetStateProperty.resolveWith<BorderSide?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.focused)) {
            return f.isTv ? BorderSide.none : _focusSide;
          }
          return const BorderSide(color: CvColors.stroke2);
        }),
      );

  /// Accent (Demander, Enregistrer, Appliquer) : fond cyan, encre sombre.
  static ButtonStyle accent(CvFormat f, [CvButtonSize size = CvButtonSize.md]) =>
      _base(f, size).copyWith(
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.disabled)) return CvColors.fill1;
          if (_has(s, WidgetState.pressed)) return CvColors.accentPressed;
          if (_has(s, WidgetState.hovered)) return CvColors.accentHover;
          return CvColors.accent;
        }),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) =>
            _has(s, WidgetState.disabled) ? CvColors.textDisabled : CvColors.accentInk),
        overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        side: WidgetStateProperty.resolveWith<BorderSide?>(
            (Set<WidgetState> s) => _has(s, WidgetState.focused) ? _focusSide : null),
      );

  /// Fantôme (actions tertiaires, « Annuler » des dialogues).
  static ButtonStyle ghost(CvFormat f, [CvButtonSize size = CvButtonSize.md]) =>
      _base(f, size).copyWith(
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (f.isTv && _has(s, WidgetState.focused)) return CvColors.cta;
          if (_has(s, WidgetState.hovered) || _has(s, WidgetState.pressed)) return CvColors.fill1;
          return Colors.transparent;
        }),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.disabled)) return CvColors.textDisabled;
          if (f.isTv && _has(s, WidgetState.focused)) return CvColors.ctaInk;
          if (_has(s, WidgetState.hovered) || _has(s, WidgetState.focused)) return CvColors.text1;
          return CvColors.text2;
        }),
        overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        side: WidgetStateProperty.resolveWith<BorderSide?>((Set<WidgetState> s) =>
            _has(s, WidgetState.focused) && !f.isTv ? _focusSide : null),
      );

  /// Danger (Supprimer, Se déconnecter) : texte rouge, jamais de blanc sur rouge.
  static ButtonStyle danger(CvFormat f, [CvButtonSize size = CvButtonSize.md]) =>
      _base(f, size).copyWith(
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.hovered) ||
              _has(s, WidgetState.pressed) ||
              _has(s, WidgetState.focused)) {
            return CvColors.dangerSoft;
          }
          return Colors.transparent;
        }),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) =>
            _has(s, WidgetState.disabled) ? CvColors.textDisabled : CvColors.danger),
        overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        side: WidgetStateProperty.resolveWith<BorderSide?>((Set<WidgetState> s) =>
            _has(s, WidgetState.focused) ? _focusSide : const BorderSide(color: CvColors.stroke2)),
      );

  /// Bouton icône ROND en verre peint (actions de fiche : Ma liste, Vu, Partager…).
  static ButtonStyle iconRound(CvFormat f, [CvButtonSize size = CvButtonSize.lg]) => ButtonStyle(
        fixedSize: WidgetStatePropertyAll<Size>(Size.square(CvSizes.iconButton(f, size))),
        minimumSize: WidgetStatePropertyAll<Size>(Size.square(CvSizes.iconButton(f, size))),
        padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(EdgeInsets.zero),
        shape: const WidgetStatePropertyAll<OutlinedBorder>(CircleBorder()),
        iconSize: WidgetStatePropertyAll<double>(f.isTv ? 28 : 22),
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (f.isTv && _has(s, WidgetState.focused)) return CvColors.cta;
          if (_has(s, WidgetState.hovered) || _has(s, WidgetState.pressed)) return CvColors.surface3;
          return CvColors.surface1;
        }),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.disabled)) return CvColors.textDisabled;
          if (f.isTv && _has(s, WidgetState.focused)) return CvColors.ctaInk;
          return CvColors.text1;
        }),
        overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        side: WidgetStateProperty.resolveWith<BorderSide?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.focused)) return f.isTv ? BorderSide.none : _focusSide;
          return const BorderSide(color: CvColors.stroke2);
        }),
        elevation: const WidgetStatePropertyAll<double>(0),
        animationDuration: CvMotion.fast,
        splashFactory: f.isTv ? NoSplash.splashFactory : InkRipple.splashFactory,
      );

  /// Bouton icône NU (barres, lecteur, retour) : sans fond au repos.
  static ButtonStyle iconBare(CvFormat f) => ButtonStyle(
        minimumSize: WidgetStatePropertyAll<Size>(Size.square(f.isTv ? 56 : 44)),
        padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(EdgeInsets.all(8)),
        shape: const WidgetStatePropertyAll<OutlinedBorder>(CircleBorder()),
        iconSize: WidgetStatePropertyAll<double>(f.isTv ? 32 : 24),
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (f.isTv && _has(s, WidgetState.focused)) return CvColors.cta;
          if (_has(s, WidgetState.hovered) || _has(s, WidgetState.pressed)) return CvColors.fill2;
          return Colors.transparent;
        }),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.disabled)) return CvColors.textDisabled;
          if (f.isTv && _has(s, WidgetState.focused)) return CvColors.ctaInk;
          return CvColors.text1;
        }),
        overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        side: WidgetStateProperty.resolveWith<BorderSide?>((Set<WidgetState> s) =>
            _has(s, WidgetState.focused) && !f.isTv ? _focusSide : null),
        animationDuration: CvMotion.fast,
        splashFactory: f.isTv ? NoSplash.splashFactory : InkRipple.splashFactory,
      );

  /// Sélection unique (saisons, périodes, segments) : sélectionné = fond BLANC.
  static ButtonStyle segmented(CvFormat f) => ButtonStyle(
        minimumSize: WidgetStatePropertyAll<Size>(Size(0, CvSizes.chipHeight(f))),
        padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
            EdgeInsets.symmetric(horizontal: CvSizes.chipPadX)),
        shape: const WidgetStatePropertyAll<OutlinedBorder>(StadiumBorder()),
        textStyle: WidgetStatePropertyAll<TextStyle>(CvType.label(f)),
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.selected)) return CvColors.cta;
          if (_has(s, WidgetState.hovered)) return CvColors.surface3;
          return CvColors.surface2;
        }),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
          if (_has(s, WidgetState.disabled)) return CvColors.textDisabled;
          if (_has(s, WidgetState.selected)) return CvColors.ctaInk;
          return CvColors.text2;
        }),
        overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        side: WidgetStateProperty.resolveWith<BorderSide?>((Set<WidgetState> s) =>
            _has(s, WidgetState.focused) ? _focusSide : const BorderSide(color: CvColors.stroke1)),
      );
}

// ═══════════════════════════════════════════════════════════════════════════
// EXTENSION DE THÈME (format courant accessible partout)
// ═══════════════════════════════════════════════════════════════════════════

@immutable
class CvTokens extends ThemeExtension<CvTokens> {
  const CvTokens({required this.format});

  final CvFormat format;

  /// `CvTokens.of(context).format` — téléphone par défaut si le thème n'est pas cvTheme().
  static CvTokens of(BuildContext context) =>
      Theme.of(context).extension<CvTokens>() ?? const CvTokens(format: CvFormat.phone);

  bool get isTv => format.isTv;
  double get gutter => CvSpace.gutter(format);
  double get cardGap => CvSpace.cardGap(format);
  double get rowGap => CvSpace.rowGap(format);
  double get cardRadius => CvRadius.card(format);
  double get focusScaleCard => CvMotion.focusScaleCard(format);
  double get focusScaleControl => CvMotion.focusScaleControl(format);

  @override
  CvTokens copyWith({CvFormat? format}) => CvTokens(format: format ?? this.format);

  @override
  CvTokens lerp(ThemeExtension<CvTokens>? other, double t) {
    if (other is! CvTokens) return this;
    return t < 0.5 ? this : other;
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// TRANSITION DE PAGE : fondu + léger glissement (pas de zoom plein écran)
// ═══════════════════════════════════════════════════════════════════════════

/// Téléphone / tablette 240 ms et 12 dp, TV 180 ms et 8 dp. Mouvement réduit pris en charge.
class CvPageTransitionsBuilder extends PageTransitionsBuilder {
  const CvPageTransitionsBuilder({this.offsetY = 12, this.duration = CvMotion.slow});

  final double offsetY;
  final Duration duration;

  @override
  Duration get transitionDuration => duration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
    final Animation<double> t = animation.drive(CurveTween(curve: CvMotion.standard));
    return FadeTransition(
      opacity: t,
      child: AnimatedBuilder(
        animation: t,
        child: child,
        builder: (BuildContext context, Widget? c) =>
            Transform.translate(offset: Offset(0, offsetY * (1 - t.value)), child: c),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// THÈME COMPLET
// ═══════════════════════════════════════════════════════════════════════════

/// Palette Material 3 complète : aucun ton violet par défaut, surfaces forcées
/// sur la rampe neutre, teinte d'élévation neutralisée.
const ColorScheme cvColorScheme = ColorScheme(
  brightness: Brightness.dark,
  primary: CvColors.accent,
  onPrimary: CvColors.accentInk,
  primaryContainer: CvColors.accentSoft,
  onPrimaryContainer: CvColors.text1,
  secondary: CvColors.accentHover,
  onSecondary: CvColors.accentInk,
  secondaryContainer: CvColors.accentSoft,
  onSecondaryContainer: CvColors.text1,
  tertiary: CvColors.gold,
  onTertiary: CvColors.goldInk,
  tertiaryContainer: CvColors.goldSoft,
  onTertiaryContainer: CvColors.goldHi,
  error: CvColors.danger,
  onError: CvColors.dangerInk,
  errorContainer: CvColors.dangerSoft,
  onErrorContainer: CvColors.danger,
  surface: CvColors.bg,
  onSurface: CvColors.text1,
  surfaceDim: CvColors.bg,
  surfaceBright: CvColors.surface3,
  surfaceContainerLowest: CvColors.bg,
  surfaceContainerLow: CvColors.surface1,
  surfaceContainer: CvColors.surface1,
  surfaceContainerHigh: CvColors.surface2,
  surfaceContainerHighest: CvColors.surface3,
  onSurfaceVariant: CvColors.text2,
  outline: CvColors.stroke3,
  outlineVariant: CvColors.stroke1,
  shadow: Color(0xFF000000),
  scrim: Color(0xFF000000),
  inverseSurface: CvColors.text1,
  onInverseSurface: CvColors.bg,
  inversePrimary: CvColors.accentPressed,
  surfaceTint: Color(0x00000000),
);

/// ThemeData sombre complet de CinéVault pour un [format].
///
/// Branchement (DESIGN_SYSTEM §10.3.2) : dans `MaterialApp.builder`, envelopper
/// l'enfant d'un `Theme(data: cvTheme(format: …))` calculé depuis la largeur et
/// DeviceProfile.isTv, et d'un `MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3)`.
ThemeData cvTheme({CvFormat format = CvFormat.phone}) {
  final CvFormat f = format;
  final TextTheme text = CvType.textTheme(f);
  final bool tv = f.isTv;

  const MenuStyle menuStyle = MenuStyle(
    backgroundColor: WidgetStatePropertyAll<Color>(CvColors.surface2),
    surfaceTintColor: WidgetStatePropertyAll<Color>(Colors.transparent),
    shadowColor: WidgetStatePropertyAll<Color>(Color(0xFF000000)),
    elevation: WidgetStatePropertyAll<double>(6),
    padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(EdgeInsets.symmetric(vertical: 6)),
    shape: WidgetStatePropertyAll<OutlinedBorder>(RoundedRectangleBorder(
      borderRadius: CvRadius.brMd,
      side: BorderSide(color: CvColors.stroke2),
    )),
  );

  final PageTransitionsBuilder transitions = tv
      ? const CvPageTransitionsBuilder(offsetY: 8, duration: CvMotion.base)
      : const CvPageTransitionsBuilder();

  return ThemeData(
    useMaterial3: true,
    colorScheme: cvColorScheme,
    brightness: Brightness.dark,
    scaffoldBackgroundColor: CvColors.bg,
    canvasColor: CvColors.bg,
    cardColor: CvColors.surface1,
    dividerColor: CvColors.stroke1,
    disabledColor: CvColors.textDisabled,
    hintColor: CvColors.text3,
    unselectedWidgetColor: CvColors.text3,
    shadowColor: const Color(0xFF000000),
    primaryColor: CvColors.accent,
    // Focus dessiné par CvFocusable (anneau) : pas de voile Material en plus.
    focusColor: Colors.transparent,
    hoverColor: CvColors.fill1,
    highlightColor: Colors.transparent,
    splashColor: const Color(0x1AFFFFFF),
    splashFactory: tv ? NoSplash.splashFactory : InkRipple.splashFactory,
    visualDensity: VisualDensity.standard,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    fontFamily: CvType.family,
    fontFamilyFallback: CvType.fallback,
    textTheme: text,
    primaryTextTheme: text,
    iconTheme: const IconThemeData(color: CvColors.text1, size: 24),
    primaryIconTheme: const IconThemeData(color: CvColors.text1, size: 24),
    pageTransitionsTheme: PageTransitionsTheme(builders: <TargetPlatform, PageTransitionsBuilder>{
      for (final TargetPlatform p in TargetPlatform.values) p: transitions,
    }),
    appBarTheme: AppBarThemeData(
      backgroundColor: WidgetStateColor.resolveWith((Set<WidgetState> s) =>
          s.contains(WidgetState.scrolledUnder) ? CvColors.surfaceOverlay : CvColors.bg),
      foregroundColor: CvColors.text1,
      elevation: 0,
      scrolledUnderElevation: 0,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      toolbarHeight: tv ? 64 : 56,
      titleTextStyle: CvType.titleLg(f),
      iconTheme: IconThemeData(color: CvColors.text1, size: tv ? 28 : 24),
      actionsIconTheme: IconThemeData(color: CvColors.text1, size: tv ? 28 : 24),
    ),
    filledButtonTheme: FilledButtonThemeData(style: CvButtonStyles.play(f)),
    elevatedButtonTheme: ElevatedButtonThemeData(style: CvButtonStyles.accent(f)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: CvButtonStyles.secondary(f)),
    textButtonTheme: TextButtonThemeData(style: CvButtonStyles.ghost(f)),
    iconButtonTheme: IconButtonThemeData(style: CvButtonStyles.iconBare(f)),
    segmentedButtonTheme: SegmentedButtonThemeData(style: CvButtonStyles.segmented(f)),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: CvColors.accent,
      foregroundColor: CvColors.accentInk,
      elevation: 0,
      focusElevation: 0,
      hoverElevation: 0,
      highlightElevation: 0,
      shape: RoundedRectangleBorder(borderRadius: CvRadius.brLg),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: CvColors.surface2,
      selectedColor: CvSelected.fill(f),
      disabledColor: CvColors.fill1,
      checkmarkColor: CvSelected.ink(f),
      showCheckmark: true,
      elevation: 0,
      pressElevation: 0,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      labelStyle: CvType.label(f).copyWith(
          color: WidgetStateColor.resolveWith((Set<WidgetState> s) =>
              s.contains(WidgetState.selected) ? CvSelected.ink(f, CvColors.text1) : CvColors.text1)),
      secondaryLabelStyle: CvType.label(f).copyWith(color: CvSelected.ink(f, CvColors.text1)),
      padding: EdgeInsets.symmetric(horizontal: tv ? 16 : 10, vertical: tv ? 10 : 6),
      shape: const StadiumBorder(),
      side: WidgetStateBorderSide.resolveWith((Set<WidgetState> s) {
        if (s.contains(WidgetState.focused)) {
          return const BorderSide(
              color: CvColors.focusRing,
              width: CvShadows.focusRingWidth,
              strokeAlign: BorderSide.strokeAlignOutside);
        }
        if (s.contains(WidgetState.selected)) {
          return BorderSide(color: CvSelected.fill(f, const Color(0x8CFFC583))); // TV : accent 55 %
        }
        return const BorderSide(color: CvColors.stroke1);
      }),
      iconTheme: IconThemeData(color: CvColors.text2, size: tv ? 20 : 16),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: CvSizes.tabBarHeight,
      backgroundColor: Colors.transparent, // la barre (verre) est peinte par CvTabBar
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      indicatorColor: CvSelected.fill(f),
      indicatorShape: const StadiumBorder(),
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      labelTextStyle: WidgetStateProperty.resolveWith<TextStyle?>((Set<WidgetState> s) =>
          CvType.tab(f).copyWith(
              color: s.contains(WidgetState.selected) ? CvColors.text1 : CvColors.text2)),
      iconTheme: WidgetStateProperty.resolveWith<IconThemeData?>((Set<WidgetState> s) =>
          IconThemeData(
              size: 24,
              color: s.contains(WidgetState.selected) ? CvSelected.ink(f) : CvColors.text2)),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: CvColors.surface1,
      elevation: 0,
      minWidth: tv ? 72 : 80,
      minExtendedWidth: CvSizes.railWidthOpen(f),
      groupAlignment: -1,
      labelType: tv ? NavigationRailLabelType.none : NavigationRailLabelType.all,
      useIndicator: true,
      indicatorColor: CvSelected.fill(f),
      indicatorShape: const StadiumBorder(),
      selectedIconTheme: IconThemeData(color: CvSelected.ink(f), size: tv ? 28 : 24),
      unselectedIconTheme: IconThemeData(color: CvColors.text2, size: tv ? 28 : 24),
      selectedLabelTextStyle: CvType.tab(f).copyWith(color: CvColors.text1),
      unselectedLabelTextStyle: CvType.tab(f).copyWith(color: CvColors.text2),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: CvColors.text1,
      unselectedLabelColor: CvColors.text2,
      indicatorColor: CvColors.accent,
      indicatorSize: TabBarIndicatorSize.label,
      dividerColor: CvColors.stroke1,
      dividerHeight: 1,
      labelStyle: CvType.label(f),
      unselectedLabelStyle: CvType.label(f),
      overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: CvColors.surface2,
      modalBackgroundColor: CvColors.surface2,
      surfaceTintColor: Colors.transparent,
      shadowColor: Color(0xFF000000),
      elevation: 0,
      modalElevation: 0,
      modalBarrierColor: CvColors.veil,
      shape: RoundedRectangleBorder(borderRadius: CvRadius.sheetTop),
      clipBehavior: Clip.antiAlias,
      showDragHandle: true,
      dragHandleColor: Color(0x4DFFFFFF),
      dragHandleSize: Size(36, 4),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: CvColors.surface1,
      surfaceTintColor: Colors.transparent,
      shadowColor: const Color(0xFF000000),
      elevation: 0,
      barrierColor: CvColors.veil,
      shape: const RoundedRectangleBorder(
        borderRadius: CvRadius.brXl,
        side: BorderSide(color: CvColors.stroke2),
      ),
      titleTextStyle: CvType.titleLg(f),
      contentTextStyle: CvType.body(f).copyWith(color: CvColors.text2),
      insetPadding: const EdgeInsets.all(24),
      actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      clipBehavior: Clip.antiAlias,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: CvColors.surface2,
      contentTextStyle: CvType.bodySm(f).copyWith(color: CvColors.text1, fontWeight: FontWeight.w600),
      actionTextColor: CvColors.accent,
      disabledActionTextColor: CvColors.textDisabled,
      closeIconColor: CvColors.text2,
      elevation: 0,
      shape: const RoundedRectangleBorder(
        borderRadius: CvRadius.brMd,
        side: BorderSide(color: CvColors.stroke2),
      ),
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: CvColors.surface2,
        borderRadius: CvRadius.brSm,
        border: Border.all(color: CvColors.stroke2),
      ),
      textStyle: CvType.caption(f).copyWith(color: CvColors.text1),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      waitDuration: const Duration(milliseconds: 500),
      preferBelow: true,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: CvColors.surface2,
      surfaceTintColor: Colors.transparent,
      shadowColor: const Color(0xFF000000),
      elevation: 6,
      shape: const RoundedRectangleBorder(
        borderRadius: CvRadius.brMd,
        side: BorderSide(color: CvColors.stroke2),
      ),
      textStyle: CvType.bodySm(f).copyWith(color: CvColors.text1, fontWeight: FontWeight.w600),
      menuPadding: const EdgeInsets.symmetric(vertical: 6),
    ),
    menuTheme: const MenuThemeData(style: menuStyle),
    dropdownMenuTheme: DropdownMenuThemeData(textStyle: CvType.body(f), menuStyle: menuStyle),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: CvColors.surface2,
      hoverColor: CvColors.surface3,
      focusColor: Colors.transparent,
      isDense: false,
      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: tv ? 18 : 14),
      hintStyle: CvType.body(f).copyWith(color: CvColors.text3),
      labelStyle: CvType.bodySm(f).copyWith(color: CvColors.text2),
      floatingLabelStyle: CvType.bodySm(f).copyWith(color: CvColors.accent),
      helperStyle: CvType.caption(f).copyWith(color: CvColors.text3),
      errorStyle: CvType.caption(f).copyWith(color: CvColors.danger),
      prefixIconColor: CvColors.text3,
      suffixIconColor: CvColors.text3,
      border: const OutlineInputBorder(
          borderRadius: CvRadius.brMd, borderSide: BorderSide(color: CvColors.stroke2)),
      enabledBorder: const OutlineInputBorder(
          borderRadius: CvRadius.brMd, borderSide: BorderSide(color: CvColors.stroke2)),
      disabledBorder: const OutlineInputBorder(
          borderRadius: CvRadius.brMd, borderSide: BorderSide(color: CvColors.stroke1)),
      focusedBorder: const OutlineInputBorder(
          borderRadius: CvRadius.brMd, borderSide: BorderSide(color: CvColors.accent, width: 2)),
      errorBorder: const OutlineInputBorder(
          borderRadius: CvRadius.brMd, borderSide: BorderSide(color: CvColors.danger)),
      focusedErrorBorder: const OutlineInputBorder(
          borderRadius: CvRadius.brMd, borderSide: BorderSide(color: CvColors.danger, width: 2)),
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: CvColors.accent,
      selectionColor: Color(0x59FFC583),
      selectionHandleColor: CvColors.accent,
    ),
    cardTheme: const CardThemeData(
      color: CvColors.surface1,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: CvRadius.brLg,
        side: BorderSide(color: CvColors.stroke1),
      ),
    ),
    listTileTheme: ListTileThemeData(
      tileColor: Colors.transparent,
      selectedTileColor: CvSelected.fill(f),
      iconColor: CvColors.text2,
      textColor: CvColors.text1,
      selectedColor: CvSelected.ink(f),
      titleTextStyle: CvType.body(f).copyWith(fontWeight: FontWeight.w600),
      subtitleTextStyle: CvType.caption(f).copyWith(color: CvColors.text3),
      leadingAndTrailingTextStyle: CvType.caption(f),
      contentPadding: EdgeInsets.symmetric(horizontal: tv ? 24 : 16),
      minTileHeight: CvSpace.listRowHeight(f),
      minVerticalPadding: 8,
      horizontalTitleGap: 16,
      shape: const RoundedRectangleBorder(borderRadius: CvRadius.brMd),
    ),
    dividerTheme: const DividerThemeData(color: CvColors.stroke1, thickness: 1, space: 1),
    sliderTheme: const SliderThemeData(
      trackHeight: 4,
      activeTrackColor: CvColors.accent,
      inactiveTrackColor: CvColors.progressTrack,
      secondaryActiveTrackColor: CvColors.progressBuffer,
      disabledActiveTrackColor: CvColors.textDisabled,
      disabledInactiveTrackColor: CvColors.fill1,
      thumbColor: CvColors.focusRing,
      disabledThumbColor: CvColors.textDisabled,
      overlayColor: Color(0x29FFC583),
      activeTickMarkColor: Colors.transparent,
      inactiveTickMarkColor: Colors.transparent,
      valueIndicatorColor: CvColors.surface2,
      trackShape: RoundedRectSliderTrackShape(),
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 7, elevation: 0, pressedElevation: 0),
      overlayShape: RoundSliderOverlayShape(overlayRadius: 16),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
        if (s.contains(WidgetState.disabled)) return CvColors.textDisabled;
        return s.contains(WidgetState.selected) ? CvColors.text1 : CvColors.text3;
      }),
      trackColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
        if (s.contains(WidgetState.disabled)) return CvColors.fill1;
        return s.contains(WidgetState.selected) ? CvColors.accent : CvColors.surface3;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) {
        if (s.contains(WidgetState.focused)) return CvColors.focusRing;
        return s.contains(WidgetState.selected) ? Colors.transparent : CvColors.stroke3;
      }),
      overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) =>
          s.contains(WidgetState.selected) ? CvColors.accent : Colors.transparent),
      checkColor: const WidgetStatePropertyAll<Color>(CvColors.accentInk),
      side: const BorderSide(color: CvColors.text3, width: 2),
      shape: const RoundedRectangleBorder(borderRadius: CvRadius.brXs),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> s) =>
          s.contains(WidgetState.selected) ? CvColors.accent : CvColors.text3),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: CvColors.accent,
      linearTrackColor: CvColors.progressTrack,
      circularTrackColor: Colors.transparent,
      linearMinHeight: 4,
    ),
    badgeTheme: BadgeThemeData(
      backgroundColor: CvColors.accent,
      textColor: CvColors.accentInk,
      smallSize: 8,
      largeSize: 18,
      textStyle: CvType.badge(f),
      padding: const EdgeInsets.symmetric(horizontal: 5),
    ),
    scrollbarTheme: const ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll<Color>(CvColors.stroke3),
      thickness: WidgetStatePropertyAll<double>(6),
      radius: Radius.circular(3),
    ),
    extensions: <ThemeExtension<dynamic>>[CvTokens(format: f)],
  );
}
