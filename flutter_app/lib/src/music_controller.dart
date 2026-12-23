import 'dart:async';
import 'dart:math';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'jam.dart';
import 'downloads.dart';
import 'music_lyrics_data.dart';

class LrcLine {
  final double t;
  final String text;
  const LrcLine(this.t, this.text);
}

/// Contrôleur MUSIQUE global (singleton) — garde la lecture entre les écrans, façon
/// Spotify. File d'attente, aléatoire, répétition, paroles synchronisées (.lrc).
class MusicController extends ChangeNotifier {
  MusicController._();
  static final MusicController instance = MusicController._();

  AudioPlayer _p = AudioPlayer();   // non final : le fondu enchaîné échange le lecteur courant (voir _xfStart)
  Api? _api;
  bool _wired = false;
  Object? audioHandler;   // CineAudioHandler (MediaSession système) — gardé en référence

  List<Map<String, dynamic>> queue = [];
  int index = -1;
  Map<String, dynamic>? track;
  bool _trackForward = true;
  bool get trackForward => _trackForward;
  bool playing = false;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  bool shuffle = false;
  int repeat = 0; // 0 off · 1 all · 2 one

  // ── Minuteur de sommeil ──────────────────────────────────────────────────────
  Timer? _sleepTimer;
  DateTime? sleepAt;          // instant d'arrêt (pour le compte à rebours), null si inactif
  bool sleepEndOfTrack = false;
  bool get sleepActive => sleepAt != null || sleepEndOfTrack;

  List<LrcLine> lrc = [];
  int lrcIndex = -1;
  MusicLyricsData lyricsData = const MusicLyricsData();
  final ValueNotifier<int> lyricsRevisionN = ValueNotifier(0);
  bool lyricsLoading = false, lyricsError = false;
  Timer? _lyricsRetry;
  int _lyricsRequest = 0;

  void _resetLyrics({bool loading = false}) {
    _lyricsRetry?.cancel(); _lyricsRetry = null; _lyricsRequest++;
    lyricsData = const MusicLyricsData(); lyricsLoading = loading; lyricsError = false;
    lrc = []; lrcIndex = -1; plainLyrics = ''; lrcIndexN.value = -1;
    lyricsRevisionN.value++;
  }

  // ── Notifiers HAUTE FRÉQUENCE découplés (perf) ─────────────────────────────
  // La position (et la ligne de paroles) change plusieurs fois par seconde pendant
  // la lecture. La router par notifyListeners() reconstruisait TOUT l'arbre musique
  // (mini-lecteur du shell sur CHAQUE écran, écran Musique, NowPlaying) + re-rastérisait
  // les flous « verre » à chaque tick → jank permanent sur appareil faible. On isole ces
  // valeurs dans des ValueNotifier : seuls les petits widgets concernés (barre de
  // progression, paroles, surlignage de la ligne en cours) se reconstruisent.
  final ValueNotifier<Duration> positionN = ValueNotifier(Duration.zero);
  final ValueNotifier<int> lrcIndexN = ValueNotifier(-1);
  final ValueNotifier<bool> hasTrackN = ValueNotifier(false);
  final ValueNotifier<String> currentIdN = ValueNotifier('');

  // MODE VIDÉO (clips) : quand `suppressAutoplay` est vrai, charger un titre ne LANCE PAS
  // l'audio (c'est le clip vidéo qui a le son). Évite le « double son » à l'enchaînement.
  // `videoPreferred` = préférence PERSISTANTE (garde le mode vidéo entre les ouvertures).
  bool suppressAutoplay = false;
  bool videoPreferred = false;

  Api get api => _api!;
  bool get hasTrack => track != null;
  String coverUrl(Map<String, dynamic> t) =>
      _api?.musicCoverUrl('${t['has_cover'] == 1 ? t['id'] : (t['cover_id'] ?? t['id'])}') ?? '';

  // ── MUSIQUE LOCALE (« Sur cet appareil ») ─────────────────────────────────────
  bool isLocal(Map<String, dynamic> t) => t['local'] == true;
  // Pochette LOCALE (chemin de fichier) si dispo → l'UI affiche Image.file au lieu de l'URL.
  String? localArtPath(Map<String, dynamic> t) {
    final p = t['local_art_path'];
    return (p is String && p.isNotEmpty) ? p : null;
  }

  // Résolveur de paroles LOCALES (branché par LocalMusic → aucun couplage/import direct).
  static Future<String?> Function(Map<String, dynamic> t)? localLyricsResolver;
  // Paroles NON synchronisées d'un titre local (texte simple) — affichées en statique.
  String plainLyrics = '';

