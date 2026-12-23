import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_chrome_cast/flutter_chrome_cast.dart';
import 'package:permission_handler/permission_handler.dart';
import 'api.dart';
import 'i18n.dart';
import 'theme.dart';
import 'widgets.dart' show CvFocusable;

bool _castInited = false;

/// Lecture/pause du téléviseur (pour piloter le téléphone en TÉLÉCOMMANDE).
Stream<bool> get castPlayingStream =>
    GoogleCastRemoteMediaClient.instance.mediaStatusStream
        .map((s) => s?.playerState == CastMediaPlayerState.playing);

/// Position de lecture sur le téléviseur (0 = début du flux diffusé).
Stream<Duration> get castPositionStream =>
    GoogleCastRemoteMediaClient.instance.playerPositionStream;

/// Vrai tant qu'une session Cast est active (→ déconnexion = on quitte le mode télécommande).
Stream<bool> get castConnectedStream =>
    GoogleCastSessionManager.instance.currentSessionStream.map((s) => s != null);

bool get castConnected => GoogleCastSessionManager.instance.currentSession != null;

Future<void> castPlay()  async { try { await GoogleCastRemoteMediaClient.instance.play();  } catch (_) {} }
Future<void> castPause() async { try { await GoogleCastRemoteMediaClient.instance.pause(); } catch (_) {} }
Future<void> castSeekTo(Duration d) async {
  try { await GoogleCastRemoteMediaClient.instance.seek(GoogleCastMediaSeekOption(position: d)); } catch (_) {}
}
Future<void> castStop() async { try { await GoogleCastSessionManager.instance.endSession(); } catch (_) {} }

/// Contrôleur de DIFFUSION GLOBAL (singleton) — l'état « je caste » persiste dans TOUTE
/// l'app (barre globale + écran de contrôle), même quand on quitte le lecteur. Façon Plex.
class CastController extends ChangeNotifier {
  CastController._();
  static final CastController instance = CastController._();

  bool casting = false;
  // « Armé » = l'utilisateur a EXPLICITEMENT demandé à diffuser (connexion via le
  // sélecteur, ou diffusion active). Un film lancé ensuite se diffuse. Sans ce drapeau,
  // une session Chromecast fantôme (non fermée) détournait la lecture locale → « la TV
  // charge puis rien / reste connecté ». On ne détourne QUE si armed == true.
  bool armed = false;
  String device = '';
  String title = '';
  String image = '';
  bool playing = false;
  int startAbs = 0;   // position absolue (s) où la diffusion a commencé
  int position = 0;   // position (s) DANS le flux diffusé (0 = startAbs)
  int total = 0;      // durée totale du média (s), 0 = inconnue
  // Position ABSOLUE affichée pendant qu'on glisse le curseur ou qu'un rechargement est en
  // attente (null = on affiche la position réelle du téléviseur).
  int? scrubAbs;

  StreamSubscription? _playSub, _posSub, _connSub, _armSub;
  final Map<String, String> _diagnostics = {};
  String? _castDeviceId;

  /// Diagnostic lisible (gardé en français = clé, traduit à l'affichage).
  String? diagnosticFor(GoogleCastDevice target) {
    final d = _diagnostics[target.deviceID] ??
        (!target.isOnLocalNetwork ? 'Appareil signalé hors du réseau local' : null);
    return d == null ? null : tr(d);
  }

  void _updateDiagnostic(String? id, String message) {
    if (id == null || id.isEmpty || _diagnostics[id] == message) return;
    _diagnostics.remove(id);
    _diagnostics[id] = message;
    if (_diagnostics.length > 20) _diagnostics.remove(_diagnostics.keys.first);
    notifyListeners();
  }
  // Fabrique d'URL « flux qui COMMENCE à `abs` » (PLAY-17). Le Cast diffuse un flux compat
  // transcodé (fMP4 non seekable) : un seek natif en arrière ou loin en avant échoue ou
  // repart du début → on RECHARGE le flux à la bonne position. null = média seekable (ou
  // appelant ancien) → seek natif comme avant.
  String Function(int abs)? _urlAt;
  Timer? _seekTimer;        // anti-rebond des rechargements (glisser, ±10 s en rafale)
  int? _pendingAbs;         // cible du rechargement en attente
  // Juste après un (re)chargement, le récepteur envoie encore quelques positions de
  // L'ANCIEN flux : on les ignore pour ne pas faire sauter la barre.
  DateTime _ignorePosUntil = DateTime.fromMillisecondsSinceEpoch(0);

