import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_cards.dart' show LandscapeCard;
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable;
import 'live_recordings.dart';
import 'live_tv_guide_screen.dart';
import 'player_screen.dart';

/// Change dès que « Mes chaînes » change (ici ou dans le guide) : l'accueil se relit.
final ValueNotifier<int> liveFavsRevision = ValueNotifier<int>(0);

/// Émission « en cours » / « ensuite » d'une chaîne (null si le guide ne la connaît pas).
Map<String, dynamic>? liveProgram(Map ch, String key) {
  final p = ch[key];
  if (p is Map && '${p['title'] ?? ''}'.isNotEmpty) return Map<String, dynamic>.from(p);
  return null;
}

num _n(dynamic v) => v is num ? v : 0;

/// « 14 h 05 ».
String liveHm(num sec) {
  final d = DateTime.fromMillisecondsSinceEpoch((sec * 1000).round());
  if (CvLang.isEn) return cvTime(d);
  return '${d.hour} h ${d.minute.toString().padLeft(2, '0')}';
}

/// « reste 25 min » / « reste 1 h 10 ».
String liveLeft(num endSec) {
  final m = ((endSec - DateTime.now().millisecondsSinceEpoch / 1000) / 60).ceil().clamp(1, 100000);
  return m >= 60
      ? tr('reste {h} h {mm}', {'h': m ~/ 60, 'mm': (m % 60).toString().padLeft(2, '0')})
      : tr('reste {m} min', {'m': m});
}

/// Avancement 0..1 de l'émission en cours.
double liveProgress(Map<String, dynamic> cp) {
  final now = DateTime.now().millisecondsSinceEpoch / 1000;
  final span = (_n(cp['end']) - _n(cp['start'])).toDouble();
  return span <= 0 ? 0.0 : ((now - _n(cp['start'])) / span).clamp(0.0, 1.0).toDouble();
}

/// Ouvre une chaîne en direct dans le lecteur.
void playLiveChannel(BuildContext context, Api api, Map ch) {
  Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlayerScreen(
      streamUrl: api.liveTvStreamUrl('${ch['id']}'),
      title: '${ch['name']}',
      isLiveStream: true,
      // Sous-titres de la chaîne (contrat L1) : proposés et activés comme pour un film.
      liveChannelId: '${ch['id']}',
    ),
  ));
}

/// Ajoute / retire une chaîne de « Mes chaînes » (enregistré sur le serveur, par compte).
/// Renvoie le nouvel état, ou null si l'enregistrement a échoué.
Future<bool?> toggleLiveFavorite(BuildContext context, Api api, Map ch, bool isFav) async {
  final ok = await api.setLiveFavorite('${ch['id']}', !isFav);
  if (!context.mounted) return ok ? !isFav : null;
  if (!ok) {
    CvToast.show(context, tr('Impossible d’enregistrer cette chaîne. Réessaie.'), kind: CvToastKind.error);
    return null;
  }
  liveFavsRevision.value++;
  CvToast.show(
      context,
      isFav
          ? tr('{name} retirée de Mes chaînes', {'name': '${ch['name']}'})
          : tr('{name} ajoutée à Mes chaînes', {'name': '${ch['name']}'}),
      icon: isFav ? Icons.star_border_rounded : Icons.star_rounded);
  return !isFav;
}

/// Menu d'une chaîne (appui long / touche Menu de la télécommande).
Future<bool?> showLiveChannelMenu(BuildContext context, Api api, Map ch, bool isFav) async {
  final pick = await CvMenu.show<String>(
    context,
    title: '${ch['name']}',
    hasSelection: false,
    items: [
      CvMenuItem('play', tr('Regarder en direct'), icon: Icons.play_arrow_rounded),
      CvMenuItem('fav', isFav ? tr('Retirer de Mes chaînes') : tr('Ajouter à Mes chaînes'),
          icon: isFav ? Icons.star_border_rounded : Icons.star_rounded),
    ],
  );
  if (pick == null || !context.mounted) return null;
  if (pick.value == 'play') {
    playLiveChannel(context, api, ch);
    return null;
  }
  return toggleLiveFavorite(context, api, ch, isFav);
}

