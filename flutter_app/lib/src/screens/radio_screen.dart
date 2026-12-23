// CinéVault · radio_screen.dart · RADIO EN DIRECT (contrat R2).
//
//  • RadioScreen : « Plus › Radio » (et rail TV). En tête, le panneau « En ce moment »
//    de la radio choisie (logo, station, morceau + pochette, lecture/pause, épingler,
//    arrêter) ; puis la région (Montréal · Québec · Canada · France · États-Unis), la
//    recherche (nom, ville, genre, fréquence — clavier à l'écran et dictée sur TV), les
//    genres (« Tout » d'abord) et la grille des radios (logo officiel carré, nom,
//    fréquence · ville, genre ; les grandes radios d'abord). La radio qui joue porte
//    « EN DIRECT » et un égaliseur. Appui long / OK long / touche Menu : écouter,
//    épingler à l'accueil, site de la radio.
//  • RadioHomeRow : rangée « Tes radios » de l'accueil (3 radios épinglées au plus) :
//    logo, nom, ce qui joue (relu toutes les 30 s tant que l'accueil est à l'écran),
//    OK / toucher = lecture ou pause, appui long = plein écran (radio en écoute), ouvrir
//    la radio ou la retirer.
//  • toggleRadioPin : épingler / retirer ; déjà 3 → « laquelle remplacer ? ».
//  • Plein écran « En écoute » (R3, radio_fullscreen.dart) : pochette du panneau
//    « En ce moment » ou bouton « Plein écran ».
// Lecture : RadioController (radio.dart) — arrière-plan, écran verrouillé, une seule
// source sonore dans l'app.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_state.dart';
import '../design/cv_cards.dart' show CvCardMetrics, CvRow, cvLineHeight;
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../radio.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'radio_fullscreen.dart' show openRadioFullscreen;
import 'screensaver.dart';
import 'search_screen.dart' show CvSearchField, CvTvKeyboard;

// ═══════════════════════════════════════════════════════════════════════════
// OUTILS
// ═══════════════════════════════════════════════════════════════════════════

const String _accents = 'àáâãäåçèéêëìíîïñòóôõöùúûüýÿœæ';
const String _plain = 'aaaaaaceeeeiiiinooooouuuuyyoa';

/// Mots en minuscules, sans accents ; « 98,5 » et « 98.5 » → « 985 »
/// (« 98,5 FM · Montréal » → [985, fm, montreal]).
List<String> _words(String s) {
  final StringBuffer b = StringBuffer();
  for (final int r in s.toLowerCase().runes) {
    final String ch = String.fromCharCode(r);
    final int i = _accents.indexOf(ch);
    b.write(i >= 0 ? _plain[i] : ch);
  }
  return b
      .toString()
      .replaceAll(RegExp(r"[.,'’]"), '')
      .split(RegExp(r'[^a-z0-9]+'))
      .where((String w) => w.isNotEmpty)
      .toList();
}

/// Termes d'une recherche ; « c k o i » (dictée lettre à lettre) → « ckoi ».
List<String> _terms(String q) {
  final List<String> t = _words(q);
  if (t.length > 1 && t.every((String e) => e.length == 1)) return <String>[t.join()];
  return t;
}

/// Chaque terme commence un mot du nom, de la ville, de la fréquence ou du genre
/// (« ck » trouve CKOI, pas « rock »).
bool _matches(List<String> terms, List<String> words) =>
    terms.every((String t) => words.any((String w) => w.startsWith(t)));

/// Genre lisible d'une radio (libellé du serveur, sinon celui de l'annuaire), suivi de
/// la langue quand elle n'est pas celle de la région : « EN » à Montréal et au Québec,
/// « FR » ailleurs au Canada (la France et les États-Unis n'en ont pas besoin).
String _genreOf(RadioStation s, RadioCatalog? cat) {
  final String g = s.genreLabel.isNotEmpty ? s.genreLabel : (cat?.genreLabel(s.genre) ?? '');
  final String lang = switch (s.region) {
    'montreal' || 'quebec' => s.lang == 'en' ? 'EN' : '',
    'canada' => s.lang == 'fr' ? 'FR' : '',
    _ => '',
  };
  return [g, lang].where((String e) => e.isNotEmpty).join(' · ');
}

/// Épingle [s] à l'accueil, ou l'en retire. Déjà 3 radios épinglées : on demande
/// laquelle remplacer. Toast de confirmation (« Annuler » après un retrait).
Future<void> toggleRadioPin(BuildContext context, RadioStation s) async {
  final RadioController rc = RadioController.instance;
  final List<String> pins = List<String>.of(rc.pinsN.value);
  if (pins.contains(s.id)) {
    final String? err = await rc.savePins(<String>[for (final String p in pins) if (p != s.id) p]);
    if (!context.mounted) return;
    if (err != null) {
      CvToast.show(context, err, kind: CvToastKind.error);
      return;
    }
    CvToast.show(context, tr('{name} retirée de l’accueil', {'name': s.name}),
        action: tr('Annuler'), onAction: () => unawaited(rc.savePins(pins)));
    return;
  }
  List<String> next;
  if (pins.length < RadioController.maxPins) {
    next = <String>[...pins, s.id];
  } else {
    final String? replace = await _askReplace(context, s, pins);
    if (replace == null || !context.mounted) return;
    next = <String>[for (final String p in pins) p == replace ? s.id : p];
  }
  final String? err = await rc.savePins(next);
  if (!context.mounted) return;
  if (err != null) {
    CvToast.show(context, err, kind: CvToastKind.error);
  } else {
    CvToast.show(context, tr('{name} épinglée à l’accueil', {'name': s.name}), kind: CvToastKind.success, icon: Icons.push_pin_rounded);
  }
}

/// « Laquelle remplacer ? » : les 3 radios de l'accueil, toucher = remplacer.
Future<String?> _askReplace(BuildContext context, RadioStation s, List<String> pins) {
  final RadioController rc = RadioController.instance;
  return CvSheet.show<String>(
    context,
    title: tr('Remplacer une radio de l’accueil'),
    builder: (BuildContext ctx) {
      final CvFormat f = CvTokens.of(ctx).format;
      final double logo = CvSpace.s12;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Text(tr('L’accueil garde {max} radios au plus. Choisis celle que {name} remplace.', {'max': RadioController.maxPins, 'name': s.name}),
            style: CvType.body(f).copyWith(color: CvColors.text2)),
        const SizedBox(height: CvSpace.s4),
        for (int i = 0; i < pins.length; i++)
          CvListRow(
            autofocus: i == 0,
            radius: CvRadius.md,
            leading: SizedBox.square(
              dimension: logo,
              child: ClipRRect(
                borderRadius: CvRadius.brSm,
                child: rc.stationById(pins[i]) != null
                    ? RadioLogo(station: rc.stationById(pins[i])!)
                    : RadioWordmarkTile(name: pins[i]),
              ),
            ),
            title: rc.stationById(pins[i])?.name ?? pins[i],
            subtitle: rc.stationById(pins[i])?.subtitle,
            trailing: const Padding(
              padding: EdgeInsets.only(right: CvSpace.s2),
              child: Icon(Icons.swap_horiz_rounded, size: CvSizes.iconLg, color: CvColors.text2),
            ),
            onTap: () => Navigator.of(ctx).pop(pins[i]),
          ),
        const SizedBox(height: CvSpace.s4),
        Align(
          alignment: Alignment.centerRight,
          child: CvButton.ghost(label: tr('Annuler'), onPressed: () => Navigator.of(ctx).pop()),
        ),
      ]);
    },
  );
}

