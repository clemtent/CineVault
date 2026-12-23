import 'dart:async';

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'i18n.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

class RegieMasthead extends StatelessWidget {
  const RegieMasthead({
    super.key,
    required this.serverName,
    required this.status,
    required this.statusColor,
    required this.port,
    required this.onOpen,
    required this.serverActions,
    this.native = false,
    this.maximized = false,
    this.fullscreen = false,
    this.onToggleMaximized,
    this.onToggleFullscreen,
    this.onCommunity,
  });

  final String serverName;
  final String status;
  final Color statusColor;
  final int port;
  final VoidCallback onOpen;
  final Widget serverActions;
  final bool native;
  final bool maximized;
  final bool fullscreen;
  final VoidCallback? onToggleMaximized;
  final VoidCallback? onToggleFullscreen;

  /// Ouvre la communauté CinéVault (lenavireclem.com) dans le navigateur.
  final VoidCallback? onCommunity;

  Widget _draggable(Widget child) =>
      native && !fullscreen ? DragToMoveArea(child: child) : child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final compact = bounds.maxWidth < 850;
      final tight = bounds.maxWidth < 540;
      return Container(
        height: 62,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xff222326), Color(0xff1b1c20), rail],
            stops: [0, .47, 1],
          ),
          border: Border(bottom: BorderSide(color: line)),
        ),
        child: Row(
          children: [
            _draggable(
              Padding(
                padding: EdgeInsets.only(
                  left: tight
                      ? 10
                      : compact
                      ? 16
                      : 22,
                  right: tight ? 7 : 13,
                ),
                child: Row(
                  children: [
                    const BrandMark(size: 34),
                    if (!tight) const SizedBox(width: 8),
                    if (!tight)
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'CinéVault',
                            style: TextStyle(
                              fontSize: 18,
                              height: 1,
                              letterSpacing: -.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            tr('Régie serveur'),
                            style: const TextStyle(color: muted, fontSize: 11),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 25, child: VerticalDivider(width: 1)),
            SizedBox(width: tight ? 4 : 12),
            _draggable(_serverIdentity(compact: compact, tight: tight)),
            Expanded(child: _draggable(const SizedBox.expand())),
            _MastheadClock(compact: compact),
            SizedBox(width: compact ? 4 : 12),
            // Seulement si la barre a de la place (sinon : Paramètres → Général).
            if (onCommunity != null && bounds.maxWidth >= 1100) ...[
              IconButton(
                key: const ValueKey('masthead-community'),
                tooltip: tr('Rejoindre la communauté sur lenavireclem.com'),
                onPressed: onCommunity,
                color: gold,
                icon: const Icon(Icons.forum_outlined, size: 19),
              ),
              const SizedBox(width: 6),
            ],
            if (compact)
              IconButton(
                tooltip: tr('Ouvrir CinéVault'),
                onPressed: onOpen,
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
              )
            else
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  backgroundColor: goldSurface,
                  foregroundColor: goldHi,
                  minimumSize: const Size(0, 36),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(radiusSm),
                  ),
                ),
                onPressed: onOpen,
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: Text(tr('Ouvrir CinéVault')),
              ),
            const SizedBox(width: 6),
            if (tight)
              SizedBox(width: 42, child: serverActions)
            else
              serverActions,
            if (native) ...[
              Padding(
                padding: EdgeInsets.symmetric(horizontal: tight ? 3 : 7),
                child: const SizedBox(
                  height: 26,
                  child: VerticalDivider(width: 1),
                ),
              ),
              if (onToggleFullscreen != null)
                _windowButton(
                  fullscreen
                      ? tr('Quitter le plein écran (Échap)')
                      : tr('Plein écran (F11)'),
                  fullscreen
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  onToggleFullscreen,
                  active: fullscreen,
                  narrow: tight,
                ),
              if (!fullscreen) ...[
                _windowButton(
                  tr('Réduire'),
                  Icons.remove_rounded,
                  windowManager.minimize,
                  narrow: tight,
                ),
                _windowButton(
                  maximized ? tr('Rétablir') : tr('Agrandir'),
                  maximized
                      ? Icons.filter_none_rounded
                      : Icons.crop_square_rounded,
                  onToggleMaximized,
                  narrow: tight,
                ),
              ],
              _windowButton(
                tr('Fermer la console'),
                Icons.close_rounded,
                windowManager.close,
                close: true,
                narrow: tight,
              ),
              const SizedBox(width: 8),
            ] else
              const SizedBox(width: 14),
          ],
        ),
      );
    },
  );

  Widget _serverIdentity({required bool compact, required bool tight}) =>
      Padding(
        padding: EdgeInsets.symmetric(horizontal: compact ? 5 : 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!tight) ...[
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: raised,
                  borderRadius: BorderRadius.circular(radiusSm),
                ),
                child: const Icon(Icons.dns_outlined, size: 16, color: muted),
              ),
              const SizedBox(width: 9),
            ],
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: tight
                    ? 100
                    : compact
                    ? 148
                    : 210,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    serverName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      dot(statusColor, size: 6),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: statusColor),
                        ),
                      ),
                      if (!compact && port > 0) ...[
                        const SizedBox(width: 6),
                        Text(
                          tr('· Port {port}', {'port': port}),
                          style: const TextStyle(color: muted, fontSize: 11),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _windowButton(
    String tooltip,
    IconData icon,
    VoidCallback? onPressed, {
    bool close = false,
    bool active = false,
    bool narrow = false,
  }) => SizedBox(
    width: narrow ? 34 : 38,
    height: 36,
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 17),
      style: IconButton.styleFrom(
        backgroundColor: active ? goldSurface : null,
        foregroundColor: close
            ? red
            : active
            ? goldHi
            : muted,
        hoverColor: close ? red.withValues(alpha: .19) : raisedHi,
        highlightColor: close ? redSoft : raisedHi,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
        ),
      ),
    ),
  );
}

