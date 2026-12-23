import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'app_state.dart';
import 'brand_icons.dart';
import 'i18n.dart';
import 'radio.dart' show appAudioBusy;
import 'theme.dart';

/// Lecteur ambiant de la bande originale (extrait 30 s en boucle, faible volume).
/// Réutilisable par les fiches film/série (auto-play à l'ouverture).
class AmbientBO {
  AudioPlayer? _p;
  bool _disposed = false;
  bool _paused = false;   // une fiche est couverte par un autre écran

  Future<void> start(dynamic api, String title,
      {double volume = 0.22, bool isSeries = false, int tmdbId = 0}) async {
    if (api == null || title.isEmpty) return;
    final pref = await SharedPreferences.getInstance();
    if (!(pref.getBool('cv_bo_autoplay') ?? true)) return;
    // Le serveur seul choisit : l'app ne devine plus de musique de son côté.
    String url = '';
    try { url = (await api.themeMusic(title, isSeries: isSeries, tmdbId: tmdbId)) ?? ''; } catch (_) {}
    // Musique ou radio en cours : pas de BO par-dessus (elle prendrait le focus audio et
    // les couperait en silence).
    if (url.isEmpty || _disposed || appAudioBusy()) return;
    try {
      final p = AudioPlayer();
      _p = p;
      await p.setReleaseMode(ReleaseMode.loop);
      await p.setVolume(0);
      await p.play(UrlSource(url));
      if (_paused) { try { await p.pause(); } catch (_) {} return; }  // déjà couvert pendant le fetch
      for (int i = 1; i <= 14; i++) {        // fondu d'entrée ~1.5 s
        await Future.delayed(const Duration(milliseconds: 110));
        if (_p != p || _disposed) { try { await p.stop(); await p.dispose(); } catch (_) {} return; }
        if (_paused) { try { await p.pause(); } catch (_) {} return; }
        try { await p.setVolume(volume * i / 14); } catch (_) { return; }
      }
    } catch (_) {}
  }

  Future<void> pause() async {
    _paused = true;
    try { await _p?.pause(); } catch (_) {}
  }

  Future<void> resume() async {
    _paused = false;
    if (_disposed || appAudioBusy()) return;
    try { await _p?.resume(); } catch (_) {}
  }

  Future<void> stop() async {
    final p = _p;
    _p = null;
    if (p != null) { try { await p.stop(); await p.dispose(); } catch (_) {} }
  }

  Future<void> dispose() async {
    _disposed = true;
    await stop();
  }
}

/// Lien direct vers la bande originale (Spotify / Apple Music / YouTube Music).
class Soundtrack {
  static const services = <String, String>{
    'spotify': 'Spotify',
    'apple':   'Apple Music',
    'ytmusic': 'YouTube Music',
  };

  static Future<void> _open(dynamic api, String service, String title, String composer, bool isSeries,
      int tmdbId) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('cv_music_service', service);
    // Nom EXACT de l'album officiel → recherche précise (fini les résultats sans rapport).
    String albumName = '', albumUrl = '';
    if (api != null) {
      try {
        final a = await api.spotifySoundtrack(title, isSeries: isSeries, tmdbId: tmdbId);
        albumName = '${a?['name'] ?? ''}';
        albumUrl = '${a?['url'] ?? ''}';
      } catch (_) {}
    }
    final query = albumName.isNotEmpty
        ? albumName
        : (composer.isNotEmpty ? '$title $composer' : '$title original soundtrack');
    final q = Uri.encodeComponent(query);
    String url;
    switch (service) {
      case 'apple':
        url = albumUrl.contains('music.apple.com') ? albumUrl : 'https://music.apple.com/search?term=$q';
        break;
      case 'ytmusic': url = 'https://music.youtube.com/search?q=$q'; break;
      default:
        url = albumUrl.contains('open.spotify.com') ? albumUrl : 'https://open.spotify.com/search/$q';
    }
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  /// Feuille glass : choisit le service (mémorise) et ouvre la BO.
  static Future<void> pick(BuildContext context, String title,
      {String composer = '', bool isSeries = false, int tmdbId = 0}) async {
    final api = context.read<AppState>().api;
    final p = await SharedPreferences.getInstance();
    final saved = p.getString('cv_music_service') ?? 'spotify';
    if (!context.mounted) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        child: GlassBlur(sigma: 30,
          child: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                  colors: [Colors.white.withValues(alpha: 0.08), const Color(0xFF0A1018).withValues(alpha: 0.62)]),
              border: const Border(top: BorderSide(color: Color(0x40FFFFFF))),
            ),
            child: SafeArea(top: false, child: Column(mainAxisSize: MainAxisSize.min, children: [
              const SizedBox(height: 10),
              Center(child: Container(width: 44, height: 4,
                  decoration: BoxDecoration(color: CV.text3, borderRadius: BorderRadius.circular(2)))),
              Padding(padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                  child: Align(alignment: Alignment.centerLeft,
                      child: Text(tr('Écouter la bande originale'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 17)))),
              for (final e in services.entries)
                ListTile(
                  leading: BrandIcon(e.key, size: 30),
                  title: Text(e.value),
                  trailing: e.key == saved ? const Icon(Icons.star_rounded, color: CV.accent, size: 18) : const Icon(Icons.open_in_new_rounded, color: CV.text3, size: 18),
                  onTap: () { Navigator.pop(ctx); _open(api, e.key, title, composer, isSeries, tmdbId); },
                ),
              const SizedBox(height: 12),
            ])),
          ),
        ),
      ),
    );
  }
}