  void attach(Api api) {
    _api = api;
    if (_wired) return;
    _wired = true;
    // ARRIÈRE-PLAN : stayAwake garde le CPU/réseau éveillés écran éteint (permission
    // WAKE_LOCK déjà dans le manifest) + focus audio propre → la musique ne coupe plus.
    _p.setAudioContext(AudioContext(
      android: const AudioContextAndroid(
        isSpeakerphoneOn: false,
        stayAwake: true,
        contentType: AndroidContentType.music,
        usageType: AndroidUsageType.media,
        audioFocus: AndroidAudioFocus.gain,
      ),
      iOS: AudioContextIOS(category: AVAudioSessionCategory.playback, options: const {}),
    ));
    _p.setReleaseMode(ReleaseMode.stop);
    unawaited(_loadSmoothPrefs());
    _wirePlayer(_p);
  }

  // ── Abonnements du lecteur COURANT (rebranchés quand le fondu enchaîné change de lecteur) ──
  final List<StreamSubscription> _pSubs = [];
  void _unwirePlayer() { for (final s in _pSubs) { s.cancel(); } _pSubs.clear(); }
  void _wirePlayer(AudioPlayer p) {
    _unwirePlayer();
    _pSubs.add(p.onPositionChanged.listen((d) {
      final prevPos = _ltPos; _ltPos = d;
      if (prevPos != null && playing) { final dt = (d - prevPos).inMilliseconds / 1000.0; if (dt > 0 && dt < 2.5) _listenSec += dt; }   // les sauts dans la barre ne comptent pas
      position = d;
      positionN.value = d;   // → barre de progression via ValueListenableBuilder (rebuild ciblé)
      _updateLrc();          // → met à jour lrcIndexN SEULEMENT quand la ligne change
      _xfTick(d);            // → prépare / lance le fondu enchaîné vers le titre suivant
      // ⚠️ PAS de notifyListeners() ici : ce tick arrive plusieurs fois/seconde et
      // reconstruirait tout l'arbre musique + les flous = jank sur appareil faible.
      // La MediaSession système interpole la position (updatePosition + horloge), donc
      // on n'a pas besoin de la pousser à chaque tick — seek()/play/pause la resynchronisent.
    }));
    _pSubs.add(p.onDurationChanged.listen((d) { duration = d; notifyListeners(); }));
    _pSubs.add(p.onPlayerStateChanged.listen((s) {
      playing = s == PlayerState.playing;
      if (playing) _failStreak = 0;      // lecture OK → compteur d'échecs remis à zéro
      notifyListeners();      // → CineAudioHandler met à jour la MediaSession système
    }));
    _pSubs.add(p.onPlayerComplete.listen((_) {
      _fbDone = _listeningSession;              // pas de rapport d'écoute en double pour ce titre
      final id = '${(track ?? const {})['id'] ?? ''}';      // écoute complète = signal positif
      if (id.isNotEmpty && track?['local'] != true) _api?.musicFeedback(id, 'complete', sessionId: _listeningSession);
      if (sleepEndOfTrack) {   // minuteur « fin du titre » → on s'arrête ici
        sleepEndOfTrack = false; _p.pause(); notifyListeners(); return;
      }
      next(auto: true);
    }));
  }

  // Lecture/pause EXPLICITES (utilisés par la MediaSession système : boutons volet/casque).
  Future<void> resume() async { if (track != null && !playing) await _p.resume(); }
  Future<void> pauseMedia() async { onYield?.call();_xfCancel(); if (playing) await _p.pause(); }

  /// Autre source sonore de l'app (la RADIO, radio.dart) : prévenue quand un lecteur
  /// prend le son. Film, clip, playlist vidéo, commande à distance… appellent TOUS
  /// pauseMedia() avant de jouer : c'est le point de passage commun (une seule source
  /// sonore à la fois). Branché par radio.dart (aucun import dans ce sens).
  static VoidCallback? onYield;

  // ── JAM (écouter à plusieurs) ───────────────────────────────────────────────
  // En session, ce lecteur n'est plus maître de sa file : c'est le serveur. Toute
  // commande part au Jam, revient à TOUT LE MONDE, et c'est le retour qui déclenche
  // la lecture ici. `_jam` renvoie null hors session — ou pendant que le Jam applique
  // un état, pour ne pas renvoyer au serveur ce qu'il vient de dire.
  JamController? get _jam {
    final j = JamController.instance;
    return (j.active && !j.applying) ? j : null;
  }
  bool get jamActive => JamController.instance.active;

