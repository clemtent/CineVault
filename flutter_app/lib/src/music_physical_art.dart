import 'dart:math' as math;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'i18n.dart';
import 'theme.dart';

/// Les éditions connues déterminent les choix proposés. Une pochette locale sert
/// de repli visuel, sans être présentée comme un scan du disque original.
class MusicPhysicalEdition {
  const MusicPhysicalEdition(this.data);
  final Map<String, dynamic> data;

  List<String> get formats => [
    for (final kind in const ['vinyl', 'cd'])
      if ((data['editions'] is Map &&
              data['editions'][kind] is Map &&
              data['editions'][kind]['status'] == 'found') ||
          (data['status'] == 'found' && data['media_type'] == kind))
        kind,
  ];

  String get preferred => formats.contains(data['selected_format'])
      ? '${data['selected_format']}'
      : formats.contains(data['media_type'])
      ? '${data['media_type']}'
      : formats.firstOrNull ?? 'cd';

  Map<String, dynamic> selected(String kind) {
    final editions = data['editions'];
    return editions is Map && editions[kind] is Map
        ? {...data, ...Map<String, dynamic>.from(editions[kind])}
        : data;
  }

  String art(String kind, String role) {
    final artwork = selected(kind)['artwork'];
    final item = artwork is Map ? artwork[role] : null;
    final path = item is Map ? '${item['url'] ?? ''}' : '';
    return RegExp(
          r'^/api/music/edition-art/[0-9a-f]{64}(?:-surface)?$',
        ).hasMatch(path)
        ? path
        : '';
  }
}

/// Version immobile et peu coûteuse pour les grilles virtualisées. L'album ouvert
/// et le lecteur utilisent le boîtier animé, pas des dizaines de moteurs par grille.
class MusicSleeveThumbnail extends StatelessWidget {
  const MusicSleeveThumbnail({
    super.key,
    required this.cover,
    this.vinyl = false,
  });
  final Widget cover;
  final bool vinyl;
  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (vinyl)
        const Positioned(
          right: 0,
          top: 6,
          bottom: 6,
          width: 48,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Color(0xff17191b),
              border: Border.fromBorderSide(
                BorderSide(color: Color(0xff55534c)),
              ),
            ),
          ),
        )
      else
        const DecoratedBox(
          decoration: BoxDecoration(
            color: Color(0xff1d252b),
            border: Border.fromBorderSide(BorderSide(color: Color(0xff84919b))),
            borderRadius: BorderRadius.all(Radius.circular(3)),
          ),
        ),
      Padding(
        padding: EdgeInsets.fromLTRB(vinyl ? 1 : 10, 3, vinyl ? 14 : 3, 3),
        child: cover,
      ),
      if (!vinyl)
        const Positioned(
          left: 2,
          top: 3,
          bottom: 3,
          width: 6,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  Color(0xffa4afb6),
                  Color(0xff172028),
                  Color(0xff687680),
                ],
              ),
            ),
          ),
        ),
      const _CaseShine(),
    ],
  );
}

/// Une requête par album ouvert, partagée avec le lecteur. Aucun appel par carte
/// du catalogue ; cache borné et réponses provisoires réessayées à la réouverture.
class MusicPhysicalCache {
  static final _values =
      <String, ({DateTime until, MusicPhysicalEdition value})>{};
  static final _pending = <String, Future<MusicPhysicalEdition>>{};
  static final _choices = <String, String>{};
  static final choicesChanged = ValueNotifier<int>(0);
  static MusicPhysicalEdition? peek(Api api, String id, String albumKey) =>
      _values[_key(api, id, albumKey)]?.value;
  static String _key(Api api, String id, String albumKey) =>
      '${Object.hash(api.baseUrl, api.token)}|${albumKey.isEmpty ? id : albumKey}';
  static String? choice(Api api, String id, String albumKey) =>
      _choices[_key(api, id, albumKey)];
  static void choose(Api api, String id, String albumKey, String kind) {
    _choices[_key(api, id, albumKey)] = kind;
    while (_choices.length > 128) {
      _choices.remove(_choices.keys.first);
    }
    choicesChanged.value++;
  }

