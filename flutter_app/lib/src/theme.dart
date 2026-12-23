import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design/cv_tokens.dart';
import 'responsive.dart' show DeviceProfile;

// Design system v3 : les jetons (CvColors, CvSpace, CvType, CvMotion…) et cvTheme()
// sont ré-exportés ici → tout écran qui importe déjà theme.dart y a accès sans
// nouvel import. (Police : Inter EMBARQUÉE via pubspec « fonts: », plus aucun
// téléchargement de police au démarrage — repli Roboto tant que les TTF manquent.)
export 'design/cv_tokens.dart';

/// Version de l'app — affichée dans Paramètres pour vérifier la mise à jour.
const String kAppVersion = String.fromEnvironment('CV_APP_VERSION', defaultValue: '2.47.6');

/// Largeur de décodage bitmap (memCacheWidth) pour une image affichée à `logicalW` px LOGIQUES :
/// = logicalW × densité de l'écran. Une affiche de 150 px logiques sur un écran dpr 3 occupe
/// 450 px physiques → décoder à 384 (ancien plafond fixe) l'UPSCALAIT = pixelisation. Cette
/// formule donne une image NETTE tout en bornant la mémoire. À utiliser partout pour memCacheWidth.
int decodeCap(BuildContext context, double logicalW, {int maxCap = 1200}) =>
    (logicalW * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(48, maxCap);

/// MODE PERFORMANCE (réglable dans Paramètres) : quand ON, tous les flous « verre »
/// (via [GlassBlur]) sont désactivés → beaucoup moins de charge GPU sur les appareils
/// faibles. OFF = look glassmorphism complet, RENDU STRICTEMENT IDENTIQUE.
///
/// Valeur PAR DÉFAUT (tant que l'utilisateur n'a jamais touché l'interrupteur) :
/// ON sur TV / box et sur les appareils « faible mémoire » (ActivityManager.
/// isLowRamDevice), OFF ailleurs — budget « 0 flou sur TV » du design system (§9.3).
/// Un choix manuel dans Paramètres est enregistré et prime toujours.
class PerfMode {
  static final ValueNotifier<bool> on = ValueNotifier<bool>(false);
  static bool _explicit = false, _profileListenerAttached = false;

  /// Défaut selon l'appareil (voir plus haut).
  static bool get deviceDefault => DeviceProfile.isTv || DeviceProfile.lowRam;

  static Future<void> load() async {
    if (!_profileListenerAttached) {
      _profileListenerAttached = true;
      DeviceProfile.changes.addListener(() {
        if (!_explicit) on.value = deviceDefault;
      });
    }
    // Le profil d'appareil DOIT être connu avant de choisir le défaut. load() est
    // idempotent et fusionne les appels simultanés (main les lance en parallèle).
    await DeviceProfile.load();
    try {
      final p = await SharedPreferences.getInstance();
      _explicit = p.containsKey('perf_mode');
      on.value = p.getBool('perf_mode') ?? deviceDefault;
    } catch (_) {
      on.value = deviceDefault;
    }
  }
  static Future<void> set(bool v) async {
    _explicit = true;
    on.value = v;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool('perf_mode', v);
    } catch (_) {}
  }
}

/// Flou « verre » drop-in pour BackdropFilter(filter: ImageFilter.blur(sigmaX: s,
/// sigmaY: s), child: …). En Mode Performance il ne rend QUE l'enfant (aucun flou,
/// aucun saveLayer) ; sinon il est identique à un BackdropFilter classique.
class GlassBlur extends StatelessWidget {
  final double sigma;
  final Widget child;
  const GlassBlur({super.key, required this.sigma, required this.child});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: PerfMode.on,
        builder: (_, perf, __) => perf
            ? child
            : BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma), child: child),
      );
}

/// Palette CinéVault — ALIAS de compatibilité vers les jetons du design system v3
/// (design/cv_tokens.dart). Volontairement SANS @Deprecated : les ~50 écrans compilent
/// sans changement et sans centaines d'avertissements ; le compteur CI « CV. » ne doit
/// que baisser (DESIGN_SYSTEM §9.4). Code neuf : CvColors directement.
class CV {
  static const bg = CvColors.bg;            // était 0xFF05070A
  static const bg2 = CvColors.surface1;     // était 0xFF0A0E14
  static const surface = CvColors.surface1; // était 0xFF10151D
  static const accent = CvColors.accent;
  static const gold = CvColors.gold;
  static const text = CvColors.text1;       // était blanc pur
  static const text2 = CvColors.text2;      // était blanc 80 % (alpha) → opaque, 10,8:1
  static const text3 = CvColors.text3;      // était blanc 50 % (alpha) → opaque, 6,6:1

  // Couleurs de verre
  static const glassBorder = CvColors.stroke2;
  // Inchangé : disparaît avec le widget Glass (migration écran par écran).
  static List<Color> glassFill = const [Color(0x14FFFFFF), Color(0x05FFFFFF)];
}

/// Thème de l'app = cvTheme() (palette complète, aucun violet Material 3 par défaut,
/// Inter embarquée, transitions CvPageTransitionsBuilder). Le FORMAT réel (téléphone,
/// tablette, TV) est posé par MaterialApp.builder (main.dart) via [cvThemeFor].
ThemeData buildTheme() => cvThemeFor(CvFormat.phone);

final Map<CvFormat, ThemeData> _themeCache = <CvFormat, ThemeData>{};

/// cvTheme(format:) mis en CACHE : le builder de MaterialApp le redemande à chaque
/// changement de taille ; renvoyer la MÊME instance évite de reconstruire tous les
/// dépendants de Theme.of pour un thème identique.
ThemeData cvThemeFor(CvFormat format) =>
    _themeCache.putIfAbsent(format, () => cvTheme(format: format));