  /// Le Jam pousse sa file : on l'adopte et on charge le titre courant s'il a changé.
  void adoptJamQueue(List<Map<String, dynamic>> q, int idx) {
    final forward = idx >= index;
    queue = q;
    index = idx;
    final t = (idx >= 0 && idx < q.length) ? q[idx] : null;
    if (t == null) { notifyListeners(); return; }
    if (track == null || '${track!['id']}' != '${t['id']}') {
      _load(forward: forward);
    } else {
      notifyListeners();
    }
  }

  /// Déplacement SANS passer par le Jam (utilisé par le recalage de synchro).
  Future<void> seekRaw(Duration d) async { try { await _p.seek(d); } catch (_) {} }

  Future<void> play(List<dynamic> q, int i) async {
    // On COPIE la file AVANT tout : si `q` était le même objet que `queue`, le titre tapé
    // pouvait disparaître. On fige donc d'abord.
    final snap = q.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final j = _jam;
    if (j != null && await j.setQueue(snap, i)) return;   // → tout le monde écoute ça
    // Pas de Jam, ou le Jam n'a pas répondu : on joue normalement. Ne JAMAIS rester
    // sans rien jouer alors que l'écran affiche un titre.
    _nextReason = '';
    queue = snap;
    index = i;
    await _load();
  }

  /// Ajout depuis une collection : la piste courante garde sa position.
  Future<void> enqueue(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    if (queue.isEmpty) { await play(rows, 0); return; }
    final next = [for (final row in queue) Map<String, dynamic>.from(row as Map), ...rows];
    final jam = _jam;
    if (jam != null && await jam.setQueue(next, index)) return;
    queue = next;
    notifyListeners();
  }

  // Sauter à un titre DÉJÀ dans la file (tap file d'attente, swipe pochette) : on déplace
  // juste le curseur, sans reconstruire ni tronquer la file. Corrige le titre qui « disparaissait » au clic.
  Future<void> jumpTo(int i) async {
    final j = _jam;
    if (j != null && await j.control('goto', idx: i)) return;   // tout le monde y saute
    if (i < 0 || i >= queue.length || i == index) return;
    _nextReason = '';
    final forward = i > index;
    index = i;
    await _load(forward: forward);
  }

  // Source du titre : fichier LOCAL de l'appareil (« Sur cet appareil »), sinon fichier
  // TÉLÉCHARGÉ (hors-ligne), sinon flux serveur.
  Source _srcForTrack(Map<String, dynamic> t) {
    final lp = '${t['local_path'] ?? ''}';
    if (lp.isNotEmpty) return DeviceFileSource(lp);
    final id = '${t['id']}';
    final dl = Downloads.instance?.musicPathFor(id);
    return (dl != null) ? DeviceFileSource(dl) : UrlSource(_api!.musicStreamUrl(id));
  }

  Future<void> _load({bool adopted = false, bool forward = true}) async {
    if (index < 0 || index >= queue.length) return;
    if (!adopted) _xfCancel();                 // un choix manuel / une fin de titre annule tout fondu en cours
    if (!adopted) _reportListen(_nextReason.isEmpty ? 'select' : _nextReason);   // fondu enchaîné = fin naturelle (déjà « complete »)
    _nextReason = ''; _listenSec = 0; _ltPos = null;
    _trackForward = forward;
    track = queue[index];
    _listeningSession = 'apk_${DateTime.now().microsecondsSinceEpoch}_${Random().nextInt(1<<30)}';
    position = Duration.zero;
    duration = Duration.zero;
    _resetLyrics(loading: true);
    positionN.value = Duration.zero;
    lrcIndexN.value = -1;
    hasTrackN.value = true;
    currentIdN.value = '${track!['id'] ?? ''}';
    notifyListeners();       // → CineAudioHandler pousse le nouveau MediaItem à la MediaSession
    try {
      if (adopted) {
        // Le lecteur suivant joue DÉJÀ (fondu enchaîné) : rien à charger ici.
      } else {
        await _p.stop();
        if (_pNoFocus) { await _p.setAudioContext(_musicContext()); _pNoFocus = false; }   // focus audio normal retrouvé
        final src = _srcForTrack(track!);
        // Mode vidéo : on CHARGE sans jouer (le clip a le son) → plus de double audio.
        if (suppressAutoplay) { await _p.setSource(src); } else { await _p.play(src); }
      }
    } catch (_) {
      // réseau endormi/coupé : on retente une fois, sinon on passe au suivant (borné à 3)
      await Future.delayed(const Duration(seconds: 1));
      try {
        final src = _srcForTrack(track!);
        if (suppressAutoplay) { await _p.setSource(src); } else { await _p.play(src); }
      } catch (_) {
        _failStreak += 1;
        if (_failStreak < 3) {
          Future.delayed(const Duration(milliseconds: 400), () => next(auto: true));
        }
      }
    }
    _loadLyrics();
    // Titre LOCAL (« Sur cet appareil ») : aucun aller-retour serveur (historique/radio/artiste).
    if (track!['local'] != true) {
      final id = '${track!['id']}';
      if (id.isNotEmpty) _api?.musicPlayed(id, sessionId: _listeningSession);
      _maybeRadio();                               // RADIO INFINIE : pré-charge la suite
      // PRÉ-CHAUFFE le profil d'artiste (photo/auditeurs/infos) côté serveur DÈS que le
      // titre démarre → l'écran « en lecture » l'affiche instantanément (tout est caché
      // serveur, plus d'attente en ouvrant la pochette).
      final art = '${track!['artist'] ?? ''}'.split(RegExp(r'[,&/]')).first.trim();
      if (art.isNotEmpty) { _api?.musicArtistProfile(art); }
    }
  }

