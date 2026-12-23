import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cinevault_server/account_avatar.dart';
import 'package:cinevault_server/controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _firstPath = '/static/uploads/avatars/avatar_7_100.png';
const _secondPath = '/static/uploads/avatars/avatar_7_101.png';
const _redirectPath = '/static/uploads/avatars/avatar_7_102.png';

final _firstPhoto = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNQSJ74HwADzwIU4QxTvwAAAABJRU5ErkJggg==',
);
final _secondPhoto = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOY5BvwHwAE0wIvmSAiQgAAAABJRU5ErkJggg==',
);

Widget _profile(ServerController controller, {String? avatarUrl}) =>
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: AccountAvatar(
            controller: controller,
            account: {
              'id': 7,
              'display_name': 'Camille Roy',
              'username': 'camille',
              if (avatarUrl != null) 'avatar_url': avatarUrl,
            },
            size: 48,
          ),
        ),
      ),
    );

void main() {
  testWidgets('Affiche les initiales et ignore les adresses externes', (
    tester,
  ) async {
    final controller = ServerController()..online = true;
    addTearDown(controller.dispose);
    var clientsCreated = 0;

    await HttpOverrides.runZoned(
      () async {
        await tester.pumpWidget(_profile(controller));
        expect(find.text('CR'), findsOneWidget);
        expect(find.byType(Image), findsNothing);

        await tester.pumpWidget(
          _profile(controller, avatarUrl: 'https://example.invalid$_firstPath'),
        );
        await tester.pumpAndSettle();
        expect(find.text('CR'), findsOneWidget);
        expect(find.byType(Image), findsNothing);
      },
      createHttpClient: (_) {
        clientsCreated++;
        throw StateError('Une adresse externe est interdite dans ce test.');
      },
    );
    expect(clientsCreated, 0);
  });

  testWidgets(
    'Charge la photo locale et la renouvelle quand le chemin change',
    (tester) async {
      final controller = ServerController()..online = true;
      addTearDown(controller.dispose);
      final requests = <Uri>[];

      await tester.runAsync(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        controller.config = {'port': 1};
        controller.snapshot = {'port': server.port};
        server.listen((request) async {
          requests.add(request.requestedUri);
          final response = request.response;
          if (request.uri.path == _redirectPath) {
            response.statusCode = HttpStatus.found;
            response.headers.set(HttpHeaders.locationHeader, _firstPath);
          } else {
            final photo = request.uri.path == _firstPath
                ? _firstPhoto
                : _secondPhoto;
            response.headers.contentType = ContentType('image', 'png');
            response.contentLength = photo.length;
            response.add(photo);
          }
          await response.close();
        });

        try {
          await HttpOverrides.runZoned(() async {
            Future<Uint8List?> load(String path) async {
              await tester.pumpWidget(_profile(controller, avatarUrl: path));
              final photo = tester.widget<FutureBuilder<Uint8List?>>(
                find.byWidgetPredicate(
                  (widget) => widget is FutureBuilder<Uint8List?>,
                ),
              );
              final result = await photo.future!.timeout(
                const Duration(seconds: 5),
              );
              await tester.pump();
              return result;
            }

            for (final (path, expected) in [
              (_firstPath, _firstPhoto),
              (_secondPath, _secondPhoto),
            ]) {
              expect(await load(path), expected);
              final avatar = find.byType(Image);
              expect(avatar, findsOneWidget);
              Object? decodeError;
              await precacheImage(
                tester.widget<Image>(avatar).image,
                tester.element(avatar),
                onError: (error, _) => decodeError = error,
              ).timeout(const Duration(seconds: 5));
              expect(decodeError, isNull);
              expect(find.text('CR'), findsNothing);
            }

            expect(await load(_redirectPath), isNull);
            expect(find.text('CR'), findsOneWidget);
            expect(find.byType(Image), findsNothing);
          }, createHttpClient: _ActualHttpOverrides().createHttpClient);
          expect(requests.map((request) => request.path), [
            _firstPath,
            _secondPath,
            _redirectPath,
          ]);
          expect(
            requests.map((request) => request.host),
            everyElement('127.0.0.1'),
          );
          expect(
            requests.map((request) => request.port),
            everyElement(server.port),
          );
        } finally {
          await server.close(force: true);
        }
      });
      expect(tester.takeException(), isNull);
    },
  );
}

class _ActualHttpOverrides extends HttpOverrides {}