/// Menu d'une radio (appui long, ⋮, touche Menu) : écouter / pause, épingler, site.
Future<void> _stationMenu(BuildContext anchor, RadioStation s) async {
  final RadioController rc = RadioController.instance;
  final bool tv = CvTokens.of(anchor).isTv;
  final bool cur = rc.isCurrent(s.id) && rc.engaged;
  final bool pinned = rc.isPinned(s.id);
  final CvMenuPick<String>? pick = await CvMenu.show<String>(
    anchor,
    title: s.name,
    hasSelection: false,
    items: <CvMenuItem<String>>[
      CvMenuItem<String>('play', cur ? tr('Mettre en pause') : tr('Écouter'),
          icon: cur ? Icons.pause_rounded : Icons.play_arrow_rounded),
      CvMenuItem<String>('pin', pinned ? tr('Retirer de l’accueil') : tr('Épingler à l’accueil'),
          icon: pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined),
      if (s.homepage.startsWith('http') && !tv)
        CvMenuItem<String>('site', tr('Site de la radio'), icon: Icons.open_in_new_rounded),
    ],
  );
  if (pick == null || !anchor.mounted) return;
  switch (pick.value) {
    case 'play':
      unawaited(rc.toggleStation(s));
    case 'pin':
      await toggleRadioPin(anchor, s);
    case 'site':
      final Uri? u = Uri.tryParse(s.homepage);
      if (u != null) {
        try {
          await launchUrl(u, mode: LaunchMode.externalApplication);
        } catch (_) {}
      }
  }
}

