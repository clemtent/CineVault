import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:palette_generator/palette_generator.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../main.dart' show routeObserver;
import '../api.dart';
import '../app_state.dart';
import '../design/cv_detail.dart';
import '../design/cv_tv_detail_preview.dart';
import '../downloads.dart';
import '../episode_spoilers.dart';
import '../i18n.dart';
import '../models.dart';
import '../soundtrack.dart';
import '../request_actions.dart';
import '../theme.dart' show decodeCap;
import '../trailer.dart';
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'actor_screen.dart';
import 'admin_fix_match.dart';
import 'creator_screen.dart';
import 'detail_screen.dart' show ProgressInfoView, kMinResumeSecs, waitPlayerFinalSave;
import 'media_menu.dart' show reportBrokenMedia;
import 'player_screen.dart';
import 'tmdb_detail_screen.dart';
import 'viewing_order_sheet.dart' show UniverseMembership;
import 'video_lists_screen.dart';

/// Fiche SÉRIE (DESIGN_SYSTEM §6.11) : CTA unique (Reprendre S2 · É4 · reste 18 min /
/// Lecture S1 · É1 / Épisode suivant / Revoir), carte « À suivre », compteur « 12/49
/// vus », onglets de saisons COLLANTS (saison par défaut = celle de l'épisode à
/// reprendre, jamais les hors-série d'abord), épisodes à hauteur fixe AVANT la
/// distribution et les similaires (FICHE-10), « Marquer vus jusqu'ici ». Au retour du
/// lecteur : même saison, même défilement, l'épisode lu revient à l'écran (et prend le
/// focus sur TV). TV : épisodes en rangée horizontale de cartes 16:9.
class SeriesDetailScreen extends StatefulWidget {
  final Series series;
  final VoidCallback? onClose; // si fourni (split-view) → ferme le panneau au lieu de pop
  final bool startPlayback;
  const SeriesDetailScreen({super.key, required this.series, this.onClose, this.startPlayback = false});

  @override
  State<SeriesDetailScreen> createState() => _SeriesDetailScreenState();
}

/// Ce que lance le CTA (règle unique §6.11 / C5).
class _Plan {
  const _Plan({
    required this.first,
    required this.target,
    required this.at,
    required this.resuming,
    required this.showNext,
    required this.allSeen,
    required this.seen,
    required this.total,
  });
  final Episode? first;   // 1er épisode normal (jamais un hors-série s'il y a mieux)
  final Episode? target;  // épisode lancé par le CTA
  final int at;           // position de départ du CTA
  final bool resuming;    // reprise d'un épisode entamé
  final bool showNext;    // épisode suivant (≠ premier)
  final bool allSeen;     // tout vu → « Revoir »
  final int seen, total;  // compteur « 12/49 vus » (hors-série exclus)
}

