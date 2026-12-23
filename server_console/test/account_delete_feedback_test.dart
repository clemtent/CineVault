import 'dart:async';
import 'dart:io';

import 'package:cinevault_server/account_views.dart';
import 'package:cinevault_server/controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (error, message) in <(Object, String)>[
    (
      ConsoleRequestError(
        'Les comptes sont temporairement indisponibles.',
        HttpStatus.serviceUnavailable,
      ),
      'Les comptes sont temporairement indisponibles.',
    ),
    (
      TimeoutException('Diagnostic de test'),
      'Le serveur a mis trop de temps à confirmer la suppression. Actualise les comptes avant de réessayer.',
    ),
    (
      ConsoleRequestError('Diagnostic de test', HttpStatus.internalServerError),
      'Le serveur a rencontré une erreur pendant la suppression. Actualise les comptes avant de réessayer.',
    ),
  ]) {
    testWidgets('La fiche garde le membre sélectionné après l’échec $message', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 660);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final controller = _FailingDeleteController(error);
      addTearDown(controller.dispose);
      await controller.initialize();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: AccountsView(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Malik Roy'));
      await tester.pumpAndSettle();
      final remove = find.text('Supprimer le membre');
      await tester.tap(remove);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Supprimer'),
        ),
      );
      await tester.pumpAndSettle();

      expect(controller.attemptedMember, (2, 'malik'));
      expect(controller.accountSummaries, hasLength(3));
      expect(find.text('Malik Roy'), findsNWidgets(2));
      final feedback = find.text(message);
      expect(feedback, findsOneWidget);
      expect(
        tester.getTopLeft(feedback).dy,
        greaterThan(tester.getBottomLeft(remove).dy),
      );
      expect(find.text('Diagnostic de test'), findsNothing);

      await tester.tap(find.widgetWithText(ListTile, 'Noémie Roy'));
      await tester.pumpAndSettle();
      expect(feedback, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}

class _FailingDeleteController extends ServerController {
  _FailingDeleteController(this.deletionFailure) : super(demo: true);

  final Object deletionFailure;
  (int, String)? attemptedMember;

  @override
  Future<void> deleteMember({required int id, required String username}) async {
    attemptedMember = (id, username);
    throw deletionFailure;
  }
}
