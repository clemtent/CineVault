import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cinevault_server/account_avatar_picker.dart';
import 'package:cinevault_server/controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Une photo est redimensionnée et vérifiée avant l’envoi', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final bytes = await _png(1024, 512);
      final normalized = await prepareAccountAvatar(bytes);
      expect(normalized.length, lessThanOrEqualTo(maxAvatarUploadBytes));
      final buffer = await ui.ImmutableBuffer.fromUint8List(normalized);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      expect(descriptor.width, 512);
      expect(descriptor.height, 256);
      descriptor.dispose();
      buffer.dispose();
      await expectLater(
        prepareAccountAvatar(Uint8List.fromList([1, 2, 3])),
        throwsFormatException,
      );
    });
  });

  testWidgets('L’aperçu suit les initiales, la couleur et la photo choisie', (
    tester,
  ) async {
    final photo = await tester.runAsync(() => _png(40, 30));
    final controller = ServerController(demo: true);
    addTearDown(controller.dispose);
    var draft = const AccountAvatarDraft();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 290,
              child: StatefulBuilder(
                builder: (context, setState) => AccountAvatarPicker(
                  controller: controller,
                  displayName: 'Alex Roy',
                  username: 'alex.roy',
                  value: draft,
                  onChanged: (value) => setState(() => draft = value),
                  enabled: true,
                  pickImage: () async => photo,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('AR'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('account-avatar-color-#9AB7D2')),
    );
    await tester.pumpAndSettle();
    expect(draft.color, '#9AB7D2');
    await tester.tap(find.byKey(const ValueKey('account-pick-avatar')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('account-avatar-preview')),
      findsOneWidget,
    );
    expect(draft.image, photo);
    await tester.tap(find.text('Retirer'));
    await tester.pumpAndSettle();
    expect(find.text('AR'), findsOneWidget);
    expect(draft.color, '#9AB7D2');
    expect(draft.image, isNull);
    expect(tester.takeException(), isNull);
  });
}

Future<Uint8List> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = Colors.blueGrey,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
}
