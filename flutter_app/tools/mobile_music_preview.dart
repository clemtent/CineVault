// Banc Android local : aucune connexion au serveur ni écriture dans sa bibliothèque.
// flutter build apk --debug --target tools/mobile_music_preview.dart
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/downloads.dart';
import 'package:cinevault/src/music_physical_art.dart';
import 'package:cinevault/src/screens/music_screen.dart';
import 'package:cinevault/src/theme.dart';

class _FixtureApi extends Api {
  _FixtureApi() : super('http://mobile-qa.invalid');
  static final albums = List.generate(
    120,
    (i) => {
      'key': 'album-$i',
      'album': 'Album $i',
      'artist': 'Artiste $i',
      'year': 2024,
      'cover_id': 'cover-$i',
      'physical': {
        'status': 'found',
        'media_type': 'cd',
        'editions': {
          'cd': {'status': 'found', 'media_type': 'cd'},
          'vinyl': {'status': 'found', 'media_type': 'vinyl'},
        },
      },
    },
  );
  static final tracks = List.generate(
    300,
    (i) => {
      'id': 'track-$i',
      'track_no': i + 1,
      'title': 'Titre $i avec un nom assez long',
      'artist': 'Artiste principal et invité',
      'duration': 204,
      'has_lrc': 1,
    },
  );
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
  Future<List<dynamic>> musicAlbums({String artist = ''}) async => albums;
  @override
  Future<List<dynamic>> musicArtists() async => List.generate(
    120,
    (i) => {'name': 'Artiste $i', 'tracks': 20, 'cover_id': 'cover-$i'},
  );
  @override
  Future<List<dynamic>> musicAlbum(String key) async => tracks;
  @override
  Future<Map<String, dynamic>> musicHome() async => {
    'recent': tracks.take(6).toList(),
    'recently_added': tracks.take(8).toList(),
    'mixes': [],
    'top_artists': [],
    'discover': [],
  };
  @override
  Future<List<dynamic>> musicCharts() async => [];
  @override
  Future<List<dynamic>> plList(String kind) async => [
    {'id': 42, 'name': 'Playlist de test mobile', 'count': 300, 'covers': []},
  ];
  @override
  Future<Map<String, dynamic>> plGet(int id) async => {
    'id': id,
    'name': 'Playlist de test mobile',
    'items': tracks,
  };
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
    runApp(const _Preview());
    return true;
  }());
}

class _Preview extends StatefulWidget {
  const _Preview();
  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  bool _disc = false;
  final _state = AppState()..api = _FixtureApi();
  @override
  Widget build(BuildContext context) => MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: _state),
      ChangeNotifierProvider(create: (_) => Downloads()),
    ],
    child: MaterialApp(
      theme: cvTheme(),
      home: Scaffold(
        backgroundColor: CvColors.bg,
        appBar: AppBar(
          title: const Text(
            'QA mobile · Données de test',
            style: TextStyle(fontSize: 15),
          ),
          actions: [
            TextButton(
              onPressed: () => setState(() => _disc = !_disc),
              child: Text(_disc ? 'Bibliothèque' : 'CD / vinyle'),
            ),
          ],
        ),
        body: _disc
            ? Center(
                child: SizedBox(
                  height: 340,
                  child: MusicPhysicalArt(
                    cover: Image.asset(
                      'assets/cinevault-logo.png',
                      fit: BoxFit.cover,
                    ),
                    physical:
                        _FixtureApi.albums.first['physical']
                            as Map<String, dynamic>,
                  ),
                ),
              )
            : const MusicScreen(initialTab: 1),
      ),
    ),
  );
}
