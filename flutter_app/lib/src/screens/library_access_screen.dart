import '../i18n.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import 'main_shell.dart' show shellBottomInset;

/// ADMIN — Comptes et accès : quelle bibliothèque pour quel compte. Par défaut tout le monde voit tout ;
/// retirer une bibliothèque la fait disparaître des menus et des listes du compte, et la rend illisible.
/// « Autre » est privée : seuls les comptes cochés la voient. L'admin garde toujours tous les accès.
class LibraryAccessScreen extends StatefulWidget {
  const LibraryAccessScreen({super.key});
  @override
  State<LibraryAccessScreen> createState() => _LibraryAccessScreenState();
}

class _LibraryAccessScreenState extends State<LibraryAccessScreen> {
  late final Api _api;
  List<Map<String, dynamic>> _libs = [];
  List<Map<String, dynamic>> _users = [];
  bool _loading = true;
  bool _failed = false;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
  }

  Future<void> _load() async {
    final d = await _api.libraryAccess();
    if (!mounted) return;
    setState(() {
      if (d != null) {
        _libs = [for (final l in (d['libraries'] as List? ?? const []).whereType<Map>()) Map<String, dynamic>.from(l)];
        _users = [for (final u in (d['users'] as List? ?? const []).whereType<Map>()) Map<String, dynamic>.from(u)];
      }
      _failed = d == null && _users.isEmpty;
      _loading = false;
    });
  }

  Future<void> _toggle(Map<String, dynamic> user, String lib, bool want) async {
    final key = '${user['id']}:$lib';
    final access = Map<String, dynamic>.from(user['access'] as Map? ?? const {});
    setState(() {
      _busy.add(key);
      access[lib] = want;
      user['access'] = access;
    });
    final ok = await _api.setLibraryAccess(user['id'] as int, lib, want);
    if (!mounted) return;
    setState(() {
      _busy.remove(key);
      if (!ok) {
        access[lib] = !want;
        user['access'] = access;
      }
    });
    CvToast.show(context, ok ? (want ? tr('Accès accordé') : tr('Accès retiré')) : tr('Impossible de modifier cet accès'),
        kind: ok ? CvToastKind.success : CvToastKind.error);
  }

  @override
  Widget build(BuildContext context) {
    return CvPage(
      title: tr('Comptes et accès'),
      subtitle: tr('Quelle bibliothèque pour quel compte'),
      maxWidth: 900,
      onRefresh: _load,
      children: [
        if (_loading)
          const Padding(padding: EdgeInsets.all(CvSpace.s6), child: Center(child: CircularProgressIndicator()))
        else if (_failed)
          CvError(title: tr('Comptes indisponibles'), message: tr('La liste des comptes n’a pas pu être chargée.'), onRetry: () {
            setState(() {
              _loading = true;
              _failed = false;
            });
            _load();
          })
        else
          for (final u in _users) ...[
            CvSectionTitle('${u['display_name'] ?? u['username']}',
                subtitle: '${u['username']}${u['is_admin'] == true ? ' · administrateur' : ''}'),
            CvGroupCard(children: [
              for (final l in _libs)
                CvSwitchTile(
                  icon: l['private'] == true ? Icons.lock_outline_rounded : Icons.video_library_outlined,
                  title: '${l['label']}${l['private'] == true ? tr(' (privée)') : ''}',
                  value: (u['access'] as Map?)?['${l['id']}'] == true,
                  onChanged: (u['is_admin'] == true || _busy.contains('${u['id']}:${l['id']}'))
                      ? null
                      : (v) => _toggle(u, '${l['id']}', v),
                ),
            ]),
          ],
        SizedBox(height: shellBottomInset(context)),
      ],
    );
  }
}
