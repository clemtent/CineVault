import 'dart:ui' show PointerDeviceKind;

import 'package:cinevault/src/design/cv_track_transition.dart';
import 'package:cinevault/src/music_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child, {bool reduced = false}) => MaterialApp(
  builder: (context, content) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
    child: content!,
  ),
  home: Scaffold(
    body: Center(child: SizedBox(width: 220, child: child)),
  ),
);

Widget _track(String title, {bool forward = true}) =>
    CvTrackTransition(trackId: title, forward: forward, child: Text(title));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'La composition entre du côté demandé puis retire le titre sortant',
    (tester) async {
      await tester.pumpWidget(_host(_track('A')));
      final start = tester.getTopLeft(find.text('A')).dx;
      await tester.pumpWidget(_host(_track('B')));
      expect(tester.getTopLeft(find.text('B')).dx, greaterThan(start));
      await tester.pump(const Duration(milliseconds: 35));
      expect(tester.getTopLeft(find.text('A')).dx, lessThan(start));
      await tester.pumpAndSettle();
      expect(find.text('A'), findsNothing);
      expect(tester.getTopLeft(find.text('B')).dx, start);

      await tester.pumpWidget(_host(_track('A', forward: false)));
      expect(tester.getTopLeft(find.text('A')).dx, lessThan(start));
      await tester.pump(const Duration(milliseconds: 35));
      expect(tester.getTopLeft(find.text('B')).dx, greaterThan(start));
      await tester.pumpAndSettle();
      expect(find.text('B'), findsNothing);
    },
  );

  testWidgets('Le mouvement réduit affiche directement le titre courant', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_track('A'), reduced: true));
    final start = tester.getTopLeft(find.text('A')).dx;
    await tester.pumpWidget(_host(_track('B'), reduced: true));
    expect(find.text('A'), findsNothing);
    expect(tester.getTopLeft(find.text('B')).dx, start);
  });

  testWidgets(
    'Le survol révèle le titre complet seulement si le texte est tronqué',
    (tester) async {
      const long =
          'Un titre de chanson très long avec de nombreux mots et plusieurs artistes invités';
      await tester.pumpWidget(_host(const CvTrackTitle('Court')));
      expect(find.byType(Tooltip), findsNothing);
      await tester.pumpWidget(_host(const CvTrackTitle(long)));
      expect(
        tester.widget<Text>(find.text(long)).overflow,
        TextOverflow.ellipsis,
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(4, 4));
      await mouse.moveTo(tester.getCenter(find.text(long)));
      await tester.pump(const Duration(milliseconds: 650));
      await tester.pumpAndSettle();
      expect(find.text(long), findsNWidgets(2));
      await mouse.removePointer();
      await tester.pumpAndSettle();
    },
  );

  test(
    'Suivant avance au rebouclage et en aléatoire, précédent recule',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final events = <String, MockStreamHandlerEventSink>{};
      const platform = MethodChannel('xyz.luan/audioplayers');
      const global = MethodChannel('xyz.luan/audioplayers.global');
      messenger.setMockMethodCallHandler(global, (_) async => null);
      messenger.setMockStreamHandler(
        const EventChannel('xyz.luan/audioplayers.global/events'),
        const MockStreamHandler.inline(onListen: _ignoreEvents),
      );
      messenger.setMockMethodCallHandler(platform, (call) async {
        final id = (call.arguments as Map)['playerId'] as String;
        if (call.method == 'create') {
          messenger.setMockStreamHandler(
            EventChannel('xyz.luan/audioplayers/events/$id'),
            MockStreamHandler.inline(onListen: (_, sink) => events[id] = sink),
          );
        }
        if (call.method == 'setSourceUrl') {
          events[id]?.success({'event': 'audio.onPrepared', 'value': true});
        }
        return null;
      });

      final player = MusicController.instance;
      addTearDown(player.stop);
      await player.play([
        {'id': 'a', 'title': 'A', 'local': true, 'local_path': 'a.mp3'},
        {'id': 'b', 'title': 'B', 'local': true, 'local_path': 'b.mp3'},
      ], 1);
      player.repeat = 1;
      await player.next();
      expect((player.track?['id'], player.trackForward), ('a', true));
      await player.next();
      await player.prev();
      expect((player.track?['id'], player.trackForward), ('a', false));
      await player.jumpTo(1);
      player.shuffle = true;
      await player.next();
      expect((player.track?['id'], player.trackForward), ('a', true));
    },
  );
}

void _ignoreEvents(Object? _, MockStreamHandlerEventSink __) {}