/// Petit disque sombre posé sur un logo (égaliseur, épingle, lecture).
class _Disc extends StatelessWidget {
  const _Disc({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final double d = f.isTv ? CvSizes.iconXl : CvSizes.iconLg + CvSpace.s1;
    return Container(
      width: d,
      height: d,
      alignment: Alignment.center,
      decoration: const BoxDecoration(color: CvColors.imageOutline, shape: BoxShape.circle),
      child: child,
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// ÉCRAN RADIO
// ═══════════════════════════════════════════════════════════════════════════

class RadioScreen extends StatefulWidget {
  const RadioScreen({super.key});

  /// Nom de route : le mini-lecteur revient à l'écran déjà ouvert au lieu d'en empiler un.
  static const String routeName = '/radio';

  /// Écrans Radio montés.
  static int openCount = 0;

  @override
  State<RadioScreen> createState() => _RadioScreenState();
}

class _RadioScreenState extends State<RadioScreen> {
  final RadioController _rc = RadioController.instance;
  final TextEditingController _q = TextEditingController();
  final FocusNode _qNode = FocusNode(debugLabel: 'radio-recherche');
  final FocusNode _tvSearchNode = FocusNode(debugLabel: 'radio-tv-search');
  final Map<String, FocusNode> _stationNodes = {};
  double _gridStart = 0, _gridExtent = 128;
  int _gridColumns = 4;
  final ScrollController _scroll = ScrollController();
  final GlobalKey _panelKey = GlobalKey(debugLabel: 'radio-panneau');
  double _panelH = 0;
  RadioCatalog? _cat;
  bool _loading = true;
  String _region = '';
  String _genre = '';
  String _query = '';
  Timer? _retry;
  SpeechToText? _speech;
  bool _listening = false;
  // Rebâtit le panneau de la feuille de recherche TV quand la saisie change.
  final ValueNotifier<int> _sheetTick = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    RadioScreen.openCount++;
    final AppState app = context.read<AppState>();
    final api = app.api;
    if (api != null) _rc.attach(api, uid: app.user?.id);
    _cat = _rc.catalog;
    _loading = _cat == null;
    if (_cat != null) _region = _pickRegion(_cat!);
    unawaited(_load());
    unawaited(_rc.loadPins());
    _qNode.addListener(_onFieldFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) => _panelH = _measurePanel());
  }

  @override
  void dispose() {
    RadioScreen.openCount--;
    _retry?.cancel();
    _qNode.removeListener(_onFieldFocus);
    _qNode.dispose();
    _tvSearchNode.dispose();
    for (final node in _stationNodes.values) { node.dispose(); }
    _q.dispose();
    _scroll.dispose();
    _sheetTick.dispose();
    try {
      _speech?.stop();
    } catch (_) {}
    super.dispose();
  }

  void _onFieldFocus() {
    if (mounted) setState(() {}); // bordure de focus du champ
  }

  void _tickSheet() {
    if (mounted) _sheetTick.value++;
  }

  double _measurePanel() => _panelKey.currentContext?.size?.height ?? 0;

  // Le panneau « En ce moment » apparaît (radio lancée depuis la grille), disparaît ou
  // change de hauteur au-dessus de ce qu'on regarde : on décale le défilement d'autant,
  // la tuile touchée reste sous le doigt (ou sous le focus) au lieu de sauter.
  bool _onPanelSize(SizeChangedLayoutNotification _) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final double h = _measurePanel();
      final double delta = h - _panelH;
      _panelH = h;
      if (delta == 0 || !_scroll.hasClients) return;
      final ScrollPosition p = _scroll.position;
      if (p.pixels <= p.minScrollExtent + 1) return; // en haut : le panneau pousse la page
      p.jumpTo((p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent));
    });
    return true;
  }

  /// Région par défaut : Montréal si elle a des radios, sinon la première non vide.
  String _pickRegion(RadioCatalog c) {
    if (_region.isNotEmpty && c.regions.any((RadioFacet r) => r.id == _region && r.count > 0)) return _region;
    for (final RadioFacet r in c.regions) {
      if (r.id == 'montreal' && r.count > 0) return r.id;
    }
    for (final RadioFacet r in c.regions) {
      if (r.count > 0) return r.id;
    }
    return c.regions.isEmpty ? '' : c.regions.first.id;
  }

  Future<void> _load({bool force = false}) async {
    _retry?.cancel();
    final RadioCatalog? c = await _rc.loadCatalog(force: force);
    if (!mounted) return;
    setState(() {
      if (c != null) _cat = c;
      _loading = false;
      if (_cat != null) _region = _pickRegion(_cat!);
    });
    // Premier démarrage du serveur : il vérifie encore les flux → on relit dans 6 s.
    if (c != null && c.building && c.stations.isEmpty) {
      _retry = Timer(const Duration(seconds: 6), () {
        if (mounted) unawaited(_load(force: true));
      });
    }
  }

  // ── Recherche ─────────────────────────────────────────────────────────────
  void _setQuery(String v) {
    if (_q.text != v) {
      _q.text = v;
      _q.selection = TextSelection.collapsed(offset: v.length);
    }
    setState(() => _query = v);
    _tickSheet();
  }

  void _setListening(bool v) {
    if (!mounted) return;
    setState(() => _listening = v);
    _tickSheet();
  }

  // Recherche vocale (micro du champ, touche micro du clavier TV).
  Future<void> _voice() async {
    try {
      final SpeechToText s = _speech ??= SpeechToText();
      if (_listening) {
        await s.stop();
        _setListening(false);
        return;
      }
      final bool ok = await s.initialize(
        onStatus: (String st) {
          if (st == 'done' || st == 'notListening') _setListening(false);
        },
        onError: (_) => _setListening(false),
      );
      if (!ok) {
        if (mounted) CvToast.show(context, tr('Micro indisponible sur cet appareil'), kind: CvToastKind.warning);
        return;
      }
      _setListening(true);
      await s.listen(
        onResult: (r) {
          if (mounted) _setQuery(r.recognizedWords);
        },
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          localeId: 'fr_FR',
          listenFor: const Duration(seconds: 10),
          pauseFor: const Duration(seconds: 3),
        ),
      );
    } catch (_) {
      _setListening(false);
    }
  }

  /// TV : clavier à l'écran dans le panneau de droite ; la grille se filtre derrière.
  Future<void> _tvSearch() async {
    await CvSheet.show<void>(
      context,
      title: tr('Rechercher une radio'),
      builder: (BuildContext ctx) => ValueListenableBuilder<int>(
        valueListenable: _sheetTick,
        builder: (BuildContext ctx, _, __) {
          final CvFormat f = CvTokens.of(ctx).format;
          final int n = _cat == null ? 0 : _visible(_cat!).length;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Container(
              height: CvSizes.searchHeight(f),
              padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4),
              decoration: BoxDecoration(
                color: CvColors.surface3,
                borderRadius: CvRadius.brPill,
                border: Border.all(color: _listening ? CvColors.accent : CvColors.stroke2),
              ),
              child: Row(children: [
                const Icon(Icons.search_rounded, size: CvSizes.iconMd, color: CvColors.text3),
                const SizedBox(width: CvSpace.s3),
                Expanded(
                  child: Text(
                    _listening ? tr('Je t’écoute…') : (_query.isEmpty ? tr('Nom, ville, genre…') : _query),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: CvType.body(f).copyWith(color: _query.isEmpty ? CvColors.text3 : CvColors.text1),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: CvSpace.s2),
            Text(
              _query.isEmpty ? tr('Tape les premières lettres') : (n == 0 ? tr('Aucune radio') : trn(n, '{n} radio', '{n} radios')),
              style: CvType.caption(f).copyWith(color: CvColors.text2),
            ),
            const SizedBox(height: CvSpace.s4),
            CvTvKeyboard(
              onKey: (String k) => _setQuery(_query + k),
              onBackspace: () => _setQuery(_query.isEmpty ? '' : _query.substring(0, _query.length - 1)),
              onClear: () => _setQuery(''),
              onVoice: _voice,
              listening: _listening,
            ),
            const SizedBox(height: CvSpace.s4),
            CvButton.accent(
              label: tr('Voir les radios'),
              icon: Icons.check_rounded,
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ]);
        },
      ),
    );
    if (mounted && CvTokens.of(context).isTv) {
      final list = _cat == null ? <RadioStation>[] : _visible(_cat!);
      if (list.isNotEmpty) { _focusStation(list.first.id); } else { _tvSearchNode.requestFocus(); }
    }
  }

  // ── Filtres ───────────────────────────────────────────────────────────────
  /// Radios à afficher : la région choisie (toutes les régions pendant une recherche),
  /// le genre choisi, les grandes radios d'abord (ordre du serveur conservé ensuite).
  List<RadioStation> _visible(RadioCatalog cat) {
    final List<String> terms = _terms(_query);
    final Iterable<RadioStation> it = cat.stations.where((RadioStation s) {
      if (terms.isEmpty && s.region != _region) return false;
      if (_genre.isNotEmpty && s.genre != _genre && !s.genres.contains(_genre)) return false;
      if (terms.isEmpty) return true;
      return _matches(terms, _words('${s.name} ${s.city} ${s.freq} ${_genreOf(s, cat)} ${s.country}'));
    });
    final List<RadioStation> list = it.toList();
    return <RadioStation>[...list.where((RadioStation s) => s.featured), ...list.where((RadioStation s) => !s.featured)];
  }

  /// Genres présents dans la portée actuelle (région, ou tout pendant une recherche).
  List<RadioFacet> _genres(RadioCatalog cat) {
    final bool all = _terms(_query).isNotEmpty;
    final Map<String, int> n = <String, int>{};
    for (final RadioStation s in cat.stations) {
      if (!all && s.region != _region) continue;
      for (final String g in <String>{s.genre, ...s.genres}) {
        if (g.isNotEmpty) n[g] = (n[g] ?? 0) + 1;
      }
    }
    return <RadioFacet>[
      for (final RadioFacet g in cat.genres)
        if ((n[g.id] ?? 0) > 0) RadioFacet(g.id, g.label, n[g.id]!),
    ];
  }

  void _resetFilters() {
    _setQuery('');
    setState(() => _genre = '');
  }

  // ── Construction ──────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final RadioCatalog? cat = _cat;
    final int total = cat?.stations.length ?? 0;
    return CvPage(
      title: tr('Radio'),
      subtitle: total > 0 ? tr('{n} radios en direct', {'n': total}) : null,
      controller: _scroll,
      onRefresh: () => _load(force: true),
      actions: <Widget>[
      ],
      slivers: <Widget>[
        // Panneau « En ce moment » (radio choisie).
        SliverToBoxAdapter(
          child: NotificationListener<SizeChangedLayoutNotification>(
            onNotification: _onPanelSize,
            child: SizeChangedLayoutNotifier(
              child: KeyedSubtree(
                key: _panelKey,
                child: ListenableBuilder(
                  listenable: Listenable.merge(<Listenable>[_rc, _rc.pinsN]),
                  builder: (BuildContext context, _) {
                    final RadioStation? s = _rc.station;
                    if (s == null) return const SizedBox(width: double.infinity);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: CvSpace.s6),
                      child: f.isTv ? _tvNow(s) : _NowPanel(
                        station: s,
                        catalog: cat,
                        autofocus: f.isTv,
                        onPin: () => toggleRadioPin(context, s),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
        ..._body(context, f, cat),
      ],
    );
  }

  List<Widget> _body(BuildContext context, CvFormat f, RadioCatalog? cat) {
    if (cat == null) {
      if (_loading) return <Widget>[_gridSkeleton(f)];
      return <Widget>[
        SliverToBoxAdapter(
          child: CvError(
            title: tr('Radios indisponibles'),
            message: tr('Le serveur CinéVault ne répond pas. Vérifie ta connexion, puis réessaie.'),
            onRetry: () {
              setState(() => _loading = true);
              unawaited(_load(force: true));
            },
          ),
        ),
      ];
    }
    if (!cat.supported) {
      return <Widget>[
        SliverToBoxAdapter(
          child: CvEmpty(
            icon: Icons.radio_outlined,
            title: tr('La radio arrive bientôt'),
            message: tr('Ton serveur CinéVault doit être mis à jour pour proposer la radio en direct.'),
          ),
        ),
      ];
    }
    if (cat.stations.isEmpty) {
      if (cat.building) {
        return <Widget>[SliverToBoxAdapter(child: _preparing(f))];
      }
      return <Widget>[
        SliverToBoxAdapter(
          child: CvEmpty(
            icon: Icons.radio_outlined,
            title: tr('Aucune radio pour le moment'),
            message: tr('Aucun flux ne répond en ce moment. Réessaie dans quelques minutes.'),
            actionLabel: tr('Actualiser'),
            actionIcon: Icons.refresh_rounded,
            autofocusAction: f.isTv,
            onAction: () => unawaited(_load(force: true)),
          ),
        ),
      ];
    }
    final List<RadioStation> list = _visible(cat);
    final bool searching = _terms(_query).isNotEmpty;
    return <Widget>[
      SliverToBoxAdapter(child: _filters(f, cat, searching)),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(bottom: CvSpace.s3),
          child: Text(
            searching
                ? (list.isEmpty ? '' : trn(list.length, '{n} radio dans toutes les régions', '{n} radios dans toutes les régions'))
                : trn(list.length, '{n} radio', '{n} radios'),
            style: CvType.caption(f).copyWith(color: CvColors.text3),
          ),
        ),
      ),
      if (list.isEmpty)
        SliverToBoxAdapter(
          child: CvEmpty(
            icon: Icons.search_off_rounded,
            title: searching ? tr('Aucune radio trouvée') : tr('Aucune radio pour ce genre'),
            message: searching
                ? tr('Essaie un autre nom, une ville ou un genre.')
                : tr('Choisis un autre genre ou une autre région.'),
            actionLabel: tr('Tout afficher'),
            onAction: _resetFilters,
          ),
        )
      else
        _grid(context, f, cat, list),
    ];
  }

  Widget _filters(CvFormat f, RadioCatalog cat, bool searching) {
    if (f.isTv) return _tvFilters(cat, searching);
    final List<RadioFacet> regions = cat.regions.where((RadioFacet r) => r.count > 0).toList();
    final List<RadioFacet> genres = _genres(cat);
    const double ring = CvFocusStyle.ringGap + CvFocusStyle.ringWidth;
    int scopeCount() => cat.stations.where((RadioStation s) => searching || s.region == _region).length;
    return FocusTraversalGroup(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (regions.length > 1)
          CvSegmented<String>(
            segments: <CvSegment<String>>[for (final RadioFacet r in regions) CvSegment<String>(r.id, r.label)],
            selected: _region,
            autofocusSelected: f.isTv && !_rc.active,
            onChanged: (String r) => setState(() {
              _region = r;
              if (!_genres(cat).any((RadioFacet g) => g.id == _genre)) _genre = '';
            }),
          ),
        if (!f.isTv) ...[
          const SizedBox(height: CvSpace.s3),
          CvSearchField(
            controller: _q,
            focusNode: _qNode,
            hint: f.isPhone ? tr('Radio, ville, genre…') : tr('Rechercher une radio, une ville, un genre…'),
            listening: _listening,
            onChanged: (String v) => setState(() => _query = v),
            onSubmitted: (_) => _qNode.unfocus(),
            onClear: () => _setQuery(''),
            onVoice: _voice,
          ),
        ] else if (searching) ...[
          const SizedBox(height: CvSpace.s3),
          Align(
            alignment: Alignment.centerLeft,
            child: CvChip(
              label: tr('« {q} »', {'q': _query}),
              selected: true,
              removable: true,
              onRemove: () => _setQuery(''),
            ),
          ),
        ],
        if (genres.isNotEmpty) ...[
          const SizedBox(height: CvSpace.s2),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            padding: const EdgeInsets.symmetric(vertical: ring),
            child: Row(children: [
              CvChip(
                label: tr('Tout'),
                count: scopeCount(),
                selected: _genre.isEmpty,
                onSelected: (_) => setState(() => _genre = ''),
              ),
              for (final RadioFacet g in genres) ...[
                const SizedBox(width: CvSpace.s2),
                CvChip(
                  label: g.label,
                  count: g.count,
                  selected: _genre == g.id,
                  onSelected: (bool v) => setState(() => _genre = v ? g.id : ''),
                ),
              ],
            ]),
          ),
        ],
        const SizedBox(height: CvSpace.s3),
      ]),
    );
  }

  /// Colonnes de la grille : celles du catalogue (+ 1 hors téléphone : un logo carré
  /// n'a pas besoin de la largeur d'une affiche).
  int _cols(BuildContext context, CvFormat f) {
    final double w = MediaQuery.sizeOf(context).width;
    if (f.isTv) return ((w - 96) / 210).floor().clamp(3, 6);
    return CvSizes.cols(w, isTv: f.isTv) + (f.isPhone ? 0 : 1);
  }

  Widget _grid(BuildContext context, CvFormat f, RadioCatalog cat, List<RadioStation> list) {
    final int cols = _cols(context, f);
    final double gap = CvSpace.cardGap(f) + (f.isTv ? CvSpace.s1 : 0);
    final double textH = CvSpace.s2 +
        cvLineHeight(context, CvType.label(f)) +
        2 * cvLineHeight(context, CvType.caption(f)) +
        CvSpace.s1;
    return SliverLayoutBuilder(builder: (BuildContext context, c) {
      if (f.isTv) { _gridStart = c.precedingScrollExtent; _gridExtent = 104 + gap + CvSpace.s2; _gridColumns = cols; }
      final double tile = (c.crossAxisExtent - gap * (cols - 1)) / cols;
      return SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          crossAxisSpacing: gap,
          mainAxisSpacing: gap + CvSpace.s2,
          mainAxisExtent: f.isTv ? 104 : tile + textH,
        ),
        delegate: SliverChildBuilderDelegate(
          (BuildContext context, int i) {
            final RadioStation s = list[i];
            final child = ListenableBuilder(
              listenable: Listenable.merge(<Listenable>[_rc, _rc.pinsN]),
              builder: (BuildContext context, _) => _StationTile(
                station: s,
                genre: _genreOf(s, cat),
                current: _rc.isCurrent(s.id),
                pinned: _rc.isPinned(s.id),
                focusNode: f.isTv ? _nodeFor(s.id) : null,
                onTap: () => unawaited(_rc.toggleStation(s)),
              ),
            );
            if (!f.isTv) return child;
            return Focus(key: ValueKey('radio-tv-cell-${s.id}'), skipTraversal: true, canRequestFocus: false,
              onKeyEvent: (_, event) {
                if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
                final key = event.logicalKey;
                var target = i;
                if (key == LogicalKeyboardKey.arrowUp) {
                  if (i < cols) { if (_scroll.hasClients) { _scroll.jumpTo(0); } _tvSearchNode.requestFocus(); return KeyEventResult.handled; }
                  target -= cols;
                } else if (key == LogicalKeyboardKey.arrowDown) {
                  target = math.min(i + cols, list.length - 1);
                } else if (key == LogicalKeyboardKey.arrowLeft) {
                  target = i % cols == 0 ? i : i - 1;
                } else if (key == LogicalKeyboardKey.arrowRight) {
                  target = i % cols == cols - 1 ? i : math.min(i + 1, list.length - 1);
                } else { return KeyEventResult.ignored; }
                _focusStation(list[target].id);
                return KeyEventResult.handled;
              }, child: child);
          },
          childCount: list.length,
        ),
      );
    });
  }

  FocusNode _nodeFor(String id) => _stationNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'radio-tv-station-$id'));

  void _focusStation(String id) {
    final node = _nodeFor(id);
    final index = _cat == null ? -1 : _visible(_cat!).indexWhere((s) => s.id == id);
    if (_scroll.hasClients && index >= 0) {
      final p = _scroll.position;
      final top = _gridStart + (index ~/ _gridColumns) * _gridExtent;
      if (top < p.pixels + 12 || top + _gridExtent > p.pixels + p.viewportDimension - 12) {
        p.jumpTo((top - (p.viewportDimension - _gridExtent) / 2).clamp(p.minScrollExtent, p.maxScrollExtent));
      }
    }
    // Le sliver remonte la cellule avant de lui confier le focus. Ne jamais chercher
    // les ancêtres d'une ancienne cellule désactivée après un défilement rapide.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) { node.requestFocus(); }
    });
    // Une touche D-pad ne repeint pas forcément une grille immobile. Sans frame
    // demandée, le focus différé attendrait indéfiniment sur une vraie TV.
    WidgetsBinding.instance.scheduleFrame();
  }

  Widget _tvNow(RadioStation s) => CvGroupCard(children: [Padding(
    padding: const EdgeInsets.all(CvSpace.s3),
    child: Row(children: [
      SizedBox.square(dimension: 48, child: RadioLogo(station: s)),
      const SizedBox(width: CvSpace.s4),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(s.name, style: CvType.title(CvFormat.tv)),
        Text(_rc.now?.headline ?? s.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: CvType.caption(CvFormat.tv).copyWith(color: CvColors.text2)),
      ])),
      CvIconButton(icon: _rc.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
        tooltip: _rc.playing ? tr('Mettre en pause') : tr('Écouter'), onPressed: () => unawaited(_rc.toggle())),
      const SizedBox(width: CvSpace.s3),
      CvButton.secondary(label: tr('Plein écran'), icon: Icons.fullscreen_rounded, size: CvButtonSize.sm,
        onPressed: () => openRadioFullscreen(context)),
    ]))]);

  Widget _tvFilters(RadioCatalog cat, bool searching) {
    final region = cat.regions.where((r) => r.id == _region).firstOrNull;
    final genre = _genres(cat).where((g) => g.id == _genre).firstOrNull;
    Future<void> choose(bool regions, BuildContext anchor) async {
      final items = regions ? cat.regions.where((r) => r.count > 0).toList() : [RadioFacet('', tr('Tous les genres')), ..._genres(cat)];
      final picked = await CvMenu.show<String>(anchor, title: regions ? tr('Région') : tr('Genre'),
        items: [for (final item in items) CvMenuItem(item.id, item.label)], selected: regions ? _region : _genre);
      if (picked != null && mounted) setState(() { if (regions) { _region = picked.value; _genre = ''; } else { _genre = picked.value; } });
    }
    return Focus(skipTraversal: true, canRequestFocus: false, onKeyEvent: (_, event) {
      if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.arrowDown) {
        final list = _visible(cat);
        if (list.isNotEmpty) _focusStation(list.first.id);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }, child: Padding(padding: const EdgeInsets.only(top: CvSpace.s2, bottom: CvSpace.s4),
      child: Row(children: [
        Expanded(child: CvButton.secondary(key: const ValueKey('radio-tv-search'), autofocus: true,
          focusNode: _tvSearchNode, label: searching ? tr('« {q} »', {'q': _query}) : tr('Rechercher une radio'), icon: Icons.search_rounded,
          size: CvButtonSize.sm, onPressed: _tvSearch)),
        const SizedBox(width: CvSpace.s3),
        Builder(builder: (anchor) => CvButton.secondary(label: region?.label ?? tr('Région'), icon: Icons.public_rounded,
          size: CvButtonSize.sm, onPressed: () => choose(true, anchor))),
        const SizedBox(width: CvSpace.s3),
        Builder(builder: (anchor) => CvButton.secondary(label: genre?.label ?? tr('Tous les genres'), icon: Icons.tune_rounded,
          size: CvButtonSize.sm, onPressed: () => choose(false, anchor))),
        if (searching) ...[const SizedBox(width: CvSpace.s2), CvIconButton(icon: Icons.close_rounded,
          tooltip: tr('Effacer la recherche'), onPressed: () => _setQuery(''))],
      ])));
  }

  Widget _gridSkeleton(CvFormat f) => SliverToBoxAdapter(
        child: Builder(builder: (BuildContext context) {
          final int cols = _cols(context, f);
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CvSkeleton(width: CvSpace.s20 * 4, height: CvSizes.chipHeight(f), radius: CvRadius.pill),
            const SizedBox(height: CvSpace.s6),
            for (int r = 0; r < 3; r++)
              Padding(
                padding: const EdgeInsets.only(bottom: CvSpace.s6),
                child: Row(children: [
                  for (int i = 0; i < cols; i++) ...[
                    if (i > 0) SizedBox(width: CvSpace.cardGap(f)),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
                        AspectRatio(aspectRatio: 1, child: CvSkeleton(radius: CvRadius.sm)),
                        SizedBox(height: CvSpace.s2),
                        FractionallySizedBox(widthFactor: 0.8, child: CvSkeleton.line(height: 12)),
                        SizedBox(height: CvSpace.s1 + 2),
                        FractionallySizedBox(widthFactor: 0.55, child: CvSkeleton.line(height: 10)),
                      ]),
                    ),
                  ],
                ]),
              ),
          ]);
        }),
      );

  Widget _preparing(CvFormat f) => Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: CvSpace.s8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const SizedBox.square(
                dimension: CvSizes.iconXl,
                child: CircularProgressIndicator(strokeWidth: 3, color: CvColors.accent),
              ),
              const SizedBox(height: CvSpace.s4),
              Text(tr('Préparation des radios…'), textAlign: TextAlign.center, style: CvType.title(f)),
              const SizedBox(height: CvSpace.s2),
              Text(
                tr('Le serveur vérifie que chaque radio répond. La première fois, ça prend une minute.'),
                textAlign: TextAlign.center,
                style: CvType.bodySm(f).copyWith(color: CvColors.text2),
              ),
            ]),
          ),
        ),
      );
}

