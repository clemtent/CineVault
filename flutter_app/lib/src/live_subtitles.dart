// CinéVault · live_subtitles.dart — sous-titres de la TV EN DIRECT (contrat L1).
//
// Le serveur (/api/livetv/subs/<cid>) donne les pistes WebVTT déclarées par la chaîne :
// chacune est une PLAYLIST HLS (m3u8) de petits segments .vtt, servie par le relais
// /api/livetv/p/<cid>. Le lecteur vidéo de l'app (video_player / ExoPlayer) ne DESSINE
// pas les pistes texte : on lit donc cette playlist nous-mêmes et on rend les répliques
// avec le calque des films (même apparence, sous-titres dynamiques compris).
//
// Calage sur l'image (vérifié sur une chaîne Pluto : vidéo et sous-titres ont les mêmes
// rangs de segments, les mêmes durées, la même fenêtre de direct) :
//  • chaque segment a un rang (EXT-X-MEDIA-SEQUENCE + index) et une place sur la FRISE
//    de la playlist (somme des EXTINF), commune à la vidéo ;
//  • les heures des répliques (X-TIMESTAMP-MAP, heures « du programme ») sont ramenées sur
//    la frise par RECOUPEMENT : une réplique chevauche forcément le segment qui la
//    contient → on retient le décalage compatible avec le plus de répliques, séparément
//    pour chaque suite de discontinuités (coupures pub des chaînes gratuites) ;
//  • l'instant affiché = début de la fenêtre d'ExoPlayer + sa position (relative à ce
//    début). Quand la fenêtre glisse (nouveau segment), la position recule d'un segment :
//    on recale alors le premier rang de la fenêtre sur le dernier segment publié.
// Un décalage manuel (± 0,5 s, [offsetMs]) corrige le reste.
//
// Piste GÉNÉRÉE PAR IA (contrat L2, `ai: true`, /api/livetv/cc/<cid>/subs.m3u8) : le
// serveur transcrit le son en direct et RECOPIE les rangs et les durées de la playlist
// vidéo ; chaque segment commence par `X-TIMESTAMP-MAP=MPEGTS:<pts du segment vidéo>,
// LOCAL:00:00:00.000` → ses répliques sont comptées depuis le DÉBUT DE CE SEGMENT et se
// posent directement sur la frise (aucun recoupement à deviner). Un segment pas encore
// transcrit est servi VIDE : on le relit (de plus en plus espacé) tant qu'il est récent.

import 'dart:async';
import 'dart:convert' show LineSplitter;

import 'subtitle_emphasis.dart';

/// Lit le texte d'une URL (playlist, segment) ; null = échec. (Api.fetchLiveText)
typedef LiveTextFetcher = Future<String?> Function(String url);

class _Seg {
  _Seg(this.seq, this.disc, this.start, this.dur, this.uri, this.seen);
  final int seq, disc;
  final double start, dur;
  final String uri;
  final DateTime seen;
  bool loaded = false;
  int failures = 0;
  // Piste IA : lectures revenues vides (pas encore transcrit) et prochain essai.
  int empties = 0;
  DateTime? retryAt;
  double get end => start + dur;
}

class _LCue {
  const _LCue(this.disc, this.start, this.end, this.text);
  final int disc;
  final double start, end;
  final String text;
}

/// Sous-titres d'une chaîne en direct : sondage de la playlist, segments, calage.
/// [url] = URL ABSOLUE de la playlist de sous-titres (Api.liveResourceUrl) ; [fetch] lit
/// une playlist ou un segment (Api.fetchLiveText : le jeton ne part jamais vers un CDN).
/// [ai] = piste transcrite par le serveur (contrat L2) : segments relus tant qu'ils sont
/// vides, répliques posées sur la frise depuis le début de leur segment.
class LiveSubtitles {
  LiveSubtitles({required String url, required LiveTextFetcher fetch, bool ai = false})
      : _url = url,
        _fetch = fetch,
        _ai = ai;

  final String _url;
  final LiveTextFetcher _fetch;
  final bool _ai;

  static const int _wrap = 8589934592; // 2^33 : horloge MPEG-TS (90 kHz) qui boucle
  // Piste IA : un segment servi vide est relu pendant cette durée après sa première
  // apparition (au-delà, il a déjà défilé à l'image : c'était un passage sans paroles).
  static const Duration _aiRetryFor = Duration(seconds: 60);

  final Map<int, _Seg> _segs = <int, _Seg>{};
  final List<_LCue> _cues = <_LCue>[];
  final Set<String> _cueKeys = <String>{};
  // Recoupements par discontinuité : intervalles admissibles du décalage frise ↔ répliques.
  final Map<int, List<(double, double)>> _spans = <int, List<(double, double)>>{};
  final Map<int, double> _offset = <int, double>{};
  final Map<int, int> _mpegBase = <int, int>{};

