import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../i18n.dart';
import '../invitations.dart';
import '../models.dart';
import 'detail_screen.dart';
import 'series_detail_screen.dart';

List<Map<String, dynamic>> _objects(Object? value) => value is List
    ? value
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList()
    : [];

void _notice(BuildContext context, Object message) => ScaffoldMessenger.of(
  context,
).showSnackBar(SnackBar(content: Text(message.toString())));

Future<Map<String, dynamic>?> _editList(
  BuildContext context, {
  Map<String, dynamic>? list,
  bool dynamicList = false,
}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (_) => _ListEditor(list: list, dynamicList: dynamicList),
  );
}

Future<void> addVideoToList(
  BuildContext context,
  String kind,
  String key,
  String title,
) async {
  final api = context.read<AppState>().api;
  if (api == null) return;
  try {
    final data = await api.videoSocialRequest('GET', 'lists');
    if (!context.mounted) return;
    final lists = _objects(
      data['lists'],
    ).where((list) => list['owner'] == true && list['rules'] == null);
    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(tr('Ajouter « {title} »', {'title': title})),
        children: [
          for (final list in lists)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, list),
              child: Text('${list['name']}'),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, const <String, dynamic>{}),
            child: Text(tr('Créer une liste')),
          ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return;
    var list = selected;
    if (list.isEmpty) {
      final fields = await _editList(context);
      if (fields == null || !context.mounted) return;
      final created = await api.videoSocialRequest(
        'POST',
        'lists',
        data: fields,
      );
      list = Map<String, dynamic>.from(created['list'] as Map);
    }
    await api.videoSocialRequest(
      'POST',
      'lists/${list['id']}/items',
      data: {'kind': kind, 'key': key},
    );
    if (context.mounted) _notice(context, tr('Ajouté à « {name} »', {'name': '${list['name']}'}));
  } catch (error) {
    if (context.mounted) _notice(context, error);
  }
}

class VideoListsScreen extends StatefulWidget {
  const VideoListsScreen({super.key, this.invitationCode});
  final String? invitationCode;

  @override
  State<VideoListsScreen> createState() => _VideoListsScreenState();
}

class _VideoListsScreenState extends State<VideoListsScreen> {
  late final Api? _api = context.read<AppState>().api;
  late Future<Map<String, dynamic>> _lists = _load();

  @override
  void initState() {
    super.initState();
    final code = widget.invitationCode;
    if (code != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _join(initialCode: code);
      });
    }
  }

  Future<Map<String, dynamic>> _load() =>
      _api?.videoSocialRequest('GET', 'lists') ?? Future.value({'lists': []});

  void _refresh() => setState(() => _lists = _load());

  Future<void> _open(Object? id) async {
    if (_api == null || id is! int) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _ListContents(api: _api, id: id),
      ),
    );
    if (mounted) _refresh();
  }

  Future<void> _newList({bool filtered = false}) async {
    final fields = await _editList(context, dynamicList: filtered);
    if (fields == null || !mounted || _api == null) return;
    try {
      final result = await _api.videoSocialRequest(
        'POST',
        'lists',
        data: fields,
      );
      if (mounted) await _open((result['list'] as Map)['id']);
    } catch (error) {
      if (mounted) _notice(context, error);
    }
  }

  Future<void> _join({String? initialCode}) async {
    final input = await showDialog<String>(
      context: context,
      builder: (_) => _InviteInput(initialCode: initialCode),
    );
    if (input == null || input.isEmpty || !mounted || _api == null) return;
    final invite = CvInvitation.fromInput(CvInvitationKind.list, input);
    if (invite == null) {
      _notice(context, tr('Entre un lien ou un code d’invitation de liste cinéma valide.'));
      return;
    }
    try {
      final result = await _api.videoSocialRequest(
        'POST',
        'lists/join',
        data: {'code': invite.code},
      );
      if (mounted) await _open((result['list'] as Map)['id']);
    } catch (error) {
      if (mounted) _notice(context, error);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('Mes listes cinéma'))),
    body: SafeArea(
      child: FutureBuilder<Map<String, dynamic>>(
        future: _lists,
        builder: (context, snapshot) {
          final lists = _objects(snapshot.data?['lists']);
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _api == null ? null : _newList,
                    icon: const Icon(Icons.add),
                    label: Text(tr('Nouvelle liste')),
                  ),
                  OutlinedButton(
                    onPressed: _api == null
                        ? null
                        : () => _newList(filtered: true),
                    child: Text(tr('Enregistrer des filtres')),
                  ),
                  TextButton(
                    onPressed: _api == null ? null : _join,
                    child: Text(tr('Ouvrir une invitation')),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (snapshot.connectionState != ConnectionState.done)
                const Center(child: CircularProgressIndicator())
              else if (snapshot.hasError)
                ListTile(
                  title: Text('${snapshot.error}'),
                  trailing: IconButton(
                    tooltip: tr('Réessayer'),
                    onPressed: _refresh,
                    icon: const Icon(Icons.refresh),
                  ),
                )
              else if (lists.isEmpty)
                Text(tr('Tu n’as aucune liste cinéma pour le moment.'))
              else
                for (final list in lists)
                  ListTile(
                    leading: Icon(
                      list['rules'] == null
                          ? Icons.video_library_outlined
                          : Icons.tune,
                    ),
                    title: Text('${list['name']}'),
                    subtitle: Text(
                      list['owner'] == false
                          ? tr('Partagée avec toi')
                          : list['rules'] == null
                          ? tr('Sélection manuelle')
                          : tr('Filtres enregistrés'),
                    ),
                    onTap: () => _open(list['id']),
                  ),
            ],
          );
        },
      ),
    ),
  );
}

