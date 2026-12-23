// Contrat étroit entre les composants web locaux et les services natifs.
class WebMediaProtocol {
  static bool allows(String method, String path, dynamic body) {
    if (path.length > 8192 ||
        !path.startsWith('/api/') ||
        path.contains('\\')) {
      return false;
    }
    final uri = Uri.tryParse(path);
    if (uri == null ||
        uri.hasAuthority ||
        uri.hasScheme ||
        uri.hasFragment ||
        uri.path.contains('..')) {
      return false;
    }
    final p = uri.path;
    if (method == 'GET') {
      return RegExp(
            r'^/api/music/(home|status|albums|album|artists|artist-profile|artist-tracks|artist-top|artist-similar|catalog|mix|recent|charts|chart|top50|search|radio|liked|liked-ids|vinyl-appearance|editions-status)$',
          ).hasMatch(p) ||
          RegExp(r'^/api/music/(playlists|playlist/[0-9]+)$').hasMatch(p) ||
          RegExp(r'^/api/universes(?:/[a-zA-Z0-9_.:%-]+)?$').hasMatch(p) ||
          p == '/api/tmdb/detail' ||
          p == '/api/logos';
    }
    // Seules les actions de playlist déclenchées par leurs boutons sont écrites.
    if (method == 'POST' && body is Map) {
      // Crédits détaillés : route POST de lecture, groupée par le composant web.
      if (p == '/api/music/entities') {
        final ids = body['ids'];
        return ids is List && ids.length <= 100 && ids.every(validId);
      }
      if (p == '/api/music/playlists' ||
          RegExp(r'^/api/music/playlists/[0-9]+/rename$').hasMatch(p)) {
        return body['name'] is String &&
            (body['name'] as String).trim().isNotEmpty &&
            (body['name'] as String).length <= 160;
      }
      if (RegExp(r'^/api/music/playlist/[0-9]+/items$').hasMatch(p)) {
        return validId(body['item_id']);
      }
    }
    return method == 'DELETE' &&
        (RegExp(r'^/api/music/playlists/[0-9]+$').hasMatch(p) ||
            RegExp(
              r'^/api/music/playlist/[0-9]+/items/[a-zA-Z0-9_.:%-]+$',
            ).hasMatch(p));
  }

  static bool validId(dynamic value) =>
      value is String && RegExp(r'^[a-zA-Z0-9_.:-]{1,200}$').hasMatch(value);

  static List<Map<String, dynamic>> tracks(dynamic values) {
    if (values is! List) return [];
    const strings = [
      'id',
      'title',
      'artist',
      'album',
      'album_artist',
      'primary_artist',
      'album_key',
      'cover_id',
      'kind',
      'ext',
    ];
    const numbers = ['duration', 'track_no', 'year', 'has_cover', 'has_lrc'];
    return [
      for (final row in values.take(5000))
        if (row is Map && validId(row['id']))
          {
            for (final key in strings)
              if (row[key] is String)
                key: (row[key] as String).substring(
                  0,
                  (row[key] as String).length.clamp(0, 2000),
                ),
            for (final key in numbers)
              if (row[key] is num && (row[key] as num).isFinite) key: row[key],
            if (row['has_cover'] is bool)
              'has_cover': row['has_cover'] == true ? 1 : 0,
            if (row['has_lrc'] is bool)
              'has_lrc': row['has_lrc'] == true ? 1 : 0,
          },
    ];
  }
}
