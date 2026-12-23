import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/journal_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Sépare l’activité du trafic technique et garde les alertes', (
    tester,
  ) async {
    _viewport(tester, const Size(1160, 810));
    var exported = false;
    await tester.pumpWidget(
      _screen(
        entries: [
          _event(1, '[req] Requête répétitive', tag: 'req'),
          _event(
            2,
            'Connexion au disque impossible',
            level: 'error',
            tag: 'storage',
          ),
          _event(3, 'La lecture a repris', tag: 'playback', activity: true),
        ],
        snapshot: {
          'journal_supported': true,
          'ts': _now(),
          'devices': [
            {
              'state': 'playing',
              'name': 'Lecteur salon',
              'last_seen': _now(),
              'now': {
                'title': 'Film en cours',
                'duration': 200,
                'position': 30,
              },
            },
            {
              'state': 'playing',
              'last_seen': _now() - 120,
              'now': {'title': 'Ancienne lecture'},
            },
          ],
          'downloads': [
            {'status': 'running', 'title': 'Vidéo en transfert', 'pct': 30},
            {'status': 'done', 'title': 'Ancien téléchargement'},
          ],
          'tasks': [
            {
              'running': true,
              'name': 'Pilote automatique',
              'phase': 'surveillance',
            },
            {
              'running': true,
              'name': 'Indexation',
              'phase': 'Analyse des fichiers',
            },
          ],
        },
        onExport: () => exported = true,
      ),
    );
    expect(find.text('Film en cours'), findsOneWidget);
    expect(find.text('Vidéo en transfert'), findsOneWidget);
    expect(find.text('Indexation'), findsOneWidget);
    expect(find.text('Pilote automatique'), findsNothing);
    expect(find.text('Ancienne lecture'), findsNothing);
    expect(find.text('Ancien téléchargement'), findsNothing);
    expect(find.text('Requête répétitive'), findsNothing);
    expect(find.text('Connexion au disque impossible'), findsOneWidget);
    expect(find.text('La lecture a repris'), findsOneWidget);

    await tester.tap(find.text('Journal technique'));
    await tester.pumpAndSettle();
    expect(find.text('Requête répétitive'), findsOneWidget);
    expect(find.text('Requêtes HTTP'), findsOneWidget);
    expect(find.byType(Scrollable), findsOneWidget);
    await tester.tap(find.text('Exporter le diagnostic'));
    expect(exported, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Le gel conserve le flux alors que les lectures restent à jour', (
    tester,
  ) async {
    _viewport(tester, const Size(1160, 810));
    final first = _event(1, 'Message avant la pause');
    final later = _event(2, 'Message après la pause');
    await tester.pumpWidget(_screen(entries: [first]));
    await tester.tap(find.text('Figer le flux'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      _screen(
        entries: [first, later],
        snapshot: {
          'devices': [
            {
              'state': 'playing',
              'now': {'title': 'Nouvelle lecture'},
            },
          ],
        },
      ),
    );
    expect(find.text('Message avant la pause'), findsOneWidget);
    expect(find.text('Message après la pause'), findsNothing);
    expect(find.text('Nouvelle lecture'), findsOneWidget);
    await tester.tap(find.text('Reprendre le flux'));
    await tester.pumpAndSettle();
    expect(find.text('Message après la pause'), findsOneWidget);
  });

  testWidgets('Filtres, détail et copie masquée dans une fenêtre étroite', (
    tester,
  ) async {
    _viewport(tester, const Size(410, 760));
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (method) async {
      if (method.method == 'Clipboard.setData') {
        copied = (method.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      _screen(
        entries: [
          _event(1, 'Travail terminé', tag: 'tasks'),
          _event(
            2,
            'Disque indisponible',
            tag: 'storage',
            level: 'error',
            detail: 'Authorization: Basic confidential',
          ),
        ],
      ),
    );
    final levels = find.byTooltip('Filtrer par niveau');
    await tester.ensureVisible(levels);
    await tester.tap(levels);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is CheckedPopupMenuItem<int> && widget.value == 1,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Travail terminé'), findsNothing);
    final error = find.text('Disque indisponible');
    await tester.ensureVisible(error);
    await tester.tap(error);
    await tester.pumpAndSettle();
    final copy = find.text('Copier l’événement');
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(copied, contains('Disque indisponible'));
    expect(copied, contains('[masqué]'));
    expect(copied, isNot(contains('confidential')));
    final scrollables = tester
        .stateList<ScrollableState>(find.byType(Scrollable))
        .where((state) => state.position.maxScrollExtent > 0);
    expect(scrollables, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Limite les lignes initiales et recherche dans les détails', (
    tester,
  ) async {
    _viewport(tester, const Size(1160, 810));
    final entries = [
      for (var i = 1; i <= 22; i++)
        _event(
          i,
          'Entrée distincte $i',
          detail: i == 1 ? 'Piste recherchée' : null,
        ),
    ];
    await tester.pumpWidget(_screen(entries: entries));
    expect(find.text('Entrée distincte 1'), findsNothing);
    final more = find.text('Afficher 2 événements de plus');
    await tester.ensureVisible(more);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('Entrée distincte 1'), findsOneWidget);
    await tester.pumpWidget(
      _screen(entries: entries, query: 'piste recherchée'),
    );
    expect(find.text('Entrée distincte 1'), findsOneWidget);
    expect(find.text('Entrée distincte 22'), findsNothing);
  });
}

double _now() => DateTime.now().millisecondsSinceEpoch / 1000;

Json _event(
  int sequence,
  String title, {
  String level = 'info',
  String tag = 'server',
  bool activity = false,
  String? detail,
}) => {
  'seq': sequence,
  'ts': _now() - (60 - sequence),
  'level': level,
  'tag': tag,
  'msg': title,
  if (detail != null) 'detail': detail,
  if (activity) 'origin': 'activity',
};

void _viewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _screen({
  required List<Json> entries,
  Json snapshot = const {},
  String query = '',
  VoidCallback? onExport,
}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: JournalView(
        entries: entries,
        snapshot: snapshot,
        online: true,
        query: query,
        onExport: onExport ?? () {},
      ),
    ),
  ),
);
