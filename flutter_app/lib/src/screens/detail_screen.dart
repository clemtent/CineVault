import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:palette_generator/palette_generator.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../main.dart' show routeObserver;
import '../api.dart';
import '../time_estimate.dart';
import '../app_state.dart';
import '../design/cv_detail.dart';
import '../design/cv_tv_detail_preview.dart';
import '../downloads.dart';
import '../i18n.dart';
import '../models.dart';
import '../radio.dart' show appAudioBusy;
import '../soundtrack.dart';
import '../trailer.dart';
import '../viewing_orders.dart';
import 'actor_screen.dart';
import 'media_menu.dart';
import 'player_screen.dart';
import 'tmdb_detail_screen.dart';
import 'director_screen.dart';
import 'viewing_order_sheet.dart';
import 'video_lists_screen.dart';

/// Fiche FILM (DESIGN_SYSTEM §6.10, D9) : héros plein cadre lié au défilement, UNE
/// ligne de méta, ligne d'état personnelle, CTA blanc Lecture / Reprendre / Revoir
/// (focus initial sur TV), actions rondes (Ma liste · Vu · Bande-annonce · Télécharger
/// · ⋯), synopsis + feuille, « Fait partie de », faits sans carte, distribution,
/// saga, similaires. Téléphone : une colonne ; tablette : héros à 2 colonnes puis
/// grille 3/2 ; TV : colonne gauche de 42 % sur le backdrop plein cadre.
class MovieDetailScreen extends StatefulWidget {
  final Movie movie;
  final VoidCallback? onClose; // si fourni (split-view) → ferme le panneau au lieu de pop
  const MovieDetailScreen({super.key, required this.movie, this.onClose});

  @override
  State<MovieDetailScreen> createState() => _MovieDetailScreenState();
}

class _MovieDetailScreenState extends State<MovieDetailScreen> with RouteAware, WidgetsBindingObserver {
  late final Api _api;
  late final AppState _app;
  // Progression de CE compte (position + durée + terminé, règle C4). « Reprendre »
  // seulement si entamé ET non terminé ; terminé ⇒ « Revoir » depuis 0.
  ProgressInfo _progress = const ProgressInfo();
  int _progressSeq = 0;      // jeton anti-course : seule la DERNIÈRE lecture gagne
  String _appSig = '';       // empreinte (vu + entrée « Reprendre ») → resynchro après le menu ⋯
  int get _resumeAt => _progress.resumable ? _progress.position : 0;
  List _cast = [];
  List _similar = [];
  List _collectionMovies = [];
  Map? _collection;
  String _composer = '';
  String _director = ''; // réalisateur (cliquable → page réalisateur + style similaire)
  String _overview = ''; // synopsis complet (l'endpoint détail, pas la liste tronquée)
  String _logo = '';     // logo-titre TMDB (`logo_path`, fr > en), '' = titre texte
  bool _detailLoaded = false;   // réponse /api/movies/detail reçue (sinon squelettes)
  bool _detailFailed = false;   // échec réseau → ligne « Réessayer » (jamais « vide »)
  // Emplacement (chargé en async) : disque, dossier, poids, nombre de copies.
  String _disk = '', _folder = '', _size = '';
  int _copies = 1;
  List<Map<String, dynamic>> _versions = const []; // copies multiples (Plex-like)
  String _playPath = '';  // version choisie (sinon movie.filePath)
  // Sonde C2 : fichier illisible (disque absent) → CTA désactivé + bandeau.
  String? _unavailable;
  // Bande-annonce : null = pas encore cherchée ; '' = aucune (bouton masqué).
  String? _trailer;
  bool _isAdmin = false;
  Color? _ambient; // couleur dominante de l'affiche (teinte d'ambiance ≤ 12 %)
  AudioPlayer? _bo; // auto-play de la BO (extrait 30 s, en fond)
  bool _covered = false;    // une autre fiche/écran est par-dessus
  bool _foreground = true;  // l'app est au premier plan
  Timer? _fadeTimer;
  double _boVol = 0;
  bool _previewPlaying = false;

