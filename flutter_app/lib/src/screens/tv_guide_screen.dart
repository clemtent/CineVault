import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable;
import 'canal_tv_screen.dart' show launchChannel, channelIcon;

/// Guide TV (EPG, DESIGN_SYSTEM §6.21) — grille horaire COMPLÈTE : toutes les chaînes
/// thématiques × le temps. Colonne des chaînes FIGÉE (160, TV 200), règle horaire FIGÉE
/// en haut (synchronisée avec la grille), ligne MAINTENANT accent, blocs focalisables
/// (flèches = programme ou chaîne voisins, OK = fiche puis zapper). Bouton « Maintenant »
/// dans l'en-tête (pas de bouton flottant sur TV). Lisible à 3 m (≥ 13 dp sur TV).
class TvGuideScreen extends StatefulWidget {
  const TvGuideScreen({super.key});
  @override
  State<TvGuideScreen> createState() => _TvGuideScreenState();
}

class _TvGuideScreenState extends State<TvGuideScreen> {
  // Dimensions par format (dp).
  double _hourW(CvFormat f) => f.isTv ? 360 : (f.isTablet ? 300 : 240);
  double _rowH(CvFormat f) => f.isTv ? 88 : 76;
  double _headerH(CvFormat f) => f.isTv ? 48 : 40;
  double _labelW(CvFormat f) => f.isTv ? 200 : (f.isTablet ? 160 : 128);
  double _pps(CvFormat f) => _hourW(f) / 3600.0;

  final ScrollController _sc = ScrollController();       // grille (horizontal)
  final ScrollController _rulerSc = ScrollController();  // règle horaire (suit la grille)
  final ValueNotifier<int> _now = ValueNotifier<int>(DateTime.now().millisecondsSinceEpoch ~/ 1000);
  // Défilement horizontal de la grille : le texte d'un programme commencé hors champ reste
  // collé au bord gauche visible (façon vrai guide TV).
  final ValueNotifier<double> _scrollX = ValueNotifier<double>(0);
  Timer? _tick, _reload;
  Map<String, dynamic> _data = {};
  bool _loading = true;
  bool _failed = false;
  bool _jumped = false;
  int _wStart = 0;   // début de la fenêtre (epoch) — pour recentrer sur « Maintenant »

  @override
  void initState() {
    super.initState();
    _sc.addListener(() {
      _scrollX.value = _sc.offset;
      if (_rulerSc.hasClients && _rulerSc.offset != _sc.offset) {
        _rulerSc.jumpTo(_sc.offset.clamp(0.0, _rulerSc.position.maxScrollExtent));
      }
    });
    _load();
    // L'heure avance sans reconstruire tout l'écran : seuls la ligne MAINTENANT et les
    // états « en cours » écoutent ce ValueNotifier (30 s).
    _tick = Timer.periodic(const Duration(seconds: 30),
        (_) => _now.value = DateTime.now().millisecondsSinceEpoch ~/ 1000);
    _reload = Timer.periodic(const Duration(minutes: 5), (_) => _load(silent: true));
  }

  @override
  void dispose() {
    _tick?.cancel();
    _reload?.cancel();
    _sc.dispose();
    _rulerSc.dispose();
    _now.dispose();
    _scrollX.dispose();
    super.dispose();
  }

  Api? get _api => context.read<AppState>().api;

  Future<void> _load({bool silent = false}) async {
    final api = _api;
    if (api == null) return;
    if (!silent) setState(() { _loading = true; _failed = false; });
    Map<String, dynamic> d = const {};
    try {
      // Fenêtre large : 1 h de passé + 6 h à venir → on voit loin, comme un vrai guide.
      d = await api.tvGuide(back: 3600, fwd: 21600);
    } catch (_) {}
    if (!mounted) return;
    final ok = ((d['channels'] as List?) ?? const []).isNotEmpty;
    // Rechargement silencieux raté → on garde la grille affichée.
    if (silent && !ok) return;
    setState(() { _data = d; _loading = false; _failed = !ok; });
  }

  void _jumpToNow(CvFormat f) {
    if (!_sc.hasClients) return;
    _sc.animateTo(((_now.value - _wStart) * _pps(f) - _hourW(f) / 4).clamp(0.0, _sc.position.maxScrollExtent),
        duration: CvMotion.of(context, CvMotion.slow), curve: CvMotion.inOut);
  }

