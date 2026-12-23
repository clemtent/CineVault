import 'dart:io';

import 'package:cinevault_server/account_views.dart';
import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() async {
    final font = File(r'C:\Windows\Fonts\segoeui.ttf');
    if (!await font.exists()) return;
    final loader = FontLoader('Segoe UI');
    loader.addFont(
      font.readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
    );
    await loader.load();
  });

  testWidgets('Régie initialise le premier administrateur', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 660);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final controller = ServerController(demo: true, demoFresh: true);
    addTearDown(controller.dispose);
    await tester.pumpWidget(ConsoleApp(controller: controller));
    await tester.pumpAndSettle();
    expect(find.text('Ton compte administrateur'), findsOneWidget);
    expect(find.byType(FilterChip), findsNothing);
    expect(find.text('Créer un compte'), findsNothing);

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Alex Roy');
    await tester.enterText(fields.at(1), 'alex.roy');
    await tester.enterText(fields.at(2), 'exemple123');
    await tester.enterText(fields.at(3), 'invalide123');
    final submit = find.text('Créer le premier administrateur');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(
      find.text('Les mots de passe doivent être identiques.'),
      findsOneWidget,
    );
    expect(controller.accountSummaries, isEmpty);

    await tester.enterText(fields.at(3), 'exemple123');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(controller.ownerSetupRequired, isFalse);
    final owner = controller.accountSummaries.single;
    expect(owner['username'], 'alex.roy');
    expect(owner['role'], 'admin');
    expect(object(owner['library_access']).values, everyElement(isTrue));
    expect(
      find.text('Administrateur de démonstration créé pour Alex Roy.'),
      findsOneWidget,
    );
    expect(find.text('Créer un compte'), findsOneWidget);
    expect(find.text('Ton compte administrateur'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Régie crée un membre et modifie ses accès', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 660);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final controller = ServerController(demo: true);
    addTearDown(controller.dispose);
    await controller.initialize();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AccountsView(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Camille Roy'), findsWidgets);
    expect(find.text('Modifier les accès'), findsNothing);

    await tester.tap(find.text('Créer un compte'));
    await tester.pumpAndSettle();
    final inputs = find.byType(TextFormField);
    await tester.enterText(inputs.at(0), 'Alex Roy');
    await tester.enterText(inputs.at(1), 'alex.roy');
    await tester.enterText(inputs.at(2), 'exemple123');

    Finder permission(String label) => find.widgetWithText(FilterChip, label);

    final privateLibrary = permission('Autres médias');
    expect(tester.widget<FilterChip>(privateLibrary).selected, isFalse);
    await tester.tap(permission('Séries'));
    await tester.ensureVisible(find.text('Créer le compte'));
    await tester.tap(find.text('Créer le compte'));
    await tester.pumpAndSettle();

    expect(
      find.text('Compte de démonstration créé pour Alex Roy.'),
      findsOneWidget,
    );
    final account = controller.accountSummaries.singleWhere(
      (account) => account['username'] == 'alex.roy',
    );
    expect(account['role'], 'member');
    final permissions = object(account['library_access']);
    expect(permissions['movies'], isTrue);
    expect(permissions['series'], isFalse);
    expect(permissions['other'], isFalse);

    await tester.tap(find.text('Modifier les accès'));
    await tester.pumpAndSettle();
    await tester.tap(permission('Séries'));
    await tester.tap(find.text('Enregistrer les accès'));
    await tester.pumpAndSettle();

    expect(find.text('Accès enregistrés pour Alex Roy.'), findsOneWidget);
    final edited = controller.accountSummaries.singleWhere(
      (account) => account['username'] == 'alex.roy',
    );
    expect(object(edited['library_access'])['series'], isTrue);
    expect(object(edited['library_access'])['other'], isFalse);
    expect(tester.takeException(), isNull);
  });
}
