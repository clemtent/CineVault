import 'dart:convert';
import 'dart:math' show Random;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'i18n.dart';
import 'request_index.dart';
import 'models.dart';
import 'video_caps.dart';
import 'web_media_protocol.dart';

/// Résultat de la vérification du jeton (GET /api/auth/me).
/// `network` = serveur injoignable / réponse inattendue : le jeton est GARDÉ
/// (seul un vrai 401 déconnecte — jamais un hoquet Wi-Fi).
enum AuthCheck { ok, unauthorized, network }

class MeResult {
  final AuthCheck state;
  final UserModel? user;
  const MeResult(this.state, [this.user]);
}

/// Sonde légère `/api/stream/check` (contrat C2) — AUCUN transcodage côté serveur.
/// `known == false` : route absente (serveur pas encore relancé) → décision inconnue,
/// l'appelant garde son ancien comportement. `direct == null` : inconnu.
class StreamCheck {
  final bool known;        // le serveur a répondu avec le format C2
  final int httpStatus;    // équivalent HTTP : 200 ok · 404 missing · 502 unreadable · 403 forbidden · 0 injoignable
  final String status;     // ok | missing | unreadable | forbidden | unknown | unreachable
  final bool? direct;      // le serveur servira-t-il le fichier en byte-range BRUT (seek natif) ?
  final String container, vcodec, acodec, reason;
  final double duration;   // secondes (0 = inconnue)
  final bool hdr;
  final String? mode;      // optionnel : direct|remux|transcode si le serveur l'expose déjà ici
  final double? start;     // optionnel : vrai départ du flux pour le `t` demandé (C3)
  final int width, height; // définition de la SOURCE (0 = inconnue)
  final int outputHeight;
  final String? sourceHdr, outputHdr;
  final double frameRate;

  const StreamCheck({
    this.known = false, this.httpStatus = 0, this.status = 'unknown', this.direct,
    this.container = '', this.vcodec = '', this.acodec = '', this.reason = '',
    this.duration = 0, this.hdr = false, this.mode, this.start,
    this.width = 0, this.height = 0,
    this.outputHeight = 0, this.sourceHdr, this.outputHdr, this.frameRate = 0,
  });

  bool get ok => status == 'ok';
  bool get reachable => status != 'unreachable';
  bool get copiesVideo => known && ok && (direct == true || mode == 'remux');
  /// Source au-delà de la 1080p (4K, 1440p…) : 0 × 0 = inconnue → false.
  bool get aboveHd => width > 2000 || height > 1100;

  static int _httpFor(String s, int fallback) {
    switch (s) {
      case 'ok': return 200;
      case 'missing': return 404;
      case 'unreadable': return 502;
      case 'forbidden': return 403;
      case 'unavailable': return 503;
    }
    return fallback;
  }

  factory StreamCheck.fromJson(Map<String, dynamic> j, int http) {
    double d(dynamic v) => v is num ? v.toDouble() : (double.tryParse('${v ?? ''}') ?? 0);
    final st = '${j['status'] ?? (j['ok'] == true ? 'ok' : 'unknown')}';
    // Le serveur précise son code (`http`) : « unreadable » + 503 = ffmpeg absent,
    // pas un disque illisible → message juste dans streamErrorMessage.
    final hb = j['http'];
    final bodyHttp = hb is num ? hb.toInt() : int.tryParse('${hb ?? ''}');
    return StreamCheck(
      known: true,
      httpStatus: (st != 'ok' && bodyHttp != null && bodyHttp >= 400 && bodyHttp < 600)
          ? bodyHttp
          : _httpFor(st, http),
      status: st,
      direct: j['direct'] is bool ? j['direct'] as bool : null,
      container: '${j['container'] ?? ''}',
      vcodec: '${j['vcodec'] ?? ''}',
      acodec: '${j['acodec'] ?? ''}',
      reason: '${j['reason'] ?? ''}',
      duration: d(j['duration']),
      hdr: j['hdr'] == true,
      mode: j['mode'] is String ? j['mode'] as String : null,
      start: j['start'] == null ? null : d(j['start']),
      width: d(j['width']).round(),
      height: d(j['height']).round(),
      outputHeight: d(j['output_height']).round(),
      sourceHdr: j['source_hdr'] as String?,
      outputHdr: j['output_hdr'] as String?,
      frameRate: d(j['frame_rate']),
    );
  }
}

/// En-têtes d'une réponse `/api/stream` (contrat C3), lus SANS télécharger le corps.
class StreamHead {
  final int status;        // code HTTP (0 = injoignable)
  final String? mode;      // X-Stream-Mode : direct | remux | transcode (null = ancien serveur)
  final double? start;     // X-Stream-Start : instant RÉEL du média où commence le flux
  const StreamHead({this.status = 0, this.mode, this.start});
  bool get isDirect => mode == 'direct';
}

/// Réponse à une demande de film / série (POST /api/requests, contrat R1).
class RequestOutcome {
  final bool ok;                 // demande créée
  final bool alreadyRequested;   // 409 : ce compte a déjà une demande active pour ce titre
  final bool inLibrary;          // 400 : le titre est déjà dans la bibliothèque
  final String error;            // message du serveur ('' si ok)
  final int status;              // code HTTP (0 = serveur injoignable)
  final Map<String, dynamic>? request;   // la demande créée (ou l'existante, 409)
  const RequestOutcome({
    this.ok = false,
    this.alreadyRequested = false,
    this.inLibrary = false,
    this.error = '',
    this.status = 0,
    this.request,
  });

  /// Identifiant de la demande (0 si le serveur ne l'a pas renvoyée).
  int get requestId => int.tryParse('${request?['id'] ?? ''}') ?? 0;

  /// Statut de la demande renvoyée (« pending » par défaut).
  String get requestStatus => '${request?['status'] ?? 'pending'}';
}

/// Réponse d'une route « Téléchargements YouTube » (contrat Y1).
class YtResult {
  final bool ok;
  final int status;                 // code HTTP (0 = serveur injoignable)
  final String error;               // message du serveur, à afficher tel quel ('' si ok)
  final Map<String, dynamic> data;  // corps JSON ({} s'il n'y en a pas)
  final bool json;                  // le serveur a répondu un objet JSON (la route existe)
  const YtResult({this.ok = false, this.status = 0, this.error = '', this.data = const <String, dynamic>{},
      this.json = false});

  /// Route absente sur ce serveur (pas encore relancé) : 404 / 405 SANS corps JSON (page
  /// d'erreur de Flask). Un 404 JSON (« chaîne introuvable », tâche déjà finie) n'en est pas un.
  bool get unsupported => !ok && (status == 404 || status == 405) && !json;
}

/// Client API CinéVault — tape exactement les mêmes endpoints Flask que le web.
class VideoSocialException implements Exception {
  const VideoSocialException(this.status, this.message);

  final int status;
  final String message;

  @override
  String toString() => message;
}

/// Langue de l'interface envoyée au serveur (`X-CV-Lang: fr|en`) : il répond dans
/// cette langue pour ses messages destinés aux gens (erreurs, états).
final Interceptor cvLangInterceptor = InterceptorsWrapper(
  onRequest: (o, h) {
    o.headers['X-CV-Lang'] = CvLang.header;
    h.next(o);
  },
);

class Api {
  String baseUrl;
  String? _preferenceUid;
  String? get preferenceScope => _preferenceUid==null?null:'$baseUrl|$_preferenceUid';
  String? _token;
  late Dio _dio;

  /// Dernier jeton connu (toutes instances confondues) — sert à `ensureTk` pour les
  /// modules qui n'ont pas l'Api sous la main (Cast, notifications…).
  static String? currentToken;

  /// Appelé quand le serveur répond 401 à une requête qui PORTAIT un jeton
  /// (jeton expiré/révoqué). Branché par AppState → re-connexion, jamais de repli
  /// silencieux sur la progression « anonyme » d'un autre membre de la famille.
  void Function(String path)? onUnauthorized;