  Movie get movie => widget.movie;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _app = context.read<AppState>();
    _api = _app.api!;
    _api.requests();
    _logo = movie.logoPath;
    _isAdmin = CvAdmin.quick(_app);
    _appSig = _computeAppSig();
    _app.addListener(_onAppChanged);
    _load();
    // Palette et BO APRÈS la transition d'ouverture (FICHE-17/19) : rien ne tourne sur
    // l'isolate UI pendant l'animation, et la BO ne part qu'après 1,5 s sur la fiche.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(const Duration(milliseconds: 350), () {
        if (mounted) _extractAmbient();
      });
    });
    _startAmbient();
    CvAdmin.check(_app).then((v) {
      if (mounted && v != _isAdmin) setState(() => _isAdmin = v);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final r = ModalRoute.of(context);
    if (r is PageRoute) routeObserver.subscribe(this, r);
  }

  // La BO ne joue QUE si la fiche est visible (pas couverte) ET l'app au 1er plan — et
  // jamais par-dessus une musique ou une radio en cours (elle leur volerait le son).
  void _updateAmbient() {
    final play = !_covered && _foreground && !_previewPlaying && !appAudioBusy();
    try { play ? _bo?.resume() : _bo?.pause(); } catch (_) {}
  }
  @override
  void didPushNext() { _covered = true; _updateAmbient(); }   // acteur / film similaire par-dessus
  @override
  void didPopNext() { _covered = false; _updateAmbient(); }   // retour sur la fiche
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    _foreground = s == AppLifecycleState.resumed;
    _updateAmbient();                                          // app en fond → coupe la musique
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    routeObserver.unsubscribe(this);
    _app.removeListener(_onAppChanged);
    _fadeTimer?.cancel();
    _bo?.stop();
    _bo?.dispose();
    super.dispose();
  }

  // Joue l'extrait 30 s de la BO en fond (faible volume, fondu). Stoppé quand on
  // sort / lance la bande-annonce ou le film. Activée sur tous les formats ;
  // ne démarre qu'après 1,5 s passées sur la fiche (on feuillette sans bruit).
  Future<void> _startAmbient() async {
    final p = await SharedPreferences.getInstance();
    if (!(p.getBool('cv_bo_autoplay') ?? true)) return;
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (!mounted || _covered) return;
    final url = (await _api.themeMusic(movie.title, tmdbId: movie.tmdbId)) ?? '';
    // Musique ou radio en cours : pas de BO par-dessus (elle prendrait le focus audio et
    // les couperait en silence).
    if (url.isEmpty || !mounted || _covered || !_foreground || _previewPlaying || appAudioBusy()) return;
    try {
      final bo = AudioPlayer();
      _bo = bo;
      await bo.setReleaseMode(ReleaseMode.loop);
      await bo.setVolume(0);
      await bo.play(UrlSource(url));
      if (_covered || !_foreground || !mounted) { try { await bo.pause(); } catch (_) {} return; }
      _fadeTo(0.22, const Duration(milliseconds: 1600));
    } catch (_) {}
  }

  void _fadeTo(double target, Duration dur, {bool stopAtEnd = false}) {
    final bo = _bo;
    if (bo == null) return;
    _fadeTimer?.cancel();
    const stepMs = 80;
    final steps = (dur.inMilliseconds / stepMs).ceil().clamp(1, 1000);
    final start = _boVol;
    var i = 0;
    _fadeTimer = Timer.periodic(const Duration(milliseconds: stepMs), (t) async {
      i++;
      _boVol = (start + (target - start) * (i / steps)).clamp(0.0, 1.0);
      try { await bo.setVolume(_boVol); } catch (_) {}
      if (i >= steps) {
        t.cancel();
        if (stopAtEnd) { try { await bo.stop(); await bo.dispose(); } catch (_) {} if (_bo == bo) _bo = null; }
      }
    });
  }

  void _stopAmbient() {
    if (_bo != null) _fadeTo(0, const Duration(milliseconds: 450), stopAtEnd: true);
  }

  // Couleur dominante de l'affiche → teinte d'ambiance du héros (≤ 12 %).
  Future<void> _extractAmbient() async {
    final p = movie.posterPath.isNotEmpty ? movie.posterPath : movie.backdropPath;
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

  // Empreinte de ce que le menu ⋯ (ou une autre page) peut changer : « vu » et la
  // PRÉSENCE du film dans « Reprendre » (« Recommencer depuis le début » l'en retire).
  // Volontairement SANS la position : pendant la lecture, la rangée est mise à jour
  // toutes les ~8 s → on ne relit pas le serveur à chaque fois (relu au retour).
  String _computeAppSig() {
    final inResume = _app.inProgress.any((x) => x.filePath == movie.filePath);
    return '${movie.watched}|$inResume|${movie.favorite}';
  }

  void _onAppChanged() {
    if (!mounted) return;
    final sig = _computeAppSig();
    if (sig == _appSig) return;
    _appSig = sig;
    // « Marquer vu », « Recommencer depuis le début »… → CTA et état resynchronisés.
    setState(() {});
    _loadProgress();
  }

  /// Relit la progression (position + durée + terminé) de ce compte.
  Future<void> _loadProgress() async {
    final path = _playPath.isEmpty ? movie.filePath : _playPath;
    if (path.isEmpty) return;
    final seq = ++_progressSeq;
    final p = await fetchWatchProgress(_api, path);
    if (!mounted || seq != _progressSeq) return;
    if (p == null) {
      // Serveur injoignable : repli sur l'entrée « Reprendre » connue (sinon on garde l'actuel).
      for (final ip in _app.inProgress) {
        if (ip.filePath == path) {
          setState(() => _progress = ProgressInfo(position: ip.position, duration: ip.duration, finished: ip.finished));
          break;
        }
      }
      return;
    }
    setState(() => _progress = p);
  }

  Future<void> _load() async {
    if (movie.filePath.isEmpty) return;
    // Progression, détail et sonde C2 EN PARALLÈLE (avant : l'un après l'autre).
    final prog = _loadProgress();
    _checkReadable();
    _findTrailer();
    Map<String, dynamic>? d;
    try { d = await _api.movieDetail(movie.filePath); } catch (_) {}
    await prog;
    if (!mounted) return;
    setState(() {
      _detailLoaded = true;
      _detailFailed = d == null;
      _cast = (d?['cast'] as List?) ?? [];
      _similar = (d?['similar'] as List?) ?? [];
      _collectionMovies = (d?['collection_movies'] as List?) ?? [];
      _collection = d?['collection'] as Map?;
      _composer = '${d?['composer'] ?? ''}';
      _director = '${d?['director'] ?? ''}';
      _overview = '${d?['overview'] ?? ''}';
      _logo = '${d?['logo_path'] ?? ''}';
    });
    // Détail sans « similar » (ancien cache, TMDB muet) : la route dédiée prend le
    // relais (biblio d'abord, puis recommandations TMDB).
    if (_similar.isEmpty && movie.tmdbId > 0) {
      _api.similar(movie.tmdbId, 'movie').then((l) {
        if (mounted && l != null && l.isNotEmpty && _similar.isEmpty) setState(() => _similar = l);
      });
    }
    // Emplacement (disque/dossier) + poids — chargé après coup (getsize réseau).
    final loc = await _api.movieLocation(movie.filePath);
    if (mounted && (loc['disk'] ?? '').toString().isNotEmpty) {
      final vers = ((loc['versions'] as List?) ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map)).toList();
      setState(() {
        _disk = '${loc['disk'] ?? ''}';
        _folder = '${loc['folder'] ?? ''}';
        _size = cvFrenchSize('${loc['size'] ?? ''}');
        _copies = (loc['copies'] as num?)?.toInt() ?? 1;
        _versions = vers;
      });
    }
  }

  /// Sonde C2 (sans ffmpeg, mise en cache) : fichier absent / illisible → la fiche le
  /// dit tout de suite au lieu d'un lecteur qui échoue. Une copie téléchargée reste lisible.
  Future<void> _checkReadable() async {
    final path = _playPath.isEmpty ? movie.filePath : _playPath;
    final c = await _api.streamCheck(path);
    if (!mounted || !c.known || path != (_playPath.isEmpty ? movie.filePath : _playPath)) return;
    final bad = c.status == 'missing' || c.status == 'unreadable';
    setState(() => _unavailable = bad
        ? (c.status == 'missing' ? tr('Le fichier est introuvable sur le serveur') : tr('Le disque qui contient ce fichier ne répond pas'))
        : null);
  }

  Future<void> _findTrailer() async {
    if (movie.tmdbId <= 0 && movie.title.isEmpty) return;
    final k = await _api.trailerKey(movie.tmdbId, 'movie', movie.title);
    if (mounted) setState(() => _trailer = k ?? '');
  }

  /// [path] force un fichier précis (copie téléchargée, même si une autre version est
  /// choisie) ; sinon la version choisie.
  void _play({int at = 0, String? path, int? audio, String? quality}) {
    _stopAmbient();
    final fp = path ?? (_playPath.isNotEmpty ? _playPath : movie.filePath);
    // Copie TÉLÉCHARGÉE présente → lecture du fichier du téléphone (hors-ligne, et NAS
    // épargné) ; même position de reprise (le lecteur la sauve sous le chemin serveur).
    final local = audio == null && quality == null ? Downloads.instance?.videoPathFor(fp) : null;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayerScreen(
        streamUrl: local == null ? _api.streamUrl(fp, t: at) : '',
        localPath: local,
        title: movie.title,
        filePath: fp,
        startAt: at,
        durationHint: movie.runtime > 0 ? movie.runtime * 60 : 0,
        startAudio: audio,
        startQuality: quality,
        tmdbId: movie.tmdbId,
      ),
      // ⚠️ En revenant du lecteur, on RELIT la progression. Sans ça la fiche gardait
      // la valeur chargée à l'ouverture : elle affichait encore « Pas encore vu » et
      // « Lire » repartait du début, alors que la position avait bien été enregistrée.
      // On attend d'abord la DERNIÈRE sauvegarde du lecteur (envoyée sans attente
      // à sa fermeture) — sinon on relisait l'ancienne position.
    )).then((_) async {
      // Attend l'écriture de la dernière position PUIS relit « Reprendre » (accueil).
      await waitPlayerFinalSave(_app);
      if (!mounted) return;
      _loadProgress();
    });
  }

  // Un lancement « frais » à la fois (la relecture prend jusqu'à 3 s).
  bool _freshBusy = false;

  /// Lance en RELISANT la position (serveur, ou position hors-ligne plus récente du
  /// téléphone ; 0 si terminé — C4). Sert quand la fiche ne connaît pas de reprise :
  /// hors-ligne, `_progress` reste vide alors que la copie téléchargée a été entamée —
  /// « Lire » / « Hors-ligne » repartaient alors de 0.
  Future<void> _playFresh({String? path}) async {
    if (_freshBusy) return;
    _freshBusy = true;
    int at;
    try {
      final r = await _app.resumePositionFor(path ?? (_playPath.isNotEmpty ? _playPath : movie.filePath),
          fallback: _resumeAt);
      at = r > kMinResumeSecs ? r : 0;
    } catch (_) {
      at = _resumeAt;
    } finally {
      _freshBusy = false;
    }
    if (!mounted) return;
    _play(at: at, path: path);
  }

  // Bande-annonce dans le lecteur de l'app : le serveur la PRÉPARE d'abord (trailer.dart),
  // vidéo suivante si YouTube bloque la première, message clair sinon.
  Future<void> _playTrailer() async {
    _stopAmbient();
    final exists = await playTrailer(context,
        tmdbId: movie.tmdbId, type: 'movie', title: movie.title, knownKey: _trailer);
    if (!exists && mounted) setState(() => _trailer = '');   // aucune : bouton masqué
  }

  // ── Actions de la rangée ────────────────────────────────────────────────────

  Future<void> _toggleFavorite() async {
    final was = movie.favorite;
    await _app.toggleFavorite(movie);
    if (!mounted) return;
    CvToast.show(context, was ? tr('Retiré de ta liste') : tr('Ajouté à ta liste'),
        kind: CvToastKind.success,
        action: tr('Annuler'),
        onAction: () => _app.toggleFavorite(movie));
  }

  Future<void> _toggleWatched() async {
    final was = movie.watched;
    final ok = await _app.setWatched(movie, !was);
    if (!mounted) return;
    if (!ok) {
      CvToast.show(context, tr('Échec — serveur injoignable, réessaie.'), kind: CvToastKind.error);
      return;
    }
    CvToast.show(context, was ? tr('Marqué non vu') : tr('Marqué comme vu'),
        kind: CvToastKind.success,
        action: tr('Annuler'),
        onAction: () => _app.setWatched(movie, was));
  }

  /// Téléchargement : confirmation avec le poids (plusieurs Go sur le téléphone).
  Future<void> _download(Downloads dl) async {
    final ok = await CvConfirm.show(
      context,
      title: tr('Télécharger ce film ?'),
      message: tr('« {title} »{size} sera enregistré sur cet appareil pour le regarder hors ligne. Le Wi-Fi est conseillé.',
          {'title': movie.title, 'size': _size.isNotEmpty ? ' · $_size' : ''}),
      confirmLabel: tr('Télécharger'),
      destructive: false,
      icon: Icons.download_rounded,
    );
    if (!ok || !mounted) return;
    dl.start(
      filePath: movie.filePath,
      streamUrl: _api.downloadUrl(movie.filePath),
      title: movie.title,
      posterUrl: _api.imageUrl(movie.posterPath),
      // Identité gardée → reprise + synchro de la progression hors-ligne.
      isSeries: false,
      tmdbId: movie.tmdbId,
      durationHint: movie.runtime > 0 ? movie.runtime * 60 : 0,
    );
    CvToast.show(context, tr('Téléchargement lancé'), kind: CvToastKind.info);
  }

  void _more() {
    final tv = CvTokens.of(context).isTv;
    final app = context.read<AppState>();
    final online = movie.filePath.isNotEmpty && app.serverReachable && _unavailable == null;
    showMediaMenu(
      context,
      movie: movie,
      showDetails: false,
      inDetail: true,
      extra: [
        if (_resumeAt > 0)
          DetailMenuEntry(Icons.restart_alt_rounded, tr('Lire depuis le début'), () => _play()),
        if (movie.filePath.isNotEmpty)
          DetailMenuEntry(Icons.playlist_add_rounded, tr('Listes cinéma'),
              () => addVideoToList(context, 'movie', movie.filePath, movie.title)),
        if (online && tv) DetailMenuEntry(Icons.translate_rounded, tr('Langues'), _showLanguages),
        if (online && !tv)
          DetailMenuEntry(Icons.data_usage_rounded, tr('Qualité et données'), _chooseNetworkQuality),
        if (tv) DetailMenuEntry(Icons.info_outline_rounded, tr('Informations'), _showInfo),
        if (tv && movie.filePath.isNotEmpty && _unavailable == null)
          DetailMenuEntry(Icons.download_rounded, tr('Télécharger'), () => _download(context.read<Downloads>())),
        DetailMenuEntry(Icons.music_note_rounded, tr('Bande originale'),
            () => Soundtrack.pick(context, movie.title, composer: _composer, tmdbId: movie.tmdbId)),
      ],
    );
  }

  void _openDirector() {
    final name = _director.split(',').first.trim();
    if (name.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => DirectorScreen(name: name)));
  }

  // ── Construction ────────────────────────────────────────────────────────────

  bool get _finished => _resumeAt == 0 && (_progress.finished || movie.watched);

  /// Badges techniques : seulement la 4K / le HDR (1080p et 720p restent dans « Fichier »).
  List<String> get _tech {
    final q = movie.quality.toUpperCase();
    if (q.contains('4K') || q.contains('2160')) return ['4K'];
    if (q.contains('HDR') || q.contains('DV')) return [movie.quality];
    return const [];
  }

  Widget _meta() => DetailMetaLine(
        parts: [
          if (movie.year > 0) '${movie.year}',
          if (movie.runtime > 0) cvDuration(movie.runtime * 60),
          if (movie.genres.isNotEmpty) movie.genres.take(2).join(', '),
        ],
        rating: movie.voteAverage,
        tech: _tech,
      );

  Widget _stateLine() => StateLine(
        tmdbId: movie.tmdbId,
        type: 'movie',
        progress: _resumeAt > 0 ? _progress.fraction : 0,
        remainingSecs: _progress.remaining,
        watched: movie.watched || _progress.finished,
      );

  /// CTA : Lecture / Reprendre / Revoir en blanc, « Télécharger » avec lui. Le reste (depuis
  /// le début, listes, qualité, bande originale…) vit dans « Plus ». Focus initial sur TV.
  Widget _cta(CvFormat f) {
    final resumable = _resumeAt > 0;
    final hasLocal = Downloads.instance?.videoPathFor(movie.filePath) != null;
    final blocked = movie.filePath.isEmpty || (_unavailable != null && !hasLocal);
    // Le temps restant est déjà écrit sous la barre de progression, juste au-dessus.
    final label = resumable ? tr('Reprendre') : (_finished ? tr('Revoir') : tr('Lecture'));
    final play = CvButton.play(
      label: label,
      icon: _finished ? Icons.replay_rounded : Icons.play_arrow_rounded,
      size: CvButtonSize.lg,
      expand: f.isPhone,
      minWidth: f.isPhone ? null : CvSizes.playMinWidthDetail,
      autofocus: f.isTv,
      disabledReason: blocked ? tr('Indisponible · disque hors ligne') : null,
      // « Revoir » = 0 ; « Lecture » (aucune reprise connue) relit la position —
      // hors-ligne comprise ; « Reprendre » part de la position connue.
      onPressed: blocked
          ? null
          : () => resumable ? _play(at: _resumeAt) : (_finished ? _play() : _playFresh()),
    );
    // TV : la colonne est étroite → un seul bouton.
    if (f.isTv || movie.filePath.isEmpty) return play;
    final download = _downloadButton(f);
    if (f.isPhone) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        play,
        const SizedBox(height: CvSpace.s2),
        download,
      ]);
    }
    return Wrap(spacing: CvSpace.s3, runSpacing: CvSpace.s3, children: [play, download]);
  }

  Widget _downloadButton(CvFormat f) => Consumer<Downloads>(builder: (c, dl, _) {
    final item = dl.byKey(Downloads.keyFor(movie.filePath));
    String label = tr('Télécharger');
    IconData icon = Icons.download_rounded;
    VoidCallback? onPressed = _unavailable != null ? null : () => _download(dl);
    if (item?.status == DlStatus.done) {
      // Téléchargé → lit la copie du téléphone (reprise comprise).
      label = tr('Téléchargé');
      icon = Icons.download_done_rounded;
      onPressed = () => _playFresh(path: movie.filePath);
    } else if (item?.status == DlStatus.downloading || item?.status == DlStatus.queued) {
      label = '${(item!.progress * 100).round()} %';
      icon = Icons.downloading_rounded;
      onPressed = () => CvToast.show(context, tr('Téléchargement en cours…'), kind: CvToastKind.info);
    }
    return CvButton.secondary(label: label, icon: icon, size: CvButtonSize.lg, expand: f.isPhone, onPressed: onPressed);
  });

  void _showInfo() => showTvTitleInfo(context, title: movie.title,
    subtitle: '${movie.year > 0 ? movie.year : ''} · ${tr('Film')}',
    overview: _overview.isNotEmpty ? _overview : movie.overview, facts: _facts());

  Future<void> _chooseNetworkQuality() async {
    final fp = _playPath.isNotEmpty ? _playPath : movie.filePath;
    try {
      final choices = await _api.qualityTracks(fp);
      if (!mounted) return;
      final quality = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(tr('Qualité et données mobiles')),
          children: [
            for (final entry in choices.whereType<Map>())
              if (entry['native'] == true || (entry['height'] is num && (entry['height'] as num) >= 720))
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, entry['native'] == true ? 'original' : '${entry['id']}'),
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${entry['label']}'),
                    subtitle: Text(switch (entry['source_gb_hour'] ?? entry['budget_gb_hour']) {
                      num value => tr(entry['native'] == true ? '{v} Go/h · estimation source' : '{v} Go/h · budget haut estimé',
                          {'v': CvLang.isEn ? value.toStringAsFixed(1) : value.toStringAsFixed(1).replaceAll('.', ',')}),
                      _ => tr('Estimation indisponible'),
                    }),
                  ),
                ),
            if (choices.isEmpty) Padding(
              padding: const EdgeInsets.all(20), child: Text(tr('Le serveur prépare les informations de ce fichier.')),
            ),
          ],
        ),
      );
      if (mounted && quality != null) _play(at: _resumeAt, path: fp, quality: quality);
    } catch (_) {
      if (mounted) CvToast.show(context, tr('Estimation du débit indisponible.'), kind: CvToastKind.warning);
    }
  }

  Future<void> _showLanguages() async {
    final fp = _playPath.isNotEmpty ? _playPath : movie.filePath;
    try {
      final values = await _api.audioTracks(fp);
      if (!mounted) return;
      final tracks = values.whereType<Map>().toList();
      final selected = await showDialog<int>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(tr('Langues audio')),
          children: [
            for (var i = 0; i < tracks.length; i++)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, i),
                child: Text('${tracks[i]['label'] ?? tracks[i]['lang'] ?? tr('Piste {n}', {'n': i + 1})}'),
              ),
            if (tracks.isEmpty) Padding(
              padding: const EdgeInsets.all(20), child: Text(tr('Aucune piste supplémentaire détectée.')),
            ),
          ],
        ),
      );
      if (mounted && selected != null) _play(at: _resumeAt, path: fp, audio: selected);
    } catch (_) {
      if (mounted) CvToast.show(context, tr('Langues audio indisponibles.'), kind: CvToastKind.warning);
    }
  }

  /// Trois actions + « Plus » : Ma liste · Vu · Bande-annonce. Rien de plus sur la page.
  Widget _actions() {
    return Consumer<AppState>(builder: (c, app, _) {
      final format = CvTokens.of(context);
      return ActionRow(actions: [
        DetailAction(
          icon: Icons.add_rounded,
          toggledIcon: Icons.check_rounded,
          label: format.isTv && !movie.favorite ? tr('Ajouter à ma liste') : tr('Ma liste'),
          toggled: movie.favorite,
          onTap: _toggleFavorite,
        ),
        if (movie.filePath.isNotEmpty)
          DetailAction(
            icon: Icons.check_circle_outline_rounded,
            toggledIcon: Icons.check_circle_rounded,
            toggledColor: CvColors.watched,
            label: movie.watched ? tr('Vu') : tr('Marquer vu'),
            toggled: movie.watched,
            onTap: _toggleWatched,
          ),
        // Bouton ABSENT quand on sait qu'il n'y a pas de bande-annonce.
        if (_trailer != '')
          DetailAction(icon: Icons.movie_outlined, label: tr('Bande-annonce'), onTap: _playTrailer),
        DetailAction(icon: Icons.more_horiz_rounded, label: tr('Plus'), onTap: _more),
      ]);
    });
  }

  /// Bandeau « indisponible » (C2) : orange + icône, jamais rouge ; [Signaler].
  Widget _unavailableBanner(CvFormat f) => Container(
        padding: const EdgeInsets.fromLTRB(CvSpace.s3, CvSpace.s3, CvSpace.s2, CvSpace.s3),
        decoration: const BoxDecoration(
          color: CvColors.warningSoft,
          borderRadius: CvRadius.brMd,
          border: Border(left: BorderSide(color: CvColors.warning, width: 3)),
        ),
        child: Row(children: [
          const Icon(Icons.cloud_off_rounded, color: CvColors.warning, size: CvSizes.iconMd),
          const SizedBox(width: CvSpace.s3),
          Expanded(
            child: Text(tr('Indisponible · {reason}', {'reason': _unavailable}),
                style: CvType.bodySm(f).copyWith(color: CvColors.text1)),
          ),
          CvButton.ghost(
            label: tr('Signaler'),
            size: CvButtonSize.sm,
            onPressed: () => reportBrokenMedia(context, movie: movie),
          ),
        ]),
      );

  List<DetailFact> _facts() {
    final dur = _progress.duration > 0 ? _progress.duration : movie.runtime * 60;
    final file = [
      if (movie.quality.isNotEmpty) movie.quality,
      if (_size.isNotEmpty) _size,
      if (_copies > 1) tr('{n} copies', {'n': _copies}),
    ].join(' · ');
    return [
      if (_director.isNotEmpty)
        DetailFact(tr('Réalisation'), _director.split(',').first.trim(), onTap: _openDirector),
      DetailFact(tr('Genres'), movie.genres.join(', ')),
      DetailFact(tr('Musique'), _composer),
      if (movie.year > 0) DetailFact(tr('Sortie'), '${movie.year}'),
      if (dur > 0 && movie.filePath.isNotEmpty) DetailFact(tr('Durée'), endEstimateForDetail(dur, _resumeAt)),
      DetailFact(tr('Fichier'), file),
      // Chemin réservé aux admins (§6.10 point 7).
      if (_isAdmin && _disk.isNotEmpty)
        DetailFact(tr('Emplacement'), _folder.isNotEmpty ? '$_disk · $_folder' : _disk),
      if (_versions.isNotEmpty)
        DetailFact(tr('Versions disponibles'), '', trailing: _versionChips()),
    ];
  }

  Widget _versionChips() => Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
        for (final v in _versions)
          Builder(builder: (_) {
            final vp = '${v['file_path']}';
            final sel = (_playPath.isEmpty ? movie.filePath : _playPath) == vp;
            final audio = (v['audio'] as List? ?? const []).whereType<Map>();
            final flags = v['flags'] as Map? ?? const {};
            final label = [
              v['quality'], v['hdr'],
              if (flags['vfq'] == true) 'VFQ',
              if (audio.any((track) => track['original'] == true)) tr('VO'),
              if (flags['french_subtitles'] == true) tr('Sous-titres FR'),
              if (flags['surround'] == true) '5.1+',
              v['size'],
            ].whereType<String>().where((s) => s.isNotEmpty).join(' · ');
            return CvChip(
              label: label.isEmpty ? tr('Version {n}', {'n': _versions.indexOf(v) + 1}) : label,
              selected: sel,
              onSelected: (_) {
                setState(() { _playPath = vp; _unavailable = null; _progress = const ProgressInfo(); });
                _checkReadable();
                _loadProgress();
              },
            );
          }),
      ]);

  Widget _synopsis({bool onImage = false, int? lines}) {
    final ov = _overview.isNotEmpty ? _overview : movie.overview;
    return SynopsisBlock(text: ov, title: movie.title, onImage: onImage, lines: lines);
  }

  Widget _credits() => DetailCredits(
        director: _director.split(',').first.trim(),
        starring: [for (final c in _cast.whereType<Map>()) '${c['name'] ?? ''}'],
      );

  Widget _universe() => movie.tmdbId > 0
      ? UniverseMembership(
          tmdbId: movie.tmdbId,
          type: 'movie',
          collectionFallback: _collectionUniverse(),
          padding: EdgeInsets.zero)
      : const SizedBox.shrink();

  /// Contenu du héros : titre + méta partout ; + état, CTA et actions sur tablette / TV
  /// (téléphone : sous le héros, pleine largeur).
  String get _logoUrl => _logo.isNotEmpty ? _api.imageUrl(_logo, size: 'w500') : '';

  Widget _heroContent(CvFormat f) {
    return DetailTitleBlock(
      title: movie.title,
      kicker: tr('Film'),
      logoUrl: _logoUrl,
      meta: _meta(),
      below: [
        if (!detailStacked(context)) ...[
          const SizedBox(height: CvSpace.s3),
          _stateLine(),
          // (TV : le synopsis est posé SOUS la bannière, à droite — heroAside.)
          if (_unavailable != null) ...[
            const SizedBox(height: CvSpace.s3),
            _unavailableBanner(f),
          ],
          const SizedBox(height: CvSpace.s5),
          FocusTraversalGroup(child: _cta(f)),
          const SizedBox(height: CvSpace.s5),
          _actions(),
        ],
      ],
    );
  }

  List<Widget> _rails() => [..._castRails(), ..._similarRails()];

  /// Distribution (ou son squelette tant que le détail n'est pas arrivé).
  List<Widget> _castRails() {
    return [
      if (_cast.isNotEmpty)
        SliverToBoxAdapter(
          child: DetailRail(
            title: tr('Distribution'),
            storageKey: 'movie-cast-${movie.filePath}',
            itemCount: _cast.length > 20 ? 20 : _cast.length,
            itemHeight: CastCircle.height(context),
            itemBuilder: (c, i) {
              final m = Map<String, dynamic>.from(_cast[i] as Map);
              final pp = '${m['profile_path'] ?? ''}';
              final n = '${m['name'] ?? ''}';
              return CastCircle(
                name: n,
                role: '${m['character'] ?? ''}',
                imageUrl: pp.isNotEmpty ? _api.imageUrl(pp, size: 'w185') : '',
                onTap: n.isEmpty
                    ? null
                    : () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => ActorScreen(name: n, actorId: int.tryParse('${m['id'] ?? ''}'), profilePath: pp))),
              );
            },
          ),
        )
      else if (!_detailLoaded)
        SliverToBoxAdapter(child: _castSkeleton()),
    ];
  }

  /// Saga puis titres similaires (possédés d'abord).
  List<Widget> _similarRails() {
    final railW = CvSizes.posterWidth(MediaQuery.sizeOf(context).width,
        isTv: CvTokens.of(context).isTv);
    return [
      if (_collectionMovies.isNotEmpty)
        SliverToBoxAdapter(
          child: DetailRail(
            title: _collection?['name'] != null ? '${_collection!['name']}' : tr('Même saga'),
            storageKey: 'movie-saga-${movie.filePath}',
            count: _collectionMovies.length,
            itemCount: _collectionMovies.length,
            itemHeight: DetailPosterTile.heightFor(context, railW),
            itemBuilder: (c, i) =>
                _miniPoster(Map<String, dynamic>.from(_collectionMovies[i] as Map), railW, showYear: true),
          ),
        ),
      if (_similar.isNotEmpty)
        SliverToBoxAdapter(
          child: DetailRail(
            title: tr('Titres similaires'),
            storageKey: 'movie-similar-${movie.filePath}',
            itemCount: _similar.length,
            itemHeight: DetailPosterTile.heightFor(context, railW),
            // Possédés d'abord, puis les titres à demander.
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

  Widget _castSkeleton() {
    final f = CvTokens.of(context).format;
    final g = detailGutter(context);
    final d = CastCircle.diameter(f);
    return CvSkeletonScope(
      child: Padding(
        padding: EdgeInsets.fromLTRB(g, CvSpace.sectionGap(f) * 0.75, 0, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const CvSkeleton.line(width: 140, height: 18),
          const SizedBox(height: CvSpace.s4),
          SizedBox(
            height: d,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: 6,
              separatorBuilder: (_, __) => const SizedBox(width: CvSpace.s4),
              itemBuilder: (_, __) => CvSkeleton.circle(size: d),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _detailError(CvFormat f) => Row(children: [
        const Icon(Icons.cloud_off_rounded, color: CvColors.warning, size: CvSizes.iconMd),
        const SizedBox(width: CvSpace.s3),
        Expanded(
          child: Text(tr('Distribution et titres similaires indisponibles pour le moment.'),
              style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
        ),
        CvButton.ghost(
          label: tr('Réessayer'),
          size: CvButtonSize.sm,
          onPressed: () {
            setState(() {
              _detailLoaded = false;
              _detailFailed = false;
            });
            _load();
          },
        ),
      ]);

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final backdrop = movie.backdropPath.isNotEmpty ? movie.backdropPath : '';
    final g = detailGutter(context);

    final List<Widget> body = [];
    if (detailStacked(context)) {
      body.add(DetailBlock(
        top: CvSpace.s2,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _stateLine(),
          if (_unavailable != null) ...[
            const SizedBox(height: CvSpace.s3),
            _unavailableBanner(f),
          ],
          const SizedBox(height: CvSpace.s4),
          _cta(f),
        ]),
      ));
      // Comme on s'y attend : Lecture, puis le résumé et les crédits, puis les actions.
      body.add(DetailBlock(top: CvSpace.s4, child: _synopsis(lines: 3)));
      body.add(DetailBlock(top: CvSpace.s2, child: _credits()));
      body.add(DetailBlock(top: CvSpace.s4, child: _actions()));
      body.add(DetailBlock(top: CvSpace.s5, child: _universe()));
      body.add(DetailBlock(child: FactsList(facts: _facts())));
    } else if (f.isTablet) {
      // Grille 3/2 sous le héros : synopsis + univers à gauche, faits à droite.
      body.add(SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(g, CvSpace.s6, g, 0),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              flex: 3,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _synopsis(),
                const SizedBox(height: CvSpace.s5),
                _universe(),
              ]),
            ),
            const SizedBox(width: CvSpace.s12),
            Expanded(flex: 2, child: FactsList(facts: _facts())),
          ]),
        ),
      ));
    } else {
      body.add(DetailBlock(top: CvSpace.s4, child: _universe()));
    }
    if (_detailFailed) body.add(DetailBlock(child: _detailError(f)));
    body.addAll(_rails());
    // TV : les faits viennent après les rangées (zone « Détails »).
    if (f.isTv) {
      body.add(DetailBlock(child: DetailSectionTitle(tr('Détails'))));
      body.add(DetailBlock(top: CvSpace.s3, child: FactsList(facts: _facts())));
    }

    return DetailScaffold(
      cinematic: true,
      posterUrl: _api.imageUrl(movie.posterPath, size: 'w780'),
      title: movie.title,
      imageUrl: detailHeroImage(context, _api, backdrop, movie.posterPath),
      ambient: _ambient,
      backgroundBuilder: f.isTv ? (visible) => CvTvDetailPreview(api: _api,
        tmdbId: movie.tmdbId, kind: 'movie', title: movie.title, visible: visible,
        onPlayingChanged: (playing) { _previewPlaying = playing; if (mounted) _updateAmbient(); }) : null,
      closeIcon: widget.onClose != null,
      onBack: widget.onClose,
      onInfo: _showInfo,
      heroContent: _heroContent(f),
      // TV : synopsis sous la bannière (à droite de la colonne titre / CTA / actions).
      heroAside: f.isTv ? _synopsis(lines: 3) : null,
      slivers: body,
      // TV (§6.10) : ↓ réduit le héros et fait apparaître les onglets.
      tvTabs: f.isTv
          ? [
              DetailTab(tr('Similaires'), _similarRails()),
              DetailTab(tr('Détails'), [
                DetailBlock(top: CvSpace.s4, child: _universe()),
                if (_detailFailed) DetailBlock(child: _detailError(f)),
                ..._castRails(),
                DetailBlock(child: FactsList(facts: _facts())),
              ]),
            ]
          : null,
      tvCompactHero: f.isTv ? _compactHero(f) : null,
    );
  }

  /// TV, héros réduit à 35 % : logo (ou titre) + méta, rien d'autre.
  Widget _compactHero(CvFormat f) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_logoUrl.isNotEmpty)
            DetailTitleLogo(url: _logoUrl, title: movie.title, maxHeight: 64, maxLines: 1)
          else
            Text(movie.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: CvType.headline(f)),
          const SizedBox(height: CvSpace.s2),
          _meta(),
        ],
      );

  // REPLI (ancien serveur sans /api/universes) : ordre de visionnage construit depuis la
  // saga TMDB (≥5 films) — Fast & Furious, Harry Potter… Film courant + collection, par date.
  Universe? _collectionUniverse() {
    if (universeForTmdb(movie.tmdbId) != null) return null; // déjà un univers curé
    if (_collectionMovies.length < 4) return null;
    final films = <OrderFilm>[];
    final seen = <int>{};
    void add(int id, String title, int year) {
      if (id <= 0 || seen.contains(id) || title.isEmpty) return;
      seen.add(id);
      films.add(OrderFilm(id, title, year));
    }
    add(movie.tmdbId, movie.title, movie.year);
    for (final raw in _collectionMovies) {
      final m = Map<String, dynamic>.from(raw as Map);
      final id = (m['tmdb_id'] is num) ? (m['tmdb_id'] as num).toInt() : int.tryParse('${m['tmdb_id']}') ?? 0;
      final year = (m['year'] is num) ? (m['year'] as num).toInt() : 0;
      add(id, '${m['title'] ?? ''}', year);
    }
    if (films.length < 5) return null;
    final name = (_collection?['name'] != null && '${_collection!['name']}'.isNotEmpty)
        ? '${_collection!['name']}' : tr('Cette saga');
    return universeFromCollection(name, films);
  }

  // Affiche d'une rangée (similaires + saga) : en biblio → sa fiche, sinon la fiche
  // TMDB (qui porte « Demander »). Jamais de demande directe au toucher.
  Widget _miniPoster(Map<String, dynamic> m, double width, {bool showYear = false}) {
    final pp = '${m['poster_path'] ?? ''}';
    final inLib = m['in_library'] == true;
    final tid = int.tryParse('${m['tmdb_id'] ?? m['id'] ?? ''}') ?? 0;
    final year = int.tryParse('${m['year'] ?? ''}') ?? 0;
    Movie? local;
    if (inLib) {
      final fp = '${m['file_path'] ?? ''}';
      // Le serveur dédoublonne par tmdb_id ; on matche d'abord par tmdb_id puis file_path.
      for (final x in _app.movies) {
        if ((tid > 0 && x.tmdbId == tid) || (fp.isNotEmpty && x.filePath == fp)) { local = x; break; }
      }
    }
    return DetailPosterTile(
      requestTmdbId: tid,
      requestMediaType: 'movie',
      title: '${m['title'] ?? ''}',
      subtitle: showYear && year > 0 ? '$year' : '',
      imageUrl: pp.isNotEmpty ? _api.imageUrl(pp, size: 'w342') : '',
      width: width,
      inLibrary: inLib,
      watched: local?.watched ?? false,
      onTap: () {
        if (inLib) {
          final mv = local ?? Movie.fromJson(Map<String, dynamic>.from(m));
          if (mv.filePath.isNotEmpty) {
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: mv)));
            return;
          }
        }
        if (tid > 0) {
          Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => TmdbDetailScreen(tmdbId: tid, mediaType: 'movie')));
        }
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// Progression + lancement de lecture PARTAGÉS (héro d'accueil, « Reprendre » de
// l'accueil et du catalogue, fiches film/série). Une seule règle partout.
// ═══════════════════════════════════════════════════════════════════════════════