class _ListContents extends StatefulWidget {
  const _ListContents({required this.api, required this.id});
  final Api api;
  final int id;

  @override
  State<_ListContents> createState() => _ListContentsState();
}

class _ListContentsState extends State<_ListContents> {
  Map<String, dynamic>? _data;
  final List<Map<String, dynamic>> _items = [];
  bool _busy = false;
  Object? _error;

  String get _path => 'lists/${widget.id}';
  Map<String, dynamic> get _list =>
      Map<String, dynamic>.from(_data?['list'] as Map? ?? {});

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({int offset = 0}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await widget.api.videoSocialRequest(
        'GET',
        '$_path?offset=$offset',
      );
      if (!mounted) return;
      setState(() {
        _data = data;
        if (offset == 0) _items.clear();
        _items.addAll(_objects(data['items']));
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _change(Future<void> Function() callback) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      await callback();
      return true;
    } catch (error) {
      if (mounted) _notice(context, error);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _share({bool copyCode = false}) async {
    await _change(() async {
      final list = _list;
      final shared = list['shared'] == true && list['code'] is String
          ? list
          : (await widget.api.videoSocialRequest('POST', '$_path/share', data: {'enabled': true}))['list'] as Map;
      final invite = CvInvitation.fromCode(CvInvitationKind.list, '${shared['code'] ?? ''}');
      final link = invite?.shareUrl(shared['invite_url']);
      final copiedCode = copyCode || link == null;
      final value = copiedCode ? invite?.code : link;
      if (value == null) {
        if (mounted) _notice(context, tr('Code de la liste indisponible.'));
        return;
      }
      try {
        await Clipboard.setData(ClipboardData(text: value));
        if (mounted) _notice(context, copiedCode ? tr('Code copié.') : tr('Lien d’invitation copié.'));
      } catch (_) {
        if (mounted) _notice(context, tr('Le presse-papiers est indisponible.'));
      }
    });
    if (mounted) await _load();
  }

  Future<void> _edit() async {
    final values = await _editList(
      context,
      list: _list,
      dynamicList: _list['rules'] != null,
    );
    if (values == null || !mounted) return;
    await _change(() async {
      await widget.api.videoSocialRequest('PATCH', _path, data: values);
    });
    if (mounted) await _load();
  }

  Future<void> _remove({bool revoke = false}) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(revoke ? tr('Arrêter le partage ?') : tr('Retirer cette liste ?')),
        content: Text(
          revoke
              ? tr('Les personnes invitées perdront l’accès.')
              : tr('La liste disparaîtra de ton espace.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(tr('Annuler')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(tr('Confirmer')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final removed = await _change(() async {
      if (revoke) {
        await widget.api.videoSocialRequest(
          'POST',
          '$_path/share',
          data: {'enabled': false},
        );
      } else {
        await widget.api.videoSocialRequest('DELETE', _path);
      }
    });
    if (!mounted || !removed) return;
    if (revoke) {
      await _load();
    } else {
      Navigator.pop(context);
    }
  }

  void _openItem(Map<String, dynamic> item) {
    final app = context.read<AppState>();
    final movie = item['kind'] == 'movie';
    final Widget page = movie
        ? MovieDetailScreen(
            movie:
                app.movies
                    .where((m) => m.filePath == item['file_path'])
                    .firstOrNull ??
                Movie.fromJson(item),
          )
        : SeriesDetailScreen(
            series:
                app.series
                    .where((s) => s.showKey == item['show_key'])
                    .firstOrNull ??
                Series.fromJson({...item, 'name': item['title']}),
          );
    Navigator.push<void>(context, MaterialPageRoute(builder: (_) => page));
  }

  Future<void> _removeItem(Map<String, dynamic> item) async {
    await _change(() async {
      await widget.api.videoSocialRequest(
        'POST',
        '$_path/items',
        data: {'action': 'remove', 'kind': item['kind'], 'key': item['key']},
      );
    });
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    final next = _data?['next_offset'];
    final link = CvInvitation.fromCode(CvInvitationKind.list, '${list['code'] ?? ''}')?.shareUrl(list['invite_url']);
    return Scaffold(
      appBar: AppBar(title: Text('${list['name'] ?? tr('Liste cinéma')}')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_data != null)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (list['owner'] == true) ...[
                    OutlinedButton(
                      onPressed: _busy ? null : _edit,
                      child: Text(tr('Modifier')),
                    ),
                    if (list['shared'] != true || link != null)
                      OutlinedButton(
                        onPressed: _busy ? null : _share,
                        child: Text(list['shared'] == true ? tr('Copier le lien') : tr('Partager')),
                      ),
                    if (list['shared'] == true)
                      OutlinedButton(onPressed: _busy ? null : () => _share(copyCode: true),
                        child: Text(tr('Copier le code'))),
                    if (list['shared'] == true)
                      TextButton(
                        onPressed: _busy ? null : () => _remove(revoke: true),
                        child: Text(tr('Arrêter le partage')),
                      ),
                  ],
                  TextButton(
                    onPressed: _busy ? null : _remove,
                    child: Text(
                      list['owner'] == true
                          ? tr('Supprimer')
                          : tr('Retirer de mes listes'),
                    ),
                  ),
                ],
              ),
            if (_data != null)
              Text(
                '${tr('{n} titre(s)', {'n': '${_data!['total']}'})}${list['owner'] == false ? ' · ${tr('Lecture seule')}' : ''}',
              ),
            if (_error != null)
              ListTile(
                title: Text('$_error'),
                trailing: IconButton(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh),
                  tooltip: tr('Réessayer'),
                ),
              ),
            if (_busy) const LinearProgressIndicator(),
            if (_data != null && _items.isEmpty)
              Text(
                list['rules'] == null
                    ? tr('Ajoute des titres depuis leur fiche.')
                    : tr('Aucun titre ne correspond à ces filtres.'),
              ),
            for (final item in _items)
              ListTile(
                leading: Icon(
                  item['kind'] == 'movie'
                      ? Icons.movie_outlined
                      : Icons.live_tv_outlined,
                ),
                title: Text('${item['title']}'),
                subtitle: item['year'] == 0 ? null : Text('${item['year']}'),
                onTap: () => _openItem(item),
                trailing: list['owner'] == true && list['rules'] == null
                    ? IconButton(
                        tooltip: tr('Retirer'),
                        onPressed: _busy ? null : () => _removeItem(item),
                        icon: const Icon(Icons.remove_circle_outline),
                      )
                    : null,
              ),
            if (next is int)
              TextButton(
                onPressed: _busy ? null : () => _load(offset: next),
                child: Text(tr('Afficher la suite')),
              ),
          ],
        ),
      ),
    );
  }
}

