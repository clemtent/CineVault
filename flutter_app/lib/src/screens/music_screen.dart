import 'dart:async' show Timer;
import 'dart:io' show File;
import 'dart:ui' show ImageFilter;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:palette_generator/palette_generator.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../design/cv_nav.dart' show CvTopBar;
import '../design/cv_track_transition.dart';
import '../downloads.dart';
import '../i18n.dart';
import '../local_music.dart';
import '../jam.dart';
import '../music_controller.dart';
import '../music_lyrics_view.dart';
import '../music_album_view.dart';
import '../music_physical_art.dart';
import '../responsive.dart';
import '../theme.dart';
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'clip_suggestions.dart';
import 'jam_sheet.dart';
import 'main_shell.dart' show shellBottomInset;
import 'player_screen.dart';
import 'playlist_player_screen.dart';
import 'playlist_import_sheet.dart';
import 'screensaver.dart';


// ═══════════════════════════════════════════════════════════════════════════════
//  OUTILS PARTAGÉS (design system v3) — feuilles de menu, saisie
// ═══════════════════════════════════════════════════════════════════════════════

/// Feuille de menu v3 (CvSheet) : en-tête facultatif (vignette + titre + sous-titre)
/// puis lignes CvSettingTile. `rows` reçoit le contexte de la feuille (pour la fermer).
Future<void> _cvMenuSheet(BuildContext context,
    {String? title, String? subtitle, Widget? leading, required List<Widget> Function(BuildContext ctx) rows}) {
  return CvSheet.show<void>(
    context,
    builder: (ctx) {
      final f = CvTokens.of(ctx).format;
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (title != null)
          Padding(
            padding: const EdgeInsets.only(bottom: CvSpace.s3),
            child: Row(children: [
              if (leading != null) ...[
                ClipRRect(borderRadius: CvRadius.brSm, child: SizedBox(width: 48, height: 48, child: leading)),
                const SizedBox(width: CvSpace.s3),
              ],
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
                  if (subtitle != null && subtitle.isNotEmpty)
                    Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: CvType.caption(f).copyWith(color: CvColors.text2)),
                ]),
              ),
            ]),
          ),
        ...rows(ctx),
      ]);
    },
  );
}

/// Ligne d'un menu de feuille (icône monochrome, libellé, destructif en rouge).
Widget _cvMenuRow(IconData icon, String label, VoidCallback onTap, {bool danger = false}) =>
    CvSettingTile(icon: icon, title: label, destructive: danger, chevron: false, onTap: onTap);

/// Action « Annuler » d'un toast (défaire) : « Undo » en anglais (« Cancel » ailleurs).
String get _undoLabel => CvLang.isEn ? 'Undo' : 'Annuler';

/// Saisie d'un texte court dans une feuille (nom de playlist, demande, lien…).
/// Renvoie le texte saisi (non vide, rogné) ou null si annulé.
Future<String?> _cvAskText(BuildContext context,
    {required String title, String? message, String hint = '', String confirm = 'OK', String initial = ''}) async {
  final ctl = TextEditingController(text: initial);
  final res = await CvSheet.show<String>(
    context,
    title: title,
    builder: (ctx) {
      final f = CvTokens.of(ctx).format;
      return CvKeyboardInset(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          if (message != null) ...[
            Text(message, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
            const SizedBox(height: CvSpace.s3),
          ],
          TextField(
            controller: ctl,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (v) => Navigator.of(ctx).pop(v),
            decoration: InputDecoration(hintText: hint),
          ),
          const SizedBox(height: CvSpace.s5),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            CvButton.ghost(label: tr('Annuler'), onPressed: () => Navigator.of(ctx).pop()),
            const SizedBox(width: CvSpace.s2),
            CvButton.accent(label: confirm, onPressed: () => Navigator.of(ctx).pop(ctl.text)),
          ]),
        ]),
      );
    },
  );
  ctl.dispose();
  final t = res?.trim() ?? '';
  return t.isEmpty ? null : t;
}

/// Bibliothèque MUSIQUE (façon Spotify) — Albums / Artistes / recherche + mini-lecteur
/// persistant et page de lecture avec paroles synchronisées. Source : D:\Musique.
class MusicScreen extends StatefulWidget {
  // embedded = true : intégrée comme une SECTION du shell (rail à gauche), pas de flèche
  // retour (comme Films/Séries). false : ouverte en route à part (Profil sur téléphone).
  final bool embedded;
  final int initialTab;   // 0 accueil · 1 albums · 2 artistes · 3 clips · 4 playlists · 5 titres
  const MusicScreen({super.key, this.embedded = false, this.initialTab = 0});
  @override
  State<MusicScreen> createState() => _MusicScreenState();
}

class _MusicScreenState extends State<MusicScreen> with WidgetsBindingObserver {
  late final Api _api;
  final MusicController _mc = MusicController.instance;
  final _browseCache = <int, List<dynamic>>{};
  final _browseLoaded = <int, DateTime>{};
  final _albumTracksCache = <String, List<dynamic>>{};
  final _albumTracksLoaded = <String, DateTime>{};
  int _detailSeq = 0;
  bool _albumLoading = false;
  final JamController _jam = JamController.instance;   // écoute à plusieurs
  int _tab = 0; // 0 accueil · 1 albums · 2 artistes · 3 clips · 4 playlists
  bool _loading = true;
  int _tabSeq = 0;   // jeton de _loadTab / _loadPlaylists (seule la dernière réponse compte)
  Map<String, dynamic> _status = {};
  Map<String, dynamic> _home = {};
  List<dynamic> _albums = [], _artists = [];
  // Vue détail (album ouvert / artiste ouvert / recherche)
  String _mode = 'browse'; // browse | album | artist | search
  String _title = '';
  List<dynamic> _tracks = [];
  Map<String, dynamic>? _album;
  Map<String, dynamic> _search = {};
  Map<String, dynamic> _artistProfile = {};   // photo/bannière/bio/abonnés/genre
  List<dynamic> _artistTop = [], _artistSim = [];   // populaires + artistes similaires (page artiste)
  bool _bioExpanded = false;
  String _q = '';
  // Palmarès (charts Deezer) : liste accueil + détail (playlist de ~50 titres)
  List<dynamic> _charts = [];
  Map<String, dynamic> _chartData = {};        // {name, subtitle, entries} du palmarès ouvert
  // Clips vidéo (onglet 2)
  bool _isAdmin = false;
  List<dynamic> _vArtists = [], _videos = [];
  String _vmode = 'artists'; // artists | videos
  String _vArtist = '';
  int _vsub = 0; // 0 clips · 1 playlists · 2 demandes · 3 à télécharger (C-S1)
  // CLIPS À TÉLÉCHARGER (contrat C-S1) : rangée « À télécharger pour toi », segment
  // « À télécharger », suivi en direct des téléchargements (seulement onglet visible).
  late final ClipSuggestController _sug;
  bool? _sugSupported;   // route présente (le segment n'apparaît qu'à ce moment-là)
  bool? _onScreen;       // section de la coque visible, aucune route par-dessus (TickerMode)
  bool _appActive = true;
  // Playlists (onglet 4 musique, ou sous-onglet clips)
  List<dynamic> _playlists = [];
  Set<String> _likedIds = {};   // ids des titres mis au ♥ → menu appui-long (ajouter/retirer)
  Map<String, dynamic> _reqData = {};
  // Détail playlist INTÉGRÉ (mode 'playlist') → le mini-lecteur + la nav restent visibles
  // (avant : route poussée plein écran qui les masquait = « le lecteur disparaît »).
  int? _plId;
  String _plKind = 'music', _plName = '';
  Map<String, dynamic> _plData = {};
  Color _plTintColor = CvColors.surface2;
  // Recherche : anti-rafale (debounce) + garde anti-réponse périmée.
  Timer? _searchDeb;
  int _searchSeq = 0;
  // Catalogue « Titres » (onglet 5) : recherche surlignée + tri + filtres + vues
  String _catSort = 'title', _catOrder = 'asc', _catGenre = '', _catLetter = '', _catView = 'list', _catQ = '';
  bool _catLrc = false, _catLoading = false, _catDone = false;
  List<dynamic> _catTracks = [];
  int _catTotal = 0, _catOffset = 0;
  Map<String, dynamic> _catFacets = {};
  final ScrollController _catScroll = ScrollController();

  final _searchFocus = FocusNode();
  final _searchCtrl = TextEditingController();
  bool _searchOpen = false;   // recherche masquée par défaut (icône loupe façon Films/Séries)

