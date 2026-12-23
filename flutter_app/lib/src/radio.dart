// CinéVault · radio.dart · RADIO EN DIRECT (contrats R2 · R3 · R4, design/CONTRATS_V3.md).
//
//  • RadioController : lecteur radio GLOBAL (singleton), comme MusicController pour la
//    musique. Une radio = un flux EN DIRECT : ni file, ni barre de temps ; lecture, pause,
//    arrêt. Il porte aussi l'annuaire (mis en mémoire), les radios ÉPINGLÉES à l'accueil
//    (3 au plus, par compte) et « ce qui joue » (/api/radio/now, toutes les 15 s pendant
//    l'écoute ; 45 s quand l'app est en arrière-plan, pour l'écran verrouillé).
//  • Moteur : lecteur NATIF (android/…/RadioEngine.kt, media3 ExoPlayer — contrat R4), plus
//    video_player : il lit le HLS (.m3u8 de Radio-Canada) comme les flux Icecast /
//    Shoutcast, envoie « Range: bytes=0- » aux serveurs StreamTheWorld (sans lui, CKOI,
//    98,5, Rouge, Énergie… coupaient toutes les 4 s), gère le focus audio (pause pendant un
//    appel, reprise après), met en pause quand le casque est débranché, garde le réseau
//    éveillé écran éteint, et DIT son vrai état et POURQUOI le son s'est coupé. Écran
//    éteint : la MediaSession (audio_handler.dart) garde le service au premier plan.
//  • Flux direct d'abord ; s'il ne se lit pas : le RELAIS du serveur (/api/radio/relay).
//    Coupure en cours d'écoute : reconnexion automatique (3 fois en 2 min au plus).
//  • Une seule source sonore : lancer une radio met la musique en pause et ferme un film
//    minimisé ; lancer une musique ARRÊTE la radio ; un film / un clip (qui appellent
//    MusicController.pauseMedia) la met en pause.
//  • RadioSpectrum ([RadioController.spectrum]) : les VRAIES bandes de fréquences du son
//    joué (FFT du moteur natif, ~30 images/s, calées sur ce qu'on entend), demandées
//    seulement tant qu'un visuel les écoute ; rien n'arrive → animation calme de secours.
//  • RadioLogo (logo officiel carré, repli = mot-marque « CKOI / 96.9 »), RadioEqualizer
//    (égaliseur 3 barres : graves, médiums, aigus du vrai son).
//  • Plein écran « En écoute » (contrat R3, screens/radio_fullscreen.dart) : zapping dans
//    la région de la radio ([zap], incontournables d'abord), minuterie de sommeil avec
//    fondu du volume ([setSleep]), « ce qui joue » relu à la demande ([refreshNow]).
//  • MusicGrabs : « Ajouter à ma musique » (contrat R4) = l'AUDIO du titre, cherché sur
//    YouTube et rangé dans la bibliothèque musique par le serveur (POST /api/music/grab,
//    suivi toutes les 2 s) — plus de demande de clip.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show EventChannel, MethodChannel, MissingPluginException;
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'design/cv_cards.dart' show cvStableHash;
import 'design/cv_components.dart';
import 'i18n.dart';
import 'music_controller.dart';
import 'theme.dart' show decodeCap;
import 'video_service.dart';

export 'api.dart' show RadioCatalog, RadioFacet, RadioHistoryItem, RadioLibraryTrack, RadioNow, RadioStation;

/// Couleur « #rrggbb » (accent d'une pochette ou d'un logo, contrat R3) ; null si illisible.
Color? radioAccent(String hex) {
  final String h = hex.trim().replaceFirst('#', '');
  if (h.length != 6) return null;
  final int? v = int.tryParse(h, radix: 16);
  return v == null ? null : Color.fromARGB(255, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF);
}

/// Étape de la lecture radio.
enum RadioPhase {
  /// Aucune radio choisie.
  idle,

  /// Connexion au flux (ou reconnexion après une coupure).
  connecting,

  /// Le son sort.
  playing,

  /// En pause (par l'utilisateur, ou coupée par le système : appel, autre appli).
  paused,

  /// Impossible de lire (flux mort, réseau) : « Réessayer ».
  error,
}

/// Une musique, une vidéo ou une radio joue déjà : la BO d'ambiance des fiches ne doit
/// pas démarrer par-dessus (elle prendrait le focus audio et couperait le son en silence).
bool appAudioBusy() => MusicController.instance.playing || RadioController.instance.engaged;

/// Lecteur radio global (voir l'en-tête du fichier).
class RadioController extends ChangeNotifier with WidgetsBindingObserver {
  RadioController._() {
    // Film, clip, playlist vidéo, commande à distance : tous passent par pauseMedia().
    MusicController.onYield = _yieldToOther;
    _musicWas = MusicController.instance.playing;
    MusicController.instance.addListener(_onMusic);
    WidgetsBinding.instance.addObserver(this);
  }

  static final RadioController instance = RadioController._();

  /// Radios épinglées à l'accueil : 3 au plus (contrat R2).
  static const int maxPins = 3;

  Api? _api;
  int? _uid;
  bool _restored = false;

  /// API attachée par les écrans (null tant qu'aucun ne l'a fait).
  Api? get api => _api;

