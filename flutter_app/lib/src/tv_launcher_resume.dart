import 'package:flutter/services.dart';
import 'api.dart';
import 'models.dart';
import 'responsive.dart';

enum TvLauncherStatus { ready, googleTv, unsupported, published, empty, providerError }

typedef TvLauncherResult = ({TvLauncherStatus status, int count});

abstract final class TvLauncherResume {
  static const _channel = MethodChannel('cinevault/tv-home');
  static final _tmdbArt = RegExp(r'^/[A-Za-z0-9_-]+\.(jpe?g|png|webp)$', caseSensitive: false);

  static TvLauncherStatus _status(Object? value) => switch (value) {
    'ready' => TvLauncherStatus.ready,
    'google_tv' => TvLauncherStatus.googleTv,
    'published' => TvLauncherStatus.published,
    'empty' => TvLauncherStatus.empty,
    'provider_error' => TvLauncherStatus.providerError,
    _ => TvLauncherStatus.unsupported,
  };

  static Future<TvLauncherStatus> capability() async {
    if (!DeviceProfile.isTv) return TvLauncherStatus.unsupported;
    try {
      return _status(await _channel.invokeMethod<String>('capability'));
    } on PlatformException {
      return TvLauncherStatus.providerError;
    } on MissingPluginException {
      return TvLauncherStatus.unsupported;
    }
  }

  /// Stable ID across app launches. The system launcher never receives a file
  /// path or a session token.
  static String idFor(InProgress item) {
    var hash = 0xcbf29ce484222325;
    for (final unit in item.filePath.codeUnits) {
      hash = (hash ^ unit) * 0x100000001b3;
    }
    return hash.toRadixString(16);
  }

  static Future<void> listen(Future<void> Function(Uri) onResume) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'resume') await _deliver(call.arguments, onResume);
    });
    try {
      await _deliver(await _channel.invokeMethod<String>('initialResume'), onResume);
    } on PlatformException {
      // The system launcher is optional on Android TV boxes.
    } on MissingPluginException {
      // Desktop/test environments have no Android launcher.
    }
  }

  static Future<void> _deliver(Object? value, Future<void> Function(Uri) onResume) async {
    final uri = value is String ? Uri.tryParse(value) : null;
    if (uri?.scheme == 'cinevault' && uri?.host == 'tv-resume') await onResume(uri!);
  }

  static bool _eligible(InProgress item) {
    if (item.filePath.isEmpty || item.title.trim().isEmpty || item.finished) return false;
    if (item.nextEpisode) return item.isEpisode;
    if (item.duration <= 0 || item.position >= item.duration) return false;
    if (item.isEpisode) return item.position > 120;
    return item.type == 'movie' && (item.position > 120 || item.position > item.duration * 0.03);
  }

  static String _image(Api api, String path, String size) {
    if (_tmdbArt.hasMatch(path)) return 'https://image.tmdb.org/t/p/$size$path';
    final url = api.imageUrl(path, size: size);
    return Uri.tryParse(url)?.scheme == 'https' ? url : '';
  }

  static Future<TvLauncherResult> publish(Api api, int account, Iterable<InProgress> resume) async {
    if (!DeviceProfile.isTv) return (status: TvLauncherStatus.unsupported, count: 0);
    final now = DateTime.now().millisecondsSinceEpoch;
    final shows = <String>{};
    final eligible = resume.where((item) => _eligible(item) &&
      (!item.isEpisode || item.showKey.isEmpty || shows.add(item.showKey)));
    return _sync([
      for (final item in eligible.take(6))
        {
          'id': idFor(item), 'account': account, 'title': item.title,
          'art': _image(api, item.backdropPath.isNotEmpty ? item.backdropPath : item.posterPath,
              item.backdropPath.isNotEmpty ? 'w780' : 'w500'),
          'wide': item.backdropPath.isNotEmpty,
          'episode': item.isEpisode, 'next': item.nextEpisode,
          'season': item.seasonNumber, 'episodeNumber': item.episodeNumber,
          'episodeTitle': item.episodeTitle, 'position': item.resumeAt, 'duration': item.duration,
          'engaged': item.updatedAt > 0 ? item.updatedAt * 1000 : now,
        },
    ]);
  }

  static Future<void> clear() async {
    if (DeviceProfile.isTv) await _sync([]);
  }

  static Future<TvLauncherResult> _sync(List<Map<String, Object>> programs) async {
    try {
      final result = await _channel.invokeMapMethod<Object?, Object?>('sync', {'programs': programs});
      return (status: _status(result?['status']), count: (result?['count'] as num?)?.toInt() ?? 0);
    } on PlatformException {
      return (status: TvLauncherStatus.providerError, count: 0);
    } on MissingPluginException {
      return (status: TvLauncherStatus.unsupported, count: 0);
    }
  }
}
