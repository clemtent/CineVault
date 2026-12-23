import 'package:cinevault_server/account_views.dart';
import 'package:cinevault_server/controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> showAccounts(
    WidgetTester tester,
    ServerController controller, {
    Size size = const Size(960, 660),
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await controller.initialize();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AccountsView(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('La suppression est réservée aux membres et confirmée', (
    tester,
  ) async {
    final controller = ServerController(demo: true);
    await showAccounts(tester, controller);
    final remove = find.text('Supprimer le membre');
    expect(remove, findsNothing);

    await tester.tap(find.widgetWithText(ListTile, 'Malik Roy'));
    await tester.pumpAndSettle();
    expect(find.text('Autorisé'), findsWidgets);
    expect(find.text('Bloqué'), findsWidgets);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(
        of: dialog,
        matching: find.textContaining('Malik Roy (@malik)'),
      ),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(of: dialog, matching: find.text('Annuler')),
    );
    await tester.pumpAndSettle();
    expect(
      controller.accountSummaries.map((account) => account['username']),
      contains('malik'),
    );

    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: dialog, matching: find.text('Supprimer')),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Malik Roy'), findsNothing);
    expect(find.text('Compte supprimé pour Malik Roy.'), findsOneWidget);
    expect(find.text('Noémie Roy'), findsNWidgets(2));
    expect(
      controller.accountSummaries.map((account) => account['username']),
      unorderedEquals(['camille', 'noemie']),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'La fiche explique comment activer la suppression sur un ancien serveur',
    (tester) async {
      await showAccounts(tester, _LegacyAccounts(), size: const Size(420, 740));
      await tester.tap(find.widgetWithText(ListTile, 'Malik Roy'));
      await tester.pumpAndSettle();
      final remove = find.ancestor(
        of: find.text('Supprimer le membre'),
        matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
      );
      expect(tester.widget<OutlinedButton>(remove).onPressed, isNull);
      expect(find.textContaining('Redémarre le serveur'), findsOneWidget);
      expect(find.text('2 sur 6 autorisées'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [const Size(1160, 660), const Size(420, 740)]) {
    testWidgets('Le foyer défile sur une seule page à ${size.width} px', (
      tester,
    ) async {
      await showAccounts(tester, _LargerHousehold(), size: size);
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(find.byType(ListView), findsNothing);

      final member = find.widgetWithText(ListTile, 'Membre 11');
      await tester.ensureVisible(member);
      await tester.tap(member);
      await tester.pumpAndSettle();

      expect(find.text('Supprimer le membre').hitTestable(), findsOneWidget);
      expect(find.text('@membre11'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }
}

class _LegacyAccounts extends ServerController {
  _LegacyAccounts() : super(demo: true);

  @override
  bool get memberDeletionSupported => false;
}

class _LargerHousehold extends ServerController {
  _LargerHousehold() : super(demo: true);

  @override
  Future<void> initialize() async {
    await super.initialize();
    accountSummaries = [
      ...accountSummaries,
      for (var index = 4; index <= 11; index++)
        {
          'id': index,
          'display_name': 'Membre $index',
          'username': 'membre$index',
          'role': 'member',
        },
    ];
  }
}