// ═══════════════════════════════════════════════════════════════════════════
// PANNEAU « EN CE MOMENT »
// ═══════════════════════════════════════════════════════════════════════════

class _NowPanel extends StatelessWidget {
  const _NowPanel({required this.station, required this.catalog, required this.autofocus, required this.onPin});

  final RadioStation station;
  final RadioCatalog? catalog;
  final bool autofocus;
  final VoidCallback onPin;

  Widget _state(CvFormat f, RadioController rc) {
    switch (rc.phase) {
      case RadioPhase.playing:
        return Row(mainAxisSize: MainAxisSize.min, children: [
          const CvBadge(kind: CvBadgeKind.live),
          const SizedBox(width: CvSpace.s2),
          RadioEqualizer(active: !rc.buffering, size: f.isTv ? CvSizes.iconMd : CvSizes.iconSm),
          if (rc.buffering) ...[
            const SizedBox(width: CvSpace.s2),
            Text(tr('Mise en mémoire…'), style: CvType.caption(f).copyWith(color: CvColors.text2)),
          ],
        ]);
      case RadioPhase.connecting:
        return CvStatusPill(tr('Connexion…'), tone: CvTone.accent);
      case RadioPhase.paused:
        return CvStatusPill(tr('En pause'));
      case RadioPhase.error:
        return CvStatusPill(tr('Indisponible'), tone: CvTone.danger, icon: Icons.cloud_off_rounded);
      case RadioPhase.idle:
        return const SizedBox.shrink();
    }
  }