  // « Sur cet appareil » (onglet 6) : sous-onglet 0 Titres · 1 Albums · 2 Artistes ; et un
  // album/artiste local ouvert (détail) — _devSel = LocalAlbum | LocalArtist.
  int _deviceSub = 0;
  Object? _devSel;
  String _devQ = '';   // recherche dans la musique locale
  final _devSearchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    _api = app.api!;
    _mc.attach(_api);
    // JAM (écouter à plusieurs) : on rebranche une session éventuellement en cours —
    // rouvrir l'app ne doit pas sortir du Jam.
    _jam.attach(_api);
    if (app.hasLibrary('music')) {
      _jam.boot().then((_) { if (mounted) setState(() {}); });
    }
    _jam.addListener(_onJam);
    _tab = _allowedTab(app, widget.initialTab);
    _sug = ClipSuggestController(_api)
      ..onMessage = (m, kind, {action, onAction}) {
        _toast(m, kind: kind, action: action, onAction: onAction);
      }
      ..onPlay = _playClip
      ..onClipAdded = _onClipAdded;
    _sug.addListener(_onSugChange);
    WidgetsBinding.instance.addObserver(this);
    // TV : BAS depuis le champ de recherche → descend vers les résultats (pas de piège).
    _searchFocus.onKeyEvent = (node, event) {
      if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.arrowDown) {
        FocusScope.of(context).focusInDirection(TraversalDirection.down);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };
    // (la bordure accent au focus est pilotée par un AnimatedBuilder LOCAL dans _searchField →
    //  plus de setState() global de tout l'écran musique à chaque focus/défocus)
    _catScroll.addListener(() {
      if (_tab == 5 && !_catLoading && !_catDone &&
          _catScroll.position.pixels > _catScroll.position.maxScrollExtent - 600) {
        _catFetch();
      }
    });
    _boot();
    if (app.hasLibrary('music')) _refreshLiked();
  }

  // Recharge l'ensemble des titres likés (♥) → le menu appui-long propose ajouter OU retirer.
  Future<void> _refreshLiked() async {
    final s = await _api.musicLikedIds();
    if (mounted) setState(() => _likedIds = s);
  }

  @override
  void dispose() {
    _jam.removeListener(_onJam);
    WidgetsBinding.instance.removeObserver(this);
    _sug.removeListener(_onSugChange);
    _sug.dispose();
    _searchDeb?.cancel(); _catScroll.dispose(); _searchFocus.dispose(); _searchCtrl.dispose(); _devSearchCtrl.dispose();
    super.dispose();
  }

  void _onJam() { if (mounted) setState(() {}); }

  // ── Clips à télécharger (C-S1) : visibilité, fonction présente, clip arrivé ──────────
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Section cachée de la coque, lecteur ouvert par-dessus… → plus de sondage.
    final on = TickerMode.of(context);
    if (on == _onScreen) return;
    _onScreen = on;
    _syncSug();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;   // volet système, dialogue : rien ne change
    final active = state == AppLifecycleState.resumed;
    if (active == _appActive) return;
    _appActive = active;
    _syncSug();
  }

  /// Sondage des téléchargements et relectures : seulement onglet Clips à l'écran.
  void _syncSug() => _sug.setVisible(_onScreen == true && _appActive && _tab == 3);

  /// Le serveur a (ou n'a pas) la fonction : le segment « À télécharger » apparaît ou
  /// disparaît (serveur pas encore relancé = aucune erreur visible).
  void _onSugChange() {
    final s = _sug.supported;
    if (s == _sugSupported || !mounted) return;
    _sugSupported = s;
    final leave = s == false && _vsub == 3;
    setState(() { if (leave) _vsub = 0; });
    if (leave) _loadTab();
  }

  /// Un clip vient d'arriver (téléchargement terminé) : la liste des clips est relue sans
  /// squelette (artistes, ou clips de l'artiste ouvert).
  Future<void> _onClipAdded(Map<String, dynamic>? video) async {
    if (!mounted || _tab != 3 || _vsub != 0) return;
    if (_vmode == 'artists') {
      final va = await _api.mvArtists();
      if (mounted && va.isNotEmpty && _vmode == 'artists') setState(() => _vArtists = va);
    } else if (_vArtist.isNotEmpty) {
      final name = _vArtist;
      final v = await _api.mvVideos(artist: name);
      if (mounted && _vmode == 'videos' && _vArtist == name && v.isNotEmpty) setState(() => _videos = v);
    }
  }

  Future<void> _boot() async {
    final app = context.read<AppState>();
    if (!app.hasLibrary('music')) {
      _isAdmin = app.isAdmin;
      await _loadTab();
      return;
    }
    final st = await _api.musicStatus();
    if (!mounted) return;
    setState(() { _status = st; _isAdmin = st['is_admin'] == true; });
    await _loadTab();
    if ((st['scanning'] == true)) _pollStatus();
  }

  Future<void> _pollStatus() async {
    await Future.delayed(const Duration(seconds: 3));
    if (!mounted || !context.read<AppState>().hasLibrary('music')) return;
    final st = await _api.musicStatus();
    if (!mounted) return;
    setState(() => _status = st);
    if (st['scanning'] == true) {
      _pollStatus();
    } else {
      _loadTab(refresh: true);
    }
  }

  Future<void> _loadTab({bool refresh = false}) async {
    // Jeton : si l'on change d'onglet pendant un chargement, la réponse de l'ANCIEN onglet
    // n'écrase plus les données (ex. playlists musique ↔ clips) et ne coupe plus le
    // spinner du nouveau (avant : faux « vide » affiché le temps que B arrive).
    final seq = ++_tabSeq;
    if (!mounted) return;
    final tab = _tab;
    final cached = _browseCache[tab];
    final loaded = _browseLoaded[tab];
    final hasCached = tab == 0 ? _home.isNotEmpty : tab == 5 ? _catTracks.isNotEmpty : cached != null;
    setState(() {
      if (cached != null) {
        if (tab == 1) _albums = cached;
        if (tab == 2) _artists = cached;
        if (tab == 4) _playlists = cached;
      }
      _loading = !hasCached;
    });
    _syncSug();
    if (!refresh && hasCached && loaded != null && DateTime.now().difference(loaded).inSeconds < 45) return;
    bool live() => mounted && seq == _tabSeq;
    if (_tab == 0) {
      final h = await _api.musicHome();
      if (!live()) return;
      _home = h;
      // palmarès chargés APRÈS (non bloquant) → l'accueil s'affiche vite, ils apparaissent ensuite
      _api.musicCharts().then((cs) { if (mounted) setState(() => _charts = cs); });
    } else if (_tab == 1) {
      final a = await _api.musicAlbums();
      if (!live()) return;
      _albums = a;
      _browseCache[tab] = a;
    } else if (_tab == 2) {
      final a = await _api.musicArtists();
      if (!live()) return;
      _artists = a;
      _browseCache[tab] = a;
    } else if (_tab == 4) {
      final p = await _api.plList('music');
      if (!live()) return;
      _playlists = p;
      _browseCache[tab] = p;
    } else if (_tab == 5) {
      await _catReload();
    } else if (_tab == 6) {
      await LocalMusic.instance.scan();
    } else {
      // Clips (onglet 3) selon le sous-onglet. Les listes « à télécharger » d'un artiste
      // (page d'artiste quittée) ne sont plus relues.
      _sug.forgetArtists();
      if (_vsub == 1) {
        final p = await _api.plList('video');
        if (!live()) return;
        _playlists = p;
      } else if (_vsub == 2) {
        final r = await _api.mvReqList();
        if (!live()) return;
        _reqData = r;
      } else if (_vsub == 3) {
        // « À télécharger » (C-S1) : liste complète, avec son propre squelette.
        _sug.load(all: true);
      } else {
        // Rangée « À télécharger pour toi » en parallèle : la grille n'attend pas.
        _sug.load();
        final va = await _api.mvArtists();
        if (!live()) return;
        _vmode = 'artists';
        _vArtists = va;
      }
    }
    if (live()) setState(() { _loading = false; _browseLoaded[tab] = DateTime.now(); });
  }

  Future<void> _loadPlaylists(String kind) async {
    final seq = ++_tabSeq;   // même jeton que _loadTab (partagent _playlists / _loading)
    setState(() => _loading = true);
    final p = await _api.plList(kind);
    if (!mounted || seq != _tabSeq) return;
    setState(() {
      _playlists = p; _loading = false;
      if (kind == 'music') { _browseCache[4] = p; _browseLoaded[4] = DateTime.now(); }
    });
  }

  // Feuille « ajouter à une playlist » : `music` (titre) · `video` (clip, playlists de clips
  // seulement) · `clip` (clip : playlists MUSIQUE — il s'y range en « clip:<id> » — ET
  // playlists de clips).
  void _pickPlaylist(String itemId, String kind) {
    // Titre LOCAL (« Sur cet appareil ») : pas de playlist serveur (l'id 'local:…' n'existe
    // pas côté serveur → entrée fantôme). On l'explique au lieu de polluer.
    if (itemId.startsWith('local:')) {
      _toast(tr('Indisponible pour la musique locale de l\'appareil'));
      return;
    }
    // Widget à ÉTAT : liste chargée UNE fois, contrôleur libéré, résultat RÉEL annoncé.
    CvSheet.show<void>(context, title: tr('Ajouter à une playlist'),
        builder: (ctx) => _AddToPlaylistSheet(api: _api, itemId: itemId, kind: kind, onResult: _toast));
  }

  // Toast v3 (CvToast) : un seul à la fois, visible aussi depuis une feuille ; action
  // facultative (« Lire », « Annuler »).
  void _toast(String m, {CvToastKind kind = CvToastKind.info, String? action, VoidCallback? onAction}) {
    if (!mounted) return;
    CvToast.show(context, m, kind: kind, action: action, onAction: onAction);
  }

  Future<void> _openVideoArtist(String name) async {
    setState(() { _vmode = 'videos'; _vArtist = name; _videos = []; _loading = true; });
    _sug.load(artist: name);   // SES clips à télécharger (C-S1), en parallèle
    final v = await _api.mvVideos(artist: name);
    if (!mounted) return;
    setState(() { _videos = v; _loading = false; });
  }

  void _playClip(Map<String, dynamic> v) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen(
      streamUrl: _api.mvStreamUrl(_clipId(v)),
      title: '${v['artist']} — ${v['title']}',
    )));
  }

  // ── CLIPS DANS LES PLAYLISTS (contrat C1) ─────────────────────────────────────
  // Un clip ajouté à une playlist MUSIQUE s'y range sous « clip:<id> » ; GET de la playlist
  // renvoie `kind: clip | track` et `item_id` (à passer tel quel pour le retirer).

  /// Identifiant NU d'un clip (sans « clip: »).
  static String _clipId(Map<dynamic, dynamic> v) {
    final id = '${v['id'] ?? ''}';
    return id.startsWith('clip:') ? id.substring(5) : id;
  }

  /// Élément de playlist qui est un CLIP (et non un titre audio).
  static bool _isClipItem(Map<dynamic, dynamic> e) =>
      e['kind'] == 'clip' || '${e['item_id'] ?? ''}'.startsWith('clip:') || '${e['id'] ?? ''}'.startsWith('clip:');

  /// Vignette d'un clip de playlist : `thumb` du serveur (+ jeton), sinon la route habituelle.
  String _clipThumb(Map<dynamic, dynamic> v) {
    final t = '${v['thumb'] ?? ''}';
    if (t.isNotEmpty && t != 'null') return Api.ensureTk(_api.fullUrl(t), token: _api.token);
    return _api.mvThumbUrl(_clipId(v));
  }

  /// Lit une playlist qui contient des clips : clips en vidéo, titres en audio (pochette),
  /// dans l'ordre, à partir de l'élément [start] ; précédent / suivant, enchaînement auto.
  void _playPlaylistMedia(List<dynamic> items, int start, {bool video = false, String title = '', bool shuffle = false}) {
    var list = PlaylistMediaItem.listOf(_api, items, videoPlaylist: video);
    if (list.isEmpty) return;
    var idx = 0;
    if (!shuffle && start > 0 && start < items.length && items[start] is Map) {
      final want = PlaylistMediaItem.fromJson(_api, items[start] as Map, videoPlaylist: video);
      final k = want == null ? -1 : list.indexWhere((e) => e.id == want.id && e.clip == want.clip);
      if (k >= 0) idx = k;
    }
    if (shuffle) list = [...list]..shuffle();
    _mc.pauseMedia();
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => PlaylistPlayerScreen(items: list, startIndex: idx, title: title)));
  }

  // Clips d'un artiste (depuis une playlist : on repasse sur l'onglet Clips).
  void _goClipArtist(String artist) {
    setState(() { _mode = 'browse'; _tab = 3; _vsub = 0; _plId = null; _devSel = null; });
    _syncSug();
    _openVideoArtist(artist);
  }

  // Menu ⋮ / appui long d'un CLIP : lire, ajouter à une playlist, clips de l'artiste,
  // retirer de CETTE playlist (réversible).
  void _clipMenu(Map<String, dynamic> v, {VoidCallback? onPlay, Future<void> Function()? onRemove}) {
    final id = _clipId(v);
    final artist = '${v['artist'] ?? ''}'.trim();
    _cvMenuSheet(context,
        title: '${v['title'] ?? ''}',
        subtitle: artist.isEmpty ? tr('Clip vidéo') : '${tr('Clip vidéo')} · $artist',
        leading: _vthumb(id),
        rows: (ctx) => [
              _cvMenuRow(Icons.play_arrow_rounded, tr('Lire'), () { Navigator.pop(ctx); (onPlay ?? () => _playClip(v))(); }),
              _cvMenuRow(Icons.playlist_add_rounded, tr('Ajouter à une playlist'), () { Navigator.pop(ctx); _pickPlaylist(id, 'clip'); }),
              if (artist.isNotEmpty)
                _cvMenuRow(Icons.video_library_outlined, tr('Clips de {artist}', {'artist': artist}), () { Navigator.pop(ctx); _goClipArtist(artist); }),
              if (onRemove != null)
                _cvMenuRow(Icons.playlist_remove_rounded, tr('Retirer de cette playlist'), () { Navigator.pop(ctx); onRemove(); }),
            ]);
  }

  Future<void> _openAlbum(Map<String, dynamic> a, {bool autoplay = false}) async {
    ++_tabSeq;
    final seq = ++_detailSeq;
    final key = '${a['key']}';
    final cached = _albumTracksCache[key];
    setState(() { _mode = 'album'; _title = '${a['album']}'; _album = a; _tracks = cached ?? []; _albumLoading = cached == null; });
    final loaded = _albumTracksLoaded[key];
    final fresh = loaded != null && DateTime.now().difference(loaded).inSeconds < 45;
    final raw = cached != null && fresh ? cached : await _api.musicAlbum(key);
    final trk = [for (final row in raw) if (row is Map) {
      ...Map<String, dynamic>.from(row), 'album_key': key,
      if ('${row['cover_id'] ?? ''}'.isEmpty && '${a['cover_id'] ?? ''}'.isNotEmpty) 'cover_id': a['cover_id'],
      if (a['physical'] is Map && row['physical'] is! Map) 'physical': a['physical'],
    }];
    if (!mounted || seq != _detailSeq || _mode != 'album') return;
    _albumTracksCache[key] = trk;
    _albumTracksLoaded[key] = DateTime.now();
    while (_albumTracksCache.length > 24) {
      final oldest = _albumTracksCache.keys.first;
      _albumTracksCache.remove(oldest); _albumTracksLoaded.remove(oldest);
    }
    setState(() { _tracks = trk; _albumLoading = false; });
    if (autoplay && trk.isNotEmpty) _mc.play(trk, 0);
  }

  Future<void> _openArtist(String name) async {
    ++_tabSeq;
    final seq = ++_detailSeq;
    setState(() { _mode = 'artist'; _title = name; _albums = []; _artistProfile = {}; _artistTop = []; _artistSim = []; _bioExpanded = false; });
    final al = await _api.musicAlbums(artist: name);
    if (!mounted || seq != _detailSeq || _mode != 'artist') return;
    setState(() => _albums = al);
    // profil + populaires + similaires en parallèle (arrière-plan)
    _api.musicArtistProfile(name).then((p) { if (mounted && _title == name) setState(() => _artistProfile = p); });
    _api.musicArtistTop(name).then((v) { if (mounted && _title == name) setState(() => _artistTop = v); });
    _api.musicArtistSimilar(name).then((v) { if (mounted && _title == name) setState(() => _artistSim = v); });
  }

  // ── TÉLÉCHARGEMENT de musique (écoute HORS-LIGNE) ─────────────────────────────
  Downloads get _dl => context.read<Downloads>();

  void _dlEnqueue(Map<String, dynamic> t, {String group = ''}) {
    final id = '${t['id'] ?? ''}';
    if (id.isEmpty) return;
    final cov = '${t['has_cover'] == 1 ? id : (t['cover_id'] ?? id)}';
    // Qualité HAUTE = flux d'origine (marche sans redémarrage prod) ; normal/low = endpoint de
    // téléchargement ré-encodé (AAC 128/96k côté serveur).
    final url = _dl.quality == 'high' ? _api.musicStreamUrl(id) : _api.musicDownloadUrl(id, _dl.quality);
    _dl.enqueueMusic(trackId: id, streamUrl: url, title: '${t['title'] ?? ''}',
        artist: '${t['artist'] ?? ''}', coverUrl: _api.musicCoverUrl(cov), coverId: cov, group: group);
  }

  void _dlTracks(List<dynamic> tracks, {String group = ''}) {
    var n = 0;
    for (final t in tracks) {
      if (t is Map) { _dlEnqueue(Map<String, dynamic>.from(t), group: group); n++; }
    }
    _toast(n > 0 ? trn(n, 'Téléchargement lancé · {n} titre', 'Téléchargement lancé · {n} titres') : tr('Rien à télécharger'));
  }

  Future<void> _dlArtist(String name) async {
    _toast(tr('Préparation du téléchargement…'));
    final albums = await _api.musicAlbums(artist: name);
    final seen = <String>{};
    final all = <dynamic>[];
    for (final al in albums) {
      if (al is! Map) continue;
      final trk = await _api.musicAlbum('${al['key']}');
      for (final t in trk) {
        if (t is Map && seen.add('${t['id']}')) all.add(t);
      }
    }
    if (!mounted) return;
    _dlTracks(all, group: name);
  }

  Future<void> _dlPlaylist(int id, String name) async {
    final d = await _api.plGet(id);
    if (!mounted) return;
    // Titres audio seulement : les clips vidéo d'une playlist ne se téléchargent pas ici.
    _dlTracks([for (final e in (d['items'] as List?) ?? const []) if (e is Map && !_isClipItem(e)) e], group: name);
  }

  // ── « TITRES LIKÉS » : playlist auto virtuelle (les titres passés au ♥) ──────────────────
  List<dynamic> _likedTracks = [];
  bool _likedLoading = false;
  void _openLiked() {
    setState(() { _mode = 'liked'; _likedLoading = true; });
    _api.musicLiked().then((v) { if (mounted && _mode == 'liked') setState(() { _likedTracks = v; _likedLoading = false; }); });
  }

  Widget _likedView() {
    final f = _f;
    final tracks = _likedTracks;
    return _readable(Column(children: [
      _backRow(tr('Titres likés')),
      Expanded(child: ListView(padding: EdgeInsets.fromLTRB(_gutter, 0, _gutter, shellBottomInset(context)), children: [
        // En-tête : vignette cœur + titre + nombre, puis Tout lire / Aléatoire / Télécharger.
        Row(children: [
          Container(
            width: 96, height: 96,
            decoration: BoxDecoration(color: CvColors.accentSoft, borderRadius: CvRadius.brLg,
                border: Border.all(color: CvColors.stroke1)),
            child: const Icon(Icons.favorite_rounded, color: CvColors.accent, size: 44),
          ),
          const SizedBox(width: CvSpace.s4),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(tr('PLAYLIST AUTOMATIQUE'), style: CvType.overline(f).copyWith(color: CvColors.gold)),
            const SizedBox(height: CvSpace.s1),
            Text(tr('Titres likés'), style: CvType.headline(f)),
            const SizedBox(height: CvSpace.s1),
            Text(_likedLoading ? tr('Chargement…') : trn(tracks.length, '{n} titre · tes coups de cœur', '{n} titres · tes coups de cœur'),
                style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
          ])),
        ]),
        const SizedBox(height: CvSpace.s5),
        if (tracks.isNotEmpty) ...[
          Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, crossAxisAlignment: WrapCrossAlignment.center, children: [
            CvButton.play(label: tr('Tout lire'), autofocus: f.isTv, onPressed: () => _mc.play(tracks, 0)),
            CvButton.secondary(label: tr('Aléatoire'), icon: Icons.shuffle_rounded,
                onPressed: () { final l = List<dynamic>.from(tracks)..shuffle(); _mc.play(l, 0); }),
            CvIconButton(icon: Icons.download_rounded, tooltip: tr('Tout télécharger'),
                onPressed: () => _dlTracks(tracks, group: tr('Titres likés'))),
          ]),
          const SizedBox(height: CvSpace.s4),
          for (var i = 0; i < tracks.length; i++)
            _searchTrackRow(Map<String, dynamic>.from(tracks[i] as Map), i, tracks),
        ] else if (_likedLoading)
          const CvSkeletonList(rows: 6)
        else
          CvEmpty(icon: Icons.favorite_border_rounded, title: tr("Aucun titre liké pour l'instant"),
              message: tr("Touche le cœur d'un titre pour le retrouver ici.")),
      ])),
    ]));
  }

  String _fmtFollowers(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1).replaceAll('.0', '')} M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1).replaceAll('.0', '')} k';
    return '$n';
  }

  // PAGE ARTISTE façon Spotify : bannière plein cadre + nom + auditeurs + Lecture, puis
  // Populaires, Discographie, À propos, « Fans aiment aussi ». Tout défile ; toutes les
  // marges suivent la gouttière du design system (APK-SEC-18).
  Widget _artistView() {
    final f = _f;
    final g = _gutter;
    final p = _artistProfile;
    final hero = '${p['hero_image'] ?? p['image'] ?? ''}';
    final ml = (p['monthly_listeners'] is int) ? p['monthly_listeners'] as int : 0;
    final followers = (p['followers'] is int) ? p['followers'] as int : 0;
    final genre = '${p['genre'] ?? ''}';
    final bio = '${p['bio'] ?? ''}';
    final verified = p['verified'] == true;   // badge UNIQUEMENT si le serveur l'affirme
    final sub = ml > 0 ? tr('{n} auditeurs mensuels', {'n': _fmtFollowers(ml)})
        : (followers > 0 ? tr('{n} abonnés', {'n': _fmtFollowers(followers)}) : '');
    return ListView(padding: EdgeInsets.zero, children: [
      // ── BANNIÈRE ──
      SizedBox(height: f.isTv ? 460 : (f.isTablet ? 400 : 320), child: Stack(fit: StackFit.expand, children: [
        hero.isEmpty
            ? const ColoredBox(color: CvColors.surface1)
            : CachedNetworkImage(imageUrl: hero, fit: BoxFit.cover, alignment: const Alignment(0, -0.2),
                memCacheWidth: decodeCap(context, MediaQuery.sizeOf(context).width),
                errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface1),
                placeholder: (a, b) => const ColoredBox(color: CvColors.surface1)),
        const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroTop)),
        const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroBottom)),
        Positioned(top: CvSpace.s2, left: g - CvSpace.s2, child: SafeArea(
            child: CvIconButton(icon: Icons.arrow_back_rounded, tooltip: tr('Retour'), onPressed: _back))),
        Positioned(left: g, right: g, bottom: CvSpace.s4, child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          if (verified) Padding(
            padding: const EdgeInsets.only(bottom: CvSpace.s1),
            child: Row(children: [
              const Icon(Icons.verified_rounded, color: CvColors.accent, size: CvSizes.iconSm),
              const SizedBox(width: CvSpace.s1),
              Text(tr('Artiste vérifié'), style: CvType.caption(f).copyWith(color: CvColors.text1)),
            ]),
          ),
          Text(_title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.display(f)),
          if (sub.isNotEmpty) Padding(padding: const EdgeInsets.only(top: CvSpace.s1),
              child: Text(sub, style: CvType.bodySm(f).copyWith(color: CvColors.text2))),
        ])),
      ])),
      // ── Barre d'action : Lecture (mix artiste) + télécharger + genre/albums ──
      Padding(padding: EdgeInsets.fromLTRB(g, CvSpace.s4, g, 0), child: Row(children: [
        CvButton.play(label: tr('Lecture'), autofocus: f.isTv, onPressed: () async {
          final trk = await _api.musicMix('artist', value: _title);
          if (trk.isNotEmpty) { _mc.play(trk, 0); } else { _toast(tr('Aucun titre à lire pour cet artiste')); }
        }),
        const SizedBox(width: CvSpace.s3),
        CvIconButton(icon: Icons.download_rounded, tooltip: tr("Télécharger l'artiste"), onPressed: () => _dlArtist(_title)),
        const SizedBox(width: CvSpace.s4),
        Expanded(child: Text([if (genre.isNotEmpty) genre, trn(_albums.length, '{n} album', '{n} albums')].join(' · '),
            maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.bodySm(f).copyWith(color: CvColors.text2))),
      ])),
      // ── Populaires ──
      if (_artistTop.isNotEmpty) ...[
        Padding(padding: EdgeInsets.symmetric(horizontal: g), child: CvSectionTitle(tr('Populaires'))),
        Padding(padding: EdgeInsets.symmetric(horizontal: g - CvSpace.s2), child: Column(children: [
          for (final e in _artistTop.take(5).toList().asMap().entries)
            _artistTrackRow(e.key, Map<String, dynamic>.from(e.value as Map)),
        ])),
      ],
      // ── Discographie ──
      if (_albums.isNotEmpty) ...[
        Padding(padding: EdgeInsets.symmetric(horizontal: g), child: CvSectionTitle(tr('Discographie'))),
        GridView.builder(
          shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(g, CvSpace.s1, g, CvSpace.s1),
          gridDelegate: _r.grid(130, ratio: 0.70),
          itemCount: _albums.length,
          itemBuilder: (c, i) {
            final a = Map<String, dynamic>.from(_albums[i] as Map);
            return _squareTile(
              art: _cover('${a['cover_id'] ?? ''}', 40, seed: '${a['album']}${a['artist'] ?? ''}'),
              title: '${a['album']}', subtitle: '${a['year'] ?? ''}', onTap: () => _openAlbum(a));
          },
        ),
      ],
      // ── À propos ──
      if (bio.isNotEmpty) Padding(padding: EdgeInsets.symmetric(horizontal: g), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CvSectionTitle(tr('À propos')),
        Text(bio, maxLines: _bioExpanded ? 100 : 4, overflow: TextOverflow.ellipsis,
            style: CvType.body(f).copyWith(color: CvColors.text2)),
        const SizedBox(height: CvSpace.s1),
        CvButton.ghost(label: _bioExpanded ? tr('Voir moins') : tr('Voir plus'), size: CvButtonSize.sm,
            onPressed: () => setState(() => _bioExpanded = !_bioExpanded)),
      ])),
      // ── Fans aiment aussi ──
      if (_artistSim.isNotEmpty) ...[
        Padding(padding: EdgeInsets.symmetric(horizontal: g), child: CvSectionTitle(tr('Fans aiment aussi'))),
        _tileRow(_artistSim, 104.0 * _r.tileScale, (s) => _squareTile(
            circle: true,
            art: CachedNetworkImage(imageUrl: '${s['image'] ?? ''}', fit: BoxFit.cover,
                memCacheWidth: decodeCap(context, 104.0 * _r.tileScale),
                errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface2,
                    child: Icon(Icons.person_rounded, color: CvColors.text3))),
            title: '${s['name']}', onTap: () => _openArtist('${s['name']}'))),
      ],
      // dégage la nav + le mini-lecteur (page artiste intégrée au shell).
      SizedBox(height: shellBottomInset(context)),
    ]);
  }

  // Ligne de titre « Populaire » de la page artiste (rang + pochette + titre → joue la liste).
  Widget _artistTrackRow(int i, Map<String, dynamic> trk) =>
      _musicRow(trk, i, _artistTop, number: i + 1, showCover: true, showAlbum: false);

  // Frappe = debounce ~260 ms (une seule requête au lieu d'une par lettre) puis lance la
  // recherche réelle ; on garde `_q` à jour tout de suite pour le surlignage.
  void _doSearch(String q) {
    _q = q.trim();
    _searchDeb?.cancel();
    if (_tab == 5) { _catQ = q.trim(); _catLetter = ''; _searchDeb = Timer(const Duration(milliseconds: 260), _catReload); return; }
    if (q.trim().length < 2) { setState(() { _mode = 'browse'; }); _loadTab(); return; }
    if (_tab == 3) {
      setState(() { _mode = 'browse'; _vmode = 'videos'; _vArtist = ''; });
    } else {
      setState(() => _mode = 'search');
    }
    _searchDeb = Timer(const Duration(milliseconds: 260), () => _runSearch(q.trim()));
  }

  // Requête réseau réelle + GARDE anti-périmé : si une frappe plus récente est partie
  // entre-temps, on ignore cette réponse (sinon un vieux résultat écrase le bon).
  Future<void> _runSearch(String q) async {
    final seq = ++_searchSeq;
    if (_tab == 3) {
      final v = await _api.mvSearch(q);
      if (!mounted || seq != _searchSeq) return;
      setState(() => _videos = v);
      return;
    }
    final r = await _api.musicSearch(q);
    if (!mounted || seq != _searchSeq) return;
    setState(() => _search = r);
  }

  void _back() {
    ++_detailSeq;
    setState(() { _mode = 'browse'; _q = ''; _plId = null; });
    _loadTab();
  }

  Responsive get _r => Responsive.of(context);
  CvFormat get _f => CvTokens.of(context).format;
  // Marge de page du design system (16 / 32 / 48 TV) : départ de toutes les rangées.
  double get _gutter => CvSpace.gutter(_f);

  // ── Briques v3 réutilisées par toutes les vues Musique ─────────────────────────────
  // Hauteur de la légende d'une tuile (titre `label` + sous-titre `caption`).
  double _tileTextH() {
    final f = _f;
    final lab = CvType.label(f), cap = CvType.caption(f);
    return CvSpace.s2 + (lab.fontSize ?? 14) * (lab.height ?? 1.2) + (cap.fontSize ?? 12) * (cap.height ?? 1.35) + 2;
  }

  /// Tuile carrée (pochette, mix, playlist) ou ronde (artiste) FOCALISABLE (CvFocusable,
  /// anneau blanc + zoom carte) + légende. `overlay` se pose sur l'image (bouton ⋮…).
  Widget _squareTile({required Widget art, required String title, String? subtitle,
      required VoidCallback onTap, VoidCallback? onLongPress, bool circle = false, Widget? overlay}) {
    final f = _f;
    final r = circle ? 999.0 : CvRadius.card(f);
    final align = circle ? TextAlign.center : TextAlign.start;
    return CvFocusable(onTap: onTap, onLongPress: onLongPress, radius: CvRadius.sm,
      semanticLabel: title, child: Column(crossAxisAlignment: circle ? CrossAxisAlignment.center : CrossAxisAlignment.stretch, children: [
      AspectRatio(
        aspectRatio: 1,
        child: ClipRRect(
            borderRadius: BorderRadius.circular(r),
            child: Stack(fit: StackFit.expand, children: [art, if (overlay != null) overlay]),
        ),
      ),
      const SizedBox(height: CvSpace.s2),
      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: align, style: CvType.label(f)),
      if (subtitle != null && subtitle.isNotEmpty)
        // Artistes multiples stockés « Gazo,Tiakola » → « Gazo, Tiakola » à l'affichage.
        Text(subtitle.replaceAll(RegExp(r'(?<=\D),(?=\S)'), ', '),
            maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: align,
            style: CvType.caption(f).copyWith(color: CvColors.text2)),
    ]));
  }

  /// Rangée horizontale de tuiles : réserve verticale pour l'anneau de focus (trackPadY),
  /// pas de rognage (le zoom de focus déborde), hauteur fixe.
  Widget _tileRow(List items, double w, Widget Function(Map<String, dynamic> m) build) {
    final f = _f;
    final pad = CvSpace.trackPadY(f);
    return SizedBox(
      height: w + _tileTextH() + pad * 2,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: EdgeInsets.symmetric(vertical: pad),
        itemCount: items.length,
        separatorBuilder: (_, __) => SizedBox(width: CvSpace.cardGap(f)),
        itemBuilder: (c, i) => SizedBox(width: w, child: build(Map<String, dynamic>.from(items[i] as Map))),
      ),
    );
  }

  /// Ligne de titre v3 (CvListRow 64) : n° ou égaliseur, pochette 48, titre (accent quand
  /// il joue — écoute currentIdN, jamais figé : APK-SEC-08), artiste · album, durée, et
  /// UN bouton ⋮ de 48 dp (playlist, like, télécharger… — APK-SEC-24). Appui long = même menu.
  Widget _musicRow(Map<String, dynamic> t, int i, List<dynamic> q, {int? number, bool showCover = true,
      bool showAlbum = true, String hl = '', int? playlistId, Future<void> Function()? onRemove, String? extraMeta}) {
    final f = _f;
    final compact = MediaQuery.sizeOf(context).width < 430;
    final id = '${t['id'] ?? ''}';
    final cov = '${t['has_cover'] == 1 ? t['id'] : (t['cover_id'] ?? t['id'])}';
    final album = '${t['album'] ?? ''}';
    final artist = '${t['artist'] ?? ''}';
    final sub = showAlbum && album.isNotEmpty ? '$artist · $album' : artist;
    final dur = _fmt(((t['duration'] ?? 0) as num).toDouble());
    final downloaded = _dl.musicStatus(id) == DlStatus.done;   // sans accès disque
    void menu() => _trackSheet(t, q, i, playlistId: playlistId, onRemove: onRemove);
    return ValueListenableBuilder<String>(
      valueListenable: _mc.currentIdN,
      builder: (c, curId, __) {
        final playing = curId.isNotEmpty && curId == id;
        final titleStyle = CvType.body(f).copyWith(
            fontWeight: FontWeight.w600, color: playing ? CvColors.accent : CvColors.text1, height: 1.25);
        return CvListRow(
          radius: CvRadius.sm,
          padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s1),
          onTap: () => _mc.play(q, i),
          onLongPress: menu,
          leading: Row(mainAxisSize: MainAxisSize.min, children: [
            if (number != null)
              SizedBox(
                width: compact ? 20 : 28,
                child: playing
                    ? const Icon(Icons.equalizer_rounded, color: CvColors.accent, size: CvSizes.iconMd)
                    : Text('$number', textAlign: TextAlign.center,
                        style: CvType.caption(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular)),
              ),
            if (number != null && showCover) const SizedBox(width: CvSpace.s2),
            if (showCover)
              ClipRRect(borderRadius: CvRadius.brSm,
                  child: SizedBox(width: compact ? 40 : 48, height: compact ? 40 : 48, child: _cover(cov, 18, seed: '${t['title']}$artist'))),
          ]),
          title: '${t['title'] ?? ''}',
          titleWidget: Row(children: [
            if (playing && number == null)
              const Padding(padding: EdgeInsets.only(right: CvSpace.s1),
                  child: Icon(Icons.equalizer_rounded, color: CvColors.accent, size: CvSizes.iconSm)),
            Flexible(child: _hlText('${t['title'] ?? ''}', hl, titleStyle, maxLines: compact ? 2 : 1)),
            if (t['has_lrc'] == 1 && !compact)
              const Padding(padding: EdgeInsets.only(left: CvSpace.s1),
                  child: Icon(Icons.mic_rounded, color: CvColors.text3, size: CvSizes.iconSm)),
            if (downloaded)
              const Padding(padding: EdgeInsets.only(left: CvSpace.s1),
                  child: Icon(Icons.download_done_rounded, color: CvColors.watched, size: CvSizes.iconSm)),
          ]),
          subtitleWidget: _hlText([if (sub.isNotEmpty) sub, if (compact) dur].join(' · '), hl, CvType.caption(f).copyWith(color: CvColors.text2)),
          meta: compact ? null : [if (extraMeta != null) extraMeta, dur].join(' · '),
          trailing: CvIconButton(icon: Icons.more_vert_rounded, tooltip: tr("Plus d'options"), round: false, onPressed: menu),
        );
      },
    );
  }

  // Sur tablette/TV, borne la largeur des vues « liste/lecture » (tracklist, résultats,
  // playlists…) pour la lisibilité, au lieu d'étirer les lignes sur toute la dalle.
  // Sans effet sur téléphone (readableWidth = ∞).
  Widget _readable(Widget child) {
    final max = _r.readableWidth;
    if (max == double.infinity) return child;
    return Center(child: ConstrainedBox(constraints: BoxConstraints(maxWidth: max), child: child));
  }

  @override
  Widget build(BuildContext context) {
    final allowed = context.select<AppState, int>((app) => _allowedTab(app, _tab));
    context.select<AppState, String>((app) => app.libraryNavigationKey);
    if (allowed != _tab) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _selectTab(_allowedTab(context.read<AppState>(), _tab));
      });
      return const SizedBox.shrink();
    }
    // En-tête façon Films/Séries : au DÉFILEMENT le titre « Musique » s'escamote (floating/
    // snap) ; la BARRE DE SECTIONS reste épinglée (téléphone compris : fini les sections
    // cachées derrière une pastille — APK-SEC-21), sur un fondu bg → transparent sans flou.
    // Le corps ne dépend que de « y a-t-il un titre en cours » (hasTrackN) : pas de rebuild
    // sur play/pause ni à chaque tick de position.
    // Le bouton RETOUR (matériel Android / D-pad TV) sort d'un mode détail (playlist, album,
    // artiste, recherche…) vers le browse, au lieu de quitter l'app.
    final detail = _mode != 'browse';
    final deviceDetail = _tab == 6 && _devSel != null;
    // Section CACHÉE dans l'IndexedStack de la coque : ce PopScope reste inscrit sur la
    // route → sans ce garde, un Retour sur un autre onglet refermait aussi l'album ouvert
    // (lu ici, pendant le build : la dépendance reconstruit l'écran au changement d'onglet).
    final visible = Visibility.of(context);
    return PopScope(
      canPop: (!detail && !_searchOpen && !deviceDetail) || !visible,
      onPopInvokedWithResult: (didPop, _) {
        // didPop == false peut venir d'un AUTRE PopScope de la route (coque) : on ne
        // touche à rien tant que la Musique n'est pas l'onglet affiché.
        if (didPop || !visible) return;
        if (_searchOpen) { _toggleSearch(); return; }
        if (deviceDetail) { setState(() => _devSel = null); return; }
        if (detail) _back();
      },
      child: Scaffold(
        backgroundColor: CvColors.bg,
        body: ValueListenableBuilder<bool>(
          valueListenable: _mc.hasTrackN,
          builder: (context, _, __) => SafeArea(
            // La coque étendue fournit ici la hauteur RÉELLE de sa barre et du
            // mini-lecteur. La liste reste entièrement au-dessus, même en lecture.
            bottom: !_f.isTv,
            child: Column(children: [
              if (_searchOpen) _searchField(),
              if (_status['scanning'] == true) _scanBanner(),
              Expanded(child: _mode == 'browse'
                  ? NestedScrollView(
                      floatHeaderSlivers: true,
                      headerSliverBuilder: (c, inner) => [_musicBar(), _tabsSliver()],
                      body: _content(),
                    )
                  : _content()),
            ]),
          ),
        ),
      ),
    );
  }

  void _toggleSearch() {
    setState(() => _searchOpen = !_searchOpen);
    if (_searchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _searchFocus.requestFocus());
    } else {
      _searchCtrl.clear();
      _doSearch('');
    }
  }

  // Barre « Musique ». Téléphone / tablette : CvTopBar (§5.7 — 56 / 64 dp, titre
  // `title-lg`, actions icône à droite, ← Retour si la page est poussée), qui s'escamote
  // au défilement (floating/snap). TV : pas de CvTopBar (§5.7) → barre à titre `headline`
  // gardée, pour que Jam et la recherche restent joignables au D-pad.
  Widget _musicBar() {
    final f = _f;
    final canPop = ModalRoute.of(context)?.canPop ?? false;
    final app = context.read<AppState>();
    final title = _tab == 3 && (!widget.embedded || !app.hasLibrary('music'))
        ? trIf(app.libraryLabel('clips', 'Clips'))
        : trIf(app.libraryLabel('music', 'Musique'));
    if (!f.isTv) {
      return SliverAppBar(
        floating: true, snap: true,
        automaticallyImplyLeading: false,
        backgroundColor: CvColors.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        // Sous le SafeArea de la page : la zone sûre du haut est déjà réservée. La barre
        // occupe TOUTE la surface (flexibleSpace) : en `title`, la barre d'outils Material
        // la rognait à droite et les actions n'étaient plus au bord.
        toolbarHeight: CvSizes.topBarHeight(f),
        flexibleSpace: CvTopBar(
          title: title,
          leading: canPop
              ? CvIconButton(
                  icon: Icons.arrow_back_rounded,
                  tooltip: tr('Retour'),
                  round: false,
                  onPressed: () => Navigator.of(context).maybePop(),
                )
              : null,
          actions: _musicBarActions(),
        ),
      );
    }
    return SliverAppBar(
      floating: true, snap: true,
      backgroundColor: CvColors.bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      toolbarHeight: 72,
      titleSpacing: canPop ? 0 : _gutter,
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
      actions: [..._musicBarActions(), SizedBox(width: _gutter - CvSpace.s2)],
    );
  }

  // Actions de la barre « Musique » (communes à CvTopBar et à la barre TV).
  List<Widget> _musicBarActions() => [
        // Écouter à plusieurs : allumé quand une session tourne.
        if (context.read<AppState>().hasLibrary('music')) CvIconButton(
          icon: Icons.groups_rounded,
          tooltip: _jam.active ? tr("Jam · {n} à l'écoute", {'n': _jam.listeners}) : tr('Écouter à plusieurs'),
          round: false,
          toggled: _jam.active,
          toggledColor: CvColors.accent,
          onPressed: () => JamSheet.show(context),
        ),
        if (_tab == 3 && _isAdmin)
          CvIconButton(
            icon: Icons.add_circle_outline_rounded,
            tooltip: tr('Ajouter un clip'),
            round: false,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const AddClipScreen())).then((_) { if (_tab == 3) _loadTab(); }),
          ),
        // « Sur l'appareil » a sa PROPRE recherche (dans la vue) → loupe masquée sur cet onglet.
        if (_tab != 6)
          CvIconButton(
            icon: _searchOpen ? Icons.close_rounded : Icons.search_rounded,
            tooltip: _searchOpen ? tr('Fermer la recherche') : tr('Rechercher'),
            round: false,
            onPressed: _toggleSearch,
          ),
      ];

  // Barre de sections ÉPINGLÉE (tous formats) : sélection unique v3 (segment actif blanc),
  // fond « nuit de salle » qui s'estompe vers le bas (sans flou), focalisable au D-pad.
  Widget _tabsSliver() {
    final f = _f;
    final h = CvSizes.chipHeight(f) + CvFocusStyle.ringGap * 2 + CvFocusStyle.ringWidth * 2 + CvSpace.s4;
    return SliverPersistentHeader(
      pinned: true,
      delegate: _TabsHeaderDelegate(
        height: h,
        child: DecoratedBox(
          decoration: const BoxDecoration(gradient: CvGradients.chipBar),
          child: Align(alignment: Alignment.centerLeft, child: _tabsRow()),
        ),
      ),
    );
  }

  // Champ de recherche (thème v3 : surface-2, bord accent au focus) + fermeture 48 dp.
  Widget _searchField() {
    final f = _f;
    return Padding(
      padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s2, _gutter, CvSpace.s2),
      child: TextField(
        controller: _searchCtrl,
        focusNode: _searchFocus,
        onChanged: _doSearch,
        textInputAction: TextInputAction.search,
        onSubmitted: (_) => FocusScope.of(context).focusInDirection(TraversalDirection.down),
        style: CvType.body(f),
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search_rounded),
          hintText: _tab == 3 ? tr('Rechercher un clip ou un artiste…') : tr('Rechercher un titre, un artiste, un album…'),
          suffixIcon: CvIconButton(icon: Icons.close_rounded, tooltip: tr('Fermer la recherche'), round: false,
              onPressed: _toggleSearch),
        ),
      ),
    );
  }

  // Sections de la musique — ordre d'affichage (l'INDEX interne n'est pas séquentiel :
  // Titres=5, Clips=3, Playlists=4 ont été ajoutés après coup ; on garde ces ids).
  static const _tabDefs = <(int, String, IconData)>[
    (0, 'Accueil', Icons.home_rounded),
    (1, 'Albums', Icons.album_rounded),
    (2, 'Artistes', Icons.mic_external_on_rounded),
    (5, 'Titres', Icons.music_note_rounded),
    (3, 'Clips', Icons.music_video_rounded),
    (4, 'Playlists', Icons.queue_music_rounded),
    (6, "Sur l'appareil", Icons.smartphone_rounded),
  ];

  bool _tabAvailable(AppState app, int tab) => tab == 6 || app.hasLibrary(tab == 3 ? 'clips' : 'music');

  int _allowedTab(AppState app, int tab) => _tabAvailable(app, tab)
      ? tab
      : _tabDefs.firstWhere((item) => _tabAvailable(app, item.$1)).$1;

  Widget _tabsRow() {
    final app = context.read<AppState>();
    return CvSegmented<int>(
      padding: EdgeInsets.symmetric(horizontal: _gutter),
      segments: [
        for (final t in _tabDefs)
          if (_tabAvailable(app, t.$1))
            CvSegment(t.$1, t.$1 == 3 ? trIf(app.libraryLabel('clips', t.$2)) : tr(t.$2)),
      ],
      selected: _tab,
      autofocusSelected: _f.isTv,
      onChanged: _selectTab,
    );
  }

  void _selectTab(int i) {
    if (!_tabAvailable(context.read<AppState>(), i)) return;
    if (i == _tab && _mode == 'browse' && _devSel == null) return;
    ++_detailSeq;
    setState(() { _tab = i; _mode = 'browse'; _plId = null; _devSel = null; });
    _syncSug();
    _loadTab();
  }

  Widget _scanBanner() {
    final f = _f;
    final sc = (_status['scanned'] as num?) ?? 0, to = (_status['total'] as num?) ?? 0;
    final pct = to > 0 ? (sc / to).toDouble() : 0.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(_gutter, 0, _gutter, CvSpace.s2),
      child: Container(
        padding: const EdgeInsets.all(CvSpace.s3),
        decoration: CvDecorations.solid(color: CvColors.accentSoft, radius: CvRadius.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.sync_rounded, color: CvColors.accent, size: CvSizes.iconSm),
            const SizedBox(width: CvSpace.s2),
            Expanded(child: Text(tr('Analyse de la bibliothèque · {sc} / {to} ({p} %)', {'sc': sc, 'to': to, 'p': (pct * 100).round()}),
                style: CvType.bodySm(f).copyWith(color: CvColors.text1))),
          ]),
          const SizedBox(height: CvSpace.s2),
          CvMeter(value: pct, height: 4, color: CvColors.accent),
        ]),
      ),
    );
  }

  Widget _content() {
    // Une seule liste et une seule source de données. Les WebView complètes de
    // bureau dupliquaient les requêtes et capturaient les gestes du téléphone.
    return _nativeContent();
  }

  Widget _nativeContent() {
    // Les MODES détail passent AVANT les vues d'onglet (sinon, ex. « Aller à l'artiste »
    // depuis l'onglet Titres restait sans effet visible).
    if (_mode == 'playlist') return _playlistDetailView();
    if (_mode == 'liked') return _likedView();
    // Recherche globale prioritaire (APK-SEC-07 : sur « Playlists », la requête partait mais
    // ses résultats ne s'affichaient jamais). Clips, Titres et « Sur l'appareil » ont leur
    // propre recherche.
    if (_mode == 'search' && _tab != 3 && _tab != 5 && _tab != 6) return _searchResults();
    if (_mode == 'album') return _albumDetail();
    if (_mode == 'artist') return _artistView();
    if (_mode == 'chart') return _chartDetail();
    if (_tab == 3) return _clipsView();
    if (_tab == 4) return _playlistsView('music');
    if (_tab == 5) return _catalogView();
    if (_tab == 6) return _deviceView();
    if (_loading) return _loadingView();
    // browse
    if (_tab == 0) return _homeView();
    if (_tab == 1) {
      if (_albums.isEmpty) return _empty();
      return _albumGrid(_albums);
    }
    if (_artists.isEmpty) return _empty();
    return _artistList(_artists);
  }

  // Squelette À LA FORME du contenu attendu (héros + tuiles + rangée, ou lignes / grille).
  Widget _loadingView() {
    final f = _f;
    final gap = CvSpace.cardGap(f);
    Widget squares(int n) => Row(children: [
          for (var i = 0; i < n; i++) ...[
            if (i > 0) SizedBox(width: gap),
            Expanded(child: AspectRatio(aspectRatio: 1, child: CvSkeleton(radius: CvRadius.sm, circle: _tab == 2))),
          ],
        ]);
    final cols = f.isPhone ? 3 : (f.isTablet ? 5 : 6);
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s2, _gutter, 0),
      children: _tab == 0
          ? [
              const CvSkeleton(height: 168, radius: CvRadius.lg),
              const SizedBox(height: CvSpace.s4),
              for (var r = 0; r < 3; r++) ...[
                Row(children: [
                  const Expanded(child: CvSkeleton(height: 56, radius: CvRadius.sm)),
                  SizedBox(width: gap),
                  const Expanded(child: CvSkeleton(height: 56, radius: CvRadius.sm)),
                ]),
                SizedBox(height: gap),
              ],
              const SizedBox(height: CvSpace.s6),
              const CvSkeleton.line(width: 160, height: 18),
              const SizedBox(height: CvSpace.s3),
              squares(cols),
            ]
          : [for (var r = 0; r < 3; r++) ...[squares(cols), const SizedBox(height: CvSpace.s12)]],
    );
  }

  // ══════════════════════════════════════════════════════════════════════════════
  //  « SUR CET APPAREIL » — musique LOCALE du téléphone/tablette (onglet 6)
  // ══════════════════════════════════════════════════════════════════════════════
  Widget _deviceView() {
    final lm = LocalMusic.instance;
    return AnimatedBuilder(
      animation: lm,
      builder: (c, _) {
        if (lm.loading && lm.tracks.isEmpty) {
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: _gutter),
            child: const SingleChildScrollView(child: CvSkeletonList(rows: 8)),
          );
        }
        if (lm.denied) return _devicePermission(lm);
        if (lm.scanned && lm.isEmpty) return _deviceEmpty(lm);
        if (_devSel is LocalAlbum) {
          final a = _devSel as LocalAlbum;
          return _deviceGroupDetail(a.name, a.artist, a.tracks, isAlbum: true);
        }
        if (_devSel is LocalArtist) {
          final a = _devSel as LocalArtist;
          return _deviceGroupDetail(a.name, trn(a.tracks.length, '{n} titre', '{n} titres'), a.tracks, isAlbum: false);
        }
        return _deviceBrowse(lm);
      },
    );
  }

  // Permission refusée → explique + « Autoriser » (re-demande) + réglages système.
  Widget _devicePermission(LocalMusic lm) => Center(
        child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          CvEmpty(
            icon: Icons.folder_off_outlined,
            title: tr('Accès à ta musique'),
            message: tr("Autorise CinéVault à lire les fichiers audio de l'appareil pour afficher ta musique locale."),
            actionLabel: tr('Autoriser'),
            actionIcon: Icons.lock_open_rounded,
            autofocusAction: _f.isTv,
            onAction: () { lm.denied = false; lm.scanned = false; _loadTab(); },
          ),
          CvButton.ghost(label: tr('Ouvrir les réglages'), icon: Icons.settings_outlined, onPressed: lm.openSettings),
        ])),
      );

  Widget _deviceEmpty(LocalMusic lm) => CvEmpty(
        icon: Icons.smartphone_rounded,
        title: tr("Aucune musique sur l'appareil"),
        message: tr("Ajoute des fichiers audio (MP3, FLAC, M4A…) dans le dossier Musique de l'appareil, puis actualise."),
        actionLabel: tr('Actualiser'),
        actionIcon: Icons.refresh_rounded,
        onAction: () { lm.scanned = false; _loadTab(); },
      );

  Widget _deviceBrowse(LocalMusic lm) {
    final list = _deviceFilteredTracks(lm);
    return Column(children: [
      // En-tête FIXE : compteur + actions, sous-onglets, recherche.
      Padding(
        padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s1, _gutter, CvSpace.s1),
        child: _readable(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _deviceHero(lm),
          const SizedBox(height: CvSpace.s2),
          _deviceSubTabs(),
          if (_deviceSub == 0) ...[
            const SizedBox(height: CvSpace.s2),
            _deviceSearch(),
          ],
        ])),
      ),
      Expanded(child: _deviceSubBody(lm, list)),
    ]);
  }

  Widget _deviceHero(LocalMusic lm) {
    final f = _f;
    final n = lm.tracks.length;
    final na = lm.albums().length;   // une seule fois (regroupe + trie toute la biblio)
    return Row(children: [
      Container(
        width: 48, height: 48,
        decoration: CvDecorations.solid(color: CvColors.surface2, radius: CvRadius.md),
        child: const Icon(Icons.smartphone_rounded, color: CvColors.text1, size: CvSizes.iconLg),
      ),
      const SizedBox(width: CvSpace.s3),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(tr("Sur l'appareil"), style: CvType.title(f)),
        Text('${trn(n, '{n} titre', '{n} titres')} · ${trn(na, '{n} album', '{n} albums')}',
            style: CvType.caption(f).copyWith(color: CvColors.text2)),
      ])),
      CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Actualiser'), round: false,
          onPressed: () { lm.scanned = false; _loadTab(); }),
    ]);
  }

  Widget _deviceSubTabs() => Row(children: [
        Expanded(
          child: CvSegmented<int>(
            segments: [CvSegment(0, tr('Titres')), CvSegment(1, tr('Albums')), CvSegment(2, tr('Artistes'))],
            selected: _deviceSub,
            onChanged: (i) => setState(() => _deviceSub = i),
          ),
        ),
        _deviceHeaderPlay(),
      ]);

  // « Aléatoire » / « Tout lire » (à droite des sous-onglets).
  Widget _deviceHeaderPlay() {
    final lm = LocalMusic.instance;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      CvIconButton(icon: Icons.shuffle_rounded, tooltip: tr('Aléatoire'), round: false, onPressed: () => _shuffleDevice(lm.tracks)),
      CvButton.play(label: tr('Tout lire'), size: CvButtonSize.sm, onPressed: () => _playDevice(lm.tracks, 0)),
    ]);
  }

  Widget _deviceSearch() => TextField(
        controller: _devSearchCtrl,
        style: CvType.body(_f),
        onChanged: (v) => setState(() => _devQ = v),
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: const Icon(Icons.search_rounded),
          hintText: tr('Chercher dans ta musique'),
          suffixIcon: _devQ.isEmpty
              ? null
              : CvIconButton(icon: Icons.close_rounded, tooltip: tr('Effacer'), round: false,
                  onPressed: () { _devSearchCtrl.clear(); setState(() => _devQ = ''); }),
        ),
      );

  Widget _deviceSubBody(LocalMusic lm, List<LocalTrack> list) {
    if (_deviceSub == 1) return _deviceAlbumsGrid(lm);
    if (_deviceSub == 2) return _deviceArtistsList(lm);
    // Titres
    if (list.isEmpty) {
      return CvEmpty(icon: _devQ.isEmpty ? Icons.music_off_outlined : Icons.search_off_rounded,
          title: _devQ.isEmpty ? tr('Aucun titre') : tr('Aucun résultat'));
    }
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(_gutter - CvSpace.s2, CvSpace.s1, _gutter - CvSpace.s2, shellBottomInset(context)),
      itemCount: list.length,
      itemBuilder: (c, i) => _readable(_deviceTrackRow(list[i], list, i)),
    );
  }

  Widget _deviceTrackRow(LocalTrack lt, List<LocalTrack> all, int i) {
    final f = _f;
    final pm = lt.toPlayMap();
    final sub = '${lt.artist}${lt.album.isNotEmpty && lt.album != 'Inconnu' ? ' · ${lt.album}' : ''}';
    return ValueListenableBuilder<String>(
      valueListenable: _mc.currentIdN,
      builder: (c, curId, __) {
        final playing = curId == 'local:${lt.id}';
        return CvListRow(
          radius: CvRadius.sm,
          padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s1),
          onTap: () => _playDevice(all, i),
          onLongPress: () => _deviceTrackSheet(lt),
          leading: ClipRRect(borderRadius: CvRadius.brSm,
              child: SizedBox(width: 48, height: 48, child: _coverImage(pm, 18))),
          title: lt.title,
          titleWidget: Row(children: [
            if (playing)
              const Padding(padding: EdgeInsets.only(right: CvSpace.s1),
                  child: Icon(Icons.equalizer_rounded, color: CvColors.accent, size: CvSizes.iconSm)),
            Flexible(child: Text(lt.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.body(f).copyWith(fontWeight: FontWeight.w600,
                    color: playing ? CvColors.accent : CvColors.text1, height: 1.25))),
          ]),
          subtitle: sub,
          meta: _fmt(lt.durationSec.toDouble()),
          trailing: CvIconButton(icon: Icons.more_vert_rounded, tooltip: tr("Plus d'options"), round: false,
              onPressed: () => _deviceTrackSheet(lt)),
        );
      },
    );
  }

  Widget _deviceAlbumsGrid(LocalMusic lm) {
    final albums = lm.albums();
    if (albums.isEmpty) return CvEmpty(icon: Icons.album_outlined, title: tr('Aucun album'));
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s2, _gutter, shellBottomInset(context)),
      gridDelegate: _r.grid(130, ratio: 0.70, gap: CvSpace.cardGap(_f), runGap: CvSpace.s4),
      itemCount: albums.length,
      itemBuilder: (c, i) {
        final a = albums[i];
        return _squareTile(
          art: _coverImage(a.cover.toPlayMap(), 30, seed: a.name),
          title: a.name, subtitle: a.artist,
          onTap: () => setState(() => _devSel = a),
        );
      },
    );
  }

  Widget _deviceArtistsList(LocalMusic lm) {
    final artists = lm.artists();
    if (artists.isEmpty) return CvEmpty(icon: Icons.person_outline_rounded, title: tr('Aucun artiste'));
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(_gutter - CvSpace.s2, CvSpace.s1, _gutter - CvSpace.s2, shellBottomInset(context)),
      itemCount: artists.length,
      itemBuilder: (c, i) {
        final a = artists[i];
        return _readable(CvListRow(
          radius: CvRadius.sm,
          padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s1),
          onTap: () => setState(() => _devSel = a),
          leading: ClipOval(child: SizedBox(width: 48, height: 48, child: _coverImage(a.cover.toPlayMap(), 18, seed: a.name))),
          title: a.name,
          subtitle: trn(a.tracks.length, '{n} titre', '{n} titres'),
          trailing: const Padding(padding: EdgeInsets.only(right: CvSpace.s2),
              child: Icon(Icons.chevron_right_rounded, color: CvColors.text3)),
        ));
      },
    );
  }

  // Détail d'un album/artiste LOCAL (en-tête + Lire + titres), avec barre retour.
  Widget _deviceGroupDetail(String name, String subtitle, List<LocalTrack> tracks, {required bool isAlbum}) {
    final f = _f;
    return Column(children: [
      Padding(
        padding: EdgeInsets.fromLTRB(_gutter - CvSpace.s2, CvSpace.s1, _gutter, CvSpace.s1),
        child: Row(children: [
          CvIconButton(icon: Icons.arrow_back_rounded, tooltip: tr('Retour'), round: false, onPressed: () => setState(() => _devSel = null)),
          const SizedBox(width: CvSpace.s1),
          Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f))),
        ]),
      ),
      // ListView.builder (paresseux) : un artiste peut avoir des centaines de titres → on
      // ne construit QUE les lignes visibles (l'en-tête = index 0).
      Expanded(child: ListView.builder(
        padding: EdgeInsets.fromLTRB(_gutter - CvSpace.s2, CvSpace.s1, _gutter - CvSpace.s2, shellBottomInset(context)),
        itemCount: tracks.length + 1,
        itemBuilder: (c, idx) {
          if (idx == 0) {
            return _readable(Padding(
              padding: const EdgeInsets.fromLTRB(CvSpace.s2, 0, CvSpace.s2, CvSpace.s4),
              child: Row(children: [
                ClipRRect(borderRadius: BorderRadius.circular(isAlbum ? CvRadius.card(f) : 999),
                    child: SizedBox(width: 104, height: 104, child: _coverImage(tracks.first.toPlayMap(), 34, seed: name))),
                const SizedBox(width: CvSpace.s4),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
                  if (subtitle.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2),
                      child: Text(subtitle, style: CvType.bodySm(f).copyWith(color: CvColors.text2))),
                  const SizedBox(height: CvSpace.s3),
                  Row(children: [
                    CvButton.play(label: tr('Lire'), autofocus: f.isTv, onPressed: () => _playDevice(tracks, 0)),
                    const SizedBox(width: CvSpace.s2),
                    CvIconButton(icon: Icons.shuffle_rounded, tooltip: tr('Aléatoire'), onPressed: () => _shuffleDevice(tracks)),
                  ]),
                ])),
              ]),
            ));
          }
          return _readable(_deviceTrackRow(tracks[idx - 1], tracks, idx - 1));
        },
      )),
    ]);
  }

  List<LocalTrack> _deviceFilteredTracks(LocalMusic lm) {
    final q = _devQ.toLowerCase().trim();
    if (q.isEmpty) return lm.tracks;
    return lm.tracks.where((t) =>
        t.title.toLowerCase().contains(q) ||
        t.artist.toLowerCase().contains(q) ||
        t.album.toLowerCase().contains(q)).toList();
  }

  void _playDevice(List<LocalTrack> list, int i) {
    if (list.isEmpty) return;
    _mc.play([for (final t in list) t.toPlayMap()], i);
  }

  void _shuffleDevice(List<LocalTrack> list) {
    if (list.isEmpty) return;
    final maps = [for (final t in list) t.toPlayMap()]..shuffle();
    _mc.play(maps, 0);
  }

  // Appui long / ⋮ sur un titre local : lire + infos (format, durée, chemin).
  void _deviceTrackSheet(LocalTrack lt) {
    final fmt = lt.mime.split('/').last.toUpperCase();
    _cvMenuSheet(context,
        title: lt.title,
        subtitle: '${lt.artist}${lt.album.isNotEmpty && lt.album != 'Inconnu' ? ' · ${lt.album}' : ''}',
        leading: _coverImage(lt.toPlayMap(), 18),
        rows: (ctx) => [
              _cvMenuRow(Icons.play_arrow_rounded, tr('Lire'), () { Navigator.pop(ctx); _mc.play([lt.toPlayMap()], 0); }),
              CvSettingTile(
                icon: Icons.info_outline_rounded,
                title: '$fmt · ${_fmt(lt.durationSec.toDouble())}${lt.year > 0 ? ' · ${lt.year}' : ''}',
                subtitle: lt.path,
              ),
            ]);
  }

  // ── ACCUEIL façon Spotify ────────────────────────────────────────────────────
  Future<void> _playMix(String kind, String value, {bool shuffle = false}) async {
    final trk = await _api.musicMix(kind, value: value);
    if (!mounted) return;
    if (trk.isNotEmpty) {
      final l = List<dynamic>.from(trk);
      if (shuffle) l.shuffle();
      _mc.play(l, 0);
    } else {
      _toast(tr('Mix indisponible pour le moment'));
    }
  }

  // ── PALMARÈS : ouvre la page (playlist de ~50 titres) ─────────────────────────
  Future<void> _openChart(String key, String name) async {
    setState(() { _mode = 'chart'; _title = name; _chartData = {}; });
    final d = await _api.musicChart(key);
    if (!mounted) return;
    setState(() => _chartData = d);
  }

  // titres POSSÉDÉS d'un palmarès → objets jouables (id + pochette locale)
  List<Map<String, dynamic>> _ownedOf(List entries) => [
        for (final e in entries)
          if (e is Map && e['in_library'] == true)
            {'id': '${e['id']}', 'title': '${e['title']}', 'artist': '${e['artist'] ?? ''}',
             'cover_id': '${e['cover_id'] ?? ''}', 'has_cover': ('${e['cover_id'] ?? ''}').isNotEmpty ? 1 : 0}
      ];

  Future<void> _playChart(String key) async {
    final d = await _api.musicChart(key);
    if (!mounted) return;
    final owned = _ownedOf((d['entries'] as List?) ?? const []);
    if (owned.isNotEmpty) { _mc.play(owned, 0); } else { _toast(tr('Aucun titre de ce palmarès dans ta bibliothèque')); }
  }

  static const _days = ['LUNDI', 'MARDI', 'MERCREDI', 'JEUDI', 'VENDREDI', 'SAMEDI', 'DIMANCHE'];
  static const _months = ['JANVIER', 'FÉVRIER', 'MARS', 'AVRIL', 'MAI', 'JUIN', 'JUILLET', 'AOÛT',
    'SEPTEMBRE', 'OCTOBRE', 'NOVEMBRE', 'DÉCEMBRE'];

  Widget _homeView() {
    final f = _f;
    final h = _home;
    // Réponse vide = serveur injoignable (musicHome avale l'erreur) → on le DIT.
    if (h.isEmpty) {
      return CvError(title: tr('Accueil indisponible'), message: tr("L'accueil Musique n'a pas pu être chargé."), onRetry: _retry);
    }
    final recent = (h['recent'] as List?) ?? const [];
    final mixes = (h['mixes'] as List?) ?? const [];
    final topArtists = (h['top_artists'] as List?) ?? const [];
    final recentlyAdded = (h['recently_added'] as List?) ?? const [];
    final discover = (h['discover'] as List?) ?? const [];
    final playlists = (h['playlists'] as List?) ?? const [];
    final genreMixes = (h['genre_mixes'] as List?) ?? const [];      // v2.48+
    final dailyMixes = (h['daily_mixes'] as List?) ?? const [];      // Daily Mix 1-5 (stables 24h)
    final decadeMixes = (h['decade_mixes'] as List?) ?? const [];
    final mostPlayed = (h['most_played'] as List?) ?? const [];
    final favorites = (h['favorites'] as List?) ?? const [];
    final forgotten = (h['forgotten'] as List?) ?? const [];
    final stats = Map<String, dynamic>.from((h['stats'] as Map?) ?? const {});
    if (mixes.isEmpty && recent.isEmpty && recentlyAdded.isEmpty && discover.isEmpty) return _empty();
    final mixOfDay = dailyMixes.isNotEmpty ? Map<String, dynamic>.from(dailyMixes.first as Map)
        : (mixes.isNotEmpty ? Map<String, dynamic>.from(mixes.first as Map) : null);
    // Ligne de chiffres de la semaine (écoutes · temps · artiste n° 1).
    final plays = (stats['plays'] is num) ? (stats['plays'] as num).toInt() : 0;
    final minutes = (stats['minutes'] is num) ? (stats['minutes'] as num).toInt() : 0;
    final statsLine = plays <= 0 ? '' : [
      tr('{n} écoutes cette semaine', {'n': plays}),
      if (minutes >= 5) minutes >= 60 ? tr('{h} h {m} min', {'h': minutes ~/ 60, 'm': minutes % 60}) : '$minutes min',
      if ('${stats['top_artist'] ?? ''}'.isNotEmpty) tr('n° 1 : {name}', {'name': stats['top_artist']}),
    ].join(' · ');
    final greeting = '${h['greeting'] ?? tr('Bonjour')}${(h['name'] ?? '').toString().isNotEmpty ? ', ${h['name']}' : ''}';
    Widget section(String title, Widget row) => Column(crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [CvSectionTitle(title, padding: const EdgeInsets.only(top: CvSpace.s6, bottom: 0)), row]);
    return RefreshIndicator(
      color: CvColors.accent, backgroundColor: CvColors.surface2,
      onRefresh: () async { final nh = await _api.musicHome(); if (mounted && nh.isNotEmpty) setState(() => _home = nh); },
      child: ListView(padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s2, _gutter, shellBottomInset(context)), children: [
        _homeBanner(greeting, statsLine, mixOfDay, recent, f),
        const SizedBox(height: CvSpace.s5),
        _quickGrid(recent),
        if (mixes.isNotEmpty) section(tr('Tes mix'), _mixRow(mixes)),
        if (dailyMixes.isNotEmpty) section(tr('Tes Daily Mix'), _mixRow(dailyMixes)),
        if (_charts.isNotEmpty) section(tr('Palmarès du monde'), _chartsRow(_charts)),
        if (mostPlayed.isNotEmpty) section(tr('En boucle en ce moment'), _trackCardRow(mostPlayed)),
        if (recent.isNotEmpty) section(tr('Récemment écouté'), _trackCardRow(recent)),
        if (topArtists.isNotEmpty) section(tr('Tes artistes'), _artistCircleRow(topArtists)),
        if (playlists.isNotEmpty) section(tr('Tes playlists'), _albumLikeRow(playlists, isPlaylist: true)),
        if (favorites.isNotEmpty) section(tr('Tes coups de cœur'), _trackCardRow(favorites)),
        if (recentlyAdded.isNotEmpty) section(tr('Ajoutés récemment'), _albumLikeRow(recentlyAdded)),
        if (genreMixes.isNotEmpty) section(tr('Explorer · par genre'), _mixRow(genreMixes)),
        if (decadeMixes.isNotEmpty) section(tr('Explorer · voyage dans le temps'), _mixRow(decadeMixes)),
        if (forgotten.isNotEmpty) section(tr('À redécouvrir'), _trackCardRow(forgotten)),
        if (discover.isNotEmpty) section(tr('À découvrir'), _albumLikeRow(discover)),
      ]),
    );
  }

  // Bandeau d'accueil (DESIGN_SYSTEM §6.20) : carte « Mix du jour » (verre peint).
  Widget _homeBanner(String greeting, String statsLine, Map<String, dynamic>? mix, List recent, CvFormat f) {
    final now = DateTime.now();
    final kicker = CvLang.isEn
        ? 'MIX OF THE DAY · ${cvWeekdayName(now.weekday).toUpperCase()}, ${cvMonthName(now.month).toUpperCase()} ${now.day}'
        : 'MIX DU JOUR · ${_days[now.weekday - 1]} ${now.day} ${_months[now.month - 1]}';
    final covs = <String>[
      ...((mix?['covers'] as List?) ?? const []).map((e) => _api.musicCoverUrl('$e')),
      for (final t in recent.take(3))
        _api.musicCoverUrl('${(t as Map)['has_cover'] == 1 ? t['id'] : (t['cover_id'] ?? t['id'])}'),
    ].where((u) => u.isNotEmpty).take(3).toList();
    // Éventail réduit quand l'écran est étroit (TV 960 dp, tablette portrait) : les deux
    // boutons [Lecture] [Aléatoire] restent sur UNE ligne. (Pas de LayoutBuilder ici :
    // la rangée est sous IntrinsicHeight, qui l'interdit.)
    final fanSide = MediaQuery.sizeOf(context).width >= 1100 ? (f.isTv ? 132.0 : 112.0) : 88.0;
    final mixCard = Container(
      padding: EdgeInsets.all(CvSpace.padInner(f) + CvSpace.s1),
      decoration: CvDecorations.painted(radius: CvRadius.lg),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(kicker, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.overline(f).copyWith(color: CvColors.gold)),
          const SizedBox(height: CvSpace.s2),
          Text(greeting, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
          if (statsLine.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s1),
            Text(statsLine, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
          ],
          const SizedBox(height: CvSpace.s4),
          Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
            CvButton.play(
              label: tr('Lecture'),
              onPressed: mix != null
                  ? () => _playMix('${mix['kind']}', '${mix['value']}')
                  : (recent.isNotEmpty ? () => _mc.play(recent, 0) : null),
            ),
            CvButton.secondary(
              label: tr('Aléatoire'),
              icon: Icons.shuffle_rounded,
              onPressed: mix != null
                  ? () => _playMix('${mix['kind']}', '${mix['value']}', shuffle: true)
                  : (recent.isNotEmpty ? () { final l = List<dynamic>.from(recent)..shuffle(); _mc.play(l, 0); } : null),
            ),
          ]),
        ])),
        if (covs.isNotEmpty && !f.isPhone) ...[
          const SizedBox(width: CvSpace.s4),
          _coverFan(covs, fanSide),
        ],
      ]),
    );
    return mixCard;
  }

  // Éventail de 3 pochettes (Mix du jour).
  Widget _coverFan(List<String> urls, double side) => SizedBox(
        width: side + (urls.length - 1) * side * 0.28,
        height: side,
        child: Stack(children: [
          for (var i = urls.length - 1; i >= 0; i--)
            Positioned(
              left: i * side * 0.28,
              child: Transform.rotate(
                angle: (i - 1) * 0.06,
                child: Container(
                  width: side, height: side,
                  decoration: BoxDecoration(borderRadius: CvRadius.brSm, boxShadow: CvShadows.e2),
                  child: ClipRRect(
                    borderRadius: CvRadius.brSm,
                    child: CachedNetworkImage(imageUrl: urls[i], fit: BoxFit.cover,
                        memCacheWidth: decodeCap(context, side),
                        errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface2)),
                  ),
                ),
              ),
            ),
        ]),
      );

  // Accès rapide (DESIGN_SYSTEM §6.20) : « Titres likés » en PREMIÈRE tuile, puis les
  // derniers titres écoutés ; 2 colonnes (téléphone), 3 (tablette), 4 (TV).
  Widget _quickGrid(List recent) {
    final f = _f;
    final tiles = <Widget>[
      _quickTile(
        art: const ColoredBox(color: CvColors.accentSoft,
            child: Center(child: Icon(Icons.favorite_rounded, color: CvColors.accent, size: CvSizes.iconLg))),
        title: tr('Titres likés'),
        onTap: _openLiked,
      ),
      for (var i = 0; i < recent.length && i < 7; i++)
        Builder(builder: (_) {
          final t = Map<String, dynamic>.from(recent[i] as Map);
          final cov = '${t['has_cover'] == 1 ? t['id'] : (t['cover_id'] ?? t['id'])}';
          return _quickTile(art: _cover(cov, 18, seed: '${t['title']}'), title: '${t['title']}',
              onTap: () => _mc.play(recent, i));
        }),
    ];
    final cols = f.isTv ? 4 : (f.isTablet ? 3 : 2);
    final shown = tiles.take(f.isPhone ? 6 : cols * 2).toList();
    return LayoutBuilder(builder: (context, c) {
      final gap = CvSpace.cardGap(f);
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(spacing: gap, runSpacing: gap, children: [for (final t in shown) SizedBox(width: w, child: t)]);
    });
  }

  Widget _quickTile({required Widget art, required String title, required VoidCallback onTap}) {
    final f = _f;
    final h = f.isTv ? 72.0 : 56.0;
    return CvFocusable(
      onTap: onTap,
      radius: CvRadius.sm,
      focusScale: CvFocusStyle.controlScaleFor(context),
      semanticLabel: title,
      child: ClipRRect(
        borderRadius: CvRadius.brSm,
        child: Container(
          height: h,
          color: CvColors.surface2,
          child: Row(children: [
            SizedBox(width: h, height: h, child: art),
            const SizedBox(width: CvSpace.s3),
            Expanded(child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.label(f))),
            const SizedBox(width: CvSpace.s2),
          ]),
        ),
      ),
    );
  }

  Widget _mixRow(List mixes) => _tileRow(mixes, 150.0 * _r.tileScale, (m) {
        // mosaïque de pochettes (covers = ids locaux, v2.48+) sinon pochette simple
        final covs = ((m['covers'] as List?) ?? const [])
            .map((e) => _api.musicCoverUrl('$e')).where((u) => u.isNotEmpty).toList();
        return _squareTile(
          art: covs.length >= 2 ? _mosaic(covs) : _cover('${m['cover_id'] ?? ''}', 40, seed: '${m['title']}'),
          title: '${m['title']}',
          subtitle: '${m['subtitle'] ?? ''}',
          onTap: () => _playMix('${m['kind']}', '${m['value']}'),
        );
      });

  // Mosaïque 2×2 de pochettes (URLs Deezer externes) pour une carte/​en-tête de palmarès
  Widget _mosaic(List<String> covers) {
    final cs = covers.where((u) => u.isNotEmpty).take(4).toList();
    if (cs.isEmpty) return const ColoredBox(color: CvColors.surface2);
    Widget img(String u) => LayoutBuilder(builder: (ctx, cons) => CachedNetworkImage(imageUrl: u, fit: BoxFit.cover,
        memCacheWidth: decodeCap(ctx, cons.hasBoundedWidth ? cons.maxWidth : 120),   // cellule mosaïque × densité (net sur haute densité)
        placeholder: (a, b) => const ColoredBox(color: CvColors.surface2), errorWidget: (a, b, e) => const ColoredBox(color: CvColors.surface2)));
    if (cs.length == 1) return img(cs[0]);
    final four = <String>[for (var i = 0; i < 4; i++) cs[i % cs.length]];   // complète à 4 en cyclant
    return GridView.count(crossAxisCount: 2, physics: const NeverScrollableScrollPhysics(),
        children: four.map(img).toList());
  }

  Widget _chartsRow(List charts) => _tileRow(charts, 150.0 * _r.tileScale, (ch) {
        final covers = ((ch['covers'] as List?) ?? const []).map((e) => '$e').toList();
        return _squareTile(
          art: _mosaic(covers),
          title: '${ch['name']}',
          subtitle: '${ch['subtitle'] ?? ''}',
          onTap: () => _openChart('${ch['key']}', '${ch['name']}'),
          overlay: Positioned(
            right: CvSpace.s2, bottom: CvSpace.s2,
            child: CvIconButton(icon: Icons.play_arrow_rounded, tooltip: tr('Lire le palmarès'), size: CvButtonSize.sm,
                onPressed: () => _playChart('${ch['key']}')),
          ),
        );
      });

  Widget _trackCardRow(List recent) => _tileRow(recent, 130.0 * _r.tileScale, (t) {
        final i = recent.indexWhere((e) => (e as Map)['id'] == t['id']);
        return _squareTile(
          art: _cover('${t['has_cover'] == 1 ? t['id'] : (t['cover_id'] ?? t['id'])}', 36, seed: '${t['title']}${t['artist'] ?? ''}'),
          title: '${t['title']}',
          subtitle: '${t['artist'] ?? ''}',
          onTap: () => _mc.play(recent, i < 0 ? 0 : i),
          onLongPress: () => _trackSheet(t, recent, i < 0 ? 0 : i),
        );
      });

  Widget _artistCircleRow(List artists) => _tileRow(artists, 124.0 * _r.tileScale, (a) => _squareTile(
        circle: true,
        art: _artistCover('${a['name']}', '${a['cover_id'] ?? ''}', 34),
        title: '${a['name']}',
        subtitle: tr('Artiste'),
        onTap: () => _openArtist('${a['name']}'),
      ));

  Widget _albumLikeRow(List items, {bool isPlaylist = false}) => _tileRow(items, 130.0 * _r.tileScale, (a) => _squareTile(
        art: _cover('${a['cover_id'] ?? ''}', 36, seed: '${isPlaylist ? a['name'] : '${a['album']}${a['artist'] ?? ''}'}'),
        title: isPlaylist ? '${a['name']}' : '${a['album']}',
        subtitle: isPlaylist ? trn((a['count'] ?? 0) as num, '{n} titre', '{n} titres', {'n': a['count']}) : '${a['artist'] ?? ''}',
        onTap: () { if (isPlaylist) { _openPlaylist(a['id'] as int, 'music', '${a['name']}'); } else { _openAlbum(a); } },
      ));

  // ── PAGE PALMARÈS : en-tête + « Tout lire » + liste des ~50 titres (playlist auto) ──
  Widget _chartDetail() {
    final f = _f;
    final d = _chartData;
    final entries = (d['entries'] as List?) ?? const [];
    if (entries.isEmpty) {
      return Column(children: [
        _backRow(_title),
        Expanded(child: Padding(padding: EdgeInsets.symmetric(horizontal: _gutter),
            child: const SingleChildScrollView(child: CvSkeletonList(rows: 8)))),
      ]);
    }
    final owned = _ownedOf(entries);
    final covers = [for (final e in entries) if (e is Map) '${e['cover_url'] ?? ''}'].where((u) => u.isNotEmpty).toList();
    final cs = f.isTv ? 168.0 : (f.isTablet ? 148.0 : 120.0);
    return _readable(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _backRow(_title),
      Expanded(child: ListView(padding: EdgeInsets.fromLTRB(_gutter, 0, _gutter, shellBottomInset(context)), children: [
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          ClipRRect(borderRadius: CvRadius.brCard(f), child: SizedBox(width: cs, height: cs, child: _mosaic(covers))),
          const SizedBox(width: CvSpace.s4),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(tr('PALMARÈS'), style: CvType.overline(f).copyWith(color: CvColors.gold)),
            const SizedBox(height: CvSpace.s1),
            Text('${d['name'] ?? _title}', maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
            const SizedBox(height: CvSpace.s1),
            Text(tr('{n} titres · {m} dans ta bibliothèque', {'n': entries.length, 'm': owned.length}),
                style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
          ])),
        ]),
        const SizedBox(height: CvSpace.s4),
        Align(
          alignment: Alignment.centerLeft,
          child: CvButton.play(
            label: tr('Tout lire'),
            autofocus: f.isTv,
            onPressed: owned.isEmpty ? null : () => _mc.play(owned, 0),
            disabledReason: tr('Aucun titre dans ta bibliothèque'),
          ),
        ),
        const SizedBox(height: CvSpace.s4),
        for (var i = 0; i < entries.length; i++) _chartRow(Map<String, dynamic>.from(entries[i] as Map), owned),
      ])),
    ]));
  }

  Widget _chartRow(Map<String, dynamic> e, List<Map<String, dynamic>> owned) {
    final f = _f;
    final lib = e['in_library'] == true;
    final coverId = '${e['cover_id'] ?? ''}';
    final coverUrl = '${e['cover_url'] ?? ''}';
    return CvListRow(
      radius: CvRadius.sm,
      padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s1),
      onTap: () {
        if (lib) {
          final idx = owned.indexWhere((x) => x['id'] == '${e['id']}');
          _mc.play(owned, idx < 0 ? 0 : idx);
        } else {
          _toast(tr('Ce titre n\'est pas dans ta bibliothèque'));
        }
      },
      leading: Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(width: 28, child: Text('${e['rank']}', textAlign: TextAlign.center,
            style: CvType.label(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular))),
        const SizedBox(width: CvSpace.s2),
        ClipRRect(borderRadius: CvRadius.brSm, child: SizedBox(width: 48, height: 48,
            child: coverId.isNotEmpty ? _cover(coverId, 14, seed: '${e['title']}${e['artist']}')
                : (coverUrl.isNotEmpty ? _mosaic([coverUrl]) : _phGrad('${e['title']}${e['artist']}', 14)))),
      ]),
      title: '${e['title']}',
      titleWidget: Text('${e['title']}', maxLines: 1, overflow: TextOverflow.ellipsis,
          style: CvType.body(f).copyWith(fontWeight: FontWeight.w600, color: lib ? CvColors.text1 : CvColors.text2, height: 1.25)),
      subtitle: '${e['artist'] ?? ''}',
      trailing: lib
          ? CvIconButton(icon: Icons.playlist_add_rounded, tooltip: tr('Ajouter à une playlist'), round: false,
              onPressed: () => _pickPlaylist('${e['id']}', 'music'))
          : Padding(padding: const EdgeInsets.only(right: CvSpace.s2), child: CvStatusPill(tr('À découvrir'))),
    );
  }

  // ── CATALOGUE « Titres » : recherche surlignée + tri + filtres + vues ─────────
  Future<void> _catReload() async {
    setState(() { _catOffset = 0; _catTracks = []; _catDone = false; _catLoading = false; });
    await _catFetch();
  }

  Future<void> _catFetch() async {
    if (_catLoading || _catDone) return;
    setState(() => _catLoading = true);
    final r = await _api.musicCatalog(q: _catQ, sort: _catSort, order: _catOrder, genre: _catGenre,
        lrc: _catLrc, letter: _catLetter, limit: 100, offset: _catOffset);
    if (!mounted) return;
    final got = (r['tracks'] as List?) ?? const [];
    setState(() {
      if (_catOffset == 0) {
        _catTracks = List.from(got);
        _catFacets = Map<String, dynamic>.from(r['facets'] ?? {});
        _catTotal = (r['total'] ?? 0) as int;
      } else {
        _catTracks = [..._catTracks, ...got];
      }
      _catOffset = _catTracks.length;
      _catDone = got.isEmpty || _catOffset >= _catTotal;
      _catLoading = false;
    });
  }

  Widget _catalogView() {
    final f = _f;
    final azOn = _catSort == 'title' || _catSort == 'artist' || _catSort == 'album';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _catToolbar(),
      if (azOn) _catAZ(),
      Padding(padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s1, _gutter, CvSpace.s1),
          child: Text(trn(_catTotal, '{n} titre', '{n} titres'), style: CvType.caption(f).copyWith(color: CvColors.text2))),
      Expanded(child: _catTracks.isEmpty
          ? (_catLoading
              ? Padding(padding: EdgeInsets.symmetric(horizontal: _gutter), child: const SingleChildScrollView(child: CvSkeletonList(rows: 8)))
              : CvEmpty(icon: Icons.search_off_rounded, title: tr('Aucun titre pour ces filtres'),
                  actionLabel: tr('Effacer les filtres'), onAction: _catClearFilters))
          : (_catView == 'grid' ? _catGridView() : _catListView())),
    ]);
  }

  void _catClearFilters() {
    setState(() { _catGenre = ''; _catLrc = false; _catLetter = ''; _catQ = ''; _q = ''; });
    _searchCtrl.clear();
    _catReload();
  }

  static const _catSorts = {'title': 'Titre', 'artist': 'Artiste', 'album': 'Album', 'added': 'Récents', 'duration': 'Durée', 'plays': 'Les plus écoutés'};

  // Barre d'outils (48 dp partout — APK-SEC-24) : tri (menu), ordre, vues ; puis filtres.
  Widget _catToolbar() {
    final f = _f;
    final genres = (_catFacets['genres'] as List?) ?? const [];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: EdgeInsets.fromLTRB(_gutter, 0, _gutter - CvSpace.s2, 0), child: Row(children: [
        Builder(builder: (anchor) => CvButton.secondary(
          label: tr(_catSorts[_catSort] ?? 'Trier'),
          icon: Icons.sort_rounded,
          size: CvButtonSize.sm,
          onPressed: () async {
            final pick = await CvMenu.show<String>(anchor, title: tr('Trier par'), selected: _catSort,
                items: [for (final e in _catSorts.entries) CvMenuItem(e.key, tr(e.value))]);
            if (pick == null || !mounted) return;
            setState(() { _catSort = pick.value; _catLetter = ''; if (_catView == 'rank' && pick.value != 'plays') _catView = 'list'; });
            _catReload();
          },
        )),
        CvIconButton(
          icon: _catOrder == 'asc' ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
          tooltip: _catOrder == 'asc' ? tr('Ordre croissant') : tr('Ordre décroissant'),
          round: false,
          onPressed: () { setState(() => _catOrder = _catOrder == 'asc' ? 'desc' : 'asc'); _catReload(); },
        ),
        const Spacer(),
        _catViewBtn(Icons.format_list_bulleted_rounded, 'list', tr('Liste')),
        _catViewBtn(Icons.grid_view_rounded, 'grid', tr('Grille')),
        _catViewBtn(Icons.leaderboard_rounded, 'rank', tr('Classement')),
      ])),
      SizedBox(
        height: CvSizes.chipHeight(f) + CvSpace.s4,
        child: ListView(scrollDirection: Axis.horizontal, clipBehavior: Clip.none,
            padding: EdgeInsets.symmetric(horizontal: _gutter, vertical: CvSpace.s2), children: [
          CvChip(label: tr('Paroles'), icon: Icons.mic_rounded, selected: _catLrc,
              onSelected: (_) { setState(() => _catLrc = !_catLrc); _catReload(); }),
          for (final g in genres.map((e) => Map<String, dynamic>.from(e as Map))) ...[
            const SizedBox(width: CvSpace.s2),
            CvChip(label: '${g['name']}', selected: _catGenre == '${g['name']}',
                onSelected: (_) { setState(() { _catGenre = _catGenre == '${g['name']}' ? '' : '${g['name']}'; _catLetter = ''; }); _catReload(); }),
          ],
        ]),
      ),
    ]);
  }

  Widget _catViewBtn(IconData ic, String v, String label) => CvIconButton(
        icon: ic,
        tooltip: label,
        round: false,
        toggled: _catView == v,
        toggledColor: CvColors.accent,
        onPressed: () {
          if (v == _catView) return;
          final needReload = v == 'rank' && _catSort != 'plays';
          setState(() { _catView = v; if (v == 'rank') { _catSort = 'plays'; _catOrder = 'desc'; } });
          if (needReload) _catReload();
        },
      );

  // Index A-Z : cibles de 48 dp (56 sur TV), focalisables.
  Widget _catAZ() {
    final f = _f;
    final present = Set<String>.from(((_catFacets['letters'] as List?) ?? const []).map((e) => '$e'));
    final letters = [...'ABCDEFGHIJKLMNOPQRSTUVWXYZ'.split(''), '#'];
    final side = CvSizes.hitMin(f);
    return SizedBox(
      height: side + CvSpace.s2,
      child: ListView(scrollDirection: Axis.horizontal, clipBehavior: Clip.none,
          padding: EdgeInsets.symmetric(horizontal: _gutter - CvSpace.s2, vertical: CvSpace.s1), children: [
        for (final L in letters)
          CvFocusable(
            onTap: present.contains(L) ? () { setState(() => _catLetter = _catLetter == L ? '' : L); _catReload(); } : null,
            radius: CvRadius.sm,
            focusScale: CvFocusStyle.controlScaleFor(context),
            semanticLabel: tr('Lettre {l}', {'l': L}),
            child: Container(
              width: side * 0.84, height: side,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: _catLetter == L ? CvColors.cta : Colors.transparent, borderRadius: CvRadius.brSm),
              child: Text(L, style: CvType.label(f).copyWith(
                  color: _catLetter == L ? CvColors.ctaInk : (present.contains(L) ? CvColors.text2 : CvColors.textDisabled))),
            ),
          ),
      ]),
    );
  }

  Widget _catListView() => _readable(ListView.builder(
        controller: _catScroll,
        padding: EdgeInsets.fromLTRB(_gutter - CvSpace.s2, 0, _gutter - CvSpace.s2, shellBottomInset(context)),
        itemCount: _catTracks.length + (_catDone ? 0 : 1),
        itemBuilder: (c, i) {
          if (i >= _catTracks.length) {
            return const Padding(padding: EdgeInsets.symmetric(horizontal: CvSpace.s2), child: CvSkeletonList(rows: 2));
          }
          return _catRow(Map<String, dynamic>.from(_catTracks[i] as Map), i);
        },
      ));

  Widget _catGridView() => GridView.builder(
        controller: _catScroll,
        padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s1, _gutter, shellBottomInset(context)),
        gridDelegate: _r.grid(130, ratio: 0.70, gap: CvSpace.cardGap(_f), runGap: CvSpace.s4),
        itemCount: _catTracks.length,
        itemBuilder: (c, i) {
          final t = Map<String, dynamic>.from(_catTracks[i] as Map);
          final cov = '${t['has_cover'] == 1 ? t['id'] : (t['cover_id'] ?? t['id'])}';
          return _squareTile(
            art: _cover(cov, 36, seed: '${t['title']}${t['artist'] ?? ''}'),
            title: '${t['title']}', subtitle: '${t['artist'] ?? ''}',
            onTap: () => _mc.play(_catTracks, i),
            onLongPress: () => _trackSheet(t, _catTracks, i),   // appui long → menu
          );
        },
      );

  // Ligne du catalogue : surlignage « en lecture » via currentIdN (APK-SEC-08), ⋮ 48 dp.
  Widget _catRow(Map<String, dynamic> t, int i) {
    final plays = (t['plays'] is num) ? (t['plays'] as num).toInt() : 0;
    return _musicRow(t, i, _catTracks,
        number: _catView == 'rank' ? i + 1 : null,
        hl: _catQ,
        extraMeta: _catSort == 'plays' && plays > 0 ? trn(plays, '{n} écoute', '{n} écoutes') : null);
  }

  // Texte avec surlignage de la partie recherchée (façon catalogue).
  Widget _hlText(String text, String q, TextStyle base, {int maxLines = 1}) {
    q = q.trim();
    final lower = text.toLowerCase(), lq = q.toLowerCase();
    if (q.isEmpty || !lower.contains(lq)) return Text(text, maxLines: maxLines, overflow: TextOverflow.ellipsis, style: base);
    final spans = <TextSpan>[];
    int start = 0;
    while (true) {
      final idx = lower.indexOf(lq, start);
      if (idx < 0) { spans.add(TextSpan(text: text.substring(start))); break; }
      if (idx > start) spans.add(TextSpan(text: text.substring(start, idx)));
      spans.add(TextSpan(text: text.substring(idx, idx + q.length), style: const TextStyle(color: CvColors.accent, fontWeight: FontWeight.w700)));
      start = idx + q.length;
    }
    return Text.rich(TextSpan(style: base, children: spans), maxLines: maxLines, overflow: TextOverflow.ellipsis);
  }

  Widget _clipsView() => Column(children: [_clipSubNav(), Expanded(child: _clipsBody())]);

  Widget _clipSubNav() => Padding(
        padding: EdgeInsets.fromLTRB(_gutter, 0, _gutter - CvSpace.s2, CvSpace.s2),
        child: Row(children: [
          Expanded(
            child: CvSegmented<int>(
              // « À télécharger » (C-S1) : seulement quand le serveur a la fonction.
              segments: [
                CvSegment(0, tr('Clips')),
                if (_sugSupported == true) CvSegment(3, tr('À télécharger')),
                CvSegment(1, tr('Playlists')),
                CvSegment(2, tr('Demandes')),
              ],
              selected: _vsub,
              onChanged: _selectClipSub,
            ),
          ),
          CvButton.ghost(label: tr('Demander'), icon: Icons.add_comment_outlined, size: CvButtonSize.sm, onPressed: _askRequest),
        ]),
      );

  void _selectClipSub(int i) {
    setState(() { _vsub = i; _vmode = 'artists'; });
    _loadTab();
  }

  // Tuile de clip 16:9 focalisable + légende ; appui long (ou OK long / Menu) = menu.
  Widget _clipTile({required Widget thumb, required String title, String? subtitle, required VoidCallback onTap,
      Widget? overlay, VoidCallback? onLongPress}) {
    final f = _f;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AspectRatio(
        aspectRatio: 16 / 9,
        child: CvFocusable(
          onTap: onTap,
          onLongPress: onLongPress,
          radius: CvRadius.card(f),
          semanticLabel: title,
          child: ClipRRect(
            borderRadius: CvRadius.brCard(f),
            child: Stack(fit: StackFit.expand, children: [thumb, if (overlay != null) overlay]),
          ),
        ),
      ),
      const SizedBox(height: CvSpace.s2),
      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.label(f)),
      if (subtitle != null && subtitle.isNotEmpty)
        Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text2)),
    ]);
  }

  Widget _clipsBody() {
    final f = _f;
    if (_loading) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: _gutter),
        child: Column(children: [
          for (var r = 0; r < 2; r++) Padding(
            padding: const EdgeInsets.only(bottom: CvSpace.s10),
            child: Row(children: [
              for (var i = 0; i < (f.isPhone ? 2 : 4); i++) ...[
                if (i > 0) SizedBox(width: CvSpace.cardGap(f)),
                const Expanded(child: CvSkeleton.landscape()),
              ],
            ]),
          ),
        ]),
      );
    }
    if (_vsub == 1) return _playlistsView('video');
    if (_vsub == 2) return _requestsView();
    if (_vsub == 3) {
      return ClipSuggestPage(ctl: _sug, gutter: _gutter, bottom: shellBottomInset(context), onPlay: _playClip);
    }
    if (_vmode == 'videos') {
      final head = Padding(padding: EdgeInsets.fromLTRB(_gutter - CvSpace.s2, 0, _gutter, CvSpace.s1), child: Row(children: [
        CvIconButton(icon: Icons.arrow_back_rounded, tooltip: tr('Retour aux artistes'), round: false,
            onPressed: () { setState(() => _vmode = 'artists'); _loadTab(); }),
        const SizedBox(width: CvSpace.s1),
        Expanded(child: Text(_vArtist.isEmpty ? tr('Résultats') : _vArtist, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: CvType.titleLg(f))),
      ]));
      if (_vArtist.isEmpty) {
        // Résultats de recherche : la grille seule.
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          head,
          Expanded(child: _videos.isEmpty
              ? CvEmpty(icon: Icons.music_video_outlined, title: tr('Aucun clip'))
              : _videoGrid(_videos, bottom: shellBottomInset(context))),
        ]);
      }
      // Clips d'un artiste + SES clips à télécharger (C-S1, `?artist=` : le serveur
      // cherche alors ses clips en priorité) ; la rangée n'apparaît que s'il y en a.
      final n = _videos.length;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        head,
        Expanded(child: CustomScrollView(slivers: [
          SliverToBoxAdapter(child: ClipSuggestRail(
            ctl: _sug,
            artist: _vArtist,
            gutter: _gutter,
            onPlay: _playClip,
            title: tr('À télécharger'),
            max: 30,
            footer: n == 0
                ? null
                : Padding(
                    padding: EdgeInsets.symmetric(horizontal: _gutter),
                    child: CvSectionTitle(tr('Dans tes clips'), subtitle: trn(n, '{n} clip', '{n} clips'),
                        padding: const EdgeInsets.only(top: CvSpace.s4, bottom: CvSpace.s2)),
                  ),
          )),
          if (n == 0)
            SliverFillRemaining(
              hasScrollBody: false,
              child: CvEmpty(icon: Icons.music_video_outlined, title: tr('Aucun clip')),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(_gutter, 0, _gutter, shellBottomInset(context)),
              sliver: SliverGrid(
                gridDelegate: _r.grid(195, ratio: 1.18, gap: CvSpace.cardGap(f), runGap: CvSpace.s4),
                delegate: SliverChildBuilderDelegate((c, i) => _videoItem(_videos, i), childCount: n),
              ),
            ),
        ])),
      ]);
    }
    if (_vArtists.isEmpty && _status['video_root_ok'] == false) {
      return CvError(title: tr('Clips indisponibles'), message: tr('La bibliothèque de clips est hors ligne.'), onRetry: _retry,
          details: _isAdmin ? tr('Dossier des clips introuvable côté serveur (video_root_ok = false).') : null);
    }
    // Rangée « À télécharger pour toi » (C-S1) au-dessus des artistes ; rien du tout quand
    // le serveur n'a pas la fonction ou n'a rien à proposer.
    final nA = _vArtists.length;
    final rail = ClipSuggestRail(
      ctl: _sug,
      gutter: _gutter,
      onPlay: _playClip,
      onSeeAll: () => _selectClipSub(3),
      footer: nA == 0
          ? null
          : Padding(
              padding: EdgeInsets.symmetric(horizontal: _gutter),
              child: CvSectionTitle(tr('Tes clips'), subtitle: trn(nA, '{n} artiste', '{n} artistes'),
                  padding: const EdgeInsets.only(top: CvSpace.s4, bottom: CvSpace.s2)),
            ),
    );
    if (_vArtists.isEmpty) {
      return CustomScrollView(slivers: [
        SliverToBoxAdapter(child: rail),
        SliverFillRemaining(
          hasScrollBody: false,
          child: CvEmpty(icon: Icons.music_video_outlined, title: tr('Aucun clip pour le moment')),
        ),
      ]);
    }
    return CustomScrollView(slivers: [
      SliverToBoxAdapter(child: rail),
      SliverPadding(
        padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s1, _gutter, shellBottomInset(context)),
        sliver: SliverGrid(
          gridDelegate: _r.grid(195, ratio: 1.18, gap: CvSpace.cardGap(f), runGap: CvSpace.s4),
          delegate: SliverChildBuilderDelegate(
            (c, i) {
              final a = Map<String, dynamic>.from(_vArtists[i] as Map);
              return _clipTile(
                thumb: _vthumb('${a['sample'] ?? ''}'),
                title: '${a['name']}',
                subtitle: trn((a['videos'] ?? 0) as num, '{n} clip', '{n} clips', {'n': a['videos']}),
                onTap: () => _openVideoArtist('${a['name']}'),
              );
            },
            childCount: _vArtists.length,
          ),
        ),
      ),
    ]);
  }

  // Grille de clips réutilisable (browse + playlist). onRemove → bouton « retirer » au lieu de « ajouter »
  // (reçoit l'`item_id` de la playlist, C1). onPlayAt → lecture EN FILE (playlist : précédent /
  // suivant, enchaînement) ; sinon le clip seul dans le lecteur vidéo.
  // bottom : dégagement bas (mini-lecteur+nav en shell ; petit sur la route playlist poussée).
  Widget _videoGrid(List<dynamic> videos, {void Function(String id)? onRemove, void Function(int i)? onPlayAt,
          double bottom = 14}) =>
      GridView.builder(
        padding: EdgeInsets.fromLTRB(_gutter, 0, _gutter, bottom),
        gridDelegate: _r.grid(195, ratio: 1.18, gap: CvSpace.cardGap(_f), runGap: CvSpace.s4),
        itemCount: videos.length,
        itemBuilder: (c, i) => _videoItem(videos, i, onRemove: onRemove, onPlayAt: onPlayAt),
      );

  // Une tuile de la grille de clips (partagée par _videoGrid et la page d'un artiste).
  Widget _videoItem(List<dynamic> videos, int i, {void Function(String id)? onRemove, void Function(int i)? onPlayAt}) {
    final v = Map<String, dynamic>.from(videos[i] as Map);
    final id = _clipId(v);
    final rid = '${v['item_id'] ?? id}';
    void play() => onPlayAt != null ? onPlayAt(i) : _playClip(v);
    return _clipTile(
      thumb: v['thumb'] != null ? _clipThumbImage(_clipThumb(v)) : _vthumb(id),
      title: '${v['title']}',
      subtitle: '${v['artist']}',
      onTap: play,
      onLongPress: () => _clipMenu(v, onPlay: play,
          onRemove: onRemove == null ? null : () async => onRemove(rid)),
      overlay: Positioned(
        top: CvSpace.s1, right: CvSpace.s1,
        child: CvIconButton(
          icon: onRemove != null ? Icons.remove_rounded : Icons.playlist_add_rounded,
          tooltip: onRemove != null ? tr('Retirer de la playlist') : tr('Ajouter à une playlist'),
          size: CvButtonSize.sm,
          // Un clip s'ajoute aussi bien à une playlist de clips qu'à une playlist musique.
          onPressed: () => onRemove != null ? onRemove(rid) : _pickPlaylist(id, 'clip'),
        ),
      ),
    );
  }

  // Vignette d'un clip à partir d'une URL complète (champ `thumb` d'une playlist, C1).
  Widget _clipThumbImage(String url) => LayoutBuilder(builder: (ctx, cons) => CachedNetworkImage(
        imageUrl: url,
        fit: BoxFit.cover,
        memCacheWidth: decodeCap(ctx, cons.hasBoundedWidth ? cons.maxWidth : 200),
        errorWidget: (a, b, e) => const ColoredBox(color: CvColors.surface2, child: Icon(Icons.movie_outlined, color: CvColors.text3)),
        placeholder: (a, b) => const ColoredBox(color: CvColors.surface2),
      ));

  // ── Playlists (musique ou clips) ────────────────────────────────────────────
  Widget _playlistsView(String kind) {
    return _nativePlaylistsView(kind);
  }

  Widget _nativePlaylistsView(String kind) {
    return _readable(Column(children: [
      Padding(padding: EdgeInsets.fromLTRB(_gutter, 0, _gutter, CvSpace.s2), child: Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s1, children: [
        CvButton.secondary(label: tr('Nouvelle playlist'), icon: Icons.add_rounded, size: CvButtonSize.sm,
            onPressed: () => _createPlaylist(kind)),
        if (kind == 'music') ...[
          CvButton.ghost(label: tr('Importer une playlist'), icon: Icons.playlist_add_rounded, size: CvButtonSize.sm, onPressed: _importPlaylist),
        ],
      ])),
      // La carte « Titres likés » (musique) est TOUJOURS présente en 1re position, même sans like.
      Expanded(child: Builder(builder: (_) {
        final hasLiked = kind == 'music';
        final count = _playlists.length + (hasLiked ? 1 : 0);
        if (count == 0) {
          return CvEmpty(icon: Icons.queue_music_rounded, title: tr('Aucune playlist'),
              message: tr('Crée-en une, ou importe une playlist Spotify ou Deezer par lien.'));
        }
        return _musicGrid(
          minWidth: 158,
          itemCount: count,
          itemBuilder: (c, i) {
            if (hasLiked && i == 0) return _likedCard();
            final p = _playlists[i - (hasLiked ? 1 : 0)];
            return _playlistCard(Map<String, dynamic>.from(p as Map), kind);
          },
        );
      })),
    ]));
  }

  // Carte « Titres likés » → ouvre la playlist virtuelle des likés.
  Widget _likedCard() => _squareTile(
        art: const ColoredBox(color: CvColors.accentSoft,
            child: Center(child: Icon(Icons.favorite_rounded, color: CvColors.accent, size: 44))),
        title: tr('Titres likés'),
        subtitle: tr('Tes coups de cœur'),
        onTap: _openLiked,
      );

  // Carte de playlist : mosaïque de pochettes + nom + nb, et bouton ⋮ VISIBLE (plus
  // seulement l'appui long) pour renommer, changer l'image, télécharger ou supprimer.
  Widget _playlistCard(Map<String, dynamic> p, String kind) {
    final covers = (p['covers'] as List?) ?? const [];
    final cov = '${p['cover_id'] ?? ''}';
    final n = ((p['count'] ?? 0) as num).toInt();
    return _squareTile(
      art: _plMosaic(covers, cov, kind),
      title: '${p['name']}',
      subtitle: trn(n, '{n} titre', '{n} titres'),
      onTap: () => _openPlaylist(p['id'] as int, kind, '${p['name']}'),
      onLongPress: () => _playlistMenu(p, kind),
      overlay: Positioned(
        top: CvSpace.s1, right: CvSpace.s1,
        child: CvIconButton(icon: Icons.more_vert_rounded, tooltip: tr('Options de la playlist'), size: CvButtonSize.sm,
            onPressed: () => _playlistMenu(p, kind)),
      ),
    );
  }

  // Pochette de playlist : image perso/unique, sinon MOSAÏQUE 2×2 des 4 premières pochettes.
  Widget _plMosaic(List<dynamic> covers, String cov, String kind) {
    if (kind == 'video') {
      return cov.isNotEmpty ? _cover(cov, 30)
          : const ColoredBox(color: CvColors.surface2, child: Icon(Icons.video_library_outlined, color: CvColors.text2, size: 38));
    }
    // cover PERSO (image uploadée 'pl<id>' ou pochette de titre choisie) → image pleine, pas mosaïque
    final custom = cov.isNotEmpty && (cov.startsWith('pl') || covers.isEmpty);
    final cs = covers.map((e) => '$e').where((e) => e.isNotEmpty).toList();
    if (!custom && cs.length >= 4) {
      return GridView.count(crossAxisCount: 2, physics: const NeverScrollableScrollPhysics(),
          children: [for (var i = 0; i < 4; i++) _cover(cs[i], 12)]);
    }
    // 1er élément = un CLIP (« clip:<id> », C1) → sa vignette.
    if (cov.startsWith('clip:')) return _vthumb(cov.substring(5));
    if (cov.isNotEmpty) return _cover(cov, 30);
    return const ColoredBox(color: CvColors.surface2, child: Icon(Icons.queue_music_rounded, color: CvColors.text2, size: 38));
  }

  // URL d'image de playlist : pochette d'un titre, image perso, ou vignette d'un clip.
  String _plCoverUrl(String cov) => cov.startsWith('clip:') ? _api.mvThumbUrl(cov.substring(5)) : _api.musicCoverUrl(cov);

  // Gérer une playlist (appui long / ⋮) : renommer · changer l'image (musique) · supprimer
  // (CONFIRMÉ : action définitive — APK-SEC-12).
  void _playlistMenu(Map<String, dynamic> p, String kind, {Future<void> Function()? onChanged, VoidCallback? onDeleted}) {
    final name = '${p['name']}';
    _cvMenuSheet(context,
        title: name,
        subtitle: trn((p['count'] ?? 0) as num, '{n} élément', '{n} éléments', {'n': p['count'] ?? 0}),
        rows: (ctx) => [
              _cvMenuRow(Icons.drive_file_rename_outline_rounded, tr('Renommer'), () { Navigator.pop(ctx); _renamePlaylist(p, kind, onDone: onChanged); }),
              if (kind == 'music')
                _cvMenuRow(Icons.image_outlined, tr("Changer l'image"), () { Navigator.pop(ctx); _changePlaylistCover(p, kind, onDone: onChanged); }),
              if (kind == 'music')
                _cvMenuRow(Icons.download_rounded, tr('Télécharger la playlist'),
                    () { Navigator.pop(ctx); _dlPlaylist(p['id'] as int, name); }),
              _cvMenuRow(Icons.delete_outline_rounded, tr('Supprimer la playlist'), () async {
                Navigator.pop(ctx);
                final ok = await CvConfirm.show(context, title: tr('Supprimer « {name} » ?', {'name': name}),
                    message: tr('La playlist sera supprimée. Les titres restent dans ta bibliothèque.'),
                    confirmLabel: tr('Supprimer'));
                if (!ok || !mounted) return;
                await _api.plDelete(p['id'] as int);
                _loadPlaylists(kind);
                onDeleted?.call();
                _toast(tr('Playlist supprimée'), kind: CvToastKind.success);
              }, danger: true),
            ]);
  }

  Future<void> _renamePlaylist(Map<String, dynamic> p, String kind, {Future<void> Function()? onDone}) async {
    final name = await _cvAskText(context, title: tr('Renommer la playlist'), hint: tr('Nom…'), confirm: tr('Renommer'), initial: '${p['name']}');
    if (name == null) return;
    await _api.plRename(p['id'] as int, name);
    _loadPlaylists(kind);
    await onDone?.call();
  }

  Future<void> _changePlaylistCover(Map<String, dynamic> p, String kind, {Future<void> Function()? onDone}) async {
    final id = p['id'] as int;
    _cvMenuSheet(context,
        title: tr('Image de la playlist'),
        subtitle: tr('Choisis une image ou reviens à la mosaïque'),
        rows: (ctx) => [
              _cvMenuRow(Icons.photo_library_outlined, tr('Choisir une image…'), () async {
                Navigator.pop(ctx);
                final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 88, maxWidth: 900);
                if (picked == null) return;
                final ok = await _api.plUploadCover(id, picked.path);
                _loadPlaylists(kind); await onDone?.call();
                _toast(ok ? tr('Image mise à jour') : tr("L'image n'a pas pu être envoyée"), kind: ok ? CvToastKind.success : CvToastKind.error);
              }),
              _cvMenuRow(Icons.restart_alt_rounded, tr('Mosaïque automatique'), () async {
                Navigator.pop(ctx);
                await _api.plSetCoverTrack(id, '');   // vide = revient à l'auto
                _loadPlaylists(kind); await onDone?.call(); _toast(tr('Image réinitialisée'));
              }),
            ]);
  }

  // Import par lien ou fichier, avec aperçu avant création.
  Future<void> _importPlaylist() async {
    final res = await CvSheet.show<Map<String,dynamic>>(context,title:tr('Importer une playlist'),builder:(_)=>PlaylistImportSheet(api:_api));
    if (!mounted) return;
    if(res==null)return;
    if (res['ok'] == true) {
      final m = ((res['matched'] ?? 0) as num).toInt();
      final miss = ((res['missing'] as List?) ?? const []).length;   // vraiment absents (doublons exclus)
      _loadPlaylists('music');
      final extra = miss > 0 ? ' · ${trn(miss, '{n} introuvable dans ta bibliothèque', '{n} introuvables dans ta bibliothèque')}' : '';
      _toast('${trn(m, '« {name} » importée · {n} titre ajouté', '« {name} » importée · {n} titres ajoutés', {'name': res['name']})}$extra', kind: CvToastKind.success);
    } else {
      _toast('${res['error'] ?? tr('Import impossible')}', kind: CvToastKind.error);
    }
  }

  // Menu APPUI-LONG / ⋮ sur un titre (dans toutes les listes) : lire, like, playlist,
  // télécharger, artiste, pas intéressé, ne plus recommander.
  void _trackSheet(Map<String, dynamic> t, List<dynamic> queue, int index,
      {int? playlistId, Future<void> Function()? onRemove}) {
    final id = '${t['id'] ?? ''}';
    final artist = '${t['artist'] ?? ''}'.split(RegExp(r'[,&/]')).first.trim();
    final liked = _likedIds.contains(id);
    final cov = '${t['has_cover'] == 1 ? t['id'] : (t['cover_id'] ?? t['id'])}';
    _cvMenuSheet(context,
        title: '${t['title'] ?? ''}',
        subtitle: '${t['artist'] ?? ''}',
        leading: _cover(cov, 18, seed: '${t['title']}${t['artist'] ?? ''}'),
        rows: (ctx) => [
              _cvMenuRow(Icons.play_arrow_rounded, tr('Lire'), () { Navigator.pop(ctx); _mc.play(queue, index); }),
              _cvMenuRow(Icons.queue_music_rounded, tr('Ajouter à la file'), () { Navigator.pop(ctx); _mc.enqueue([t]); }),
              // ♥ : RETIRER si déjà liké, sinon AJOUTER (l'appui long connaît l'état via _likedIds).
              liked
                  ? _cvMenuRow(Icons.favorite_rounded, tr('Retirer des Titres likés'),
                      () { Navigator.pop(ctx); _api.musicFeedback(id, 'unlike'); setState(() => _likedIds.remove(id)); _toast(tr('Retiré des Titres likés')); })
                  : _cvMenuRow(Icons.favorite_border_rounded, tr('Ajouter aux Titres likés'),
                      () { Navigator.pop(ctx); _api.musicFeedback(id, 'like'); setState(() => _likedIds.add(id));
                           if (_dl.autoDownloadLikes) _dlEnqueue(t, group: tr('Titres likés'));   // hors-ligne auto
                           _toast(tr('Ajouté aux Titres likés'), kind: CvToastKind.success); }),
              _cvMenuRow(Icons.playlist_add_rounded, tr('Ajouter à une playlist'), () { Navigator.pop(ctx); _pickPlaylist(id, 'music'); }),
              _dlTrackRow(ctx, t, id),   // Télécharger / en cours / retirer (écoute hors-ligne)
              // Retirer de CETTE playlist — seulement dans le détail d'une playlist (playlistId fourni) ;
              // réversible : « Annuler » le remet dans la playlist.
              if (playlistId != null)
                _cvMenuRow(Icons.playlist_remove_rounded, tr('Retirer de cette playlist'), () async {
                  Navigator.pop(ctx);
                  await _api.plRemove(playlistId, id);
                  await onRemove?.call();
                  if (!mounted) return;
                  CvToast.show(context, tr('Retiré de la playlist'), action: _undoLabel, onAction: () async {
                    await _api.plAdd(playlistId, id);
                    await onRemove?.call();
                  });
                }),
              if (artist.isNotEmpty)
                _cvMenuRow(Icons.person_outline_rounded, tr('Aller à {artist}', {'artist': artist}), () { Navigator.pop(ctx); _openArtist(artist); }),
              const Divider(height: CvSpace.s2, color: CvColors.stroke1),
              _cvMenuRow(Icons.thumb_down_alt_outlined, tr('Pas intéressé'), () { Navigator.pop(ctx); _api.musicFeedback(id, 'dislike'); _toast(tr('Titre marqué « pas intéressé »')); }),
              _cvMenuRow(Icons.block_rounded, tr('Ne plus recommander ce titre'), () { Navigator.pop(ctx); _blockTrack(t); }, danger: true),
              if (artist.isNotEmpty)
                _cvMenuRow(Icons.block_rounded, tr('Ne plus recommander {artist}', {'artist': artist}), () { Navigator.pop(ctx); _api.musicBlockArtist(artist); _toast(tr('{artist} ne sera plus recommandé', {'artist': artist})); }, danger: true),
            ]);
  }

  // « Ne plus recommander ce titre » depuis une liste : exclu de la radio, des mix et de l'accueil.
  Future<void> _blockTrack(Map<String, dynamic> t) async {
    final id = '${t['id'] ?? ''}';
    if (id.isEmpty) return;
    final ok = await _mc.blockTrack(t);
    if (!mounted) return;
    if (!ok) { _toast(tr('Impossible pour le moment, réessaie.')); return; }
    CvToast.show(context, tr('« {title} » ne sera plus recommandé', {'title': t['title'] ?? tr('Ce titre')}), action: _undoLabel, onAction: () async {
      await _api.musicUnblockTrack(id);
    });
  }

  // Ligne « Télécharger » d'un titre dans un menu (état : à télécharger / en cours / téléchargé).
  Widget _dlTrackRow(BuildContext ctx, Map<String, dynamic> t, String id) {
    final st = _dl.musicStatus(id);
    if (st == DlStatus.done) {
      return _cvMenuRow(Icons.download_done_rounded, tr('Retirer le téléchargement'),
          () { Navigator.pop(ctx); _dl.remove(Downloads.musicKey(id)); _toast(tr('Téléchargement retiré')); });
    }
    if (st == DlStatus.downloading || st == DlStatus.queued) {
      return _cvMenuRow(Icons.downloading_rounded, tr('Téléchargement en cours…'), () => Navigator.pop(ctx));
    }
    return _cvMenuRow(Icons.download_rounded, tr('Télécharger le titre'),
        () { Navigator.pop(ctx); _dlEnqueue(t); _toast(tr('Téléchargement lancé')); });
  }

  Future<void> _createPlaylist(String kind) async {
    final name = await _cvAskText(context, title: tr('Nouvelle playlist'), hint: tr('Nom…'), confirm: tr('Créer'));
    if (name == null) return;
    await _api.plCreate(name, kind);
    _loadPlaylists(kind);
  }

  // Ouvre une playlist EN INTÉGRÉ (mode 'playlist') au lieu d'une route poussée plein écran :
  // le mini-lecteur + la barre de nav RESTENT visibles (avant ils disparaissaient), et l'en-tête
  // gagne un fond pochette flouté façon Spotify. Chargement progressif (titres puis teinte).
  Future<void> _openPlaylist(int id, String kind, String name) async {
    setState(() { _mode = 'playlist'; _plId = id; _plKind = kind; _plName = name; _plData = {}; _plTintColor = CvColors.surface2; });
    final data = await _api.plGet(id);
    if (!mounted || _plId != id) return;
    setState(() { _plData = data; _plName = '${data['name'] ?? name}'; });
    final tint = await _plTint(id, kind);   // teinte dominante de la pochette (façon Spotify)
    if (!mounted || _plId != id) return;
    setState(() => _plTintColor = tint);
  }

  Future<void> _playlistReload() async {
    final id = _plId; if (id == null) return;
    final d = await _api.plGet(id);
    if (!mounted || _plId != id) return;
    setState(() => _plData = d);
  }

  // Vue détail de playlist INTÉGRÉE (dans le shell → mini-lecteur/nav conservés).
  Widget _playlistDetailView() {
    final id = _plId;
    if (id == null) return _empty();
    final kind = _plKind, pname = _plName, tint = _plTintColor;
    final data = _plData;
    final loading = data.isEmpty;
    final items = (data['items'] as List?) ?? const [];
    Future<void> reload() => _playlistReload();
    final empty = CvEmpty(icon: Icons.queue_music_rounded, title: tr('Playlist vide'),
        message: tr('Ajoute des titres ou des clips depuis leur menu ⋮ « Ajouter à une playlist ».'));
    // Playlist de CLIPS : retrait par `item_id` (C1) ; lecture EN FILE depuis le clip touché.
    Future<void> removeClip(String rid) async {
      await _api.plRemove(id, rid);
      await reload();
    }
    void playClipAt(int i) => _playPlaylistMedia(items, i, video: true, title: pname);
    return LayoutBuilder(builder: (lc, cons) {
      final wide = cons.maxWidth > cons.maxHeight && cons.maxWidth >= 720;
      final bottomPad = shellBottomInset(context);
      Widget body(Widget child) => loading
          ? Padding(padding: EdgeInsets.symmetric(horizontal: _gutter), child: const SingleChildScrollView(child: CvSkeletonList(rows: 8)))
          : child;
      // ── PAYSAGE grand écran : 2 colonnes (en-tête à fond flouté à gauche · titres à droite) ──
      if (wide) {
        final right = items.isEmpty
            ? empty
            : (kind == 'video'
                ? _videoGrid(items, onRemove: removeClip, onPlayAt: playClipAt, bottom: bottomPad)
                : ListView.builder(padding: EdgeInsets.fromLTRB(CvSpace.s2, CvSpace.s2, _gutter, bottomPad),
                    itemCount: items.length, itemBuilder: (c, i) => _plTrackRow(items, i, id, reload)));
        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(width: 360, child: _plHeroBackdrop(id, kind, tint,
              child: SafeArea(child: SingleChildScrollView(child: _plHeader(id, kind, pname, items, reload, true))))),
          const VerticalDivider(width: 1, thickness: 1, color: CvColors.stroke1),
          Expanded(child: SafeArea(child: body(right))),
        ]);
      }
      // ── VIDÉO (portrait) : en-tête + grille ──
      if (kind == 'video') {
        return SafeArea(bottom: false, child: Column(children: [
          _plHeroBackdrop(id, kind, tint, child: _plHeader(id, kind, pname, items, reload, false)),
          Expanded(child: body(items.isEmpty
              ? empty
              : _videoGrid(items, onRemove: removeClip, onPlayAt: playClipAt, bottom: bottomPad))),
        ]));
      }
      // ── PORTRAIT musique : en-tête HERO (pochette floutée) qui défile avec la liste ──
      return SafeArea(bottom: false, child: CustomScrollView(slivers: [
        SliverToBoxAdapter(child: _plHeroBackdrop(id, kind, tint, child: _plHeader(id, kind, pname, items, reload, false))),
        if (loading)
          SliverPadding(padding: EdgeInsets.symmetric(horizontal: _gutter),
              sliver: const SliverToBoxAdapter(child: CvSkeletonList(rows: 8)))
        else if (items.isEmpty)
          SliverToBoxAdapter(child: empty)
        else
          SliverPadding(padding: EdgeInsets.fromLTRB(_gutter - CvSpace.s2, CvSpace.s1, _gutter - CvSpace.s2, bottomPad),
              sliver: SliverList(delegate: SliverChildBuilderDelegate(
                  (c, i) => _plTrackRow(items, i, id, reload), childCount: items.length))),
      ]));
    });
  }

  // Fond d'en-tête façon Spotify : la POCHETTE agrandie + FLOUTÉE derrière un dégradé teinté
  // (tint→fond), pour donner de la profondeur à l'en-tête sans image dans les métadonnées.
  Widget _plHeroBackdrop(int id, String kind, Color tint, {required Widget child}) {
    final meta = _playlists.cast<dynamic>().firstWhere((e) => (e as Map)['id'] == id, orElse: () => const {}) as Map;
    final cov = '${meta['cover_id'] ?? ''}';
    final url = cov.isEmpty ? '' : _plCoverUrl(cov);
    return Stack(children: [
      if (url.isNotEmpty)
        // Flouté UNE fois dans un RepaintBoundary (§9.3) : le défilement ne le repeint pas.
        Positioned(top: 0, left: 0, right: 0, height: 300, child: RepaintBoundary(child: ClipRect(child: ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 42, sigmaY: 42),
          child: Opacity(opacity: 0.55, child: CachedNetworkImage(imageUrl: url, fit: BoxFit.cover,
              memCacheWidth: 96, errorWidget: (a, b, c) => const SizedBox.shrink(), placeholder: (a, b) => const SizedBox.shrink())),
        )))),
      Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
          begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: [tint.withValues(alpha: 0.65), tint.withValues(alpha: 0.92), CvColors.bg], stops: const [0.0, 0.55, 1.0])))),
      child,
    ]);
  }

  // Couleur dominante de la pochette → teinte du dégradé d'en-tête (façon Spotify).
  Future<Color> _plTint(int id, String kind) async {
    if (kind == 'video') return CvColors.surface2;
    final meta = _playlists.cast<dynamic>().firstWhere((e) => (e as Map)['id'] == id, orElse: () => const {}) as Map;
    final cov = '${meta['cover_id'] ?? ''}';
    if (cov.isEmpty) return CvColors.surface2;
    try {
      final pal = await PaletteGenerator.fromImageProvider(
          CachedNetworkImageProvider(_plCoverUrl(cov)), size: const Size(90, 90), maximumColorCount: 8);
      final col = pal.dominantColor?.color ?? pal.vibrantColor?.color ?? pal.mutedColor?.color;
      if (col != null) {
        final hsl = HSLColor.fromColor(col);
        return hsl
            .withLightness((hsl.lightness * 0.5).clamp(0.16, 0.40))
            .withSaturation((hsl.saturation * 1.05).clamp(0.22, 0.70))
            .toColor();
      }
    } catch (_) {}
    return CvColors.surface2;
  }

  // En-tête de playlist (pochette/mosaïque + nom + nb titres + durée + Lire/Aléatoire + ⋮).
  Widget _plHeader(int id, String kind, String pname, List<dynamic> items,
      Future<void> Function() reload, bool wide) {
    final f = _f;
    final meta = _playlists.cast<dynamic>().firstWhere((e) => (e as Map)['id'] == id, orElse: () => const {}) as Map;
    final cov = '${meta['cover_id'] ?? ''}';
    final covers = (meta['covers'] as List?) ?? const [];
    final total = items.fold<num>(0, (s, e) => s + (((e as Map)['duration'] ?? 0) as num));
    final side = wide ? 210.0 : 148.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(_gutter - CvSpace.s2, CvSpace.s1, _gutter - CvSpace.s2, CvSpace.s3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Row(children: [
          CvIconButton(icon: Icons.arrow_back_rounded, tooltip: tr('Retour'), round: false, onPressed: _back),
          const Spacer(),
          if (kind == 'music')
            CvIconButton(icon: Icons.more_vert_rounded, tooltip: tr('Options de la playlist'), round: false,
                onPressed: () => _playlistMenu({'id': id, 'name': pname, 'count': items.length}, kind,
                    onChanged: reload, onDeleted: _back)),
        ]),
        const SizedBox(height: CvSpace.s1),
        Container(
          decoration: const BoxDecoration(borderRadius: CvRadius.brLg, boxShadow: CvShadows.e3),
          child: ClipRRect(borderRadius: CvRadius.brLg,
              child: SizedBox(width: side, height: side, child: _plMosaic(covers, cov, kind))),
        ),
        const SizedBox(height: CvSpace.s4),
        Text(pname, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
        const SizedBox(height: CvSpace.s1),
        Text('${_plCountLine(kind, items)}${total > 0 ? ' · ${_fmtDur(total.toInt())}' : ''}',
            style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
        const SizedBox(height: CvSpace.s4),
        if (items.isNotEmpty)
          Builder(builder: (_) {
            // Des CLIPS dans la playlist → lecteur de playlist (clips en vidéo, titres en
            // audio, dans l'ordre) ; que des titres → lecteur audio habituel.
            final hasClips = kind == 'video' || items.any((e) => e is Map && _isClipItem(e));
            final tracks = kind == 'video' ? const <dynamic>[] : [for (final e in items) if (e is Map && !_isClipItem(e)) e];
            void play(bool shuffle) {
              if (hasClips) {
                _playPlaylistMedia(items, 0, video: kind == 'video', title: pname, shuffle: shuffle);
              } else {
                _mc.setShuffle(shuffle);
                _mc.play(items, 0);
              }
            }
            return Wrap(alignment: WrapAlignment.center, spacing: CvSpace.s2, runSpacing: CvSpace.s2,
                crossAxisAlignment: WrapCrossAlignment.center, children: [
              CvButton.play(label: tr('Lire'), autofocus: f.isTv, onPressed: () => play(false)),
              CvButton.secondary(label: tr('Aléatoire'), icon: Icons.shuffle_rounded, onPressed: () => play(true)),
              if (tracks.isNotEmpty)
                CvIconButton(icon: Icons.download_rounded, tooltip: tr('Télécharger les titres'), onPressed: () => _dlTracks(tracks, group: pname)),
            ]);
          }),
      ]),
    );
  }

  // « 12 titres · 3 clips » / « 8 clips » (playlist de clips).
  String _plCountLine(String kind, List<dynamic> items) {
    String nClips(int c) => trn(c, '{n} clip', '{n} clips');
    String nTracks(int c) => trn(c, '{n} titre', '{n} titres');
    if (kind == 'video') return nClips(items.length);
    final clips = items.where((e) => e is Map && _isClipItem(e)).length;
    final tracks = items.length - clips;
    if (clips == 0) return nTracks(tracks);
    return [if (tracks > 0) nTracks(tracks), nClips(clips)].join(' · ');
  }

  // Ligne du détail de playlist : n° · pochette · titre + artiste · durée · ⋮ (le ⋮ propose
  // « Retirer de cette playlist », avec Annuler). Un CLIP a sa propre ligne (vignette 16:9) ;
  // la file AUDIO d'un titre ne contient que les titres (un clip n'a pas de flux audio).
  Widget _plTrackRow(List<dynamic> items, int i, int id, Future<void> Function() reload) {
    final t = Map<String, dynamic>.from(items[i] as Map);
    if (_isClipItem(t)) return _plClipRow(items, i, id, reload);
    final tracks = [for (final e in items) if (e is Map && !_isClipItem(e)) e];
    final ti = tracks.indexWhere((e) => identical(e, items[i]));
    return _musicRow(t, ti < 0 ? 0 : ti, tracks, number: i + 1, showAlbum: false, playlistId: id, onRemove: reload);
  }

  // Ligne d'un CLIP dans une playlist musique : n° · vignette 16:9 (▶) · titre · « CLIP » +
  // artiste · ⋮. Toucher = lecteur de playlist à partir de ce clip.
  Widget _plClipRow(List<dynamic> items, int i, int pid, Future<void> Function() reload) {
    final f = _f;
    final v = Map<String, dynamic>.from(items[i] as Map);
    final rid = '${v['item_id'] ?? 'clip:${_clipId(v)}'}';
    final artist = '${v['artist'] ?? ''}';
    final dur = ((v['duration'] ?? 0) as num).toDouble();
    Future<void> remove() async {
      await _api.plRemove(pid, rid);
      await reload();
      if (!mounted) return;
      CvToast.show(context, tr('Clip retiré de la playlist'), action: _undoLabel, onAction: () async {
        await _api.plAdd(pid, rid);
        await reload();
      });
    }
    void play() => _playPlaylistMedia(items, i, title: _plName);
    void menu() => _clipMenu(v, onPlay: play, onRemove: remove);
    final tw = f.isTv ? 104.0 : 86.0;
    return CvListRow(
      radius: CvRadius.sm,
      padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s1),
      onTap: play,
      onLongPress: menu,
      leading: Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          width: 28,
          child: Text('${i + 1}', textAlign: TextAlign.center,
              style: CvType.caption(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular)),
        ),
        const SizedBox(width: CvSpace.s2),
        ClipRRect(
          borderRadius: CvRadius.brSm,
          child: SizedBox(
            width: tw,
            height: tw * 9 / 16,
            child: Stack(fit: StackFit.expand, children: [
              _clipThumbImage(_clipThumb(v)),
              const Center(child: Icon(Icons.play_circle_fill_rounded, color: CvColors.text1, size: CvSizes.iconLg)),
            ]),
          ),
        ),
      ]),
      title: '${v['title'] ?? ''}',
      subtitleWidget: Row(children: [
        CvStatusPill(tr('Clip'), tone: CvTone.accent, icon: Icons.music_video_rounded),
        if (artist.isNotEmpty) ...[
          const SizedBox(width: CvSpace.s2),
          Flexible(child: Text(artist, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: CvType.caption(f).copyWith(color: CvColors.text2))),
        ],
      ]),
      meta: dur > 0 ? _fmt(dur) : null,
      trailing: CvIconButton(icon: Icons.more_vert_rounded, tooltip: tr("Plus d'options"), round: false, onPressed: menu),
    );
  }

  String _fmtDur(int sec) {
    final h = sec ~/ 3600, m = (sec % 3600) ~/ 60;
    if (CvLang.isEn) return h > 0 ? '$h hr $m min' : '$m min';
    return h > 0 ? '$h h ${m.toString().padLeft(2, '0')}' : '$m min';
  }

  // ── Demandes de clip ────────────────────────────────────────────────────────
  // ANTI-DOUBLON (C-S1) : le serveur regarde d'abord si le clip est DÉJÀ dans les clips
  // (même vidéo, ou même artiste + titre) → « Tu as déjà ce clip » + Lire, aucune demande.
  Future<void> _askRequest() async {
    final q = await _cvAskText(context, title: tr('Demander un clip'), hint: tr('Artiste et titre…'), confirm: tr('Envoyer'));
    if (q == null || q.length < 2) return;
    final r = await _api.mvReqCreate(q);
    if (!mounted) return;
    final video = r['video'] is Map ? Map<String, dynamic>.from(r['video'] as Map) : null;
    if (r['exists'] == true && video != null) {
      await showClipHaveDialog(context, api: _api, video: video, onPlay: () => _playClip(video));
      return;
    }
    if (r['ok'] != true) {
      final err = '${r['error'] ?? ''}'.trim();
      _toast(err.isEmpty ? tr("La demande n'a pas pu être envoyée") : tr('Demande refusée : {err}', {'err': err}), kind: CvToastKind.error);
      return;
    }
    final job = r['job'] is Map ? Map<String, dynamic>.from(r['job'] as Map) : null;
    if (r['already_queued'] == true) {
      _toast(tr('Ce clip est déjà en cours de téléchargement'));
    } else if (r['auto'] == true || job != null) {
      _toast(tr('Demande envoyée : le clip se télécharge tout seul'), kind: CvToastKind.success);
    } else {
      _toast(tr("Demande envoyée à l'administrateur"), kind: CvToastKind.success);
    }
    // Fin du téléchargement annoncée (toast « Lire ») et liste des clips relue.
    _sug.trackJob(job, query: q);
    if (_tab == 3 && _vsub == 2) {
      final rq = await _api.mvReqList();
      if (mounted) setState(() => _reqData = rq);
    }
  }

  Widget _requestsView() {
    final f = _f;
    final reqs = (_reqData['requests'] as List?) ?? const [];
    final admin = _reqData['is_admin'] == true;
    if (reqs.isEmpty) {
      return CvEmpty(icon: Icons.inbox_outlined, title: tr('Aucune demande'),
          message: admin ? null : tr('Demande un clip qui manque : il sera ajouté à la bibliothèque.'),
          actionLabel: admin ? null : tr('Demander un clip'), onAction: admin ? null : _askRequest);
    }
    const labels = <String, (String, CvTone)>{
      'pending': ('En attente', CvTone.warning),
      'accepted': ('Acceptée', CvTone.accent),
      'refused': ('Refusée', CvTone.danger),
      'done': ('Ajoutée', CvTone.success),
    };
    Future<void> refresh() async { final r = await _api.mvReqList(); if (mounted) setState(() => _reqData = r); }
    return ListView(
      padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s1, _gutter, shellBottomInset(context)),
      children: [
        CvGroupCard(children: [
          for (final raw in reqs)
            Builder(builder: (_) {
              final r = Map<String, dynamic>.from(raw as Map);
              final b = labels['${r['status']}'] ?? ('${r['status']}', CvTone.neutral);
              return Padding(
                padding: EdgeInsets.all(CvSpace.padInner(f)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${r['query']}', style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(height: CvSpace.s1),
                  Row(children: [
                    CvStatusPill(tr(b.$1), tone: b.$2),
                    if (admin) ...[
                      const SizedBox(width: CvSpace.s2),
                      Text(tr('par {name}', {'name': r['username'] ?? '?'}), style: CvType.caption(f).copyWith(color: CvColors.text2)),
                    ],
                  ]),
                  const SizedBox(height: CvSpace.s2),
                  Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: admin ? [
                    CvButton.secondary(label: tr('Chercher'), icon: Icons.search_rounded, size: CvButtonSize.sm,
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddClipScreen()))),
                    CvButton.ghost(label: tr('Marquer ajouté'), icon: Icons.check_rounded, size: CvButtonSize.sm,
                        onPressed: () async { await _api.mvReqUpdate(r['id'] as int, 'done'); await refresh(); }),
                    CvButton.danger(label: tr('Refuser'), size: CvButtonSize.sm,
                        onPressed: () async { await _api.mvReqUpdate(r['id'] as int, 'refuse'); await refresh(); }),
                  ] : [
                    CvButton.ghost(label: tr('Annuler la demande'), icon: Icons.close_rounded, size: CvButtonSize.sm, onPressed: () async {
                      final ok = await CvConfirm.show(context, title: tr('Annuler cette demande ?'),
                          message: tr('« {q} » ne sera plus demandé.', {'q': r['query']}), confirmLabel: tr('Annuler la demande'), cancelLabel: tr('Garder'));
                      if (!ok) return;
                      await _api.mvReqDelete(r['id'] as int);
                      await refresh();
                    }),
                  ]),
                ]),
              );
            }),
        ]),
      ],
    );
  }

  Widget _vthumb(String id) {
    final url = _api.mvThumbUrl(id);
    if (url.isEmpty) return const ColoredBox(color: CvColors.surface2, child: Icon(Icons.movie_outlined, color: CvColors.text3));
    return LayoutBuilder(builder: (ctx, cons) => CachedNetworkImage(imageUrl: url, fit: BoxFit.cover,
        memCacheWidth: decodeCap(ctx, cons.hasBoundedWidth ? cons.maxWidth : 200),   // × densité (source YT 1280px)
        errorWidget: (a, b, e) => const ColoredBox(color: CvColors.surface2, child: Icon(Icons.movie_outlined, color: CvColors.text3)),
        placeholder: (a, b) => const ColoredBox(color: CvColors.surface2)));
  }

  Widget _backRow(String t) => Padding(
        padding: EdgeInsets.fromLTRB(_gutter - CvSpace.s2, CvSpace.s1, _gutter, CvSpace.s2),
        child: Row(children: [
          CvIconButton(icon: Icons.arrow_back_rounded, tooltip: tr('Retour'), round: false, onPressed: _back),
          const SizedBox(width: CvSpace.s1),
          Expanded(child: Text(t, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.titleLg(_f))),
        ]),
      );

  Widget _musicGrid({required int itemCount, required IndexedWidgetBuilder itemBuilder, double minWidth = 130}) =>
      LayoutBuilder(builder: (context, box) {
        final gap = CvSpace.cardGap(_f);
        final available = box.maxWidth - _gutter * 2;
        final columns = ((available + gap) / (minWidth + gap)).floor().clamp(1, 8);
        final side = (available - gap * (columns - 1)) / columns;
        final caption = (_tileTextH() + 12) * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.5);
        return GridView.builder(
          key: PageStorageKey('music-grid:$_tab:$_mode'),
          padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s1, _gutter, shellBottomInset(context)),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: columns,
            mainAxisExtent: side + caption, crossAxisSpacing: gap, mainAxisSpacing: CvSpace.s4),
          itemCount: itemCount, itemBuilder: itemBuilder);
      });

  Widget _albumGrid(List<dynamic> albums) => _musicGrid(
        itemCount: albums.length,
        itemBuilder: (c, i) {
          final a = Map<String, dynamic>.from(albums[i] as Map);
          final physical = MusicPhysicalEdition(a['physical'] is Map ? Map<String, dynamic>.from(a['physical']) : {});
          return _squareTile(art: MusicSleeveThumbnail(vinyl: physical.preferred == 'vinyl',
                cover: _cover('${a['cover_id'] ?? ''}', 40, seed: '${a['album']}${a['artist'] ?? ''}')),
              title: '${a['album']}', subtitle: '${a['artist']}', onTap: () => _openAlbum(a));
        },
      );

  Widget _artistList(List<dynamic> artists) => _musicGrid(
        itemCount: artists.length,
        itemBuilder: (c, i) {
          final a = Map<String, dynamic>.from(artists[i] as Map);
          final n = ((a['tracks'] ?? 0) as num).toInt();
          return _squareTile(circle: true, art: _artistCover('${a['name']}', '${a['cover_id'] ?? ''}', 30),
              title: '${a['name']}', subtitle: trn(n, '{n} titre', '{n} titres'), onTap: () => _openArtist('${a['name']}'));
        },
      );

  Widget _albumDetail() {
    final a = _album ?? {};
    final artist = '${a['artist'] ?? ''}';
    final coverId = '${a['cover_id'] ?? (_tracks.isNotEmpty ? _tracks.first['id'] : '')}';
    Widget cover() => _cover(coverId, 50, seed: '${a['album']}$artist');
    final year = '${a['year'] ?? ''}';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _backRow(tr('Albums')),
      Expanded(child: MusicAlbumView(key: ValueKey('album:${a['key']}'), title: '${a['album'] ?? ''}', artist: artist,
        subtitle: [if (year.isNotEmpty && year != '0') year, if (!_albumLoading) trn(_tracks.length, '{n} titre', '{n} titres')].join(' · '),
        loading: _albumLoading, bottomInset: shellBottomInset(context),
        background: cover(),
        art: MusicPhysicalArt(key: ValueKey('edition:${a['key']}'), api: _api,
          trackId: coverId, albumKey: '${a['key'] ?? ''}',
          physical: a['physical'] is Map ? Map<String, dynamic>.from(a['physical']) : null,
          cover: cover()),
        onArtist: () => _openArtist(artist.split(RegExp(r'[,&/]')).first.trim()),
        actions: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          CvButton.play(label: tr("Écouter l'album"), autofocus: _f.isTv, loading: _albumLoading,
            onPressed: _tracks.isEmpty ? null : () => _mc.play(_tracks, 0)),
          CvIconButton(icon: Icons.shuffle_rounded, tooltip: tr('Lecture aléatoire'),
            onPressed: _tracks.isEmpty ? null : () { _mc.setShuffle(true); _mc.play(_tracks, 0); }),
          CvIconButton(icon: Icons.download_rounded, tooltip: tr("Télécharger l'album"),
            onPressed: _tracks.isEmpty ? null : () => _dlTracks(_tracks, group: '${a['album'] ?? ''}')),
        ]),
        itemCount: _tracks.length,
        itemBuilder: (context, i) => _trackRow(Map<String, dynamic>.from(_tracks[i] as Map), i, _tracks))),
    ]);
  }

  // Ligne de l'album : n° de piste (égaliseur quand il joue) · titre · durée · ⋮ 48 dp.
  Widget _trackRow(Map<String, dynamic> t, int i, List<dynamic> q) => _musicRow(t, i, q,
      number: (t['track_no'] != null && t['track_no'] != 0) ? ((t['track_no'] as num?)?.toInt() ?? i + 1) : i + 1,
      showCover: true, showAlbum: false);

  Widget _searchResults() {
    final f = _f;
    final trk = (_search['tracks'] as List?) ?? const [];
    final ar = (_search['artists'] as List?) ?? const [];
    final al = (_search['albums'] as List?) ?? const [];
    if (trk.isEmpty && ar.isEmpty && al.isEmpty) {
      return _q.trim().isEmpty
          ? CvEmpty(icon: Icons.search_rounded, title: tr('Cherche un titre, un artiste, un album…'))
          : CvEmpty(icon: Icons.search_off_rounded, title: tr('Aucun résultat pour « {q} »', {'q': _q}),
              message: tr('Vérifie l\'orthographe ou essaie un autre mot.'));
    }
    return _readable(ListView(padding: EdgeInsets.fromLTRB(_gutter, CvSpace.s1, _gutter, shellBottomInset(context)), children: [
      // ── ARTISTES : vraie photo ronde + nb de titres → page artiste ──
      if (ar.isNotEmpty) ...[
        CvSectionTitle(tr('Artistes'), padding: const EdgeInsets.only(top: CvSpace.s2, bottom: CvSpace.s2)),
        for (final a in ar.map((e) => Map<String, dynamic>.from(e as Map)))
          CvListRow(
            radius: CvRadius.sm,
            padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s1),
            onTap: () => _openArtist('${a['name']}'),
            leading: ClipOval(child: SizedBox(width: 48, height: 48,
                child: _artistCover('${a['name']}', '${a['cover_id'] ?? ''}', 20))),
            title: '${a['name']}',
            titleWidget: _hlText('${a['name']}', _q, CvType.body(f).copyWith(fontWeight: FontWeight.w600)),
            subtitle: '${tr('Artiste')} · ${trn((a['tracks'] ?? 0) as num, '{n} titre', '{n} titres', {'n': a['tracks']})}',
            trailing: const Padding(padding: EdgeInsets.only(right: CvSpace.s2),
                child: Icon(Icons.chevron_right_rounded, color: CvColors.text3)),
          ),
      ],
      // ── ALBUMS : carrousel de pochettes ──
      if (al.isNotEmpty) ...[
        CvSectionTitle(tr('Albums')),
        _tileRow(al, 124.0 * _r.tileScale, (a) => _squareTile(
            art: _cover('${a['cover_id'] ?? ''}', 36, seed: '${a['album']}${a['artist'] ?? ''}'),
            title: '${a['album']}', subtitle: '${a['artist']}', onTap: () => _openAlbum(a))),
      ],
      // ── TITRES : lignes riches (pochette + titre + artiste · album + durée + ⋮) ──
      if (trk.isNotEmpty) ...[
        CvSectionTitle(tr('Titres'), subtitle: trn(trk.length, '{n} résultat', '{n} résultats')),
        for (var i = 0; i < trk.length; i++) _searchTrackRow(Map<String, dynamic>.from(trk[i] as Map), i, trk),
      ],
    ]));
  }

  // Ligne de titre riche (recherche, likés) : surlignage seulement en recherche.
  Widget _searchTrackRow(Map<String, dynamic> t, int i, List<dynamic> q) =>
      _musicRow(t, i, q, hl: _mode == 'search' ? _q : '');

  // Pochette d'un titre — LOCALE (fichier embarqué) si « Sur cet appareil », sinon URL serveur.
  // Point unique branché par le mini-lecteur, la fiche « En lecture » et le fond flouté.
  Widget _coverImage(Map<String, dynamic> t, double phSize, {String seed = ''}) {
    if (t['local'] == true) {
      final id = (t['local_id'] as num?)?.toInt() ?? 0;
      return LocalCover(
          localId: id,
          phSize: phSize,
          seed: seed.isEmpty ? '${t['title']}${t['artist'] ?? ''}' : seed);
    }
    final cov = '${t['has_cover'] == 1 ? t['id'] : (t['cover_id'] ?? t['id'])}';
    return _cover(cov, phSize, seed: seed.isEmpty ? '${t['title'] ?? ''}${t['artist'] ?? ''}' : seed);
  }

  Widget _cover(String id, double phSize, {String seed = ''}) {
    final url = _api.musicCoverUrl(id);
    if (url.isEmpty) return _phGrad(seed.isEmpty ? id : seed, phSize);
    // Décodage à la taille RÉELLE d'affichage (côté de la case × densité écran) via LayoutBuilder :
    // NET sur écran haute densité (avant, plafond fixe 384 → pochettes/affiches pixelisées sur
    // dpr 3), et toujours borné (une pochette ID3 1000-3000px n'occupe plus 10-40 Mo par cellule).
    return LayoutBuilder(builder: (ctx, cons) {
      final w = cons.hasBoundedWidth ? cons.maxWidth : 200.0;
      return CachedNetworkImage(imageUrl: url, fit: BoxFit.cover, width: double.infinity, height: double.infinity,
          memCacheWidth: decodeCap(ctx, w),
          errorWidget: (a, b, e) => _phGrad(seed.isEmpty ? id : seed, phSize),
          placeholder: (a, b) => const ColoredBox(color: CvColors.surface2));
    });
  }

  // Photo d'ARTISTE (vraie photo, cachée serveur + appareil → offline) ; repli pochette album puis dégradé.
  Widget _artistCover(String name, String coverId, double phSize) {
    final url = _api.musicArtistImgUrl(name);
    if (url.isEmpty) return _cover(coverId, phSize, seed: name);
    return LayoutBuilder(builder: (ctx, cons) {
      final w = cons.hasBoundedWidth ? cons.maxWidth : 200.0;
      return CachedNetworkImage(imageUrl: url, fit: BoxFit.cover, width: double.infinity, height: double.infinity,
          memCacheWidth: decodeCap(ctx, w),
          placeholder: (a, b) => const ColoredBox(color: CvColors.surface2),
          errorWidget: (a, b, e) => _cover(coverId, phSize, seed: name));
    });
  }

  // Pochette de secours : dégradé coloré déterministe (façon Spotify) + note — jamais de carré vide.
  Widget _phGrad(String seed, double phSize) => musicGrad(seed, phSize);

  // Vide ≠ erreur (APK-SEC-03) : si le serveur musique ne répond pas, on le DIT (avec
  // Réessayer) ; le détail technique n'apparaît qu'aux admins.
  Widget _empty() {
    if (_status.isEmpty || _status['root_ok'] == false) {
      return CvError(
        title: tr('Musique indisponible'),
        message: _status.isEmpty
            ? tr('La bibliothèque musicale ne répond pas pour le moment.')
            : tr('Le disque de la bibliothèque musicale est hors ligne.'),
        onRetry: _retry,
        details: _isAdmin
            ? (_status.isEmpty ? tr('GET /api/music/status sans réponse.') : tr('Dossier racine de la musique introuvable côté serveur (root_ok = false).'))
            : null,
      );
    }
    return CvEmpty(icon: Icons.library_music_outlined, title: tr('Rien à afficher ici'),
        message: tr('Cette section est vide pour le moment.'));
  }

  void _retry() {
    _browseLoaded.clear();
    _albumTracksCache.clear();
    _albumTracksLoaded.clear();
    setState(() => _loading = true);
    _boot();
  }

  // Mini-lecteur en bas (persiste tant que l'écran musique est ouvert).
  static String _fmt(double s) {
    final x = s.round();
    return '${x ~/ 60}:${(x % 60).toString().padLeft(2, '0')}';
  }
}