class _SeriesDetailScreenState extends State<SeriesDetailScreen> with RouteAware, WidgetsBindingObserver {
  bool _covered = false;    // un autre écran est par-dessus
  bool _foreground = true;  // l'app est au premier plan
  late final Api _api;
  late final AppState _app;
  SeriesDetail? _detail;
  bool _startedFromCard = false;
  bool _showSpoilers = false;
  int _season = 1;
  String? _error;
  Color? _ambient; // couleur dominante de l'affiche (teinte d'ambiance ≤ 12 %)
  final AmbientBO _ambientBO = AmbientBO(); // BO en fond (extrait 30 s)
  bool _previewPlaying = false;
  List<dynamic> _cast = const []; // têtes d'affiche
  List<dynamic> _similar = const []; // séries similaires
  Map<String, dynamic> _missing = const {}; // saisons/épisodes manquants (TMDB vs NAS)
  final Set<String> _ownRequestScopes = {};
  final Set<String> _reqBusy = {}; // 's-e' en cours de demande
  // Progression PAR ÉPISODE (lot /api/movies/progress-batch) : /api/in-progress ne garde
  // qu'UNE entrée par série → les autres épisodes entamés n'avaient ni barre ni reprise.
  Map<String, ProgressInfo> _epProgress = const {};
  bool _epProgressLoaded = false;  // faux = lot pas (encore) reçu → repli sur « Reprendre »
  int _loadSeq = 0;                // jeton anti-course de _load
  String? _focusPath;              // épisode à ramener à l'écran au retour du lecteur
  // Défilement de la fiche + repères de la liste d'épisodes (téléphone, tablette) et de la
  // rangée TV : au retour du lecteur, l'épisode lu est ramené à l'écran MÊME s'il n'était
  // pas construit (liste paresseuse : une GlobalKey sur la tuile ne suffisait pas).
  final ScrollController _scroll = ScrollController();
  final GlobalKey _epListKey = GlobalKey();
  final GlobalKey _tvRowKey = GlobalKey();
  bool _favorite = false;          // « Ma liste » de CE compte (C6)
  String _logo = '';               // logo-titre TMDB (`logo_path`), '' = titre texte
  // Téléphone / tablette : au-delà de 12 épisodes, « Afficher les N suivants » (§6.11).
  static const int _epPage = 12;
  final Map<int, int> _epShown = {}; // saison → épisodes affichés (absent = défaut)
  String? _trailer;                // null = pas cherchée ; '' = aucune (bouton masqué)
  bool _isAdmin = false;
  bool? _followingCalendar;
  bool _calendarBusy = false;
  String _disks = '', _size = '';  // emplacement (admin) + poids total
  // TV : rangée d'épisodes (défilement initial sur l'épisode visé) + focus au retour.
  final Map<int, ScrollController> _tvRows = {};
  final Map<String, FocusNode> _epNodes = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _app = context.read<AppState>();
    _api = _app.api!;
    if (_app.serverReachable && _app.hasLibrary('series') && widget.series.tmdbId > 0) {
      _loadCalendarFollow();
    }
    _logo = widget.series.logoPath;
    _isAdmin = CvAdmin.quick(_app);
    _load();
    _loadMissing();
    _findTrailer();
    // Palette et BO APRÈS la transition d'ouverture (FICHE-17/19).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(const Duration(milliseconds: 350), () {
        if (mounted) _extractAmbient();
      });
    });
    if (!widget.startPlayback) _startBO();
    if (widget.series.tmdbId > 0) {
      _api.seriesCast(widget.series.tmdbId).then((c) {
        if (mounted && c.isNotEmpty) setState(() => _cast = c);
      });
      _api.seriesSimilar(widget.series.tmdbId).then((s) {
        if (mounted && s.isNotEmpty) setState(() => _similar = s);
      });
    }
    CvAdmin.check(_app).then((v) {
      if (!mounted) return;
      if (v != _isAdmin) setState(() => _isAdmin = v);
      if (v) _loadLocation();
    });
  }

  /// Générique en fond : activé aussi sur TV, et seulement après 1,5 s passées
  /// sur la fiche (FICHE-19).
  Future<void> _startBO() async {
    final p = await SharedPreferences.getInstance();
    if (!(p.getBool('cv_bo_autoplay') ?? true)) return;
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (!mounted || _covered || _previewPlaying || !_foreground) return;
    _ambientBO.start(_api, widget.series.name, isSeries: true, tmdbId: widget.series.tmdbId);
  }

  Future<void> _extractAmbient() async {
    final p = widget.series.posterPath;
    if (p.isEmpty) return;
    try {
      final pal = await PaletteGenerator.fromImageProvider(
        CachedNetworkImageProvider(_api.imageUrl(p, size: 'w185')),
        size: const Size(120, 180),
        maximumColorCount: 8,
      );
      final c = pal.vibrantColor?.color ?? pal.dominantColor?.color ?? pal.mutedColor?.color;
      if (mounted && c != null) setState(() => _ambient = c);
    } catch (_) {}
  }

  Future<void> _findTrailer() async {
    final k = await _api.trailerKey(widget.series.tmdbId, 'tv', widget.series.name);
    if (mounted) setState(() => _trailer = k ?? '');
  }

  Future<void> _loadLocation() async {
    final loc = await _api.seriesLocation(widget.series.showKey);
    if (!mounted) return;
    setState(() {
      _disks = ((loc['disks'] as List?) ?? const []).join(', ');
      _size = cvFrenchSize('${loc['size'] ?? ''}');
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final r = ModalRoute.of(context);
    if (r is PageRoute) routeObserver.subscribe(this, r);
  }

  // La BO ne joue QUE si la fiche est visible ET l'app au 1er plan.
  void _updateAmbient() => (!_covered && _foreground && !_previewPlaying) ? _ambientBO.resume() : _ambientBO.pause();
  @override
  void didPushNext() { _covered = true; _updateAmbient(); }   // écran par-dessus
  @override
  void didPopNext() { _covered = false; _updateAmbient(); _loadMissing(); }   // retour sur la fiche
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    _foreground = s == AppLifecycleState.resumed;
    if (_foreground && !_covered) _loadMissing();
    _updateAmbient();                                          // app en fond → coupe
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    routeObserver.unsubscribe(this);
    _ambientBO.dispose();
    _scroll.dispose();
    for (final c in _tvRows.values) {
      c.dispose();
    }
    for (final n in _epNodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    try {
      // Fiche brute : le modèle + « Ma liste » du compte (C6), en UN appel.
      final j = await _api.seriesDetailJson(widget.series.showKey);
      final d = SeriesDetail.fromJson(j);
      if (!mounted || seq != _loadSeq) return;
      // Rechargement (retour du lecteur, correction admin) : on GARDE la saison affichée
      // si elle existe toujours — avant, on retombait sur la 1re saison à chaque retour.
      final keep = _detail != null && d.seasons.contains(_season);
      setState(() {
        _detail = d;
        _error = null;
        _favorite = j['favorite'] == true;
        _logo = '${j['logo_path'] ?? ''}';
        if (!keep) _season = _defaultSeason(d);
      });
      final prog = await _api.progressBatch(d.episodes.map((e) => e.filePath));
      if (!mounted || seq != _loadSeq) return;
      if (prog != null) {
        setState(() {
          _epProgress = prog;
          _epProgressLoaded = true;
        });
      }
      // Bouton de carte : même choix d'épisode et même reprise que le CTA de la fiche.
      if (widget.startPlayback && !_startedFromCard && (ModalRoute.of(context)?.isCurrent ?? true)) {
        _startedFromCard = true;
        final plan = _plan(d, _app.inProgress);
        final target = plan.target;
        if (target != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) _play(target, at: plan.at, fresh: true);
          });
          WidgetsBinding.instance.ensureVisualUpdate();
        }
      }
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      // Échec d'un RE-chargement : on garde la fiche déjà affichée plutôt qu'une erreur.
      if (_detail == null) setState(() => _error = tr('Le serveur ne répond pas. Vérifie la connexion puis réessaie.'));
    }
  }

  void _retry() {
    setState(() => _error = null);
    _load();
  }

  /// Épisodes jouables triés (saison, épisode).
  List<Episode> _playableSorted(SeriesDetail d) => d.episodes.where((e) => e.filePath.isNotEmpty).toList()
    ..sort((a, b) => a.seasonNumber != b.seasonNumber
        ? a.seasonNumber.compareTo(b.seasonNumber)
        : a.episodeNumber.compareTo(b.episodeNumber));

  /// Premier épisode « normal » : jamais un spécial (saison 0) s'il existe autre chose.
  Episode? _firstRegular(List<Episode> playable) {
    for (final e in playable) {
      if (e.seasonNumber > 0) return e;
    }
    return playable.isEmpty ? null : playable.first;
  }

  /// Progression d'un épisode : lot par épisode (frais) ; tant qu'il n'est pas arrivé,
  /// repli sur l'entrée « Reprendre » de la série.
  ProgressInfo? _progressFor(Episode ep, List<InProgress> inProgress) {
    final p = _epProgress[ep.filePath];
    if (p != null || _epProgressLoaded) return p;
    for (final ip in inProgress) {
      if (ip.filePath == ep.filePath) {
        return ProgressInfo(position: ip.position, duration: ip.duration, finished: ip.finished);
      }
    }
    return null;
  }

  /// Position de départ d'un épisode : SA position si entamé et non terminé, sinon 0 (C4).
  int _startOf(Episode ep, List<InProgress> inProgress) {
    final p = _progressFor(ep, inProgress);
    return (p != null && p.resumable) ? p.position : 0;
  }

  /// Épisode de reprise de CETTE série, résolu de façon SÛRE : chemin exact, puis sans
  /// la casse, puis (saison, épisode). Sans correspondance → null (jamais « S01E01 à la
  /// position d'un autre épisode », cas des chemins changés par une migration).
  ({Episode ep, int at, bool isNext})? _resumeTarget(SeriesDetail d, List<InProgress> inProgress) {
    InProgress? resume;
    for (final ip in inProgress) {
      if (ip.isEpisode && ip.showKey == widget.series.showKey && ip.filePath.isNotEmpty) { resume = ip; break; }
    }
    if (resume == null) return null;
    final playable = d.episodes.where((e) => e.filePath.isNotEmpty).toList();
    Episode? ep;
    for (final e in playable) {
      if (e.filePath == resume.filePath) { ep = e; break; }
    }
    if (ep == null) {
      final fp = resume.filePath.toLowerCase();
      for (final e in playable) {
        if (e.filePath.toLowerCase() == fp) { ep = e; break; }
      }
    }
    if (ep == null && (resume.seasonNumber > 0 || resume.episodeNumber > 0)) {
      for (final e in playable) {
        if (e.seasonNumber == resume.seasonNumber && e.episodeNumber == resume.episodeNumber) { ep = e; break; }
      }
    }
    if (ep == null) return null;
    if (resume.nextEpisode && ep.watched) return null;
    var at = 0;
    if (!resume.nextEpisode) {
      final p = _epProgress[ep.filePath];
      // Entre-temps TERMINÉ (lu jusqu'au générique, liste pas encore à jour) : ce n'est
      // plus une reprise → l'appelant passe à l'épisode suivant (C5), pas à celui-ci.
      if (p != null && p.finished) return null;
      // Position de CET épisode : lot (frais) sinon celle de l'entrée (même épisode).
      at = p != null ? (p.resumable ? p.position : 0) : resume.resumeAt;
      if (at <= kMinResumeSecs) at = 0;
    }
    return (ep: ep, at: at, isNext: at == 0);
  }

  /// « Épisode suivant » quand il n'y a pas de reprise (C5) : `next_up` du serveur s'il
  /// l'envoie, sinon premier épisode NON VU après le dernier vu (hors spéciaux).
  Episode? _nextUp(SeriesDetail d, List<Episode> playable) {
    final nu = d.nextUp;
    if (nu != null) {
      final fp = nu.filePath.toLowerCase();
      for (final e in playable) {
        if (!e.watched && e.filePath.toLowerCase() == fp) return e;
      }
      for (final e in playable) {
        if (!e.watched && e.seasonNumber == nu.season && e.episodeNumber == nu.episode) return e;
      }
    }
    final regular = playable.where((e) => e.seasonNumber > 0).toList();
    final lastSeen = regular.lastIndexWhere((e) => e.watched);
    if (lastSeen < 0) return null;
    for (var i = lastSeen + 1; i < regular.length; i++) {
      if (!regular[i].watched) return regular[i];
    }
    return null;
  }

  /// Saison affichée à l'ouverture : celle de l'épisode à reprendre / suivant, sinon la
  /// PREMIÈRE saison non spéciale — « Hors-série » seulement s'il n'y a rien d'autre.
  int _defaultSeason(SeriesDetail d) {
    final playable = _playableSorted(d);
    final target = _resumeTarget(d, _app.inProgress)?.ep ?? _nextUp(d, playable);
    if (target != null && d.seasons.contains(target.seasonNumber)) return target.seasonNumber;
    final regular = d.seasons.where((sn) => sn > 0).toList()..sort();
    if (regular.isNotEmpty) return regular.first;
    return d.seasons.isNotEmpty ? d.seasons.first : 1;
  }

  /// Règle unique du CTA (§6.11) : épisode entamé → sinon épisode suivant → sinon S1 É1.
  _Plan _plan(SeriesDetail d, List<InProgress> inProgress) {
    final playable = _playableSorted(d);
    final first = _firstRegular(playable);
    final target = _resumeTarget(d, inProgress);
    final resuming = target != null && target.at > 0;
    final next = resuming ? null : (target?.ep ?? _nextUp(d, playable));
    final regular = playable.where((e) => e.seasonNumber > 0).toList();
    final seen = regular.where((e) => e.watched).length;
    final allSeen = regular.isNotEmpty && seen == regular.length;
    final showNext = next != null && next.filePath != first?.filePath;
    final Episode? t = resuming ? target.ep : (showNext ? next : first);
    final int at = resuming ? target.at : (t == null ? 0 : _startOf(t, inProgress));
    return _Plan(
      first: first,
      target: t,
      at: at,
      resuming: resuming,
      showNext: showNext,
      allSeen: allSeen,
      seen: seen,
      total: regular.length,
    );
  }

  Future<void> _loadMissing() async {
    final snapshot = _api.requests();
    final m = await _api.seriesMissing(widget.series.showKey);
    final response = await snapshot;
    if (!mounted) return;
    final tid = _detail?.tmdbId ?? widget.series.tmdbId;
    setState(() {
      _missing = m;
      _ownRequestScopes
        ..clear()
        ..addAll((response['requests'] as List? ?? const []).whereType<Map>()
          .where((r) => isMyRequest(r, _app.user?.id) && normMediaType(r['media_type']) == 'tv' &&
            '${r['tmdb_id']}' == '$tid' && Api.activeRequestStatuses.contains(r['status']) && r['status'] != 'added')
          .map((r) => '${r['season'] ?? 0}-${r['episode'] ?? 0}'));
    });
  }

  // Épisodes manquants de la saison donnée (TMDB vs NAS).
  List<Map<String, dynamic>> _missingForSeason(int sn) {
    final seasons = (_missing['seasons'] as List?) ?? const [];
    for (final s in seasons) {
      if (s is Map && (s['season'] as num?)?.toInt() == sn) {
        return ((s['missing'] as List?) ?? const [])
            .whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      }
    }
    return const [];
  }

  String _fmtAir(String iso) {
    if (iso.length < 10) return iso;
    const mois = ['', 'janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', 'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.'];
    final y = iso.substring(0, 4), m = int.tryParse(iso.substring(5, 7)) ?? 0, day = iso.substring(8, 10);
    if (CvLang.isEn && m > 0 && m < 13) return '${cvMonthName(m, short: true)} ${int.tryParse(day) ?? day}, $y';
    return '${int.tryParse(day) ?? day} ${m > 0 && m < 13 ? mois[m] : ''} $y';
  }

  String _code(int sn, int en) => tr('S{s} · É{e}', {'s': sn, 'e': en});

  // Crée une demande d'épisode (ou de saison entière si en == 0).
  Future<void> _requestEpisode(int sn, int en, {String? title}) async {
    final key = '$sn-$en';
    final tid = _detail?.tmdbId ?? widget.series.tmdbId;
    if (_reqBusy.contains(key) || _api.household.value.status(tid, 'tv', season: sn, episode: en) != null) return;
    setState(() => _reqBusy.add(key));
    final d = _detail;
    final label = '${d?.name ?? widget.series.name} — S${sn.toString().padLeft(2, '0')}'
        '${en > 0 ? 'E${en.toString().padLeft(2, '0')}' : ''}'
        '${title != null && title.isNotEmpty ? ' · $title' : ''}';
    final o = await _api.sendRequest({
      'tmdb_id': tid,
      'media_type': 'tv',
      'season': sn,
      'episode': en,
      'title': label,
      'year': widget.series.year,
      'poster_path': widget.series.posterPath,
      'overview': '',
    });
    if (!mounted) return;
    setState(() => _reqBusy.remove(key));
    showRequestOutcome(context, o, title: en > 0 ? _code(sn, en) : tr('saison {s}', {'s': sn}));
    // Créée ou déjà demandée (409) : la ligne passe à « Déjà demandé » (statut relu).
    if (o.ok || o.alreadyRequested) _loadMissing();
  }

  /// « Retirer ma demande » d'un épisode — ou de la saison entière qui le couvre —, avec
  /// confirmation.
  Future<void> _withdrawEpisode(int sn, int en, {String? title}) async {
    final tid = (_detail?.tmdbId ?? 0) > 0 ? _detail!.tmdbId : widget.series.tmdbId;
    final me = _app.user?.id;
    final res = await _api.requests();
    if (!mounted) return;
    bool active(Map<String, dynamic>? r) =>
        r != null && Api.activeRequestStatuses.contains(normRequestStatus(r['status']));
    var r = findMyRequest(res, me, tmdbId: tid, mediaType: 'tv', season: sn, episode: en);
    var whole = false;
    if (!active(r) && en > 0) {
      r = findMyRequest(res, me, tmdbId: tid, mediaType: 'tv', season: sn);
      whole = true;
    }
    final id = int.tryParse('${r?['id'] ?? ''}') ?? 0;
    if (!active(r) || id <= 0) {
      CvToast.show(context, tr('Aucune demande de ta part à retirer.'), kind: CvToastKind.info);
      return;
    }
    final label = whole || en == 0
        ? tr('Saison {s}', {'s': sn})
        : '${_code(sn, en)}${title != null && title.isNotEmpty ? ' · $title' : ''}';
    final done = await withdrawRequest(context, id: id, title: label);
    if (done && mounted) _loadMissing();
  }

  // ── Lecture ─────────────────────────────────────────────────────────────────

  // Un lancement à la fois (la relecture de la position prend jusqu'à 3 s).
  bool _launching = false;

  /// Lance un épisode. [at] = position voulue ; [fresh] = « reprendre là où j'en suis » :
  /// la position est alors RELUE au serveur (progress().resumeAt, 0 si terminé — C4),
  /// [at] ne servant que de repli sans réseau. Sans [fresh] (« Recommencer »,
  /// « Revoir »), [at] est pris tel quel.
  Future<void> _play(Episode ep, {int at = 0, bool fresh = false}) async {
    if (ep.filePath.isEmpty || _launching) return;
    final app = _app;
    if (fresh) {
      _launching = true;
      try {
        final r = await app.resumePositionFor(ep.filePath, isSeries: true, fallback: at);
        at = r > kMinResumeSecs ? r : 0;
      } catch (_) {
        // Réseau KO : on garde la position connue.
      } finally {
        _launching = false;
      }
      if (!mounted) return;
    }
    _ambientBO.stop(); // coupe la BO avant de lancer l'épisode
    final d = _detail;
    final launchedSeason = _season;

    // Épisode TÉLÉCHARGÉ → lecture du fichier du téléphone (hors-ligne, NAS épargné).
    final local = context.read<Downloads>().videoPathFor(ep.filePath);
    // Toutes les saisons (épisodes jouables, triés) → suivant/précédent/autoplay
    // traversent les saisons ; le détail complet alimente le sélecteur de saison.
    // ⚠️ En lecture LOCALE, le lecteur rejoue son fichier local pour tout épisode choisi
    // dans son panneau : on ne lui passe donc que CET épisode (pas d'enchaînement vers
    // un fichier qu'il lirait… à la place du bon).
    final all = (d != null && local == null) ? _playableSorted(d) : [ep];
    final idx = all.indexWhere((e) => e.filePath == ep.filePath);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayerScreen(
        streamUrl: local == null ? _api.streamUrl(ep.filePath, t: at) : '',
        localPath: local,
        title: '${widget.series.name} — ${ep.code}',
        filePath: ep.filePath,
        startAt: at,
        durationHint: ep.runtime > 0 ? ep.runtime * 60 : 0,
        isSeries: true,
        episodes: all,
        episodeIndex: idx < 0 ? 0 : idx,
        seriesName: widget.series.name,
        seriesDetail: local == null ? d : null,
        // Mémoire audio/sous-titres PAR SÉRIE (EP-08/PLAY-14) : sans la clé, le lecteur
        // ne retenait ni ne réappliquait rien depuis la fiche série (chemin principal).
        showKey: widget.series.showKey,
        // id TMDB de la SÉRIE (envoi vers un écran, mini-lecteur). Sans risque : le lecteur
        // ne demande l'alerte « scène post-générique » (table movies) que si !isSeries.
        tmdbId: (d != null && d.tmdbId > 0) ? d.tmdbId : widget.series.tmdbId,
      ),
      // Idem films : au retour du lecteur, la progression des épisodes est relue
      // (sinon « Reprendre » repartait du début de l'épisode déjà entamé).
    )).then((_) async {
      // La dernière position part SANS attente à la fermeture du lecteur → on la laisse
      // arriver au serveur avant de relire (sinon on relit l'ancienne).
      await waitPlayerFinalSave(app);   // … puis « Reprendre » relu (AppState.afterPlayback)
      if (!mounted) return;
      await _load();
      if (!mounted || _detail == null) return;
      // Le lecteur a pu enchaîner (épisode suivant, voire saison suivante) : on suit
      // l'épisode en cours SI on est resté sur la saison de lancement, et on le ramène
      // à l'écran. Sinon la saison choisie et le défilement sont conservés tels quels.
      final focus = _resumeTarget(_detail!, app.inProgress)?.ep ?? ep;
      setState(() {
        if (focus.seasonNumber != _season && _season == launchedSeason &&
            _detail!.seasons.contains(focus.seasonNumber)) {
          _season = focus.seasonNumber;
        }
        _focusPath = focus.filePath;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && focus.seasonNumber == _season) _revealEpisode(focus.filePath);
      });
    });
  }

  /// Ramène l'épisode [path] de la saison affichée à l'écran puis lui rend le focus
  /// (§6.11, §7.5). La liste est paresseuse : si sa tuile n'est pas construite, on
  /// calcule sa position (hauteur FIXE × rang + début de la liste dans la page).
  Future<void> _revealEpisode(String path) async {
    final d = _detail;
    if (d == null) return;
    final eps = d.episodesOf(_season);
    final i = eps.indexWhere((e) => e.filePath == path);
    if (i < 0) return;
    final f = CvTokens.of(context).format;
    final dur = CvMotion.of(context, CvMotion.slow);
    final extent = EpisodeTile.extentFor(context);
    if (f.isTv) {
      // Rangée horizontale : la carte à la gouttière, puis la rangée dans la page.
      final ctrl = _tvRows[_season];
      if (ctrl != null && ctrl.hasClients) {
        final w = CvSizes.landscapeWidth(MediaQuery.sizeOf(context).width, isTv: true, navWidth: 0);
        final x = i * (w + CvSpace.cardGap(f));
        ctrl.jumpTo(x.clamp(ctrl.position.minScrollExtent, ctrl.position.maxScrollExtent));
      }
      final row = _tvRowKey.currentContext;
      if (row != null) {
        await Scrollable.ensureVisible(row, alignment: 0.15, duration: dur, curve: CvMotion.inOut);
      }
    } else {
      // Épisode encore replié sous « Afficher les N suivants » : on déplie d'abord.
      if (i >= _shownCount(eps, path)) {
        setState(() => _epShown[_season] = eps.length);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
      }
      final tile = _epNodes[path]?.context;
      if (tile != null && tile.mounted) {
        await Scrollable.ensureVisible(tile, alignment: 0.35, duration: dur, curve: CvMotion.inOut);
      } else {
        final ro = _epListKey.currentContext?.findRenderObject();
        if (ro is RenderSliver && _scroll.hasClients && mounted) {
          final pos = _scroll.position;
          final top = ro.constraints.precedingScrollExtent + i * extent;
          final target = (top - pos.viewportDimension * 0.35).clamp(pos.minScrollExtent, pos.maxScrollExtent);
          await _scroll.animateTo(target, duration: dur, curve: CvMotion.inOut);
        }
      }
    }
    if (!mounted) return;
    // TV / clavier : l'épisode qui vient d'être lu reprend le focus (§7.5).
    // Nœud ATTACHÉ seulement : sur TV, si l'onglet « Épisodes » n'est pas affiché, un
    // requestFocus sur un nœud détaché serait différé par Flutter et volerait le focus
    // plus tard (à l'ouverture de l'onglet, en plein déplacement dans la barre).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final n = _epNodes[path];
      if (mounted && n != null && n.context != null) n.requestFocus();
    });
  }

  // Bande-annonce dans le lecteur de l'app : le serveur la PRÉPARE d'abord (trailer.dart),
  // vidéo suivante si YouTube bloque la première, message clair sinon.
  Future<void> _playTrailer() async {
    final d = _detail;
    final tid = (d != null && d.tmdbId > 0) ? d.tmdbId : widget.series.tmdbId;
    final exists = await playTrailer(context,
        tmdbId: tid,
        type: 'tv',
        title: widget.series.name,
        knownKey: _trailer,
        onStart: _ambientBO.stop);   // coupe la BO avant la bande-annonce
    if (!exists && mounted) setState(() => _trailer = '');   // aucune : bouton masqué
  }

  // ── Vu / non vu (optimiste, « Annuler ») ────────────────────────────────────

  Future<bool> _updateWatched(List<Episode> eps, bool watched, {bool batch = false}) async {
    // « Annuler » peut suivre un rechargement de la fiche : actualiser les objets affichés.
    final current = {for (final ep in _detail?.episodes ?? eps) ep.filePath: ep};
    final targets = [for (final ep in eps) current[ep.filePath] ?? ep];
    final pending = batch ? _app.setSeasonWatched(targets, watched) : _app.setEpisodeWatched(targets.single, watched);
    setState(() {
      if (watched) return;
      // Le serveur remet à zéro la progression d'un épisode marqué non vu.
      final progress = Map.of(_epProgress);
      for (final ep in targets) {
        if (progress[ep.filePath]?.finished == true) progress.remove(ep.filePath);
      }
      _epProgress = progress;
    });
    final ok = await pending;
    if (mounted) {
      setState(() {});
      _load(); // Relit la frontière anti-spoilers après le changement de progression.
    }
    return ok;
  }

  /// Marque [eps] vus / non vus en UN appel ; toast « Annuler » qui rétablit exactement
  /// les épisodes changés.
  Future<void> _markMany(List<Episode> eps, bool watched, String done) async {
    final changed = eps.where((e) => e.filePath.isNotEmpty && e.watched != watched).toList();
    if (changed.isEmpty) {
      CvToast.show(context, watched ? tr('Déjà tout vu') : tr('Rien à retirer'), kind: CvToastKind.info);
      return;
    }
    final ok = await _updateWatched(changed, watched, batch: true);
    if (!mounted) return;
    if (!ok) {
      CvToast.show(context, tr("Échec — la mise à jour n'a pas pu être enregistrée."), kind: CvToastKind.error);
      return;
    }
    CvToast.show(context, done, kind: CvToastKind.success, action: tr('Annuler'), onAction: () async {
      if (mounted) await _updateWatched(changed, !watched, batch: true);
    });
  }

  Future<void> _toggleSeriesWatched(_Plan plan) async {
    final d = _detail;
    if (d == null) return;
    final all = d.episodes.where((e) => e.filePath.isNotEmpty).toList();
    if (all.isEmpty) {
      CvToast.show(context, tr('Aucun épisode disponible'), kind: CvToastKind.info);
      return;
    }
    if (!plan.allSeen) {
      // Toute une série d'un coup : confirmation (l'historique de la série change).
      final ok = await CvConfirm.show(
        context,
        title: tr('Marquer toute la série vue ?'),
        message: trn(all.length, '{n} épisode de « {name} » passeront en « vu ». Tu pourras annuler juste après.',
            '{n} épisodes de « {name} » passeront en « vu ». Tu pourras annuler juste après.', {'name': widget.series.name}),
        confirmLabel: tr('Tout marquer vu'),
        destructive: false,
        icon: Icons.done_all_rounded,
      );
      if (!ok || !mounted) return;
    }
    await _markMany(all, !plan.allSeen, plan.allSeen ? tr('Série marquée non vue') : tr('Série marquée vue'));
  }

  /// « Marquer vus jusqu'ici » : tous les épisodes normaux jusqu'à [ep] inclus.
  Future<void> _markUpTo(Episode ep) async {
    final d = _detail;
    if (d == null) return;
    final list = _playableSorted(d).where((e) {
      if (e.seasonNumber == 0 && ep.seasonNumber != 0) return false;
      if (e.seasonNumber < ep.seasonNumber) return true;
      return e.seasonNumber == ep.seasonNumber && e.episodeNumber <= ep.episodeNumber;
    }).toList();
    await _markMany(list, true, tr("Vus jusqu'à {code}", {'code': _code(ep.seasonNumber, ep.episodeNumber)}));
  }

  Future<void> _toggleEpisodeWatched(Episode ep) async {
    final was = ep.watched;
    final ok = await _updateWatched([ep], !was);
    if (!mounted) return;
    if (!ok) {
      CvToast.show(context, tr("Échec — l'épisode n'a pas pu être mis à jour."), kind: CvToastKind.error);
      return;
    }
    CvToast.show(context, was ? tr('Épisode non vu') : tr('Épisode marqué vu'),
        kind: CvToastKind.success, action: tr('Annuler'), onAction: () async {
      if (mounted) await _updateWatched([ep], was);
    });
  }

  Future<void> _toggleFavorite() async {
    final was = _favorite;
    setState(() => _favorite = !was);
    final ok = await _api.setSeriesFavorite(widget.series.showKey, !was);
    if (!mounted) return;
    if (!ok) {
      setState(() => _favorite = was);
      CvToast.show(context, tr("Échec — « Ma liste » n'a pas pu être mise à jour."), kind: CvToastKind.error);
      return;
    }
    CvToast.show(context, was ? tr('Retirée de ta liste') : tr('Ajoutée à ta liste'),
        kind: CvToastKind.success, action: tr('Annuler'), onAction: () async {
      if (await _api.setSeriesFavorite(widget.series.showKey, was) && mounted) {
        setState(() => _favorite = was);
      }
    });
  }

  // ── Téléchargement hors-ligne (épisode / saison / prochains / série) ─────────

  void _downloadEpisodes(List<Episode> eps, String label) {
    final dl = context.read<Downloads>();
    final playable = eps.where((e) => e.filePath.isNotEmpty).toList()
      ..sort((a, b) => a.seasonNumber != b.seasonNumber
          ? a.seasonNumber.compareTo(b.seasonNumber)
          : a.episodeNumber.compareTo(b.episodeNumber));
    if (playable.isEmpty) {
      CvToast.show(context, tr('Aucun épisode à télécharger'), kind: CvToastKind.info);
      return;
    }
    CvToast.show(context, trn(playable.length, '{label} — {n} épisode en file', '{label} — {n} épisodes en file', {'label': label}),
        kind: CvToastKind.info);
    final poster = _api.imageUrl(
        widget.series.posterPath.isNotEmpty ? widget.series.posterPath : widget.series.backdropPath);
    // File séquentielle (un épisode à la fois → ne sature pas le NAS/réseau).
    () async {
      for (final ep in playable) {
        if (!mounted) return;
        await dl.start(
          filePath: ep.filePath,
          streamUrl: _api.downloadUrl(ep.filePath),
          title: '${widget.series.name} — ${ep.code}',
          posterUrl: poster,
          // Identité de l'épisode → reprise et synchro de la progression hors-ligne.
          isSeries: true,
          showKey: widget.series.showKey,
          tmdbId: widget.series.tmdbId,
          durationHint: ep.runtime > 0 ? ep.runtime * 60 : 0,
        );
      }
    }();
  }

  void _downloadSeason(int sn) {
    final d = _detail;
    if (d != null) _downloadEpisodes(d.episodesOf(sn), SeasonChips.labelOf(sn));
  }

  /// Plus de saison entière en un toucher (FICHE-18) : on CHOISIT (saison affichée,
  /// 3 prochains non vus « à la Netflix », série complète) avec le nombre d'épisodes.
  void _downloadMenu(_Plan plan) {
    final d = _detail;
    if (d == null) return;
    final season = d.episodesOf(_season).where((e) => e.filePath.isNotEmpty).toList();
    final playable = _playableSorted(d).where((e) => e.seasonNumber > 0).toList();
    final start = plan.target == null ? 0 : playable.indexWhere((e) => e.filePath == plan.target!.filePath);
    final nextThree = playable.skip(start < 0 ? 0 : start).where((e) => !e.watched).take(3).toList();
    final all = d.episodes.where((e) => e.filePath.isNotEmpty).toList();
    String n(int c) => trn(c, '{n} épisode', '{n} épisodes');
    showDetailActions(context, title: tr('Télécharger'), entries: [
      if (nextThree.isNotEmpty)
        DetailMenuEntry(Icons.bolt_rounded, tr('Les {n} prochains épisodes', {'n': nextThree.length}),
            () => _downloadEpisodes(nextThree, tr('Prochains épisodes')),
            subtitle: tr('{code} et suivants · Wi-Fi conseillé', {'code': _code(nextThree.first.seasonNumber, nextThree.first.episodeNumber)})),
      if (season.isNotEmpty)
        DetailMenuEntry(Icons.download_rounded, '${SeasonChips.labelOf(_season)} · ${n(season.length)}',
            () => _downloadSeason(_season), subtitle: tr('Plusieurs Go · Wi-Fi conseillé')),
      DetailMenuEntry(Icons.download_for_offline_rounded, tr('Série complète · {eps}', {'eps': n(all.length)}),
          () => _downloadEpisodes(all, tr('Série complète')),
          subtitle: _size.isNotEmpty ? tr('{size} au total · Wi-Fi conseillé', {'size': _size}) : tr('Très volumineux · Wi-Fi conseillé')),
    ]);
  }

  // ── Menus ───────────────────────────────────────────────────────────────────

  Future<void> _loadCalendarFollow() async {
    try {
      final data = await _api.viewingCalendar(showKey: widget.series.showKey);
      final following = data['following'];
      if (mounted && following is bool) setState(() => _followingCalendar = following);
    } catch (_) {
      // Les serveurs antérieurs au calendrier ne proposent pas cette action.
    }
  }

  Future<void> _toggleCalendarFollow() async {
    final previous = _followingCalendar;
    if (previous == null || _calendarBusy) return;
    _calendarBusy = true;
    try {
      final data = await _api.viewingCalendar(showKey: widget.series.showKey, follow: !previous);
      if (!mounted) return;
      final following = data['following'];
      if (following is! bool) throw StateError(tr('État du calendrier inconnu'));
      setState(() => _followingCalendar = following);
      CvToast.show(context, following ? tr('Série suivie dans le calendrier') : tr('Suivi du calendrier arrêté'),
        kind: CvToastKind.success);
    } catch (_) {
      if (mounted) CvToast.show(context, tr('Le suivi n’a pas pu être modifié.'), kind: CvToastKind.error);
    } finally {
      _calendarBusy = false;
    }
  }

  void _more(_Plan plan) {
    final tv = CvTokens.of(context).isTv;
    showDetailActions(context, title: widget.series.name, entries: [
      if (plan.resuming && plan.target != null)
        DetailMenuEntry(Icons.restart_alt_rounded, tr("Recommencer l'épisode"), () => _play(plan.target!))
      else if (plan.showNext && plan.first != null)
        DetailMenuEntry(Icons.first_page_rounded, tr('Depuis le début'), () => _play(plan.first!)),
      if (widget.series.showKey.isNotEmpty)
        DetailMenuEntry(Icons.playlist_add_rounded, tr('Listes cinéma'),
            () => addVideoToList(context, 'show', widget.series.showKey, widget.series.name)),
      if (tv) DetailMenuEntry(Icons.info_outline_rounded, tr('Informations'), _showInfo),
      if (tv) DetailMenuEntry(Icons.download_rounded, tr('Télécharger'), () => _downloadMenu(plan)),
      if (_followingCalendar != null)
        DetailMenuEntry(Icons.event_available_outlined,
          _followingCalendar! ? tr('Ne plus suivre dans le calendrier') : tr('Suivre dans le calendrier'),
          _toggleCalendarFollow),
      DetailMenuEntry(Icons.music_note_rounded, tr('Bande originale'),
          () => Soundtrack.pick(context, widget.series.name, isSeries: true, tmdbId: widget.series.tmdbId)),
      if (_isAdmin)
        DetailMenuEntry(Icons.auto_fix_high_rounded, tr('Corriger la fiche'),
            () => showFixMatchSheet(context, kind: 'series', matchKey: widget.series.showKey,
                currentName: widget.series.name, onFixed: _load),
            subtitle: tr('Admin · mauvaise correspondance TMDB')),
      DetailMenuEntry(Icons.report_gmailerrorred_rounded, tr('Signaler un problème'),
          () => reportBrokenMedia(context, series: widget.series),
          subtitle: tr('Ne se lance pas, mauvaise langue…')),
    ]);
  }

  void _episodeMenu(Episode ep, {required bool hideSpoilers}) {
    final p = _progressFor(ep, _app.inProgress);
    final resumable = p != null && p.resumable;
    final code = _code(ep.seasonNumber, ep.episodeNumber);
    showDetailActions(context, title: hideSpoilers ? code : '$code · ${ep.label}', entries: [
      DetailMenuEntry(Icons.play_arrow_rounded, resumable ? tr('Reprendre') : tr('Lire'),
          () => _play(ep, at: _startOf(ep, _app.inProgress), fresh: true)),
      if (resumable)
        DetailMenuEntry(Icons.restart_alt_rounded, tr("Recommencer l'épisode"), () => _play(ep)),
      DetailMenuEntry(Icons.info_outline_rounded, tr("Détails de l'épisode"),
          () => _showEpisodeSheet(ep, p, hideSpoilers: hideSpoilers)),
      DetailMenuEntry(ep.watched ? Icons.remove_done_rounded : Icons.check_circle_outline_rounded,
          ep.watched ? tr('Marquer non vu') : tr('Marquer vu'), () => _toggleEpisodeWatched(ep),
          color: ep.watched ? null : CvColors.watched),
      DetailMenuEntry(Icons.done_all_rounded, tr("Marquer vus jusqu'ici"), () => _markUpTo(ep),
          subtitle: tr('Tous les épisodes précédents, et celui-ci')),
      DetailMenuEntry(Icons.download_rounded, tr("Télécharger l'épisode"),
          () => _downloadEpisodes([ep], tr('Épisode {n}', {'n': _code(ep.seasonNumber, ep.episodeNumber)}))),
      DetailMenuEntry(Icons.report_gmailerrorred_rounded, tr('Signaler un problème'),
          () => reportBrokenMedia(context, series: widget.series, season: ep.seasonNumber,
              episode: ep.episodeNumber, episodeTitle: hideSpoilers ? '' : ep.title)),
    ]);
  }

  /// [mine] : l'épisode est déjà demandé PAR MOI → « Retirer ma demande » au lieu de
  /// « Demander » (contrat R1).
  void _missingMenu(int sn, int en, String title, bool released, {bool mine = false}) => showDetailActions(
        context,
        title: '${_code(sn, en)}${title.isNotEmpty ? ' · $title' : ''}',
        entries: [
          if (mine)
            DetailMenuEntry(Icons.remove_circle_outline_rounded, tr('Retirer ma demande'),
                () => _withdrawEpisode(sn, en, title: title))
          else
            DetailMenuEntry(Icons.add_circle_outline_rounded,
                released ? tr('Demander cet épisode') : tr('Demander (pas encore sorti)'),
                () => _requestEpisode(sn, en, title: title), color: CvColors.accent),
        ],
      );

  // ── Construction ────────────────────────────────────────────────────────────

  /// Libellé du CTA (§6.11).
  String _ctaLabel(_Plan plan, List<InProgress> inProgress) {
    final t = plan.target;
    if (t == null) return tr('Lecture');
    final code = _code(t.seasonNumber, t.episodeNumber);
    // Le temps restant est déjà écrit sous la barre de progression, juste au-dessus.
    if (plan.resuming) return tr('Reprendre {code}', {'code': code});
    if (plan.allSeen && !plan.showNext) return tr('Revoir');
    if (plan.showNext) return tr('Épisode suivant {code}', {'code': code});
    return tr('Lecture {code}', {'code': code});
  }

  Widget _cta(_Plan plan, List<InProgress> inProgress, CvFormat f) {
    final t = plan.target;
    final revoir = plan.allSeen && !plan.showNext && !plan.resuming;
    final play = CvButton.play(
      label: _ctaLabel(plan, inProgress),
      icon: revoir ? Icons.replay_rounded : Icons.play_arrow_rounded,
      size: CvButtonSize.lg,
      expand: f.isPhone,
      minWidth: f.isPhone ? null : CvSizes.playMinWidthDetail,
      autofocus: f.isTv,
      disabledReason: t == null ? tr('Aucun épisode disponible') : null,
      onPressed: t == null
          ? null
          // « Revoir » = S1 É1 depuis 0 ; sinon l'épisode visé à SA position (relue).
          : () => revoir ? _play(t) : _play(t, at: plan.at, fresh: true),
    );
    // TV : colonne étroite → un seul bouton (le reste dans « Plus »).
    if (f.isTv) return play;
    final download = CvButton.secondary(
      label: tr('Télécharger'),
      icon: Icons.download_rounded,
      size: CvButtonSize.lg,
      expand: f.isPhone,
      onPressed: () => _downloadMenu(plan),
    );
    if (f.isPhone) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        play,
        const SizedBox(height: CvSpace.s2),
        download,
      ]);
    }
    return Wrap(spacing: CvSpace.s3, runSpacing: CvSpace.s3, children: [play, download]);
  }

  Widget _stateLine(_Plan plan, List<InProgress> inProgress, int tmdbId) {
    final t = plan.target;
    final p = (plan.resuming && t != null) ? _progressFor(t, inProgress) : null;
    return StateLine(
      tmdbId: tmdbId,
      type: 'tv',
      progress: p != null ? p.fraction : 0,
      remainingSecs: p?.remaining ?? 0,
      label: (p != null && t != null) ? _code(t.seasonNumber, t.episodeNumber) : null,
      seen: plan.seen,
      total: plan.total,
    );
  }

  void _showInfo() => showTvTitleInfo(context, title: _detail?.name ?? widget.series.name,
    subtitle: tr('Série'), overview: _detail?.overview ?? widget.series.overview,
    facts: _detail == null ? const [] : _facts(_detail!));

  /// Trois actions + « Plus » : Ma liste · Tout vu · Bande-annonce.
  Widget _actions(_Plan plan) {
    return ActionRow(actions: [
      DetailAction(
        icon: Icons.add_rounded,
        toggledIcon: Icons.check_rounded,
        label: tr('Ma liste'),
        toggled: _favorite,
        onTap: _toggleFavorite,
      ),
      DetailAction(
        icon: Icons.check_circle_outline_rounded,
        toggledIcon: Icons.check_circle_rounded,
        toggledColor: CvColors.watched,
        label: plan.allSeen ? tr('Vue') : tr('Tout vu'),
        toggled: plan.allSeen,
        onTap: () => _toggleSeriesWatched(plan),
      ),
      if (_trailer != '')
        DetailAction(icon: Icons.movie_outlined, label: tr('Bande-annonce'), onTap: _playTrailer),
      DetailAction(icon: Icons.more_horiz_rounded, label: tr('Plus'), onTap: () => _more(plan)),
    ]);
  }

  // ── SAISONS : « 3/5 saisons » ───────────────────────────────────────────────
  // Ce qu'il y a SUR LE SERVEUR sur ce qui EXISTE (TMDB). Vert = complète, orange (+
  // icône) = il en manque. Toucher → le détail saison par saison.

  /// (saisons présentes sur le serveur, saisons existantes) — hors-série exclus.
  (int, int) _seasonCounts(SeriesDetail? d) {
    final tmdbSeasons = (_missing['seasons'] as List?) ?? const [];
    if (tmdbSeasons.isNotEmpty) {
      var owned = 0;
      for (final e in tmdbSeasons) {
        final m = Map<String, dynamic>.from(e as Map);
        if (((m['present'] as num?)?.toInt() ?? 0) > 0) owned++;
      }
      return (owned, tmdbSeasons.length);
    }
    return (d?.seasons.where((sn) => sn != 0).length ?? 0, 0);
  }

  bool _complete(SeriesDetail? d) {
    final (owned, total) = _seasonCounts(d);
    if (total == 0) return false;
    final tmdbSeasons = (_missing['seasons'] as List?) ?? const [];
    // Complète seulement si TOUT est là : toutes les saisons ET tous leurs épisodes.
    final allEps = tmdbSeasons.every((e) {
      final m = Map<String, dynamic>.from(e as Map);
      final p = (m['present'] as num?)?.toInt() ?? 0;
      final t = (m['total'] as num?)?.toInt() ?? 0;
      return t > 0 && p >= t;
    });
    return owned >= total && allEps;
  }

  Widget _seasonsChip(SeriesDetail? d) {
    final (owned, total) = _seasonCounts(d);
    if (owned == 0 && total == 0) return const SizedBox.shrink();
    final f = CvTokens.of(context).format;
    final known = total > 0;
    final complete = _complete(d);
    final Color c = !known ? CvColors.text1 : (complete ? CvColors.watched : CvColors.warning);
    // Toutes les saisons présentes mais des épisodes manquent : on le DIT (« 2/2 saisons »
    // en orange était trompeur).
    final label = known
        ? (owned >= total && !complete ? tr('Épisodes manquants') : trn(total, '{owned}/{n} saison', '{owned}/{n} saisons', {'owned': owned}))
        : trn(owned, '{n} saison', '{n} saisons');
    return CvFocusable(
      onTap: () => _seasonsSheet(d),
      radius: CvRadius.xs,
      focusScale: CvFocusStyle.controlScaleFor(context),
      semanticLabel: tr('{label}, détail des saisons', {'label': label}),
      child: Container(
        height: CvSizes.badgeHeight(f) + 4,
        padding: const EdgeInsets.symmetric(horizontal: CvSizes.badgePadX),
        decoration: known
            ? CvDecorations.badgeSoft(complete ? CvColors.watchedSoft : CvColors.warningSoft, c)
            : CvDecorations.badgeSoft(CvColors.imageOutline, CvColors.stroke3),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(complete ? Icons.check_circle_rounded : (known ? Icons.cloud_off_rounded : Icons.layers_rounded),
              size: CvSizes.iconSm, color: c),
          const SizedBox(width: CvSpace.s1),
          Text(label.toUpperCase(), style: CvType.badge(f).copyWith(color: c)),
          Icon(Icons.expand_more_rounded, size: CvSizes.iconSm, color: c),
        ]),
      ),
    );
  }

  /// Feuille « détail des saisons » : épisodes possédés / existants par saison ; un
  /// toucher bascule la fiche sur cette saison.
  void _seasonsSheet(SeriesDetail? d) {
    final tmdbSeasons = (_missing['seasons'] as List?) ?? const [];
    final (owned, total) = _seasonCounts(d);
    final rows = <(int, int, int, bool)>[];
    if (tmdbSeasons.isEmpty) {
      for (final sn in SeasonChips.ordered(d?.seasons ?? const <int>[])) {
        rows.add((sn, d?.episodesOf(sn).length ?? 0, 0, true));
      }
    } else {
      for (final e in tmdbSeasons) {
        final m = Map<String, dynamic>.from(e as Map);
        final pres = (m['present'] as num?)?.toInt() ?? 0;
        rows.add(((m['season'] as num?)?.toInt() ?? 0, pres, (m['total'] as num?)?.toInt() ?? 0, pres > 0));
      }
    }
    if (rows.isEmpty) return;
    final header = total > 0
        ? trn(owned, '{n} saison sur {total}', '{n} saisons sur {total}', {'total': total})
        : trn(owned, '{n} saison', '{n} saisons');
    showDetailActions(context, title: header, entries: [
      for (final r in rows)
        DetailMenuEntry(
          r.$2 == 0
              ? Icons.cloud_off_rounded
              : ((r.$3 > 0 ? r.$2 >= r.$3 : r.$4) ? Icons.check_circle_rounded : Icons.hourglass_bottom_rounded),
          SeasonChips.labelOf(r.$1),
          () {
            if (r.$4 && mounted) setState(() => _season = r.$1);
          },
          subtitle: r.$2 == 0
              ? tr('Absente du serveur')
              : (r.$3 > 0 ? tr('{p}/{t} épisodes sur le serveur', {'p': r.$2, 't': r.$3}) : trn(r.$2, '{n} épisode', '{n} épisodes')),
          color: r.$2 == 0
              ? CvColors.warning
              : ((r.$3 > 0 ? r.$2 >= r.$3 : r.$4) ? CvColors.watched : CvColors.warning),
        ),
    ]);
  }

  // ── Épisodes ────────────────────────────────────────────────────────────────

  EpisodeView _view(Episode ep, ProgressInfo? p, bool isNext, Downloads dl, CvFormat f,
      {required bool hideSpoilers}) {
    final resumable = p != null && p.resumable;
    return EpisodeView(
      number: ep.episodeNumber,
      title: hideSpoilers ? tr('Épisode {n}', {'n': ep.episodeNumber}) : ep.label,
      thumbUrl: !hideSpoilers && ep.stillPath.isNotEmpty
          ? _api.imageUrl(ep.stillPath, size: f.isPhone ? 'w300' : 'w780') : '',
      meta: [
        if (ep.runtime > 0) cvDuration(ep.runtime * 60),
        if (ep.airDate.length >= 10) _fmtAir(ep.airDate) else if (ep.airDate.length >= 4) ep.airDate.substring(0, 4),
      ].join(' · '),
      durationLabel: ep.runtime > 0 ? cvDuration(ep.runtime * 60) : '',
      overview: hideSpoilers ? '' : ep.overview,
      progress: resumable ? p.fraction : 0,
      remainingSecs: resumable ? p.remaining : 0,
      watched: ep.watched || (p?.finished ?? false),
      isNext: isNext,
      available: ep.filePath.isNotEmpty,
      downloaded: ep.filePath.isNotEmpty && dl.videoPathFor(ep.filePath) != null,
    );
  }

  FocusNode _nodeFor(String path) => _epNodes.putIfAbsent(path, () => FocusNode(debugLabel: 'épisode'));

  /// Barre de saisons + « Marquer la saison vue ».
  Widget _seasonBar(SeriesDetail d, List<Episode> eps, List<InProgress> inProgress, CvFormat f) {
    final counts = <int, (int, int)>{};
    final inProg = <int>{};
    for (final sn in d.seasons) {
      final list = d.episodesOf(sn).where((e) => e.filePath.isNotEmpty).toList();
      counts[sn] = (list.where((e) => e.watched).length, list.length);
      if (list.any((e) => _progressFor(e, inProgress)?.resumable ?? false)) inProg.add(sn);
    }
    final playable = eps.where((e) => e.filePath.isNotEmpty).toList();
    final allSeen = playable.isNotEmpty && playable.every((e) => e.watched);
    final label = allSeen ? tr('Saison vue') : tr('Marquer la saison vue');
    void toggle() => _markMany(playable, !allSeen, allSeen ? tr('Saison marquée non vue') : tr('Saison marquée vue'));
    final Widget mark = playable.isEmpty
        ? const SizedBox.shrink()
        : f.isPhone
            ? CvIconButton(
                icon: Icons.done_all_rounded,
                toggledIcon: Icons.check_circle_rounded,
                toggledColor: CvColors.watched,
                toggled: allSeen,
                tooltip: allSeen ? tr('Marquer la saison non vue') : tr('Marquer la saison vue'),
                size: CvButtonSize.sm,
                onPressed: toggle,
              )
            : CvButton.ghost(
                label: label,
                icon: allSeen ? Icons.check_circle_rounded : Icons.done_all_rounded,
                size: CvButtonSize.sm,
                onPressed: toggle,
              );
    final g = detailGutter(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: g - CvSpace.s1),
      child: Row(children: [
        Expanded(
          child: SeasonChips(
            seasons: d.seasons,
            selected: _season,
            counts: counts,
            inProgress: inProg,
            onChanged: (s) => setState(() => _season = s),
          ),
        ),
        const SizedBox(width: CvSpace.s2),
        mark,
      ]),
    );
  }

  List<Widget> _episodeSlivers(SeriesDetail d, _Plan plan, List<InProgress> inProgress, CvFormat f) {
    final eps = d.episodesOf(_season);
    final dl = context.read<Downloads>();
    final nextPath = (!plan.resuming && plan.target != null) ? plan.target!.filePath : null;
    final boundary = plan.allSeen && !plan.resuming
        ? _playableSorted(d).lastWhere((e) => e.seasonNumber > 0)
        : plan.target;
    final spoilers = EpisodeSpoilers(boundary, revealed: _showSpoilers);
    bool hideSpoilers(Episode ep, ProgressInfo? p) => spoilers.hides(
        ep.seasonNumber, ep.episodeNumber, watched: ep.watched || (p?.finished ?? false));
    final chipsH = CvSizes.chipHeight(f) + 2 * (CvFocusStyle.ringGap + CvFocusStyle.ringWidth) + CvSpace.s4;
    final out = <Widget>[
      SliverSeasonBar(
        pinned: !f.isTv,
        height: chipsH,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: CvSpace.s2),
          child: _seasonBar(d, eps, inProgress, f),
        ),
      ),
      DetailBlock(
        top: CvSpace.s2,
        child: Align(
          alignment: Alignment.centerLeft,
          child: CvButton.ghost(
            label: spoilers.toggleLabel,
            icon: _showSpoilers ? Icons.visibility_off_outlined : Icons.visibility_outlined,
            size: CvButtonSize.sm,
            onPressed: () => setState(() => _showSpoilers = !_showSpoilers),
          ),
        ),
      ),
    ];
    if (eps.isEmpty) {
      final tid = _detail?.tmdbId ?? widget.series.tmdbId;
      final requested = _api.household.value.status(tid, 'tv', season: _season) != null;
      final mine = requested && _ownRequestScopes.contains('$_season-0');
      out.add(SliverToBoxAdapter(
        child: CvEmpty(
          icon: Icons.video_library_outlined,
          title: tr('Aucun épisode sur le serveur'),
          message: requested
              ? tr('Saison déjà demandée dans le foyer.')
              : tr("Cette saison n'est pas encore dans la bibliothèque."),
          actionLabel: mine ? tr('Retirer ma demande') : (requested ? null : tr('Demander la saison')),
          actionIcon: mine ? Icons.remove_circle_outline_rounded : Icons.add_circle_outline_rounded,
          onAction: mine ? () => _withdrawEpisode(_season, 0) : (requested ? null : () => _requestEpisode(_season, 0)),
        ),
      ));
      return out;
    }
    if (f.isTv) {
      // TV : rangée horizontale de cartes 16:9, ouverte sur l'épisode visé.
      final w = CvSizes.landscapeWidth(MediaQuery.sizeOf(context).width, isTv: true, navWidth: 0);
      final gap = CvSpace.cardGap(f);
      final idx = eps.indexWhere((e) => e.filePath == (_focusPath ?? plan.target?.filePath));
      final ctrl = _tvRows.putIfAbsent(
          _season, () => ScrollController(initialScrollOffset: idx <= 0 ? 0 : idx * (w + gap)));
      final padY = CvSpace.trackPadY(f);
      out.add(SliverToBoxAdapter(
        child: SizedBox(
          key: _tvRowKey, // repère de _revealEpisode
          height: EpisodeCard.heightFor(context, w) + 2 * padY,
          child: FocusTraversalGroup(
            child: ListView.separated(
              controller: ctrl,
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              padding: EdgeInsets.symmetric(horizontal: detailGutter(context), vertical: padY),
              itemCount: eps.length,
              separatorBuilder: (_, __) => SizedBox(width: gap),
              itemBuilder: (c, i) {
                final ep = eps[i];
                final p = _progressFor(ep, inProgress);
                final hidden = hideSpoilers(ep, p);
                return RepaintBoundary(
                  child: EpisodeCard(
                    ep: _view(ep, p, ep.filePath == nextPath, dl, f, hideSpoilers: hidden),
                    width: w,
                    focusNode: ep.filePath.isEmpty ? null : _nodeFor(ep.filePath),
                    onPlay: () => _play(ep, at: (p != null && p.resumable) ? p.position : 0, fresh: true),
                    onMenu: () => _episodeMenu(ep, hideSpoilers: hidden),
                  ),
                );
              },
            ),
          ),
        ),
      ));
    } else {
      // Au-delà de 12 épisodes : les suivants sur demande (jamais de défilement interne),
      // l'épisode à reprendre toujours inclus.
      final shown = _shownCount(eps, _focusPath ?? plan.target?.filePath);
      out.add(SliverFixedExtentList(
        key: _epListKey, // repère de _revealEpisode (début de la liste dans la page)
        itemExtent: EpisodeTile.extentFor(context),
        delegate: SliverChildBuilderDelegate(
          (c, i) {
            final ep = eps[i];
            // Progression PROPRE à chaque épisode (plus une seule par série).
            final p = _progressFor(ep, inProgress);
            final hidden = hideSpoilers(ep, p);
            return RepaintBoundary(
              child: EpisodeTile(
                ep: _view(ep, p, ep.filePath == nextPath, dl, f, hideSpoilers: hidden),
                focusNode: ep.filePath.isEmpty ? null : _nodeFor(ep.filePath),
                onPlay: () => _play(ep, at: (p != null && p.resumable) ? p.position : 0, fresh: true),
                onOpen: () => _showEpisodeSheet(ep, p, hideSpoilers: hidden),
                onMenu: () => _episodeMenu(ep, hideSpoilers: hidden),
              ),
            );
          },
          childCount: shown,
        ),
      ));
      if (shown < eps.length) {
        final rest = eps.length - shown;
        out.add(DetailBlock(
          top: CvSpace.s3,
          child: Align(
            alignment: Alignment.centerLeft,
            child: CvButton.ghost(
              label: rest == 1 ? tr("Afficher l'épisode suivant") : tr('Afficher les {n} suivants', {'n': rest}),
              icon: Icons.expand_more_rounded,
              onPressed: () {
                final next = eps[shown].filePath;
                setState(() => _epShown[_season] = eps.length);
                // Le bouton disparaît : le focus (D-pad, clavier) passe au 1er épisode révélé.
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  final n = _epNodes[next];
                  if (mounted && next.isNotEmpty && n != null && n.context != null) n.requestFocus();
                });
              },
            ),
          ),
        ));
      }
    }
    out.addAll(_missingSlivers(f, spoilers));
    return out;
  }

  /// Nombre d'épisodes affichés dans la liste (téléphone, tablette) : tout jusqu'à 14,
  /// sinon 12 — étendu pour inclure l'épisode [keep] (reprise / retour du lecteur).
  int _shownCount(List<Episode> eps, String? keep) {
    final set = _epShown[_season];
    if (set != null) return set.clamp(0, eps.length);
    if (eps.length <= _epPage + 2) return eps.length;
    final i = keep == null ? -1 : eps.indexWhere((e) => e.filePath == keep);
    final n = i + 4 > _epPage ? i + 4 : _epPage;
    return n >= eps.length - 2 ? eps.length : n;
  }

  // ── Épisodes manquants (TMDB vs NAS) ────────────────────────────────────────
  List<Widget> _missingSlivers(CvFormat f, EpisodeSpoilers spoilers) {
    final miss = _missingForSeason(_season);
    if (miss.isEmpty) return const [];
    return [
      DetailBlock(
        child: DetailSectionTitle(tr('Pas encore sur le serveur'), count: miss.length),
      ),
      SliverList.builder(itemCount: miss.length,
          itemBuilder: (c, i) => _missingTile(miss[i], f, spoilers)),
    ];
  }

  Widget _missingTile(Map<String, dynamic> m, CvFormat f, EpisodeSpoilers spoilers) {
    final sn = (m['season'] as num?)?.toInt() ?? 0;
    final en = (m['episode'] as num?)?.toInt() ?? 0;
    final hidden = spoilers.hides(sn, en);
    final title = hidden ? '' : '${m['title'] ?? ''}';
    final air = '${m['air_date'] ?? ''}';
    final released = m['released'] == true;
    final req = m['requested'] as Map?;
    final still = hidden ? '' : '${m['still'] ?? ''}';
    final busy = _reqBusy.contains('$sn-$en');
    final g = detailGutter(context);

    Widget trailing;
    final mineActive = req != null && _ownRequestScopes.contains('$sn-$en');
    if (req != null) {
      final status = '${req['status'] ?? 'pending'}';
      final badge = status == 'added'
          ? CvBadge(kind: CvBadgeKind.watched, label: tr('Ajouté'))
          : CvBadge(kind: CvBadgeKind.progress, label: tr('Déjà demandé'));
      // Ma demande encore active : « Retirer ma demande » (confirmation), focalisable.
      trailing = !mineActive
          ? badge
          : Row(mainAxisSize: MainAxisSize.min, children: [
              badge,
              CvIconButton(
                icon: Icons.remove_circle_outline_rounded,
                tooltip: tr('Retirer ma demande'),
                round: false,
                size: CvButtonSize.sm,
                onPressed: () => _withdrawEpisode(sn, en, title: title),
              ),
            ]);
    } else if (!released) {
      trailing = CvBadge(kind: CvBadgeKind.tech, label: tr('Prévu'));
    } else {
      trailing = CvButton.accent(
        label: tr('Demander'),
        icon: Icons.add_rounded,
        size: CvButtonSize.sm,
        loading: busy,
        onPressed: () => _requestEpisode(sn, en, title: title),
      );
    }
    final thumbW = f.isTv ? 160.0 : 96.0;
    return GestureDetector(
      onLongPress: req == null || mineActive ? () => _missingMenu(sn, en, title, released, mine: mineActive) : null,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: g, vertical: CvSpace.s2),
        child: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(CvRadius.card(f)),
            child: SizedBox(
              width: thumbW,
              height: thumbW * 9 / 16,
              child: Stack(fit: StackFit.expand, children: [
                const ColoredBox(color: CvColors.surface2),
                if (still.isNotEmpty)
                  ColorFiltered(
                    colorFilter: const ColorFilter.matrix(<double>[
                      0.2126, 0.7152, 0.0722, 0, 0, //
                      0.2126, 0.7152, 0.0722, 0, 0, //
                      0.2126, 0.7152, 0.0722, 0, 0, //
                      0, 0, 0, 1, 0,
                    ]),
                    child: CachedNetworkImage(
                        imageUrl: _api.imageUrl(still, size: 'w300'),
                        fit: BoxFit.cover,
                        memCacheWidth: decodeCap(context, thumbW),
                        errorWidget: (c, u, e) => const SizedBox()),
                  ),
                if (!released)
                  const Center(child: Icon(Icons.lock_clock_rounded, color: CvColors.text2, size: CvSizes.iconMd)),
              ]),
            ),
          ),
          const SizedBox(width: CvSpace.s3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('$en. ${title.isNotEmpty ? title : tr('Épisode {n}', {'n': en})}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text2)),
              Text(released ? tr('Pas dans la bibliothèque') : (air.isNotEmpty ? tr('Sortie {date}', {'date': _fmtAir(air)}) : tr('Sortie à venir')),
                  style: CvType.caption(f).copyWith(color: CvColors.text3)),
            ]),
          ),
          const SizedBox(width: CvSpace.s2),
          trailing,
        ]),
      ),
    );
  }

  // ── Rangées ─────────────────────────────────────────────────────────────────

  List<Widget> _rails() => [..._castRails(), ..._similarRails()];

  List<Widget> _castRails() => [
        if (_cast.isNotEmpty)
          SliverToBoxAdapter(child: _castRail(tr('Distribution'), _cast, 'series-cast-${widget.series.showKey}')),
      ];

  List<Widget> _similarRails() {
    final railW = CvSizes.posterWidth(MediaQuery.sizeOf(context).width, isTv: CvTokens.of(context).isTv);
    return [
      if (_similar.isNotEmpty)
        SliverToBoxAdapter(
          child: DetailRail(
            title: tr('Séries similaires'),
            storageKey: 'series-similar-${widget.series.showKey}',
            itemCount: _similar.length,
            itemHeight: DetailPosterTile.heightFor(context, railW),
            itemBuilder: (c, i) => _miniPoster(_similarSorted[i], railW),
          ),
        ),
    ];
  }

  List<Map<String, dynamic>> get _similarSorted {
    final l = _similar.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    l.sort((a, b) => (b['in_library'] == true ? 1 : 0) - (a['in_library'] == true ? 1 : 0));
    return l;
  }

  // Rangée de cercles d'acteurs, cliquables → fiche acteur.
  Widget _castRail(String title, List<dynamic> cast, String key) => DetailRail(
        title: title,
        storageKey: key,
        itemCount: cast.length > 20 ? 20 : cast.length,
        itemHeight: CastCircle.height(context),
        itemBuilder: (c, i) {
          final m = Map<String, dynamic>.from(cast[i] as Map);
          final pp = '${m['profile_path'] ?? ''}';
          final name = '${m['name'] ?? ''}';
          return CastCircle(
            name: name,
            role: '${m['character'] ?? ''}',
            imageUrl: pp.isNotEmpty ? _api.imageUrl(pp, size: 'w185') : '',
            onTap: name.isEmpty
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => ActorScreen(name: name, actorId: int.tryParse('${m['id'] ?? ''}'), profilePath: pp))),
          );
        },
      );

  // Affiche « Séries similaires » : en biblio → sa fiche, sinon la fiche TMDB (Demander).
  Widget _miniPoster(Map<String, dynamic> m, double width) {
    final pp = '${m['poster_path'] ?? ''}';
    final inLib = m['in_library'] == true;
    final tid = int.tryParse('${m['tmdb_id'] ?? m['id'] ?? ''}') ?? 0;
    final showKey = '${m['show_key'] ?? ''}';
    Series? local;
    if (inLib) {
      for (final x in _app.series) {
        if ((tid > 0 && x.tmdbId == tid) || (showKey.isNotEmpty && x.showKey == showKey)) { local = x; break; }
      }
    }
    return DetailPosterTile(
      requestTmdbId: tid,
      requestMediaType: 'tv',
      title: '${m['name'] ?? ''}',
      subtitle: '${m['year'] ?? ''}',
      imageUrl: pp.isNotEmpty ? _api.imageUrl(pp, size: 'w342') : '',
      width: width,
      inLibrary: inLib,
      watched: local?.watched ?? false,
      onTap: () {
        if (inLib) {
          final sr = local ?? Series.fromJson(Map<String, dynamic>.from(m));
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: sr)));
        } else if (tid > 0) {
          Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => TmdbDetailScreen(tmdbId: tid, mediaType: 'tv')));
        }
      },
    );
  }

  List<DetailFact> _facts(SeriesDetail d) {
    final (owned, total) = _seasonCounts(d);
    return [
      if (d.creators.isNotEmpty)
        DetailFact(tr('Création'), d.creators.first,
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => CreatorScreen(name: d.creators.first)))),
      DetailFact(tr('Genres'), d.genres.join(', ')),
      if (owned > 0)
        DetailFact(tr('Saisons'), total > 0 ? tr('{owned} sur le serveur, {total} au total', {'owned': owned, 'total': total}) : tr('{owned} sur le serveur', {'owned': owned})),
      DetailFact(tr('Épisodes'), '${d.episodes.where((e) => e.filePath.isNotEmpty).length}'),
      if (_size.isNotEmpty) DetailFact(tr('Fichiers'), _size),
      if (_isAdmin && _disks.isNotEmpty) DetailFact(tr('Emplacement'), _disks),
    ];
  }

  Widget _universe(SeriesDetail d) {
    final id = d.tmdbId > 0 ? d.tmdbId : widget.series.tmdbId;
    if (id <= 0) return const SizedBox.shrink();
    return UniverseMembership(tmdbId: id, type: 'tv', padding: EdgeInsets.zero);
  }

  // ── Fiche épisode (feuille) ─────────────────────────────────────────────────

  void _showEpisodeSheet(Episode ep, ProgressInfo? p, {required bool hideSpoilers}) {
    // Reprise seulement si entamé ET non terminé (C4) ; terminé ⇒ « Revoir » depuis 0.
    final at = (p != null && p.resumable) ? p.position : 0;
    final meta = <String>[
      _code(ep.seasonNumber, ep.episodeNumber),
      if (ep.runtime > 0) cvDuration(ep.runtime * 60),
      if (ep.airDate.length >= 10) _fmtAir(ep.airDate),
    ].join(' · ');
    final rewatch = at <= 0 && ((p?.finished ?? false) || ep.watched);
    final label = at > 0
        ? (p!.duration > 0 ? tr('Reprendre · reste {d}', {'d': cvDuration(p.remaining)}) : tr('Reprendre'))
        : (rewatch ? tr('Revoir') : tr('Lecture'));
    CvSheet.show<void>(
      context,
      title: hideSpoilers ? tr('Épisode {n}', {'n': ep.episodeNumber}) : ep.label,
      builder: (ctx) {
        final f = CvTokens.of(ctx).format;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          ClipRRect(
            borderRadius: CvRadius.brMd,
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: !hideSpoilers && ep.stillPath.isNotEmpty
                  ? CachedNetworkImage(
                      imageUrl: _api.imageUrl(ep.stillPath, size: 'w780'),
                      fit: BoxFit.cover,
                      memCacheWidth: decodeCap(ctx, 420),
                      errorWidget: (c, u, e) => const ColoredBox(color: CvColors.surface2),
                    )
                  : const ColoredBox(
                      color: CvColors.surface2,
                      child: Center(child: Icon(Icons.live_tv_rounded, color: CvColors.text3, size: CvSizes.iconXl))),
            ),
          ),
          const SizedBox(height: CvSpace.s3),
          Row(children: [
            Flexible(child: Text(meta, style: CvType.bodySm(f).copyWith(color: CvColors.text2))),
            if (!hideSpoilers && ep.voteAverage > 0) ...[
              const SizedBox(width: CvSpace.s2),
              const Icon(Icons.star_rounded, size: CvSizes.iconSm, color: CvColors.gold),
              Text(' ${cvRating(ep.voteAverage)}', style: CvType.bodySm(f)),
            ],
            if (ep.watched) ...[
              const SizedBox(width: CvSpace.s2),
              CvBadge(kind: CvBadgeKind.watched, label: tr('Vu')),
            ],
          ]),
          if (at > 0 && p != null) ...[
            const SizedBox(height: CvSpace.s3),
            CvProgressBar(value: p.fraction),
          ],
          const SizedBox(height: CvSpace.s4),
          CvButton.play(
            label: label,
            icon: rewatch ? Icons.replay_rounded : Icons.play_arrow_rounded,
            size: CvButtonSize.lg,
            expand: true,
            autofocus: true,
            onPressed: ep.filePath.isEmpty
                ? null
                : () {
                    Navigator.pop(ctx);
                    _play(ep, at: at, fresh: true);
                  },
            disabledReason: ep.filePath.isEmpty ? tr('Fichier indisponible') : null,
          ),
          const SizedBox(height: CvSpace.s2),
          // Actions aussi atteignables au D-pad (FICHE-07) : pas seulement « Lire ».
          Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
            CvButton.secondary(
              label: ep.watched ? tr('Marquer non vu') : tr('Marquer vu'),
              icon: ep.watched ? Icons.remove_done_rounded : Icons.check_circle_outline_rounded,
              onPressed: () {
                Navigator.pop(ctx);
                _toggleEpisodeWatched(ep);
              },
            ),
            CvButton.secondary(
              label: tr('Télécharger'),
              icon: Icons.download_rounded,
              onPressed: ep.filePath.isEmpty
                  ? null
                  : () {
                      Navigator.pop(ctx);
                      _downloadEpisodes([ep], tr('Épisode {n}', {'n': _code(ep.seasonNumber, ep.episodeNumber)}));
                    },
            ),
          ]),
          if (!hideSpoilers && ep.overview.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s4),
            Text(ep.overview, style: CvType.body(f).copyWith(color: CvColors.text2)),
          ],
          // Invités de l'épisode (guest stars) — chargés à la demande.
          if (!hideSpoilers) FutureBuilder<List<dynamic>>(
            future: _api.episodeCast(
                _detail?.tmdbId ?? widget.series.tmdbId, ep.seasonNumber, ep.episodeNumber),
            builder: (fc, snap) {
              final cast = snap.data ?? const [];
              if (cast.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: CvSpace.s2),
                child: _GuestRail(api: _api, cast: cast),
              );
            },
          ),
        ]);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // Tranche utile d'AppState seulement (pas de reconstruction de toute la liste
    // d'épisodes à chaque notification sans rapport).
    final inProgress = context.select<AppState, List<InProgress>>((a) => a.inProgress);
    final f = CvTokens.of(context).format;
    final d = _detail;
    final s = widget.series;
    final backdrop = (d?.backdropPath.isNotEmpty ?? false) ? d!.backdropPath : s.backdropPath;
    final poster = (d?.posterPath.isNotEmpty ?? false) ? d!.posterPath : s.posterPath;
    final name = d?.name.isNotEmpty == true ? d!.name : s.name;
    final plan = d == null ? null : _plan(d, inProgress);
    final tmdbId = (d != null && d.tmdbId > 0) ? d.tmdbId : s.tmdbId;
    final overview = (d?.overview.isNotEmpty ?? false) ? d!.overview : s.overview;
    final g = detailGutter(context);
    final nSeasons = d?.seasons.where((x) => x != 0).length ?? s.numberOfSeasons;
    final nEps = d?.episodes.where((e) => e.filePath.isNotEmpty && e.seasonNumber > 0).length ?? 0;
    // Téléphone, ou tablette trop basse (paysage) : état, CTA et actions sous le héros.
    final stacked = detailStacked(context);

    final meta = DetailMetaLine(
      parts: [
        if (s.year > 0) '${s.year}',
        if (nEps > 0) trn(nEps, '{n} épisode', '{n} épisodes'),
        if (nEps == 0 && nSeasons > 0) trn(nSeasons, '{n} saison', '{n} saisons'),
      ],
      rating: s.voteAverage,
      trailing: [_seasonsChip(d)],
    );

    final logoUrl = _logo.isNotEmpty ? _api.imageUrl(_logo, size: 'w500') : '';
    final hero = DetailTitleBlock(
      title: name,
      kicker: tr('Série'),
      logoUrl: logoUrl,
      meta: meta,
      below: [
        if (!stacked && plan != null) ...[
          const SizedBox(height: CvSpace.s3),
          _stateLine(plan, inProgress, tmdbId),
          // (TV : le synopsis est posé SOUS la bannière, à droite — heroAside.)
          const SizedBox(height: CvSpace.s5),
          FocusTraversalGroup(child: _cta(plan, inProgress, f)),
          const SizedBox(height: CvSpace.s5),
          _actions(plan),
        ],
      ],
    );

    final List<Widget> body = [];
    if (_error != null) {
      body.add(SliverToBoxAdapter(
        child: CvError(
          title: tr('Impossible de charger cette série'),
          message: _error!,
          onRetry: _retry,
        ),
      ));
    } else if (d == null || plan == null) {
      body.add(const SliverToBoxAdapter(child: DetailBodySkeleton()));
    } else {
      if (stacked) {
        body.add(DetailBlock(
          top: CvSpace.s2,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _stateLine(plan, inProgress, tmdbId),
            const SizedBox(height: CvSpace.s4),
            _cta(plan, inProgress, f),
          ]),
        ));
        // Comme on s'y attend : Lecture, puis le résumé et les crédits, puis les actions.
        body.add(DetailBlock(top: CvSpace.s4, child: SynopsisBlock(text: overview, title: name, lines: 3)));
        body.add(DetailBlock(top: CvSpace.s2, child: DetailCredits(
          creator: d.creators.isNotEmpty ? d.creators.first : '',
          starring: [for (final c in _cast.whereType<Map>()) '${c['name'] ?? ''}'],
        )));
        body.add(DetailBlock(top: CvSpace.s4, child: _actions(plan)));
      } else if (f.isTablet) {
        // Tablette : synopsis court seulement ; les faits (6 à 8 lignes) passaient AVANT
        // les épisodes et les repoussaient sous la ligne de flottaison (§6.11 : « les
        // épisodes viennent juste sous les actions, avant le synopsis long »).
        body.add(SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(g, CvSpace.s6, g, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: SynopsisBlock(text: overview, title: name, lines: 3),
              ),
            ),
          ),
        ));
      }
      // Les ÉPISODES juste sous les actions (FICHE-10), avant distribution et similaires.
      body.add(DetailBlock(top: f.isPhone ? CvSpace.s6 : CvSpace.s8, child: DetailSectionTitle(tr('Épisodes'))));
      body.addAll(_episodeSlivers(d, plan, inProgress, f));
      if (!stacked && f.isTablet) {
        body.add(SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(g, CvSpace.s8, g, 0),
            // Empilés et alignés à gauche : l'univers est souvent vide, une colonne à
            // droite laissait 60 % de la largeur blanche.
            child: Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  _universe(d),
                  const SizedBox(height: CvSpace.s5),
                  FactsList(facts: _facts(d)),
                ]),
              ),
            ),
          ),
        ));
      }
      if (stacked) {
        body.add(DetailBlock(child: _universe(d)));
        body.add(DetailBlock(top: CvSpace.s5, child: FactsList(facts: _facts(d))));
      } else if (f.isTv) {
        body.add(DetailBlock(child: _universe(d)));
      }
      body.addAll(_rails());
      if (f.isTv) {
        body.add(DetailBlock(child: DetailSectionTitle(tr('Détails'))));
        body.add(DetailBlock(top: CvSpace.s3, child: FactsList(facts: _facts(d))));
      }
    }

    return DetailScaffold(
      cinematic: true,
      posterUrl: _api.imageUrl(s.posterPath, size: 'w780'),
      title: name,
      imageUrl: detailHeroImage(context, _api, backdrop, poster),
      ambient: _ambient,
      backgroundBuilder: f.isTv ? (visible) => CvTvDetailPreview(api: _api,
        tmdbId: s.tmdbId, kind: 'tv', title: name, visible: visible,
        onPlayingChanged: (playing) { _previewPlaying = playing; if (mounted) _updateAmbient(); }) : null,
      closeIcon: widget.onClose != null,
      onBack: widget.onClose,
      onInfo: _showInfo,
      controller: _scroll,
      heroContent: hero,
      // TV : synopsis sous la bannière (à droite de la colonne titre / CTA / actions).
      heroAside: f.isTv ? SynopsisBlock(text: overview, title: name, lines: 3) : null,
      slivers: body,
      // TV (§6.10) : ↓ réduit le héros à 35 % et fait apparaître les onglets.
      tvTabs: (f.isTv && _error == null && d != null && plan != null)
          ? [
              DetailTab(tr('Épisodes'), _episodeSlivers(d, plan, inProgress, f)),
              DetailTab(tr('Similaires'), _similarRails()),
              DetailTab(tr('Détails'), [
                DetailBlock(top: CvSpace.s4, child: SynopsisBlock(text: overview, title: name, lines: 3)),
                DetailBlock(top: CvSpace.s5, child: _universe(d)),
                ..._castRails(),
                DetailBlock(child: FactsList(facts: _facts(d))),
              ]),
            ]
          : null,
      tvCompactHero: f.isTv
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              if (logoUrl.isNotEmpty)
                DetailTitleLogo(url: logoUrl, title: name, maxHeight: 64, maxLines: 1)
              else
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
              const SizedBox(height: CvSpace.s2),
              DetailMetaLine(parts: meta.parts, rating: meta.rating),
            ])
          : null,
    );
  }
}

