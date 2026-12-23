import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'i18n.dart';
import 'invitations.dart';
import 'music_controller.dart';

/// JAM — écouter la musique À PLUSIEURS, en même temps.
///
/// Le téléphone et le web parlent au MÊME serveur (`jam.py`) : file partagée, lecture,
/// pause et saut de titre valent pour tout le monde. On ne transporte
/// aucun son : chaque appareil lit le même titre de son côté, on synchronise seulement
/// « quel titre, à quelle seconde, en lecture ou pas ».
///
/// Synchro par SONDAGE COURT (1 s) avec un curseur de version : quand rien ne bouge la
/// réponse fait quelques dizaines d'octets. C'est ce qui permet de tenir sans garder
/// une connexion ouverte en permanence (batterie, tunnel, 4G qui coupe).
class JamController extends ChangeNotifier {
  JamController._();
  static final JamController instance = JamController._();

  static const _pollEvery = Duration(seconds: 1);
  static const _tickEvery = Duration(seconds: 3);
  static const _driftMs = 1500;   // au-delà, on recale l'appareil sur le groupe

  Api? _api;
  String? _accountToken;
  bool active = false;
  bool isHost = false;
  Map<String, dynamic>? state;
  int v = 0;
  String? error;

  /// Vrai pendant qu'on applique l'état reçu : les commandes du lecteur ne doivent
  /// PAS repartir au serveur à ce moment-là (sinon boucle infinie).
  bool applying = false;

  int _pos = 0;
  int _posAt = 0;
  bool _playing = false;
  bool _booted = false;
  int _membershipRevision = 0;
  Timer? _pollTimer, _tickTimer;

  String get code => '${(state ?? const {})['code'] ?? ''}';
  String? get inviteUrl => state?['invite_url'] as String?;
  int get listeners => ((state ?? const {})['listeners'] as num?)?.toInt() ?? 0;
  List<Map<String, dynamic>> get members => (((state ?? const {})['members'] as List?) ?? const [])
      .map((e) => Map<String, dynamic>.from(e as Map)).toList();
  List<Map<String, dynamic>> get chat => (((state ?? const {})['chat'] as List?) ?? const [])
      .map((e) => Map<String, dynamic>.from(e as Map)).toList();

  void attach(Api api) {
    final changed = _api != null && _accountToken != api.token;
    _api = api;
    _accountToken = api.token;
    if (changed) {
      _membershipRevision++;
      _booted = false;
      if (active) _end(quiet: true);
    }
  }

  /// Racine du serveur — les photos de profil sont servies en chemin relatif.
  String get baseUrl => _api?.baseUrl ?? '';

  int get _nowMs => DateTime.now().millisecondsSinceEpoch;

  void _anchor(int posMs, bool playing) {
    _pos = posMs;
    _posAt = _nowMs;
    _playing = playing;
  }

  int get _want => _playing ? _pos + (_nowMs - _posAt) : _pos;

  // ── Boucle ────────────────────────────────────────────────────────────────
  void _startLoop() {
    _stopLoop();
    _pollTimer = Timer.periodic(_pollEvery, (_) => _poll());
    _tickTimer = Timer.periodic(_tickEvery, (_) => _tick());
  }

  void _stopLoop() {
    _pollTimer?.cancel(); _tickTimer?.cancel();
    _pollTimer = _tickTimer = null;
  }

  bool _polling = false;
  Future<void> _poll() async {
    final api = _api;
    if (_polling || api == null) return;
    final token = api.token;
    final revision = _membershipRevision;
    _polling = true;
    try {
      final r = await api.jamGet('state', query: {'v': '$v'});
      if (r['ok'] != true || !identical(_api, api) || token != api.token || revision != _membershipRevision) return;
      if (r['changed'] == false) {
        _anchor(((r['position_ms'] as num?) ?? 0).toInt(), r['playing'] == true);
        _sync();
        return;
      }
      final jam = r['jam'];
      if (jam is Map) {
        _apply(Map<String, dynamic>.from(jam));
      } else {
        _end();                                  // l'hôte a fermé / session expirée
      }
    } finally {
      _polling = false;
    }
  }

