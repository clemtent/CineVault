import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

Map<String, String> get requestStatuses => {
  'pending': tr('En attente'),
  'accepted': tr('Acceptée'),
  'added': tr('Ajoutée'),
  'refused': tr('Refusée'),
  'not_found': tr('Introuvable'),
};

class RequestCard extends StatelessWidget {
  const RequestCard({
    super.key,
    required this.request,
    required this.onStatus,
    required this.onSaveNote,
  });

  final Json request;
  final ValueChanged<String> onStatus;
  final ValueChanged<String> onSaveNote;

  @override
  Widget build(BuildContext context) {
    final title =
        _requestLabel(request['title']) ?? tr('Demande #{id}', {'id': request['id']});
    final original = _requestLabel(request['original_title']);
    final member =
        _requestLabel(request['display_name']) ??
        _requestLabel(request['username']) ??
        tr('Membre');
    final year = _positiveInt(request['year']);
    final isSeries = request['media_type'] == 'tv';
    final season = isSeries ? _positiveInt(request['season']) : null;
    final episode = isSeries ? _positiveInt(request['episode']) : null;
    final note = _requestLabel(request['admin_note']);
    final status = request['status'];
    final statusLabel = requestStatuses[status] ?? tr('État inconnu');
    final (statusTone, statusIcon) = switch (status) {
      'accepted' => (blue, Icons.check_rounded),
      'added' => (green, Icons.check_circle_outline_rounded),
      'refused' => (red, Icons.close_rounded),
      'not_found' => (warning, Icons.search_off_rounded),
      _ => (accent, Icons.schedule_outlined),
    };
    final (
      libraryLabel,
      libraryTone,
      libraryIcon,
    ) = switch (request['in_library']) {
      true => (tr('Dans la bibliothèque'), green, Icons.video_library_outlined),
      false => (
        tr('Absent de la bibliothèque'),
        muted,
        Icons.video_library_outlined,
      ),
      _ => (tr('Bibliothèque non vérifiée'), muted, Icons.help_outline_rounded),
    };

    return box(
      LayoutBuilder(
        builder: (context, constraints) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _RequestPoster(
              path: request['poster_path'],
              isSeries: isSeries,
              width: constraints.maxWidth < 440 ? 60 : 88,
            ),
            SizedBox(width: constraints.maxWidth < 440 ? 10 : 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                            height: 1.2,
                          ),
                        ),
                      ),
                      PopupMenuButton<bool>(
                        tooltip: tr('Copier un titre'),
                        icon: const Icon(Icons.content_copy_rounded, size: 18),
                        onSelected: (useOriginal) => _copy(
                          context,
                          useOriginal ? original! : title,
                          year: year,
                          season: season,
                          episode: episode,
                        ),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: false,
                            child: Text(tr('Copier le titre demandé')),
                          ),
                          PopupMenuItem(
                            value: true,
                            enabled: original != null,
                            child: Text(tr('Copier le titre original')),
                          ),
                        ],
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      Text(isSeries ? tr('Série') : tr('Film'), style: _caption),
                      if (year != null) Text('$year', style: _caption),
                      if (season != null)
                        Text(tr('Saison {n}', {'n': season}), style: _caption),
                      if (episode != null)
                        Text(tr('Épisode {n}', {'n': episode}), style: _caption),
                      Text(tr('Demandé par {name}', {'name': member}), style: _caption),
                    ],
                  ),
                  if (original != null &&
                      original.toLowerCase() != title.toLowerCase())
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Text(
                        tr('Titre original · {title}', {'title': original}),
                        style: _caption,
                      ),
                    ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      pill(statusLabel, statusTone, icon: statusIcon),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: pill(
                          libraryLabel,
                          libraryTone,
                          icon: libraryIcon,
                        ),
                      ),
                    ],
                  ),
                  if (note != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text('Note · $note', style: _caption),
                    ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 5,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => onStatus('accepted'),
                        icon: const Icon(Icons.check_rounded, size: 16),
                        label: Text(tr('Accepter')),
                      ),
                      OutlinedButton(
                        onPressed: () => onStatus('refused'),
                        child: Text(tr('Refuser')),
                      ),
                      OutlinedButton(
                        onPressed: () => onStatus('not_found'),
                        child: Text(tr('Marquer introuvable')),
                      ),
                      if (request['in_library'] == true)
                        OutlinedButton(
                          onPressed: () => onStatus('added'),
                          child: Text(tr('Marquer ajoutée')),
                        ),
                      TextButton(
                        onPressed: () async {
                          final result = await showDialog<String>(
                            context: context,
                            builder: (_) =>
                                _RequestNoteDialog(initialNote: note ?? ''),
                          );
                          if (context.mounted && result != null) {
                            onSaveNote(result);
                          }
                        },
                        child: Text(
                          note == null
                              ? tr('Ajouter une note')
                              : tr('Modifier la note'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      padding: 14,
    );
  }
}

