// Banc isolé pour les paroles et le boîtier ; aucun audio ni serveur réel.
import 'dart:async';
import 'package:flutter/material.dart';
// ignore: depend_on_referenced_packages
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/music_controller.dart';
import 'package:cinevault/src/music_lyrics_data.dart';
import 'package:cinevault/src/music_lyrics_view.dart';
import 'package:cinevault/src/music_physical_art.dart';
import 'package:cinevault/src/theme.dart';

class _FixtureApi extends Api {
  _FixtureApi() : super('http://lyrics-qa.invalid');
  @override
  String musicCoverUrl(String id) => '';
  @override
  String musicArtistImgUrl(String name) => '';
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AndroidWebViewController.enableDebugging(true);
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
  final mc = MusicController.instance;
  int _mode = 0;
  late final Timer _clock;
  @override
  void initState() {
    super.initState();
    mc.attach(_FixtureApi());
    mc.track = {
      'id': 'qa-lyrics',
      'title': 'Paroles de test',
      'artist': 'Banc local',
      'album': 'Vérification mobile',
    };
    mc.duration = const Duration(seconds: 120);
    mc.lyricsData = MusicLyricsData.fromJson({
      'synced': true,
      'lines': [
        {
          't': 0,
          'end': 5,
          'text': 'Les paroles restent visibles',
          'words': [
            {'t': 0, 'end': 1, 'text': 'Les '},
            {'t': 1, 'end': 2, 'text': 'paroles '},
            {'t': 2, 'end': 3, 'text': 'restent '},
            {'t': 3, 'end': 5, 'text': 'visibles'},
          ],
        },
        {
          't': 5,
          'end': 11,
          'text': 'La magie et les fleurs s’éveillent',
          'words': [
            {'t': 5, 'end': 6, 'text': 'La '},
            {'t': 6, 'end': 7, 'text': 'magie '},
            {'t': 7, 'end': 8, 'text': 'et '},
            {'t': 8, 'end': 9, 'text': 'les '},
            {'t': 9, 'end': 10, 'text': 'fleurs '},
            {'t': 10, 'end': 11, 'text': 's’éveillent'},
          ],
        },
        {'t': 12, 'end': 18, 'text': 'La musique continue ici'},
        {'t': 19, 'end': 25, 'text': 'Le texte garde toute sa place'},
      ],
    });
    mc.lrc = [
      for (final line in mc.lyricsData.lines)
        LrcLine((line['t'] as num).toDouble(), '${line['text']}'),
    ];
    mc.position = const Duration(seconds: 6);
    _clock = Timer.periodic(const Duration(milliseconds: 200), (timer) {
      mc.playing = true;
      mc.position = Duration(milliseconds: 6700 + (timer.tick % 2) * 100);
      mc.positionN.value = mc.position;
      if (timer.tick >= 15) {
        timer.cancel();
        mc.playing = false;
        mc.lyricsRevisionN.value++;
      }
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: cvTheme(),
    home: Scaffold(
      backgroundColor: CvColors.bg,
      appBar: AppBar(
        title: const Text('QA isolée', style: TextStyle(fontSize: 15)),
        actions: [
          TextButton(
            onPressed: () => setState(() => _mode = 0),
            child: const Text('Paroles'),
          ),
          TextButton(
            onPressed: () => setState(() => _mode = 1),
            child: const Text('Intégré'),
          ),
          TextButton(
            onPressed: () => setState(() => _mode = 2),
            child: const Text('CD'),
          ),
        ],
      ),
      body: _mode == 0
          ? const MusicLyricsFullscreen()
          : _mode == 1
          ? Center(
              child: SizedBox(
                height: 340,
                child: CvMusicLyrics(controller: mc),
              ),
            )
          : Center(
              child: SizedBox(
                height: 340,
                child: MusicPhysicalArt(
                  cover: Image.asset(
                    'assets/cinevault-logo.png',
                    fit: BoxFit.cover,
                  ),
                  physical: const {
                    'status': 'found',
                    'media_type': 'cd',
                    'editions': {
                      'cd': {'status': 'found', 'media_type': 'cd'},
                      'vinyl': {'status': 'found', 'media_type': 'vinyl'},
                    },
                  },
                ),
              ),
            ),
    ),
  );
}
