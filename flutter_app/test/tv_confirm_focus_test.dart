import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault/src/theme.dart';
import 'package:cinevault/src/responsive.dart' show DeviceProfile;
import 'package:cinevault/src/design/cv_feedback.dart';
import 'package:cinevault/src/design/cv_tv_focus.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Confirmation TV : Annuler a le focus dès l’ouverture', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('cinevault/device'), (_) async => {'isTv': true, 'touchscreen': false, 'lowRam': false});
    await DeviceProfile.load();
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final opener = FocusNode(debugLabel: 'opener');
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(theme: cvTheme(format: CvFormat.tv),
      builder: (_, c) => CvTvFocusActions(enabled: true, child: c!),
      home: Scaffold(body: Builder(builder: (c) { ctx = c; return Focus(focusNode: opener, autofocus: true, child: const SizedBox()); }))));
    await tester.pumpAndSettle();
    expect(opener.hasPrimaryFocus, isTrue);
    final done = CvConfirm.show(ctx, title: 'Quitter CinéVault ?', confirmLabel: 'Quitter', destructive: false);
    await tester.pumpAndSettle();
    String label = '';
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
      final w = e.widget;
      if (w is Semantics && w.properties.label != null) { label = w.properties.label!; return false; }
      return true;
    });
    expect(tester.takeException(), isNull);
    expect(label, 'Annuler', reason: 'focus = ${FocusManager.instance.primaryFocus}');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select); await tester.pumpAndSettle();
    expect(await done, isTrue);
    opener.dispose();
  });
}
