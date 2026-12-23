import 'dart:async';
import 'dart:convert';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../models.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable;
import 'player_screen.dart';

/// Lance un CANAL TV : récupère la file d'attente puis ouvre le lecteur en mode flux
/// continu (les films s'enchaînent, carte « À suivre » avant la fin). Réutilisable
/// depuis l'accueil, l'écran Canal TV, le Guide TV et le profil (chaînes perso).
Future<void> launchChannel(BuildContext context,
    {required String kind, required String value, required String label, String genres = ''}) async {
  final api = context.read<AppState>().api;
  if (api == null) return;
  // Voile de chargement (sans flou) : la file du canal arrive en ~1 s.
  // On garde le navigateur et l'état du voile : si Retour l'a déjà fermé, on ne
  // « dépile » surtout pas l'écran d'en dessous (Guide, Canal…) par erreur.
  final nav = Navigator.of(context, rootNavigator: true);
  var veilOpen = true;
  showDialog(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    barrierColor: CvColors.veil,
    builder: (_) => const Center(
      child: SizedBox.square(dimension: 40, child: CircularProgressIndicator(color: CvColors.accent, strokeWidth: 3)),
    ),
  ).whenComplete(() => veilOpen = false);
  // « Live » : on récupère le programme EN COURS (calculé sur l'horloge) + sa position.
  // try : quoi qu'il arrive, le voile de chargement est retiré (sinon écran bloqué).
  Map<String, dynamic> now = const {};
  try {
    now = await api.channelNow(kind, value, genres: genres);
  } catch (_) {}
  final q = (now['queue'] as List?) ?? const [];
  final offset = (now['offset'] is num) ? (now['offset'] as num).toInt() : 0;
  if (!veilOpen) return;            // Retour pendant le chargement = lancement annulé
  if (nav.mounted) nav.pop();
  if (q.isEmpty) {
    if (context.mounted) {
      CvToast.show(context, tr('Aucun film jouable pour cette chaîne pour le moment'), kind: CvToastKind.warning);
    }
    return;
  }
  final eps = <Episode>[];
  for (var i = 0; i < q.length; i++) {
    final m = Map<String, dynamic>.from(q[i] as Map);
    eps.add(Episode(
      filePath: '${m['file_path'] ?? ''}',
      title: '${m['title'] ?? ''}',
      overview: '${m['overview'] ?? ''}',
      stillPath: '${m['backdrop_path'] ?? ''}',
      airDate: '${m['year'] ?? ''}',
      seasonNumber: 0,
      episodeNumber: i,
      runtime: (m['runtime'] is num) ? (m['runtime'] as num).toInt() : 0,
      voteAverage: (m['vote_average'] is num) ? (m['vote_average'] as num).toDouble() : 0.0,
    ));
  }
  final first = eps.first;
  if (!context.mounted) return;
  Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlayerScreen(
      streamUrl: api.streamUrl(first.filePath, t: offset),
      title: first.title,
      filePath: first.filePath,
      startAt: offset,                       // rejoint le film EN COURS à sa position « live »
      durationHint: first.runtime > 0 ? first.runtime * 60 : 0,
      channelName: label,
      episodes: eps,
      episodeIndex: 0,
    ),
  ));
}

// ── Icône par chaîne (jamais d'emoji dans l'interface) ────────────────────────
const _kGenreIcons = <String, IconData>{
  'Comédie': Icons.sentiment_very_satisfied_rounded,
  'Action': Icons.local_fire_department_rounded,
  'Aventure': Icons.explore_rounded,
  'Thriller': Icons.bolt_rounded,
  'Drame': Icons.theater_comedy_rounded,
  'Science-Fiction': Icons.rocket_launch_rounded,
  'Familial': Icons.family_restroom_rounded,
  'Animation': Icons.toys_rounded,
  'Romance': Icons.favorite_rounded,
  'Fantastique': Icons.auto_awesome_rounded,
  'Horreur': Icons.mood_bad_rounded,
  'Crime': Icons.local_police_rounded,
  'Mystère': Icons.search_rounded,
  'Musique': Icons.music_note_rounded,
  'Histoire': Icons.history_edu_rounded,
  'Téléfilm': Icons.tv_rounded,
  'Guerre': Icons.military_tech_rounded,
  'Western': Icons.terrain_rounded,
  'Documentaire': Icons.menu_book_rounded,
};

