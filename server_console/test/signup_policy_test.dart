import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/signup_policy_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Le choix en vigueur est lu puis enregistré', (tester) async {
    final controller = _Signup();
    addTearDown(controller.dispose);
    await _open(tester, controller);
    expect(_selected(tester), 'home');

    await tester.tap(find.byKey(const ValueKey('signup-policy-invite')));
    await tester.pumpAndSettle();
    expect(controller.saved, ['invite']);
    expect(_selected(tester), 'invite');
  });

  testWidgets('Un enregistrement refusé garde l’ancien choix', (tester) async {
    final controller = _Signup()..fail = true;
    addTearDown(controller.dispose);
    await _open(tester, controller);
    expect(find.text('Réessayer'), findsOneWidget);

    controller.fail = false;
    await tester.tap(find.text('Réessayer'));
    await tester.pumpAndSettle();
    expect(_selected(tester), 'home');

    controller.fail = true;
    await tester.tap(find.byKey(const ValueKey('signup-policy-open')));
    await tester.pumpAndSettle();
    expect(_selected(tester), 'home');
    expect(
      find.text('Impossible de joindre le réglage des comptes.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sans serveur à jour, aucun choix n’est offert', (tester) async {
    final controller = _Signup()..supported = false;
    addTearDown(controller.dispose);
    await _open(tester, controller);
    expect(find.byType(RadioListTile<String>), findsNothing);
    expect(
      find.text('Le serveur doit charger la mise à jour pour offrir ce réglage.'),
      findsOneWidget,
    );
  });
}

Future<void> _open(WidgetTester tester, ServerController controller) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SignupPolicySettings(controller: controller),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

String? _selected(WidgetTester tester) =>
    tester.widget<RadioGroup<String>>(find.byType(RadioGroup<String>)).groupValue;

class _Signup extends ServerController {
  _Signup() {
    online = true;
  }

  bool supported = true, fail = false;
  String policy = 'home';
  final saved = <String>[];

  @override
  bool get signupPolicySupported => supported;

  @override
  Future<String> loadSignupPolicy() async =>
      fail ? throw StateError('hors ligne') : policy;

  @override
  Future<String> saveSignupPolicy(String value) async {
    if (fail) throw StateError('refusé');
    saved.add(value);
    return policy = value;
  }
}
