import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/dashboard_view.dart';
import 'package:cinevault_server/server_runtime_options.dart';
import 'package:cinevault_server/tmdb_key.dart';
import 'package:cinevault_server/tmdb_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _v3 = '0123456789abcdef0123456789ABCDEF';
const _v4 = 'eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOiJ4In0.c2lnbmF0dXJl';

Widget _page(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  test('la clé TMDB accepte la clé v3 et le jeton v4', () {
    expect(validTmdbKey(_v3), isTrue);
    expect(validTmdbKey(' $_v4 '), isTrue);
    expect(validTmdbKey(''), isFalse);
    expect(validTmdbKey('0123456789abcdef'), isFalse);
    expect(validTmdbKey('cle avec espaces 0123456789abcdef01'), isFalse);
    expect(validTmdbKey('eyJ.pas-un-jeton'), isFalse);
    expect(tmdbKeyHint(_v3), 'CDEF');
    expect(tmdbKeyHint('court'), '');
  });

  test('la clé ne passe plus en clair par les réglages d’exécution', () {
    expect(runtimeSettingsFrom({'tmdbKey': _v3}), isEmpty);
    expect(validRuntimeSetting('tmdbKey', _v3), isFalse);
    expect(runtimeEnvironment(const {}).containsKey('CV_TMDB_KEY'), isFalse);
  });

  test('enregistrer, tester et retirer la clé (démo)', () async {
    final c = ServerController(demo: true, demoFresh: true);
    expect(c.tmdbConfigured, isFalse);
    expect(c.tmdbKeyMissing, isTrue);
    await expectLater(c.saveTmdbKey('invalide'), throwsFormatException);
    await expectLater(c.testTmdbKey(), throwsFormatException);
    await c.saveTmdbKey(_v3);
    expect(c.tmdbConfigured, isTrue);
    expect(c.tmdbKeyMissing, isFalse);
    expect(c.tmdbKeyShown, 'CDEF');
    expect(c.config.toString(), isNot(contains(_v3)));
    expect(await c.testTmdbKey(), isTrue);
    await c.clearTmdbKey();
    expect(c.tmdbConfigured, isFalse);
  });

  testWidgets('la carte TMDB donne les étapes et les liens', (tester) async {
    final c = ServerController(demo: true, demoFresh: true);
    await tester.pumpWidget(_page(TmdbSettings(controller: c)));
    expect(find.text('Aucune clé'), findsOneWidget);
    expect(find.textContaining('Aucune clé TMDB'), findsOneWidget);
    expect(find.text('Créer un compte TMDB'), findsOneWidget);
    expect(find.text('Ouvrir la page API de TMDB'), findsOneWidget);
    expect(find.textContaining('« Clé d’API » (32 lettres et chiffres)'), findsOneWidget);
    expect(find.text('Tester la clé'), findsOneWidget);
    expect(find.text('Enregistrer'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('tmdb-key-input')), 'pas-une-cle');
    await tester.tap(find.text('Tester la clé'));
    await tester.pumpAndSettle();
    expect(find.text(tmdbKeyFormatError), findsOneWidget);
  });

  testWidgets('alerte TMDB à l’accueil, qui mène au réglage', (tester) async {
    var opened = 0;
    final c = ServerController(demo: true, demoFresh: true);
    await tester.pumpWidget(
      _page(
        DashboardView(
          controller: c,
          serverName: 'Maison',
          onOpen: (_) {},
          onCreateAccount: () {},
          onConfigureTmdb: () => opened++,
        ),
      ),
    );
    expect(find.textContaining('Aucune clé TMDB'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dashboard-tmdb-alert')));
    expect(opened, 1);

    await c.saveTmdbKey(_v3);
    await tester.pumpWidget(
      _page(
        DashboardView(
          controller: c,
          serverName: 'Maison',
          onOpen: (_) {},
          onCreateAccount: () {},
          onConfigureTmdb: () => opened++,
        ),
      ),
    );
    expect(find.textContaining('Aucune clé TMDB'), findsNothing);
  });

}
