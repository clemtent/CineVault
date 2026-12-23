import 'dart:ui' show SemanticsAction;

import 'package:cinevault_server/regie_masthead.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Identité du serveur et commandes clavier en mode natif', (
    tester,
  ) async {
    _viewport(tester, const Size(1200, 800));
    const channel = MethodChannel('window_manager');
    final windowCalls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      windowCalls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var opens = 0;
    var toggles = 0;
    await tester.pumpWidget(
      _screen(
        native: true,
        onOpen: () => opens++,
        onToggleMaximized: () => toggles++,
      ),
    );

    expect(find.text('CinéVault'), findsOneWidget);
    expect(find.text('Serveur salon'), findsOneWidget);
    expect(find.text('En ligne'), findsOneWidget);
    expect(find.text('· Port 5174'), findsOneWidget);
    for (final label in ['Réduire', 'Agrandir', 'Fermer la console']) {
      expect(find.byTooltip(label), findsOneWidget);
      final button = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == label,
      );
      expect(tester.widget<IconButton>(button).onPressed, isNotNull);
      final data = tester.getSemantics(button).getSemanticsData();
      expect(data.tooltip, label);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
    }

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(opens, 1);
    // Le menu serveur puis Réduire précèdent Agrandir dans l’ordre de tabulation.
    for (var step = 0; step < 3; step++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(toggles, 1);
    expect(windowCalls, isEmpty);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(_screen(native: true, maximized: true));
    expect(find.byTooltip('Rétablir'), findsOneWidget);
    expect(find.byTooltip('Agrandir'), findsNothing);
  });

  testWidgets('Sur une fenêtre compacte, le nom long et les actions tiennent', (
    tester,
  ) async {
    _viewport(tester, const Size(500, 660));
    final longName = List.filled(
      8,
      'Médiathèque du serveur familial',
    ).join(' ');
    var opens = 0;
    await tester.pumpWidget(
      _screen(native: true, serverName: longName, onOpen: () => opens++),
    );
    expect(
      tester.widget<Text>(find.text(longName)).overflow,
      TextOverflow.ellipsis,
    );
    expect(find.text('En ligne'), findsOneWidget);
    expect(find.text('· Port 5174'), findsNothing);
    expect(find.byTooltip('Agrandir'), findsOneWidget);
    await tester.tap(find.byTooltip('Ouvrir CinéVault'));
    expect(opens, 1);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(_screen(serverName: longName));
    for (final label in [
      'Réduire',
      'Agrandir',
      'Rétablir',
      'Fermer la console',
    ]) {
      expect(find.byTooltip(label), findsNothing);
    }
    expect(find.byTooltip('Ouvrir CinéVault'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Horloge locale et commande plein écran à 500 px', (
    tester,
  ) async {
    _viewport(tester, const Size(500, 660));
    var toggles = 0;
    await tester.pumpWidget(
      _screen(native: true, onToggleFullscreen: () => toggles++),
    );
    expect(find.byKey(const ValueKey('regie-clock')), findsOneWidget);
    expect(find.textContaining(RegExp(r'^\d{2}:\d{2}$')), findsOneWidget);
    await tester.tap(find.byTooltip('Plein écran (F11)'));
    expect(toggles, 1);
    await tester.pumpWidget(
      _screen(
        native: true,
        fullscreen: true,
        onToggleFullscreen: () => toggles++,
      ),
    );
    expect(find.byTooltip('Agrandir'), findsNothing);
    expect(find.byTooltip('Réduire'), findsNothing);
    await tester.tap(find.byTooltip('Quitter le plein écran (Échap)'));
    expect(toggles, 2);
    expect(tester.takeException(), isNull);
  });
}

Widget _screen({
  String serverName = 'Serveur salon',
  bool native = false,
  bool maximized = false,
  bool fullscreen = false,
  VoidCallback? onOpen,
  VoidCallback? onToggleMaximized,
  VoidCallback? onToggleFullscreen,
}) => MaterialApp(
  home: Scaffold(
    body: RegieMasthead(
      serverName: serverName,
      status: 'En ligne',
      statusColor: Colors.green,
      port: 5174,
      onOpen: onOpen ?? () {},
      serverActions: IconButton(
        tooltip: 'Actions du serveur',
        onPressed: () {},
        icon: const Icon(Icons.more_horiz),
      ),
      native: native,
      maximized: maximized,
      fullscreen: fullscreen,
      onToggleMaximized: onToggleMaximized ?? () {},
      onToggleFullscreen: onToggleFullscreen,
    ),
  ),
);

void _viewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}
