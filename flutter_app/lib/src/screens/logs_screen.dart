import '../i18n.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';

/// Journaux serveur en direct (admin) : mêmes lignes que le CMD, filtrables par niveau
/// et par texte, mis à jour toutes les 2 s. Police mono. Données via /api/admin/logs.
class LogsScreen extends StatefulWidget {
  const LogsScreen({super.key});
  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> {
  late final Api _api;
  final List<Map<String, dynamic>> _lines = [];
  int _since = 0;
  bool _paused = false;
  String _level = "";
  String _q = '';           // filtre texte (local)
  Timer? _timer;
  final _scroll = ScrollController();
  bool _inFlight = false;   // un seul appel à la fois (sinon deux réponses au même `since` = doublons)
  int _seq = 0;             // jeton de filtre : une réponse de l'ANCIEN niveau est ignorée
  int _lastSeq = 0;         // dernier n° de ligne affiché → aucune ligne ajoutée deux fois
  bool _hasNew = false;     // lignes arrivées pendant qu'on lisait plus haut
  bool _firstDone = false;

  /// Vrai si l'on est (quasiment) en bas : seul cas où l'on suit les nouvelles lignes.
  bool get _atBottom => !_scroll.hasClients ||
      _scroll.position.pixels >= _scroll.position.maxScrollExtent - 40;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _tick();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) { if (!_paused) _tick(); });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _tick() async {
    if (_inFlight) return;
    _inFlight = true;
    final seq = _seq;
    try {
      final d = await _api.adminLogs(since: _since, limit: 400, level: _level);
      if (!mounted || seq != _seq) return;   // écran fermé / filtre changé entre-temps
      if (!_firstDone) setState(() => _firstDone = true);
      final items = (d['items'] as List?) ?? [];
      final last = (d['last_seq'] as num?)?.toInt();
      // Serveur relancé : sa numérotation repart de 0 → sans ça, le dédoublonnage
      // jetterait toutes les nouvelles lignes (n° ≤ ancien _lastSeq).
      if (last != null && last < _lastSeq) _lastSeq = 0;
      if (items.isEmpty) {
        if (last != null) _since = last;
        return;
      }
      final follow = _atBottom;   // mesuré AVANT l'ajout : l'admin lisait-il le bas ?
      setState(() {
        for (final it in items) {
          if (it is! Map) continue;
          final m = Map<String, dynamic>.from(it);
          final n = (m['seq'] as num?)?.toInt() ?? 0;
          if (n > 0 && n <= _lastSeq) continue;   // déjà affichée
          if (n > _lastSeq) _lastSeq = n;
          _lines.add(m);
        }
        if (_lines.length > 1500) _lines.removeRange(0, _lines.length - 1500);
        _since = last ?? _since;
        if (!follow) _hasNew = true;
      });
      // Auto-défilement SEULEMENT si l'on était déjà en bas : on peut enfin lire une
      // erreur plus haut sans devoir mettre en pause.
      if (follow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
        });
      }
    } catch (_) {
      if (mounted && !_firstDone) setState(() => _firstDone = true);
    } finally {
      if (seq == _seq) _inFlight = false;
    }
  }

  void _toBottom() {
    setState(() => _hasNew = false);
    if (_scroll.hasClients) {
      _scroll.animateTo(_scroll.position.maxScrollExtent,
          duration: CvMotion.of(context, CvMotion.base), curve: CvMotion.inOut);
    }
  }

  Color _lvlColor(String l) {
    switch (l) {
      case "error": return CvColors.danger;
      case "warn":  return CvColors.warning;
      default:      return CvColors.text2;
    }
  }

  List<Map<String, dynamic>> get _visible {
    if (_q.isEmpty) return _lines;
    final q = _q.toLowerCase();
    return _lines.where((e) => '${e['msg']}'.toLowerCase().contains(q)).toList();
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final lines = _visible;
    final mono = CvType.caption(f).copyWith(
      fontFamily: 'monospace',
      fontFamilyFallback: const ['Cascadia Mono', 'Consolas', 'Roboto Mono', 'monospace'],
      height: 1.35,
    );
    return CvPage(
      title: tr('Journaux serveur'),
      subtitle: _paused ? 'En pause' : 'En direct',
      actions: [
        CvIconButton(
          icon: _paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
          tooltip: _paused ? 'Reprendre' : 'Pause',
          round: false,
          onPressed: () => setState(() => _paused = !_paused),
        ),
        CvIconButton(
          icon: Icons.copy_all_rounded,
          tooltip: tr('Copier'),
          round: false,
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: lines.map((e) => '${e['msg']}').join('\n')));
            if (!context.mounted) return;
            CvToast.show(context, tr('{lines} ligne{s} copiée{s2}', {'lines': lines.length, 's': lines.length > 1 ? 's' : '', 's2': lines.length > 1 ? 's' : ''}),
                kind: CvToastKind.success);
          },
        ),
        CvIconButton(
          icon: Icons.delete_sweep_outlined,
          tooltip: tr('Effacer l\'affichage'),
          round: false,
          onPressed: () => setState(() { _lines.clear(); _hasNew = false; }),
        ),
      ],
      body: Column(children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: CvSpace.gutter(f)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            CvSegmented<String>(
              segments: const [
                CvSegment('', 'Tout'), CvSegment('info', 'Infos'),
                CvSegment('warn', 'Alertes'), CvSegment('error', 'Erreurs'),
              ],
              selected: _level,
              onChanged: (v) {
                if (_level == v) return;
                // Nouveau filtre : on invalide la requête en vol (jeton) et on repart de zéro.
                setState(() { _level = v; _lines.clear(); _since = 0; _lastSeq = 0; _hasNew = false; _seq++; _inFlight = false; });
                _tick();
              },
            ),
            const SizedBox(height: CvSpace.s3),
            TextField(
              onChanged: (v) => setState(() => _q = v.trim()),
              style: CvType.bodySm(f),
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.filter_list_rounded),
                hintText: tr('Filtrer le texte…'),
              ),
            ),
            const SizedBox(height: CvSpace.s3),
          ]),
        ),
        const Divider(height: 1, color: CvColors.stroke1),
        Expanded(
          child: !_firstDone
              ? Padding(
                  padding: EdgeInsets.all(CvSpace.gutter(f)),
                  child: const CvSkeletonList(rows: 10, leading: 0, rowHeight: 28),
                )
              : lines.isEmpty
                  ? CvEmpty(
                      icon: Icons.terminal_rounded,
                      title: _q.isNotEmpty ? tr('Aucune ligne ne correspond') : 'En attente de journaux…',
                      message: _q.isNotEmpty ? tr('Modifie le filtre texte.') : null,
                    )
                  : Stack(children: [
                      NotificationListener<ScrollEndNotification>(
                        // Revenu en bas à la main → plus de « nouveaux journaux » en attente.
                        onNotification: (_) { if (_hasNew && _atBottom) setState(() => _hasNew = false); return false; },
                        child: Container(
                          color: CvColors.surface1,
                          child: ListView.builder(
                            controller: _scroll,
                            padding: EdgeInsets.fromLTRB(CvSpace.gutter(f), CvSpace.s3, CvSpace.gutter(f),
                                MediaQuery.viewPaddingOf(context).bottom + CvSpace.s12),
                            itemCount: lines.length,
                            itemBuilder: (_, i) {
                              final e = lines[i];
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 1),
                                child: SelectableText('${e['msg']}', style: mono.copyWith(color: _lvlColor('${e['level']}'))),
                              );
                            },
                          ),
                        ),
                      ),
                      if (_hasNew)
                        Positioned(
                          right: CvSpace.gutter(f),
                          bottom: MediaQuery.viewPaddingOf(context).bottom + CvSpace.s4,
                          child: CvButton.accent(
                            label: tr('Nouveaux journaux'),
                            icon: Icons.arrow_downward_rounded,
                            size: CvButtonSize.sm,
                            onPressed: _toBottom,
                          ),
                        ),
                    ]),
        ),
      ]),
    );
  }
}
