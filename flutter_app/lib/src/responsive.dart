import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum FormFactor { phone, tablet, tv }

/// PROFIL D'APPAREIL — lu UNE fois au démarrage (main → `await DeviceProfile.load()`),
/// puis consultable partout de façon synchrone.
///
/// Pourquoi : une vraie Android TV 1080p en xhdpi (Shield, Chromecast Google TV, Mi Box…)
/// fait 960×540 dp. L'ancienne règle « TV si largeur ≥ 1100 dp » la prenait pour une
/// TABLETTE → aucun réglage 10-foot ne s'appliquait. On demande donc au système Android
/// (canal `cinevault/device`, MainActivity.kt) : mode d'UI « télévision » OU fonction
/// leanback. Repli si le canal ne répond pas (vieux build natif, test, desktop) :
/// l'ancienne règle en dp, pour ne jamais régresser.
class DeviceProfile {
  DeviceProfile._();
  static const MethodChannel _ch = MethodChannel('cinevault/device');

  static bool _loaded = false; // le système a répondu
  static bool _tv = false;     // UI_MODE_TYPE_TELEVISION || FEATURE_LEANBACK
  static bool _touch = true;   // FEATURE_TOUCHSCREEN (absent sur TV / box)
  static bool _lowRam = false; // ActivityManager.isLowRamDevice()
  static Future<void>? _pending; // chargement en cours (appels simultanés fusionnés)
  static final ValueNotifier<int> changes = ValueNotifier(0);

  /// true si le système a répondu (sinon on est en repli « largeur en dp »).
  static bool get loaded => _loaded;

  /// Appareil « faible mémoire » selon Android (ActivityManager.isLowRamDevice :
  /// box TV d'entrée de gamme, téléphones Go…). Sert au Mode performance par défaut
  /// (theme.dart, PerfMode). false tant que le natif ne fournit pas la clé `lowRam`
  /// dans la carte `profile` du canal `cinevault/device`.
  static bool get lowRam => _lowRam;

  /// Écran tactile présent (false sur TV / box Android) — utile pour masquer les
  /// affordances purement tactiles (glisser, appui long…) au profit du D-pad.
  static bool get hasTouch => _touch;

  /// L'appareil est-il une TV ? Source de vérité unique de l'app (Responsive.isTv,
  /// AppState.deviceKind, rail, focus initial…). Voir [isTvFor] pour le repli.
  static bool get isTv => _tv;

  /// Charge le profil (≈ quelques ms). Jamais bloquant plus de 800 ms, jamais d'exception.
  /// Appels SIMULTANÉS fusionnés (main + PerfMode.load) : un seul aller-retour natif ;
  /// un appel ultérieur retente si le système n'avait pas répondu.
  static Future<void> load() {
    if (_loaded) return Future<void>.value();
    final work = _pending ??= _load().whenComplete(() => _pending = null);
    // Le lancement n'attend pas le réveil des plugins natifs d'une box lente.
    // Une réponse tardive reste utile et corrige ensuite tout le thème.
    return work.timeout(const Duration(milliseconds: 800), onTimeout: () {});
  }

  static Future<void> _load() async {
    for (var attempt = 0; attempt < 6 && !_loaded; attempt++) {
      try {
        final reply = _ch.invokeMapMethod<String, dynamic>('profile');
        // Ne jamais jeter une réponse juste parce que l'écran a déjà démarré.
        unawaited(reply.then((m) { if (m != null) _accept(m); }).catchError((Object _) {}));
        await reply.timeout(const Duration(seconds: 5));
        if (_loaded) return;
      } catch (_) {
        // Canal pas encore enregistré : nouvelle tentative bornée en arrière-plan.
      }
      if (attempt < 5 && !_loaded) {
        await Future<void>.delayed(Duration(seconds: const [1, 2, 4, 8, 8][attempt]));
      }
    }
  }

  static void _accept(Map<String, dynamic> m) {
    final tv = m['isTv'] == true;
    final touch = m['touchscreen'] != false;
    final lowRam = m['lowRam'] == true;
    final changed = !_loaded || _tv != tv || _touch != touch || _lowRam != lowRam;
    _tv = tv; _touch = touch; _lowRam = lowRam; _loaded = true;
    // TV : repère de focus TOUJOURS visible. Par défaut, sur Android, Flutter démarre en
    // mode « tactile » (focus invisible) jusqu'à la 1re touche : le focus initial posé
    // sur l'écran d'accueil serait invisible, et le 1er appui du D-pad « perdu ».
    if (_tv) {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    }
    if (changed) changes.value++;
  }

  /// TV pour une fenêtre de `width`×`height` dp logiques :
  ///  1. le système dit TV → TV, quelle que soit la largeur (cas nominal) ;
  ///  2. le système a répondu, pas de tactile, grand écran paysage → TV (box
  ///     « exotique » qui ne déclare ni leanback ni le mode TV) ;
  ///  3. le système n'a PAS répondu → ancienne règle (≥ 1100 dp).
  static bool isTvFor(double width, double height) {
    if (_tv) return true;
    if (_loaded) {
      final shortest = height > 0 ? (width < height ? width : height) : width;
      return !_touch && width >= 900 && shortest >= 500;
    }
    return width >= 1100;
  }

  /// Type d'appareil pour le hub (« Envoyer sur… ») : 'tv' | 'tablet' | 'phone'.
  /// Utilisable HORS de l'arbre de widgets (lit la 1re vue de la plateforme).
  /// La tablette se juge sur le PLUS PETIT côté (≥ 600 dp), pour ne pas changer de
  /// nature en tournant l'écran.
  static String get deviceKind {
    try {
      final views = ui.PlatformDispatcher.instance.views;
      if (views.isNotEmpty) {
        final v = views.first;
        final w = v.physicalSize.width / v.devicePixelRatio;
        final h = v.physicalSize.height / v.devicePixelRatio;
        if (isTvFor(w, h)) return 'tv';
        if ((w < h ? w : h) >= 600) return 'tablet';
        return 'phone';
      }
    } catch (_) {}
    return _tv ? 'tv' : 'phone';
  }
}

