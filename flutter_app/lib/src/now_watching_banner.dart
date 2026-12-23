import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'i18n.dart';
import 'theme.dart';

/// Bandeau « Qui regarde quoi » — présence live des autres utilisateurs.
/// Polling léger toutes les 15 s sur /api/now-watching.
class NowWatchingBanner extends StatefulWidget {
  const NowWatchingBanner({super.key});
  @override
  State<NowWatchingBanner> createState() => _NowWatchingBannerState();
}

class _NowWatchingBannerState extends State<NowWatchingBanner> with SingleTickerProviderStateMixin {
  List<Map<String, dynamic>> _list = const [];
  Timer? _timer;
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    // Ticker du point rouge : NE PAS le lancer tout de suite. Le bandeau est masqué quand
    // personne ne regarde (cas courant) → sinon le Ticker tournait à chaque frame pour rien.
    // _poll le démarre/arrête selon la présence de spectateurs.
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  Future<void> _poll() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    final l = await api.nowWatching();
    if (!mounted) return;
    setState(() => _list = l);
    // Anime le point rouge SEULEMENT quand le bandeau est visible (des spectateurs).
    if (l.isEmpty) {
      _pulse.stop();
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_list.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 2),
      child: SizedBox(
        height: 66,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: _list.length,
          separatorBuilder: (_, __) => const SizedBox(width: 10),
          itemBuilder: (c, i) => _chip(_list[i]),
        ),
      ),
    );
  }

  Widget _chip(Map<String, dynamic> w) {
    final api = context.read<AppState>().api;
    final name = '${w['username'] ?? ''}';
    final label = '${w['label'] ?? ''}';
    final poster = '${w['poster'] ?? ''}';
    final mins = ((w['position'] as num?)?.toInt() ?? 0) ~/ 60;
    return Container(
      padding: const EdgeInsets.fromLTRB(7, 6, 16, 6),
      decoration: BoxDecoration(
        color: CV.surface.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x22FFFFFF)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (poster.isNotEmpty && api != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: CachedNetworkImage(
              imageUrl: api.imageUrl(poster, size: 'w185'), width: 36, height: 54, fit: BoxFit.cover,
              memCacheWidth: decodeCap(context, 36),
              errorWidget: (c, u, e) => Container(width: 36, height: 54, color: CV.bg),
            ),
          ),
        const SizedBox(width: 10),
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            FadeTransition(
              opacity: Tween(begin: 0.35, end: 1.0).animate(_pulse),
              child: Container(width: 8, height: 8,
                  decoration: const BoxDecoration(color: Color(0xFFEF4444), shape: BoxShape.circle)),
            ),
            const SizedBox(width: 6),
            Text(name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
            Text(tr('  regarde'), style: const TextStyle(color: CV.text3, fontSize: 12)),
          ]),
          const SizedBox(height: 3),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text('$label  ·  $mins min', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: CV.text2, fontSize: 12.5, fontWeight: FontWeight.w600)),
          ),
        ]),
      ]),
    );
  }
}