/// Rangée d'invités dans la feuille d'un épisode (cercles compacts, largeur de feuille).
class _GuestRail extends StatelessWidget {
  const _GuestRail({required this.api, required this.cast});
  final Api api;
  final List<dynamic> cast;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final padY = CvSpace.trackPadY(f);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: CvSpace.s3),
      DetailSectionTitle(tr('Invités')),
      SizedBox(
        height: CastCircle.height(context) + 2 * padY,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: EdgeInsets.symmetric(vertical: padY),
          itemCount: cast.length > 20 ? 20 : cast.length,
          separatorBuilder: (_, __) => SizedBox(width: CvSpace.cardGap(f)),
          itemBuilder: (c, i) {
            final m = Map<String, dynamic>.from(cast[i] as Map);
            final pp = '${m['profile_path'] ?? ''}';
            final name = '${m['name'] ?? ''}';
            return CastCircle(
              name: name,
              role: '${m['character'] ?? ''}',
              imageUrl: pp.isNotEmpty ? api.imageUrl(pp, size: 'w185') : '',
              onTap: name.isEmpty
                  ? null
                  : () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => ActorScreen(name: name, actorId: int.tryParse('${m['id'] ?? ''}'), profilePath: pp))),
            );
          },
        ),
      ),
    ]);
  }
}
