import 'dart:convert';
import 'dart:io';

import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/live_playback.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Les actions du fichier ciblent la lecture affichée', (
    tester,
  ) async {
    final c = _FileController()
      ..online = true
      ..snapshot = {'playing_files_supported': true};
    addTearDown(c.dispose);
    const device = {
      'device': 'player-1',
      'state': 'playing',
      'now': {
        'title': 'Piste démo',
        'kind': 'music',
        'file_available': true,
        'file_key': 'key-for-this-track',
      },
    };
    Widget screen(double width) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: LivePlaybackCard(controller: c, device: device),
          ),
        ),
      ),
    );
    await tester.pumpWidget(screen(600));
    await tester.tap(find.text('Voir le fichier'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(screen(248));
    await tester.tap(find.byTooltip('Actions du fichier'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ouvrir le dossier'));
    await tester.pumpAndSettle();
    expect(c.opens, [
      ('player-1', 'key-for-this-track', false),
      ('player-1', 'key-for-this-track', true),
    ]);
    expect(tester.takeException(), isNull);
  });

  test(
    'Artwork reste sur le port local avec une route et un format autorisés',
    () {
      final cover = playbackArtworkUri(
        '/api/music/cover/0987654321abcdef',
        5174,
      );
      expect(
        cover.toString(),
        'http://127.0.0.1:5174/api/music/cover/0987654321abcdef',
      );
      final poster = playbackArtworkUri(
        '/api/image?path=%2Fposter.jpg&size=original',
        5174,
      );
      expect(poster?.queryParameters, {'path': '/poster.jpg', 'size': 'w185'});
      final tvMaze = Uri(
        queryParameters: {
          'path':
              'https://static.tvmaze.com/uploads/images/medium_portrait/21/42.jpg',
        },
      );
      expect(playbackArtworkUri('/api/image?${tvMaze.query}', 5174), isNotNull);
      for (final invalid in [
        'https://example.invalid/api/music/cover/id',
        '//example.invalid/api/music/cover/id',
        '/api/music/cover/id?token=opaque',
        '/api/image?path=https%3A%2F%2Fexample.invalid%2Fphoto.jpg',
        '/api/image?path=%2Fstatic%2Fuploads%2Fimage.jpg',
      ]) {
        expect(playbackArtworkUri(invalid, 5174), isNull, reason: invalid);
      }
    },
  );

  test(
    'Le filtre écarte les lectures terminées et les appareils silencieux',
    () {
      const timestamp = 1000;
      final sessions = currentPlaybacks({
        'ts': timestamp,
        'devices': [
          for (final (state, seen) in [
            ('playing', 988),
            ('buffering', 998),
            ('idle', 999),
            ('paused', 900),
          ])
            {
              'device': state,
              'state': state,
              'last_seen': seen,
              'now': {'title': 'Titre'},
            },
        ],
      });
      expect(sessions.map((session) => session['device']), [
        'playing',
        'buffering',
      ]);
    },
  );

  testWidgets(
    'La carte affiche la pochette HTTP, le compte et la progression à largeur réduite',
    (tester) async {
      final received = <String>[];
      final previous = HttpOverrides.current;
      HttpOverrides.global = _ActualHttp();
      addTearDown(() => HttpOverrides.global = previous);
      final server = await tester.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      addTearDown(() => server!.close(force: true));
      final image = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j8ZkAAAAASUVORK5CYII=',
      );
      final sent = await tester.runAsync(() async {
        server!.listen((request) async {
          received.add(request.uri.path);
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.add(image);
          await request.response.close();
        });
        return server.port;
      });
      final c = ServerController()
        ..online = true
        ..snapshot = {'port': sent};
      addTearDown(c.dispose);
      const now = {
        'title': 'Dernier quai et une longue traversée',
        'kind': 'music',
        'artist': 'Les Rives',
        'duration': 210,
        'position': 105,
        'artwork_url': '/api/music/cover/0987654321abcdef',
      };
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 244,
                  child: LivePlaybackCard(
                    controller: c,
                    device: const {
                      'display_name': 'Camille Roy',
                      'username': 'camille',
                      'name': 'Application Windows',
                      'state': 'playing',
                      'now': now,
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        for (var attempt = 0; attempt < 50; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
          if (find.byType(Image).evaluate().isNotEmpty) break;
        }
      });
      await tester.pumpAndSettle();
      expect(find.text('Camille Roy'), findsOneWidget);
      expect(find.text('Application Windows'), findsOneWidget);
      expect(find.text('En écoute'), findsOneWidget);
      expect(find.text('1:45 / 3:30'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(received, ['/api/music/cover/0987654321abcdef']);
      expect(tester.takeException(), isNull);
    },
  );
}

class _ActualHttp extends HttpOverrides {}

class _FileController extends ServerController {
  final opens = <(String, String, bool)>[];

  @override
  Future<void> openPlayingFile({
    required String device,
    required String fileKey,
    required bool directory,
  }) async {
    opens.add((device, fileKey, directory));
  }
}