  int get absPos => startAbs + position;
  /// Position de référence pour un saut relatif (±10 s) : la cible en attente d'abord,
  /// pour que les appuis en rafale se cumulent au lieu de repartir de la position réelle.
  int get targetAbs => _pendingAbs ?? scrubAbs ?? absPos;
  bool get connected => GoogleCastSessionManager.instance.currentSession != null;

  /// Diffuse un média (connecte `device` d'abord s'il est fourni). true si OK.
  /// [urlAt] : fabrique l'URL d'un flux qui démarre à une position absolue (seek par
  /// rechargement sur un flux non seekable, PLAY-17).
  Future<bool> castMedia({
    GoogleCastDevice? device,
    required String url,
    required String title,
    required int startAbs,
    required int total,
    String image = '',
    String Function(int abs)? urlAt,
  }) async {
    final targetId = device?.deviceID ?? GoogleCastSessionManager.instance.currentSession?.device?.deviceID;
    var connectedTarget = device == null;
    try {
      if (device != null) {
        _updateDiagnostic(targetId, 'Connexion en cours');
        await GoogleCastSessionManager.instance.startSessionWithDevice(device);
        connectedTarget = true;
      }
      _castDeviceId = targetId;
      _updateDiagnostic(targetId, 'Récepteur connecté · chargement du film');
      _seekTimer?.cancel();
      _pendingAbs = null;
      await _loadCastMedia(url, title, image: image);
      _ignorePosUntil = DateTime.now().add(const Duration(milliseconds: 1500));
      this.device = device?.friendlyName
          ?? GoogleCastSessionManager.instance.currentSession?.device?.friendlyName
          ?? this.device;
      this.title = title;
      this.image = image;
      this.startAbs = startAbs;
      this.total = total;
      _urlAt = urlAt;
      scrubAbs = null;
      _listen();
      casting = true; armed = true; playing = true; position = 0;
      notifyListeners();
      return true;
    } catch (_) {
      _updateDiagnostic(targetId, connectedTarget
          ? 'Chargement refusé par le récepteur · accès au flux ou format à vérifier'
          : 'Connexion au récepteur en échec');
      return false;
    }
  }

  /// CONNEXION SEULE (depuis le sélecteur, sans média) : on « arme » la diffusion pour
  /// que le prochain film lancé se diffuse. Si la session tombe, on se désarme tout seul.
  void armConnect(String deviceName) {
    armed = true;
    device = deviceName;
    _armSub?.cancel();
    _armSub = castConnectedStream.listen((c) {
      if (!c && !casting) { armed = false; device = ''; notifyListeners(); }
    });
    notifyListeners();
  }

  void _listen() {
    _armSub?.cancel();
    _playSub?.cancel(); _posSub?.cancel(); _connSub?.cancel();
    _playSub = GoogleCastRemoteMediaClient.instance.mediaStatusStream.listen((status) {
      final state = status?.playerState;
      playing = state == CastMediaPlayerState.playing;
      final message = status?.idleReason == GoogleCastMediaIdleReason.error
          ? 'Lecture en erreur côté récepteur · débit, accès au flux ou format à vérifier'
          : switch (state) {
              CastMediaPlayerState.playing => 'Lecture en cours',
              CastMediaPlayerState.paused => 'Lecture en pause',
              CastMediaPlayerState.loading => 'Récepteur connecté · chargement du film',
              CastMediaPlayerState.buffering => 'Le récepteur attend des données · tampon vide',
              CastMediaPlayerState.idle => 'Récepteur connecté · en attente d’un média',
              _ => null,
            };
      if (message != null) _updateDiagnostic(_castDeviceId, message);
      notifyListeners();
    });
    _posSub  = castPositionStream.listen((d) {
      if (DateTime.now().isBefore(_ignorePosUntil)) return;
      position = d.inSeconds;
      notifyListeners();
    });
    _connSub = castConnectedStream.listen((c) {
      if (!c) {
        _updateDiagnostic(_castDeviceId, 'Récepteur déconnecté');
        _cleanup();
      }
    });
  }

