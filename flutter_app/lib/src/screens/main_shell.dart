import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../cast.dart' show CastBar;
import '../design/cv_components.dart';
import '../design/cv_nav.dart';
import '../design/cv_tv_navigation.dart';
import '../i18n.dart';
import '../responsive.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable;
import 'canal_tv_screen.dart';
import 'catalog_screen.dart';
import 'community_screen.dart';
import 'downloads_screen.dart';
import 'favorites_screen.dart';
import 'home_screen.dart';
import 'library_access_screen.dart';
import 'library_health_screen.dart';
import 'live_tv_screen.dart';
import 'logs_screen.dart';
import 'machine_room_screen.dart';
import 'music_screen.dart';
import 'other_screen.dart';
import 'profile_screen.dart';
import 'radio_fullscreen.dart' show openRadioFullscreen;
import 'radio_screen.dart';
import 'requests_screen.dart';
import 'sagas_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'suggestions_screen.dart';
import 'tv_guide_screen.dart';
import 'video_lists_screen.dart';
import 'video_rooms_screen.dart';
import 'youtube_screen.dart';

/// Espace à réserver EN BAS des pages qui défilent :
///  • téléphone : le contenu passe DERRIÈRE la barre d'onglets en verre (extendBody) →
///    zone sûre + barre (64) + mini-lecteur (64) s'il joue + une respiration ;
///  • tablette : la barre et le mini-lecteur sont SOUS le contenu (colonne) → petite marge ;
///  • TV : le mini-lecteur est une pilule posée en bas à droite → sa hauteur + zone sûre.
/// Réactif : pense à reconstruire (AnimatedBuilder sur MusicController) là où c'est utilisé.
/// Page POUSSÉE depuis la coque (Plus, rail) : pas de barre d'onglets ; le mini-lecteur
/// est posé SOUS la page (téléphone, tablette) ou en pilule (TV) par [_ShellPushedPage].
double shellBottomInset(BuildContext context) {
  final r = Responsive.of(context);
  final playing = CvMiniPlayer.visible;
  if (context.getInheritedWidgetOfExactType<_ShellPushedScope>() != null) {
    if (r.isTv) {
      return CvSpace.tvSafe.bottom + (playing ? CvSizes.miniPlayerHeight + CvSpace.s2 + CvSpace.s4 : 0);
    }
    // Téléphone / tablette : la zone sûre du bas est déjà prise par le mini-lecteur
    // quand il est là (padding retiré par _ShellPushedPage) → juste une respiration.
    return MediaQuery.viewPaddingOf(context).bottom + CvSpace.s6;
  }
  // Page poussée AILLEURS que par la coque (Accueil « Ma liste › Tout voir », Profil…) :
  // ni barre d'onglets ni mini-lecteur au-dessus d'elle → ne pas leur réserver de place.
  if (context.findAncestorStateOfType<_MainShellState>() == null) {
    return r.isTv ? CvSpace.tvSafe.bottom : MediaQuery.viewPaddingOf(context).bottom + CvSpace.s6;
  }
  if (r.isTv) {
    return CvSpace.tvSafe.bottom +
        (playing ? CvSizes.miniPlayerHeight + CvSpace.s2 + CvSpace.s4 : 0);
  }
  if (r.isTablet) return CvSpace.s6;
  final safe = MediaQuery.viewPaddingOf(context).bottom;
  return safe + CvSizes.tabBarHeight + (playing ? CvSizes.miniPlayerHeight + 1 : 0) + CvSpace.s6;
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  /// Section affichée (0 Accueil · 1 Films · 2 Séries · 3 YouTube · 4 Profil ·
  /// 5 Musique · 6 Ma liste). Les pages peuvent l'écouter pour mettre en PAUSE leurs
  /// minuteries quand elles ne sont plus à l'écran (carrousel de l'Accueil, apk-coque-08).
  static final ValueNotifier<int> sectionN = ValueNotifier<int>(0);

  @override
  State<MainShell> createState() => _MainShellState();
}

/// « Peut-on quitter ? » de la coque, lu par la route (PopEntry). `probing` permet de
/// demander à la route si QUELQU'UN D'AUTRE bloque le Retour (sans notifier personne).
class _ShellCanPop extends ChangeNotifier implements ValueListenable<bool> {
  bool _armed = false;
  bool probing = false;
  @override
  bool get value => probing || _armed;
  set armed(bool v) {
    if (v == _armed) return;
    _armed = v;
    notifyListeners();
  }
}

class _ShellPopEntry extends PopEntry<Object?> {
  _ShellPopEntry(this.canPopNotifier, this.onBack);
  @override
  final ValueListenable<bool> canPopNotifier;
  final void Function(bool didPop) onBack;
  @override
  void onPopInvokedWithResult(bool didPop, Object? result) => onBack(didPop);
}

// Sections de la coque (pages de l'IndexedStack).
const int _kHome = 0, _kFilms = 1, _kSeries = 2, _kYoutube = 3, _kProfile = 4, _kMusic = 5, _kMyList = 6;

class _MainShellState extends State<MainShell> {
  int _index = _kHome;
  final Set<int> _built = {_kHome};   // sections DÉJÀ ouvertes → IndexedStack paresseux (1 seule montée au boot)

