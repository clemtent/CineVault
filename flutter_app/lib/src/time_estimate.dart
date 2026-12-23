// Heure de fin estimée — « Il est 22h30, ce film se termine à 00h47 ».
// La feature la plus pratique pour décider de commencer ou d'attendre demain.

import 'i18n.dart';

/// « 00h47 » (anglais : « 12:47 AM »).
String fmtClock(DateTime t) => CvLang.isEn
    ? cvTime(t)
    : '${t.hour.toString().padLeft(2, '0')}h${t.minute.toString().padLeft(2, '0')}';

/// Durée « 1 h 52 » / « 44 min » : même écriture que la ligne méta du héros.
String fmtDur(int seconds) {
  if (seconds <= 0) return '0 min';
  final h = seconds ~/ 3600, m = (seconds % 3600) ~/ 60;
  if (h > 0) {
    if (CvLang.isEn) return m == 0 ? '${h}h' : '${h}h ${m}m';
    return m == 0 ? '$h h' : '$h h ${m.toString().padLeft(2, '0')}';
  }
  return '$m min';
}

/// Valeur de la ligne « Durée » de la FICHE (le libellé est déjà posé à gauche :
/// la valeur ne le répète pas).
/// [totalSec] = durée du film ; [positionSec] = où on en est (0 si pas commencé).
String endEstimateForDetail(int totalSec, int positionSec) {
  if (totalSec <= 0) return '';
  final remaining = (totalSec - positionSec).clamp(0, totalSec);
  final end = DateTime.now().add(Duration(seconds: remaining));
  if (positionSec > 60) {
    return tr('{total} · il te reste {left}, fin à {end}',
        {'total': fmtDur(totalSec), 'left': fmtDur(remaining), 'end': fmtClock(end)});
  }
  return tr('{total} · fin à {end} si tu lances maintenant',
      {'total': fmtDur(totalSec), 'end': fmtClock(end)});
}

/// Version courte pour les CONTRÔLES du lecteur : « fin à 00h47 ».
String endEstimateShort(int remainingSec) {
  if (remainingSec <= 0) return '';
  final end = DateTime.now().add(Duration(seconds: remainingSec));
  return tr('fin à {end}', {'end': fmtClock(end)});
}