  Widget _play(RadioController rc, CvButtonSize size, {bool expand = false}) {
    switch (rc.phase) {
      case RadioPhase.connecting:
        return CvButton.play(
            label: tr('Connexion…'),
            icon: Icons.pause_rounded,
            loading: true,
            size: size,
            expand: expand,
            autofocus: autofocus,
            onPressed: rc.pause);
      case RadioPhase.playing:
        return CvButton.play(
            label: tr('Pause'), icon: Icons.pause_rounded, size: size, expand: expand, autofocus: autofocus, onPressed: rc.pause);
      case RadioPhase.error:
        return CvButton.play(
            label: tr('Réessayer'),
            icon: Icons.refresh_rounded,
            size: size,
            expand: expand,
            autofocus: autofocus,
            onPressed: rc.resume);
      case RadioPhase.paused:
      case RadioPhase.idle:
        return CvButton.play(label: tr('Écouter'), size: size, expand: expand, autofocus: autofocus, onPressed: rc.resume);
    }
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final RadioController rc = RadioController.instance;
    final RadioNow? n = rc.now;
    final RadioNow? t = (n != null && n.known) ? n : null;
    final bool wide = !f.isPhone;
    final bool pinned = rc.isPinned(station.id);
    final double art = f.isTv ? CvSpace.s20 * 2 + CvSpace.s2 : (wide ? CvSpace.s20 * 2 : CvSpace.s20 + CvSpace.s6);
    final String artwork = t?.artwork ?? '';
    final String genre = _genreOf(station, catalog);
    final String meta = [if (station.subtitle.isNotEmpty) station.subtitle, if (genre.isNotEmpty) genre].join(' · ');

    final Widget info = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      _state(f, rc),
      const SizedBox(height: CvSpace.s2),
      Text(station.name,
          maxLines: 1, overflow: TextOverflow.ellipsis, style: f.isTv ? CvType.headline(f) : CvType.titleLg(f)),
      if (meta.isNotEmpty) ...[
        const SizedBox(height: CvSpace.s1 / 2),
        Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
      ],
      const SizedBox(height: CvSpace.s3),
      if (rc.phase == RadioPhase.error)
        Text(rc.error ?? tr('Cette radio ne répond pas pour le moment.'),
            maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.bodySm(f).copyWith(color: CvColors.danger))
      else if (t != null) ...[
        // Une chanson : « En ce moment » ; une émission (Radio France…) : « À l'antenne ».
        Text((t.isProgram ? tr('À l’antenne') : tr('En ce moment')).toUpperCase(),
            style: CvType.overline(f).copyWith(color: CvColors.text2)),
        const SizedBox(height: CvSpace.s1),
        Text(t.headline, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
        if (t.artist.isNotEmpty)
          Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.body(f).copyWith(color: CvColors.text2)),
      ] else
        Text(
          station.hasNow
              ? tr('Le titre s’affiche dès que la station l’annonce.')
              : tr('Cette station n’annonce pas ses titres.'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: CvType.bodySm(f).copyWith(color: CvColors.text2),
        ),
    ]);

