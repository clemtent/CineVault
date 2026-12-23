import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'music_controller.dart';

/// Un titre audio LOCAL (sur le téléphone/tablette), venu de MediaStore.
class LocalTrack {
  final int id, albumId, durationMs, year, trackNo;
  final String title, artist, album, path, mime;
  String? artPath; // pochette embarquée, mise en cache à la demande ('' = pas de pochette)

  LocalTrack({
    required this.id,
    required this.albumId,
    required this.durationMs,
    required this.year,
    required this.trackNo,
    required this.title,
    required this.artist,
    required this.album,
    required this.path,
    required this.mime,
  });

  factory LocalTrack.fromMap(Map m) => LocalTrack(
        id: (m['id'] as num?)?.toInt() ?? 0,
        albumId: (m['albumId'] as num?)?.toInt() ?? 0,
        durationMs: (m['duration'] as num?)?.toInt() ?? 0,
        year: (m['year'] as num?)?.toInt() ?? 0,
        trackNo: (m['track'] as num?)?.toInt() ?? 0,
        title: '${m['title'] ?? ''}'.trim().isEmpty ? _stem('${m['path'] ?? ''}') : '${m['title']}',
        artist: _clean('${m['artist'] ?? ''}'),
        album: _clean('${m['album'] ?? ''}'),
        path: '${m['path'] ?? ''}',
        mime: '${m['mime'] ?? ''}',
      );

  static String _stem(String p) {
    final f = p.split('/').last;
    final dot = f.lastIndexOf('.');
    return dot > 0 ? f.substring(0, dot) : f;
  }

  // MediaStore met « <unknown> » quand la balise manque → on affiche « Inconnu ».
  static String _clean(String s) =>
      (s.isEmpty || s == '<unknown>') ? 'Inconnu' : s;

  int get durationSec => (durationMs / 1000).round();

  /// Map compatible avec MusicController (lecture + pochette + paroles LOCALES).
  Map<String, dynamic> toPlayMap() => {
        'id': 'local:$id',
        'title': title,
        'artist': artist,
        'album': album,
        'duration': durationSec,
        'local': true,
        'local_id': id,
        'local_path': path,
        if (artPath != null && artPath!.isNotEmpty) 'local_art_path': artPath,
      };
}

/// Service MUSIQUE LOCALE (« Sur cet appareil ») — pont vers le natif (MediaStore).
class LocalMusic extends ChangeNotifier {
  LocalMusic._();
  static final LocalMusic instance = LocalMusic._();
  static const _ch = MethodChannel('cinevault/local_music');

  List<LocalTrack> tracks = [];
  bool loading = false;
  bool scanned = false;
  bool denied = false; // permission refusée (affiche un CTA « autoriser »)
  String? _cacheDir;

  bool get isEmpty => tracks.isEmpty;

  /// Branche le résolveur de paroles LOCALES sur le MusicController (à appeler au boot) :
  /// quand le lecteur charge un titre local, il récupère ses paroles embarquées via nous.
  void wireLyrics() {
    MusicController.localLyricsResolver = (t) async {
      final id = (t['local_id'] as num?)?.toInt();
      if (id == null) return null;
      final lt = byLocalId(id);
      return lt == null ? null : lyricsFor(lt);
    };
  }

  /// Demande la permission d'accès à l'audio (Android 13+ = audio, sinon stockage).
  Future<bool> ensurePermission() async {
    // Sur Android 13+, c'est Permission.audio ; en dessous, permission_handler
    // redirige Permission.audio vers le stockage. On tente les deux par sûreté.
    var st = await Permission.audio.request();
    if (st.isGranted || st.isLimited) return true;
    st = await Permission.storage.request();
    if (st.isGranted || st.isLimited) return true;
    denied = true;
    notifyListeners();
    return false;
  }

  Future<void> openSettings() => openAppSettings();

  /// Scanne l'audio du device (idempotent ; `force` re-scanne).
  Future<void> scan({bool force = false}) async {
    if (loading) return;
    if (scanned && !force) return;
    loading = true;
    denied = false;
    notifyListeners();
    try {
      if (!await ensurePermission()) {
        loading = false;
        notifyListeners();
        return;
      }
      final raw = await _ch.invokeMethod('scan');
      if (raw is List) {
        tracks = raw
            .whereType<Map>()
            .map((e) => LocalTrack.fromMap(e))
            .where((t) => t.path.isNotEmpty)
            .toList();
      }
      scanned = true;
    } catch (_) {
      // scan_error natif : on laisse la liste telle quelle
    }
    loading = false;
    notifyListeners();
  }