  /// À appeler par les écrans (Radio, Accueil) avec l'API COURANTE (LAN ⇄ public) et le
  /// compte connecté (les épingles sont par compte).
  void attach(Api api, {int? uid}) {
    _api = api;
    if (uid != null && uid != _uid) {
      final bool switched = _uid != null;
      _uid = uid;
      _restored = false;
      if (switched) {
        _pinnedCache.clear();
        pinsLoaded = false;
        pinsN.value = const <String>[];
      }
    }
    if (!_restored) {
      _restored = true;
      unawaited(_restoreCache());
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ANNUAIRE
  // ═══════════════════════════════════════════════════════════════════════════

  /// Dernier annuaire reçu (null tant qu'aucun n'a été lu).
  final ValueNotifier<RadioCatalog?> catalogN = ValueNotifier<RadioCatalog?>(null);
  RadioCatalog? get catalog => catalogN.value;
  DateTime _catalogAt = DateTime.fromMillisecondsSinceEpoch(0);
  Future<RadioCatalog?>? _catalogLoading;

  /// Annuaire (gardé 30 min en mémoire ; `force` = relire). null = réseau KO (l'annuaire
  /// déjà connu reste dans [catalog]).
  Future<RadioCatalog?> loadCatalog({bool force = false}) {
    final RadioCatalog? c = catalog;
    if (!force &&
        c != null &&
        c.supported &&
        !c.building &&
        c.stations.isNotEmpty &&
        DateTime.now().difference(_catalogAt) < const Duration(minutes: 30)) {
      return Future<RadioCatalog?>.value(c);
    }
    return _catalogLoading ??= _fetchCatalog().whenComplete(() => _catalogLoading = null);
  }

  Future<RadioCatalog?> _fetchCatalog() async {
    final Api? a = _api;
    if (a == null) return null;
    final RadioCatalog? c = await a.radioStations();
    if (c == null) return null;
    _catalogAt = DateTime.now();
    catalogN.value = c;
    // Radios épinglées : fiche à jour dans la copie locale.
    if (c.stations.isNotEmpty) {
      for (final String id in pinsN.value) {
        final RadioStation? s = c.byId(id);
        if (s != null) _pinnedCache[id] = s;
      }
      _saveCache();
    }
    return c;
  }

  /// Fiche d'une radio : annuaire, sinon copie locale des épinglées, sinon celle qui joue.
  RadioStation? stationById(String id) =>
      catalog?.byId(id) ?? _pinnedCache[id] ?? (station?.id == id ? station : null);

  /// Logos en échec (404) : initiales tout de suite, sans redemander l'image.
  final Set<String> _logoFailed = <String>{};

  /// URL du logo de [s] ('' = inconnu ou déjà en échec → initiales).
  String logoUrl(RadioStation s) {
    final Api? a = _api;
    if (a == null || _logoFailed.contains(s.id)) return '';
    return a.radioLogoUrl(s);
  }

  void markLogoFailed(String id) => _logoFailed.add(id);

  // ═══════════════════════════════════════════════════════════════════════════
  // ÉPINGLES « TES RADIOS » (accueil)
  // ═══════════════════════════════════════════════════════════════════════════

  /// Identifiants épinglés, dans l'ordre (3 au plus).
  final ValueNotifier<List<String>> pinsN = ValueNotifier<List<String>>(const <String>[]);

  /// Le serveur a répondu au moins une fois (sinon : copie locale).
  bool pinsLoaded = false;
  final Map<String, RadioStation> _pinnedCache = <String, RadioStation>{};

  bool isPinned(String id) => pinsN.value.contains(id);

  /// Relit les épingles du compte. Route absente / réseau KO : on garde ce qu'on a.
  Future<void> loadPins() async {
    final Api? a = _api;
    if (a == null) return;
    final List<String>? p = await a.radioPins();
    if (p == null) return;
    pinsLoaded = true;
    _setPinsLocal(p);
  }

  void _setPinsLocal(List<String> p) {
    final List<String> v = List<String>.unmodifiable(p.take(maxPins));
    if (!listEquals(v, pinsN.value)) pinsN.value = v;
    _saveCache();
  }

  /// Enregistre les épingles (3 au plus, ordre gardé) : à l'écran TOUT DE SUITE, puis sur
  /// le serveur. Renvoie un message d'erreur (null = enregistré) ; en cas d'échec, les
  /// épingles d'avant reviennent.
  Future<String?> savePins(List<String> ids) async {
    final Api? a = _api;
    if (a == null) return tr('Serveur injoignable pour le moment.');
    final List<String> before = pinsN.value;
    final List<String> want = <String>[];
    for (final String id in ids) {
      if (id.isNotEmpty && !want.contains(id) && want.length < maxPins) want.add(id);
    }
    for (final String id in want) {
      final RadioStation? s = stationById(id);
      if (s != null) _pinnedCache[id] = s;
    }
    _setPinsLocal(want);
    final List<String>? r = await a.setRadioPins(want);
    if (r == null) {
      _setPinsLocal(before);
      return tr('Impossible d’enregistrer tes radios pour le moment.');
    }
    pinsLoaded = true;
    _setPinsLocal(r);
    return null;
  }

  // Copie LOCALE des épingles (par compte) : la rangée « Tes radios » de l'accueil
  // s'affiche dès le lancement, avant la réponse du serveur.
  String get _prefsKey => 'cv_radio_pins_v1_${_uid ?? 0}';

  Future<void> _restoreCache() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      final String? raw = p.getString(_prefsKey);
      if (raw == null) return;
      final dynamic j = jsonDecode(raw);
      if (j is! Map) return;
      for (final dynamic e in (j['stations'] is List ? j['stations'] as List : const <dynamic>[])) {
        if (e is Map) {
          final RadioStation s = RadioStation.fromJson(Map<String, dynamic>.from(e));
          if (s.id.isNotEmpty && s.stream.isNotEmpty) _pinnedCache[s.id] = s;
        }
      }
      final List<String> pins = <String>[
        for (final dynamic e in (j['pins'] is List ? j['pins'] as List : const <dynamic>[])) '$e',
      ];
      if (!pinsLoaded && pinsN.value.isEmpty && pins.isNotEmpty) {
        pinsN.value = List<String>.unmodifiable(pins.take(maxPins));
      }
    } catch (_) {}
  }

