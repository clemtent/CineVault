import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'controller.dart';
import 'i18n.dart';
import 'media_center.dart' show FadeSlideIn;
import 'regie_theme.dart';
import 'ui_kit.dart';

/// Règles d'alerte (façon « Alertes » de Plex Media Server). Chacune se coupe
/// dans la page Alertes ; les réglages vivent dans settings.json (`alerts`).
List<(String, String, String, IconData)> get alertRules => [
  ('server', tr('Serveur arrêté'), tr('Le serveur s’arrête sans que tu l’aies demandé.'), Icons.power_off_outlined),
  ('storage', tr('Stockage indisponible'), tr('Un disque ou un partage réseau ne répond plus.'), Icons.storage_rounded),
  ('disk', tr('Espace disque faible'), tr('Un disque passe sous le seuil d’espace libre.'), Icons.pie_chart_outline_rounded),
  ('maintenance', tr('Tâche planifiée en échec'), tr('Une sauvegarde ou un nettoyage automatique a échoué.'), Icons.event_busy_outlined),
  ('playback', tr('Problème de lecture signalé'), tr('Un membre signale un souci d’image, de son ou de chargement.'), Icons.report_outlined),
  ('requests', tr('Nouvelle demande'), tr('Un membre demande un film ou une série.'), Icons.inbox_outlined),
];

// Genres d'alerte envoyés par le serveur (en français ; l'anglais au cas où le serveur
// les traduirait un jour).
const _storageKinds = {'Stockage', 'Storage'};
const _maintenanceKinds = {
  'Sauvegarde hebdomadaire',
  'Tri mensuel',
  'Cache vidéo',
  'Weekly backup',
  'Monthly sort',
  'Video cache',
};

class AlertEvent {
  AlertEvent(this.rule, this.title, this.detail) : at = DateTime.now();
  final String rule, title, detail;
  final DateTime at;
}

typedef AlertNotifier = Future<void> Function(String title, String body);

class AlertCenter extends ChangeNotifier {
  AlertCenter(this.c, {AlertNotifier? notifier, bool poll = true})
    : _notify = notifier ?? windowsToast {
    c.addListener(evaluate);
    if (poll) {
      _timer = Timer.periodic(const Duration(seconds: 60), (_) => unawaited(_poll()));
      Timer(const Duration(seconds: 8), () => unawaited(_poll()));
    }
  }

  final ServerController c;
  final AlertNotifier _notify;
  final List<AlertEvent> events = [];
  int unread = 0;
  Timer? _timer;
  int _ticks = 0;

  bool? _wasOnline;
  DateTime _lastBusy = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _offlineCheck;
  Set<String>? _alertKeys, _reportIds, _requestIds;
  final Set<String> _lowDisks = {};
  bool _disksBaselined = false;

  Json get prefs => object(c.config['alerts']);
  bool enabled(String rule) => prefs[rule] != false;
  bool get windowsNotifications => prefs['windows'] != false;
  int get diskPercent {
    final value = prefs['diskPercent'];
    return value is num ? value.toInt().clamp(1, 50) : 10;
  }

  Future<void> setPreference(String key, Object value) =>
      c.save({'alerts': {...prefs, key: value}});

  void markRead() {
    if (unread == 0) return;
    unread = 0;
    notifyListeners();
  }

  @override
  void dispose() {
    c.removeListener(evaluate);
    _timer?.cancel();
    _offlineCheck?.cancel();
    super.dispose();
  }

  Future<void> _poll() async {
    if (c.demo || !c.online) return;
    _ticks++;
    unawaited(c.loadIncidents());
    if (enabled('requests') && (_ticks % 5 == 1)) {
      try {
        final reply = await c.request('/requests');
        _checkRequests(objects(reply['requests']));
      } catch (_) {}
    }
  }

  void _raise(String rule, String title, String detail) {
    if (!enabled(rule)) return;
    events.insert(0, AlertEvent(rule, title, detail));
    if (events.length > 60) events.removeRange(60, events.length);
    unread++;
    notifyListeners();
    if (windowsNotifications) unawaited(_notify(title, detail).catchError((_) {}));
  }

