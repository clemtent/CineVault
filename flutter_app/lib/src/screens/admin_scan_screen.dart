import '../i18n.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';

/// Écran ADMIN : lance un scan de la bibliothèque (films + séries) et suit l'avancement.
class AdminScanScreen extends StatefulWidget {
  const AdminScanScreen({super.key});
  @override
  State<AdminScanScreen> createState() => _AdminScanScreenState();
}

class _AdminScanScreenState extends State<AdminScanScreen> {
  bool _force = false;
  bool _starting = false;
  bool _loaded = false;
  Map<String, dynamic> _status = const {};
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() { _poll?.cancel(); super.dispose(); }

  Future<void> _refresh() async {
    final api = context.read<AppState>().api;
    Map<String, dynamic> s = const {};
    try { s = await api?.adminScanStatus() ?? {}; } catch (_) {}
    if (!mounted) return;
    setState(() { _status = s; _loaded = true; });
    if (s['running'] == true) {
      _poll ??= Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
    } else {
      _poll?.cancel(); _poll = null;
      // Scan fini → recharge le catalogue local.
      if (s['phase'] == 'terminé') context.read<AppState>().loadCatalog();
    }
  }

  Future<void> _start(String kind) async {
    setState(() => _starting = true);
    final api = context.read<AppState>().api;
    bool ok = false;
    try { ok = await api?.adminScan(kind: kind, force: _force) ?? false; } catch (_) {}
    if (!mounted) return;
    setState(() => _starting = false);
    CvToast.show(context, ok ? tr('Scan lancé') : tr('Impossible de lancer le scan (déjà en cours ?)'),
        kind: ok ? CvToastKind.info : CvToastKind.error, icon: ok ? Icons.sync_rounded : null);
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final running = _status['running'] == true;
    final phase = '${_status['phase'] ?? '—'}';
    final movies = _status['movies'] ?? 0;
    final series = _status['series'] ?? 0;
    final err = '${_status['error'] ?? ''}';
    final busy = running || _starting;
    return CvPage(
      title: tr('Scanner la bibliothèque'),
      maxWidth: 720,
      children: [
        // ── État ──
        if (!_loaded)
          const CvSkeleton(height: 84, radius: CvRadius.lg)
        else
          CvGroupCard(
            padding: EdgeInsets.all(CvSpace.padInner(f)),
            children: [
              Row(children: [
                if (running)
                  const SizedBox.square(dimension: CvSizes.iconLg,
                      child: CircularProgressIndicator(strokeWidth: 3, color: CvColors.accent))
                else
                  Icon(err.isNotEmpty ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
                      color: err.isNotEmpty ? CvColors.danger : CvColors.watched, size: CvSizes.iconLg),
                const SizedBox(width: CvSpace.s4),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(running ? 'Scan en cours · $phase' : (err.isNotEmpty ? tr('Le dernier scan a échoué') : tr('Au repos')),
                        style: CvType.title(f)),
                    const SizedBox(height: 2),
                    Text(err.isNotEmpty ? err : tr('{movies} films · {series} séries traités', {'movies': movies, 'series': series}),
                        style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
                  ]),
                ),
              ]),
              if (running) ...[
                const SizedBox(height: CvSpace.s4),
                const LinearProgressIndicator(minHeight: 4, color: CvColors.accent, backgroundColor: CvColors.progressTrack),
              ],
            ],
          ),
        // ── Options ──
        CvGroupCard(children: [
          CvSwitchTile(
            icon: Icons.manage_search_rounded,
            title: tr('Nouvelle association complète'),
            subtitle: tr('Réinterroge TMDB pour TOUS les titres (plus long) et nettoie les orphelins'),
            value: _force,
            onChanged: running ? null : (v) => setState(() => _force = v),
          ),
        ]),
        const SizedBox(height: CvSpace.s2),
        CvButton.accent(label: tr('Scanner films et séries'), icon: Icons.sync_rounded, expand: true,
            loading: _starting, autofocus: f.isTv, onPressed: busy ? null : () => _start('all'),
            disabledReason: running ? 'Scan en cours…' : null),
        const SizedBox(height: CvSpace.s3),
        Row(children: [
          Expanded(child: CvButton.secondary(label: tr('Films seulement'), icon: Icons.movie_outlined, expand: true,
              onPressed: busy ? null : () => _start('movies'))),
          const SizedBox(width: CvSpace.s3),
          Expanded(child: CvButton.secondary(label: tr('Séries seulement'), icon: Icons.live_tv_outlined, expand: true,
              onPressed: busy ? null : () => _start('series'))),
        ]),
        const SizedBox(height: CvSpace.s6),
        Text(tr('Le scan tourne sur le serveur : tu peux quitter cet écran, il continue.'),
            textAlign: TextAlign.center, style: CvType.caption(f).copyWith(color: CvColors.text3)),
      ],
    );
  }
}