  void _saveCache() {
    final List<String> pins = pinsN.value;
    final List<Map<String, dynamic>> st = <Map<String, dynamic>>[
      for (final String id in pins)
        if (stationById(id) != null) stationById(id)!.toJson(),
    ];
    final String key = _prefsKey;
    unawaited(SharedPreferences.getInstance()
        .then((SharedPreferences p) => p.setString(key, jsonEncode(<String, dynamic>{'pins': pins, 'stations': st})))
        .catchError((Object _) => false));
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // LECTURE
  // ═══════════════════════════════════════════════════════════════════════════

  /// Radio choisie (en lecture, en pause ou en erreur) ; null = aucune.
  RadioStation? station;
  RadioPhase phase = RadioPhase.idle;

  /// Mise en mémoire tampon pendant l'écoute (réseau lent).
  bool buffering = false;

  /// Message à afficher quand [phase] vaut [RadioPhase.error].
  String? error;

  /// Ce qui joue sur [station] (null = inconnu).
  RadioNow? now;

  /// Lecture par le relais du serveur (l'URL directe ne passait pas).
  bool viaRelay = false;

  bool get active => station != null;
  bool get playing => phase == RadioPhase.playing;
  bool get connecting => phase == RadioPhase.connecting;

  /// Lecture voulue (en cours ou en connexion) : le bouton affiche « Pause ».
  bool get engaged => phase == RadioPhase.playing || phase == RadioPhase.connecting;
  bool isCurrent(String id) => station?.id == id;

  /// Moteur natif (RadioEngine.kt).
  final _RadioEngine _engine = _RadioEngine();

  /// Flux ouvert dans le moteur natif (0 = aucun) : ses événements portent ce numéro, ceux
  /// d'un flux précédent sont ignorés.
  int _session = 0;
  int _sessionSeq = 0;

  /// Ouverture en cours : finie par le premier état « prêt » (true), une erreur ou la fin
  /// du flux (false).
  Completer<bool>? _opening;

  /// Début d'une coupure par un appel / une notification (focus audio perdu un moment).
  DateTime? _suppressedAt;

  int _seq = 0;
  bool _claiming = false;
  bool _musicWas = false;
  final List<DateTime> _drops = <DateTime>[];
  Timer? _nowTimer;
  Timer? _extPause;
  Timer? _bufWatch;
  DateTime _nowAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _foreground = true;

  /// Le son s'est arrêté sans qu'on l'ait demandé (focus audio, ou flux tombé).
  bool _stoppedByOther = false;

  /// Bandes de fréquences RÉELLES du son joué (visualiseur, égaliseurs) : écouter cet
  /// objet les demande au moteur natif (voir [RadioSpectrum]).
  late final RadioSpectrum spectrum = RadioSpectrum._(_syncBands);
  bool _bandsOn = false;

  // Bandes voulues = un visuel écoute ET l'app est au premier plan (écran éteint : rien).
  void _syncBands() {
    final bool want = spectrum.wanted && _foreground;
    if (want == _bandsOn) return;
    _bandsOn = want;
    if (want) _engine.listen(_onEngine);
    unawaited(_engine.visualizer(want));
  }

  /// Canal natif (MainActivity.kt) : « une autre source a-t-elle le son ? ».
  static const MethodChannel _device = MethodChannel('cinevault/device');

  /// true = une autre appli joue / appel en cours ; false = personne ; null = inconnu
  /// (APK sans la méthode).
  Future<bool?> _audioBusy() async {
    try {
      return await _device.invokeMethod<bool>('audioBusy');
    } catch (_) {
      return null;
    }
  }

  /// Écoute [s] (se reconnecte au direct si c'était déjà elle, en pause). [settle] : délai
  /// avant la connexion (zapping) — un nouvel appel pendant ce délai l'annule, seule la
  /// dernière radio choisie se connecte.
  Future<void> play(RadioStation s, {Duration settle = Duration.zero}) async {
    final int seq = ++_seq;
    _drops.clear();
    _stoppedByOther = false;
    // La radio choisie s'affiche TOUT DE SUITE (zapping : l'appui suivant part d'elle).
    if (station?.id != s.id) {
      now = null;
      _nowAt = DateTime.fromMillisecondsSinceEpoch(0); // nouvelle station : « ce qui joue » tout de suite
    }
    station = s;
    phase = RadioPhase.connecting;
    buffering = false;
    error = null;
    notifyListeners();
    // Une seule source sonore : la musique se met en pause, un film minimisé se ferme
    // (sa position est sauvegardée).
    _claiming = true;
    try {
      await MusicController.instance.pauseMedia();
    } catch (_) {}
    _claiming = false;
    if (VideoService.instance.active) {
      try {
        await VideoService.instance.close();
      } catch (_) {}
    }
    if (seq != _seq) return;
    await _release();
    if (seq != _seq) return;
    if (settle > Duration.zero) {
      await Future<void>.delayed(settle);
      if (seq != _seq) return;
    }
    final bool ok = await _connect(s, seq);
    if (seq != _seq) return;
    if (!ok) {
      phase = RadioPhase.error;
      error = tr('Cette radio ne répond pas pour le moment.');
      notifyListeners();
    }
  }

  /// Écoute [s] ; si c'est déjà elle qui joue : pause.
  Future<void> toggleStation(RadioStation s) => (isCurrent(s.id) && engaged) ? pause() : play(s);

  Future<void> toggle() => engaged ? pause() : resume();

  /// Reprend la radio courante : on se RECONNECTE au direct (une radio en pause
  /// rejouerait sinon un vieux tampon, des minutes en retard).
  Future<void> resume() async {
    final RadioStation? s = station;
    if (s != null) await play(s);
  }

  /// Pause : le flux est libéré, la radio reste choisie (mini-lecteur, écran verrouillé).
  Future<void> pause() async {
    if (station == null) return;
    _seq++;
    _stoppedByOther = false;
    phase = RadioPhase.paused;
    buffering = false;
    notifyListeners();
    await _release();
  }

  /// Arrêt complet : plus de radio choisie (le mini-lecteur disparaît).
  Future<void> stop() async {
    if (station == null && _session == 0) return;
    _seq++;
    _stoppedByOther = false;
    _cancelSleepTimers();
    sleepAt = null;
    _volume = 1;
    station = null;
    now = null;
    phase = RadioPhase.idle;
    buffering = false;
    error = null;
    viaRelay = false;
    notifyListeners();
    await _release();
  }

  /// Flux direct puis relais du serveur (sauf HLS) ; [preferRelay] = le relais d'abord
  /// (reconnexion d'une radio qui ne passait que par lui).
  Future<bool> _connect(RadioStation s, int seq, {bool preferRelay = false}) async {
    final Api? a = _api;
    final List<(String, bool)> tries = <(String, bool)>[
      if (s.stream.isNotEmpty) (s.stream, false),
      if (!s.hls && a != null) (a.radioRelayUrl(s), true),
    ];
    if (preferRelay && tries.length > 1) tries.insert(0, tries.removeAt(1));
    for (final (String url, bool relay) in tries) {
      if (seq != _seq) return false;
      final Uri? uri = Uri.tryParse(url);
      if (uri == null || !uri.hasScheme) continue;
      if (await _open(url, hls: s.hls, seq: seq, timeout: Duration(seconds: relay ? 20 : 15))) {
        viaRelay = relay;
        return true;
      }
    }
    return false;
  }

  /// Ouvre [url] dans le moteur natif (au volume courant : fondu de la minuterie compris)
  /// et attend qu'il soit PRÊT. false = erreur, fin immédiate, délai dépassé ou radio
  /// changée entre-temps — le flux est alors refermé.
  Future<bool> _open(String url, {required bool hls, required int seq, required Duration timeout}) async {
    _engine.listen(_onEngine);
    final int sid = ++_sessionSeq;
    final Completer<bool> opened = Completer<bool>();
    // Numéro posé AVANT l'appel : les premiers événements de ce flux sont déjà les bons.
    _session = sid;
    _opening = opened;
    bool ok = await _engine.play(url, session: sid, hls: hls, volume: _volume);
    if (ok) ok = await opened.future.timeout(timeout, onTimeout: () => false);
    if (identical(_opening, opened)) _opening = null;
    if (ok && seq == _seq && _session == sid) return true;
    if (_session == sid) {
      _session = 0;
      unawaited(_engine.stop());
    }
    return false;
  }

  /// Coupe et libère le flux courant SANS l'attendre : une nouvelle connexion (autre
  /// station, reprise) ne patiente jamais derrière la fermeture de l'ancienne.
  Future<void> _release() async {
    _nowTimer?.cancel();
    _extPause?.cancel();
    _bufWatch?.cancel();
    _suppressedAt = null;
    spectrum._rest();
    final Completer<bool>? o = _opening;
    _opening = null;
    if (o != null && !o.isCompleted) o.complete(false);
    if (_session == 0) return;
    _session = 0;
    unawaited(_engine.stop());
  }

  // Événements du moteur natif (fil principal) : ceux d'un autre flux sont ignorés.
  void _onEngine(Map<dynamic, dynamic> e) {
    final Object? sid = e['s'];
    if (sid is! int || sid == 0 || sid != _session) return;
    switch (e['t']) {
      case 'bands':
        final Object? v = e['v'];
        if (v is Float64List) {
          spectrum._push(v);
        } else if (v is List) {
          spectrum._push(Float64List.fromList(<double>[for (final Object? x in v) x is num ? x.toDouble() : 0]));
        }
      case 'error':
        final Completer<bool>? o = _opening;
        if (o != null && !o.isCompleted) {
          _opening = null;
          o.complete(false); // _open referme ce flux et essaie l'adresse suivante (relais)
          return;
        }
        _dropped();
      case 'state':
        _onEngineState('${e['state']}', e['playing'] == true, '${e['why'] ?? ''}');
    }
  }

  // État du flux : buffering / ready / ended / idle ; [on] = le son sort ; [why] = pourquoi
  // il ne sort pas alors que le flux est prêt (voir RadioEngine.kt).
  void _onEngineState(String state, bool on, String why) {
    final Completer<bool>? o = _opening;
    if (o != null && !o.isCompleted) {
      if (state == 'ended') {
        _opening = null;
        o.complete(false);
        return;
      }
      if (state != 'ready') return; // connexion en cours
      _opening = null;
      o.complete(true);
    }
    switch (state) {
      case 'ended':
        _dropped(); // le serveur a fermé le flux : reconnexion
        return;
      case 'buffering':
        if (!buffering) {
          buffering = true;
          _bufWatch?.cancel();
          // Tampon qui ne se remplit plus (réseau perdu) : on reconnecte.
          _bufWatch = Timer(const Duration(seconds: 25), () {
            if (buffering && engaged) _dropped();
          });
          notifyListeners();
        }
        return;
      case 'ready':
        break;
      default:
        return; // idle : flux arrêté (par nous) ou en erreur (événement « error »)
    }
    if (buffering) {
      buffering = false;
      _bufWatch?.cancel();
      notifyListeners();
    }
    if (on) {
      _extPause?.cancel();
      final DateTime? cut = _suppressedAt;
      _suppressedAt = null;
      _stoppedByOther = false;
      // Fin d'une LONGUE coupure (appel) : le tampon a des minutes de retard → retour au
      // direct plutôt que de rejouer le passé.
      final RadioStation? s = station;
      if (cut != null && s != null && DateTime.now().difference(cut) > const Duration(seconds: 20)) {
        unawaited(play(s));
        return;
      }
      if (phase != RadioPhase.playing) {
        phase = RadioPhase.playing;
        error = null;
        notifyListeners();
        _refreshNowSoon();
      }
      return;
    }
    switch (why) {
      case 'focus': // une autre appli a pris le son pour de bon
      case 'noisy': // casque / écouteurs débranchés
        if (engaged || _stoppedByOther) unawaited(pause());
      case 'transient': // appel, notification, assistant : le moteur reprend seul ensuite
        _transientStop();
      default:
        // Son refusé sans raison claire (focus refusé au démarrage pendant un appel…) :
        // nos propres pauses libèrent le flux, leurs événements n'arrivent donc jamais ici.
        if (engaged) _unexpectedStop();
    }
  }

  // Appel, notification, assistant vocal : le son est coupé, le flux reste ouvert et
  // reprend tout seul quand le focus revient (retour au direct si la coupure a été longue).
  // Au-delà de 10 min, le flux est libéré : la reprise se fera d'un geste.
  void _transientStop() {
    _suppressedAt ??= DateTime.now();
    if (phase == RadioPhase.paused && _stoppedByOther) return;
    phase = RadioPhase.paused;
    _stoppedByOther = true;
    notifyListeners();
    _nowTimer?.cancel();
    _extPause?.cancel();
    final int seq = _seq;
    _extPause = Timer(const Duration(minutes: 10), () {
      if (seq == _seq && _stoppedByOther && phase == RadioPhase.paused) unawaited(_release());
    });
  }

  // Le son s'arrête sans raison connue (rare : le moteur dit d'habitude pourquoi). On
  // l'affiche en pause ; au bout de 6 s, si personne d'autre n'a le son, le flux est tombé
  // → reconnexion (même écran éteint) ; sinon on reste en pause sans lui voler le son, et
  // le flux est libéré après une minute.
  void _unexpectedStop() {
    phase = RadioPhase.paused;
    _stoppedByOther = true;
    notifyListeners();
    _nowTimer?.cancel();
    _extPause?.cancel();
    final int seq = _seq;
    _extPause = Timer(const Duration(seconds: 6), () async {
      if (seq != _seq || !_stoppedByOther || phase != RadioPhase.paused || _session == 0) return;
      final bool? busy = await _audioBusy();
      if (seq != _seq || !_stoppedByOther || phase != RadioPhase.paused) return;
      final RadioStation? s = station;
      if (s != null && (busy == false || (busy == null && _foreground))) {
        _detach();
        _reconnect(s);
        return;
      }
      _extPause = Timer(const Duration(minutes: 1), () {
        if (seq == _seq && _stoppedByOther && phase == RadioPhase.paused) unawaited(_release());
      });
    });
  }

  /// Libère le flux SANS attendre (flux tombé).
  void _detach() {
    _bufWatch?.cancel();
    _nowTimer?.cancel();
    _extPause?.cancel();
    buffering = false;
    _suppressedAt = null;
    spectrum._rest();
    if (_session != 0) {
      _session = 0;
      unawaited(_engine.stop());
    }
  }

  /// Flux coupé (erreur, fin du flux, tampon bloqué) : reconnexion, 3 fois en 2 min au plus.
  void _dropped() {
    final RadioStation? s = station;
    _detach();
    if (s == null) return;
    if (phase == RadioPhase.paused || phase == RadioPhase.idle || phase == RadioPhase.error) {
      notifyListeners();
      return;
    }
    _reconnect(s);
  }

  void _reconnect(RadioStation s) {
    _stoppedByOther = false;
    final DateTime t = DateTime.now();
    _drops.removeWhere((DateTime d) => t.difference(d) > const Duration(minutes: 2));
    if (_drops.length >= 3) {
      phase = RadioPhase.error;
      error = tr('La radio coupe sans arrêt. Réessaie dans un instant.');
      notifyListeners();
      return;
    }
    _drops.add(t);
    phase = RadioPhase.connecting;
    notifyListeners();
    final int seq = ++_seq;
    final bool relay = viaRelay;
    Future<void>.delayed(const Duration(milliseconds: 1500), () async {
      if (seq != _seq || station?.id != s.id) return;
      final bool ok = await _connect(s, seq, preferRelay: relay);
      if (seq != _seq || ok) return;
      phase = RadioPhase.error;
      error = tr('La radio ne répond plus.');
      notifyListeners();
    });
  }

  // ── Une seule source sonore ────────────────────────────────────────────────
  // Un film, un clip ou une playlist vidéo va jouer (MusicController.pauseMedia) : pause.
  void _yieldToOther() {
    if (_claiming || station == null) return;
    if (engaged || _stoppedByOther) unawaited(pause());
  }

  // Une MUSIQUE démarre (transition « à l'arrêt → en lecture ») : la radio s'arrête.
  void _onMusic() {
    final bool p = MusicController.instance.playing;
    final bool started = p && !_musicWas;
    _musicWas = p;
    if (started && station != null && !_claiming) unawaited(stop());
  }

  // ── Ce qui joue ────────────────────────────────────────────────────────────
  void _refreshNowSoon() {
    if (DateTime.now().difference(_nowAt) > const Duration(seconds: 10)) {
      unawaited(_fetchNow());
    } else {
      _scheduleNow();
    }
  }

  void _scheduleNow() {
    _nowTimer?.cancel();
    final RadioStation? s = station;
    if (s == null || !s.hasNow || phase != RadioPhase.playing) return;
    _nowTimer = Timer(_foreground ? const Duration(seconds: 15) : const Duration(seconds: 45), _fetchNow);
  }

  Future<void> _fetchNow() async {
    final RadioStation? s = station;
    final Api? a = _api;
    if (s == null || a == null || !s.hasNow || phase != RadioPhase.playing) return;
    _nowAt = DateTime.now();
    final RadioNow? n = await a.radioNow(s.id);
    if (station?.id != s.id) return;
    if (n != null && !n.sameAs(now)) {
      now = n;
      notifyListeners();
    }
    _scheduleNow();
  }

  /// Relit « ce qui joue » tout de suite (plein écran : fin probable du morceau), au plus
  /// une fois toutes les 6 s.
  void refreshNow() {
    if (phase != RadioPhase.playing) return;
    if (DateTime.now().difference(_nowAt) < const Duration(seconds: 6)) return;
    unawaited(_fetchNow());
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ZAPPING (plein écran « En écoute »)
  // ═══════════════════════════════════════════════════════════════════════════

  /// Radios de la région de [s], dans l'ordre de l'écran Radio : les incontournables
  /// (`featured`) d'abord, puis l'ordre du serveur. [s] seule si l'annuaire est inconnu.
  List<RadioStation> regionOf(RadioStation s) {
    final List<RadioStation> r = <RadioStation>[
      for (final RadioStation x in catalog?.stations ?? const <RadioStation>[])
        if (x.region == s.region) x,
    ];
    if (r.isEmpty) return <RadioStation>[s];
    return <RadioStation>[...r.where((RadioStation x) => x.featured), ...r.where((RadioStation x) => !x.featured)];
  }

  /// Radio voisine de celle qui joue, dans sa région ([dir] = +1 suivante, −1
  /// précédente), en boucle. null = aucune autre radio.
  RadioStation? neighbor(int dir) {
    final RadioStation? s = station;
    if (s == null || dir == 0) return null;
    final List<RadioStation> list = regionOf(s);
    if (list.length < 2) return null;
    final int i = list.indexWhere((RadioStation x) => x.id == s.id);
    if (i < 0) return dir > 0 ? list.first : list.last;
    return list[(i + dir) % list.length];
  }

  /// Zappe vers la radio précédente / suivante de la région. La connexion part après un
  /// court délai : plusieurs appuis d'affilée ne connectent que la dernière radio.
  Future<void> zap(int dir) async {
    if (station == null) return;
    if (catalog == null) await loadCatalog();
    final RadioStation? next = neighbor(dir);
    if (next == null) return;
    await play(next, settle: const Duration(milliseconds: 450));
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // MINUTERIE DE SOMMEIL
  // ═══════════════════════════════════════════════════════════════════════════

  /// Fondu de fin : le son baisse doucement avant l'arrêt.
  static const Duration sleepFade = Duration(seconds: 10);

  /// Heure d'arrêt de la minuterie (null = aucune).
  DateTime? sleepAt;
  Timer? _sleepTimer;
  Timer? _fadeTimer;
  double _volume = 1;

  /// Temps restant avant l'arrêt (null = pas de minuterie).
  Duration? get sleepLeft {
    final DateTime? t = sleepAt;
    if (t == null) return null;
    final Duration d = t.difference(DateTime.now());
    return d.isNegative ? Duration.zero : d;
  }

  /// Minuterie : dans [d], le son baisse en fondu (~10 s) puis la radio se met en pause
  /// (elle reste choisie : on la reprend d'un geste).
  void setSleep(Duration d) {
    _cancelSleepTimers();
    _setVolume(1);
    sleepAt = DateTime.now().add(d);
    final Duration lead = d - sleepFade;
    _sleepTimer = Timer(lead.isNegative ? Duration.zero : lead, _startFade);
    notifyListeners();
  }

  /// Annule la minuterie (le volume revient tout de suite).
  void cancelSleep() {
    if (sleepAt == null) return;
    _cancelSleepTimers();
    sleepAt = null;
    _setVolume(1);
    notifyListeners();
  }

  void _cancelSleepTimers() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _fadeTimer?.cancel();
    _fadeTimer = null;
  }

  void _setVolume(double v) {
    _volume = v.clamp(0.0, 1.0);
    if (_session != 0) unawaited(_engine.setVolume(_volume));
  }

  void _startFade() {
    _fadeTimer?.cancel();
    _fadeTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      final DateTime? end = sleepAt;
      if (end == null) {
        _cancelSleepTimers();
        return;
      }
      final int left = end.difference(DateTime.now()).inMilliseconds;
      if (left <= 0) {
        _endSleep();
      } else {
        _setVolume(left / sleepFade.inMilliseconds);
      }
    });
  }

