import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault/src/music_lyrics_data.dart';

void main() {
  test(
    'Les mots, syllabes et voix secondaires conservent leurs vrais horaires',
    () {
      final input = {
        'synced': true,
        'source': 'sidecar_ttml',
        'sync_level': 'word',
        'lines': [
          {
            'id': 'lead',
            'agent': 'v1',
            'role': 'lead',
            't': 12.4,
            'end': 15.2,
            'text': 'Magic flowers',
            'words': [
              {'text': 'Ma', 't': 12.4, 'end': 12.8, 'group': 0},
              {'text': 'gic', 't': 12.8, 'end': 13.5, 'group': 0},
              {'text': 'flowers', 't': 13.5, 'end': 15.2},
            ],
          },
          {
            'id': 'back',
            'parent': 'lead',
            'agent': 'v2',
            'role': 'background',
            't': 13.0,
            'end': 16.0,
            'text': '(ooh)',
          },
        ],
      };
      final data = MusicLyricsData.fromJson(input);
      expect(data.synced, isTrue);
      expect(data.lines, input['lines']);
      expect(data.syncLevel, 'word');
      expect(jsonDecode(jsonEncode(data.toJson()))['lines'], input['lines']);
    },
  );
  test('Le LRC par phrase ne reçoit aucun mot ni horaire inventé', () {
    final data = MusicLyricsData.fromJson({
      'lrc': '[00:01.20]Longue phrase\n[00:05.60]Une autre phrase',
    });
    expect(data.synced, isTrue);
    expect(data.lines, isEmpty);
    expect(data.toJson().containsKey('words'), isFalse);
  });
  test(
    'Paroles simples et texte ressemblant à du HTML restent du texte non synchronisé',
    () {
      final data = MusicLyricsData.fromJson({
        'synced': false,
        'plain': '<script>bad()</script>\nSans repère',
      });
      expect(data.synced, isFalse);
      expect(data.plain, contains('<script>'));
      expect(data.lines, isEmpty);
    },
  );
  test('Un doublon de voix ne supprime pas les voix réellement distinctes', () {
    final data = MusicLyricsData.fromJson({
      'lines': [
        {'id': 'one', 'agent': 'v1', 'text': 'Oh', 't': 1.0},
        {'id': 'two', 'agent': 'v2', 'text': 'Oh', 't': 1.0},
      ],
    });
    expect(data.lines.length, 2);
  });
  test(
    'Les données non finies ou hors format ne passent pas dans le pont JavaScript',
    () {
      final data = MusicLyricsData.fromJson({
        'lines': [
          null,
          {'text': 5},
          {
            'text': 'Parole',
            't': double.nan,
            'end': double.infinity,
            'words': [
              {'text': 'Parole', 't': double.nan},
            ],
          },
        ],
      });
      expect(data.synced, isFalse);
      expect(data.lines.single, {'text': 'Parole'});
      expect(() => jsonEncode(data.toJson()), returnsNormally);
    },
  );
  test(
    'La préparation locale reste explicite et la nouvelle demande est bornée',
    () {
      final data = MusicLyricsData.fromJson({
        'plain': 'Texte déjà disponible',
        'synced': false,
        'estimated': true,
        'alignment_pending': true,
        'alignment_status': {'state': 'running', 'retry_after': 300},
      });
      expect(data.pending, isTrue);
      expect(data.estimated, isTrue);
      expect(data.retryAfter, 30);
      expect(data.plain, isNotEmpty);
      expect(
        MusicLyricsData.fromJson({
          'alignment_status': {
            'state': 'done',
            'completed': true,
            'retry_after': 5,
          },
        }).pending,
        isFalse,
      );
    },
  );
  test('Les lignes et mots démesurés sont bornés sans interpolation', () {
    final data = MusicLyricsData.fromJson({
      'lines': [
        {
          'text': 'a' * 6000,
          't': 1,
          'words': List.generate(301, (i) => {'text': 'a', 't': i}),
        },
      ],
    });
    expect(data.lines.single['text'].length, 5000);
    expect(data.lines.single.containsKey('words'), isFalse);
  });
  test('Une notification de l’ancienne chanson ne pilote pas la nouvelle', () {
    expect(
      MusicLyricsAction.parse(
        jsonEncode({'action': 'next', 'id': 'old'}),
        'new',
        120,
      ),
      isNull,
    );
    expect(
      MusicLyricsAction.parse(
        jsonEncode({'action': 'next', 'id': 'new'}),
        'new',
        120,
      )?.action,
      'next',
    );
  });
  test(
    'Les seeks sont contrôlés et n’acceptent ni code ni position hors durée',
    () {
      String seek(dynamic time) =>
          jsonEncode({'action': 'seek', 'id': 'a', 'time': time});
      expect(MusicLyricsAction.parse(seek(35.25), 'a', 120)?.time, 35.25);
      for (final time in [-1, 121, 'eval(1)', null]) {
        expect(MusicLyricsAction.parse(seek(time), 'a', 120), isNull);
      }
      expect(MusicLyricsAction.parse(seek(0), 'a', 0), isNull);
      expect(
        MusicLyricsAction.parse('{"action":"eval","id":"a"}', 'a', 120),
        isNull,
      );
      expect(MusicLyricsAction.parse('x' * 2100, 'a', 120), isNull);
    },
  );
}
