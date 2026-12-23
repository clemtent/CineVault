import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault/src/web_media_protocol.dart';

void main() {
  test(
    'Bibliothèque : pages et éditions en lecture avec les routes existantes',
    () {
      for (final path in [
        '/api/music/albums?limit=60&offset=120',
        '/api/music/album?key=a%20b',
        '/api/music/vinyl-appearance?keys=a,b',
        '/api/music/playlist/7',
        '/api/universes/mcu?order=release',
        '/api/tmdb/detail?id=100&type=movie',
        '/api/logos?movie=100,101',
      ]) {
        expect(
          WebMediaProtocol.allows('GET', path, null),
          isTrue,
          reason: path,
        );
      }
    },
  );
  test(
    'Le pont refuse les hôtes, fichiers et routes sans rapport avec la présentation',
    () {
      for (final path in [
        'https://example.com/api/music/albums',
        '//example.com/api/music/albums',
        '/api/music/albums#fragment',
        '/api/music/../delete-track',
        '/api/music/%2e%2e/delete-track',
        '/api/admin/restart',
        '/api/music/stream/abc',
        '/api/music/download/abc',
        '/api/music/delete-track',
        'file:///C:/secret',
        '/api/music/albums\\etc',
      ]) {
        expect(
          WebMediaProtocol.allows('GET', path, null),
          isFalse,
          reason: path,
        );
      }
    },
  );
  test('Les écritures sont limitées aux commandes explicites de playlist', () {
    expect(
      WebMediaProtocol.allows('POST', '/api/music/entities', {
        'ids': ['track-1'],
      }),
      isTrue,
    );
    expect(
      WebMediaProtocol.allows('POST', '/api/music/entities', {
        'ids': ['../other'],
      }),
      isFalse,
    );
    expect(
      WebMediaProtocol.allows('POST', '/api/music/playlists', {
        'name': 'Mes titres',
        'kind': 'music',
      }),
      isTrue,
    );
    expect(
      WebMediaProtocol.allows('POST', '/api/music/playlists/7/rename', {
        'name': 'Renommée',
      }),
      isTrue,
    );
    expect(
      WebMediaProtocol.allows('POST', '/api/music/playlist/7/items', {
        'item_id': 'clip:abc',
      }),
      isTrue,
    );
    expect(
      WebMediaProtocol.allows(
        'DELETE',
        '/api/music/playlist/7/items/clip%3Aabc',
        null,
      ),
      isTrue,
    );
    expect(
      WebMediaProtocol.allows('DELETE', '/api/music/playlists/7', null),
      isTrue,
    );
    expect(
      WebMediaProtocol.allows('POST', '/api/music/playlists', {'name': '  '}),
      isFalse,
    );
    expect(
      WebMediaProtocol.allows('POST', '/api/music/playlist/7/items', {
        'item_id': '../../other',
      }),
      isFalse,
    );
    expect(WebMediaProtocol.allows('POST', '/api/music/enrich', {}), isFalse);
    expect(
      WebMediaProtocol.allows('DELETE', '/api/music/album?key=test', null),
      isFalse,
    );
  });
  test(
    'Les titres transmis ne conservent ni graphe circulaire ni chemin ou flux arbitraire',
    () {
      final row = <String, dynamic>{
        'id': 'track-1',
        'title': 'Titre',
        'artist': 'Artiste',
        'local': true,
        'local_path': 'C:/secret.mp3',
        'stream': 'https://example.com/file',
        'duration': 120,
      };
      row['art'] = {
        'clips': [row],
      };
      final clean = WebMediaProtocol.tracks([row]);
      expect(jsonDecode(jsonEncode(clean)).first, {
        'id': 'track-1',
        'title': 'Titre',
        'artist': 'Artiste',
        'duration': 120,
      });
    },
  );
  test(
    'Les clips gardent leur type et les durées non finies sont retirées',
    () {
      final rows = WebMediaProtocol.tracks([
        {
          'id': 'clip:abc',
          'kind': 'clip',
          'title': 'Un clip',
          'duration': double.nan,
          'has_cover': true,
        },
        {'id': 'bad/id', 'title': 'Interdit'},
        {'id': 'music-2', 'duration': double.infinity, 'has_lrc': false},
      ]);
      expect(rows.length, 2);
      expect(rows.first['kind'], 'clip');
      expect(rows.first['has_cover'], 1);
      expect(rows.every((row) => !row.containsKey('duration')), isTrue);
      expect(rows.last['has_lrc'], 0);
    },
  );
}