  Future<void> togglePlay() => playing ? castPause() : castPlay();

  /// Déplacement du curseur, en position ABSOLUE (affichage seulement ; le seek part au
  /// relâchement via [seekAbs]).
  void scrubTo(int abs) {
    scrubAbs = _clampAbs(abs);
    notifyListeners();
  }

  int _clampAbs(int abs) => abs < 0 ? 0 : (total > 0 && abs > total ? total : abs);

  /// Seek NATIF dans le flux diffusé ([sec] = position DANS le flux, 0 = startAbs).
  /// Fiable seulement sur un média seekable : pour une position absolue, passer par
  /// [seekAbs], qui recharge le flux quand il le faut.
  Future<void> seekInStream(int sec) =>
      castSeekTo(Duration(seconds: sec < 0 ? 0 : (total > 0 && sec > total ? total : sec)));

  /// Va à la position ABSOLUE [abs] du média (curseur, ±10 s) — PLAY-17.
  ///  · petit saut EN AVANT (0 à 20 s) : seek natif, le récepteur l'a en général en tampon ;
  ///  · sinon, sur un flux transcodé non seekable (fabrique [urlAt] connue) : on RECHARGE
  ///    le flux à cette position (anti-rebond 400 ms pour les glissers / rafales de ±10 s) ;
  ///  · sans fabrique (média seekable / ancien appelant) : seek natif.
  Future<void> seekAbs(int abs) async {
    abs = _clampAbs(abs);
    final urlAt = _urlAt;
    final delta = abs - absPos;
    if (urlAt == null || (_pendingAbs == null && delta >= 0 && delta <= 20)) {
      _seekTimer?.cancel();
      _pendingAbs = null;
      scrubAbs = null;
      notifyListeners();
      await seekInStream(abs - startAbs);
      return;
    }
    _pendingAbs = abs;
    scrubAbs = abs;             // la barre montre tout de suite la cible
    notifyListeners();
    _seekTimer?.cancel();
    _seekTimer = Timer(const Duration(milliseconds: 400), () async {
      final target = _pendingAbs;
      if (target == null || !casting) return;
      try {
        await _loadCastMedia(urlAt(target), title, image: image);
        // Une autre cible a pu être demandée pendant le chargement : elle relancera.
        if (_pendingAbs != target || !casting) return;
        startAbs = target;
        position = 0;
        playing = true;
        _ignorePosUntil = DateTime.now().add(const Duration(milliseconds: 1500));
      } catch (_) {
        // Échec du rechargement : la barre revient à la position réelle.
      }
      if (_pendingAbs == target) {
        _pendingAbs = null;
        scrubAbs = null;
      }
      notifyListeners();
    });
  }

  Future<void> stopCasting() async { await castStop(); _cleanup(); }

  void _cleanup() {
    _playSub?.cancel(); _posSub?.cancel(); _connSub?.cancel(); _armSub?.cancel();
    _playSub = _posSub = _connSub = _armSub = null;
    _seekTimer?.cancel(); _seekTimer = null;
    _pendingAbs = null; scrubAbs = null; _urlAt = null;
    casting = false; armed = false; device = ''; title = ''; image = ''; playing = false;
    position = 0; startAbs = 0; total = 0;
    notifyListeners();
  }
}

/// Initialise le contexte Cast (récepteur média par défaut). Sûr : try/catch.
Future<void> initCast() async {
  if (_castInited) return;
  try {
    const appId = GoogleCastDiscoveryCriteria.kDefaultApplicationId;
    final options = GoogleCastOptionsAndroid(
      appId: appId,
      stopCastingOnAppTerminated: false,
    );
    await GoogleCastContext.instance.setSharedInstanceWithOptions(options);
    _castInited = true;
  } catch (_) {
    // Cast indisponible (pas de Play Services, etc.) — l'app continue normalement.
  }
}

