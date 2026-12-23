import 'package:flutter/material.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

class LibraryManagementPanel extends StatefulWidget {
  const LibraryManagementPanel({
    super.key,
    required this.controller,
    required this.selected,
    required this.onSelect,
    required this.onAddFolder,
  });

  final ServerController controller;
  final String selected;
  final ValueChanged<String> onSelect;
  final ValueChanged<String> onAddFolder;

  @override
  State<LibraryManagementPanel> createState() => _LibraryManagementPanelState();
}

enum _LibraryAction { rename, folder, remove }

const _icons = {
  'movies': Icons.movie_outlined,
  'series': Icons.live_tv_outlined,
  'music': Icons.music_note_rounded,
  'clips': Icons.music_video_outlined,
  'youtube': Icons.smart_display_outlined,
  'other': Icons.lock_outline_rounded,
  'photos': Icons.photo_library_outlined,
  'videos': Icons.video_collection_outlined,
  'documents': Icons.description_outlined,
  'mixed': Icons.perm_media_outlined,
};

Map<String, String> get _kindLabels => {
  'photos': tr('Photos'),
  'videos': tr('Vidéos personnelles'),
  'mixed': tr('Médias mixtes'),
  'movies': tr('Films'),
  'series': tr('Séries'),
  'music': tr('Musique'),
  'documents': tr('Documents'),
};

class _LibraryManagementPanelState extends State<LibraryManagementPanel> {
  ServerController get controller => widget.controller;
  bool _saving = false;

