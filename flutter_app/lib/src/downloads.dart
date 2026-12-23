import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api.dart';
import 'i18n.dart';
import 'models.dart';
import 'notifications.dart';

enum DlStatus { queued, downloading, done, error }

class DownloadItem {
  final String key;       // identifiant unique
  final String kind;      // 'video' | 'music'
  final String title;
  final String subtitle;  // artiste (musique)
  final String group;     // album / artiste / playlist → regroupement dans l'écran Téléchargements
  final String itemId;    // id du titre musique (lecture HORS-LIGNE + badge « téléchargé »)
  final String coverId;   // id de pochette musique (pour rejouer avec la bonne image)
  final String posterUrl; // pochette / affiche (URL réseau)
  // ── Vidéo : identité SERVEUR du fichier (reprise + synchro de la progression).
  //    Vides pour les téléchargements faits avant cette version (clé = hash non réversible).
  final String filePath;  // chemin du fichier sur le serveur
  final bool isSeries;    // épisode (→ /api/series/progress) ou film
  final String showKey;   // série (si épisode)
  final int tmdbId;
  final int durationHint; // durée approx. (s) → barre fiable dès l'ouverture hors-ligne
  final int smartOwner;   // compte propriétaire (0 pour un téléchargement manuel)
  String coverPath;       // pochette téléchargée EN LOCAL (affichage 100% hors-ligne)
  bool coverExists;       // coverPath vérifié UNE fois (pas d'existsSync dans build)
  String localPath;
  double progress;
  DlStatus status;
  String error;           // message lisible si status == error
  CancelToken? cancel;
  String streamUrl;       // transient (non persisté) : URL à télécharger (file musique, réessai vidéo)

  DownloadItem({
    required this.key,
    this.kind = 'video',
    required this.title,
    this.subtitle = '',
    this.group = '',
    this.itemId = '',
    this.coverId = '',
    required this.posterUrl,
    this.filePath = '',
    this.isSeries = false,
    this.showKey = '',
    this.tmdbId = 0,
    this.durationHint = 0,
    this.smartOwner = 0,
    this.coverPath = '',
    this.coverExists = false,
    this.localPath = '',
    this.progress = 0,
    this.status = DlStatus.downloading,
    this.error = '',
    this.cancel,
    this.streamUrl = '',
  });

  /// Clé de la progression hors-ligne de cet élément (voir [OfflineProgress]).
  String get progressKey => OfflineProgress.keyFor(filePath: filePath, itemKey: key);

  Map<String, dynamic> toJson() => {
        'key': key,
        'kind': kind,
        'title': title,
        'subtitle': subtitle,
        'group': group,
        'itemId': itemId,
        'coverId': coverId,
        'posterUrl': posterUrl,
        'coverPath': coverPath,
        'localPath': localPath,
        if (filePath.isNotEmpty) 'filePath': filePath,
        if (isSeries) 'isSeries': true,
        if (showKey.isNotEmpty) 'showKey': showKey,
        if (tmdbId > 0) 'tmdbId': tmdbId,
        if (durationHint > 0) 'durationHint': durationHint,
        if (smartOwner > 0) 'smartOwner': smartOwner,
      };
}

/// PROGRESSION HORS-LIGNE (et file d'attente de synchro).
///
/// Une seule entrée SharedPreferences (JSON) : { clé: {pos, dur, ts, filePath,
/// isSeries, uid, pending} }. Écrite par le lecteur quand il lit un fichier
/// TÉLÉCHARGÉ (ou quand l'envoi au serveur échoue) ; relue pour reprendre au bon
/// endroit sans réseau ; poussée au serveur par AppState au retour en ligne, sans
/// jamais écraser une progression plus récente faite sur un autre appareil.
class OfflineProgress {
  static const _prefsKey = 'cv_offline_progress';

  /// Clé stable : le chemin serveur quand on le connaît, sinon la clé du téléchargement.
  static String keyFor({String filePath = '', String itemKey = ''}) =>
      filePath.isNotEmpty ? 'f:$filePath' : 'k:$itemKey';

  static Map<String, Map<String, dynamic>> _read(SharedPreferences p) {
    try {
      final raw = p.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return {};
      final m = jsonDecode(raw) as Map;
      return {
        for (final e in m.entries)
          if (e.value is Map) '${e.key}': Map<String, dynamic>.from(e.value as Map),
      };
    } catch (_) {
      return {};
    }
  }

  static Future<void> _write(SharedPreferences p, Map<String, Map<String, dynamic>> all) async {
    // Garde-fou : on ne garde que les 300 entrées les plus récentes.
    if (all.length > 300) {
      final keys = all.keys.toList()
        ..sort((a, b) => ((all[b]!['ts'] ?? 0) as num).compareTo((all[a]!['ts'] ?? 0) as num));
      for (final k in keys.skip(300)) {
        all.remove(k);
      }
    }
    await p.setString(_prefsKey, jsonEncode(all));
  }

