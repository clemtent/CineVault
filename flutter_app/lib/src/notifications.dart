import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest.dart' as tzdata;

import 'i18n.dart';

final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
bool _inited = false;
bool _tzReady = false;
const _remoteNotices = MethodChannel('cinevault/remote-notices');

Future<String> configureRemoteNotices({String? endpoint, String? token}) async {
  try {
    return await _remoteNotices.invokeMethod<String>('configure', {'endpoint': endpoint, 'token': token})
        ?? 'unavailable';
  } on MissingPluginException {
    return 'unavailable';
  } on PlatformException {
    return 'unavailable';
  }
}

Future<void> requestRemoteNoticePermission() async {
  try {
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await android?.requestNotificationsPermission();
  } catch (_) {
    // The Android job verifies the effective permission before scheduling.
  }
}

const int _wakeId = 424242;   // id fixe du réveil (annulable/reprogrammable)

/// Callback appelé quand l'utilisateur touche une notification (payload).
/// Réglé par main.dart pour router « wake » vers l'écran de réveil.
void Function(String payload)? onNotificationTap;

void _ensureTz() {
  if (_tzReady) return;
  try { tzdata.initializeTimeZones(); _tzReady = true; } catch (_) {}
}

Future<void> initNotifications() async {
  if (_inited) return;
  const android = AndroidInitializationSettings('@mipmap/ic_launcher');
  const settings = InitializationSettings(android: android);
  try {
    await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (r) {
        final p = r.payload;
        if (p != null && p.isNotEmpty) onNotificationTap?.call(p);
      },
    );
    final androidImpl = _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await androidImpl?.requestNotificationsPermission();
    // ⚠️ PAS de demande d'alarme exacte ici : sur Android 12+ elle FAIT SORTIR de l'app
    // vers la page système « Alarmes et rappels ». Au démarrage, l'utilisateur se
    // retrouvait éjecté dans les réglages avant même l'écran de connexion. On ne la
    // demande qu'au moment où il active vraiment le réveil (voir ensureExactAlarms).
    _inited = true;
  } catch (_) {}
}

/// Si l'app a été LANCÉE en touchant une notification (état terminé), renvoie
/// son payload — main.dart l'utilise au démarrage pour ouvrir l'écran de réveil.
Future<String?> notificationLaunchPayload() async {
  try {
    final d = await _plugin.getNotificationAppLaunchDetails();
    if (d != null && d.didNotificationLaunchApp) {
      return d.notificationResponse?.payload;
    }
  } catch (_) {}
  return null;
}

Future<void> notify(String title, String body) async {
  await initNotifications();
  final details = NotificationDetails(
    android: AndroidNotificationDetails(
      'cinevault',
      'CinéVault',
      channelDescription: tr('Notifications CinéVault'),
      importance: Importance.high,
      priority: Priority.high,
      icon: '@mipmap/ic_launcher',
    ),
  );
  try {
    await _plugin.show(
      id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
      title: title,
      body: body,
      notificationDetails: details,
    );
  } catch (_) {}
}

/// Demande l'autorisation « alarmes exactes » — à n'appeler QUE sur une action
/// explicite (activer le réveil), jamais au démarrage : elle ouvre les réglages système.
Future<void> ensureExactAlarms() async {
  await initNotifications();
  try {
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestExactAlarmsPermission();
  } catch (_) {}
}

/// RÉVEIL MUSICAL : programme une notification « alarme » quotidienne à hh:mm.
/// Touchée, elle ouvre l'app sur l'écran de réveil (musique du jour + « Bon matin »).
Future<void> scheduleDailyWake(int hour, int minute) async {
  await initNotifications();
  await ensureExactAlarms();   // ici c'est légitime : l'utilisateur vient d'armer le réveil
  _ensureTz();
  // Instant ABSOLU du prochain hh:mm en heure LOCALE (l'epoch est correct même si
  // tz.local n'est pas configuré ; on reprogramme au démarrage pour corriger tout décalage).
  final nowL = DateTime.now();
  var target = DateTime(nowL.year, nowL.month, nowL.day, hour, minute);
  if (!target.isAfter(nowL)) target = target.add(const Duration(days: 1));
  final when = tz.TZDateTime.from(target, tz.UTC);
  final details = NotificationDetails(
    android: AndroidNotificationDetails(
      'cinevault_wake',
      tr('Réveil musical'),
      channelDescription: tr('Réveil musical du matin'),
      importance: Importance.max,
      priority: Priority.max,
      category: AndroidNotificationCategory.alarm,
      fullScreenIntent: true,
      icon: '@mipmap/ic_launcher',
    ),
  );
  try {
    await _plugin.zonedSchedule(
      id: _wakeId,
      scheduledDate: when,
      notificationDetails: details,
      title: tr('⏰ Bon matin !'),
      body: tr('Touche pour lancer ta musique du jour.'),
      payload: 'wake',
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.time,
    );
  } catch (_) {}
}

Future<void> cancelWake() async {
  try { await _plugin.cancel(id: _wakeId); } catch (_) {}
}