  /// Battement de cœur de l'HÔTE : sa lecture fait référence pour les autres.
  Future<void> _tick() async {
    if (!active || !isHost || _api == null) return;
    final m = MusicController.instance;
    if (m.track == null) return;
    // `v` = version qu'on a réellement appliquée. Si le serveur a bougé depuis (une
    // pause d'un autre participant, par exemple), notre rapport est périmé et il
    // l'ignorera — sinon on annulerait sa commande sans le savoir.
    await _api!.jamPost('tick', {
      'position_ms': m.position.inMilliseconds,
      'playing': m.playing,
      'idx': m.index,
      'v': v,
    });
  }

  // ── Appliquer l'état reçu ─────────────────────────────────────────────────
  void _apply(Map<String, dynamic> jam) {
    state = jam;
    active = true;
    isHost = jam['is_host'] == true;
    v = ((jam['v'] as num?) ?? 0).toInt();
    _anchor(((jam['position_ms'] as num?) ?? 0).toInt(), jam['playing'] == true);

    final m = MusicController.instance;
    applying = true;
    try {
      final q = ((jam['queue'] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final idx = ((jam['idx'] as num?) ?? -1).toInt();
      m.adoptJamQueue(q, idx);

    } catch (e) {
      debugPrint('[jam] lecteur : $e');   // un hoquet du lecteur ne casse pas la synchro
    } finally {
      applying = false;
    }
    _sync();
    notifyListeners();
  }

  /// Recalage : on ne touche à la lecture que si l'écart devient audible.
  void _sync() {
    if (!active) return;
    final m = MusicController.instance;
    if (m.track == null) return;
    if (_playing && !m.playing) m.resume();
    if (!_playing && m.playing) m.pauseMedia();
    final dur = m.duration.inMilliseconds;
    if (dur <= 0) return;
    final want = _want;
    if (want >= dur - 500) return;             // fin de titre : l'hôte va enchaîner
    if ((m.position.inMilliseconds - want).abs() > _driftMs) {
      m.seekRaw(Duration(milliseconds: want.clamp(0, dur - 500)));
    }
  }

  void _end({bool quiet = false}) {
    active = false; isHost = false; state = null; v = 0;
    _stopLoop();
    notifyListeners();
  }

  // ── Créer / rejoindre / quitter ───────────────────────────────────────────
  Future<bool> boot() async {
    final api = _api;
    if (api == null) return false;
    if (_booted) {
      if (active) { v = 0; await _poll(); }      // relance une synchro complète
      return active;
    }
    _booted = true;
    final token = api.token;
    final revision = _membershipRevision;
    final r = await api.jamGet('state', query: {'v': '0'});
    if (!identical(_api, api) || token != api.token || revision != _membershipRevision) return false;
    if (r['ok'] != true) _booted = false;
    final jam = r['jam'];
    if (jam is Map) { _startLoop(); _apply(Map<String, dynamic>.from(jam)); return true; }
    return false;
  }

  Future<bool> create() async {
    final api = _api;
    if (api == null) return false;
    final token = api.token;
    final revision = ++_membershipRevision;
    error = null;
    // ⚠️ On note ce qui joue AVANT d'appliquer l'état du Jam (qui arrive avec une file
    // vide et écraserait la file locale) — sinon lancer un Jam couperait la musique.
    final m = MusicController.instance;
    final hadQueue = m.queue.isNotEmpty && m.index >= 0
        ? List<Map<String, dynamic>>.from(m.queue) : null;
    final hadIdx = m.index;
    final hadAt = m.position.inMilliseconds;

    final r = await api.jamPost('create');
    if (!identical(_api, api) || token != api.token || revision != _membershipRevision) return false;
    if (r['ok'] != true || r['jam'] is! Map) {
      error = '${r['error'] ?? tr('Impossible de lancer le Jam.')}';
      notifyListeners();
      return false;
    }
    _startLoop();
    _apply(Map<String, dynamic>.from(r['jam'] as Map));
    // La musique en cours devient celle du Jam, à la seconde où on en était.
    if (hadQueue != null) {
      await setQueue(hadQueue, hadIdx);
      if (hadAt > 1500) await control('seek', positionMs: hadAt);
    }
    return true;
  }

  Future<bool> join(String rawCode) async {
    final api = _api;
    if (api == null) return false;
    final token = api.token;
    error = null;
    final invite = CvInvitation.fromInput(CvInvitationKind.jam, rawCode);
    if (invite == null) {
      error = tr('Entre un code Jam de six caractères ou un lien d’invitation Jam.');
      notifyListeners();
      return false;
    }
    final revision = ++_membershipRevision;
    final r = await api.jamPost('join', {'code': invite.code});
    if (!identical(_api, api) || token != api.token || revision != _membershipRevision) return false;
    if (r['ok'] != true || r['jam'] is! Map) {
      error = '${r['error'] ?? tr('Code invalide ou session terminée.')}';
      notifyListeners();
      return false;
    }
    _startLoop();
    _apply(Map<String, dynamic>.from(r['jam'] as Map));
    return true;
  }

  Future<void> leave() async {
    final revision = ++_membershipRevision;
    if (_api != null) await _api!.jamPost('leave');
    if (revision == _membershipRevision) _end(quiet: true);
  }

  // ── Commandes (appelées par MusicController) ──────────────────────────────
  void _consume(Map<String, dynamic> r) {
    final jam = r['jam'];
    if (jam is Map) _apply(Map<String, dynamic>.from(jam));
  }

  /// Renvoie FAUX si le serveur n'a pas pris la commande : l'appelant doit alors jouer
  /// normalement, en local. Sans ce retour, une session fantôme (serveur redémarré,
  /// réseau coupé) avalait la lecture en silence — le titre s'affichait mais rien ne
  /// sortait, et rien ne le rattrapait.
  Future<bool> setQueue(List<Map<String, dynamic>> tracks, int idx) async {
    if (_api == null) return false;
    final r = await _api!.jamPost('queue/set', {'tracks': tracks, 'idx': idx});
    if (r['jam'] is Map) { _consume(r); return true; }
    _handleDrop(r);
    return false;
  }

  /// Le serveur ne connaît plus cette session (404) → on sort du Jam proprement plutôt
  /// que de rester bloqué dans un état qui ne répond plus.
  void _handleDrop(Map<String, dynamic> r) {
    if (r.isEmpty || r['ok'] == false) {
      debugPrint('[jam] session perdue, retour en lecture normale');
      _end();
    }
  }

  Future<int> add(List<Map<String, dynamic>> tracks, {String mode = 'end'}) async {
    if (_api == null) return 0;
    final r = await _api!.jamPost('queue/add', {'tracks': tracks, 'mode': mode});
    _consume(r);
    return ((r['added'] as num?) ?? 0).toInt();
  }

  Future<void> remove(int index) async {
    if (_api == null) return;
    _consume(await _api!.jamPost('queue/remove', {'index': index}));
  }

  Future<void> clear() async {
    if (_api == null) return;
    _consume(await _api!.jamPost('queue/clear'));
  }

  /// Renvoie FAUX si la commande n'a pas été prise : l'appelant doit agir en local.
  Future<bool> control(String action, {int? positionMs, int? idx}) async {
    if (_api == null) return false;
    final body = <String, dynamic>{'action': action};
    if (positionMs != null) body['position_ms'] = positionMs < 0 ? 0 : positionMs;
    if (idx != null) body['idx'] = idx;
    final r = await _api!.jamPost('control', body);
    if (r['jam'] is Map) { _consume(r); return true; }
    _handleDrop(r);
    return false;
  }

  Future<void> sendChat(String text) async {
    if (_api == null || text.trim().isEmpty) return;
    _consume(await _api!.jamPost('chat', {'text': text.trim()}));
  }

  @override
  void dispose() {
    _stopLoop();
    super.dispose();
  }
}


/// Avatar d'un participant : sa VRAIE photo de profil si elle existe, sinon son
/// initiale sur sa couleur. Partagé par le panneau Jam et le bandeau de présence.
Widget jamMemberAvatar(Map<String, dynamic> m, double radius, String baseUrl) {
  final url = '${m['avatar'] ?? ''}';
  final color = Color(int.parse('${m['color'] ?? '#8b5cf6'}'.replaceFirst('#', '0xFF')));
  final initiale = Text('${m['name']}'.characters.first.toUpperCase(),
      style: TextStyle(fontSize: radius * 0.9, fontWeight: FontWeight.w900, color: Colors.white));
  if (url.isEmpty) return CircleAvatar(radius: radius, backgroundColor: color, child: initiale);
  return CircleAvatar(
    radius: radius,
    backgroundColor: color,
    child: ClipOval(
      child: CachedNetworkImage(
        imageUrl: url.startsWith('http') ? url : '$baseUrl$url',
        width: radius * 2, height: radius * 2, fit: BoxFit.cover,
        errorWidget: (a, b, c) => Center(child: initiale),   // photo cassée → initiale
        placeholder: (a, b) => Center(child: initiale),
      ),
    ),
  );
}