    final CvButtonSize size = wide ? CvButtonSize.lg : CvButtonSize.md;
    final String pinLabel =
        pinned ? (wide ? tr('Épinglée à l’accueil') : tr('Épinglée')) : (wide ? tr('Épingler à l’accueil') : tr('Épingler'));
    final IconData pinIcon = pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined;

    // Actions EN LIGNE (téléphone, tablette étroite) : Lecture · Épingler · ⛶ · ■.
    final Widget actionsRow = FocusTraversalGroup(
      child: Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, crossAxisAlignment: WrapCrossAlignment.center, children: [
        _play(rc, size),
        CvButton.secondary(label: pinLabel, icon: pinIcon, size: size, onPressed: onPin),
        CvIconButton(
          icon: Icons.open_in_full_rounded,
          tooltip: tr('Plein écran'),
          size: size,
          onPressed: () => openRadioFullscreen(context),
        ),
        CvIconButton(icon: Icons.nightlight_round, tooltip: tr('Mode veille radio'), size: size,
          onPressed: () => ScreensaverHost.preview(context, radio: true)),
        CvIconButton(
          icon: Icons.stop_rounded,
          tooltip: tr('Arrêter la radio'),
          size: size,
          onPressed: () => unawaited(rc.stop()),
        ),
      ]),
    );

    // Actions EN COLONNE à droite (grand écran, TV) : le panneau reste bas, la grille
    // des radios reste à l'écran.
    final Widget actionsColumn = FocusTraversalGroup(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        _play(rc, size, expand: true),
        const SizedBox(height: CvSpace.s2),
        CvButton.secondary(label: pinLabel, icon: pinIcon, size: size, expand: true, onPressed: onPin),
        const SizedBox(height: CvSpace.s2),
        CvButton.ghost(label: tr('Mode veille'), icon: Icons.nightlight_round, size: size, expand: true,
          onPressed: () => ScreensaverHost.preview(context, radio: true)),
        const SizedBox(height: CvSpace.s2),
        Row(children: [
          Expanded(
            child: CvButton.ghost(
              label: tr('Plein écran'),
              icon: Icons.open_in_full_rounded,
              size: size,
              expand: true,
              semanticLabel: tr('Ouvrir la radio en plein écran'),
              onPressed: () => openRadioFullscreen(context),
            ),
          ),
          const SizedBox(width: CvSpace.s2),
          CvIconButton(
            icon: Icons.stop_rounded,
            tooltip: tr('Arrêter la radio'),
            size: size,
            onPressed: () => unawaited(rc.stop()),
          ),
        ]),
      ]),
    );

    // Pochette = zone « Plein écran » (toucher, OK).
    final Widget artBox = SizedBox.square(
      dimension: art,
      child: CvFocusable(
        onTap: () => openRadioFullscreen(context),
        radius: CvRadius.md,
        focusScale: CvFocusStyle.controlScaleFor(context),
        semanticLabel: tr('Plein écran : {name}', {'name': station.name}),
        child: Stack(fit: StackFit.expand, children: [
          _NowArt(station: station, artwork: artwork),
          const Positioned(
            top: CvSpace.s2,
            right: CvSpace.s2,
            child: _Disc(child: Icon(Icons.open_in_full_rounded, size: CvSizes.iconSm, color: CvColors.text1)),
          ),
        ]),
      ),
    );
    final double pad = CvSpace.padInner(f) + (wide ? CvSpace.s1 : 0);
    final Widget content = Padding(
      padding: EdgeInsets.all(pad),
      child: LayoutBuilder(builder: (BuildContext context, BoxConstraints c) {
        if (wide && c.maxWidth >= CvSpace.s20 * 9) {
          return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            artBox,
            const SizedBox(width: CvSpace.s6),
            Expanded(child: info),
            const SizedBox(width: CvSpace.s6),
            SizedBox(width: f.isTv ? CvSpace.s20 * 4 - CvSpace.s4 : CvSpace.s20 * 3, child: actionsColumn),
          ]);
        }
        if (wide) {
          return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            artBox,
            const SizedBox(width: CvSpace.s6),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                info,
                const SizedBox(height: CvSpace.s5),
                actionsRow,
              ]),
            ),
          ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            artBox,
            const SizedBox(width: CvSpace.s4),
            Expanded(child: info),
          ]),
          const SizedBox(height: CvSpace.s4),
          actionsRow,
        ]);
      }),
    );

    // Fond : la pochette du morceau floutée UNE fois (RepaintBoundary) sous un voile
    // opaque .85 — une simple teinte. TV et Mode performance : verre peint, sans flou.
    final bool blur = artwork.isNotEmpty && cvGlassAllowed(context);
    return Semantics(
      container: true,
      label: '${tr('En ce moment : {name}', {'name': station.name})}${t != null ? ', ${t.line}' : ''}',
      child: ClipRRect(
        borderRadius: CvRadius.brLg,
        child: Stack(children: [
          Positioned.fill(
            child: blur
                ? RepaintBoundary(
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(sigmaX: 40, sigmaY: 40, tileMode: TileMode.decal),
                      child: CachedNetworkImage(
                        imageUrl: artwork,
                        fit: BoxFit.cover,
                        memCacheWidth: 240,
                        errorWidget: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                  )
                : DecoratedBox(decoration: CvDecorations.painted(radius: CvRadius.lg)),
          ),
          if (blur) const Positioned.fill(child: ColoredBox(color: CvColors.scrim)),
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: CvRadius.brLg,
                  border: Border.all(color: rc.playing ? CvColors.accent.withValues(alpha: 0.35) : CvColors.stroke1),
                ),
              ),
            ),
          ),
          content,
        ]),
      ),
    );
  }
}

/// Pochette du morceau (logo de la station en médaillon), sinon le logo.
class _NowArt extends StatelessWidget {
  const _NowArt({required this.station, required this.artwork});