class _RequestPoster extends StatelessWidget {
  const _RequestPoster({
    required this.path,
    required this.isSeries,
    required this.width,
  });

  final Object? path;
  final bool isSeries;
  final double width;
  static final _filename = RegExp(
    r'^/[A-Za-z0-9_-]+\.(jpe?g|png|webp)$',
    caseSensitive: false,
  );

  @override
  Widget build(BuildContext context) {
    final filename = _requestLabel(path);
    final placeholder = ColoredBox(
      color: raised,
      child: Center(
        child: Icon(
          isSeries ? Icons.tv_rounded : Icons.movie_outlined,
          color: muted,
          size: 25,
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radiusSm),
      child: SizedBox(
        width: width,
        height: width * 1.5,
        child: filename != null && _filename.hasMatch(filename)
            ? Image.network(
                'https://image.tmdb.org/t/p/w185$filename',
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                cacheWidth: 185,
                frameBuilder: (_, child, frame, loaded) =>
                    loaded || frame != null ? child : placeholder,
                errorBuilder: (_, _, _) => placeholder,
              )
            : placeholder,
      ),
    );
  }
}

class _RequestNoteDialog extends StatefulWidget {
  const _RequestNoteDialog({required this.initialNote});

  final String initialNote;

  @override
  State<_RequestNoteDialog> createState() => _RequestNoteDialogState();
}

class _RequestNoteDialogState extends State<_RequestNoteDialog> {
  late final _note = TextEditingController(text: widget.initialNote);

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('Note pour cette demande')),
    content: SizedBox(
      width: 480,
      child: TextField(
        controller: _note,
        maxLines: 4,
        maxLength: 2000,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Note'),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('Annuler')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _note.text),
        child: Text(tr('Enregistrer')),
      ),
    ],
  );
}

const _caption = TextStyle(color: muted, fontSize: 12);

String? _requestLabel(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

int? _nonNegativeInt(Object? value) {
  final parsed = value is int ? value : int.tryParse('$value');
  return parsed != null && parsed >= 0 ? parsed : null;
}

int? _positiveInt(Object? value) {
  final number = _nonNegativeInt(value);
  return number == 0 ? null : number;
}

Future<void> _copy(
  BuildContext context,
  String title, {
  int? year,
  int? season,
  int? episode,
}) async {
  final cleanTitle = title.replaceFirst(
    RegExp(r'\s*\[cass[ée]e?\]\s*$', caseSensitive: false),
    '',
  );
  final episodeTag = [
    if (season != null) 'S${season.toString().padLeft(2, '0')}',
    if (episode != null) 'E${episode.toString().padLeft(2, '0')}',
  ].join();
  final text = [
    cleanTitle,
    if (year != null) '$year',
    if (episodeTag.isNotEmpty) episodeTag,
  ].join(' ');
  var feedback = tr('Titre copié');
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } on PlatformException {
    feedback = tr('Impossible de copier le titre');
  }
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(feedback)));
  }
}