  Timer? _timer;
  bool _closed = false, _polling = false, _ended = false;
  int _failures = 0;
  double _targetDur = 6;
  int _windowCount = 0, _firstSeq = -1, _lastSeq = -1;
  double _avgDur = 6;

  // Position d'ExoPlayer (relative au début de SA fenêtre de direct).
  int _ctrl = 0, _exoFirst = -1, _posMs = -1;
  DateTime _posAt = DateTime.now();
  DateTime? _dropAt;
  bool _playing = false;
  int _durMs = 0;

  bool? _caps;
  int _capsAt = -1;

  /// Décalage manuel (ms) : + = répliques affichées plus tard.
  int offsetMs = 0;

  /// La playlist répond (au moins une lecture réussie).
  bool get hasTimeline => _segs.isNotEmpty;

  /// Playlist injoignable depuis plusieurs essais (rien reçu).
  bool get failing => _failures >= 3 && _segs.isEmpty;

  /// Piste écrite « tout en majuscules » (sous-titres codés américains) : la règle des
  /// capitales des sous-titres dynamiques est alors coupée (spec §2).
  bool get allCaps {
    if (_capsAt != _cues.length) {
      _capsAt = _cues.length;
      _caps = _cues.length >= 6 && SubEmphasis.mostlyCaps(_cues.map((c) => c.text));
    }
    return _caps ?? false;
  }

  void start() => unawaited(_poll());

  void dispose() {
    _closed = true;
    _timer?.cancel();
  }

  // ── Sondage de la playlist ────────────────────────────────────────────────
  void _schedule() {
    if (_closed) return;
    _timer?.cancel();
    final base = _ended ? 10.0 : (_targetDur / 3).clamp(1.0, 2.0);
    final wait = _failures > 0 ? (base * (1 + _failures)).clamp(base, 10.0) : base;
    _timer = Timer(Duration(milliseconds: (wait * 1000).round()), () => unawaited(_poll()));
  }

  Future<void> _poll() async {
    if (_closed || _polling) return;
    _polling = true;
    try {
      final body = await _fetch(_url);
      if (_closed) return;
      if (body == null || !body.trimLeft().startsWith('#EXTM3U')) {
        _failures++;
        return;
      }
      _failures = 0;
      _parsePlaylist(body);
      await _loadSegments();
    } catch (_) {
      _failures++;
    } finally {
      _polling = false;
      _schedule();
    }
  }

  void _reset() {
    _segs.clear();
    _cues.clear();
    _cueKeys.clear();
    _spans.clear();
    _offset.clear();
    _mpegBase.clear();
    _exoFirst = -1;
  }

  void _parsePlaylist(String text) {
    var mediaSeq = 0, discSeq = 0, discCount = 0, i = 0;
    var td = _targetDur;
    double? extinf;
    final list = <(int, int, double, String)>[];
    for (final raw in const LineSplitter().convert(text)) {
      final l = raw.trim();
      if (l.isEmpty) continue;
      if (l.startsWith('#EXT-X-TARGETDURATION:')) {
        td = double.tryParse(l.substring(22).trim()) ?? td;
      } else if (l.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        mediaSeq = int.tryParse(l.substring(22).trim()) ?? 0;
      } else if (l.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE:')) {
        discSeq = int.tryParse(l.substring(30).trim()) ?? 0;
      } else if (l == '#EXT-X-DISCONTINUITY') {
        discCount++;
      } else if (l == '#EXT-X-ENDLIST') {
        _ended = true;
      } else if (l.startsWith('#EXTINF:')) {
        extinf = double.tryParse(l.substring(8).split(',').first.trim());
      } else if (!l.startsWith('#')) {
        list.add((mediaSeq + i, discSeq + discCount, (extinf ?? td) > 0 ? (extinf ?? td) : td, l));
        i++;
        extinf = null;
      }
    }
    if (list.isEmpty) return;
    _targetDur = td > 0 ? td : _targetDur;
    // Frise inconnue (autre session, retour en arrière) → on repart de zéro.
    if (_segs.isNotEmpty && list.first.$1 < _firstSeq - 2 && !list.any((s) => _segs.containsKey(s.$1))) _reset();
    final now = DateTime.now();
    final base = Uri.parse(_url);
    _Seg? prev;
    var added = false;
    for (final s in list) {
      final have = _segs[s.$1];
      if (have != null) {
        prev = have;
        continue;
      }
      double start;
      final before = prev ?? _segs[s.$1 - 1];
      if (before != null) {
        start = before.end;
      } else if (_lastSeq >= 0 && _segs[_lastSeq] != null && s.$1 > _lastSeq) {
        // Segments manqués (appli en arrière-plan) : durée cible pour les trous.
        start = _segs[_lastSeq]!.end + (s.$1 - _lastSeq - 1) * _targetDur;
      } else {
        start = 0;
      }
      final seg = _Seg(s.$1, s.$2, start, s.$3, base.resolve(s.$4).toString(), now);
      _segs[s.$1] = seg;
      prev = seg;
      added = true;
    }
    _firstSeq = list.first.$1;
    _lastSeq = list.last.$1;
    _windowCount = list.length;
    _avgDur = list.fold<double>(0, (a, s) => a + s.$3) / list.length;
    // Nouveau segment vu juste après un glissement de fenêtre d'ExoPlayer : c'est le sien.
    final drop = _dropAt;
    if (added && drop != null && now.difference(drop).inMilliseconds < 1800) _exoFirst = _alignedFirst();
    if (_exoFirst < 0) _exoFirst = _firstSeq;
    // Ménage : ~10 minutes derrière la fenêtre.
    _segs.removeWhere((k, _) => k < _firstSeq - 120);
    if (_cues.length > 500) {
      final old = _cues.sublist(0, _cues.length - 400);
      _cues.removeRange(0, _cues.length - 400);
      for (final c in old) {
        _cueKeys.remove(_key(c.disc, c.start, c.text));
      }
    }
  }

