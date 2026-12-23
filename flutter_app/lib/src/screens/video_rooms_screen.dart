import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../i18n.dart';
import '../invitations.dart';
import 'player_screen.dart';

class VideoRoomState {
  VideoRoomState(this.data) : _clock = Stopwatch()..start();
  final Map<String, dynamic> data;
  final Stopwatch _clock;

  String get code => '${data['code']}';
  String? get inviteUrl => data['invite_url'] as String?;
  bool get host => data['host'] == true;
  int get version => (data['version'] as num).toInt();
  bool get playing => data['playing'] == true;
  double get rate => (data['rate'] as num).toDouble();
  double get position =>
      (data['position'] as num).toDouble() +
      (playing ? _clock.elapsedMilliseconds * rate / 1000 : 0);
  late final media = Map<String, dynamic>.from(data['media'] as Map);
  String get file => '${media['file_path']}';
  bool get episode => media['kind'] == 'episode';
  String get title {
    if (!episode) return '${media['title']}';
    final season = '${media['season']}'.padLeft(2, '0');
    final episodeNumber = '${media['episode']}'.padLeft(2, '0');
    return '${media['series_title']} — S${season}E$episodeNumber — ${media['title']}';
  }

  static Future<VideoRoomState?> request(
    Api api,
    String method,
    String path, {
    Object? data,
  }) async {
    final response = await api.videoSocialRequest(
      method,
      'rooms$path',
      data: data,
    );
    return response['room'] is Map
        ? VideoRoomState(Map<String, dynamic>.from(response['room'] as Map))
        : null;
  }
}

class VideoRoomSelection {
  const VideoRoomSelection(this.room);
  final VideoRoomState? room;
}

Route<void> videoRoomPlayerRoute(Api api, VideoRoomState room) =>
    MaterialPageRoute<void>(
      builder: (_) => PlayerScreen(
        streamUrl: api.streamUrl(room.file),
        title: room.title,
        filePath: room.file,
        startAt: room.position.round(),
        isSeries: room.episode,
        videoRoom: room,
        showKey: room.episode ? '${room.media['show_key']}' : null,
        seriesName: room.episode ? '${room.media['series_title']}' : null,
        tmdbId: (room.media['tmdb_id'] as num?)?.toInt() ?? 0,
      ),
    );

class VideoRoomsScreen extends StatelessWidget {
  const VideoRoomsScreen({super.key, this.invitationCode});
  final String? invitationCode;

  @override
  Widget build(BuildContext context) {
    final api = context.read<AppState>().api;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Salons vidéo'))),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: api == null
                ? Text(tr('Connecte-toi à ton compte CinéVault.'))
                : VideoRoomPanel(
                    api: api,
                    invitationCode: invitationCode,
                    onSelection: (selection) async {
                      final room = selection.room;
                      if (room != null) {
                        await Navigator.of(
                          context,
                        ).push<void>(videoRoomPlayerRoute(api, room));
                      }
                    },
                  ),
          ),
        ),
      ),
    );
  }
}

class VideoRoomPanel extends StatefulWidget {
  const VideoRoomPanel({
    super.key,
    required this.api,
    required this.onSelection,
    this.currentMedia,
    this.invitationCode,
  });
  final Api api;
  final Future<void> Function(VideoRoomSelection) onSelection;
  final Map<String, dynamic> Function()? currentMedia;
  final String? invitationCode;

  @override
  State<VideoRoomPanel> createState() => _VideoRoomPanelState();
}

