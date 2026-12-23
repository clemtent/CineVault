import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'i18n.dart';

typedef _LocalImageKey = (Uri, int?);
typedef _LocalImageEntry = ({Future<Uint8List?> photo, DateTime expires});

class LocalImageCache {
  static const _maximumBytes = 8 * 1024 * 1024;
  static const _formats = {
    'image/jpeg',
    'image/png',
    'image/webp',
    'image/gif',
  };
  final _entries = <_LocalImageKey, _LocalImageEntry>{};

  Future<Uint8List?> load(Uri uri, int? processId) {
    final key = (uri, processId);
    final now = DateTime.now();
    final previous = _entries.remove(key);
    if (previous != null && previous.expires.isAfter(now)) {
      _entries[key] = previous;
      return previous.photo;
    }
    final photo = _fetch(uri);
    _entries[key] = (
      photo: photo,
      expires: now.add(const Duration(minutes: 5)),
    );
    if (_entries.length > 16) _entries.remove(_entries.keys.first);
    unawaited(
      photo.then((bytes) {
        if (bytes == null && identical(_entries[key]?.photo, photo)) {
          _entries[key] = (
            photo: photo,
            expires: DateTime.now().add(const Duration(seconds: 15)),
          );
        }
      }),
    );
    return photo;
  }

  Future<Uint8List?> _fetch(Uri uri) async {
    const timeout = Duration(seconds: 3);
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.followRedirects = false;
      if (uri.host == '127.0.0.1') {
        request.headers.set('X-CV-Lang', RegieLang.header);
      }
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok ||
          !_formats.contains(response.headers.contentType?.mimeType) ||
          response.contentLength > _maximumBytes) {
        return null;
      }
      final buffer = await response
          .fold(BytesBuilder(copy: false), (bytes, chunk) {
            if (bytes.length + chunk.length > _maximumBytes) {
              throw const FormatException('Photo trop volumineuse.');
            }
            return bytes..add(chunk);
          })
          .timeout(timeout);
      return buffer.takeBytes();
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