  String? _listeningSession;

  // ── Retour d'écoute IMPLICITE : écouté longtemps = il plaît ; zappé tout de suite avec « suivant » = il ne plaît pas.
  //    (cliquer un autre titre / « précédent » ne conclut rien de négatif). Le serveur grade le signal.
  double _listenSec = 0;
  Duration? _ltPos;
  String? _fbDone;
  String _nextReason = '';

  void _reportListen(String reason) {
    final t = track;
    if (t == null || t['local'] == true || _fbDone == _listeningSession) return;
    final id = '${t['id'] ?? ''}';
    final dur = duration.inMilliseconds / 1000.0;
    if (id.isEmpty || dur < 20) return;
    _fbDone = _listeningSession;
    _api?.musicFeedback(id, 'listened', sessionId: _listeningSession,
        extra: {'seconds': double.parse(_listenSec.toStringAsFixed(1)), 'duration': dur.round(), 'reason': reason});
  }

  /// « Ne plus recommander ce titre » : bloque côté serveur, retire le titre de la file et passe au suivant s'il joue.
  Future<bool> blockTrack(Map<String, dynamic> t) async {
    final id = '${t['id'] ?? ''}';
    if (id.isEmpty || t['local'] == true) return false;
    if (!(await (_api?.musicBlockTrack(id) ?? Future.value(false)))) return false;
    await dropFromQueue((x) => '${x['id']}' == id);
    return true;
  }

  /// Retire de la file les titres qui correspondent (sauf en Jam : file commune) ; si le titre en cours en fait partie, on enchaîne.
  Future<void> dropFromQueue(bool Function(Map<String, dynamic>) match) async {
    if (_jam != null) return;
    final cur = track;
    final dropCurrent = cur != null && match(cur);
    final pos = index;
    final keep = [for (final row in queue) if (!match(Map<String, dynamic>.from(row as Map))) row];
    if (keep.length == queue.length) return;
    queue = keep;
    if (!dropCurrent) {
      final cid = '${cur?['id']}';
      final at = keep.indexWhere((x) => '${(x as Map)['id']}' == cid);
      index = at < 0 ? 0 : at;
      notifyListeners();
      return;
    }
    _nextReason = 'next';
    if (pos < keep.length) { index = pos; await _load(); return; }
    index = keep.isEmpty ? 0 : keep.length - 1;
    if (!radioOff && keep.isNotEmpty) await _extendRadio();
    if (index + 1 < queue.length) { index += 1; await _load(); } else { await _p.pause(); }
  }
  final double _musicVol = 1.0;

  // ── RADIO INFINIE (continuation) : étend la file avec des titres similaires ──
  bool radioOff = false;
  bool _radioLoading = false;
  int _failStreak = 0;       // échecs de stream consécutifs (évite une boucle de skips)
  Future<void> _maybeRadio() async {
    if (radioOff || _radioLoading || queue.isEmpty || index < 0) return;
    // En Jam, un SEUL appareil prolonge la file (l'hôte) — sinon chacun ajouterait sa
    // propre suite et la file partagée doublerait à chaque tour.
    if (JamController.instance.active && !JamController.instance.isHost) return;
    if (queue.length - index > 3) return;        // encore assez de titres devant
    await _extendRadio();
  }
  Future<void> _extendRadio() async {
    if (_radioLoading || _api == null) return;
    final seed = track ?? (index >= 0 && index < queue.length ? queue[index] : null);
    final sid = '${(seed ?? const {})['id'] ?? ''}';
    // Titre LOCAL comme graine : le serveur ne le connaît pas → pas de continuation radio
    // (la file locale se termine proprement au lieu d'injecter du streaming serveur).
    if (sid.isEmpty || sid.startsWith('local:')) return;
    _radioLoading = true;
    try {
      final recent = queue.length > 40 ? queue.sublist(queue.length - 40) : queue;
      final more = await _api!.musicRadio(sid, exclude: recent.map((e) => '${e['id']}').toList(), limit: 12);
      // JAM : la suite ne va pas dans MA file mais dans la file PARTAGÉE (le serveur
      // la renvoie ensuite à tout le monde).
      final jam = JamController.instance;
      if (jam.active && jam.isHost && more.isNotEmpty) {
        await jam.add(more.map((e) => Map<String, dynamic>.from(e as Map)).toList());
        _radioLoading = false;
        return;
      }
      {
        final have = queue.map((e) => '${e['id']}').toSet();
        for (final m in more) {
          final t = Map<String, dynamic>.from(m as Map);
          if (!have.contains('${t['id']}')) { t['_radio'] = true; queue.add(t); have.add('${t['id']}'); }
        }
        notifyListeners();
      }
    } catch (_) {}
    _radioLoading = false;
  }

