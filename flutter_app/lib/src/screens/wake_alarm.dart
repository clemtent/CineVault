import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../music_controller.dart';
import '../notifications.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';

/// RÉVEIL MUSICAL — état persistant + (dé)programmation de l'alarme quotidienne.
class WakeAlarm {
  static bool enabled = false;
  static int hour = 7;
  static int minute = 0;

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    enabled = p.getBool('wake_enabled') ?? false;
    hour = p.getInt('wake_hour') ?? 7;
    minute = p.getInt('wake_minute') ?? 0;
  }

  static Future<void> apply({required bool en, int? h, int? m}) async {
    final p = await SharedPreferences.getInstance();
    enabled = en;
    if (h != null) hour = h;
    if (m != null) minute = m;
    await p.setBool('wake_enabled', enabled);
    await p.setInt('wake_hour', hour);
    await p.setInt('wake_minute', minute);
    if (enabled) {
      await scheduleDailyWake(hour, minute);
    } else {
      await cancelWake();
    }
  }

  /// Reprogramme au démarrage (corrige un éventuel décalage horaire/DST et
  /// ré-arme si le système a nettoyé l'alarme).
  static Future<void> reschedule() async {
    await load();
    if (enabled) await scheduleDailyWake(hour, minute);
  }

  static String get label => '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
}

/// Écran de réveil : ouvert quand on touche la notification du matin. Grande
/// horloge + « Bon matin ! » et ton mix du jour démarre.
class WakeScreen extends StatefulWidget {
  const WakeScreen({super.key});
  @override
  State<WakeScreen> createState() => _WakeScreenState();
}

class _WakeScreenState extends State<WakeScreen> {
  Timer? _clock;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final n = DateTime.now();
      // L'affichage est à la minute (hh:mm + salutation + date) → 1 rebuild/min au
      // lieu de 60, rendu identique.
      if (n.minute != _now.minute || n.hour != _now.hour) setState(() => _now = n);
    });
    // Lance le mix du jour juste après le 1er frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      MusicController.instance.playMix('daily');
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  String get _greeting {
    final h = _now.hour;
    if (h < 5) return tr('Bonne nuit');
    if (h < 11) return tr('Bon matin');
    if (h < 18) return tr('Bon après-midi');
    return tr('Bonsoir');
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final hh = _now.hour.toString().padLeft(2, '0');
    final mm = _now.minute.toString().padLeft(2, '0');
    // « lundi 14 décembre » / « Monday, December 14 ».
    final date = CvLang.isEn
        ? '${cvWeekdayName(_now.weekday)}, ${cvMonthName(_now.month)} ${_now.day}'
        : '${cvWeekdayName(_now.weekday)} ${_now.day} ${cvMonthName(_now.month)}';
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: DecoratedBox(
        // Lever du jour : halo or en haut, nuit de salle en bas (sans flou).
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -1.1),
            radius: 1.3,
            colors: [CvColors.goldSoft, CvColors.bg],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: CvSpace.gutter(f) + CvSpace.s3),
                child: Column(children: [
                  const Spacer(),
                  const Icon(Icons.wb_sunny_rounded, color: CvColors.gold, size: 48),
                  const SizedBox(height: CvSpace.s3),
                  Text(_greeting, style: CvType.headline(f)),
                  const SizedBox(height: CvSpace.s1),
                  Text(date, style: CvType.body(f).copyWith(color: CvColors.text2)),
                  const SizedBox(height: CvSpace.s6),
                  Text('$hh:$mm', style: CvType.numeral(f).copyWith(color: CvColors.text1,
                      fontWeight: FontWeight.w300, fontFeatures: const [FontFeature.tabularFigures()])),
                  const SizedBox(height: CvSpace.s8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4, vertical: CvSpace.s2 + 2),
                    decoration: CvDecorations.painted(radius: CvRadius.pill),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.music_note_rounded, color: CvColors.accent, size: CvSizes.iconMd),
                      const SizedBox(width: CvSpace.s2),
                      Text(tr('Ton mix du jour démarre'), style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
                    ]),
                  ),
                  const Spacer(),
                  CvButton.play(
                    label: tr('Commencer la journée'),
                    icon: Icons.wb_twilight_rounded,
                    expand: true,
                    autofocus: true,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(height: CvSpace.s3),
                  CvButton.ghost(
                    label: tr('Couper la musique'),
                    icon: Icons.music_off_rounded,
                    expand: true,
                    onPressed: () {
                      try { MusicController.instance.stop(); } catch (_) {}
                      Navigator.of(context).maybePop();
                    },
                  ),
                  const SizedBox(height: CvSpace.s4),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