  static Future<MusicPhysicalEdition> load(
    Api api,
    String id,
    String albumKey,
  ) {
    final cacheKey = _key(api, id, albumKey);
    final hit = _values[cacheKey];
    if (hit != null && hit.until.isAfter(DateTime.now())) {
      return Future.value(hit.value);
    }
    return _pending.putIfAbsent(cacheKey, () async {
      try {
        final query = Uri(
          queryParameters: {
            if (id.isNotEmpty && !id.startsWith('local:')) 'ids': id,
            if (albumKey.isNotEmpty) 'keys': albumKey,
          },
        ).query;
        if (query.isEmpty) return const MusicPhysicalEdition({});
        final result = await api.webMediaRequest(
          'GET',
          '/api/music/vinyl-appearance?$query',
          null,
        );
        final albums = result is Map ? result['albums'] : null;
        final items = result is Map ? result['items'] : null;
        final raw =
            (albums is Map ? albums[albumKey] : null) ??
            (items is Map ? items[id] : null);
        final value = MusicPhysicalEdition(
          raw is Map ? Map<String, dynamic>.from(raw) : {},
        );
        final provisional =
            value.data['status'] != 'found' ||
            value.data['artwork_status'] == 'pending';
        _values[cacheKey] = (
          until: DateTime.now().add(Duration(seconds: provisional ? 30 : 3600)),
          value: value,
        );
        while (_values.length > 128) {
          _values.remove(_values.keys.first);
        }
        return value;
      } catch (_) {
        return const MusicPhysicalEdition({});
      } finally {
        _pending.remove(cacheKey);
      }
    });
  }
}

class MusicPhysicalArt extends StatefulWidget {
  const MusicPhysicalArt({
    super.key,
    required this.cover,
    this.api,
    this.trackId = '',
    this.albumKey = '',
    this.physical,
    this.playing = false,
    this.controls = true,
  });
  final Widget cover;
  final Api? api;
  final String trackId, albumKey;
  final Map<String, dynamic>? physical;
  final bool playing, controls;

  @override
  State<MusicPhysicalArt> createState() => _MusicPhysicalArtState();
}

