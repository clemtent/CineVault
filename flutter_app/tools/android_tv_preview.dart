// Banc TV : vrais écrans et télécommande, catalogue entièrement fictif.
// Aucun init/auth du serveur réel, aucune tâche de production.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'dart:io';
import 'package:provider/provider.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/downloads.dart';
import 'package:cinevault/src/models.dart';
import 'package:cinevault/src/responsive.dart';
import 'package:cinevault/src/screens/main_shell.dart';
import 'package:cinevault/src/screens/login_screen.dart';
import 'package:cinevault/src/screens/setup_screen.dart';
import 'package:cinevault/src/screens/player_screen.dart';
import 'package:video_player/video_player.dart';
import 'package:cinevault/src/theme.dart';
import 'package:cinevault/main.dart' show routeObserver;

class TvFixtureState extends AppState {
  @override
  Future<void> saveServers(String local, String public) async {
    localUrl = local; publicUrl = public;
    if (local != 'http://10.0.2.2:18088') { error = 'Serveur injoignable'; notifyListeners(); return; }
    api = Api(local, token: 'fixture-tv'); activeUrl = local; serverReachable = true;
    error = null; notifyListeners();
  }
  @override
  Future<String?> login(String username, String password) async {
    if (username != 'tv' || password != 'A!9') return 'Identifiant ou mot de passe incorrect';
    token = 'fixture-tv'; notifyListeners(); return null;
  }
  @override
  Future<void> refreshInProgressIfStale({Duration maxAge = const Duration(seconds: 30)}) async {}
  @override
  Future<void> refreshInProgress() async {}
  @override
  Future<void> loadCatalog() async {}
  @override
  Future<void> refreshSeriesFavorites({bool force = false}) async {}
  @override
  Future<void> refreshAdminCounts({bool force = false}) async {}
}

Future<void> main() => runTvFixture();
Future<void> runTvFixture({bool authentication = false}) async {
  WidgetsFlutterBinding.ensureInitialized();
  await DeviceProfile.load();
  await PerfMode.load();
  // Un banc QA ne peut pas être lancé accidentellement en release.
  assert(() {
    final app = TvFixtureState()
      ..api = Api('http://10.0.2.2:18088', token: 'fixture-tv')
      ..token = 'fixture-tv'
      ..booting = false
      ..serverReachable = true
      ..activeUrl = 'http://10.0.2.2:18088'
      ..user = UserModel.fromJson({'id': 99999, 'username': 'tv-fixture', 'display_name': 'Banc TV'})
      ..movies = List.generate(36, (i) => Movie.fromJson({
        'title': i == 0 ? 'Narnia test TV' : 'Film test ${i + 1}',
        'file_path': 'fixture/film-$i.mp4', 'year': 2024, 'runtime': 2,
        'poster_path': '/qa-$i.jpg', 'backdrop_path': '/qa-$i.jpg',
        'tmdb_id': 0, 'overview': 'Film fictif pour tester la navigation à la télécommande.',
        'genres': ['Aventure'], 'vote_average': 7.2,
      }))
      ..series = List.generate(8, (i) => Series.fromJson({
        'show_key': 'fixture::Serie$i', 'name': 'Série test ${i + 1}',
        'title': 'Série test ${i + 1}', 'year': 2024, 'episodes_count': 3,
        'poster_path': '/qa-series-$i.jpg', 'backdrop_path': '/qa-series-$i.jpg',
        'cached_at': '2026-10-22T12:00:00',
      }))
      ..inProgress = [InProgress.fromJson({
        'type': 'movie', 'title': 'Narnia test TV', 'file_path': 'fixture/film-0.mp4',
        'position': 15, 'duration': 120, 'poster_path': '/qa-0.jpg', 'pct': 12.5,
      })];
    if (authentication) { app.api = null; app.token = ''; app.localUrl = ''; app.publicUrl = ''; app.serverReachable = false; }
    final navigator = GlobalKey<NavigatorState>();
    runApp(MultiProvider(providers: [
      ChangeNotifierProvider<AppState>.value(value: app),
      ChangeNotifierProvider(create: (_) => Downloads()),
    ], child: MaterialApp(navigatorKey: navigator, theme: cvTheme(format: CvFormat.tv), navigatorObservers: [routeObserver],
      home: const bool.fromEnvironment('CV_QA_LIVE') ? const PlayerScreen(
        title: 'Direct TV fictif', streamUrl: 'http://10.0.2.2:18088/api/stream?fixture=live',
        isLiveStream: true) : Consumer<AppState>(builder: (_, app, __) => app.api == null ? const SetupScreen() :
        (app.token ?? '').isEmpty ? const LoginScreen() : const MainShell()),
      // F8 du banc ouvre un flux direct fictif ; aucune commande dans la sonde HTTP.
      builder: (context, child) => Focus(canRequestFocus: false, onKeyEvent: (_, event) {
        if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.f8) {
          navigator.currentState?.push(MaterialPageRoute<void>(builder: (_) => const PlayerScreen(
            title: 'Direct TV fictif', streamUrl: 'http://10.0.2.2:18088/api/stream?fixture=live', isLiveStream: true)));
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      }, child: Stack(children: [
        child!,
        const Positioned(right: 12, top: 4, child: IgnorePointer(child: Text(
          'BANC ANDROID TV · DONNÉES FICTIVES', textDirection: TextDirection.ltr,
          style: TextStyle(fontSize: 9, color: Colors.amber),
        ))),
        const Positioned(right: 12, bottom: 4, child: IgnorePointer(child: TvFocusReadout())),
      ])),
    )));
    _startProbe(navigator);
    return true;
  }());
}

