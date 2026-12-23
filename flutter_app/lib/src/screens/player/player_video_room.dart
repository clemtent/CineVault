part of '../player_screen.dart';

extension _VideoRoomPlayer on _PlayerScreenState {
  bool get _videoRoomAvailable =>
      _api != null &&
      !widget.isPrivate &&
      !widget.isLiveStream &&
      !_isChannel &&
      (_curFile?.isNotEmpty ?? false) &&
      (widget.isSeries ||
          _videoRoom?.file == _curFile ||
          _app.movies.any((movie) => movie.filePath == _curFile));

  bool get _waitingForRoomHost =>
      _videoRoom != null && !_videoRoom!.host && !_videoRoomApplying;

  Map<String, dynamic> _videoRoomPlayback({int? position, bool? playing}) {
    if (!_videoRoomAvailable) return {};
    return {
      'kind': widget.isSeries ? 'episode' : 'movie',
      'key': _curFile,
      'position': position ?? _absPos,
      'playing': playing ?? !_paused,
      'rate': _speed,
    };
  }

  Future<void> _showVideoRoomPanel() async {
    final api = _api;
    if (api == null) return;
    final result = await showDialog<VideoRoomSelection>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('Salon vidéo')),
        contentPadding: EdgeInsets.zero,
        content: SizedBox(
          width: 510,
          child: VideoRoomPanel(
            api: api,
            currentMedia: _videoRoomAvailable ? _videoRoomPlayback : null,
            onSelection: (selection) async {
              if (dialog.mounted) Navigator.pop(dialog, selection);
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(tr('Fermer')),
          ),
        ],
      ),
    );
    if (!mounted || result == null) return;
    final room = result.room;
    if (room == null) {
      _unsetVideoRoom();
    } else if (room.file != _curFile) {
      _replaceVideoRoom(room);
    } else {
      _videoRoom = room;
      _startVideoRoomPolling();
      await _syncVideoRoom(room);
    }
  }

  void _startVideoRoomPolling() {
    _videoRoomTimer?.cancel();
    if (_videoRoom == null) return;
    _videoRoomTimer = Timer.periodic(
      const Duration(milliseconds: 1400),
      (_) => unawaited(_pollVideoRoom()),
    );
    unawaited(_pollVideoRoom());
  }

  void _unsetVideoRoom() {
    _videoRoomTimer?.cancel();
    _videoRoomTimer = null;
    _videoRoom = null;
    _videoRoomOutgoing = null;
  }

  void _replaceVideoRoom(VideoRoomState room) {
    if (!_isTopRoute || _videoRoomReplacing || _api == null) return;
    _videoRoomReplacing = true;
    _unsetVideoRoom();
    Navigator.of(
      context,
    ).pushReplacement<void, void>(videoRoomPlayerRoute(_api!, room));
  }

  Future<void> _pollVideoRoom() async {
    final api = _api;
    final previous = _videoRoom;
    if (api == null ||
        previous == null ||
        _videoRoomPolling ||
        _videoRoomSending ||
        _videoRoomOutgoing != null)
      return;
    _videoRoomPolling = true;
    try {
      final remote = await VideoRoomState.request(api, 'GET', '/current');
      if (!mounted ||
          _videoRoom?.code != previous.code ||
          _videoRoomSending ||
          _videoRoomOutgoing != null)
        return;
      if (remote == null || remote.code != previous.code) {
        _unsetVideoRoom();
        _showToast(tr('Le salon vidéo est terminé.'));
        return;
      }
      if (remote.version < _videoRoom!.version) return;
      if (!_videoRoomConnected) _showToast(tr('Salon vidéo reconnecté.'));
      _videoRoomConnected = true;
      final changed = remote.version != _videoRoom!.version;
      _videoRoom = remote;
      if (!remote.host || changed || remote.file != _curFile)
        await _syncVideoRoom(remote);
    } catch (error) {
      if (!mounted || _videoRoom?.code != previous.code) return;
      if (error is VideoSocialException &&
          (error.status == 401 || error.status == 403)) {
        _unsetVideoRoom();
        _showToast(error.message);
      } else if (_videoRoomConnected) {
        _videoRoomConnected = false;
        _showToast(tr('Salon vidéo : reconnexion en cours…'));
      }
    } finally {
      _videoRoomPolling = false;
    }
  }

  Future<void> _syncVideoRoom(VideoRoomState remote) async {
    if (_videoRoomApplying || _reloading || _error != null || _restoring)
      return;
    if (remote.file != _curFile) {
      _replaceVideoRoom(remote);
      return;
    }
    final v = _video;
    if (v == null || !v.value.isInitialized) return;
    _videoRoomApplying = true;
    try {
      if (_speed != remote.rate) {
        _syncRel();
        _speed = remote.rate;
        await v.setPlaybackSpeed(_speed);
      }
      final target = remote.position.round();
      final clipped = _total > 0 ? target.clamp(0, _total) : target;
      if (!remote.playing && !_paused) _pauseVideo();
      if ((_absPos - clipped).abs() >= (remote.playing ? 3 : 1))
        await _seekToAbs(clipped);
      if (mounted &&
          remote.playing &&
          _paused &&
          (_total <= 0 || clipped < _total))
        _resumeVideo();
    } catch (_) {
      // Le lecteur peut avoir changé de piste depuis le début de la synchronisation.
    } finally {
      _videoRoomApplying = false;
    }
  }

  void _publishVideoRoom({int? position, bool? playing}) {
    if (_videoRoomApplying || _videoRoom?.host != true) return;
    final change = _videoRoomPlayback(position: position, playing: playing);
    if (change.isEmpty) return;
    _videoRoomOutgoing = change;
    unawaited(_sendVideoRoom());
  }

  Future<void> _sendVideoRoom() async {
    final api = _api;
    if (api == null || _videoRoomSending) return;
    _videoRoomSending = true;
    try {
      while (mounted &&
          _videoRoom?.host == true &&
          _videoRoomOutgoing != null) {
        final code = _videoRoom!.code;
        final change = _videoRoomOutgoing!;
        _videoRoomOutgoing = null;
        try {
          final updated = await VideoRoomState.request(
            api,
            'POST',
            '/current/control',
            data: {...change, 'version': _videoRoom!.version},
          );
          if (mounted && updated?.code == code && _videoRoom?.code == code)
            _videoRoom = updated;
        } catch (error) {
          if (!mounted || _videoRoom?.code != code) return;
          if (error is! VideoSocialException || error.status != 409)
            _showToast(tr('Commande du salon non transmise.'));
          try {
            final current = await VideoRoomState.request(
              api,
              'GET',
              '/current',
            );
            if (mounted && current?.code == code && _videoRoom?.code == code) {
              _videoRoom = current;
              if (_videoRoomOutgoing == null && current != null)
                await _syncVideoRoom(current);
            }
          } catch (_) {
            _videoRoomOutgoing = null;
            return;
          }
        }
      }
    } finally {
      _videoRoomSending = false;
    }
  }

  void _closeVideoRoomPlayback() {
    final room = _videoRoom;
    final api = _api;
    if (!_videoRoomReplacing &&
        room?.host == true &&
        room?.file == _curFile &&
        api != null &&
        !_videoRoomSending) {
      final payload = _videoRoomPlayback(playing: false);
      if (payload.isNotEmpty) {
        unawaited(
          VideoRoomState.request(
            api,
            'POST',
            '/current/control',
            data: {...payload, 'version': room!.version},
          ).then<void>((_) {}).catchError((Object _) {}),
        );
      }
    }
    _unsetVideoRoom();
  }
}