/// Logo d'une chaîne sur surface-2 (repli : icône TV).
class LiveLogo extends StatelessWidget {
  const LiveLogo(this.logo, {super.key, required this.width, required this.height});
  final String logo;
  final double width, height;
  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: height,
        decoration: const BoxDecoration(color: CvColors.surface2, borderRadius: CvRadius.brSm),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(CvSpace.s2),
        child: logo.isNotEmpty
            ? liveImageOverride?.call(logo, BoxFit.contain) ?? CachedNetworkImage(imageUrl: logo, fit: BoxFit.contain,
                memCacheWidth: decodeCap(context, width),
                errorWidget: (a, b, e) => const Icon(Icons.live_tv_rounded, color: CvColors.text3, size: CvSizes.iconLg))
            : const Icon(Icons.live_tv_rounded, color: CvColors.text3, size: CvSizes.iconLg),
      );
}

/// Tests (captures d'écran hors appareil) : remplace le chargement réseau des images.
@visibleForTesting
Widget Function(String url, BoxFit fit)? liveImageOverride;

/// Image d'une émission (URL du guide) en plein cadre ; rien si cassée.
class LiveProgramImage extends StatelessWidget {
  const LiveProgramImage(this.url, {super.key, required this.width, this.fit = BoxFit.cover});
  final String url;
  final double width;
  final BoxFit fit;
  @override
  Widget build(BuildContext context) => liveImageOverride?.call(url, fit) ?? CachedNetworkImage(
        imageUrl: url,
        fit: fit,
        memCacheWidth: decodeCap(context, width),
        fadeInDuration: const Duration(milliseconds: 150),
        placeholder: (a, b) => const ColoredBox(color: CvColors.surface2),
        errorWidget: (a, b, e) => const SizedBox.shrink(),
      );
}

/// Vignette 16:9 de l'émission en cours avec le logo de la chaîne en pastille ;
/// sans image dans le guide = le logo seul (comme avant).
class LiveArt extends StatelessWidget {
  const LiveArt(this.channel, {super.key, required this.width});
  final Map channel;
  final double width;
  @override
  Widget build(BuildContext context) {
    final img = '${liveProgram(channel, 'current_program')?['image'] ?? ''}';
    final logo = '${channel['logo'] ?? ''}';
    final h = width * 9 / 16;
    if (img.isEmpty) return LiveLogo(logo, width: width, height: h);
    return ClipRRect(
      borderRadius: CvRadius.brSm,
      child: SizedBox(
        width: width,
        height: h,
        child: Stack(fit: StackFit.expand, children: [
          // l'image cassée laisse voir le logo en grand dessous
          LiveLogo(logo, width: width, height: h),
          LiveProgramImage(img, width: width),
          if (logo.isNotEmpty)
            Positioned(left: 4, bottom: 4, child: _LogoBadge(logo, width: width * .36)),
        ]),
      ),
    );
  }
}

class _LogoBadge extends StatelessWidget {
  const _LogoBadge(this.logo, {required this.width});
  final String logo;
  final double width;
  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: width * .62,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: const Color(0xC70A0A0C), borderRadius: BorderRadius.circular(4)),
        child: liveImageOverride?.call(logo, BoxFit.contain) ?? CachedNetworkImage(imageUrl: logo, fit: BoxFit.contain, memCacheWidth: decodeCap(context, width),
            errorWidget: (a, b, e) => const SizedBox.shrink()),
      );
}