class _MastheadClock extends StatefulWidget {
  const _MastheadClock({required this.compact});

  final bool compact;

  @override
  State<_MastheadClock> createState() => _MastheadClockState();
}

class _MastheadClockState extends State<_MastheadClock> {
  late DateTime _current;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _current = DateTime.now();
    _schedule();
  }

  void _schedule() {
    final remainder = _current.second * 1000 + _current.millisecond;
    _tick = Timer(Duration(milliseconds: 60000 - remainder), () {
      if (!mounted) return;
      setState(() => _current = DateTime.now());
      _schedule();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = RegieLang.isEn
        ? cvTime(_current)
        : '${_current.hour.toString().padLeft(2, '0')}:${_current.minute.toString().padLeft(2, '0')}';
    return Tooltip(
      message: tr('Heure locale'),
      child: Row(
        key: const ValueKey('regie-clock'),
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.compact) ...[
            const Icon(Icons.schedule_rounded, size: 16, color: subtle),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: const TextStyle(
              color: muted,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              fontFeatures: tabular,
            ),
          ),
        ],
      ),
    );
  }
}

enum RegieServerAction { rename, start, deferredRestart, restart, stop }

class RegieServerMenu extends StatelessWidget {
  const RegieServerMenu({
    super.key,
    required this.online,
    required this.busy,
    required this.canStart,
    required this.canDefer,
    required this.restartQueued,
    required this.onSelected,
  });

  final bool online;
  final bool busy;
  final bool canStart;
  final bool canDefer;
  final bool restartQueued;
  final ValueChanged<RegieServerAction> onSelected;

  @override
  Widget build(BuildContext context) => PopupMenuButton<RegieServerAction>(
    tooltip: tr('Actions du serveur'),
    position: PopupMenuPosition.under,
    offset: const Offset(0, 8),
    color: raised,
    surfaceTintColor: Colors.transparent,
    elevation: 12,
    constraints: const BoxConstraints(minWidth: 272, maxWidth: 312),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radiusMd),
      side: const BorderSide(color: line),
    ),
    icon: const Icon(Icons.more_horiz_rounded, size: 22),
    onSelected: onSelected,
    itemBuilder: (context) => [
      _item(
        RegieServerAction.rename,
        Icons.dashboard_customize_outlined,
        blue,
        tr('Personnaliser l’en-tête'),
        tr('Modifier le nom affiché dans Régie'),
      ),
      const PopupMenuDivider(height: 9),
      if (!online)
        _item(
          RegieServerAction.start,
          Icons.play_arrow_rounded,
          green,
          tr('Démarrer le serveur'),
          tr('Ouvrir la médiathèque aux lecteurs'),
          enabled: canStart,
        ),
      if (online && canDefer)
        _item(
          RegieServerAction.deferredRestart,
          restartQueued ? Icons.event_busy_outlined : Icons.update_rounded,
          blue,
          restartQueued
              ? tr('Annuler le redémarrage')
              : tr('Redémarrer après les lectures'),
          restartQueued
              ? tr('Retirer la demande en attente')
              : tr('Attendre la fin des sessions actives'),
          enabled: !busy,
        ),
      _item(
        RegieServerAction.restart,
        Icons.restart_alt_rounded,
        warning,
        tr('Redémarrer de force'),
        tr('Interrompre et relancer le serveur'),
        enabled: !busy,
      ),
      _item(
        RegieServerAction.stop,
        Icons.power_settings_new_rounded,
        red,
        tr('Arrêter de force'),
        tr('Interrompre les lectures actives'),
        enabled: !busy,
      ),
    ],
  );

  PopupMenuEntry<RegieServerAction> _item(
    RegieServerAction action,
    IconData icon,
    Color tone,
    String title,
    String subtitle, {
    bool enabled = true,
  }) => PopupMenuItem(
    value: action,
    enabled: enabled,
    height: 55,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Row(
      children: [
        iconBadge(icon, enabled ? tone : disabledText, size: 31),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: enabled ? foreground : disabledText,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                style: const TextStyle(color: subtle, fontSize: 11),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}
