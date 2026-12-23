import 'package:audio_service/audio_service.dart';

import 'i18n.dart';
import 'music_controller.dart';
import 'radio.dart';

/// Fait le pont entre le lecteur (MusicController / audioplayers) et le SYSTÈME Android :
/// enregistre une VRAIE MediaSession → l'app est reconnue comme un lecteur (contrôles dans
/// la zone média du volet/écran verrouillé, boutons casque/BT, reprise média…).
/// Tourne dans l'isolate principal (audio_service ≥ 0.18) → accès direct au contrôleur.
/// RADIO (radio.dart) : tant qu'une radio est choisie, c'est ELLE que la MediaSession
/// montre (nom de la station + morceau en cours, pochette ou logo) avec des contrôles de
/// DIRECT : lecture/pause et arrêt, ni barre de temps ni titre suivant.
class CineAudioHandler extends BaseAudioHandler {
  final MusicController mc = MusicController.instance;
  final RadioController rc = RadioController.instance;
  String _lastId = '';
  String _lastRadio = '';

  CineAudioHandler() {
    mc.addListener(_broadcast);
    rc.addListener(_broadcast);
    _broadcast();
  }

  void _broadcastRadio(RadioStation s) {
    final RadioNow? n = rc.now;
    final RadioNow? t = (n != null && n.known) ? n : null;
    final String art = t != null && t.artwork.isNotEmpty ? t.artwork : rc.logoUrl(s);
    final String key = '${s.id}|${t?.artist}|${t?.headline}|$art';
    if (key != _lastRadio) {
      _lastRadio = key;
      _lastId = ''; // la musique republiera son titre quand la radio s'arrêtera
      mediaItem.add(MediaItem(
        id: 'radio:${s.id}',
        // Titre du morceau (sinon la station) ; en dessous l'artiste ET la station.
        title: t != null ? t.headline : s.name,
        artist: t != null
            ? (t.artist.isNotEmpty ? '${t.artist} · ${s.name}' : s.name)
            : [tr('En direct'), if (s.subtitle.isNotEmpty) s.subtitle].join(' · '),
        album: s.name,
        artUri: art.isEmpty ? null : Uri.tryParse(art),
        extras: const {'radio': true},
      ));
    }
    playbackState.add(playbackState.value.copyWith(
      // ⏮ ⏭ = radio précédente / suivante de la région (comme les touches d'un autoradio)
      controls: [
        MediaControl.skipToPrevious,
        if (rc.engaged) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        MediaControl.stop,
      ],
      systemActions: const {MediaAction.skipToNext, MediaAction.skipToPrevious},
      androidCompactActionIndices: const [0, 1, 2],
      processingState: rc.connecting ? AudioProcessingState.buffering : AudioProcessingState.ready,
      playing: rc.engaged,
      updatePosition: Duration.zero,
      bufferedPosition: Duration.zero,
    ));
  }

  void _broadcast() {
    final RadioStation? radio = rc.station;
    if (radio != null) {
      _broadcastRadio(radio);
      return;
    }
    _lastRadio = '';
    final t = mc.track;
    if (t != null) {
      final id = '${t['id']}';
      final dur = mc.duration > Duration.zero ? mc.duration : null;
      // MediaItem (titre/artiste/pochette/durée) — mis à jour au changement de titre
      // (ou dès que la durée devient connue).
      if (id != _lastId || (mediaItem.value?.duration == null && dur != null)) {
        _lastId = id;
        final cover = mc.coverUrl(t);
        mediaItem.add(MediaItem(
          id: id,
          title: '${t['title'] ?? ''}',
          artist: '${t['artist'] ?? ''}',
          album: '${t['album'] ?? ''}',
          duration: dur,
          artUri: cover.isEmpty ? null : Uri.tryParse(cover),
        ));
      }
    } else {
      _lastId = '';
    }
    playbackState.add(playbackState.value.copyWith(
      controls: [
        MediaControl.skipToPrevious,
        if (mc.playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.skipToNext,
        MediaAction.skipToPrevious,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: mc.hasTrack ? AudioProcessingState.ready : AudioProcessingState.idle,
      playing: mc.playing,
      updatePosition: mc.position,
    ));
  }

  // Radio choisie → les commandes système (volet, écran verrouillé, casque) vont à ELLE ;
  // suivant / précédent = radio voisine (zapping) ; un direct n'a pas de position.
  @override
  Future<void> play() => rc.active ? rc.resume() : mc.resume();

  @override
  Future<void> pause() => rc.active ? rc.pause() : mc.pauseMedia();

  @override
  Future<void> skipToNext() => rc.active ? rc.zap(1) : mc.next();

  @override
  Future<void> skipToPrevious() => rc.active ? rc.zap(-1) : mc.prev();

  @override
  Future<void> seek(Duration position) => rc.active ? Future<void>.value() : mc.seek(position);

  @override
  Future<void> stop() async {
    if (rc.active) {
      // La musique en pause (s'il y en a une) reprend sa place dans la notification ;
      // sinon _broadcast passe à « idle » et le service s'arrête.
      await rc.stop();
      return;
    }
    await mc.stop();
    await super.stop();
  }

  // ── ANDROID AUTO (navigation dans la voiture) ──────────────────────────────
  // Stations = les mix du serveur (jouent tout de suite, sans écran).
  static const List<(String, String, String)> _stations = [
    ('daily', 'Pour toi', 'Ton mix personnalisé'),
    ('discover', 'Découverte', 'Des titres à découvrir'),
    ('newforyou', 'Nouveautés', ''),
    ('fresh', 'Ajouts récents', ''),
  ];

  MediaItem _stationItem(String kind, String title, String subtitle) => MediaItem(
        id: 'mix:$kind', title: tr(title),
        artist: subtitle.isEmpty ? 'CinéVault' : tr(subtitle),
        playable: true,
        extras: const {'station': true},
      );

  @override
  Future<List<MediaItem>> getChildren(String parentMediaId, [Map<String, dynamic>? options]) async {
    // Une seule strate : la liste des stations (les tuiles Android Auto).
    return [for (final s in _stations) _stationItem(s.$1, s.$2, s.$3)];
  }

  @override
  Future<MediaItem?> getMediaItem(String mediaId) async {
    for (final s in _stations) {
      if ('mix:${s.$1}' == mediaId) return _stationItem(s.$1, s.$2, s.$3);
    }
    return mediaItem.value;
  }

  @override
  Future<void> playFromMediaId(String mediaId, [Map<String, dynamic>? extras]) async {
    if (mediaId.startsWith('mix:')) {
      await mc.playMix(mediaId.substring(4));
    }
  }

  @override
  Future<void> playFromSearch(String query, [Map<String, dynamic>? extras]) async {
    // Recherche vocale de la voiture : les titres trouvés ; rien demandé → mix perso.
    if (query.trim().isEmpty) {
      await mc.playMix('daily');
      return;
    }
    final found = await mc.api.musicSearch(query);
    final rows = (found['tracks'] as List?) ?? const [];
    if (rows.isNotEmpty) await mc.play(rows, 0);
  }
}
