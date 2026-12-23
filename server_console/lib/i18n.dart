// Langue de Régie (français / anglais). Même principe que l'appli mobile
// (flutter_app/lib/src/i18n.dart) :
//
// • Le texte français EST la clé : `tr('Paramètres')` rend « Paramètres » en français et
//   la traduction de [regieEn] en anglais (le français si elle manque).
// • Gabarits : `tr('{n} comptes', {'n': 3})` → « 3 comptes » / « 3 accounts ».
//   Mêmes accolades dans la clé et dans la traduction.
// • Pluriels : `trn(n, '{n} compte', '{n} comptes')` choisit la forme selon la langue
//   (français : 0 et 1 au singulier ; anglais : seulement 1), puis traduit.
// • Langue par défaut : celle de Windows (« fr… » → français, sinon anglais).
//   Choix gardé dans les réglages de Régie (`settings.json`, clé `language` :
//   '' = automatique, 'fr', 'en'), comme les autres réglages de la console.
// • Tant que [RegieLang.load] n'a pas tourné (tests de widgets), tout reste en français.
// • Changer de langue reconstruit toute la console (MaterialApp a la langue pour clé).
// • Les titres TMDB, les noms de fichiers, de comptes et de chaînes, et les lignes brutes
//   du journal du serveur ne passent JAMAIS par tr().
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import 'i18n_en.dart';

class RegieLang {
  RegieLang._();

  /// Clé de la préférence dans `settings.json`.
  static const String prefKey = 'language';

  /// Langue active : 'fr' ou 'en'. Écoutée par la racine de la console.
  static final ValueNotifier<String> code = ValueNotifier<String>('fr');

  /// Choix gardé : '' = langue de l'appareil, 'fr', 'en'.
  static String pref = '';

  static bool get isEn => code.value == 'en';
  static bool get isFr => code.value != 'en';

  /// Valeur de l'en-tête `X-CV-Lang` envoyé au serveur local.
  static String get header => code.value;

  static Future<void> Function(String pref)? _store;

  /// Langue de Windows, ramenée à 'fr' ou 'en'.
  static String deviceLang() {
    try {
      final l = Platform.localeName.toLowerCase();
      return l.startsWith('fr') ? 'fr' : 'en';
    } catch (_) {
      return 'fr';
    }
  }

  static String _clean(String? p) => (p == 'fr' || p == 'en') ? p! : '';
  static String _resolve(String p) => (p == 'fr' || p == 'en') ? p : deviceLang();

  /// À appeler une fois au démarrage, avant `runApp`. [stored] vient des réglages de
  /// Régie ; [store] y enregistre un nouveau choix (le mécanisme habituel de la console).
  static Future<void> load({
    String? stored,
    Future<void> Function(String pref)? store,
  }) async {
    _store = store;
    pref = _clean(stored);
    code.value = _resolve(pref);
  }

  /// Change la langue ('' = appareil, 'fr', 'en'), la garde et reconstruit la console.
  static Future<void> setPref(String p) async {
    pref = _clean(p);
    code.value = _resolve(pref);
    try {
      await _store?.call(pref);
    } catch (_) {}
  }

  /// Pour les tests : force une langue sans toucher aux réglages.
  @visibleForTesting
  static void debugSet(String lang) => code.value = lang == 'en' ? 'en' : 'fr';

  /// Étiquette BCP-47 pour formater dates et nombres.
  static String get localeTag => isEn ? 'en-US' : 'fr-FR';
}

/// Traductions anglaises connues (lecture seule ; pour les vérifications).
Map<String, String> get regieEnglishDictionary => regieEn;

String _fill(String s, Map<String, Object?>? vars) {
  if (vars == null || vars.isEmpty) return s;
  var out = s;
  vars.forEach((k, v) => out = out.replaceAll('{$k}', '${v ?? ''}'));
  return out;
}

/// Traduit un texte français (la clé) dans la langue active, puis remplit les {gabarits}.
String tr(String fr, [Map<String, Object?>? vars]) {
  final s = RegieLang.isEn ? (regieEn[fr] ?? fr) : fr;
  return _fill(s, vars);
}

/// Pluriel : [one] et [many] sont les deux formes FRANÇAISES (clés du dictionnaire).
/// `{n}` est rempli avec [n] ; [vars] ajoute d'autres gabarits.
String trn(num n, String one, String many, [Map<String, Object?>? vars]) {
  final singular = RegieLang.isEn ? n == 1 : n.abs() < 2;
  return tr(singular ? one : many, {'n': n, ...?vars});
}

/// Traduit seulement en anglais ; en français rend [fr] tel quel (aucun gabarit).
/// Pratique pour des étiquettes déjà prêtes (listes constantes, valeurs de tables).
String trIf(String fr) => RegieLang.isEn ? (regieEn[fr] ?? fr) : fr;

// ── Unités et nombres ─────────────────────────────────────────────────────────
const Map<String, String> _unitsEn = {
  'o': 'B',
  'ko': 'kB',
  'Ko': 'KB',
  'Kio': 'KiB',
  'Mo': 'MB',
  'Mio': 'MiB',
  'Go': 'GB',
  'Gio': 'GiB',
  'To': 'TB',
  'Tio': 'TiB',
  'o/s': 'B/s',
  'ko/s': 'kB/s',
  'Kio/s': 'KiB/s',
  'Mo/s': 'MB/s',
  'Mio/s': 'MiB/s',
  'Go/s': 'GB/s',
  'Gio/s': 'GiB/s',
  'Mo/h': 'MB/h',
  'Go/h': 'GB/h',
};

/// Unité française (« Go », « Mio/s »…) → anglaise (« GB », « MiB/s »…) si besoin.
String cvUnit(String fr) => RegieLang.isEn ? (_unitsEn[fr] ?? fr) : fr;

/// Nombre déjà formaté avec la virgule décimale française → point décimal en anglais.
String cvDecimalText(String fr) => RegieLang.isEn ? fr.replaceAll(',', '.') : fr;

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

/// Nom du mois (1 = janvier). En français en minuscules.
String cvMonthName(int month, {bool short = false}) {
  final i = (month - 1).clamp(0, 11);
  if (RegieLang.isEn) return short ? _monthsShortEn[i] : _monthsEn[i];
  return short ? _monthsShortFr[i] : _monthsFr[i];
}

/// Nom du jour (DateTime.weekday : 1 = lundi … 7 = dimanche).
String cvWeekdayName(int weekday, {bool short = false}) {
  final i = (weekday - 1).clamp(0, 6);
  if (RegieLang.isEn) return short ? _daysShortEn[i] : _daysEn[i];
  return short ? _daysShortFr[i] : _daysFr[i];
}

/// « 14 décembre 2026 » / « December 14, 2026 » (année optionnelle).
String cvDateLong(DateTime d, {bool year = true}) {
  if (RegieLang.isEn) {
    return year
        ? '${cvMonthName(d.month)} ${d.day}, ${d.year}'
        : '${cvMonthName(d.month)} ${d.day}';
  }
  final day = d.day == 1 ? '1er' : '${d.day}';
  return year ? '$day ${cvMonthName(d.month)} ${d.year}' : '$day ${cvMonthName(d.month)}';
}

/// Heure « 21 h 05 » / « 9:05 PM ».
String cvTime(DateTime d) {
  if (RegieLang.isEn) {
    final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '$h12:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
  }
  return '${d.hour} h ${d.minute.toString().padLeft(2, '0')}';
}