class _InviteInput extends StatefulWidget {
  const _InviteInput({this.initialCode});
  final String? initialCode;
  @override
  State<_InviteInput> createState() => _InviteInputState();
}

class _InviteInputState extends State<_InviteInput> {
  late final _input = TextEditingController(text: widget.initialCode);
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('Rejoindre une liste')),
    content: TextField(
      controller: _input,
      autofocus: true,
      decoration: InputDecoration(labelText: tr('Lien d’invitation ou code')),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('Annuler')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _input.text.trim()),
        child: Text(tr('Rejoindre')),
      ),
    ],
  );
}

class _ListEditor extends StatefulWidget {
  const _ListEditor({required this.list, required this.dynamicList});
  final Map<String, dynamic>? list;
  final bool dynamicList;
  @override
  State<_ListEditor> createState() => _ListEditorState();
}

class _ListEditorState extends State<_ListEditor> {
  final _form = GlobalKey<FormState>();
  late final _rules = Map<String, dynamic>.from(
    widget.list?['rules'] as Map? ?? {},
  );
  late final _name = TextEditingController(
    text: '${widget.list?['name'] ?? ''}',
  );
  late final _fields = {
    for (final key in [
      'genre',
      'search',
      'source',
      'year_from',
      'year_to',
      'min_rating',
    ])
      key: TextEditingController(text: '${_rules[key] ?? ''}'),
  };

