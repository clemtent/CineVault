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
import 'main_shell.dart' show shellBottomInset;
import 'player_screen.dart';
import 'search_screen.dart' show CvSearchField;

/// AUTRE — bibliothèque PRIVÉE (le dossier que l'admin a rattaché à ce compte). Entièrement à part : jamais dans
/// Reprendre, l'accueil, la recherche globale ni « Qui regarde quoi ».
///
///  • Accueil      : Reprendre (propre à cette bibliothèque), ajoutées récemment, à découvrir, déjà vues.
///  • Bibliothèque : filtre par nom, statut (non vues / en cours / vues), durée, tri.
///  • Déjà vues    : tout ce qui a été terminé ou marqué comme vu.
/// Titres nettoyés (le serveur retire site, résolution, séparateurs), durée sur chaque vignette, aperçu pris au
/// MILIEU de la vidéo.
class OtherScreen extends StatefulWidget {
  const OtherScreen({super.key});
  @override
  State<OtherScreen> createState() => _OtherScreenState();
}

class _OtherScreenState extends State<OtherScreen> {
  static const _page = 60;
  late final Api _api;
  final TextEditingController _ctl = TextEditingController();
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;
  bool _failed = false;
  bool _probing = false;
  Timer? _poll;
  int _pollN = 0;
  int _tab = 0; // 0 accueil · 1 bibliothèque · 2 déjà vues
  String _q = '';
  String _sort = 'recent'; // recent | seenat | name | duration | size
  String _status = 'all'; // all | new | progress | seen
  String _dur = 'any'; // any | short | mid | long
  int _shown = _page;
  List<String>? _discover;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    Map<String, dynamic>? r;
    try {
      r = await _api.otherList();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      if (r != null) {
        _items = [for (final e in (r['items'] as List? ?? const []).whereType<Map>()) Map<String, dynamic>.from(e)];
        _probing = r['probing'] == true;
        _discover = null;
      }
      _failed = r == null && _items.isEmpty;
      _loading = false;
    });
    // Les durées se calculent en tâche de fond au premier passage : on relit jusqu'à ce que tout soit connu.
    _poll?.cancel();
    if (_probing && _pollN < 20 && mounted) {
      _pollN++;
      _poll = Timer(const Duration(seconds: 5), () => _load(silent: true));
    } else {
      _pollN = 0;
    }
  }

  void _reload() {
    setState(() {
      _loading = true;
      _failed = false;
    });
    _load();
  }

  // ── Données dérivées ─────────────────────────────────────────────────────────────────────────────────────────
  static num _n(dynamic v) => v is num ? v : 0;
  static String _t(Map<String, dynamic> m) => '${m['display_title'] ?? m['title'] ?? tr('Vidéo')}';
  static bool _seen(Map<String, dynamic> m) => m['seen'] == true;
  static num _pos(Map<String, dynamic> m) => _n(m['position']);

  static String _fold(String s) {
    const from = 'àáâãäåçèéêëìíîïñòóôõöùúûüýÿœ';
    const to = 'aaaaaaceeeeiiiinooooouuuuyyo';
    final sb = StringBuffer();
    for (final r in s.toLowerCase().runes) {
      final ch = String.fromCharCode(r);
      final i = from.indexOf(ch);
      sb.write(i >= 0 ? to[i] : ch);
    }
    return sb.toString();
  }

  static String _dur_(num sec) {
    final s = sec.round();
    if (s <= 0) return '';
    final h = s ~/ 3600, m = (s % 3600) ~/ 60, x = s % 60;
    return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:${x.toString().padLeft(2, '0')}' : '$m:${x.toString().padLeft(2, '0')}';
  }

  static String _long(num sec) {
    final s = sec.round();
    final h = s ~/ 3600, m = ((s % 3600) / 60).round();
    if (CvLang.isEn) return h > 0 ? '${h}h ${m}m' : '${m < 1 ? 1 : m} min';
    return h > 0 ? '$h h ${m.toString().padLeft(2, '0')}' : '${m < 1 ? 1 : m} min';
  }

  static String _size(num n) {
    if (CvLang.isEn) {
      return n >= 1e9 ? '${(n / 1e9).toStringAsFixed(1)} GB' : '${(n / 1e6).round().clamp(1, 9999999)} MB';
    }
    return n >= 1e9
        ? '${(n / 1e9).toStringAsFixed(1).replaceAll('.', CvLang.isEn ? '.' : ',')} ${CvLang.isEn ? 'GB' : 'Go'}'
        : '${(n / 1e6).round().clamp(1, 9999999)} Mo';
  }

  static String _date(num secs) {
    final d = DateTime.fromMillisecondsSinceEpoch((secs * 1000).round());
    if (CvLang.isEn) return '${cvMonthName(d.month, short: true)} ${d.day}, ${d.year}';
    return '${d.day} ${cvMonthName(d.month, short: true)} ${d.year}';
  }

  List<Map<String, dynamic>> get _resume =>
      _items.where((m) => _pos(m) > 0).toList()..sort((a, b) => _n(b['last_played']).compareTo(_n(a['last_played'])));
  List<Map<String, dynamic>> get _seenList =>
      _items.where(_seen).toList()..sort((a, b) => _n(b['watched_at']).compareTo(_n(a['watched_at'])));
  List<Map<String, dynamic>> get _recent =>
      List<Map<String, dynamic>>.of(_items)..sort((a, b) => _n(b['modified']).compareTo(_n(a['modified'])));

  List<Map<String, dynamic>> get _discoverList {
    if (_discover == null) {
      final pool = _items.where((m) => !_seen(m) && _pos(m) <= 0).map((m) => '${m['file_path']}').toList()..shuffle();
      _discover = pool.take(14).toList();
    }
    final byPath = {for (final m in _items) '${m['file_path']}': m};
    return [for (final p in _discover!) if (byPath[p] != null) byPath[p]!];
  }

  List<Map<String, dynamic>> _visible() {
    final toks = _fold(_q).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    var list = _tab == 2 ? _seenList : List<Map<String, dynamic>>.of(_items);
    if (_tab == 1) {
      if (_status == 'new') list = list.where((m) => !_seen(m) && _pos(m) <= 0).toList();
      if (_status == 'progress') list = list.where((m) => _pos(m) > 0).toList();
      if (_status == 'seen') list = list.where(_seen).toList();
      if (_dur != 'any') {
        list = list.where((m) {
          final d = _n(m['duration']);
          if (d <= 0) return false;
          return _dur == 'short' ? d < 600 : (_dur == 'mid' ? d >= 600 && d <= 1800 : d > 1800);
        }).toList();
      }
    }
    if (toks.isNotEmpty) {
      list = list.where((m) {
        final h = _fold('${m['title']} ${m['display_title']} ${m['folder']} ${m['site']}');
        return toks.every(h.contains);
      }).toList();
    }
    switch (_sort) {
      case 'name':
        list.sort((a, b) => _fold(_t(a)).compareTo(_fold(_t(b))));
      case 'duration':
        list.sort((a, b) => _n(b['duration']).compareTo(_n(a['duration'])));
      case 'size':
        list.sort((a, b) => _n(b['size']).compareTo(_n(a['size'])));
      case 'seenat' when _tab == 2:
        list.sort((a, b) => _n(b['watched_at']).compareTo(_n(a['watched_at'])));
      default:
        list.sort((a, b) => _n(b['modified']).compareTo(_n(a['modified'])));
    }
    return list;
  }

  // ── Actions ──────────────────────────────────────────────────────────────────────────────────────────────────
  Future<void> _play(Map<String, dynamic> m, {bool fromStart = false}) async {
    final fp = '${m['file_path'] ?? ''}';
    if (fp.isEmpty) return;
    final start = !fromStart && _pos(m) > 0 ? _pos(m).round() : 0;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayerScreen(
          streamUrl: _api.streamUrl(fp), title: _t(m), filePath: fp, startAt: start, isPrivate: true),
    ));
    if (mounted) _load(silent: true); // position, « vu » et rangées relus au retour
  }

  Future<void> _setWatched(Map<String, dynamic> m, bool watched) async {
    final ok = await _api.otherSetWatched(['${m['file_path']}'], watched);
    if (!mounted) return;
    if (ok) await _load(silent: true);
    if (!mounted) return;
    CvToast.show(context, ok ? (watched ? tr('Marquée comme vue') : tr('Marquée comme non vue')) : tr('Impossible de modifier cet état'),
        kind: ok ? CvToastKind.success : CvToastKind.error);
  }

  Future<void> _clearResume(Map<String, dynamic> m) async {
    final ok = await _api.otherClearResume('${m['file_path']}');
    if (!mounted) return;
    if (ok) await _load(silent: true);
    if (!mounted) return;
    CvToast.show(context, ok ? tr('Retirée de Reprendre') : tr('Impossible de la retirer'),
        kind: ok ? CvToastKind.success : CvToastKind.error);
  }

  void _menu(Map<String, dynamic> m) {
    CvSheet.show<void>(
      context,
      title: _t(m),
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, children: [
        if (_pos(m) > 0)
          CvSettingTile(
              icon: Icons.play_arrow_rounded,
              title: tr('Reprendre à {time}', {'time': _dur_(_pos(m))}),
              chevron: false,
              onTap: () { Navigator.pop(ctx); _play(m); }),
        CvSettingTile(
            icon: _pos(m) > 0 ? Icons.replay_rounded : Icons.play_arrow_rounded,
            title: _pos(m) > 0 ? tr('Recommencer depuis le début') : tr('Lire'),
            chevron: false,
            onTap: () { Navigator.pop(ctx); _play(m, fromStart: true); }),
        CvSettingTile(
            icon: _seen(m) ? Icons.visibility_off_outlined : Icons.check_circle_outline_rounded,
            title: _seen(m) ? tr('Marquer comme non vue') : tr('Marquer comme vue'),
            chevron: false,
            onTap: () { Navigator.pop(ctx); _setWatched(m, !_seen(m)); }),
        if (_pos(m) > 0)
          CvSettingTile(
              icon: Icons.remove_circle_outline_rounded,
              title: tr('Retirer de Reprendre'),
              chevron: false,
              onTap: () { Navigator.pop(ctx); _clearResume(m); }),
      ]),
    );
  }

  void _surprise() {
    final pool = _items.where((m) => !_seen(m) && _pos(m) <= 0).toList();
    final list = pool.isNotEmpty ? pool : _items;
    if (list.isEmpty) return;
    list.shuffle();
    _play(list.first, fromStart: true);
  }

  // ── Rendu ────────────────────────────────────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    if (!context.select<AppState, bool>((app) => app.hasLibrary('other'))) {
      return CvPage(title: tr('Autre'), body: CvEmpty(title: tr('Bibliothèque indisponible')));
    }
    final list = _tab == 0 ? const <Map<String, dynamic>>[] : _visible();
    final total = _items.length;
    final subtitle = total == 0
        ? null
        : (_tab == 0
            ? trn(total, 'Bibliothèque privée · {n} vidéo', 'Bibliothèque privée · {n} vidéos')
            : (_tab == 1 && list.length != total
                ? trn(list.length, '{n} vidéo sur {total}', '{n} vidéos sur {total}', {'total': total})
                : trn(list.length, '{n} vidéo', '{n} vidéos')));
    return CvPage(
      title: context.select<AppState, String>((app) => app.libraryLabel('other', tr('Autre'))),
      subtitle: subtitle,
      maxWidth: 1400,
      onRefresh: _load,
      actions: [
        if (_items.isNotEmpty)
          CvIconButton(icon: Icons.shuffle_rounded, tooltip: tr('Surprends-moi'), round: false, onPressed: _surprise),
        CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Actualiser'), round: false, onPressed: _loading ? null : _reload),
      ],
      slivers: [
        SliverToBoxAdapter(child: _tabsBar()),
        if (_tab != 0) SliverToBoxAdapter(child: _filters()),
        if (_loading)
          SliverLayoutBuilder(builder: (context, sc) {
            final cols = f.isPhone ? 1 : 2;
            final gap = CvSpace.cardGap(f);
            final w = (sc.crossAxisExtent - gap * (cols - 1)) / cols;
            return SliverToBoxAdapter(
              child: Wrap(spacing: gap, runSpacing: CvSpace.s6, children: [
                for (var i = 0; i < 4; i++) SizedBox(width: w, child: const CvSkeleton.landscape()),
              ]),
            );
          })
        else if (_failed)
          SliverFillRemaining(
            hasScrollBody: false,
            child: CvError(title: tr('Bibliothèque indisponible'), message: tr('La liste des vidéos n’a pas pu être chargée.'), onRetry: _reload),
          )
        else if (_tab == 0)
          ..._homeSlivers(f)
        else
          ..._gridSlivers(f, list),
        SliverToBoxAdapter(child: SizedBox(height: shellBottomInset(context))),
      ],
    );
  }

  Widget _tabsBar() {
    final seenN = _items.where(_seen).length;
    final tabs = <(int, String)>[(0, tr('Accueil')), (1, tr('Bibliothèque')), (2, seenN > 0 ? tr('Déjà vues · {n}', {'n': seenN}) : tr('Déjà vues'))];
    return Padding(
      padding: const EdgeInsets.only(bottom: CvSpace.s3),
      child: Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
        for (final (id, label) in tabs)
          ChoiceChip(
            label: Text(label),
            selected: _tab == id,
            onSelected: (_) => setState(() {
              _tab = id;
              _shown = _page;
              if (id == 2) {
                _sort = 'seenat';
              } else if (_sort == 'seenat') {
                _sort = 'recent';
              }
            }),
          ),
      ]),
    );
  }

  Widget _filters() {
    Widget chips(String label, List<(String, String)> opts, String cur, void Function(String) set) => Wrap(
          spacing: CvSpace.s2,
          runSpacing: CvSpace.s2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final (id, l) in opts)
              ChoiceChip(
                label: Text(tr(l)),
                selected: cur == id,
                onSelected: (_) => setState(() {
                  set(id);
                  _shown = _page;
                }),
              ),
          ],
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: CvSpace.s4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        CvSearchField(
          controller: _ctl,
          hint: tr('Filtrer par nom…'),
          onChanged: (v) => setState(() {
            _q = v.trim();
            _shown = _page;
          }),
          onClear: () => setState(() {
            _ctl.clear();
            _q = '';
            _shown = _page;
          }),
        ),
        const SizedBox(height: CvSpace.s3),
        if (_tab == 1) ...[
          chips('Statut', const [('all', 'Toutes'), ('new', 'Non vues'), ('progress', 'En cours'), ('seen', 'Vues')], _status,
              (v) => _status = v),
          const SizedBox(height: CvSpace.s2),
          chips('Durée', const [('any', 'Toutes durées'), ('short', 'Moins de 10 min'), ('mid', '10 à 30 min'), ('long', 'Plus de 30 min')],
              _dur, (v) => _dur = v),
          const SizedBox(height: CvSpace.s2),
        ],
        chips('Tri', [
          ('recent', 'Plus récentes'),
          if (_tab == 2) ('seenat', 'Vues récemment'),
          ('name', 'Nom'),
          ('duration', 'Durée'),
          ('size', 'Taille'),
        ], _sort, (v) => _sort = v),
      ]),
    );
  }

  // ── Accueil : statistiques + rangées ─────────────────────────────────────────────────────────────────────────
  List<Widget> _homeSlivers(CvFormat f) {
    if (_items.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: CvEmpty(
              icon: Icons.lock_outline_rounded, title: tr('Aucune vidéo'), message: tr('Cette bibliothèque est vide pour l’instant.')),
        ),
      ];
    }
    final totalDur = _items.fold<num>(0, (a, m) => a + _n(m['duration']));
    final seenN = _items.where(_seen).length, resN = _resume.length;
    final stats = <String>[
      trn(_items.length, '{n} vidéo', '{n} vidéos'),
      if (totalDur > 0 && !_probing) tr('{time} de contenu', {'time': _long(totalDur)}),
      trn(seenN, '{n} déjà vue', '{n} déjà vues'),
      tr('{n} en cours', {'n': resN}),
    ];
    final seen = _seenList;
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(bottom: CvSpace.s5),
          child: Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
            for (final s in stats)
              Chip(label: Text(s), visualDensity: VisualDensity.compact),
          ]),
        ),
      ),
      // « Reprendre » est ici le nom d'une RANGÉE (anglais : Continue watching), pas le bouton.
      ..._shelf(f, CvLang.isEn ? 'Continue watching' : 'Reprendre', _resume.take(14).toList(), resume: true),
      ..._shelf(f, tr('Ajoutées récemment'), _recent.take(14).toList()),
      ..._shelf(f, tr('À découvrir'), _discoverList),
      ..._shelf(f, tr('Déjà vues'), seen.take(14).toList(), more: () => setState(() {
            _tab = 2;
            _sort = 'seenat';
            _shown = _page;
          })),
      if (_resume.isEmpty && seen.isEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: CvSpace.s2),
            child: Text(tr('Rien à reprendre pour l’instant : ce que tu commences apparaîtra ici, et seulement ici.'),
                style: CvType.bodySm(f).copyWith(color: CvColors.text3)),
          ),
        ),
    ];
  }

  List<Widget> _shelf(CvFormat f, String title, List<Map<String, dynamic>> list, {bool resume = false, VoidCallback? more}) {
    if (list.isEmpty) return const [];
    final w = f.isTv ? 340.0 : (f.isTablet ? 300.0 : 250.0);
    final t = CvType.bodySm(f), cap = CvType.caption(f);
    final h = w * 9 / 16 + CvSpace.s2 + 2 * (t.fontSize ?? 13) * (t.height ?? 1.4) + (cap.fontSize ?? 12) * (cap.height ?? 1.35) + CvSpace.s3;
    return [
      SliverToBoxAdapter(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          CvSectionTitle(
            title,
            subtitle: '${list.length}',
            trailing: more == null ? null : CvButton.ghost(label: tr('Tout voir'), size: CvButtonSize.sm, onPressed: more),
          ),
          SizedBox(
            height: h,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              itemCount: list.length,
              separatorBuilder: (_, __) => const SizedBox(width: CvSpace.s3),
              itemBuilder: (c, i) => SizedBox(width: w, child: _card(list[i], f, w, resume: resume)),
            ),
          ),
          const SizedBox(height: CvSpace.s5),
        ]),
      ),
    ];
  }

  // ── Bibliothèque / Déjà vues : grille ────────────────────────────────────────────────────────────────────────
  List<Widget> _gridSlivers(CvFormat f, List<Map<String, dynamic>> list) {
    if (list.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: CvEmpty(
            icon: Icons.lock_outline_rounded,
            title: tr('Aucune vidéo trouvée'),
            message: (_q.isNotEmpty || _status != 'all' || _dur != 'any')
                ? tr('Rien ne correspond à ce filtre.')
                : (_tab == 2 ? tr('Tu n’as encore terminé aucune vidéo ici.') : tr('Cette bibliothèque est vide pour l’instant.')),
          ),
        ),
      ];
    }
    final shown = list.take(_shown).toList();
    final tile = f.isTv ? 360.0 : (f.isTablet ? 300.0 : 340.0);
    final gap = CvSpace.cardGap(f);
    return [
      SliverLayoutBuilder(builder: (context, sc) {
        final cols = f.isPhone ? 1 : ((sc.crossAxisExtent + gap) / (tile + gap)).ceil().clamp(1, 6);
        final w = (sc.crossAxisExtent - gap * (cols - 1)) / cols;
        final t = CvType.bodySm(f), cap = CvType.caption(f);
        final h = w * 9 / 16 + CvSpace.s2 + 2 * (t.fontSize ?? 13) * (t.height ?? 1.4) + (cap.fontSize ?? 12) * (cap.height ?? 1.35) + CvSpace.s3;
        return SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: gap,
            mainAxisSpacing: CvSpace.s5,
            mainAxisExtent: h,
          ),
          delegate: SliverChildBuilderDelegate((c, i) => _card(shown[i], f, w), childCount: shown.length),
        );
      }),
      if (list.length > shown.length)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: CvSpace.s5),
            child: Center(
              child: CvButton.ghost(
                label: tr('Afficher plus ({n})', {'n': list.length - shown.length}),
                icon: Icons.expand_more_rounded,
                onPressed: () => setState(() => _shown += _page),
              ),
            ),
          ),
        ),
    ];
  }

  // ── Carte vidéo ──────────────────────────────────────────────────────────────────────────────────────────────
  Widget _badge(String text, {Color? bg, Color fg = Colors.white, IconData? icon}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(color: bg ?? const Color(0xC7000000), borderRadius: BorderRadius.circular(6)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 12, color: fg), const SizedBox(width: 3)],
          Text(text, style: TextStyle(color: fg, fontSize: 11.5, fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
      );

  Widget _card(Map<String, dynamic> m, CvFormat f, double w, {bool resume = false}) {
    final fp = '${m['file_path'] ?? ''}';
    final dur = _dur_(_n(m['duration']));
    final pos = _pos(m);
    final left = _n(m['duration']) > 0 && pos > 0 ? (_n(m['duration']) - pos).clamp(0, double.infinity) : 0;
    final q = '${m['quality'] ?? ''}';
    final pct = pos > 0 ? ((m['pct'] is num ? (m['pct'] as num) : 0) / 100).clamp(0.02, 1.0).toDouble() : 0.0;
    final meta = resume
        ? [tr('Reprendre à {time}', {'time': _dur_(pos)}), if (left > 0) tr('il reste {time}', {'time': _long(left)})].join(' · ')
        : [
            if ('${m['site'] ?? ''}'.isNotEmpty) '${m['site']}',
            if (m['size'] is num) _size(m['size'] as num),
            if (_seen(m) && _n(m['watched_at']) > 0) tr('vue le {date}', {'date': _date(_n(m['watched_at']))}),
          ].join(' · ');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      AspectRatio(
        aspectRatio: 16 / 9,
        child: CvFocusable(
          onTap: fp.isEmpty ? null : () => _play(m),
          onLongPress: () => _menu(m),
          radius: CvRadius.card(f),
          semanticLabel: '${_t(m)}${dur.isEmpty ? '' : ', $dur'}',
          child: ClipRRect(
            borderRadius: CvRadius.brCard(f),
            child: Stack(fit: StackFit.expand, children: [
              // Image prise au milieu de la vidéo (le serveur la prépare en tâche de fond).
              CachedNetworkImage(
                imageUrl: _api.otherThumbUrl(fp),
                fit: BoxFit.cover,
                memCacheWidth: decodeCap(context, w),
                color: _seen(m) ? const Color(0x33000000) : null,
                colorBlendMode: BlendMode.darken,
                placeholder: (c, u) => const ColoredBox(color: CvColors.surface2),
                errorWidget: (c, u, e) => const ColoredBox(
                    color: CvColors.surface2,
                    child: Center(child: Icon(Icons.movie_outlined, color: CvColors.text3, size: CvSizes.iconXl))),
              ),
              Center(
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: const BoxDecoration(color: CvColors.scrim, shape: BoxShape.circle),
                  child: const Icon(Icons.play_arrow_rounded, color: CvColors.text1, size: CvSizes.iconLg),
                ),
              ),
              if (_seen(m)) Positioned(left: 8, top: 8, child: _badge(tr('Vue'), bg: const Color(0xFF2BB673), fg: const Color(0xFF04140C), icon: Icons.check_rounded)),
              if (q.isNotEmpty) Positioned(left: 8, bottom: 8, child: _badge(q)),
              if (dur.isNotEmpty) Positioned(right: 8, bottom: 8, child: _badge(dur)),
              Positioned(
                right: 4,
                top: 4,
                child: Material(
                  color: const Color(0xA3000000),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => _menu(m),
                    child: const Padding(padding: EdgeInsets.all(7), child: Icon(Icons.more_horiz_rounded, size: 18, color: Colors.white)),
                  ),
                ),
              ),
              if (pct > 0)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: LinearProgressIndicator(value: pct, minHeight: 3, color: CvColors.progress, backgroundColor: const Color(0x66000000)),
                ),
            ]),
          ),
        ),
      ),
      const SizedBox(height: CvSpace.s2),
      Text(_t(m), maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
      if (meta.isNotEmpty)
        Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text2)),
    ]);
  }
}
