import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'account_avatar.dart';
import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

class DashboardStoragePanel extends StatefulWidget {
  const DashboardStoragePanel({
    super.key,
    required this.controller,
    required this.onOpen,
    this.volumeOrder = const [],
    this.onOrderChanged,
  });

  final ServerController controller;
  final VoidCallback onOpen;
  final List<String> volumeOrder;
  final Future<void> Function(List<String>)? onOrderChanged;

  @override
  State<DashboardStoragePanel> createState() => _DashboardStoragePanelState();
}

class _DashboardStoragePanelState extends State<DashboardStoragePanel> {
  static const previewCount = 4;
  bool _showAll = true;
  bool _editingOrder = false;
  bool _savingOrder = false;
  String? _orderStatus;
  bool _saveFailed = false;
  String? _dragged;
  String? _lastMoved;
  List<String>? _localOrder;
  EdgeDraggingAutoScroller? _autoScroller;

  @override
  void didUpdateWidget(DashboardStoragePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        !listEquals(oldWidget.volumeOrder, widget.volumeOrder)) {
      _localOrder = null;
    }
  }

  @override
  void dispose() {
    _autoScroller?.stopAutoScroll();
    super.dispose();
  }

  void _toggleEdit() => setState(() {
    _editingOrder = !_editingOrder;
    _orderStatus = null;
    _lastMoved = null;
  });

  List<_MountedVolume> _orderedVolumes(List<_MountedVolume> volumes) {
    final unplaced = {for (final volume in volumes) volume.id: volume};
    return [
      for (final id in _localOrder ?? widget.volumeOrder)
        if (unplaced.remove(id) case final volume?) volume,
      ...unplaced.values,
    ];
  }

  void _dragStart(String id) {
    final scrollable = Scrollable.maybeOf(context, axis: Axis.vertical);
    _autoScroller = scrollable == null
        ? null
        : EdgeDraggingAutoScroller(scrollable, velocityScalar: 24);
    setState(() => _dragged = id);
  }

  void _dragUpdate(DragUpdateDetails details) =>
      _autoScroller?.startAutoScrollIfNecessary(
        Rect.fromCenter(center: details.globalPosition, width: 1, height: 84),
      );

  void _dragEnd() {
    _autoScroller?.stopAutoScroll();
    _autoScroller = null;
    if (mounted) setState(() => _dragged = null);
  }

  Future<void> _moveVolume(
    List<_MountedVolume> volumes,
    String id,
    int destination,
  ) async {
    final save = widget.onOrderChanged;
    final order = volumes.map((volume) => volume.id).toList();
    final source = order.indexOf(id);
    if (save == null ||
        _savingOrder ||
        source < 0 ||
        source == destination ||
        destination < 0 ||
        destination >= order.length) {
      return;
    }
    order.removeAt(source);
    order.insert(destination, id);
    final previous = _localOrder;
    setState(() {
      _savingOrder = true;
      _saveFailed = false;
      _orderStatus = tr('Enregistrement…');
      _localOrder = order;
      _lastMoved = id;
    });
    try {
      await save(List.unmodifiable(order));
      if (mounted) {
        setState(() {
          _savingOrder = false;
          _orderStatus = tr('Ordre enregistré');
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _savingOrder = false;
          _saveFailed = true;
          _orderStatus = tr('Impossible d’enregistrer l’ordre.');
          _localOrder = previous;
          _lastMoved = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final catalog = controller.online
        ? object(controller.snapshot['catalog'])
        : const <String, dynamic>{};
    final seen = <String>{};
    final inventory = objects(catalog['volumes'])
        .map(_MountedVolume.new)
        .where((volume) => volume.id.isNotEmpty && seen.add(volume.id))
        .toList(growable: false);
    if (_dragged != null && !seen.contains(_dragged)) {
      _autoScroller?.stopAutoScroll();
      _autoScroller = null;
      _dragged = null;
    }
    final fallback = _MountedVolume(object(catalog['local_disk']));
    final volumes = inventory.isNotEmpty
        ? _orderedVolumes(inventory)
        : fallback.inspectable
        ? [fallback]
        : const <_MountedVolume>[];
    final canReorder = inventory.length > 1 && widget.onOrderChanged != null;
    final editing = canReorder && _editingOrder;
    final visible = _showAll || editing ? volumes : volumes.take(previewCount);
    final media = <(String, IconData, int)>[
      for (final (key, label, icon) in [
        ('Films', tr('Films'), Icons.movie_outlined),
        ('Séries', tr('Séries'), Icons.tv_rounded),
        ('Titres', tr('Titres audio'), Icons.music_note_rounded),
      ])
        if (_amount(catalog[key]) case final count?)
          (label, icon, count.toInt()),
    ];

    return box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _OverviewHeader(
            title: tr('Bibliothèques et stockage'),
            icon: Icons.storage_rounded,
            tone: blue,
            actionLabel: tr('Bibliothèques'),
            onOpen: widget.onOpen,
            extraAction: canReorder
                ? (compact) {
                    final label = editing ? tr('Terminer') : tr('Réorganiser');
                    final icon = editing
                        ? Icons.check_rounded
                        : Icons.swap_vert_rounded;
                    final toggle = _savingOrder || _dragged != null
                        ? null
                        : _toggleEdit;
                    const key = ValueKey('dashboard-reorder-volumes');
                    return compact
                        ? IconButton(
                            key: key,
                            onPressed: toggle,
                            tooltip: label,
                            icon: Icon(icon, size: 18, color: accent),
                          )
                        : TextButton.icon(
                            key: key,
                            onPressed: toggle,
                            icon: Icon(icon, size: 16),
                            label: Text(label),
                            style: TextButton.styleFrom(
                              foregroundColor: accent,
                              backgroundColor: editing ? accentSoft : null,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                              ),
                            ),
                          );
                  }
                : null,
            subtitle: inventory.isEmpty
                ? null
                : inventory.length == 1
                ? tr('{n} volume monté', {'n': inventory.length})
                : tr('{n} volumes montés', {'n': inventory.length}),
          ),
          const SizedBox(height: 14),
          if (volumes.isEmpty)
            _OverviewState(
              icon: Icons.storage_rounded,
              text: controller.online
                  ? tr('Mesures du disque indisponibles.')
                  : tr('En attente du serveur.'),
            )
          else ...[
            if (editing) ...[
              _VolumeOrderHint(status: _orderStatus, error: _saveFailed),
              const SizedBox(height: 10),
            ],
            LayoutBuilder(
              builder: (context, bounds) {
                const gap = 8.0;
                final columns = volumes.length > 1 && bounds.maxWidth >= 540
                    ? 2
                    : 1;
                final width = (bounds.maxWidth - gap * (columns - 1)) / columns;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final (index, volume) in visible.indexed)
                      SizedBox(
                        key: ValueKey('dashboard-volume-slot-${volume.id}'),
                        width: width,
                        child: editing
                            ? _editableVolume(volumes, index, volume)
                            : _VolumeSummary(
                                key: inventory.isEmpty
                                    ? const ValueKey('dashboard-volume')
                                    : ValueKey(
                                        'dashboard-volume-${volume.root}',
                                      ),
                                volume: volume,
                              ),
                      ),
                  ],
                );
              },
            ),
            if (volumes.length > previewCount && !editing)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('dashboard-expand-volumes'),
                  onPressed: () => setState(() => _showAll = !_showAll),
                  icon: Icon(
                    _showAll
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 19,
                  ),
                  label: Text(
                    _showAll
                        ? tr('Réduire la liste')
                        : tr('Voir les {n} volumes', {'n': volumes.length}),
                  ),
                ),
              ),
          ],
          if (media.isNotEmpty) ...[
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, bounds) {
                final columns = bounds.maxWidth >= 260 ? media.length : 1;
                final width = (bounds.maxWidth - (columns - 1) * 6) / columns;
                return Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final (label, icon, value) in media)
                      SizedBox(
                        width: width,
                        child: _CatalogMetric(
                          label: label,
                          icon: icon,
                          value: value,
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
      padding: 15,
    );
  }

  Widget _editableVolume(
    List<_MountedVolume> volumes,
    int index,
    _MountedVolume volume,
  ) => DragTarget<String>(
    key: ValueKey('dashboard-volume-target-${volume.root}'),
    onWillAcceptWithDetails: (details) =>
        !_savingOrder &&
        details.data != volume.id &&
        volumes.any((entry) => entry.id == details.data),
    onAcceptWithDetails: (details) => _moveVolume(volumes, details.data, index),
    builder: (context, candidates, _) {
      final receiving = candidates.isNotEmpty;
      final moving = _dragged == volume.id;
      final enabled = !_savingOrder && _dragged == null;
      final duration = MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : motionFast;
      return AnimatedOpacity(
        opacity: moving ? .48 : 1,
        duration: duration,
        curve: motionCurve,
        child: _VolumeSummary(
          key: ValueKey('dashboard-volume-${volume.root}'),
          volume: volume,
          receiving: receiving,
          moved: _lastMoved == volume.id,
          orderControls: Row(
            children: [
              Draggable<String>(
                key: ValueKey('dashboard-volume-drag-${volume.root}'),
                data: volume.id,
                maxSimultaneousDrags: enabled ? 1 : 0,
                dragAnchorStrategy: pointerDragAnchorStrategy,
                onDragStarted: () => _dragStart(volume.id),
                onDragUpdate: _dragUpdate,
                onDragEnd: (_) => _dragEnd(),
                feedback: _VolumeDragFeedback(volume: volume),
                child: Tooltip(
                  message: tr('Faire glisser {name}', {'name': volume.name}),
                  child: MouseRegion(
                    cursor: enabled
                        ? SystemMouseCursors.grab
                        : SystemMouseCursors.basic,
                    child: Padding(
                      padding: const EdgeInsets.all(5),
                      child: Icon(
                        Icons.drag_indicator_rounded,
                        size: 19,
                        color: receiving ? accent : muted,
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  receiving
                      ? tr('Déposer ici')
                      : tr('Position {n}', {'n': index + 1}),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontFeatures: tabular,
                    color: receiving ? accent : muted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              _VolumeMoveButton(
                key: ValueKey('dashboard-volume-first-${volume.root}'),
                tooltip: tr('Placer {name} en premier', {'name': volume.name}),
                icon: Icons.vertical_align_top_rounded,
                onPressed: enabled && index > 0
                    ? () => _moveVolume(volumes, volume.id, 0)
                    : null,
              ),
              _VolumeMoveButton(
                key: ValueKey('dashboard-volume-earlier-${volume.root}'),
                tooltip: tr('Avancer {name}', {'name': volume.name}),
                icon: Icons.chevron_left_rounded,
                onPressed: enabled && index > 0
                    ? () => _moveVolume(volumes, volume.id, index - 1)
                    : null,
              ),
              _VolumeMoveButton(
                key: ValueKey('dashboard-volume-later-${volume.root}'),
                tooltip: tr('Reculer {name}', {'name': volume.name}),
                icon: Icons.chevron_right_rounded,
                onPressed: enabled && index < volumes.length - 1
                    ? () => _moveVolume(volumes, volume.id, index + 1)
                    : null,
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _VolumeOrderHint extends StatelessWidget {
  const _VolumeOrderHint({required this.status, required this.error});

  final String? status;
  final bool error;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: accentSoft,
      border: Border.all(color: accent.withValues(alpha: .24)),
      borderRadius: BorderRadius.circular(radiusSm),
    ),
    child: Row(
      children: [
        const Icon(Icons.drag_indicator_rounded, color: accent, size: 17),
        const SizedBox(width: 7),
        Expanded(
          child: Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              Text(
                tr('Fais glisser une carte par sa poignée ou utilise les flèches.'),
                style: const TextStyle(color: foreground, fontSize: 11),
              ),
              if (status case final label?)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    label,
                    style: TextStyle(
                      color: error ? red : accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _VolumeMoveButton extends StatelessWidget {
  const _VolumeMoveButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    onPressed: onPressed,
    tooltip: tooltip,
    icon: Icon(icon, size: 18),
    style: IconButton.styleFrom(
      minimumSize: const Size.square(30),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: EdgeInsets.zero,
      foregroundColor: foreground,
      disabledForegroundColor: disabledText.withValues(alpha: .4),
    ),
  );
}

class _VolumeDragFeedback extends StatelessWidget {
  const _VolumeDragFeedback({required this.volume});

  final _MountedVolume volume;

  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: const Offset(13, 13),
    child: TweenAnimationBuilder<double>(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : motionFast,
      curve: motionCurve,
      tween: Tween(begin: .94, end: 1),
      builder: (_, scale, child) => Transform.scale(
        scale: scale,
        alignment: Alignment.topLeft,
        child: child,
      ),
      child: Material(
        color: raised,
        elevation: 12,
        shadowColor: Colors.black,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          side: const BorderSide(color: accent),
        ),
        child: Padding(
          padding: const EdgeInsets.all(9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              iconBadge(volume.type.$1, accent, size: 29),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 178),
                child: Text(
                  volume.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: foreground,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              const Icon(Icons.open_with_rounded, size: 15, color: accent),
            ],
          ),
        ),
      ),
    ),
  );
}

class _MountedVolume {
  _MountedVolume(Json row)
    : root = _name(row['root']),
      label = _name(row['label']),
      filesystem = _name(row['filesystem']),
      kind = _name(row['type']),
      mounts = row['mounts'] is List
          ? (row['mounts'] as List).whereType<String>().toList()
          : const [],
      total = _amount(row['total']),
      free = _amount(row['free']);

  final String root;
  final String label;
  final String filesystem;
  final String kind;
  final List<String> mounts;
  final double? total;
  final double? free;

  String get id => root.toLowerCase();

  bool get inspectable =>
      total != null && total! > 0 && free != null && free! <= total!;

  String get name => label.isNotEmpty
      ? label
      : root.isEmpty
      ? tr('Volume du serveur')
      : tr('Volume {root}', {'root': root});

  (IconData, String) get type => switch (kind) {
    'local' => (Icons.storage_rounded, tr('Local')),
    'network' => (Icons.lan_outlined, tr('Réseau')),
    'removable' => (Icons.usb_rounded, tr('Amovible')),
    'optical' => (Icons.album_outlined, tr('Optique')),
    'ram' => (Icons.memory_rounded, tr('Mémoire')),
    _ => (Icons.storage_rounded, ''),
  };

  String get description => [
    if (label.isNotEmpty && root.isNotEmpty) root,
    if (type.$2.isNotEmpty) type.$2,
    if (filesystem.isNotEmpty) filesystem,
  ].join(' · ');

  String get location =>
      [root, ...mounts].where((path) => path.isNotEmpty).join('\n');
}

class _VolumeSummary extends StatelessWidget {
  const _VolumeSummary({
    super.key,
    required this.volume,
    this.receiving = false,
    this.moved = false,
    this.orderControls,
  });

  final _MountedVolume volume;
  final bool receiving;
  final bool moved;
  final Widget? orderControls;

  @override
  Widget build(BuildContext context) {
    final total = volume.total;
    final free = volume.free;
    final fraction = volume.inspectable ? (total! - free!) / total : null;
    final tone = (fraction ?? 0) >= .9 ? warning : blue;
    final occupancy = fraction == null ? null : percent(fraction * 100);
    final name = Text(
      volume.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
    );
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : motionFast,
      curve: motionCurve,
      decoration: BoxDecoration(
        color: receiving
            ? Color.alphaBlend(accent.withValues(alpha: .1), rail)
            : rail,
        border: Border.all(
          color: receiving
              ? accent
              : moved
              ? accent.withValues(alpha: .5)
              : lineSoft,
        ),
        borderRadius: BorderRadius.circular(radiusSm),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(11, 10, 11, 11),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (orderControls case final controls?) ...[
              controls,
              const Divider(height: 9, color: lineSoft),
              const SizedBox(height: 3),
            ],
            Row(
              children: [
                iconBadge(volume.type.$1, tone, size: 31),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (volume.location.isEmpty)
                        name
                      else
                        Tooltip(message: volume.location, child: name),
                      if (volume.description.isNotEmpty)
                        Text(
                          volume.description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: muted, fontSize: 10),
                        ),
                    ],
                  ),
                ),
                if (occupancy != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    occupancy,
                    style: TextStyle(
                      color: tone,
                      fontWeight: FontWeight.w800,
                      fontFeatures: tabular,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            if (fraction != null && total != null && free != null) ...[
              Semantics(
                label: tr('Occupation du disque'),
                value: occupancy,
                excludeSemantics: true,
                child: progress(fraction, tone),
              ),
              const SizedBox(height: 9),
              Wrap(
                spacing: 15,
                runSpacing: 6,
                children: [
                  _VolumeAmount(label: tr('Utilisés'), bytes: total - free),
                  _VolumeAmount(label: tr('Libres'), bytes: free),
                  _VolumeAmount(label: tr('Capacité'), bytes: total),
                ],
              ),
            ] else
              Text(
                tr('Capacité indisponible'),
                style: const TextStyle(color: muted, fontSize: 11),
              ),
          ],
        ),
      ),
    );
  }
}

class _VolumeAmount extends StatelessWidget {
  const _VolumeAmount({required this.label, required this.bytes});

  final String label;
  final double bytes;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: const TextStyle(color: muted, fontSize: 10)),
      Tooltip(
        message: tr('{n} octets', {'n': _quantity(bytes.round())}),
        child: Text(
          diskSpace(bytes),
          style: const TextStyle(
            color: foreground,
            fontSize: 11,
            fontFeatures: tabular,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ],
  );
}

class _CatalogMetric extends StatelessWidget {
  const _CatalogMetric({
    required this.label,
    required this.icon,
    required this.value,
  });

  final String label;
  final IconData icon;
  final int value;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: rail,
      border: Border.all(color: lineSoft),
      borderRadius: BorderRadius.circular(radiusSm),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: subtle, size: 13),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: muted, fontSize: 10),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _quantity(value),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: foreground,
              fontSize: 16,
              fontWeight: FontWeight.w700,
              fontFeatures: tabular,
            ),
          ),
        ],
      ),
    ),
  );
}

class DashboardAccountsPanel extends StatelessWidget {
  const DashboardAccountsPanel({
    super.key,
    required this.controller,
    required this.onOpen,
  });

  final ServerController controller;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final accounts = controller.online && controller.accountsLoaded
        ? controller.accountSummaries
        : const <Json>[];
    final ownerNeeded = controller.online && controller.ownerSetupRequired;
    final hint = switch ((
      controller.online,
      ownerNeeded,
      controller.accountsLoaded,
    )) {
      (false, _, _) => tr('En attente du serveur.'),
      (true, true, _) => tr('Crée le premier compte administrateur.'),
      (true, false, false) => tr('Comptes non disponibles.'),
      _ => tr('Aucun compte enregistré.'),
    };
    return box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _OverviewHeader(
            title: tr('Comptes du foyer'),
            icon: Icons.people_alt_outlined,
            tone: gold,
            actionLabel: ownerNeeded ? tr('Configurer') : tr('Gérer'),
            onOpen: onOpen,
            subtitle: accounts.isEmpty
                ? null
                : accounts.length == 1
                ? tr('{n} profil', {'n': _quantity(accounts.length)})
                : tr('{n} profils', {'n': _quantity(accounts.length)}),
          ),
          const SizedBox(height: 14),
          if (accounts.isEmpty)
            _OverviewState(
              icon: ownerNeeded
                  ? Icons.admin_panel_settings_outlined
                  : Icons.person_outline,
              text: hint,
            )
          else
            DecoratedBox(
              decoration: BoxDecoration(
                color: rail,
                border: Border.all(color: lineSoft),
                borderRadius: BorderRadius.circular(radiusSm),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Column(
                  children: [
                    for (final (index, account)
                        in accounts.take(3).indexed) ...[
                      if (index > 0) const Divider(height: 1, color: lineSoft),
                      _AccountSummary(controller: controller, account: account),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
      padding: 15,
    );
  }
}

class _AccountSummary extends StatelessWidget {
  const _AccountSummary({required this.controller, required this.account});

  final ServerController controller;
  final Json account;

  @override
  Widget build(BuildContext context) {
    final displayName = _name(account['display_name']);
    final username = _name(account['username']);
    final name = displayName.isNotEmpty
        ? displayName
        : username.isNotEmpty
        ? username
        : tr('Compte');
    final role = account['role'] == 'admin'
        ? tr('Administrateur')
        : tr('Membre');
    final access = account['library_access'];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          AccountAvatar(controller: controller, account: account, size: 32),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  role,
                  style: TextStyle(
                    color: account['role'] == 'admin' ? gold : muted,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
          if (access is Map)
            Tooltip(
              message: tr('Bibliothèques accessibles'),
              child: Text(
                tr('{n} accès', {
                  'n': access.values.where((enabled) => enabled == true).length,
                }),
                style: const TextStyle(
                  color: muted,
                  fontSize: 11,
                  fontFeatures: tabular,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _OverviewHeader extends StatelessWidget {
  const _OverviewHeader({
    required this.title,
    required this.icon,
    required this.tone,
    required this.actionLabel,
    required this.onOpen,
    this.subtitle,
    this.extraAction,
  });

  final String title;
  final IconData icon;
  final Color tone;
  final String actionLabel;
  final VoidCallback onOpen;
  final String? subtitle;
  final Widget Function(bool compact)? extraAction;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => Row(
      children: [
        iconBadge(icon, tone, size: 28),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (subtitle case final label?)
                Text(label, style: const TextStyle(color: muted, fontSize: 11)),
            ],
          ),
        ),
        if (extraAction case final action?) action(bounds.maxWidth < 450),
        TextButton(
          onPressed: onOpen,
          style: TextButton.styleFrom(
            foregroundColor: accent,
            textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          child: Text(actionLabel),
        ),
      ],
    ),
  );
}

class _OverviewState extends StatelessWidget {
  const _OverviewState({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 13),
    child: Row(
      children: [
        Icon(icon, size: 17, color: subtle),
        const SizedBox(width: 9),
        Expanded(
          child: Text(text, style: const TextStyle(color: muted, fontSize: 12)),
        ),
      ],
    ),
  );
}

String _name(Object? value) => value is String ? value.trim() : '';

double? _amount(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value.toDouble() : null;

String _quantity(int value) => value.toString().replaceAllMapped(
  RegExp(r'(\d)(?=(\d{3})+$)'),
  (match) => '${match[1]}${RegieLang.isEn ? ',' : '\u202f'}',
);
