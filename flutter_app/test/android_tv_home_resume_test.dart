import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/design/cv_cards.dart';
import 'package:cinevault/src/models.dart';
import 'package:cinevault/src/responsive.dart';
import 'package:cinevault/src/screens/home_screen.dart';
import 'package:cinevault/src/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _HomeApi extends Api {
  _HomeApi() : super('http://tv-fixture.invalid');

  @override
  Future<List<dynamic>> essentials() async => [];

  @override
  Future<Map<String, dynamic>> trending({String window = 'week'}) async => {};

  @override
  Future<List<Map<String, dynamic>>?> universes() async => [];

  @override
  Future<List<Map<String, dynamic>>?> homeNewEpisodes() async => [];

  @override
  Future<List<String>?> radioPins() async => [];
}

final resume = InProgress.fromJson({
  'title': 'Film commencé', 'type': 'movie', 'file_path': 'movie.mp4',
  'position': 50, 'duration': 120,
});

class _HomeState extends AppState {
  int refreshCalls = 0;

  @override
  Future<void> refreshInProgress() async {
    refreshCalls++;
    inProgress = [resume];
    notifyListeners();
  }
}

Future<void> _showHome(WidgetTester tester, _HomeState state) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(960, 540);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
    value: state,
    child: MaterialApp(theme: cvTheme(format: CvFormat.tv), home: const HomeScreen()),
  ));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('cinevault/device'),
      (_) async => {'isTv': true, 'touchscreen': false, 'lowRam': false},
    );
    await DeviceProfile.load();
  });

  testWidgets('La reprise TV est visible même si le catalogue charge encore', (tester) async {
    final state = _HomeState()
      ..api = _HomeApi()
      ..serverReachable = true
      ..loadingCatalog = true
      ..inProgress = [resume];
    await _showHome(tester, state);
    expect(find.text('Continuer à regarder'), findsOneWidget);
    expect(find.text('Reprendre la lecture'), findsOneWidget);
    expect(tester.widget<CvBillboard>(find.byType(CvBillboard)).items.single.onPlay, isNotNull);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'home-billboard-play');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'home-resume-first');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'home-billboard-play');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('Actualiser à la télécommande fait apparaître la reprise reçue', (tester) async {
    final state = _HomeState()
      ..api = _HomeApi()
      ..serverReachable = true
      ..movies = [Movie.fromJson({'title': 'Autre film', 'file_path': 'other.mp4',
        'poster_path': '/fixture.jpg', 'backdrop_path': '/fixture.jpg'})];
    await _showHome(tester, state);
    expect(find.text('Aucune lecture en cours'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'home-resume-first');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(state.refreshCalls, 1);
    expect(find.text('Aucune lecture en cours'), findsNothing);
    expect(tester.widget<CvBillboard>(find.byType(CvBillboard)).items.single.title, 'Film commencé');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });
}
