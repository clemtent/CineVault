import 'package:flutter/material.dart';

import 'controller.dart';
import 'dashboard_charts.dart';
import 'dashboard_metrics.dart';
import 'dashboard_overview_panels.dart';
import 'i18n.dart';
import 'live_playback.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

enum DashboardDestination {
  performance,
  sessions,
  incidents,
  tasks,
  libraries,
  accounts,
}

class DashboardView extends StatelessWidget {
  const DashboardView({
    super.key,
    required this.controller,
    required this.serverName,
    required this.onOpen,
    required this.onCreateAccount,
    this.onConfigureTmdb,
  });

  final ServerController controller;
  final String serverName;
  final ValueChanged<DashboardDestination> onOpen;
  final VoidCallback onCreateAccount;

  /// Ouvre Paramètres → Bibliothèques → TMDB (alerte « aucune clé TMDB »).
  final VoidCallback? onConfigureTmdb;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final devices = c.online ? currentPlaybacks(c.snapshot) : const <Json>[];
    final telemetry = DashboardTelemetry(
      snapshot: c.snapshot,
      online: c.online,
      onOpenPerformance: () => onOpen(DashboardDestination.performance),
      loadHistory: c.online && c.snapshot['history_supported'] == true
          ? c.loadDashboardHistory
          : null,
    );
    final playbacks = _DashboardPlaybacks(
      controller: c,
      devices: devices,
      onOpen: () => onOpen(DashboardDestination.sessions),
    );
    final incidents = _DashboardIncidents(controller: c, onOpen: onOpen);
    final storage = DashboardStoragePanel(
      controller: c,
      onOpen: () => onOpen(DashboardDestination.libraries),
      volumeOrder: c.dashboardVolumeOrder,
      onOrderChanged: c.saveDashboardVolumeOrder,
    );
    final accounts = DashboardAccountsPanel(
      controller: c,
      onOpen: () => onOpen(DashboardDestination.accounts),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DashboardHeader(
          controller: c,
          serverName: serverName,
          sessions: devices.length,
          onCreateAccount: onCreateAccount,
        ),
        if (c.tmdbKeyMissing) ...[
          const SizedBox(height: 15),
          notice(
            tr(
              'Aucune clé TMDB : les nouveaux films et séries n’auront ni affiches ni résumés. La clé est gratuite et prend quelques minutes à obtenir.',
            ),
            icon: Icons.key_off_outlined,
            action: onConfigureTmdb == null
                ? null
                : TextButton(
                    key: const ValueKey('dashboard-tmdb-alert'),
                    onPressed: onConfigureTmdb,
                    child: Text(tr('Configurer la clé')),
                  ),
          ),
        ],
        const SizedBox(height: 15),
        DashboardMetrics(
          snapshot: c.snapshot,
          online: c.online,
          onPerformance: () => onOpen(DashboardDestination.performance),
          onLibraries: () => onOpen(DashboardDestination.libraries),
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= 945) {
              return _DashboardPair(
                leadingFlex: 17,
                trailingFlex: 9,
                leading: _DashboardColumn(children: [telemetry, storage]),
                trailing: _DashboardColumn(
                  children: [playbacks, incidents, accounts],
                ),
              );
            }
            if (constraints.maxWidth >= 680) {
              return _DashboardColumn(
                children: [
                  telemetry,
                  _DashboardPair(leading: playbacks, trailing: incidents),
                  _DashboardPair(leading: storage, trailing: accounts),
                ],
              );
            }
            return _DashboardColumn(
              children: [telemetry, playbacks, incidents, storage, accounts],
            );
          },
        ),
      ],
    );
  }
}

class _DashboardColumn extends StatelessWidget {
  const _DashboardColumn({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 16,
    children: children,
  );
}

class _DashboardPair extends StatelessWidget {
  const _DashboardPair({
    required this.leading,
    required this.trailing,
    this.leadingFlex = 1,
    this.trailingFlex = 1,
  });

  final Widget leading;
  final Widget trailing;
  final int leadingFlex;
  final int trailingFlex;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 16,
    children: [
      Expanded(flex: leadingFlex, child: leading),
      Expanded(flex: trailingFlex, child: trailing),
    ],
  );
}

class _DashboardHeader extends StatelessWidget {
  const _DashboardHeader({
    required this.controller,
    required this.serverName,
    required this.sessions,
    required this.onCreateAccount,
  });