/// Sous 30 s, une position n'est pas une « reprise » (on a juste ouvert le titre).
const int kMinResumeSecs = 30;

// Aides d'affichage sur la progression d'un fichier (modèle partagé ProgressInfo,
// règle unique « terminé » C4 : le champ `finished` du serveur prime, sinon 92 %).
extension ProgressInfoView on ProgressInfo {
  /// « Reprendre » n'a de sens que pour une position réelle ET un titre non terminé
  /// (terminé ⇒ « Revoir », depuis 0 — C4).
  bool get resumable => !finished && position > kMinResumeSecs;
  double get fraction => duration > 0 ? (position / duration).clamp(0.0, 1.0) : 0.0;
  int get remaining => duration > position ? duration - position : 0;
}

/// Progression FRAÎCHE d'un fichier (serveur, délai court). null = inconnue (réseau KO)
/// — à distinguer d'une vraie position 0.
Future<ProgressInfo?> fetchWatchProgress(Api api, String filePath, {bool episode = false}) =>
    api.progress(filePath, series: episode, timeout: const Duration(seconds: 4));

/// Progression de PLUSIEURS fichiers en un appel (POST /api/movies/progress-batch,
/// valable aussi pour les épisodes : même table par compte). Passe par
/// [Api.progressBatch] : un 401 déconnecte comme partout. null = échec → l'appelant
/// garde son repli.
Future<Map<String, ProgressInfo>?> fetchProgressBatch(Api api, Iterable<String> paths) =>
    api.progressBatch(paths);