  // ═══ FONDU ENCHAÎNÉ entre deux titres (façon Spotify « crossfade ») ═══════════════════════════
  // Réglage utilisateur : activé par défaut, 6 s. Un SECOND lecteur précharge le titre suivant
  // (~20 s avant la fin) ; pendant les N dernières secondes les deux jouent, volumes en
  // sinus/cosinus (puissance constante). Le lecteur suivant devient ensuite LE lecteur courant :
  // tout le reste du contrôleur (pause, seek, volume, abonnements) continue de fonctionner tel quel.
  // Si quoi que ce soit échoue, on retombe sur l'enchaînement classique en fin de titre.
  bool smoothEnabled = true;
  int smoothSeconds = 6;
  bool _pNoFocus = false;               // le lecteur courant n'a pas pris le focus audio (il vient d'un fondu)
  bool _xfActive = false, _xfPreparing = false;
  AudioPlayer? _xfHead, _xfTail;        // lecteur entrant (préchargé) / sortant (fin de fondu)
  int _xfIdx = -1;                      // index du titre suivant retenu pour le fondu
  Timer? _xfTimer;

  AudioContext _musicContext({bool focus = true}) => AudioContext(
    android: AudioContextAndroid(
      isSpeakerphoneOn: false, stayAwake: true,
      contentType: AndroidContentType.music, usageType: AndroidUsageType.media,
      audioFocus: focus ? AndroidAudioFocus.gain : AndroidAudioFocus.none,
    ),
    iOS: AudioContextIOS(category: AVAudioSessionCategory.playback, options: const {}),
  );

