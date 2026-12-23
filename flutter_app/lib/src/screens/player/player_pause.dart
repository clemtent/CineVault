part of '../player_screen.dart';

extension _PauseSceneX on _PlayerScreenState {
  bool get _pauseSceneVisible => _paused && _ready && !_reloading && !_locked &&
      _error == null && !_sleepPrompted && !_endWasVisible && !widget.isLiveStream && !Pip.isActive && _isTopRoute;

  Widget _pauseScene(PlayerMetrics m) {
    Movie? movie;
    if (!widget.isSeries && _curFile != null) {
      for (final candidate in _app.movies) {
        if (candidate.filePath == _curFile) { movie = candidate; break; }
      }
    }
    final ep = widget.isSeries && !_isChannel && _epIndex >= 0 && _epIndex < _eps.length ? _eps[_epIndex] : null;
    final series = _seriesDetail;
    final title = widget.isSeries && _seriesName.isNotEmpty ? _seriesName : movie?.title ?? _curTitle;
    final art = widget.isSeries ? series?.posterPath ?? '' : movie?.posterPath ?? '';
    final id = widget.isSeries ? series?.tmdbId ?? widget.tmdbId : movie?.tmdbId ?? widget.tmdbId;
    final kind = widget.isSeries ? tr('Série') : movie != null ? tr('Film') : tr('Vidéo');
    final meta = [if (movie != null && movie.year > 0) '${movie.year}',
      if (movie != null && movie.runtime > 0) cvDurationLabel(movie.runtime),
      if (movie != null && movie.voteAverage > 0) cvRatingLabel(movie.voteAverage)].join(' · ');
    return ValueListenableBuilder<int>(valueListenable: _tick, builder: (context, _, __) => CvPlayerPause(
      title: title, kind: kind, meta: meta,
      titleArt: CvMediaTitle(api: _api, tmdbId: id, kind: widget.isSeries ? 'tv' : 'movie',
        title: title, logoPath: movie?.logoPath ?? '', maxHeight: m.size.height < CvBreakpoints.medium ? CvCinema.compactLogo : CvCinema.pauseLogo,
        style: CvCinema.pauseTitle(m.f)),
      subtitle: ep == null ? '' : _epLine(ep),
      overview: ep?.overview.isNotEmpty == true ? ep!.overview : movie?.overview ?? series?.overview ?? '',
      artUrl: art.isNotEmpty ? _api?.imageUrl(art, size: 'w342') ?? '' : '',
      position: _absPos, duration: _total,
      insets: EdgeInsets.fromLTRB(m.insets.left, m.topChrome + CvSpace.s2, m.insets.right, m.insets.bottom + m.hit + CvSpace.s3),
      resumeFocus: _playFocus,
      restartFocus: _restartFocus,
      episodesFocus: _pauseEpisodesFocus,
      onResume: _resumeVideo,
      onRestart: () => _seekToAbs(0),
      onEpisodes: _hasEps ? _showEpisodes : null,
      onSeek: (position) => _seekToAbs(position),
      timelineFocus: _scrubFocus,
      onTimelineKey: _onScrubKey,
    ));
  }
}