/// Carte 16:9 d'une chaîne (accueil « Mes chaînes », grilles tablette / TV) : logo,
/// étoile si favorite, barre d'avancement ; dessous le nom et l'émission en cours.
/// Même hauteur qu'une LandscapeCard ([LandscapeCard.extent]).
class LiveChannelCard extends StatelessWidget {
  const LiveChannelCard({super.key, required this.channel, required this.width, required this.isFav,
      required this.onTap, this.onLongPress, this.autofocus = false, this.onFocus});
  final Map channel;
  final double width;
  final bool isFav;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool autofocus;
  final VoidCallback? onFocus;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final cp = liveProgram(channel, 'current_program');
    final img = '${cp?['image'] ?? ''}';
    final logo = '${channel['logo'] ?? ''}';
    final r = CvRadius.card(f);
    return SizedBox(
      width: width,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: CvFocusable(
            onTap: onTap,
            onLongPress: onLongPress,
            autofocus: autofocus,
            radius: r,
            onFocusChange: onFocus == null ? null : (v) { if (v) onFocus!(); },
            semanticLabel: cp == null ? '${channel['name']}' : '${channel['name']}, ${cp['title']}',
            child: Container(
              decoration: BoxDecoration(
                color: CvColors.surface1,
                borderRadius: BorderRadius.circular(r),
                border: Border.all(color: CvColors.stroke1),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(children: [
                Center(child: LiveLogo(logo, width: width * .46, height: width * .3)),
                // image de l'émission en cours, logo de la chaîne en pastille
                if (img.isNotEmpty) ...[
                  Positioned.fill(child: LiveProgramImage(img, width: width)),
                  const Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.center,
                            colors: [Color(0x99000000), Color(0x00000000)]),
                      ),
                    ),
                  ),
                  if (logo.isNotEmpty)
                    Positioned(left: CvSpace.s2, bottom: CvSpace.s2 + 3, child: _LogoBadge(logo, width: width * .24)),
                ],
                if (isFav)
                  const Positioned(top: CvSpace.s2, right: CvSpace.s2,
                      child: Icon(Icons.star_rounded, color: CvColors.gold, size: CvSizes.iconMd)),
                if (cp != null)
                  Positioned(left: 0, right: 0, bottom: 0,
                      child: LinearProgressIndicator(value: liveProgress(cp), minHeight: 3,
                          color: CvColors.progress, backgroundColor: CvColors.stroke1)),
              ]),
            ),
          ),
        ),
        const SizedBox(height: CvSpace.s2),
        Text('${channel['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
        const SizedBox(height: CvSpace.s1 / 2),
        Text(cp != null ? '${cp['title']}' : (channel['group'] == null ? tr('En direct') : trIf(channel['group'].toString())),
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: CvType.caption(f).copyWith(color: cp != null ? CvColors.text1 : CvColors.text2)),
      ]),
    );
  }
}

/// TV EN DIRECT (DESIGN_SYSTEM §6.21) — chaînes IPTV : « Chaînes » (liste téléphone,
/// cartes 16:9 tablette / TV) ou « En ce moment » (une émission par ligne). « Mes chaînes »
/// (étoile, appui long ou touche Menu) en tête, enregistrées par compte sur le serveur
/// (les mêmes que sur le site et sur l'accueil). « Guide TV » = grille chaînes × heures.
class LiveTvScreen extends StatefulWidget {
  const LiveTvScreen({super.key, this.initialMode = 'list'});
  /// Onglet de départ : list | now | rec (Enregistrements).
  final String initialMode;
  @override
  State<LiveTvScreen> createState() => _LiveTvScreenState();
}

const _mine = 'Mes chaînes';

