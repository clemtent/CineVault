import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart' show compute, mapEquals;
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api.dart';
import 'downloads.dart';
import 'models.dart';
import 'notifications.dart';
import 'home_widget_service.dart';
import 'i18n.dart';
import 'profile_data.dart' show WatchHistory;
import 'responsive.dart' show DeviceProfile;
import 'video_caps.dart';
import 'tv_launcher_resume.dart';

/// Écarte les entrées parasites du système de fichiers (corbeille, .bin, etc.)
/// indexées par erreur par le scanner.
bool _isJunk(String name, String path) {
  final s = '$name $path'.toLowerCase();
  return s.contains(r'$recycle') ||
      s.contains('recycle.bin') ||
      s.contains('system volume information') ||
      s.contains('found.000') ||
      name.trim().startsWith(r'$') ||
      path.toLowerCase().endsWith('.bin');
}

class AppState extends ChangeNotifier with WidgetsBindingObserver {
  static const defaultLocal = '';
  /// Adresse PUBLIQUE de la maison (IP de la box, 26 oct. 2026). Elle change parfois :
  /// l'appli la réapprend du serveur à chaque connexion ([_learnPublicAddress]).
  static const defaultPublic = '';
  /// Anciennes IP publiques de la maison : une adresse enregistrée qui pointe encore sur
  /// l'une d'elles est remplacée au démarrage (sinon l'accès hors maison restait cassé).
  static const _oldPublicHosts = <String>[];

  late SharedPreferences _prefs;
  String localUrl = defaultLocal;
  String publicUrl = defaultPublic;
  String? activeUrl;
  String? token;
  UserModel? user;

  // Identité d'appareil (« Envoyer sur la TV » / hub) — UUID persistant par install.
  String? deviceId;
  String? _customDeviceName;

  Api? api;

  bool booting = true;
  bool resolving = false;
  bool loadingCatalog = false;
  bool catalogError = false;
  String? error;

  List<Movie> movies = [];
  List<Series> series = [];
  List<InProgress> inProgress = [];
  List<Map<String, dynamic>> recoRows = []; // « Parce que tu as regardé X »
  List<String> mostWatchedPaths = [];       // file_path des films les plus regardés
  bool offline = false; // catalogue chargé depuis le cache (hors-ligne)

  /// Le serveur a répondu au dernier essai. Faux = MODE HORS-LIGNE : l'app reste
  /// ouverte (catalogue en cache + Téléchargements) et retente toute seule.
  bool serverReachable = false;
  /// Nouvelle tentative de connexion en cours (bannière « Hors ligne · Réessayer »).
  bool reconnecting = false;
  /// Le jeton vient d'être refusé (401) : main.dart affiche « Session expirée ».
  bool authExpired = false;
  bool tvLauncherResumeEnabled = false;
  TvLauncherStatus? tvLauncherStatus;
  int tvLauncherPublishedCount = 0;
  bool remoteNoticesEnabled = false;

  /// Compte administrateur : droit lu sur le SERVEUR (`is_admin` de /api/auth/me),
  /// jamais déduit du nom du compte.
  bool get isAdmin => user?.isAdmin ?? false;
  /// Ce compte a-t-il le droit d'ouvrir cette bibliothèque (liste donnée par le SERVEUR) ? Serveur ancien :
  /// tout le public, jamais « other » (la bibliothèque privée).
  bool hasLibrary(String id) {
    final active = _libraryLabels;
    if (active != null) return active.containsKey(id);
    final l = user?.libraries;
    if (l == null) return id != 'other';
    return l.contains(id);
  }
  String libraryLabel(String id, String fallback) => _libraryLabels?[id] ?? fallback;
  String get libraryNavigationKey => '${_libraryLabels ?? user?.libraries}';
  /// ADMIN seulement : demandes de films EN ATTENTE et idées NOUVELLES à traiter
  /// (badge sur « Plus » et sur les lignes Demander / Boîte à idées). 0 sinon.
  int pendingRequests = 0;
  int pendingIdeas = 0;
  int get adminBadge => isAdmin ? pendingRequests + pendingIdeas : 0;
  DateTime _lastAdminCounts = DateTime.fromMillisecondsSinceEpoch(0);

  Timer? _retryTimer;
  Timer? _catalogTimer;
  Map<String, String>? _libraryLabels;
  DateTime? _lastLibraryCheck;
  Object? _libraryRequest;
  bool _pollingMovies = false;
  String? _movieRevision;
  bool _resolvingNow = false;
  bool _checkingAuth = false;
  bool _syncing = false;
  int _serverGeneration = 0;
  int _catalogGeneration = 0;
  int _resumeRequest = 0;
  int _resumeApplied = 0;
  int _tvLauncherGeneration = 0;
  DateTime _lastForegroundCheck = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastInProgressRefresh = DateTime.fromMillisecondsSinceEpoch(0);
  // Sauvegardes de progression en vol : afterPlayback() les attend avant de relire
  // « Reprendre » (sinon on relisait le serveur AVANT la dernière écriture).
  final Set<Future<bool>> _inflightSaves = {};