  Future<String> _dir() async {
    if (_cacheDir != null) return _cacheDir!;
    final base = await getApplicationCacheDirectory();
    final d = Directory('${base.path}/localart');
    if (!await d.exists()) await d.create(recursive: true);
    _cacheDir = d.path;
    return d.path;
  }

  // Décodages en cours par clé de cache → un seul décodage/écriture par album, les autres
  // attendent le MÊME résultat (sinon N titres du même album écrasent le même fichier en
  // même temps = pochette corrompue + N décodages natifs inutiles).
  final Map<String, Future<String?>> _artInflight = {};

  /// Pochette embarquée (mise en cache par ALBUM pour ne décoder qu'une fois par album).
  /// Renvoie un chemin de fichier (Image.file) ou null si aucune pochette.
  Future<String?> artFor(LocalTrack t) async {
    if (t.artPath != null) return t.artPath!.isEmpty ? null : t.artPath;
    final key = t.albumId > 0 ? 'alb_${t.albumId}' : 'trk_${t.id}';
    final inflight = _artInflight[key] ??= _resolveArt(t, key);
    String? p;
    try {
      p = await inflight;
    } finally {
      _artInflight.remove(key);
    }
    t.artPath = p ?? ''; // '' = pas de pochette → on ne retentera pas ce titre
    return p;
  }

  Future<String?> _resolveArt(LocalTrack t, String key) async {
    final dir = await _dir();
    final f = File('$dir/$key.jpg');
    if (await f.exists()) return f.path;
    try {
      final bytes = await _ch.invokeMethod('artwork', {'id': t.id, 'path': t.path});
      if (bytes is Uint8List && bytes.isNotEmpty) {
        // Écriture ATOMIQUE (tmp + rename) → jamais de JPEG à moitié écrit, même en course.
        final tmp = File('$dir/$key.${t.id}.tmp');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(f.path);
        return f.path;
      }
    } catch (_) {}
    return null;
  }

  /// Paroles embarquées (ID3v2 USLT des MP3) — .lrc synchronisé ou texte simple, sinon null.
  Future<String?> lyricsFor(LocalTrack t) async {
    try {
      final s = await _ch.invokeMethod('lyrics', {'id': t.id, 'path': t.path});
      if (s is String && s.trim().isNotEmpty) return s;
    } catch (_) {}
    return null;
  }

  // Un titre local par id (pour le résolveur de paroles du MusicController).
  LocalTrack? byLocalId(int id) {
    for (final t in tracks) {
      if (t.id == id) return t;
    }
    return null;
  }

  // ── Regroupements pour l'UI ────────────────────────────────────────────────
  List<LocalAlbum> albums() {
    final map = <String, LocalAlbum>{};
    for (final t in tracks) {
      final key = '${t.albumId}|${t.album.toLowerCase()}';
      (map[key] ??= LocalAlbum(t.album, t.artist, t.albumId)).tracks.add(t);
    }
    final list = map.values.toList();
    for (final a in list) {
      a.tracks.sort((x, y) => x.trackNo != y.trackNo
          ? x.trackNo.compareTo(y.trackNo)
          : x.title.toLowerCase().compareTo(y.title.toLowerCase()));
    }
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  List<LocalArtist> artists() {
    final map = <String, LocalArtist>{};
    for (final t in tracks) {
      (map[t.artist.toLowerCase()] ??= LocalArtist(t.artist)).tracks.add(t);
    }
    final list = map.values.toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }
}

class LocalAlbum {
  final String name, artist;
  final int albumId;
  final List<LocalTrack> tracks = [];
  LocalAlbum(this.name, this.artist, this.albumId);
  LocalTrack get cover => tracks.first;
}

class LocalArtist {
  final String name;
  final List<LocalTrack> tracks = [];
  LocalArtist(this.name);
  LocalTrack get cover => tracks.first;
}