  /// Enregistre une position. [pending] = à pousser au serveur dès qu'il répond.
  static Future<void> save({
    required String key,
    required int pos,
    required int dur,
    String filePath = '',
    bool isSeries = false,
    int uid = 0,
    bool pending = true,
  }) async {
    if (key.isEmpty || pos < 0) return;
    try {
      final p = await SharedPreferences.getInstance();
      final all = _read(p);
      final prev = all[key];
      all[key] = {
        'pos': pos,
        'dur': dur > 0 ? dur : ((prev?['dur'] as num?)?.toInt() ?? 0),
        'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        'filePath': filePath.isNotEmpty ? filePath : (prev?['filePath'] ?? ''),
        'isSeries': isSeries || prev?['isSeries'] == true,
        'uid': uid > 0 ? uid : ((prev?['uid'] as num?)?.toInt() ?? 0),
        // Une entrée déjà en attente le reste tant qu'elle n'a pas été synchronisée.
        'pending': pending || prev?['pending'] == true,
      };
      await _write(p, all);
    } catch (_) {}
  }

  static Future<Map<String, dynamic>?> get(String key) async {
    try {
      final p = await SharedPreferences.getInstance();
      return _read(p)[key];
    } catch (_) {
      return null;
    }
  }

  /// Position de reprise locale (0 si inconnue ou si le titre était terminé — C4).
  static Future<int> resumeAt(String key) async {
    final e = await get(key);
    if (e == null) return 0;
    final pos = (e['pos'] as num?)?.toInt() ?? 0;
    final dur = (e['dur'] as num?)?.toInt() ?? 0;
    return isFinishedAt(pos, dur) ? 0 : pos;
  }

  /// Entrées en attente de synchro (les plus anciennes d'abord).
  static Future<List<MapEntry<String, Map<String, dynamic>>>> pending() async {
    try {
      final p = await SharedPreferences.getInstance();
      final l = _read(p).entries.where((e) => e.value['pending'] == true).toList()
        ..sort((a, b) => ((a.value['ts'] ?? 0) as num).compareTo((b.value['ts'] ?? 0) as num));
      return l;
    } catch (_) {
      return const [];
    }
  }

  /// Marque synchronisée (sauf si une position PLUS RÉCENTE a été écrite entre-temps).
  static Future<void> markSynced(String key, int ts) async {
    try {
      final p = await SharedPreferences.getInstance();
      final all = _read(p);
      final e = all[key];
      if (e == null) return;
      if (((e['ts'] as num?)?.toInt() ?? 0) > ts) return;
      e['pending'] = false;
      await _write(p, all);
    } catch (_) {}
  }

  static Future<void> remove(String key) async {
    try {
      final p = await SharedPreferences.getInstance();
      final all = _read(p);
      if (all.remove(key) != null) await _write(p, all);
    } catch (_) {}
  }

  /// Oublie une position SAUF si elle attend encore d'être poussée au serveur : supprimer
  /// un téléchargement lu hors-ligne ne doit pas faire perdre où on en était (la clé
  /// `f:<chemin>` sert aussi à la file d'attente du streaming).
  static Future<void> removeIfSynced(String key) async {
    try {
      final p = await SharedPreferences.getInstance();
      final all = _read(p);
      final e = all[key];
      if (e == null || e['pending'] == true) return;
      all.remove(key);
      await _write(p, all);
    } catch (_) {}
  }
}

class Downloads extends ChangeNotifier {
  Downloads() {
    instance = this;
  }

  /// Accès global (le MusicController s'en sert pour jouer le fichier LOCAL hors-ligne).
  static Downloads? instance;

  final Dio _dio = Dio();
  final Map<String, DownloadItem> _items = {};
  // Fichiers en cours d'écriture : le nettoyage des orphelins ne doit JAMAIS y toucher.
  final Set<String> _inFlight = {};

  // Réglages de téléchargement (persistés) : QUALITÉ audio + EMPLACEMENT de stockage.
  String quality = 'high';      // high (original) · normal (~128k) · low (~96k)
  String location = 'internal'; // internal · sd (carte SD / stockage externe app-spécifique)
  bool autoDownloadLikes = false; // garder automatiquement les Titres likés hors-ligne
  bool smartEpisodes = false;
  int smartQuota = 5;
  int _smartAccount = 0;
  bool _initialized = false;
  Api? _smartApi;
  List<InProgress> _smartResume = [];
  bool _smartRunning = false;
  Timer? _smartTimer;
  final _smartExcluded = <String>{};
  static const _device = MethodChannel('cinevault/device');
  static const smartQuotas = [2, 5, 10];

  bool _visible(DownloadItem item) => item.smartOwner == 0 || item.smartOwner == _smartAccount;
  List<DownloadItem> get items => _items.values.where(_visible).toList();
  List<DownloadItem> get videoItems => items.where((i) => i.kind == 'video').toList();
  List<DownloadItem> get musicItems => _items.values.where((i) => i.kind == 'music').toList();
  DownloadItem? byKey(String key) {
    final item = _items[key];
    return item != null && _visible(item) ? item : null;
  }
  bool isDone(String key) => _items[key]?.status == DlStatus.done;

