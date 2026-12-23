// Banc Android isolé : données fictives, sans serveur ni lecture audio.
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/downloads.dart';
import 'package:cinevault/src/design/cv_nav.dart';
import 'package:cinevault/src/music_controller.dart';
import 'package:cinevault/src/music_physical_art.dart';
import 'package:cinevault/src/screens/music_screen.dart';
import 'package:cinevault/src/theme.dart';

const _physical = {
  'status': 'found',
  'media_type': 'cd',
  'editions': {
    'cd': {'status': 'found', 'media_type': 'cd'},
    'vinyl': {'status': 'found', 'media_type': 'vinyl'},
  },
};

class _FixtureApi extends Api {
  _FixtureApi() : super('http://music-gestures-qa.invalid');
  @override
  Future<Map<String, dynamic>> musicStatus() async => {
    'root_ok': true,
    'scanning': false,
  };
  @override
  Future<Set<String>> musicLikedIds() async => {};
  @override
  Future<Map<String, dynamic>> jamGet(
    String path, {
    Map<String, dynamic>? query,
  }) async => {};
  @override
  Future<List<dynamic>> musicAlbums({String artist = ''}) async => [
    {
      'key': 'fixture-album',
      'album': 'Album de vérification',
      'artist': 'Banc local',
      'year': 2026,
      'cover_id': 'fixture-cover',
      'physical': _physical,
    },
  ];
  @override
  Future<List<dynamic>> musicAlbum(String key) async => List.generate(
    20,
    (i) => {
      'id': 'fixture-$i',
      'title': 'Piste de l’album $i',
      'artist': 'Banc local',
      'duration': 200,
      'track_no': i + 1,
    },
  );
  @override
  Future<Map<String, dynamic>> musicArtistProfile(String name) async => {};
  @override
  Future<List<dynamic>> musicArtistTop(String name) async => [];
  @override
  Future<List<dynamic>> musicArtistSimilar(String name) async => [];
  @override
  Future<String?> mvForTrack(String title, String artist) async => null;
  @override
  String musicCoverUrl(String id) => '';
  @override
  String musicArtistImgUrl(String name) => '';
  @override
  Future<dynamic> webMediaRequest(
    String method,
    String path,
    dynamic body,
  ) async => {'items': {}, 'albums': {}};
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  assert(() {
    final api = _FixtureApi();
    final mc = MusicController.instance..attach(api);
    mc.queue = List.generate(
      100,
      (i) => {
        'id': 'fixture-$i',
        'title': 'Piste en file $i',
        'artist': 'Banc local',
        'duration': 200,
      },
    );
    mc.index = 0;
    mc.track = {
      'id': 'local:fixture',
      'local': true,
      'title': 'Musique en cours',
      'artist': 'Banc local',
      'physical': _physical,
    };
    mc.duration = const Duration(seconds: 200);
    mc.hasTrackN.value = true;
    CvMiniPlayer.localCover = (_, __) =>
        Image.asset('assets/cinevault-logo.png', fit: BoxFit.cover);
    runApp(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppState()..api = api),
          ChangeNotifierProvider(create: (_) => Downloads()),
        ],
        child: const _Preview(),
      ),
    );
    return true;
  }());
}

class _Preview extends StatefulWidget {
  const _Preview();
  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  int _mode = 0;
  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: cvTheme(),
    home: Scaffold(
      appBar: AppBar(
        title: const Text('QA Musique', style: TextStyle(fontSize: 14)),
        actions: [
          for (final entry in [(0, 'Albums'), (1, 'Lecteur'), (2, 'Boîtier')])
            TextButton(
              onPressed: () => setState(() => _mode = entry.$1),
              child: Text(entry.$2),
            ),
        ],
      ),
      body: _mode == 1
          ? const NowPlayingScreen()
          : Scaffold(
              extendBody: true,
              bottomNavigationBar: CvTabBar(
                index: 0,
                destinations: const [
                  CvNavDestination(
                    icon: Icons.music_note_rounded,
                    label: 'Musique',
                  ),
                  CvNavDestination(
                    icon: Icons.home_rounded,
                    label: 'Accueil',
                  ),
                ],
                onSelect: (_) {},
                header: const CvMiniPlayer(style: CvMiniPlayerStyle.embedded),
              ),
              body: _mode == 0
                  ? const MusicScreen(initialTab: 1)
                  : Center(
                      child: SizedBox(
                        height: 340,
                        child: MusicPhysicalArt(
                          physical: _physical,
                          cover: Image.asset(
                            'assets/cinevault-logo.png',
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                    ),
            ),
    ),
  );
}