  Future<void> _loadSmoothPrefs() async {
    try {
      final p = await SharedPreferences.getInstance();
      smoothEnabled = p.getBool('cv_music_smooth_on') ?? true;
      smoothSeconds = (p.getInt('cv_music_smooth_s') ?? 6).clamp(1, 12);
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setSmooth({bool? enabled, int? seconds}) async {
    if (enabled != null) smoothEnabled = enabled;
    if (seconds != null) smoothSeconds = seconds.clamp(1, 12);
    if (!smoothEnabled) _xfCancel();
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool('cv_music_smooth_on', smoothEnabled);
      await p.setInt('cv_music_smooth_s', smoothSeconds);
    } catch (_) {}
  }

  /// Index du titre qui suivra, ou -1 si le fondu n'est pas possible (fin de file, boucle d'un titre…).
  int _xfNextIndex() {
    if (repeat == 2 || queue.isEmpty || index < 0) return -1;
    var n = shuffle ? _smartShuffleNext() : index + 1;
    if (n >= queue.length) {
      if (repeat == 1) { n = 0; } else { return -1; }     // fin de file : la radio / l'arrêt gèrent la suite
    }
    return (n == index) ? -1 : n;
  }

  bool get _xfAllowed =>
      smoothEnabled && !suppressAutoplay && !sleepEndOfTrack && _jam == null && !JamController.instance.active &&
      track != null && track!['local'] != true && playing;

  /// Appelé à chaque tick de position du lecteur courant.
  void _xfTick(Duration pos) {
    if (_xfActive || !_xfAllowed) return;
    final dur = duration;
    if (dur.inSeconds < smoothSeconds * 3 + 4) return;          // titre trop court pour un fondu propre
    final remaining = dur - pos;
    if (remaining > Duration(seconds: smoothSeconds + 16) || remaining.isNegative) return;
    if (_xfHead == null && !_xfPreparing) { unawaited(_xfPrepare()); return; }
    if (_xfHead != null && remaining <= Duration(milliseconds: smoothSeconds * 1000 + 250)) { unawaited(_xfStart()); }
  }

  Future<void> _xfPrepare() async {
    if (_xfPreparing || _xfHead != null) return;
    _xfPreparing = true;
    final myIndex = index;
    AudioPlayer? head;
    try {
      final n = _xfNextIndex();
      if (n < 0) return;
      head = AudioPlayer();
      await head.setReleaseMode(ReleaseMode.stop);
      await head.setAudioContext(_musicContext(focus: false));   // focus 'gain' coupait le lecteur sortant (perte de focus)
      await head.setVolume(0);
      await head.setSource(_srcForTrack(queue[n]));
      if (index != myIndex || _xfActive || !smoothEnabled) { await head.dispose(); return; }
      _xfHead = head; _xfIdx = n; head = null;
    } catch (_) {
      try { await head?.dispose(); } catch (_) {}
    } finally { _xfPreparing = false; }
  }

  Future<void> _xfStart() async {
    final head = _xfHead;
    if (head == null || _xfActive || !_xfAllowed) return;
    _xfActive = true;
    final tail = _p;
    try {
      await head.resume();                    // démarre le titre suivant, volume 0
    } catch (_) {
      _xfActive = false; _xfHead = null; try { await head.dispose(); } catch (_) {}
      return;                                 // l'enchaînement classique prendra le relais
    }
    // L'écoute du titre qui s'efface compte comme COMPLÈTE (signal positif), comme en fin de titre normale.
    final outId = '${(track ?? const {})['id'] ?? ''}';
    if (outId.isNotEmpty && track?['local'] != true) _api?.musicFeedback(outId, 'complete', sessionId: _listeningSession);
    // ── Le titre suivant devient le titre courant ──
    _xfHead = null; _xfTail = tail;
    _p = head; _pNoFocus = true;
    _wirePlayer(head);
    index = _xfIdx;
    playing = true;
    await _load(adopted: true);               // titre, paroles, historique, radio… comme un enchaînement normal
    try { final d = await head.getDuration(); if (d != null) { duration = d; notifyListeners(); } } catch (_) {}
    // ── Rampe de volume ──
    final total = Duration(seconds: smoothSeconds).inMilliseconds;
    final t0 = DateTime.now();
    _xfTimer?.cancel();
    _xfTimer = Timer.periodic(const Duration(milliseconds: 50), (t) {
      final k = (DateTime.now().difference(t0).inMilliseconds / total).clamp(0.0, 1.0);
      final master = _musicVol;
      try { head.setVolume(master * sin(k * pi / 2)); } catch (_) {}
      try { tail.setVolume(master * cos(k * pi / 2)); } catch (_) {}
      if (k >= 1.0) { _xfFinish(); }
    });
  }

  /// Fin normale ou anticipée du fondu : le lecteur sortant est arrêté, le courant remis à plein volume.
  void _xfFinish() {
    _xfTimer?.cancel(); _xfTimer = null;
    final tail = _xfTail; _xfTail = null;
    _xfActive = false;
    if (tail != null) { unawaited(() async { try { await tail.stop(); } catch (_) {} try { await tail.dispose(); } catch (_) {} }()); }
    try { _p.setVolume(_musicVol); } catch (_) {}
  }

  /// Annule la préparation ET un fondu en cours (action manuelle, pause, arrêt, changement de réglage).
  void _xfCancel() {
    final head = _xfHead; _xfHead = null;
    if (head != null) { unawaited(() async { try { await head.dispose(); } catch (_) {} }()); }
    if (_xfActive) { _xfFinish(); }
  }
  int _smartShuffleNext() {
    // VARIÉTÉ : évite de rejouer un artiste entendu récemment (fini « toujours
    // le même chanteur »), avec du vrai hasard.
    final recentArts = <String>{};
    for (var i = max(0, index - 6); i <= index && i < queue.length; i++) {
      final a = '${queue[i]['artist']}'.toLowerCase();
      if (a.isNotEmpty) recentArts.add(a);
    }
    int best = -1; double bs = -1e9;
    final rnd = Random();
    for (var i = 0; i < queue.length; i++) {
      if (i == index) continue;
      final c = queue[i]; double s = rnd.nextDouble() * 10;
      final a = '${c['artist']}'.toLowerCase();
      if (a.isNotEmpty && recentArts.contains(a)) s -= 12;   // pénalise l'artiste récent
      if (s > bs) { bs = s; best = i; }
    }
    return best < 0 ? index : best;
  }

  Future<void> toggle() async {
    final j = _jam;
    // Si le Jam ne prend pas la commande (session perdue), on bascule QUAND MÊME en
    // local : un bouton qui ne fait rien est pire que pas de Jam du tout.
    if (j != null && await j.control(playing ? 'pause' : 'play')) return;
    if (playing) {
      _xfCancel();
      await _p.pause();
    } else if (track != null) {
      await _p.resume();
    }
  }

  Future<void> next({bool auto = false}) async {
    if (repeat == 2 && auto) { await _p.seek(Duration.zero); await _p.resume(); return; }
    final j = _jam;
    if (j != null) {
      // Fin de titre : seul l'hôte enchaîne (et prolonge la file si besoin) — sinon les
      // deux appareils avanceraient et on sauterait un titre sur deux.
      if (auto && !j.isHost) return;
      if (index + 1 >= queue.length && !radioOff) await _extendRadio();
      if (await j.control('next')) return;   // sinon : on enchaîne en local (ci-dessous)
    }
    if (queue.isEmpty) return;
    // apprentissage : « suivant » manuel → _load() remonte le temps réellement écouté (zapping immédiat / écoute longue).
    if (!auto) _nextReason = 'next';
    int n = shuffle ? _smartShuffleNext() : index + 1;
    if (n >= queue.length) {
      if (repeat == 1) {
        n = 0;
      } else if (!radioOff) {                    // radio : on étend la file puis on avance
        await _extendRadio();
        if (index + 1 < queue.length) { index += 1; await _load(); } else { await _p.pause(); }
        return;
      } else { await _p.pause(); return; }
    }
    index = n;
    await _load();
  }

  Future<void> prev() async {
    final j = _jam;
    if (j != null) {
      final done = position.inSeconds > 3
          ? await j.control('seek', positionMs: 0)
          : await j.control('prev');
      if (done) return;
    }
    if (position.inSeconds > 3) { await _p.seek(Duration.zero); return; }
    if (queue.isEmpty) return;
    _nextReason = '';
    index = max(0, index - 1);
    await _load(forward: false);
  }

  Future<void> seek(Duration d) async {
    await _p.seek(d);                  // retour immédiat pour celui qui glisse
    position = d;
    positionN.value = d;
    notifyListeners();   // resynchronise la MediaSession (lock-screen) après un saut
    final j = _jam;
    if (j != null) await j.control('seek', positionMs: d.inMilliseconds);
  }
  void setShuffle(bool v) { shuffle = v; notifyListeners(); }
  void cycleRepeat() { repeat = (repeat + 1) % 3; notifyListeners(); }

  // ── Minuteur de sommeil : coupe la lecture après `d`, ou à la FIN du titre en cours. ──
  void setSleepTimer(Duration? d, {bool endOfTrack = false}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    sleepEndOfTrack = endOfTrack;
    if (endOfTrack) { sleepAt = null; notifyListeners(); return; }
    if (d == null) { sleepAt = null; notifyListeners(); return; }   // annulé
    sleepAt = DateTime.now().add(d);
    _sleepTimer = Timer(d, () { pauseMedia(); sleepAt = null; _sleepTimer = null; notifyListeners(); });
    notifyListeners();
  }

  void cancelSleepTimer() => setSleepTimer(null);

  // ── File d'attente : réordonner (glisser-déposer) + retirer un titre ─────────
  void reorderQueue(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= queue.length) return;
    if (newIndex > oldIndex) newIndex -= 1;   // convention ReorderableListView
    if (newIndex < 0) newIndex = 0;
    if (newIndex >= queue.length) newIndex = queue.length - 1;
    final item = queue.removeAt(oldIndex);
    queue.insert(newIndex, item);
    // garde l'index du titre EN COURS cohérent
    if (oldIndex == index) {
      index = newIndex;
    } else if (oldIndex < index && newIndex >= index) {
      index -= 1;
    } else if (oldIndex > index && newIndex <= index) {
      index += 1;
    }
    notifyListeners();
  }