  Future<String?> _change(String action, Json data) async {
    if (_saving) return null;
    setState(() => _saving = true);
    try {
      return await controller.changeLibrary(action, data);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is ConsoleRequestError
                  ? error.message
                  : tr('Impossible de modifier la bibliothèque.'),
            ),
          ),
        );
      }
      return null;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _edit({Json? library, List<Json> available = const []}) async {
    final form = GlobalKey<FormState>();
    final creating = library == null && available.isEmpty;
    final restoring = library == null && !creating;
    final choices = library != null
        ? [library]
        : restoring
        ? available
        : [
            for (final entry in _kindLabels.entries)
              <String, dynamic>{
                'kind': entry.key,
                'default_label': entry.value,
                'label': '',
              },
          ];
    var row = choices.first;
    var name = '${row['label']}';
    final values = await showDialog<Json>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) {
          void submit() {
            if (form.currentState?.validate() == true) {
              Navigator.pop(dialog, {
                if (creating) 'kind': row['kind'] else 'id': row['id'],
                'label': name.trim(),
              });
            }
          }

          return AlertDialog(
            scrollable: true,
            icon: Icon(
              library == null
                  ? Icons.create_new_folder_outlined
                  : Icons.edit_outlined,
            ),
            title: Text(
              creating
                  ? tr('Créer une bibliothèque')
                  : restoring
                  ? tr('Restaurer une bibliothèque')
                  : tr('Renommer la bibliothèque'),
            ),
            content: Form(
              key: form,
              child: SizedBox(
                width: 410,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (library == null) ...[
                      DropdownButtonFormField<String>(
                        initialValue: '${creating ? row['kind'] : row['id']}',
                        decoration: InputDecoration(
                          labelText: creating
                              ? tr('Type de média')
                              : tr('Bibliothèque retirée'),
                        ),
                        items: [
                          for (final option in choices)
                            DropdownMenuItem(
                              value:
                                  '${creating ? option['kind'] : option['id']}',
                              child: Text(
                                '${creating ? option['default_label'] : option['label']}',
                              ),
                            ),
                        ],
                        onChanged: (id) => update(() {
                          row = choices.firstWhere(
                            (option) =>
                                (creating ? option['kind'] : option['id']) ==
                                id,
                          );
                          if (restoring) name = '${row['label']}';
                        }),
                      ),
                      const SizedBox(height: 14),
                    ],
                    TextFormField(
                      key: ValueKey(row['id']),
                      autofocus: true,
                      initialValue: name,
                      maxLength: 60,
                      decoration: InputDecoration(
                        labelText: tr('Nom affiché dans le lecteur'),
                        hintText: tr('Ex. Vacances en famille'),
                      ),
                      validator: (text) => (text?.trim().isEmpty ?? true)
                          ? tr('Saisis un nom.')
                          : null,
                      onChanged: (value) => name = value,
                      onFieldSubmitted: (_) => submit(),
                    ),
                    if (creating)
                      Text(
                        tr('Tu pourras y ajouter plusieurs dossiers et choisir les membres autorisés dans Comptes.'),
                        style: const TextStyle(color: muted, fontSize: 12),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: Text(tr('Annuler')),
              ),
              FilledButton(
                onPressed: submit,
                child: Text(
                  creating
                      ? tr('Créer')
                      : restoring
                      ? tr('Restaurer')
                      : tr('Enregistrer'),
                ),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || values == null) return;
    final id = await _change(library == null ? 'add' : 'update', values);
    if (id != null && mounted) {
      widget.onSelect(id);
      if (creating) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('« {name} » créée.', {'name': values['label']})),
            action: SnackBarAction(
              label: tr('Ajouter un dossier'),
              onPressed: () => widget.onAddFolder(id),
            ),
          ),
        );
      }
    }
  }

  Future<void> _remove(Json row) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        icon: const Icon(Icons.folder_delete_outlined, color: red),
        title: Text(tr('Retirer « {name} » ?', {'name': row['label']})),
        content: Text(
          tr('La bibliothèque disparaîtra des lecteurs. Tu pourras la rajouter avec ses dossiers et ses médias.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(tr('Annuler')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(tr('Retirer la bibliothèque')),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    if (await _change('remove', {'id': row['id']}) != null &&
        mounted &&
        widget.selected == row['id']) {
      widget.onSelect('all');
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = controller.libraryDefinitions;
    final present = rows.where((row) => row['present'] == true).toList();
    final available = rows.where((row) => row['present'] != true).toList();
    return box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: section(
                  tr('Bibliothèques du lecteur'),
                  tr('{visible} visibles sur {total}', {
                    'visible': present.where((row) => row['enabled'] == true).length,
                    'total': present.length,
                  }),
                ),
              ),
              FilledButton.icon(
                onPressed: _saving ? null : () => _edit(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(tr('Ajouter une bibliothèque')),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (available.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _saving ? null : () => _edit(available: available),
                icon: const Icon(Icons.restore_rounded, size: 18),
                label: Text(tr('Restaurer une bibliothèque ({n})', {'n': available.length})),
              ),
            ),
          if (rows.isEmpty)
            Text(
              tr('Chargement des bibliothèques…'),
              style: const TextStyle(color: muted),
            )
          else if (present.isEmpty)
            Text(
              tr('Ajoute une bibliothèque pour présenter tes médias dans le lecteur.'),
              style: const TextStyle(color: muted),
            )
          else
            LayoutBuilder(
              builder: (context, bounds) {
                const gap = 8.0;
                final columns = bounds.maxWidth >= 720 ? 2 : 1;
                final width = (bounds.maxWidth - gap * (columns - 1)) / columns;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final row in present)
                      SizedBox(width: width, child: _tile(row)),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _tile(Json row) {
    final id = '${row['id']}';
    final enabled = row['enabled'] == true;
    final selected = id == widget.selected;
    final count = controller.sources
        .where((source) => source['kind'] == id)
        .length;
    return Material(
      color: selected ? accent.withValues(alpha: .08) : rail,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radiusSm),
        side: BorderSide(
          color: selected ? accent.withValues(alpha: .45) : lineSoft,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
        child: Row(
          children: [
            iconBadge(
              _icons[row['kind'] ?? id] ?? Icons.folder_outlined,
              enabled ? accent : muted,
              size: 34,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                onTap: () => widget.onSelect(selected ? 'all' : id),
                borderRadius: BorderRadius.circular(5),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${row['label']}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        [
                          if (row['custom'] == true)
                            _kindLabels[row['kind']] ?? tr('Médias'),
                          count == 1
                              ? tr('{n} dossier', {'n': count})
                              : tr('{n} dossiers', {'n': count}),
                          enabled ? tr('Visible') : tr('Masquée'),
                        ].join(' · '),
                        style: TextStyle(
                          color: enabled ? green : muted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Tooltip(
              message: enabled
                  ? tr('Masquer dans le lecteur')
                  : tr('Afficher dans le lecteur'),
              child: Switch(
                key: ValueKey('library-visibility-$id'),
                value: enabled,
                onChanged: _saving
                    ? null
                    : (value) =>
                          _change('update', {'id': id, 'enabled': value}),
              ),
            ),
            PopupMenuButton<_LibraryAction>(
              enabled: !_saving,
              tooltip: tr('Gérer {name}', {'name': row['label']}),
              onSelected: (action) => switch (action) {
                _LibraryAction.rename => _edit(library: row),
                _LibraryAction.folder => widget.onAddFolder(id),
                _LibraryAction.remove => _remove(row),
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: _LibraryAction.rename,
                  child: Text(tr('Renommer')),
                ),
                PopupMenuItem(
                  value: _LibraryAction.folder,
                  child: Text(tr('Ajouter un dossier')),
                ),
                PopupMenuItem(
                  value: _LibraryAction.remove,
                  child: Text(
                    tr('Retirer la bibliothèque'),
                    style: const TextStyle(color: red),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
