import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:url_launcher/url_launcher.dart';
import 'app_state.dart';
import 'brand_icons.dart';
import 'i18n.dart';
import 'theme.dart';

/// Shazam des BO : enregistre ~6 s de son, identifie la chanson (via le serveur)
/// et propose de l'ouvrir dans Spotify.
class Shazam {
  static Future<void> identify(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      isDismissible: true,
      builder: (_) => const _ShazamSheet(),
    );
  }
}

class _ShazamSheet extends StatefulWidget {
  const _ShazamSheet();
  @override
  State<_ShazamSheet> createState() => _ShazamSheetState();
}

class _ShazamSheetState extends State<_ShazamSheet> with SingleTickerProviderStateMixin {
  final _rec = AudioRecorder();
  late final AnimationController _pulse;
  String _status = 'Initialisation…'; // français (= clé), traduit à l'affichage
  bool _listening = false;
  bool _done = false;
  Map<String, dynamic>? _result;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();
    _run();
  }

  Future<void> _run() async {
    final api = context.read<AppState>().api;
    try {
      if (!await _rec.hasPermission()) {
        setState(() { _status = 'Accès au micro refusé.'; _done = true; });
        return;
      }
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/cv_shazam.m4a';
      setState(() { _listening = true; _status = 'À l\'écoute…'; });
      await _rec.start(
        const RecordConfig(encoder: AudioEncoder.aacLc, sampleRate: 44100, numChannels: 1),
        path: path,
      );
      await Future.delayed(const Duration(seconds: 6));
      final out = await _rec.stop();
      if (!mounted) return;
      setState(() { _listening = false; _status = 'Identification…'; });
      if (out == null) {
        setState(() { _status = 'Échec de l\'enregistrement.'; _done = true; });
        return;
      }
      final bytes = await File(out).readAsBytes();
      final res = await api?.shazamRecognize(bytes);
      if (!mounted) return;
      setState(() { _done = true; _result = _parse(res); });
    } catch (_) {
      if (mounted) setState(() { _status = 'Erreur. Réessaie.'; _done = true; _listening = false; });
    }
  }

  Map<String, dynamic>? _parse(Map<String, dynamic>? r) {
    if (r == null) return null;
    final t = r['track'] ?? r['result'] ?? r;
    if (t is! Map) return null;
    final title = '${t['title'] ?? r['title'] ?? ''}'.trim();
    if (title.isEmpty) return null;
    final artist = '${t['subtitle'] ?? t['artist'] ?? ''}'.trim();
    String cover = '';
    if (t['images'] is Map) cover = '${t['images']['coverart'] ?? t['images']['background'] ?? ''}';
    String spotify = '';
    final hub = t['hub'];
    if (hub is Map) {
      for (final coll in [hub['options'], hub['actions'], hub['providers']]) {
        if (coll is List) {
          for (final o in coll) {
            if (o is Map) {
              final uri = '${o['uri'] ?? o['href'] ?? ''}';
              final type = '${o['type'] ?? o['caption'] ?? ''}'.toLowerCase();
              if (uri.contains('spotify') || type.contains('spotify')) { spotify = uri; break; }
            }
          }
        }
        if (spotify.isNotEmpty) break;
      }
    }
    return {'title': title, 'artist': artist, 'cover': cover, 'spotify': spotify};
  }

  Future<void> _openSpotify() async {
    final r = _result;
    if (r == null) return;
    final direct = '${r['spotify'] ?? ''}';
    final q = Uri.encodeComponent('${r['title']} ${r['artist']}');
    final url = direct.startsWith('spotify') || direct.contains('open.spotify')
        ? direct
        : 'https://open.spotify.com/search/$q';
    try { await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication); } catch (_) {}
  }

  @override
  void dispose() {
    _pulse.dispose();
    _rec.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
      child: GlassBlur(sigma: 30,
        child: Container(
          width: double.infinity,
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                colors: [Colors.white.withValues(alpha: 0.08), const Color(0xFF0A1018).withValues(alpha: 0.66)]),
            border: const Border(top: BorderSide(color: Color(0x40FFFFFF))),
          ),
          child: SafeArea(top: false, child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Center(child: Container(width: 44, height: 4,
                  decoration: BoxDecoration(color: CV.text3, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 22),
              if (!_done) ...[
                _pulseMic(),
                const SizedBox(height: 24),
                Text(tr(_status), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Text(tr('Approche le téléphone du son.'), style: const TextStyle(color: CV.text3, fontSize: 13)),
              ] else if (_result != null)
                _resultView(_result!)
              else ...[
                const Icon(Icons.music_off_rounded, size: 54, color: CV.text3),
                const SizedBox(height: 14),
                Text(_status == 'Identification…' ? tr('Aucune chanson identifiée.') : tr(_status),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 16),
                _retryBtn(),
              ],
            ]),
          )),
        ),
      ),
    );
  }

  Widget _pulseMic() => SizedBox(
        width: 130, height: 130,
        child: AnimatedBuilder(
          animation: _pulse,
          builder: (c, _) {
            final v = _listening ? _pulse.value : 0.0;
            return Stack(alignment: Alignment.center, children: [
              for (final d in [0.0, 0.4])
                Container(
                  width: 90 + ((v + d) % 1.0) * 60,
                  height: 90 + ((v + d) % 1.0) * 60,
                  decoration: BoxDecoration(shape: BoxShape.circle,
                      color: CV.accent.withValues(alpha: (1 - ((v + d) % 1.0)) * 0.22)),
                ),
              Container(
                width: 78, height: 78,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: CV.accent),
                child: const Icon(Icons.mic_rounded, color: Color(0xFF04121C), size: 38),
              ),
            ]);
          },
        ),
      );

  Widget _resultView(Map<String, dynamic> r) {
    final cover = '${r['cover'] ?? ''}';
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (cover.isNotEmpty)
        ClipRRect(borderRadius: BorderRadius.circular(16),
            child: CachedNetworkImage(imageUrl: cover, width: 150, height: 150, fit: BoxFit.cover,
                errorWidget: (c, u, e) => Container(width: 150, height: 150, color: CV.surface))),
      const SizedBox(height: 18),
      Text('${r['title']}', textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
      if ('${r['artist']}'.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text('${r['artist']}', style: const TextStyle(color: CV.text2, fontSize: 15)),
      ],
      const SizedBox(height: 22),
      InkWell(
        borderRadius: BorderRadius.circular(26),
        onTap: _openSpotify,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
          decoration: BoxDecoration(color: const Color(0xFF1DB954), borderRadius: BorderRadius.circular(26)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const BrandIcon('spotify', size: 22),
            const SizedBox(width: 9),
            Text(tr('Ouvrir dans Spotify'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14.5)),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      _retryBtn(),
    ]);
  }

  Widget _retryBtn() => TextButton.icon(
        onPressed: () { setState(() { _done = false; _result = null; _status = 'Initialisation…'; }); _run(); },
        icon: const Icon(Icons.refresh_rounded, color: CV.text2, size: 18),
        label: Text(tr('Réessayer'), style: const TextStyle(color: CV.text2)),
      );
}