/// Au retour du lecteur : attend que sa DERNIÈRE position soit écrite côté serveur
/// (elle part à sa fermeture), PUIS relit « Reprendre » (AppState.afterPlayback).
/// Le petit délai initial couvre aussi un lecteur qui sauvegarderait encore en direct
/// par l'API (hors de la file suivie par AppState) — sinon on relirait l'ANCIENNE position.
Future<void> waitPlayerFinalSave(AppState app) async {
  await Future<void>.delayed(const Duration(milliseconds: 700));
  await app.afterPlayback();
}

// Un lancement à la fois (la relecture de position prend quelques ms à 3 s).
bool _launchBusy = false;

/// Position de départ FRAÎCHE (serveur, ou position hors-ligne plus récente) ; 0 si le
/// titre est terminé (C4) ou à peine entamé. [fallback] si rien n'est joignable.
Future<int> _freshStart(AppState app, String filePath, {bool isSeries = false, int fallback = 0}) async {
  _launchBusy = true;   // double tap pendant la relecture → un seul lecteur
  try {
    final at = await app.resumePositionFor(filePath, isSeries: isSeries, fallback: fallback);
    return at > kMinResumeSecs ? at : 0;
  } catch (_) {
    return fallback > kMinResumeSecs ? fallback : 0;
  } finally {
    _launchBusy = false;
  }
}