  // Échéance : pause, puis volume rétabli pour la prochaine écoute (le lecteur fondu est
  // déjà libéré par la pause : aucun sursaut de son).
  void _endSleep() {
    _cancelSleepTimers();
    sleepAt = null;
    if (engaged || _stoppedByOther) {
      unawaited(pause());
    } else {
      notifyListeners();
    }
    _volume = 1;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool fg = state == AppLifecycleState.resumed;
    if (fg == _foreground) return;
    _foreground = fg;
    _syncBands(); // app cachée / écran éteint : plus de bandes à calculer
    if (phase != RadioPhase.playing) return;
    if (fg) {
      _refreshNowSoon();
    } else {
      _scheduleNow();
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// MOTEUR NATIF (android/…/RadioEngine.kt) ET SPECTRE RÉEL
// ═══════════════════════════════════════════════════════════════════════════

/// Pont vers le lecteur radio natif. Ne lève jamais : sans moteur (autre plateforme,
/// tests), [play] renvoie false et le reste ne fait rien.
class _RadioEngine {
  static const MethodChannel _methods = MethodChannel('cinevault/radio');
  static const EventChannel _events = EventChannel('cinevault/radio_events');

  StreamSubscription<dynamic>? _sub;

  /// Le moteur n'existe que dans l'APK Android.
  static bool get _available => !kIsWeb && Platform.isAndroid;

  /// Écoute les événements du moteur (une fois pour toute la vie de l'app).
  void listen(void Function(Map<dynamic, dynamic> event) onEvent) {
    if (_sub != null || !_available) return;
    _sub = _events.receiveBroadcastStream().listen(
      (dynamic e) {
        if (e is Map) onEvent(e);
      },
      onError: (Object _) {},
    );
  }

  /// Ouvre [url] (flux [hls] ou non) sous le numéro [session] ; false = moteur absent ou
  /// refus immédiat.
  Future<bool> play(String url, {required int session, required bool hls, double volume = 1}) async {
    if (!_available) return false;
    try {
      await _methods.invokeMethod<Object?>('play', <String, Object?>{
        'url': url,
        'session': session,
        'hls': hls,
        'headers': const <String, String>{}, // agent HTTP honnête posé par le moteur
        'volume': volume,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _call(String method, [Map<String, Object?>? args]) async {
    if (!_available) return;
    try {
      await _methods.invokeMethod<Object?>(method, args);
    } on MissingPluginException {
      // APK plus ancien que ce code Dart : rien à faire.
    } catch (_) {}
  }

  Future<void> stop() => _call('stop');

  Future<void> setVolume(double v) => _call('setVolume', <String, Object?>{'volume': v});

  /// Bandes de fréquences voulues (ou non) : le moteur ne les calcule que sur demande.
  Future<void> visualizer(bool on) => _call('visualizer', <String, Object?>{'on': on});
}

/// Bandes de fréquences RÉELLES de la radio qui joue (contrat R4) : [count] valeurs 0..1,
/// des graves (index 0) aux aigus, calculées par le moteur natif sur le son décodé (FFT),
/// ~30 fois par seconde, calées sur ce qu'on ENTEND, × le volume (fondu de la minuterie).
/// En pause, elles retombent puis n'arrivent plus. Écouter cet objet (addListener, ou
/// `repaint:` d'un CustomPainter) = les DEMANDER : le moteur ne les calcule que tant qu'un
/// visuel écoute et que l'app est au premier plan. [fresh] faux (rien depuis 0,6 s : vieux
/// téléphone, format inattendu, pause) → les visuels reprennent leur animation calme.
class RadioSpectrum extends ChangeNotifier {
  RadioSpectrum._(this._onDemand);

  final VoidCallback _onDemand;

  /// Nombre de bandes.
  static const int count = 32;

  /// Dernières bandes reçues.
  Float64List bands = Float64List(count);

  final Stopwatch _clock = Stopwatch()..start();
  int _atMs = -100000;

  /// Des bandes sont arrivées il y a moins de 0,6 s.
  bool get fresh => _clock.elapsedMilliseconds - _atMs < 600;

  /// Au moins un visuel écoute.
  bool get wanted => hasListeners;

  /// Moyenne des bandes de [from] (inclus) à [to] (exclu).
  double mean(int from, int to) {
    final Float64List b = bands;
    final int a = from.clamp(0, b.length);
    final int z = to.clamp(a, b.length);
    if (z <= a) return 0;
    double s = 0;
    for (int i = a; i < z; i++) {
      s += b[i];
    }
    return s / (z - a);
  }

  void _push(Float64List v) {
    if (v.isEmpty) return;
    bands = v;
    _atMs = _clock.elapsedMilliseconds;
    notifyListeners();
  }

  /// Flux refermé (pause, autre radio) : plus rien de frais, les barres retombent.
  void _rest() {
    if (!fresh) return;
    bands = Float64List(count);
    _atMs = -100000;
    notifyListeners();
  }

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    scheduleMicrotask(_onDemand); // après la notification en cours, s'il y en a une
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    scheduleMicrotask(_onDemand);
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// « AJOUTER À MA MUSIQUE » (contrat R4) : l'AUDIO du titre, depuis YouTube
// ═══════════════════════════════════════════════════════════════════════════

/// Étape de l'ajout d'un titre entendu à la radio dans la bibliothèque musique.
enum MusicGrabStep {
  /// Rien demandé.
  idle,

  /// Demande envoyée, pas encore de réponse.
  starting,

  /// En file d'attente sur le serveur.
  queued,

  /// Recherche de l'audio officiel sur YouTube.
  searching,

  /// Téléchargement ([MusicGrabState.pct]).
  downloading,

  /// Conversion en M4A.
  converting,

  /// Étiquettes (titre, artiste, album, pochette), indexation.
  tagging,

  /// Dans la bibliothèque musique ([MusicGrabState.track]).
  done,

  /// Échec ([MusicGrabState.error]) : « Réessayer ».
  failed,

  /// Serveur pas encore mis à jour (route absente).
  outdated,
}

/// Où en est l'ajout d'UN titre.
@immutable
class MusicGrabState {
  const MusicGrabState(this.step, {this.pct = 0, this.track, this.error = ''});

  static const MusicGrabState none = MusicGrabState(MusicGrabStep.idle);

  final MusicGrabStep step;

  /// Avancement du téléchargement (0..100).
  final int pct;

  /// Le titre dans la bibliothèque musique (étape [MusicGrabStep.done]).
  final RadioLibraryTrack? track;

  /// Message d'échec (étapes failed / outdated).
  final String error;

  /// Demande en cours (bouton occupé).
  bool get busy => switch (step) {
        MusicGrabStep.starting ||
        MusicGrabStep.queued ||
        MusicGrabStep.searching ||
        MusicGrabStep.downloading ||
        MusicGrabStep.converting ||
        MusicGrabStep.tagging =>
          true,
        _ => false,
      };

  bool get done => step == MusicGrabStep.done;

  /// Libellé du bouton : « Ajouter à ma musique » → « Recherche… » → « Téléchargement
  /// 42 % » → « Dans ta musique ✓ » ; échec → « Réessayer ».
  String get label => switch (step) {
        MusicGrabStep.idle => tr('Ajouter à ma musique'),
        MusicGrabStep.starting || MusicGrabStep.searching => tr('Recherche…'),
        MusicGrabStep.queued => tr('En file d’attente…'),
        MusicGrabStep.downloading => tr('Téléchargement {pct} %', {'pct': pct}),
        MusicGrabStep.converting => tr('Conversion…'),
        MusicGrabStep.tagging => tr('Finalisation…'),
        MusicGrabStep.done => tr('Dans ta musique ✓'),
        MusicGrabStep.failed => tr('Réessayer'),
        MusicGrabStep.outdated => tr('Mise à jour du serveur nécessaire'),
      };
}

/// Fin d'un ajout (réussi ou non), pour un message à l'écran.
@immutable
class MusicGrabEvent {
  const MusicGrabEvent(this.artist, this.title, this.state);

  final String artist, title;
  final MusicGrabState state;
}

/// Les ajouts « Ajouter à ma musique » de la session, un par titre (« artiste|titre »),
/// partagés par le plein écran radio et ses lignes « Déjà joué » :
/// `POST /api/music/grab {artist, title, station}` puis `GET /api/music/grab/<id>` toutes
/// les 2 s jusqu'à « done » ou « error » (contrat R4). Route absente (404) : « Mise à jour
/// du serveur nécessaire ».
class MusicGrabs extends ChangeNotifier {
  MusicGrabs._();

  static final MusicGrabs instance = MusicGrabs._();

  static const Duration _every = Duration(seconds: 2);

  /// Échecs réseau d'affilée tolérés pendant le suivi (~1 min : passage Wi-Fi ⇄ 4G).
  static const int _maxMisses = 30;

  final Map<String, MusicGrabState> _states = <String, MusicGrabState>{};
  final Map<String, (String, String)> _titles = <String, (String, String)>{};
  final Map<String, String> _jobs = <String, String>{}; // titre → tâche serveur en cours
  final Map<String, int> _misses = <String, int>{};
  Timer? _timer;

  /// Dernier ajout terminé (réussi ou non) : le plein écran en fait un message.
  final ValueNotifier<MusicGrabEvent?> finished = ValueNotifier<MusicGrabEvent?>(null);

  static String keyOf(String artist, String title) => '${artist.trim().toLowerCase()}|${title.trim().toLowerCase()}';

  MusicGrabState stateOf(String artist, String title) => _states[keyOf(artist, title)] ?? MusicGrabState.none;

  /// Lance l'ajout de « [artist] — [title] » (entendu sur [station]) ; déjà en cours ou
  /// déjà fait : rien. Renvoie l'état après la réponse du serveur.
  Future<MusicGrabState> start(Api api, {required String artist, required String title, String station = ''}) async {
    final String key = keyOf(artist, title);
    final MusicGrabState cur = _states[key] ?? MusicGrabState.none;
    if (cur.busy || cur.done) return cur;
    _titles[key] = (artist.trim(), title.trim());
    _set(key, const MusicGrabState(MusicGrabStep.starting));
    final YtResult r = await api.musicGrab(artist: artist.trim(), title: title.trim(), station: station.trim());
    MusicGrabState next;
    if (r.unsupported) {
      next = MusicGrabState(MusicGrabStep.outdated, error: tr('Mise à jour du serveur nécessaire'));
    } else if (!r.ok) {
      next = MusicGrabState(MusicGrabStep.failed, error: _failure(r));
    } else if (r.data['exists'] == true) {
      next = MusicGrabState(MusicGrabStep.done, pct: 100, track: RadioLibraryTrack.fromJson(r.data['track']));
    } else {
      final Object? job = r.data['job'];
      final String id = job is Map ? '${job['id'] ?? ''}' : '';
      if (job is! Map || id.isEmpty) {
        next = MusicGrabState(MusicGrabStep.failed, error: tr('Réponse inattendue du serveur.'));
      } else {
        next = _fromJob(Map<String, dynamic>.from(job));
        if (next.busy) {
          _jobs[key] = id;
          _misses.remove(key);
          _schedule();
        }
      }
    }
    _set(key, next);
    return next;
  }

  static String _failure(YtResult r) {
    if (r.status == 401) return tr('Connecte-toi pour ajouter des titres à ta musique.');
    if (r.status == 0) return tr('Serveur injoignable pour le moment.');
    if (r.error.isNotEmpty) return r.error;
    return tr('Impossible d’ajouter ce titre pour le moment.');
  }

  /// État d'après une tâche du serveur ({status, pct, phase, error, track?}).
  static MusicGrabState _fromJob(Map<String, dynamic> j) {
    final String status = '${j['status'] ?? ''}';
    final String phase = '${j['phase'] ?? ''}'.toLowerCase();
    final Object? p = j['pct'];
    final int pct = (p is num ? p.round() : int.tryParse('${p ?? ''}') ?? 0).clamp(0, 100);
    switch (status) {
      case 'done':
        return MusicGrabState(MusicGrabStep.done, pct: 100, track: RadioLibraryTrack.fromJson(j['track']));
      case 'error':
        final String e = '${j['error'] ?? ''}'.trim();
        return MusicGrabState(MusicGrabStep.failed, error: e.isEmpty ? tr('Le téléchargement a échoué.') : e);
      case 'cancelled':
        return MusicGrabState(MusicGrabStep.failed, error: tr('Téléchargement annulé.'));
      case 'queued':
        return const MusicGrabState(MusicGrabStep.queued);
    }
    // Phase envoyée par le serveur dans la langue de l'interface (X-CV-Lang) : français ou anglais.
    if (phase.contains('télécharg') || phase.contains('telecharg') || phase.contains('download')) {
      return MusicGrabState(MusicGrabStep.downloading, pct: pct);
    }
    if (phase.contains('conversion') || phase.contains('convert')) {
      return MusicGrabState(MusicGrabStep.converting, pct: pct);
    }
    if (phase.contains('étiquette') || phase.contains('etiquette') || phase.contains('musique') ||
        phase.contains('tag') || phase.contains('music')) {
      return MusicGrabState(MusicGrabStep.tagging, pct: pct);
    }
    if (phase.contains('file') || phase.contains('queue')) return const MusicGrabState(MusicGrabStep.queued);
    return MusicGrabState(MusicGrabStep.searching, pct: pct);
  }

  void _set(String key, MusicGrabState s) {
    _states[key] = s;
    notifyListeners();
  }

  void _schedule() {
    if (_timer != null || _jobs.isEmpty) return;
    _timer = Timer(_every, () => unawaited(_poll()));
  }

  Future<void> _poll() async {
    final Api? api = RadioController.instance.api;
    if (api != null) {
      for (final MapEntry<String, String> e in Map<String, String>.of(_jobs).entries) {
        final YtResult r = await api.musicGrabJob(e.value);
        if (_jobs[e.key] != e.value) continue; // relancé entre-temps
        MusicGrabState? next;
        final Object? job = r.data['job'];
        if (r.ok && job is Map) {
          _misses.remove(e.key);
          next = _fromJob(Map<String, dynamic>.from(job));
        } else if (r.unsupported) {
          next = MusicGrabState(MusicGrabStep.outdated, error: tr('Mise à jour du serveur nécessaire'));
        } else if (r.status == 404) {
          next = MusicGrabState(MusicGrabStep.failed, error: tr('Le téléchargement a été interrompu.'));
        } else {
          final int n = (_misses[e.key] ?? 0) + 1;
          _misses[e.key] = n;
          if (n >= _maxMisses) next = MusicGrabState(MusicGrabStep.failed, error: _failure(r));
        }
        if (next == null) continue;
        final MusicGrabState before = _states[e.key] ?? MusicGrabState.none;
        if (!next.busy) {
          _jobs.remove(e.key);
          _misses.remove(e.key);
        }
        _set(e.key, next);
        if (before.busy && !next.busy) {
          final (String artist, String title) = _titles[e.key] ?? ('', '');
          finished.value = MusicGrabEvent(artist, title, next);
        }
      }
    }
    _timer = null;
    _schedule();
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// WIDGETS PARTAGÉS (écran Radio, accueil, mini-lecteur)
// ═══════════════════════════════════════════════════════════════════════════

/// Mot-marque d'une radio (repli sans logo) : (mot principal, complément), la fréquence
/// de préférence. « CKOI 96.9 » → (CKOI, 96.9) ; « The Beat 92.5 » → (Beat, 92.5) ;
/// « France Inter » → (France, Inter) ; « 98.5 Montréal » → (98.5, Montréal).
(String, String) radioWordmark(String name) {
  final List<String> w = name.trim().split(RegExp(r'\s+')).where((String e) => e.isNotEmpty).toList();
  if (w.isEmpty) return ('?', '');
  // Mots vides en tête (The Beat, Radio Classique, Radio X), s'il reste autre chose.
  const Set<String> skip = <String>{'the', 'la', 'le', 'les', 'radio'};
  while (w.length > 1 && skip.contains(w.first.toLowerCase())) {
    w.removeAt(0);
  }
  final RegExp freq = RegExp(r'^\d+([.,]\d+)?$');
  String sub = '';
  for (final String x in w.skip(1)) {
    if (freq.hasMatch(x)) {
      sub = x;
      break;
    }
  }
  if (sub.isEmpty && w.length > 1) sub = w.skip(1).take(2).join(' ');
  return (w.first, sub);
}

/// Logo officiel d'une radio, qui REMPLIT son parent (tuile carrée arrondie par
/// l'appelant). Le serveur le sert en PNG CARRÉ 256 px déjà posé sur son fond (clair ou
/// sombre) : il s'affiche donc en `cover`, sans plaque. Absent (404) ou en erreur :
/// mot-marque sur un dégradé tiré du nom.
class RadioLogo extends StatelessWidget {
  const RadioLogo({super.key, required this.station});

  final RadioStation station;

  @override
  Widget build(BuildContext context) {
    final RadioController rc = RadioController.instance;
    final String url = rc.logoUrl(station);
    final Widget fallback = RadioWordmarkTile(name: station.name);
    if (url.isEmpty) return fallback;
    return LayoutBuilder(builder: (BuildContext context, BoxConstraints c) {
      final double w = c.maxWidth.isFinite ? c.maxWidth : (c.maxHeight.isFinite ? c.maxHeight : CvSpace.s16);
      return CachedNetworkImage(
        imageUrl: url,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        filterQuality: FilterQuality.medium,
        // Logo de 256 px : inutile de le décoder plus grand.
        memCacheWidth: decodeCap(context, w, maxCap: 256),
        fadeInDuration: CvMotion.of(context, CvMotion.base),
        fadeOutDuration: Duration.zero,
        placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
        errorWidget: (_, __, ___) {
          rc.markLogoFailed(station.id);
          return fallback;
        },
      );
    });
  }
}

/// Repli du logo : mot-marque (« CKOI » + « 96.9 ») sur un dégradé 2 teintes tiré du nom
/// (même recette que les images absentes des affiches, DESIGN_SYSTEM §6.2).
class RadioWordmarkTile extends StatelessWidget {
  const RadioWordmarkTile({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = CvTokens.of(context).format;
    final double t1 = (cvStableHash(name) % 360).toDouble();
    final double t2 = (t1 + 40) % 360;
    final (String main, String sub) = radioWordmark(name);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            HSLColor.fromAHSL(1, t1, 0.35, 0.22).toColor(),
            HSLColor.fromAHSL(1, t2, 0.35, 0.30).toColor(),
          ],
        ),
      ),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints c) => Padding(
          padding: EdgeInsets.all((c.maxWidth.isFinite ? c.maxWidth : CvSpace.s12) * 0.14),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(main, maxLines: 1, style: CvType.headline(f).copyWith(color: CvColors.text1)),
                if (sub.isNotEmpty)
                  Text(sub, maxLines: 1, style: CvType.title(f).copyWith(color: CvColors.text2)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Égaliseur (3 barres) de la radio qui joue : graves, médiums et aigus du VRAI son
/// ([RadioController.spectrum]) ; animation de secours tant qu'aucune bande n'arrive.
/// Figé en mouvement réduit et quand [active] est faux. Hors écran (TickerMode) : il ne
/// demande plus de bandes et son animation s'arrête.
class RadioEqualizer extends StatefulWidget {
  const RadioEqualizer({super.key, required this.active, this.size = CvSizes.iconSm, this.color = CvColors.accent});

  final bool active;
  final double size;
  final Color color;

  @override
  State<RadioEqualizer> createState() => _RadioEqualizerState();
}

class _RadioEqualizerState extends State<RadioEqualizer> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: CvMotion.shimmer);
  final RadioSpectrum _spectrum = RadioController.instance.spectrum;

  /// Les vraies bandes sont demandées (égaliseur actif et visible).
  bool _live = false;

  /// Guet : plus de bandes depuis 0,6 s → l'animation de secours reprend.
  Timer? _watch;

  void _sync() {
    final bool live = widget.active && !CvMotion.reduced(context) && TickerMode.of(context);
    if (live != _live) {
      _live = live;
      if (live) {
        _spectrum.addListener(_onBands);
      } else {
        _spectrum.removeListener(_onBands);
        _watch?.cancel();
        _watch = null;
      }
    }
    final bool run = live && !_spectrum.fresh;
    if (run && !_c.isAnimating) {
      _c.repeat();
    } else if (!run && _c.isAnimating) {
      _c.stop();
    }
  }

  // Le vrai son prend le relais de l'animation (repeinte par le CustomPainter).
  void _onBands() {
    if (_c.isAnimating) _c.stop();
    _watch ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted || _spectrum.fresh) return;
      _watch?.cancel();
      _watch = null;
      _sync();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant RadioEqualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    if (_live) _spectrum.removeListener(_onBands);
    _watch?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: RepaintBoundary(
          child: CustomPaint(
            size: Size.square(widget.size),
            painter: _EqPainter(_c, _live ? _spectrum : null, widget.color, widget.active),
          ),
        ),
      );
}

class _EqPainter extends CustomPainter {
  _EqPainter(this.t, this.spectrum, this.color, this.active)
      : super(repaint: spectrum == null ? t : Listenable.merge(<Listenable>[t, spectrum]));

  final Animation<double> t;

  /// Vraies bandes (null = animation seule).
  final RadioSpectrum? spectrum;
  final Color color;
  final bool active;

  static const List<double> _rest = <double>[0.45, 0.8, 0.6];
  static const List<double> _phase = <double>[0.0, 0.33, 0.66];

  // Graves (40-260 Hz), médiums (~260 Hz-2,5 kHz), aigus ; gain : les aigus sont plus bas.
  static const List<(int, int)> _groups = <(int, int)>[(0, 8), (8, 20), (20, 32)];
  static const List<double> _gain = <double>[1.15, 1.3, 1.6];

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width / 5;
    final Paint p = Paint()..color = color;
    final RadioSpectrum? sp = spectrum;
    final RadioSpectrum? real = (active && sp != null && sp.fresh) ? sp : null;
    for (int i = 0; i < 3; i++) {
      final double h;
      if (real != null) {
        final (int from, int to) = _groups[i];
        h = 0.2 + 0.8 * math.min(1.0, real.mean(from, to) * _gain[i]);
      } else if (active && t.value > 0) {
        h = 0.25 + 0.75 * (0.5 + 0.5 * math.sin(2 * math.pi * (t.value + _phase[i]) * (i == 1 ? 2 : 1)));
      } else {
        h = _rest[i];
      }
      final double bh = math.max(w, size.height * h);
      final Rect r = Rect.fromLTWH(i * 2 * w, size.height - bh, w, bh);
      canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(w / 2)), p);
    }
  }

  @override
  bool shouldRepaint(covariant _EqPainter old) =>
      old.color != color || old.active != active || !identical(old.spectrum, spectrum);
}
