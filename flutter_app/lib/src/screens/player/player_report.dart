part of '../player_screen.dart';

extension _PlaybackReporting on _PlayerScreenState {
  Future<void> _reportPlayback() async {
    final api = _api;
    if (api == null) return;
    final audio = _audioIdx ?? _defaultAudio;
    final sub = _subSel >= 0 && _subSel < _subs.length ? _subs[_subSel] : null;
    final report = <String, dynamic>{
      'session_id': _sessionId,
      'title': _curTitle,
      'position': _absPos,
      'device': DeviceProfile.isTv ? 'Android TV' : 'Android',
      'audio': audio?.toString() ?? '',
      'subtitles': sub is Map ? '${sub['label'] ?? sub['name'] ?? ''}' : '',
      'mode': _isLocal ? 'Hors ligne' : widget.isLiveStream ? 'Direct TV' :
          _useHls ? 'HLS' : _remux ? 'Remux / transcodage' : 'Direct',
    };
    var category = 'video';
    var note = '';
    var sending = false;
    var status = '';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (ctx, update) => AlertDialog(
        title: Text(tr('Signaler un problème de lecture')),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Le titre et les détails techniques seront envoyés à l’administration.')),
          DropdownButton<String>(
            autofocus: true,
            value: category,
            onChanged: sending ? null : (value) => update(() => category = value!),
            items: [
              DropdownMenuItem(value: 'video', child: Text(tr('Image'))),
              DropdownMenuItem(value: 'audio', child: Text(tr('Son'))),
              DropdownMenuItem(value: 'subtitles', child: Text(tr('Sous-titres'))),
              DropdownMenuItem(value: 'buffering', child: Text(tr('Coupures ou chargement'))),
              DropdownMenuItem(value: 'other', child: Text(tr('Autre'))),
            ],
          ),
          TextField(maxLength: 380, maxLines: 2, onChanged: (value) => note = value,
              decoration: InputDecoration(labelText: tr('Détails (facultatif)'))),
          if (status.isNotEmpty) Semantics(liveRegion: true, child: Text(status)),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(tr('Fermer'))),
          FilledButton(onPressed: sending ? null : () async {
            update(() { sending = true; status = tr('Envoi…'); });
            final id = await api.reportPlayback({...report, 'category': category, 'note': note});
            if (!ctx.mounted) return;
            update(() {
              status = id == null ? tr('Envoi impossible. Réessaie.') : tr('Signalement envoyé · n°{id}', {'id': id});
              sending = id != null;
            });
          }, child: Text(tr('Envoyer'))),
        ],
      )),
    );
  }
}
