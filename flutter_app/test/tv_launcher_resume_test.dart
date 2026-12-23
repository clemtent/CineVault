import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/models.dart';
import 'package:cinevault/src/responsive.dart';
import 'package:cinevault/src/tv_launcher_resume.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

InProgress item(String title, {String type = 'movie', int position = 121, int duration = 3600,
    bool next = false, String showKey = '', String poster = '/poster.jpg'}) => InProgress(
  filePath: '/media/$title.mkv', type: type, showKey: showKey, title: title,
  posterPath: poster, episodeTitle: '', position: position, duration: duration,
  seasonNumber: 1, episodeNumber: 1, pct: 0, nextEpisode: next, updatedAt: 123,
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messages = binding.defaultBinaryMessenger;
  const device = MethodChannel('cinevault/device');
  const launcher = MethodChannel('cinevault/tv-home');

  setUpAll(() async {
    messages.setMockMethodCallHandler(device, (_) async => {'isTv': true, 'touchscreen': false});
    await DeviceProfile.load();
  });

  tearDown(() => messages.setMockMethodCallHandler(launcher, null));
  tearDownAll(() => messages.setMockMethodCallHandler(device, null));

  test('Google TV availability and a provider failure stay distinguishable', () async {
    messages.setMockMethodCallHandler(launcher, (call) async {
      if (call.method == 'capability') return 'google_tv';
      return {'status': 'provider_error', 'count': 0};
    });
    expect(await TvLauncherResume.capability(), TvLauncherStatus.googleTv);
    final result = await TvLauncherResume.publish(Api('http://example.test'), 1, [item('Film')]);
    expect(result, (status: TvLauncherStatus.providerError, count: 0));
  });

  test('Watch Next accepts only eligible titles and uses reachable artwork', () async {
    late List<dynamic> sent;
    messages.setMockMethodCallHandler(launcher, (call) async {
      sent = (call.arguments as Map)['programs'] as List;
      return {'status': 'published', 'count': sent.length};
    });
    final result = await TvLauncherResume.publish(Api('http://example.test'), 1, [
      item('Skipped movie', position: 60, duration: 7200),
      item('Movie', position: 92, duration: 3000),
      item('Skipped episode', type: 'episode', position: 120),
      item('Next episode', type: 'episode', next: true, position: 0, duration: 0,
        showKey: 'same', poster: '/static/uploads/photo.jpg'),
      item('Second episode', type: 'episode', position: 150, showKey: 'same'),
      item('Clip', type: 'youtube', position: 400),
    ]);
    expect(result, (status: TvLauncherStatus.published, count: 2));
    expect(sent.map((e) => e['title']), ['Movie', 'Next episode']);
    expect(sent.first['art'], 'https://image.tmdb.org/t/p/w500/poster.jpg');
    expect(sent.first['engaged'], 123000);
    expect(sent.last['art'], isEmpty); // Native uses the included TV banner.
    expect(sent.last['position'], 0);
  });
}
