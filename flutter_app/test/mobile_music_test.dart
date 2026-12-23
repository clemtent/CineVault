import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:cinevault/src/api.dart';
import 'package:cinevault/src/app_state.dart';
import 'package:cinevault/src/downloads.dart';
import 'package:cinevault/src/design/cv_nav.dart';
import 'package:cinevault/src/music_album_view.dart';
import 'package:cinevault/src/music_physical_art.dart';
import 'package:cinevault/src/music_lyrics_view.dart';
import 'package:cinevault/src/music_controller.dart';
import 'package:cinevault/src/music_lyrics_data.dart';
import 'package:cinevault/src/screens/music_screen.dart';
import 'package:cinevault/src/theme.dart';

class _MusicApi extends Api {
  _MusicApi() : super('http://mobile.test');
  int albumsCalls = 0, trackCalls = 0, editionCalls = 0;
  int trackCount = 300;
  Completer<List<dynamic>>? delayed;
  final albums = List.generate(
    120,
    (i) => {
      'key': 'album-$i',
      'album': 'Album $i',
      'artist': 'Artiste $i',
      'year': 2024,
      'cover_id': 'cover-$i',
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
  Future<String?> mvForTrack(String title, String artist) async => null;
  @override
  Future<Map<String, dynamic>> musicArtistProfile(String name) async => {};
  @override
  Future<List<dynamic>> musicArtistTop(String name) async => [];
  @override
  Future<List<dynamic>> musicArtistSimilar(String name) async => [];
  @override
  String musicArtistImgUrl(String name) => '';
  @override
  Future<Map<String, dynamic>> jamGet(
    String path, {
    Map<String, dynamic>? query,
  }) async => {};
  @override
  Future<List<dynamic>> musicAlbums({String artist = ''}) async {
    albumsCalls++;
    return albums;
  }

  @override
  Future<List<dynamic>> musicAlbum(String key) async {
    trackCalls++;
    return delayed?.future ??
        List.generate(
          trackCount,
          (i) => {
            'id': 'track-$i',
            'track_no': i + 1,
            'title': 'Titre $i avec un nom suffisamment long',
            'artist': 'Artiste principal et invité',
            'duration': 204,
            'has_lrc': 1,
          },
        );
  }

  @override
  String musicCoverUrl(String id) => '';
  @override
  Future<dynamic> webMediaRequest(
    String method,
    String path,
    dynamic body,
  ) async {
    editionCalls++;
    return {'items': {}, 'albums': {}};
  }
}

Widget _app(Widget child, {double scale = 1, bool reduced = false}) =>
    MaterialApp(
      theme: ThemeData.dark().copyWith(
        extensions: [const CvTokens(format: CvFormat.phone)],
      ),
      builder: (context, content) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: reduced,
        ),
        child: content!,
      ),
      home: Scaffold(backgroundColor: CvColors.bg, body: child),
    );

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

const _cover = DecoratedBox(
  decoration: BoxDecoration(
    gradient: LinearGradient(colors: [Color(0xffae492a), Color(0xff171c36)]),
  ),
  child: Center(
    child: Icon(Icons.album_rounded, size: 54, color: Colors.white),
  ),
);
const _both = {
  'status': 'found',
  'media_type': 'cd',
  'editions': {
    'cd': {'status': 'found', 'media_type': 'cd'},
    'vinyl': {'status': 'found', 'media_type': 'vinyl'},
  },
};

class _ArtProbe extends StatefulWidget {
  const _ArtProbe(this.mounted, this.widths);
  final VoidCallback mounted;
  final List<double> widths;
  @override
  State<_ArtProbe> createState() => _ArtProbeState();
}