// Sonde locale de QA compilée uniquement par l'assert ci-dessus. Aucune commande
// de navigation : les essais manipulent l'application avec les touches ADB.
Future<void> _startProbe(GlobalKey<NavigatorState> navigator) async {
  final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 18091);
  await for (final request in http) {
    final labels = <String>[], players = <Map<String, dynamic>>[];
    String page = '';
    void visit(Element element) {
      final w = element.widget;
      if (w is Offstage && w.offstage || w is Opacity && w.opacity == 0 || w is AnimatedOpacity && w.opacity == 0) return;
      if (w is Text && w.data != null) labels.add(w.data!);
      if (w is Semantics && w.properties.label != null) labels.add(w.properties.label!);
      if (w is PlayerScreen) page = 'player';
      if (w is VideoPlayer) {
        final v = w.controller.value;
        players.add({'position': v.position.inMilliseconds / 1000, 'duration': v.duration.inSeconds,
          'source': w.controller.dataSource,
          'playing': v.isPlaying, 'ready': v.isInitialized, 'speed': v.playbackSpeed, 'error': v.errorDescription});
      }
      element.visitChildren(visit);
    }
    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    final node = FocusManager.instance.primaryFocus;
    var focus = node?.debugLabel ?? '';
    node?.context?.visitAncestorElements((element) {
      if (element.widget is Semantics) { final label = (element.widget as Semantics).properties.label;
        if (label != null) { focus += ' / $label'; return false; } }
      return true;
    });
    request.response.headers.contentType = ContentType.json;
    final rect = node?.context != null ? node!.rect : null;
    request.response.write(jsonEncode({'fixture_only': true, 'focus': focus, 'page': page, 'labels': labels,
      'focus_rect': rect == null ? null : {'top': rect.top, 'bottom': rect.bottom, 'left': rect.left, 'right': rect.right},
      'viewport': {'width': MediaQuery.sizeOf(navigator.currentContext!).width,
        'height': MediaQuery.sizeOf(navigator.currentContext!).height},
      'players': players, 'route': navigator.currentState?.canPop() ?? false}));
    await request.response.close();
  }
}

class TvFocusReadout extends StatefulWidget {
  const TvFocusReadout({super.key});
  @override
  State<TvFocusReadout> createState() => _TvFocusReadoutState();
}

class _TvFocusReadoutState extends State<TvFocusReadout> {
  String label = 'initialisation';
  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(changed);
  }
  void changed() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final node = FocusManager.instance.primaryFocus;
      var value = node?.debugLabel ?? 'aucun';
      node?.context?.visitAncestorElements((element) {
        final widget = element.widget;
        if (widget is Semantics && (widget.properties.label ?? '').isNotEmpty) {
          value += ' / ${widget.properties.label}';
          return false;
        }
        return true;
      });
      setState(() => label = value);
    });
  }
  @override
  void dispose() {
    FocusManager.instance.removeListener(changed);
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => Text('QA FOCUS: $label',
    textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 10, color: Colors.amber));
}