/// Carte « Reprendre » (accueil, catalogue) : relit la position FRAÎCHE avant
/// d'ouvrir le lecteur (lecture faite entre-temps sur le web / un autre appareil,
/// ou liste pas encore rafraîchie), puis rafraîchit la rangée au retour.
Future<void> playResumeEntry(BuildContext context, InProgress ip) async {
  if (ip.filePath.isEmpty || _launchBusy) return;
  final app = context.read<AppState>();
  final api = app.api;
  if (api == null) return;
  // Repli = position de la carte (0 si « épisode suivant » ou terminé).
  final at = await _freshStart(app, ip.filePath, isSeries: ip.isEpisode, fallback: ip.resumeAt);
  if (!context.mounted) return;
  // Téléchargé → fichier du téléphone (hors-ligne / NAS épargné), même position.
  final local = Downloads.instance?.videoPathFor(ip.filePath);
  await Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlayerScreen(
      streamUrl: local == null ? api.streamUrl(ip.filePath, t: at) : '',
      localPath: local,
      title: ip.title,
      filePath: ip.filePath,
      startAt: at,
      durationHint: ip.duration,
      isSeries: ip.isEpisode,
      // Épisode → le lecteur charge la série (panneau + saisons + mémoire des pistes).
      showKey: ip.isEpisode ? ip.showKey : null,
    ),
  ));
  await waitPlayerFinalSave(app);
}

/// « Lire » d'un film hors fiche (héro de l'accueil…) : REPREND s'il est entamé,
/// repart de 0 s'il est terminé (C4) — même comportement que la fiche.
Future<void> playMovieSmart(BuildContext context, Movie movie) async {
  if (movie.filePath.isEmpty || _launchBusy) return;
  final app = context.read<AppState>();
  final api = app.api;
  if (api == null) return;
  var fallback = 0;
  for (final ip in app.inProgress) {
    if (ip.filePath == movie.filePath) { fallback = ip.resumeAt; break; }
  }
  final at = await _freshStart(app, movie.filePath, fallback: fallback);
  if (!context.mounted) return;
  final local = Downloads.instance?.videoPathFor(movie.filePath);
  await Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlayerScreen(
      streamUrl: local == null ? api.streamUrl(movie.filePath, t: at) : '',
      localPath: local,
      title: movie.title,
      filePath: movie.filePath,
      startAt: at,
      durationHint: movie.runtime > 0 ? movie.runtime * 60 : 0,
      tmdbId: movie.tmdbId,
    ),
  ));
  await waitPlayerFinalSave(app);
}