Future<void> _loadCastMedia(String url, String title, {String image = ''}) async {
  // Le Chromecast télécharge lui-même le flux, SANS notre en-tête X-Auth-Token : l'URL
  // doit porter le jeton `tk` (contrat C1), sinon le serveur la refuse hors LAN.
  url = Api.ensureTk(url);
  final media = GoogleCastMediaInformation(
    contentId: url,
    streamType: CastMediaStreamType.buffered,
    contentUrl: Uri.parse(url),
    // Playlist HLS (/api/hls, sans extension .m3u8) : le récepteur doit le savoir.
    contentType: url.contains('/api/hls') ? 'application/x-mpegurl' : 'video/mp4',
    metadata: GoogleCastMovieMediaMetadata(
      title: title,
      // image affichée sur le téléviseur (logo/affiche) — sinon écran vide « pas de logo ».
      images: image.isEmpty ? null : [GoogleCastImage(url: Uri.parse(image), height: 720, width: 1280)],
    ),
  );
  await GoogleCastRemoteMediaClient.instance.loadMedia(media);
}

/// Toast en VERRE (façon demandes de films) — remplace les vilaines boîtes blanches.
void castToast(BuildContext context, String message) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(
    behavior: SnackBarBehavior.floating,
    backgroundColor: Colors.transparent,
    elevation: 0,
    padding: EdgeInsets.zero,
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 22),
    duration: const Duration(seconds: 3),
    content: ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: GlassBlur(sigma: 26,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                colors: [Colors.white.withValues(alpha: 0.16), const Color(0xFF0A1018).withValues(alpha: 0.55)]),
            borderRadius: BorderRadius.circular(16),
            border: const Border.fromBorderSide(BorderSide(color: Color(0x33FFFFFF))),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.cast_connected_rounded, color: CV.accent, size: 20),
            const SizedBox(width: 10),
            Flexible(child: Text(message, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13.5))),
          ]),
        ),
      ),
    ),
  ));
}

/// Affiche le sélecteur d'appareils Cast.
/// - `url` vide  → CONNEXION SEULE (le prochain film lancé se diffusera dessus).
/// - `url` fourni → diffuse ce média ; `onStarted(device)` appelé au démarrage.
void showCastPicker(BuildContext context, {
  String url = '',
  String title = '',
  int startAbs = 0,
  int total = 0,
  String image = '',
  String Function(int abs)? urlAt,   // flux non seekable : seek = rechargement (PLAY-17)
  void Function(String device)? onStarted,
}) {
  initCast();
  // Android 13+ : la découverte Chromecast (mDNS) EXIGE la permission « appareils à proximité ».
  // Sans elle → « recherche d'appareil » à l'infini. On la demande PUIS on lance la découverte.
  () async {
    try { await Permission.nearbyWifiDevices.request(); } catch (_) {}
    try { GoogleCastDiscoveryManager.instance.startDiscovery(); } catch (_) {}
  }();
  showModalBottomSheet(
    context: context,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.3),
    builder: (ctx) {
      return ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        child: GlassBlur(sigma: 32,
          child: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                  colors: [Colors.white.withValues(alpha: 0.10), const Color(0xFF0A1018).withValues(alpha: 0.55)]),
              border: const Border(top: BorderSide(color: Color(0x4DFFFFFF), width: 1)),
            ),
            child: SafeArea(
              top: false,
              child: StreamBuilder<List<GoogleCastDevice>>(
                stream: GoogleCastDiscoveryManager.instance.devicesStream,
                builder: (c, snap) {
                  final devices = snap.data ?? const <GoogleCastDevice>[];
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 10),
                      Center(child: Container(width: 44, height: 4,
                          decoration: BoxDecoration(color: CV.text3, borderRadius: BorderRadius.circular(2)))),
                      Padding(
                        padding: const EdgeInsets.all(18),
                        child: Row(children: [
                          const Icon(Icons.cast, color: CV.accent),
                          const SizedBox(width: 10),
                          Text(tr('Diffuser sur…'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                        ]),
                      ),
                      if (devices.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 26),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              const SizedBox(width: 18, height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: CV.accent)),
                              const SizedBox(width: 12),
                              Text(tr("Recherche d'appareils Cast…"), style: const TextStyle(color: CV.text3)),
                            ]),
                            const SizedBox(height: 10),
                            Text(tr("Assure-toi que ta TV / ton Chromecast est allumé et sur le MÊME Wi-Fi,\net autorise « Appareils à proximité » si demandé."),
                                style: const TextStyle(color: CV.text3, fontSize: 12, height: 1.4)),
                          ]),
                        ),
                      ...devices.map((d) => ListenableBuilder(
                          listenable: CastController.instance,
                          builder: (context, _) => ListTile(
                            leading: const Icon(Icons.cast, color: CV.accent),
                            title: Text(d.friendlyName),
                            subtitle: Text([
                              if (d.modelName != null) d.modelName!,
                              CastController.instance.diagnosticFor(d) ?? tr('Disponible pour la connexion'),
                            ].join(' · '), style: const TextStyle(color: CV.text3)),
                            onTap: () async {
                              Navigator.of(ctx).pop();
                              try {
                                if (url.isEmpty) {
                                  // Connexion seule → un film lancé ensuite se diffusera.
                                  await GoogleCastSessionManager.instance.startSessionWithDevice(d);
                                  CastController.instance.armConnect(d.friendlyName);
                                  if (context.mounted) {
                                    castToast(context, tr('Connecté à {device} — lance un film pour diffuser', {'device': d.friendlyName}));
                                  }
                                } else {
                                  final ok = await CastController.instance.castMedia(
                                      device: d, url: url, title: title, startAbs: startAbs, total: total,
                                      image: image, urlAt: urlAt);
                                  if (ok) {
                                    onStarted?.call(d.friendlyName);
                                    if (context.mounted) castToast(context, tr('Diffusion sur {device}', {'device': d.friendlyName}));
                                  } else if (context.mounted) {
                                    castToast(context, tr('Diffusion impossible'));
                                  }
                                }
                              } catch (_) {
                                if (context.mounted) castToast(context, tr('Diffusion impossible'));
                              }
                            },
                          ))),
                      const SizedBox(height: 10),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
    },
  ).whenComplete(() => GoogleCastDiscoveryManager.instance.stopDiscovery());
}