/// Ajout VÉRIFIÉ d'un titre / clip à une playlist. `Api.plAdd` avale ses erreurs (void) :
/// on relit la playlist pour savoir si l'élément y est VRAIMENT → le message annoncé à
/// l'utilisateur est la vérité (avant : « Ajouté » même quand l'ajout avait échoué).
Future<bool> _plAddChecked(Api api, int playlistId, String itemId) async {
  final accepted = await api.plAdd(playlistId, itemId);
  final d = await api.plGet(playlistId);
  if (d.isEmpty) return accepted;   // relecture impossible : on s'en tient à la réponse
  final items = (d['items'] as List?) ?? const [];
  final bare = itemId.startsWith('clip:') ? itemId.substring(5) : itemId;
  // C1 : chaque élément porte `item_id` (« clip:<id> » dans une playlist musique, id nu dans
  // une playlist de clips) ; les anciens serveurs ne donnent que `id`.
  return items.any((e) =>
      e is Map &&
      ('${e['item_id'] ?? ''}' == itemId ||
          '${e['id']}' == itemId ||
          (itemId.startsWith('clip:') && e['kind'] == 'clip' && '${e['id']}' == bare)));
}

/// Feuille « Ajouter à une playlist ». [kind] : `music` (titre) · `video` (playlists de
/// clips) · `clip` (un CLIP : playlists MUSIQUE — rangé en `clip:<id>`, contrat C1 — et
/// playlists de clips, en deux groupes ; une playlist créée ici est une playlist musique,
/// qui accepte titres et clips).
class _AddToPlaylistSheet extends StatefulWidget {
  final Api api;
  final String itemId, kind;
  final void Function(String msg) onResult;
  const _AddToPlaylistSheet({required this.api, required this.itemId, required this.kind, required this.onResult});
  @override
  State<_AddToPlaylistSheet> createState() => _AddToPlaylistSheetState();
}