/// Icône monochrome d'une chaîne (canal, guide) selon son type / genre.
IconData channelIcon(Map c) {
  if (c['kind'] == 'all') return Icons.live_tv_rounded;
  if (c['kind'] == 'decade') return Icons.calendar_month_rounded;
  if (c['kind'] == 'saga') return Icons.auto_awesome_motion_rounded;
  if (c['kind'] == 'mix') return Icons.tune_rounded;
  return _kGenreIcons['${c['label']}'] ?? Icons.movie_rounded;
}

// ── Chaînes perso (stockées localement) ───────────────────────────────────────
const _kCustomKey = 'cv_custom_channels';
Future<List<Map<String, dynamic>>> loadCustomChannels() async {
  final p = await SharedPreferences.getInstance();
  try {
    final raw = p.getString(_kCustomKey);
    if (raw == null || raw.isEmpty) return [];
    return (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  } catch (_) {
    return [];
  }
}
Future<void> saveCustomChannels(List<Map<String, dynamic>> chans) async {
  final p = await SharedPreferences.getInstance();
  await p.setString(_kCustomKey, jsonEncode(chans));
}

/// CANAL TV — des chaînes qui tournent en continu comme une vraie télé. Héros « Tout
/// CinéVault » (film en cours en fond), puis rangées Mes chaînes · Sagas · Genres ·
/// Décennies en cartes 16:9 (heure de début, EN COURS, À suivre), rafraîchies chaque
/// minute. « Créer ma chaîne » lance la chaîne ; ⋮ pour renommer ou supprimer.
class CanalTvScreen extends StatefulWidget {
  const CanalTvScreen({super.key});
  @override
  State<CanalTvScreen> createState() => _CanalTvScreenState();
}

class _CanalTvScreenState extends State<CanalTvScreen> {
  late Api _api;
  List<dynamic> _channels = [];
  List<Map<String, dynamic>> _custom = [];
  bool _loading = true;
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
    // Grille « EN COURS » / heure de début recalculées chaque minute : écran laissé
    // ouvert, les programmes affichés ne deviennent plus faux.
    _refresh = Timer.periodic(const Duration(seconds: 60), (_) => _reloadChannels());
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    List<dynamic> ch = const [];
    try { ch = await _api.channels(); } catch (_) {}
    final cu = await loadCustomChannels();
    if (mounted) setState(() { _channels = ch; _custom = cu; _loading = false; });
  }

  Future<void> _reloadChannels() async {
    // Écran recouvert (lecteur ouvert par-dessus) : inutile de rafraîchir.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    List<dynamic> ch = const [];
    try { ch = await _api.channels(); } catch (_) {}
    // Réponse vide = échec réseau (channels() avale l'erreur) → on garde la grille actuelle.
    if (!mounted || ch.isEmpty) return;
    setState(() => _channels = ch);
  }

  List<dynamic> get _sagas => _channels.where((c) => c['kind'] == 'saga').toList();
  List<dynamic> get _genres => _channels.where((c) => c['kind'] == 'genre').toList();
  List<dynamic> get _decades => _channels.where((c) => c['kind'] == 'decade').toList();
  Map<String, dynamic>? get _all {
    final l = _channels.where((c) => c['kind'] == 'all').toList();
    return l.isNotEmpty ? Map<String, dynamic>.from(l.first as Map) : null;
  }

  void _launch(Map<String, dynamic> c) =>
      launchChannel(context, kind: '${c['kind']}', value: '${c['value']}', label: '${c['label']}');

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return CvPage(
      title: tr('Canal TV'),
      subtitle: tr('Des chaînes qui tournent en continu, comme une vraie télé'),
      actions: [
        if (f.isPhone)
          CvIconButton(icon: Icons.add_rounded, tooltip: tr('Créer ma chaîne'), round: false, onPressed: _createCustom)
        else
          CvButton.secondary(label: tr('Créer ma chaîne'), icon: Icons.add_rounded, size: CvButtonSize.sm, onPressed: _createCustom),
      ],
      onRefresh: _load,
      children: _loading
          ? [
              const CvSkeleton(height: 220, radius: CvRadius.lg),
              const SizedBox(height: CvSpace.s8),
              _rowSkeleton(f),
              const SizedBox(height: CvSpace.s8),
              _rowSkeleton(f),
            ]
          : _channels.isEmpty && _custom.isEmpty
              ? [
                  CvError(
                    title: tr('Chaînes indisponibles'),
                    message: tr('Le serveur ne répond pas. Vérifie la connexion puis réessaie.'),
                    onRetry: _load,
                  ),
                ]
              : [
                  if (_all != null) _hero(_all!, f),
                  if (_custom.isNotEmpty) _row(tr('Mes chaînes'), [for (var i = 0; i < _custom.length; i++) _customCard(i, f)], f),
                  if (_sagas.isNotEmpty)
                    _row(tr('Sagas · dans l\'ordre, en boucle'),
                        [for (final c in _sagas) _channelCard(Map<String, dynamic>.from(c as Map), f)], f),
                  if (_genres.isNotEmpty)
                    _row('Genres', [for (final c in _genres) _channelCard(Map<String, dynamic>.from(c as Map), f)], f),
                  if (_decades.isNotEmpty)
                    _row(tr('Décennies'), [for (final c in _decades) _channelCard(Map<String, dynamic>.from(c as Map), f)], f),
                ],
    );
  }

  Widget _rowSkeleton(CvFormat f) => Row(children: [
        for (var i = 0; i < (f.isPhone ? 2 : 4); i++) ...[
          if (i > 0) SizedBox(width: CvSpace.cardGap(f)),
          const Expanded(child: CvSkeleton.landscape()),
        ],
      ]);

  // Infos « en cours » d'une chaîne.
  ({String img, String nowTitle, String next, String time, String sub, int progressPct}) _info(Map<String, dynamic> c) {
    final np = (c['now_playing'] is Map) ? Map<String, dynamic>.from(c['now_playing'] as Map) : <String, dynamic>{};
    final img = '${np['backdrop_path'] ?? ''}'.isNotEmpty ? '${np['backdrop_path']}' : '${np['poster_path'] ?? ''}';
    final offset = (np['offset'] is num) ? (np['offset'] as num).toInt() : 0;
    final runtime = (np['runtime'] is num) ? (np['runtime'] as num).toInt() : 0;
    final gens = (np['genres'] as List?)?.cast<String>() ?? const [];
    final started = DateTime.now().subtract(Duration(seconds: offset));
    final time = CvLang.isEn
        ? cvTime(started)
        : '${started.hour.toString().padLeft(2, '0')}:${started.minute.toString().padLeft(2, '0')}';
    final dur = runtime > 0
        ? tr('{h} h {mm}', {'h': runtime ~/ 60, 'mm': (runtime % 60).toString().padLeft(2, '0')})
        : '';
    return (
      img: img,
      nowTitle: '${np['title'] ?? ''}',
      next: '${c['next_title'] ?? ''}',
      time: time,
      sub: [if (gens.isNotEmpty) gens.take(2).map(trIf).join(', '), if (dur.isNotEmpty) dur].join(' · '),
      progressPct: runtime > 0 ? ((offset / (runtime * 60)) * 100).round().clamp(0, 100) : 0,
    );
  }

  // ── Héros « Tout CinéVault » ────────────────────────────────────────────────
  Widget _hero(Map<String, dynamic> c, CvFormat f) {
    final i = _info(c);
    final h = f.isTv ? 300.0 : (f.isTablet ? 280.0 : 220.0);
    return Padding(
      padding: const EdgeInsets.only(top: CvSpace.s2, bottom: CvSpace.s2),
      child: CvFocusable(
        onTap: () => _launch(c),
        autofocus: f.isTv,
        radius: CvRadius.lg,
        focusScale: 1.02,
        semanticLabel: tr('Allumer {name}', {'name': trIf(c['label'].toString())}),
        child: ClipRRect(
          borderRadius: CvRadius.brLg,
          child: SizedBox(
            height: h,
            child: Stack(fit: StackFit.expand, children: [
              if (i.img.isNotEmpty)
                CachedNetworkImage(imageUrl: _api.imageUrl(i.img, size: 'w1280'), fit: BoxFit.cover,
                    memCacheWidth: decodeCap(context, 900),
                    errorWidget: (a, b, e) => const ColoredBox(color: CvColors.surface2))
              else
                const ColoredBox(color: CvColors.surface2),
              const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroLeft)),
              const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroBottom)),
              Padding(
                padding: EdgeInsets.all(CvSpace.padInner(f) + CvSpace.s1),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.end, children: [
                  Row(children: [
                    Container(width: 8, height: 8, decoration: const BoxDecoration(color: CvColors.liveText, shape: BoxShape.circle)),
                    const SizedBox(width: CvSpace.s2),
                    Text('${tr('EN COURS')}${i.nowTitle.isNotEmpty ? ' · ${tr('DEPUIS {t}', {'t': i.time})}' : ''}',
                        style: CvType.overline(f).copyWith(color: CvColors.text1)),
                  ]),
                  const SizedBox(height: CvSpace.s2),
                  Text(trIf(c['label'].toString()), maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
                  if (i.nowTitle.isNotEmpty)
                    Text(i.nowTitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: CvType.title(f).copyWith(color: CvColors.text1)),
                  if (i.sub.isNotEmpty)
                    Text(i.sub, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
                  const SizedBox(height: CvSpace.s3),
                  Row(children: [
                    IgnorePointer(child: ExcludeFocus(child: CvButton.play(label: tr('Allumer la chaîne'), icon: Icons.live_tv_rounded, onPressed: () {}))),
                    if (i.next.isNotEmpty) ...[
                      const SizedBox(width: CvSpace.s3),
                      Expanded(
                        child: Text('${tr('À suivre')} · ${i.next}', maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: CvType.caption(f).copyWith(color: CvColors.text2)),
                      ),
                    ],
                  ]),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  double _cardW(CvFormat f) => f.isTv ? 320 : (f.isTablet ? 280 : 232);

  Widget _row(String title, List<Widget> cards, CvFormat f) {
    final w = _cardW(f);
    final lab = CvType.label(f), cap = CvType.caption(f);
    final textH = (lab.fontSize ?? 14) * (lab.height ?? 1.2) + (cap.fontSize ?? 12) * (cap.height ?? 1.35) + CvSpace.s2 + 4;
    final pad = CvSpace.trackPadY(f);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CvSectionTitle(title, padding: const EdgeInsets.only(top: CvSpace.s6, bottom: 0)),
      SizedBox(
        height: w * 9 / 16 + textH + pad * 2,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: EdgeInsets.symmetric(vertical: pad),
          itemCount: cards.length,
          separatorBuilder: (_, __) => SizedBox(width: CvSpace.cardGap(f)),
          itemBuilder: (_, i) => SizedBox(width: w, child: cards[i]),
        ),
      ),
    ]);
  }

  // Carte 16:9 : film EN COURS en fond + heure de début + progression, nom + à suivre.
  Widget _channelCard(Map<String, dynamic> c, CvFormat f) {
    final i = _info(c);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      AspectRatio(
        aspectRatio: 16 / 9,
        child: CvFocusable(
          onTap: () => _launch(c),
          radius: CvRadius.card(f),
          semanticLabel: tr('Allumer {name}', {'name': trIf(c['label'].toString())}),
          child: ClipRRect(
            borderRadius: CvRadius.brCard(f),
            child: Stack(fit: StackFit.expand, children: [
              if (i.img.isNotEmpty)
                CachedNetworkImage(imageUrl: _api.imageUrl(i.img, size: 'w780'), fit: BoxFit.cover,
                    memCacheWidth: decodeCap(context, _cardW(f)),
                    errorWidget: (a, b, e) => _iconFill(c))
              else
                _iconFill(c),
              const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroBottom)),
              Positioned(
                left: CvSpace.s3,
                right: CvSpace.s3,
                bottom: CvSpace.s3,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  if (i.nowTitle.isNotEmpty) ...[
                    Text('${tr('EN COURS')} · ${tr('DEPUIS {t}', {'t': i.time})}',
                        style: CvType.overline(f).copyWith(color: CvColors.text1)),
                    const SizedBox(height: 2),
                    Text(i.nowTitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: CvType.bodySm(f).copyWith(color: CvColors.text1, fontWeight: FontWeight.w600)),
                    const SizedBox(height: CvSpace.s2),
                    CvProgressBar(value: i.progressPct / 100, onImage: true),
                  ],
                ]),
              ),
            ]),
          ),
        ),
      ),
      const SizedBox(height: CvSpace.s2),
      Row(children: [
        Icon(channelIcon(c), size: CvSizes.iconSm, color: CvColors.text2),
        const SizedBox(width: CvSpace.s1),
        Expanded(child: Text(trIf(c['label'].toString()), maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.label(f))),
      ]),
      Text(i.next.isNotEmpty ? '${tr('À suivre')} · ${i.next}' : i.sub, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: CvType.caption(f).copyWith(color: CvColors.text2)),
    ]);
  }

  Widget _iconFill(Map c) => ColoredBox(
        color: CvColors.surface2,
        child: Center(child: Icon(channelIcon(c), color: CvColors.text3, size: CvSizes.iconXl)),
      );

  // Chaîne perso : carte peinte + ⋮ (renommer / supprimer). Appui long = même menu.
  Widget _customCard(int i, CvFormat f) {
    final c = _custom[i];
    final gens = (c['genres'] as List?)?.cast<String>() ?? [];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      AspectRatio(
        aspectRatio: 16 / 9,
        child: Builder(builder: (anchor) => CvFocusable(
              onTap: () => launchChannel(context, kind: 'mix', value: '', label: '${c['label']}', genres: gens.join(',')),
              onLongPress: () => _customMenu(anchor, i),
              radius: CvRadius.card(f),
              semanticLabel: tr('Allumer {name}', {'name': trIf(c['label'].toString())}),
              child: Container(
                decoration: CvDecorations.painted(radius: CvRadius.card(f)),
                padding: const EdgeInsets.all(CvSpace.s4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Icon(Icons.tune_rounded, color: CvColors.accent, size: CvSizes.iconLg),
                  const Spacer(),
                  Text('${c['label']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
                  Text(gens.join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: CvType.caption(f).copyWith(color: CvColors.text2)),
                ]),
              ),
            )),
      ),
      const SizedBox(height: CvSpace.s1),
      Row(children: [
        Expanded(child: Text(tr('Chaîne perso'), maxLines: 1, style: CvType.caption(f).copyWith(color: CvColors.text2))),
        Builder(builder: (anchor) => CvIconButton(
              icon: Icons.more_vert_rounded,
              tooltip: tr('Options de la chaîne'),
              round: false,
              size: CvButtonSize.sm,
              onPressed: () => _customMenu(anchor, i),
            )),
      ]),
    ]);
  }

  Future<void> _customMenu(BuildContext anchor, int i) async {
    if (i >= _custom.length) return;
    final c = _custom[i];
    final pick = await CvMenu.show<String>(anchor, hasSelection: false, items: [
      CvMenuItem('play', tr('Allumer'), icon: Icons.live_tv_rounded),
      CvMenuItem('rename', tr('Renommer'), icon: Icons.edit_outlined),
      CvMenuItem('delete', tr('Supprimer'), icon: Icons.delete_outline_rounded, destructive: true),
    ]);
    if (pick == null || !mounted) return;
    switch (pick.value) {
      case 'play':
        final gens = (c['genres'] as List?)?.cast<String>() ?? [];
        launchChannel(context, kind: 'mix', value: '', label: '${c['label']}', genres: gens.join(','));
      case 'rename':
        await _rename(i);
      case 'delete':
        // Suppression réversible : la chaîne disparaît, « Annuler » la remet (5 s).
        final removed = _custom.removeAt(i);
        await saveCustomChannels(_custom);
        if (!mounted) return;
        setState(() {});
        CvToast.show(context, tr('« {name} » supprimée', {'name': '${removed['label']}'}),
            action: CvLang.isEn ? 'Undo' : 'Annuler',
            icon: Icons.delete_outline_rounded, onAction: () async {
          _custom.insert(i.clamp(0, _custom.length), removed);
          await saveCustomChannels(_custom);
          if (mounted) setState(() {});
        });
    }
  }

  Future<void> _rename(int i) async {
    final ctrl = TextEditingController(text: '${_custom[i]['label']}');
    final name = await CvSheet.show<String>(
      context,
      title: tr('Renommer la chaîne'),
      builder: (ctx) => CvKeyboardInset(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: ctrl, autofocus: true, maxLength: 40,
            textInputAction: TextInputAction.done,
            onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
            decoration: InputDecoration(hintText: tr('Nom de la chaîne'))),
        const SizedBox(height: CvSpace.s4),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          CvButton.ghost(label: tr('Annuler'), onPressed: () => Navigator.of(ctx).pop()),
          const SizedBox(width: CvSpace.s2),
          CvButton.accent(label: tr('Renommer'), onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim())),
        ]),
      ])),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || !mounted || i >= _custom.length) return;
    setState(() => _custom[i] = {..._custom[i], 'label': name});
    await saveCustomChannels(_custom);
  }

  Future<void> _createCustom() async {
    final picked = await CvSheet.show<List<String>>(
      context,
      title: tr('Crée ta chaîne'),
      builder: (_) => _GenrePicker(genres: _genres.map((g) => '${g['label']}').toList()),
    );
    if (picked == null || picked.isEmpty) return;
    final label = picked.length == 1 ? picked.first : '${picked.first} & co';
    _custom.insert(0, {'label': label, 'genres': picked});
    await saveCustomChannels(_custom);
    if (!mounted) return;
    setState(() {});
    // Le bouton dit « Lancer la chaîne » : on la LANCE (avant : seulement enregistrée,
    // l'utilisateur restait sur la liste sans rien voir démarrer).
    await launchChannel(context, kind: 'mix', value: '', label: label, genres: picked.join(','));
  }
}