String _fmtCast(int s) {
  if (s < 0) s = 0;
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  return h > 0
      ? '$h:${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}'
      : '$m:${sec.toString().padLeft(2, '0')}';
}

/// BARRE de diffusion GLOBALE (façon mini-lecteur) — visible dès qu'une diffusion est
/// active, sur tous les écrans. Tap → écran de contrôle plein écran.
class CastBar extends StatelessWidget {
  final double bottomGap;
  const CastBar({super.key, this.bottomGap = 0});

  @override
  Widget build(BuildContext context) {
    final cc = CastController.instance;
    return AnimatedBuilder(
      animation: cc,
      builder: (c, _) {
        if (!cc.casting) return const SizedBox.shrink();
        return Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, bottomGap),
          // Focalisable (télécommande TV) ; le ClipRRect reste À L'INTÉRIEUR pour ne pas
          // rogner l'anneau de focus.
          child: CvFocusable(
            onTap: () => Navigator.of(context).push(NowCastingScreen.route()),
            radius: 20,
            focusScale: 1.02,
            semanticLabel: tr('Diffusion en cours, ouvrir les contrôles'),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: GlassBlur(sigma: 32,
                child: Container(
                  height: 58,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                        colors: [CV.accent.withValues(alpha: 0.30), CV.accent.withValues(alpha: 0.12)]),
                    border: Border.all(color: CV.accent.withValues(alpha: 0.45)),
                    boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 26, offset: Offset(0, 10))],
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(children: [
                    const Icon(Icons.cast_connected_rounded, color: CV.accent, size: 26),
                    const SizedBox(width: 12),
                    Expanded(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(cc.title.isEmpty ? tr('Diffusion') : cc.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      Text(tr('sur {device}', {'device': cc.device}), maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: CV.text2, fontSize: 11)),
                    ])),
                    IconButton(iconSize: 30, visualDensity: VisualDensity.compact,
                        onPressed: cc.togglePlay,
                        icon: Icon(cc.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white)),
                  ]),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Écran de CONTRÔLE de diffusion plein écran (portrait) — pochette/icône, titre, barre de
/// progression, ⏮10s / lecture-pause / ⏭10s, et « Arrêter la diffusion » BIEN placé (SafeArea).
class NowCastingScreen extends StatelessWidget {
  const NowCastingScreen({super.key});

