import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

/// Enregistrements de la TV en direct : dossier où ranger les émissions enregistrées,
/// limites (anti-abus) et retour en arrière dans le direct. Réglages lus et écrits
/// par le canal local du serveur (`/recordings-settings`), appliqués tout de suite.
class RecordingSettings extends StatefulWidget {
  const RecordingSettings({super.key, required this.controller});

  final ServerController controller;

  @override
  State<RecordingSettings> createState() => _RecordingSettingsState();
}

class _Limit {
  const _Limit(this.key, this.label, this.help, this.values, {this.unit = ''});
  final String key, label, help, unit;
  final List<int> values;
}

List<_Limit> get _limits => [
  _Limit('max_parallel', tr('Enregistrements en même temps'), tr('Tous les comptes ensemble.'),
      [1, 2, 3, 4, 6]),
  _Limit('max_per_user', tr('Programmés par compte'), tr('À venir et en cours.'),
      [5, 10, 20, 30, 50, 100]),
  _Limit('max_rules_per_user', tr('Séries suivies par compte'),
      tr('« Toujours enregistrer cette émission ».'), [0, 3, 5, 10, 20]),
  _Limit('max_hours', tr('Durée maximale'), tr('D’un seul enregistrement.'), [1, 2, 3, 4, 6, 8],
      unit: 'h'),
  _Limit('quota_gb', tr('Espace total des enregistrements'),
      tr('Au-delà, plus rien ne s’enregistre.'), [50, 100, 200, 300, 500, 1000, 2000],
      unit: cvUnit('Go')),
  _Limit('keep_free_gb', tr('Espace libre à garder sur le disque'), tr('Sécurité.'),
      [10, 20, 50, 100], unit: cvUnit('Go')),
  _Limit('pre_minutes', tr('Marge avant le début'), tr('Les horaires ne sont jamais exacts.'),
      [0, 1, 2, 5], unit: 'min'),
  _Limit('post_minutes', tr('Marge après la fin'), tr('Pour ne pas couper la fin.'),
      [0, 2, 3, 5, 10, 15], unit: 'min'),
  _Limit('timeshift_minutes', tr('Retour en arrière dans le direct'),
      tr('0 = désactivé (seulement la mémoire courte).'), [0, 30, 60, 120, 180, 240],
      unit: 'min'),
  _Limit('timeshift_max', tr('Chaînes en retour en arrière en même temps'),
      tr('Une capture par chaîne regardée.'), [1, 2, 3, 4, 6]),
];