  final RadioStation station;
  final String artwork;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (BuildContext context, BoxConstraints c) {
      final double w = c.maxWidth;
      final Widget logo = RadioLogo(station: station);
      return Stack(clipBehavior: Clip.none, children: [
        Positioned.fill(
          child: ClipRRect(
            borderRadius: CvRadius.brMd,
            child: artwork.isEmpty
                ? logo
                : CachedNetworkImage(
                    imageUrl: artwork,
                    fit: BoxFit.cover,
                    memCacheWidth: decodeCap(context, w, maxCap: 600),
                    fadeInDuration: CvMotion.of(context, CvMotion.base),
                    placeholder: (_, __) => logo,
                    errorWidget: (_, __, ___) => logo,
                  ),
          ),
        ),
        if (artwork.isNotEmpty)
          Positioned(
            right: CvSpace.s2,
            bottom: CvSpace.s2,
            width: w * 0.32,
            height: w * 0.32,
            child: DecoratedBox(
              decoration: const BoxDecoration(borderRadius: CvRadius.brSm, boxShadow: CvShadows.e2),
              child: ClipRRect(borderRadius: CvRadius.brSm, child: RadioLogo(station: station)),
            ),
          ),
      ]);
    });
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// TUILE DE RADIO (grille)
// ═══════════════════════════════════════════════════════════════════════════

class _StationTile extends StatelessWidget {
  const _StationTile({
    required this.station,
    required this.genre,
    required this.current,
    required this.pinned,
    required this.onTap,
    this.focusNode,
  });

  final RadioStation station;
  final String genre;
  final bool current;
  final bool pinned;
  final VoidCallback onTap;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final RadioController rc = RadioController.instance;
    final double r = CvRadius.card(f);
    final double inset = f.isTv ? CvSpace.s2 : CvSpace.s1 + 2;
    final RadioPhase phase = current ? rc.phase : RadioPhase.idle;
    final bool live = phase == RadioPhase.playing;
    final String sub = station.subtitle.isNotEmpty ? station.subtitle : station.country;
    return Builder(builder: (BuildContext anchor) {
      final Widget art = CvFocusable(
        focusNode: focusNode,
        onTap: onTap,
        onLongPress: () => unawaited(_stationMenu(anchor, station)),
        radius: r,
        semanticLabel: [
          station.name,
          if (sub.isNotEmpty) sub,
          if (genre.isNotEmpty) genre,
          if (live) tr('en direct, en lecture'),
          if (pinned) tr('épinglée à l’accueil'),
        ].join(', '),
        builder: (BuildContext ctx, bool focused) => ClipRRect(
          borderRadius: BorderRadius.circular(r),
          child: Stack(fit: StackFit.expand, children: [
            RadioLogo(station: station),
            if (current)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(r),
                      border: Border.all(color: CvColors.accent, width: 2),
                    ),
                  ),
                ),
              ),
            if (live) Positioned(top: inset, left: inset, child: const CvBadge(kind: CvBadgeKind.live, onImage: true)),
            if (pinned)
              Positioned(
                left: inset,
                bottom: inset,
                child: const _Disc(child: Icon(Icons.push_pin_rounded, size: CvSizes.iconSm, color: CvColors.text1)),
              ),
            if (current)
              Positioned(
                right: inset,
                bottom: inset,
                child: _Disc(
                  child: switch (phase) {
                    RadioPhase.playing => RadioEqualizer(active: !rc.buffering, size: CvSizes.iconSm),
                    RadioPhase.connecting => const SizedBox.square(
                        dimension: CvSizes.iconSm,
                        child: CircularProgressIndicator(strokeWidth: 2, color: CvColors.text1),
                      ),
                    RadioPhase.error => const Icon(Icons.error_outline_rounded, size: CvSizes.iconSm, color: CvColors.danger),
                    _ => const Icon(Icons.pause_rounded, size: CvSizes.iconSm, color: CvColors.text1),
                  },
                ),
              )
            else if (focused)
              Positioned(
                right: inset,
                bottom: inset,
                child: const _Disc(child: Icon(Icons.play_arrow_rounded, size: CvSizes.iconMd, color: CvColors.text1)),
              ),
          ]),
        ),
      );
      // Menu (écouter, épingler, site) : appui long, OK long ou touche Menu ; épingler se
      // fait aussi depuis le panneau « En ce moment ». Le nom garde toute la largeur.
      if (f.isTv) { return CvFocusable(focusNode: focusNode, onTap: onTap,
        onLongPress: () => unawaited(_stationMenu(anchor, station)),
        focusScale: 1.02, radius: r,
        semanticLabel: '${station.name}, $sub, $genre${live ? ', ${tr('en direct')}' : ''}',
        builder: (context, focused) => AnimatedContainer(
          duration: CvMotion.of(context, CvMotion.fast), padding: const EdgeInsets.all(CvSpace.s3),
          decoration: BoxDecoration(color: focused ? CvColors.fill2 : CvColors.surface1,
            borderRadius: BorderRadius.circular(r), border: Border.all(color: current ? CvColors.accent : CvColors.stroke1)),
          child: Row(children: [
            SizedBox.square(dimension: 60, child: ClipRRect(borderRadius: CvRadius.brSm, child: RadioLogo(station: station))),
            const SizedBox(width: CvSpace.s3),
            Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(station.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.label(f)),
              Text(live ? tr('En direct') : sub, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.caption(f).copyWith(color: live ? CvColors.accent : CvColors.text2)),
            ])),
          ]))); }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        AspectRatio(aspectRatio: 1, child: art),
        const SizedBox(height: CvSpace.s2),
        ExcludeSemantics(
          child: Text(station.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: CvType.label(f).copyWith(color: current ? CvColors.accent : CvColors.text1)),
        ),
        ExcludeSemantics(
          child: Text(sub,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text2)),
        ),
        ExcludeSemantics(
          child: Text(genre,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text3)),
        ),
      ]);
    });
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// ACCUEIL : RANGÉE « TES RADIOS »
// ═══════════════════════════════════════════════════════════════════════════

/// Rangée « Tes radios » de l'accueil (contrat R2) : les radios épinglées (3 au plus).
/// Vide (rien de rendu) tant qu'aucune radio épinglée n'est connue. Ce qui joue est relu
/// toutes les 30 s, SEULEMENT quand l'accueil est à l'écran (section visible, aucune page
/// par-dessus, app au premier plan).
class RadioHomeRow extends StatefulWidget {
  const RadioHomeRow({
    super.key,
    required this.metrics,
    required this.onOpenAll,
    this.index = 99,
    this.verticalAlignment = 0.15,
    this.onFocusStation,
  });

  final CvCardMetrics metrics;

  /// Ouvre l'écran Radio (« Tout voir », carte TV « Toutes les radios »).
  final VoidCallback onOpenAll;
  final int index;
  final double verticalAlignment;

  /// TV : la carte focalisée alimente la zone d'info du billboard.
  final ValueChanged<RadioStation>? onFocusStation;

  @override
  State<RadioHomeRow> createState() => _RadioHomeRowState();
}

