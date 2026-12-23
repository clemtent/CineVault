import 'dart:io';
import 'dart:async';
import 'dart:math' as math;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'controller.dart';
import 'i18n.dart';
import 'library_management.dart';
import 'library_source_card.dart';
import 'regie_theme.dart' as theme;
import 'request_card.dart';

const _gold = theme.accent,
    _muted = theme.muted,
    _line = theme.line,
    _green = theme.green;
Map<String, String> get categories => {
  'movies': tr('Films'),
  'series': tr('Séries'),
  'music': tr('Musique'),
  'clips': tr('Clips'),
  'youtube': 'YouTube',
  'other': tr('Autre'),
};

class ManagementView extends StatefulWidget {
  const ManagementView({
    super.key,
    required this.controller,
    required this.query,
    this.requestsOnly = false,
  });
  final ServerController controller;
  final String query;
  final bool requestsOnly;
  @override
  State<ManagementView> createState() => _ManagementViewState();
}

class _ManagementViewState extends State<ManagementView> {
  ServerController get c => widget.controller;
  final path = TextEditingController();
  String selectedKind = 'all', requestFilter = 'all', browseError = '';
  Json listing = {};
  bool browsing = false;
  Timer? debounce;
  String? queuedPath;
  @override
  void initState() {
    super.initState();
    c.managementVisible = true;
    c.loadManagement();
  }

  @override
  void dispose() {
    debounce?.cancel();
    path.dispose();
    super.dispose();
  }