  static Route<void> route() => PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 340),
        pageBuilder: (c, a, b) => const NowCastingScreen(),
        transitionsBuilder: (c, a, b, child) => SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero)
              .animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
          child: child,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final cc = CastController.instance;
    return AnimatedBuilder(
      animation: cc,
      builder: (c, _) {
        if (!cc.casting) {
          WidgetsBinding.instance.addPostFrameCallback((_) => Navigator.of(context).maybePop());
          return const Scaffold(backgroundColor: CV.bg);
        }
        final playing = cc.playing;
        // Position ABSOLUE dans le média (le flux diffusé peut commencer au milieu du film :
        // startAbs). Avant, le curseur mélangeait position DANS le flux et durée totale.
        final shown = cc.scrubAbs ?? cc.absPos;
        final int pos = cc.total > 0 ? shown.clamp(0, cc.total).toInt() : shown;
        return Scaffold(
          backgroundColor: CV.bg,
          body: Stack(children: [
            // fond dégradé accent (ambiance diffusion)
            const Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
              begin: Alignment.topCenter, end: Alignment.bottomCenter,
              colors: [Color(0xFF10222E), CV.bg])))),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(children: [
                  // barre du haut
                  Row(children: [
                    IconButton(icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 30, color: Colors.white),
                        onPressed: () => Navigator.of(context).maybePop()),
                    const Spacer(),
                    Text(tr('DIFFUSION'), style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 1.6)),
                    const Spacer(),
                    const SizedBox(width: 48),
                  ]),
                  Expanded(
                    child: Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Container(
                          width: 160, height: 160,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: LinearGradient(colors: [CV.accent.withValues(alpha: 0.35), CV.accent.withValues(alpha: 0.12)]),
                            border: Border.all(color: CV.accent.withValues(alpha: 0.4)),
                          ),
                          child: const Icon(Icons.cast_connected_rounded, color: Colors.white, size: 72),
                        ),
                        const SizedBox(height: 28),
                        Text(cc.title, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 6),
                        Text(tr('Diffusion sur {device}', {'device': cc.device}), style: const TextStyle(color: CV.accent, fontSize: 13, fontWeight: FontWeight.w600)),
                      ]),
                    ),
                  ),
                  if (cc.total > 0) ...[
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                        activeTrackColor: CV.accent, inactiveTrackColor: Colors.white24, thumbColor: CV.accent,
                      ),
                      child: Slider(
                        value: pos.toDouble().clamp(0, cc.total.toDouble()),
                        max: cc.total.toDouble(),
                        onChanged: (v) => cc.scrubTo(v.round()),
                        onChangeEnd: (v) => cc.seekAbs(v.round()),
                      ),
                    ),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      Text(_fmtCast(pos), style: const TextStyle(color: CV.text2, fontSize: 12)),
                      Text(_fmtCast(cc.total), style: const TextStyle(color: CV.text2, fontSize: 12)),
                    ]),
                  ],
                  const SizedBox(height: 14),
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    IconButton(iconSize: 42, icon: const Icon(Icons.replay_10_rounded, color: Colors.white),
                        onPressed: () => cc.seekAbs(cc.targetAbs - 10)),
                    const SizedBox(width: 26),
                    // Lecture/pause : focalisable et focalisé d'office (télécommande TV).
                    CvFocusable(
                      onTap: cc.togglePlay,
                      autofocus: true,
                      radius: 39,
                      semanticLabel: playing ? tr('Pause') : tr('Lecture'),
                      child: Container(width: 78, height: 78,
                          decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white),
                          child: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.black, size: 46)),
                    ),
                    const SizedBox(width: 26),
                    IconButton(iconSize: 42, icon: const Icon(Icons.forward_10_rounded, color: Colors.white),
                        onPressed: () => cc.seekAbs(cc.targetAbs + 10)),
                  ]),
                  const SizedBox(height: 22),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () async { await cc.stopCasting(); if (context.mounted) Navigator.of(context).maybePop(); },
                      icon: const Icon(Icons.stop_rounded, color: Colors.white),
                      label: Text(tr('Arrêter la diffusion'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: Colors.white38),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ]),
              ),
            ),
          ]),
        );
      },
    );
  }
}