  final ServerController controller;
  final String serverName;
  final int sessions;
  final VoidCallback onCreateAccount;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final online = c.online;
    final uptime = number(c.snapshot['uptime']);
    final stamp = number(c.snapshot['ts']);
    final status = online
        ? tr('En ligne')
        : c.launching
        ? tr('Démarrage…')
        : tr('Hors ligne');
    final tone = online ? green : warning;
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                serverName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 10),
            dot(tone, size: 6),
            const SizedBox(width: 6),
            Text(
              status,
              style: TextStyle(
                color: tone,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          tr('Régie du serveur'),
          style: const TextStyle(
            color: foreground,
            fontSize: 34,
            height: 1.05,
            letterSpacing: -1.25,
            fontWeight: FontWeight.w800,
          ),
        ),
        if (online && uptime.isFinite && uptime > 0) ...[
          const SizedBox(height: 6),
          Text(
            tr('En service depuis {duration}', {'duration': duration(uptime)}),
            style: const TextStyle(color: muted, fontSize: 12),
          ),
        ],
      ],
    );

    final statusDetails = online
        ? Wrap(
            spacing: 14,
            runSpacing: 10,
            children: [
              _HeaderFact(
                Icons.play_circle_outline_rounded,
                tr('Lectures actives'),
                '$sessions',
              ),
              if (stamp.isFinite && stamp > 0)
                _HeaderFact(
                  Icons.schedule_rounded,
                  tr('Dernier relevé'),
                  time(stamp),
                ),
            ],
          )
        : const SizedBox.shrink();
    final action = online
        ? OutlinedButton.icon(
            key: const ValueKey('dashboard-create-account'),
            onPressed: onCreateAccount,
            icon: const Icon(Icons.person_add_alt_1_outlined, size: 17),
            label: Text(
              c.ownerSetupRequired
                  ? tr('Créer l’administrateur')
                  : tr('Créer un compte'),
            ),
          )
        : FilledButton.icon(
            onPressed: c.busy || c.launching ? null : c.start,
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: Text(
              c.launching ? tr('Démarrage…') : tr('Démarrer le serveur'),
            ),
          );

    return Container(
      padding: const EdgeInsets.fromLTRB(21, 17, 19, 17),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [Color(0xff252528), panel, Color(0xff1a1c20)],
          stops: [0, .48, 1],
        ),
        border: Border.all(color: line),
        borderRadius: BorderRadius.circular(radiusLg),
      ),
      child: LayoutBuilder(
        builder: (context, bounds) {
          if (bounds.maxWidth >= 750) {
            return Row(
              children: [
                _accentBar(),
                const SizedBox(width: 14),
                Expanded(child: title),
                const SizedBox(width: 14),
                statusDetails,
                const SizedBox(width: 17),
                action,
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 13,
            children: [
              Row(
                children: [
                  _accentBar(),
                  const SizedBox(width: 12),
                  Expanded(child: title),
                ],
              ),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [if (online) statusDetails, action],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _accentBar() => Container(
    width: 3,
    height: 57,
    decoration: BoxDecoration(
      gradient: goldGradient,
      borderRadius: BorderRadius.circular(radiusXs),
    ),
  );
}

class _HeaderFact extends StatelessWidget {
  const _HeaderFact(this.icon, this.label, this.value);

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 1),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        iconBadge(icon, blue, size: 29),
        const SizedBox(width: 8),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(color: muted, fontSize: 11)),
            const SizedBox(height: 2),
            Text(
              value,
              style: const TextStyle(
                color: foreground,
                fontSize: 16,
                fontWeight: FontWeight.w700,
                fontFeatures: tabular,
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class _DashboardPlaybacks extends StatelessWidget {
  const _DashboardPlaybacks({
    required this.controller,
    required this.devices,
    required this.onOpen,
  });

  final ServerController controller;
  final List<Json> devices;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final online = controller.online;
    return _DashboardPanel(
      title: tr('Lectures en direct'),
      icon: Icons.sensors_rounded,
      tint: devices.isNotEmpty ? green : blue,
      action: tr('Tout voir'),
      onOpen: onOpen,
      child: devices.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                online
                    ? tr('Aucune lecture en cours.')
                    : tr('En attente du serveur.'),
                style: const TextStyle(color: muted, fontSize: 12),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 9,
              children: [
                for (final device in devices.take(2))
                  LivePlaybackCard(
                    key: ValueKey(device['device']),
                    device: device,
                    controller: controller,
                  ),
                if (devices.length > 2)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: onOpen,
                      icon: const Icon(Icons.people_outline_rounded, size: 17),
                      label: Text(
                        devices.length == 3
                            ? tr('1 autre lecture')
                            : tr('{n} autres lectures', {
                                'n': devices.length - 2,
                              }),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

class _DashboardIncidents extends StatelessWidget {
  const _DashboardIncidents({required this.controller, required this.onOpen});

  final ServerController controller;
  final ValueChanged<DashboardDestination> onOpen;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final alerts = c.online && c.incidentsLoaded ? c.alerts : const <Json>[];
    final waiting = objects(
      c.snapshot['capacities'],
    ).map((row) => row['waiting']).whereType<num>();
    final tasks = c.snapshot['tasks'];
    void incidents() => onOpen(DashboardDestination.incidents);
    return _DashboardPanel(
      title: tr('À surveiller'),
      icon: alerts.isEmpty
          ? Icons.shield_outlined
          : Icons.warning_amber_rounded,
      tint: alerts.isEmpty ? blue : warning,
      action: tr('Incidents'),
      onOpen: incidents,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!c.online || !c.incidentsLoaded)
            _message(
              c.online
                  ? tr('Chargement des alertes…')
                  : tr('En attente du serveur.'),
            )
          else if (alerts.isEmpty && c.reports.isEmpty)
            _message(tr('Aucun incident récent.'), healthy: true)
          else ...[
            for (final alert in alerts.take(2))
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: _AlertLine(alert: alert, onOpen: incidents),
              ),
            if (alerts.length > 2 || c.reports.isNotEmpty)
              _message(
                [
                  if (alerts.length > 2)
                    alerts.length == 3
                        ? tr('{n} autre alerte', {'n': alerts.length - 2})
                        : tr('{n} autres alertes', {'n': alerts.length - 2}),
                  if (c.reports.isNotEmpty)
                    c.reports.length == 1
                        ? tr('{n} signalement de lecture', {
                            'n': c.reports.length,
                          })
                        : tr('{n} signalements de lecture', {
                            'n': c.reports.length,
                          }),
                ].join(' · '),
              ),
          ],
          if (c.online && (tasks is List || waiting.isNotEmpty)) ...[
            const SizedBox(height: 4),
            const Divider(height: 1),
            const SizedBox(height: 3),
            if (tasks is List)
              _monitor(
                context,
                Icons.work_history_outlined,
                tr('Tâches de fond'),
                objects(tasks).where((task) => task['running'] == true).length,
                () => onOpen(DashboardDestination.tasks),
              ),
            if (waiting.isNotEmpty)
              _monitor(
                context,
                Icons.hourglass_empty_rounded,
                tr('Requêtes HTTP en attente'),
                waiting.fold<num>(0, (total, amount) => total + amount).round(),
                () => onOpen(DashboardDestination.performance),
              ),
          ],
        ],
      ),
    );
  }

  Widget _message(String label, {bool healthy = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Text(
      label,
      style: TextStyle(color: healthy ? green : muted, fontSize: 12),
    ),
  );

  Widget _monitor(
    BuildContext context,
    IconData icon,
    String label,
    int amount,
    VoidCallback onPressed,
  ) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: muted,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      minimumSize: const Size(0, 34),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    child: Row(
      children: [
        Icon(icon, size: 15, color: blue),
        const SizedBox(width: 8),
        Expanded(child: Text(label, style: const TextStyle(fontSize: 12))),
        Text(
          '$amount',
          style: const TextStyle(
            color: foreground,
            fontWeight: FontWeight.w700,
            fontFeatures: tabular,
          ),
        ),
        const SizedBox(width: 5),
        const Icon(Icons.chevron_right_rounded, size: 16, color: subtle),
      ],
    ),
  );
}

class _AlertLine extends StatelessWidget {
  const _AlertLine({required this.alert, required this.onOpen});

  final Json alert;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final status = '${alert['status'] ?? 'Alerte'}';
    final critical = const {
      'offline',
      'error',
      'échec',
    }.contains(status.toLowerCase());
    final tone = critical ? red : warning;
    final label = switch (status) {
      'offline' => tr('Hors ligne'),
      'empty' => tr('Dossier vide'),
      'error' => tr('Erreur'),
      'warn' => tr('Avertissement'),
      _ => trIf(status),
    };
    return Material(
      color: Color.alphaBlend(tone.withValues(alpha: .065), raised),
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(radiusSm),
      child: InkWell(
        onTap: onOpen,
        child: Container(
          padding: const EdgeInsets.fromLTRB(9, 8, 9, 8),
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: tone, width: 2)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                critical
                    ? Icons.error_outline_rounded
                    : Icons.warning_amber_rounded,
                size: 16,
                color: tone,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${alert['kind'] ?? tr('Serveur')} · $label',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: tone,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (alert['detail'] case final String detail
                        when detail.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: muted, fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DashboardPanel extends StatelessWidget {
  const _DashboardPanel({
    required this.title,
    required this.icon,
    required this.tint,
    required this.action,
    required this.onOpen,
    required this.child,
  });

  final String title;
  final IconData icon;
  final Color tint;
  final String action;
  final VoidCallback onOpen;
  final Widget child;

  @override
  Widget build(BuildContext context) => box(
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            iconBadge(icon, tint, size: 28),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            TextButton(onPressed: onOpen, child: Text(action)),
          ],
        ),
        const SizedBox(height: 9),
        child,
      ],
    ),
    padding: 13,
  );
}
