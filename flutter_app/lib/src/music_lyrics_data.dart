// Données de paroles fidèles au serveur : aucun horaire de mot n'est fabriqué.
import 'dart:convert';

class MusicLyricsData {
  const MusicLyricsData({
    this.lines = const [],
    this.lrc = '',
    this.plain = '',
    this.synced = false,
    this.estimated = false,
    this.pending = false,
    this.source = '',
    this.syncLevel = 'none',
    this.retryAfter = 12,
  });
  final List<Map<String, dynamic>> lines;
  final String lrc, plain, source, syncLevel;
  final bool synced, estimated, pending;
  final int retryAfter;
  bool get isEmpty =>
      lines.isEmpty && lrc.trim().isEmpty && plain.trim().isEmpty;
  String get signature => jsonEncode(toJson());

  factory MusicLyricsData.fromJson(Map<String, dynamic> data) {
    final lines = <Map<String, dynamic>>[];
    if (data['lines'] is List) {
      for (final row in (data['lines'] as List).take(10000)) {
        if (row is! Map ||
            row['text'] is! String ||
            (row['text'] as String).trim().isEmpty) {
          continue;
        }
        final text = (row['text'] as String).substring(
          0,
          (row['text'] as String).length.clamp(0, 5000),
        );
        final line = <String, dynamic>{'text': text};
        for (final k in ['id', 'role', 'parent', 'agent']) {
          if (row[k] is String) {
            line[k] = (row[k] as String).substring(
              0,
              (row[k] as String).length.clamp(0, 160),
            );
          }
        }
        for (final k in ['t', 'end']) {
          if (row[k] is num && (row[k] as num).isFinite) line[k] = row[k];
        }
        if (row['words'] is List && (row['words'] as List).length <= 300) {
          final words = <Map<String, dynamic>>[];
          for (final word in row['words'] as List) {
            if (word is! Map ||
                word['text'] is! String ||
                (word['text'] as String).length > 5000 ||
                word['t'] is! num ||
                !(word['t'] as num).isFinite) {
              words.clear();
              break;
            }
            final w = <String, dynamic>{'text': word['text'], 't': word['t']};
            if (word['end'] is num && (word['end'] as num).isFinite) {
              w['end'] = word['end'];
            }
            if (word['group'] is int && word['group'] >= 0) {
              w['group'] = word['group'];
            }
            words.add(w);
          }
          if (words.isNotEmpty) line['words'] = words;
        }
        lines.add(line);
      }
    }
    final status = data['alignment_status'];
    final retry = status is Map && status['retry_after'] is num
        ? (status['retry_after'] as num).toInt()
        : 12;
    final retryable =
        status is Map &&
        status['completed'] != true &&
        [
          'queued',
          'running',
          'deferred',
          'busy',
          'failed',
          'partial',
        ].contains(status['state']) &&
        retry > 0 &&
        retry <= 300;
    return MusicLyricsData(
      lines: lines,
      lrc: data['lrc'] is String ? data['lrc'] : '',
      plain: data['plain'] is String ? data['plain'] : '',
      synced:
          data['synced'] != false &&
          (lines.isNotEmpty
              ? lines.every((l) => l['t'] is num && l['t'] >= 0)
              : '${data['lrc'] ?? ''}'.contains(RegExp(r'\[\d+:\d+'))),
      source: '${data['source'] ?? ''}',
      syncLevel: '${data['sync_level'] ?? 'none'}',
      estimated: data['estimated'] == true || data['alignment'] == 'estimated',
      pending:
          data['rich_pending'] == true ||
          data['alignment_pending'] == true ||
          retryable,
      retryAfter: retry.clamp(3, 30),
    );
  }

  Map<String, dynamic> toJson() => {
    'lines': lines,
    'lrc': lrc,
    'plain': plain,
    'synced': synced,
    'estimated': estimated,
    'source': source,
    'sync_level': syncLevel,
  };
}

/// Les messages d'une ancienne chanson ne peuvent pas agir sur la nouvelle.
class MusicLyricsAction {
  const MusicLyricsAction(this.action, [this.time]);
  final String action;
  final double? time;
  static MusicLyricsAction? parse(
    String message,
    String trackId,
    double duration,
  ) {
    if (message.length > 2048) return null;
    try {
      final data = jsonDecode(message);
      if (data is! Map || data['id'] != trackId || trackId.isEmpty) return null;
      final action = data['action'];
      if (![
        'seek',
        'play',
        'previous',
        'next',
        'shuffle',
        'repeat',
      ].contains(action)) {
        return null;
      }
      if (action == 'seek') {
        final value = data['time'];
        if (value is! num ||
            !value.isFinite ||
            value < 0 ||
            duration <= 0 ||
            value > duration) {
          return null;
        }
        return MusicLyricsAction(action, value.toDouble());
      }
      return MusicLyricsAction(action);
    } catch (_) {
      return null;
    }
  }
}