class _AddToPlaylistSheetState extends State<_AddToPlaylistSheet> {
  final _nameCtl = TextEditingController();
  bool get _clip => widget.kind == 'clip';
  // Chargée UNE fois ; chaque entrée garde son type (`_kind`).
  late final Future<List<Map<String, dynamic>>> _lists = () async {
    final kinds = _clip ? const ['music', 'video'] : [widget.kind];
    final res = await Future.wait([for (final k in kinds) widget.api.plList(k)]);
    return [
      for (var i = 0; i < kinds.length; i++)
        for (final e in res[i].whereType<Map>()) {...Map<String, dynamic>.from(e), '_kind': kinds[i]},
    ];
  }();
  bool _busy = false;   // un ajout à la fois (double tap = double requête)

  @override
  void dispose() {
    _nameCtl.dispose();
    super.dispose();
  }

  // Identifiant à envoyer selon la playlist visée : un clip dans une playlist musique = « clip:<id> ».
  String _itemFor(String kind) {
    if (!_clip) return widget.itemId;
    final bare = widget.itemId.startsWith('clip:') ? widget.itemId.substring(5) : widget.itemId;
    return kind == 'music' ? 'clip:$bare' : bare;
  }

  Future<void> _addTo(int id, String kind, {String? created}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final ok = await _plAddChecked(widget.api, id, _itemFor(kind));
    if (!mounted) return;
    Navigator.pop(context);
    widget.onResult(ok
        ? (created != null ? tr('Playlist « {name} » créée + ajouté', {'name': created}) : tr('Ajouté à la playlist'))
        : (created != null ? tr('Playlist « {name} » créée, mais l\'ajout a échoué', {'name': created}) : tr('Échec de l\'ajout à la playlist')));
  }