class _RadioHomeRowState extends State<RadioHomeRow> with WidgetsBindingObserver {
  final RadioController _rc = RadioController.instance;
  Map<String, RadioNow> _now = const <String, RadioNow>{};
  Timer? _timer;
  ValueListenable<bool>? _ticker;
  bool _fg = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _rc.pinsN.addListener(_onPins);
    _ensureStations();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // TickerMode : faux quand la section Accueil est masquée (IndexedStack de la coque)
    // ou qu'une page la recouvre.
    final ValueListenable<bool> t = TickerMode.getNotifier(context);
    if (!identical(t, _ticker)) {
      _ticker?.removeListener(_sync);
      _ticker = t;
      t.addListener(_sync);
    }
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _rc.pinsN.removeListener(_onPins);
    _ticker?.removeListener(_sync);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _fg = state == AppLifecycleState.resumed;
    _sync();
  }

  bool get _visible => _fg && (_ticker?.value ?? true);

  void _sync() {
    if (_visible) {
      if (_timer == null) {
        unawaited(_fetch());
        _timer = Timer.periodic(const Duration(seconds: 30), (_) => unawaited(_fetch()));
      }
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> _fetch() async {
    final api = _rc.api;
    final List<String> ids = _rc.pinsN.value;
    if (api == null || ids.isEmpty) return;
    final Map<String, RadioNow>? r = await api.radioNowBatch(ids);
    if (!mounted || r == null) return;
    setState(() => _now = r);
  }

  void _onPins() {
    _ensureStations();
    if (_visible) unawaited(_fetch());
  }

  // Une radio épinglée inconnue (ni annuaire, ni copie locale) : on lit l'annuaire.
  void _ensureStations() {
    if (_rc.pinsN.value.any((String id) => _rc.stationById(id) == null)) {
      unawaited(_rc.loadCatalog());
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[_rc, _rc.pinsN, _rc.catalogN]),
      builder: (BuildContext context, _) {
        final List<RadioStation> stations = <RadioStation>[
          for (final String id in _rc.pinsN.value)
            if (_rc.stationById(id) != null) _rc.stationById(id)!,
        ];
        if (stations.isEmpty) return const SizedBox.shrink();
        final CvCardMetrics m = widget.metrics;
        final double w = m.landscape;
        final double h = _PinnedRadioCard.heightFor(m.format);
        return CvRow(
          title: tr('Tes radios'),
          storageKey: 'home-radios',
          index: widget.index,
          itemCount: stations.length,
          itemWidth: w,
          itemHeight: h,
          metrics: m,
          verticalAlignment: widget.verticalAlignment,
          onSeeAll: widget.onOpenAll,
          seeAllLabel: tr('Toutes les radios'),
          onItemFocus: widget.onFocusStation == null
              ? null
              : (int i) {
                  if (i < stations.length) widget.onFocusStation!(stations[i]);
                },
          itemBuilder: (BuildContext context, int i) => _PinnedRadioCard(
            station: stations[i],
            now: _rc.isCurrent(stations[i].id) && _rc.now != null ? _rc.now : _now[stations[i].id],
            width: w,
            onOpenAll: widget.onOpenAll,
          ),
        );
      },
    );
  }
}

/// Carte d'une radio épinglée : logo, nom, ce qui joue ; lecture / pause.
class _PinnedRadioCard extends StatelessWidget {
  const _PinnedRadioCard({required this.station, required this.now, required this.width, required this.onOpenAll});

  final RadioStation station;
  final RadioNow? now;
  final double width;
  final VoidCallback onOpenAll;

  static double heightFor(CvFormat f) => f.isTv ? CvSpace.s20 + CvSpace.s6 : CvSpace.s20 + CvSpace.s4;

  Future<void> _menu(BuildContext anchor) async {
    // Radio en écoute (ou en pause) : son plein écran « En écoute » en premier.
    final bool current = RadioController.instance.isCurrent(station.id);
    final CvMenuPick<String>? pick = await CvMenu.show<String>(
      anchor,
      title: station.name,
      hasSelection: false,
      items: <CvMenuItem<String>>[
        if (current) CvMenuItem<String>('full', tr('Plein écran'), icon: Icons.open_in_full_rounded),
        CvMenuItem<String>('open', tr('Ouvrir la radio'), icon: Icons.radio_rounded),
        CvMenuItem<String>('unpin', tr('Retirer de l’accueil'), icon: Icons.push_pin_outlined),
      ],
    );
    if (pick == null || !anchor.mounted) return;
    if (pick.value == 'full') openRadioFullscreen(anchor);
    if (pick.value == 'open') onOpenAll();
    if (pick.value == 'unpin') await toggleRadioPin(anchor, station);
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final RadioController rc = RadioController.instance;
    final bool current = rc.isCurrent(station.id);
    final RadioPhase phase = current ? rc.phase : RadioPhase.idle;
    final bool live = phase == RadioPhase.playing;
    final RadioNow? n = now;
    final String line = switch (phase) {
      RadioPhase.connecting => tr('Connexion…'),
      RadioPhase.error => rc.error ?? tr('Indisponible pour le moment'),
      _ => (n != null && n.known) ? n.line : (station.subtitle.isNotEmpty ? station.subtitle : tr('En direct')),
    };
    final double h = heightFor(f);
    final double logo = h - 2 * CvSpace.s3;
    final double disc = f.isTv ? CvSizes.iconButton(f) : CvSpace.s10;
    return SizedBox(
      width: width,
      height: h,
      child: Builder(
        builder: (BuildContext anchor) => CvFocusable(
          onTap: () => unawaited(rc.toggleStation(station)),
          onLongPress: () => unawaited(_menu(anchor)),
          radius: CvRadius.lg,
          semanticLabel: [
            station.name,
            if (live) tr('en direct'),
            line,
            live ? tr('appuie pour mettre en pause') : tr('appuie pour écouter'),
          ].join(', '),
          builder: (BuildContext ctx, bool focused) => AnimatedContainer(
            duration: CvMotion.of(ctx, CvMotion.fast),
            curve: CvMotion.standard,
            padding: const EdgeInsets.all(CvSpace.s3),
            decoration: BoxDecoration(
              color: current ? CvColors.surface2 : CvColors.surface1,
              borderRadius: CvRadius.brLg,
              border: Border.all(color: live ? CvColors.accent.withValues(alpha: 0.55) : CvColors.stroke1),
            ),
            child: Row(children: [
              SizedBox.square(
                dimension: logo,
                child: ClipRRect(borderRadius: CvRadius.brSm, child: RadioLogo(station: station)),
              ),
              const SizedBox(width: CvSpace.s3),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text(station.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: CvType.title(f).copyWith(color: current ? CvColors.accent : CvColors.text1)),
                      ),
                      if (live) ...[
                        const SizedBox(width: CvSpace.s2),
                        RadioEqualizer(active: !rc.buffering, size: CvSizes.iconSm - 2),
                      ],
                    ]),
                    const SizedBox(height: CvSpace.s1 / 2),
                    Text(line,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: CvType.caption(f)
                            .copyWith(color: phase == RadioPhase.error ? CvColors.danger : CvColors.text2)),
                  ],
                ),
              ),
              const SizedBox(width: CvSpace.s2),
              // Lecture / pause : disque blanc (le toucher de la carte entière fait pareil).
              Container(
                width: disc,
                height: disc,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: focused && f.isTv ? CvColors.ctaHover : CvColors.cta,
                  shape: BoxShape.circle,
                ),
                child: phase == RadioPhase.connecting
                    ? SizedBox.square(
                        dimension: disc * 0.45,
                        child: const CircularProgressIndicator(strokeWidth: 2, color: CvColors.ctaInk),
                      )
                    : Icon(
                        phase == RadioPhase.error
                            ? Icons.refresh_rounded
                            : ((live || phase == RadioPhase.connecting) ? Icons.pause_rounded : Icons.play_arrow_rounded),
                        size: disc * 0.6,
                        color: CvColors.ctaInk,
                      ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