  Future<void> _loadSegments() async {
    // Segments de la fenêtre pas encore lus, du plus ancien au plus récent (au plus 8).
    // Piste IA : un segment revenu vide attend son prochain essai (retryAt).
    final now = DateTime.now();
    final todo = _segs.values
        .where((s) => !s.loaded && s.failures < 3 && s.seq >= _firstSeq &&
            (s.retryAt == null || !now.isBefore(s.retryAt!)))
        .toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    for (final s in todo.take(8)) {
      if (_closed) return;
      final vtt = await _fetch(s.uri);
      if (vtt == null) {
        s.failures++;
        continue;
      }
      final n = _ingest(s, vtt);
      if (_ai && n == 0 && DateTime.now().difference(s.seen) < _aiRetryFor) {
        // Pas encore transcrit (ou passage sans paroles) : relu dans 2 s, puis de plus en
        // plus espacé (8 s au plus) tant qu'il est récent.
        s.empties++;
        s.retryAt = DateTime.now().add(Duration(seconds: (1 + s.empties).clamp(2, 8)));
        continue;
      }
      s.loaded = true;
    }
  }

  static String _key(int disc, double start, String text) => '$disc|${start.toStringAsFixed(2)}|$text';

  // ── Segment WebVTT ────────────────────────────────────────────────────────
  /// Lit un segment ; renvoie le nombre de répliques qu'il contient (0 = vide).
  int _ingest(_Seg seg, String vtt) {
    final blocks = vtt.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split(RegExp(r'\n\s*\n'));
    double local = 0;
    int? mpeg;
    for (final l in blocks.isEmpty ? const <String>[] : blocks.first.split('\n')) {
      final t = l.trim();
      if (!t.startsWith('X-TIMESTAMP-MAP=')) continue;
      final m = RegExp(r'MPEGTS:(\d+)').firstMatch(t);
      final lo = RegExp(r'LOCAL:([0-9:.,]+)').firstMatch(t);
      if (m != null) mpeg = int.tryParse(m.group(1)!);
      if (lo != null) local = _ts(lo.group(1)!) ?? 0;
    }
    double shift;
    if (_ai) {
      // Piste IA (L2) : LOCAL:0 = première image du segment vidéo → heures de la frise.
      shift = seg.start - local;
    } else {
      shift = -local;
      final m0 = mpeg;
      if (m0 != null) {
        final b = _mpegBase.putIfAbsent(seg.disc, () => m0);
        var v = m0;
        if (v - b > _wrap ~/ 2) v -= _wrap;
        if (b - v > _wrap ~/ 2) v += _wrap;
        shift += v / 90000;
      }
    }
    // Recoupements (pistes des chaînes seulement : la piste IA est déjà sur la frise).
    final spans = _ai ? null : _spans.putIfAbsent(seg.disc, () => <(double, double)>[]);
    var found = 0;
    for (final b in blocks) {
      final lines = b.split('\n');
      final ti = lines.indexWhere((l) => l.contains('-->'));
      if (ti < 0) continue;
      final parts = lines[ti].split('-->');
      if (parts.length < 2) continue;
      final a = _ts(parts[0]);
      final e = _ts(parts[1].trim().split(RegExp(r'\s+')).first);
      if (a == null || e == null || e <= a) continue;
      final text = lines
          .sublist(ti + 1)
          .join('\n')
          .replaceAll(RegExp(r'<(?!/?[ibu]>)[^>]*>', caseSensitive: false), '')
          .trim();
      if (text.replaceAll(RegExp(r'</?[ibu]>', caseSensitive: false), '').trim().isEmpty) continue;
      found++;
      final start = a + shift, end = e + shift;
      if (spans != null) {
        // La réplique chevauche ce segment : décalage ∈ [début − fin du segment, fin − début].
        spans.add((start - seg.start - seg.dur, end - seg.start));
        _offset.remove(seg.disc);
      }
      final k = _key(seg.disc, start, text);
      if (_cueKeys.add(k)) _cues.add(_LCue(seg.disc, start, end, text));
    }
    if (spans != null && spans.length > 400) spans.removeRange(0, spans.length - 400);
    return found;
  }