  void removeFromQueue(int i) {
    if (i < 0 || i >= queue.length || i == index) return;   // jamais le titre en cours
    queue.removeAt(i);
    if (i < index) index -= 1;
    notifyListeners();
  }

  Future<void> stop() async {
    _sleepTimer?.cancel(); _sleepTimer = null; sleepAt = null; sleepEndOfTrack = false;
    _xfCancel();
    await _p.stop();
    track = null; queue = []; index = -1; playing = false;
    _resetLyrics();
    hasTrackN.value = false; currentIdN.value = '';
    positionN.value = Duration.zero; lrcIndexN.value = -1;
    notifyListeners();
  }

  /// Lance un des mix du serveur (mix du jour, découvertes…) — voiture et réveil.
  /// Un compte sans historique n'a pas de mix du jour : on retombe sur les découvertes.
  Future<void> playMix(String kind) async {
    final api = _api;
    if (api == null) return;
    var rows = await api.musicMix(kind);
    if (rows.isEmpty && kind != 'discover') rows = await api.musicMix('discover');
    if (rows.isNotEmpty) await play(rows, 0);
  }

  // ── Paroles synchronisées ───────────────────────────────────────────────────
  Future<void> _loadLyrics() async {
    final t = track;
    if (t == null) { _resetLyrics(); notifyListeners(); return; }
    final request = _lyricsRequest;
    // Titre LOCAL : paroles EMBARQUÉES via le résolveur natif. Synchronisées (.lrc/USLT
    // horodatées) → karaoké ; sinon texte simple affiché en statique (plainLyrics).
    if (t['local'] == true) {
      String? raw;
      try { raw = localLyricsResolver != null ? await localLyricsResolver!(t) : null; }
      catch (_) { if (track == t && request == _lyricsRequest) { lyricsError = true; } }
      if (track != t || request != _lyricsRequest) return;
      if (raw != null && raw.trim().isNotEmpty) {
        final parsed = _parseLrc(raw);
        if (parsed.isNotEmpty) { lrc = parsed; lyricsData = MusicLyricsData(lrc: raw, synced: true, source: 'local'); }
        else { plainLyrics = raw.trim(); lyricsData = MusicLyricsData(plain: plainLyrics, source: 'local'); }
      }
      lyricsLoading = false; lyricsRevisionN.value++; _updateLrc();
      notifyListeners();
      return;
    }
    final began = DateTime.now();
    var failures = 0;
    Future<void> fetch() async {
      if (track != t || request != _lyricsRequest || _api == null) return;
      try {
        final raw = await _api!.musicLyricsData('${t['id']}');
        if (track != t || request != _lyricsRequest) return;
        final data = MusicLyricsData.fromJson(raw);
        // Une réponse provisoire vide ne retire pas des paroles déjà disponibles.
        final keep = data.isEmpty && !lyricsData.isEmpty && data.pending;
        if (!keep) {
          lyricsData = data;
          lrc = data.synced ? data.lines.where((l) => l['t'] is num && l['role'] != 'background')
              .map((l) => LrcLine((l['t'] as num).toDouble(), l['text'] as String)).toList() : [];
          if (lrc.isEmpty && data.synced) lrc = _parseLrc(data.lrc);
          lrc.sort((a, b) => a.t.compareTo(b.t));
          plainLyrics = data.synced ? '' : data.plain.isNotEmpty ? data.plain : data.lines.map((l) => l['text']).join('\n');
        }
        lyricsLoading = false; lyricsError = false; failures = 0;
        lyricsRevisionN.value++; _updateLrc(); notifyListeners();
        if (data.pending && DateTime.now().difference(began) < const Duration(minutes: 10)) {
          _lyricsRetry = Timer(Duration(seconds: data.retryAfter), fetch);
        }
      } catch (_) {
        if (track != t || request != _lyricsRequest) return;
        lyricsLoading = false; lyricsError = true; lyricsRevisionN.value++; notifyListeners();
        if (++failures <= 3) _lyricsRetry = Timer(Duration(seconds: failures * 5), fetch);
      }
    }
    await fetch();
  }