class _ArtProbeState extends State<_ArtProbe> {
  @override
  void initState() {
    super.initState();
    widget.mounted();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) {
      widget.widths.add(box.maxWidth);
      return _cover;
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers'),
      (call) async {
        if (call.method == 'create') {
          final id = (call.arguments as Map)['playerId'];
          messenger.setMockMethodCallHandler(
            MethodChannel('xyz.luan/audioplayers/events/$id'),
            (_) async => null,
          );
        }
        return null;
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global/events'),
      (_) async => null,
    );
  });

  test(
    'Les supports proposés proviennent des éditions ; les URL étrangères sont refusées',
    () {
      expect(const MusicPhysicalEdition({}).formats, isEmpty);
      expect(const MusicPhysicalEdition(_both).formats, ['vinyl', 'cd']);
      expect(
        const MusicPhysicalEdition({
          'media_type': 'vinyl',
          'status': 'pending',
        }).formats,
        isEmpty,
      );
      expect(
        const MusicPhysicalEdition({
          'artwork': {
            'medium': {'url': 'https://external.test/disc.png'},
          },
        }).art('cd', 'medium'),
        '',
      );
    },
  );

  for (final size in [
    const Size(320, 230),
    const Size(390, 320),
    const Size(600, 230),
    const Size(400, 145),
  ]) {
    testWidgets(
      'Le CD $size s’ouvre et se referme au toucher sans scan ni souris',
      (tester) async {
        _size(tester, size);
        await tester.pumpWidget(_app(const MusicPhysicalArt(cover: _cover)));
        final lid = find.byKey(const ValueKey('cd-hinged-lid'));
        final closed = tester.getRect(lid);
        await tester.tap(find.byKey(const ValueKey('physical-art-touch')));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('Fermer le boîtier CD'), findsOneWidget);
        final open = tester.getRect(lid);
        expect(open.width, lessThanOrEqualTo(closed.width + 2));
        expect(open.left, greaterThanOrEqualTo(0));
        expect(open.right, lessThanOrEqualTo(size.width));
        final layers = tester.widget<Stack>(
          find.byWidgetPredicate(
            (w) =>
                w is Stack &&
                w.children.any((c) => c.key == const ValueKey('cd-tray-layer')),
          ),
        );
        expect(layers.children.last.key, const ValueKey('cd-tray-layer'));
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('physical-art-touch')));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('Ouvrir le boîtier CD'), findsOneWidget);
      },
    );
  }

  testWidgets('CD/vinyle : choix réel, ouverture tactile et mouvement réduit', (
    tester,
  ) async {
    _size(tester, const Size(320, 300));
    await tester.pumpWidget(
      _app(
        const MusicPhysicalArt(cover: _cover, physical: _both),
        scale: 1.8,
        reduced: true,
      ),
    );
    expect(find.text('Vinyle'), findsNothing);
    expect(find.text('CD'), findsNothing);
    await tester.tap(find.byTooltip('Options du support'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CheckedPopupMenuItem<String> && w.value == 'vinyl',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('physical-art-touch')));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Ranger le vinyle'), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Les requêtes d’édition simultanées sont partagées et mises en cache',
    (tester) async {
      final api = _MusicApi();
      final a = MusicPhysicalCache.load(
        api,
        'test-coalesced',
        'album-coalesced',
      );
      final b = MusicPhysicalCache.load(
        api,
        'autre-piste-du-meme-album',
        'album-coalesced',
      );
      await tester.pump();
      await a;
      await b;
      await MusicPhysicalCache.load(api, 'test-coalesced', 'album-coalesced');
      expect(api.editionCalls, 1);
    },
  );

  testWidgets('Le support choisi reste le même dans l’album et le lecteur', (
    tester,
  ) async {
    _size(tester, const Size(360, 320));
    final api = _MusicApi();
    await tester.pumpWidget(
      _app(
        MusicPhysicalArt(
          key: const ValueKey('album'),
          api: api,
          albumKey: 'support-partage',
          trackId: 'piste-a',
          cover: _cover,
          physical: _both,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Options du support'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CheckedPopupMenuItem<String> && w.value == 'vinyl',
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      _app(
        MusicPhysicalArt(
          key: const ValueKey('lecteur'),
          api: api,
          albumKey: 'support-partage',
          trackId: 'piste-b',
          cover: _cover,
          physical: _both,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Sortir le vinyle'), findsOneWidget);
    expect(api.editionCalls, 1);
  });

  for (final size in [
    const Size(320, 568),
    const Size(390, 844),
    const Size(844, 390),
  ]) {
    testWidgets(
      'Paroles $size : toute la hauteur, en-tête original et aucun second lecteur',
      (tester) async {
        _size(tester, size);
        final mc = MusicController.instance;
        final track = mc.track, lyrics = mc.lyricsData, lines = mc.lrc;
        mc.track = {
          'id': 'lyrics-layout',
          'title': 'Titre de la chanson',
          'artist': 'Artiste de la chanson',
        };
        mc.lyricsData = const MusicLyricsData(
          plain: 'Les mots doivent rester visibles',
        );
        mc.lrc = [const LrcLine(0, 'Les mots doivent rester visibles')];
        await tester.pumpWidget(
          _app(
            const MusicLyricsFullscreen(),
            scale: size.width == 320 ? 1.5 : 1,
          ),
        );
        await tester.pump();
        expect(
          tester.getSize(find.byType(CvMusicLyrics)).height,
          greaterThan(size.height * .6),
        );
        expect(find.text('Titre de la chanson'), findsOneWidget);
        expect(find.text('Artiste de la chanson'), findsOneWidget);
        expect(find.byType(Slider), findsNothing);
        expect(find.byTooltip('Titre précédent'), findsNothing);
        expect(find.byTooltip('Titre suivant'), findsNothing);
        expect(find.byTooltip('Fermer le karaoké'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        mc.track = track;
        mc.lyricsData = lyrics;
        mc.lrc = lines;
      },
    );
  }

  testWidgets(
    'Le micro bascule les paroles dans le lecteur ; CD/vinyle reste dans ⋮',
    (tester) async {
      _size(tester, const Size(360, 800));
      final mc = MusicController.instance;
      final oldTrack = mc.track,
          oldQueue = mc.queue,
          oldIndex = mc.index,
          oldLyrics = mc.lyricsData;
      final oldLines = mc.lrc, oldPlain = mc.plainLyrics;
      mc.attach(_MusicApi());
      mc.track = {
        'id': 'native-toggle',
        'title': 'Titre du lecteur',
        'artist': 'Artiste',
        'duration': 200,
        'physical': _both,
      };
      mc.queue = [mc.track!];
      mc.index = 0;
      mc.lyricsData = const MusicLyricsData(plain: 'Les paroles du lecteur');
      mc.plainLyrics = 'Les paroles du lecteur';
      mc.lrc = [];
      await tester.pumpWidget(_app(const NowPlayingScreen()));
      await tester.pumpAndSettle();
      expect(find.byType(CvMusicLyrics), findsNothing);
      expect(find.text('CD'), findsNothing);
      expect(find.text('Vinyle'), findsNothing);
      await tester.tap(find.byTooltip('Afficher les paroles'));
      await tester.pumpAndSettle();
      expect(find.byType(CvMusicLyrics), findsOneWidget);
      expect(tester.getSize(find.byType(CvMusicLyrics)).height, 340);
      expect(find.text('Les paroles du lecteur'), findsOneWidget);
      await tester.tap(find.byTooltip('Afficher la pochette'));
      await tester.pumpAndSettle();
      expect(find.byType(CvMusicLyrics), findsNothing);
      await tester.tap(find.byTooltip("Plus d'options"));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Support · Vinyle'));
      await tester.tap(find.text('Support · Vinyle'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Sortir le vinyle'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      mc.track = oldTrack;
      mc.queue = oldQueue;
      mc.index = oldIndex;
      mc.lyricsData = oldLyrics;
      mc.lrc = oldLines;
      mc.plainLyrics = oldPlain;
    },
  );

  testWidgets('Le mode Performance arrête la rotation déjà en cours', (
    tester,
  ) async {
    _size(tester, const Size(360, 320));
    final previous = PerfMode.on.value;
    PerfMode.on.value = false;
    addTearDown(() => PerfMode.on.value = previous);
    await tester.pumpWidget(
      _app(
        const MusicPhysicalArt(
          cover: _cover,
          playing: true,
          physical: {'status': 'found', 'media_type': 'vinyl'},
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    PerfMode.on.value = true;
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Le CD garde les pochettes montées et un décodage fixe pendant toute l’ouverture',
    (tester) async {
      _size(tester, const Size(360, 320));
      var mounts = 0;
      final widths = <double>[];
      await tester.pumpWidget(
        _app(MusicPhysicalArt(cover: _ArtProbe(() => mounts++, widths))),
      );
      final initialMounts = mounts;
      expect(initialMounts, 3);
      for (var cycle = 0; cycle < 2; cycle++) {
        await tester.tap(find.byKey(const ValueKey('physical-art-touch')));
        for (var frame = 0; frame < 42; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            mounts,
            initialMounts,
            reason: 'Aucune face ne doit recharger à la charnière',
          );
          expect(tester.takeException(), isNull);
        }
      }
      expect(widths.toSet(), {300.0});
    },
  );

  for (final size in [const Size(320, 640), const Size(390, 844)]) {
    testWidgets(
      'Mini-lecteur $size : quatre gestes distincts, y compris lents',
      (tester) async {
        _size(tester, size);
        final actions = <String>[];
        await tester.pumpWidget(
          _app(
            Align(
              alignment: Alignment.bottomCenter,
              child: CvMusicMiniGestures(
                trackId: 'gesture',
                onNext: () => actions.add('next'),
                onPrevious: () => actions.add('previous'),
                onLike: () => actions.add('like'),
                onClose: () => actions.add('close'),
                child: const SizedBox(
                  height: 64,
                  width: double.infinity,
                  child: ColoredBox(color: Colors.black),
                ),
              ),
            ),
          ),
        );
        Future<void> swipe(double dx) async {
          final rect = tester.getRect(
            find.byKey(const ValueKey('music-mini-swipe')),
          );
          final start = Offset(
            dx < 0 ? rect.right - 20 : rect.left + 20,
            rect.center.dy,
          );
          final g = await tester.startGesture(start);
          await g.moveBy(Offset(dx.sign * 24, 0));
          for (var step = 0; step < 8; step++) {
            await tester.pump(const Duration(milliseconds: 110));
            await g.moveBy(Offset((dx - dx.sign * 24) / 8, 0));
          }
          await g.up();
          await tester.pumpAndSettle();
        }

        await swipe(-90);
        await swipe(90);
        await swipe(-size.width * .78);
        await swipe(size.width * .78);
        expect(actions, ['next', 'previous', 'like', 'close']);
        await tester.drag(
          find.byKey(const ValueKey('music-mini-swipe')),
          const Offset(0, -120),
        );
        expect(actions.length, 4);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Mini-lecteur : pochette centrée, texte et pause contenus dans 64 dp',
    (tester) async {
      _size(tester, const Size(360, 740));
      final mc = MusicController.instance;
      final old = mc.track;
      final oldCover = CvMiniPlayer.localCover;
      mc.track = {
        'id': 'local:mini',
        'local': true,
        'title': 'Un long titre de musique',
        'artist': 'Artiste',
      };
      CvMiniPlayer.localCover = (_, __) => const ColoredBox(
        key: ValueKey('mini-cover-test'),
        color: Colors.blue,
      );
      await tester.pumpWidget(
        _app(
          const Center(child: CvMiniPlayer(style: CvMiniPlayerStyle.embedded)),
        ),
      );
      await tester.pumpAndSettle();
      final art = tester.getRect(find.byKey(const ValueKey('mini-cover-test')));
      final mini = tester.getRect(
        find.byKey(const ValueKey('music-mini-swipe')),
      );
      expect(mini.height, 64);
      expect(art.center.dy, mini.center.dy);
      expect(art.top - mini.top, 8);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      mc.track = old;
      CvMiniPlayer.localCover = oldCover;
    },
  );

  testWidgets(
    'La file de lecture défile jusqu’au dernier titre dans une seule liste bornée',
    (tester) async {
      _size(tester, const Size(360, 800));
      final mc = MusicController.instance;
      final oldTrack = mc.track, oldQueue = mc.queue, oldIndex = mc.index;
      mc.attach(_MusicApi());
      mc.queue = List.generate(
        100,
        (i) => {
          'id': 'queue-$i',
          'title': 'Piste en file $i',
          'artist': 'Artiste',
          'duration': 200,
        },
      );
      mc.track = Map<String, dynamic>.from(mc.queue.first);
      mc.index = 0;
      await tester.pumpWidget(_app(const NowPlayingScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip("File d'attente").first);
      await tester.pumpAndSettle();
      final list = find.byType(AnimatedList);
      expect(list, findsOneWidget);
      expect(tester.widget<AnimatedList>(list).shrinkWrap, isFalse);
      final scroll = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('Piste en file 99'),
        600,
        scrollable: scroll,
        maxScrolls: 30,
      );
      await tester.ensureVisible(find.text('Piste en file 99'));
      expect(
        tester.getRect(find.text('Piste en file 99')).bottom,
        lessThan(800),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      mc.track = oldTrack;
      mc.queue = oldQueue;
      mc.index = oldIndex;
    },
  );

  for (final size in [
    const Size(320, 568),
    const Size(390, 844),
    const Size(844, 390),
  ]) {
    testWidgets(
      'Album $size : défilement unique, titres accessibles et construction bornée',
      (tester) async {
        _size(tester, size);
        var played = -1, built = 0;
        await tester.pumpWidget(
          _app(
            Column(
              children: [
                const SizedBox(
                  height: 64,
                  child: Center(child: Text('Musique · Albums')),
                ),
                Expanded(
                  child: MusicAlbumView(
                    title: 'Un album au titre particulièrement long',
                    artist: 'Artiste et invités',
                    subtitle: '2024 · 300 titres',
                    onArtist: () {},
                    background: _cover,
                    art: const MusicPhysicalArt(cover: _cover),
                    bottomInset: 145,
                    actions: Wrap(
                      children: [
                        FilledButton(
                          onPressed: () {},
                          child: const Text('Écouter l’album'),
                        ),
                      ],
                    ),
                    itemCount: 300,
                    itemBuilder: (context, index) {
                      built++;
                      return ListTile(
                        leading: const SizedBox(
                          width: 40,
                          height: 40,
                          child: _cover,
                        ),
                        title: Text('Titre $index', maxLines: 2),
                        subtitle: const Text('Artiste · 3:24'),
                        trailing: IconButton(
                          onPressed: () {},
                          icon: const Icon(Icons.more_vert),
                        ),
                        onTap: () => played = index,
                      );
                    },
                  ),
                ),
              ],
            ),
            scale: size.width == 320 ? 1.6 : 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(built, lessThan(25));
        await tester.scrollUntilVisible(
          find.text('Titre 8'),
          220,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('Titre 8'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Titre 8'));
        expect(played, 8);
        expect(find.text('Titre 299'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Bibliothèque réelle : aucun WebView, retour immédiat et liste d’album virtuelle',
    (tester) async {
      _size(tester, const Size(360, 740));
      final api = _MusicApi();
      final app = AppState()..api = api;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: app),
            ChangeNotifierProvider(create: (_) => Downloads()),
          ],
          child: _app(const MusicScreen(initialTab: 1)),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.albumsCalls, 1);
      expect(find.text('Album 0'), findsOneWidget);
      await tester.tap(find.text('Album 0'));
      await tester.pumpAndSettle();
      expect(find.byType(MusicAlbumView), findsOneWidget);
      expect(find.byType(MusicPhysicalArt), findsOneWidget);
      expect(api.trackCalls, 1);
      await tester.scrollUntilVisible(
        find.text('Titre 4 avec un nom suffisamment long'),
        160,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.text('Titre 299 avec un nom suffisamment long'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Retour'));
      await tester.pumpAndSettle();
      expect(api.albumsCalls, 1);
      await tester.tap(find.text('Album 0'));
      await tester.pumpAndSettle();
      expect(api.trackCalls, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Une réponse d’album tardive ne rouvre pas la page quittée', (
    tester,
  ) async {
    _size(tester, const Size(360, 740));
    final api = _MusicApi()..delayed = Completer();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppState()..api = api),
          ChangeNotifierProvider(create: (_) => Downloads()),
        ],
        child: _app(const MusicScreen(initialTab: 1)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Album 0'));
    await tester.pump();
    await tester.tap(find.byTooltip('Retour'));
    await tester.pump();
    api.delayed!.complete([
      {'id': 'late', 'title': 'Réponse périmée'},
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(MusicAlbumView), findsNothing);
    expect(find.text('Album 0'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Le bas de l’album reste au-dessus de la barre et du mini-lecteur étendus',
    (tester) async {
      _size(tester, const Size(360, 740));
      final api = _MusicApi()..trackCount = 8;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AppState()..api = api),
            ChangeNotifierProvider(create: (_) => Downloads()),
          ],
          child: _app(
            Scaffold(
              extendBody: true,
              bottomNavigationBar: const SizedBox(
                key: ValueKey('bar-under-album'),
                height: 130,
                child: ColoredBox(color: Colors.black),
              ),
              body: const MusicScreen(initialTab: 1),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Album 0'));
      await tester.pumpAndSettle();
      final barTop = tester
          .getTopLeft(find.byKey(const ValueKey('bar-under-album')))
          .dy;
      expect(
        tester.getBottomRight(find.byType(MusicAlbumView)).dy,
        lessThanOrEqualTo(barTop),
      );
      final last = find.text('Titre 7 avec un nom suffisamment long');
      await tester.scrollUntilVisible(
        last,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      expect(tester.getBottomRight(last).dy, lessThan(barTop));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
