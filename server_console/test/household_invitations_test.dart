import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/household_invitations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('La régie génère un lien, prépare un brouillon et révoque', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 660);
    addTearDown(tester.view.resetPhysicalSize);
    final controller = _Invites();
    addTearDown(controller.dispose);
    await _open(tester, controller);

    final email = find.byKey(const ValueKey('household-invitation-email'));
    final create = find.byKey(const ValueKey('household-invitation-create'));
    await tester.enterText(email, 'adresse-invalide');
    await tester.ensureVisible(create);
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(find.text('Entre une adresse courriel valide.'), findsOneWidget);
    expect(controller.created, isNull);

    await tester.enterText(email, 'alex@exemple.test');
    final duration = find.byKey(const ValueKey('household-invitation-days-7'));
    await tester.ensureVisible(duration);
    await tester.tap(duration);
    final access = find.byKey(
      const ValueKey('household-invitation-access-series'),
    );
    await tester.ensureVisible(access);
    await tester.tap(access);
    await tester.ensureVisible(create);
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(controller.created?.email, 'alex@exemple.test');
    expect(controller.created?.days, 7);
    expect(controller.created?.access, {'movies': true, 'series': true});
    expect(
      find.byKey(const ValueKey('household-invitation-link')),
      findsOneWidget,
    );
    expect(controller.draft, isNull);
    final mail = find.text('Ouvrir le courriel');
    await tester.ensureVisible(mail);
    await tester.tap(mail);
    await tester.pumpAndSettle();
    expect(controller.draft, 'alex@exemple.test');

    final revoke = find.byKey(const ValueKey('household-invitation-revoke-8'));
    await tester.ensureVisible(revoke);
    await tester.tap(revoke);
    await tester.pumpAndSettle();
    expect(controller.revoked, isNull);
    await tester.tap(find.text('Révoquer le lien'));
    await tester.pumpAndSettle();
    expect(controller.revoked, 8);
    expect(
      find.byKey(const ValueKey('household-invitation-link')),
      findsNothing,
    );
    expect(find.textContaining('Révoquée'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Le lien exige une adresse, même sur une fenêtre étroite', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 660);
    addTearDown(tester.view.resetPhysicalSize);
    final controller = _Invites(origin: null);
    addTearDown(controller.dispose);
    var settings = 0;
    await _open(tester, controller, onSettings: () => settings++);
    final create = find.byKey(const ValueKey('household-invitation-create'));
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    await tester.tap(find.text('Paramètres du foyer'));
    await tester.pumpAndSettle();
    expect(settings, 1);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _open(
  WidgetTester tester,
  ServerController controller, {
  VoidCallback? onSettings,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showHouseholdInvitations(
              context,
              controller: controller,
              onSettings: onSettings,
            ),
            child: const Text('Ouvrir'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Ouvrir'));
  await tester.pumpAndSettle();
}

class _Invites extends ServerController {
  _Invites({this.origin = 'https://cinema.example.test'}) : super(demo: true);

  final String? origin;
  ({String email, int days, Map<String, bool> access})? created;
  String? draft;
  int? revoked;

  @override
  String get invitationOrigin => '';

  @override
  int get invitationDays => 3;

  @override
  Map<String, bool> get defaultInvitationAccess => {
    'movies': true,
    'series': false,
  };

  @override
  Future<Json> listInvitations() async => {
    'public_origin': origin,
    'items': [],
    'libraries': [
      {'id': 'movies', 'label': 'Films'},
      {'id': 'series', 'label': 'Séries'},
    ],
  };

  @override
  Future<Json> createInvitation({
    required String email,
    required int expiresDays,
    required Map<String, bool> libraryAccess,
  }) async {
    created = (email: email, days: expiresDays, access: libraryAccess);
    return {
      'invitation': {
        'id': 8,
        'email': email,
        'status': 'pending',
        'library_access': libraryAccess,
      },
      'link': 'https://cinema.example.test/rejoindre#brouillon',
    };
  }

  @override
  Future<void> revokeInvitation(int id) async {
    revoked = id;
  }

  @override
  Future<void> openInvitationEmail({
    required String email,
    required String link,
    required int days,
  }) async {
    draft = email;
  }
}
