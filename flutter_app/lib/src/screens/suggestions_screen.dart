import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../api.dart';
import '../app_state.dart';
import '../i18n.dart';
import '../design/cv_sections.dart';

const _statusFr = {
  'new': 'Nouvelle',
  'planned': 'Planifiée',
  'done': 'Faite',
  'declined': 'Refusée',
};
const _statusTone = {
  'new': CvTone.warning,
  'planned': CvTone.accent,
  'done': CvTone.success,
  'declined': CvTone.neutral,
};

/// Boîte à idées : tout le monde peut suggérer une amélioration de l'app en texte
/// libre ; l'administrateur voit toutes les suggestions et gère leur statut (menu ⋮).
/// Suppression réversible : toast « Annuler » pendant 5 s avant l'envoi au serveur.
class SuggestionsScreen extends StatefulWidget {
  const SuggestionsScreen({super.key});
  @override
  State<SuggestionsScreen> createState() => _SuggestionsScreenState();
}

class _SuggestionsScreenState extends State<SuggestionsScreen> {
  late final Api _api;
  final _ctrl = TextEditingController();
  List<dynamic> _list = [];
  final Set<int> _hidden = {};   // suppressions en attente (toast « Annuler »)
  bool _isAdmin = false;
  bool _sending = false;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await _api.suggestions();
      if (!mounted) return;
      setState(() {
        _isAdmin = d['is_admin'] == true;
        _list = (d['suggestions'] as List?) ?? [];
        _failed = false;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _failed = true; });
    }
  }

  Future<void> _send() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    Map<String, dynamic> res = const {};
    try { res = await _api.createSuggestion(text); } catch (_) {}
    if (!mounted) return;
    setState(() => _sending = false);
    final ok = res['ok'] == true;
    CvToast.show(context, ok ? tr("Merci ! Ton idée a été envoyée à l'administrateur") : (res['error'] != null ? '${res['error']}' : tr("L'envoi a échoué")),
        kind: ok ? CvToastKind.success : CvToastKind.error);
    if (ok) {
      _ctrl.clear();
      FocusScope.of(context).unfocus();
      _load();
    }
  }

  Future<void> _statusMenu(BuildContext anchor, int id, String cur) async {
    final pick = await CvMenu.show<String>(anchor, title: tr('Statut'), selected: cur, items: [
      for (final e in _statusFr.entries) CvMenuItem(e.key, tr(e.value)),
    ]);
    if (pick == null || pick.value == cur) return;
    await _api.updateSuggestion(id, pick.value);
    _load();
  }

  // Suppression réversible : l'idée disparaît tout de suite ; l'appel serveur ne part
  // qu'à l'expiration du toast (« Annuler » la remet).
  void _delete(int id) {
    setState(() => _hidden.add(id));
    var undone = false;
    CvToast.show(context, tr('Suggestion supprimée'), action: tr('Annuler'), icon: Icons.delete_outline_rounded, onAction: () {
      undone = true;
      if (mounted) setState(() => _hidden.remove(id));
    });
    final api = _api;
    Timer(CvMotion.toastWithAction + const Duration(milliseconds: 300), () async {
      if (undone) return;
      await api.deleteSuggestion(id);
      if (mounted) { _hidden.remove(id); _load(); }
    });
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final items = _list.whereType<Map>().map((e) => Map<String, dynamic>.from(e))
        .where((s) => !_hidden.contains((s['id'] as num?)?.toInt() ?? -1)).toList();
    return CvPage(
      title: tr('Boîte à idées'),
      maxWidth: 760,
      onRefresh: _load,
      children: [
        // ── Composer une suggestion ──
        CvGroupCard(
          title: tr("Une idée pour améliorer l'app ?"),
          description: tr("Décris ce que tu aimerais voir ajouté ou changé. L'administrateur lit toutes les idées."),
          padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.s2, CvSpace.padInner(f), CvSpace.padInner(f)),
          children: [
            TextField(
              controller: _ctrl,
              minLines: 3,
              maxLines: 6,
              maxLength: 2000,
              style: CvType.body(f),
              decoration: InputDecoration(
                hintText: tr('Ex. : « Ajoute un mode enfant », « un bouton pour télécharger une saison entière »…'),
              ),
            ),
            const SizedBox(height: CvSpace.s2),
            Align(
              alignment: Alignment.centerRight,
              child: CvButton.accent(
                label: tr('Envoyer'),
                icon: Icons.send_rounded,
                loading: _sending,
                onPressed: _send,
              ),
            ),
          ],
        ),
        CvSectionTitle(_isAdmin ? tr('Toutes les suggestions') : tr('Mes suggestions'),
            subtitle: items.isEmpty ? null : trn(items.length, '{n} idée', '{n} idées')),
        if (_loading)
          const CvSkeletonList(rows: 3, leading: 0)
        else if (_failed)
          CvError(message: tr('Les suggestions ne peuvent pas être chargées.'), onRetry: () { setState(() => _loading = true); _load(); })
        else if (items.isEmpty)
          CvEmpty(icon: Icons.lightbulb_outline_rounded, title: tr("Aucune suggestion pour l'instant"),
              message: tr('Ton idée sera la première !'))
        else
          for (final st in _statusFr.keys)
            if (items.any((s) => '${s['status'] ?? 'new'}' == st))
              CvGroupCard(
                title: tr(_statusFr[st]!),
                trailing: Padding(
                  padding: const EdgeInsets.only(right: CvSpace.s2),
                  child: CvStatusPill('${items.where((s) => '${s['status'] ?? 'new'}' == st).length}',
                      tone: _statusTone[st] ?? CvTone.neutral),
                ),
                children: [
                  for (final s in items.where((s) => '${s['status'] ?? 'new'}' == st)) _row(s, f),
                ],
              ),
      ],
    );
  }

  Widget _row(Map<String, dynamic> s, CvFormat f) {
    final status = '${s['status'] ?? 'new'}';
    final id = (s['id'] is num) ? (s['id'] as num).toInt() : 0;
    return Padding(
      padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.s3, CvSpace.s1, CvSpace.s3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${s['text'] ?? ''}', style: CvType.body(f)),
            if (_isAdmin)
              Padding(
                padding: const EdgeInsets.only(top: CvSpace.s1),
                child: Text(tr('par {name}', {'name': s['username'] ?? '?'}), maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: CvType.caption(f).copyWith(color: CvColors.text2)),
              ),
          ]),
        ),
        if (_isAdmin)
          Builder(builder: (anchor) => CvIconButton(icon: Icons.more_vert_rounded, tooltip: tr('Changer le statut'),
              round: false, onPressed: () => _statusMenu(anchor, id, status))),
        CvIconButton(icon: Icons.delete_outline_rounded, tooltip: tr('Supprimer'), round: false, onPressed: () => _delete(id)),
      ]),
    );
  }
}