  /// Serveur(s) configuré(s) ET (joignable OU mode hors-ligne avec un compte connu).
  /// Faux → écran de configuration (première installation, ou jamais connecté).
  bool get configured => activeUrl != null || (offline && loggedIn);
  bool get loggedIn => token != null && user != null;
  /// Mode hors-ligne « dur » : serveur injoignable (≠ simple échec du catalogue).
  bool get serverOffline => !serverReachable && loggedIn;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    tvLauncherResumeEnabled = _prefs.getBool('tv_launcher_resume') ?? false;
    DeviceProfile.changes.addListener(_detectTvLauncher);
    _detectTvLauncher();
    remoteNoticesEnabled = _prefs.getBool('remote_notices_enabled') ?? false;
    WidgetsBinding.instance.addObserver(this);
    localUrl = _prefs.getString('local_url') ?? defaultLocal;
    publicUrl = _prefs.getString('public_url') ?? defaultPublic;
    if (_oldPublicHosts.any((h) => Uri.tryParse(publicUrl)?.host == h)) {
      publicUrl = defaultPublic;
      await _prefs.setString('public_url', publicUrl);
    }
    token = _prefs.getString('token');
    deviceId = _prefs.getString('device_id');
    if (deviceId == null || deviceId!.isEmpty) {
      final r = Random.secure();
      deviceId = List<int>.generate(16, (_) => r.nextInt(256))
          .map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      await _prefs.setString('device_id', deviceId!);
    }
    _customDeviceName = _prefs.getString('device_name');
    // Capacités vidéo réelles (décodeurs, écran) lues tôt : les URL de lecture et les
    // sondes /api/stream/check annoncent le bon `hevc` dès la 1re fiche ouverte.
    unawaited(VideoCaps.load());
    await resolveServer();
    booting = false;
    notifyListeners();
  }

  /// Type d'appareil ('tv' | 'tablet' | 'phone') : source unique [DeviceProfile]
  /// (le système dit TV → TV, même sous 1100 dp ; tablette jugée sur le petit côté).
  String get deviceKind => DeviceProfile.deviceKind;

  /// Nom affiché de l'appareil dans le sélecteur « Envoyer sur… ».
  String get deviceName {
    final c = _customDeviceName?.trim() ?? '';
    if (c.isNotEmpty) return c;
    final who = (user?.displayName.isNotEmpty == true ? user!.displayName : user?.username) ?? '';
    final label = deviceKind == 'tv' ? tr('Télé') : deviceKind == 'tablet' ? tr('Tablette') : tr('Téléphone');
    return who.isNotEmpty ? tr('{label} de {who}', {'label': label, 'who': who}) : label;
  }

  Future<void> setDeviceName(String name) async {
    _customDeviceName = name.trim();
    await _prefs.setString('device_name', _customDeviceName!);
    notifyListeners();
  }

  Future<void> saveServers(String local, String public) async {
    localUrl = local.trim();
    publicUrl = public.trim();
    await _prefs.setString('local_url', localUrl);
    await _prefs.setString('public_url', publicUrl);
    await resolveServer();
    notifyListeners();
  }

  /// Sonde les URL locale ET publique EN PARALLÈLE (délai court) et renvoie la
  /// première qui répond, par ordre de préférence (local d'abord : plus rapide).
  /// Avant : en série, 5 s par URL → jusqu'à 10 s d'écran de démarrage en 4G.
  /// [patient] : si rien ne répond en 1,8 s, 2e passe à 4 s (réveil de la radio 4G,
  /// tunnel lent) — sinon un démarrage en 4G passait à tort en « Hors ligne ».
  Future<String?> _pickServer({bool patient = false}) async {
    final candidates = [localUrl, publicUrl].where((e) => e.isNotEmpty).toSet().toList();
    if (candidates.isEmpty) return null;
    for (final t in [const Duration(milliseconds: 1800), if (patient) const Duration(seconds: 4)]) {
      final probes = {for (final c in candidates) c: Api.reachable(c, timeout: t)};
      for (final c in candidates) {
        if (await probes[c]!) return c;
      }
    }
    return null;
  }

  /// Branche l'Api sur [base]. On GARDE la même instance quand elle existe (les écrans
  /// l'ont capturée dans leur initState) : on change seulement son adresse / jeton.
  void _bindApi(String base) {
    final a = api;
    if (a?.baseUrl != base) {
      _serverGeneration++;
      _clearLibraryConfiguration();
    }
    if (a != null) {
      a.baseUrl = base;
      a.token = token;
    } else {
      api = Api(base, token: token);
    }
    api!.onUnauthorized = _onUnauthorized;
  }

  /// Essaie l'URL locale puis publique ; configure l'API sur celle qui répond.
  /// Serveur injoignable + compte déjà connu → MODE HORS-LIGNE (plus l'écran de
  /// configuration) : catalogue en cache + Téléchargements, nouvel essai auto.
  /// [silent] : tentative en arrière-plan (pas de splash, l'écran reste en place).
  Future<void> resolveServer({bool silent = false}) async {
    if (_resolvingNow) return;
    _resolvingNow = true;
    if (silent) {
      reconnecting = true;
    } else {
      resolving = true;
      error = null;
    }
    notifyListeners();
    try {
      final reachable = await _pickServer(patient: !silent);
      if (reachable == null) {
        await _enterOffline();
        return;
      }
      activeUrl = reachable;
      serverReachable = true;
      error = null;
      _retryTimer?.cancel();
      _retryTimer = null;
      unawaited(_prefs.setString('last_url', reachable));
      _bindApi(reachable);
      if (token != null) {
        var res = await api!.meChecked();
        // Hoquet réseau alors que le serveur venait de répondre : 2 essais de plus.
        for (var i = 0; i < 2 && res.state == AuthCheck.network; i++) {
          await Future.delayed(Duration(milliseconds: 800 * (i + 1)));
          res = await api!.meChecked();
        }
        switch (res.state) {
          case AuthCheck.ok:
            user = res.user;
            _cacheUser();
          case AuthCheck.unauthorized:
            // SEUL un vrai 401 déconnecte.
            await _expireSession();
          case AuthCheck.network:
            // Jeton GARDÉ : on continue avec le compte connu (sinon écran de connexion,
            // mais le jeton reste enregistré pour le prochain démarrage).
            user ??= _cachedUser();
        }
      }
      if (!silent) resolving = false;
      _lastForegroundCheck = DateTime.now();   // jeton tout juste vérifié
      Downloads.instance?.bindSmartAccount(user?.id ?? 0);
      notifyListeners();
      unawaited(_syncRemoteNotices());
      if (loggedIn) {
        _watchCatalog();
        loadCatalog();
        unawaited(syncOfflineProgress());
        unawaited(_learnPublicAddress());
      }
    } finally {
      _resolvingNow = false;
      if (!silent) resolving = false;
      reconnecting = false;
      notifyListeners();
    }
  }

  /// La box de la maison change parfois d'IP publique : le serveur la surveille (N1) et
  /// l'appli l'apprend dès qu'elle est connectée (maison ou dehors) — la prochaine sortie
  /// marche sans rien régler. Une adresse publique en NOM DE DOMAINE n'est jamais touchée.
  Future<void> _learnPublicAddress() async {
    final a = api;
    if (a == null) return;
    final ip = await a.serverPublicIp();
    if (ip == null) return;
    final cur = Uri.tryParse(publicUrl);
    final host = cur?.host ?? '';
    final isIp = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host);
    if (publicUrl.isNotEmpty && !isIp) return;
    if (host == ip) return;
    final scheme = (cur != null && cur.scheme.isNotEmpty) ? cur.scheme : 'http';
    final port = (cur != null && cur.hasPort) ? cur.port : 5174;
    publicUrl = '$scheme://$ip:$port';
    await _prefs.setString('public_url', publicUrl);
    notifyListeners();
  }

  Future<void> _enterOffline() async {
    error = tr('Serveur injoignable');
    serverReachable = false;
    _catalogGeneration++;
    loadingCatalog = false;
    activeUrl = null;
    if (token != null) user ??= _cachedUser();
    Downloads.instance?.bindSmartAccount(user?.id ?? 0);
    if (loggedIn) {
      // Une Api (injoignable) reste branchée sur le dernier serveur connu : les écrans
      // qui font `api!` ne plantent pas, leurs appels échouent proprement.
      _bindApi(_prefs.getString('last_url') ??
          (localUrl.isNotEmpty ? localUrl : publicUrl));
      if (movies.isEmpty && series.isEmpty) _loadCatalogCache();
      offline = true;
    } else {
      api = null;
    }
    _scheduleRetry();
  }

  /// Nouvel essai toutes les 20 s tant que le serveur ne répond pas.
  void _scheduleRetry() {
    _retryTimer ??= Timer.periodic(const Duration(seconds: 20), (_) {
      if (!serverReachable && !_resolvingNow) resolveServer(silent: true);
    });
  }

  /// Bouton « Réessayer » de la bannière hors-ligne.
  Future<void> retryConnection() => resolveServer(silent: true);

  // ── Utilisateur en cache (démarrage HORS-LIGNE) ───────────────────────────
  void _cacheUser() {
    final u = user;
    if (u == null) return;
    try {
      final active = _libraryLabels;
      _prefs.setString('cached_user', jsonEncode((active == null ? u : u.withLibraries(active.keys.toList())).toJson()));
    } catch (_) {}
  }

  UserModel? _cachedUser() {
    try {
      final raw = _prefs.getString('cached_user');
      if (raw == null || raw.isEmpty) return null;
      return UserModel.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } catch (_) {
      return null;
    }
  }

  // ── Jeton expiré / révoqué (401) ──────────────────────────────────────────
  // Un 401 sur une requête qui portait un jeton : on revérifie via /api/auth/me
  // (un seul 401 isolé ne suffit pas) puis on renvoie vers la connexion. Jamais de
  // repli silencieux sur la progression « anonyme » partagée de toute la famille.
  void _onUnauthorized(String path) {
    if (token == null || _checkingAuth) return;
    if (path.endsWith('/api/auth/me')) {
      _expireSession();
      return;
    }
    final a = api;
    if (a == null) return;
    _checkingAuth = true;
    a.meChecked().then((r) {
      if (r.state == AuthCheck.unauthorized) _expireSession();
    }).whenComplete(() => _checkingAuth = false);
  }

  Future<void> _expireSession() async {
    if (token == null) return;
    authExpired = true;
    await logout();
  }

  /// Lu une fois par main.dart pour afficher « Session expirée — reconnecte-toi ».
  bool consumeAuthExpired() {
    final v = authExpired;
    authExpired = false;
    return v;
  }

  Future<String?> login(String username, String password) async {
    final client = api;
    if (client == null) return tr('Serveur injoignable');
    try {
      final res = await client.login(username, password);
      return await acceptLogin(client, res);
    } catch (e) {
      return tr('Erreur de connexion');
    }
  }

  Future<String?> acceptLogin(Api client, Map<String, dynamic> result) async {
    final newToken = result['token'];
    if (!identical(api, client)) return tr('L’adresse du serveur a changé');
    if (result['ok'] != true || newToken is! String || newToken.isEmpty) {
      return '${result['error'] ?? tr('Identifiants incorrects')}';
    }
    client.token = newToken;
    final rawUser = result['user'];
    var account = rawUser is Map
        ? UserModel.fromJson(Map<String, dynamic>.from(rawUser)) : await client.me();
    if (account == null || !identical(api, client)) {
      client.token = token;
      return tr('Impossible de charger ce compte');
    }
    if (result['libraries'] is List) {
      account = account.withLibraries([for (final value in result['libraries'] as List) '$value']);
    }
    await _prefs.setString('token', newToken);
    _clearLibraryConfiguration();
    token = newToken;
    user = account;
    Downloads.instance?.bindSmartAccount(account.id);
    client.onUnauthorized = _onUnauthorized;
    _cacheUser();
    authExpired = false;
    notifyListeners();
    unawaited(_syncRemoteNotices());
    _watchCatalog();
    unawaited(loadCatalog());
    unawaited(syncOfflineProgress());
    unawaited(_learnPublicAddress());
    unawaited(_refreshAdminFlag());
    return null;
  }

  Future<void> logout() async {
    _catalogTimer?.cancel();
    _catalogTimer = null;
    _clearLibraryConfiguration();
    _movieRevision = null;
    _catalogGeneration++;
    _resumeApplied = ++_resumeRequest;
    _tvLauncherGeneration++;
    tvLauncherPublishedCount = 0;
    if (tvLauncherStatus == TvLauncherStatus.published) tvLauncherStatus = TvLauncherStatus.ready;
    loadingCatalog = false;
    // Vide AVANT de perdre le jeton : les widgets d'accueil montraient encore les
    // titres (et positions) du compte précédent.
    unawaited(HomeWidgetService.clear());
    unawaited(TvLauncherResume.clear());
    Downloads.instance?.bindSmartAccount(0);
    unawaited(configureRemoteNotices());
    token = null;
    user = null;
    movies = [];
    series = [];
    inProgress = [];
    recoRows = [];
    mostWatchedPaths = [];
    pendingRequests = 0;
    pendingIdeas = 0;
    await _prefs.remove('token');
    await _prefs.remove('cached_user');
    api?.token = null;
    if (!serverReachable) {
      // Hors-ligne sans compte : retour à l'écran de configuration (réessai auto).
      offline = false;
      api = null;
    }
    notifyListeners();
  }

  // ── Cycle de vie : retour au premier plan / mise en arrière-plan ──────────
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (booting) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(_syncRemoteNotices());
      _onForeground();
    } else if (state == AppLifecycleState.paused) {
      // Le widget « Continuer » doit refléter ce qu'on vient de regarder.
      if (loggedIn && serverReachable) HomeWidgetService.update(this);
      _publishTvResume();
      if (serverReachable && DeviceProfile.isTv && tvLauncherResumeEnabled &&
          tvLauncherStatus != TvLauncherStatus.googleTv) {
        unawaited(_refreshTvResumeOnExit());
      }
    }
  }

  Future<String?> setRemoteNotices(bool enabled) async {
    if (!enabled) {
      remoteNoticesEnabled = false;
      notifyListeners();
      await configureRemoteNotices();
      await _prefs.setBool('remote_notices_enabled', false);
      return null;
    }
    final accountToken = token;
    final endpoint = _trustedNoticeEndpoint;
    if (endpoint == null) return tr('Renseigne une adresse de serveur HTTPS dans Paramètres.');
    if (accountToken == null || !loggedIn) return tr('Connecte-toi pour recevoir des notifications.');
    await requestRemoteNoticePermission();
    if (token != accountToken) return tr('Le compte a changé. Réessaie sur ton compte connecté.');
    final status = await configureRemoteNotices(endpoint: endpoint, token: token);
    if (token != accountToken) return tr('Le compte a changé. Réessaie sur ton compte connecté.');
    if (status == 'permission_required') return tr('Autorise les notifications CinéVault dans les réglages Android.');
    if (status == 'https_required') return tr('Le serveur de notifications doit utiliser HTTPS.');
    if (status != 'scheduled') return tr('Impossible d’activer les notifications sur cet appareil.');
    remoteNoticesEnabled = true;
    notifyListeners();
    await _prefs.setBool('remote_notices_enabled', true);
    return null;
  }

  String? get _trustedNoticeEndpoint {
    for (final origin in [publicUrl, activeUrl, localUrl]) {
      final uri = Uri.tryParse(origin ?? '');
      if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty && uri.userInfo.isEmpty &&
          !uri.hasQuery && !uri.hasFragment) return uri.toString();
    }
    return null;
  }

  Future<void> _syncRemoteNotices() async {
    if (DeviceProfile.isTv) return;
    if (!remoteNoticesEnabled || !loggedIn) {
      await configureRemoteNotices();
      return;
    }
    await configureRemoteNotices(endpoint: _trustedNoticeEndpoint, token: token);
  }

  Future<void> setTvLauncherResume(bool enabled) async {
    if (enabled && (tvLauncherStatus == TvLauncherStatus.googleTv ||
        tvLauncherStatus == TvLauncherStatus.unsupported)) {
      return;
    }
    tvLauncherResumeEnabled = enabled;
    if (!enabled) {
      _tvLauncherGeneration++;
      tvLauncherPublishedCount = 0;
    }
    await _prefs.setBool('tv_launcher_resume', enabled);
    notifyListeners();
    if (enabled) {
      _publishTvResume();
    } else {
      await TvLauncherResume.clear();
    }
  }

  void _detectTvLauncher() {
    if (DeviceProfile.isTv) unawaited(_loadTvLauncherCapability());
  }

  Future<void> _loadTvLauncherCapability() async {
    final generation = _tvLauncherGeneration;
    final status = await TvLauncherResume.capability();
    if (generation != _tvLauncherGeneration) return;
    tvLauncherStatus = status;
    notifyListeners();
    if (status == TvLauncherStatus.googleTv && tvLauncherResumeEnabled) {
      unawaited(TvLauncherResume.clear());
    } else if (status == TvLauncherStatus.ready) {
      _publishTvResume();
    }
  }

  void _publishTvResume() {
    final client = api;
    final account = user?.id;
    if (!DeviceProfile.isTv || !tvLauncherResumeEnabled || client == null || account == null || !loggedIn ||
        tvLauncherStatus == TvLauncherStatus.googleTv || tvLauncherStatus == TvLauncherStatus.unsupported) {
      return;
    }
    final generation = ++_tvLauncherGeneration;
    unawaited(TvLauncherResume.publish(client, account, inProgress.where((entry) =>
      hasLibrary(entry.isEpisode ? 'series' : 'movies'))).then((result) {
        if (generation != _tvLauncherGeneration || !tvLauncherResumeEnabled || user?.id != account) return;
        if (tvLauncherStatus == result.status && tvLauncherPublishedCount == result.count) return;
        tvLauncherStatus = result.status;
        tvLauncherPublishedCount = result.count;
        notifyListeners();
      }));
  }

  Future<void> _refreshTvResumeOnExit() async {
    final accountToken = token;
    final server = _serverGeneration;
    // Le lecteur ajoute son dernier enregistrement dans le même événement de pause.
    await Future<void>.delayed(Duration.zero);
    try {
      await Future.wait(_inflightSaves.toList()).timeout(const Duration(seconds: 3));
    } catch (_) {}
    if (token == accountToken && server == _serverGeneration && tvLauncherResumeEnabled) {
      await refreshInProgress();
    }
  }

  void _onForeground() {
    if (!serverReachable) {
      if (localUrl.isNotEmpty || publicUrl.isNotEmpty) resolveServer(silent: true);
      return;
    }
    unawaited(_refreshLibraries());
    final now = DateTime.now();
    if (now.difference(_lastForegroundCheck).inSeconds < 30) return;
    _lastForegroundCheck = now;
    final a = api;
    if (a == null || token == null) return;
    final server = _serverGeneration, accountToken = token, account = user?.id;
    // Jeton toujours valable ? (l'app TV reste des semaines en mémoire)
    a.meChecked().then((r) {
      if (!_sameScope(a, server, accountToken, account)) return;
      switch (r.state) {
        case AuthCheck.ok:
          if (r.user != null) {
            final previous = libraryNavigationKey;
            user = r.user;
            _cacheUser();
            if (previous != libraryNavigationKey) notifyListeners();
          }
          // Reprises faites entre-temps sur le web / un autre appareil.
          refreshInProgress();
          syncOfflineProgress();
          refreshAdminCounts();
        case AuthCheck.unauthorized:
          _expireSession();
        case AuthCheck.network:
          resolveServer(silent: true);   // réseau changé (Wi-Fi ⇄ 4G) : re-choisit l'URL
      }
    });
  }

  @override
  void dispose() {
    _catalogGeneration++;
    _resumeApplied = ++_resumeRequest;
    _tvLauncherGeneration++;
    DeviceProfile.changes.removeListener(_detectTvLauncher);
    WidgetsBinding.instance.removeObserver(this);
    _retryTimer?.cancel();
    _catalogTimer?.cancel();
    _catalogTimer = null;
    _clearLibraryConfiguration();
    super.dispose();
  }

  void _clearLibraryConfiguration() {
    _libraryLabels = null;
    _lastLibraryCheck = null;
    _libraryRequest = null;
  }

  void _watchCatalog() {
    unawaited(_refreshLibraries());
    _catalogTimer ??= Timer.periodic(const Duration(seconds: 6), (_) {
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      unawaited(_refreshLibraries());
      unawaited(_pollMovieRevision());
    });
  }

  Future<void> _refreshLibraries() async {
    final client = api;
    final now = DateTime.now();
    final checked = _lastLibraryCheck;
    if (client == null || !loggedIn || !serverReachable || _libraryRequest != null ||
        (checked != null && now.difference(checked) < const Duration(seconds: 30))) {
      return;
    }
    final server = _serverGeneration, accountToken = token, account = user?.id;
    final request = _libraryRequest = Object();
    _lastLibraryCheck = now;
    try {
      final libraries = await client.playerLibraries();
      if (libraries == null || !identical(_libraryRequest, request) ||
          !_sameScope(client, server, accountToken, account) || mapEquals(_libraryLabels, libraries)) {
        return;
      }
      final hadMovies = hasLibrary('movies'), hadSeries = hasLibrary('series');
      _libraryLabels = libraries;
      final showMovies = hasLibrary('movies'), showSeries = hasLibrary('series');
      if (!showMovies) movies = [];
      if (!showSeries) series = [];
      final videoChanged = hadMovies != showMovies || hadSeries != showSeries;
      if (videoChanged) {
        inProgress = inProgress.where((item) => hasLibrary(item.isEpisode ? 'series' : 'movies')).toList();
      }
      _cacheUser();
      notifyListeners();
      if (videoChanged) {
        _publishTvResume();
        unawaited(loadCatalog());
      }
    } finally {
      if (identical(_libraryRequest, request)) _libraryRequest = null;
    }
  }

  Future<void> _pollMovieRevision() async {
    final a = api;
    final accountToken = token;
    if (_pollingMovies || loadingCatalog || !serverReachable || !loggedIn ||
        !hasLibrary('movies') || a == null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    bool current() => _catalogTimer != null && identical(api, a) && token == accountToken &&
        !loadingCatalog && hasLibrary('movies');
    _pollingMovies = true;
    try {
      final revision = await a.movieRevision();
      if (!current() || revision == null || revision == _movieRevision) return;
      final refreshed = await a.movies();
      if (!current()) return;
      movies = refreshed.where((m) => !_isJunk(m.title, m.filePath)).toList();
      _movieRevision = revision;
      _saveCatalogCache();
      notifyListeners();
      await refreshInProgress();
    } catch (_) {
      // Retry when the server is reachable again.
    } finally {
      _pollingMovies = false;
    }
  }

  Future<void> loadCatalog() async {
    final client = api;
    if (client == null) return;
    if (!serverReachable) {
      // Hors-ligne : pas d'appel voué à l'échec (et on ne quitte pas le mode
      // hors-ligne faute de cache) → on retente plutôt la connexion.
      unawaited(retryConnection());
      return;
    }
    final generation = ++_catalogGeneration;
    final request = ++_resumeRequest;
    final server = _serverGeneration;
    final accountToken = token;
    final account = user?.id;
    loadingCatalog = true;
    catalogError = false;
    notifyListeners();

    // Chaque appel est indépendant : un échec (timeout, etc.) ne vide plus
    // tout le catalogue — on garde ce qui a pu être chargé.
    List<Movie>? loadedMovies;
    List<Series>? loadedSeries;
    bool current() => generation == _catalogGeneration && _sameScope(client, server, accountToken, account);
    await Future.wait([
      () async {
        try {
          loadedMovies = hasLibrary('movies')
              ? (await client.movies()).where((m) => !_isJunk(m.title, m.filePath)).toList()
              : [];
        } catch (_) {}
      }(),
      () async {
        try {
          loadedSeries = hasLibrary('series')
              ? (await client.series()).where((s) => !_isJunk(s.name, '')).toList()
              : [];
        } catch (_) {}
      }(),
      () async {
        // null = échec réseau → on GARDE la rangée « Reprendre » déjà affichée.
        try {
          final resume = await client.inProgressOrNull();
          if (current() && _applyInProgress(resume, request)) {
            notifyListeners();
            _publishTvResume();
            _updateSmartEpisodes();
          }
        } catch (_) {}
      }(),
    ]);

    if (!current()) return;
    final moviesOk = loadedMovies != null;
    final seriesOk = loadedSeries != null;
    if (loadedMovies case final result?) movies = result;
    if (loadedSeries case final result?) series = result;

    if (moviesOk || seriesOk || movies.isNotEmpty || series.isNotEmpty) {
      // Réseau OK → on met à jour le cache offline et on sort du mode hors-ligne.
      offline = false;
      _saveCatalogCache();
    } else {
      // Réseau KO → on retombe sur le cache local pour parcourir la biblio hors-ligne.
      final restored = _loadCatalogCache();
      offline = restored;
    }

    // Erreur seulement si on n'a vraiment rien à montrer (même pas de cache).
    catalogError = !moviesOk && movies.isEmpty && series.isEmpty;
    loadingCatalog = false;
    notifyListeners();
    if (!offline) {
      checkRequestUpdates();
      _loadReco();
      _checkNewContent();
      refreshAdminCounts(force: true);
    }
    // Met à jour le widget Android « Continuer à regarder » (sans bloquer).
    if (!offline) HomeWidgetService.update(this);
  }

  /// Recharge la liste « Reprendre la lecture » (après reset de progression p.ex.)
  /// ET le widget Android « Continuer » (sinon il gardait une position périmée).
  /// Échec réseau → la liste affichée est conservée (jamais vidée).
  Future<void> refreshInProgress() async {
    final a = api;
    if (a == null || !serverReachable || !loggedIn) return;
    final accountToken = token;
    final account = user?.id;
    final server = _serverGeneration;
    final request = ++_resumeRequest;
    final list = await a.inProgressOrNull();
    if (!_sameScope(a, server, accountToken, account) || !_applyInProgress(list, request)) return;
    notifyListeners();
    HomeWidgetService.update(this);
    _publishTvResume();
    _updateSmartEpisodes();
  }

  bool _sameScope(Api client, int server, String? accountToken, int? account) =>
      identical(api, client) && _serverGeneration == server && token == accountToken && user?.id == account;

  bool _applyInProgress(List<InProgress>? list, int request) {
    if (list == null || request <= _resumeApplied) return false;
    _resumeApplied = request;
    inProgress = list.where((item) => hasLibrary(item.isEpisode ? 'series' : 'movies') && !_isJunk(item.title, item.filePath)).toList();
    _lastInProgressRefresh = DateTime.now();
    return true;
  }

  void _updateSmartEpisodes() {
    final client = api;
    final account = user?.id;
    final downloads = Downloads.instance;
    if (downloads == null || client == null || account == null || !loggedIn || !hasLibrary('series')) {
      return;
    }
    downloads.bindSmartAccount(account);
    downloads.updateSmartEpisodes(client, inProgress);
  }

  /// Comme [refreshInProgress] mais ignoré si la liste a été relue il y a moins de
  /// [maxAge] (retour au premier plan, onglet réaffiché…).
  Future<void> refreshInProgressIfStale({Duration maxAge = const Duration(seconds: 30)}) async {
    if (DateTime.now().difference(_lastInProgressRefresh) < maxAge) return;
    await refreshInProgress();
  }

  // ════════════ PROGRESSION DE LECTURE (lecteur ⇄ serveur ⇄ hors-ligne) ════════════

  /// SAUVEGARDE UNIQUE de la position — à appeler par le lecteur (toutes les ~8 s, à
  /// la pause, en arrière-plan, au dispose) ET par le mini-lecteur, À LA PLACE de
  /// `api.saveProgress` / `api.saveSeriesProgress` :
  ///  - met à jour tout de suite la rangée « Reprendre » (optimiste, sans réseau) ;
  ///  - envoie au serveur (film ou épisode selon [isSeries]) ;
  ///  - lecture d'un fichier TÉLÉCHARGÉ ([offlineKey] = `item.progressKey`) : garde
  ///    AUSSI la position sur le téléphone → reprise sans réseau ;
  ///  - serveur injoignable / envoi refusé → position gardée en FILE D'ATTENTE et
  ///    poussée au retour en ligne ([syncOfflineProgress]).
  /// [filePath] peut être vide (vieux téléchargement sans chemin serveur) : sauvegarde
  /// locale seulement. Renvoie true si le serveur a accepté.
  ///
  /// Arbitrage multi-appareils (R13) : [sessionId] = identifiant de l'INSTANCE du lecteur
  /// (`Api.newPlaybackSessionId()`, un par lecteur ouvert, repassé à chaque sauvegarde)
  /// et [playing] = la vidéo défilait-elle ? Le serveur refuse qu'une session EN PAUSE
  /// écrase la position écrite par une autre session (autre appareil) ; en lecture, ou
  /// titre terminé, l'écriture passe toujours.
  Future<bool> saveProgress({
    required String filePath,
    required int position,
    required int duration,
    bool isSeries = false,
    String? offlineKey,
    String? sessionId,
    bool? playing,
  }) {
    final f = _saveProgress(filePath, position, duration, isSeries, offlineKey, sessionId, playing);
    _inflightSaves.add(f);
    f.whenComplete(() => _inflightSaves.remove(f));
    return f;
  }

  Future<bool> _saveProgress(String filePath, int position, int duration, bool isSeries, String? offlineKey,
      [String? sessionId, bool? playing]) async {
    if (position < 0) return false;
    final key = offlineKey ?? (filePath.isNotEmpty ? OfflineProgress.keyFor(filePath: filePath) : '');
    if (filePath.isNotEmpty) noteProgress(filePath, position, duration);
    final uid = user?.id ?? 0;
    final a = api;
    final canSend = filePath.isNotEmpty && a != null && token != null && serverReachable;
    if (!canSend) {
      if (key.isNotEmpty) {
        await OfflineProgress.save(key: key, pos: position, dur: duration, filePath: filePath,
            isSeries: isSeries, uid: uid, pending: filePath.isNotEmpty);
      }
      return false;
    }
    final ok = isSeries
        ? await a.saveSeriesProgress(filePath, position, duration, sessionId: sessionId, playing: playing)
        : await a.saveProgress(filePath, position, duration, sessionId: sessionId, playing: playing);
    if (!ok) {
      await OfflineProgress.save(key: key, pos: position, dur: duration, filePath: filePath,
          isSeries: isSeries, uid: uid, pending: true);
    } else {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (offlineKey != null) {
        // Téléchargement lu EN LIGNE : position locale à jour pour la reprise hors-ligne.
        await OfflineProgress.save(key: key, pos: position, dur: duration, filePath: filePath,
            isSeries: isSeries, uid: uid, pending: false);
      }
      // Une ancienne position en attente ne doit plus écraser celle-ci plus tard.
      await OfflineProgress.markSynced(key, now);
    }
    return ok;
  }

  /// Mise à jour OPTIMISTE de « Reprendre » (sans réseau) : la carte et sa barre sont
  /// justes dès le retour du lecteur. Titre terminé (C4) → retiré de la rangée.
  void noteProgress(String filePath, int position, int duration) {
    final i = inProgress.indexWhere((x) => x.filePath == filePath);
    if (i < 0) return;                       // nouveau titre : la relecture serveur l'ajoutera
    final old = inProgress[i];
    final upd = old.withPosition(position, duration);
    final list = [...inProgress]..removeAt(i);
    if (!upd.finished) list.insert(0, upd);
    _resumeApplied = ++_resumeRequest;
    inProgress = list;
    // Pas de reconstruction toutes les 8 s pour rien : seulement si l'ordre, l'état
    // « terminé » ou la barre (≥ 1 %) change.
    if (i != 0 || upd.finished || (upd.pct - old.pct).abs() >= 1) notifyListeners();
  }

  /// À appeler par les écrans AU RETOUR DU LECTEUR :
  /// `Navigator.push(…PlayerScreen…).then((_) => app.afterPlayback());`
  /// Attend que les dernières sauvegardes (celle du dispose du lecteur comprise, si
  /// elle passe par [saveProgress]) soient écrites, PUIS relit « Reprendre » et le
  /// widget d'accueil. [lastSave] : un Future de sauvegarde supplémentaire à attendre.
  Future<void> afterPlayback({Future<void>? lastSave}) async {
    // Laisse le dispose() du lecteur lancer sa dernière sauvegarde.
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final waits = <Future<void>>[
      if (lastSave != null) lastSave,
      ..._inflightSaves.map((f) => f.then((_) {})),
    ];
    if (waits.isNotEmpty) {
      try {
        await Future.wait(waits).timeout(const Duration(seconds: 6));
      } catch (_) {}
    }
    await refreshInProgress();
    WatchHistory.changed(); // un visionnage terminé entre dans l'historique du profil
  }

  /// Position FRAÎCHE de reprise d'un fichier (serveur, avec un délai court), à lire
  /// au tap sur une carte « Reprendre » / un widget au lieu de la position en cache
  /// (qui peut dater d'avant une lecture sur le web ou la TV). 0 si le titre est
  /// terminé (C4 : « Revoir » repart du début). Une position locale plus récente et
  /// pas encore synchronisée (hors-ligne) l'emporte. [fallback] si rien n'est connu.
  Future<int> resumePositionFor(String filePath, {bool isSeries = false, int fallback = 0}) async {
    if (filePath.isEmpty) return fallback;
    final local = await OfflineProgress.get(OfflineProgress.keyFor(filePath: filePath));
    final a = api;
    ProgressInfo? srv;
    if (a != null && serverReachable && loggedIn) {
      srv = await a.progress(filePath, series: isSeries, timeout: const Duration(milliseconds: 900));
    }
    int localResume() {
      final pos = (local?['pos'] as num?)?.toInt() ?? 0;
      final dur = (local?['dur'] as num?)?.toInt() ?? 0;
      return isFinishedAt(pos, dur) ? 0 : pos;
    }
    if (srv != null) {
      final lts = (local?['ts'] as num?)?.toInt() ?? 0;
      final localNewer = local != null && local['pending'] == true &&
          (srv.updatedAt == 0 || lts > srv.updatedAt);
      return localNewer ? localResume() : srv.resumeAt;
    }
    if (local != null) return localResume();
    return fallback;
  }

  /// Position de départ d'un film/épisode TÉLÉCHARGÉ (lecture locale) : la plus
  /// fraîche entre le téléphone et le serveur (si joignable) ; 0 si terminé.
  Future<int> startPositionForDownload(DownloadItem it) async {
    if (it.filePath.isNotEmpty) {
      final local = await OfflineProgress.resumeAt(it.progressKey);
      final r = await resumePositionFor(it.filePath, isSeries: it.isSeries, fallback: local);
      return r;
    }
    return OfflineProgress.resumeAt(it.progressKey);
  }

  /// Pousse au serveur les positions prises HORS-LIGNE (ou dont l'envoi a échoué),
  /// sans jamais écraser une progression plus récente faite sur un autre appareil :
  /// comparaison à `updated_at` serveur quand il est exposé, sinon on ne fait jamais
  /// RECULER la position serveur (sauf titre terminé hors-ligne → « vu »).
  Future<void> syncOfflineProgress() async {
    final a = api;
    final u = user;
    if (_syncing || a == null || u == null || !serverReachable) return;
    _syncing = true;
    var pushed = 0;
    try {
      for (final e in await OfflineProgress.pending()) {
        final m = e.value;
        final fp = '${m['filePath'] ?? ''}';
        final ts = (m['ts'] as num?)?.toInt() ?? 0;
        if (fp.isEmpty) {
          await OfflineProgress.markSynced(e.key, ts);
          continue;
        }
        final euid = (m['uid'] as num?)?.toInt() ?? 0;
        if (euid != 0 && euid != u.id) continue;   // position d'un autre compte : attend SA connexion
        final pos = (m['pos'] as num?)?.toInt() ?? 0;
        final dur = (m['dur'] as num?)?.toInt() ?? 0;
        final ser = m['isSeries'] == true;
        final srv = await a.progress(fp, series: ser);
        if (srv == null) break;                    // serveur retombé : on réessaiera
        final bool push;
        if (srv.updatedAt > 0) {
          push = ts >= srv.updatedAt;
        } else {
          push = isFinishedAt(pos, dur) || srv.position <= pos + 30;
        }
        if (push) {
          final ok = ser
              ? await a.saveSeriesProgress(fp, pos, dur, clientTs: ts)
              : await a.saveProgress(fp, pos, dur, clientTs: ts);
          if (!ok) break;
          pushed++;
        }
        await OfflineProgress.markSynced(e.key, ts);
      }
    } catch (_) {
    } finally {
      _syncing = false;
    }
    if (pushed > 0) await refreshInProgress();
  }

  // « Marquer comme vu » depuis « Reprendre » : marque vu (film OU épisode) ET remet la
  // progression à zéro → l'item DISPARAÎT de la reprise. Optimiste puis rafraîchit.
  Future<void> markResumeWatched(InProgress ip) async {
    if (api == null) return;
    _resumeApplied = ++_resumeRequest;
    inProgress = inProgress.where((x) => x.filePath != ip.filePath).toList();
    for (final m in movies) { if (m.filePath == ip.filePath) m.watchStatus = 'watched'; }
    notifyListeners();
    final marked = await api!.setWatchStatus(ip.filePath, 'watched');
    await api!.resetProgress(ip.filePath);
    unawaited(OfflineProgress.remove(OfflineProgress.keyFor(filePath: ip.filePath)));
    await refreshInProgress();
    if (marked) WatchHistory.changed(); // « Marqué vu », daté, dans le profil
  }

  // Retire un item de « Reprendre » (progression à zéro) SANS le marquer vu.
  Future<void> removeFromResume(InProgress ip) async {
    if (api == null) return;
    _resumeApplied = ++_resumeRequest;
    inProgress = inProgress.where((x) => x.filePath != ip.filePath).toList();
    notifyListeners();
    await api!.resetProgress(ip.filePath);
    unawaited(OfflineProgress.remove(OfflineProgress.keyFor(filePath: ip.filePath)));
    await refreshInProgress();
  }

  // Notif « nouveau contenu » — compare au dernier check, notifie si du neuf au scan.
  Future<void> _checkNewContent() async {
    if (api == null) return;
    try {
      final p = await SharedPreferences.getInstance();
      final last = p.getString('cv_last_content_check') ?? '';
      final res = await api!.newContent(last);
      final now = '${res['now'] ?? ''}';
      if (last.isEmpty) {
        if (now.isNotEmpty) await p.setString('cv_last_content_check', now); // baseline, pas de notif
        return;
      }
      final mv = (res['movies'] as List?) ?? const [];
      final ep = (res['episodes'] as List?) ?? const [];
      // ── SÉRIES SUIVIES : celles que tu es en train de regarder (Reprendre).
      //    Un nouvel épisode d'une de ces séries = notif CIBLÉE (signal fort),
      //    nommée, séparée du « nouveau contenu » générique.
      String norm(String s) => s.toLowerCase().trim();
      final followed = <String>{
        for (final ip in inProgress) if (ip.isEpisode && ip.title.isNotEmpty) norm(ip.title),
      };
      final followedShows = <String>{}; // noms d'affichage, dédoublonnés
      final otherEp = <dynamic>[];
      for (final e in ep) {
        final show = '${(e as Map)['show'] ?? ''}';
        if (show.isNotEmpty && followed.contains(norm(show))) {
          followedShows.add(show);
        } else {
          otherEp.add(e);
        }
      }
      if (followedShows.isNotEmpty) {
        final names = followedShows.take(3).join(', ');
        final more = followedShows.length > 3 ? ' +${followedShows.length - 3}' : '';
        final title = followedShows.length == 1
            ? tr('📺 {show} : nouvel épisode !', {'show': followedShows.first})
            : tr('📺 Nouveaux épisodes de tes séries');
        await notify(title, followedShows.length == 1 ? tr('Un nouvel épisode est dispo') : '$names$more');
      }
      // ── Notif GÉNÉRIQUE : films + épisodes NON suivis (évite le doublon).
      if (mv.isNotEmpty || otherEp.isNotEmpty) {
        final parts = <String>[];
        if (mv.isNotEmpty) parts.add(trn(mv.length, '{n} film', '{n} films'));
        if (otherEp.isNotEmpty) parts.add(trn(otherEp.length, '{n} épisode', '{n} épisodes'));
        String sample = '';
        if (mv.isNotEmpty) {
          sample = '${(mv.first as Map)['title'] ?? ''}';
        } else if (otherEp.isNotEmpty) {
          sample = '${(otherEp.first as Map)['show'] ?? ''}';
        }
        await notify(tr('🎬 Nouveau contenu ajouté'),
            '${parts.join(' · ')}${sample.isNotEmpty ? tr(' — ex. {sample}', {'sample': sample}) : ''}');
      }
      if (now.isNotEmpty) await p.setString('cv_last_content_check', now);
    } catch (_) {}
  }

  // Recommandations « Parce que tu as regardé X » (chargées en arrière-plan).
  Future<void> _loadReco() async {
    if (api == null) return;
    try {
      recoRows = await api!.recommendations();
      notifyListeners();
    } catch (_) {}
    // Films les plus regardés (vide si la prod n'a pas encore l'endpoint).
    try {
      mostWatchedPaths = await api!.mostWatched();
      notifyListeners();
    } catch (_) {}
  }

  /// Films « Les plus regardés » de l'accueil, sous forme de Movie de la biblio.
  List<Movie> mostWatchedMovies({int limit = 20}) {
    if (mostWatchedPaths.isEmpty) return [];
    final byPath = {for (final m in movies) m.filePath: m};
    final out = <Movie>[];
    for (final p in mostWatchedPaths) {
      final m = byPath[p];
      if (m != null && m.hasImage) out.add(m);
      if (out.length >= limit) break;
    }
    return out;
  }

  // ── Cache offline des métadonnées (parcours sans réseau ; lecture impossible) ──
  // Des milliers de fiches : l'écriture se fait à part (sur le fil de l'écran elle
  // figeait l'affichage) et seulement si quelque chose a changé.
  int _cacheSeq = 0;
  void _saveCatalogCache() => unawaited(_writeCatalogCache(++_cacheSeq));

  Future<void> _writeCatalogCache(int seq) async {
    try {
      final (mj, sj) = await compute(_encodeCatalog, (
        [for (final m in movies) m.toJson()],
        [for (final s in series) s.toJson()],
      ));
      if (seq != _cacheSeq) return; // une liste plus récente arrive
      if (_prefs.getString('cv_cache_movies') != mj) await _prefs.setString('cv_cache_movies', mj);
      if (_prefs.getString('cv_cache_series') != sj) await _prefs.setString('cv_cache_series', sj);
    } catch (_) {}
  }

  bool _loadCatalogCache() {
    try {
      final mj = _prefs.getString('cv_cache_movies');
      final sj = _prefs.getString('cv_cache_series');
      if (mj != null && hasLibrary('movies')) {
        movies = (jsonDecode(mj) as List).whereType<Map>()
            .map((e) => Movie.fromJson(Map<String, dynamic>.from(e))).toList();
      }
      if (sj != null && hasLibrary('series')) {
        series = (jsonDecode(sj) as List).whereType<Map>()
            .map((e) => Series.fromJson(Map<String, dynamic>.from(e))).toList();
      }
      return movies.isNotEmpty || series.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Relit `is_admin` (/api/auth/me) — après une connexion, dont la réponse ne le porte pas.
  Future<void> _refreshAdminFlag() async {
    final a = api;
    if (a == null || token == null) return;
    final server = _serverGeneration, accountToken = token, account = user?.id;
    final r = await a.meChecked();
    if (r.state != AuthCheck.ok || r.user == null || !_sameScope(a, server, accountToken, account)) return;
    final changed = r.user!.isAdmin != isAdmin || '${r.user!.libraries}' != '${user?.libraries}';
    user = r.user;
    _cacheUser();
    if (changed) {
      notifyListeners();
      refreshAdminCounts(force: true);
    }
  }

  /// ADMIN : compte les demandes de films en attente (`pending`) et les idées nouvelles
  /// (`new`) → badge de « Plus ». Au plus une relecture par minute (sauf [force]). Un échec
  /// réseau garde les compteurs affichés. Compte non admin : tout à 0, aucun appel.
  Future<void> refreshAdminCounts({bool force = false}) async {
    final a = api;
    if (a == null || !isAdmin || !serverReachable) {
      if (!isAdmin && (pendingRequests != 0 || pendingIdeas != 0)) {
        pendingRequests = 0;
        pendingIdeas = 0;
        notifyListeners();
      }
      return;
    }
    final now = DateTime.now();
    if (!force && now.difference(_lastAdminCounts).inSeconds < 60) return;
    _lastAdminCounts = now;
    int? req, ideas;
    try {
      final d = await a.requests();
      if (d['error'] != true && d['stale'] != true && d['requests'] is List) {
        req = (d['requests'] as List).whereType<Map>().where((r) => '${r['status']}' == 'pending').length;
      }
    } catch (_) {}
    try {
      final d = await a.suggestions();
      if (d['suggestions'] is List) {
        ideas = (d['suggestions'] as List).whereType<Map>().where((r) => '${r['status']}' == 'new').length;
      }
    } catch (_) {}
    final nr = req ?? pendingRequests, ni = ideas ?? pendingIdeas;
    if (nr != pendingRequests || ni != pendingIdeas) {
      pendingRequests = nr;
      pendingIdeas = ni;
      notifyListeners();
    }
  }

  /// Notifie (localement) quand le statut d'une de tes demandes a changé.
  Future<void> checkRequestUpdates() async {
    if (api == null) return;
    try {
      final d = await api!.requests();
      // Réponse de secours (réseau KO) : ne pas écraser le suivi des statuts.
      if (d['error'] == true || d['stale'] == true) return;
      final reqs = (d['requests'] as List?) ?? [];
      final prev = Map<String, dynamic>.from(
          jsonDecode(_prefs.getString('req_status') ?? '{}') as Map);
      final now = <String, dynamic>{};
      const labels = {'added': 'ajoutée ✓', 'accepted': 'acceptée', 'refused': 'refusée'};
      for (final r in reqs) {
        final m = Map<String, dynamic>.from(r as Map);
        final id = '${m['id']}';
        final st = '${m['status']}';
        now[id] = st;
        final old = prev[id];
        if (old != null && old != st && labels.containsKey(st)) {
          await notify(tr('Ta demande a été {status}', {'status': tr(labels[st]!)}), '${m['title']}');
        }
      }
      await _prefs.setString('req_status', jsonEncode(now));
    } catch (_) {}
  }

  // ── Avatar (synchronisé avec le web) ──────────────────────────────────────
  String get avatarFullUrl =>
      (user != null && user!.avatarUrl.isNotEmpty && api != null) ? api!.fullUrl(user!.avatarUrl) : '';

  Future<bool> changeAvatar(String filePath) async {
    if (api == null) return false;
    final url = await api!.uploadAvatar(filePath);
    if (url == null) return false;
    // me() = null sur un simple hoquet réseau : ne JAMAIS vider l'utilisateur (ça
    // renvoyait à l'écran de connexion). Un vrai 401 passe par _onUnauthorized.
    final fresh = await api!.me();
    if (fresh != null) {
      user = fresh;
      _cacheUser();
    }
    notifyListeners();
    return true;
  }

  // ── Favoris ───────────────────────────────────────────────────────────────
  List<Movie> get favorites => movies.where((m) => m.favorite).toList();

  /// Séries de « Ma liste » (C6, favori PAR COMPTE, champ `favorite` de /api/series).
  List<Series> get favoriteSeries => series.where((s) => s.favorite && s.hasImage).toList();

  /// À appeler après avoir changé le favori d'une série ailleurs (fiche série) :
  /// « Ma liste » (accueil, onglet) suit tout de suite, sans relire le catalogue.
  void noteSeriesFavorite(String showKey, bool favorite) {
    var changed = false;
    for (final s in series) {
      if (s.showKey == showKey && s.favorite != favorite) {
        s.favorite = favorite;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  DateTime _lastSeriesFavSync = DateTime.fromMillisecondsSinceEpoch(0);

  /// Resynchronise les favoris SÉRIES avec le serveur (/api/series) — au retour d'une
  /// fiche série ou à l'ouverture de « Ma liste ». Au plus une fois toutes les 20 s (sauf
  /// [force]) ; un échec réseau ne change rien.
  Future<void> refreshSeriesFavorites({bool force = false}) async {
    final a = api;
    if (a == null || !serverReachable || series.isEmpty) return;
    final now = DateTime.now();
    if (!force && now.difference(_lastSeriesFavSync).inSeconds < 20) return;
    _lastSeriesFavSync = now;
    final f = await a.seriesFacets();
    if (f == null) return;
    var changed = false;
    for (final s in series) {
      final e = f[s.showKey];
      if (e == null) continue;
      final fav = e['favorite'] == true;
      if (s.favorite != fav) {
        s.favorite = fav;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  Future<void> toggleFavorite(Movie m) async {
    m.favorite = !m.favorite;
    notifyListeners();
    await api?.toggleFavorite(m.filePath, m.favorite);
  }

  // Marque un film vu / non-vu (menu appui long). Optimiste, ANNULÉ si le serveur
  // refuse (avant : l'interface restait « vue » sans rien côté serveur). false = échec
  // → l'appelant affiche un message d'erreur.
  Future<bool> setWatched(Movie m, bool watched) async {
    final old = m.watchStatus;
    m.watchStatus = watched ? 'watched' : '';
    notifyListeners();
    final ok = await api?.setWatchStatus(m.filePath, m.watchStatus) ?? false;
    if (!ok) {
      m.watchStatus = old;
      notifyListeners();
    } else {
      WatchHistory.changed(); // le profil affiche le marquage, daté (« Marqué vu »)
    }
    return ok;
  }

  // ── « Déjà vu » : films marqués vus, les plus récents d'abord ───────────────
  List<Movie> get watchedMovies {
    final w = movies.where((m) => m.watched && m.hasImage).toList()
      ..sort((a, b) => b.addedTs.compareTo(a.addedTs));
    return w;
  }

  // Séries entièrement vues (toutes les épisodes vues — calculé serveur).
  List<Series> get watchedSeries =>
      series.where((s) => s.watched && s.hasImage).toList();

  // Marque un épisode vu / non-vu (met à jour l'objet local + serveur). false = refusé
  // par le serveur (changement annulé).
  Future<bool> setEpisodeWatched(Episode e, bool watched) async {
    final old = e.watchStatus;
    e.watchStatus = watched ? 'watched' : '';
    notifyListeners();
    final ok = await api?.setWatchStatus(e.filePath, e.watchStatus) ?? false;
    if (!ok) {
      e.watchStatus = old;
      notifyListeners();
      return false;
    }
    // « Reprendre » avance au PROCHAIN épisode dès qu'on en coche un comme vu : on
    // recharge la rangée tout de suite, sans attendre un retour à l'accueil.
    await refreshInProgress();
    WatchHistory.changed(); // le profil affiche le marquage, daté (« Marqué vu »)
    return true;
  }

  // Marque toute une saison (ou la série) vue / non-vue en UN appel serveur
  // (/api/watched/batch) ; serveur pas encore relancé → appels unitaires en série.
  // Optimiste puis ANNULÉ en cas d'échec : renvoie false → l'appelant affiche une
  // erreur au lieu du message de succès.
  Future<bool> setSeasonWatched(List<Episode> eps, bool watched) async {
    if (eps.isEmpty) return true;
    final status = watched ? 'watched' : '';
    // Ordre S/E : le serveur date les lignes dans cet ordre (« dernier épisode vu »).
    final ordered = [...eps]..sort((a, b) {
        final s = a.seasonNumber.compareTo(b.seasonNumber);
        return s != 0 ? s : a.episodeNumber.compareTo(b.episodeNumber);
      });
    final before = {for (final e in ordered) e: e.watchStatus};
    for (final e in ordered) {
      e.watchStatus = status;
    }
    notifyListeners();
    void restore(Iterable<Episode> list) {
      for (final e in list) {
        e.watchStatus = before[e] ?? '';
      }
      notifyListeners();
    }
    final a = api;
    if (a == null) {
      restore(ordered);
      return false;
    }
    final batch = await a.setWatchedBatch(ordered.map((e) => e.filePath).toList(), watched);
    if (batch == false) {
      restore(ordered);                      // lot refusé : tout revient comme avant
      return false;
    }
    var failed = const <Episode>[];
    if (batch == null) {
      // Ancien serveur : un appel par épisode, en notant les échecs.
      failed = <Episode>[];
      for (final e in ordered) {
        if (!await a.setWatchStatus(e.filePath, status)) failed.add(e);
      }
      if (failed.isNotEmpty) restore(failed); // seuls les épisodes REFUSÉS sont annulés
    }
    // Saison entière cochée : la rangée « Reprendre » saute à la saison suivante.
    if (failed.length < ordered.length) {
      await refreshInProgress();
      WatchHistory.changed(); // marquages datés visibles dans le profil
    }
    return failed.isEmpty;
  }

  // ── Rangées par genre (accueil) ───────────────────────────────────────────
  Map<String, List<Movie>> genreRows() {
    // Films AVEC affiche, triés par récemment ajoutés (added_at desc) → chaque
    // rangée commence par les nouveautés, jamais le même ordre figé.
    final withImg = movies.where((m) => m.hasImage).toList()
      ..sort((a, b) => b.addedTs.compareTo(a.addedTs));
    final byGenre = <String, List<Movie>>{};
    for (final m in withImg) {
      for (final g in m.genres) {
        (byGenre[g] ??= []).add(m);
      }
    }
    final genres = byGenre.entries.where((e) => e.value.length >= 6).toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));

    // Dédup inter-rangées : on privilégie les films pas encore montrés ailleurs,
    // pour ne PLUS voir les 3-4 mêmes films répétés dans Familial/Animation/etc.
    final used = <String>{};
    final rows = <String, List<Movie>>{};
    for (final e in genres.take(8)) {
      final fresh = e.value.where((m) => !used.contains(m.filePath)).toList();
      final pick = (fresh.length >= 10
              ? fresh
              : [...fresh, ...e.value.where((m) => used.contains(m.filePath))])
          .take(24)
          .toList();
      for (final m in pick.take(14)) {
        used.add(m.filePath); // les premiers de la rangée ne se répéteront plus
      }
      if (pick.isNotEmpty) rows[e.key] = pick;
    }
    return rows;
  }

  /// Films récemment AJOUTÉS à la bibliothèque (added_at desc, sinon cached_at) — pour
  /// une rangée « Récemment ajoutés » qui change à chaque nouveau scan.
  List<Movie> recentlyAdded({int limit = 24}) {
    final withImg = movies.where((m) => m.hasImage).toList()
      ..sort((a, b) => b.addedTs.compareTo(a.addedTs));
    return withImg.take(limit).toList();
  }

  // ── Recherche globale (films + séries) ────────────────────────────────────
  List<dynamic> searchAll(String q) {
    final ql = q.toLowerCase().trim();
    if (ql.length < 2) return [];
    final res = <dynamic>[];
    res.addAll(movies.where((m) => m.hasImage && m.title.toLowerCase().contains(ql)));
    res.addAll(series.where((s) => s.hasImage && s.name.toLowerCase().contains(ql)));
    return res;
  }
}

(String, String) _encodeCatalog((List<Object?>, List<Object?>) lists) =>
    (jsonEncode(lists.$1), jsonEncode(lists.$2));