  static String keyFor(String filePath) => filePath.hashCode.toRadixString(16);
  static String musicKey(String trackId) => 'm_$trackId';
  static String _smartKey(int account, String filePath) => 's_${account}_${keyFor(filePath)}';

  // ── Progression : notifications LIMITÉES à ~4 par seconde ──────────────────
  // onReceiveProgress arrive à CHAQUE bloc (des centaines de fois/s en LAN, × 3 titres
  // musique + la vidéo) : notifier à chaque fois reconstruisait tout l'écran
  // Téléchargements en boucle (saccades, batterie).
  static const Duration _progressEvery = Duration(milliseconds: 250);
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _progressTimer;

  void _progressChanged() {
    final since = DateTime.now().difference(_lastProgressNotify);
    if (since >= _progressEvery) {
      _progressTimer?.cancel();
      _progressTimer = null;
      _lastProgressNotify = DateTime.now();
      notifyListeners();
    } else {
      _progressTimer ??= Timer(_progressEvery - since, () {
        _progressTimer = null;
        _lastProgressNotify = DateTime.now();
        notifyListeners();
      });
    }
  }

  /// Chemin LOCAL d'un titre musique téléchargé (pour la lecture hors-ligne), sinon null.
  String? musicPathFor(String trackId) {
    final it = _items[musicKey(trackId)];
    if (it != null && it.status == DlStatus.done && it.localPath.isNotEmpty && File(it.localPath).existsSync()) {
      return it.localPath;
    }
    return null;
  }

  bool musicDownloaded(String trackId) => musicPathFor(trackId) != null;
  DlStatus? musicStatus(String trackId) => _items[musicKey(trackId)]?.status;

  // ── Vidéo : lecture du fichier LOCAL quand il existe ───────────────────────
  /// Élément vidéo téléchargé (terminé) pour ce fichier serveur, sinon null.
  DownloadItem? videoItemFor(String filePath) {
    if (filePath.isEmpty) return null;
    final manual = _items[keyFor(filePath)];
    if (manual?.status == DlStatus.done) return manual;
    final smart = _items[_smartKey(_smartAccount, filePath)];
    return smart?.status == DlStatus.done ? smart : null;
  }

  /// Chemin LOCAL d'un film/épisode téléchargé, sinon null. Les fiches s'en servent
  /// pour lire le fichier du téléphone (hors-ligne ET pour épargner le NAS) au lieu
  /// de streamer : `PlayerScreen(streamUrl: local == null ? api.streamUrl(fp) : '',
  /// localPath: local, filePath: fp, …)`.
  String? videoPathFor(String filePath) {
    final it = videoItemFor(filePath);
    if (it == null || it.localPath.isEmpty) return null;
    return File(it.localPath).existsSync() ? it.localPath : null;
  }

  /// Élément téléchargé correspondant à un chemin local (lecteur ouvert en mode local).
  DownloadItem? itemForLocalPath(String localPath) {
    if (localPath.isEmpty) return null;
    for (final it in items) {
      if (it.localPath == localPath) return it;
    }
    return null;
  }

  // ── Réglages : qualité + emplacement ───────────────────────────────────────
  Future<void> setQuality(String q) async {
    quality = q;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('dl_quality', q);
  }

  Future<void> setLocation(String loc) async {
    location = loc;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('dl_location', loc);
  }

  Future<void> setAutoDownloadLikes(bool v) async {
    autoDownloadLikes = v;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('dl_autolikes', v);
  }

  Future<void> setSmartEpisodes(bool enabled) async {
    smartEpisodes = enabled;
    if (!enabled) _stopSmartTransfers();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('dl_smart_episodes', enabled);
    _scheduleSmart();
  }

  Future<void> setSmartQuota(int gigabytes) async {
    if (!smartQuotas.contains(gigabytes)) return;
    if (gigabytes < smartQuota) _stopSmartTransfers();
    smartQuota = gigabytes;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('dl_smart_quota', gigabytes);
    _scheduleSmart();
  }

  /// Les épisodes automatiques restent privés au compte qui les a téléchargés.
  void bindSmartAccount(int account) {
    if (account == _smartAccount) return;
    _stopSmartTransfers();
    _smartApi = null;
    _smartResume = [];
    _smartAccount = account;
    notifyListeners();
  }

  void updateSmartEpisodes(Api api, List<InProgress> resume) {
    if (_smartApi != null && !identical(_smartApi, api)) _stopSmartTransfers();
    _smartApi = api;
    _smartResume = List.of(resume);
    _scheduleSmart();
  }

  void _stopSmartTransfers() {
    _smartTimer?.cancel();
    for (final item in _items.values.where((i) => i.smartOwner != 0)) {
      item.cancel?.cancel();
    }
  }