  String _hhmm(int sec) {
    final dt = DateTime.fromMillisecondsSinceEpoch(sec * 1000);
    if (CvLang.isEn) return cvTime(dt);
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  // Titre du programme qui passe MAINTENANT sur une chaîne.
  String _onNowTitle(Map<String, dynamic> c, int now) {
    for (final p in (c['programs'] as List? ?? const [])) {
      final s = (p['start'] as num?)?.toInt() ?? 0;
      final e = (p['end'] as num?)?.toInt() ?? 0;
      if (s <= now && now < e) return '${p['title'] ?? ''}';
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final channels = (_data['channels'] as List?) ?? const [];
    return CvPage(
      title: tr('Guide TV'),
      subtitle: channels.isEmpty ? null : tr('{n} chaînes', {'n': channels.length}),
      actions: [
        if (!_loading && channels.isNotEmpty)
          CvButton.secondary(label: tr('Maintenant'), icon: Icons.my_location_rounded, size: CvButtonSize.sm,
              onPressed: () => _jumpToNow(f)),
        CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Actualiser'), round: false, onPressed: _load),
      ],
      body: _loading
          ? Padding(
              padding: EdgeInsets.symmetric(horizontal: CvSpace.gutter(f)),
              child: const SingleChildScrollView(child: CvSkeletonList(rows: 8, leading: 120)),
            )
          : (_failed || channels.isEmpty)
              ? CvError(
                  title: tr('Guide indisponible'),
                  message: tr('Le programme des chaînes ne répond pas pour le moment.'),
                  onRetry: _load,
                )
              : _grid(channels, f),
    );
  }

  Widget _grid(List channels, CvFormat f) {
    // Fenêtre = min start → max end sur toutes les chaînes.
    int wStart = 1 << 62, wEnd = 0;
    for (final c in channels) {
      for (final p in (c['programs'] as List? ?? const [])) {
        final s = (p['start'] as num?)?.toInt() ?? 0;
        final e = (p['end'] as num?)?.toInt() ?? 0;
        if (s < wStart) wStart = s;
        if (e > wEnd) wEnd = e;
      }
    }
    if (wEnd <= wStart) {
      return CvEmpty(icon: Icons.view_timeline_outlined, title: tr('Guide vide'),
          message: tr('Aucun programme dans la fenêtre horaire.'));
    }
    _wStart = wStart;
    final pps = _pps(f);
    final totalW = (wEnd - wStart) * pps;
    final rowH = _rowH(f), headerH = _headerH(f), labelW = _labelW(f);

    // Positionne « maintenant » près du bord gauche (une fois).
    if (!_jumped) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _sc.hasClients) {
          _sc.jumpTo(((_now.value - wStart) * pps - _hourW(f) / 4).clamp(0.0, _sc.position.maxScrollExtent));
          _jumped = true;
        }
      });
    }

    // Programme EN COURS de la 1ʳᵉ chaîne : focus initial sur TV.
    String? firstLiveKey;
    if (f.isTv && channels.isNotEmpty) {
      final c0 = channels.first as Map;
      for (final p in (c0['programs'] as List? ?? const [])) {
        final s = (p['start'] as num?)?.toInt() ?? 0, e = (p['end'] as num?)?.toInt() ?? 0;
        if (s <= _now.value && _now.value < e) { firstLiveKey = '${c0['id']}@$s'; break; }
      }
    }

    return Column(children: [
      // ── RÈGLE HORAIRE FIGÉE (suit la grille horizontalement) ──
      SizedBox(
        height: headerH,
        child: Row(children: [
          Container(
            width: labelW,
            height: headerH,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: CvColors.surface1,
              border: Border(bottom: BorderSide(color: CvColors.stroke2), right: BorderSide(color: CvColors.stroke1)),
            ),
            child: ValueListenableBuilder<int>(
              valueListenable: _now,
              builder: (_, now, __) => Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                const Icon(Icons.schedule_rounded, size: CvSizes.iconSm, color: CvColors.accent),
                const SizedBox(width: CvSpace.s1),
                Text(_hhmm(now), style: CvType.label(f).copyWith(color: CvColors.accent,
                    fontFeatures: const [FontFeature.tabularFigures()])),
              ]),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              controller: _rulerSc,
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              child: SizedBox(
                width: totalW < 1 ? 1 : totalW,
                height: headerH,
                child: Stack(clipBehavior: Clip.hardEdge, children: [
                  Positioned.fill(child: ValueListenableBuilder<int>(
                      valueListenable: _now, builder: (_, now, __) => _timeHeader(wStart, wEnd, f, now))),
                  ValueListenableBuilder<int>(
                    valueListenable: _now,
                    builder: (_, now, __) {
                      final x = (now - wStart) * pps;
                      return Positioned(
                        left: (x - 44).clamp(0.0, totalW),
                        top: (headerH - CvSizes.badgeHeight(f)) / 2,
                        child: Container(
                          height: CvSizes.badgeHeight(f),
                          padding: const EdgeInsets.symmetric(horizontal: CvSizes.badgePadX),
                          alignment: Alignment.center,
                          decoration: const BoxDecoration(color: CvColors.accent, borderRadius: CvRadius.brXs),
                          child: Text(tr('MAINTENANT'), style: CvType.badge(f).copyWith(color: CvColors.accentInk)),
                        ),
                      );
                    },
                  ),
                ]),
              ),
            ),
          ),
        ]),
      ),
      // ── GRILLE : colonne des chaînes figée + programmes défilants ──
      Expanded(
        child: SingleChildScrollView(
          padding: EdgeInsets.only(bottom: MediaQuery.viewPaddingOf(context).bottom + CvSpace.s12),
          child: SizedBox(
            height: channels.length * rowH,
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: labelW,
                child: Column(children: [
                  for (final c in channels) _channelLabel(Map<String, dynamic>.from(c as Map), f),
                ]),
              ),
              Expanded(
                child: FocusTraversalGroup(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    controller: _sc,
                    clipBehavior: Clip.hardEdge,
                    child: SizedBox(
                      width: totalW < 1 ? 1 : totalW,
                      height: channels.length * rowH,
                      child: Stack(children: [
                        Column(children: [
                          for (final c in channels)
                            _channelRow(Map<String, dynamic>.from(c as Map), wStart, f, firstLiveKey),
                        ]),
                        // Ligne MAINTENANT (2 dp accent), seule à suivre l'horloge.
                        ValueListenableBuilder<int>(
                          valueListenable: _now,
                          builder: (_, now, __) => Positioned(
                            left: (now - wStart) * pps - 1,
                            top: 0,
                            bottom: 0,
                            child: const IgnorePointer(child: SizedBox(width: 2, child: ColoredBox(color: CvColors.accent))),
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _channelLabel(Map<String, dynamic> c, CvFormat f) {
    return SizedBox(
      height: _rowH(f),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: CvColors.surface1,
          border: Border(bottom: BorderSide(color: CvColors.stroke1), right: BorderSide(color: CvColors.stroke1)),
        ),
        child: CvFocusable(
          onTap: () => _tune(c),
          focusScale: 1.0,
          showRing: false,
          halo: false,
          radius: 0,
          semanticLabel: tr('Regarder {name}', {'name': trIf((c['label'] ?? '').toString())}),
          builder: (ctx, focused) {
            final inv = focused && f.isTv;
            final fg = inv ? CvColors.ctaInk : CvColors.text1;
            return Container(
              color: inv ? CvColors.cta : (focused ? CvColors.surface3 : Colors.transparent),
              padding: const EdgeInsets.symmetric(horizontal: CvSpace.s3),
              child: Row(children: [
                Icon(channelIcon(c), size: f.isTv ? CvSizes.iconLg : CvSizes.iconMd, color: inv ? CvColors.ctaInk : CvColors.text2),
                const SizedBox(width: CvSpace.s2),
                Expanded(
                  child: ValueListenableBuilder<int>(
                    valueListenable: _now,
                    builder: (_, now, __) {
                      final onNow = _onNowTitle(c, now);
                      return Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(trIf((c['label'] ?? '').toString()), maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: CvType.label(f).copyWith(color: fg)),
                        if (onNow.isNotEmpty)
                          Text(onNow, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: CvType.caption(f).copyWith(color: inv ? CvColors.ctaInk : CvColors.text2)),
                      ]);
                    },
                  ),
                ),
              ]),
            );
          },
        ),
      ),
    );
  }

  Widget _timeHeader(int wStart, int wEnd, CvFormat f, int now) {
    // Repères toutes les 30 min ; l'heure PILE est mise en avant. Une heure qui tomberait
    // sous la pastille MAINTENANT n'est pas écrite (pas de texte superposé).
    final pps = _pps(f);
    final nowX = (now - wStart) * pps;
    final marks = <Widget>[];
    var t = wStart - (wStart % 1800) + 1800;
    while (t < wEnd) {
      final x = (t - wStart) * pps;
      final onHour = (t % 3600) == 0;
      if (x > nowX - 100 && x < nowX + 64) { t += 1800; continue; }
      marks.add(Positioned(
        left: x + CvSpace.s1,
        top: 0,
        bottom: 0,
        child: Center(
          child: Text(_hhmm(t),
              style: (onHour ? CvType.label(f) : CvType.caption(f)).copyWith(
                  color: onHour ? CvColors.text1 : CvColors.text2,
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ),
      ));
      marks.add(Positioned(left: x, bottom: 0, child: Container(width: 1, height: onHour ? 12 : 6,
          color: onHour ? CvColors.stroke3 : CvColors.stroke2)));
      t += 1800;
    }
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: CvColors.surface1,
        border: Border(bottom: BorderSide(color: CvColors.stroke2)),
      ),
      child: Stack(children: marks),
    );
  }

  Widget _channelRow(Map<String, dynamic> c, int wStart, CvFormat f, String? firstLiveKey) {
    final progs = (c['programs'] as List?) ?? const [];
    return RepaintBoundary(
      child: Container(
        height: _rowH(f),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: CvColors.stroke1))),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (final pr in progs)
              _programBlock(c, Map<String, dynamic>.from(pr as Map), wStart, f, firstLiveKey),
          ],
        ),
      ),
    );
  }

  Widget _programBlock(Map<String, dynamic> c, Map<String, dynamic> p, int wStart, CvFormat f, String? firstLiveKey) {
    final s = (p['start'] as num?)?.toInt() ?? 0;
    final e = (p['end'] as num?)?.toInt() ?? 0;
    final pps = _pps(f);
    final w = ((e - s) * pps - CvSpace.s1).clamp(28.0, 100000.0);
    final poster = '${p['poster_path'] ?? ''}';
    final inset = CvSpace.s1 + 2;
    return Positioned(
      left: (s - wStart) * pps + CvSpace.s1 / 2,
      top: inset,
      height: _rowH(f) - inset * 2,
      width: w,
      child: ValueListenableBuilder<int>(
        valueListenable: _now,
        builder: (context, now, _) {
          final live = s <= now && now < e;
          final past = e <= now;
          final showThumb = live && w >= 140 && poster.isNotEmpty;   // affiche sur le programme EN COURS
          return CvFocusable(
            onTap: () => _showProgramSheet(c, p),
            autofocus: firstLiveKey != null && firstLiveKey == '${c['id']}@$s',
            radius: CvRadius.sm,
            focusScale: 1.0,
            halo: false,
            semanticLabel: '${p['title'] ?? ''}, ${tr('{a} à {b}', {'a': _hhmm(s), 'b': _hhmm(e)})}',
            // Programme EN COURS : surface-3 + barre accent 3 dp à gauche (dessinée à part :
            // une bordure d'un seul côté est incompatible avec des coins arrondis).
            child: ClipRRect(
              borderRadius: CvRadius.brSm,
              child: ColoredBox(
                color: live ? CvColors.surface3 : CvColors.surface2,
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (live) const SizedBox(width: 3, child: ColoredBox(color: CvColors.accent)),
                  Expanded(
                    child: ValueListenableBuilder<double>(
                      valueListenable: _scrollX,
                      builder: (_, x, child) {
                        final left = (s - wStart) * pps + CvSpace.s1 / 2;
                        final shift = (x - left).clamp(0.0, w > 96 ? w - 96 : 0.0);
                        return Padding(
                          padding: EdgeInsets.fromLTRB(CvSpace.s2 + shift, CvSpace.s1, CvSpace.s2, CvSpace.s1),
                          child: child,
                        );
                      },
                      child: Row(children: [
                if (showThumb) ...[
                  ClipRRect(
                    borderRadius: CvRadius.brXs,
                    child: AspectRatio(aspectRatio: 2 / 3, child: CachedNetworkImage(
                      imageUrl: _api?.imageUrl(poster, size: 'w185') ?? '', fit: BoxFit.cover,
                      memCacheWidth: decodeCap(context, 48),
                      errorWidget: (a, b, cc) => const ColoredBox(color: CvColors.surface2))),
                  ),
                  const SizedBox(width: CvSpace.s2),
                ],
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text('${p['title'] ?? ''}',
                      maxLines: f.isTv ? 1 : 2, overflow: TextOverflow.ellipsis,
                      style: (f.isTv ? CvType.title(f) : CvType.label(f)).copyWith(
                          color: past ? CvColors.text3 : CvColors.text1, height: 1.15)),
                  const SizedBox(height: 2),
                  Text(live
                          ? '${_hhmm(s)} – ${_hhmm(e)} · ${tr('reste {m} min', {'m': ((e - now) / 60).ceil()})}'
                          : '${_hhmm(s)} – ${_hhmm(e)}',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: CvType.caption(f).copyWith(color: past ? CvColors.text3 : CvColors.text2,
                          fontFeatures: const [FontFeature.tabularFigures()])),
                ])),
              ]),
                    ),
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );
  }

  // Fiche d'un programme : affiche, chaîne, horaire, année, note, durée, synopsis
  // + bouton pour zapper sur la chaîne (en cours = comme une vraie télé).
  void _showProgramSheet(Map<String, dynamic> c, Map<String, dynamic> p) {
    final s = (p['start'] as num?)?.toInt() ?? 0;
    final e = (p['end'] as num?)?.toInt() ?? 0;
    final now = _now.value;
    final live = s <= now && now < e;
    final past = e <= now;
    final poster = '${p['poster_path'] ?? ''}';
    final year = (p['year'] as num?)?.toInt() ?? 0;
    final note = (p['vote_average'] as num?)?.toDouble() ?? 0;
    final runtime = (p['runtime'] as num?)?.toInt() ?? 0;
    final overview = '${p['overview'] ?? ''}';
    CvSheet.show<void>(
      context,
      builder: (ctx) {
        final f = CvTokens.of(ctx).format;
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: CvRadius.brSm,
              child: SizedBox(width: 88, height: 132, child: poster.isNotEmpty
                  ? CachedNetworkImage(imageUrl: _api?.imageUrl(poster) ?? '', fit: BoxFit.cover,
                      memCacheWidth: decodeCap(ctx, 88), errorWidget: (a, b, cc) => const ColoredBox(color: CvColors.surface2))
                  : const ColoredBox(color: CvColors.surface2,
                      child: Center(child: Icon(Icons.movie_outlined, color: CvColors.text3)))),
            ),
            const SizedBox(width: CvSpace.s4),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(channelIcon(c), size: CvSizes.iconSm, color: CvColors.text2),
                const SizedBox(width: CvSpace.s1),
                Expanded(child: Text(trIf((c['label'] ?? '').toString()), maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: CvType.caption(f).copyWith(color: CvColors.text2))),
              ]),
              const SizedBox(height: CvSpace.s1),
              Text('${p['title'] ?? ''}', maxLines: 3, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
              const SizedBox(height: CvSpace.s2),
              Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s1, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (live) CvStatusPill(CvLang.isEn ? 'On now' : 'En cours', tone: CvTone.accent)
                else if (past) CvStatusPill(tr('Déjà passé'))
                else CvStatusPill(tr('À {t}', {'t': _hhmm(s)}), tone: CvTone.neutral),
                Text('${_hhmm(s)} – ${_hhmm(e)}', style: CvType.caption(f).copyWith(color: CvColors.text2)),
                if (year > 0) Text('$year', style: CvType.caption(f).copyWith(color: CvColors.text2)),
                if (note > 0) Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.star_rounded, color: CvColors.gold, size: CvSizes.iconSm),
                  const SizedBox(width: 2),
                  Text(note.toStringAsFixed(1), style: CvType.caption(f).copyWith(color: CvColors.text2)),
                ]),
                if (runtime > 0) Text('$runtime min', style: CvType.caption(f).copyWith(color: CvColors.text2)),
              ]),
            ])),
          ]),
          if (overview.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s4),
            Text(overview, maxLines: 5, overflow: TextOverflow.ellipsis,
                style: CvType.body(f).copyWith(color: CvColors.text2)),
          ],
          const SizedBox(height: CvSpace.s6),
          CvButton.play(
            label: live ? tr('Regarder en direct') : tr('Zapper sur la chaîne'),
            icon: live ? Icons.live_tv_rounded : Icons.tv_rounded,
            expand: true,
            autofocus: true,
            onPressed: () { Navigator.of(ctx).pop(); _tune(c); },
          ),
          if (!live) Padding(
            padding: const EdgeInsets.only(top: CvSpace.s2),
            child: Text(tr('Tu arriveras en cours de programme, comme sur une vraie télé.'),
                textAlign: TextAlign.center, style: CvType.caption(f).copyWith(color: CvColors.text3)),
          ),
        ]);
      },
    );
  }

  void _tune(Map<String, dynamic> c) => launchChannel(context,
      kind: '${c['kind']}', value: '${c['value']}', label: '${c['label']}');
}