class _LiveTvScreenState extends State<LiveTvScreen> {
  late final Api _api;
  List<Map<String, dynamic>> _channels = [];
  Set<String> _favs = {};
  bool _loading = true;
  String _filter = 'Tous';
  late String _mode = widget.initialMode; // list | now | rec
  Timer? _tick, _reload;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
    // « En cours / Ensuite » : l'avancement se met à jour chaque minute, le guide se relit toutes les 5 min.
    _tick = Timer.periodic(const Duration(seconds: 60), (_) { if (mounted) setState(() {}); });
    _reload = Timer.periodic(const Duration(minutes: 5), (_) => _load(silent: true));
  }

  @override
  void dispose() {
    _tick?.cancel();
    _reload?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    List<dynamic> c = const [];
    List<String>? favs;
    try {
      final r = await Future.wait([_api.liveTvChannels(), _api.liveFavorites()]);
      c = r[0] as List<dynamic>;
      favs = r[1] as List<String>?;
    } catch (_) {}
    if (!mounted) return;
    // Rechargement silencieux raté : on garde la liste déjà affichée.
    setState(() {
      if (!(silent && c.isEmpty)) _channels = [for (final e in c) if (e is Map) Map<String, dynamic>.from(e)];
      if (favs != null) _favs = favs.toSet();
      _loading = false;
    });
  }

  bool _isFav(Map ch) => _favs.contains('${ch['id']}');

  Future<void> _toggle(Map ch) async {
    final on = await toggleLiveFavorite(context, _api, ch, _isFav(ch));
    if (on == null || !mounted) return;
    setState(() => on ? _favs.add('${ch['id']}') : _favs.remove('${ch['id']}'));
  }

  Future<void> _menu(Map ch) async {
    final on = await showLiveChannelMenu(context, _api, ch, _isFav(ch));
    if (on == null || !mounted) return;
    setState(() => on ? _favs.add('${ch['id']}') : _favs.remove('${ch['id']}'));
  }

  void _play(Map ch) => playLiveChannel(context, _api, ch);

  List<String> get _groups {
    final s = <String>{for (final c in _channels) '${c['group'] ?? ''}'}..remove('');
    final order = ['Canada', 'France', 'USA', 'Belgique', 'Suisse', 'Luxembourg', 'Royaume-Uni'];
    final l = s.toList()
      ..sort((a, b) {
        final ia = order.indexOf(a), ib = order.indexOf(b);
        return (ia < 0 ? 99 : ia).compareTo(ib < 0 ? 99 : ib) != 0
            ? (ia < 0 ? 99 : ia).compareTo(ib < 0 ? 99 : ib)
            : a.compareTo(b);
      });
    return ['Tous', if (_channels.any(_isFav)) _mine, ...l];
  }

  /// Chaînes du filtre, favorites d'abord ; en mode « En ce moment », seulement celles
  /// dont l'émission en cours est connue.
  List<Map<String, dynamic>> _filtered() {
    Iterable<Map<String, dynamic>> l = _channels;
    if (_filter == _mine) {
      l = l.where(_isFav);
    } else if (_filter != 'Tous') {
      l = l.where((c) => '${c['group']}' == _filter);
    }
    if (_mode == 'now') l = l.where((c) => liveProgram(c, 'current_program') != null);
    final list = l.toList();
    return [...list.where(_isFav), ...list.where((c) => !_isFav(c))];
  }

  void _openGuide() {
    // le guide a ses propres filtres (langue, pays, Mes chaînes, recherche) : il reçoit
    // toutes les chaînes qui ont un guide, et part du groupe choisi ici
    final chans = _channels
        .where((c) => liveProgram(c, 'current_program') != null || liveProgram(c, 'next_program') != null)
        .toList();
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => LiveTvGuideScreen(
        channels: chans,
        favorites: _favs,
        initialCountry: _filter != 'Tous' && _filter != _mine ? _filter : null,
        initialMine: _filter == _mine,
      ),
    )).then((_) => _load(silent: true));
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    if (_filter != 'Tous' && !_groups.contains(_filter)) _filter = 'Tous';
    final list = _filtered();
    final favCount = list.where(_isFav).length;
    final cols = f.isTv ? 4 : (f.isTablet ? 3 : 1);
    return CvPage(
      title: tr('TV en direct'),
      subtitle: _loading || _channels.isEmpty ? null : tr('{n} chaînes', {'n': _channels.length}),
      actions: [
        if (!_loading && _channels.isNotEmpty)
          CvButton.secondary(label: tr('Guide TV'), icon: Icons.view_timeline_rounded, size: CvButtonSize.sm,
              onPressed: _openGuide),
        CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Actualiser'), round: false,
            onPressed: _loading ? null : _load),
      ],
      slivers: [
        SliverToBoxAdapter(child: _liveHeader(f)),
        if (_loading)
          SliverToBoxAdapter(child: cols == 1 ? const CvSkeletonList(rows: 7, leading: 76) : _gridSkeleton(f, cols))
        else if (_channels.isEmpty)
          SliverToBoxAdapter(
            child: CvError(
              title: tr('Chaînes indisponibles'),
              message: tr('Le serveur ne renvoie aucune chaîne pour le moment. Réessaie dans un instant.'),
              onRetry: _load,
            ),
          )
        else ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: CvSpace.s3),
              child: CvSegmented<String>(
                segments: [
                  CvSegment('list', tr('Chaînes')),
                  CvSegment('now', tr('En ce moment')),
                  CvSegment('rec', tr('Enregistrements')),
                ],
                selected: _mode,
                autofocusSelected: f.isTv,
                onChanged: (m) => setState(() => _mode = m),
              ),
            ),
          ),
          if (_mode == 'rec')
            SliverToBoxAdapter(child: LiveRecordingsPanel(api: _api))
          else ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: CvSpace.s4),
              child: CvSegmented<String>(
                segments: [for (final g in _groups) CvSegment(g, trIf(g))],
                selected: _filter,
                onChanged: (g) => setState(() => _filter = g),
              ),
            ),
          ),
          if (list.isEmpty)
            SliverToBoxAdapter(
              child: CvEmpty(
                icon: Icons.live_tv_rounded,
                title: _mode == 'now' ? tr('Programmes en cours de chargement') : tr('Aucune chaîne'),
                message: _mode == 'now'
                    ? tr('Le guide des émissions se télécharge sur le serveur. Reviens dans une minute.')
                    : tr('Aucune chaîne dans cette catégorie pour le moment.'),
              ),
            )
          else ...[
            if (_mode == 'now')
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: CvSpace.s3),
                  child: Text(tr('Ce qui joue maintenant sur {n} chaînes.', {'n': list.length}),
                      style: CvType.caption(f).copyWith(color: CvColors.text3)),
                ),
              ),
            if (favCount > 0 && _filter != _mine)
              SliverToBoxAdapter(child: CvSectionTitle(tr(_mine), subtitle: '$favCount', padding: const EdgeInsets.only(bottom: CvSpace.s3))),
            ..._body(list.take(favCount).toList(), f, cols),
            if (favCount > 0 && favCount < list.length && _filter != _mine)
              SliverToBoxAdapter(child: CvSectionTitle(_filter == 'Tous' ? tr('Toutes les chaînes') : trIf(_filter),
                  subtitle: '${list.length - favCount}')),
            ..._body(list.skip(favCount).toList(), f, cols),
          ],
          ],
        ],
      ],
    );
  }

  List<Widget> _body(List<Map<String, dynamic>> list, CvFormat f, int cols) {
    if (list.isEmpty) return const [];
    if (_mode == 'now') {
      return [
        SliverList.builder(itemCount: list.length, itemBuilder: (c, i) => _nowRow(list[i], f)),
      ];
    }
    if (cols == 1) {
      return [SliverList.builder(itemCount: list.length, itemBuilder: (c, i) => _row(list[i], f))];
    }
    return [
      SliverLayoutBuilder(builder: (context, c) {
        final gap = CvSpace.cardGap(f);
        final w = (c.crossAxisExtent - gap * (cols - 1)) / cols;
        return SliverPadding(
          padding: const EdgeInsets.only(bottom: CvSpace.s6),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: gap + CvSpace.s2,
              crossAxisSpacing: gap,
              mainAxisExtent: LandscapeCard.extent(context, w),
            ),
            delegate: SliverChildBuilderDelegate(
              (c, i) => LiveChannelCard(
                channel: list[i],
                width: w,
                isFav: _isFav(list[i]),
                onTap: () => _play(list[i]),
                onLongPress: () => _menu(list[i]),
              ),
              childCount: list.length,
            ),
          ),
        );
      }),
    ];
  }

  // « ● EN DIRECT » : point live-text statique, UNE fois dans l'en-tête.
  Widget _liveHeader(CvFormat f) => Padding(
        padding: const EdgeInsets.only(bottom: CvSpace.s3),
        child: Row(children: [
          Container(width: 8, height: 8, decoration: const BoxDecoration(color: CvColors.liveText, shape: BoxShape.circle)),
          const SizedBox(width: CvSpace.s2),
          Text(tr('EN DIRECT'), style: CvType.overline(f).copyWith(color: CvColors.liveText)),
          const SizedBox(width: CvSpace.s2),
          Flexible(
            child: Text(f.isTv ? tr('Appui long sur OK : ajouter à Mes chaînes') : tr('Touche l’étoile pour ajouter à Mes chaînes'),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.caption(f).copyWith(color: CvColors.text2)),
          ),
        ]),
      );

  /// Titre du programme en cours + avancement + « Ensuite … » (rien si le guide ne connaît pas la chaîne).
  Widget? _programBlock(Map<String, dynamic> ch, CvFormat f) {
    final cp = liveProgram(ch, 'current_program');
    if (cp == null) return null;
    final nx = liveProgram(ch, 'next_program');
    final tail = nx != null
        ? '${tr('Ensuite {t}', {'t': liveHm(_n(nx['start']))})} · ${nx['title']}'
        : tr('Jusqu’à {t}', {'t': liveHm(_n(cp['end']))});
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text('${cp['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text1)),
      const SizedBox(height: 3),
      ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LinearProgressIndicator(value: liveProgress(cp), minHeight: 3, color: CvColors.progress, backgroundColor: CvColors.stroke1),
      ),
      const SizedBox(height: 3),
      Text(tail, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text3)),
    ]);
  }

  Widget _star(Map<String, dynamic> ch) {
    final on = _isFav(ch);
    return CvIconButton(
      icon: Icons.star_border_rounded,
      toggled: on,
      toggledIcon: Icons.star_rounded,
      toggledColor: CvColors.gold,
      tooltip: on ? tr('Retirer de Mes chaînes') : tr('Ajouter à Mes chaînes'),
      round: false,
      onPressed: () => _toggle(ch),
    );
  }

  // Téléphone : ligne façon guide (logo + nom + émission + ★).
  Widget _row(Map<String, dynamic> ch, CvFormat f) {
    final prog = _programBlock(ch, f);
    return CvListRow(
      height: prog == null ? 72 : 92,
      radius: CvRadius.sm,
      padding: const EdgeInsets.symmetric(vertical: CvSpace.s1),
      leading: LiveArt(ch, width: 96),
      title: '${ch['name']}',
      subtitle: prog == null ? trIf((ch['group'] ?? '').toString()) : null,
      subtitleWidget: prog,
      trailing: _star(ch),
      onTap: () => _play(ch),
      onLongPress: () => _menu(ch),
    );
  }

  // « En ce moment » : une émission par ligne (titre en grand, résumé, temps restant, la suite).
  Widget _nowRow(Map<String, dynamic> ch, CvFormat f) {
    final cp = liveProgram(ch, 'current_program')!;
    final nx = liveProgram(ch, 'next_program');
    final desc = '${cp['description'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.only(bottom: CvSpace.s2),
      child: CvFocusable(
        onTap: () => _play(ch),
        onLongPress: () => _menu(ch),
        radius: CvRadius.md,
        focusScale: 1.0,
        semanticLabel: '${ch['name']}, ${cp['title']}',
        builder: (ctx, focused) {
          final inv = focused && f.isTv;
          final c1 = inv ? CvColors.ctaInk : CvColors.text1;
          final c2 = inv ? CvColors.ctaInk : CvColors.text2;
          final c3 = inv ? CvColors.ctaInk : CvColors.text3;
          return Container(
            padding: const EdgeInsets.all(CvSpace.s3),
            decoration: BoxDecoration(
              color: inv ? CvColors.cta : (focused ? CvColors.surface2 : CvColors.surface1),
              borderRadius: CvRadius.brMd,
              border: Border.all(color: CvColors.stroke1),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              LiveArt(ch, width: f.isTv ? 176 : (f.isPhone ? 112 : 144)),
              const SizedBox(width: CvSpace.s3),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${ch['name']} · ${liveHm(_n(cp['start']))} – ${liveHm(_n(cp['end']))}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: c3)),
                  const SizedBox(height: 2),
                  Text('${cp['title']}', maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: CvType.title(f).copyWith(color: c1)),
                  if (desc.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(desc, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: c2)),
                  ],
                  const SizedBox(height: CvSpace.s2),
                  Row(children: [
                    SizedBox(
                      width: 140,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(value: liveProgress(cp), minHeight: 3,
                            color: inv ? CvColors.ctaInk : CvColors.progress, backgroundColor: CvColors.stroke1),
                      ),
                    ),
                    const SizedBox(width: CvSpace.s2),
                    Text(liveLeft(_n(cp['end'])), style: CvType.caption(f).copyWith(color: c3)),
                  ]),
                  if (nx != null) ...[
                    const SizedBox(height: 2),
                    Text('${tr('Ensuite {t}', {'t': liveHm(_n(nx['start']))})} · ${nx['title']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: CvType.caption(f).copyWith(color: c3)),
                  ],
                ]),
              ),
              if (_isFav(ch))
                Padding(
                  padding: const EdgeInsets.only(left: CvSpace.s2),
                  child: Icon(Icons.star_rounded, color: inv ? CvColors.ctaInk : CvColors.gold, size: CvSizes.iconMd),
                ),
              if (!f.isTv) _star(ch),
            ]),
          );
        },
      ),
    );
  }

  Widget _gridSkeleton(CvFormat f, int cols) => Column(children: [
        for (var r = 0; r < 2; r++)
          Padding(
            padding: EdgeInsets.only(bottom: CvSpace.cardGap(f) + CvSpace.s8),
            child: Row(children: [
              for (var i = 0; i < cols; i++) ...[
                if (i > 0) SizedBox(width: CvSpace.cardGap(f)),
                const Expanded(child: CvSkeleton.landscape()),
              ],
            ]),
          ),
      ]);
}