  // ── Bouton RETOUR de la coque (DESIGN_SYSTEM §7.6) ─────────────────────────
  // On remonte d'UN niveau à chaque appui :
  //   1. une section qui gère son propre Retour (Musique : album → accueil musique) ;
  //   2. TV / télécommande : focus dans le contenu → le focus revient sur le rail ;
  //   3. page défilée (tactile) → remonter en haut ;
  //   4. section ≠ Accueil → Accueil ;
  //   5. Accueil : TV = dialogue « Quitter CinéVault ? » (Annuler a le focus) ;
  //      téléphone / tablette = « Appuie encore pour quitter » (2e Retour dans les 2 s).
  final _ShellCanPop _canPop = _ShellCanPop();
  late final _ShellPopEntry _popEntry = _ShellPopEntry(_canPop, _onBack);
  ModalRoute<dynamic>? _route;
  Timer? _exitTimer;
  bool _quitAsked = false;
  // Sections dont la page a son PROPRE PopScope (à étendre si une autre section en ajoute un).
  static const Set<int> _selfBackPages = {_kMusic};

  // Un nœud de focus par entrée du rail : Retour y ramène le focus.
  final Map<String, FocusNode> _railNodes = {};
  FocusNode _rn(String id) => _railNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'rail-$id'));

  // Ancêtre (non focalisable) du contenu : « le focus est-il dans le contenu ? ».
  final FocusNode _contentNode =
      FocusNode(debugLabel: 'shell-content', canRequestFocus: false, skipTraversal: true);
  // Un repère par section (restauration du focus au retour dans la section) + la clé de
  // son sous-arbre (défilement « remonter en haut »).
  final List<FocusNode> _pageNodes = List<FocusNode>.generate(
      7, (i) => FocusNode(debugLabel: 'page-$i', canRequestFocus: false, skipTraversal: true));
  final List<GlobalKey> _pageKeys = List<GlobalKey>.generate(7, (i) => GlobalKey(debugLabel: 'page-$i'));
  final Map<int, FocusNode> _lastFocus = {};

  CvFormat _format = CvFormat.phone;
  bool get _wide => !_format.isPhone;
  bool _miniVisible = CvMiniPlayer.visible;
  final Listenable _miniListenable = CvMiniPlayer.listenable;

  @override
  void initState() {
    super.initState();
    MainShell.sectionN.value = _kHome; // nouvelle coque (reconnexion) : on repart de l'Accueil
    // Branchements du mini-lecteur (la couche design n'importe aucun écran).
    CvMiniPlayer.openMusic = (c) => Navigator.of(c).push(NowPlayingScreen.route());
    // Mini-lecteur radio → plein écran « En écoute » (contrat R3) ; la liste des radios
    // reste à un geste (« Toutes les radios » en haut du plein écran).
    CvMiniPlayer.openRadio = openRadioFullscreen;
    CvMiniPlayer.localCover = (t, size) => LocalCover(
        localId: (t['local_id'] as num?)?.toInt() ?? 0,
        phSize: CvSizes.iconMd,
        seed: '${t['title'] ?? ''}${t['artist'] ?? ''}');
    FocusManager.instance.addListener(_onPrimaryFocus);
    DeviceProfile.changes.addListener(_deviceProfileChanged);
    _miniListenable.addListener(_onMini);
  }

  void _ensureInitialFocus() {
    if (!mounted || !_format.isTv || (_route != null && !_route!.isCurrent)) return;
    final pf = FocusManager.instance.primaryFocus;
    if (pf != null && pf is! FocusScopeNode && pf.context != null) return; // déjà posé
    if (!_focusContent()) _focusNavigation();
  }

  void _deviceProfileChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != _route) {
      _route?.unregisterPopEntry(_popEntry);
      _route = route;
      _route?.registerPopEntry(_popEntry);
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onPrimaryFocus);
    DeviceProfile.changes.removeListener(_deviceProfileChanged);
    _miniListenable.removeListener(_onMini);
    _route?.unregisterPopEntry(_popEntry);
    _exitTimer?.cancel();
    _canPop.dispose();
    for (final n in _railNodes.values) {
      n.dispose();
    }
    for (final n in _pageNodes) {
      n.dispose();
    }
    _contentNode.dispose();
    CvToast.shellInset.value = null;
    super.dispose();
  }

  // ── Mini-lecteur visible ? (le VideoService notifie à chaque image : on ne
  //    reconstruit la coque QUE si la visibilité change) ────────────────────────
  void _onMini() {
    final v = CvMiniPlayer.visible;
    if (v != _miniVisible && mounted) setState(() => _miniVisible = v);
    _syncToastInset();
  }

  /// Hauteur à dégager pour les toasts partis de la coque (barre + mini-lecteur).
  void _syncToastInset() {
    final double? v = switch (_format) {
      CvFormat.phone => CvSizes.tabBarHeight + (_miniVisible ? CvSizes.miniPlayerHeight + 1 : 0),
      CvFormat.tablet => _miniVisible ? CvSizes.miniPlayerHeight + CvSpace.s3 : 0,
      CvFormat.tv => null,
    };
    if (CvToast.shellInset.value != v) CvToast.shellInset.value = v;
  }

  // ── Focus : mémoire par section ───────────────────────────────────────────
  void _onPrimaryFocus() {
    final pf = FocusManager.instance.primaryFocus;
    if (pf == null || pf is FocusScopeNode || pf.context == null) {
      if (_format.isTv && (_route == null || _route!.isCurrent)) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _ensureInitialFocus());
        WidgetsBinding.instance.scheduleFrame();
      }
      return;
    }
    final page = _pageNodes[_index];
    if (pf.ancestors.contains(page)) {
      _lastFocus[_index] = pf;
      if (_format.isTv) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !pf.hasPrimaryFocus || pf.context == null) return;
          // La barre flotte sur le catalogue : le défilement de focus doit la dégager.
          final scroll = Scrollable.maybeOf(pf.context!, axis: Axis.vertical);
          final missing = CvTvNavigation.height + CvSpace.s2 - pf.rect.top;
          if (scroll == null || missing <= 0) return;
          final position = scroll.position;
          final target = (position.pixels - missing).clamp(position.minScrollExtent, position.maxScrollExtent);
          if ((target - position.pixels).abs() > 1) {
            position.animateTo(target, duration: CvMotion.fast, curve: CvMotion.standard);
          }
        });
        WidgetsBinding.instance.scheduleFrame();
      }
    }
  }

  /// Rend le focus au CONTENU de la section : élément mémorisé, sinon le premier élément
  /// visible dans l'ordre de lecture (en sautant la barre du haut s'il y a mieux dessous :
  /// sur l'Accueil, c'est « Lecture » du billboard). Renvoie false si rien n'est focalisable.
  bool _focusContent() {
    final page = _pageNodes[_index];
    final last = _lastFocus[_index];
    if (last != null && last.context != null && last.canRequestFocus && last.ancestors.contains(page)) {
      last.requestFocus();
      return true;
    }
    final size = MediaQuery.sizeOf(context);
    final double topZone = MediaQuery.paddingOf(context).top +
        (_format.isTv ? CvTvNavigation.height : CvSizes.topBarHeight(CvFormat.tablet));
    FocusNode? best;
    Rect? bestR;
    FocusNode? bestAny;
    Rect? bestAnyR;
    bool before(Rect a, Rect? b) =>
        b == null || a.top < b.top - CvSpace.s2 || ((a.top - b.top).abs() <= CvSpace.s2 && a.left < b.left);
    for (final n in page.traversalDescendants) {
      if (n.context == null || !n.canRequestFocus || n is FocusScopeNode) continue;
      final r = n.rect;
      if (r.isEmpty || r.bottom <= 0 || r.top >= size.height || r.right <= 0 || r.left >= size.width) continue;
      if (before(r, bestAnyR)) {
        bestAny = n;
        bestAnyR = r;
      }
      if (r.top >= topZone && before(r, bestR)) {
        best = n;
        bestR = r;
      }
    }
    final target = best ?? bestAny;
    if (target == null) return false;
    target.requestFocus();
    return true;
  }

  int _focusRequest = 0;
  void _focusContentSoon() {
    // La section peut se construire à l'instant (IndexedStack paresseux) : 2 frames.
    final section = _index, request = ++_focusRequest;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || section != _index || request != _focusRequest ||
            (_route != null && !_route!.isCurrent) || _focusInContent()) { return; }
        if (!_focusContent()) _focusNavigation();
      });
      // addPostFrameCallback seul ne produit aucune frame. Sur un onglet déjà
      // sélectionné, OK pouvait attendre le prochain changement de diaporama.
      WidgetsBinding.instance.scheduleFrame();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  bool get _keyboardMode =>
      _format.isTv || FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  bool _focusInContent() {
    final pf = FocusManager.instance.primaryFocus;
    if (pf == null || pf is FocusScopeNode) return false;
    return pf.ancestors.contains(_contentNode);
  }

  /// Une AUTRE entrée de la route (PopScope d'une section) bloque-t-elle le Retour ?
  bool _othersBlockBack() {
    final r = _route;
    if (r == null) return false;
    _canPop.probing = true;
    try {
      return r.popDisposition == RoutePopDisposition.doNotPop;
    } finally {
      _canPop.probing = false;
    }
  }

  // ── Défilement « remonter en haut » (onglet actif touché, Retour) ─────────
  ScrollPosition? _primaryScroll(int i) {
    final ctx = _pageKeys[i].currentContext;
    if (ctx == null) return null;
    ScrollPosition? found;
    void visit(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is ScrollableState) {
        final s = e.state as ScrollableState;
        if (axisDirectionToAxis(s.axisDirection) == Axis.vertical && s.position.hasPixels) {
          found = s.position;
          return;
        }
      }
      e.visitChildElements(visit);
    }
    (ctx as Element).visitChildElements(visit);
    return found;
  }

  /// `then` : appelé une fois en haut (TV : le focus repart sur le CTA du billboard).
  bool _scrollToTop(int i, {VoidCallback? then}) {
    final pos = _primaryScroll(i);
    if (pos == null || pos.pixels <= pos.minScrollExtent + 1) return false;
    if (CvMotion.reduced(context)) {
      pos.jumpTo(pos.minScrollExtent);
      if (then != null) WidgetsBinding.instance.addPostFrameCallback((_) => then());
    } else {
      pos
          .animateTo(pos.minScrollExtent, duration: CvMotion.slow, curve: CvMotion.inOut)
          .whenComplete(() => then?.call());
    }
    return true;
  }

  void _onBack(bool didPop) {
    if (didPop || !mounted) return;
    // Une nouvelle route par-dessus (fiche, lecteur…) gère son propre Retour.
    if (_route != null && !_route!.isCurrent) return;
    // 1. La section visible gère elle-même ce Retour (elle est appelée juste après nous).
    if (_selfBackPages.contains(_index) && _othersBlockBack()) return;
    final kb = _wide && _keyboardMode;
    // 2. TV / télécommande, focus dans le contenu (§7.6, ordre 4 puis 5) : page défilée →
    //    remonter en haut, focus sur le CTA du billboard (ou la 1re carte) ; déjà en haut →
    //    le focus part sur le rail (façon Netflix / Google TV).
    if (kb && _focusInContent()) {
      final section = _index;
      if (_scrollToTop(section, then: () {
        if (!mounted || _index != section || (_route != null && !_route!.isCurrent) || !_focusInContent()) return;
        _lastFocus.remove(section);
        if (!_focusContent()) _focusNavigation();
      })) {
        return;
      }
      _focusNavigation();
      return;
    }
    // 3. Page défilée (tactile) → remonter en haut.
    if (!kb && _scrollToTop(_index)) return;
    // 4. Autre section → Accueil.
    if (_index != _kHome) {
      _select(_kHome);
      if (kb) _focusNavigation();
      return;
    }
    // 5. Accueil.
    if (_format.isTv) {
      _askQuit();
      return;
    }
    _canPop.armed = true;
    _exitTimer?.cancel();
    _exitTimer = Timer(const Duration(seconds: 2), () => _canPop.armed = false);
    CvToast.show(context, tr('Appuie encore sur Retour pour quitter'), icon: Icons.exit_to_app_rounded);
  }

  Future<void> _askQuit() async {
    if (_quitAsked) return;
    _quitAsked = true;
    final ok = await CvConfirm.show(
      context,
      title: tr('Quitter CinéVault ?'),
      // « Quitter » : la clé du dictionnaire sert à « Leave » (jam) ; ici on quitte l'appli.
      confirmLabel: CvLang.isEn ? 'Exit' : tr('Quitter'),
      cancelLabel: tr('Annuler'),
      destructive: false,
      icon: Icons.exit_to_app_rounded,
    );
    _quitAsked = false;
    if (ok) SystemNavigator.pop();
  }

  final _pages = const [
    HomeScreen(),
    CatalogScreen(series: false),
    CatalogScreen(series: true),
    YoutubeScreen(),
    ProfileScreen(),
    MusicScreen(embedded: true),   // section Musique intégrée (onglet / rail, pas une page à part)
    FavoritesScreen(),             // Ma liste (rail tablette / TV)
  ];

  void _select(int i) {
    if (!_sectionAvailable(context.read<AppState>(), i)) i = _kHome;
    // Changer de section « désarme » la sortie (le double appui doit être consécutif).
    _exitTimer?.cancel();
    _canPop.armed = false;
    if (i == _index) return;
    setState(() {
      _index = i;
      _built.add(i);
    });
    MainShell.sectionN.value = i;
  }

  /// Ouvre une page par-dessus la coque. Elle garde le mini-lecteur (APK-SEC-05) : la
  /// musique ou le film minimisé reste visible et pilotable sur Paramètres,
  /// Téléchargements, Demandes… ([_ShellPushedPage]). Au retour, les compteurs admin
  /// sont relus ([adminRefresh] : tout de suite, après Demandes / Boîte à idées).
  void _push(Widget page, {bool adminRefresh = false}) {
    final app = context.read<AppState>();
    final focused = FocusManager.instance.primaryFocus;
    final opener = _railNodes.values.contains(focused) || _focusInContent() ? focused : null;
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => _ShellPushedPage(child: page)))
        .then((_) async {
          if (!mounted) return;
          if (_format.isTv) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || (_route != null && !_route!.isCurrent)) return;
              if (opener != null && opener.context != null && opener.canRequestFocus) {
                opener.requestFocus();
              } else {
                _focusNavigation(preferred: 'more');
              }
            });
            WidgetsBinding.instance.scheduleFrame();
          }
          await app.refreshAdminCounts(force: adminRefresh);
        });
  }

  // ── Destinations ─────────────────────────────────────────────────────────
  // TÉLÉPHONE : Accueil · Films · Séries · Musique · Plus (DESIGN_SYSTEM §5.1).
  static List<(int, CvNavDestination)> get _tabs => <(int, CvNavDestination)>[
    (_kHome, CvNavDestination(icon: Icons.home_outlined, activeIcon: Icons.home_rounded, label: tr('Accueil'))),
    (_kFilms, CvNavDestination(icon: Icons.movie_outlined, activeIcon: Icons.movie_rounded, label: tr('Films'))),
    (_kSeries, CvNavDestination(icon: Icons.live_tv_outlined, activeIcon: Icons.live_tv_rounded, label: tr('Séries'))),
    (_kMusic, CvNavDestination(icon: Icons.library_music_outlined, activeIcon: Icons.library_music_rounded, label: tr('Musique'))),
    (-1, CvNavDestination(icon: Icons.more_horiz_rounded, label: tr('Plus'))),
  ];

  /// « Plus » porte le badge des demandes et idées à traiter (admin seulement).
  int _moreBadge = 0;
  static CvNavDestination _moreDest(int badge) =>
      CvNavDestination(icon: Icons.more_horiz_rounded, label: tr('Plus'), badge: badge);

  static const _sectionLibraries = {
    _kFilms: 'movies', _kSeries: 'series', _kMusic: 'music', _kYoutube: 'youtube',
  };

  bool _sectionAvailable(AppState app, int section) {
    final library = _sectionLibraries[section];
    return library == null || app.hasLibrary(library);
  }

  CvNavDestination _sectionDestination(AppState app, int section, CvNavDestination dest) {
    final library = _sectionLibraries[section];
    if (library == null) {
      return CvNavDestination(icon: dest.icon, activeIcon: dest.activeIcon, label: tr(dest.label), badge: dest.badge);
    }
    return CvNavDestination(icon: dest.icon, activeIcon: dest.activeIcon,
      label: app.libraryLabel(library, tr(dest.label)));
  }

  /// Le serveur définit les catégories présentes et leurs noms.
  List<(int, CvNavDestination)> _visibleTabs(AppState app) => [
        for (final t in _tabs)
          if (_sectionAvailable(app, t.$1)) (t.$1, _sectionDestination(app, t.$1, t.$2)),
      ];

  int _activeTabOf(List<(int, CvNavDestination)> tabs) {
    final i = tabs.indexWhere((t) => t.$1 == _index);
    return i >= 0 ? i : tabs.length - 1; // YouTube, Profil, Ma liste → « Plus »
  }

  void _onTab(int i) {
    final tabs = _visibleTabs(context.read<AppState>());
    if (i < 0 || i >= tabs.length) return;
    final section = tabs[i].$1;
    if (section < 0) {
      _openMore();
      return;
    }
    // Toucher l'onglet ACTIF remonte en haut de la page (§5.2).
    if (section == _index) {
      _exitTimer?.cancel();
      _canPop.armed = false;
      _scrollToTop(section);
      return;
    }
    _select(section);
  }

  /// Entrée de rail active pour la section courante.
  String _activeRailId() => switch (_index) {
        _kYoutube => 'more',
        _ => 'sec$_index',
      };

  void _focusNavigation({String? preferred}) {
    for (final id in {preferred, _activeRailId(), 'sec$_kHome'}) {
      final node = _railNodes[id];
      if (node != null && node.context != null && node.canRequestFocus) {
        node.requestFocus();
        return;
      }
    }
  }

  void _railSection(int s) {
    // Comme l'onglet actif du téléphone (§5.2) : toucher la section COURANTE au
    // doigt remonte en haut de la page (au clavier / D-pad, OK rend le focus au contenu).
    if (s == _index && !_keyboardMode) {
      _scrollToTop(s);
      return;
    }
    _select(s);
    // OK sur le rail change de vue et REND LE FOCUS au contenu (§5.6).
    if (_keyboardMode) _focusContentSoon();
  }

  List<CvRailEntry> _railEntries({required bool tv}) {
    final active = _activeRailId();
    final app = context.read<AppState>();
    CvRailEntry sec(int s, CvNavDestination d) => CvRailEntry(
        id: 'sec$s', destination: d, selected: active == 'sec$s', focusNode: _rn('sec$s'),
        onSelect: () => _railSection(s));
    CvRailEntry act(String id, CvNavDestination d, VoidCallback onSelect) => CvRailEntry(
        id: id, destination: d, selected: active == id, focusNode: _rn(id), onSelect: onSelect);
    return [
      if (tv)
        CvRailEntry(
          id: 'sec$_kProfile',
          destination: CvNavDestination(icon: Icons.person_outline_rounded, label: tr('Profil')),
          selected: active == 'sec$_kProfile',
          focusNode: _rn('sec$_kProfile'),
          leading: const _Avatar(size: CvSizes.iconLg + CvSpace.s1),
          onSelect: () => _railSection(_kProfile),
        ),
      act('search', CvNavDestination(icon: Icons.search_rounded, label: tr('Recherche')),
          () => _push(const SearchScreen())),
      for (final tab in _visibleTabs(app))
        if (tab.$1 >= 0) sec(tab.$1, tab.$2),
      sec(_kMyList, CvNavDestination(
          icon: Icons.favorite_border_rounded, activeIcon: Icons.favorite_rounded, label: tr('Ma liste'))),
      act('more', _moreDest(_moreBadge), _openMore),
    ];
  }

  List<CvRailEntry> _railFooter({required bool tv}) {
    final active = _activeRailId();
    return [
      if (!tv)
        CvRailEntry(
          id: 'sec$_kProfile',
          destination: CvNavDestination(icon: Icons.person_outline_rounded, label: tr('Profil')),
          selected: active == 'sec$_kProfile',
          focusNode: _rn('sec$_kProfile'),
          leading: const _Avatar(size: CvSizes.avatarSm),
          onSelect: () => _railSection(_kProfile),
        ),
      CvRailEntry(
        id: 'settings',
        destination: CvNavDestination(icon: Icons.settings_outlined, activeIcon: Icons.settings_rounded, label: tr('Paramètres')),
        focusNode: _rn('settings'),
        onSelect: () => _push(const SettingsScreen()),
      ),
    ];
  }

  // ── Feuille « Plus » (§5.3) ───────────────────────────────────────────────
  void _openMore() {
    final wide = _wide;
    final tv = _format.isTv;
    // Droit admin décidé par le SERVEUR (`is_admin` de /api/auth/me), jamais par le nom.
    final app = context.read<AppState>();
    final admin = app.isAdmin;
    unawaited(app.refreshAdminCounts());
    CvMoreSheet.show(
      context,
      header: wide
          ? null
          : (close) => _SearchPill(onTap: () {
                close();
                _push(const SearchScreen());
              }),
      groups: [
        CvMoreGroup(tr('Regarder'), [
          if (!wide)
            CvMoreItem(icon: Icons.favorite_border_rounded, label: tr('Ma liste'), onTap: () => _push(const FavoritesScreen())),
          CvMoreItem(icon: Icons.video_library_outlined, label: tr('Mes listes cinéma'), onTap: () => _push(const VideoListsScreen())),
          CvMoreItem(icon: Icons.groups_outlined, label: tr('Salons vidéo'), onTap: () => _push(const VideoRoomsScreen())),
          CvMoreItem(icon: Icons.collections_bookmark_outlined, label: tr('Sagas et univers'), onTap: () => _push(const SagasScreen())),
          CvMoreItem(icon: Icons.tv_rounded, label: tr('Canal TV'), onTap: () => _push(const CanalTvScreen())),
          CvMoreItem(icon: Icons.sensors_rounded, label: tr('TV en direct'), onTap: () => _push(const LiveTvScreen())),
          CvMoreItem(icon: Icons.event_note_outlined, label: tr('Guide TV'), onTap: () => _push(const TvGuideScreen())),
          if (app.hasLibrary('clips'))
            CvMoreItem(icon: Icons.music_video_outlined, label: app.libraryLabel('clips', 'Clips'),
              onTap: () { if (app.hasLibrary('clips')) _push(const MusicScreen(initialTab: 3)); }),
          if (app.hasLibrary('youtube'))
            CvMoreItem(
              icon: Icons.smart_display_outlined,
              label: app.libraryLabel('youtube', 'YouTube'),
              selected: _index == _kYoutube,
              onTap: () {
                if (!app.hasLibrary('youtube')) return;
                if (wide) { _railSection(_kYoutube); } else { _push(const YoutubeScreen()); }
              },
            ),
          CvMoreItem(icon: Icons.radio_outlined, label: tr('Radio'), onTap: () => openRadioScreen(context)),
          CvMoreItem(icon: Icons.download_outlined, label: tr('Téléchargements'), onTap: () => _push(const DownloadsScreen())),
        ]),
        CvMoreGroup(tr('Communauté'), [
          CvMoreItem(
              icon: Icons.add_box_outlined,
              label: tr('Demander un film'),
              count: admin ? app.pendingRequests : 0,
              onTap: () => _push(const RequestsScreen(), adminRefresh: true)),
          CvMoreItem(
              icon: Icons.lightbulb_outline_rounded,
              label: tr('Boîte à idées'),
              count: admin ? app.pendingIdeas : 0,
              onTap: () => _push(const SuggestionsScreen(), adminRefresh: true)),
          CvMoreItem(icon: Icons.groups_outlined, label: tr('Communauté'), onTap: () => _push(const CommunityScreen())),
        ]),
        // Bibliothèque PRIVÉE : seulement les comptes à qui l'admin l'a donnée (jamais dans l'accueil / la recherche).
        if (app.hasLibrary('other'))
          CvMoreGroup(tr('Autre'), [
            CvMoreItem(icon: Icons.lock_outline_rounded, label: app.libraryLabel('other', tr('Bibliothèque privée')),
              onTap: () { if (app.hasLibrary('other')) _push(const OtherScreen()); }),
          ]),
        CvMoreGroup(tr('Compte'), [
          if (!wide)
            CvMoreItem(
              icon: Icons.person_outline_rounded,
              label: tr('Profil'),
              selected: _index == _kProfile,
              onTap: () => _select(_kProfile),
            ),
          if (!wide || tv)
            CvMoreItem(icon: Icons.settings_outlined, label: tr('Paramètres'), onTap: () => _push(const SettingsScreen())),
        ]),
        if (admin)
          CvMoreGroup(tr('Administration'), [
            CvMoreItem(icon: Icons.health_and_safety_outlined, label: tr('Santé de la bibliothèque'),
                onTap: () => _push(const LibraryHealthScreen())),
            CvMoreItem(icon: Icons.memory_rounded, label: tr('Salle des machines'), onTap: () => _push(const MachineRoomScreen())),
            CvMoreItem(icon: Icons.manage_accounts_outlined, label: tr('Comptes et accès'), onTap: () => _push(const LibraryAccessScreen())),
            CvMoreItem(icon: Icons.receipt_long_outlined, label: tr('Journaux'), onTap: () => _push(const LogsScreen())),
          ]),
      ],
    );
  }

  Widget _page(int i, AppState app) {
    if (!_built.contains(i) || !_sectionAvailable(app, i)) return const SizedBox.shrink();
    // TickerMode : les animations d'une section cachée s'arrêtent (IndexedStack les garde
    // sinon actives) ; KeyedSubtree = accès au défilement ; Focus = mémoire de focus.
    return ExcludeFocus(excluding: i != _index, child: TickerMode(
      enabled: i == _index,
      child: Focus(
        focusNode: _pageNodes[i],
        canRequestFocus: false,
        skipTraversal: true,
        child: KeyedSubtree(key: _pageKeys[i], child: _pages[i]),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    // TV = détection SYSTÈME (DeviceProfile, via Responsive) : une box 1080p (960 dp)
    // a bien le rail, et non plus la barre du bas d'un « téléphone étiré ».
    final r = Responsive.of(context);
    final format = r.isTv ? CvFormat.tv : (r.isTablet ? CvFormat.tablet : CvFormat.phone);
    // Badge de « Plus » (admin) : la coque ne se reconstruit que si le NOMBRE change.
    final moreBadge = _moreBadge = context.select<AppState, int>((a) => a.adminBadge);
    // La coque se reconstruit quand les bibliothèques permises au compte changent (onglets masqués / rétablis).
    context.select<AppState, String>((a) => a.libraryNavigationKey);
    final app = context.read<AppState>();
    final vTabs = _visibleTabs(app);
    final currentAvailable = _sectionAvailable(app, _index);
    if (!currentAvailable) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_sectionAvailable(app, _index)) _select(_kHome);
      });
    }
    if (format != _format) {
      _format = format;
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncToastInset());
      if (format.isTv) WidgetsBinding.instance.addPostFrameCallback((_) => _ensureInitialFocus());
    } else if (CvToast.shellInset.value == null && !format.isTv) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncToastInset());
    }
    // IndexedStack : chaque section GARDE son état (plus de re-fetch réseau, re-tri de la
    // bibliothèque, re-décodage d'images ni re-animation à chaque changement de section →
    // navigation INSTANTANÉE). Construction PARESSEUSE : une section non encore ouverte
    // reste un SizedBox → une seule page montée au démarrage.
    final body = IndexedStack(
      index: currentAvailable ? _index : _kHome,
      sizing: StackFit.expand,
      children: [for (var i = 0; i < _pages.length; i++) _page(i, app)],
    );

    if (format.isTv) return _buildTv(context, body);
    if (format.isTablet) return _buildTablet(context, body);

    return Scaffold(
      // extendBody:true → le contenu défile DERRIÈRE la barre d'onglets en verre.
      extendBody: true,
      body: Focus(focusNode: _contentNode, child: body),
      // TÉLÉPHONE : barre d'onglets bord à bord ; le mini-lecteur (musique OU film
      // minimisé) est logé DANS son verre, juste au-dessus des onglets.
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CastBar(bottomGap: CvSpace.s2), // barre de diffusion GLOBALE (visible si on caste)
          CvTabBar(
            index: _activeTabOf(vTabs),
            destinations: [for (final t in vTabs) t.$1 < 0 ? _moreDest(moreBadge) : t.$2],
            onSelect: _onTab,
            header: _miniVisible ? const CvMiniPlayer(style: CvMiniPlayerStyle.embedded) : null,
          ),
        ],
      ),
    );
  }

  // TABLETTE : rail 80 opaque à gauche ; contenu, diffusion et mini-lecteur (carte opaque)
  // en colonne à droite (rien ne passe dessous → aucun flou).
  Widget _buildTablet(BuildContext context, Widget body) {
    final gutter = CvSpace.gutter(CvFormat.tablet);
    return Scaffold(
      body: Row(children: [
        CvRail(
          mode: CvRailMode.tablet,
          entries: _railEntries(tv: false),
          footer: _railFooter(tv: false),
          onExitRight: () {
            if (!_focusContent()) FocusManager.instance.primaryFocus?.focusInDirection(TraversalDirection.right);
          },
        ),
        Expanded(
          child: Focus(
            focusNode: _contentNode,
            child: FocusTraversalGroup(
              child: Column(children: [
                // Barre de navigation Android VISIBLE (edge-to-edge) : le contenu et le
                // mini-lecteur s'arrêtent AU-DESSUS (bande ci-dessous).
                Expanded(child: MediaQuery.removePadding(context: context, removeBottom: true, child: body)),
                const CastBar(bottomGap: CvSpace.s2),
                CvMiniPlayer(
                  style: CvMiniPlayerStyle.card,
                  padding: EdgeInsets.fromLTRB(gutter, 0, gutter, CvSpace.s3),
                ),
                SizedBox(height: MediaQuery.paddingOf(context).bottom),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  // TV : raccourcis permanents en haut, contenu plein écran en largeur.
  // Retour réutilise les mêmes nœuds de navigation et restaure le focus de la section.
  Widget _buildTv(BuildContext context, Widget body) {
    final cinematic = _index == _kHome || _index == _kFilms || _index == _kSeries;
    return Scaffold(
      body: Stack(children: [
        Positioned.fill(
          child: Padding(
            padding: EdgeInsets.only(top: cinematic ? 0 : CvTvNavigation.height),
            child: Focus(
              focusNode: _contentNode,
              onKeyEvent: (_, event) {
                if (event is KeyUpEvent || event.logicalKey != LogicalKeyboardKey.arrowUp) {
                  return KeyEventResult.ignored;
                }
                final focused = FocusManager.instance.primaryFocus;
                if (focused == null) return KeyEventResult.ignored;
                final above = _pageNodes[_index].traversalDescendants.any((n) => n != focused &&
                  n.context != null && n.canRequestFocus && !n.skipTraversal &&
                  !n.rect.isEmpty && n.rect.center.dy < focused.rect.top - 2);
                if (above) return KeyEventResult.ignored;
                // La géométrie ne doit pas renvoyer vers une autre rangée en butée haute.
                _focusNavigation();
                return KeyEventResult.handled;
              },
              child: FocusTraversalGroup(
                child: Column(children: [
                  Expanded(
                    child: Stack(children: [
                      Positioned.fill(child: MediaQuery.removePadding(context: context, removeBottom: true, child: body)),
                      Positioned(
                        right: CvSpace.tvSafe.right,
                        bottom: CvSpace.tvSafe.bottom,
                        width: CvSheet.sideWidth,
                        child: const CvMiniPlayer(style: CvMiniPlayerStyle.tv),
                      ),
                    ]),
                  ),
                  const CastBar(bottomGap: CvSpace.s3),
                ]),
              ),
            ),
          ),
        ),
        Positioned(top: 0, left: 0, right: 0,
          child: CvTvNavigation(entries: _railEntries(tv: true), onEnterContent: _focusContentSoon)),
      ]),
    );
  }
}

/// Ouvre l'écran RADIO par-dessus la coque (Plus › Radio, rail TV, « Tes radios » de
/// l'accueil, « Toutes les radios » du plein écran). Déjà ouvert : on y revient au lieu d'en
/// empiler un deuxième. Téléphone / tablette : avec le mini-lecteur en bas ; TV : sans
/// la pilule (elle masquerait la grille et répéterait le panneau « En ce moment »).
void openRadioScreen(BuildContext context) {
  final NavigatorState nav = Navigator.of(context, rootNavigator: true);
  if (RadioScreen.openCount > 0) {
    nav.popUntil((Route<dynamic> r) => r.settings.name == RadioScreen.routeName || r.isFirst);
    return;
  }
  final bool tv = CvTokens.of(context).isTv;
  nav.push(MaterialPageRoute<void>(
    settings: const RouteSettings(name: RadioScreen.routeName),
    builder: (_) => tv ? const RadioScreen() : const _ShellPushedPage(child: RadioScreen()),
  ));
}

/// Marqueur « page poussée depuis la coque » : [shellBottomInset] ne réserve plus la
/// barre d'onglets (absente) mais seulement la zone sûre / le mini-lecteur.
class _ShellPushedScope extends InheritedWidget {
  const _ShellPushedScope({required super.child});
  @override
  bool updateShouldNotify(_ShellPushedScope oldWidget) => false;
}

/// Page poussée depuis la coque avec le MINI-LECTEUR (APK-SEC-05) : avant, il n'était
/// monté que dans MainShell et disparaissait sous Paramètres, Téléchargements… La route
/// reste une MaterialPageRoute ordinaire (Retour, PopScope de la page : inchangés).
///  • téléphone : bande OPAQUE `surface1` collée en bas (rien ne défile dessous → aucun
///    flou), la page s'arrête au-dessus ; masquée clavier ouvert ;
///  • tablette : carte opaque ancrée en bas du contenu (comme dans la coque) ;
///  • TV : pilule focalisable en bas à droite, posée sur la page.
/// La structure de l'arbre ne change jamais selon la visibilité (l'état de la page est
/// gardé) : seul le padding bas transmis à la page varie.
class _ShellPushedPage extends StatefulWidget {
  const _ShellPushedPage({required this.child});
  final Widget child;

  @override
  State<_ShellPushedPage> createState() => _ShellPushedPageState();
}

class _ShellPushedPageState extends State<_ShellPushedPage> {
  final Listenable _mini = CvMiniPlayer.listenable;
  bool _visible = CvMiniPlayer.visible;

  @override
  void initState() {
    super.initState();
    _mini.addListener(_onMini);
  }

  @override
  void dispose() {
    _mini.removeListener(_onMini);
    super.dispose();
  }

  // Le VideoService notifie à chaque image : on ne reconstruit que si la VISIBILITÉ change.
  void _onMini() {
    final v = CvMiniPlayer.visible;
    if (v != _visible && mounted) setState(() => _visible = v);
  }

  @override
  Widget build(BuildContext context) {
    final r = Responsive.of(context);
    final page = _ShellPushedScope(child: widget.child);
    if (r.isTv) {
      return Stack(children: [
        Positioned.fill(child: page),
        Positioned(
          right: CvSpace.tvSafe.right,
          bottom: CvSpace.tvSafe.bottom,
          width: CvSheet.sideWidth,
          child: const CvMiniPlayer(style: CvMiniPlayerStyle.tv),
        ),
      ]);
    }
    final mq = MediaQuery.of(context);
    final show = _visible && mq.viewInsets.bottom <= 0;   // clavier ouvert : la page d'abord
    final Widget mini;
    if (!show) {
      mini = const SizedBox.shrink();
    } else if (r.isTablet) {
      final gutter = CvSpace.gutter(CvFormat.tablet);
      mini = ColoredBox(
        color: CvColors.bg,
        child: Padding(
          padding: EdgeInsets.fromLTRB(gutter, CvSpace.s2, gutter, CvSpace.s3 + mq.viewPadding.bottom),
          child: const CvMiniPlayer(style: CvMiniPlayerStyle.card),
        ),
      );
    } else {
      mini = DecoratedBox(
        decoration: const BoxDecoration(
          color: CvColors.surface1,
          border: Border(top: BorderSide(color: CvColors.stroke1)),
        ),
        child: Padding(
          padding: EdgeInsets.only(bottom: mq.viewPadding.bottom),
          child: const CvMiniPlayer(style: CvMiniPlayerStyle.embedded),
        ),
      );
    }
    return Column(children: [
      Expanded(child: MediaQuery.removePadding(context: context, removeBottom: show, child: page)),
      mini,
    ]);
  }
}

/// Faux champ « Rechercher » en tête de la feuille Plus (téléphone) : ouvre la recherche.
class _SearchPill extends StatelessWidget {
  const _SearchPill({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return CvFocusable(
      onTap: onTap,
      autofocus: true,
      radius: CvRadius.pill,
      focusScale: 1.0,
      halo: false,
      semanticLabel: tr('Rechercher un film, une série, un artiste'),
      child: Container(
        height: CvSizes.searchHeight(f),
        padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4),
        decoration: BoxDecoration(
          color: CvColors.surface2,
          borderRadius: CvRadius.brPill,
          border: Border.all(color: CvColors.stroke2),
        ),
        child: Row(children: [
          const Icon(Icons.search_rounded, size: CvSizes.iconMd, color: CvColors.text2),
          const SizedBox(width: CvSpace.s3),
          Expanded(
            child: Text(tr('Rechercher un film, une série, un artiste'),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.body(f).copyWith(color: CvColors.text2)),
          ),
        ]),
      ),
    );
  }
}

/// Avatar du compte (rail) : photo, sinon initiale sur la couleur du compte.
class _Avatar extends StatelessWidget {
  const _Avatar({required this.size});
  final double size;

  @override
  Widget build(BuildContext context) {
    final url = context.select<AppState, String>((a) => a.avatarFullUrl);
    final name = context.select<AppState, String>((a) => a.user?.displayName ?? '');
    final hex = context.select<AppState, String>((a) => a.user?.avatarColor ?? '');
    final h = hex.replaceAll('#', '');
    final parsed = int.tryParse(h.length == 6 ? 'FF$h' : h, radix: 16);
    final color = parsed != null ? Color(parsed) : CvColors.accent;
    final initial = name.trim().isNotEmpty ? name.trim()[0].toUpperCase() : '?';
    final fallback = ColoredBox(
      color: color,
      child: Center(
        child: Text(initial,
            style: CvType.label(CvTokens.of(context).format).copyWith(color: CvColors.ctaInk)),
      ),
    );
    return Container(
      width: size,
      height: size,
      decoration: const BoxDecoration(shape: BoxShape.circle),
      foregroundDecoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: CvColors.stroke2)),
      clipBehavior: Clip.antiAlias,
      child: url.isEmpty
          ? fallback
          : CachedNetworkImage(
              imageUrl: url,
              fit: BoxFit.cover,
              memCacheWidth: decodeCap(context, size, maxCap: 160),
              errorWidget: (_, __, ___) => fallback,
            ),
    );
  }
}
