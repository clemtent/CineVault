import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';

/// Lecteur VIDÉO MINIMISÉ global (façon mini-lecteur musique / Plex).
///
/// Quand on appuie sur Retour dans le lecteur plein écran, le lecteur lui « confie » son
/// contrôleur vidéo : la lecture CONTINUE dans une petite barre en bas pendant qu'on
/// navigue dans l'app. Toucher la barre ré-ouvre le plein écran à la MÊME position
/// (on recharge un lecteur neuf, ce qui est fiable pour les flux transcodés).
class VideoService extends ChangeNotifier {
  VideoService._();
  static final VideoService instance = VideoService._();

  /// Vrai tant qu'AU MOINS un lecteur VIDÉO PLEIN ÉCRAN (PlayerScreen) est monté. L'écran de
  /// veille (aerial TV) ne doit jamais s'afficher par-dessus un film qui joue. (Le mini-lecteur,
  /// lui, est couvert par `active`.) Compteur (pas un booléen) pour rester correct même si deux
  /// lecteurs se chevauchent une frame (agrandissement, enchaînement).
  static int _fsCount = 0;
  static bool get fullscreen => _fsCount > 0;
  static void enterFullscreen() => _fsCount++;
  static void exitFullscreen() { if (_fsCount > 0) _fsCount--; }

  VideoPlayerController? controller;
  // Reconstruit le plein écran en ADOPTANT le contrôleur déjà en lecture (reprise
  // instantanée, sans rechargement) à la position `startAt`.
  Widget Function(VideoPlayerController ctrl, int startAt)? _reopen;
  String title = '';
  bool _remux = false;
  int _total = 0;            // durée totale (s), 0 = inconnue
  double _estMs = 0;         // position absolue estimée (ms)
  DateTime _wall = DateTime.now();
  Timer? _ticker;
  // Sauvegarde de la progression PENDANT que le film tourne en mini-lecteur (sinon on
  // perdait tout le temps regardé en petit : la reprise revenait au moment où on avait
  // minimisé). Fourni par le lecteur plein écran, qui seul connaît l'API et le fichier.
  void Function(int absPos, int total)? _save;
  int _lastSaved = -1;

  bool get active => controller != null;
  bool get playing => controller?.value.isPlaying ?? false;
  int  get absPos => _estMs ~/ 1000;
  int  get total => _total;
  double get progress => _total > 0 ? (_estMs / (_total * 1000)).clamp(0.0, 1.0) : 0.0;

  /// Le lecteur plein écran confie son contrôleur (il a déjà retiré SON écouteur).
  void attach({
    required VideoPlayerController controller,
    required Widget Function(VideoPlayerController ctrl, int startAt) reopen,
    required String title,
    required bool remux,
    required int absPos,
    required int total,
    void Function(int absPos, int total)? save,
  }) {
    _disposeController();      // ferme un éventuel mini-lecteur précédent
    this.controller = controller;
    _reopen = reopen;
    this.title = title;
    _remux = remux;
    _total = total;
    _estMs = absPos * 1000.0;
    _save = save;
    _lastSaved = absPos;
    _wall = DateTime.now();
    controller.addListener(_onCtrl);
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
    notifyListeners();
  }

  void _onCtrl() => notifyListeners();

  void _tick() {
    final c = controller;
    if (c == null || !c.value.isInitialized) return;
    if (c.value.isPlaying && !c.value.isBuffering) {
      // Flux remux (mkv/avi → fMP4 « live ») : la position du contrôleur est figée → on
      // avance à l'horloge murale. Direct/local : on suit le contrôleur (position réelle).
      if (_remux) {
        _estMs += DateTime.now().difference(_wall).inMilliseconds;
      } else {
        _estMs = c.value.position.inMilliseconds.toDouble();
      }
    }
    _wall = DateTime.now();
    _maybeSave();
    notifyListeners();
  }

  // Progression sauvegardée toutes les ~10 s de lecture en mini-lecteur.
  void _maybeSave({bool force = false}) {
    final p = absPos;
    if (_save == null || p <= 0) return;
    if (!force && (p - _lastSaved).abs() < 10) return;
    _lastSaved = p;
    _save!(p, _total);
  }

  Future<void> togglePlay() async {
    final c = controller;
    if (c == null) return;
    if (c.value.isPlaying) {
      await c.pause();
    } else {
      await c.play();
    }
    notifyListeners();
  }

  /// Ré-ouvre le plein écran à la position courante en CONFIANT le contrôleur (déjà en
  /// lecture) au nouveau lecteur → reprise INSTANTANÉE, aucun rechargement.
  /// Renvoie le widget lecteur à pousser (ou null s'il n'y a rien).
  Widget? expand() {
    final builder = _reopen;
    final c = controller;
    final at = absPos;
    _maybeSave(force: true);
    _save = null;
    _reopen = null;
    _stopTicker();
    controller = null;             // on ne le possède plus (le nouveau lecteur l'adopte)
    if (c != null) c.removeListener(_onCtrl);
    notifyListeners();
    if (builder == null || c == null) {
      c?.dispose();
      return null;
    }
    return builder(c, at);
  }

  /// Ferme complètement le mini-lecteur (bouton ✕).
  Future<void> close() async {
    _maybeSave(force: true);   // on retient où on en était avant de tout fermer
    _save = null;
    _reopen = null;
    _stopTicker();
    _disposeController();
    notifyListeners();
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  void _disposeController() {
    final c = controller;
    controller = null;
    if (c != null) {
      c.removeListener(_onCtrl);
      c.pause();   // coupe le son tout de suite
      // On libère APRÈS la frame : le temps que le mini-lecteur se reconstruise sans son
      // VideoPlayer (contrôleur = null) → jamais de « contrôleur utilisé après dispose ».
      WidgetsBinding.instance.addPostFrameCallback((_) => c.dispose());
    }
  }
}
