// Captures d'écran ANGLAISES de Régie (page GitHub), avec les fausses données de démo.
// Ignoré par défaut ; pour les produire :
//   set CV_SHOTS=1
//   set CV_SHOTS_DIR=<dossier de sortie>   (défaut : build\captures-en)
//   C:\flutter\bin\flutter test test\screenshots_en_test.dart
@Tags(['screenshots'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/i18n.dart';
import 'package:cinevault_server/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _enabled = Platform.environment['CV_SHOTS'] == '1';

Future<void> _loadFont(String family, List<String> files) async {
  final loader = FontLoader(family);
  var any = false;
  for (final path in files) {
    final file = File(path);
    if (!file.existsSync()) continue;
    any = true;
    loader.addFont(file.readAsBytes().then(ByteData.sublistView));
  }
  if (any) await loader.load();
}

void main() {
  setUpAll(() async {
    if (!_enabled) return;
    const fonts = r'C:\Windows\Fonts';
    await _loadFont('Segoe UI', [
      '$fonts\\segoeuil.ttf',
      '$fonts\\segoeuisl.ttf',
      '$fonts\\segoeui.ttf',
      '$fonts\\seguisb.ttf',
      '$fonts\\segoeuib.ttf',
      '$fonts\\seguibl.ttf',
    ]);
    await _loadFont('MaterialIcons', [
      r'C:\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf',
    ]);
  });

  tearDown(() => RegieLang.debugSet('fr'));

  testWidgets('Captures anglaises des vues principales', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final out = Directory(
      Platform.environment['CV_SHOTS_DIR'] ?? 'build/captures-en',
    );
    await out.create(recursive: true);

    RegieLang.debugSet('en');
    final c = ServerController(demo: true);
    addTearDown(c.dispose);
    final key = GlobalKey();

    Future<void> capture(String name) async {
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        await File(
          '${out.path}${Platform.pathSeparator}regie-$name.png',
        ).writeAsBytes(png!.buffer.asUint8List());
      });
    }

    Future<void> open(int page) async {
      await tester.tap(find.byKey(ValueKey('nav-$page')));
      await tester.pumpAndSettle();
      // Laisse les chargements de démo (comptes, bibliothèques, journal) se terminer.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(
      RepaintBoundary(key: key, child: ConsoleApp(controller: c)),
    );
    await tester.pumpAndSettle();
    await capture('dashboard');

    const pages = {
      'live': 1,
      'performance': 3,
      'journal': 5,
      'settings': 6,
      'libraries': 7,
      'requests': 8,
      'accounts': 10,
    };
    for (final MapEntry(key: name, value: page) in pages.entries) {
      await open(page);
      await capture(name);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }, skip: !_enabled);
}