  Future<void> _create() async {
    final n = _nameCtl.text.trim();
    if (n.isEmpty || _busy) return;
    setState(() => _busy = true);
    final kind = _clip ? 'music' : widget.kind;
    final id = await widget.api.plCreate(n, kind);
    if (!mounted) return;
    if (id == null) {
      setState(() => _busy = false);
      widget.onResult(tr('Impossible de créer la playlist'));
      return;
    }
    _busy = false;
    await _addTo(id, kind, created: n);
  }

  Widget _row(Map<String, dynamic> p, bool autofocus) {
    final isVideo = p['_kind'] == 'video';
    final n = ((p['count'] ?? 0) as num).toInt();
    return CvListRow(
      radius: CvRadius.sm,
      autofocus: autofocus,
      enabled: !_busy,
      onTap: () { final id = p['id']; if (id is int) _addTo(id, '${p['_kind']}'); },
      leading: Container(
        width: 40, height: 40,
        decoration: CvDecorations.solid(color: CvColors.surface3, radius: CvRadius.sm, bordered: false),
        child: Icon(isVideo ? Icons.video_library_outlined : Icons.queue_music_rounded, color: CvColors.text2, size: CvSizes.iconMd),
      ),
      title: '${p['name']}',
      subtitle: trn(n, '{n} élément', '{n} éléments'),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _lists,
      builder: (ctx, snap) {
        final f = CvTokens.of(ctx).format;
        final lists = snap.data ?? const <Map<String, dynamic>>[];
        final waiting = snap.connectionState == ConnectionState.waiting;
        final music = lists.where((p) => p['_kind'] != 'video').toList();
        final videos = lists.where((p) => p['_kind'] == 'video').toList();
        Widget head(String t) => Padding(
              padding: const EdgeInsets.only(top: CvSpace.s2, bottom: CvSpace.s1),
              child: Text(t.toUpperCase(), style: CvType.overline(f).copyWith(color: CvColors.text3)),
            );
        return CvKeyboardInset(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (waiting)
              const CvSkeletonList(rows: 3, leading: 40)
            else if (lists.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: CvSpace.s2),
                child: Text(tr("Aucune playlist pour l'instant : crée la première ci-dessous."),
                    style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
              )
            else if (!_clip)
              for (var i = 0; i < lists.length; i++) _row(lists[i], i == 0)
            else ...[
              if (music.isNotEmpty) ...[
                head(tr('Playlists musique · titres et clips')),
                for (var i = 0; i < music.length; i++) _row(music[i], i == 0),
              ],
              if (videos.isNotEmpty) ...[
                head(tr('Playlists de clips')),
                for (var i = 0; i < videos.length; i++) _row(videos[i], music.isEmpty && i == 0),
              ],
            ],
            const Divider(height: CvSpace.s6, color: CvColors.stroke1),
            Row(children: [
              Expanded(child: TextField(
                controller: _nameCtl,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _create(),
                decoration: InputDecoration(
                    hintText: _clip ? tr('Nouvelle playlist (titres et clips)…') : tr('Nouvelle playlist…'), isDense: true),
              )),
              const SizedBox(width: CvSpace.s2),
              CvButton.accent(label: tr('Créer'), icon: Icons.add_rounded, loading: _busy, onPressed: _create),
            ]),
          ]),
        );
      },
    );
  }
}

/// KARAOKÉ plein écran : paroles synchronisées en GRAND, centrées, défilement auto, fond teinté.
/// Tape n'importe où (ou le ✕) pour sortir. Écoute lrcIndexN (ligne courante) pour se recaler.
class _KaraokeScreen extends StatelessWidget {
  final Color bg;
  final Api api;
  const _KaraokeScreen({required this.bg, required this.api});
  @override
  Widget build(BuildContext context) => MusicLyricsFullscreen(background: bg, api: api);
}

// Pochette de secours : dégradé coloré déterministe (façon Spotify) + note — jamais de vide.
// Top-level → réutilisable par LocalCover (hors de _MusicScreenState).
Widget musicGrad(String seed, double iconSize) {
  if (seed.isEmpty) seed = '♪';
  int h = 0;
  for (final cu in seed.codeUnits) {
    h = (h * 31 + cu) % 360;
  }
  final c1 = HSLColor.fromAHSL(1, h.toDouble(), 0.48, 0.34).toColor();
  final c2 = HSLColor.fromAHSL(1, ((h + 38) % 360).toDouble(), 0.42, 0.16).toColor();
  return Container(
    decoration: BoxDecoration(
        gradient: LinearGradient(
            begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [c1, c2])),
    alignment: Alignment.center,
    child: Icon(Icons.music_note_rounded, color: CvColors.text1.withValues(alpha: 0.8), size: iconSize),
  );
}

// Pochette LOCALE d'un titre depuis sa map jouable (utilisable hors de _MusicScreenState).
Widget localCoverFor(Map<String, dynamic> t, double phSize) => LocalCover(
      localId: (t['local_id'] as num?)?.toInt() ?? 0,
      phSize: phSize,
      seed: '${t['title'] ?? ''}${t['artist'] ?? ''}',
    );

/// Pochette EMBARQUÉE d'un titre local (« Sur cet appareil ») — chargée à la demande
/// (cache par album via LocalMusic.artFor), repli sur le dégradé si aucune pochette.
class LocalCover extends StatefulWidget {
  final int localId;
  final double phSize;
  final String seed;
  const LocalCover({super.key, required this.localId, required this.phSize, required this.seed});
  @override
  State<LocalCover> createState() => LocalCoverState();
}

class LocalCoverState extends State<LocalCover> {
  String? _path;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant LocalCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.localId != widget.localId) {
      _path = null;
      _load();
    }
  }

  Future<void> _load() async {
    final t = LocalMusic.instance.byLocalId(widget.localId);
    if (t == null) return;
    final p = await LocalMusic.instance.artFor(t);
    if (mounted && p != null) setState(() => _path = p);
  }

  @override
  Widget build(BuildContext context) {
    final p = _path;
    if (p == null) return musicGrad(widget.seed, widget.phSize);
    return LayoutBuilder(builder: (ctx, cons) {
      final w = cons.hasBoundedWidth ? cons.maxWidth : 200.0;
      return Image.file(File(p),
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          cacheWidth: decodeCap(ctx, w),
          errorBuilder: (a, b, c) => musicGrad(widget.seed, widget.phSize));
    });
  }
}

// ── FILE D'ATTENTE ANIMÉE ───────────────────────────────────────────────────────
// N'affiche QUE le titre EN COURS + la SUITE (les titres déjà écoutés au-dessus ne
// servent à rien → masqués). Quand un titre est consommé (la lecture avance, un saut,
// ou un retrait), il se replie et s'efface en DOUCEUR ; les titres ajoutés par la radio
// apparaissent de la même façon en bas. Tap = sauter au titre.
class _QueueList extends StatefulWidget {
  final MusicController mc;
  final bool removable;               // petite croix pour retirer un titre à venir
  final EdgeInsets padding;
  const _QueueList({required this.mc, this.removable = false,
      this.padding = const EdgeInsets.only(top: CvSpace.s1, bottom: CvSpace.s3)});
  @override
  State<_QueueList> createState() => _QueueListState();
}

class _QueueListState extends State<_QueueList> {
  GlobalKey<AnimatedListState> _key = GlobalKey<AnimatedListState>();
  final ScrollController _scroll = ScrollController();
  late List<Map<String, dynamic>> _items;

  MusicController get _mc => widget.mc;
  String _id(Map m) => '${m['id']}';

  // Titre en cours + suite (jamais les déjà-écoutés).
  List<Map<String, dynamic>> _slice() {
    final q = _mc.queue; final i = _mc.index;
    if (q.isEmpty || i < 0 || i >= q.length) return [];
    return q.sublist(i).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  bool _eq(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) { if (a[i] != b[i]) return false; }
    return true;
  }

  @override
  void initState() {
    super.initState();
    _items = _slice();
    _mc.addListener(_sync);
  }
  @override
  void dispose() { _mc.removeListener(_sync); _scroll.dispose(); super.dispose(); }

  void _sync() {
    if (!mounted) return;
    final next = _slice();
    final nextIds = next.map(_id).toList();
    final curIds = _items.map(_id).toList();
    if (_eq(curIds, nextIds)) { setState(() => _items = next); return; }   // rafraîchit le surlignage
    final st = _key.currentState;
    final nextSet = nextIds.toSet(), curSet = curIds.toSet();
    final curKept = curIds.where(nextSet.contains).toList();
    final nextKept = nextIds.where(curSet.contains).toList();
    // Réordonnancement / nouvelle session (survivants pas dans le même ordre) → reset net.
    if (st == null || !_eq(curKept, nextKept)) {
      setState(() { _items = next; _key = GlobalKey<AnimatedListState>(); });
      return;
    }
    // 1) retraits (de la fin vers le début pour garder les index valides)
    for (var i = _items.length - 1; i >= 0; i--) {
      if (!nextSet.contains(curIds[i])) {
        final gone = _items.removeAt(i);
        st.removeItem(i, (c, a) => _animTile(gone, a, false), duration: const Duration(milliseconds: 300));
      }
    }
    // 2) insertions aux bonnes positions
    for (var i = 0; i < next.length; i++) {
      if (i >= _items.length || _id(_items[i]) != nextIds[i]) {
        _items.insert(i, next[i]);
        st.insertItem(i, duration: const Duration(milliseconds: 340));
      }
    }
    setState(() {});   // nouveau titre en cours (item 0) → met à jour le surlignage
  }

  void _jump(Map<String, dynamic> trk) {
    final i = _mc.queue.indexWhere((e) => '${e['id']}' == _id(trk));
    if (i >= 0) _mc.jumpTo(i);
  }
  void _remove(Map<String, dynamic> trk) {
    final i = _mc.queue.indexWhere((e) => '${e['id']}' == _id(trk));
    if (i >= 0) _mc.removeFromQueue(i);
  }

  Widget _animTile(Map<String, dynamic> trk, Animation<double> anim, bool current) {
    final c = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
    return SizeTransition(sizeFactor: c, axisAlignment: -1.0,
        child: FadeTransition(opacity: c, child: _tile(trk, current)));
  }

  Widget _tile(Map<String, dynamic> trk, bool current) {
    final f = CvTokens.of(context).format;
    return CvListRow(
      radius: CvRadius.sm,
      padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s1),
      onTap: () => _jump(trk),
      selected: current,
      leading: ClipRRect(borderRadius: CvRadius.brSm, child: SizedBox(width: 44, height: 44,
          child: CachedNetworkImage(imageUrl: _mc.coverUrl(trk), fit: BoxFit.cover, memCacheWidth: decodeCap(context, 44),
              errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface2)))),
      title: '${trk['title']}',
      titleWidget: Text('${trk['title']}', maxLines: 1, overflow: TextOverflow.ellipsis,
          style: CvType.body(f).copyWith(fontWeight: FontWeight.w600, color: current ? CvSelected.ink(f) : CvColors.text1, height: 1.25)),
      subtitle: '${trk['artist']}',
      trailing: current
          ? Padding(padding: const EdgeInsets.only(right: CvSpace.s3),
              child: Icon(Icons.equalizer_rounded, color: CvSelected.ink(f), size: CvSizes.iconMd))
          : widget.removable
              ? CvIconButton(icon: Icons.close_rounded, tooltip: tr('Retirer de la file'), round: false, onPressed: () => _remove(trk))
              : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty) {
      return CvEmpty(icon: Icons.queue_music_rounded, title: tr("File d'attente vide"));
    }
    return AnimatedList(
      key: _key,
      padding: widget.padding,
      controller: _scroll,
      primary: false,
      initialItemCount: _items.length,
      itemBuilder: (c, i, anim) =>
          i < _items.length ? _animTile(_items[i], anim, i == 0) : const SizedBox.shrink(),
    );
  }
}

// ── PLEIN ÉCRAN IMMERSIF MUSIQUE (façon Spotify) ────────────────────────────────
// Fond = bannière de l'artiste (floutée) ; pochette + titre + artiste en bas à gauche.
// Un TAP révèle/masque (avec fondu) : retour, barre de progression, suivant/pause/précédent.
class _ImmersiveMusicScreen extends StatefulWidget {
  final Api api;
  const _ImmersiveMusicScreen({required this.api});
  @override
  State<_ImmersiveMusicScreen> createState() => _ImmersiveMusicScreenState();
}

class _ImmersiveMusicScreenState extends State<_ImmersiveMusicScreen> {
  final MusicController _mc = MusicController.instance;
  bool _show = true;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    _armHide();
    // Un participant qui arrive ou qui part doit se voir tout de suite ici.
    JamController.instance.addListener(_onJam);
  }

  void _onJam() { if (mounted) setState(() {}); }

  @override
  void dispose() {
    JamController.instance.removeListener(_onJam);
    _hide?.cancel();
    super.dispose();
  }

  void _armHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(milliseconds: 3800), () {
      if (mounted) setState(() => _show = false);
    });
  }

  void _tap() {
    setState(() => _show = !_show);
    if (_show) _armHide();
  }

  Widget _cover(Map<String, dynamic> t, {double icon = 26}) {
    if (t['local'] == true) return localCoverFor(t, icon);
    final url = _mc.coverUrl(t);
    if (url.isEmpty) return musicGrad('${t['title'] ?? ''}${t['artist'] ?? ''}', icon);
    // Décodage à la taille RÉELLE d'affichage (case × densité) au lieu de la pochette
    // ID3 plein format (1000-3000px) → moins de RAM + plus de saccade évitée, net identique.
    return LayoutBuilder(builder: (ctx, cons) {
      final w = cons.hasBoundedWidth ? cons.maxWidth : 200.0;
      return CachedNetworkImage(imageUrl: url, fit: BoxFit.cover,
          memCacheWidth: decodeCap(ctx, w),
          errorWidget: (a, b, c) => musicGrad('${t['title'] ?? ''}${t['artist'] ?? ''}', icon),
          placeholder: (a, b) => const ColoredBox(color: CvColors.surface2));
    });
  }

  // Toute touche (D-pad, OK) révèle d'abord les contrôles cachés.
  KeyEventResult _onKey(FocusNode n, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (!_show) { setState(() => _show = true); _armHide(); return KeyEventResult.handled; }
    _armHide();
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final safeTop = MediaQuery.paddingOf(context).top;
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: AnimatedBuilder(
        animation: _mc,
        builder: (c, _) {
          final t = _mc.track;
          if (t == null) {
            WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) Navigator.of(context).maybePop(); });
            return const SizedBox.shrink();
          }
          final artist = '${t['artist'] ?? ''}';
          final artist0 = artist.split(RegExp(r'[,&/]')).first.trim();
          final banner = (t['local'] == true || artist0.isEmpty) ? '' : widget.api.musicArtistImgUrl(artist0);
          final dur = CvMotion.of(context, CvMotion.base);
          // Zone de geste plein écran : un tap révèle / masque les contrôles.
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _tap,
            child: Stack(fit: StackFit.expand, children: [
              // Fond : bannière artiste (ou pochette) FLOUTÉE UNE FOIS + voile sombre.
              RepaintBoundary(child: Stack(fit: StackFit.expand, children: [
                ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                  child: banner.isNotEmpty
                      ? CachedNetworkImage(imageUrl: banner, fit: BoxFit.cover, memCacheWidth: 240,
                          errorWidget: (a, b, e) => _cover(t, icon: 90))
                      : _cover(t, icon: 90),
                ),
                const ColoredBox(color: CvColors.scrim),
                const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.playerBottom)),
              ])),
              // Pochette + titre + artiste (bas-gauche), remontés au-dessus des contrôles.
              AnimatedPositioned(
                duration: dur, curve: CvMotion.standard,
                left: CvSpace.s8, right: CvSpace.s8, bottom: _show ? 236 : 108,
                child: CvTrackTransition(
                  trackId: '${t['id'] ?? ''}', forward: _mc.trackForward,
                  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    ClipRRect(borderRadius: CvRadius.brLg,
                        child: SizedBox(width: 132, height: 132, child: _cover(t))),
                    const SizedBox(width: CvSpace.s5),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      CvTrackTitle('${t['title'] ?? ''}', maxLines: 2, style: CvType.display(f)),
                      const SizedBox(height: CvSpace.s2),
                      Text(artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: CvType.titleLg(f).copyWith(color: CvColors.text2)),
                    ])),
                  ]),
                ),
              ),
              // Contrôles : masqués = hors du parcours du focus (ExcludeFocus) et du toucher.
              ExcludeFocus(
                excluding: !_show,
                child: IgnorePointer(ignoring: !_show, child: AnimatedOpacity(
                  opacity: _show ? 1 : 0,
                  duration: _show ? dur : CvMotion.of(context, CvMotion.slow),
                  curve: CvMotion.standard,
                  child: Stack(fit: StackFit.expand, children: [
                    Positioned(top: safeTop + CvSpace.s2, left: CvSpace.s2,
                      child: CvIconButton(icon: Icons.keyboard_arrow_down_rounded, tooltip: tr('Réduire'),
                          onPressed: () => Navigator.of(context).maybePop())),
                    Positioned(left: CvSpace.s6, right: CvSpace.s6, bottom: CvSpace.s8,
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        _progress(),
                        const SizedBox(height: CvSpace.s2),
                        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                          CvIconButton(icon: Icons.shuffle_rounded, tooltip: tr('Aléatoire'), round: false,
                              toggled: _mc.shuffle, toggledColor: CvColors.accent,
                              onPressed: () { _mc.setShuffle(!_mc.shuffle); _armHide(); }),
                          CvIconButton(icon: Icons.skip_previous_rounded, tooltip: tr('Précédent'), round: false, size: CvButtonSize.lg,
                              onPressed: () { _mc.prev(); _armHide(); }),
                          CvFocusable(
                            onTap: () { _mc.toggle(); _armHide(); },
                            autofocus: true,
                            radius: 40,
                            focusScale: CvFocusStyle.controlScaleFor(context),
                            semanticLabel: _mc.playing ? tr('Pause') : tr('Lecture'),
                            child: Container(width: 72, height: 72,
                                decoration: const BoxDecoration(shape: BoxShape.circle, color: CvColors.cta),
                                child: Icon(_mc.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                    color: CvColors.ctaInk, size: 40)),
                          ),
                          CvIconButton(icon: Icons.skip_next_rounded, tooltip: tr('Suivant'), round: false, size: CvButtonSize.lg,
                              onPressed: () { _mc.next(); _armHide(); }),
                          CvIconButton(
                              icon: _mc.repeat == 2 ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                              tooltip: tr('Répéter'), round: false,
                              toggled: _mc.repeat != 0, toggledColor: CvColors.accent,
                              onPressed: () { _mc.cycleRepeat(); _armHide(); }),
                        ]),
                      ])),
                  ]),
                )),
              ),
            ]),
          );
        },
      )),
    );
  }

  // Barre de progression : pendant le GLISSÉ, seul positionN bouge (pouce + temps) ;
  // le vrai seek audio part UNE fois au relâchement (APK-SEC-09).
  Widget _progress() {
    final f = CvTokens.of(context).format;
    return ValueListenableBuilder<Duration>(
      valueListenable: _mc.positionN,
      builder: (c, pos, __) {
        final dur = _mc.duration.inMilliseconds.toDouble();
        final p = dur <= 0 ? 0.0 : pos.inMilliseconds.toDouble().clamp(0, dur);
        return Column(mainAxisSize: MainAxisSize.min, children: [
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              activeTrackColor: CvColors.text1, inactiveTrackColor: CvColors.progressTrack, thumbColor: CvColors.text1),
            child: Slider(value: p.toDouble(), min: 0, max: dur <= 0 ? 1 : dur,
                onChanged: (v) { _mc.positionN.value = Duration(milliseconds: v.round()); _armHide(); },
                onChangeEnd: (v) { _mc.seek(Duration(milliseconds: v.round())); _armHide(); }),
          ),
          Padding(padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(_fmtDur(pos), style: CvType.playerTime(f).copyWith(color: CvColors.text2)),
              Text(_fmtDur(_mc.duration), style: CvType.playerTime(f).copyWith(color: CvColors.text2)),
            ])),
        ]);
      },
    );
  }

  String _fmtDur(Duration d) {
    final m = d.inMinutes, s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

/// En-tête ÉPINGLÉ des onglets Musique (hauteur fixe) — reste visible pendant que le
/// titre « Musique » s'escamote au défilement. Fond fondu bg → transparent (sans flou).
class _TabsHeaderDelegate extends SliverPersistentHeaderDelegate {
  final double height;
  final Widget child;
  _TabsHeaderDelegate({required this.height, required this.child});
  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;
  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) =>
      SizedBox.expand(child: child);
  @override
  bool shouldRebuild(covariant _TabsHeaderDelegate oldDelegate) => true;
}

