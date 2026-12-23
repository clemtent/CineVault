import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'edition.dart';
import 'i18n.dart';
import 'server_runtime_options.dart';
import 'tmdb_key.dart';
import 'windows_secret.dart';

typedef Json = Map<String, dynamic>;
const consoleVersion = '1.12.0';
Json object(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : {};
List<Json> objects(dynamic value) =>
    value is List ? value.map(object).toList() : [];
double number(dynamic value) => value is num ? value.toDouble() : 0;

class ConsoleRequestError extends HttpException {
  ConsoleRequestError(super.message, this.statusCode);
  final int statusCode;
}

class ServerController extends ChangeNotifier {
  ServerController({
    this.demo = false,
    this.demoFresh = false,
    Directory? settingsFolder,
    this.processControlScript,
    this.autoStartOnInitialize,
    this.defaultsFile,
  }) : folder =
           settingsFolder ??
           Directory(
             '${Platform.environment['LOCALAPPDATA'] ?? Directory.current.path}/CineVaultServer',
           );
  final bool demo;
  final bool demoFresh;
  final Directory folder;
  final String? processControlScript;
  final bool? autoStartOnInitialize;

  /// Tests : remplace le `server-config.json` posé à côté de l'exe.
  final File? defaultsFile;
  Json config = {}, snapshot = {}, connection = {};
  List<Json> logs = [];
  List<Json> _journalActivity = [];
  bool journalVisible = false;
  bool _readingJournal = false;
  bool _journalLoaded = false;
  String? _logError;
  String? _activityError;
  int _lastJournalSeq = 0;
  bool get journalLoading => _readingJournal && !_journalLoaded;
  String? get journalError => _activityError ?? _logError;
  List<Json> get journalEntries => [...logs, ..._journalActivity];
  List<Json> connections = [];
  bool _connectionsLoaded = false;
  bool connectionsLoading = false;
  String? connectionsError;
  bool? connectionLocationAvailable;
  int? _connectionsBefore;
  int _lastConnectionSeq = 0;
  DateTime? _connectionPoll;
  bool get connectionsSupported => snapshot['connections_supported'] == true;
  bool get connectionsHasMore => _connectionsBefore != null;
  List<Json> reports = [], alerts = [], playbackHealth = [];
  bool incidentsLoaded = false;
  bool incidentsVisible = false, restartQueued = false;
  bool overviewVisible = true;
  List<Json> accountSummaries = [], accountLibraries = [];
  bool accountsLoaded = false;
  bool ownerSetupRequired = false;
  bool _memberDeletionSupported = false;
  bool get memberDeletionSupported => demo || _memberDeletionSupported;
  bool get invitationsSupported =>
      demo || snapshot['invitations_supported'] == true;
  bool get avatarUploadSupported =>
      demo || snapshot['avatar_upload_supported'] == true;
  final List<Json> _demoInvitations = [];
  bool get signupPolicySupported =>
      demo || snapshot['signup_policy_supported'] == true;
  String _demoSignupPolicy = 'home';
  DateTime? _overviewRefreshedAt;
  int _accountRevision = 0;
  List<Json> sources = [], requests = [];
  bool sourcesLoaded = false;
  bool requestsLoaded = false;
  String requestsError = '';
  DateTime? _requestsRefreshedAt;
  List<Json> libraryDefinitions = [];
  int _libraryRevision = 0;
  bool get libraryManagementSupported =>
      demo || snapshot['library_management_supported'] == true;
  List<String> drives = [];
  bool managementVisible = false;
  bool _loadingManagement = false;
  String status = tr('Connexion au serveur'), error = '';
  String operationError = '';
  bool online = false,
      busy = false,
      polling = false,
      autoStart = true,
      closeToTray = true;
  int? ownedPid;
  Timer? timer;
  DateTime? launchTime;
  int _lastLogSeq = 0;
  int? _lastPid;
  bool _kernelPending = false;
  Future<void> _saving = Future.value();
  Future<void>? _configurationLoad;
  int _lifecycle = 0;
  DateTime? _discoveredAt;
  bool get launching => launchTime != null && !online;
  String get root => resolveBundledPath('${config['root'] ?? ''}');
  String get python => resolveBundledPath('${config['python'] ?? 'python'}');
  int get port => (config['port'] as num?)?.toInt() ?? 5174;
  File get settings => File('${folder.path}/settings.json');
  bool get startFullscreen => config['startFullscreen'] == true;
  Map<String, Object> get runtimeSettings =>
      runtimeSettingsFrom(config['runtimeSettings']);
  List<String> get dashboardVolumeOrder {
    final stored = config['dashboardVolumeOrder'];
    return _volumeOrder(stored is List ? stored.whereType<String>() : const []);
  }

  static List<String> _volumeOrder(Iterable<String> roots) => {
    for (final root in roots)
      if (root.trim().isNotEmpty) root.trim().toLowerCase(),
  }.toList(growable: false);

  String get invitationOrigin => '${config['invitationOrigin'] ?? ''}'.trim();
  int get invitationDays {
    final days = config['invitationDays'];
    return days is int && const {1, 3, 7}.contains(days) ? days : 3;
  }

  Map<String, bool> get defaultInvitationAccess {
    final overrides = object(config['invitationAccess']);
    final defaults = {
      'movies': true,
      'series': true,
      'music': true,
      'clips': true,
      'youtube': true,
      'other': false,
      for (final library in accountLibraries)
        if (library['id'] case final String key)
          key: library['private'] != true,
    };
    return {
      for (final entry in defaults.entries)
        entry.key: overrides[entry.key] is bool
            ? overrides[entry.key] as bool
            : entry.value,
    };
  }

  String get webUrl => 'http://127.0.0.1:$port';

  // ── Clé TMDB de ce serveur (chiffrée par le compte Windows) ──
  String? get _protectedTmdbKey {
    final value = config['tmdbKeyProtected'];
    return value is String && value.isNotEmpty ? value : null;
  }

  Future<String>? _tmdbSecret;

  /// 4 derniers caractères de la clé enregistrée (affichage seulement).
  String get tmdbKeyShown => '${config['tmdbKeyHint'] ?? ''}';

  bool get tmdbConfigured => _protectedTmdbKey != null || (demo && !demoFresh);

  /// Alerte de l'accueil : sans clé, la version publique n'a ni affiches ni
  /// résumés. La version perso garde la clé de secours du serveur : pas d'alerte.
  bool get tmdbKeyMissing => !tmdbConfigured && (kPublicEdition || demo);

  Future<String?> _savedTmdbKey() async {
    final protected = _protectedTmdbKey;
    if (protected == null || demo) return null;
    try {
      return await (_tmdbSecret ??= readSecret(protected, label: tr('de la clé TMDB')));
    } catch (_) {
      _tmdbSecret = null;
      return null;
    }
  }

  /// Enregistre la clé TMDB de ce serveur. Retourne `true` si elle a changé :
  /// le serveur ne la lit qu'à son démarrage.
  Future<bool> saveTmdbKey(String input) async {
    final key = input.trim();
    if (!validTmdbKey(key)) throw FormatException(tmdbKeyFormatError);
    if (demo) {
      config['tmdbKeyProtected'] = 'demo';
      config['tmdbKeyHint'] = tmdbKeyHint(key);
      notifyListeners();
      return false;
    }
    if (await _savedTmdbKey() == key) return false;
    final encrypted = await protectSecret(key, label: tr('de la clé TMDB'));
    await save({'tmdbKeyProtected': encrypted, 'tmdbKeyHint': tmdbKeyHint(key)});
    _tmdbSecret = Future.value(key);
    notifyListeners();
    return true;
  }

  Future<void> clearTmdbKey() async {
    if (demo) {
      config.remove('tmdbKeyProtected');
      config.remove('tmdbKeyHint');
    } else {
      await save({'tmdbKeyProtected': null, 'tmdbKeyHint': null});
    }
    _tmdbSecret = null;
    notifyListeners();
  }

  /// Teste auprès de TMDB la clé tapée, sinon celle enregistrée :
  /// `true` acceptée, `false` refusée, `null` TMDB injoignable.
  Future<bool?> testTmdbKey([String? input]) async {
    final typed = input?.trim() ?? '';
    final key = typed.isNotEmpty ? typed : await _savedTmdbKey();
    if (key == null) {
      if (demo && tmdbConfigured) return true;
      throw FormatException(tr('Colle d’abord ta clé TMDB.'));
    }
    if (!validTmdbKey(key)) throw FormatException(tmdbKeyFormatError);
    return checkTmdbKey(key);
  }

  Future<void> loadLocalConfiguration() =>
      _configurationLoad ??= _loadLocalConfiguration();

  Future<void> _loadLocalConfiguration() async {
    if (demo) return;
    final defaults = defaultsFile ??
        File(
          '${File(Platform.resolvedExecutable).parent.path}/server-config.json',
        );
    Future<Json> read(File file) async {
      try {
        return object(jsonDecode(await file.readAsString()));
      } on FileSystemException {
        return {};
      } on FormatException {
        return {};
      }
    }

    final sources = await Future.wait([read(defaults), read(settings)]);
    config = {...sources[0], ...sources[1]};
    if (sources[0]['packaged'] == true) {
      // Paquet autonome : son serveur et son Python livrés passent TOUJOURS avant des
      // réglages laissés par une ancienne console sur ce PC.
      for (final key in const ['root', 'python', 'packaged']) {
        if (sources[0].containsKey(key)) config[key] = sources[0][key];
      }
    }
    autoStart = config['autoStart'] != false;
    closeToTray = config['closeToTray'] != false;
  }

  Future<void> initialize() async {
    if (demo) {
      _demo();
      return;
    }
    await folder.create(recursive: true);
    await loadLocalConfiguration();
    if (root.isEmpty) {
      var candidate = Directory.current;
      for (var i = 0; i < 7; i++) {
        if (await File('${candidate.path}/server.py').exists()) {
          config['root'] = candidate.path;
          break;
        }
        candidate = candidate.parent;
      }
    }
    await refresh();
    if (!online && (autoStartOnInitialize ?? autoStart) && !await occupied()) {
      await start();
    }
    timer = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
  }

  Future<Json> loadDashboardHistory(int minutes) async {
    if (!const {15, 60, 1440}.contains(minutes)) {
      throw ArgumentError.value(minutes, 'minutes');
    }
    if (demo) {
      final rows = objects(snapshot['history']);
      final end = number(snapshot['ts']);
      final start = end - minutes * 60;
      final step = rows.isEmpty
          ? minutes * 60
          : (minutes * 60 / rows.length).ceil();
      return {
        'items': [
          for (final (index, row) in rows.indexed)
            {...row, 'ts': start + index * (end - start) / rows.length},
        ],
        'start_ts': start,
        'end_ts': end,
        'bucket_s': step,
        'known_since': start,
        'retention_hours': 48,
      };
    }
    final revision = _lifecycle;
    final pid = ownedPid;
    final history = await request('/history?minutes=$minutes');
    if (!online || revision != _lifecycle || pid != ownedPid) {
      throw StateError(tr('Le serveur a changé pendant le chargement.'));
    }
    return history;
  }

  Future<bool> occupied() async {
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(milliseconds: 450),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Json> request(String path, {Json? data, Duration? timeout}) async {
    timeout ??= Duration(seconds: path == '/requests' ? 15 : 2);
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 800);
    try {
      final p = connection['port'];
      if (p is! num || p < 1 || p > 65535) {
        throw FormatException(tr('Canal local indisponible'));
      }
      final url = Uri.parse('http://127.0.0.1:${p.toInt()}$path');
      final req = await client
          .openUrl(data == null ? 'GET' : 'POST', url)
          .timeout(const Duration(seconds: 2));
      req.followRedirects = false;
      req.headers.set('Authorization', 'Bearer ${connection['token']}');
      // Le serveur rédige ses messages pour les gens dans la langue de Régie.
      req.headers.set('X-CV-Lang', RegieLang.header);
      if (data != null) {
        final body = utf8.encode(jsonEncode(data));
        req.headers.contentType = ContentType.json;
        req.contentLength = body.length;
        req.add(body);
      }
      final response = await req.close().timeout(timeout);
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        Json details = {};
        try {
          details = object(jsonDecode(text));
        } catch (_) {}
        throw ConsoleRequestError(
          '${details['error'] ?? tr('Action refusée ({code})', {'code': response.statusCode})}',
          response.statusCode,
        );
      }
      return object(jsonDecode(text));
    } finally {
      client.close(force: true);
    }
  }

  Future<void> refresh() async {
    if (polling || demo || busy) return;
    final generation = _lifecycle;
    polling = true;
    try {
      final file = File('${folder.path}/connection.json');
      if (!await file.exists()) {
        throw FormatException(
          tr('Le serveur doit charger la mise à jour de supervision'),
        );
      }
      connection = object(jsonDecode(await file.readAsString()));
      if ('${connection['root']}'.toLowerCase().replaceAll('\\', '/') !=
          root.toLowerCase().replaceAll('\\', '/')) {
        throw FormatException(
          tr('Le canal appartient à un autre dossier serveur'),
        );
      }
      final data = await request('/snapshot');
      if (generation != _lifecycle || busy) return;
      if (data['pid'] != connection['pid'] ||
          number(data['ts']) <
              DateTime.now().millisecondsSinceEpoch / 1000 - 20) {
        throw FormatException(tr('En attente des premières mesures'));
      }
      final newPid = (data['pid'] as num?)?.toInt();
      if (newPid != _lastPid) {
        _overviewRefreshedAt = null;
        _requestsRefreshedAt = null;
        requestsLoaded = false;
        requestsError = '';
        requests = [];
        accountSummaries = [];
        accountLibraries = [];
        accountsLoaded = false;
        ownerSetupRequired = false;
        _memberDeletionSupported = false;
        incidentsLoaded = false;
        alerts = [];
        reports = [];
        playbackHealth = [];
        _accountRevision++;
        _lastPid = newPid;
        _lastLogSeq = 0;
        logs = [];
        _lastJournalSeq = 0;
        _journalActivity = [];
        _journalLoaded = false;
        _logError = null;
        _activityError = null;
        connections = [];
        _connectionsLoaded = false;
        _connectionsBefore = null;
        _lastConnectionSeq = 0;
        _connectionPoll = null;
        connectionsError = null;
        connectionLocationAvailable = null;
        if (config['downloadMib'] != null) {
          await request('/budget', data: {'mbps': config['downloadMib']});
        }
      }
      if (generation != _lifecycle || busy) return;
      snapshot = data;
      // Le canal privé identifie le serveur local ; l'arrêt reste une action
      // explicite, confirmée dans l'interface et vérifiée par identité du PID.
      ownedPid = newPid;
      online = true;
      error = operationError;
      launchTime = null;
      status = tr('Serveur en ligne');
      try {
        final logData = await request('/logs?since=$_lastLogSeq');
        if (generation != _lifecycle || busy) return;
        if (logData['items'] is! List || logData['last_seq'] is! int) {
          throw FormatException(tr('Journal du serveur incomplet'));
        }
        logs = [...logs, ...objects(logData['items'])];
        if (logs.length > 500) logs = logs.sublist(logs.length - 500);
        _lastLogSeq = logData['last_seq'] as int;
        _logError = null;
      } on Exception {
        if (generation != _lifecycle || busy) return;
        _logError = tr('Le journal technique n’a pas pu être actualisé.');
      }
      if (journalVisible) {
        unawaited(loadJournal());
        unawaited(loadConnections());
      }
      if (managementVisible) unawaited(loadManagement(poll: true));
      if (incidentsVisible) unawaited(loadIncidents());
      if (overviewVisible) unawaited(loadOverview());
      if (restartQueued && data['restart_supported'] == true) {
        try {
          final reply = await request(
            '/restart-when-idle',
            data: {'pid': newPid},
          );
          if (reply['ready'] == true &&
              restartQueued &&
              generation == _lifecycle) {
            restartQueued = false;
            unawaited(restart());
          }
        } catch (_) {
          // Le canal peut disparaître entre deux mesures. Garder la demande en attente.
        }
      }
    } catch (e) {
      if (generation != _lifecycle || busy) return;
      online = false;
      if (launchTime != null &&
          DateTime.now().difference(launchTime!).inSeconds < 120) {
        status = tr('Démarrage du serveur');
        error = tr('Initialisation des bibliothèques et du canal local…');
      } else {
        launchTime = null;
        final running = await occupied();
        if (generation != _lifecycle || busy) return;
        if (_discoveredAt == null ||
            DateTime.now().difference(_discoveredAt!).inSeconds >= 5) {
          try {
            final inspection = await _control('inspect');
            if (generation != _lifecycle || busy) return;
            final matches = objects(inspection['matches']);
            ownedPid = matches.isEmpty
                ? null
                : number(matches.first['pid']).toInt();
            _kernelPending = matches.any((p) => p['kernel_pending'] == true);
            _discoveredAt = DateTime.now();
          } catch (_) {
            /* Le bouton Arrêter peut réessayer indépendamment du canal. */
          }
        }
        if (generation != _lifecycle || busy) return;
        status = _kernelPending
            ? tr('Arrêt bloqué dans Windows')
            : running
            ? tr('Serveur existant détecté')
            : tr('Serveur arrêté');
        error = operationError.isNotEmpty
            ? operationError
            : _kernelPending
            ? tr(
                'Windows a reçu l’arrêt forcé, mais conserve le processus en attente d’entrées/sorties. Le port {port} reste occupé. Un redémarrage de Windows peut être nécessaire.',
                {'port': port},
              )
            : running
            ? tr(
                'Serveur détecté sur le port {port}. Les boutons Arrêter et Redémarrer restent disponibles sans le canal de supervision.',
                {'port': port},
              )
            : tr(
                'Le serveur est arrêté ou son canal local est indisponible. {reason}',
                {'reason': e.toString().replaceFirst('FormatException: ', '')},
              );
      }
    } finally {
      polling = false;
      notifyListeners();
    }
  }

  Future<void> start() async {
    if (demo || busy || launching) return;
    busy = true;
    _lifecycle++;
    error = '';
    operationError = '';
    notifyListeners();
    try {
      if (await occupied()) {
        await refresh();
        return;
      }
      final inspection = await _control('inspect');
      final existing = objects(inspection['matches']);
      if (existing.isNotEmpty) {
        ownedPid = number(existing.first['pid']).toInt();
        throw StateError(
          tr(
            'Le processus serveur est déjà lancé. Consulte ses journaux avant un nouveau démarrage.',
          ),
        );
      }
      if (!await File('$root/server.py').exists()) {
        throw FileSystemException(
          tr('server.py introuvable : vérifie le dossier dans les paramètres'),
        );
      }
      var executable = python;
      final hidden = python.replaceFirst(
        RegExp(r'python\.exe$', caseSensitive: false),
        'pythonw.exe',
      );
      if (hidden != python && await File(hidden).exists()) executable = hidden;
      final tmdbKey = await _savedTmdbKey();
      final process = await Process.start(
        executable,
        ['-u', '$root/server.py', '$port'],
        workingDirectory: root,
        mode: ProcessStartMode.detached,
        runInShell: false,
        environment: {
          ...runtimeEnvironment(runtimeSettings),
          // Clé TMDB de CETTE installation : le serveur la préfère à toute autre.
          if (tmdbKey != null) 'CV_TMDB_KEY': tmdbKey,
          'PYTHONIOENCODING': 'utf-8',
          'PYTHONUNBUFFERED': '1',
          'PORT': '$port',
        },
      );
      ownedPid = process.pid;
      launchTime = DateTime.now();
      status = tr('Démarrage du serveur');
    } catch (e) {
      error = e.toString();
      status = tr('Démarrage impossible');
      operationError = error;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> stop() {
    restartQueued = false;
    return _forceStop(relaunch: false);
  }

  Future<void> restart() {
    restartQueued = false;
    return _forceStop(relaunch: true);
  }

  void toggleIdleRestart() {
    if (demo || !online || busy || snapshot['restart_supported'] != true) {
      return;
    }
    restartQueued = !restartQueued;
    notifyListeners();
  }

  bool _loadingIncidents = false;
  Future<void> loadOverview() async {
    if (demo || !online || !_recentOverviewIsExpired()) return;
    _overviewRefreshedAt = DateTime.now();
    await Future.wait<void>([
      if (snapshot['restart_supported'] == true) loadIncidents(),
      if (snapshot['accounts_supported'] == true) _loadAccountSummary(),
    ]);
  }

  bool _recentOverviewIsExpired() {
    final lastRefresh = _overviewRefreshedAt;
    return lastRefresh == null ||
        DateTime.now().difference(lastRefresh) >= const Duration(seconds: 20);
  }

  Future<void> _loadAccountSummary() async {
    try {
      await listAccounts();
    } on Exception {
      // The Accounts view reports connection and backend errors on demand.
    } on StateError {
      // The server may disconnect while switching views.
    }
  }

  Future<List<Json>> listAccounts() async {
    if (demo) return accountSummaries;
    _requireAccountConnection();
    final revision = _accountRevision;
    final generation = _lifecycle;
    try {
      final result = await request('/accounts');
      if (result['accounts'] is! List || result['libraries'] is! List) {
        throw FormatException(tr('Réponse des comptes incomplète.'));
      }
      if (generation != _lifecycle || !online) {
        throw StateError(
          tr('La connexion au serveur a changé. Actualise les comptes.'),
        );
      }
      if (revision == _accountRevision) {
        accountSummaries = objects(result['accounts']);
        accountLibraries = objects(result['libraries']);
        accountsLoaded = true;
        ownerSetupRequired = result['owner_setup_required'] == true;
        _memberDeletionSupported = result['member_deletion_supported'] == true;
        notifyListeners();
      }
      return accountSummaries;
    } on ConsoleRequestError catch (error) {
      if (error.statusCode == HttpStatus.notFound) {
        throw FormatException(
          tr('Le serveur doit charger la mise à jour pour gérer les comptes.'),
        );
      }
      rethrow;
    }
  }

  Future<Json> createAccount({
    required String username,
    required String displayName,
    required String password,
    required Map<String, bool> libraryAccess,
    Uint8List? avatar,
    String? avatarColor,
  }) async {
    if (ownerSetupRequired) {
      throw StateError(tr('Crée d’abord le compte administrateur du serveur.'));
    }
    if (demo) {
      if (accountSummaries.any(
        (account) =>
            '${account['username']}'.toLowerCase() == username.toLowerCase(),
      )) {
        throw StateError(tr('Cet identifiant est déjà utilisé.'));
      }
      return _storeAccount({
        'id':
            accountSummaries.fold(0, (next, item) {
              final id = item['id'] as int;
              return id > next ? id : next;
            }) +
            1,
        'username': username,
        'display_name': displayName,
        'role': 'member',
        'library_access': {...libraryAccess},
        if (avatarColor != null) 'avatar_color': avatarColor,
      });
    }
    _requireAccountConnection();
    return _writeAccount('/accounts', {
      'username': username,
      'display_name': displayName,
      'password': password,
      'library_access': libraryAccess,
      ..._avatarFields(avatar, avatarColor),
    });
  }

  Future<Json> createOwner({
    required String username,
    required String displayName,
    required String password,
    Uint8List? avatar,
    String? avatarColor,
  }) async {
    if (demo) {
      if (!ownerSetupRequired || accountSummaries.isNotEmpty) {
        throw StateError(tr('Le serveur a déjà été configuré.'));
      }
      ownerSetupRequired = false;
      return _storeAccount({
        'id': 1,
        'username': username,
        'display_name': displayName,
        'role': 'admin',
        if (avatarColor != null) 'avatar_color': avatarColor,
        'library_access': {
          for (final library in accountLibraries) library['id'] as String: true,
        },
      });
    }
    _requireAccountConnection();
    try {
      final account = await _writeAccount('/accounts/owner', {
        'username': username,
        'display_name': displayName,
        'password': password,
        ..._avatarFields(avatar, avatarColor),
      }, establishingOwner: true);
      return account;
    } on ConsoleRequestError catch (error) {
      if (error.statusCode == HttpStatus.conflict) {
        try {
          await listAccounts();
        } catch (_) {
          // Keep the original server rejection if the refresh also fails.
        }
      }
      rethrow;
    }
  }

  Json _avatarFields(Uint8List? image, String? color) => {
    if (image != null) 'avatar_base64': base64Encode(image),
    if (color != null) 'avatar_color': color,
  };

  /// « Qui peut créer un compte » : `home`, `invite` ou `open`.
  Future<String> loadSignupPolicy() async {
    if (demo) return _demoSignupPolicy;
    _requireAccountConnection();
    final result = await request('/signup-policy');
    return '${result['policy']}';
  }

  Future<String> saveSignupPolicy(String policy) async {
    if (demo) return _demoSignupPolicy = policy;
    _requireAccountConnection();
    final result = await request('/signup-policy', data: {'policy': policy});
    return '${result['policy']}';
  }

  Future<Json> listInvitations() async {
    if (demo) {
      return {
        'items': [..._demoInvitations.reversed],
        'public_origin': 'https://cinevault.example',
        'libraries': accountLibraries,
      };
    }
    _requireAccountConnection();
    return request('/invitations');
  }

  Future<Json> createInvitation({
    required String email,
    required int expiresDays,
    required Map<String, bool> libraryAccess,
  }) async {
    if (demo) {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final invitation = <String, dynamic>{
        'id': _demoInvitations.length + 1,
        'email': email,
        'created_at': now,
        'expires_at': now + expiresDays * 86400,
        'status': 'pending',
        'library_access': libraryAccess,
      };
      _demoInvitations.add(invitation);
      return {
        'invitation': invitation,
        'link': 'https://cinevault.example/rejoindre#demonstration',
      };
    }
    _requireAccountConnection();
    return request(
      '/invitations',
      data: {
        if (email.isNotEmpty) 'email': email,
        'expires_days': expiresDays,
        'library_access': libraryAccess,
        if (invitationOrigin.isNotEmpty) 'origin': invitationOrigin,
      },
    );
  }

  Future<void> revokeInvitation(int id) async {
    if (demo) {
      for (final invite in _demoInvitations) {
        if (invite['id'] == id && invite['status'] == 'pending') {
          invite['status'] = 'revoked';
        }
      }
      return;
    }
    _requireAccountConnection();
    await request('/invitations/revoke', data: {'id': id});
  }

  Future<void> openInvitationEmail({
    required String email,
    required String link,
    required int days,
  }) async {
    if (demo) return;
    final recipient = email.trim();
    if (recipient.isEmpty || RegExp(r'[\s\r\n,;?]').hasMatch(recipient)) {
      throw FormatException(tr('Saisis une adresse courriel valide.'));
    }
    final validLink = Uri.tryParse(link);
    if (validLink == null ||
        !{'http', 'https'}.contains(validLink.scheme) ||
        validLink.host.isEmpty ||
        validLink.path != '/rejoindre' ||
        validLink.fragment.isEmpty) {
      throw FormatException(tr('Le lien d’invitation est invalide.'));
    }
    final subject = Uri.encodeComponent(
      tr('Invitation à rejoindre mon foyer CinéVault'),
    );
    final body = Uri.encodeComponent(
      '${tr('Bonjour,\n\nJe t’invite à rejoindre mon foyer CinéVault. Tu pourras utiliser ton compte sur ce serveur ou en créer un.')}'
      '\n\n$link\n\n'
      '${days == 1 ? tr('Ce lien est valide {n} jour.', {'n': days}) : tr('Ce lien est valide {n} jours.', {'n': days})}',
    );
    final uri = Uri(
      scheme: 'mailto',
      path: recipient,
      query: 'subject=$subject&body=$body',
    );
    final result = await Process.run('rundll32.exe', [
      'url.dll,FileProtocolHandler',
      uri.toString(),
    ]);
    if (result.exitCode != 0) {
      throw StateError(tr('Impossible d’ouvrir le brouillon de courriel.'));
    }
  }

  Future<Json> updateAccountAccess({
    required int id,
    required Map<String, bool> libraryAccess,
  }) async {
    if (demo) {
      final current = accountSummaries.firstWhere((item) => item['id'] == id);
      return _storeAccount({
        ...current,
        'library_access': {...libraryAccess},
      });
    }
    _requireAccountConnection();
    return _writeAccount('/accounts/access', {
      'id': id,
      'library_access': libraryAccess,
    });
  }

  Future<void> deleteMember({required int id, required String username}) async {
    final account = accountSummaries
        .where((item) => item['id'] == id)
        .firstOrNull;
    if (account == null || account['username'] != username) {
      throw ConsoleRequestError(
        tr('Ce compte a changé. Actualise la liste des comptes.'),
        HttpStatus.conflict,
      );
    }
    if (account['role'] != 'member') {
      throw ConsoleRequestError(
        tr('La suppression est réservée aux comptes membres.'),
        HttpStatus.conflict,
      );
    }
    if (demo) {
      _forgetMember(id);
      return;
    }

    _requireAccountConnection();
    if (!memberDeletionSupported) {
      throw ConsoleRequestError(
        tr('Le serveur doit charger la mise à jour pour supprimer des membres.'),
        HttpStatus.notImplemented,
      );
    }
    final generation = _lifecycle;
    final pid = ownedPid;
    bool sameServer() => online && generation == _lifecycle && pid == ownedPid;
    try {
      final reply = await request(
        '/accounts/delete',
        data: {'id': id, 'username': username},
      );
      if (reply['ok'] != true || reply['id'] != id) {
        throw FormatException(
          tr('La confirmation de suppression est incomplète.'),
        );
      }
    } catch (error, stack) {
      final mayHaveBeenDeleted =
          error is TimeoutException ||
          error is SocketException ||
          (error is ConsoleRequestError &&
              error.statusCode == HttpStatus.notFound);
      if (!mayHaveBeenDeleted || !sameServer()) rethrow;
      final List<Json> updated;
      try {
        updated = await listAccounts();
      } catch (_) {
        Error.throwWithStackTrace(error, stack);
      }
      if (updated.any((item) => item['id'] == id)) rethrow;
    }
    if (!sameServer()) {
      throw StateError(
        tr('La connexion au serveur a changé. Actualise les comptes.'),
      );
    }
    _forgetMember(id);
  }

  void _forgetMember(int id) {
    _accountRevision++;
    accountSummaries = accountSummaries
        .where((item) => item['id'] != id)
        .toList();
    notifyListeners();
  }

  void _requireAccountConnection() {
    if (!online || busy) {
      throw StateError(tr('Connecte le serveur pour gérer les comptes.'));
    }
  }

  Future<Json> _writeAccount(
    String path,
    Json input, {
    bool establishingOwner = false,
  }) async {
    final generation = _lifecycle;
    final response = await request(path, data: input);
    if (generation != _lifecycle || !online) {
      throw StateError(
        tr('La connexion au serveur a changé. Actualise les comptes.'),
      );
    }
    final account = object(response['account']);
    if (account['id'] is! int) {
      throw FormatException(tr('Réponse du compte incomplète.'));
    }
    if (establishingOwner) {
      ownerSetupRequired = false;
      accountsLoaded = true;
    }
    return _storeAccount(account);
  }

  Json _storeAccount(Json account) {
    _accountRevision++;
    accountSummaries = [
      ...accountSummaries.where((item) => item['id'] != account['id']),
      account,
    ]..sort((left, right) => (left['id'] as int).compareTo(right['id'] as int));
    notifyListeners();
    return account;
  }

  Future<void> loadIncidents() async {
    if (demo || !online || _loadingIncidents) return;
    _loadingIncidents = true;
    final pid = _lastPid;
    try {
      final data = await request('/incidents');
      if (_lastPid != pid || !online) return;
      reports = objects(data['reports']);
      alerts = objects(data['alerts']);
      playbackHealth = objects(data['health']);
      incidentsLoaded = true;
      notifyListeners();
    } catch (_) {
      // Les anciennes versions du backend n'exposent pas cette vue.
    } finally {
      _loadingIncidents = false;
    }
  }

  Future<void> loadJournal() async {
    if (demo ||
        !online ||
        _readingJournal ||
        snapshot['journal_supported'] != true) {
      return;
    }
    final generation = _lifecycle;
    final pid = ownedPid;
    bool current() => generation == _lifecycle && online && pid == ownedPid;
    _readingJournal = true;
    try {
      final reply = await request('/journal?since=$_lastJournalSeq');
      if (!current()) return;
      if (reply['items'] is! List || reply['last_seq'] is! int) {
        throw FormatException(tr('Flux d’activité incomplet'));
      }
      _journalActivity = [..._journalActivity, ...objects(reply['items'])];
      if (_journalActivity.length > 300) {
        _journalActivity = _journalActivity.sublist(
          _journalActivity.length - 300,
        );
      }
      _lastJournalSeq = reply['last_seq'] as int;
      _journalLoaded = true;
      _activityError = null;
    } on Exception {
      if (current()) {
        _activityError = tr('Le fil d’activité n’a pas pu être actualisé.');
      }
    } finally {
      _readingJournal = false;
      if (current() && hasListeners) notifyListeners();
    }
  }

  Future<void> loadConnections({bool older = false, bool force = false}) async {
    if (demo || !online || !connectionsSupported || connectionsLoading) return;
    final before = _connectionsBefore;
    if (older && before == null) return;
    final now = DateTime.now();
    final lastPoll = _connectionPoll;
    if (!older &&
        !force &&
        lastPoll != null &&
        now.difference(lastPoll) < const Duration(seconds: 5)) {
      return;
    }
    if (!older) _connectionPoll = now;

    final generation = _lifecycle;
    final pid = ownedPid;
    bool current() => generation == _lifecycle && online && pid == ownedPid;
    final cursor = older
        ? '&before=$before'
        : _connectionsLoaded
        ? '&since=$_lastConnectionSeq'
        : '';
    connectionsLoading = true;
    if ((older || !_connectionsLoaded) && hasListeners) notifyListeners();
    try {
      final reply = await request('/connections?limit=100$cursor');
      if (!current()) return;
      final seq = reply['last_seq'];
      if (reply['items'] is! List || seq is! int) {
        throw FormatException(tr('Historique des connexions incomplet'));
      }
      if (!_connectionsLoaded || older) {
        final next = reply['next_before'];
        _connectionsBefore =
            reply['has_more'] == true && next is int && next > 0 ? next : null;
      }
      if (!older) _lastConnectionSeq = seq;
      final locations = reply['location_available'];
      connectionLocationAvailable = locations is bool ? locations : null;

      final cutoff =
          now.subtract(const Duration(days: 30)).millisecondsSinceEpoch / 1000;
      final merged = <int, Json>{};
      for (final row in [...connections, ...objects(reply['items'])]) {
        final sequence = row['seq'];
        final timestamp = row['ts'];
        if (sequence is int && timestamp is num && timestamp >= cutoff) {
          merged[sequence] = row;
        }
      }
      final ordered = merged.entries.toList()
        ..sort((left, right) => right.key.compareTo(left.key));
      connections = ordered.take(2000).map((entry) => entry.value).toList();
      _connectionsLoaded = true;
      connectionsError = null;
    } on Exception {
      if (current()) {
        connectionsError = tr(
          'L’historique des connexions n’a pas pu être actualisé.',
        );
      }
    } finally {
      connectionsLoading = false;
      if (current() && hasListeners) notifyListeners();
    }
  }

  Future<void> _forceStop({required bool relaunch}) async {
    if (demo || busy) return;
    busy = true;
    _lifecycle++;
    error = '';
    status = relaunch ? tr('Redémarrage forcé…') : tr('Arrêt forcé…');
    operationError = '';
    notifyListeners();
    var canRelaunch = false;
    try {
      final result = await _control('stop');
      if (result['ok'] != true ||
          result['port_free'] != true ||
          await occupied()) {
        final details = result['errors'] is List
            ? (result['errors'] as List).join(' · ')
            : '';
        throw StateError(
          details.isNotEmpty
              ? details
              : tr(
                  'Le port {port} reste occupé. Le processus détecté ne correspond pas au serveur configuré ou Windows refuse son arrêt. Aucun nouveau serveur n’a été lancé.',
                  {'port': port},
                ),
        );
      }
      ownedPid = null;
      _kernelPending = false;
      online = false;
      launchTime = null;
      _lastPid = null;
      _lastLogSeq = 0;
      _discoveredAt = null;
      status = tr('Serveur arrêté');
      canRelaunch = relaunch;
    } catch (e) {
      error = e.toString().replaceFirst('Bad state: ', '');
      status = relaunch ? tr('Redémarrage interrompu') : tr('Arrêt incomplet');
      operationError = error;
    } finally {
      busy = false;
      notifyListeners();
    }
    if (canRelaunch) await start();
  }

  Future<void> command(String path, Json data) async {
    if (demo) return;
    try {
      await request(path, data: data);
      if (path == '/budget') await save({'downloadMib': data['mbps']});
      await refresh();
      if (path.startsWith('/sources/') || path.startsWith('/requests/')) {
        await loadManagement();
      }
    } catch (e) {
      error = e.toString();
      notifyListeners();
    }
  }

  Future<void> loadManagement({bool poll = false}) async {
    if (demo || _loadingManagement || !online) return;
    final generation = _lifecycle;
    final pid = ownedPid;
    final libraryRevision = _libraryRevision;
    bool current() => generation == _lifecycle && online && ownedPid == pid;
    _loadingManagement = true;
    try {
      await Future.wait([
        request('/sources').then((reply) {
          if (!current()) return;
          sources = objects(reply['sources']);
          sourcesLoaded = true;
          drives = (reply['drives'] is List ? reply['drives'] as List : [])
              .map((v) => '$v')
              .toList();
        }),
        if (!poll ||
            _requestsRefreshedAt == null ||
            DateTime.now().difference(_requestsRefreshedAt!) >=
                const Duration(seconds: 10))
          () async {
            try {
              final reply = await request('/requests');
              if (!current()) return;
              if (reply['requests'] is! List) {
                throw FormatException(tr('Réponse incomplète du serveur.'));
              }
              requests = objects(reply['requests']);
              requestsLoaded = true;
              requestsError = '';
            } catch (e) {
              if (current()) {
                requestsError = tr(
                  'Actualisation des demandes impossible. Réessaie avec le bouton Actualiser.',
                );
              }
              rethrow;
            } finally {
              if (current()) _requestsRefreshedAt = DateTime.now();
            }
          }(),
        if (libraryManagementSupported)
          request('/libraries').then((reply) {
            if (current() && _libraryRevision == libraryRevision) {
              libraryDefinitions = objects(reply['libraries']);
            }
          }),
      ]);
    } catch (e) {
      if (current()) error = e.toString();
    } finally {
      _loadingManagement = false;
      notifyListeners();
    }
  }

  Future<String> changeLibrary(String action, Json input) async {
    var id = input['id'] as String?;
    if (demo) {
      if (action == 'add' && id == null) {
        id =
            'lib_${DateTime.now().microsecondsSinceEpoch.toRadixString(16).padLeft(32, '0')}';
        libraryDefinitions = [
          ...libraryDefinitions,
          {
            ...input,
            'id': id,
            'default_label': input['label'],
            'custom': true,
            'private': true,
            'present': true,
            'enabled': true,
          },
        ];
      }
      libraryDefinitions = [
        for (final row in libraryDefinitions)
          if (row['id'] == id)
            {
              ...row,
              if (input['label'] case final String label) 'label': label,
              if (action == 'add') ...{'present': true, 'enabled': true},
              if (action == 'remove') ...{'present': false, 'enabled': false},
              if (input['enabled'] case final bool enabled) 'enabled': enabled,
            }
          else
            row,
      ];
      accountLibraries = libraryDefinitions
          .where((row) => row['present'] == true)
          .toList();
    } else {
      final reply = await request('/libraries/$action', data: input);
      libraryDefinitions = objects(reply['libraries']);
      id ??= reply['id'] as String?;
    }
    _libraryRevision++;
    notifyListeners();
    if (id == null || id.isEmpty)
      throw ConsoleRequestError(
        tr('Le serveur n’a pas retourné l’identifiant de la bibliothèque.'),
        502,
      );
    return id;
  }

  Future<bool> configuredProcessExists(int pid) async {
    final inspection = await _control('inspect');
    return objects(
      inspection['matches'],
    ).any((p) => number(p['pid']).toInt() == pid);
  }

  Future<Json> _control(String operation) async {
    var helper =
        processControlScript ??
        '${File(Platform.resolvedExecutable).parent.path}/server_process_control.py';
    if (!await File(helper).exists()) {
      helper = '$root/tools/server_process_control.py';
    }
    if (!await File(helper).exists()) {
      throw FileSystemException(
        tr('Le contrôleur des processus manque dans le dossier de l’application'),
      );
    }
    var executable = python;
    final hidden = python.replaceFirst(
      RegExp(r'python\.exe$', caseSensitive: false),
      'pythonw.exe',
    );
    if (hidden != python && await File(hidden).exists()) executable = hidden;
    final process = await Process.start(
      executable,
      ['-u', helper],
      runInShell: false,
      environment: {'PYTHONIOENCODING': 'utf-8', 'PYTHONUNBUFFERED': '1'},
    );
    process.stdin.writeln(
      jsonEncode({
        'operation': operation,
        'root': root,
        'port': port,
        'allow_elevation': operation == 'stop',
      }),
    );
    await process.stdin.close();
    try {
      final results = await Future.wait<dynamic>([
        process.exitCode,
        process.stdout.transform(utf8.decoder).join(),
        process.stderr.transform(utf8.decoder).join(),
      ]).timeout(Duration(seconds: operation == 'stop' ? 150 : 20));
      if (results[0] != 0) {
        throw StateError(
          tr('Le contrôleur des processus a échoué : {details}', {
            'details': results[2],
          }),
        );
      }
      final result = object(jsonDecode('${results[1]}'));
      if (result['ok'] != true && operation == 'inspect') {
        throw StateError('${result['errors']}');
      }
      return result;
    } on TimeoutException {
      process.kill();
      throw StateError(
        tr(
          'Windows ne répond pas au contrôle du processus. Aucune relance automatique n’a été effectuée.',
        ),
      );
    }
  }

  Future<void> save(Json values) => _scheduleSave(() => _save(values));

  Future<void> _scheduleSave(Future<void> Function() update) {
    _saving = _saving.catchError((_) {}).then((_) => update());
    return _saving;
  }

  Future<void> saveDefaultInvitationAccess(String library, bool allowed) =>
      _scheduleSave(
        () => _save({
          'invitationAccess': {...defaultInvitationAccess, library: allowed},
        }),
      );

  Future<void> saveDashboardVolumeOrder(List<String> order) {
    final mounted = _volumeOrder(order);
    if (mounted.isEmpty) return Future.value();
    return _scheduleSave(() async {
      final previous = dashboardVolumeOrder;
      final mountedRoots = mounted.toSet();
      var next = 0;
      // Keep the slots of temporarily disconnected volumes.
      final updated = [
        for (final root in previous)
          mountedRoots.contains(root) ? mounted[next++] : root,
        ...mounted.skip(next),
      ];
      if (listEquals(previous, updated)) return;
      if (demo) {
        config['dashboardVolumeOrder'] = updated;
        notifyListeners();
        return;
      }
      await _save({'dashboardVolumeOrder': updated});
    });
  }

  Future<void> saveRuntimeSetting(String key, Object? value) async {
    if (value is String) value = value.trim();
    if (!validRuntimeSetting(key, value)) {
      throw FormatException(tr('Valeur de réglage invalide.'));
    }
    if (key == 'ffmpegPath' && value is String && !await File(value).exists()) {
      throw FileSystemException(tr('L’exécutable FFmpeg est introuvable.'));
    }
    return _scheduleSave(() async {
      final updated = runtimeSettings;
      if (value == null) {
        updated.remove(key);
      } else {
        updated[key] = value;
      }
      if (demo) {
        config['runtimeSettings'] = updated;
        notifyListeners();
        return;
      }
      await _save({'runtimeSettings': updated});
    });
  }

  Future<void> _save(Json values) async {
    if (demo) return;
    final updated = {...config, ...values};
    // Paquet autonome : ses chemins relatifs restent dans server-config.json ; les écrire
    // dans les réglages partagés casserait une autre console installée sur ce PC.
    final stored = updated['packaged'] == true
        ? (Map.of(updated)..remove('root')..remove('python')..remove('packaged'))
        : updated;
    final temp = File('${settings.path}.tmp');
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(stored),
      flush: true,
    );
    await temp.rename(settings.path);
    config = updated;
    autoStart = config['autoStart'] != false;
    closeToTray = config['closeToTray'] != false;
    notifyListeners();
  }

  Future<bool> startupEnabled() async {
    if (demo) return false;
    final result = await Process.run('reg.exe', [
      'query',
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run',
      '/v',
      'CineVaultServer',
    ]);
    return result.exitCode == 0;
  }

  Future<void> setStartup(bool enabled) async {
    if (demo) return;
    const key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
    final value = '"${Platform.resolvedExecutable}" --startup';
    if (enabled && value.length > 260) {
      throw FormatException(
        tr(
          'Déplace l’application vers un chemin plus court pour le démarrage Windows',
        ),
      );
    }
    final result = await Process.run(
      'reg.exe',
      enabled
          ? [
              'add',
              key,
              '/v',
              'CineVaultServer',
              '/t',
              'REG_SZ',
              '/d',
              value,
              '/f',
            ]
          : ['delete', key, '/v', 'CineVaultServer', '/f'],
    );
    if (result.exitCode != 0 && (enabled || await startupEnabled())) {
      throw StateError('${result.stderr}');
    }
  }

  Future<void> open(String target) async {
    if (demo) return;
    if (target.startsWith('http://127.0.0.1:') ||
        target.startsWith('https://')) {
      await Process.run('rundll32.exe', [
        'url.dll,FileProtocolHandler',
        target,
      ]);
    } else {
      await Process.run('explorer.exe', [target.replaceAll('/', '\\')]);
    }
  }

  Future<void> openPlayingFile({
    required String device,
    required String fileKey,
    required bool directory,
  }) async {
    if (demo) return;
    if (!online || snapshot['playing_files_supported'] != true) {
      throw StateError(tr('Le fichier en cours est indisponible.'));
    }
    final query = Uri(
      path: '/playing-file',
      queryParameters: {'device': device, 'key': fileKey},
    );
    final data = await request(query.toString());
    final value = data[directory ? 'directory' : 'path'];
    if (value is! String) {
      throw FormatException(tr('Le chemin du fichier est indisponible.'));
    }
    final path = value.replaceAll('/', '\\');
    if (!RegExp(r'^(?:[a-zA-Z]:\\|\\\\[^\\]+\\[^\\]+)').hasMatch(path) ||
        RegExp(r'[\x00-\x1f"<>|]').hasMatch(path)) {
      throw FormatException(tr('Le chemin reçu est invalide.'));
    }
    await const MethodChannel(
      'cinevault/regie/explorer',
    ).invokeMethod<void>(directory ? 'openDirectory' : 'selectFile', path);
  }

  Future<String> export() async {
    await loadJournal();
    final path =
        '${folder.path}/diagnostic-${DateTime.now().millisecondsSinceEpoch}.json';
    // Le secret loopback n'est jamais inclus dans l'export.
    await File(path).writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'snapshot': snapshot,
        'logs': logs,
        'activity': _journalActivity,
        'version': consoleVersion,
      }),
    );
    return path;
  }

  void _demo() {
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    online = true;
    status = tr('Aperçu · données de démonstration');
    config = {'root': r'C:\CineVault', 'port': 5174};
    accountLibraries = [
      {'id': 'movies', 'label': tr('Films'), 'private': false},
      {'id': 'series', 'label': tr('Séries'), 'private': false},
      {'id': 'music', 'label': tr('Musique'), 'private': false},
      {'id': 'clips', 'label': 'Clips', 'private': false},
      {'id': 'youtube', 'label': 'YouTube', 'private': false},
      {'id': 'other', 'label': tr('Autres médias'), 'private': true},
    ];
    libraryDefinitions = [
      for (final library in accountLibraries)
        {
          ...library,
          'default_label': library['label'],
          'present': true,
          'enabled': true,
        },
    ];
    accountSummaries = [
      for (final (id, username, display, role, allowed) in [
        (
          1,
          'camille',
          'Camille Roy',
          'admin',
          {'movies', 'series', 'music', 'clips', 'youtube', 'other'},
        ),
        (2, 'malik', 'Malik Roy', 'member', {'movies', 'series'}),
        (3, 'noemie', 'Noémie Roy', 'member', {'movies', 'series', 'music'}),
      ])
        {
          'id': id,
          'username': username,
          'display_name': display,
          'role': role,
          'created_at': 1757356800 + (id - 1) * 172800,
          'avatar_color': switch (id) {
            1 => '#FFC583',
            2 => '#9AB7D2',
            _ => '#8ADDB2',
          },
          'library_access': {
            for (final library in accountLibraries)
              library['id'] as String: allowed.contains(library['id']),
          },
        },
    ];
    accountsLoaded = true;
    ownerSetupRequired = demoFresh;
    if (demoFresh) accountSummaries = [];
    incidentsLoaded = true;
    alerts = [
      {
        'kind': 'Stockage',
        'status': tr('Réponse lente'),
        'detail': tr('Le NAS répond lentement · Films'),
      },
    ];
    final storageCheckedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    sources = [
      {
        'kind': 'movies',
        'path': r'D:\',
        'custom': false,
        'indexed_count': 287,
        'storage': {
          'status': 'online',
          'drive_type': 'local',
          'volume_name': tr('Cinéma'),
          'filesystem': 'NTFS',
          'volume_health': 'healthy',
          'total_bytes': 12000000000000,
          'used_bytes': 9200000000000,
          'free_bytes': 2800000000000,
          'latency_ms': 12,
          'checked_at': storageCheckedAt,
          'disk': {
            'number': 1,
            'model': tr('Disque Archives 12 To'),
            'bus': 'SATA',
            'health': 'healthy',
            'temperature_c': 37,
            'power_on_hours': 12640,
            'active_percent': 26,
            'read_errors_uncorrected': 0,
            'write_errors_uncorrected': 0,
            'checked_at': storageCheckedAt,
          },
        },
      },
      {
        'kind': 'movies',
        'path': r'E:\',
        'custom': false,
        'indexed_count': 141,
        'storage': {
          'status': 'online',
          'drive_type': 'local',
          'volume_name': tr('Films UHD'),
          'filesystem': 'NTFS',
          'volume_health': 'healthy',
          'total_bytes': 8000000000000,
          'used_bytes': 7490000000000,
          'free_bytes': 510000000000,
          'latency_ms': 19,
          'checked_at': storageCheckedAt,
          'disk': {
            'number': 2,
            'model': tr('SSD Films UHD 8 To'),
            'bus': 'NVMe',
            'health': 'warning',
            'temperature_c': 44,
            'power_on_hours': 10170,
            'wear_percent': 92,
            'active_percent': 61,
            'checked_at': storageCheckedAt,
          },
        },
      },
      {
        'kind': 'series',
        'path': r'\\NAS-MAISON\Series',
        'custom': true,
        'id': 'demo-series',
        'indexed_count': 860,
        'storage': {
          'status': 'slow',
          'drive_type': 'network',
          'total_bytes': 16000000000000,
          'used_bytes': 7600000000000,
          'free_bytes': 8400000000000,
          'latency_ms': 680,
          'checked_at': storageCheckedAt,
        },
      },
      {
        'kind': 'music',
        'path': r'D:\Musique',
        'custom': false,
        'storage': {
          'status': 'offline',
          'drive_type': 'removable',
          'checked_at': storageCheckedAt,
        },
      },
      {
        'kind': 'youtube',
        'path': r'D:\CineVault\downloads',
        'custom': false,
        'storage': {'status': 'unknown'},
      },
    ];
    drives = [r'C:\', r'D:\', r'E:\', r'I:\', r'J:\'];
    requests = [
      {
        'id': 1,
        'title': 'Dune : Deuxième Partie',
        'original_title': 'Dune: Part Two',
        'year': 2024,
        'tmdb_id': 693134,
        'poster_path': '/1pdfLvkbY9ohJlCjQH2CZjjYVvJ.jpg',
        'username': 'Clément',
        'media_type': 'movie',
        'status': 'pending',
      },
      {
        'id': 2,
        'title': 'The Last of Us',
        'original_title': 'The Last of Us',
        'year': 2023,
        'tmdb_id': 100088,
        'poster_path': '/uDgy6hyPd82kOHh6I95FLtLnj6p.jpg',
        'username': 'Camille',
        'media_type': 'tv',
        'season': 2,
        'status': 'accepted',
      },
    ];
    snapshot = {
      'pid': 4800,
      'port': 5174,
      'uptime': 43872,
      'ts': now,
      'journal_supported': true,
      'history_supported': true,
      'connections_supported': true,
      'accounts_supported': true,
      'restart_supported': true,
      'catalog': {
        'Films': 428,
        'Séries': 61,
        'Titres': 2137,
        'local_disk': {
          'root': r'D:\',
          'free': 2800000000000,
          'total': 12000000000000,
        },
        'volumes': [
          {
            'root': r'C:\',
            'label': 'Windows',
            'type': 'local',
            'filesystem': 'NTFS',
            'free': 778000000000,
            'total': 999500000000,
          },
          {
            'root': r'D:\',
            'label': tr('Films'),
            'type': 'local',
            'filesystem': 'NTFS',
            'free': 2800000000000,
            'total': 12000000000000,
          },
          {
            'root': r'E:\',
            'label': tr('Films UHD'),
            'type': 'local',
            'filesystem': 'NTFS',
            'free': 710000000000,
            'total': 8000000000000,
          },
          {
            'root': r'I:\',
            'label': tr('Séries'),
            'type': 'local',
            'filesystem': 'NTFS',
            'free': 2900000000000,
            'total': 6000000000000,
          },
          {'root': r'J:\', 'label': tr('Musique'), 'type': 'removable'},
        ],
      },
      'system': {
        'cpu': 18,
        'ram_pct': 42,
        'ram_used': 14000000000,
        'ram_total': 32000000000,
        'process_ram': 470000000,
        'threads': 72,
        'hostname': tr('Serveur Maison'),
        'upload_bps': 4600000,
        'download_bps': 1700000,
      },
      'hardware': {
        'host': {
          'os': 'Windows 11 Pro',
          'architecture': 'AMD64',
          'uptime_seconds': 190778,
        },
        'cpu': {
          'model': 'Intel Core i7',
          'physical_cores': 8,
          'logical_cores': 16,
          'loads_percent': [
            27,
            18,
            16,
            19,
            31,
            12,
            16,
            23,
            14,
            22,
            8,
            13,
            19,
            14,
            12,
            24,
          ],
          'nominal_mhz': 3400,
        },
        'memory': {
          'available_bytes': 18000000000,
          'swap_total_bytes': 8000000000,
          'swap_used_bytes': 1100000000,
        },
      },
      'gpu': {
        'present': true,
        'id': 'demo-gpu',
        'name': 'NVIDIA GeForce RTX',
        'util': 24,
        'enc': 12,
        'dec': 8,
        'temp': 48,
        'mem_used': 2100,
        'mem_total': 12000,
      },
      'gpus': [
        {
          'id': 'demo-gpu',
          'name': tr('Carte graphique de démonstration'),
          'source': 'Windows',
          'util': 24,
          'enc': 12,
          'dec': 8,
          'temp': 48,
          'dedicated_used_bytes': 2100 * 1024 * 1024,
          'dedicated_total_bytes': 12000 * 1024 * 1024,
          'shared_used_bytes': 180 * 1024 * 1024,
          'shared_total_bytes': 16000 * 1024 * 1024,
        },
      ],
      'workers': {
        'paused': false,
        'playback_priority': true,
        'download_mbps': 8,
        'effective_bps': 2097152,
        'active': {'download': 1, 'probe': 1, 'playback': 0},
      },
      'storage': {
        'active': 0,
        'limit': 4,
        'cached': 824,
        'timeout': 2,
        'cooldown_shares': 0,
      },
      'capacities': [
        for (final name in ['interactive', 'playback', 'events', 'work'])
          {
            'name': name,
            'threads': name == 'events' ? 32 : 12,
            'active': name == 'events' ? 5 : 2,
            'waiting': 0,
            'p95_ms': 28,
            'completed': 1204,
            'rejected': 0,
          },
      ],
      'devices': [
        {
          'device': 'tv',
          'name': tr('Télévision du salon'),
          'username': 'malik',
          'kind': 'tv',
          'state': 'playing',
          'now': {
            'title': 'Les Hautes-Rives',
            'kind': 'movie',
            'position': 2840,
            'duration': 10140,
          },
        },
        {
          'device': 'phone',
          'name': tr('Téléphone'),
          'username': 'noemie',
          'kind': 'phone',
          'state': 'playing',
          'now': {
            'title': 'Le Dernier Quai',
            'artist': 'Les Rives',
            'kind': 'music',
            'position': 142,
            'duration': 210,
          },
        },
        {
          'device': 'pc',
          'name': tr('PC Windows'),
          'username': 'camille',
          'kind': 'desktop',
          'state': 'playing',
          'now': {
            'title': 'Une ville en hiver',
            'kind': 'movie',
            'position': 1080,
            'duration': 5750,
          },
        },
      ],
      'watching': [],
      'downloads': [
        {
          'id': 8,
          'title': 'Dernière sortie de la chaîne',
          'channel': 'YouTube',
          'user': 'Clément',
          'status': 'running',
          'pct': 68,
          'phase': tr('Téléchargement'),
        },
        {
          'id': 7,
          'title': 'Nouvel album',
          'user': 'Camille',
          'status': 'done',
          'pct': 100,
          'phase': tr('Ajouté à la bibliothèque'),
        },
      ],
      'tasks': [
        {
          'name': 'Pilote automatique',
          'running': true,
          'phase': tr('Surveillance des nouveautés'),
        },
        {
          'name': tr('Analyse des génériques'),
          'running': true,
          'phase': tr('En attente de la fin des lectures'),
        },
      ],
      'history': [
        for (var i = 0; i < 90; i++)
          {
            'ts': DateTime.now().millisecondsSinceEpoch / 1000 - 180 + i * 2,
            'cpu': 15 + (i % 13) * .9,
            'ram': 42,
            'upload':
                1850000 +
                i * 22500 +
                (i * i * 7901) % 720000 +
                (i >= 26 && i < 53 ? 950000 : 0),
            'download':
                750000 +
                i * 5700 +
                (i * i * 6997) % 300000 +
                (i >= 52 && i < 69 ? 410000 : 0),
            'waiting': 0,
            'gpu': 20 + (i % 11),
            'gpu_id': 'demo-gpu',
            'vram': 2100 + (i % 5) * 30,
            'encode': 12 + (i % 3),
            'decode': 8 + (i % 6),
            'disk_read': 14000000 + (i % 11) * 950000,
            'disk_write': 1000000 + (i % 7) * 250000,
            'rps': .5 + (i % 8) * .2,
            'p95': 20 + (i % 13) * 2,
            'errors': 0,
            'server_ram': 470000000 + (i % 9) * 100000,
          },
      ],
      'http': {'rps': 1.8, 'p95_ms': 28, 'errors': 0, 'total': 1804},
      'processes': [
        {
          'pid': 4800,
          'role': 'server.py',
          'name': 'pythonw.exe',
          'cpu': 2.1,
          'ram': 470000000,
          'threads': 74,
          'read_bps': 15000000,
          'write_bps': 200000,
          'state': 'running',
        },
        {
          'pid': 4801,
          'role': 'media_work.py',
          'name': 'pythonw.exe',
          'cpu': .8,
          'ram': 120000000,
          'threads': 3,
          'read_bps': 100000,
          'write_bps': 1700000,
          'state': 'running',
        },
      ],
      'network_interfaces': [
        {'name': 'Ethernet', 'upload_bps': 4600000, 'download_bps': 1700000},
      ],
      'physical_disks': [
        {'name': 'PhysicalDrive0', 'read_bps': 14000000, 'write_bps': 1200000},
        {
          'name': 'PhysicalDrive1',
          'read_bps': 18000000,
          'write_bps': 6200000,
          'reads': 320,
          'writes': 58,
        },
        {
          'name': 'PhysicalDrive2',
          'read_bps': 74000000,
          'write_bps': 18000000,
          'reads': 702,
          'writes': 163,
        },
      ],
      'threads_detail': [
        {'name': 'cv-console-metrics', 'id': 1200},
        {'name': 'cv-http-playback-0', 'id': 1201},
      ],
    };
    logs = [
      {
        'seq': 1,
        'ts': now - 390,
        'level': 'info',
        'tag': 'indexation',
        'msg': tr('Bibliothèque Films à jour. 3 nouveaux titres ont été indexés.'),
      },
      {
        'seq': 2,
        'ts': now - 160,
        'level': 'warn',
        'tag': 'storage',
        'msg': tr(
          'Le partage Films a répondu lentement. Une nouvelle tentative est en cours.',
        ),
      },
      for (var i = 0; i < 18; i++)
        {
          'seq': i + 3,
          'ts': now - 80 + i * 4,
          'level': 'info',
          'tag': 'req',
          'msg': i.isEven ? 'GET /api/sections → 200' : 'GET /api/status → 200',
        },
    ];
    _journalActivity = [
      {
        'seq': 1,
        'ts': now - 289,
        'level': 'info',
        'tag': 'indexation',
        'origin': 'activity',
        'msg': tr('Indexation terminée'),
        'detail': tr('Bibliothèque Films'),
      },
      {
        'seq': 2,
        'ts': now - 205,
        'level': 'info',
        'tag': 'download',
        'origin': 'activity',
        'msg': tr('Téléchargement ajouté à la bibliothèque · {title}', {
          'title': 'Concert du mercredi',
        }),
      },
      {
        'seq': 3,
        'ts': now - 78,
        'level': 'info',
        'tag': 'playback',
        'origin': 'activity',
        'msg': tr('Lecture démarrée · {title}', {'title': 'Les Hautes-Rives'}),
        'detail': tr('Télévision du salon'),
      },
      {
        'seq': 4,
        'ts': now - 41,
        'level': 'info',
        'tag': 'download',
        'origin': 'activity',
        'msg': tr('Téléchargement démarré · {title}', {
          'title': 'Dernière sortie de la chaîne',
        }),
      },
    ];
    _journalLoaded = true;
    connectionLocationAvailable = true;
    connections = [
      {
        'seq': 4,
        'ts': now - 68,
        'status': 'success',
        'method': 'tv_pair',
        'account': 'Malik Roy',
        'ip': '192.168.1.24',
        'device': tr('Télévision du salon'),
        'platform': 'Android TV',
        'app': 'CinéVault',
        'location': {'scope': 'local'},
      },
      {
        'seq': 3,
        'ts': now - 382,
        'status': 'success',
        'method': 'password',
        'account': 'Noémie Roy',
        'ip': '203.0.113.42',
        'device': tr('Téléphone'),
        'platform': 'iOS',
        'browser': 'Safari',
        'location': {
          'scope': 'public',
          'city': 'Montréal',
          'region': 'Québec',
          'country': 'Canada',
          'country_code': 'CA',
          'source': 'DB-IP Lite',
        },
      },
      {
        'seq': 2,
        'ts': now - 750,
        'status': 'failure',
        'method': 'password',
        'ip': '198.51.100.16',
        'device': tr('Ordinateur'),
        'platform': 'Windows',
        'browser': 'Edge',
        'location': {'scope': 'public'},
      },
      {
        'seq': 1,
        'ts': now - 2790,
        'status': 'success',
        'method': 'password',
        'account': 'Camille Roy',
        'ip': '192.168.1.10',
        'device': tr('Ordinateur'),
        'platform': 'Windows',
        'app': 'CinéVault',
        'location': {'scope': 'local'},
      },
    ];
    if (demoFresh) {
      snapshot['devices'] = <Json>[];
      alerts = [];
    }
    notifyListeners();
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }
}

/// Paquet autonome : `server-config.json` peut donner des chemins RELATIFS au dossier
/// de l'application (`server`, `runtime\python\python.exe`) pour que l'installation
/// marche où qu'elle soit. Une commande nue (`python`, `py`) reste résolue par le PATH.
String resolveBundledPath(String value, {String? base}) {
  if (value.isEmpty) return value;
  const sep = r'\';
  final normalized = value.replaceAll('/', sep);
  final absolute = RegExp(r'^[A-Za-z]:').hasMatch(normalized) ||
      normalized.startsWith(sep + sep);
  if (absolute) return value;
  final lower = normalized.toLowerCase();
  if (lower == 'python' || lower == 'py' || lower == 'python.exe') return value;
  final dir = base ?? File(Platform.resolvedExecutable).parent.path;
  return '$dir$sep$normalized';
}
