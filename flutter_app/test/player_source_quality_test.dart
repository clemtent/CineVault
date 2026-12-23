import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/screens/player_screen.dart';
import 'package:cinevault/src/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _PlaybackApi extends Api {
  _PlaybackApi(this.response, {this.needsTranscode = false}) : super('http://fixture.invalid');

  final StreamCheck response;
  final bool needsTranscode;
  final probes = <(String, int?, bool)>[];

  @override
  Future<Map<String, dynamic>> skipSegments(String filePath, {bool series = false}) async =>
      {'credits': {'start': 1750}};

  @override
  Future<StreamCheck> streamCheck(String filePath, {
    int t = 0, String quality = 'native', int? audio, bool compat = false,
    bool fresh = false, bool copyVideo = false,
    Duration timeout = const Duration(milliseconds: 900), String? trace,
  }) async {
    probes.add((quality, audio, copyVideo));
    if (needsTranscode && copyVideo) {
      return const StreamCheck(known: true, httpStatus: 422, status: 'copy_unavailable');
    }
    return response;
  }
}

class _PlaybackPlatform extends VideoPlayerPlatform {
  final requests = <DataSource>[];
  final seeks = <Duration>[];

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    requests.add(options.dataSource);
    return requests.length;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(VideoEvent(
    eventType: VideoEventType.initialized,
    size: const Size(3840, 2160),
    duration: const Duration(minutes: 30),
  ));

  @override
  Future<void> seekTo(int playerId, Duration position) async { seeks.add(position); }

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox.expand();

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> dispose(int playerId) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'cv_sleep_detect': false});
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('cinevault/device'), (call) async =>
      call.method == 'videoCaps' ? {'hevc': {'hw': true, 'uhd': true, 'main10': true}} : null);
    messenger.setMockMessageHandler(
      'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
      (_) async => const StandardMessageCodec().encodeMessage(<Object?>[]),
    );
  });

  Future<void> open(WidgetTester tester, _PlaybackApi api, _PlaybackPlatform platform) async {
    final original = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() { VideoPlayerPlatform.instance = original; });
    final app = AppState()..api = api;
    addTearDown(app.dispose);
    await tester.pumpWidget(ChangeNotifierProvider.value(value: app, child: MaterialApp(
      theme: cvTheme(),
      home: PlayerScreen(title: 'Film test', filePath: 'film.mkv', streamUrl: api.streamUrl('film.mkv'),
        startAt: 180, durationHint: 1800),
    )));
    for (var i = 0; i < 8; i++) { await tester.pump(const Duration(milliseconds: 16)); }
  }

  testWidgets('Remux UHD confirmé : vidéo copiée et reprise à la position demandée', (tester) async {
    const decision = StreamCheck(known: true, status: 'ok', direct: false, mode: 'remux',
      duration: 1800, width: 3840, height: 2160, hdr: true);
    final api = _PlaybackApi(decision), platform = _PlaybackPlatform();
    await open(tester, api, platform);
    final source = platform.requests.single;
    final url = Uri.parse(source.uri!);
    expect(url.path, '/api/stream');
    expect(url.queryParameters, containsPair('copy', '1'));
    expect(url.queryParameters, containsPair('quality', 'original'));
    expect(url.queryParameters, containsPair('t', '180'));
    expect(source.formatHint, isNull);
    expect(platform.seeks, isEmpty);
    expect(api.probes.single.$3, isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }, semanticsEnabled: false);

  testWidgets('Copie indisponible en UHD : la conversion garde le flux original continu', (tester) async {
    const decision = StreamCheck(known: true, status: 'ok', direct: false, mode: 'transcode', duration: 1800);
    final api = _PlaybackApi(decision, needsTranscode: true), platform = _PlaybackPlatform();
    await open(tester, api, platform);
    final source = platform.requests.single;
    final url = Uri.parse(source.uri!);
    expect(url.path, '/api/stream');
    expect(url.queryParameters, containsPair('quality', 'original'));
    expect(url.queryParameters['copy'], isNull);
    expect(url.queryParameters, containsPair('t', '180'));
    expect(source.formatHint, isNull);
    expect(platform.seeks, isEmpty);
    expect(api.probes, [('native', null, true), ('native', null, false)]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }, semanticsEnabled: false);

  test('Un remux de reprise réserve la copie vidéo et garde la piste sélectionnée', () {
    final api = Api('http://fixture.invalid');
    final url = Uri.parse(api.streamUrl('film.mkv', t: 180, audio: 2, copyVideo: true, exact: true));
    expect(url.queryParameters, containsPair('audio', '2'));
    expect(url.queryParameters, containsPair('copy', '1'));
    expect(url.queryParameters['exact'], isNull);
    final compat = Uri.parse(api.streamUrl('film.mkv', compat: true, copyVideo: true, exact: true));
    expect(compat.queryParameters['copy'], isNull);
    expect(compat.queryParameters, containsPair('exact', '1'));
  });
}
