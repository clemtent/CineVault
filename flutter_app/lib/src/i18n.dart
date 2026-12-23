// Langue de l'interface (français / anglais).
//
// • Le texte français EST la clé : `tr('Reprendre')` rend « Reprendre » en français et
//   la traduction de [_en] en anglais (le français si elle manque).
// • Gabarits : `tr('{n} épisodes restants', {'n': 3})` → « 3 épisodes restants » /
//   « 3 episodes left ». Mêmes accolades dans la clé et dans la traduction.
// • Pluriels : `trn(n, '{n} film', '{n} films')` choisit la forme selon la langue
//   (français : 0 et 1 au singulier ; anglais : seulement 1), puis traduit.
// • Langue par défaut : celle de l'appareil (« fr… » → français, sinon anglais).
//   Choix gardé dans les préférences (`cv_lang` : '' = auto, 'fr', 'en').
// • Tant que [CvLang.load] n'a pas tourné (tests de widgets), tout reste en français.
// • Changer de langue reconstruit toute l'appli (MaterialApp a la langue pour clé).
// • Les titres et résumés TMDB, les noms de fichiers et de chaînes ne passent JAMAIS par tr().
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'i18n/en_core.dart';
import 'i18n/en_media.dart';
import 'i18n/en_rest.dart';
import 'i18n/en_screens.dart';

class CvLang {
  CvLang._();

  static const String prefKey = 'cv_lang';

  /// Langue active : 'fr' ou 'en'. Écoutée par la racine de l'appli.
  static final ValueNotifier<String> code = ValueNotifier<String>('fr');

  /// Choix gardé : '' = langue de l'appareil, 'fr', 'en'.
  static String pref = '';

  static bool get isEn => code.value == 'en';
  static bool get isFr => code.value != 'en';

  /// Valeur de l'en-tête `X-CV-Lang` envoyé au serveur.
  static String get header => code.value;

  /// Langue de l'appareil, ramenée à 'fr' ou 'en'.
  static String deviceLang() {
    try {
      final l = ui.PlatformDispatcher.instance.locale.languageCode.toLowerCase();
      return l.startsWith('fr') ? 'fr' : 'en';
    } catch (_) {
      return 'fr';
    }
  }

  static String _resolve(String p) => (p == 'fr' || p == 'en') ? p : deviceLang();

  /// À appeler une fois au démarrage, avant le premier frame.
  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final p = prefs.getString(prefKey) ?? '';
      pref = (p == 'fr' || p == 'en') ? p : '';
    } catch (_) {
      pref = '';
    }
    code.value = _resolve(pref);
  }

  /// Change la langue ('' = appareil, 'fr', 'en'), la garde et reconstruit l'appli.
  static Future<void> setPref(String p) async {
    pref = (p == 'fr' || p == 'en') ? p : '';
    try {
      final prefs = await SharedPreferences.getInstance();
      if (pref.isEmpty) {
        await prefs.remove(prefKey);
      } else {
        await prefs.setString(prefKey, pref);
      }
    } catch (_) {}
    code.value = _resolve(pref);
  }

  /// Pour les tests : force une langue sans toucher aux préférences.
  @visibleForTesting
  static void debugSet(String lang) => code.value = lang == 'en' ? 'en' : 'fr';

  /// Étiquette BCP-47 pour formater dates et nombres.
  static String get localeTag => isEn ? 'en-US' : 'fr-FR';
}

Map<String, String>? _enCache;
Map<String, String> get _en => _enCache ??= <String, String>{
      ...enCore,
      ...enMedia,
      ...enScreens,
      ...cvEnRest,
    };

/// Traductions anglaises connues (lecture seule ; pour les vérifications).
Map<String, String> get cvEnglishDictionary => Map.unmodifiable(_en);

String _fill(String s, Map<String, Object?>? vars) {
  if (vars == null || vars.isEmpty) return s;
  var out = s;
  vars.forEach((k, v) => out = out.replaceAll('{$k}', '${v ?? ''}'));
  return out;
}

/// Traduit un texte français (la clé) dans la langue active, puis remplit les {gabarits}.
String tr(String fr, [Map<String, Object?>? vars]) {
  final s = CvLang.isEn ? (_en[fr] ?? fr) : fr;
  return _fill(s, vars);
}

/// Pluriel : [one] et [many] sont les deux formes FRANÇAISES (clés du dictionnaire).
/// `{n}` est rempli avec [n] ; [vars] ajoute d'autres gabarits.
String trn(num n, String one, String many, [Map<String, Object?>? vars]) {
  final singular = CvLang.isEn ? n == 1 : n.abs() < 2;
  return tr(singular ? one : many, {'n': n, ...?vars});
}

/// Traduit seulement en anglais ; en français rend [fr] tel quel (aucun gabarit).
/// Pratique pour des listes d'étiquettes déjà prêtes.
String trIf(String fr) => CvLang.isEn ? (_en[fr] ?? fr) : fr;

// ── Dates : noms de mois et de jours dans la langue active ────────────────────
const List<String> _monthsFr = [
  'janvier', 'février', 'mars', 'avril', 'mai', 'juin',
  'juillet', 'août', 'septembre', 'octobre', 'novembre', 'décembre',
];
const List<String> _monthsEn = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];
const List<String> _monthsShortFr = [
  'janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin',
  'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.',
];
const List<String> _monthsShortEn = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];
const List<String> _daysFr = [
  'lundi', 'mardi', 'mercredi', 'jeudi', 'vendredi', 'samedi', 'dimanche',
];
const List<String> _daysEn = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
];
const List<String> _daysShortFr = ['lun.', 'mar.', 'mer.', 'jeu.', 'ven.', 'sam.', 'dim.'];
const List<String> _daysShortEn = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// Nom du mois (1 = janvier). En français en minuscules, comme avant.
String cvMonthName(int month, {bool short = false}) {
  final i = (month - 1).clamp(0, 11);
  if (CvLang.isEn) return short ? _monthsShortEn[i] : _monthsEn[i];
  return short ? _monthsShortFr[i] : _monthsFr[i];
}

/// Nom du jour (DateTime.weekday : 1 = lundi … 7 = dimanche).
String cvWeekdayName(int weekday, {bool short = false}) {
  final i = (weekday - 1).clamp(0, 6);
  if (CvLang.isEn) return short ? _daysShortEn[i] : _daysEn[i];
  return short ? _daysShortFr[i] : _daysFr[i];
}

/// « 14 décembre 2026 » / « December 14, 2026 » (année optionnelle).
String cvDateLong(DateTime d, {bool year = true}) {
  if (CvLang.isEn) {
    return year ? '${cvMonthName(d.month)} ${d.day}, ${d.year}' : '${cvMonthName(d.month)} ${d.day}';
  }
  final day = d.day == 1 ? '1er' : '${d.day}';
  return year ? '$day ${cvMonthName(d.month)} ${d.year}' : '$day ${cvMonthName(d.month)}';
}

/// Heure « 21 h 05 » / « 9:05 PM ».
String cvTime(DateTime d) {
  if (CvLang.isEn) {
    final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '$h12:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
  }
  return '${d.hour} h ${d.minute.toString().padLeft(2, '0')}';
}