class _RecordingSettingsState extends State<RecordingSettings> {
  final _folder = TextEditingController();
  Json _s = {};
  bool _loading = true, _saving = false;
  String? _error, _folderError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _folder.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final s = await widget.controller
          .request('/recordings-settings', timeout: const Duration(seconds: 12));
      if (!mounted) return;
      setState(() {
        _s = s;
        _folder.text = '${s['folder'] ?? ''}';
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = widget.controller.online
            ? tr('Réglages indisponibles : {error}', {'error': e})
            : tr('Démarre le serveur pour régler les enregistrements.'));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save(Json change) async {
    setState(() {
      _saving = true;
      _folderError = null;
    });
    try {
      final s = await widget.controller.request('/recordings-settings',
          data: change, timeout: const Duration(seconds: 20));
      if (!mounted) return;
      setState(() {
        _s = s;
        _folder.text = '${s['folder'] ?? ''}';
      });
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Réglages des enregistrements enregistrés.'))));
    } on ConsoleRequestError catch (e) {
      if (!mounted) return;
      if (change.containsKey('folder')) {
        setState(() => _folderError = e.message);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(tr('Enregistrement impossible : {error}', {'error': e}))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickFolder() async {
    final path = await getDirectoryPath(
      confirmButtonText: tr('Ranger les enregistrements ici'),
      initialDirectory: _folder.text.isEmpty ? null : _folder.text,
    );
    if (path == null || !mounted) return;
    _folder.text = path;
    await _save({'folder': path});
  }

  static String _gb(num bytes) {
    final g = bytes / (1024 * 1024 * 1024);
    return g >= 100 ? '${g.round()} ${cvUnit('Go')}' : '${decimal(g.toDouble())} ${cvUnit('Go')}';
  }

  Widget _limitField(_Limit l) {
    final raw = _s[l.key];
    final value = raw is num ? raw.toInt() : null;
    final values = {...l.values, if (value != null) value}.toList()..sort();
    String label(int v) => l.key == 'timeshift_minutes' && v == 0
        ? tr('Désactivé')
        : l.unit.isEmpty
            ? '$v'
            : '$v ${l.unit}';
    return SizedBox(
      width: 300,
      child: InputDecorator(
        decoration: InputDecoration(labelText: l.label, helperText: l.help),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<int>(
            key: ValueKey('rec-${l.key}'),
            value: value,
            isDense: true,
            isExpanded: true,
            items: [
              for (final v in values) DropdownMenuItem(value: v, child: Text(label(v))),
            ],
            onChanged: _saving || value == null
                ? null
                : (v) {
                    if (v != null && v != value) _save({l.key: v});
                  },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final used = (_s['used_bytes'] as num?) ?? 0;
    final free = (_s['free_bytes'] as num?) ?? -1;
    final quota = ((_s['quota_gb'] as num?) ?? 0) * 1024 * 1024 * 1024;
    final ratio = quota > 0 ? (used / quota).clamp(0.0, 1.0).toDouble() : 0.0;
    final folderOk = _s['folder_ok'] == true;
    return box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              iconBadge(Icons.fiber_manual_record_rounded, red, size: 35),
              const SizedBox(width: 10),
              Expanded(
                child: section(
                  tr('Enregistrements TV'),
                  tr('Où ranger les émissions enregistrées depuis le guide, et les limites.'),
                ),
              ),
              IconButton(
                tooltip: tr('Actualiser'),
                onPressed: _loading ? null : _load,
                icon: const Icon(Icons.refresh_rounded, size: 19),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (_loading && _s.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (_error != null && _s.isEmpty)
            Text(_error!, style: const TextStyle(color: muted))
          else ...[
            TextField(
              key: const ValueKey('rec-folder'),
              controller: _folder,
              enabled: !_saving,
              onSubmitted: (v) => _save({'folder': v.trim()}),
              decoration: InputDecoration(
                labelText: tr('Dossier des enregistrements'),
                hintText: tr(r'D:\Enregistrements TV'),
                errorText: _folderError,
                prefixIcon: Icon(folderOk ? Icons.folder_rounded : Icons.folder_off_outlined,
                    size: 19, color: folderOk ? green : red),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: tr('Choisir un dossier'),
                      onPressed: _saving ? null : _pickFolder,
                      icon: const Icon(Icons.folder_open_outlined, size: 19),
                    ),
                    IconButton(
                      tooltip: tr('Enregistrer le dossier'),
                      onPressed: _saving ? null : () => _save({'folder': _folder.text.trim()}),
                      icon: const Icon(Icons.save_outlined, size: 19),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 7),
            Text(
              tr(
                'Chaque émission va dans son propre dossier (ex. « TVA Nouvelles »), en .mp4. Les enregistrements déjà faits restent où ils sont si tu changes de dossier.',
              ),
              style: const TextStyle(color: muted, fontSize: 12),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: ratio,
                      minHeight: 8,
                      backgroundColor: Colors.white10,
                      color: ratio > .9 ? red : gold,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  tr('{used} sur {quota}', {'used': _gb(used), 'quota': _gb(quota)}) +
                      (free >= 0
                          ? ' · ${tr('{free} libres sur le disque', {'free': _gb(free)})}'
                          : ''),
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              [
                if (_s['ffmpeg'] != true) tr('ffmpeg introuvable : l’enregistrement est impossible'),
                tr('{n} en cours d’enregistrement', {'n': _s['recording_now'] ?? 0}),
                tr('{n} chaîne(s) en retour en arrière', {'n': _s['timeshift_now'] ?? 0}),
              ].join(' · '),
              style: TextStyle(color: _s['ffmpeg'] == true ? muted : red, fontSize: 12),
            ),
            const SizedBox(height: 18),
            Text(tr('Limites'), style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            Wrap(spacing: 14, runSpacing: 14, children: [for (final l in _limits) _limitField(l)]),
          ],
        ],
      ),
      padding: 17,
    );
  }
}