/// Choix de 1 à 3 genres pour une chaîne perso (chips focalisables).
class _GenrePicker extends StatefulWidget {
  final List<String> genres;
  const _GenrePicker({required this.genres});
  @override
  State<_GenrePicker> createState() => _GenrePickerState();
}

class _GenrePickerState extends State<_GenrePicker> {
  final Set<String> _sel = {};
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(tr('Choisis 1 à 3 genres'), style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
      const SizedBox(height: CvSpace.s4),
      if (widget.genres.isEmpty)
        CvEmpty(icon: Icons.theaters_outlined, title: tr('Aucun genre disponible'))
      else
        Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
          for (var i = 0; i < widget.genres.length; i++)
            CvChip(
              label: trIf(widget.genres[i]),
              icon: _kGenreIcons[widget.genres[i]],
              selected: _sel.contains(widget.genres[i]),
              autofocus: i == 0,
              onSelected: (on) => setState(() {
                final g = widget.genres[i];
                if (!on) { _sel.remove(g); } else if (_sel.length < 3) { _sel.add(g); }
              }),
            ),
        ]),
      const SizedBox(height: CvSpace.s6),
      CvButton.play(
        label: tr('Lancer la chaîne'),
        icon: Icons.live_tv_rounded,
        expand: true,
        onPressed: _sel.isEmpty ? null : () => Navigator.pop(context, _sel.toList()),
        disabledReason: tr('Sélectionne au moins un genre'),
      ),
    ]);
  }
}