/// Page ARTISTE AUTONOME (poussée en cliquant un artiste depuis « en lecture », ou
/// depuis les artistes similaires) — IDENTIQUE à la page artiste de la section Musique :
/// bannière + « Artiste vérifié » + auditeurs + Lire (mix) + Populaires + Discographie
/// + À propos + « Fans aiment aussi ». Tout défile, façon Spotify.
class ArtistScreen extends StatefulWidget {
  final String name;
  const ArtistScreen(this.name, {super.key});
  @override
  State<ArtistScreen> createState() => _ArtistScreenState();
}

class _ArtistScreenState extends State<ArtistScreen> {
  final MusicController _mc = MusicController.instance;
  Api get _api => _mc.api;
  Map<String, dynamic> _profile = {};
  List<dynamic> _albums = [], _top = [], _similar = [];
  bool _bioExpanded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final al = await _api.musicAlbums(artist: widget.name);
    if (!mounted) return;
    setState(() => _albums = al);
    _api.musicArtistProfile(widget.name).then((p) { if (mounted) setState(() => _profile = p); });
    _api.musicArtistTop(widget.name).then((v) { if (mounted) setState(() => _top = v); });
    _api.musicArtistSimilar(widget.name).then((v) { if (mounted) setState(() => _similar = v); });
  }

  String _fmt(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1).replaceAll('.0', '')} M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1).replaceAll('.0', '')} k';
    return '$n';
  }

  Widget _cover(String id, double ph, {String seed = ''}) {
    final url = _api.musicCoverUrl(id);
    if (url.isEmpty) return musicGrad(seed.isEmpty ? id : seed, ph);
    return CachedNetworkImage(imageUrl: url, fit: BoxFit.cover, width: double.infinity, height: double.infinity,
        memCacheWidth: 384,   // vignettes discographie/populaires : plafonne le décodage plein-res
        errorWidget: (a, b, e) => musicGrad(seed.isEmpty ? id : seed, ph),
        placeholder: (a, b) => const ColoredBox(color: CvColors.surface2));
  }

  Future<void> _playAlbum(Map<String, dynamic> a) async {
    final trk = await _api.musicAlbum('${a['key']}');
    if (mounted && trk.isNotEmpty) _mc.play(trk, 0);
  }

  // Ligne « Populaire » : rang (égaliseur quand il joue) · pochette · titre.
  Widget _trackRow(int i, Map<String, dynamic> trk, CvFormat f) {
    final cid = trk['has_cover'] == 1 ? '${trk['id']}' : '${trk['cover_id'] ?? ''}';
    return ValueListenableBuilder<String>(
      valueListenable: _mc.currentIdN,
      builder: (c, curId, __) {
        final playing = curId.isNotEmpty && curId == '${trk['id']}';
        return CvListRow(
          radius: CvRadius.sm,
          padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s1),
          onTap: () => _mc.play(_top, i),
          leading: Row(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(width: 28, child: playing
                ? const Icon(Icons.equalizer_rounded, color: CvColors.accent, size: CvSizes.iconMd)
                : Text('${i + 1}', textAlign: TextAlign.center,
                    style: CvType.caption(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular))),
            const SizedBox(width: CvSpace.s2),
            ClipRRect(borderRadius: CvRadius.brSm,
                child: SizedBox(width: 48, height: 48, child: _cover(cid, 14, seed: '${trk['title']}'))),
          ]),
          title: '${trk['title']}',
          selected: playing,
          meta: trk['duration'] is num ? _fmtDur((trk['duration'] as num).toInt()) : null,
        );
      },
    );
  }

  String _fmtDur(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final g = CvSpace.gutter(f);
    final r = Responsive.of(context);
    final p = _profile;
    final hero = '${p['hero_image'] ?? p['image'] ?? ''}';
    final ml = (p['monthly_listeners'] is int) ? p['monthly_listeners'] as int : 0;
    final followers = (p['followers'] is int) ? p['followers'] as int : 0;
    final genre = '${p['genre'] ?? ''}';
    final bio = '${p['bio'] ?? ''}';
    final verified = p['verified'] == true;   // badge UNIQUEMENT si le serveur l'affirme (APK-SEC-18)
    final sub = ml > 0 ? tr('{n} auditeurs mensuels', {'n': _fmt(ml)}) : (followers > 0 ? tr('{n} abonnés', {'n': _fmt(followers)}) : '');
    final circle = 104.0 * r.tileScale;
    final lab = CvType.label(f);
    return Scaffold(backgroundColor: CvColors.bg, body: ListView(padding: EdgeInsets.zero, children: [
      // ── BANNIÈRE ──
      SizedBox(height: f.isTv ? 460 : (f.isTablet ? 400 : 320), child: Stack(fit: StackFit.expand, children: [
        hero.isEmpty
            ? const ColoredBox(color: CvColors.surface1)
            : CachedNetworkImage(imageUrl: hero, fit: BoxFit.cover, alignment: const Alignment(0, -0.2),
                memCacheWidth: decodeCap(context, MediaQuery.sizeOf(context).width),
                errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface1),
                placeholder: (a, b) => const ColoredBox(color: CvColors.surface1)),
        const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroTop)),
        const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroBottom)),
        Positioned(top: CvSpace.s2, left: g - CvSpace.s2, child: SafeArea(child: CvIconButton(
            icon: Icons.arrow_back_rounded, tooltip: tr('Retour'), onPressed: () => Navigator.of(context).maybePop()))),
        Positioned(left: g, right: g, bottom: CvSpace.s4, child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          if (verified) Padding(
            padding: const EdgeInsets.only(bottom: CvSpace.s1),
            child: Row(children: [
              const Icon(Icons.verified_rounded, color: CvColors.accent, size: CvSizes.iconSm),
              const SizedBox(width: CvSpace.s1),
              Text(tr('Artiste vérifié'), style: CvType.caption(f).copyWith(color: CvColors.text1)),
            ]),
          ),
          Text(widget.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.display(f)),
          if (sub.isNotEmpty) Padding(padding: const EdgeInsets.only(top: CvSpace.s1),
              child: Text(sub, style: CvType.bodySm(f).copyWith(color: CvColors.text2))),
        ])),
      ])),
      // ── Lecture (mix artiste) + Radio + genre/albums ──
      Padding(padding: EdgeInsets.fromLTRB(g, CvSpace.s4, g, 0), child: Wrap(
        spacing: CvSpace.s3, runSpacing: CvSpace.s2, crossAxisAlignment: WrapCrossAlignment.center, children: [
          CvButton.play(label: tr('Lecture'), autofocus: f.isTv, onPressed: () async {
            final trk = await _api.musicMix('artist', value: widget.name);
            if (mounted && trk.isNotEmpty) _mc.play(trk, 0);
          }),
          // RADIO de l'artiste : joue des titres d'artistes SIMILAIRES (variété)
          CvButton.secondary(label: tr('Radio'), icon: Icons.radio_rounded, onPressed: () async {
            final trk = await _api.musicRadio('', artist: widget.name, limit: 40);
            if (mounted && trk.isNotEmpty) _mc.play(trk, 0);
          }),
          Text([if (genre.isNotEmpty) genre, trn(_albums.length, '{n} album', '{n} albums')].join(' · '),
              style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
        ],
      )),
      // ── Populaires ──
      if (_top.isNotEmpty) ...[
        Padding(padding: EdgeInsets.symmetric(horizontal: g), child: CvSectionTitle(tr('Populaires'))),
        Padding(padding: EdgeInsets.symmetric(horizontal: g - CvSpace.s2), child: Column(children: [
          for (final e in _top.take(5).toList().asMap().entries) _trackRow(e.key, Map<String, dynamic>.from(e.value as Map), f),
        ])),
      ],
      // ── Discographie ──
      if (_albums.isNotEmpty) ...[
        Padding(padding: EdgeInsets.symmetric(horizontal: g), child: CvSectionTitle(tr('Discographie'))),
        GridView.builder(shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(g, CvSpace.s1, g, CvSpace.s1),
          gridDelegate: r.grid(130, ratio: 0.70, gap: CvSpace.cardGap(f), runGap: CvSpace.s4),
          itemCount: _albums.length,
          itemBuilder: (c, i) {
            final a = Map<String, dynamic>.from(_albums[i] as Map);
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              AspectRatio(aspectRatio: 1, child: CvFocusable(
                onTap: () => _playAlbum(a),
                radius: CvRadius.card(f),
                semanticLabel: '${a['album']}',
                child: ClipRRect(borderRadius: CvRadius.brCard(f),
                    child: _cover('${a['cover_id'] ?? ''}', 40, seed: '${a['album']}${a['artist'] ?? ''}')),
              )),
              const SizedBox(height: CvSpace.s2),
              Text('${a['album']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.label(f)),
              Text('${a['year'] ?? ''}', maxLines: 1, style: CvType.caption(f).copyWith(color: CvColors.text2)),
            ]);
          },
        ),
      ],
      // ── À propos ──
      if (bio.isNotEmpty) Padding(padding: EdgeInsets.symmetric(horizontal: g), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CvSectionTitle(tr('À propos')),
        Text(bio, maxLines: _bioExpanded ? 100 : 4, overflow: TextOverflow.ellipsis,
            style: CvType.body(f).copyWith(color: CvColors.text2)),
        const SizedBox(height: CvSpace.s1),
        CvButton.ghost(label: _bioExpanded ? tr('Voir moins') : tr('Voir plus'), size: CvButtonSize.sm,
            onPressed: () => setState(() => _bioExpanded = !_bioExpanded)),
      ])),
      // ── Fans aiment aussi ──
      if (_similar.isNotEmpty) ...[
        Padding(padding: EdgeInsets.symmetric(horizontal: g), child: CvSectionTitle(tr('Fans aiment aussi'))),
        SizedBox(
          height: circle + CvSpace.s2 + (lab.fontSize ?? 14) * (lab.height ?? 1.2) + CvSpace.trackPadY(f) * 2 + 4,
          child: ListView.separated(scrollDirection: Axis.horizontal, clipBehavior: Clip.none,
            padding: EdgeInsets.symmetric(horizontal: g, vertical: CvSpace.trackPadY(f)),
            itemCount: _similar.length, separatorBuilder: (_, __) => SizedBox(width: CvSpace.cardGap(f)),
            itemBuilder: (c, i) {
              final s = Map<String, dynamic>.from(_similar[i] as Map);
              return SizedBox(width: circle, child: Column(children: [
                CvFocusable(
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ArtistScreen('${s['name']}'))),
                  radius: circle,
                  semanticLabel: '${s['name']}',
                  child: ClipOval(child: SizedBox(width: circle, height: circle, child: CachedNetworkImage(
                      imageUrl: '${s['image'] ?? ''}', fit: BoxFit.cover, memCacheWidth: decodeCap(context, circle),
                      errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface2,
                          child: Icon(Icons.person_rounded, color: CvColors.text3))))),
                ),
                const SizedBox(height: CvSpace.s2),
                Text('${s['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: lab),
              ]));
            },
          ),
        ),
      ],
      SizedBox(height: CvSpace.s10 + MediaQuery.viewPaddingOf(context).bottom),
    ]));
  }
}