  @override
  void dispose() {
    _name.dispose();
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  Widget _dropdown(String key, String title, Map<String, String> choices) =>
      DropdownButtonFormField<String>(
        initialValue: choices.containsKey(_rules[key])
            ? _rules[key] as String
            : choices.keys.first,
        decoration: InputDecoration(labelText: title),
        items: [
          for (final item in choices.entries)
            DropdownMenuItem(value: item.key, child: Text(item.value)),
        ],
        onChanged: (value) => _rules[key] = value,
      );

  Widget _field(String key, String title, {bool numeric = false}) =>
      TextFormField(
        controller: _fields[key],
        decoration: InputDecoration(labelText: title),
        keyboardType: numeric
            ? const TextInputType.numberWithOptions(decimal: true)
            : TextInputType.text,
        validator: numeric
            ? (value) =>
                  (value ?? '').isNotEmpty &&
                      num.tryParse(value!.replaceAll(',', '.')) == null
                  ? tr('Valeur invalide')
                  : null
            : null,
      );

  void _save() {
    if (!_form.currentState!.validate()) return;
    final result = <String, dynamic>{'name': _name.text.trim()};
    if (widget.dynamicList) {
      for (final field in _fields.entries) {
        final value = field.value.text.trim();
        _rules[field.key] =
            field.key.startsWith('year_') || field.key == 'min_rating'
            ? num.tryParse(value.replaceAll(',', '.')) ?? 0
            : value;
      }
      result['rules'] = _rules;
    }
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(
      widget.list != null
          ? tr('Modifier la liste')
          : widget.dynamicList
          ? tr('Enregistrer des filtres')
          : tr('Nouvelle liste'),
    ),
    content: Form(
      key: _form,
      child: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              autofocus: true,
              maxLength: 80,
              decoration: InputDecoration(labelText: tr('Nom')),
              validator: (value) =>
                  (value ?? '').trim().isEmpty ? tr('Entre un nom') : null,
            ),
            if (widget.dynamicList) ...[
              _dropdown('kind', tr('Contenu'), {
                'all': tr('Films et séries'),
                'movie': tr('Films'),
                'show': tr('Séries'),
              }),
              _field('genre', tr('Genre')),
              _field('search', tr('Mot dans le titre')),
              _field('source', tr('Source')),
              _dropdown('quality', tr('Qualité'), {
                '': tr('Toutes'),
                '4K': '4K',
                '1440p': '1440p',
                '1080p': '1080p',
                '720p': '720p',
                '480p': '480p',
              }),
              _field('year_from', tr('Depuis l’année'), numeric: true),
              _field('year_to', tr('Jusqu’à l’année'), numeric: true),
              _field('min_rating', tr('Note minimale sur 10'), numeric: true),
              _dropdown('watched', tr('Mon visionnage'), {
                '': tr('Tout'),
                'seen': tr('Déjà vus'),
                'unseen': tr('Jamais vus'),
                'inprogress': tr('Films en cours'),
              }),
              _dropdown('sort', tr('Tri'), {
                'recent': tr('Ajouts récents'),
                'title': tr('Titre'),
                'year': tr('Année'),
                'rating': tr('Note'),
                'random': tr('Aléatoire chaque jour'),
              }),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('Annuler')),
      ),
      FilledButton(onPressed: _save, child: Text(tr('Enregistrer'))),
    ],
  );
}
