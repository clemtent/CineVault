import 'package:cinevault_server/request_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {

  testWidgets('Request metadata, independent status actions and title copies', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 730);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final copied = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final updates = <String>[];
    final notes = <String>[];

    await tester.pumpWidget(
      _screen(
        RequestCard(
          request: const {
            'id': 1,
            'title': 'Le mystère du vieux phare au bout de l’île',
            'original_title': 'Secrets of the Lighthouse',
            'media_type': 'tv',
            'year': 2024,
            'season': 2,
            'episode': 3,
            'username': 'Sam',
            'status': 'pending',
            'in_library': true,
            'admin_note': 'Message existant',
            'poster_path': 'https://example.invalid/affiche.jpg',
          },
          onStatus: updates.add,
          onSaveNote: notes.add,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(Image), findsNothing);
    expect(find.text('Dans la bibliothèque'), findsOneWidget);
    expect(find.text('Demandé par Sam'), findsOneWidget);
    expect(find.text('2024'), findsOneWidget);
    expect(find.text('Saison 2'), findsOneWidget);
    expect(find.text('Épisode 3'), findsOneWidget);
    expect(
      find.text('Titre original · Secrets of the Lighthouse'),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Copier un titre'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copier le titre demandé'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Copier un titre'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copier le titre original'));
    await tester.pumpAndSettle();
    expect(copied, [
      'Le mystère du vieux phare au bout de l’île 2024 S02E03',
      'Secrets of the Lighthouse 2024 S02E03',
    ]);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Accepter'));
    await tester.tap(find.text('Marquer ajoutée'));
    expect(updates, ['accepted', 'added']);
    await tester.tap(find.text('Modifier la note'));
    await tester.pumpAndSettle();
    expect(find.text('Message existant'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Disponibilité vérifiée');
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(notes, ['Disponibilité vérifiée']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'A TMDB image failure leaves the poster space and request intact',
    (tester) async {
      await tester.pumpWidget(
        _screen(
          RequestCard(
            request: const {'title': 'Fiction', 'poster_path': '/q1w2e3.jpg'},
            onStatus: (_) {},
            onSaveNote: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final image = tester.widget<Image>(find.byType(Image));
      final provider =
          (image.image as ResizeImage).imageProvider as NetworkImage;
      expect(provider.url, 'https://image.tmdb.org/t/p/w185/q1w2e3.jpg');
      expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
      expect(find.text('Fiction'), findsOneWidget);
      expect(find.text('Bibliothèque non vérifiée'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

}

Widget _screen(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