/// Page « EN LECTURE » façon Spotify — pochette + contrôles + paroles + à-propos de
/// l'artiste + titres populaires + artistes similaires + file d'attente, TOUT en verre.
/// Ouverture en glissé du bas ; fermeture par la flèche OU un glissé du doigt vers le bas.
class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({super.key});

  /// Route qui remonte du bas (comme Spotify). opaque:false → on VOIT la page derrière
  /// pendant qu'on glisse pour fermer (fond translucide/verre). Ouverture DOUCE : montée
  /// modérée + fondu + léger zoom (pas un slide brutal du tout en bas).
  static Route<void> route() => PageRouteBuilder(
        opaque: false,
        barrierColor: Colors.transparent,
        transitionDuration: const Duration(milliseconds: 320),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (c, a, b) => const NowPlayingScreen(),
        transitionsBuilder: (c, a, b, child) {
          final cv = CurvedAnimation(parent: a, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
          return FadeTransition(
            opacity: cv,
            child: SlideTransition(
              position: Tween<Offset>(begin: const Offset(0, 0.28), end: Offset.zero).animate(cv),
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.96, end: 1.0).animate(cv),
                child: child,
              ),
            ),
          );
        },
      );

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  final MusicController _mc = MusicController.instance;
  bool _showLyrics = false;
  bool _liked = false;
  Set<String> _plLikedIds = {};   // ids likés → le ♥ reflète l'état RÉEL du titre courant
  String _rightMode = 'artist';   // panneau DROIT (2 colonnes) : 'artist' · 'queue' · 'playlist'
  String? _plAddId;               // titre en cours d'ajout à une playlist (mode 'playlist')
  List<dynamic> _npPlaylists = []; // playlists chargées pour le sélecteur du panneau droit
  bool _plLoading = false;
  String _lastArtist = '', _lastTrackId = '';
  String? _clipId;              // id du CLIP vidéo du titre courant (null = pas de clip → bouton grisé)
  bool _clipChecked = false;    // la recherche de clip du titre courant a répondu (« Pas de clip » sûr)
  VideoPlayerController? _clipCtrl;   // clip joué EN LIGNE dans la fiche (façon canvas Spotify)
  bool _clipMode = false, _clipPlayingLast = false;
  // MODE VIDÉO « collant » : quand actif, chaque titre qui a un clip le joue en vidéo
  // (synchronisé à la musique), les titres SANS clip passent en audio (pochette).
  bool _videoMode = false, _clipAdvancing = false;
  Map<String, dynamic> _profile = {};
  List<dynamic> _similar = [], _top = [];
  double _dragDy = 0;           // glissé VERTICAL en cours (fermeture, révèle la page dessous)
  Color _bg1 = CvColors.bg;     // couleur DOMINANTE de la pochette (fond adaptatif)
  // CARROUSEL de pochettes : glisser gauche/droite fait défiler les pochettes de la file
  // et on VOIT la pochette voisine arriver pendant le glissé (façon Spotify).
  PageController? _pageCtrl;
  bool _pageBusy = false;       // garde : évite la boucle sync ↔ onPageChanged
  final ValueNotifier<double?> _clipDragN = ValueNotifier<double?>(null);   // glissé de la barre du clip

  Api get _api => _mc.api;
  String get _artist0 {
    final a = '${_mc.track?['artist'] ?? ''}';
    return a.split(RegExp(r'[,&/]')).first.trim();
  }

  @override
  void initState() {
    super.initState();
    // Un participant qui arrive ou qui part doit se voir tout de suite ici.
    JamController.instance.addListener(_onJamNP);
    _pageCtrl = PageController(initialPage: _mc.index < 0 ? 0 : _mc.index);
    // Le MODE VIDÉO persiste entre les ouvertures : si on l'avait laissé actif, on
    // reprend en vidéo (le 1er _sync ré-ouvrira le clip du titre courant).
    _videoMode = _mc.videoPreferred;
    if (_videoMode) _mc.suppressAutoplay = true;
    // État du ♥ : charge les ids likés → le cœur reflète l'état réel du titre courant.
    _api.musicLikedIds().then((s) {
      if (!mounted) return;
      setState(() { _plLikedIds = s; _liked = _plLikedIds.contains('${_mc.track?['id'] ?? ''}'); });
    });
    // Changement de titre / d'artiste : écouté sur le contrôleur (et plus appelé dans build,
    // qui lançait requêtes et setState à chaque reconstruction — APK-SEC-28).
    _mc.addListener(_sync);
    _sync();
  }

  void _onJamNP() { if (mounted) setState(() {}); }

  @override
  void dispose() {
    JamController.instance.removeListener(_onJamNP);
    // Écran fermé : l'audio doit rejouer normalement (mini-lecteur), même si le MODE VIDÉO
    // reste mémorisé (videoPreferred) pour la prochaine ouverture.
    _mc.suppressAutoplay = false;
    // Fermé pendant un clip → la musique reprend AU MÊME MOMENT que la vidéo (en audio).
    if (_clipMode && _clipCtrl != null) {
      final pos = _clipCtrl!.value.position;
      if (pos > Duration.zero) _mc.seek(pos);
      _mc.resume();
    }
    _mc.removeListener(_sync);
    _clipDragN.dispose();
    _clipCtrl?.removeListener(_onClipTick);
    _clipCtrl?.dispose();
    _pageCtrl?.dispose(); super.dispose();
  }

  // Titre suivant/précédent (boutons) — le carrousel se synchronise via _sync().
  void _go(int dir) { if (dir > 0) { _mc.next(); } else { _mc.prev(); } }

  // Détecte le changement de titre/artiste : (re)charge profil/​similaires/​populaires + couleur.
  void _sync() {
    if (!mounted) return;
    final t = _mc.track;
    if (t == null) return;
    final id = '${t['id']}';
    if (id != _lastTrackId) {
      _lastTrackId = id; _liked = _plLikedIds.contains(id); _clipId = null; _clipChecked = false;
      _clipAdvancing = false; _extractColor(t);
      // Y a-t-il un clip vidéo pour ce titre ? (→ bouton « Clip » actif, sinon grisé « Pas de clip »)
      _api.mvForTrack('${t['title'] ?? ''}', '${t['artist'] ?? ''}').then((cid) {
        if (!mounted || '${_mc.track?['id']}' != id) return;
        setState(() { _clipId = cid; _clipChecked = true; });
        // MODE VIDÉO collant : on enchaîne tout seul en vidéo/audio selon le titre. L'audio
        // du contrôleur musique est déjà SUPPRIMÉ (suppressAutoplay) → pas de double son.
        if (_videoMode) {
          if (cid != null) {
            // Synchronise sur la position musique (utile à la réouverture ; = 0 en enchaînement).
            _playClipFor(cid, seekTo: _mc.position);
          } else if (_clipMode) {
            // On sortait d'un clip → titre suivant SANS clip : on lâche le clip et on lance
            // l'AUDIO (chargé en pause) depuis le début du titre. On reste en mode vidéo.
            _exitClip(resumeMusic: false, keepPosition: false)
                .then((_) { if (mounted && _videoMode) _mc.resume(); });
          } else {
            _mc.resume();               // titre sans clip, pas de clip en cours → juste l'audio
          }
        }
      });
    }
    final a = _artist0;
    if (a.isNotEmpty && a != _lastArtist) {
      _lastArtist = a; _profile = {}; _similar = []; _top = [];
      _api.musicArtistProfile(a).then((p) { if (mounted) setState(() => _profile = p); });
      _api.musicArtistTop(a).then((v) { if (mounted) setState(() => _top = v); });
      _api.musicArtistSimilar(a).then((v) { if (mounted) setState(() => _similar = v); });
    }
    // Aligne le carrousel de pochettes sur l'index courant (boutons suiv/préc, auto-next).
    final pc = _pageCtrl;
    if (pc != null && pc.hasClients && !_pageBusy && _mc.index >= 0) {
      final page = pc.page?.round() ?? _mc.index;
      if (page != _mc.index) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || pc.hasClients == false || (pc.page?.round() ?? -1) == _mc.index) return;
          final offset = _mc.index - (pc.page?.round() ?? _mc.index);
          final duration = CvMotion.of(context, const Duration(milliseconds: 320));
          _pageBusy = true;
          if (duration == Duration.zero || offset.abs() != 1 || (offset > 0) != _mc.trackForward) {
            pc.jumpToPage(_mc.index);
            _pageBusy = false;
          } else {
            pc.animateToPage(_mc.index, duration: duration, curve: Curves.easeOutCubic)
                .whenComplete(() {
              _pageBusy = false;
              if (mounted && pc.hasClients && pc.page?.round() != _mc.index) _sync();
            });
          }
        });
      }
    }
  }

  // Couleur de fond déjà calculée, par URL de pochette → on ne re-décode/re-quantifie pas la
  // même pochette à chaque retour sur le titre (le PaletteGenerator tourne sur l'isolate UI).
  final Map<String, Color> _bgCache = {};

  // Extrait la couleur dominante de la pochette → teinte le fond (façon Spotify).
  Future<void> _extractColor(Map<String, dynamic> t) async {
    ImageProvider provider;
    String key;
    if (_mc.isLocal(t)) {
      final id = (t['local_id'] as num?)?.toInt() ?? 0;
      final lt = LocalMusic.instance.byLocalId(id);
      final path = lt == null ? null : await LocalMusic.instance.artFor(lt);
      if (path == null) { if (mounted) setState(() => _bg1 = CvColors.bg); return; }
      provider = FileImage(File(path));
      key = 'file:$path';
    } else {
      final url = _mc.coverUrl(t);
      if (url.isEmpty) { if (mounted) setState(() => _bg1 = CvColors.bg); return; }
      provider = CachedNetworkImageProvider(url);
      key = url;
    }
    final hit = _bgCache[key];
    if (hit != null) { if (mounted) setState(() => _bg1 = hit); return; }
    try {
      final pal = await PaletteGenerator.fromImageProvider(
          provider, size: const Size(120, 120), maximumColorCount: 12);
      final col = pal.dominantColor?.color ?? pal.vibrantColor?.color ?? pal.mutedColor?.color;
      if (col != null) {
        // on l'assombrit pour un fond lisible.
        final hsl = HSLColor.fromColor(col);
        final bg = hsl.withLightness((hsl.lightness * 0.55).clamp(0.12, 0.42)).toColor();
        _bgCache[key] = bg;
        if (mounted) setState(() => _bg1 = bg);
      }
    } catch (_) {}
  }


  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _mc,
      builder: (context, _) {
        final t = _mc.track;
        if (t == null) {
          return Scaffold(backgroundColor: CvColors.bg,
              body: CvEmpty(icon: Icons.music_off_outlined, title: tr('Rien en lecture')));
        }
        // Scaffold TRANSPARENT (route opaque:false) : on aperçoit la page derrière.
        // On translate TOUT l'écran vers le bas quand on glisse pour fermer + coins
        // arrondis en haut → on découvre la page dessous, façon feuille Spotify.
        // Le fond pochette (_bg) couvre TOUT l'écran, barre d'état comprise : barre d'état
        // transparente à icônes CLAIRES, et barre du haut sans fond → aucun bandeau noir.
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiPolicy.overlayStyle,
          child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Transform.translate(
            offset: Offset(0, _dragDy),
            child: ClipRRect(
              borderRadius: BorderRadius.vertical(top: Radius.circular(_dragDy > 0 ? 26 : 0)),
              child: Stack(children: [
                Positioned.fill(child: _bg(t)),
                SafeArea(
                  child: Column(children: [
                    _topBar(),
                    // Téléphone/portrait = 1 colonne défilante ; tablette/TV en PAYSAGE = 2 colonnes
                    // (lecteur compact à gauche avec tous les boutons visibles, file d'attente OU
                    // infos artiste à droite).
                    Expanded(child: _twoCol ? _playerTwoColumn(t) : _playerSingle(t)),
                ]),
              ),
            ]),
          ),
        ),
        ),
        );
      },
    );
  }

  // Vrai layout 2 colonnes seulement sur grand écran EN PAYSAGE (tablette/TV) : là on a la
  // largeur pour poser le lecteur à gauche et la file/les infos artiste à droite.
  bool get _twoCol {
    final r = Responsive.of(context);
    final s = MediaQuery.of(context).size;
    return (r.isTablet || r.isTv) && s.width > s.height;
  }

  // Barre de progression « live » (se rafraîchit sur positionN, pas sur tout l'écran).
  Widget _seekLive() => ValueListenableBuilder<Duration>(
      valueListenable: _mc.positionN, builder: (_, __, ___) => _seek());

  // Emplacement média (clip vidéo · paroles · pochette). `side` borne la taille en 2 colonnes
  // (le clip tient alors dans `maxW` × `side`).
  Widget _mediaSlot(Map<String, dynamic> t, {double? side, double? maxW}) {
    if (_clipMode) return _clipView(maxW: maxW, maxH: side);
    if (_showLyrics) {
      return SizedBox(height: side ?? 340, child: _lyrics());
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: _dragCloseUpdate,
      onVerticalDragEnd: _dragCloseEnd,
      child: _art(t, forceSide: side));
  }

  // ── Layout TÉLÉPHONE / portrait : une seule colonne défilante (comportement d'origine) ──
  Widget _playerSingle(Map<String, dynamic> t) => Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(CvSpace.s5, CvSpace.s1, CvSpace.s5, CvSpace.s20 + CvSpace.s2),
          children: [
            const SizedBox(height: CvSpace.s6),
            _mediaSlot(t),
            SizedBox(height: _clipMode ? CvSpace.s4 : CvSpace.s8),
            _titleRow(t),
            const SizedBox(height: CvSpace.s3),
            _seekLive(),
            _controls(),
            const SizedBox(height: CvSpace.s5),   // pills (Playlist/Radio/Clip) descendues un peu
            _actions(t),
            _jamStrip(),
            _nextUp(),
            if (_profile.isNotEmpty) _artistAbout(),
            if (_top.isNotEmpty) _topTracks(),
            if (_similar.isNotEmpty) _similarArtists(),
            const SizedBox(height: CvSpace.s3),
          ],
        ),
      ));

  // ── Layout TABLETTE/TV paysage : lecteur À GAUCHE (titre, barre, commandes et boutons
  // d'action toujours visibles) + panneau À DROITE (file d'attente ou infos artiste) ────────
  Widget _playerTwoColumn(Map<String, dynamic> t) => Padding(
        padding: const EdgeInsets.fromLTRB(CvSpace.s5, CvSpace.s1, CvSpace.s4, CvSpace.s4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(flex: 6, child: LayoutBuilder(builder: (ctx, cons) => _leftColumn(t, cons))),
          const SizedBox(width: CvSpace.s4),
          // DROITE : file d'attente (si ouverte) sinon toutes les infos de l'artiste.
          Expanded(flex: 5, child: _rightPanel()),
        ]),
      );

  // Colonne GAUCHE du lecteur 2 colonnes. Sa mise en page dépend de la HAUTEUR RÉELLE,
  // calculée sur les jetons et la taille de texte (avant : 314 dp réservés « au jugé » +
  // pochette de 140 dp minimum → sur TV 960×540 et téléphone en paysage, le bas de la
  // colonne — commandes et boutons d'action — sortait de l'écran) :
  //  • EMPILÉE : pochette au-dessus (jusqu'à 300 dp) quand la place le permet ;
  //  • COMPACTE : pochette À CÔTÉ du titre sur un écran bas (TV 1080p, petite tablette) ;
  //  • et la colonne DÉFILE en dernier recours (téléphone en paysage) : jamais de débordement.
  Widget _leftColumn(Map<String, dynamic> t, BoxConstraints cons) {
    final f = CvTokens.of(context).format;
    final double w = cons.maxWidth < 460 ? cons.maxWidth : 460;
    final double h = cons.maxHeight;
    final double below = _belowArtHeight(t, w);
    final double heart = CvSizes.hitMin(f);
    const double artPad = 6; // le carrousel de pochettes fait `side + 6` de haut
    // EMPILÉE : pochette + 20 + titre (2 lignes max) + 12 + barre/commandes/actions.
    double stacked = h - artPad - CvSpace.s5 - _titleBlockHeight(t, w - heart) - CvSpace.s3 - below;
    if (stacked > w * 0.86) stacked = w * 0.86;
    if (stacked > 300) stacked = 300;
    final bool compact = !_showLyrics && stacked < 160;
    final Widget content;
    if (!compact) {
      content = Column(mainAxisSize: MainAxisSize.min, children: [
        _mediaSlot(t, side: stacked < 120 ? 120 : stacked, maxW: w),
        const SizedBox(height: CvSpace.s5),
        _titleRow(t),
        const SizedBox(height: CvSpace.s3),
        ..._playerFooter(t),
      ]);
    } else {
      // COMPACTE : pochette carrée à gauche du titre ; elle prend la hauteur qui reste.
      // Hauteur très courte (téléphone en paysage) : écarts resserrés, pochette 56 dp mini.
      final bool tight = h - artPad - CvSpace.s4 - below < 96;
      final double gapHead = tight ? CvSpace.s2 : CvSpace.s4;
      final double gapActions = tight ? CvSpace.s3 : CvSpace.s5;
      double side = h - artPad - gapHead - below + (CvSpace.s5 - gapActions);
      final double maxSide = w * 0.45 < 200 ? w * 0.45 : 200;
      if (side > maxSide) side = maxSide;
      if (side < 56) side = 56;
      // Clip en cours : vidéo 16:9 aussi large que permis (une vignette de 56 dp serait
      // inutilisable), au moins 96 dp de haut — quitte à faire défiler un peu.
      final double mediaW = _clipMode ? maxSide : side;
      final double mediaH = (_clipMode && side < 96) ? 96 : side;
      content = Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          SizedBox(width: mediaW, child: _mediaSlot(t, side: mediaH, maxW: mediaW)),
          const SizedBox(width: CvSpace.s4),
          Expanded(child: _titleRow(t)),
        ]),
        SizedBox(height: gapHead),
        ..._playerFooter(t, actionsGap: gapActions),
      ]);
    }
    // Centrée verticalement ; défile seulement si la hauteur ne suffit vraiment pas.
    return SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: h),
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460), child: content)),
      ),
    );
  }

  // Sous le titre : barre de progression, commandes, puis la rangée d'actions.
  List<Widget> _playerFooter(Map<String, dynamic> t, {double actionsGap = CvSpace.s5}) => [
        _seekLive(),
        _controls(),
        SizedBox(height: actionsGap),
        _actions(t),
      ];

  // Hauteur d'un texte tel qu'il sera rendu (style + taille de texte de l'utilisateur).
  double _textHeight(String text, TextStyle style, double maxWidth, int maxLines) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: maxLines,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: maxWidth < 1 ? 1 : maxWidth);
    final double hgt = tp.height;
    tp.dispose();
    return hgt;
  }

  // Hauteur du bloc titre (titre 2 lignes max + artistes) — au moins le bouton ♥.
  double _titleBlockHeight(Map<String, dynamic> t, double width) {
    final f = CvTokens.of(context).format;
    final double title = _textHeight('${t['title']}', CvType.headline(f), width, 2);
    // Les artistes s'affichent en liens séparés par « · » (Wrap) : on mesure ce texte-là.
    final double artist = _textHeight(_splitArtists('${t['artist']}').join('  ·  '),
        CvType.body(f).copyWith(fontWeight: FontWeight.w600), width, 3);
    final double hgt = title + CvSpace.s1 + artist;
    return hgt > CvSizes.hitMin(f) ? hgt : CvSizes.hitMin(f);
  }

  // Hauteur de barre + commandes + écart + actions pour une colonne de largeur `width`.
  double _belowArtHeight(Map<String, dynamic> t, double width) {
    final f = CvTokens.of(context).format;
    final ts = MediaQuery.textScalerOf(context);
    const double slider = 32;                                     // piste + halo du curseur (16 × 2)
    final double times = ts.scale(CvType.playerTime(f).fontSize ?? 13);   // hauteur de ligne 1,0
    final double controls = f.isTv ? 80 : 64;                     // Lecture/Pause (plus haut que ⏮ ⏭)
    return slider + times + controls + CvSpace.s5 + _actionsHeight(t, width) + CvSpace.s1;
  }

  // Panneau DROIT OPAQUE (DESIGN_SYSTEM §6.20 : aucun second flou) : en-tête + contenu
  // animé (Artiste · File · Playlist).
  Widget _rightPanel() {
    Widget content;
    switch (_rightMode) {
      case 'queue':    content = KeyedSubtree(key: const ValueKey('queue'), child: _queuePanel()); break;
      case 'playlist': content = KeyedSubtree(key: const ValueKey('playlist'), child: _playlistPanel()); break;
      default:         content = KeyedSubtree(key: const ValueKey('artist'), child: _artistPanel());
    }
    return Container(
      decoration: BoxDecoration(
        color: CvColors.surfaceOverlay,
        borderRadius: CvRadius.brLg,
        border: Border.all(color: CvColors.stroke1),
      ),
      child: Column(children: [
        _rightPanelHeader(),
        const Divider(height: 1, color: CvColors.stroke1),
        // Fondu enchaîné au changement de mode Artiste ↔ File ↔ Playlist.
        Expanded(child: AnimatedSwitcher(
          duration: CvMotion.of(context, CvMotion.base),
          switchInCurve: CvMotion.standard,
          switchOutCurve: CvMotion.exit,
          child: content,
        )),
      ]),
    );
  }

  // Infos ARTISTE du panneau droit (À suivre + à propos + populaires + similaires).
  Widget _artistPanel() {
    if (_profile.isEmpty && _top.isEmpty && _similar.isEmpty) {
      // Squelette dans une zone défilante figée : sur un panneau bas (téléphone en paysage),
      // les lignes en trop sont rognées au lieu de déborder.
      return const SingleChildScrollView(
        physics: NeverScrollableScrollPhysics(),
        padding: EdgeInsets.all(CvSpace.s4),
        child: CvSkeletonList(rows: 5),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(CvSpace.s3, CvSpace.s2, CvSpace.s3, CvSpace.s5),
      children: [
        _jamStrip(),
        _nextUp(),
        if (_profile.isNotEmpty) _artistAbout(),
        if (_top.isNotEmpty) _topTracks(),
        if (_similar.isNotEmpty) _similarArtists(),
        const SizedBox(height: CvSpace.s3),
      ],
    );
  }

  Widget _rightPanelHeader() {
    final f = CvTokens.of(context).format;
    // Mode playlist → en-tête « retour + titre » au lieu des onglets.
    if (_rightMode == 'playlist') {
      return Padding(padding: const EdgeInsets.all(CvSpace.s1), child: Row(children: [
        CvIconButton(icon: Icons.arrow_back_rounded, tooltip: tr('Retour'), round: false,
            onPressed: () => setState(() => _rightMode = 'artist')),
        Expanded(child: Text(tr('Ajouter à une playlist'), style: CvType.title(f))),
      ]));
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(CvSpace.s3, CvSpace.s2, CvSpace.s3, CvSpace.s2),
      child: CvSegmented<String>(
        segments: [CvSegment('artist', tr('Artiste')), CvSegment('queue', tr('File · {n}', {'n': _mc.queue.length}))],
        selected: _rightMode,
        onChanged: (m) => setState(() => _rightMode = m),
      ),
    );
  }

  // Sélecteur « Ajouter à une playlist » DANS le panneau droit : Titres likés + Créer + playlists.
  Widget _playlistPanel() {
    final id = _plAddId ?? '${_mc.track?['id'] ?? ''}';
    // On masque la playlist « likés » de la liste (elle a sa propre ligne dédiée en haut).
    final pls = _npPlaylists.where((p) {
      final n = '${(p as Map)['name'] ?? ''}'.toLowerCase();
      return !(n.contains('lik') || n.contains('coup de'));
    }).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(CvSpace.s2, CvSpace.s2, CvSpace.s2, CvSpace.s5),
      children: [
        _plRow(Icons.favorite_rounded, tr('Titres likés'), tr('Ajout direct à tes coups de cœur'), accent: true, onTap: () {
          _api.musicFeedback(id, 'like');
          _plLikedIds.add(id);
          if (id == '${_mc.track?['id']}') setState(() => _liked = true);
          _glassSnack(tr('Ajouté aux Titres likés'), icon: Icons.favorite_rounded, accent: true);
          setState(() => _rightMode = 'artist');
        }),
        _plRow(Icons.add_rounded, tr('Créer une playlist'), tr('Nouvelle liste avec ce titre'), onTap: () => _createAndAdd(id)),
        const Divider(height: CvSpace.s4, color: CvColors.stroke1),
        if (_plLoading)
          const CvSkeletonList(rows: 3, leading: 36)
        else if (pls.isEmpty)
          CvEmpty(icon: Icons.queue_music_rounded, title: tr('Aucune playlist'), message: tr('Crée la première ci-dessus.'))
        else ...pls.map((p) {
          final pm = Map<String, dynamic>.from(p as Map);
          final n = ((pm['count'] ?? 0) as num).toInt();
          return _plRow(Icons.queue_music_rounded, '${pm['name']}', trn(n, '{n} titre', '{n} titres'), onTap: () async {
            final ok = await _plAddChecked(_api, pm['id'] as int, id);
            if (!mounted) return;
            ok
                ? _glassSnack(tr('Ajouté à « {name} »', {'name': pm['name']}), icon: Icons.playlist_add_check_rounded, accent: true)
                : _glassSnack(tr('Échec de l\'ajout à « {name} »', {'name': pm['name']}), icon: Icons.error_outline_rounded, error: true);
            if (ok) setState(() => _rightMode = 'artist');
          });
        }),
      ],
    );
  }

  // Ligne du sélecteur de playlist (ligne de réglage v3, focalisable).
  Widget _plRow(IconData icon, String title, String sub, {VoidCallback? onTap, bool accent = false}) =>
      CvSettingTile(
        leading: Container(
          width: 36, height: 36,
          decoration: BoxDecoration(color: accent ? CvColors.accentSoft : CvColors.surface2, borderRadius: CvRadius.brMd),
          child: Icon(icon, color: accent ? CvColors.accent : CvColors.text2, size: CvSizes.iconMd),
        ),
        title: title,
        subtitle: sub,
        onTap: onTap,
      );

  Future<void> _loadNpPlaylists() async {
    setState(() => _plLoading = true);
    try { _npPlaylists = await _api.plList('music'); } catch (_) {}
    if (mounted) setState(() => _plLoading = false);
  }

  Future<void> _createAndAdd(String itemId) async {
    final name = await _cvAskText(context, title: tr('Nouvelle playlist'), hint: tr('Nom de la playlist'), confirm: tr('Créer'));
    if (name == null) return;
    final pid = await _api.plCreate(name, 'music');
    final ok = pid != null && await _plAddChecked(_api, pid, itemId);
    if (!mounted) return;
    if (pid == null) {
      _glassSnack(tr('Impossible de créer la playlist'), icon: Icons.error_outline_rounded, error: true);
      return;
    }
    ok
        ? _glassSnack(tr('Playlist « {name} » créée', {'name': name}), icon: Icons.playlist_add_check_rounded, accent: true)
        : _glassSnack(tr('Playlist créée, mais l\'ajout du titre a échoué'), icon: Icons.error_outline_rounded, error: true);
    await _loadNpPlaylists();
    if (mounted) setState(() => _rightMode = 'artist');
  }

  // File d'attente pour le PANNEAU DROIT : titre EN COURS + la suite (liste ANIMÉE, les
  // déjà-écoutés sont masqués), tap = saut.
  Widget _queuePanel() => AnimatedBuilder(animation: _mc, builder: (c, _) {
        if (_mc.queue.isEmpty || _mc.index < 0) {
          return CvEmpty(icon: Icons.queue_music_rounded, title: tr("File d'attente vide"));
        }
        return _QueueList(mc: _mc, removable: true, padding: const EdgeInsets.only(top: CvSpace.s1, bottom: CvSpace.s3));
      });

  // Bouton « file d'attente » : en 2 colonnes → bascule le panneau droit ; sinon → feuille du bas.
  void _openQueue() {
    if (_twoCol) { setState(() => _rightMode = _rightMode == 'queue' ? 'artist' : 'queue'); }
    else { _showQueue(); }
  }

  // Menu ⋮ du lecteur (feuille v3) : artiste · playlist · file · minuteur · pas intéressé · bloquer.
  void _showTrackMenu() {
    final t = _mc.track;
    if (t == null) return;
    final artist = _artist0;
    final id = '${t['id']}';
    final albumKey = '${t['album_key'] ?? ''}';
    final coverId = '${t['cover_id'] ?? t['id'] ?? ''}';
    final cachedEdition = MusicPhysicalCache.peek(_api, coverId, albumKey);
    final edition = cachedEdition?.formats.isNotEmpty == true ? cachedEdition! : MusicPhysicalEdition(
      t['physical'] is Map ? Map<String, dynamic>.from(t['physical']) : {});
    final selectedFormat = MusicPhysicalCache.choice(_api, coverId, albumKey) ?? edition.preferred;
    _cvMenuSheet(context,
        title: '${t['title'] ?? ''}',
        subtitle: '${t['artist'] ?? ''}',
        leading: CachedNetworkImage(imageUrl: _mc.coverUrl(t), fit: BoxFit.cover, memCacheWidth: decodeCap(context, 48),
            errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface2)),
        rows: (ctx) => [
              // Écouter à plusieurs — dans le menu ⋮, comme le reste des actions du titre.
              _cvMenuRow(Icons.groups_rounded,
                  JamController.instance.active ? tr("Jam · {n} à l'écoute", {'n': JamController.instance.listeners}) : tr('Écouter à plusieurs'),
                  () { Navigator.pop(ctx); JamSheet.show(context); }),
              _cvMenuRow(Icons.person_outline_rounded, artist.isEmpty ? tr("Aller à l'artiste") : tr('Aller à {artist}', {'artist': artist}),
                  () { Navigator.pop(ctx); if (artist.isNotEmpty) _openArtistPage(artist); }),
              _cvMenuRow(Icons.playlist_add_rounded, tr('Ajouter à une playlist'), () { Navigator.pop(ctx); _addToPlaylist(id); }),
              _cvMenuRow(Icons.queue_music_rounded, tr("Voir la file d'attente"), () { Navigator.pop(ctx); _openQueue(); }),
              _cvMenuRow(_mc.sleepActive ? Icons.bedtime_rounded : Icons.bedtime_outlined,
                  _mc.sleepActive ? tr('Minuteur de sommeil · actif') : tr('Minuteur de sommeil'),
                  () { Navigator.pop(ctx); _showSleepTimer(); }),
              _cvMenuRow(Icons.fullscreen_rounded, tr('Plein écran (pochette et artiste)'), () { Navigator.pop(ctx); _openImmersive(); }),
              _cvMenuRow(Icons.nightlight_round, tr('Mode veille musical'), () {
                Navigator.pop(ctx); ScreensaverHost.preview(context, music: true);
              }),
              _cvMenuRow(Icons.mic_rounded, tr('Paroles plein écran (karaoké)'), () { Navigator.pop(ctx); _openKaraoke(); }),
                _cvMenuRow(Icons.tune_rounded, tr('Style des paroles'), () { Navigator.pop(ctx); showMusicLyricsSettings(context); }),
              for (final format in edition.formats)
                _cvMenuRow(format == selectedFormat ? Icons.check_rounded : Icons.album_outlined,
                  tr('Support · {f}', {'f': format == 'cd' ? 'CD' : tr('Vinyle')}), () {
                    Navigator.pop(ctx); MusicPhysicalCache.choose(_api, coverId, albumKey, format);
                  }),
              _cvMenuRow(Icons.all_inclusive_rounded,
                  _mc.radioOff ? tr('Radio infinie · coupée') : tr('Radio infinie · activée'),
                  () { Navigator.pop(ctx); setState(() => _mc.radioOff = !_mc.radioOff);
                       _glassSnack(_mc.radioOff ? tr('Radio coupée : la lecture s\'arrête en fin de file') : tr('Radio infinie activée'), accent: !_mc.radioOff); }),
              const Divider(height: CvSpace.s2, color: CvColors.stroke1),
              _cvMenuRow(Icons.thumb_down_alt_outlined, tr('Pas intéressé'), () { Navigator.pop(ctx); _notInterested(id); }),
              _cvMenuRow(Icons.block_rounded, tr('Ne plus recommander ce titre'),
                  () { Navigator.pop(ctx); final cur = _mc.track; if (cur != null) _blockTrack(Map<String, dynamic>.from(cur)); }, danger: true),
              _cvMenuRow(Icons.block_rounded, artist.isEmpty ? tr('Ne plus recommander cet artiste') : tr('Ne plus recommander {artist}', {'artist': artist}),
                  () { Navigator.pop(ctx); _blockArtist(artist); }, danger: true),
              _cvMenuRow(Icons.visibility_off_outlined, tr('Titres et artistes exclus…'), () { Navigator.pop(ctx); _showExclusions(); }),
            ]);
  }

  // Feuille du minuteur de sommeil.
  void _showSleepTimer() {
    _cvMenuSheet(context,
        title: tr('Minuteur de sommeil'),
        subtitle: _mc.sleepActive ? tr('Un minuteur est en cours') : tr('La musique s\'arrête toute seule'),
        rows: (ctx) => [
              for (final m in const [15, 30, 45, 60])
                _cvMenuRow(Icons.timer_outlined, '$m minutes',
                    () { Navigator.pop(ctx); _mc.setSleepTimer(Duration(minutes: m)); _glassSnack(tr('Minuteur : {m} min', {'m': m}), icon: Icons.bedtime_rounded, accent: true); }),
              _cvMenuRow(Icons.music_note_rounded, tr('À la fin du titre'),
                  () { Navigator.pop(ctx); _mc.setSleepTimer(null, endOfTrack: true); _glassSnack(tr('Arrêt à la fin du titre'), icon: Icons.bedtime_rounded, accent: true); }),
              if (_mc.sleepActive)
                _cvMenuRow(Icons.close_rounded, tr('Annuler le minuteur'),
                    () { Navigator.pop(ctx); _mc.cancelSleepTimer(); _glassSnack(tr('Minuteur annulé')); }, danger: true),
            ]);
  }

  void _openKaraoke() {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => _KaraokeScreen(bg: _bg1, api: _api)));
  }

  // « Pas intéressé » : score négatif sur le titre (exclu de la radio) + on passe au suivant.
  void _notInterested(String id) {
    if (id.isEmpty) return;
    _api.musicFeedback(id, 'dislike');
    _glassSnack(tr('Titre marqué « pas intéressé »'), icon: Icons.thumb_down_alt_rounded);
    _mc.next();
  }

  // « Ne plus recommander ce titre » : exclu de la radio, des mix et de l'accueil (reste jouable à la main).
  Future<void> _blockTrack(Map<String, dynamic> t) async {
    final id = '${t['id'] ?? ''}';
    if (id.isEmpty) return;
    final ok = await _mc.blockTrack(t);
    if (!mounted) return;
    if (!ok) { _glassSnack(tr('Impossible pour le moment, réessaie.')); return; }
    CvToast.show(context, tr('« {title} » ne sera plus recommandé', {'title': t['title'] ?? tr('Ce titre')}), action: _undoLabel, onAction: () async {
      await _api.musicUnblockTrack(id);
    });
  }

  // Liste de ce qui n'est plus proposé : toucher une ligne la rétablit.
  Future<void> _showExclusions() async {
    final tracks = await _api.musicBlockedTracks();
    final artists = await _api.musicBlockedArtists();
    if (!mounted) return;
    _cvMenuSheet(context,
        title: tr('Ce qu\'on ne te propose plus'),
        subtitle: (tracks.isEmpty && artists.isEmpty) ? tr('Rien d\'exclu pour l\'instant') : tr('Touche une ligne pour la rétablir'),
        rows: (ctx) => [
              for (final a in artists)
                _cvMenuRow(Icons.undo_rounded, '$a · ${tr('artiste')}', () { Navigator.pop(ctx); _api.musicUnblockArtist(a); _glassSnack(tr('{name} rétabli', {'name': a})); }),
              for (final t in tracks)
                _cvMenuRow(Icons.undo_rounded, '${t['title'] ?? tr('Titre')} · ${t['artist'] ?? ''}', () { Navigator.pop(ctx); _api.musicUnblockTrack('${t['id']}'); _glassSnack(tr('Titre rétabli')); }),
            ]);
  }

  // « Ne plus recommander cet artiste » : bloque côté serveur (retiré de la radio/reco) + suivant.
  void _blockArtist(String name) {
    if (name.isEmpty) return;
    _api.musicBlockArtist(name);
    _glassSnack(tr('{artist} ne sera plus recommandé', {'artist': name}), icon: Icons.block_rounded, accent: true);
    _mc.next();
  }

  // Ajouter à une playlist sur TÉLÉPHONE : feuille du bas (comme la file).
  void _showPlaylistSheet(String itemId) async {
    await _loadNpPlaylists();
    if (!mounted) return;
    CvSheet.show<void>(context, title: tr('Ajouter à une playlist'), builder: (ctx) {
      final pls = _npPlaylists.where((p) {
        final n = '${(p as Map)['name'] ?? ''}'.toLowerCase();
        return !(n.contains('lik') || n.contains('coup de'));
      }).toList();
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _plRow(Icons.favorite_rounded, tr('Titres likés'), tr('Ajout direct à tes coups de cœur'), accent: true, onTap: () {
          _api.musicFeedback(itemId, 'like');
          _plLikedIds.add(itemId);
          if (itemId == '${_mc.track?['id']}') setState(() => _liked = true);
          Navigator.pop(ctx); _glassSnack(tr('Ajouté aux Titres likés'), icon: Icons.favorite_rounded, accent: true);
        }),
        _plRow(Icons.add_rounded, tr('Créer une playlist'), tr('Nouvelle liste avec ce titre'),
            onTap: () { Navigator.pop(ctx); _createAndAdd(itemId); }),
        const Divider(height: CvSpace.s4, color: CvColors.stroke1),
        if (pls.isEmpty)
          CvEmpty(icon: Icons.queue_music_rounded, title: tr('Aucune playlist'), message: tr('Crée la première ci-dessus.'))
        else ...pls.map((p) {
          final pm = Map<String, dynamic>.from(p as Map);
          final n = ((pm['count'] ?? 0) as num).toInt();
          return _plRow(Icons.queue_music_rounded, '${pm['name']}', trn(n, '{n} titre', '{n} titres'), onTap: () async {
            final ok = await _plAddChecked(_api, pm['id'] as int, itemId);
            if (ctx.mounted) Navigator.pop(ctx);
            if (!mounted) return;
            ok
                ? _glassSnack(tr('Ajouté à « {name} »', {'name': pm['name']}), icon: Icons.playlist_add_check_rounded, accent: true)
                : _glassSnack(tr('Échec de l\'ajout à « {name} »', {'name': pm['name']}), icon: Icons.error_outline_rounded, error: true);
          });
        }),
      ]);
    });
  }

  // Fond ADAPTATIF (DESIGN_SYSTEM §6.20) : pochette décodée petit et FLOUTÉE UNE SEULE FOIS
  // (ImageFiltered dans un RepaintBoundary — plus de BackdropFilter plein écran) + teinte
  // de la couleur dominante. Sans pochette, la teinte devient opaque.
  Widget _bg(Map<String, dynamic> t) {
    // TOUJOURS la POCHETTE du titre en cours — jamais la bannière de l'artiste (le fond
    // « sautait » dès que le profil artiste se chargeait).
    final local = _mc.isLocal(t);
    final img = local ? '' : _mc.coverUrl(t);
    final hasImg = local || img.isNotEmpty;
    return RepaintBoundary(child: Stack(fit: StackFit.expand, children: [
      const ColoredBox(color: CvColors.bg),
      if (hasImg)
        ImageFiltered(
          // `clamp` : les bords du flou gardent la couleur de la pochette (jamais de fondu vers
          // le noir du fond en haut de l'écran, derrière la barre d'état, quel que soit le moteur).
          imageFilter: ImageFilter.blur(sigmaX: 30, sigmaY: 30, tileMode: TileMode.clamp),
          child: local
              ? localCoverFor(t, 40)   // pochette LOCALE floutée sous la teinte
              : CachedNetworkImage(imageUrl: img, fit: BoxFit.cover, memCacheWidth: 240,
                  errorWidget: (a, b, c) => const SizedBox.shrink()),
        ),
      AnimatedContainer(
        duration: CvMotion.of(context, CvMotion.hero),
        decoration: BoxDecoration(gradient: LinearGradient(
          begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: hasImg
              ? [_bg1.withValues(alpha: 0.62), _bg1.withValues(alpha: 0.78), _bg1.withValues(alpha: 0.92)]
              : [_bg1, _bg1, CvColors.bg],
          stops: const [0.0, 0.5, 1.0],
        )),
      ),
      // Voile TRÈS léger et progressif derrière la barre d'état et la barre du haut (30 % →
      // 0) : icônes et « EN LECTURE » restent lisibles sur une pochette claire, sans bandeau.
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: MediaQuery.paddingOf(context).top + 140,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [CvColors.bg.withValues(alpha: 0.3), CvColors.bg.withValues(alpha: 0)],
            )),
          ),
        ),
      ),
    ]));
  }

  // Fermeture par GLISSÉ vers le bas — réutilisée par la barre du haut ET la pochette.
  void _dragCloseUpdate(DragUpdateDetails d) {
    final nd = _dragDy + d.delta.dy;
    setState(() => _dragDy = nd < 0 ? 0 : nd);
  }
  void _dragCloseEnd(DragEndDetails d) {
    if (_dragDy > 120 || (d.primaryVelocity ?? 0) > 700) { Navigator.of(context).pop(); }
    else { setState(() => _dragDy = 0); }
  }

  // Barre du haut : « EN LECTURE » centré + réduire + ⋮ + paroles + file d'attente.
  // SANS FOND : elle est posée directement sur le fond pochette, qui continue sans rupture
  // de la barre d'état jusqu'en bas (avant : bandeau « verre peint » OPAQUE gris-noir, seul
  // morceau sombre de l'écran). Poignée + GLISSER vers le bas pour fermer (tactile ; la
  // poignée est masquée sur TV, où elle ne sert à rien et mangeait de la hauteur).
  Widget _topBar() {
    final f = CvTokens.of(context).format;
    final touch = !f.isTv;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: _dragCloseUpdate,
      onVerticalDragEnd: _dragCloseEnd,
      child: Padding(
        // 8 dp : les icônes (24 dans 48) s'alignent sur la marge du contenu (20 dp).
        padding: EdgeInsets.fromLTRB(CvSpace.s2, touch ? CvSpace.s1 : CvSpace.s2, CvSpace.s2, 0),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (touch)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: CvSpace.s1),
              child: Container(width: 36, height: 4, decoration: BoxDecoration(color: CvColors.stroke3, borderRadius: CvRadius.brXs)),
            ),
          SizedBox(height: CvSizes.hitMin(f), child: Stack(children: [
            // Texte CLAIR (posé sur l'image teintée, plus sur un bandeau sombre).
            Align(alignment: Alignment.center,
                child: Text(tr('EN LECTURE'), style: CvType.overline(f).copyWith(color: CvColors.text1))),
            Align(alignment: Alignment.centerLeft, child: Row(mainAxisSize: MainAxisSize.min, children: [
              CvIconButton(icon: Icons.keyboard_arrow_down_rounded, tooltip: tr('Réduire'), round: false,
                  onPressed: () => Navigator.of(context).pop()),
              CvIconButton(icon: Icons.more_vert_rounded, tooltip: tr("Plus d'options"), round: false, onPressed: _showTrackMenu),
            ])),
            Align(alignment: Alignment.centerRight, child: Row(mainAxisSize: MainAxisSize.min, children: [
              // Même sans sidecar : le serveur peut trouver ou préparer les paroles.
              if (_mc.hasTrack)
                CvIconButton(icon: Icons.mic_rounded, tooltip: _showLyrics ? tr('Afficher la pochette') : tr('Afficher les paroles'), round: false,
                    toggled: _showLyrics, toggledColor: CvColors.accent,
                    onPressed: () => setState(() => _showLyrics = !_showLyrics)),
              CvIconButton(icon: Icons.queue_music_rounded, tooltip: tr("File d'attente"), round: false,
                  toggled: _twoCol && _rightMode == 'queue', toggledColor: CvColors.accent, onPressed: _openQueue),
            ])),
          ])),
        ]),
      ),
    );
  }

  // Pochette individuelle — coins arrondis, SANS ombre noire dessous (retirée à la demande).
  Widget _coverBox(Map<String, dynamic> t, double side) {
    // Titre LOCAL : pochette embarquée (Image.file via _coverImage) ; sinon pochette serveur.
    final content = _mc.isLocal(t)
        ? localCoverFor(t, 80)
        : Builder(builder: (context) {
            final url = _mc.coverUrl(t);
            return url.isEmpty
                ? const ColoredBox(color: CvColors.surface2, child: Icon(Icons.music_note_rounded, color: CvColors.text3, size: 80))
                : CachedNetworkImage(imageUrl: url, fit: BoxFit.cover,
                    // Décodage à la taille physique réelle (côté × densité) : pochette NETTE sur
                    // écran haute densité, mais bornée (l'art ID3 fait 1000-3000 px et le PageView
                    // garde ~3 bitmaps prev/cur/next → sinon gros pic mémoire/GC = à-coups au swipe).
                    memCacheWidth: decodeCap(context, side, maxCap: 1200),
                    errorWidget: (a, b, e) => const ColoredBox(color: CvColors.surface2, child: Icon(Icons.music_note_rounded, color: CvColors.text3, size: 80)));
          });
    return SizedBox(width: side, height: side, child: ClipRRect(borderRadius: CvRadius.brLg, child: content));
  }

  // CARROUSEL de pochettes (PageView) : en glissant on VOIT arriver la pochette du titre
  // voisin (façon Spotify) ; changer de page = changer de titre. Synchronisé avec les boutons.
  Widget _art(Map<String, dynamic> t, {double? forceSide}) {
    // Taille de pochette RESPONSIVE : ~84% de la largeur en portrait (téléphone),
    // bornée par la hauteur en paysage (TV) pour ne pas remplir tout l'écran.
    // `forceSide` (layout 2 colonnes) impose une taille plus petite qui laisse voir tous les boutons.
    final mq = MediaQuery.of(context).size;
    final side = forceSide ?? (mq.width < mq.height ? mq.width * 0.84 : mq.height * 0.46).clamp(160.0, 400.0);
    final q = _mc.queue;
    return SizedBox(
      height: side + 6,
      child: PageView.builder(
        controller: _pageCtrl,
        // PageScrollPhysics → un simple « lancer » du doigt (flick) change de titre,
        // pas besoin de faire glisser la pochette à 100 %.
        physics: const PageScrollPhysics(parent: BouncingScrollPhysics()),
        itemCount: q.isEmpty ? 1 : q.length,
        onPageChanged: (i) {
          if (_pageBusy) return;
          // jumpTo = déplace le curseur sans reconstruire la file.
          if (i != _mc.index && i >= 0 && i < _mc.queue.length) _mc.jumpTo(i);
        },
        itemBuilder: (c, i) {
          final tt = (i >= 0 && i < q.length) ? Map<String, dynamic>.from(q[i] as Map) : t;
          return MusicPhysicalArt(key: ValueKey('player-art:${tt['id']}'),
            controls: false,
            api: _mc.isLocal(tt) ? null : _api,
            trackId: '${tt['cover_id'] ?? tt['id'] ?? ''}', albumKey: '${tt['album_key'] ?? ''}',
            physical: tt['physical'] is Map ? Map<String, dynamic>.from(tt['physical']) : null,
            playing: i == _mc.index && _mc.playing, cover: _coverBox(tt, side));
        },
      ),
    );
  }

  // Clip vidéo joué EN LIGNE (façon canvas Spotify) à la place de la pochette : vidéo +
  // barre de progression + tap = lecture/pause + bouton plein écran.
  // `maxW` × `maxH` (2 colonnes) : la vidéo tient dans l'emplacement de la pochette.
  Widget _clipView({double? maxW, double? maxH}) {
    final c = _clipCtrl;
    final mq = MediaQuery.sizeOf(context);
    double w = (mq.width < mq.height ? mq.width * 0.9 : mq.height * 0.7).clamp(220.0, 640.0);
    final ar = (c != null && c.value.isInitialized && c.value.aspectRatio > 0) ? c.value.aspectRatio : 16 / 9;
    if (maxW != null && w > maxW) w = maxW;
    if (maxH != null && w / ar > maxH) w = maxH * ar;
    if (c == null || !c.value.isInitialized) {
      return SizedBox(height: w / ar, child: Center(child: SizedBox(width: w, child: const CvSkeleton.landscape())));
    }
    return Center(child: ClipRRect(
      borderRadius: CvRadius.brLg,
      child: SizedBox(
        width: w,
        child: AspectRatio(
          aspectRatio: ar,
          child: Stack(fit: StackFit.expand, children: [
            VideoPlayer(c),
            // Zone de geste sur la vidéo : tap = lecture/pause (au D-pad : bouton central).
            Positioned.fill(child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() { c.value.isPlaying ? c.pause() : c.play(); }),
            )),
            if (!c.value.isPlaying)
              const IgnorePointer(child: Center(child: Icon(Icons.play_arrow_rounded, color: CvColors.text1, size: 62))),
            Positioned(top: CvSpace.s2, right: CvSpace.s2, child: CvIconButton(
              icon: Icons.fullscreen_rounded, tooltip: tr('Plein écran'), onImage: true, size: CvButtonSize.sm,
              onPressed: _clipFullscreen,
            )),
            Positioned(left: 0, right: 0, bottom: 0, child: VideoProgressIndicator(
              c, allowScrubbing: true,
              padding: const EdgeInsets.symmetric(vertical: CvSpace.s2 - 2),
              colors: const VideoProgressColors(
                  playedColor: CvColors.accent, bufferedColor: CvColors.progressBuffer, backgroundColor: CvColors.progressTrackOnImage),
            )),
          ]),
        ),
      ),
    ));
  }

  Widget _titleRow(Map<String, dynamic> t) {
    final f = CvTokens.of(context).format;
    return Row(children: [
      Expanded(child: CvTrackTransition(
        trackId: '${t['id'] ?? ''}', forward: _mc.trackForward,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CvTrackTitle('${t['title'] ?? ''}', maxLines: 2, style: CvType.headline(f)),
          const SizedBox(height: CvSpace.s1),
          _artistLinks('${t['artist'] ?? ''}'),
        ]),
      )),
      CvIconButton(
        icon: Icons.favorite_border_rounded,
        toggledIcon: Icons.favorite_rounded,
        toggled: _liked,
        toggledColor: CvColors.accent,
        tooltip: _liked ? tr('Retirer des Titres likés') : tr('Ajouter aux Titres likés'),
        round: false,
        size: CvButtonSize.lg,
        onPressed: _toggleLike,
      ),
    ]);
  }

  // Découpe « A, B & C feat. D » en artistes cliquables (chacun ouvre sa page façon Spotify).
  void _openArtistPage(String name) {
    final n = name.trim();
    if (n.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => ArtistScreen(n)));
  }

  static List<String> _splitArtists(String artistStr) => artistStr
      .split(RegExp(r'\s*(?:,|&|/|;|·|feat\.?|ft\.?|featuring|with)\s*', caseSensitive: false))
      .map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  Widget _artistLinks(String artistStr) {
    final f = CvTokens.of(context).format;
    final style = CvType.body(f).copyWith(color: CvColors.text2, fontWeight: FontWeight.w600);
    final parts = _splitArtists(artistStr);
    Widget link(String name) => CvFocusable(
          onTap: () => _openArtistPage(name),
          radius: CvRadius.xs,
          focusScale: 1.0,
          halo: false,
          semanticLabel: tr('Voir {name}', {'name': name}),
          child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
        );
    if (parts.length <= 1) return link(parts.isEmpty ? artistStr.trim() : parts.first);
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
      for (var i = 0; i < parts.length; i++) ...[
        link(parts[i]),
        if (i < parts.length - 1) Text('  ·  ', style: style.copyWith(color: CvColors.text3)),
      ],
    ]);
  }

  // Bouton pilule Clip ↔ Pochette : (dés)active le MODE VIDÉO collant (persistant).
  Future<void> _toggleVideoMode() async {
    if (_videoMode || _clipMode) {
      _videoMode = false;
      _mc.videoPreferred = false;
      _mc.suppressAutoplay = false;
      await _exitClip(resumeMusic: true);
    } else {
      _videoMode = true;
      _mc.videoPreferred = true;
      _mc.suppressAutoplay = true;   // les titres se chargeront sans audio (le clip a le son)
      final id = _clipId;
      if (id != null) await _playClipFor(id, seekTo: _mc.position);
    }
    if (mounted) setState(() {});
  }

  // Joue le clip `id` EN LIGNE (façon canvas Spotify) synchronisé sur `seekTo` (la position
  // de la musique au 1er lancement). La musique se met en pause → seul le clip a le son.
  Future<void> _playClipFor(String id, {Duration seekTo = Duration.zero}) async {
    await _exitClip(resumeMusic: false);   // ferme un éventuel clip précédent
    await _mc.pauseMedia();
    final c = VideoPlayerController.networkUrl(Uri.parse(_api.mvStreamUrl(id)));
    _clipCtrl = c;
    _clipAdvancing = false;
    if (mounted) setState(() => _clipMode = true);
    try {
      await c.initialize();
      if (!mounted || _clipCtrl != c) { c.dispose(); return; }
      final d = c.value.duration;
      final at = (d > Duration.zero && seekTo > d) ? d : seekTo;   // borné à la durée du clip
      if (at > Duration.zero) await c.seekTo(at);
      c.addListener(_onClipTick);
      _clipPlayingLast = true;
      await c.play();
      if (mounted) setState(() {});
    } catch (_) {
      await _exitClip(resumeMusic: true);
    }
  }

  // Ferme le clip courant. resumeMusic=true → relance l'audio ; keepPosition=true → au MÊME
  // MOMENT que la vidéo (fermeture manuelle, même titre), false → position actuelle du
  // titre (enchaînement auto vers un titre sans clip, qui démarre à 0).
  Future<void> _exitClip({required bool resumeMusic, bool keepPosition = true}) async {
    final c = _clipCtrl;
    _clipCtrl = null;
    final pos = c?.value.position ?? Duration.zero;
    if (mounted) setState(() => _clipMode = false);
    if (c != null) {
      c.removeListener(_onClipTick);
      await c.pause();
      await c.dispose();
    }
    if (resumeMusic) {
      if (keepPosition && pos > Duration.zero) {
        final dur = _mc.duration;
        if (dur == Duration.zero || pos < dur) await _mc.seek(pos);
      }
      await _mc.resume();
    }
  }

  // Ouvre le clip courant en PLEIN écran (lecteur complet : minimiser en bas, PiP, qualité…).
  Future<void> _clipFullscreen() async {
    final id = _clipId;
    if (id == null) return;
    final at = _clipCtrl?.value.position ?? Duration.zero;
    _videoMode = false;
    await _exitClip(resumeMusic: false);   // ferme l'inline (musique reste en pause)
    if (!mounted) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen(
      streamUrl: _api.mvStreamUrl(id),
      title: '${_mc.track?['title'] ?? tr('Clip')}',
      startAt: at.inSeconds,
    )));
  }

  // À chaque frame du clip : auto-avance au titre suivant en fin de clip, + rebuild sur play/pause.
  void _onClipTick() {
    final c = _clipCtrl;
    if (c == null) return;
    final v = c.value;
    if (!_clipAdvancing && v.isInitialized && v.duration > Duration.zero &&
        v.position >= v.duration - const Duration(milliseconds: 400)) {
      _clipAdvancing = true;
      _mc.next();   // change de titre → _sync rejoue un clip (mode vidéo) ou repasse en audio
      return;
    }
    final p = v.isPlaying;
    if (p != _clipPlayingLast) { _clipPlayingLast = p; if (mounted) setState(() {}); }
  }

  // ── RANGÉE D'ACTIONS : Clip · Playlist ─────────────────────────────────────
  // Même famille que les actions du plein écran radio et de la fiche (ActionRow) : un ROND
  // « verre » de 48 dp (TV 56) + sa légende dessous, trois tuiles de largeur ÉGALE et FIXE,
  // centrées sous les commandes. Avant : des pilules qui se ratatinaient à la largeur de
  // leur texte (« Clip » faisait 22 dp de large, collées à gauche de leur case), et un
  // bouton « Clip » qui apparaissait/disparaissait selon le titre (la rangée sautait de 2 à
  // 3 boutons). Désormais « Clip » reste à sa place : grisé « Pas de clip » s'il n'y en a pas.
  Widget _actions(Map<String, dynamic> t) {
    final f = CvTokens.of(context).format;
    final spec = _actionSpecs(t);
    final double gap = _actionGap(f);
    return LayoutBuilder(builder: (ctx, cons) {
      final double w = _actionTileWidth(f, cons.maxWidth);
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < spec.length; i++) ...[
            if (i > 0) SizedBox(width: gap),
            SizedBox(width: w, child: spec[i]),
          ],
        ],
      );
    });
  }

  double _actionGap(CvFormat f) => f.isPhone ? CvSpace.s5 : CvSpace.s6;

  // Largeur d'une tuile : 88 dp (TV 112), réduite au besoin sur un écran très étroit.
  double _actionTileWidth(CvFormat f, double available) {
    final double max = f.isTv ? 112 : 88;
    if (!available.isFinite) return max;
    final double fit = (available - 2 * _actionGap(f)) / 3;
    return fit < max ? fit : max;
  }

  // Hauteur de la rangée d'actions (rond + écart + légende la plus haute).
  double _actionsHeight(Map<String, dynamic> t, double width) {
    final f = CvTokens.of(context).format;
    final double w = _actionTileWidth(f, width);
    double label = 0;
    for (final a in _actionSpecs(t)) {
      final double lh = _textHeight(a.label, _NpAction.labelStyle(f), w, _NpAction.breakable(a.label) ? 2 : 1);
      if (lh > label) label = lh;
    }
    return CvSizes.hitMin(f) + CvSpace.s2 + label;
  }

  List<_NpAction> _actionSpecs(Map<String, dynamic> t) {
    // Bascule Clip ↔ pochette (MODE VIDÉO collant). Disponible si le titre a un clip, ou si
    // on est déjà en mode vidéo (pour pouvoir en sortir, même sur un titre sans clip).
    final clipOn = _videoMode || _clipMode;
    final clipOk = _clipId != null || clipOn;
    return [
      _NpAction(
        icon: clipOn ? Icons.music_video_rounded : Icons.music_video_outlined,
        label: (clipOk || !_clipChecked) ? tr('Clip') : tr('Pas de clip'),
        semanticLabel: clipOn
            ? tr('Clip affiché : revenir à la pochette')
            : clipOk ? tr('Afficher le clip') : (_clipChecked ? tr('Pas de clip pour ce titre') : tr('Recherche du clip')),
        active: clipOn,
        onTap: clipOk ? _toggleVideoMode : null,
      ),
      _NpAction(
        icon: Icons.playlist_add_rounded,
        label: 'Playlist',
        semanticLabel: tr('Ajouter à une playlist'),
        active: _twoCol && _rightMode == 'playlist',
        onTap: () => _addToPlaylist('${t['id']}'),
      ),
    ];
  }

  // Plein écran immersif « façon Spotify » : bannière de l'artiste en fond, pochette + titre en
  // bas ; un tap révèle la barre de progression + retour + suivant/pause/précédent (sinon caché).
  void _openImmersive() {
    Navigator.of(context).push(PageRouteBuilder(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 340),
      reverseTransitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (c, a, b) => _ImmersiveMusicScreen(api: _api),
      transitionsBuilder: (c, a, b, child) => FadeTransition(opacity: a, child: child),
    ));
  }

  /// Présence du Jam : qui écoute avec toi, et qui a mis le titre en cours.
  /// C'est le petit détail qui fait qu'on « sent » l'autre personne pendant l'écoute.
  Widget _jamStrip() {
    final f = CvTokens.of(context).format;
    final j = JamController.instance;
    if (!j.active) return const SizedBox.shrink();
    final cur = (_mc.index >= 0 && _mc.index < _mc.queue.length) ? _mc.queue[_mc.index] : null;
    final by = '${(cur ?? const {})['by'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.only(top: CvSpace.s4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: CvFocusable(
          onTap: () => JamSheet.show(context),
          radius: CvRadius.pill,
          focusScale: CvFocusStyle.controlScaleFor(context),
          semanticLabel: tr('Jam en cours'),
          child: Container(
            padding: const EdgeInsets.fromLTRB(CvSpace.s2, CvSpace.s2, CvSpace.s4, CvSpace.s2),
            decoration: BoxDecoration(color: CvColors.surface2, borderRadius: CvRadius.brPill, border: Border.all(color: CvColors.stroke2)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              ...j.members.map((m) => Padding(
                    padding: const EdgeInsets.only(right: CvSpace.s1),
                    child: jamMemberAvatar(m, 11, j.baseUrl),
                  )),
              const SizedBox(width: CvSpace.s1),
              Flexible(
                child: Text(
                  by.isEmpty ? tr("{n} à l'écoute", {'n': j.listeners}) : tr("{n} à l'écoute · {by} a mis ce titre", {'n': j.listeners, 'by': by}),
                  overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(color: CvColors.text1),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  // « À SUIVRE » : aperçu du prochain titre de la file (tap = y sauter).
  Widget _nextUp() {
    final f = CvTokens.of(context).format;
    final ni = _mc.index + 1;
    if (ni <= 0 || ni >= _mc.queue.length) return const SizedBox.shrink();
    final nt = Map<String, dynamic>.from(_mc.queue[ni] as Map);
    final isRadio = nt['_radio'] == true;
    return Padding(padding: const EdgeInsets.only(top: CvSpace.s4), child: Container(
      decoration: BoxDecoration(color: CvColors.fill1, borderRadius: CvRadius.brMd, border: Border.all(color: CvColors.stroke1)),
      child: CvListRow(
        radius: CvRadius.md,
        padding: const EdgeInsets.fromLTRB(CvSpace.s2, CvSpace.s2, 0, CvSpace.s2),
        onTap: () => _mc.jumpTo(ni),
        leading: ClipRRect(borderRadius: CvRadius.brSm, child: SizedBox(width: 44, height: 44,
            child: CachedNetworkImage(imageUrl: _mc.coverUrl(nt), fit: BoxFit.cover, memCacheWidth: decodeCap(context, 44),
                errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface2,
                    child: Icon(Icons.music_note_rounded, color: CvColors.text3, size: CvSizes.iconMd))))),
        title: '${nt['title'] ?? ''}',
        titleWidget: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(isRadio ? tr('À SUIVRE · RADIO') : tr('À SUIVRE'), style: CvType.overline(f).copyWith(color: CvColors.text2)),
          Text('${nt['title'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
              style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
        ]),
        subtitle: '${nt['artist'] ?? ''}',
        trailing: CvIconButton(icon: Icons.queue_music_rounded, tooltip: tr("File d'attente"), round: false, onPressed: _openQueue),
      ),
    ));
  }

  Widget _section(String title, Widget child) => Padding(padding: const EdgeInsets.only(top: CvSpace.s6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CvSectionTitle(title, padding: const EdgeInsets.only(bottom: CvSpace.s3)),
        child,
      ]));

  // À propos de l'artiste : photo en BANNIÈRE (nom + auditeurs) + bio ; toute la carte ouvre sa page.
  Widget _artistAbout() {
    final f = CvTokens.of(context).format;
    final name = _artist0;
    final ml = (_profile['monthly_listeners'] is int) ? _profile['monthly_listeners'] as int : 0;
    final bio = '${_profile['bio'] ?? ''}';
    final hero = '${_profile['hero_image'] ?? _profile['image'] ?? ''}';
    return _section(tr("À propos de l'artiste"), CvFocusable(
      onTap: () => _openArtistPage(name),
      radius: CvRadius.lg,
      focusScale: 1.02,
      semanticLabel: tr('Voir {name}', {'name': name}),
      child: ClipRRect(
        borderRadius: CvRadius.brLg,
        child: Container(
          color: CvColors.surface1,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(height: 172, child: Stack(fit: StackFit.expand, children: [
              hero.isEmpty
                  ? const ColoredBox(color: CvColors.surface2, child: Center(child: Icon(Icons.person_rounded, color: CvColors.text3, size: 48)))
                  : CachedNetworkImage(imageUrl: hero, fit: BoxFit.cover, memCacheWidth: decodeCap(context, 480), alignment: const Alignment(0, -0.25),
                      errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface2)),
              const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.card)),
              Positioned(left: CvSpace.s4, right: CvSpace.s4, bottom: CvSpace.s3, child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
                if (ml > 0) Text(tr('{n} auditeurs mensuels', {'n': _fmtNum(ml)}), style: CvType.caption(f).copyWith(color: CvColors.text2)),
              ])),
            ])),
            if (bio.isNotEmpty) Padding(
              padding: const EdgeInsets.all(CvSpace.s4),
              child: Text(bio, maxLines: 5, overflow: TextOverflow.ellipsis, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
            ),
          ]),
        ),
      ),
    ));
  }

  Widget _topTracks() {
    final f = CvTokens.of(context).format;
    final lab = CvType.label(f);
    final pad = CvSpace.trackPadY(f);
    return _section(tr('Populaires de {artist}', {'artist': _artist0}), SizedBox(
      height: 128 + CvSpace.s2 + (lab.fontSize ?? 14) * (lab.height ?? 1.2) + pad * 2 + 4,
      child: ListView.separated(
        scrollDirection: Axis.horizontal, clipBehavior: Clip.none, padding: EdgeInsets.symmetric(vertical: pad),
        itemCount: _top.length, separatorBuilder: (_, __) => SizedBox(width: CvSpace.cardGap(f)),
        itemBuilder: (c, i) {
          final trk = Map<String, dynamic>.from(_top[i] as Map);
          return SizedBox(width: 128, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CvFocusable(
              onTap: () => _mc.play(_top, i),
              radius: CvRadius.card(f),
              semanticLabel: '${trk['title']}',
              child: ClipRRect(borderRadius: CvRadius.brCard(f), child: SizedBox(width: 128, height: 128,
                  child: CachedNetworkImage(imageUrl: _mc.coverUrl(trk), fit: BoxFit.cover, memCacheWidth: decodeCap(context, 128),
                      errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface2)))),
            ),
            const SizedBox(height: CvSpace.s2),
            Text('${trk['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: lab),
          ]));
        },
      ),
    ));
  }

  Widget _similarArtists() {
    final f = CvTokens.of(context).format;
    final lab = CvType.label(f);
    final pad = CvSpace.trackPadY(f);
    return _section(tr('Fans aiment aussi'), SizedBox(
      height: 104 + CvSpace.s2 + (lab.fontSize ?? 14) * (lab.height ?? 1.2) + pad * 2 + 4,
      child: ListView.separated(
        scrollDirection: Axis.horizontal, clipBehavior: Clip.none, padding: EdgeInsets.symmetric(vertical: pad),
        itemCount: _similar.length, separatorBuilder: (_, __) => SizedBox(width: CvSpace.cardGap(f)),
        itemBuilder: (c, i) {
          final s = Map<String, dynamic>.from(_similar[i] as Map);
          return SizedBox(width: 104, child: Column(children: [
            CvFocusable(
              onTap: () => _openArtistPage('${s['name']}'),
              radius: 104,
              semanticLabel: '${s['name']}',
              child: ClipOval(child: SizedBox(width: 104, height: 104, child: CachedNetworkImage(
                  imageUrl: '${s['image'] ?? ''}', fit: BoxFit.cover, memCacheWidth: decodeCap(context, 104),
                  errorWidget: (a, b, c) => const ColoredBox(color: CvColors.surface2, child: Icon(Icons.person_rounded, color: CvColors.text3))))),
            ),
            const SizedBox(height: CvSpace.s2),
            Text('${s['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: lab),
          ]));
        },
      ),
    ));
  }

  Widget _lyrics() => CvMusicLyrics(controller: _mc);

  Widget _seek() {
    final f = CvTokens.of(context).format;
    final sliderTheme = SliderTheme.of(context).copyWith(
      trackHeight: 4, thumbShape: RoundSliderThumbShape(enabledThumbRadius: f.isTv ? 9 : 7),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
      activeTrackColor: CvColors.accent, inactiveTrackColor: CvColors.progressTrack, thumbColor: CvColors.text1);
    final timeStyle = CvType.playerTime(f).copyWith(color: CvColors.text2);
    // En mode vidéo, la barre pilote le CLIP : pendant le GLISSÉ seul le pouce bouge
    // (_clipDragN), le vrai seekTo part UNE fois au relâchement (APK-SEC-09).
    if (_clipMode && _clipCtrl != null) {
      final c = _clipCtrl!;
      return ValueListenableBuilder<VideoPlayerValue>(
        valueListenable: c,
        builder: (ctx, val, _) => ValueListenableBuilder<double?>(
          valueListenable: _clipDragN,
          builder: (ctx, drag, __) {
            final d = val.duration.inMilliseconds.toDouble();
            final p = (drag ?? val.position.inMilliseconds.toDouble()).clamp(0, d <= 0 ? 1 : d);
            return Column(children: [
              SliderTheme(
                data: sliderTheme,
                child: Slider(value: d <= 0 ? 0 : p.toDouble(), min: 0, max: d <= 0 ? 1 : d,
                    onChanged: (v) => _clipDragN.value = v,
                    onChangeEnd: (v) { c.seekTo(Duration(milliseconds: v.round())); _clipDragN.value = null; }),
              ),
              Padding(padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2), child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text(_fmt(Duration(milliseconds: p.round())), style: timeStyle),
                  Text(_fmt(val.duration), style: timeStyle),
                ])),
            ]);
          },
        ),
      );
    }
    final dur = _mc.duration.inMilliseconds.toDouble();
    final pos = _mc.position.inMilliseconds.toDouble().clamp(0, dur <= 0 ? 1 : dur);
    return Column(children: [
      SliderTheme(
        data: sliderTheme,
        child: Slider(value: dur <= 0 ? 0 : pos.toDouble(), min: 0, max: dur <= 0 ? 1 : dur,
            // Pendant le GLISSÉ : bouge le pouce + le libellé via positionN (rebuild CIBLÉ de
            // la seule barre), SANS notifyListeners. Le vrai seek audio se fait 1× au relâchement.
            onChanged: (v) {
              final d = Duration(milliseconds: v.round());
              _mc.position = d;
              _mc.positionN.value = d;
            },
            onChangeEnd: (v) => _mc.seek(Duration(milliseconds: v.round()))),
      ),
      Padding(padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2), child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(_fmt(_mc.position), style: timeStyle),
          Text(_fmt(_mc.duration), style: timeStyle),
        ],
      )),
    ]);
  }

  // Commandes 48 / 64 / 48 (DESIGN_SYSTEM §6.20) : Lecture/Pause BLANC, focus initial TV.
  Widget _controls() {
    final f = CvTokens.of(context).format;
    // En mode vidéo : lecture/pause = le CLIP · précédent/suivant = titre (enchaîne en
    // vidéo). Sinon : contrôles musique classiques.
    final clip = _clipMode ? _clipCtrl : null;
    final playing = clip != null ? clip.value.isPlaying : _mc.playing;
    final big = f.isTv ? 80.0 : 64.0;
    return Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
      CvIconButton(icon: Icons.shuffle_rounded, tooltip: tr('Aléatoire'), round: false,
          toggled: _mc.shuffle, toggledColor: CvColors.accent,
          onPressed: () => setState(() => _mc.setShuffle(!_mc.shuffle))),
      CvIconButton(icon: Icons.skip_previous_rounded, tooltip: tr('Précédent'), round: false, size: CvButtonSize.lg, onPressed: () {
        if (clip != null) { final i = _mc.index; if (i > 0) _mc.play(_mc.queue, i - 1); }
        else { _go(-1); }
      }),
      CvFocusable(
        onTap: () {
          if (clip != null) { setState(() { clip.value.isPlaying ? clip.pause() : clip.play(); }); }
          else { _mc.toggle(); }
        },
        autofocus: f.isTv,
        radius: big,
        focusScale: CvFocusStyle.controlScaleFor(context),
        semanticLabel: playing ? tr('Pause') : tr('Lecture'),
        child: Container(width: big, height: big,
            decoration: const BoxDecoration(color: CvColors.cta, shape: BoxShape.circle),
            child: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: CvColors.ctaInk, size: big * 0.56)),
      ),
      CvIconButton(icon: Icons.skip_next_rounded, tooltip: tr('Suivant'), round: false, size: CvButtonSize.lg,
          onPressed: () { if (clip != null) { _mc.next(); } else { _go(1); } }),
      CvIconButton(icon: _mc.repeat == 2 ? Icons.repeat_one_rounded : Icons.repeat_rounded, tooltip: tr('Répéter'), round: false,
          toggled: _mc.repeat > 0, toggledColor: CvColors.accent,
          onPressed: () => setState(() => _mc.cycleRepeat())),
    ]);
  }

  void _toggleLike() {
    final id = '${_mc.track?['id'] ?? ''}';
    if (id.isEmpty) return;
    // Titre LOCAL : le ♥ « Titres likés » est une playlist SERVEUR → un id 'local:…' y serait
    // fantôme. On l'ignore proprement (le titre reste jouable depuis « Sur l'appareil »).
    if (id.startsWith('local:')) { _glassSnack(tr('« J\'aime » est réservé à la bibliothèque du serveur')); return; }
    setState(() { _liked = !_liked; if (_liked) { _plLikedIds.add(id); } else { _plLikedIds.remove(id); } });
    _api.musicFeedback(id, _liked ? 'like' : 'unlike');
  }

  // Toast v3 (CvToast) : visible aussi depuis une feuille ; `accent` = succès.
  void _glassSnack(String msg, {IconData icon = Icons.info_outline_rounded, bool accent = false, bool error = false}) {
    if (!mounted) return;
    CvToast.show(context, msg, icon: icon,
        kind: error ? CvToastKind.error : (accent ? CvToastKind.success : CvToastKind.info));
  }

  // Feuille « File d'attente » (titre courant surligné, tap = saute au titre).
  void _showQueue() {
    CvSheet.show<void>(context, title: tr("File d'attente"), scrollable: false,
      builder: (ctx) => SizedBox(height: MediaQuery.sizeOf(ctx).height * .68,
        child: AnimatedBuilder(animation: _mc, builder: (c, _) {
      final f = CvTokens.of(c).format;
      final q = _mc.queue;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${trn(q.length, '{n} titre', '{n} titres')}${_mc.radioOff ? '' : ' · ${tr('radio infinie')}'}',
            style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
        // Titre en cours + suite uniquement (déjà-écoutés masqués), transitions douces.
        Expanded(child: _QueueList(mc: _mc, removable: true,
            padding: const EdgeInsets.only(top: CvSpace.s1, bottom: CvSpace.s4))),
      ]);
    })));
  }

  // Ajouter à une playlist : en 2 colonnes → panneau DROIT animé (mode 'playlist') ;
  // sur téléphone → feuille/dialogue (pas de colonne droite).
  void _addToPlaylist(String itemId) {
    if (_twoCol) {
      setState(() { _rightMode = 'playlist'; _plAddId = itemId; });
      _loadNpPlaylists();
      return;
    }
    _showPlaylistSheet(itemId);   // téléphone/portrait → feuille du bas
  }

  String _fmtNum(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1).replaceAll('.0', '')} M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1).replaceAll('.0', '')} k';
    return '$n';
  }

  static String _fmt(Duration d) {
    final s = d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }
}

