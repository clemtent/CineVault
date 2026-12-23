import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/downloads.dart';
import 'package:cinevault/src/models.dart';
import 'package:cinevault/src/theme.dart';
import 'package:cinevault/src/design/cv_tv_text_entry.dart';
import 'package:cinevault/src/screens/login_screen.dart';
import 'package:cinevault/src/screens/setup_screen.dart';

class _Api extends Api {
  _Api() : super('http://fixture.invalid');
  @override
  Future<List<Movie>> movies() async => [];
}
class _App extends AppState {
  String? username, password, savedLocal, savedPublic;
  String? loginError;
  @override
  Future<String?> login(String u, String p) async { username = u; password = p; return loginError; }
  @override
  Future<void> saveServers(String local, String public) async { savedLocal = local; savedPublic = public; }
}
Widget _tv(_App app, Widget child, {double scale = 1}) => MultiProvider(providers: [
  ChangeNotifierProvider<AppState>.value(value: app),
  ChangeNotifierProvider(create: (_) => Downloads()),
], child: MaterialApp(theme: cvTheme(format: CvFormat.tv),
  builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
  home: child));
Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key); await tester.pumpAndSettle();
}
Future<void> _focus(WidgetTester tester, String label) async {
  final node = tester.widgetList<Focus>(find.byType(Focus)).map((w) => w.focusNode)
    .whereType<FocusNode>().firstWhere((n) => n.debugLabel == label);
  node.requestFocus(); await tester.pumpAndSettle();
}
Future<void> _type(WidgetTester tester, String text) async {
  for (final c in text.split('')) {
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: c); await tester.pump();
  }
}

void main() {
  setUp(() { SharedPreferences.setMockInitialValues({}); FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional; });
  testWidgets('Clavier TV : D-pad, majuscules, symboles, correction et validation', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final app = _App(); final controller = TextEditingController(), field = FocusNode(); var done = 0;
    await tester.pumpWidget(_tv(app, Scaffold(body: CvTvEntryField(label: 'Saisie test', controller: controller,
      focusNode: field, autofocus: true, onCompleted: () => done++))));
    await tester.pumpAndSettle(); await _key(tester, LogicalKeyboardKey.select);
    await _key(tester, LogicalKeyboardKey.select); // a
    await _key(tester, LogicalKeyboardKey.arrowRight); await _key(tester, LogicalKeyboardKey.select); // s
    await _focus(tester, 'tv-key-shift'); await _key(tester, LogicalKeyboardKey.select);
    await _focus(tester, 'tv-key-2-0'); await _key(tester, LogicalKeyboardKey.select); // A
    await tester.tap(find.text('Symboles')); await tester.pumpAndSettle();
    await _focus(tester, 'tv-key-0-0'); await _key(tester, LogicalKeyboardKey.select); // !
    await _key(tester, LogicalKeyboardKey.backspace); await _key(tester, LogicalKeyboardKey.select); // !
    await _focus(tester, 'tv-key-done'); await _key(tester, LogicalKeyboardKey.select);
    expect(controller.text, 'asA!'); expect(done, 1); expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); controller.dispose(); field.dispose(); app.dispose();
  });
  testWidgets('Annuler une saisie TV conserve le texte et rend le focus au champ', (tester) async {
    final app = _App(), controller = TextEditingController(text: 'initial'); final field = FocusNode();
    await tester.pumpWidget(_tv(app, Scaffold(body: CvTvEntryField(label: 'Mot de passe', controller: controller,
      focusNode: field, secret: true, autofocus: true))));
    await tester.pumpAndSettle(); await _key(tester, LogicalKeyboardKey.select); await _type(tester, '!secret');
    expect(find.textContaining('initial!secret'), findsNothing);
    await _key(tester, LogicalKeyboardKey.escape);
    expect(controller.text, 'initial'); expect(field.hasPrimaryFocus, isTrue);
    await tester.pumpWidget(const SizedBox()); controller.dispose(); field.dispose(); app.dispose();
  });
  testWidgets('Connexion TV : identifiant, mot de passe complexe, erreur et nouvelle tentative', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final app = _App()..api = _Api()..loginError = 'Identifiant ou mot de passe incorrect';
    await tester.pumpWidget(_tv(app, const LoginScreen(), scale: 1.2)); await tester.pumpAndSettle();
    await _key(tester, LogicalKeyboardKey.select); await _type(tester, 'TV_Test');
    await _focus(tester, 'tv-key-done'); await _key(tester, LogicalKeyboardKey.select);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'login-pass');
    await _key(tester, LogicalKeyboardKey.select); await _type(tester, 'A!9@:/?');
    await _focus(tester, 'tv-key-done'); await _key(tester, LogicalKeyboardKey.select);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'login-submit');
    await _key(tester, LogicalKeyboardKey.select);
    expect(app.username, 'TV_Test'); expect(app.password, 'A!9@:/?');
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'login-pass');
    expect(find.text('Identifiant ou mot de passe incorrect'), findsOneWidget);
    app.loginError = null;
    await _focus(tester, 'login-submit'); await _key(tester, LogicalKeyboardKey.select);
    expect(find.text('Identifiant ou mot de passe incorrect'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); app.dispose();
  });
  testWidgets('Serveur TV : validation et normalisation sans perdre le parcours D-pad', (tester) async {
    tester.view.devicePixelRatio = 1; tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    final app = _App()..localUrl = ''..publicUrl = '';
    await tester.pumpWidget(_tv(app, const SetupScreen())); await tester.pumpAndSettle();
    await _focus(tester, 'setup-submit'); await _key(tester, LogicalKeyboardKey.select);
    expect(find.text('Renseigne au moins une adresse serveur'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'setup-local');
    await _key(tester, LogicalKeyboardKey.select); await _type(tester, '192.168.1.5:5174/');
    await _focus(tester, 'tv-key-done'); await _key(tester, LogicalKeyboardKey.select);
    await _key(tester, LogicalKeyboardKey.arrowDown); await _key(tester, LogicalKeyboardKey.select);
    expect(app.savedLocal, 'http://192.168.1.5:5174'); expect(app.savedPublic, '');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); app.dispose();
  });
}