class _MusicPhysicalArtState extends State<MusicPhysicalArt>
    with TickerProviderStateMixin {
  late final AnimationController _opening = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 620),
  );
  late final AnimationController _rotation = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 28),
  );
  MusicPhysicalEdition _edition = const MusicPhysicalEdition({});
  String _kind = 'cd';
  bool _open = false, _reduced = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    PerfMode.on.addListener(_motionChanged);
    MusicPhysicalCache.choicesChanged.addListener(_choiceChanged);
    _load();
  }

  @override
  void didUpdateWidget(MusicPhysicalArt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackId != widget.trackId ||
        oldWidget.albumKey != widget.albumKey ||
        oldWidget.api != widget.api) {
      _open = false;
      _opening.value = 0;
      _load();
    }
    _syncRotation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context) || PerfMode.on.value;
    _syncRotation();
  }

  void _motionChanged() {
    if (!mounted) return;
    _reduced = MediaQuery.disableAnimationsOf(context) || PerfMode.on.value;
    if (_reduced) _opening.value = _open ? 1 : 0;
    _syncRotation();
  }

  String _preferred() {
    final saved = widget.api == null
        ? null
        : MusicPhysicalCache.choice(
            widget.api!,
            widget.trackId,
            widget.albumKey,
          );
    return _edition.formats.contains(saved) ? saved! : _edition.preferred;
  }

  void _choiceChanged() {
    if (!mounted || _preferred() == _kind) return;
    setState(() {
      _kind = _preferred();
      _open = false;
      _opening.value = 0;
    });
    _syncRotation();
  }

  void _syncRotation() {
    // Seule la petite couche du disque tourne ; jamais le boîtier ou la liste.
    final rotate =
        widget.playing &&
        _kind == 'vinyl' &&
        !_reduced &&
        TickerMode.of(context);
    if (rotate && !_rotation.isAnimating) _rotation.repeat();
    if (!rotate && _rotation.isAnimating) _rotation.stop();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    _edition = MusicPhysicalEdition(widget.physical ?? {});
    _kind = _preferred();
    if (widget.api == null) return;
    final value = await MusicPhysicalCache.load(
      widget.api!,
      widget.trackId,
      widget.albumKey,
    );
    if (!mounted || generation != _generation) return;
    setState(() {
      if (value.formats.isNotEmpty || _edition.formats.isEmpty) {
        _edition = value;
      }
      _kind = _preferred();
    });
    _syncRotation();
  }

  void _setOpen(bool value) {
    setState(() => _open = value);
    if (_reduced) {
      _opening.value = value ? 1 : 0;
    } else {
      _opening.animateTo(value ? 1 : 0, curve: Curves.easeInOutCubic);
    }
  }

  Widget _image(String role, {bool circle = false}) {
    final path = _edition.art(_kind, role);
    final api = widget.api;
    final image = path.isEmpty || api == null
        ? widget.cover
        : CachedNetworkImage(
            imageUrl: Api.ensureTk(api.fullUrl(path), token: api.token),
            fit: BoxFit.cover,
            memCacheWidth: decodeCap(context, 300, maxCap: 900),
            placeholder: (_, __) => widget.cover,
            errorWidget: (_, __, ___) => widget.cover,
          );
    // Le boîtier change de taille à chaque image de l'animation. La pochette garde
    // une surface de décodage fixe : aucun nouveau ResizeImage ni flash de repli.
    final surface = FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox.square(dimension: 300, child: image),
    );
    return RepaintBoundary(
      child: circle ? ClipOval(child: surface) : ClipRect(child: surface),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxHeight < 180;
      return Column(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              label: _kind == 'cd'
                  ? (_open ? tr('Fermer le boîtier CD') : tr('Ouvrir le boîtier CD'))
                  : (_open ? tr('Ranger le vinyle') : tr('Sortir le vinyle')),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) => _setOpen(true),
                onExit: (_) => _setOpen(false),
                child: GestureDetector(
                  key: const ValueKey('physical-art-touch'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _setOpen(!_open),
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _opening,
                      builder: (context, _) => LayoutBuilder(
                        builder: (context, box) => _kind == 'vinyl'
                            ? _vinyl(box, _opening.value)
                            : _cd(box, _opening.value),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (widget.controls && !compact)
            SizedBox(
              height:
                  48 *
                  MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6),
              child: Center(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_edition.formats.length > 1)
                        PopupMenuButton<String>(
                          tooltip: tr('Options du support'),
                          icon: const Icon(Icons.more_horiz_rounded),
                          initialValue: _kind,
                          onSelected: (kind) {
                            setState(() {
                              _kind = kind;
                              if (widget.api != null) {
                                MusicPhysicalCache.choose(
                                  widget.api!,
                                  widget.trackId,
                                  widget.albumKey,
                                  kind,
                                );
                              }
                              _open = false;
                              _opening.value = 0;
                            });
                            _syncRotation();
                          },
                          itemBuilder: (_) => [
                            for (final kind in _edition.formats)
                              CheckedPopupMenuItem(
                                value: kind,
                                checked: kind == _kind,
                                child: Text(kind == 'cd' ? 'CD' : tr('Vinyle')),
                              ),
                          ],
                        ),
                      TextButton.icon(
                        onPressed: () => _setOpen(!_open),
                        icon: Icon(
                          _open
                              ? Icons.close_fullscreen_rounded
                              : Icons.open_in_full_rounded,
                          size: 16,
                        ),
                        label: Text(_open ? tr('Fermer') : tr('Ouvrir'), maxLines: 1),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _cd(BoxConstraints box, double t) {
    final w = box.maxWidth, h = box.maxHeight;
    final closed = math.min(w * .77, h * .88);
    final opened = math.min(w / 2.12, h * .88);
    final side = closed + (opened - closed) * t;
    final x = (w - side) / 2 + side * .47 * t;
    final y = (h - side) / 2;
    final border = Border.all(color: const Color(0xff8b9aa5), width: 1.3);
    final inside = t >= .5 / .94;
    final innerRole = _edition.art(_kind, 'liner').isNotEmpty
        ? 'liner'
        : _edition.art(_kind, 'back').isNotEmpty
        ? 'back'
        : 'front';
    final lidFace = Transform(
      alignment: Alignment.center,
      transform: Matrix4.rotationY(inside ? math.pi : 0),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(side * .07, 3, 3, 3),
            // Les deux faces restent montées, y compris au passage de la charnière.
            child: IndexedStack(
              index: inside ? 1 : 0,
              sizing: StackFit.expand,
              children: [_image('front'), _image(innerRole)],
            ),
          ),
          const _CaseShine(),
          Positioned(
            left: 2,
            top: 0,
            bottom: 0,
            width: side * .05,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Color(0xff6f7f8a),
                    Color(0xff111820),
                    Color(0xff80919d),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    final tray = Positioned(
      key: const ValueKey('cd-tray-layer'),
      left: x,
      top: y,
      width: side,
      height: side,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xff161c22),
          border: border,
          borderRadius: BorderRadius.circular(3),
          boxShadow: const [
            BoxShadow(
              color: Color(0x65000000),
              blurRadius: 12,
              offset: Offset(1, 6),
            ),
          ],
        ),
        child: Padding(
          padding: EdgeInsets.all(side * .055),
          child: Stack(
            fit: StackFit.expand,
            children: [
              const DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Color(0xff080b10),
                ),
              ),
              Padding(padding: const EdgeInsets.all(3), child: _disc(cd: true)),
            ],
          ),
        ),
      ),
    );
    final lid = Positioned(
      key: const ValueKey('cd-lid-layer'),
      left: x,
      top: y,
      width: side,
      height: side,
      child: Transform(
        alignment: Alignment.centerLeft,
        transform: Matrix4.identity()
          ..setEntry(3, 2, .00065)
          ..rotateY(t * math.pi * .94),
        child: DecoratedBox(
          key: const ValueKey('cd-hinged-lid'),
          decoration: BoxDecoration(
            color: const Color(0xff18212a),
            border: border,
            borderRadius: BorderRadius.circular(3),
          ),
          child: lidFace,
        ),
      ),
    );
    // Une fois passé derrière la charnière, le couvercle est peint avant le
    // plateau : il ne traverse plus le CD. Sa face intérieure regarde l'utilisateur.
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: inside ? [lid, tray] : [tray, lid],
    );
  }

  Widget _vinyl(BoxConstraints box, double t) {
    final w = box.maxWidth, h = box.maxHeight;
    final side = math.min(w * (.76 - .16 * t), h * .88);
    final x = (w - side * (1 + .58 * t)) / 2, y = (h - side) / 2;
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        Positioned(
          left: x + side * (.09 + .50 * t),
          top: y + side * .02,
          width: side * .96,
          height: side * .96,
          child: RotationTransition(turns: _rotation, child: _disc(cd: false)),
        ),
        Positioned(
          left: x,
          top: y,
          width: side,
          height: side,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xff696663)),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x65000000),
                  blurRadius: 10,
                  offset: Offset(2, 6),
                ),
              ],
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [_image('front'), const _CaseShine()],
            ),
          ),
        ),
      ],
    );
  }

  Widget _disc({required bool cd}) {
    final hasScan = _edition.art(_kind, 'medium').isNotEmpty;
    final raw = _edition.selected(_kind);
    final artwork = raw['artwork'];
    final medium = artwork is Map ? artwork['medium'] : null;
    final full =
        cd || (hasScan && !(medium is Map && medium['layout'] == 'label'));
    final colors = raw['colors'];
    final hex = colors is List && colors.isNotEmpty ? '${colors.first}' : '';
    final color = RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(hex)
        ? Color(int.parse('ff${hex.substring(1)}', radix: 16))
        : const Color(0xff141518);
    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: cd ? const Color(0xffb4bac2) : color,
            border: Border.all(
              color: cd ? const Color(0xffd5e0e8) : const Color(0xff56534e),
              width: 1.4,
            ),
          ),
        ),
        if (full)
          Padding(
            padding: const EdgeInsets.all(2.5),
            child: _image(hasScan ? 'medium' : 'front', circle: true),
          )
        else ...[
          const CustomPaint(painter: _RecordGrooves()),
          FractionallySizedBox(
            widthFactor: .34,
            heightFactor: .34,
            child: _image(hasScan ? 'medium' : 'front', circle: true),
          ),
        ],
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(
                colors: [
                  Colors.transparent,
                  Colors.white.withValues(alpha: .20),
                  Colors.transparent,
                  Colors.white.withValues(alpha: .10),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
        Center(
          child: FractionallySizedBox(
            widthFactor: cd ? .15 : .055,
            heightFactor: cd ? .15 : .055,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xff121820),
                border: Border.all(color: const Color(0xff9da8ad), width: 2),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    PerfMode.on.removeListener(_motionChanged);
    MusicPhysicalCache.choicesChanged.removeListener(_choiceChanged);
    _opening.dispose();
    _rotation.dispose();
    super.dispose();
  }
}

class _CaseShine extends StatelessWidget {
  const _CaseShine();
  @override
  Widget build(BuildContext context) => const IgnorePointer(
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0x30ffffff),
            Color(0x00ffffff),
            Color(0x00ffffff),
            Color(0x25ffffff),
            Color(0x00ffffff),
          ],
          stops: [0, .12, .61, .64, 1],
        ),
      ),
    ),
  );
}

class _RecordGrooves extends CustomPainter {
  const _RecordGrooves();
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero), radius = size.shortestSide / 2;
    final paint = Paint()
      ..color = const Color(0x22c8c5bb)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .5;
    for (var r = radius * .40; r < radius * .97; r += 2.2) {
      canvas.drawCircle(center, r, paint);
    }
  }

  @override
  bool shouldRepaint(_RecordGrooves oldDelegate) => false;
}