  Future<void> retryLyrics() async {
    if (track == null) return;
    _lyricsRetry?.cancel(); _lyricsRequest++; lyricsLoading = true; lyricsError = false;
    lyricsRevisionN.value++;
    await _loadLyrics();
  }

  void _updateLrc() {
    if (lrc.isEmpty) return;
    final cur = position.inMilliseconds / 1000.0;
    int idx = -1;
    for (var i = 0; i < lrc.length; i++) {
      if (lrc[i].t <= cur + 0.25) { idx = i; } else { break; }
    }
    if (idx != lrcIndex) { lrcIndex = idx; lrcIndexN.value = idx; }
  }

  List<LrcLine> _parseLrc(String txt) {
    final out = <LrcLine>[];
    final re = RegExp(r'\[(\d+):(\d+)(?:[.:](\d+))?\]');
    for (final line in txt.split(RegExp(r'\r?\n'))) {
      final matches = re.allMatches(line).toList();
      if (matches.isEmpty) continue;
      final text = line.replaceAll(re, '').trim();
      for (final m in matches) {
        final mm = int.tryParse(m.group(1) ?? '0') ?? 0;
        final ss = int.tryParse(m.group(2) ?? '0') ?? 0;
        final fr = m.group(3);
        final frac = fr != null ? (int.tryParse(fr.padRight(3, '0').substring(0, 3)) ?? 0) / 1000.0 : 0.0;
        out.add(LrcLine(mm * 60 + ss + frac, text));
      }
    }
    out.sort((a, b) => a.t.compareTo(b.t));
    return out;
  }
}