/// POLITIQUE DES BARRES SYSTÈME — une seule définition pour toute l'app.
///  • App (hors lecteur) : EDGE-TO-EDGE, barre de statut ET barre de navigation
///    VISIBLES (transparentes, icônes claires). Les boutons Retour/Accueil restent
///    accessibles en navigation 3 boutons ; la nav flottante se cale au-dessus via
///    `viewPadding.bottom` (SafeArea). Conforme au edge-to-edge imposé par Android 15.
///  • Lecteur plein écran : IMMERSIF (immersiveSticky) — à restaurer en sortant par
///    [SystemUiPolicy.app].
class SystemUiPolicy {
  SystemUiPolicy._();

  static const SystemUiOverlayStyle overlayStyle = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light, // icônes claires (Android)
    statusBarBrightness: Brightness.dark,      // idem (iOS)
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: Brightness.light,
    systemNavigationBarContrastEnforced: false, // pas de voile gris imposé derrière les boutons
    systemStatusBarContrastEnforced: false,
  );

  /// Mode normal de l'app (à appeler au démarrage et en QUITTANT le lecteur).
  static Future<void> app() async {
    SystemChrome.setSystemUIOverlayStyle(overlayStyle);
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {}
  }

  /// Lecteur plein écran : barres masquées, un glissement les fait réapparaître un instant.
  static Future<void> immersive() async {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } catch (_) {}
  }
}

class Responsive {
  final double width;
  final double height;
  Responsive(this.width, [this.height = 0]);

  factory Responsive.of(BuildContext context) {
    final s = MediaQuery.sizeOf(context);
    return Responsive(s.width, s.height);
  }

  /// Raccourci : format de l'écran courant.
  static FormFactor factorOf(BuildContext context) => Responsive.of(context).factor;

  /// TV = décision du SYSTÈME (voir [DeviceProfile]) et non plus la seule largeur :
  /// une TV 1080p xhdpi (960 dp) est bien une TV. Tablette/téléphone restent jugés
  /// en dp (≥ 600 = tablette).
  FormFactor get factor {
    if (DeviceProfile.isTvFor(width, height)) return FormFactor.tv;
    if (width >= 600) return FormFactor.tablet;
    return FormFactor.phone;
  }

  bool get isPhone => factor == FormFactor.phone;
  bool get isTablet => factor == FormFactor.tablet;
  bool get isTv => factor == FormFactor.tv;
  bool get isLandscape => height > 0 && width > height;

  /// Largeur d'une affiche dans les rangées horizontales.
  double get posterWidth {
    switch (factor) {
      case FormFactor.tv:
        return 170;
      case FormFactor.tablet:
        return 150;
      case FormFactor.phone:
        return 124;
    }
  }

  /// Marge latérale des écrans.
  double get pagePadding {
    switch (factor) {
      case FormFactor.tv:
        return 48;
      case FormFactor.tablet:
        return 28;
      case FormFactor.phone:
        return 16;
    }
  }

  /// Facteur d'agrandissement des tuiles/cartes (rangées horizontales musique, etc.).
  /// Évite les cartes minuscules d'un simple « téléphone étiré » sur tablette/TV.
  double get tileScale {
    switch (factor) {
      case FormFactor.tv:
        return 1.34;
      case FormFactor.tablet:
        return 1.16;
      case FormFactor.phone:
        return 1.0;
    }
  }

  /// Largeur MAX de lecture confortable pour les vues « liste/détail » (tracklist,
  /// résultats…). Sur téléphone = illimité (plein cadre) ; sur tablette/TV on borne
  /// pour ne pas étirer les lignes sur toute la dalle.
  double get readableWidth {
    switch (factor) {
      case FormFactor.tv:
        return 1100;
      case FormFactor.tablet:
        return 820;
      case FormFactor.phone:
        return double.infinity;
    }
  }

  /// Délégué de grille responsive façon Films/Séries : la largeur cible d'une tuile
  /// grandit avec l'écran → mêmes colonnes qu'avant sur téléphone, davantage sur
  /// tablette/TV (fini les tuiles géantes des grilles figées à 2/3 colonnes).
  SliverGridDelegate grid(double baseTile,
          {double ratio = 1, double gap = 12, double runGap = 14, double? mainExtent}) =>
      SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: baseTile * tileScale,
        crossAxisSpacing: gap,
        mainAxisSpacing: runGap,
        childAspectRatio: ratio,
        mainAxisExtent: mainExtent,
      );

  double get heroHeight {
    final base = switch (factor) {
      FormFactor.tv => 600.0,
      FormFactor.tablet => 520.0,
      FormFactor.phone => 460.0,
    };
    // En PAYSAGE (tablette / grand écran), un héro fixe dépasse la hauteur visible
    // et cache les boutons « Lire / Détails ». On le borne à ~86% de la hauteur
    // pour qu'il reste entièrement visible + un aperçu de la rangée suivante.
    // TV (960×540 dp sur une box 1080p xhdpi) : héro borné à ~62 % de la hauteur, façon
    // Netflix/Google TV → la 1re rangée reste visible sous le héro, à 3 m de distance.
    if (isTv && height > 0) {
      final cap = height * 0.62;
      return base < cap ? base : cap;
    }
    if (isLandscape && height > 0) {
      final cap = height * 0.86;
      return base < cap ? base : cap;
    }
    return base;
  }
}