class _VideoRoomPanelState extends State<VideoRoomPanel> {
  late final _code = TextEditingController(text: widget.invitationCode);
  late bool _showInvite = widget.invitationCode != null;
  VideoRoomState? _room;
  bool _busy = false;
  String _status = '';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _action(Future<void> Function() callback) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = '';
    });
    try {
      await callback();
    } catch (error) {
      if (mounted) setState(() => _status = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() => _action(() async {
    final room = await VideoRoomState.request(widget.api, 'GET', '/current');
    if (mounted) setState(() => _room = room);
  });

  Future<void> _open(VideoRoomState room) async {
    await widget.onSelection(VideoRoomSelection(room));
    if (mounted) {
      final current = await VideoRoomState.request(
        widget.api,
        'GET',
        '/current',
      );
      if (mounted) setState(() => _room = current);
    }
  }

  Future<void> _create({bool replace = false}) => _action(() async {
    final media = widget.currentMedia?.call();
    if (media == null || media.isEmpty) return;
    if (replace) media['version'] = _room!.version;
    final room = await VideoRoomState.request(
      widget.api,
      'POST',
      replace ? '/current/control' : '',
      data: media,
    );
    if (!mounted || room == null) return;
    setState(() => _room = room);
    await _open(room);
  });

  Future<void> _join() => _action(() async {
    final invite = CvInvitation.fromInput(CvInvitationKind.room, _code.text);
    if (invite == null) {
      setState(() => _status = tr('Entre le code de huit caractères ou le lien du salon.'));
      return;
    }
    final room = await VideoRoomState.request(
      widget.api,
      'POST',
      '/join',
      data: {'code': invite.code},
    );
    if (!mounted || room == null) return;
    setState(() { _room = room; _showInvite = false; });
    await _open(room);
  });

  Future<void> _end() => _action(() async {
    await VideoRoomState.request(widget.api, 'DELETE', '/current');
    if (!mounted) return;
    setState(() => _room = null);
    await widget.onSelection(const VideoRoomSelection(null));
  });

  Future<void> _copy(VideoRoomState room, {required bool link}) async {
    final invite = CvInvitation.fromCode(CvInvitationKind.room, room.code);
    final value = link ? invite?.shareUrl(room.inviteUrl) : invite?.code;
    if (value == null) {
      setState(() => _status = link ? tr('Lien d’invitation indisponible.') : tr('Code du salon indisponible.'));
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (mounted) setState(() => _status = link ? tr('Lien d’invitation copié.') : tr('Code copié.'));
    } catch (_) {
      if (mounted) setState(() => _status = tr('Le presse-papiers est indisponible.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = _room;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (room == null || _showInvite) ...[
            if (_showInvite)
              Text(tr('Invitation à un salon vidéo'))
            else if (widget.currentMedia != null)
              FilledButton.icon(
                onPressed: _busy ? null : _create,
                icon: const Icon(Icons.add),
                label: Text(tr('Créer un salon avec ce titre')),
              )
            else
              Text(
                tr('Lance un film ou un épisode pour créer un salon dans les réglages du lecteur.'),
              ),
            const SizedBox(height: 12),
            TextField(
              controller: _code,
              decoration: InputDecoration(
                labelText: tr('Code ou lien d’invitation'),
              ),
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) {
                if (!_busy) _join();
              },
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _busy ? null : _join,
              child: Text(tr('Rejoindre')),
            ),
            if (_showInvite && room != null)
              TextButton(onPressed: _busy ? null : () => setState(() => _showInvite = false),
                child: Text(tr('Revenir au salon actuel'))),
          ] else ...[
            Text(room.title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              room.host
                  ? tr('Tu contrôles la lecture.')
                  : tr('La lecture suit l’hôte. Le son et les sous-titres restent personnels.'),
            ),
            SelectableText(
              tr('Code : {code}', {'code': room.code}),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final member
                in (room.data['members'] as List? ?? const []).whereType<Map>())
              Text(
                '${member['name']}${member['host'] == true ? ' · ${tr('Hôte')}' : ''}${member['online'] == false ? ' · ${tr('Déconnecté')}' : ''}',
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: _busy ? null : () => _action(() => _open(room)),
                  child: Text(tr('Ouvrir le lecteur')),
                ),
                if (room.host &&
                    widget.currentMedia != null &&
                    widget.currentMedia!()['key'] != room.file)
                  OutlinedButton(
                    onPressed: _busy ? null : () => _create(replace: true),
                    child: Text(tr('Partager ce titre')),
                  ),
                if (CvInvitation.fromCode(CvInvitationKind.room, room.code)?.shareUrl(room.inviteUrl) != null)
                  OutlinedButton(
                    onPressed: _busy ? null : () => _copy(room, link: true),
                    child: Text(tr('Copier le lien')),
                  ),
                OutlinedButton(
                  onPressed: _busy ? null : () => _copy(room, link: false),
                  child: Text(tr('Copier le code')),
                ),
                TextButton(
                  onPressed: _busy ? null : _end,
                  child: Text(
                    room.host ? tr('Terminer le salon') : tr('Quitter le salon'),
                  ),
                ),
              ],
            ),
          ],
          if (_status.isNotEmpty) Text(_status),
          TextButton(
            onPressed: _busy ? null : _refresh,
            child: Text(tr('Actualiser')),
          ),
        ],
      ),
    );
  }
}