/// Action du lecteur musique (Clip · Playlist) : ROND « verre » de 48 dp
/// (TV 56 = zone tactile minimale) + légende dessous — même famille que les actions du
/// plein écran radio et de la fiche. Toute la tuile (rond + légende) est cliquable ; le
/// repère de focus est posé sur le ROND : anneau blanc + écart sombre au clavier, et sur
/// TV le rond s'INVERSE (fond blanc, encre sombre) comme les autres contrôles 10-foot.
///  • pas d'action (`onTap` nul) : indisponible → grisé, hors du D-pad ;
///  • `active` : bascule allumée (teinte accent).
/// La largeur est fixée par la rangée (tuiles égales) ; le contenu est centré dedans.
class _NpAction extends StatelessWidget {
  const _NpAction({
    required this.icon,
    required this.label,
    required this.semanticLabel,
    this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final String semanticLabel;
  final VoidCallback? onTap;
  final bool active;

  /// Style de la légende (partagé avec le calcul de hauteur du lecteur 2 colonnes).
  static TextStyle labelStyle(CvFormat f) => CvType.caption(f).copyWith(fontWeight: FontWeight.w600);

  /// Libellé sécable (« Pas de clip ») : 2 lignes plutôt que tronqué ;
  /// un mot seul se réduit juste assez (même règle que ActionRow).
  static bool breakable(String s) => s.contains(' ') || s.contains('-');

  bool get _disabled => onTap == null;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final double d = CvSizes.hitMin(f);
    final double g = CvFocusStyle.ringGap + CvFocusStyle.ringWidth;
    final Duration dur = CvMotion.of(context, CvMotion.fast);
    final bool wrap = breakable(label);
    return CvFocusable(
      onTap: onTap,
      enabled: !_disabled,
      radius: d / 2,
      focusScale: CvFocusStyle.controlScaleFor(context),
      showRing: false, // repère dessiné autour du ROND seulement (pas autour de la légende)
      halo: false,
      semanticLabel: semanticLabel,
      builder: (context, focused) {
        final bool inv = focused && f.isTv;
        // Repos : verre clair (fond 12 %, bord 14 %) ; légende en blanc atténué, lisible
        // sur n'importe quelle pochette teintée (le gris text2 tombait sous 4,5:1).
        Color fill = CvColors.fill2;
        Color border = CvColors.stroke2;
        Color fg = CvColors.text1;
        Color cap = CvColors.text1.withValues(alpha: 0.82);
        if (inv) {
          fill = CvColors.cta;
          border = CvColors.cta;
          fg = CvColors.ctaInk;
          cap = CvColors.text1;
        } else if (_disabled) {
          // Indisponible : simple contour, icône et légende estompées (opacité .38 / .5).
          fill = Colors.transparent;
          fg = CvColors.text1.withValues(alpha: 0.38);
          cap = CvColors.text1.withValues(alpha: 0.5);
        } else if (active) {
          fill = CvColors.accent.withValues(alpha: 0.18);
          border = CvColors.accent.withValues(alpha: 0.6);
          fg = CvColors.accent;
          cap = CvColors.text1;
        }
        final Widget text = Text(
          label,
          maxLines: wrap ? 2 : 1,
          softWrap: wrap,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: labelStyle(f).copyWith(color: cap),
        );
        return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Stack(clipBehavior: Clip.none, children: [
              AnimatedContainer(
                duration: dur,
                curve: CvMotion.standard,
                width: d,
                height: d,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: fill,
                  border: Border.all(color: border),
                ),
                child: Icon(icon, size: f.isTv ? 26 : 22, color: fg),
              ),
              // Clavier / télécommande hors TV : anneau blanc + écart sombre autour du rond.
              Positioned(
                left: -g,
                top: -g,
                right: -g,
                bottom: -g,
                child: IgnorePointer(
                  child: AnimatedContainer(
                    duration: dur,
                    curve: CvMotion.standard,
                    decoration: CvFocusStyle.ring(radius: d / 2 + g, active: focused && !f.isTv),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: CvSpace.s2),
            ExcludeSemantics(child: wrap ? text : FittedBox(fit: BoxFit.scaleDown, child: text)),
          ]),
        );
      },
    );
  }
}

/// ADMIN : ajouter un clip — recherche YouTube par nom (confirmer le bon résultat)
/// ou coller un lien ; téléchargé dans D:\musique_server\Vidéo\<artiste>\.
class AddClipScreen extends StatefulWidget {
  const AddClipScreen({super.key});
  @override
  State<AddClipScreen> createState() => _AddClipScreenState();
}

class _AddClipScreenState extends State<AddClipScreen> {
  late final Api _api;
  final _artist = TextEditingController();
  final _query = TextEditingController();
  final _link = TextEditingController();
  int _tab = 0; // 0 recherche · 1 lien
  bool _searching = false;
  List<dynamic> _results = [];
  Map<String, dynamic> _dl = {};
  bool _polling = false;
  VoidCallback? _qualitySheetRefresh;   // redessine la feuille quand la détection arrive

  @override
  void initState() { super.initState(); _api = context.read<AppState>().api!; }
  @override
  void dispose() { _artist.dispose(); _query.dispose(); _link.dispose(); super.dispose(); }

  Future<void> _search() async {
    final q = _query.text.trim();
    if (q.length < 2) return;
    setState(() { _searching = true; _results = []; });
    final r = await _api.mvYtSearch(q);
    if (!mounted) return;
    setState(() { _results = r; _searching = false; });
  }

  static Map<String, dynamic>? _asMap(Object? v) => v is Map ? Map<String, dynamic>.from(v) : null;

  Future<void> _download({required String url, String title = '', bool force = false}) async {
    final artist = _artist.text.trim();
    if (artist.isEmpty) { _toast(tr("Indique l'artiste (dossier de classement)")); return; }
    if (url.isEmpty) { _toast(tr('Mets un lien ou choisis un résultat')); return; }
    // ANTI-DOUBLON (C-S1) : ce lien (ou ce même artiste + titre) est-il DÉJÀ dans les
    // clips ? → on le dit, avec « Lire », au lieu de retélécharger. (Serveur pas encore
    // relancé : route absente → on continue comme avant.)
    if (!force) {
      final have = await _api.clipExists(url: url, artist: artist, title: title);
      if (!mounted) return;
      final v = have.ok && have.data['exists'] == true ? _asMap(have.data['video']) : null;
      if (v != null) {
        _showHave(v, match: '${have.data['match'] ?? ''}', url: url, title: title);
        return;
      }
    }
    // On demande d'abord au serveur ce qui existe VRAIMENT pour cette vidéo, puis on
    // laisse choisir. Par défaut : le maximum (4K si la 4K existe).
    final choice = await _pickQuality(url);
    if (choice == null) return;           // annulé
    await _startDownload(url: url, title: title, artist: artist, height: choice, force: force);
  }

  /// « Tu as déjà ce clip » + Lire. Ressemblance par le TITRE seulement (peut-être une
  /// autre version du clip) → « Télécharger quand même » possible ; même vidéo → non.
  void _showHave(Map<String, dynamic> v, {String match = '', required String url, String title = ''}) {
    showClipHaveDialog(context,
        api: _api,
        video: v,
        onPlay: () => playClipVideo(context, _api, v),
        onForce: match == 'title' ? () => _download(url: url, title: title, force: true) : null);
  }

  Future<void> _startDownload({required String url, required String title,
      required String artist, required int height, bool force = false}) async {
    final r = await _api.mvYtDownload({
      'url': url, 'artist': artist, 'title': title,
      if (height > 0) 'quality': height,     // 0 = maximum disponible
      if (force) 'force': true,              // l'admin impose le téléchargement (doublon assumé)
    });
    if (!mounted) return;
    // Déjà dans les clips : rien n'est parti, aucun suivi lancé.
    final v = r['exists'] == true ? _asMap(r['video']) : null;
    if (v != null) {
      _showHave(v, match: '${r['match'] ?? ''}', url: url, title: title);
      return;
    }
    if (r['ok'] != true) {
      final err = '${r['error'] ?? ''}'.trim();
      _toast(err.isEmpty ? tr('Téléchargement impossible : serveur injoignable') : tr('Téléchargement refusé : {err}', {'err': err}),
          kind: CvToastKind.error);
      return;
    }
    final queued = r['already_queued'] == true;
    if (queued) _toast(tr('Ce clip est déjà en file de téléchargement'));
    setState(() { _dl = {'running': true, 'phase': queued ? 'déjà en file' : 'démarrage', 'pct': 0}; });
    _poll();
  }

  static String _fmtSize(num bytes) {
    if (bytes <= 0) return '';
    final go = bytes / 1073741824;
    if (go >= 1) return '${go.toStringAsFixed(go >= 10 ? 0 : 1)} ${CvLang.isEn ? 'GB' : 'Go'}';
    return '${(bytes / 1048576).round()} ${CvLang.isEn ? 'MB' : 'Mo'}';
  }

  /// Feuille « qualité du téléchargement ». Rend la hauteur choisie (0 = maximum),
  /// ou null si l'utilisateur annule. La liste est DYNAMIQUE : elle vient de ce que
  /// le serveur a détecté sur la vidéo, donc la 4K n'apparaît que si elle existe.
  Future<int?> _pickQuality(String url) async {
    var loading = true;
    List<Map<String, dynamic>> qs = const [];
    var best = 0;

    _api.mvYtQualities(url).then((res) {
      qs = ((res['qualities'] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map)).toList();
      best = (res['best'] as num?)?.toInt() ?? 0;
      loading = false;
      _qualitySheetRefresh?.call();
    });

    return CvSheet.show<int>(
      context,
      title: tr('Qualité du téléchargement'),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        _qualitySheetRefresh = () { if (ctx.mounted) setSheet(() {}); };
        final f = CvTokens.of(ctx).format;
        if (loading) {
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const CvSkeletonList(rows: 3, leading: 36),
            const SizedBox(height: CvSpace.s2),
            Text(tr('Analyse des définitions disponibles…'), textAlign: TextAlign.center,
                style: CvType.caption(f).copyWith(color: CvColors.text2)),
          ]);
        }
        final bestLabel = best >= 2160 ? '4K' : (best > 0 ? '${best}p' : tr('inconnue'));
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          CvSettingTile(
            icon: Icons.auto_awesome_rounded,
            title: tr('Maximum disponible'),
            subtitle: best > 0 ? tr('Recommandé · {q} détectée', {'q': bestLabel}) : tr('Recommandé'),
            autofocus: true,
            trailing: CvStatusPill(tr('Conseillé'), tone: CvTone.accent),
            onTap: () => Navigator.pop(ctx, 0),
          ),
          if (qs.isEmpty)
            Padding(
              padding: const EdgeInsets.all(CvSpace.s3),
              child: Text(tr("Impossible de lister les définitions (YouTube n'a pas répondu). Le téléchargement prendra la meilleure qualité possible."),
                  style: CvType.caption(f).copyWith(color: CvColors.text2)),
            ),
          for (final q in qs)
            if (((q['height'] as num?)?.toInt() ?? 0) > 0)
              Builder(builder: (_) {
                final h = (q['height'] as num).toInt();
                final fps = (q['fps'] as num?)?.toInt() ?? 0;
                final size = (q['size'] as num?)?.toInt() ?? 0;
                final parts = <String>[
                  if (fps > 30) tr('{fps} im/s', {'fps': fps}),
                  if ('${q['vcodec'] ?? ''}'.isNotEmpty) '${q['vcodec']}',
                  if (size > 0) '~${_fmtSize(size)}',
                ];
                return CvSettingTile(
                  icon: h >= 2160 ? Icons.four_k_outlined : (h >= 720 ? Icons.hd_outlined : Icons.sd_outlined),
                  title: '${q['label'] ?? '${h}p'}',
                  subtitle: parts.join(' · '),
                  onTap: () => Navigator.pop(ctx, h),
                );
              }),
        ]);
      }),
    ).whenComplete(() => _qualitySheetRefresh = null);
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    while (mounted) {
      final s = await _api.mvDlStatus();
      if (!mounted) break;
      setState(() => _dl = s);
      if (s['running'] != true) break;
      await Future.delayed(const Duration(milliseconds: 1200));
    }
    _polling = false;
  }

  void _toast(String m, {CvToastKind kind = CvToastKind.info}) {
    if (!mounted) return;
    CvToast.show(context, m, kind: kind);
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return CvPage(
      title: tr('Ajouter un clip'),
      maxWidth: 760,
      children: [
        Text(tr('Artiste (dossier de classement)'), style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text2)),
        const SizedBox(height: CvSpace.s2),
        _field(_artist, tr('Ex. : Alan Walker')),
        const SizedBox(height: CvSpace.s5),
        CvSegmented<int>(
          segments: [CvSegment(0, tr('Rechercher sur YouTube')), CvSegment(1, tr('Coller un lien'))],
          selected: _tab,
          onChanged: (i) => setState(() => _tab = i),
        ),
        const SizedBox(height: CvSpace.s4),
        if (_tab == 0) ...[
          Row(children: [
            Expanded(child: _field(_query, tr('Nom de la musique ou du clip…'), onSubmit: (_) => _search())),
            const SizedBox(width: CvSpace.s2),
            CvButton.accent(label: tr('Chercher'), icon: Icons.search_rounded, loading: _searching, onPressed: _search),
          ]),
          const SizedBox(height: CvSpace.s3),
          if (_searching) const CvSkeletonList(rows: 3, leading: 92),
          if (!_searching && _results.isNotEmpty)
            CvGroupCard(children: [for (final r in _results.map((e) => Map<String, dynamic>.from(e as Map))) _ytResult(r, f)]),
        ] else ...[
          _field(_link, tr('https://… (YouTube ou lien direct)')),
          const SizedBox(height: CvSpace.s3),
          CvButton.accent(label: tr('Télécharger'), icon: Icons.download_rounded, expand: true,
              onPressed: () => _download(url: _link.text.trim())),
        ],
        if (_dl.isNotEmpty) _progress(),
      ],
    );
  }

  Widget _field(TextEditingController c, String hint, {ValueChanged<String>? onSubmit}) => TextField(
        controller: c, onSubmitted: onSubmit, style: CvType.body(CvTokens.of(context).format),
        decoration: InputDecoration(hintText: hint),
      );

  Widget _ytResult(Map<String, dynamic> r, CvFormat f) {
    final dur = (r['duration'] ?? 0) is num ? (r['duration'] as num).toInt() : 0;
    // C-S1 : résultat DÉJÀ dans les clips (`have`) → marqué, et « Lire » au lieu de
    // « Télécharger ».
    final have = _asMap(r['have']);
    final meta = '${r['channel']} · ${dur ~/ 60}:${(dur % 60).toString().padLeft(2, '0')}';
    void dl() => _download(url: '${r['url']}', title: '${r['title']}');
    return CvListRow(
      height: 76,
      padding: EdgeInsets.symmetric(horizontal: CvSpace.padInner(f), vertical: CvSpace.s2),
      leading: ClipRRect(borderRadius: CvRadius.brSm,
        child: SizedBox(width: 92, height: 52, child: Stack(fit: StackFit.expand, children: [
          '${r['thumb'] ?? ''}'.isEmpty
              ? const ColoredBox(color: CvColors.surface2)
              : CachedNetworkImage(imageUrl: '${r['thumb']}', fit: BoxFit.cover, memCacheWidth: decodeCap(context, 92),
                  errorWidget: (a, b, e) => const ColoredBox(color: CvColors.surface2)),
          if (have != null)
            const Positioned(right: 4, bottom: 4, child: ExcludeSemantics(child: CvWatchedDisc(size: 18))),
        ]))),
      title: '${r['title']}',
      subtitle: have != null ? tr('Déjà dans tes clips · {meta}', {'meta': meta}) : meta,
      onTap: have != null ? () => playClipVideo(context, _api, have) : dl,
      trailing: have != null
          ? CvButton.secondary(label: tr('Lire'), icon: Icons.play_arrow_rounded, size: CvButtonSize.sm,
              onPressed: () => playClipVideo(context, _api, have))
          : CvIconButton(icon: Icons.download_rounded, tooltip: tr('Télécharger'), round: false, onPressed: dl),
    );
  }

  Widget _progress() {
    final f = CvTokens.of(context).format;
    final err = '${_dl['error'] ?? ''}';
    final running = _dl['running'] == true;
    final phase = '${_dl['phase'] ?? ''}';
    final pct = ((_dl['pct'] ?? 0) as num).toDouble();
    final done = !running && err.isEmpty && phase == 'terminé';
    return Padding(
      padding: const EdgeInsets.only(top: CvSpace.s5),
      child: CvGroupCard(
        padding: EdgeInsets.all(CvSpace.padInner(f)),
        children: [
          Row(children: [
            Icon(err.isNotEmpty ? Icons.error_outline_rounded : (done ? Icons.check_circle_outline_rounded : Icons.downloading_rounded),
                color: err.isNotEmpty ? CvColors.danger : (done ? CvColors.watched : CvColors.accent), size: CvSizes.iconLg),
            const SizedBox(width: CvSpace.s3),
            Expanded(child: Text(
              err.isNotEmpty ? tr('Erreur : {err}', {'err': err})
                  : running ? '${phase.isEmpty ? tr('Téléchargement') : trIf(phase)} · ${pct.round()}${CvLang.isEn ? '%' : ' %'} · ${_dl['title'] ?? ''}'
                  : (done ? tr('Ajouté : le clip est dans la bibliothèque.') : trIf(phase)),
              style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600,
                  color: err.isNotEmpty ? CvColors.danger : CvColors.text1),
            )),
          ]),
          if (running) ...[
            const SizedBox(height: CvSpace.s3),
            CvMeter(value: pct / 100, color: CvColors.accent),
          ],
        ],
      ),
    );
  }
}