  bool matches(Json row) =>
      widget.query.isEmpty ||
      row.toString().toLowerCase().contains(widget.query.toLowerCase());
  @override
  void didUpdateWidget(covariant ManagementView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.query != oldWidget.query && listing.isNotEmpty) {
      debounce?.cancel();
      debounce = Timer(
        const Duration(milliseconds: 350),
        () => browse(path.text),
      );
    }
  }

  Future<void> browse(String target, {int offset = 0}) async {
    if (browsing) {
      queuedPath = target;
      return;
    }
    setState(() {
      browsing = true;
      browseError = '';
      path.text = target;
    });
    try {
      final result = await c.request(
        '/browse?path=${Uri.encodeQueryComponent(target)}&offset=$offset&q=${Uri.encodeQueryComponent(widget.query)}',
      );
      if (mounted) setState(() => listing = result);
    } catch (e) {
      if (mounted) setState(() => browseError = '$e');
    } finally {
      if (mounted) setState(() => browsing = false);
      if (mounted && queuedPath != null) {
        final next = queuedPath!;
        queuedPath = null;
        unawaited(browse(next));
      }
    }
  }

  Map<String, String> get activeCategories {
    if (c.libraryDefinitions.isEmpty) return categories;
    return {
      for (final row in c.libraryDefinitions)
        if (row['present'] == true) '${row['id']}': '${row['label']}',
    };
  }

  Future<void> add([String? library]) async {
    final options = activeCategories;
    if (options.isEmpty) return;
    final form = GlobalKey<FormState>();
    var folder = path.text;
    var folderRevision = 0;
    var kind = library ?? selectedKind;
    if (!options.containsKey(kind)) kind = options.keys.first;
    final result = await showDialog<Json>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          scrollable: true,
          title: Text(tr('Ajouter un emplacement')),
          content: Form(
            key: form,
            child: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: kind,
                    items: options.entries
                        .map(
                          (e) => DropdownMenuItem(
                            value: e.key,
                            child: Text(e.value),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => update(() => kind = v!),
                  ),
                  const SizedBox(height: 18),
                  TextFormField(
                    key: ValueKey(folderRevision),
                    initialValue: folder,
                    onChanged: (value) => folder = value,
                    validator: (value) => (value?.trim().isEmpty ?? true)
                        ? tr('Saisis le chemin du dossier.')
                        : null,
                    decoration: InputDecoration(
                      labelText: tr('Dossier ou partage réseau'),
                      hintText: tr('D:\\Musique ou \\\\serveur\\bibliothèque'),
                      suffixIcon: IconButton(
                        tooltip: tr('Choisir un dossier sur ce PC'),
                        icon: const Icon(Icons.folder_open_outlined),
                        onPressed: () async {
                          try {
                            final directory = await getDirectoryPath();
                            if (directory != null && ctx.mounted) {
                              update(() {
                                folder = directory;
                                folderRevision++;
                              });
                            }
                          } catch (_) {
                            if (ctx.mounted) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    tr('Impossible d’ouvrir le sélecteur de dossiers.'),
                                  ),
                                ),
                              );
                            }
                          }
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    tr('Le dossier rejoint cette bibliothèque. Lance ensuite son indexation.'),
                    style: const TextStyle(color: _muted, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('Annuler')),
            ),
            FilledButton(
              onPressed: () {
                if (form.currentState?.validate() == true) {
                  Navigator.pop(ctx, {'kind': kind, 'path': folder.trim()});
                }
              },
              child: Text(tr('Ajouter')),
            ),
          ],
        ),
      ),
    );
    if (result != null) await c.command('/sources/add', result);
  }

  @override
  Widget build(BuildContext context) =>
      widget.requestsOnly ? requests() : sources();
  Widget sources() {
    final labels = activeCategories;
    final filter = labels.containsKey(selectedKind) ? selectedKind : 'all';
    final roots = c.sources
        .where(
          (r) =>
              labels.containsKey(r['kind']) &&
              (filter == 'all' || r['kind'] == filter) &&
              matches(r),
        )
        .toList();
    final files = objects(listing['entries']).where(matches).toList();
    final space = object(listing['space']);
    final physicalDisks = objects(c.snapshot['physical_disks']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (c.online && c.libraryManagementSupported) ...[
          LibraryManagementPanel(
            controller: c,
            selected: filter,
            onSelect: (value) => setState(() => selectedKind = value),
            onAddFolder: add,
          ),
          const SizedBox(height: 18),
        ],
        Row(
          children: [
            Expanded(
              child: Text(
                tr('Dossiers des bibliothèques'),
                style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w600),
              ),
            ),
            IconButton(
              tooltip: tr('Actualiser les emplacements'),
              onPressed: c.loadManagement,
              icon: const Icon(Icons.refresh),
            ),
            FilledButton.icon(
              onPressed: labels.isEmpty ? null : () => add(),
              icon: const Icon(Icons.add, size: 18),
              label: Text(tr('Ajouter un dossier')),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: Text(tr('Tout')),
              selected: filter == 'all',
              onSelected: (_) => setState(() => selectedKind = 'all'),
            ),
            for (final e in labels.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: filter == e.key,
                onSelected: (_) => setState(() => selectedKind = e.key),
              ),
          ],
        ),
        const SizedBox(height: 18),
        if (roots.isEmpty)
          _card(
            Text(
              tr('Aucun emplacement pour ce filtre. Ajoute un dossier ou connecte le serveur.'),
              style: const TextStyle(color: _muted),
            ),
          ),
        for (final r in roots)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: LibrarySourceCard(
              key: ValueKey('source-${r['kind']}-${r['path']}'),
              title: labels[r['kind']] ?? tr('Bibliothèque'),
              path: '${r['path']}',
              storage: object(r['storage']),
              online: c.online,
              physicalDisks: physicalDisks,
              indexedCount: r['indexed_count'] is int
                  ? r['indexed_count'] as int
                  : null,
              onBrowse: () => browse('${r['path']}'),
              onScan: () => c.command('/scan', {'kind': r['kind']}),
              onRemove: r['custom'] == true
                  ? () => c.command('/sources/remove', {'id': r['id']})
                  : null,
            ),
          ),
        const SizedBox(height: 20),
        Text(
          tr('Explorer le contenu'),
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final drive in c.drives)
              ActionChip(
                avatar: const Icon(Icons.storage, size: 16),
                label: Text(drive),
                onPressed: () => browse(drive),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            IconButton(
              tooltip: tr('Dossier parent'),
              onPressed: path.text.isEmpty
                  ? null
                  : () => browse(Directory(path.text).parent.path),
              icon: const Icon(Icons.arrow_upward, size: 18),
            ),
            Expanded(
              child: TextField(
                controller: path,
                onSubmitted: browse,
                decoration: InputDecoration(
                  hintText: tr('Saisir un chemin pour explorer'),
                ),
              ),
            ),
            const SizedBox(width: 10),
            FilledButton(
              onPressed: browsing ? null : () => browse(path.text.trim()),
              child: browsing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(tr('Ouvrir')),
            ),
          ],
        ),
        if (browseError.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(browseError, style: const TextStyle(color: _gold)),
          ),
        if (space.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Row(
              children: [
                Text(
                  tr('{free} libres / {total}', {
                    'free': _bytes(number(space['free'])),
                    'total': _bytes(number(space['total'])),
                  }),
                  style: const TextStyle(color: _green),
                ),
                const Spacer(),
                Text(
                  tr('{n} éléments · {total} au total', {
                    'n': files.length,
                    'total': listing['total'] ?? files.length,
                  }),
                  style: const TextStyle(color: _muted, fontSize: 11),
                ),
              ],
            ),
          ),
        if (listing.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                OutlinedButton.icon(
                  onPressed: browsing || number(listing['offset']) <= 0
                      ? null
                      : () => browse(
                          path.text,
                          offset: math.max(
                            0,
                            number(listing['offset']).toInt() - 500,
                          ),
                        ),
                  icon: const Icon(Icons.chevron_left, size: 17),
                  label: Text(tr('Précédent')),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: browsing || listing['next_offset'] == null
                      ? null
                      : () => browse(
                          path.text,
                          offset: number(listing['next_offset']).toInt(),
                        ),
                  icon: const Icon(Icons.chevron_right, size: 17),
                  label: Text(tr('Suivant')),
                ),
              ],
            ),
          ),
        if (listing.isNotEmpty)
          _card(
            SizedBox(
              height: 440,
              child: files.isEmpty
                  ? Center(
                      child: Text(
                        tr('Ce dossier est vide ou aucun élément ne correspond.'),
                      ),
                    )
                  : ListView.builder(
                      itemCount: files.length,
                      itemBuilder: (ctx, i) {
                        final f = files[i], folder = f['directory'] == true;
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            folder
                                ? Icons.folder_outlined
                                : Icons.insert_drive_file_outlined,
                            color: folder ? _gold : _muted,
                          ),
                          title: Text(
                            '${f['name']}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            folder
                                ? tr('Dossier')
                                : f['indexed'] == true
                                ? tr('Présent dans l’index')
                                : tr('Non indexé à cet emplacement'),
                            style: TextStyle(
                              fontSize: 10,
                              color: f['indexed'] == true ? _green : _muted,
                            ),
                          ),
                          trailing: folder
                              ? const Icon(Icons.chevron_right, size: 18)
                              : Text(
                                  _bytes(number(f['size'])),
                                  style: const TextStyle(
                                    fontSize: 10,
                                    color: _muted,
                                  ),
                                ),
                          onTap: folder ? () => browse('${f['path']}') : null,
                        );
                      },
                    ),
            ),
          ),
      ],
    );
  }

  Widget requests() {
    final rows = c.requests
        .where(
          (r) =>
              (requestFilter == 'all' || r['status'] == requestFilter) &&
              matches(r),
        )
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                tr('Demandes de films et de séries'),
                style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w600),
              ),
            ),
            IconButton(
              tooltip: tr('Actualiser'),
              onPressed: c.loadManagement,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: Text(tr('Toutes · {n}', {'n': c.requests.length})),
              selected: requestFilter == 'all',
              onSelected: (_) => setState(() => requestFilter = 'all'),
            ),
            for (final e in requestStatuses.entries)
              ChoiceChip(
                label: Text(
                  '${e.value} · ${c.requests.where((r) => r['status'] == e.key).length}',
                ),
                selected: requestFilter == e.key,
                onSelected: (_) => setState(() => requestFilter = e.key),
              ),
          ],
        ),
        const SizedBox(height: 18),
        if (c.requestsError.isNotEmpty)
          _card(Text(c.requestsError, style: const TextStyle(color: _muted))),
        if (rows.isEmpty &&
            c.requestsError.isEmpty &&
            !c.demo &&
            !c.requestsLoaded)
          _card(
            Text(
              c.online ? tr('Chargement des demandes…') : tr('En attente du serveur.'),
              style: const TextStyle(color: _muted),
            ),
          ),
        if (rows.isEmpty &&
            c.requestsError.isEmpty &&
            (c.demo || c.requestsLoaded))
          _card(
            Text(
              tr('Aucune demande pour ce filtre.'),
              style: const TextStyle(color: _muted),
            ),
          ),
        if (rows.isNotEmpty)
          SizedBox(
            height: math.max(380, MediaQuery.sizeOf(context).height - 320),
            child: ListView.builder(
              key: PageStorageKey('requests-$requestFilter'),
              itemCount: rows.length,
              itemBuilder: (ctx, i) {
                final r = rows[i];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: RequestCard(
                    key: ValueKey('request-${r['id']}'),
                    request: r,
                    onStatus: (status) => c.command('/requests/update', {
                      'id': r['id'],
                      'status': status,
                    }),
                    onSaveNote: (note) => c.command('/requests/update', {
                      'id': r['id'],
                      'note': note,
                    }),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

}

Widget _card(Widget child) => Container(
  width: double.infinity,
  padding: const EdgeInsets.all(18),
  decoration: BoxDecoration(
    color: theme.panel,
    border: Border.all(color: _line),
    borderRadius: BorderRadius.circular(theme.radiusMd),
  ),
  child: child,
);
String _bytes(double n) => n >= 1073741824
    ? '${(n / 1073741824).toStringAsFixed(1)} ${cvUnit('Gio')}'
    : n >= 1048576
    ? '${(n / 1048576).toStringAsFixed(1)} ${cvUnit('Mio')}'
    : n >= 1024
    ? '${(n / 1024).toStringAsFixed(0)} ${cvUnit('Kio')}'
    : '${n.toInt()} ${cvUnit('o')}';