  static double? _ts(String raw) {
    final s = raw.trim().replaceAll(',', '.');
    final p = s.split(':');
    try {
      if (p.length == 3) return int.parse(p[0]) * 3600 + int.parse(p[1]) * 60 + double.parse(p[2]);
      if (p.length == 2) return int.parse(p[0]) * 60 + double.parse(p[1]);
    } catch (_) {}
    return null;
  }

  /// Décalage frise → heures des répliques d'une discontinuité : milieu de la zone
  /// compatible avec le PLUS de répliques (robuste aux répliques répétées ou décalées).
  double? _discOffset(int disc) {
    final cached = _offset[disc];
    if (cached != null) return cached;
    final spans = _spans[disc];
    if (spans == null || spans.isEmpty) return null;
    final ev = <(double, int)>[];
    for (final (lo, hi) in spans) {
      if (hi < lo) continue;
      ev.add((lo, 1));
      ev.add((hi, -1));
    }
    if (ev.isEmpty) return null;
    ev.sort((x, y) => x.$1 != y.$1 ? x.$1.compareTo(y.$1) : y.$2.compareTo(x.$2));
    var cur = 0, best = 0;
    double lo = ev.first.$1, hi = ev.first.$1;
    for (var i = 0; i < ev.length; i++) {
      cur += ev[i].$2;
      if (ev[i].$2 > 0 && cur > best) {
        best = cur;
        lo = ev[i].$1;
        hi = i + 1 < ev.length ? ev[i + 1].$1 : ev[i].$1;
      }
    }
    final v = (lo + hi) / 2;
    _offset[disc] = v;
    return v;
  }

  // ── Horloge : position d'ExoPlayer ────────────────────────────────────────
  /// Premier rang de la fenêtre d'ExoPlayer : dernier segment publié − (taille − 1).
  int _alignedFirst() {
    var n = _windowCount;
    if (_durMs > 0 && _avgDur > 0) {
      final byDur = (_durMs / 1000 / _avgDur).round();
      if (byDur >= 1 && byDur <= 200) n = byDur;
    }
    return _lastSeq - (n > 0 ? n - 1 : 0);
  }

  /// À chaque tic du lecteur (~4 Hz) : [controllerId] change quand le flux est recréé,
  /// [positionMs] = position d'ExoPlayer, [durationMs] = durée de sa fenêtre, [playing] =
  /// l'image avance (lecture et pas de mise en mémoire tampon).
  void onPlayerTick({required int controllerId, required int positionMs, required int durationMs, required bool playing}) {
    final now = DateTime.now();
    if (controllerId != _ctrl) {
      _ctrl = controllerId;
      _posMs = -1;
      _exoFirst = _firstSeq; // nouveau flux : il démarre sur la fenêtre du moment
    }
    if (_posMs >= 0 && positionMs < _posMs - 1000) {
      // La fenêtre d'ExoPlayer vient de glisser : elle finit sur le dernier segment publié.
      _dropAt = now;
      if (_lastSeq >= 0) _exoFirst = _alignedFirst();
    }
    if (positionMs != _posMs) {
      _posMs = positionMs;
      _posAt = now;
    }
    _playing = playing;
    _durMs = durationMs;
  }

  /// Réplique(s) à afficher maintenant ('' = rien).
  String textNow() {
    if (_posMs < 0 || _segs.isEmpty) return '';
    final first = _segs[_exoFirst >= 0 ? _exoFirst : _firstSeq];
    if (first == null) return '';
    final now = DateTime.now();
    var p = _posMs.toDouble();
    if (_playing) p += now.difference(_posAt).inMilliseconds.clamp(0, 700);
    final t = first.start + p / 1000 - offsetMs / 1000;
    _Seg? seg;
    for (final s in _segs.values) {
      if (s.start <= t && t < s.end) {
        seg = s;
        break;
      }
    }
    if (seg == null) return '';
    // Piste IA : répliques déjà sur la frise (décalage nul) ; sinon recoupement.
    final c = _ai ? 0.0 : _discOffset(seg.disc);
    if (c == null) return '';
    final at = c + t;
    final active = <String>[];
    for (final q in _cues) {
      if (q.disc == seg.disc && q.start <= at && at <= q.end && !active.contains(q.text)) active.add(q.text);
    }
    return active.join('\n');
  }
}