  static Future<bool> _onUnmeteredWifi() async {
    try {
      return await _device.invokeMethod<bool>('unmeteredWifi') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  void _scheduleSmart([Duration delay = Duration.zero]) {
    _smartTimer?.cancel();
    if (!_initialized || !smartEpisodes || _smartAccount == 0 || _smartApi == null) return;
    _smartTimer = Timer(delay, _runSmartDownloads);
  }

  Future<void> _runSmartDownloads() async {
    final api = _smartApi;
    final account = _smartAccount;
    if (_smartRunning || !smartEpisodes || api == null || account == 0) return;
    _smartRunning = true;
    bool isCurrent() => smartEpisodes && _smartAccount == account && identical(_smartApi, api);
    try {
      if (!await _onUnmeteredWifi() || !isCurrent()) return;
      final active = <String, InProgress>{};
      for (final item in _smartResume) {
        if (item.isEpisode && item.showKey.isNotEmpty && !item.finished) {
          active.putIfAbsent(item.showKey, () => item);
          if (active.length >= 3) break;
        }
      }
      final downloaded = _items.values.where((i) => i.smartOwner == account && i.status == DlStatus.done).toList();
      final shows = {...active.keys, ...downloaded.map((i) => i.showKey).where((s) => s.isNotEmpty)};
      final candidates = <(String, SeriesDetail, Episode)>[];
      for (final show in shows) {
        if (!isCurrent() || !await _onUnmeteredWifi()) return;
        SeriesDetail detail;
        try { detail = await api.seriesDetail(show); } catch (_) { continue; }
        if (!isCurrent()) return;
        final watched = detail.episodes.where((e) => e.watched).map((e) => e.filePath).toSet();
        for (final item in downloaded.where((i) => i.showKey == show && watched.contains(i.filePath))) {
          await remove(item.key, rememberSmartRemoval: false);
        }
        final progress = active[show];
        if (progress == null) continue;
        final episodes = detail.episodes.where((e) => e.seasonNumber > 0 && e.filePath.isNotEmpty).toList()
          ..sort((a, b) => a.seasonNumber == b.seasonNumber
            ? a.episodeNumber.compareTo(b.episodeNumber) : a.seasonNumber.compareTo(b.seasonNumber));
        final anchor = episodes.indexWhere((e) => e.filePath == progress.filePath);
        if (anchor < 0) continue;
        for (final episode in episodes.skip(progress.nextEpisode ? anchor : anchor + 1).where((e) => !e.watched).take(2)) {
          candidates.add((show, detail, episode));
        }
      }
      if (candidates.isEmpty || !isCurrent()) return;
      var used = 0;
      const gibibyte = 1 << 30;
      for (final item in _items.values.where((i) => i.smartOwner != 0 && i.status == DlStatus.done).toList()) {
        try { used += await File(item.localPath).length(); } on FileSystemException { continue; }
      }
      for (final (show, detail, episode) in candidates) {
        if (!isCurrent() || !await _onUnmeteredWifi()) return;
        final key = _smartKey(account, episode.filePath);
        if (_smartExcluded.contains(key) || videoItemFor(episode.filePath) != null ||
            _items[keyFor(episode.filePath)]?.status == DlStatus.downloading) {
          continue;
        }
        final free = await _device.invokeMethod<int>('downloadFreeBytes') ?? 0;
        final quotaLeft = smartQuota * gibibyte - used;
        final deviceLeft = free - gibibyte ~/ 2;
        final room = quotaLeft < deviceLeft ? quotaLeft : deviceLeft;
        if (room <= 0) return;
        final url = api.downloadUrl(episode.filePath);
        int bytes;
        try {
          final probe = await _dio.head<void>(url, options: Options(receiveTimeout: const Duration(seconds: 8)));
          bytes = int.tryParse(probe.headers.value(Headers.contentLengthHeader) ?? '') ?? 0;
        } on DioException { continue; }
        if (bytes <= 0 || bytes > room || !await _onUnmeteredWifi() || !isCurrent()) continue;
        await start(filePath: episode.filePath, streamUrl: url, title: '${detail.name} — ${episode.code}',
          posterUrl: api.imageUrl(detail.posterPath.isNotEmpty ? detail.posterPath : detail.backdropPath),
          isSeries: true, showKey: show, tmdbId: detail.tmdbId, durationHint: episode.runtime * 60,
          smartOwner: account, maxBytes: bytes);
        if (_items[key]?.status == DlStatus.done) used += bytes;
      }
    } on PlatformException {
      // L'espace libre peut être indisponible sur cet appareil.
    } on MissingPluginException {
      // Aucun gestionnaire Android hors de l'APK.
    } finally {
      _smartRunning = false;
      _scheduleSmart(identical(_smartApi, api) ? const Duration(minutes: 2) : Duration.zero);
    }
  }

  /// Y a-t-il une carte SD / un 2e stockage externe où télécharger ?
  Future<bool> sdAvailable() async {
    try {
      final e = await getExternalStorageDirectories();
      return e != null && e.length > 1;
    } catch (_) {
      return false;
    }
  }

  /// Dossier de destination de la musique selon l'emplacement choisi (créé au besoin).
  Future<Directory> _musicBaseDir() async {
    Directory base;
    if (location == 'sd') {
      try {
        final exts = await getExternalStorageDirectories();
        base = (exts != null && exts.length > 1)
            ? exts.last                                   // 2e volume = carte SD
            : (exts != null && exts.isNotEmpty ? exts.first : await getApplicationDocumentsDirectory());
      } catch (_) {
        base = await getApplicationDocumentsDirectory();
      }
    } else {
      base = await getApplicationDocumentsDirectory();
    }
    final d = Directory('${base.path}/downloads/music');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    quality = prefs.getString('dl_quality') ?? 'high';
    location = prefs.getString('dl_location') ?? 'internal';
    autoDownloadLikes = prefs.getBool('dl_autolikes') ?? false;
    smartEpisodes = prefs.getBool('dl_smart_episodes') ?? false;
    final quota = prefs.getInt('dl_smart_quota') ?? 5;
    smartQuota = smartQuotas.contains(quota) ? quota : 5;
    _smartExcluded.addAll(prefs.getStringList('dl_smart_excluded') ?? const []);
    final raw = prefs.getString('downloads') ?? '[]';
    var listOk = false;
    try {
      final list = jsonDecode(raw) as List;
      for (final e in list) {
        final m = Map<String, dynamic>.from(e as Map);
        final path = '${m['localPath']}';
        if (path.isNotEmpty && File(path).existsSync()) {
          final cover = '${m['coverPath'] ?? ''}';
          final it = DownloadItem(
            key: '${m['key']}',
            kind: '${m['kind'] ?? 'video'}',
            title: '${m['title']}',
            subtitle: '${m['subtitle'] ?? ''}',
            group: '${m['group'] ?? ''}',
            itemId: '${m['itemId'] ?? ''}',
            coverId: '${m['coverId'] ?? ''}',
            posterUrl: '${m['posterUrl']}',
            filePath: '${m['filePath'] ?? ''}',
            isSeries: m['isSeries'] == true,
            showKey: '${m['showKey'] ?? ''}',
            tmdbId: (m['tmdbId'] as num?)?.toInt() ?? 0,
            durationHint: (m['durationHint'] as num?)?.toInt() ?? 0,
            smartOwner: (m['smartOwner'] as num?)?.toInt() ?? 0,
            coverPath: cover,
            coverExists: cover.isNotEmpty && File(cover).existsSync(),
            localPath: path,
            progress: 1,
            status: DlStatus.done,
          );
          _items[it.key] = it;
        }
      }
      // Liste relue EN ENTIER seulement : une entrée corrompue au milieu ne doit pas
      // faire passer les suivantes pour des orphelins (et les effacer).
      listOk = true;
    } catch (_) {}
    _initialized = true;
    notifyListeners();
    _scheduleSmart();
    // Ménage en arrière-plan (fichiers partiels laissés par une app tuée en plein
    // téléchargement) — sans retarder l'affichage.
    unawaited(_cleanupOrphans(partOnly: !listOk));
  }

  /// Supprime les `*.part` et les fichiers qui ne correspondent à AUCUN téléchargement
  /// connu. Cas visé : Android tue l'app pendant un film de plusieurs Go → le fichier à
  /// moitié écrit restait invisible dans l'app et n'était jamais effacé.
  /// Prudence : sur le stockage EXTERNE (carte SD parfois démontée au démarrage) et si
  /// la liste persistée est illisible, on ne supprime QUE les `.part`.
  Future<void> _cleanupOrphans({bool partOnly = false}) async {
    try {
      // Comparaison par NOM de fichier (uniques : clé + extension), pas par chemin
      // complet : un même dossier peut être vu sous 2 écritures (/data/data/… et
      // /data/user/0/…) — un simple écart d'écriture effacerait TOUS les films.
      String base(String p) => p.substring(p.lastIndexOf('/') + 1);
      final keep = <String>{
        for (final it in _items.values) ...[
          if (it.localPath.isNotEmpty) base(it.localPath),
          if (it.coverPath.isNotEmpty) base(it.coverPath),
        ],
      };
      final busy = {for (final p in _inFlight) base(p)};
      // (dossier, seulement les .part ?)
      final dirs = <(Directory, bool)>[];
      final docs = await getApplicationDocumentsDirectory();
      dirs.add((Directory('${docs.path}/downloads'), partOnly));
      dirs.add((Directory('${docs.path}/downloads/music'), partOnly));
      try {
        for (final ext in (await getExternalStorageDirectories()) ?? const <Directory>[]) {
          dirs.add((Directory('${ext.path}/downloads/music'), true));
        }
      } catch (_) {}
      final now = DateTime.now();
      for (final (d, onlyPart) in dirs) {
        if (!d.existsSync()) continue;
        for (final ent in d.listSync(followLinks: false)) {
          if (ent is! File) continue;               // le sous-dossier music/ est traité à part
          final p = ent.path;
          final name = base(p);
          if (keep.contains(name) || busy.contains(name) || _inFlight.contains(p)) continue;
          if (onlyPart && !p.endsWith('.part')) continue;
          try {
            // Prudence : jamais un fichier modifié il y a moins de 2 min.
            if (now.difference(ent.lastModifiedSync()).inMinutes < 2) continue;
            ent.deleteSync();
            debugPrint('[downloads] orphelin supprime : $p');
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    final done = _items.values.where((i) => i.status == DlStatus.done).map((i) => i.toJson()).toList();
    await prefs.setString('downloads', jsonEncode(done));
  }

  // Message lisible d'un échec de téléchargement.
  static String _errorText(Object e) {
    if (e is DioException) {
      final c = e.response?.statusCode ?? 0;
      if (c == 502) return tr('Fichier illisible sur le serveur (disque)');
      if (c == 404) return tr('Fichier introuvable sur le serveur');
      if (c == 401 || c == 403) return tr('Accès refusé — reconnecte-toi');
      if (c >= 500) return tr('Erreur serveur ({code})', {'code': c});
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError) {
        return tr('Connexion perdue');
      }
    }
    if (e is FileSystemException) return tr('Stockage plein ou inaccessible');
    if (e is _IncompleteDownload) return tr('Téléchargement incomplet');
    return tr('Échec du téléchargement');
  }

  // ── VIDÉO (films / épisodes) — télécharge immédiatement ─────────────────────
  /// [isSeries]/[showKey]/[tmdbId]/[durationHint] : identité du fichier, gardée pour
  /// reprendre la lecture hors-ligne et synchroniser la progression. Facultatifs
  /// (anciens appelants) : un titre « Série — S01E02 » est reconnu comme épisode.
  Future<void> start({
    required String filePath,
    required String streamUrl,
    required String title,
    required String posterUrl,
    bool? isSeries,
    String showKey = '',
    int tmdbId = 0,
    int durationHint = 0,
    int smartOwner = 0,
    int maxBytes = 0,
  }) async {
    final key = smartOwner == 0 ? keyFor(filePath) : _smartKey(smartOwner, filePath);
    final prev = _items[key];
    if (prev?.status == DlStatus.done || prev?.status == DlStatus.downloading) {
      return;
    }
    final dir = await getApplicationDocumentsDirectory();
    if (_items[key]?.status == DlStatus.downloading || _items[key]?.status == DlStatus.done ||
        (smartOwner != 0 && (!smartEpisodes || smartOwner != _smartAccount))) {
      return;
    }
    final dlDir = Directory('${dir.path}/downloads');
    if (!dlDir.existsSync()) dlDir.createSync(recursive: true);
    // Garde l'extension d'origine (mkv/avi/mp4…) pour la lecture locale ExoPlayer.
    final dot = filePath.lastIndexOf('.');
    var ext = (dot >= 0 && filePath.length - dot <= 5) ? filePath.substring(dot).toLowerCase() : '.mp4';
    if (ext.contains('/') || ext.contains('\\')) ext = '.mp4';
    final dest = '${dlDir.path}/$key$ext';
    // Écrit dans un `.part` puis renomme : un fichier FINAL n'existe que s'il est complet.
    final tmp = '$dest.part';

    final ser = isSeries ?? RegExp(r'\bS\d{1,2}E\d{1,3}\b', caseSensitive: false).hasMatch(title);
    final cancel = CancelToken();
    final item = DownloadItem(
      key: key, kind: 'video', title: title, posterUrl: posterUrl, localPath: dest,
      filePath: filePath, isSeries: ser, showKey: showKey, tmdbId: tmdbId,
      durationHint: durationHint,
      smartOwner: smartOwner,
      status: DlStatus.downloading, cancel: cancel, streamUrl: streamUrl,
    );
    _items[key] = item;
    _inFlight.add(tmp);
    notifyListeners();

    Timer? networkWatch;
    bool checkingNetwork = false;
    if (smartOwner != 0) {
      networkWatch = Timer.periodic(const Duration(seconds: 1), (_) async {
        if (checkingNetwork || cancel.isCancelled) return;
        checkingNetwork = true;
        if (!await _onUnmeteredWifi()) cancel.cancel();
        checkingNetwork = false;
      });
    }
    try {
      var received = 0, expected = -1;
      await _dio.download(
        streamUrl,
        tmp,
        cancelToken: cancel,
        deleteOnError: true,
        options: smartOwner == 0 ? null : Options(receiveTimeout: const Duration(seconds: 20)),
        onReceiveProgress: (rec, total) {
          if (maxBytes > 0 && (rec > maxBytes || total > maxBytes)) cancel.cancel();
          received = rec;
          if (total > 0) {
            expected = total;
            item.progress = rec / total;
            _progressChanged();
          }
        },
      );
      if (cancel.isCancelled || !identical(_items[key], item)) {
        throw cancel.cancelError ?? StateError(tr('Téléchargement supprimé'));
      }
      // Connexion fermée trop tôt sans exception : on refuse un fichier tronqué.
      if (expected > 0 && received < expected) throw _IncompleteDownload();
      final f = File(dest);
      if (f.existsSync()) f.deleteSync();
      File(tmp).renameSync(dest);
      // Terminé et PERSISTÉ tout de suite, AVANT l'affiche : un fichier final absent de la
      // liste enregistrée serait pris pour un orphelin (et effacé) si Android tuait l'app
      // pendant le téléchargement de l'affiche.
      item.status = DlStatus.done;
      item.progress = 1;
      item.error = '';
      notifyListeners();
      await _save();
      if (smartOwner == 0) await notify(tr('Téléchargement terminé'), title);
    } catch (e) {
      try {
        if (File(tmp).existsSync()) File(tmp).deleteSync();
      } catch (_) {}
      if (e is DioException && CancelToken.isCancel(e)) {
        if (identical(_items[key], item)) _items.remove(key);
      } else {
        item.status = DlStatus.error;
        item.error = _errorText(e);
        item.progress = 0;
      }
      notifyListeners();
      return;
    } finally {
      networkWatch?.cancel();
      _inFlight.remove(tmp);
      item.cancel = null;
    }
    // Affiche EN LOCAL → la liste « Téléchargements » reste illustrée hors-ligne (petit
    // fichier ; un échec n'empêche rien : on retombe sur l'image réseau / en cache).
    if (posterUrl.isNotEmpty) await _fetchVideoCover(item, '${dlDir.path}/$key.jpg');
  }

  Future<void> _fetchVideoCover(DownloadItem item, String cdest) async {
    _inFlight.add(cdest);
    try {
      await _dio.download(Api.ensureTk(item.posterUrl), cdest,
          options: Options(receiveTimeout: const Duration(seconds: 20)));
      if (!identical(_items[item.key], item)) {
        // Supprimé (ou relancé) pendant ce temps : l'affiche n'appartient plus à rien.
        try { File(cdest).deleteSync(); } catch (_) {}
        return;
      }
      if (File(cdest).existsSync() && File(cdest).lengthSync() > 0) {
        item.coverPath = cdest;
        item.coverExists = true;
        notifyListeners();
        await _save();
      }
    } catch (_) {
    } finally {
      _inFlight.remove(cdest);
    }
  }

  /// Relance un téléchargement en échec (vidéo ou musique), depuis zéro.
  Future<void> retry(String key) async {
    final it = _items[key];
    if (it == null || it.status != DlStatus.error) return;
    if (it.smartOwner != 0) {
      _scheduleSmart();
      return;
    }
    // L'URL a été construite avec le jeton de l'époque : après une reconnexion il
    // serait refusé à distance (401) → on y remet le jeton COURANT.
    it.streamUrl = _freshTk(it.streamUrl);
    if (it.kind == 'music') {
      it.status = DlStatus.queued;
      it.progress = 0;
      it.error = '';
      _mqueue.add(key);
      notifyListeners();
      _pump();
      return;
    }
    if (it.streamUrl.isEmpty || it.filePath.isEmpty) return;
    await start(
      filePath: it.filePath, streamUrl: it.streamUrl, title: it.title,
      posterUrl: it.posterUrl, isSeries: it.isSeries, showKey: it.showKey,
      tmdbId: it.tmdbId, durationHint: it.durationHint,
    );
  }

  static String _freshTk(String url) {
    final t = Api.currentToken;
    final u = Uri.tryParse(url);
    if (t == null || t.isEmpty || u == null) return url;
    if (!u.queryParameters.containsKey('tk')) return Api.ensureTk(url);
    return u.replace(queryParameters: {...u.queryParameters, 'tk': t}).toString();
  }

  /// Un élément en échec peut-il être relancé (URL encore connue) ?
  bool canRetry(String key) {
    final it = _items[key];
    return it != null && it.status == DlStatus.error && it.streamUrl.isNotEmpty;
  }

  // ── MUSIQUE — file d'attente à concurrence limitée (télécharger un artiste/une
  //    playlist = des dizaines de titres → on n'en lance que quelques-uns à la fois) ──
  final List<String> _mqueue = [];   // keys en attente
  int _active = 0;
  static const int _maxConcurrent = 3;

  /// Met un titre musique en file de téléchargement (idempotent : ignore si déjà là/OK/en cours).
  /// coverUrl = pochette (affichage) ; group = album/artiste/playlist (regroupement).
  void enqueueMusic({
    required String trackId,
    required String streamUrl,
    required String title,
    String artist = '',
    String coverUrl = '',
    String coverId = '',
    String group = '',
  }) {
    if (trackId.isEmpty) return;
    final key = musicKey(trackId);
    final ex = _items[key];
    if (ex != null && ex.status != DlStatus.error) return;   // déjà téléchargé / en cours / en attente
    final item = DownloadItem(
      key: key, kind: 'music', title: title, subtitle: artist, group: group,
      itemId: trackId, coverId: coverId, posterUrl: coverUrl, status: DlStatus.queued, progress: 0, streamUrl: streamUrl,
    );
    _items[key] = item;
    _mqueue.add(key);
    notifyListeners();
    _pump();
  }

  /// Nombre de titres restant à télécharger (file + en cours) — pour un libellé global.
  int get musicPending =>
      _items.values.where((i) => i.kind == 'music' && (i.status == DlStatus.queued || i.status == DlStatus.downloading)).length;

  void _pump() {
    while (_active < _maxConcurrent && _mqueue.isNotEmpty) {
      final key = _mqueue.removeAt(0);
      final item = _items[key];
      if (item == null || item.status != DlStatus.queued) continue;
      _active++;
      _runMusic(item).whenComplete(() {
        _active--;
        _pump();
      });
    }
  }

  Future<void> _runMusic(DownloadItem item) async {
    item.status = DlStatus.downloading;
    notifyListeners();
    final dlDir = await _musicBaseDir();   // interne ou carte SD selon le réglage
    final tmp = '${dlDir.path}/${item.key}.part';
    final cancel = CancelToken();
    item.cancel = cancel;
    _inFlight.add(tmp);
    try {
      var received = 0, expected = -1;
      final resp = await _dio.download(
        item.streamUrl,
        tmp,
        cancelToken: cancel,
        onReceiveProgress: (rec, total) {
          received = rec;
          if (total > 0) {
            expected = total;
            item.progress = rec / total;
            _progressChanged();
          }
        },
      );
      if (expected > 0 && received < expected) throw _IncompleteDownload();
      // Extension d'après le type MIME renvoyé par /api/music/stream (m4a/mp3/flac/ogg…).
      final ext = _audioExt((resp.headers.value('content-type') ?? '').toLowerCase());
      final dest = '${dlDir.path}/${item.key}$ext';
      try {
        if (File(dest).existsSync()) File(dest).deleteSync();
      } catch (_) {}
      File(tmp).renameSync(dest);
      item.localPath = dest;
      // Pochette EN LOCAL → affichage 100% hors-ligne (petit fichier ; sans bloquer si échec).
      if (item.posterUrl.isNotEmpty) {
        final cdest = '${dlDir.path}/${item.key}.jpg';
        _inFlight.add(cdest);
        try {
          await _dio.download(item.posterUrl, cdest);
          if (File(cdest).existsSync() && File(cdest).lengthSync() > 0) {
            item.coverPath = cdest;
            item.coverExists = true;
          }
        } catch (_) {
        } finally {
          _inFlight.remove(cdest);
        }
      }
      item.status = DlStatus.done;
      item.progress = 1;
      item.error = '';
      notifyListeners();
      await _save();
    } catch (e) {
      try {
        if (File(tmp).existsSync()) File(tmp).deleteSync();
      } catch (_) {}
      if (e is DioException && CancelToken.isCancel(e)) {
        _items.remove(item.key);
      } else {
        item.status = DlStatus.error;
        item.error = _errorText(e);
      }
      notifyListeners();
    } finally {
      _inFlight.remove(tmp);
    }
  }

  String _audioExt(String ct) {
    if (ct.contains('mp4') || ct.contains('m4a') || ct.contains('aac')) return '.m4a';
    if (ct.contains('mpeg') || ct.contains('mp3')) return '.mp3';
    if (ct.contains('flac')) return '.flac';
    if (ct.contains('opus') || ct.contains('ogg')) return '.ogg';
    if (ct.contains('wav')) return '.wav';
    return '.m4a';
  }

  Future<void> remove(String key, {bool rememberSmartRemoval = true}) async {
    final it = _items[key];
    if (it == null) return;
    it.cancel?.cancel();
    _mqueue.remove(key);
    for (final p in [it.localPath, it.coverPath, if (it.localPath.isNotEmpty) '${it.localPath}.part']) {
      try {
        final f = File(p);
        if (p.isNotEmpty && f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
    _items.remove(key);
    if (rememberSmartRemoval && it.smartOwner != 0) {
      _smartExcluded.add(key);
      while (_smartExcluded.length > 100) { _smartExcluded.remove(_smartExcluded.first); }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('dl_smart_excluded', _smartExcluded.toList());
    }
    if (it.kind == 'video') unawaited(OfflineProgress.removeIfSynced(it.progressKey));
    notifyListeners();
    await _save();
  }

  /// Supprime tout un groupe musique (album / artiste / playlist).
  Future<void> removeGroup(String group) async {
    final keys = _items.values
        .where((i) => i.kind == 'music' && i.group == group)
        .map((i) => i.key)
        .toList();
    for (final k in keys) {
      final it = _items[k];
      it?.cancel?.cancel();
      _mqueue.remove(k);
      for (final p in [it?.localPath ?? '', it?.coverPath ?? '']) {
        try {
          final f = File(p);
          if (p.isNotEmpty && f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
      _items.remove(k);
    }
    notifyListeners();
    await _save();
  }

  @override
  void dispose() {
    _smartTimer?.cancel();
    if (identical(instance, this)) instance = null;
    _progressTimer?.cancel();
    super.dispose();
  }
}

/// Le serveur a fermé la connexion avant la taille annoncée (Content-Length).
class _IncompleteDownload implements Exception {}