  /// Appelée à chaque changement du contrôleur. La première lecture de chaque
  /// source sert de référence : on ne réveille personne pour l'état de départ.
  void evaluate() {
    if (c.demo) return;
    if (c.busy) _lastBusy = DateTime.now();
    final online = c.online;
    if (_wasOnline == true && !online) {
      _offlineCheck?.cancel();
      _offlineCheck = Timer(const Duration(seconds: 12), () {
        final userAction = DateTime.now().difference(_lastBusy) < const Duration(seconds: 40);
        if (!c.online && !c.busy && !userAction) {
          _raise(
            'server',
            tr('Le serveur CinéVault s’est arrêté'),
            tr('La console essaie de le relancer. Consulte les journaux si ça se répète.'),
          );
        }
      });
    }
    _wasOnline = online;
    if (!online) return;

    if (c.incidentsLoaded) {
      final keys = <String>{};
      for (final item in c.alerts) {
        final kind = '${item['kind']}';
        final rule = _storageKinds.contains(kind) ? 'storage' : _maintenanceKinds.contains(kind) ? 'maintenance' : null;
        if (rule == null) continue;
        final key = '$kind|${item['detail']}|${item['status']}';
        keys.add(key);
        if (_alertKeys != null && !_alertKeys!.contains(key)) {
          _raise(
            rule,
            rule == 'storage' ? tr('Stockage indisponible') : tr('{kind} en échec', {'kind': trIf(kind)}),
            '${item['detail']}',
          );
        }
      }
      _alertKeys = keys;
      final ids = {for (final r in c.reports) '${r['id']}'};
      if (_reportIds != null) {
        for (final r in c.reports) {
          if (!_reportIds!.contains('${r['id']}')) {
            _raise('playback', tr('Problème de lecture signalé'), '${r['account'] ?? tr('Un membre')} · ${r['title'] ?? ''}');
          }
        }
      }
      _reportIds = ids;
    }

    final volumes = objects(object(c.snapshot['catalog'])['volumes']);
    if (volumes.isNotEmpty) {
      for (final v in volumes) {
        final total = number(v['total']), free = number(v['free']);
        if (total <= 0) continue;
        final root = '${v['root']}';
        final low = free / total * 100 < diskPercent;
        if (low && !_lowDisks.contains(root)) {
          _lowDisks.add(root);
          if (_disksBaselined) {
            _raise(
              'disk',
              tr('Espace disque faible sur {root}', {'root': root}),
              tr('Il reste {free} ({percent}).', {
                'free': diskSpace(free),
                'percent': percent(free / total * 100),
              }),
            );
          }
        } else if (!low) {
          _lowDisks.remove(root);
        }
      }
      _disksBaselined = true;
    }
  }

  void _checkRequests(List<Json> rows) {
    final pending = rows.where((r) => '${r['status']}' == 'pending').toList();
    final ids = {for (final r in pending) '${r['id']}'};
    if (_requestIds != null) {
      for (final r in pending) {
        if (!_requestIds!.contains('${r['id']}')) {
          _raise(
            'requests',
            tr('Nouvelle demande'),
            tr('{user} demande « {title} »', {
              'user': r['username'] ?? r['user'] ?? tr('Un membre'),
              'title': r['title'] ?? '',
            }),
          );
        }
      }
    }
    _requestIds = ids;
  }
}

/// Notification Windows native (WinRT), sans dépendance : PowerShell intégré.
Future<void> windowsToast(String title, String body) async {
  if (!Platform.isWindows) return;
  String esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", "''");
  final xml =
      '<toast><visual><binding template="ToastGeneric"><text>${esc(title)}</text><text>${esc(body)}</text><text placement="attribution">${esc(tr('CinéVault Serveur'))}</text></binding></visual></toast>';
  final script = '''
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
\$x = New-Object Windows.Data.Xml.Dom.XmlDocument
\$x.LoadXml('$xml')
\$app = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\\WindowsPowerShell\\v1.0\\powershell.exe'
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier(\$app).Show([Windows.UI.Notifications.ToastNotification]::new(\$x))
''';
  final units = <int>[];
  for (final unit in script.codeUnits) {
    units
      ..add(unit & 0xff)
      ..add(unit >> 8);
  }
  await Process.run('powershell.exe', [
    '-NoProfile',
    '-NonInteractive',
    '-WindowStyle',
    'Hidden',
    '-EncodedCommand',
    base64.encode(units),
  ]).timeout(const Duration(seconds: 15));
}