  Api(this.baseUrl, {String? token}) {
    this.token = token;
    _dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 60),
      headers: {'Content-Type': 'application/json'},
    ));
    // Les grosses réponses (tout le catalogue) sont décodées à part : sur le fil de
    // l'écran, elles figeaient l'affichage.
    _dio.transformer = FusedTransformer(contentLengthIsolateThreshold: 32 * 1024);
    _dio.interceptors.add(cvLangInterceptor);
    _dio.interceptors.add(InterceptorsWrapper(
      onResponse: (r, h) {
        _check401(r.requestOptions, r.statusCode);
        h.next(r);
      },
      onError: (e, h) {
        _check401(e.requestOptions, e.response?.statusCode);
        h.next(e);
      },
    ));
  }

  String? get token => _token;
  set token(String? t) {
    if (_token != t) {
      _preferenceUid = null;
      _lastRequests = null;
      _requestsGeneration++;
      _requestsFlight = null;
      household.value = const HouseholdRequests.empty();
    }
    _token = (t != null && t.isEmpty) ? null : t;
    currentToken = _token;
  }

  void _check401(RequestOptions o, int? code) {
    if (code != 401) return;
    final sentToken = o.headers.keys.any((k) => k.toLowerCase() == 'x-auth-token');
    if (!sentToken) return;                       // requête anonyme : rien à expirer
    final p = o.uri.path;
    if (p.endsWith('/api/auth/login')) return;    // mauvais mot de passe ≠ session expirée
    try { onUnauthorized?.call(p); } catch (_) {}
  }

  Map<String, String> get _headers =>
      token != null ? {'X-Auth-Token': token!} : <String, String>{};

  String _enc(String s) => Uri.encodeQueryComponent(s);

  // ── Jeton sur les URL MÉDIA (contrat C1) ──────────────────────────────────
  // Un lecteur (ExoPlayer), le Cast, le téléchargeur ou un <audio> n'envoient PAS
  // l'en-tête X-Auth-Token : hors LAN (tunnel), le serveur exige alors `tk=` dans l'URL.
  String _withTk(String url) {
    final t = token;
    if (t == null || t.isEmpty || url.isEmpty || url.contains('tk=')) return url;
    return '$url${url.contains('?') ? '&' : '?'}tk=${_enc(t)}';
  }

  /// Ajoute `tk=` à une URL média CinéVault (`/api/…`) qui ne l'a pas encore.
  /// Les URL externes (YouTube, iTunes, TMDB…) sont rendues telles quelles.
  static String ensureTk(String url, {String? token}) {
    final t = token ?? currentToken;
    if (t == null || t.isEmpty || url.isEmpty || url.contains('tk=')) return url;
    final u = Uri.tryParse(url);
    if (u == null || !u.path.startsWith('/api/')) return url;
    return '$url${url.contains('?') ? '&' : '?'}tk=${Uri.encodeQueryComponent(t)}';
  }

  /// Clé de cache image INDÉPENDANTE de l'hôte et du jeton : passer du LAN à l'URL
  /// publique (ou se reconnecter) ne doit pas invalider tout le cache disque.
  static String cacheKeyFor(String url) {
    final u = Uri.tryParse(url);
    if (u == null || (u.scheme != 'http' && u.scheme != 'https')) return url;
    if (!u.path.startsWith('/api/') && !u.path.startsWith('/static/')) return url;
    final qp = Map<String, String>.of(u.queryParameters)..remove('tk');
    final keys = qp.keys.toList()..sort();
    final q = keys.map((k) => '$k=${qp[k]}').join('&');
    return 'cv:${u.path}${q.isEmpty ? '' : '?$q'}';
  }

  // Défaut w500 (au lieu de w342) : les affiches s'affichent souvent à 120-170 px logiques,
  // soit ~360-510 px physiques sur un écran haute densité (dpr 3) → w342 était UPSCALÉ = flou.
  // (Les vignettes plus petites passent toujours size:'w185' explicitement.)
  String imageUrl(String tmdbPath, {String size = 'w500'}) {
    if (tmdbPath.isEmpty) return '';
    return '$baseUrl/api/image?path=${_enc(tmdbPath)}&size=$size';
  }

  /// Logos déjà en cache ; les recherches manquantes sont préparées par le serveur.
  Future<Map<String, String>> titleLogos(Iterable<String> keys) async {
    final query = <String, String>{};
    for (final kind in ['movie', 'tv']) {
      final ids = keys.where((k) => k.startsWith('$kind:')).map((k) => k.split(':').last).take(80);
      if (ids.isNotEmpty) query[kind] = ids.join(',');
    }
    if (query.isEmpty) return {};
    final r = await _dio.get('$baseUrl/api/logos', queryParameters: query,
        options: Options(headers: _headers, receiveTimeout: const Duration(seconds: 6)));
    final out = <String, String>{};
    if (r.data is Map) {
      for (final kind in ['movie', 'tv']) {
        final rows = r.data[kind];
        if (rows is Map) {
          rows.forEach((id, path) { if (path is String && path.startsWith('/')) out['$kind:$id'] = path; });
        }
      }
    }
    return out;
  }

  String fullUrl(String path) {
    if (path.isEmpty) return '';
    return path.startsWith('http') ? path : '$baseUrl$path';
  }

  /// Vignette d'une frame du fichier à l'instant t (chapitres / aperçu de seek).
  String frameUrl(String filePath, double t, {int w = 240}) {
    if (filePath.isEmpty) return '';
    return _withTk('$baseUrl/api/frame?path=${_enc(filePath)}&t=${t.round()}&w=$w');
  }

  Future<String?> uploadAvatar(String filePath) async {
    try {
      final form = FormData.fromMap({
        'file': await MultipartFile.fromFile(filePath, filename: 'avatar.jpg'),
      });
      final r = await _dio.post('$baseUrl/api/me/profile/avatar-upload',
          data: form, options: Options(headers: _headers, validateStatus: (s) => true));
      final d = Map<String, dynamic>.from(r.data as Map);
      if (d['ok'] == true) return '${d['url']}';
    } catch (_) {}
    return null;
  }

  String streamUrl(String filePath, {num t = 0, String quality = 'native', int? audio, bool compat = false,
      bool exact = false, bool copyVideo = false, String? trace}) {
    quality = VideoCaps.playbackQuality(quality, compat: compat);
    var u = '$baseUrl/api/stream?path=${_enc(filePath)}';
    if (trace != null) u += '&cv_session=${_enc(trace)}';
    if (t > 0) u += '&t=$t';
    if (quality != 'native') u += '&quality=$quality';
    if (audio != null) u += '&audio=$audio';
    if (compat) u += '&compat=1';   // secours : ré-encode H.264 baseline + AAC (max compatibilité)
    if (copyVideo && !compat) {
      u += '&copy=1';             // l'image reste intacte, même si l'audio doit être converti
    } else if (exact) {
      u += '&exact=1';            // reprise précise pour un flux qui ré-encode déjà l'image
    }
    // On DIT au serveur si on sait décoder du HEVC (H.265) : c'est ce qui autorise la VRAIE
    // 4K — sinon le serveur rabaisse à 1080p H.264 (seul format sûr partout). La réponse
    // vient des décodeurs MATÉRIELS réels de l'appareil (VideoCaps, MediaCodec) ; inconnue
    // → « oui » comme avant. En mode secours (compat) on ne dit rien : ce mode existe
    // justement pour éliminer les doutes.
    if (!compat) u += '&hevc=${VideoCaps.hevcFlag}&av1=${VideoCaps.av1Flag}';
    return _withTk(u);
  }

  // Cache court des sondes « ok » (l'init du lecteur ET son diagnostic la demandent).
  final Map<String, (DateTime, StreamCheck)> _checkCache = {};

  /// DÉCISION DE LECTURE venant du SERVEUR (contrats C2 + R03) : `direct` dit si
  /// /api/stream servira le fichier en byte-range brut (seek natif, reprise par
  /// `seekTo`) ou via ffmpeg (flux non seekable → reprise par `t=` ou HLS).
  /// Ne JAMAIS deviner « direct » d'après l'extension : un .mp4 en HEVC/AC3 5.1
  /// part en transcodage. Mêmes paramètres que [streamUrl] pour la même décision.
  /// Ne lance AUCUN ffmpeg. `fresh: true` ignore le cache (diagnostic d'erreur).
  Future<StreamCheck> streamCheck(String filePath, {
    int t = 0, String quality = 'native', int? audio, bool compat = false, bool fresh = false,
    bool copyVideo = false,
    Duration timeout = const Duration(milliseconds: 900),
    String? trace,
  }) async {
    quality = VideoCaps.playbackQuality(quality, compat: compat);
    final key = '$filePath|$t|$quality|$audio|$compat|$copyVideo|${VideoCaps.hevcFlag}|${VideoCaps.av1Flag}';
    final hit = _checkCache[key];
    if (!fresh && hit != null && DateTime.now().difference(hit.$1).inSeconds < 30) return hit.$2;
    final cancel = CancelToken();
    try {
      final r = await _dio.get('$baseUrl/api/stream/check',
          cancelToken: cancel,
          queryParameters: {
            'path': filePath,
            if (trace != null) 'cv_session': trace,
            if (t > 0) 't': t,
            if (quality != 'native') 'quality': quality,
            if (audio != null) 'audio': audio,
            if (compat) 'compat': 1,
            if (!compat) 'hevc': VideoCaps.hevcFlag,
            if (!compat) 'av1': VideoCaps.av1Flag,
            if (copyVideo && !compat) 'copy': 1,
          },
          options: Options(
            headers: _headers,
            validateStatus: (s) => true,
            sendTimeout: timeout,
            receiveTimeout: timeout,
          )).timeout(timeout, onTimeout: () {
            cancel.cancel(tr('Préparation bornée : le flux peut démarrer'));
            throw StateError('Sonde lente');
          });
      final code = r.statusCode ?? 0;
      final data = r.data is String ? _tryJson(r.data as String) : r.data;
      if (data is Map && (data['status'] is String || data['direct'] is bool)) {
        final c = StreamCheck.fromJson(Map<String, dynamic>.from(data), code);
        if (c.ok) {
          _checkCache[key] = (DateTime.now(), c);
          while (_checkCache.length > 64) { _checkCache.remove(_checkCache.keys.first); }
        }
        return c;
      }
      // Route absente (serveur pas encore relancé) : décision inconnue.
      return StreamCheck(known: false, httpStatus: code, status: 'unknown');
    } catch (_) {
      return const StreamCheck(known: false, httpStatus: 0, status: 'unreachable');
    }
  }

  static dynamic _tryJson(String s) {
    try { return jsonDecode(s); } catch (_) { return null; }
  }

  /// Lit les EN-TÊTES d'une réponse /api/stream (X-Stream-Mode / X-Stream-Start, C3)
  /// puis coupe immédiatement la connexion : on ne reçoit jamais le corps (film).
  /// ⚠️ Côté serveur, une requête transcodée démarre quand même ffmpeg le temps de
  /// répondre : à réserver au diagnostic / au contrôle a posteriori, PAS à chaque
  /// seek. Pour la décision avant lecture, utiliser [streamCheck].
  Future<StreamHead> streamHead(String url) async {
    final cancel = CancelToken();
    try {
      final r = await _dio.get<ResponseBody>(url,
          cancelToken: cancel,
          options: Options(
            headers: _headers,
            responseType: ResponseType.stream,
            validateStatus: (s) => true,
            receiveTimeout: const Duration(seconds: 15),
          )).timeout(const Duration(seconds: 20));
      final st = double.tryParse(r.headers.value('x-stream-start') ?? '');
      final head = StreamHead(
        status: r.statusCode ?? 0,
        mode: r.headers.value('x-stream-mode'),
        start: st,
      );
      // On ne voulait QUE les en-têtes : fermer le flux tout de suite (sinon
      // l'ancien diagnostic téléchargeait le film ENTIER en RAM).
      try { await r.data?.stream.listen(null).cancel(); } catch (_) {}
      cancel.cancel('head-only');
      return head;
    } catch (e) {
      cancel.cancel('head-only');
      return StreamHead(status: e is DioException ? (e.response?.statusCode ?? 0) : 0);
    }
  }

  /// Pourquoi la lecture a-t-elle échoué ? Renvoie un code HTTP équivalent
  /// (0 si le serveur est injoignable).
  ///
  /// Sans ça on affiche « Lecture impossible » à l'aveugle, et surtout on
  /// re-tente le mode compatible pour RIEN quand le fichier est illisible sur le
  /// disque (502) : le serveur ne peut pas lire les données, aucun ré-encodage
  /// n'y changera quoi que ce soit.
  ///
  /// Passe UNIQUEMENT par la sonde légère /api/stream/check (C2). L'ancienne sonde
  /// `Range: bytes=0-1` + `ResponseType.bytes` lançait un transcodage COMPLET et
  /// gardait tout le film en mémoire ; même un GET « en-têtes seuls » sur /api/stream
  /// démarre ffmpeg côté serveur. Serveur pas encore relancé (route absente) →
  /// [kStreamStatusUnknown] : l'appelant affiche le message générique, sans jamais
  /// toucher à /api/stream pour un diagnostic.
  static const int kStreamStatusUnknown = -1;
  Future<int> streamStatus(String filePath) async {
    final c = await streamCheck(filePath, fresh: true);
    if (c.known) return c.httpStatus;
    if (!c.reachable) return 0;
    return kStreamStatusUnknown;
  }

  /// Message lisible correspondant à l'échec de lecture d'un fichier.
  static String streamErrorMessage(int status) {
    switch (status) {
      case 404:
        return tr("Fichier introuvable — le serveur n'a pas accès au partage réseau de ce contenu.");
      case 502:
        // Texte affiché TEL QUEL par l'écran d'erreur du lecteur (DESIGN_SYSTEM §6.19).
        return tr('Le disque qui contient ce fichier ne répond pas. Réessaie plus tard ou choisis un autre titre.');
      case 503:
        return tr("Outil de conversion indisponible (ffmpeg) sur le serveur.");
      case 401:
        return tr("Session expirée — reconnecte-toi.");
      case 403:
        return tr("Accès refusé à ce fichier par le serveur.");
      case 0:
        return tr("Serveur injoignable.");
      case kStreamStatusUnknown:
        return tr("Lecture impossible");
      default:
        return status >= 500
            ? tr("Erreur de conversion serveur (ffmpeg).")
            : tr("Lecture impossible");
    }
  }

  // URL HLS façon Plex : playlist VOD segmentée (/api/hls) → seek/pause NATIFS côté ExoPlayer
  // (chaque segment est un transcode ffmpeg indépendant, pas de flux « live » non-seekable).
  String hlsUrl(String filePath, {String quality = 'native', int? audio, String? trace}) {
    quality = VideoCaps.playbackQuality(quality);
    var u = '$baseUrl/api/hls?path=${_enc(filePath)}';
    if (trace != null) u += '&cv_session=${_enc(trace)}';
    if (quality != 'native') u += '&quality=$quality';
    if (audio != null) u += '&audio=$audio';
    u += '&hevc=${VideoCaps.hevcFlag}';   // idem streamUrl : vraie 4K si l'appareil décode le HEVC
    // ⚠️ Le jeton est propagé par le SERVEUR dans les URL de segments de la playlist
    // (ExoPlayer ne rejoue pas nos paramètres sur /api/hls/seg).
    return _withTk(u);
  }

  /// URL de TÉLÉCHARGEMENT hors-ligne : fichier original brut (Content-Length +
  /// range), pas le flux ffmpeg — pour un download fiable et complet.
  String downloadUrl(String filePath) => _withTk('$baseUrl/api/download?path=${_enc(filePath)}');

  Future<int?> reportPlayback(Map<String, dynamic> report) async {
    try {
      final result = await _dio.post<Map<String, dynamic>>('$baseUrl/api/media/report',
          data: report, options: Options(headers: _headers));
      return (result.data?['id'] as num?)?.toInt();
    } on DioException {
      return null;
    }
  }

  /// Qualités de lecture disponibles selon la résolution source :
  /// [{id:'native'|'1080p'|'720p'|'480p', label, width, height, native?}].
  Future<List<dynamic>> qualityTracks(String filePath) async {
    try {
      final r = await _dio.get('$baseUrl/api/quality-tracks',
          queryParameters: {'path': filePath}, options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return const [];
  }

  /// Durée réelle (secondes) via ffprobe — fiable pour les flux remux fMP4
  /// dont le lecteur natif ne connaît pas la durée.
  Future<int> duration(String filePath) async {
    try {
      final r = await _dio.get('$baseUrl/api/duration',
          queryParameters: {'path': filePath}, options: Options(headers: _headers));
      final d = r.data;
      if (d is Map && d['duration'] != null) {
        final v = d['duration'];
        return (v is num) ? v.round() : (double.tryParse('$v')?.round() ?? 0);
      }
    } catch (_) {}
    return 0;
  }

  /// Segments intro/générique via chapitres ffprobe : {intro:{start,end}|null, credits:{start,end}|null}.
  Future<Map<String, dynamic>> skipSegments(String filePath, {bool series = false}) async {
    try {
      final r = await _dio.get('$baseUrl/api/skip-segments',
          queryParameters: {'path': filePath, if (series) 'series': '1'},
          options: Options(headers: _headers));
      if (r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return const {};
  }

  /// Pistes audio d'un fichier : [{index, lang, label}].
  Future<List<dynamic>> audioTracks(String filePath) async {
    try {
      final r = await _dio.get('$baseUrl/api/audio-tracks',
          queryParameters: {'path': filePath}, options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return const [];
  }

  /// Sous-titres dispo : [{name,label,url,embedded,forced}].
  Future<List<dynamic>> subtitles(String filePath) async {
    try {
      final r = await _dio.get('$baseUrl/api/subtitles',
          queryParameters: {'path': filePath}, options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return const [];
  }

  String subUrl(String relUrl) =>
      relUrl.startsWith('http') ? relUrl : _withTk('$baseUrl$relUrl');

  /// Récupère un sous-titre WebVTT (texte). '' = indisponible.
  ///
  /// Piste INTÉGRÉE (MKV) pas encore extraite : le serveur attend ~20 s puis répond
  /// **202** + `Retry-After` pendant que l'extraction continue (ffmpeg lit TOUT le
  /// fichier à travers le réseau : plusieurs minutes pour un gros film). Le corps du 202
  /// contient les répliques DÉJÀ extraites (`X-Subtitle-Upto` = fin de la dernière, en s) :
  /// [onPartial] les reçoit pour les afficher tout de suite. On réessaie (délai
  /// `Retry-After`, borné 1 à 10 s) jusqu'à [maxWait] ; [cancelled] arrête l'attente.
  /// Au-delà du délai, la partie déjà reçue est rendue (mieux que rien).
  /// Même chose pour les sous-titres GÉNÉRÉS PAR IA (contrat A1, /api/subtitle/ai) : une
  /// partie est « nouvelle » si `X-Subtitle-Upto` avance OU si le corps s'allonge, et un
  /// hoquet réseau PENDANT l'attente (le serveur a déjà répondu 202) ne perd plus tout :
  /// on réessaie jusqu'au délai.
  Future<String> fetchVtt(String relUrl,
      {Duration maxWait = const Duration(minutes: 15), bool Function()? cancelled,
      void Function(String vtt, double upto)? onPartial}) async {
    final deadline = DateTime.now().add(maxWait);
    var partial = '';
    var shownUpto = 0.0;
    var waiting = false;   // le serveur a déjà répondu 202 (traitement en cours)
    while (true) {
      try {
        final r = await _dio.get(subUrl(relUrl),
            options: Options(headers: _headers, responseType: ResponseType.plain,
                validateStatus: (s) => true));
        final c = r.statusCode ?? 0;
        if (c == 202) {
          waiting = true;
          final upto = double.tryParse(r.headers.value('x-subtitle-upto') ?? '') ?? 0;
          final body = '${r.data ?? ''}';
          if (upto > shownUpto || body.length > partial.length) {
            if (upto > shownUpto) shownUpto = upto;
            partial = body;
            if (onPartial != null && !(cancelled?.call() ?? false)) onPartial(partial, shownUpto);
          }
          final ra = int.tryParse(r.headers.value('retry-after') ?? '') ?? 3;
          final wait = Duration(seconds: ra.clamp(1, 10));
          if (DateTime.now().add(wait).isAfter(deadline)) return partial;
          await Future<void>.delayed(wait);
          if (cancelled?.call() ?? false) return '';
          continue;
        }
        if (c < 200 || c >= 300) return '';
        return '${r.data ?? ''}';
      } catch (_) {
        if (!waiting) return '';
        const wait = Duration(seconds: 4);
        if (DateTime.now().add(wait).isAfter(deadline)) return partial;
        await Future<void>.delayed(wait);
        if (cancelled?.call() ?? false) return '';
      }
    }
  }

  /// Test RAPIDE de joignabilité d'un serveur (basculement local/public).
  /// Petite requête `/api/ping` (avant : tout l'index.html du web, 2,5 s + 2,5 s par
  /// URL, en série → jusqu'à 10 s de splash hors de la maison). N'importe quelle
  /// réponse < 500 prouve que CinéVault répond (un ancien serveur sans /api/ping
  /// renvoie un 404 minuscule) ; un 5xx = tunnel/proxy sans serveur derrière.
  /// Adresse PUBLIQUE actuelle de la maison, vue par le serveur (contrat N1,
  /// `GET /api/server/addresses`) : la box change d'IP de temps en temps, l'appli la
  /// réapprend à chaque connexion. null = route absente (ancien serveur) ou inconnue.
  Future<String?> serverPublicIp() async {
    try {
      final r = await _dio.get('$baseUrl/api/server/addresses',
          options: Options(headers: _headers, validateStatus: (s) => true));
      final d = r.data is String ? _tryJson(r.data as String) : r.data;
      if (r.statusCode != 200 || d is! Map || d['ok'] != true) return null;
      final ip = '${d['public_ip'] ?? ''}'.trim();
      return RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(ip) ? ip : null;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> reachable(String base,
      {Duration timeout = const Duration(milliseconds: 1800)}) async {
    if (base.isEmpty) return false;
    final dio = Dio(BaseOptions(connectTimeout: timeout, receiveTimeout: timeout, sendTimeout: timeout));
    try {
      final r = await dio
          .get('$base/api/ping',
              options: Options(
                validateStatus: (s) => s != null && s < 600,
                responseType: ResponseType.plain,
              ))
          .timeout(timeout + const Duration(milliseconds: 700));
      return r.statusCode != null && r.statusCode! < 500;
    } catch (_) {
      return false;
    } finally {
      dio.close(force: true);
    }
  }

  // ── Auth ────────────────────────────────────────────────────────────────
  Future<Map<String, dynamic>> login(String username, String password) async {
    final r = await _dio.post('$baseUrl/api/auth/login',
        data: {'username': username, 'password': password},
        options: Options(validateStatus: (s) => true));
    return Map<String, dynamic>.from(r.data as Map);
  }

  Future<Map<String, dynamic>> tvPair(String action, Map<String, String> data) async {
    final r = await _dio.post('$baseUrl/api/auth/tv-pair/$action', data: data,
      options: Options(headers: action == 'approve' ? _headers : null,
        receiveTimeout: const Duration(seconds: 8), validateStatus: (_) => true));
    if (r.statusCode == 410) return {'status': 'expired'};
    if (r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    if (r.statusCode == 404 || r.statusCode == 405) return {'status': 'unsupported'};
    return {};
  }

  Future<Map<String, dynamic>> viewingCalendar({String? showKey, bool? follow}) async {
    final options = Options(headers: _headers, receiveTimeout: const Duration(seconds: 10));
    final r = follow == null
        ? await _dio.get('$baseUrl/api/me/calendar', queryParameters: {if (showKey != null) 'show_key': showKey}, options: options)
        : await _dio.post('$baseUrl/api/me/calendar', data: {'show_key': showKey, 'follow': follow}, options: options);
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// Utilisateur courant, ou null (jeton invalide OU réseau KO — voir [meChecked]
  /// pour distinguer les deux : seul un 401 doit déconnecter).
  Future<UserModel?> me() async => (await meChecked()).user;

  /// Vérifie le jeton en distinguant « refusé » (401) de « réseau KO ».
  Future<MeResult> meChecked({Duration timeout = const Duration(seconds: 8)}) async {
    if (token == null) return const MeResult(AuthCheck.unauthorized);
    try {
      final r = await _dio
          .get('$baseUrl/api/auth/me',
              options: Options(headers: _headers, validateStatus: (s) => true,
                  receiveTimeout: timeout, sendTimeout: timeout))
          .timeout(timeout + const Duration(seconds: 2));
      if (r.statusCode == 401) return const MeResult(AuthCheck.unauthorized);
      final d = r.data is String ? _tryJson(r.data as String) : r.data;
      if (r.statusCode == 200 && d is Map) {
        if (d['ok'] == true && d['user'] is Map) {
          // `is_admin` est à la RACINE de la réponse (droit décidé par le serveur).
          final u = UserModel.fromJson(Map<String, dynamic>.from(d['user'] as Map));
          _preferenceUid='${u.id}';
          final rootLibs = d['libraries'] is List ? [for (final e in d['libraries'] as List) '$e'] : null;
          return MeResult(AuthCheck.ok, u.withAdmin(u.isAdmin || d['is_admin'] == true).withLibraries(rootLibs ?? u.libraries));
        }
        if (d['ok'] == false) return const MeResult(AuthCheck.unauthorized);
      }
      // 5xx, page HTML d'un proxy/tunnel, JSON inattendu… : PAS une preuve d'expiration.
      return const MeResult(AuthCheck.network);
    } catch (_) {
      return const MeResult(AuthCheck.network);
    }
  }

  List<dynamic> _asList(dynamic data, [String key = '']) {
    if (data is List) return data;
    if (data is Map) {
      if (key.isNotEmpty && data[key] is List) return data[key] as List;
      for (final v in data.values) {
        if (v is List) return v;
      }
    }
    return const [];
  }

  // ── Catalogue ───────────────────────────────────────────────────────────
  Future<List<Movie>> movies() async {
    final r = await _dio.get('$baseUrl/api/movies', options: Options(headers: _headers));
    return _asList(r.data, 'movies')
        .whereType<Map>()
        .map((e) => Movie.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<String?> movieRevision() async {
    final r = await _dio.get('$baseUrl/api/library/changes', options: Options(headers: _headers));
    final body = r.data;
    if (body is! Map) return null;
    final revisions = body['revisions'];
    return revisions is Map ? revisions['movies']?.toString() : null;
  }

  Future<List<Movie>> missingMovies(String query) async {
    final r = await _dio.get('$baseUrl/api/movies/missing',
        queryParameters: {'q': query}, options: Options(headers: _headers));
    return _asList(r.data, 'movies').whereType<Map>()
        .map((e) => Movie.fromJson(Map<String, dynamic>.from(e))).toList();
  }

  Future<List<Series>> series() async {
    final r = await _dio.get('$baseUrl/api/series', options: Options(headers: _headers));
    return _asList(r.data, 'series')
        .whereType<Map>()
        .map((e) => Series.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// Facettes des séries (lot A2, catalogue Séries) : genres, date d'ajout, favori et
  /// compteur d'épisodes vus, que le modèle [Series] ne garde pas. Clé = show_key.
  /// NULL en cas d'échec (le catalogue reste utilisable sans genres).
  Future<Map<String, Map<String, dynamic>>?> seriesFacets() async {
    try {
      final r = await _dio.get('$baseUrl/api/series', options: Options(headers: _headers));
      final out = <String, Map<String, dynamic>>{};
      for (final e in _asList(r.data, 'series').whereType<Map>()) {
        final key = '${e['show_key'] ?? ''}';
        if (key.isEmpty) continue;
        var g = e['genres'];
        if (g is String) {
          try {
            g = jsonDecode(g);
          } catch (_) {
            g = const [];
          }
        }
        out[key] = {
          'genres': g is List
              ? g
                  .map((x) => x is Map ? '${x['name'] ?? ''}' : '$x')
                  .where((x) => x.isNotEmpty)
                  .toList()
              : const <String>[],
          'cached_at': '${e['cached_at'] ?? ''}',
          'added_at': parseEpochSec(e['added_at']),
          'favorite': e['favorite'] == true || e['favorite'] == 1,
          'watched_count': (e['watched_count'] as num?)?.toInt() ?? 0,
          'episode_count': (e['episode_count'] as num?)?.toInt() ?? 0,
        };
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  /// « Nouveaux épisodes » de l'accueil (lot A2, §5.9) : `new_episodes` de /api/home,
  /// un épisode par série (show_key, file_path, season_number, episode_number,
  /// episode_title, still_path, show_name, poster_path, backdrop_path, cached_at).
  /// NULL en cas d'échec (l'accueil garde ce qu'il affiche).
  Future<List<Map<String, dynamic>>?> homeNewEpisodes() async {
    try {
      final r = await _dio.get('$baseUrl/api/home', options: Options(headers: _headers));
      final d = r.data;
      if (d is! Map) return null;
      return ((d['new_episodes'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> movieDetail(String filePath) async {
    final r = await _dio.get('$baseUrl/api/movies/detail',
        queryParameters: {'path': filePath}, options: Options(headers: _headers));
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// Emplacement (disque/dossier) + poids d'un film.
  Future<Map<String, dynamic>> movieLocation(String filePath) async {
    try {
      final r = await _dio.get('$baseUrl/api/movies/location',
          queryParameters: {'path': filePath}, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {}; }
  }

  Future<Map<String, dynamic>> catalogueTracks(List<String> paths, Set<String> filters, int cursor) async {
    final r = await _dio.post('$baseUrl/api/movies/track-filter',
        data: {'paths': paths, 'filters': filters.toList(), 'cursor': cursor},
        options: Options(headers: _headers));
    return Map<String, dynamic>.from(r.data as Map);
  }

  Future<List<Map<String, dynamic>>> catalogueSearches(int userId, {Map<String, dynamic>? pin, String? remove}) async {
    final r = await _dio.request('$baseUrl/api/me/catalog-searches',
        data: pin,
        queryParameters: remove == null ? null : {'id': remove},
        options: Options(
            method: pin != null ? 'POST' : (remove != null ? 'DELETE' : 'GET'),
            headers: {..._headers, 'X-CV-User-ID': '$userId'}));
    return ((r.data as Map)['searches'] as List).whereType<Map>().map((entry) => Map<String, dynamic>.from(entry)).toList();
  }

  /// Disque + poids TOTAL d'une série (somme des épisodes présents).
  Future<Map<String, dynamic>> seriesLocation(String showKey) async {
    try {
      final r = await _dio.get('$baseUrl/api/series/location',
          queryParameters: {'key': showKey}, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {}; }
  }

  /// « Mon activité » sur un titre : nb de visionnages + dates.
  Future<Map<String, dynamic>> watchActivity(int tmdbId, String type) async {
    try {
      final r = await _dio.get('$baseUrl/api/watch-activity',
          queryParameters: {'tmdb_id': tmdbId, 'type': type}, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {
      return {'count': 0, 'watches': []};
    }
  }

  /// Lignes « Parce que tu as regardé X » (similaires en biblio).
  Future<List<Map<String, dynamic>>> recommendations() async {
    try {
      final r = await _dio.get('$baseUrl/api/recommendations', options: Options(headers: _headers));
      final rows = (r.data is Map ? (r.data['rows'] as List?) : null) ?? [];
      return rows.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Films les plus REGARDÉS (file_path ordonnés par nb de visionnages).
  /// Renvoie [] si l'endpoint n'existe pas encore (prod pas redémarrée).
  Future<List<String>> mostWatched() async {
    try {
      final r = await _dio.get('$baseUrl/api/most-watched',
          options: Options(headers: _headers, validateStatus: (s) => true));
      if (r.statusCode != 200 || r.data is! Map) return [];
      final rows = (r.data['movies'] as List?) ?? [];
      return rows.whereType<Map>().map((e) => '${e['file_path'] ?? ''}').where((s) => s.isNotEmpty).toList();
    } catch (_) {
      return [];
    }
  }

  Future<int> movieProgress(String filePath) async {
    try {
      final r = await _dio.get('$baseUrl/api/movies/progress',
          queryParameters: {'path': filePath}, options: Options(headers: _headers));
      final d = r.data;
      if (d is Map && d['position'] != null) {
        return (d['position'] is num) ? (d['position'] as num).toInt() : int.tryParse('${d['position']}') ?? 0;
      }
    } catch (_) {}
    return 0;
  }

  /// Position d'un ÉPISODE pour le compte courant (0 si inconnue / erreur).
  Future<int> seriesProgress(String filePath) async =>
      (await progress(filePath, series: true))?.position ?? 0;

  /// Progression complète (position, durée, terminé C4, date serveur) ou null si le
  /// serveur ne répond pas — l'appelant distingue ainsi « 0 » de « inconnu ».
  Future<ProgressInfo?> progress(String filePath, {bool series = false,
      Duration timeout = const Duration(seconds: 6)}) async {
    if (filePath.isEmpty) return null;
    try {
      final r = await _dio
          .get('$baseUrl/api/${series ? 'series' : 'movies'}/progress',
              queryParameters: {'path': filePath},
              options: Options(headers: _headers, receiveTimeout: timeout, sendTimeout: timeout))
          .timeout(timeout + const Duration(seconds: 1));
      if (r.data is Map) return ProgressInfo.fromJson(Map<String, dynamic>.from(r.data as Map));
    } catch (_) {}
    return null;
  }

  /// Enregistre la position. Renvoie true seulement si le serveur l'a ACCEPTÉE (2xx) —
  /// l'appelant garde sinon la position en file d'attente locale (hors-ligne).
  /// [clientTs] (epoch s) = moment réel où la position a été prise : envoyé lors de la
  /// synchro hors-ligne pour que le serveur n'écrase pas une progression plus récente.
  ///
  /// Arbitrage multi-appareils (R13) : [sessionId] identifie l'INSTANCE du lecteur
  /// (une par ouverture — cf. [newPlaybackSessionId]) et [playing] dit si la vidéo
  /// défilait au moment de la mesure. Le serveur refuse alors qu'une session EN PAUSE
  /// écrase une autre session qui vient d'écrire (< 30 s). Sans [sessionId], on envoie
  /// l'identifiant de ce processus ([clientSessionId]) ; sans [playing], rien (pas
  /// d'arbitrage, comme avant).
  Future<bool> saveProgress(String filePath, int position, int duration,
          {int? clientTs, String? sessionId, bool? playing}) =>
      _postProgress('movies', filePath, position, duration, clientTs, sessionId, playing);

  Future<bool> saveSeriesProgress(String filePath, int position, int duration,
          {int? clientTs, String? sessionId, bool? playing}) =>
      _postProgress('series', filePath, position, duration, clientTs, sessionId, playing);

  /// Identifiant de CE processus d'application (stable jusqu'à sa fermeture).
  static final String clientSessionId = newPlaybackSessionId('app');

  /// Nouvel identifiant de session de lecture : à créer UNE fois par instance de
  /// lecteur et à repasser à chaque sauvegarde de cette instance (≤ 64 caractères).
  static String newPlaybackSessionId([String prefix = 'apk']) {
    final r = Random();
    final rnd = List.generate(12, (_) => r.nextInt(36).toRadixString(36)).join();
    return '$prefix-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}-$rnd';
  }

  Future<bool> _postProgress(String kind, String filePath, int position, int duration,
      int? clientTs, [String? sessionId, bool? playing]) async {
    if (filePath.isEmpty) return false;
    final sid = (sessionId == null || sessionId.isEmpty) ? clientSessionId : sessionId;
    try {
      final r = await _dio.post('$baseUrl/api/$kind/progress',
          queryParameters: {'path': filePath},
          data: {
            'position': position,
            'duration': duration,
            if (clientTs != null && clientTs > 0) 'client_ts': clientTs,
            'session_id': sid.length > 64 ? sid.substring(0, 64) : sid,
            if (playing != null) 'playing': playing,
          },
          options: Options(headers: _headers, validateStatus: (s) => true,
              sendTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 15)));
      final c = r.statusCode ?? 0;
      return c >= 200 && c < 300 && !(r.data is Map && (r.data as Map)['ok'] == false);
    } catch (_) {
      return false;
    }
  }

  /// Progression de PLUSIEURS fichiers (films OU épisodes) en un appel :
  /// POST /api/movies/progress-batch {paths} → {chemin: ProgressInfo} (chemins sans
  /// progression absents). Par paquets de 500 (ancien plafond serveur). Passe par le
  /// client principal : un 401 `auth_expired` (jeton expiré, R14) déclenche
  /// [onUnauthorized] comme partout ailleurs — jamais de repli silencieux sur la
  /// progression globale. null = réponse inutilisable (réseau KO, 401, 5xx) :
  /// l'appelant garde son repli.
  Future<Map<String, ProgressInfo>?> progressBatch(Iterable<String> paths,
      {Duration timeout = const Duration(seconds: 8)}) async {
    final ps = paths.where((p) => p.isNotEmpty).toSet().toList();
    final out = <String, ProgressInfo>{};
    if (ps.isEmpty) return out;
    try {
      for (var i = 0; i < ps.length; i += 500) {
        final chunk = ps.sublist(i, i + 500 > ps.length ? ps.length : i + 500);
        final r = await _dio
            .post('$baseUrl/api/movies/progress-batch',
                data: {'paths': chunk},
                options: Options(headers: _headers, validateStatus: (s) => true,
                    sendTimeout: timeout, receiveTimeout: timeout))
            .timeout(timeout + const Duration(seconds: 2));
        final c = r.statusCode ?? 0;
        if (c < 200 || c >= 300 || r.data is! Map) return null;   // 401 → onUnauthorized déjà appelé
        (r.data as Map).forEach((k, v) {
          if (v is Map) out['$k'] = ProgressInfo.fromJson(Map<String, dynamic>.from(v));
        });
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  Future<void> toggleFavorite(String filePath, bool fav) async {
    try {
      await _dio.post('$baseUrl/api/movies/favorite',
          data: {'file_path': filePath, 'favorite': fav},
          options: Options(headers: _headers, validateStatus: (s) => true));
    } catch (_) {}
  }

  // Marque un film / épisode vu ou non-vu (status 'watched' ou ''). true = accepté
  // par le serveur (avant : erreurs avalées → l'interface restait « vue » sans rien au serveur).
  Future<bool> setWatchStatus(String filePath, String status) async {
    try {
      final r = await _dio.post('$baseUrl/api/movies/watch-status',
          data: {'file_path': filePath, 'status': status},
          options: Options(headers: _headers, validateStatus: (s) => true));
      final c = r.statusCode ?? 0;
      return c >= 200 && c < 300 && !(r.data is Map && (r.data as Map)['ok'] == false);
    } catch (_) {
      return false;
    }
  }

  /// Marque vu / non-vu une LISTE de fichiers en UN appel (saison, série entière).
  /// POST /api/watched/batch {file_paths, watched} → {ok, count}. Envoyer les chemins
  /// dans l'ordre S/E : le serveur date les lignes dans cet ordre (« dernier vu »).
  /// Renvoie null si la route n'existe pas (serveur pas encore relancé) → l'appelant
  /// repasse en appels unitaires ; false si le serveur a refusé / réseau KO.
  Future<bool?> setWatchedBatch(List<String> filePaths, bool watched) async {
    if (filePaths.isEmpty) return true;
    try {
      // Par paquets de 500 (le serveur plafonne une requête vers ~2000 chemins).
      for (var i = 0; i < filePaths.length; i += 500) {
        final chunk = filePaths.sublist(i, i + 500 > filePaths.length ? filePaths.length : i + 500);
        final r = await _dio.post('$baseUrl/api/watched/batch',
            data: {'file_paths': chunk, 'watched': watched},
            options: Options(headers: _headers, validateStatus: (s) => true,
                receiveTimeout: const Duration(seconds: 60)));
        final c = r.statusCode ?? 0;
        final isJson = r.data is Map;
        if ((c == 404 || c == 405) && !isJson) {
          if (i == 0) return null;          // route inconnue dès le 1er paquet
          return false;
        }
        if (!(c == 200 && isJson && (r.data as Map)['ok'] == true)) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> trailerKey(int tmdbId, String type, String title) async {
    try {
      final r = await _dio.get('$baseUrl/api/trailer', queryParameters: {
        'tmdb_id': tmdbId, 'type': type, 'title': title,
      }, options: Options(headers: _headers));
      final k = (r.data is Map) ? r.data['key'] : null;
      return (k == null) ? null : '$k';
    } catch (_) {
      return null;
    }
  }

  String trailerProxyUrl(String key) => _withTk('$baseUrl/api/trailer-proxy/$key');

  /// Bande-annonce : clé YouTube principale + CANDIDATES (vidéos officielles TMDB d'abord,
  /// recherche YouTube en dernier) — de quoi essayer la suivante si YouTube bloque la 1re.
  /// Liste vide = aucune bande-annonce connue (ou serveur injoignable).
  Future<List<String>> trailerKeys(int tmdbId, String type, String title) async {
    try {
      final r = await _dio.get('$baseUrl/api/trailer', queryParameters: {
        'tmdb_id': tmdbId, 'type': type, 'title': title,
      }, options: Options(headers: _headers, validateStatus: (s) => true));
      final d = r.data;
      if (d is! Map) return const [];
      final out = <String>[];
      void add(Object? k) {
        final s = '${k ?? ''}'.trim();
        if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(s) && !out.contains(s)) out.add(s);
      }
      add(d['key']);
      final c = d['candidates'];
      if (c is List) c.forEach(add);
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// PRÉPARE le flux d'une bande-annonce côté serveur (GET `/api/yt-stream/<clé>`) : yt-dlp
  /// y résout la vidéo (5 à 20 s la 1re fois, puis gardée 2 h), si bien que
  /// /api/trailer-proxy répond ensuite tout de suite — le lecteur natif abandonne au bout
  /// de 8 s sans réponse. true = prête ; false = refusée (YouTube bloque cette vidéo pour le
  /// serveur, ou outils absents) ; null = inconnu (ancien serveur, réseau) → tenter quand même.
  Future<bool?> trailerPrepare(String key) async {
    try {
      final r = await _dio.get('$baseUrl/api/yt-stream/$key',
          options: Options(
            headers: _headers,
            validateStatus: (s) => true,
            receiveTimeout: const Duration(seconds: 45),
          )).timeout(const Duration(seconds: 50));
      final c = r.statusCode ?? 0;
      final d = r.data is String ? _tryJson(r.data as String) : r.data;
      if (c == 200 && d is Map && d['ok'] == true) return true;
      if (c == 503 || c == 400 || (d is Map && d['ok'] == false && c != 404)) return false;
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<SeriesDetail> seriesDetail(String showKey) async {
    final r = await _dio.get('$baseUrl/api/series/detail',
        queryParameters: {'key': showKey}, options: Options(headers: _headers));
    return SeriesDetail.fromJson(Map<String, dynamic>.from(r.data as Map));
  }

  /// Saisons/épisodes manquants (TMDB vs NAS) + statut de demande.
  Future<Map<String, dynamic>> seriesMissing(String showKey) async {
    try {
      final r = await _dio.get('$baseUrl/api/series/missing',
          queryParameters: {'key': showKey},
          options: Options(headers: _headers, validateStatus: (s) => true));
      if (r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return {'tmdb_id': 0, 'seasons': [], 'missing_seasons': []};
  }

  // ── Demandes ──────────────────────────────────────────────────────────────
  Future<List<dynamic>> tmdbSearch(String q) async {
    final r = await _dio.get('$baseUrl/api/tmdb/search',
        queryParameters: {'q': q}, options: Options(headers: _headers));
    final d = r.data;
    if (d is Map && d['results'] is List) return d['results'] as List;
    return const [];
  }

  Future<Map<String, dynamic>> tmdbDetail(String type, int id) async {
    final r = await _dio.get('$baseUrl/api/tmdb/detail',
        queryParameters: {'type': type, 'id': id}, options: Options(headers: _headers));
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// Films & séries en TENDANCE (TMDB) matchés à la bibliothèque (in_library/file_path/show_key).
  Future<Map<String, dynamic>> trending({String window = 'week'}) async {
    try {
      final r = await _dio.get('$baseUrl/api/trending',
          queryParameters: {'window': window}, options: Options(headers: _headers));
      if (r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return {'movies': [], 'shows': []};
  }

  /// Épisodes d'une saison TMDB (avec statut sorti/à venir).
  Future<List<dynamic>> tmdbSeason(int id, int season) async {
    try {
      final r = await _dio.get('$baseUrl/api/tmdb/season',
          queryParameters: {'id': id, 'season': season}, options: Options(headers: _headers));
      final d = r.data;
      if (d is Map && d['episodes'] is List) return d['episodes'] as List;
    } catch (_) {}
    return const [];
  }

  Map<String, dynamic>? _lastRequests;
  Future<Map<String, dynamic>>? _requestsFlight;
  int _requestsGeneration = 0;
  final household = ValueNotifier<HouseholdRequests>(const HouseholdRequests.empty());

  void _storeRequests(Map<String, dynamic> data) {
    _lastRequests = data;
    household.value = HouseholdRequests.fromResponse(data);
  }

  Future<Map<String, dynamic>> requests() =>
      _requestsFlight ??= _fetchRequests(_requestsGeneration);

  void _recordRequest(Map<String, dynamic> sent, Map<String, dynamic>? returned, {required bool created}) {
    _requestsGeneration++;
    _requestsFlight = null;
    final previous = _lastRequests ?? const <String, dynamic>{};
    final row = {...sent, 'status': 'pending', ...?returned};
    final key = HouseholdRequests.key(row);
    final rows = (previous['requests'] as List?) ?? const [];
    final householdRows = (previous['household'] as List?) ?? rows;
    _storeRequests({...previous,
      'household': [row, ...householdRows.whereType<Map>().where((r) => HouseholdRequests.key(r) != key)],
      'requests': [
        if (created && returned?['id'] != null) row,
        ...rows.whereType<Map>().where((r) => !created || returned?['id'] == null || r['id'] != returned!['id']),
      ],
    });
  }

  /// Demandes (les miennes, ou toutes pour l'admin). NE LÈVE JAMAIS : un incident sur
  /// /api/requests ne doit pas faire échouer une fiche entière (Future.wait). En cas
  /// d'échec → dernière réponse connue marquée `stale: true`, sinon liste vide +
  /// `error: true`.
  Future<Map<String, dynamic>> _fetchRequests(int generation) async {
    try {
      final r = await _dio.get('$baseUrl/api/requests', options: Options(headers: _headers));
      if (r.data is Map) {
        final d = Map<String, dynamic>.from(r.data as Map);
        if (generation == _requestsGeneration) {
          _storeRequests(d);
          return d;
        }
      }
    } catch (_) {
      // Offline: keep the last snapshot, including acknowledged writes.
    } finally {
      if (generation == _requestsGeneration) _requestsFlight = null;
    }
    final last = _lastRequests;
    if (last != null) return {...last, 'stale': true};
    return {'requests': const [], 'error': true};
  }

  /// Une demande « bloque » un nouveau clic seulement si elle est encore active :
  /// une demande REFUSÉE peut être refaite.
  static bool isActiveRequest(Map r) {
    final st = '${r['status'] ?? 'pending'}';
    return st != 'refused' && st != 'rejected' && st != 'cancelled';
  }

  /// Clé d'unicité d'une demande : type + id TMDB + saison/épisode (un film et une
  /// série peuvent partager le même id TMDB).
  static String requestKey(Map r) => HouseholdRequests.key(r);

  Future<Map<String, dynamic>> createRequest(Map<String, dynamic> data) async {
    final r = await _dio.post('$baseUrl/api/requests',
        data: data, options: Options(headers: _headers, validateStatus: (s) => true));
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// Statuts d'une demande ENCORE ACTIVE (même règle que le serveur : une nouvelle demande
  /// du même titre est refusée tant qu'il en existe une). Une demande refusée peut être refaite.
  static const activeRequestStatuses = HouseholdRequests.activeStatuses;

  /// Crée une demande (contrat R1) en distinguant « créée », « déjà demandée » (409 ; ancien
  /// serveur : 400 « Tu as déjà fait cette demande ») et « déjà dans la bibliothèque » (400).
  /// Ne lève jamais (réseau coupé → `status` 0).
  Future<RequestOutcome> sendRequest(Map<String, dynamic> data) async {
    try {
      final session = token;
      final r = await _dio.post('$baseUrl/api/requests',
          data: data, options: Options(headers: _headers, validateStatus: (s) => true));
      if (session != token) return RequestOutcome(error: tr('Le compte a changé.'));
      final c = r.statusCode ?? 0;
      final raw = r.data is String ? _tryJson(r.data as String) : r.data;
      final d = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
      final req = d['request'] is Map ? Map<String, dynamic>.from(d['request'] as Map) : null;
      if (c >= 200 && c < 300 && d['ok'] == true) {
        _recordRequest(data, req, created: true);
        return RequestOutcome(ok: true, status: c, request: req);
      }
      final err = '${d['error'] ?? ''}'.trim();
      final low = err.toLowerCase();
      final already = c == 409 || low.contains('déjà demandé') || low.contains('déjà fait');
      if (already) _recordRequest(data, req, created: false);
      final inLib = !already &&
          (low.contains('biblioth') || (low.contains('already') && low.contains('library')));
      return RequestOutcome(
        status: c,
        alreadyRequested: already,
        inLibrary: inLib,
        request: req,
        error: err.isNotEmpty
            ? err
            : (c == 401 ? tr('Session expirée — reconnecte-toi.') : tr("La demande n'a pas pu être envoyée.")),
      );
    } catch (_) {
      return RequestOutcome(status: 0, error: tr('Serveur injoignable — réessaie.'));
    }
  }

  /// « Retirer ma demande » : DELETE `/api/requests/<id>` (le demandeur, ou l'admin).
  /// true = supprimée (ou déjà absente côté serveur).
  Future<bool> deleteRequest(int id) async {
    if (id <= 0) return false;
    try {
      final r = await _dio.delete('$baseUrl/api/requests/$id',
          options: Options(headers: _headers, validateStatus: (s) => true));
      final c = r.statusCode ?? 0;
      final ok = c >= 200 && c < 300 && !(r.data is Map && (r.data as Map)['ok'] == false);
      if (ok) {
        _requestsGeneration++;
        _requestsFlight = null;
        await requests();
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  Future<void> updateRequest(int id, Map<String, dynamic> data) async {
    await _dio.post('$baseUrl/api/requests/$id',
        data: data, options: Options(headers: _headers, validateStatus: (s) => true));
  }

  // ── Suggestions d'amélioration de l'app (boîte à idées) ───────────────────
  Future<Map<String, dynamic>> suggestions() async {
    final r = await _dio.get('$baseUrl/api/suggestions', options: Options(headers: _headers));
    return Map<String, dynamic>.from(r.data as Map);
  }

  Future<Map<String, dynamic>> createSuggestion(String text) async {
    final r = await _dio.post('$baseUrl/api/suggestions',
        data: {'text': text}, options: Options(headers: _headers, validateStatus: (s) => true));
    return Map<String, dynamic>.from(r.data as Map);
  }

  Future<void> updateSuggestion(int id, String status) async {
    await _dio.post('$baseUrl/api/suggestions/$id',
        data: {'status': status}, options: Options(headers: _headers, validateStatus: (s) => true));
  }

  Future<void> deleteSuggestion(int id) async {
    await _dio.delete('$baseUrl/api/suggestions/$id',
        options: Options(headers: _headers, validateStatus: (s) => true));
  }

  // ── Stats / Bilan ─────────────────────────────────────────────────────────
  Future<Map<String, dynamic>> myStats() async {
    final r = await _dio.get('$baseUrl/api/me/stats', options: Options(headers: _headers));
    final d = Map<String, dynamic>.from(r.data as Map);
    if (d['stats'] is Map) return Map<String, dynamic>.from(d['stats'] as Map);
    return d;
  }

  Future<List<dynamic>> genreStats() async {
    try {
      final r = await _dio.get('$baseUrl/api/me/genre-stats', options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return const [];
  }

  Future<Map<String, dynamic>?> recap(String period) async {
    try {
      final r = await _dio.get('$baseUrl/api/me/recap/$period', options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {
      return null;
    }
  }

  /// Détails TMDB (affiche/synopsis/date + en biblio) pour une liste de titres
  /// (ordre de visionnage). Chaque item : {'id': tmdbId, 'type': 'movie'|'tv'}.
  Future<List<Map<String, dynamic>>> tmdbDetailsBatch(List<Map<String, dynamic>> items) async {
    try {
      final r = await _dio.post('$baseUrl/api/tmdb/details-batch',
          data: {'items': items}, options: Options(headers: _headers));
      final list = (r.data is Map ? r.data['items'] as List? : null) ?? [];
      return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return [];
    }
  }

  /// « Qui regarde quoi » — présence live des autres utilisateurs.
  Future<List<Map<String, dynamic>>> nowWatching() async {
    try {
      final r = await _dio.get('$baseUrl/api/now-watching',
          options: Options(headers: _headers, validateStatus: (s) => true));
      final list = (r.data is Map ? r.data['watching'] as List? : null) ?? const [];
      return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<bool> getShareWatching() async {
    try {
      final r = await _dio.get('$baseUrl/api/me/share-watching', options: Options(headers: _headers));
      return (r.data is Map) && (r.data['enabled'] == true);
    } catch (_) {
      return true;
    }
  }

  Future<void> setShareWatching(bool enabled) async {
    try {
      await _dio.post('$baseUrl/api/me/share-watching',
          data: {'enabled': enabled}, options: Options(headers: _headers, validateStatus: (s) => true));
    } catch (_) {}
  }

  /// Contenu ajouté depuis `since` (ISO) — pour la notif « nouveau contenu ».
  Future<Map<String, dynamic>> newContent(String since) async {
    try {
      final r = await _dio.get('$baseUrl/api/new-content',
          queryParameters: {'since': since},
          options: Options(headers: _headers, validateStatus: (s) => true));
      if (r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return const {'now': '', 'movies': [], 'episodes': [], 'total': 0};
  }

  /// Scène(s) cachée(s) après le générique (liste curée par tmdb_id).
  Future<Map<String, dynamic>> postCredits(int tmdbId) async {
    if (tmdbId <= 0) return const {'has_scene': false, 'count': 0};
    try {
      final r = await _dio.get('$baseUrl/api/post-credits',
          queryParameters: {'tmdb_id': tmdbId},
          options: Options(headers: _headers, validateStatus: (s) => true));
      if (r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return const {'has_scene': false, 'count': 0};
  }

  /// Chapitres du fichier (MKV) pour la barre du lecteur.
  Future<List<Map<String, dynamic>>> chapters(String filePath) async {
    try {
      final r = await _dio.get('$baseUrl/api/chapters',
          queryParameters: {'path': filePath}, options: Options(headers: _headers));
      final list = (r.data is Map ? r.data['chapters'] as List? : null) ?? [];
      return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Envoie un extrait audio au serveur (→ Shazam RapidAPI) pour identifier la chanson.
  Future<Map<String, dynamic>?> shazamRecognize(List<int> bytes) async {
    try {
      final r = await _dio.post('$baseUrl/api/shazam/recognize',
          data: Stream.fromIterable([bytes]),
          options: Options(
            headers: {..._headers, 'Content-Length': bytes.length.toString()},
            contentType: 'application/octet-stream',
            validateStatus: (s) => true,
          ));
      return r.data is Map ? Map<String, dynamic>.from(r.data as Map) : null;
    } catch (_) {
      return null;
    }
  }

  /// Album officiel de la bande originale (nom + lien), choisi par le serveur.
  Future<Map<String, dynamic>?> spotifySoundtrack(String query,
      {bool isSeries = false, int tmdbId = 0}) async {
    try {
      final r = await _dio.get('$baseUrl/api/spotify/soundtrack',
          queryParameters: {'q': query, if (isSeries) 'series': '1', if (tmdbId > 0) 'tmdb': '$tmdbId'},
          options: Options(headers: _headers, receiveTimeout: const Duration(seconds: 45)));
      final a = (r.data is Map) ? r.data['album'] : null;
      return a is Map ? Map<String, dynamic>.from(a) : null;
    } catch (_) {
      return null;
    }
  }

  // ── Admin : corriger un mauvais match + scanner ──────────────────────────
  /// Cherche des candidats TMDB pour corriger une fiche (type 'movie' ou 'tv').
  Future<List<dynamic>> adminTmdbSearch(String q, String type) async {
    try {
      final r = await _dio.get('$baseUrl/api/admin/tmdb-search',
          queryParameters: {'q': q, 'type': type}, options: Options(headers: _headers));
      final l = (r.data is Map) ? r.data['results'] : null;
      return l is List ? l : const [];
    } catch (_) { return const []; }
  }

  /// Applique le bon match TMDB choisi (kind 'movie'|'series', key=file_path|show_key).
  Future<Map<String, dynamic>> adminFixMatch(String kind, String key, int tmdbId) async {
    try {
      final r = await _dio.post('$baseUrl/api/admin/fix-match',
          data: {'kind': kind, 'key': key, 'tmdb_id': tmdbId},
          options: Options(headers: _headers));
      return r.data is Map ? Map<String, dynamic>.from(r.data as Map) : {'ok': false};
    } catch (e) { return {'ok': false, 'error': '$e'}; }
  }

  /// Lance un scan de la bibliothèque (admin). kind: all|movies|series.
  Future<bool> adminScan({String kind = 'all', bool force = false}) async {
    try {
      final r = await _dio.post('$baseUrl/api/admin/scan',
          data: {'kind': kind, 'force': force}, options: Options(headers: _headers));
      return r.data is Map && r.data['ok'] == true;
    } catch (_) { return false; }
  }

  /// Statut du scan en cours (admin).
  Future<Map<String, dynamic>> adminScanStatus() async {
    try {
      final r = await _dio.get('$baseUrl/api/admin/scan-status', options: Options(headers: _headers));
      return r.data is Map ? Map<String, dynamic>.from(r.data as Map) : {};
    } catch (_) { return {}; }
  }

  /// Musique de la fiche, choisie par le serveur (générique connu ou bande
  /// originale officielle ; rien si aucune n'est sûre). URL à jouer, ou null.
  /// Le 1er appel télécharge (quelques secondes).
  Future<String?> themeMusic(String title, {bool isSeries = false, int tmdbId = 0}) async {
    if (title.trim().isEmpty) return null;
    try {
      final r = await _dio.get('$baseUrl/api/soundtrack/theme',
          queryParameters: {'q': title, if (isSeries) 'series': '1', if (tmdbId > 0) 'tmdb': '$tmdbId'},
          options: Options(headers: _headers, receiveTimeout: const Duration(seconds: 60)));
      final p = (r.data is Map) ? '${r.data['preview'] ?? ''}' : '';
      if (p.isEmpty) return null;
      return p.startsWith('http') ? p : _withTk('$baseUrl$p');
    } catch (_) {
      return null;
    }
  }

  /// Casting principal d'une série (bulles d'acteurs).
  Future<List<dynamic>> seriesCast(int tmdbId) async {
    if (tmdbId <= 0) return const [];
    try {
      final r = await _dio.get('$baseUrl/api/series/cast',
          queryParameters: {'tmdb_id': tmdbId}, options: Options(headers: _headers));
      final c = (r.data is Map) ? r.data['cast'] : null;
      return c is List ? c : const [];
    } catch (_) { return const []; }
  }

  /// Séries similaires/recommandées (TMDB, matchées à la bibliothèque).
  Future<List<dynamic>> seriesSimilar(int tmdbId) async {
    if (tmdbId <= 0) return const [];
    try {
      final r = await _dio.get('$baseUrl/api/series/similar',
          queryParameters: {'tmdb_id': tmdbId}, options: Options(headers: _headers));
      final s = (r.data is Map) ? r.data['similar'] : null;
      return s is List ? s : const [];
    } catch (_) { return const []; }
  }

  /// Invités (guest stars) d'un épisode précis.
  Future<List<dynamic>> episodeCast(int tmdbId, int season, int episode) async {
    if (tmdbId <= 0) return const [];
    try {
      final r = await _dio.get('$baseUrl/api/episode/cast',
          queryParameters: {'tmdb_id': tmdbId, 'season': season, 'episode': episode},
          options: Options(headers: _headers));
      final c = (r.data is Map) ? r.data['cast'] : null;
      return c is List ? c : const [];
    } catch (_) { return const []; }
  }

  /// Carte mondiale : pays d'origine des films vus.
  /// LÈVE en cas d'échec (réseau, 5xx, réponse inattendue) : l'écran affiche alors une
  /// erreur avec « Réessayer » (CvError) au lieu d'une carte faussement vide.
  Future<Map<String, dynamic>> countries() async {
    final r = await _dio.get('$baseUrl/api/me/countries', options: Options(headers: _headers));
    final d = r.data is String ? _tryJson(r.data as String) : r.data;
    if (d is! Map) throw FormatException(tr('Réponse inattendue de /api/me/countries'));
    return Map<String, dynamic>.from(d);
  }

  // ── YouTube / Acteurs / Communauté / Système ──────────────────────────────
  /// Vidéos YouTube téléchargées sur le serveur. LÈVE en cas d'échec (l'écran affiche
  /// CvError + « Réessayer », jamais un faux « aucune vidéo »).
  Future<List<dynamic>> youtubeDownloads() async {
    final r = await _dio.get('$baseUrl/api/youtube-downloads', options: Options(headers: _headers));
    final d = r.data is String ? _tryJson(r.data as String) : r.data;
    if (d is List) return d;
    if (d is Map && d['videos'] is List) return d['videos'] as List;
    throw FormatException(tr('Réponse inattendue de /api/youtube-downloads'));
  }

  String youtubeThumbUrl(String filePath) =>
      _withTk('$baseUrl/api/youtube-downloads/thumb?path=${_enc(filePath)}');

  // ── Bibliothèque privée « Autre » + droits par compte (admin) ───────────────────────────────────────────────
  /// Bibliothèque privée : {items, probing, roots}. Chaque vidéo porte titre lisible, durée, définition, position
  /// de reprise, « vu »… pour CE compte. LÈVE en cas d'échec (403 : ce compte n'y a pas droit).
  Future<Map<String, dynamic>> otherList() async {
    final r = await _dio.get('$baseUrl/api/other/list', options: Options(headers: _headers));
    final d = r.data is String ? _tryJson(r.data as String) : r.data;
    if (d is Map && d['items'] is List) return Map<String, dynamic>.from(d);
    throw FormatException(tr('Réponse inattendue de /api/other/list'));
  }

  /// Marque des vidéos privées vues / non vues (aucun titre n'entre dans l'historique partagé).
  Future<bool> otherSetWatched(List<String> paths, bool watched) async {
    try {
      final r = await _dio.post('$baseUrl/api/other/watched',
          data: {'paths': paths, 'watched': watched}, options: Options(headers: _headers));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// « Retirer de Reprendre » : remet la position à 0 (le « vu » reste).
  Future<bool> otherClearResume(String path) async {
    try {
      final r = await _dio.post('$baseUrl/api/other/resume-clear', data: {'path': path}, options: Options(headers: _headers));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Aperçu d'une vidéo privée : image prise au milieu de la vidéo.
  String otherThumbUrl(String filePath) => _withTk('$baseUrl/api/other/thumb?path=${_enc(filePath)}');

  /// Bibliothèques actives et accessibles sur ce serveur. Une liste vide est valide.
  Future<Map<String, String>?> playerLibraries() async {
    try {
      final r = await _dio.get('$baseUrl/api/libraries', options: Options(headers: _headers));
      final data = r.data is String ? _tryJson(r.data as String) : r.data;
      if (r.statusCode != 200 || data is! Map || data['libraries'] is! List) return null;
      final libraries = <String, String>{};
      const known = {'movies', 'series', 'music', 'clips', 'youtube', 'other'};
      for (final row in data['libraries'] as List) {
        if (row is! Map || !known.contains(row['id']) || row['label'] is! String) return null;
        final label = (row['label'] as String).trim();
        if (label.isEmpty) return null;
        libraries[row['id'] as String] = label;
      }
      return libraries;
    } catch (_) {
      return null;
    }
  }

  /// ADMIN : matrice comptes × bibliothèques ({libraries, users}) ; null si indisponible.
  Future<Map<String, dynamic>?> libraryAccess() async {
    try {
      final r = await _dio.get('$baseUrl/api/admin/library-access', options: Options(headers: _headers));
      final d = r.data is String ? _tryJson(r.data as String) : r.data;
      if (d is Map) return Map<String, dynamic>.from(d);
    } catch (_) {}
    return null;
  }

  /// ADMIN : accorde / retire une bibliothèque à un compte.
  Future<bool> setLibraryAccess(int userId, String library, bool allowed) async {
    try {
      final r = await _dio.post('$baseUrl/api/admin/library-access',
          data: {'user_id': userId, 'library': library, 'allowed': allowed}, options: Options(headers: _headers));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // ── Téléchargements YouTube v2 (contrat Y1, design/CONTRATS_V3.md) ────────────
  // File partagée clips + vidéos, plusieurs téléchargements EN MÊME TEMPS côté serveur,
  // les suivants « en file ». Aucune de ces méthodes ne lève : YtResult porte le code HTTP,
  // le message du serveur (`error`) et le corps ; `unsupported` = route absente (serveur pas
  // encore relancé) → l'écran masque la fonction au lieu d'afficher une erreur.

  Future<YtResult> _ytCall(String method, String path, {Map<String, dynamic>? query, Object? data}) async {
    try {
      final r = await _dio.request<dynamic>('$baseUrl$path',
          queryParameters: query,
          data: data,
          options: Options(method: method, headers: _headers, validateStatus: (s) => true));
      final c = r.statusCode ?? 0;
      final d = r.data is String ? _tryJson(r.data as String) : r.data;
      final m = d is Map ? Map<String, dynamic>.from(d) : <String, dynamic>{};
      final ok = c >= 200 && c < 300 && d is Map && m['ok'] != false;
      // Message : `error`, sinon le 1er de `errors` (chaîne : toutes les vidéos refusées).
      var err = '${m['error'] ?? ''}'.trim();
      final errs = m['errors'];
      if (err.isEmpty && errs is List && errs.isNotEmpty) err = '${errs.first}'.trim();
      return YtResult(ok: ok, status: c, error: ok ? '' : err, data: m, json: d is Map);
    } catch (_) {
      return const YtResult();
    }
  }

  /// Recherche YouTube (sans téléchargement) : `data['results']` = [{id, url, title,
  /// channel, duration, views, thumb, live}] ; un lien collé = 1 résultat.
  Future<YtResult> youtubeSearch(String q) => _ytCall('GET', '/api/youtube/search', query: {'q': q});

  /// Met UNE vidéo dans la file (lien `url`, sinon recherche `query` → 1er résultat) ;
  /// `title` / `channel` facultatifs (affichés dans la file avant la fin). `data['job']`.
  /// Deux appels pour la même vidéo = la même tâche (le serveur dédoublonne).
  Future<YtResult> youtubeDownload({String url = '', String query = '', String title = '', String channel = ''}) =>
      _ytCall('POST', '/api/youtube/download', data: {
        if (url.isNotEmpty) 'url': url,
        if (query.isNotEmpty) 'query': query,
        if (title.isNotEmpty) 'title': title,
        if (channel.isNotEmpty) 'channel': channel,
      });

  /// Les [count] (1 à 10) DERNIÈRES vidéos d'une chaîne (lien, « @pseudo » ou simple nom),
  /// hors Shorts et directs, en qualité max : `data` = {channel:{name, url}, jobs:[…]} ;
  /// 404 + `error` = chaîne introuvable.
  Future<YtResult> youtubeChannelLatest(String channel, int count) =>
      _ytCall('POST', '/api/youtube/channel-latest', data: {'channel': channel, 'count': count});

  /// File de téléchargement : `data` = {jobs:[{id, kind, status, pct, phase, title, channel,
  /// quality, error, position, url, created, started, finished}], parallel, ytdlp}.
  Future<YtResult> youtubeJobs() => _ytCall('GET', '/api/youtube/jobs');

  /// Retire une tâche EN FILE ou arrête une tâche en cours (son auteur ou l'admin).
  Future<YtResult> youtubeCancelJob(int id) => _ytCall('POST', '/api/youtube/jobs/$id/cancel');

  Future<Map<String, dynamic>> actor(String name) async {
    final r = await _dio.get('$baseUrl/api/actor',
        queryParameters: {'name': name}, options: Options(headers: _headers));
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// Bio / photo / dates TMDB de l'acteur (page acteur).
  Future<Map<String, dynamic>> actorDetail(String name, {int? id}) async {
    try {
      final qp = <String, dynamic>{'name': name};
      if (id != null && id > 0) qp['id'] = id;
      final r = await _dio.get('$baseUrl/api/actor-detail',
          queryParameters: qp, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {
      return {};
    }
  }

  /// CANAL TV : liste des canaux dispo (genres, décennies, mélange).
  Future<List<dynamic>> channels() async {
    try {
      final r = await _dio.get('$baseUrl/api/channels', options: Options(headers: _headers));
      final d = r.data is Map ? r.data as Map : {};
      return (d['channels'] as List?) ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// CANAL TV « live » : programme EN COURS (calculé sur l'horloge) + la suite.
  /// Renvoie `queue` (films ordonnés) et `offset` (secondes dans le 1er film).
  Future<Map<String, dynamic>> channelNow(String kind, String value, {String genres = ''}) async {
    try {
      final qp = <String, dynamic>{'kind': kind, 'value': value};
      if (genres.isNotEmpty) qp['genres'] = genres;
      final r = await _dio.get('$baseUrl/api/channel/now',
          queryParameters: qp, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {
      return {'queue': const [], 'offset': 0};
    }
  }

  /// GUIDE TV RÉTRO (EPG) : grille horaire de ~7 chaînes thématiques, calée sur l'horloge.
  Future<Map<String, dynamic>> tvGuide({int back = 1800, int fwd = 10800}) async {
    try {
      final r = await _dio.get('$baseUrl/api/tv-guide',
          queryParameters: {'back': back, 'fwd': fwd},
          options: Options(headers: _headers, validateStatus: (s) => true));
      if (r.statusCode == 200 && r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return {};
  }

  /// CANAL TV : file d'attente d'un canal (films jouables, ordre mélangé).
  Future<List<dynamic>> channelQueue(String kind, String value, {String genres = '', int limit = 40}) async {
    try {
      final qp = <String, dynamic>{'kind': kind, 'value': value, 'limit': limit};
      if (genres.isNotEmpty) qp['genres'] = genres;
      final r = await _dio.get('$baseUrl/api/channel/queue',
          queryParameters: qp, options: Options(headers: _headers));
      final d = r.data is Map ? r.data as Map : {};
      return (d['queue'] as List?) ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// « Recommencer depuis le début » : remet la progression à 0 (garde l'historique).
  Future<void> resetProgress(String filePath) async {
    try {
      await _dio.post('$baseUrl/api/movies/progress/reset',
          data: {'path': filePath}, options: Options(headers: _headers));
    } catch (_) {}
  }

  /// « Incontournables » : films TMDB>7.5 + >10k votes, en biblio, pas encore vus.
  Future<List<dynamic>> essentials() async {
    try {
      final r = await _dio.get('$baseUrl/api/essentials', options: Options(headers: _headers));
      final d = r.data is Map ? r.data as Map : {};
      return (d['movies'] as List?) ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// TV EN DIRECT : liste des chaînes (live FR + info).
  Future<List<dynamic>> liveTvChannels() async {
    try {
      final r = await _dio.get('$baseUrl/api/livetv/channels', options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return const [];
  }

  /// URL de flux d'une chaîne live (le lecteur lit le HLS).
  String liveTvStreamUrl(String id) => _withTk('$baseUrl/api/livetv/stream/$id');

  /// Compte courant pour « Mes chaînes » (le serveur refuse un favori posé sur un autre profil).
  Future<String?> _liveAccount() async {
    if (_preferenceUid == null) await me();
    return _preferenceUid;
  }

  /// « Mes chaînes » : chaînes en favori du COMPTE (les mêmes que sur le site). null = réseau KO.
  Future<List<String>?> liveFavorites() async {
    final uid = await _liveAccount();
    if (uid == null) return null;
    try {
      final r = await _dio.get('$baseUrl/api/me/live-favorites',
          queryParameters: {'account': uid}, options: Options(headers: _headers));
      final list = r.data is Map ? r.data['channels'] : null;
      if (list is List) return [for (final c in list) '$c'];
    } catch (_) {}
    return null;
  }

  /// Ajoute / retire une chaîne de « Mes chaînes ». true = enregistré sur le serveur.
  Future<bool> setLiveFavorite(String channelId, bool favorite) async {
    final uid = await _liveAccount();
    if (uid == null) return false;
    try {
      final r = await _dio.post('$baseUrl/api/me/live-favorites',
          data: {'account': uid, 'channel': channelId, 'favorite': favorite},
          options: Options(headers: _headers, validateStatus: (s) => true));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Guide des émissions (grille) : {id de chaîne: [{title, description, start, end}]}.
  Future<Map<String, List<Map<String, dynamic>>>> liveTvGuide(List<String> ids,
      {required int start, int hours = 4}) async {
    final out = <String, List<Map<String, dynamic>>>{};
    for (var i = 0; i < ids.length; i += 100) {
      try {
        final r = await _dio.get('$baseUrl/api/livetv/guide',
            queryParameters: {'start': start, 'hours': hours, 'ids': ids.skip(i).take(100).join(',')},
            options: Options(headers: _headers, receiveTimeout: const Duration(seconds: 20)));
        final p = r.data is Map ? r.data['programs'] : null;
        if (p is Map) {
          p.forEach((k, v) {
            if (v is List) out['$k'] = [for (final e in v) if (e is Map) Map<String, dynamic>.from(e)];
          });
        }
      } catch (_) {}
    }
    return out;
  }

  // ── ENREGISTREMENTS de la TV (décodeur) ──────────────────────────────────────
  /// Le lecteur est encore ouvert (même en pause) : le serveur garde la capture du direct.
  Future<void> liveTvHold(String channelId) async {
    try {
      await _dio.get('$baseUrl/api/livetv/ts/${Uri.encodeComponent(channelId)}/hold',
          options: Options(headers: _headers, validateStatus: (s) => true,
              receiveTimeout: const Duration(seconds: 8)));
    } catch (_) {}
  }

  Map<String, dynamic> _recReply(Response r) {
    final d = r.data is Map ? Map<String, dynamic>.from(r.data as Map) : <String, dynamic>{};
    final code = r.statusCode ?? 0;
    if (code < 200 || code >= 300) {
      d['ok'] = false;
      d['error'] ??= code == 401
          ? tr('Connexion requise')
          : tr('Le serveur a refusé la demande ({code})', {'code': code});
    }
    return d;
  }

  /// {recordings, rules, available, limits} ; null = serveur injoignable / ancien serveur.
  Future<Map<String, dynamic>?> liveRecordings() async {
    try {
      final r = await _dio.get('$baseUrl/api/livetv/recordings',
          options: Options(headers: _headers, validateStatus: (s) => true));
      if (r.statusCode == 200 && r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return null;
  }

  /// Enregistre une émission ({start, end, title…}) ou, avec [series], toujours cette émission.
  Future<Map<String, dynamic>> liveRecord(String channelId, Map program, {bool series = false}) async {
    try {
      final r = await _dio.post('$baseUrl/api/livetv/recordings',
          data: {
            'channel': channelId,
            'title': '${program['title'] ?? ''}',
            if (series) 'series': true
            else ...{
              'start': program['start'], 'end': program['end'],
              if (program['description'] != null) 'description': program['description'],
              if (program['image'] != null) 'image': program['image'],
            },
          },
          options: Options(headers: _headers, validateStatus: (s) => true));
      return _recReply(r);
    } catch (_) {
      return {'ok': false, 'error': tr('Serveur injoignable')};
    }
  }

  /// Programmé : annulé · en cours : arrêté (on garde) · terminé : supprimé.
  Future<Map<String, dynamic>> liveRecordingDelete(String id) async {
    try {
      final r = await _dio.delete('$baseUrl/api/livetv/recordings/${Uri.encodeComponent(id)}',
          options: Options(headers: _headers, validateStatus: (s) => true));
      return _recReply(r);
    } catch (_) {
      return {'ok': false, 'error': tr('Serveur injoignable')};
    }
  }

  Future<Map<String, dynamic>> liveRuleDelete(String id) async {
    try {
      final r = await _dio.delete('$baseUrl/api/livetv/recordings/rules/${Uri.encodeComponent(id)}',
          options: Options(headers: _headers, validateStatus: (s) => true));
      return _recReply(r);
    } catch (_) {
      return {'ok': false, 'error': tr('Serveur injoignable')};
    }
  }

  Future<void> liveRecordingProgress(String id, int seconds) async {
    try {
      await _dio.post('$baseUrl/api/livetv/recordings/${Uri.encodeComponent(id)}/progress',
          data: {'position': seconds},
          options: Options(headers: _headers, validateStatus: (s) => true));
    } catch (_) {}
  }

  /// URL lisible d'un enregistrement (champ `play`, relatif) avec le jeton.
  String liveRecordingUrl(String play) =>
      play.startsWith('http') ? play : _withTk('$baseUrl$play');

  /// Réalisateur : films en biblio + bio/photo + 3 réalisateurs au style similaire.
  Future<Map<String, dynamic>> director(String name) async {
    try {
      final r = await _dio.get('$baseUrl/api/director',
          queryParameters: {'name': name}, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {
      return {};
    }
  }

  /// Santé de la bibliothèque (admin) : doublons, basse qualité, non reconnus, etc.
  Future<Map<String, dynamic>> libraryHealth() async {
    try {
      final r = await _dio.get('$baseUrl/api/admin/library-health',
          options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {
      return {};
    }
  }

  /// La Salle des machines (admin) : GPU, CPU/RAM, appareils du foyer, transcodages, partages.
  Future<Map<String, dynamic>> machineRoom() async {
    try {
      final r = await _dio.get('$baseUrl/api/admin/machine-room',
          options: Options(headers: _headers, validateStatus: (s) => true));
      if (r.statusCode == 200 && r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return {};
  }

  /// Journaux serveur (admin) : depuis le curseur `since`.
  Future<Map<String, dynamic>> adminLogs({int since = 0, int limit = 500, String level = "", String tag = ""}) async {
    try {
      final r = await _dio.get('$baseUrl/api/admin/logs',
          queryParameters: {'since': since, 'limit': limit, if (level.isNotEmpty) 'level': level, if (tag.isNotEmpty) 'tag': tag},
          options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {'items': [], 'last_seq': since}; }
  }

  /// Progression de l'analyse audio des génériques (intro/fin/post-générique).
  Future<Map<String, dynamic>> segmentsStatus() async {
    try {
      final r = await _dio.get('$baseUrl/api/admin/segments-status',
          options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {
      return {};
    }
  }

  /// Créateur de série : séries en biblio + bio/photo + 3 créateurs au style similaire.
  Future<Map<String, dynamic>> seriesCreator(String name) async {
    try {
      final r = await _dio.get('$baseUrl/api/series-creator',
          queryParameters: {'name': name}, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {
      return {};
    }
  }

  // ── Musique (façon Spotify, bibliothèque D:\Musique) ────────────────────────
  Future<Map<String, dynamic>> musicStatus() async {
    try {
      final r = await _dio.get('$baseUrl/api/music/status', options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {}; }
  }
  Future<List<dynamic>> musicArtists() async {
    try {
      final r = await _dio.get('$baseUrl/api/music/artists', options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return [];
  }
  Future<List<dynamic>> musicAlbums({String artist = ''}) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/albums',
          queryParameters: artist.isNotEmpty ? {'artist': artist} : null,
          options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return [];
  }
  /// Composants de présentation embarqués : mêmes données, authentification native.
  Future<dynamic> webMediaRequest(String method, String path, dynamic body) async {
    if (!WebMediaProtocol.allows(method, path, body)) throw FormatException(tr('Action de présentation non autorisée'));
    final r = await _dio.request('$baseUrl$path', data: body,
        options: Options(method: method, headers: _headers, receiveTimeout: const Duration(seconds: 20)));
    return r.data;
  }

  Future<Map<String, dynamic>> videoSocialRequest(String method, String endpoint, {Object? data}) async {
    final response = await _dio.request<dynamic>('$baseUrl/api/video-$endpoint', data: data,
        options: Options(method: method, headers: _headers, receiveTimeout: const Duration(seconds: 7),
            validateStatus: (status) => status != null));
    final raw = response.data is String ? _tryJson(response.data as String) : response.data;
    final body = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    if ((response.statusCode ?? 500) >= 400) {
      throw VideoSocialException(response.statusCode ?? 500,
          body['error']?.toString() ?? tr('Le service CinéVault ne répond pas.'));
    }
    return body;
  }
  Future<List<dynamic>> musicAlbum(String key) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/album',
          queryParameters: {'key': key}, options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return [];
  }
  Future<Map<String, dynamic>> musicSearch(String q) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/search',
          queryParameters: {'q': q}, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {'tracks': [], 'artists': [], 'albums': []}; }
  }
  Future<String> musicLyrics(String id) async {
    try { final data = await musicLyricsData(id); return '${data['lrc'] ?? ''}'; }
    catch (_) { return ''; }
  }
  /// Données complètes : mots, voix secondaires, texte simple et préparation locale.
  Future<Map<String, dynamic>> musicLyricsData(String id) async {
    final r = await _dio.get('$baseUrl/api/music/lyrics/$id', options: Options(headers: _headers));
    return Map<String, dynamic>.from(r.data as Map);
  }
  Future<void> musicRescan() async {
    try { await _dio.post('$baseUrl/api/music/rescan', options: Options(headers: _headers)); } catch (_) {}
  }
  // Accueil façon Spotify : sections perso (récents, mixes, top artistes, ajouts, découvertes)
  Future<Map<String, dynamic>> musicHome() async {
    try {
      final r = await _dio.get('$baseUrl/api/music/home', options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {}; }
  }
  // PALMARÈS (charts Deezer) : liste des classements (Monde/pays/genres) pour l'accueil
  Future<List<dynamic>> musicCharts() async {
    try {
      final r = await _dio.get('$baseUrl/api/music/charts', options: Options(headers: _headers));
      if (r.data is Map && r.data['charts'] is List) return r.data['charts'] as List;
    } catch (_) {}
    return [];
  }
  // Un palmarès = ~50 titres (playlist auto), matchés à la bibliothèque
  Future<Map<String, dynamic>> musicChart(String key) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/chart',
          queryParameters: {'key': key}, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {'entries': []}; }
  }
  // Catalogue : recherche + tri multi-critères + filtres + vues (paginé)
  Future<Map<String, dynamic>> musicCatalog({
    String q = '', String sort = 'title', String order = 'asc', String genre = '',
    bool lrc = false, String letter = '', int limit = 100, int offset = 0}) async {
    try {
      final qp = <String, dynamic>{'sort': sort, 'order': order, 'limit': '$limit', 'offset': '$offset'};
      if (q.isNotEmpty) qp['q'] = q;
      if (genre.isNotEmpty) qp['genre'] = genre;
      if (letter.isNotEmpty) qp['letter'] = letter;
      if (lrc) qp['lrc'] = '1';
      final r = await _dio.get('$baseUrl/api/music/catalog', queryParameters: qp, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {'tracks': [], 'total': 0, 'facets': {}}; }
  }
  // DOUBLONS (admin) : groupes de vrais doublons audio (même titre + même artiste) à comparer
  Future<Map<String, dynamic>> musicDuplicates() async {
    try {
      final r = await _dio.get('$baseUrl/api/music/duplicates', options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {'groups': [], 'group_count': 0, 'extra': 0, 'reclaimable': 0}; }
  }
  // Supprime les fichiers audio sélectionnés (disque + base). Admin. Renvoie {deleted, freed}.
  Future<Map<String, dynamic>> musicDeleteTracks(List<String> ids) async {
    try {
      final r = await _dio.post('$baseUrl/api/music/delete-track',
          data: {'ids': ids}, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (e) { return {'ok': false, 'error': '$e', 'deleted': 0, 'freed': 0}; }
  }
  // Renvoie une file de titres pour un mix (kind: artist | genre | daily | discover)
  Future<List<dynamic>> musicMix(String kind, {String value = ''}) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/mix',
          queryParameters: {'kind': kind, if (value.isNotEmpty) 'value': value},
          options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return [];
  }
  // RADIO : titres similaires pour la continuation (file infinie)
  Future<List<dynamic>> musicRadio(String id, {List<String> exclude = const [], int limit = 12,
      String? artist, String? genre, String? mode}) async {
    try {
      final qp = <String, dynamic>{'limit': '$limit'};
      if (id.isNotEmpty) qp['id'] = id;
      if (artist != null && artist.isNotEmpty) qp['artist'] = artist;
      if (genre != null && genre.isNotEmpty) qp['genre'] = genre;
      if (mode != null && mode.isNotEmpty) qp['mode'] = mode;
      if (exclude.isNotEmpty) qp['exclude'] = exclude.join(',');
      final r = await _dio.get('$baseUrl/api/music/radio', queryParameters: qp, options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return [];
  }
  // ── JAM : écouter à plusieurs (file partagée) ────────────
  // Deux verbes suffisent : l'état est un simple JSON versionné côté serveur.
  Future<Map<String, dynamic>> jamGet(String path, {Map<String, dynamic>? query}) async {
    try {
      final r = await _dio.get('$baseUrl/api/jam/$path',
          queryParameters: query,
          options: Options(headers: _headers, validateStatus: (s) => true));
      if (r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return {};
  }

  Future<Map<String, dynamic>> jamPost(String path, [Map<String, dynamic>? body]) async {
    try {
      final r = await _dio.post('$baseUrl/api/jam/$path', data: body ?? const {},
          options: Options(headers: _headers, validateStatus: (s) => true));
      if (r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return {};
  }

  /// Langue audio par défaut du compte (fr, en, es, de, it, pt, ja, ko, orig) ; null si indisponible.
  Future<String?> playbackAudioLanguage() async {
    try {
      final r = await _dio.get('$baseUrl/api/me/preferences', options: Options(headers: _headers));
      if (r.data is Map && r.data['playback_audio_language'] != null) return '${r.data['playback_audio_language']}';
    } catch (_) {}
    return null;
  }

  Future<bool> setPlaybackAudioLanguage(String value) async {
    try {
      final r = await _dio.patch('$baseUrl/api/me/preferences',
          data: {'playback_audio_language': value}, options: Options(headers: _headers));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // Enregistre une écoute (alimente l'historique / les mixes perso)
  Future<void> musicPlayed(String id, {String? sessionId}) async {
    try { await _dio.post('$baseUrl/api/music/played', data: {'id': id, 'session_id': sessionId}, options: Options(headers: _headers)); } catch (_) {}
  }
  // Apprentissage : ajuste le score d'un titre (complete / skip / like / unlike / dislike)
  Future<void> musicFeedback(String id, String action, {String? sessionId, Map<String, dynamic>? extra}) async {
    try { await _dio.post('$baseUrl/api/music/feedback', data: {'id': id, 'action': action, 'session_id': sessionId, ...?extra}, options: Options(headers: _headers)); } catch (_) {}
  }
  // « Ne plus recommander ce titre » : bloque / rétablit / liste (exclu de la radio, des mix et de l'accueil).
  Future<bool> musicBlockTrack(String id) async {
    try {
      final r = await _dio.post('$baseUrl/api/music/block-track', data: {'id': id}, options: Options(headers: _headers));
      return r.data is Map && r.data['ok'] == true;
    } catch (_) { return false; }
  }
  Future<void> musicUnblockTrack(String id) async {
    try { await _dio.post('$baseUrl/api/music/unblock-track', data: {'id': id}, options: Options(headers: _headers)); } catch (_) {}
  }
  Future<List<Map<String, dynamic>>> musicBlockedTracks() async {
    try {
      final r = await _dio.get('$baseUrl/api/music/blocked-tracks', options: Options(headers: _headers));
      if (r.data is List) return (r.data as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {}
    return [];
  }
  // « Ne plus recommander cet artiste » : bloque / débloque / liste (retire de la radio/reco).
  Future<void> musicBlockArtist(String name) async {
    try { await _dio.post('$baseUrl/api/music/block-artist', data: {'name': name}, options: Options(headers: _headers)); } catch (_) {}
  }
  Future<void> musicUnblockArtist(String name) async {
    try { await _dio.post('$baseUrl/api/music/unblock-artist', data: {'name': name}, options: Options(headers: _headers)); } catch (_) {}
  }
  Future<List<String>> musicBlockedArtists() async {
    try {
      final r = await _dio.get('$baseUrl/api/music/blocked-artists', options: Options(headers: _headers));
      if (r.data is List) return (r.data as List).map((e) => '$e').toList();
    } catch (_) {}
    return [];
  }
  // URL MÉDIA musique : jeton `tk` (C1) — le lecteur audio n'envoie pas X-Auth-Token.
  String musicStreamUrl(String id) => _withTk('$baseUrl/api/music/stream/$id');
  // Téléchargement hors-ligne avec QUALITÉ (high = original ; normal/low = ré-encodé AAC serveur).
  String musicDownloadUrl(String id, String quality) =>
      _withTk('$baseUrl/api/music/download/$id?q=$quality');
  String musicCoverUrl(String id) => id.isEmpty ? '' : _withTk('$baseUrl/api/music/cover/$id');
  // Photo d'artiste (Deezer/AudioDB/…), cachée côté serveur ET sur l'appareil (offline)
  String musicArtistImgUrl(String name) =>
      name.isEmpty ? '' : '$baseUrl/api/music/artist-image?name=${Uri.encodeQueryComponent(name)}';
  Future<Map<String, dynamic>> musicArtistProfile(String name) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/artist-profile',
          queryParameters: {'name': name}, options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {}; }
  }
  // Titres populaires d'un artiste (vraie popularité) — pour la page « en lecture ».
  Future<List<dynamic>> musicArtistTop(String name) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/artist-top',
          queryParameters: {'name': name}, options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return [];
  }
  // Artistes similaires (Deezer related) → [{name, image}].
  Future<List<dynamic>> musicArtistSimilar(String name) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/artist-similar',
          queryParameters: {'name': name}, options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return [];
  }

  // Clips vidéo
  Future<List<dynamic>> mvArtists() async {
    try { final r = await _dio.get('$baseUrl/api/music/video-artists', options: Options(headers: _headers)); if (r.data is List) return r.data as List; } catch (_) {}
    return [];
  }
  Future<List<dynamic>> mvVideos({String artist = ''}) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/videos',
          queryParameters: artist.isNotEmpty ? {'artist': artist} : null, options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return [];
  }
  Future<List<dynamic>> mvSearch(String q) async {
    try { final r = await _dio.get('$baseUrl/api/music/video-search', queryParameters: {'q': q}, options: Options(headers: _headers)); if (r.data is List) return r.data as List; } catch (_) {}
    return [];
  }
  // Y a-t-il un CLIP vidéo pour ce titre en lecture ? → id du clip, ou null (bouton masqué).
  Future<String?> mvForTrack(String title, String artist) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/video-for-track',
          queryParameters: {'title': title, 'artist': artist}, options: Options(headers: _headers));
      final d = r.data;
      if (d is Map && d['id'] != null) return '${d['id']}';
    } catch (_) {}
    return null;
  }
  /// ADMIN : recherche YouTube pour « Ajouter un clip ». Chaque résultat porte `have`
  /// ({id, title, artist} | null, contrat C-S1) = ce clip est DÉJÀ dans les clips.
  Future<List<dynamic>> mvYtSearch(String q) async {
    try { final r = await _dio.get('$baseUrl/api/music/yt-search', queryParameters: {'q': q}, options: Options(headers: _headers)); if (r.data is List) return r.data as List; } catch (_) {}
    return [];
  }

  /// ADMIN : télécharge un clip YouTube. Renvoie la réponse du serveur (contrat C-S1) :
  /// `{exists: true, video: {id, title, artist}, match}` = déjà dans les clips (rien en
  /// file, `ok` faux) ; `{ok, already_queued: true, job}` = déjà en file ; `{ok, job}`
  /// sinon. Échec : `{ok: false, error}` (`error` vide si le serveur est injoignable).
  /// Ne lève jamais.
  Future<Map<String, dynamic>> mvYtDownload(Map<String, dynamic> body) async {
    final r = await _ytCall('POST', '/api/music/yt-download', data: body);
    return <String, dynamic>{...r.data, 'ok': r.ok, if (!r.ok) 'error': r.error};
  }

  /// Définitions RÉELLEMENT disponibles pour une vidéo YouTube (la plus haute d'abord) :
  /// {best: 2160, qualities: [{height, label, fps, vcodec, size}]}. Sert à ne proposer
  /// dans l'app que des qualités qui existent vraiment — 4K comprise quand elle existe.
  Future<Map<String, dynamic>> mvYtQualities(String url) async {
    try {
      final r = await _dio.get('$baseUrl/api/music/yt-qualities',
          queryParameters: {'url': url}, options: Options(headers: _headers));
      if (r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return const {'best': 0, 'qualities': []};
  }
  Future<Map<String, dynamic>> mvDlStatus() async {
    try { final r = await _dio.get('$baseUrl/api/music/dl-status', options: Options(headers: _headers)); return Map<String, dynamic>.from(r.data as Map); } catch (_) { return {}; }
  }
  String mvStreamUrl(String id) => _withTk('$baseUrl/api/music/video/stream/$id');
  String mvThumbUrl(String id) => id.isEmpty ? '' : _withTk('$baseUrl/api/music/video/thumb/$id');

  // ── Clips à télécharger (contrat C-S1, clipsuggest.py) ───────────────────────
  // Le serveur cherche, pour les titres de la musique dont le clip manque, le clip
  // OFFICIEL sur YouTube. Aucune de ces méthodes ne lève (YtResult) ; `unsupported` =
  // route absente (serveur pas encore relancé) → l'écran masque la fonction.

  /// Suggestions classées pour ce compte : `data` = {items: [{key, artist, title, reason,
  /// source: track|artist, no_clip_artist, yt: {id, title, channel, duration, views, url,
  /// thumb}, job: {id, status, pct, phase, position} | null}], total, building, pending}.
  /// [artist] = celles d'UN artiste (le serveur cherche alors ses clips en priorité).
  Future<YtResult> clipSuggestions({int limit = 30, int offset = 0, String artist = ''}) =>
      _ytCall('GET', '/api/music/clip-suggestions', query: <String, dynamic>{
        'limit': limit,
        'offset': offset,
        if (artist.isNotEmpty) 'artist': artist,
      });

  /// Télécharge le clip d'une suggestion : `data` = {exists: true, video: {id, title,
  /// artist}} (déjà dans les clips, rien en file) OU {exists: false, request_id, job}
  /// (`already_queued: true` = ce clip est déjà en file). 429 + `error` = trop de clips en
  /// file pour ce compte ; 409 = clip officiel pas encore trouvé.
  Future<YtResult> clipSuggestDownload(String key) =>
      _ytCall('POST', '/api/music/clip-suggestions/download', data: <String, dynamic>{'key': key});

  /// « Pas intéressé » (pour ce compte) ; [undo] = annuler juste après (toast « Annuler »).
  Future<YtResult> clipSuggestHide(String key, {bool undo = false}) =>
      _ytCall('POST', '/api/music/clip-suggestions/hide',
          data: <String, dynamic>{'key': key, if (undo) 'undo': true});

  /// Ce clip est-il DÉJÀ dans les clips ? [q] = « Artiste - Titre », ou [artist] +
  /// [title], ou [url] d'une vidéo YouTube (combinables) → `data` = {exists, video: {id,
  /// title, artist} | null, match: yt|title}.
  Future<YtResult> clipExists({String q = '', String artist = '', String title = '', String url = ''}) =>
      _ytCall('GET', '/api/music/clip-exists', query: <String, dynamic>{
        if (q.isNotEmpty) 'q': q,
        if (artist.isNotEmpty) 'artist': artist,
        if (title.isNotEmpty) 'title': title,
        if (url.isNotEmpty) 'url': url,
      });

  /// Vignette YouTube d'une suggestion, servie et mise en cache par le serveur (+ jeton,
  /// comme les autres images du serveur) : champ `thumb` (`/api/music/yt-thumb/<id>`)
  /// ou simple identifiant YouTube.
  String clipSuggestThumbUrl(String thumbOrId) {
    final t = thumbOrId.trim();
    if (t.isEmpty || t == 'null') return '';
    if (t.startsWith('http')) return ensureTk(t, token: token);
    if (t.startsWith('/')) return _withTk('$baseUrl$t');
    return _withTk('$baseUrl/api/music/yt-thumb/${Uri.encodeComponent(t)}');
  }

  // Playlists
  Future<List<dynamic>> plList(String kind) async {
    try { final r = await _dio.get('$baseUrl/api/music/playlists', queryParameters: kind.isNotEmpty ? {'kind': kind} : null, options: Options(headers: _headers)); if (r.data is List) return r.data as List; } catch (_) {}
    return [];
  }
  // « Titres likés » = titres mis au ♥ (table dédiée, séparée du score).
  Future<List<dynamic>> musicLiked() async {
    try { final r = await _dio.get('$baseUrl/api/music/liked', options: Options(headers: _headers)); if (r.data is List) return r.data as List; } catch (_) {}
    return [];
  }
  // Ensemble des ids likés → pour connaître l'état du cœur de chaque titre (rempli/vide).
  Future<Set<String>> musicLikedIds() async {
    try { final r = await _dio.get('$baseUrl/api/music/liked-ids', options: Options(headers: _headers));
      if (r.data is List) return (r.data as List).map((e) => '$e').toSet(); } catch (_) {}
    return <String>{};
  }
  Future<int?> plCreate(String name, String kind) async {
    try { final r = await _dio.post('$baseUrl/api/music/playlists', data: {'name': name, 'kind': kind}, options: Options(headers: _headers)); return (r.data as Map)['id'] as int?; } catch (_) { return null; }
  }
  Future<void> plDelete(int id) async { try { await _dio.delete('$baseUrl/api/music/playlists/$id', options: Options(headers: _headers)); } catch (_) {} }
  Future<Map<String, dynamic>> plGet(int id) async {
    try { final r = await _dio.get('$baseUrl/api/music/playlist/$id', options: Options(headers: _headers)); return Map<String, dynamic>.from(r.data as Map); } catch (_) { return {}; }
  }
  /// Ajoute un titre / clip à une playlist. true seulement si le serveur a ACCEPTÉ
  /// (2xx + ok) — l'appelant n'annonce plus « Ajouté » sur un échec.
  Future<bool> plAdd(int id, String itemId) async {
    try {
      final r = await _dio.post('$baseUrl/api/music/playlist/$id/items',
          data: {'item_id': itemId}, options: Options(headers: _headers, validateStatus: (s) => true));
      final c = r.statusCode ?? 0;
      return c >= 200 && c < 300 && !(r.data is Map && (r.data as Map)['ok'] == false);
    } catch (_) {
      return false;
    }
  }
  Future<void> plRemove(int id, String itemId) async { try { await _dio.delete('$baseUrl/api/music/playlist/$id/items/$itemId', options: Options(headers: _headers)); } catch (_) {} }
  Future<void> plRename(int id, String name) async { try { await _dio.post('$baseUrl/api/music/playlists/$id/rename', data: {'name': name}, options: Options(headers: _headers)); } catch (_) {} }
  // Image de playlist : pochette d'un TITRE (coverId) ou upload d'un fichier image PERSO.
  Future<void> plSetCoverTrack(int id, String coverId) async { try { await _dio.post('$baseUrl/api/music/playlists/$id/cover', data: {'cover_id': coverId}, options: Options(headers: _headers)); } catch (_) {} }
  Future<bool> plUploadCover(int id, String filePath) async {
    try {
      final form = FormData.fromMap({'file': await MultipartFile.fromFile(filePath, filename: 'cover.jpg')});
      final r = await _dio.post('$baseUrl/api/music/playlists/$id/cover',
          data: form, options: Options(headers: _headers, validateStatus: (s) => true));
      return (r.data is Map) && (r.data as Map)['ok'] == true;
    } catch (_) { return false; }
  }
  // Import d'une playlist externe (lien Spotify/Deezer) → {ok,id,name,matched,total,missing}.
  Future<Map<String, dynamic>> plImport(String url, {String name = ''}) async {
    try {
      final r = await _dio.post('$baseUrl/api/music/import-playlist',
          data: {'url': url, 'name': name},
          options: Options(headers: _headers, validateStatus: (s) => true,
              sendTimeout: const Duration(seconds: 40), receiveTimeout: const Duration(seconds: 40)));
      if (r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return {'error': tr('Import impossible')};
  }

  Future<Map<String,dynamic>> plImportPreview({String url='',String content='',String filename='playlist.txt',String name=''}) =>
      _playlistImportRequest({'preview':true,'name':name,if(content.isNotEmpty)'content':content,if(content.isNotEmpty)'filename':filename,if(content.isEmpty)'url':url});

  Future<Map<String,dynamic>> plImportConfirm(String name,List<String> ids) =>
      _playlistImportRequest({'name':name,'track_ids':ids});

  Future<Map<String,dynamic>> _playlistImportRequest(Map<String,dynamic> body) async {
    try {
      final response=await _dio.post('$baseUrl/api/music/import-playlist',data:body,
          options:Options(headers:_headers,validateStatus:(_)=>true,sendTimeout:const Duration(seconds:45),receiveTimeout:const Duration(seconds:45)));
      if(response.data is Map)return Map<String,dynamic>.from(response.data);
    } catch (_) {}
    return {'error':tr('Import indisponible. Vérifie la connexion au serveur puis réessaie.')};
  }

  // Demandes de clip
  Future<Map<String, dynamic>> mvReqList() async {
    try { final r = await _dio.get('$baseUrl/api/music/requests', options: Options(headers: _headers)); return Map<String, dynamic>.from(r.data as Map); } catch (_) { return {'is_admin': false, 'requests': []}; }
  }
  /// Demande de clip. Renvoie la réponse du serveur (contrat C-S1) : `{ok, exists: true,
  /// video: {id, title, artist}}` quand le clip est DÉJÀ dans les clips (aucune demande
  /// créée) ; sinon `{ok, id, auto, job, exists: false}` (`already_queued: true` = ce clip
  /// est déjà en file). Échec : `{ok: false, error}` (`error` vide si le serveur est
  /// injoignable). Ne lève jamais.
  Future<Map<String, dynamic>> mvReqCreate(String query) async {
    final r = await _ytCall('POST', '/api/music/requests', data: <String, dynamic>{'query': query});
    return <String, dynamic>{...r.data, 'ok': r.ok, if (!r.ok) 'error': r.error};
  }
  Future<void> mvReqUpdate(int id, String action) async { try { await _dio.post('$baseUrl/api/music/requests/$id', data: {'action': action}, options: Options(headers: _headers)); } catch (_) {} }
  Future<void> mvReqDelete(int id) async { try { await _dio.delete('$baseUrl/api/music/requests/$id', options: Options(headers: _headers)); } catch (_) {} }

  Future<List<dynamic>> users() async {
    try {
      final r = await _dio.get('$baseUrl/api/users', options: Options(headers: _headers));
      if (r.data is List) return r.data as List;
    } catch (_) {}
    return const [];
  }

  Future<Map<String, dynamic>> userStats(int uid) async {
    final r = await _dio.get('$baseUrl/api/users/$uid/stats', options: Options(headers: _headers));
    return Map<String, dynamic>.from(r.data as Map);
  }

  Future<Map<String, dynamic>> system() async {
    try {
      final r = await _dio.get('$baseUrl/api/system', options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {}; }
  }

  Future<Map<String, dynamic>> storage() async {
    try {
      final r = await _dio.get('$baseUrl/api/storage', options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {}; }
  }

  Future<Map<String, dynamic>> libraryStats() async {
    try {
      final r = await _dio.get('$baseUrl/api/library-stats', options: Options(headers: _headers));
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) { return {}; }
  }

  Future<List<InProgress>> inProgress() async => (await inProgressOrNull()) ?? const [];

  /// Comme [inProgress] mais null en cas d'échec : un hoquet réseau ne doit pas
  /// VIDER la rangée « Reprendre » déjà affichée.
  Future<List<InProgress>?> inProgressOrNull() async {
    try {
      final r = await _dio.get('$baseUrl/api/in-progress', options: Options(headers: _headers));
      return _asList(r.data)
          .whereType<Map>()
          .map((e) => InProgress.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return null;
    }
  }

  // ── Univers / sagas (contrat C7) ────────────────────────────────────────
  // Les trois méthodes renvoient NULL quand la route n'existe pas (ancien serveur
  // → 404) ou en cas d'échec réseau : l'appelant bascule alors sur les ordres
  // locaux de viewing_orders.dart. Une liste VIDE = le serveur répond « aucun ».

  /// Tous les univers (curés + collections TMDB), triés par le serveur.
  Future<List<Map<String, dynamic>>?> universes() async {
    try {
      final r = await _dio.get('$baseUrl/api/universes', options: Options(headers: _headers));
      if (r.data is! List) return null;
      return (r.data as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return null;
    }
  }

  /// Un univers et ses entrées dans l'ordre demandé (`release` | `chronological`).
  /// Vu / progression / demande sont ceux du COMPTE connecté.
  Future<Map<String, dynamic>?> universe(String id, {String order = 'release'}) async {
    try {
      final r = await _dio.get('$baseUrl/api/universes/${Uri.encodeComponent(id)}',
          queryParameters: {'order': order}, options: Options(headers: _headers));
      if (r.data is! Map || (r.data as Map)['entries'] is! List) return null;
      return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {
      return null;
    }
  }

  /// Univers dont fait partie ce titre (« Fait partie de … ») : [{id, name, position, total}].
  Future<List<Map<String, dynamic>>?> universesFor(int tmdbId, String type) async {
    if (tmdbId <= 0) return const [];
    try {
      final r = await _dio.get('$baseUrl/api/universes/for',
          queryParameters: {'tmdb_id': tmdbId, 'type': type == 'tv' ? 'tv' : 'movie'},
          options: Options(headers: _headers));
      if (r.data is! List) return null;
      return (r.data as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return null;
    }
  }

  // ── Fiches (lot PAPKD) : routes que les fiches appelaient par un Dio privé ─────
  // Tout passe désormais par le client principal : un 401 (jeton expiré) déclenche
  // [onUnauthorized] ici comme partout ailleurs.

  /// Fiche série BRUTE (GET /api/series/detail) : ce que lit [seriesDetail] + les champs
  /// que le modèle ne garde pas (`favorite` du compte — C6 —, `logo_path`, `added_at`).
  /// Lève en cas d'échec, comme [seriesDetail].
  Future<Map<String, dynamic>> seriesDetailJson(String showKey) async {
    final r = await _dio.get('$baseUrl/api/series/detail',
        queryParameters: {'key': showKey}, options: Options(headers: _headers));
    if (r.data is! Map) throw StateError(tr('réponse /api/series/detail inattendue'));
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// « Ma liste » d'une série pour CE compte (POST /api/series/favorite).
  /// false = refusé, 401 ou réseau KO.
  Future<bool> setSeriesFavorite(String showKey, bool favorite) async {
    try {
      final r = await _dio.post('$baseUrl/api/series/favorite',
          data: {'show_key': showKey, 'favorite': favorite},
          options: Options(headers: _headers, validateStatus: (s) => true));
      return r.statusCode == 200 && r.data is Map && (r.data as Map)['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// Titres similaires (GET /api/movies/similar?tmdb_id=&type=movie|tv) : ceux de la
  /// biblio d'abord, puis les recommandations TMDB. Chaque entrée : {tmdb_id,
  /// media_type, title, year, poster_path, backdrop_path, in_library, file_path?,
  /// show_key?}. null = route absente ou réseau KO (l'appelant masque la rangée).
  Future<List<Map<String, dynamic>>?> similar(int tmdbId, String type) async {
    if (tmdbId <= 0) return const [];
    try {
      final r = await _dio.get('$baseUrl/api/movies/similar',
          queryParameters: {'tmdb_id': tmdbId, 'type': type == 'tv' ? 'tv' : 'movie'},
          options: Options(headers: _headers, validateStatus: (s) => true));
      if (r.statusCode != 200 || r.data is! Map) return null;
      final l = (r.data as Map)['results'];
      if (l is! List) return null;
      return l.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return null;
    }
  }

  // ══ PROFILS · HISTORIQUE · SOUS-TITRES DU DIRECT (chantier APK-B, contrats H1 et L1) ══
  // design/CONTRATS_V3.md. Aucune de ces méthodes ne lève : NULL = route absente (serveur
  // pas encore relancé → 404) ou réseau KO ; l'appelant retombe alors sur les anciennes
  // routes (/api/me/stats, /api/users/<uid>/stats) ou masque la fonction.

  /// GET sans exception : le corps JSON si la réponse est un 200 dont le corps est une Map.
  Future<Map<String, dynamic>?> _getMapOrNull(String path, {Map<String, dynamic>? query}) async {
    try {
      final r = await _dio.get('$baseUrl$path',
          queryParameters: query, options: Options(headers: _headers, validateStatus: (s) => true));
      final d = r.data is String ? _tryJson(r.data as String) : r.data;
      if (r.statusCode != 200 || d is! Map) return null;
      return Map<String, dynamic>.from(d);
    } catch (_) {
      return null;
    }
  }

  /// Profil complet (H1) : {user, stats, top_movies (dédoublonnés, `times`), top_series
  /// (épisodes vus / total, dernier épisode), recent}. [uid] null = mon profil.
  Future<Map<String, dynamic>?> profileFull({int? uid}) async {
    final d = await _getMapOrNull(uid == null ? '/api/me/profile-full' : '/api/users/$uid/profile-full');
    return (d != null && d['stats'] is Map) ? d : null;
  }

  /// Historique daté (H1), paginé par [before] (horodatage unix) : {items, next_before}.
  /// [kind] = all | movie | episode. [uid] null = le mien.
  Future<Map<String, dynamic>?> watchHistory({int? uid, int limit = 60, int? before, String kind = 'all'}) async {
    final d = await _getMapOrNull(uid == null ? '/api/me/history' : '/api/users/$uid/history', query: {
      'limit': limit,
      if (before != null && before > 0) 'before': before,
      if (kind != 'all') 'kind': kind,
    });
    return (d != null && d['items'] is List) ? d : null;
  }

  /// Anciennes statistiques ({user, stats}) SANS exception — repli des profils.
  Future<Map<String, dynamic>?> statsFor({int? uid}) async {
    final d = await _getMapOrNull(uid == null ? '/api/me/stats' : '/api/users/$uid/stats');
    if (d == null) return null;
    return d['stats'] is Map ? d : {'user': null, 'stats': d};
  }

  /// Pistes de sous-titres d'une chaîne EN DIRECT (L1) : {tracks: [{id, lang, name, url}],
  /// cc}. null = route absente / réseau KO (le lecteur n'affiche alors rien de plus).
  Future<Map<String, dynamic>?> liveTvSubs(String channelId) async {
    if (channelId.isEmpty) return null;
    final d = await _getMapOrNull('/api/livetv/subs/${Uri.encodeComponent(channelId)}');
    return (d != null && (d['tracks'] is List || d.containsKey('cc'))) ? d : null;
  }

  /// URL ABSOLUE d'une ressource de sous-titres du direct : relative → sur CE serveur,
  /// avec le jeton `tk` (lecteurs hors LAN) ; externe (CDN) → telle quelle.
  String liveResourceUrl(String url) {
    if (url.isEmpty) return '';
    if (url.startsWith('/')) return _withTk('$baseUrl$url');
    return url.startsWith(baseUrl) ? _withTk(url) : url;
  }

  /// Texte d'une playlist m3u8 ou d'un segment WebVTT du direct. Le jeton du compte ne
  /// part JAMAIS vers un hôte externe (CDN de la chaîne). null = échec (non 2xx, réseau).
  Future<String?> fetchLiveText(String url, {Duration timeout = const Duration(seconds: 8)}) async {
    final full = liveResourceUrl(url);
    if (full.isEmpty) return null;
    final ours = full.startsWith(baseUrl);
    try {
      final r = await _dio.get(full,
          options: Options(
            headers: ours ? _headers : const <String, String>{},
            responseType: ResponseType.plain,
            validateStatus: (s) => true,
            receiveTimeout: timeout,
          )).timeout(timeout + const Duration(seconds: 4));
      final c = r.statusCode ?? 0;
      if (c < 200 || c >= 300) return null;
      return '${r.data ?? ''}';
    } catch (_) {
      return null;
    }
  }

  // ══ RADIO (contrat R2, radio.py) ════════════════════════════════════════════════
  // design/CONTRATS_V3.md § R2. Aucune de ces méthodes ne lève : null = réseau KO ou
  // réponse inattendue ; route absente (404/405 : serveur pas encore relancé) →
  // [RadioCatalog.missing] (annuaire) ou null (le reste) : l'app masque alors la radio.

  /// Annuaire des radios QUI MARCHENT (flux vérifiés par le serveur), rangées par région,
  /// les grandes (`featured`) en tête. null = réseau KO ; `supported == false` = route
  /// absente ; `building` = première vérification des flux en cours côté serveur.
  Future<RadioCatalog?> radioStations() async {
    try {
      final r = await _dio.get('$baseUrl/api/radio/stations',
          options: Options(headers: _headers, validateStatus: (s) => true));
      final c = r.statusCode ?? 0;
      final d = r.data is String ? _tryJson(r.data as String) : r.data;
      if ((c == 404 || c == 405) && d is! Map) return RadioCatalog.missing;
      if (c != 200 || d is! Map) return null;
      return RadioCatalog.fromJson(Map<String, dynamic>.from(d));
    } catch (_) {
      return null;
    }
  }

  /// Ce qui joue sur la radio [id] (artiste, titre, pochette). null = inconnu ou KO.
  Future<RadioNow?> radioNow(String id) async {
    if (id.isEmpty) return null;
    final d = await _getMapOrNull('/api/radio/now/${Uri.encodeComponent(id)}');
    if (d == null || d['ok'] == false) return null;
    return RadioNow.fromJson(d, id: id);
  }

  /// Ce qui joue sur plusieurs radios d'un coup (rangée « Tes radios » de l'accueil).
  /// null = réseau KO ou route absente.
  Future<Map<String, RadioNow>?> radioNowBatch(List<String> ids) async {
    final list = ids.where((e) => e.isNotEmpty).take(12).toList();
    if (list.isEmpty) return const <String, RadioNow>{};
    final d = await _getMapOrNull('/api/radio/now', query: {'ids': list.join(',')});
    final items = d?['items'];
    if (items is! Map) return null;
    final out = <String, RadioNow>{};
    items.forEach((k, v) {
      if (v is Map && v['ok'] != false) out['$k'] = RadioNow.fromJson(Map<String, dynamic>.from(v), id: '$k');
    });
    return out;
  }

  /// Radios épinglées à l'accueil pour CE compte (3 au plus, ordre gardé).
  /// null = réseau KO ou route absente.
  Future<List<String>?> radioPins() async {
    final d = await _getMapOrNull('/api/radio/pins');
    final p = d?['pins'];
    if (p is! List) return null;
    return [for (final e in p) if ('${e ?? ''}'.isNotEmpty) '$e'];
  }

  /// Enregistre les radios épinglées (3 au plus, dans l'ordre). Renvoie la liste retenue
  /// par le serveur ; null = refus, route absente ou réseau KO.
  Future<List<String>?> setRadioPins(List<String> ids) async {
    try {
      final r = await _dio.put('$baseUrl/api/radio/pins',
          data: {'pins': ids.take(3).toList()},
          options: Options(headers: _headers, validateStatus: (s) => true));
      final d = r.data is String ? _tryJson(r.data as String) : r.data;
      if (r.statusCode != 200 || d is! Map || d['pins'] is! List) return null;
      return [for (final e in d['pins'] as List) if ('${e ?? ''}'.isNotEmpty) '$e'];
    } catch (_) {
      return null;
    }
  }

  /// Logo officiel d'une radio (PNG servi et mis en cache par le serveur, `tk` hors LAN) ;
  /// 404 → initiales côté client.
  String radioLogoUrl(RadioStation s) {
    final p = s.logo.isNotEmpty ? s.logo : '/api/radio/logo/${Uri.encodeComponent(s.id)}';
    return p.startsWith('http') ? p : _withTk('$baseUrl$p');
  }

  /// Flux relayé par le serveur : repli quand l'URL directe ne se lit pas (pas pour HLS).
  String radioRelayUrl(RadioStation s) {
    final p = s.relay.isNotEmpty ? s.relay : '/api/radio/relay/${Uri.encodeComponent(s.id)}';
    return p.startsWith('http') ? p : _withTk('$baseUrl$p');
  }

  /// « Déjà joué » sur la radio [id] (contrat R3) : 12 titres au plus, le plus récent en
  /// tête, hors titre en cours (cache serveur 30 s). null = réseau KO ou route absente.
  Future<List<RadioHistoryItem>?> radioHistory(String id) async {
    if (id.isEmpty) return null;
    final d = await _getMapOrNull('/api/radio/history/${Uri.encodeComponent(id)}');
    final items = d?['items'];
    if (d == null || d['ok'] == false || items is! List) return null;
    return [
      for (final e in items)
        if (e is Map) RadioHistoryItem.fromJson(Map<String, dynamic>.from(e)),
    ].where((h) => h.title.isNotEmpty).toList();
  }

  /// Demande un titre pour la bibliothèque musique (`POST /api/music/requests`,
  /// `{query: "Artiste - Titre"}`) : le serveur crée la demande et télécharge le clip
  /// tout seul. Renvoie la réponse `{ok, id, auto, job}` ; null = refus ou réseau KO.
  /// (La radio ne s'en sert plus : « Ajouter à ma musique » = [musicGrab], contrat R4.)
  Future<Map<String, dynamic>?> musicRequest(String query) async {
    final q = query.trim();
    if (q.isEmpty) return null;
    try {
      final r = await _dio.post('$baseUrl/api/music/requests',
          data: {'query': q}, options: Options(headers: _headers, validateStatus: (s) => true));
      final d = r.data is String ? _tryJson(r.data as String) : r.data;
      if (r.statusCode != 200 || d is! Map || d['ok'] != true) return null;
      return Map<String, dynamic>.from(d);
    } catch (_) {
      return null;
    }
  }

  /// « Ajouter à ma musique » depuis la radio (contrat R4, `POST /api/music/grab`) : le
  /// serveur cherche l'AUDIO du titre sur YouTube (audio officiel d'abord, durée comparée à
  /// Deezer), le range en M4A étiqueté dans la bibliothèque musique et l'indexe.
  /// `data` = `{exists: true, track}` (déjà là) ou `{exists: false, job: {id, status, pct,
  /// phase, error, track?}}` ; `unsupported` = route absente (serveur à mettre à jour) ;
  /// 400 = artiste ou titre manquant ; 401 = sans compte ; 429 = trop de demandes en file.
  Future<YtResult> musicGrab({required String artist, required String title, String station = ''}) =>
      _ytCall('POST', '/api/music/grab', data: {
        'artist': artist,
        'title': title,
        if (station.isNotEmpty) 'station': station,
      });

  /// Suivi d'un ajout (`GET /api/music/grab/<id>`) : `data['job']` = `{status, pct, phase,
  /// error, track?}` (`track` quand status = done) ; 404 JSON = tâche inconnue du serveur.
  Future<YtResult> musicGrabJob(String id) => _ytCall('GET', '/api/music/grab/${Uri.encodeComponent(id)}');
}

// ═══════════════════════════════════════════════════════════════════════════════
// RADIO (contrat R2) — modèles typés
// ═══════════════════════════════════════════════════════════════════════════════

String _rStr(dynamic v) => v == null ? '' : '$v';
int _rInt(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
bool _rBool(dynamic v) => v == true || v == 1 || v == '1' || v == 'true';

/// Une radio de l'annuaire (GET /api/radio/stations).
class RadioStation {
  const RadioStation({
    required this.id,
    required this.name,
    this.city = '',
    this.region = '',
    this.country = '',
    this.genre = '',
    this.genreLabel = '',
    this.genres = const <String>[],
    this.freq = '',
    this.logo = '',
    this.stream = '',
    this.hls = false,
    this.codec = '',
    this.bitrate = 0,
    this.relay = '',
    this.homepage = '',
    this.featured = false,
    this.hasNow = true,
    this.lang = '',
    this.curated = false,
    this.accent = '',
  });

  final String id, name, city, region, country, genre, genreLabel, freq, logo, stream, codec, relay, homepage;
  /// Couleur de son logo (« #rrggbb », '' = inconnue) — ambiance du plein écran (R3).
  final String accent;
  final List<String> genres;
  /// Flux HLS (.m3u8) : pas de relais serveur possible.
  final bool hls;
  final int bitrate;
  /// Grande radio : en tête de sa région.
  final bool featured;
  /// Le serveur sait dire ce qui joue (Triton ou métadonnées ICY) ; faux = inutile de demander.
  final bool hasNow;
  /// Langue d'antenne (« fr », « en », '' inconnue).
  final String lang;
  /// Sélection soignée (logo officiel, flux vérifié à la main).
  final bool curated;

  factory RadioStation.fromJson(Map<String, dynamic> j) => RadioStation(
        id: _rStr(j['id']),
        name: _rStr(j['name']),
        city: _rStr(j['city']),
        region: _rStr(j['region']),
        country: _rStr(j['country']),
        genre: _rStr(j['genre']),
        genreLabel: _rStr(j['genre_label']),
        genres: [for (final g in (j['genres'] is List ? j['genres'] as List : const [])) if (_rStr(g).isNotEmpty) _rStr(g)],
        freq: _rStr(j['freq']),
        logo: _rStr(j['logo']),
        stream: _rStr(j['stream']),
        hls: _rBool(j['hls']),
        codec: _rStr(j['codec']),
        bitrate: _rInt(j['bitrate']),
        relay: _rStr(j['relay']),
        homepage: _rStr(j['homepage']),
        featured: _rBool(j['featured']),
        hasNow: j['has_now'] == null ? true : _rBool(j['has_now']),
        lang: _rStr(j['lang']),
        curated: _rBool(j['curated']),
        accent: _rStr(j['accent']),
      );

  /// Copie locale (rangée « Tes radios » affichée tout de suite au lancement suivant).
  Map<String, dynamic> toJson() => {
        'id': id, 'name': name, 'city': city, 'region': region, 'country': country,
        'genre': genre, 'genre_label': genreLabel, 'genres': genres, 'freq': freq, 'logo': logo,
        'stream': stream, 'hls': hls, 'codec': codec, 'bitrate': bitrate, 'relay': relay,
        'homepage': homepage, 'featured': featured, 'has_now': hasNow, 'lang': lang, 'curated': curated,
        'accent': accent,
      };

  /// « 96,9 FM · Montréal » (ce qui est connu).
  String get subtitle => [freq, city].where((e) => e.isNotEmpty).join(' · ');
}

/// Région ou genre de l'annuaire, avec le nombre de radios.
class RadioFacet {
  const RadioFacet(this.id, this.label, [this.count = 0]);
  final String id, label;
  final int count;

  static List<RadioFacet> listOf(dynamic l) => [
        for (final e in (l is List ? l : const []))
          if (e is Map && _rStr(e['id']).isNotEmpty)
            RadioFacet(_rStr(e['id']), _rStr(e['label']).isEmpty ? _rStr(e['id']) : _rStr(e['label']), _rInt(e['count'])),
      ];
}

/// Annuaire complet (GET /api/radio/stations).
class RadioCatalog {
  RadioCatalog({
    this.regions = const <RadioFacet>[],
    this.genres = const <RadioFacet>[],
    this.stations = const <RadioStation>[],
    this.building = false,
    this.supported = true,
  }) : _byId = {for (final s in stations) s.id: s};

  final List<RadioFacet> regions, genres;
  final List<RadioStation> stations;
  /// Le serveur vérifie encore les flux (premier démarrage) : liste vide pour l'instant.
  final bool building;
  /// Faux = route absente (serveur pas encore mis à jour).
  final bool supported;
  final Map<String, RadioStation> _byId;

  static final RadioCatalog missing = RadioCatalog(supported: false);

  factory RadioCatalog.fromJson(Map<String, dynamic> j) => RadioCatalog(
        regions: RadioFacet.listOf(j['regions']),
        genres: RadioFacet.listOf(j['genres']),
        stations: [
          for (final e in (j['stations'] is List ? j['stations'] as List : const []))
            if (e is Map && _rStr(e['id']).isNotEmpty && _rStr(e['stream']).isNotEmpty)
              RadioStation.fromJson(Map<String, dynamic>.from(e)),
        ],
        building: _rBool(j['building']),
      );

  RadioStation? byId(String id) => _byId[id];

  /// Libellé d'un genre (« Pop & adulte ») ; '' si inconnu.
  String genreLabel(String id) {
    for (final g in genres) {
      if (g.id == id) return g.label;
    }
    return '';
  }
}

/// Ce qui joue sur une radio (`GET /api/radio/now/<id>`) : tout vide si la station ne le
/// dit pas (jingle, pub, flux sans métadonnées). `program` = l'émission quand ce n'est
/// pas une chanson (Radio France…) ; `artwork` peut être vide (→ logo de la station).
/// La route d'UNE radio (contrat R3) ajoute `started_at` / `duration` (progression du
/// morceau), `accent` (couleur d'ambiance) et `library` (ce titre est dans ma musique) ;
/// la route groupée (`?ids=`, accueil) reste légère : ces champs y sont vides.
class RadioNow {
  const RadioNow({
    required this.id,
    this.artist = '',
    this.title = '',
    this.text = '',
    this.program = '',
    this.artwork = '',
    this.source = '',
    this.startedAt = 0,
    this.duration = 0,
    this.accent = '',
    this.library,
    this.at = 0,
    this.receivedMs = 0,
  });

  final String id, artist, title, text, program, artwork, source;

  /// Début du morceau (s epoch, horloge du serveur) ; 0 = inconnu.
  final double startedAt;

  /// Durée du morceau (s) ; 0 = inconnue.
  final int duration;

  /// Couleur d'ambiance (« #rrggbb », lisible sur fond sombre) ; '' = inconnue.
  final String accent;

  /// Le même titre dans la bibliothèque MUSIQUE (null = absent).
  final RadioLibraryTrack? library;

  /// Heure du relevé côté serveur (s epoch) et heure de réception ici (ms epoch) : elles
  /// servent à corriger une horloge d'appareil décalée.
  final double at;
  final int receivedMs;

  /// Émissions « vides » renvoyées par certains flux (« N/A »…) : ignorées.
  static String _program(dynamic v) {
    final String p = _rStr(v).trim();
    const Set<String> junk = <String>{'n/a', 'na', '-', '--', 'null', 'none', 'unknown', 'inconnu'};
    return junk.contains(p.toLowerCase()) ? '' : p;
  }

  factory RadioNow.fromJson(Map<String, dynamic> j, {String id = ''}) => RadioNow(
        id: _rStr(j['id']).isEmpty ? id : _rStr(j['id']),
        artist: _rStr(j['artist']).trim(),
        title: _rStr(j['title']).trim(),
        text: _rStr(j['text']).trim(),
        program: _program(j['program']),
        artwork: _rStr(j['artwork']),
        source: _rStr(j['source']),
        startedAt: j['started_at'] is num ? (j['started_at'] as num).toDouble() : 0,
        duration: _rInt(j['duration']),
        accent: _rStr(j['accent']),
        library: RadioLibraryTrack.fromJson(j['library']),
        at: j['at'] is num ? (j['at'] as num).toDouble() : 0,
        receivedMs: DateTime.now().millisecondsSinceEpoch,
      );

  /// La progression du morceau est connue (début et durée).
  bool get timed => startedAt > 0 && duration > 0 && title.isNotEmpty;

  /// Secondes écoulées du morceau à l'instant [t] (null = inconnu). Horloge de l'appareil
  /// décalée de plus de 30 s par rapport au serveur : on se cale sur l'heure du relevé.
  double? elapsedAt(DateTime t) {
    if (!timed) return null;
    final double local = t.millisecondsSinceEpoch / 1000;
    if (at > 0 && receivedMs > 0 && (receivedMs / 1000 - at).abs() > 30) {
      return (local - receivedMs / 1000) + (at - startedAt);
    }
    return local - startedAt;
  }

  /// Un morceau, une émission ou une ligne du flux est annoncé.
  bool get known => title.isNotEmpty || program.isNotEmpty || text.isNotEmpty;

  /// Une émission (et non une chanson) est à l'antenne.
  bool get isProgram => title.isEmpty && program.isNotEmpty;

  /// Titre à afficher : la chanson, sinon l'émission, sinon la ligne brute du flux.
  String get headline => title.isNotEmpty ? title : (program.isNotEmpty ? program : text);

  /// Ligne unique « Artiste — Titre » (sinon l'émission ou la ligne brute).
  String get line => artist.isNotEmpty && title.isNotEmpty ? '$artist — $title' : headline;

  bool sameAs(RadioNow? o) =>
      o != null &&
      o.artist == artist &&
      o.title == title &&
      o.program == program &&
      o.text == text &&
      o.artwork == artwork &&
      o.startedAt == startedAt &&
      o.duration == duration &&
      o.accent == accent &&
      o.library?.id == library?.id;
}

/// Titre de la bibliothèque MUSIQUE qui correspond à ce qui joue (contrat R3, champ
/// `library` de `/api/radio/now/<id>` et `/api/radio/history/<id>`).
class RadioLibraryTrack {
  const RadioLibraryTrack({
    required this.id,
    this.title = '',
    this.artist = '',
    this.album = '',
    this.duration = 0,
    this.hasCover = false,
  });

  final String id, title, artist, album;
  final double duration;
  final bool hasCover;

  /// null si [j] n'est pas un titre (champ absent, null, sans id).
  static RadioLibraryTrack? fromJson(dynamic j) {
    if (j is! Map || _rStr(j['id']).isEmpty) return null;
    return RadioLibraryTrack(
      id: _rStr(j['id']),
      title: _rStr(j['title']),
      artist: _rStr(j['artist']),
      album: _rStr(j['album']),
      duration: j['duration'] is num ? (j['duration'] as num).toDouble() : 0,
      hasCover: _rBool(j['has_cover']),
    );
  }

  /// Titre au format des listes musique (MusicController.play).
  Map<String, dynamic> toPlayMap() => {
        'id': id, 'title': title, 'artist': artist, 'album': album,
        'duration': duration, 'has_cover': hasCover ? 1 : 0,
      };
}

/// Un titre « Déjà joué » sur une radio (`GET /api/radio/history/<id>`).
class RadioHistoryItem {
  const RadioHistoryItem({
    this.artist = '',
    this.title = '',
    this.artwork = '',
    this.at = 0,
    this.duration = 0,
    this.library,
  });

  final String artist, title, artwork;

  /// Début de la diffusion (s epoch) ; 0 = inconnu.
  final double at;
  final int duration;
  final RadioLibraryTrack? library;

  factory RadioHistoryItem.fromJson(Map<String, dynamic> j) => RadioHistoryItem(
        artist: _rStr(j['artist']).trim(),
        title: _rStr(j['title']).trim(),
        artwork: _rStr(j['artwork']),
        at: j['at'] is num ? (j['at'] as num).toDouble() : 0,
        duration: _rInt(j['duration']),
        library: RadioLibraryTrack.fromJson(j['library']),
      );
}