// ═══════════════════════════════════════════════════════════════════════════
// Page « Alertes »
// ═══════════════════════════════════════════════════════════════════════════
class AlertsView extends StatefulWidget {
  const AlertsView({super.key, required this.center, required this.onOpenIncidents});
  final AlertCenter center;
  final VoidCallback onOpenIncidents;

  @override
  State<AlertsView> createState() => _AlertsViewState();
}

class _AlertsViewState extends State<AlertsView> {
  AlertCenter get a => widget.center;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => a.markRead());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: a,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        box(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              section(
                tr('Me prévenir quand…'),
                tr('Les alertes s’affichent ici et, si tu veux, en notification Windows.'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(tr('Notifications Windows'), style: const TextStyle(color: muted, fontSize: 12)),
                    const SizedBox(width: 8),
                    Switch(
                      value: a.windowsNotifications,
                      onChanged: (v) => unawaited(a.setPreference('windows', v)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              for (final (index, rule) in alertRules.indexed) ...[
                if (index > 0) const Divider(height: 1, color: lineSoft),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      iconBadge(rule.$4, a.enabled(rule.$1) ? accent : subtle, size: 34),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(rule.$2, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                            const SizedBox(height: 2),
                            Text(rule.$3, style: const TextStyle(color: muted, fontSize: 12)),
                          ],
                        ),
                      ),
                      if (rule.$1 == 'disk')
                        Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: DropdownButton<int>(
                            value: const [5, 10, 15, 20].contains(a.diskPercent) ? a.diskPercent : 10,
                            underline: const SizedBox.shrink(),
                            items: [
                              for (final p in const [5, 10, 15, 20])
                                DropdownMenuItem(value: p, child: Text(tr('Sous {p} %', {'p': p}))),
                            ],
                            onChanged: (v) {
                              if (v != null) unawaited(a.setPreference('diskPercent', v));
                            },
                          ),
                        ),
                      Switch(
                        value: a.enabled(rule.$1),
                        onChanged: (v) => unawaited(a.setPreference(rule.$1, v)),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => unawaited(
                    windowsToast(tr('Test des alertes'), tr('Les notifications CinéVault fonctionnent.')),
                  ),
                  icon: const Icon(Icons.notifications_active_outlined, size: 18),
                  label: Text(tr('Envoyer une notification de test')),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        section(
          tr('Alertes récentes'),
          tr('Depuis l’ouverture de la console.'),
          trailing: TextButton(onPressed: widget.onOpenIncidents, child: Text(tr('Voir les incidents'))),
        ),
        const SizedBox(height: 10),
        if (a.events.isEmpty)
          empty(tr('Rien à signaler. Tout roule.'), icon: Icons.verified_outlined)
        else
          box(
            Column(
              children: [
                for (final (index, event) in a.events.indexed) ...[
                  if (index > 0) const Divider(height: 1, color: lineSoft),
                  FadeSlideIn(
                    index: index,
                    child: ListTile(
                      leading: Icon(
                        alertRules.firstWhere((r) => r.$1 == event.rule, orElse: () => alertRules.first).$4,
                        color: warning,
                      ),
                      title: Text(event.title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                      subtitle: Text(event.detail, style: const TextStyle(color: muted, fontSize: 12)),
                      trailing: Text(
                        '${event.at.hour.toString().padLeft(2, '0')}:${event.at.minute.toString().padLeft(2, '0')}',
                        style: const TextStyle(color: subtle, fontSize: 12, fontFeatures: tabular),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            padding: 6,
          ),
      ],
    ),
  );
}
