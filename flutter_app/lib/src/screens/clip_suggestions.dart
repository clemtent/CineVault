// CinéVault · clip_suggestions.dart — CLIPS À TÉLÉCHARGER (contrat C-S1,
// design/CONTRATS_V3.md ; serveur : clipsuggest.py + anti-doublon de music.py).
//
// Le serveur repère, dans la bibliothèque MUSIQUE, les titres dont le clip manque — en
// priorité les artistes qui n'ont encore AUCUN clip — et trouve leur clip OFFICIEL sur
// YouTube. Ici :
//  • ClipSuggestController : listes classées pour CE compte (toutes, ou d'un artiste),
//    « Pas intéressé » réversible, téléchargement (le serveur refuse les doublons :
//    « tu l'as déjà »), suivi EN DIRECT des tâches (/api/youtube/jobs toutes les 2,5 s,
//    seulement quand l'onglet Clips est à l'écran) ;
//  • ClipSuggestRail : rangée « À télécharger pour toi » (haut du sous-onglet Clips) ;
//  • ClipSuggestPage : segment « À télécharger » (grille complète en deux sections) ;
//  • showClipSuggestSheet : fiche d'une suggestion (feuille du bas sur téléphone,
//    dialogue centré sur tablette et TV) ;
//  • showClipHaveDialog : « Tu as déjà ce clip » (Demander un clip, Ajouter un clip).
// Serveur pas encore relancé (route absente) → `supported == false` : tout disparaît,
// sans message d'erreur.
// TV : la carte est la SEULE cible (le bouton rond n'est qu'un indicateur d'état) ; OK
// ouvre la fiche, où Télécharger (ou Lire) a le focus.

import 'dart:async' show Timer, unawaited;
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../design/cv_cards.dart' show CvArtFallback, CvSeeAllCard, cvLineHeight;
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../responsive.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable;
import 'player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// OUTILS
// ═══════════════════════════════════════════════════════════════════════════

String _str(Object? v) {
  final s = v == null ? '' : '$v'.trim();
  return s == 'null' ? '' : s;
}

int _int(Object? v) => v is num ? v.toInt() : (int.tryParse(_str(v)) ?? 0);

Map<String, dynamic>? _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : null;

String _ytUrl(String id) => id.isEmpty ? '' : 'https://www.youtube.com/watch?v=$id';

/// « 3:45 » / « 1:02:07 » ('' si inconnue).
String clipDuration(int s) {
  if (s <= 0) return '';
  final h = s ~/ 3600, m = (s % 3600) ~/ 60;
  final ss = (s % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$ss' : '$m:$ss';
}

/// « 1,2 M de vues » / « 345 k vues » / « 980 vues » (virgule française ; '' si inconnu) ;
/// « 1.2M views » en anglais.
String clipViews(int n) {
  if (CvLang.isEn) {
    String decEn(double v) {
      if (v >= 10) return v.toStringAsFixed(0);
      final s = v.toStringAsFixed(1);
      return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
    }

    if (n >= 999500000) return '${decEn(n / 1e9)}B views';
    if (n >= 999500) return '${decEn(n / 1e6)}M views';
    if (n >= 1000) return '${decEn(n / 1e3)}K views';
    if (n > 1) return '$n views';
    return n == 1 ? '1 view' : '';
  }
  String dec(double v) {
    if (v >= 10) return v.toStringAsFixed(0);
    final s = v.toStringAsFixed(1);
    return s.endsWith('.0') ? s.substring(0, s.length - 2) : s.replaceAll('.', CvLang.isEn ? '.' : ',');
  }

  if (n >= 999500000) return '${dec(n / 1e9)} Md de vues';
  if (n >= 999500) return '${dec(n / 1e6)} M de vues';
  if (n >= 1000) return '${dec(n / 1e3)} k vues';
  if (n > 1) return '$n vues';
  return n == 1 ? '1 vue' : '';
}

/// « Artiste — Titre » d'un clip ({id, title, artist}).
String _videoLabel(Map<String, dynamic> v) {
  final a = _str(v['artist']), t = _str(v['title']);
  return a.isEmpty ? t : (t.isEmpty ? a : '$a — $t');
}

/// Lit un clip de la bibliothèque (`video` = {id, title, artist}) dans le lecteur vidéo.
void playClipVideo(BuildContext context, Api api, Map<String, dynamic> video) {
  var id = _str(video['id']);
  if (id.startsWith('clip:')) id = id.substring(5);
  if (id.isEmpty) return;
  Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PlayerScreen(streamUrl: api.mvStreamUrl(id), title: _videoLabel(video))));
}

Future<void> _openExternal(String url) async {
  final u = Uri.tryParse(url);
  if (u == null) return;
  try {
    await launchUrl(u, mode: LaunchMode.externalApplication);
  } catch (_) {}
}

/// Icône de la raison donnée par le serveur (« Tu l'as aimé », « Tu l'écoutes souvent »…,
/// ou sa version anglaise quand le serveur répond en anglais).
IconData _reasonIcon(String reason) {
  final r = reason.toLowerCase();
  if (r.contains('aimé') || r.contains('liked')) return Icons.favorite_rounded;
  if (r.contains('souvent') || r.contains('often')) return Icons.repeat_rounded;
  if (r.contains('aucun clip') || r.contains('no music video') || r.contains('no video')) {
    return Icons.video_library_outlined;
  }
  if (r.contains('tes artistes') || r.contains('your artists')) return Icons.mic_external_on_rounded;
  if (r.contains('phare') || r.contains('hits')) return Icons.trending_up_rounded;
  return Icons.library_music_outlined;
}

// ═══════════════════════════════════════════════════════════════════════════
// DONNÉES
// ═══════════════════════════════════════════════════════════════════════════

/// Une suggestion de `GET /api/music/clip-suggestions`.
class ClipSuggestion {
  ClipSuggestion(Map<String, dynamic> m)
      : key = _str(m['key']),
        artist = _str(m['artist']),
        title = _str(m['title']),
        reason = _str(m['reason']),
        source = _str(m['source']),
        noClipArtist = m['no_clip_artist'] == true,
        yt = _map(m['yt']) ?? const <String, dynamic>{},
        job = _map(m['job']);

  final String key, artist, title, reason, source;
  /// L'artiste n'a encore AUCUN clip dans la bibliothèque.
  final bool noClipArtist;
  final Map<String, dynamic> yt;
  /// Tâche déjà en file / en cours pour ce clip ({id, status, pct, phase, position}).
  final Map<String, dynamic>? job;

  String get ytId => _str(yt['id']);
  String get ytTitle => _str(yt['title']);
  String get channel => _str(yt['channel']);
  int get duration => _int(yt['duration']);
  int get views => _int(yt['views']);
  String get url => _str(yt['url']).isNotEmpty ? _str(yt['url']) : _ytUrl(ytId);
  /// Chemin de la vignette servie par le serveur (sinon l'id YouTube).
  String get thumb => _str(yt['thumb']).isNotEmpty ? _str(yt['thumb']) : ytId;
  String get label => artist.isEmpty ? title : '$artist — $title';
}

enum ClipDlPhase { idle, sending, queued, running, done, error }

/// État du téléchargement d'une suggestion.
@immutable
class ClipDlState {
  const ClipDlState(this.phase, {this.pct = 0, this.position = 0, this.step = '', this.error = '', this.video});

  static const ClipDlState idle = ClipDlState(ClipDlPhase.idle);

  final ClipDlPhase phase;
  final int pct;              // 0..100
  final int position;         // rang dans la file (en file d'attente)
  final String step;          // phase du serveur (« recherche », « téléchargement », « indexation »…)
  final String error;
  /// Le clip dans la bibliothèque ({id, title, artist}) une fois téléchargé (ou déjà là).
  final Map<String, dynamic>? video;

  bool get busy => phase == ClipDlPhase.sending || phase == ClipDlPhase.queued || phase == ClipDlPhase.running;
  bool get done => phase == ClipDlPhase.done;

  /// Ligne d'état courte (carte, fiche).
  String get line {
    switch (phase) {
      case ClipDlPhase.idle:
        return '';
      case ClipDlPhase.sending:
        return tr('Envoi…');
      case ClipDlPhase.queued:
        return position > 1 ? tr("En file d'attente · n° {n}", {'n': position}) : tr("En file d'attente");
      case ClipDlPhase.running:
        final s = (step.isEmpty || step.startsWith('en file'))
            ? tr('Téléchargement')
            : '${step[0].toUpperCase()}${step.substring(1)}';
        return pct > 0 ? tr('{s} · {pct} %', {'s': s, 'pct': pct}) : s;
      case ClipDlPhase.done:
        return tr('Dans tes clips');
      case ClipDlPhase.error:
        return tr('Échec du téléchargement');
    }
  }
}

ClipDlState _stateFromJob(Map<String, dynamic> j) {
  final st = _str(j['status']);
  if (st == 'running') {
    return ClipDlState(ClipDlPhase.running, pct: _int(j['pct']).clamp(0, 100), step: _str(j['phase']));
  }
  if (st == 'error') return ClipDlState(ClipDlPhase.error, error: _str(j['error']));
  return ClipDlState(ClipDlPhase.queued, position: _int(j['position']), step: _str(j['phase']));
}

/// Une liste de suggestions : toutes (artist '') ou celles d'un artiste.
class ClipSuggestList {
  ClipSuggestList(this.artist);

  final String artist;
  List<ClipSuggestion> items = const <ClipSuggestion>[];
  int total = 0;              // suggestions côté serveur
  int served = 0;             // déjà reçues (décalage de la page suivante)
  bool building = false;      // le serveur cherche encore (bandeau + relecture 20 s)
  int pending = 0;            // titres encore à vérifier sur YouTube
  bool loading = false;       // 1re page en cours
  bool loaded = false;        // au moins une réponse
  bool failed = false;        // échec ET rien à montrer
  bool loadingMore = false;
  bool all = false;           // grille complète demandée (pages suivantes chargées d'office)
  int _seq = 0;

  bool get hasMore => served < total;
}

/// Tâche « clip » suivie jusqu'à sa fin.
class _Tracked {
  _Tracked(this.id, {this.key = '', this.artist = '', this.title = '', this.query = '', this.ytId = ''});

  final int id;
  final String key;           // clé de suggestion ('' = demande de clip libre)
  final String artist, title, query, ytId;
  String url = '';
  int misses = 0;             // relectures sans la tâche (tâche d'un autre compte…)

  String get label => artist.isNotEmpty && title.isNotEmpty ? '$artist — $title' : (title.isNotEmpty ? title : query);
  String get bestUrl => url.isNotEmpty ? url : _ytUrl(ytId);
}

// ═══════════════════════════════════════════════════════════════════════════
// CONTRÔLEUR
// ═══════════════════════════════════════════════════════════════════════════

/// Suggestions de clips + téléchargements en cours. UN par écran Musique ; l'écran dit
/// quand l'onglet Clips est visible ([setVisible]) : sondage et relectures n'ont lieu
/// qu'à ce moment-là.
class ClipSuggestController extends ChangeNotifier {
  ClipSuggestController(this.api);

  final Api api;

  static const int pageSize = 100;                               // plafond du serveur
  static const int autoMax = 600;                                // grille complète : pages chargées d'office
  static const Duration pollEvery = Duration(milliseconds: 2500);
  static const Duration refreshEvery = Duration(seconds: 20);    // tant que le serveur cherche

  /// null = pas encore su ; false = route absente (serveur pas relancé) ou refusée.
  bool? supported;

  /// Annonces (toasts), branchées par l'écran.
  void Function(String message, CvToastKind kind, {String? action, VoidCallback? onAction})? onMessage;
  /// Un clip vient d'arriver dans les clips (null : arrivé mais pas retrouvé) → l'écran
  /// relit la liste des clips.
  void Function(Map<String, dynamic>? video)? onClipAdded;
  /// « Lire » depuis un toast.
  void Function(Map<String, dynamic> video)? onPlay;

  final Map<String, ClipSuggestList> _lists = <String, ClipSuggestList>{};
  final Map<String, ClipDlState> _dl = <String, ClipDlState>{};
  final Map<int, _Tracked> _jobs = <int, _Tracked>{};
  Timer? _pollTimer, _refreshTimer;
  bool _visible = false, _polling = false, _disposed = false;

  ClipSuggestList list([String artist = '']) =>
      _lists.putIfAbsent(artist.trim().toLowerCase(), () => ClipSuggestList(artist.trim()));

  /// Oublie les listes d'artistes (page quittée) : plus de relecture pour elles. Les
  /// téléchargements en cours restent suivis.
  void forgetArtists() => _lists.removeWhere((k, _) => k.isNotEmpty);

  ClipDlState stateOf(String key) => _dl[key] ?? ClipDlState.idle;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _say(String m, CvToastKind kind, {String? action, VoidCallback? onAction}) =>
      onMessage?.call(m, kind, action: action, onAction: onAction);

  /// L'onglet Clips est à l'écran (section de la coque visible, pas de route par-dessus,
  /// appli au premier plan).
  void setVisible(bool v) {
    if (v == _visible) return;
    _visible = v;
    if (!v) {
      _pollTimer?.cancel();
      _pollTimer = null;
      _refreshTimer?.cancel();
      _refreshTimer = null;
      return;
    }
    if (_jobs.isNotEmpty) unawaited(_poll());
    _scheduleRefresh();
  }

  @override
  void dispose() {
    _disposed = true;
    _pollTimer?.cancel();
    _refreshTimer?.cancel();
    super.dispose();
  }

  // ── Listes ─────────────────────────────────────────────────────────────────

  static List<ClipSuggestion> _parse(Map<String, dynamic> d) => <ClipSuggestion>[
        for (final m in (d['items'] is List ? d['items'] as List : const <dynamic>[]).whereType<Map>())
          ClipSuggestion(Map<String, dynamic>.from(m)),
      ].where((s) => s.key.isNotEmpty).toList();

  static List<ClipSuggestion> _dedupe(List<ClipSuggestion> l) {
    final seen = <String>{};
    return <ClipSuggestion>[for (final s in l) if (seen.add(s.key)) s];
  }

  /// Rafraîchissement sans squelette : une carte en cours de téléchargement, ou déjà
  /// téléchargée, reste à sa place même si le serveur ne la propose plus.
  List<ClipSuggestion> _keepLocal(List<ClipSuggestion> old, List<ClipSuggestion> fresh) {
    final keys = <String>{for (final s in fresh) s.key};
    final out = List<ClipSuggestion>.of(fresh);
    for (var i = 0; i < old.length; i++) {
      final s = old[i];
      final st = _dl[s.key];
      if (keys.contains(s.key) || st == null || !(st.busy || st.done)) continue;
      out.insert(math.min(i, out.length), s);
    }
    return out;
  }

  /// Charge (ou recharge) une liste. [all] : grille complète → pages suivantes chargées
  /// d'office (jusqu'à [autoMax]). [quiet] : sans squelette, cartes en cours gardées.
  Future<void> load({String artist = '', bool all = false, bool quiet = false}) async {
    final l = list(artist);
    final seq = ++l._seq;
    if (!quiet) l.all = all;   // une relecture garde l'étendue en cours
    l.loadingMore = false;
    if (!quiet) {
      l.loading = true;
      _notify();
    }
    final first = await api.clipSuggestions(limit: pageSize, artist: l.artist);
    if (_disposed || seq != l._seq) return;
    if (!first.ok) {
      // Route absente (serveur pas relancé) ou compte refusé : la fonction disparaît.
      final off = first.unsupported || first.status == 401 || first.status == 403;
      if (off) {
        supported = false;
        l.items = const <ClipSuggestion>[];
        l.total = 0;
        l.served = 0;
        l.building = false;
      }
      l.failed = !off && l.items.isEmpty;
      l.loading = false;
      l.loaded = true;
      _notify();
      return;
    }
    supported = true;
    var got = _parse(first.data);
    var served = got.length;
    var total = _int(first.data['total']);
    final upto = l.all ? math.max(autoMax, quiet ? l.served : 0) : pageSize;
    while (served < total && served < upto) {
      final r = await api.clipSuggestions(limit: pageSize, offset: served, artist: l.artist);
      if (_disposed || seq != l._seq) return;
      if (!r.ok) break;
      final more = _parse(r.data);
      if (more.isEmpty) break;
      served += more.length;
      got = _dedupe(<ClipSuggestion>[...got, ...more]);
      total = _int(r.data['total']);
    }
    l.items = quiet ? _keepLocal(l.items, got) : got;
    l.served = served;
    l.total = total;
    l.building = first.data['building'] == true;
    l.pending = _int(first.data['pending']);
    l.loading = false;
    l.loaded = true;
    l.failed = false;
    for (final s in got) {
      final j = s.job;
      if (j != null) _adopt(s, j);
    }
    _notify();
    _schedulePoll();
    _scheduleRefresh();
  }

  /// Page suivante (au-delà de ce qui est chargé d'office).
  Future<void> loadMore({String artist = ''}) async {
    final l = list(artist);
    if (l.loadingMore || !l.hasMore) return;
    final seq = l._seq;
    l.loadingMore = true;
    _notify();
    final r = await api.clipSuggestions(limit: pageSize, offset: l.served, artist: l.artist);
    if (_disposed || seq != l._seq) return;
    l.loadingMore = false;
    if (r.ok) {
      final more = _parse(r.data);
      l.served += more.length;
      l.total = more.isEmpty ? l.served : _int(r.data['total']);
      l.items = _dedupe(<ClipSuggestion>[...l.items, ...more]);
      for (final s in more) {
        final j = s.job;
        if (j != null) _adopt(s, j);
      }
      _schedulePoll();
    } else {
      _say(tr("Impossible de charger d'autres clips"), CvToastKind.error);
    }
    _notify();
  }

  void _scheduleRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (!_visible || _disposed) return;
    if (!_lists.values.any((l) => l.loaded && l.building)) return;
    _refreshTimer = Timer(refreshEvery, () {
      _refreshTimer = null;
      for (final l in _lists.values.toList()) {
        if (l.loaded && l.building) unawaited(load(artist: l.artist, quiet: true));
      }
    });
  }

  // ── Téléchargement ─────────────────────────────────────────────────────────

  /// Tâche déjà en file / en cours pour cette suggestion (lancée ici, sur le web…) :
  /// suivie comme les autres.
  void _adopt(ClipSuggestion s, Map<String, dynamic> j) {
    final id = _int(j['id']);
    final st = _str(j['status']);
    if (id <= 0 || (st != 'queued' && st != 'running') || stateOf(s.key).done) return;
    _jobs.putIfAbsent(id, () => _Tracked(id, key: s.key, artist: s.artist, title: s.title, ytId: s.ytId));
    _dl[s.key] = _stateFromJob(j);
  }

  /// Télécharge le clip d'une suggestion. Le serveur vérifie d'abord qu'il n'est pas DÉJÀ
  /// dans les clips (même vidéo, ou même artiste + titre) : dans ce cas rien ne part.
  Future<void> download(ClipSuggestion s) async {
    final cur = stateOf(s.key);
    if (cur.busy || cur.done) return;
    _dl[s.key] = const ClipDlState(ClipDlPhase.sending);
    _notify();
    final r = await api.clipSuggestDownload(s.key);
    if (_disposed) return;
    final d = r.data;
    if (r.ok && d['exists'] == true) {
      final v = _map(d['video']);
      _dl[s.key] = ClipDlState(ClipDlPhase.done, video: v);
      _notify();
      onClipAdded?.call(v);
      _say(tr('Tu as déjà ce clip : {label}', {'label': v == null ? s.label : _videoLabel(v)}), CvToastKind.info,
          action: v == null ? null : tr('Lire'), onAction: v == null ? null : () => onPlay?.call(v));
      return;
    }
    final j = _map(d['job']);
    final id = _int(j?['id']);
    if (r.ok && j != null && id > 0) {
      _jobs[id] = _Tracked(id, key: s.key, artist: s.artist, title: s.title, ytId: s.ytId)..url = s.url;
      _dl[s.key] = _stateFromJob(j);
      _notify();
      final pos = _int(j['position']);
      if (d['already_queued'] == true) {
        _say(tr('Déjà en cours de téléchargement : {title}', {'title': s.title}), CvToastKind.info);
      } else if (_str(j['status']) == 'queued' && pos > 1) {
        _say(tr("En file d'attente (n° {n}) : {title}", {'n': pos, 'title': s.title}), CvToastKind.info);
      } else {
        _say(tr('Téléchargement lancé : {title}', {'title': s.title}), CvToastKind.success);
      }
      _schedulePoll();
      return;
    }
    _dl.remove(s.key);
    if (r.unsupported) {
      supported = false;
      _notify();
      return;
    }
    _notify();
    final msg = r.error.isNotEmpty
        ? r.error
        : (r.status == 0 ? tr('Serveur injoignable') : tr("Le téléchargement n'a pas pu démarrer"));
    _say(msg, r.status == 429 ? CvToastKind.warning : CvToastKind.error);
    if (r.status == 404 && r.json) {
      // Suggestion disparue côté serveur (vivier recalculé) : la liste est relue.
      for (final l in _lists.values.toList()) {
        if (l.loaded) unawaited(load(artist: l.artist, quiet: true));
      }
    }
  }

  /// Suit une tâche « clip » lancée ailleurs (Demander un clip) : sa fin est annoncée et
  /// la liste des clips relue.
  void trackJob(Map<String, dynamic>? job, {String query = '', String artist = '', String title = ''}) {
    final id = _int(job?['id']);
    final st = _str(job?['status']);
    if (id <= 0 || (st != 'queued' && st != 'running')) return;
    _jobs.putIfAbsent(id, () => _Tracked(id, query: query, artist: artist, title: title,
        ytId: _str(job?['yt_id'])));
    _schedulePoll();
  }

  void _schedulePoll() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!_visible || _jobs.isEmpty || _disposed) return;
    _pollTimer = Timer(pollEvery, () {
      _pollTimer = null;
      unawaited(_poll());
    });
  }

  /// Relit la file (/api/youtube/jobs) : progression des tâches suivies ; fin → le clip
  /// est retrouvé dans les clips (clip-exists) pour pouvoir le lire.
  Future<void> _poll() async {
    if (_polling || _disposed || _jobs.isEmpty) return;
    _polling = true;
    try {
      final r = await api.youtubeJobs();
      if (_disposed) return;
      if (r.ok) {
        final byId = <int, Map<String, dynamic>>{
          for (final m in (r.data['jobs'] is List ? r.data['jobs'] as List : const <dynamic>[]).whereType<Map>())
            _int(m['id']): Map<String, dynamic>.from(m),
        };
        for (final t in _jobs.values.toList()) {
          final j = byId[t.id];
          if (j == null) {
            await _missing(t);
            if (_disposed) return;
            continue;
          }
          t.misses = 0;
          final url = _str(j['url']);
          if (url.startsWith('http')) t.url = url;
          switch (_str(j['status'])) {
            case 'queued':
            case 'running':
              if (t.key.isNotEmpty) _dl[t.key] = _stateFromJob(j);
            case 'done':
              _jobs.remove(t.id);
              await _finish(t, already: j['exists'] == true, result: _str(j['result']));
              if (_disposed) return;
            case 'error':
              _jobs.remove(t.id);
              if (t.key.isNotEmpty) _dl[t.key] = ClipDlState(ClipDlPhase.error, error: _str(j['error']));
              _say(tr('Échec du téléchargement : {title}', {'title': t.label}), CvToastKind.error);
            case 'cancelled':
              _jobs.remove(t.id);
              if (t.key.isNotEmpty) _dl.remove(t.key);
          }
        }
        _notify();
      } else if (r.unsupported) {
        _jobs.clear();   // serveur sans file v2 : plus rien à suivre
      }
    } finally {
      _polling = false;
    }
    _schedulePoll();
  }

  /// Tâche absente de la file (celle d'un autre compte, ou sortie de la fenêtre des 30
  /// dernières) : le clip est cherché dans les clips toutes les ~10 s, abandon après ~10 min.
  Future<void> _missing(_Tracked t) async {
    t.misses++;
    if (t.misses > 240) {
      _jobs.remove(t.id);
      if (t.key.isNotEmpty && stateOf(t.key).busy) _dl.remove(t.key);
      return;
    }
    if (t.misses % 4 != 1) return;
    final r = await api.clipExists(url: t.bestUrl, artist: t.artist, title: t.title, q: t.query);
    if (_disposed || !r.ok || r.data['exists'] != true) return;
    _jobs.remove(t.id);
    await _finish(t, video: _map(r.data['video']));
  }

  /// Téléchargement terminé : le clip est retrouvé dans les clips (pour « Lire »), la
  /// carte passe à « Dans tes clips », l'écran relit la liste des clips.
  Future<void> _finish(_Tracked t, {bool already = false, String result = '', Map<String, dynamic>? video}) async {
    var v = video;
    if (v == null) {
      final r = await api.clipExists(url: t.bestUrl, artist: t.artist, title: t.title, q: t.query);
      if (_disposed) return;
      if (r.ok && r.data['exists'] == true) v = _map(r.data['video']);
    }
    // Clip DÉJÀ là (constaté par la tâche) : `result` = son identifiant.
    if (v == null && already && result.isNotEmpty && !result.contains('/') && !result.contains(r'\')) {
      v = <String, dynamic>{'id': result, 'title': t.title, 'artist': t.artist};
    }
    if (t.key.isNotEmpty) _dl[t.key] = ClipDlState(ClipDlPhase.done, video: v);
    _notify();
    onClipAdded?.call(v);
    final vv = v;
    final label = vv == null ? t.label : _videoLabel(vv);
    _say(already ? tr('Tu avais déjà ce clip : {label}', {'label': label}) : tr('Dans tes clips : {label}', {'label': label}),
        CvToastKind.success,
        action: vv == null ? null : tr('Lire'), onAction: vv == null ? null : () => onPlay?.call(vv));
  }

  // ── « Pas intéressé » ────────────────────────────────────────────────────────

  /// Masque une suggestion pour ce compte (toast « Annuler »).
  Future<void> hide(ClipSuggestion s) async {
    final where = <String, int>{
      for (final e in _lists.entries) e.key: e.value.items.indexWhere((x) => x.key == s.key),
    };
    _remove(s.key);
    _notify();
    final r = await api.clipSuggestHide(s.key);
    if (_disposed) return;
    if (!r.ok) {
      _restore(s, where);
      _notify();
      _say(r.error.isNotEmpty ? r.error : tr('Impossible de masquer cette suggestion'), CvToastKind.error);
      return;
    }
    // (« Annuler » = défaire : « Undo » en anglais.)
    _say(tr('Suggestion masquée : {title}', {'title': s.title}), CvToastKind.info,
        action: CvLang.isEn ? 'Undo' : 'Annuler', onAction: () => unawaited(_unhide(s, where)));
  }

  Future<void> _unhide(ClipSuggestion s, Map<String, int> where) async {
    _restore(s, where);
    _notify();
    final r = await api.clipSuggestHide(s.key, undo: true);
    if (_disposed || r.ok) return;
    _remove(s.key);
    _notify();
    _say(tr("Impossible d'annuler"), CvToastKind.error);
  }

  void _remove(String key) {
    for (final l in _lists.values) {
      final n = l.items.length;
      l.items = l.items.where((x) => x.key != key).toList();
      if (l.items.length != n) {
        l.total = math.max(0, l.total - 1);
        l.served = math.max(0, l.served - 1);
      }
    }
  }

  void _restore(ClipSuggestion s, Map<String, int> where) {
    where.forEach((k, i) {
      final l = _lists[k];
      if (l == null || i < 0 || l.items.any((x) => x.key == s.key)) return;
      l.items = List<ClipSuggestion>.of(l.items)..insert(math.min(i, l.items.length), s);
      l.total++;
      l.served++;
    });
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// CARTE
// ═══════════════════════════════════════════════════════════════════════════

/// Hauteur de la légende d'une carte (titre `label` + 2 lignes `caption`), police
/// système agrandie comprise.
double _captionH(BuildContext context, CvFormat f) =>
    CvSpace.s2 + cvLineHeight(context, CvType.label(f)) + 2 * cvLineHeight(context, CvType.caption(f)) + 4;

/// Vignette YouTube (servie et mise en cache par le serveur) ; absente → dégradé tiré du
/// titre + icône de clip (jamais un rectangle vide).
class _Thumb extends StatelessWidget {
  const _Thumb({required this.url, required this.seed});

  final String url;
  final String seed;

  @override
  Widget build(BuildContext context) {
    final fallback = CvArtFallback(title: seed, icon: Icons.music_video_outlined);
    if (url.isEmpty) return fallback;
    return LayoutBuilder(
      builder: (ctx, c) => CachedNetworkImage(
        imageUrl: url,
        fit: BoxFit.cover,
        memCacheWidth: decodeCap(ctx, c.hasBoundedWidth ? c.maxWidth : 320),
        placeholder: (_, __) => const ColoredBox(color: CvColors.surface2),
        errorWidget: (_, __, ___) => fallback,
      ),
    );
  }
}

/// Indicateur rond (TV) : même dessin que le bouton rond, sans être une cible.
class _RoundIndicator extends StatelessWidget {
  const _RoundIndicator({required this.icon, this.progress});

  final IconData icon;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final p = progress;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: CvColors.surface1,
        shape: BoxShape.circle,
        border: Border.all(color: CvColors.stroke2),
      ),
      child: Stack(alignment: Alignment.center, children: [
        if (p != null)
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: CircularProgressIndicator(
                  value: p.clamp(0.0, 1.0), strokeWidth: 2, color: CvColors.accent, backgroundColor: Colors.transparent),
            ),
          ),
        Icon(icon, size: CvSizes.iconMd, color: CvColors.text1),
      ]),
    );
  }
}

/// Carte « clip à télécharger » : vignette YouTube 16:9 (durée, état), titre, artiste,
/// raison ou état. Au doigt : la carte ouvre la fiche, le bouton rond télécharge (puis
/// lit). TV : la carte est la seule cible, OK = fiche. Téléchargé : la carte lit le clip.
class ClipSuggestCard extends StatelessWidget {
  const ClipSuggestCard({super.key, required this.ctl, required this.item, required this.onPlay});

  final ClipSuggestController ctl;
  final ClipSuggestion item;
  final void Function(Map<String, dynamic> video) onPlay;

  void _open(BuildContext context) => showClipSuggestSheet(context, ctl: ctl, item: item, onPlay: onPlay);

  Widget _round(BuildContext context, CvFormat f, ClipDlState st) {
    final video = st.video;
    late final IconData icon;
    late final String tip;
    late final VoidCallback act;
    switch (st.phase) {
      case ClipDlPhase.idle:
        icon = Icons.download_rounded;
        tip = tr('Télécharger le clip');
        act = () => unawaited(ctl.download(item));
      case ClipDlPhase.sending:
      case ClipDlPhase.queued:
        icon = Icons.schedule_rounded;
        tip = st.line;
        act = () => _open(context);
      case ClipDlPhase.running:
        icon = Icons.downloading_rounded;
        tip = st.line;
        act = () => _open(context);
      case ClipDlPhase.done:
        icon = Icons.play_arrow_rounded;
        tip = tr('Lire le clip');
        act = video == null ? () => _open(context) : () => onPlay(video);
      case ClipDlPhase.error:
        icon = Icons.refresh_rounded;
        tip = tr('Réessayer');
        act = () => unawaited(ctl.download(item));
    }
    final progress = st.phase == ClipDlPhase.running ? st.pct / 100 : null;
    if (f.isTv) {
      // TV : pas une cible à part (OK sur la carte = fiche) — simple indicateur d'état.
      return ExcludeFocus(child: ExcludeSemantics(child: _RoundIndicator(icon: icon, progress: progress)));
    }
    return CvIconButton(icon: icon, tooltip: tip, size: CvButtonSize.sm, progress: progress, onPressed: act);
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final st = ctl.stateOf(item.key);
    final video = st.video;
    final radius = CvRadius.card(f);
    final dur = clipDuration(item.duration);
    final (String third, Color thirdColor) = switch (st.phase) {
      ClipDlPhase.idle => (item.reason, CvColors.text3),
      ClipDlPhase.done => (st.line, CvColors.watched),
      ClipDlPhase.error => ('${st.line} · ${tr('réessaie')}', CvColors.danger),
      _ => (st.line, CvColors.accent),
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      AspectRatio(
        aspectRatio: 16 / 9,
        child: CvFocusable(
          onTap: (st.done && video != null) ? () => onPlay(video) : () => _open(context),
          onLongPress: () => _open(context),
          radius: radius,
          semanticLabel: '${item.label}. ${st.phase == ClipDlPhase.idle ? tr('Clip à télécharger') : st.line}',
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: Stack(fit: StackFit.expand, children: [
              _Thumb(url: ctl.api.clipSuggestThumbUrl(item.thumb), seed: item.label),
              if (st.busy) const ColoredBox(color: Color(0x59090B10)),
              if (dur.isNotEmpty)
                Positioned(
                  right: CvSpace.s1 + 2,
                  bottom: CvSpace.s1 + 2,
                  child: ExcludeSemantics(child: CvBadge(kind: CvBadgeKind.tech, label: dur, onImage: true)),
                ),
              if (st.done)
                const Positioned(left: CvSpace.s1 + 2, bottom: CvSpace.s1 + 2, child: ExcludeSemantics(child: CvWatchedDisc())),
              if (st.phase == ClipDlPhase.running)
                Positioned(left: 0, right: 0, bottom: 0, child: CvProgressBar(value: st.pct / 100, onImage: true)),
              Positioned(top: CvSpace.s1, right: CvSpace.s1, child: _round(context, f, st)),
            ]),
          ),
        ),
      ),
      const SizedBox(height: CvSpace.s2),
      Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.label(f)),
      Text(item.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: CvType.caption(f).copyWith(color: CvColors.text2)),
      Text(third, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: CvType.caption(f).copyWith(color: thirdColor, fontFeatures: CvType.tabular)),
    ]);
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// RANGÉE « À TÉLÉCHARGER POUR TOI »
// ═══════════════════════════════════════════════════════════════════════════

/// « encore 37 titres à vérifier » / « encore 1 titre à vérifier ».
String _pendingLine(int n) => n > 0
    ? trn(n, 'Recherche en cours : encore {n} titre à vérifier', 'Recherche en cours : encore {n} titres à vérifier')
    : tr('Recherche en cours…');

/// Rangée horizontale de suggestions (haut du sous-onglet Clips, ou d'un artiste).
/// Rien du tout quand la fonction est absente ou qu'il n'y a rien à proposer. TV :
/// dernière carte « Voir les N clips » (au doigt : « Tout voir » dans le titre).
class ClipSuggestRail extends StatelessWidget {
  const ClipSuggestRail({
    super.key,
    required this.ctl,
    required this.gutter,
    required this.onPlay,
    this.onSeeAll,
    this.artist = '',
    this.title = 'À télécharger pour toi',
    this.footer,
    this.max = 20,
  });

  final ClipSuggestController ctl;
  final double gutter;
  final void Function(Map<String, dynamic> video) onPlay;
  final VoidCallback? onSeeAll;
  final String artist;
  final String title;
  /// Posé sous la rangée seulement quand elle s'affiche (titre de la grille suivante…).
  final Widget? footer;
  final int max;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) {
        if (ctl.supported != true) return const SizedBox.shrink();
        final l = ctl.list(artist);
        final items = l.items.take(max).toList();
        if (items.isEmpty && !(l.loaded && l.building)) return const SizedBox.shrink();
        final f = CvTokens.of(context).format;
        final n = l.total;
        final sub = l.building
            ? _pendingLine(l.pending)
            : trn(n, "D'après ta musique · {n} clip trouvé", "D'après ta musique · {n} clips trouvés");
        final more = onSeeAll != null && n > 0;
        final head = Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: CvSectionTitle(
            tr(title),
            subtitle: sub,
            actionLabel: more && !f.isTv ? tr('Tout voir') : null,
            onAction: more && !f.isTv ? onSeeAll : null,
            padding: const EdgeInsets.only(top: CvSpace.s2, bottom: 0),
          ),
        );
        if (items.isEmpty) {
          // Le serveur cherche encore : la place est annoncée, sans cartes vides.
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            head,
            const SizedBox(height: CvSpace.s4),
            if (footer != null) footer!,
          ]);
        }
        return LayoutBuilder(builder: (context, c) {
          final gap = CvSpace.cardGap(f);
          final visible = f.isPhone ? 1.6 : 3.3;
          final cardW = ((c.maxWidth - gutter - gap * visible.floor()) / visible).clamp(180.0, 360.0).toDouble();
          final thumbH = cardW * 9 / 16;
          final pad = CvSpace.trackPadY(f);
          // TV : « Tout voir » = dernière carte de la rangée (grille complète, en sections).
          final tvMore = f.isTv && more;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            head,
            SizedBox(
              height: thumbH + _captionH(context, f) + pad * 2,
              child: FocusTraversalGroup(
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  padding: EdgeInsets.symmetric(horizontal: gutter, vertical: pad),
                  itemCount: items.length + (tvMore ? 1 : 0),
                  separatorBuilder: (_, __) => SizedBox(width: gap),
                  itemBuilder: (ctx, i) {
                    if (i >= items.length) {
                      return Align(
                        alignment: Alignment.topLeft,
                        child: CvSeeAllCard(
                            width: cardW, height: thumbH, label: tr('Voir les {n} clips', {'n': n}), onTap: onSeeAll!),
                      );
                    }
                    return SizedBox(width: cardW, child: ClipSuggestCard(ctl: ctl, item: items[i], onPlay: onPlay));
                  },
                ),
              ),
            ),
            if (footer != null) footer!,
          ]);
        });
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SEGMENT « À TÉLÉCHARGER » (grille complète)
// ═══════════════════════════════════════════════════════════════════════════

/// Toutes les suggestions, en deux sections : « Tes artistes sans aucun clip » puis
/// « Il te manque ces clips ». Bandeau « Recherche en cours » (relu toutes les 20 s)
/// tant que le serveur cherche.
class ClipSuggestPage extends StatelessWidget {
  const ClipSuggestPage({super.key, required this.ctl, required this.gutter, required this.bottom, required this.onPlay});

  final ClipSuggestController ctl;
  final double gutter;
  /// Dégagement bas (barre d'onglets + mini-lecteur de la coque).
  final double bottom;
  final void Function(Map<String, dynamic> video) onPlay;

  static int _cols(double w, CvFormat f, double scale) {
    final gap = CvSpace.cardGap(f);
    return math.max(1, ((w + gap) / (230.0 * scale + gap)).ceil());
  }

  Widget _grid(BuildContext context, CvFormat f, List<ClipSuggestion> items) => SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: gutter),
        sliver: SliverLayoutBuilder(builder: (context, c) {
          final gap = CvSpace.cardGap(f);
          final w = c.crossAxisExtent;
          final cols = _cols(w, f, Responsive.of(context).tileScale);
          final cellW = (w - gap * (cols - 1)) / cols;
          return SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              crossAxisSpacing: gap,
              mainAxisSpacing: CvSpace.s5,
              mainAxisExtent: cellW * 9 / 16 + _captionH(context, f),
            ),
            delegate: SliverChildBuilderDelegate(
              (ctx, i) => ClipSuggestCard(ctl: ctl, item: items[i], onPlay: onPlay),
              childCount: items.length,
            ),
          );
        }),
      );

  Widget _title(String t, String sub) => SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: CvSectionTitle(t, subtitle: sub, padding: const EdgeInsets.only(top: CvSpace.s5, bottom: CvSpace.s3)),
        ),
      );

  Widget _skeleton(CvFormat f) => LayoutBuilder(builder: (context, c) {
        final cols = _cols(c.maxWidth - 2 * gutter, f, Responsive.of(context).tileScale);
        final gap = CvSpace.cardGap(f);
        return ListView(
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(gutter, CvSpace.s4, gutter, 0),
          children: [
            const CvSkeleton.line(width: 220, height: 18),
            const SizedBox(height: CvSpace.s4),
            for (var r = 0; r < 2; r++)
              Padding(
                padding: const EdgeInsets.only(bottom: CvSpace.s8),
                child: Row(children: [
                  for (var i = 0; i < cols; i++) ...[
                    if (i > 0) SizedBox(width: gap),
                    const Expanded(child: CvSkeleton.landscape()),
                  ],
                ]),
              ),
          ],
        );
      });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) {
        final f = CvTokens.of(context).format;
        if (ctl.supported == false) return const SizedBox.shrink();
        final l = ctl.list();
        if (!l.loaded) return _skeleton(f);
        if (l.failed) {
          return CvError(
            title: tr('Suggestions indisponibles'),
            message: tr("Les clips à télécharger n'ont pas pu être chargés."),
            onRetry: () => unawaited(ctl.load(all: true)),
          );
        }
        final noClip = l.items.where((s) => s.noClipArtist).toList();
        final others = l.items.where((s) => !s.noClipArtist).toList();
        final nArtists = <String>{for (final s in noClip) s.artist.toLowerCase()}.length;
        final searching = l.building || l.pending > 0;
        final intro = Padding(
          padding: EdgeInsets.fromLTRB(gutter, CvSpace.s2, gutter, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Text(
              f.isTv
                  ? tr('Les clips officiels de ta musique que tu n\'as pas encore, trouvés sur YouTube. OK sur une carte pour la fiche.')
                  : tr('Les clips officiels de ta musique que tu n\'as pas encore, trouvés sur YouTube. Déjà dans tes clips ? Ils ne sont jamais proposés.'),
              style: CvType.bodySm(f).copyWith(color: CvColors.text2),
            ),
            if (l.building) ...[
              const SizedBox(height: CvSpace.s3),
              Container(
                padding: const EdgeInsets.all(CvSpace.s3),
                decoration: CvDecorations.solid(color: CvColors.accentSoft, radius: CvRadius.md),
                child: Row(children: [
                  const Icon(Icons.travel_explore_rounded, color: CvColors.accent, size: CvSizes.iconMd),
                  const SizedBox(width: CvSpace.s3),
                  Expanded(
                    child: Text(_pendingLine(l.pending),
                        style: CvType.bodySm(f).copyWith(color: CvColors.text1, fontWeight: FontWeight.w600)),
                  ),
                ]),
              ),
            ],
          ]),
        );
        final slivers = <Widget>[
          SliverToBoxAdapter(child: intro),
          if (l.items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: searching
                  ? CvEmpty(
                      icon: Icons.travel_explore_rounded,
                      title: tr('Recherche en cours'),
                      message: tr(
                          'CinéVault cherche les clips officiels de ta musique sur YouTube. Les premiers arrivent dans quelques minutes.'))
                  : CvEmpty(
                      icon: Icons.check_circle_outline_rounded,
                      title: tr('Rien à télécharger pour le moment'),
                      message: tr('Les clips trouvés pour ta musique sont déjà dans tes clips.')),
            ),
          if (noClip.isNotEmpty) ...[
            _title(tr('Tes artistes sans aucun clip'),
                '${trn(nArtists, '{n} artiste', '{n} artistes')} · ${trn(noClip.length, '{n} clip à découvrir', '{n} clips à découvrir')}'),
            _grid(context, f, noClip),
          ],
          if (others.isNotEmpty) ...[
            _title(tr('Il te manque ces clips'), trn(others.length, '{n} clip de tes artistes', '{n} clips de tes artistes')),
            _grid(context, f, others),
          ],
          if (l.hasMore && l.items.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(gutter, CvSpace.s6, gutter, 0),
                child: Center(
                  child: CvButton.secondary(
                    label: tr('Afficher plus de clips'),
                    icon: Icons.expand_more_rounded,
                    loading: l.loadingMore,
                    onPressed: () => unawaited(ctl.loadMore()),
                  ),
                ),
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(height: bottom)),
        ];
        return RefreshIndicator(
          color: CvColors.accent,
          backgroundColor: CvColors.surface2,
          onRefresh: () => ctl.load(all: true, quiet: true),
          child: CustomScrollView(physics: const AlwaysScrollableScrollPhysics(), slivers: slivers),
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// FICHE ET FENÊTRE « TU AS DÉJÀ CE CLIP »
// ═══════════════════════════════════════════════════════════════════════════

/// Feuille du bas (téléphone) ou dialogue centré (tablette, TV — DESIGN_SYSTEM §6.15,
/// format « Expanded » : surface-1, r-xl, bord stroke-2, voile sans flou). `horizontal`
/// = place pour deux colonnes (TV, grand écran : la fiche tient dans 540 dp de haut).
Future<T?> _showAdaptive<T>(BuildContext context,
    {required String label,
    required double wide,
    required double narrow,
    required Widget Function(BuildContext ctx, bool horizontal) builder}) {
  final f = CvTokens.of(context).format;
  if (f.isPhone) return CvSheet.show<T>(context, builder: (ctx) => builder(ctx, false));
  final size = MediaQuery.sizeOf(context);
  final horizontal = f.isTv || size.width >= 900;
  final reduced = CvMotion.reduced(context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: CvColors.veil,
    transitionDuration: reduced ? Duration.zero : CvMotion.slow,
    pageBuilder: (ctx, _, __) => SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: horizontal ? wide : narrow),
          child: Padding(
            padding: EdgeInsets.all(f.isTv ? CvSpace.s4 : CvSpace.s6),
            child: Semantics(
              scopesRoute: true,
              explicitChildNodes: true,
              namesRoute: true,
              label: label,
              child: Material(
                color: CvColors.surface1,
                shape: const RoundedRectangleBorder(
                  borderRadius: CvRadius.brXl,
                  side: BorderSide(color: CvColors.stroke2),
                ),
                clipBehavior: Clip.antiAlias,
                child: FocusTraversalGroup(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.all(f.isTv ? CvSpace.s5 : CvSpace.s6),
                    child: builder(ctx, horizontal),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
    transitionBuilder: (ctx, anim, _, child) {
      final a = CurvedAnimation(parent: anim, curve: CvMotion.standard, reverseCurve: CvMotion.exit);
      return FadeTransition(
        opacity: a,
        child: ScaleTransition(scale: Tween<double>(begin: 0.98, end: 1).animate(a), child: child),
      );
    },
  );
}

/// Fiche d'une suggestion : grande vignette, titre, artiste, chaîne, vues, durée, raison ;
/// [Télécharger] (focus initial) [Pas intéressé] [Voir sur YouTube] (hors TV). Suit le
/// téléchargement en direct : Télécharger → progression → Lire.
Future<void> showClipSuggestSheet(BuildContext context,
    {required ClipSuggestController ctl,
    required ClipSuggestion item,
    required void Function(Map<String, dynamic> video) onPlay}) {
  return _showAdaptive<void>(
    context,
    label: item.label,
    wide: 880,
    narrow: 560,
    builder: (ctx, horizontal) => _SugDetail(ctl: ctl, item: item, onPlay: onPlay, horizontal: horizontal),
  );
}

class _SugDetail extends StatelessWidget {
  const _SugDetail({required this.ctl, required this.item, required this.onPlay, required this.horizontal});

  final ClipSuggestController ctl;
  final ClipSuggestion item;
  final void Function(Map<String, dynamic> video) onPlay;
  final bool horizontal;

  Widget _primary(BuildContext context, ClipDlState st) {
    // pop SYNCHRONE avant de lire : un maybePop (asynchrone) refermerait le lecteur
    // poussé entre-temps au lieu de la fiche.
    void close() => Navigator.of(context).pop();
    switch (st.phase) {
      case ClipDlPhase.idle:
        return CvButton.accent(
            label: tr('Télécharger'), icon: Icons.download_rounded, autofocus: true,
            onPressed: () => unawaited(ctl.download(item)));
      case ClipDlPhase.sending:
      case ClipDlPhase.queued:
      case ClipDlPhase.running:
        // Garde le focus (TV) pendant le téléchargement : spinner, appui ignoré.
        return CvButton.accent(label: st.line, loading: true, autofocus: true, onPressed: () {});
      case ClipDlPhase.done:
        final v = st.video;
        return CvButton.play(
          label: v == null ? tr('Dans tes clips') : tr('Lire'),
          icon: v == null ? Icons.check_rounded : Icons.play_arrow_rounded,
          autofocus: true,
          onPressed: v == null
              ? close
              : () {
                  close();
                  onPlay(v);
                },
        );
      case ClipDlPhase.error:
        return CvButton.accent(
            label: tr('Réessayer'), icon: Icons.refresh_rounded, autofocus: true,
            onPressed: () => unawaited(ctl.download(item)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) {
        final f = CvTokens.of(context).format;
        final st = ctl.stateOf(item.key);
        final dur = clipDuration(item.duration);
        final meta = <String>[
          if (item.channel.isNotEmpty) item.channel,
          if (item.views > 0) clipViews(item.views),
          if (dur.isNotEmpty) dur,
        ].join(' · ');
        final thumb = ClipRRect(
          borderRadius: CvRadius.brMd,
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(fit: StackFit.expand, children: [
              _Thumb(url: ctl.api.clipSuggestThumbUrl(item.thumb), seed: item.label),
              if (dur.isNotEmpty)
                Positioned(
                  right: CvSpace.s2,
                  bottom: CvSpace.s2,
                  child: ExcludeSemantics(child: CvBadge(kind: CvBadgeKind.tech, label: dur, onImage: true)),
                ),
              if (st.phase == ClipDlPhase.running)
                Positioned(left: 0, right: 0, bottom: 0, child: CvProgressBar(value: st.pct / 100, onImage: true)),
            ]),
          ),
        );
        final Widget? status = switch (st.phase) {
          ClipDlPhase.idle => null,
          ClipDlPhase.done => Row(children: [
              const Icon(Icons.check_circle_rounded, color: CvColors.watched, size: CvSizes.iconMd),
              const SizedBox(width: CvSpace.s2),
              Expanded(
                child: Text(tr('Téléchargé : il est dans tes clips.'),
                    style: CvType.bodySm(f).copyWith(color: CvColors.text1, fontWeight: FontWeight.w600)),
              ),
            ]),
          ClipDlPhase.error => Text(
              st.error.isEmpty
                  ? tr('Le téléchargement a échoué.')
                  : tr('Le téléchargement a échoué : {error}', {'error': st.error}),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: CvType.bodySm(f).copyWith(color: CvColors.danger)),
          _ => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              CvMeter(value: st.phase == ClipDlPhase.running ? st.pct / 100 : 0, height: 4, color: CvColors.accent),
              const SizedBox(height: CvSpace.s2),
              Text(st.line,
                  style: CvType.caption(f).copyWith(color: CvColors.accent, fontFeatures: CvType.tabular)),
            ]),
        };
        final canHide = st.phase == ClipDlPhase.idle || st.phase == ClipDlPhase.error;
        final buttons = Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
          _primary(context, st),
          if (canHide)
            CvButton.ghost(
              label: tr('Pas intéressé'),
              icon: Icons.thumb_down_off_alt_rounded,
              onPressed: () {
                Navigator.of(context).pop();
                unawaited(ctl.hide(item));
              },
            ),
          // Lien externe : téléphone et tablette seulement (pas de navigateur sur TV).
          if (!f.isTv && item.url.isNotEmpty)
            CvButton.ghost(
              label: tr('Voir sur YouTube'),
              icon: Icons.open_in_new_rounded,
              onPressed: () => unawaited(_openExternal(item.url)),
            ),
        ]);
        final info = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(item.noClipArtist ? tr('AUCUN CLIP DE CET ARTISTE') : tr('CLIP À TÉLÉCHARGER'),
              style: CvType.overline(f).copyWith(color: CvColors.gold)),
          const SizedBox(height: CvSpace.s1),
          Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
          if (item.artist.isNotEmpty)
            Text(item.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.body(f).copyWith(color: CvColors.text2)),
          if (meta.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s3),
            Text(meta, style: CvType.caption(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular)),
          ],
          if (item.ytTitle.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s1),
            Text(tr('Sur YouTube : « {title} »', {'title': item.ytTitle}), maxLines: 2, overflow: TextOverflow.ellipsis,
                style: CvType.caption(f).copyWith(color: CvColors.text3)),
          ],
          if (item.reason.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s3),
            Row(children: [
              Icon(_reasonIcon(item.reason), color: CvColors.accent, size: CvSizes.iconMd),
              const SizedBox(width: CvSpace.s2),
              Expanded(child: Text(item.reason, style: CvType.bodySm(f).copyWith(color: CvColors.text1))),
            ]),
          ],
          if (status != null) ...[const SizedBox(height: CvSpace.s4), status],
          const SizedBox(height: CvSpace.s5),
          buttons,
        ]);
        if (horizontal) {
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 5, child: thumb),
            const SizedBox(width: CvSpace.s5),
            Expanded(flex: 6, child: info),
          ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          thumb,
          const SizedBox(height: CvSpace.s4),
          info,
        ]);
      },
    );
  }
}

/// « Tu as déjà ce clip » (anti-doublon C-S1) : vignette du clip, titre, artiste,
/// [Fermer] [Lire] (focus initial sur Lire). [onForce] (admin, ressemblance par le titre
/// seulement : peut-être une autre version) ajoute « Télécharger quand même ».
Future<void> showClipHaveDialog(BuildContext context,
    {required Api api,
    required Map<String, dynamic> video,
    required VoidCallback onPlay,
    String? message,
    VoidCallback? onForce}) {
  final id = _str(video['id']);
  final title = _str(video['title']);
  final artist = _str(video['artist']);
  return _showAdaptive<void>(
    context,
    label: tr('Tu as déjà ce clip'),
    wide: 720,
    narrow: 480,
    builder: (ctx, horizontal) {
      final f = CvTokens.of(ctx).format;
      final thumb = ClipRRect(
        borderRadius: CvRadius.brMd,
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: _Thumb(url: api.mvThumbUrl(id.startsWith('clip:') ? id.substring(5) : id), seed: '$artist$title'),
        ),
      );
      final info = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          const Icon(Icons.check_circle_rounded, color: CvColors.watched, size: CvSizes.iconLg),
          const SizedBox(width: CvSpace.s2),
          Expanded(child: Text(tr('Tu as déjà ce clip'), style: CvType.titleLg(f))),
        ]),
        const SizedBox(height: CvSpace.s2),
        Text(message ?? tr('Il est déjà dans tes clips : pas besoin de le télécharger à nouveau.'),
            style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
        const SizedBox(height: CvSpace.s4),
        if (title.isNotEmpty) Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
        if (artist.isNotEmpty)
          Text(artist, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: CvType.body(f).copyWith(color: CvColors.text2)),
        const SizedBox(height: CvSpace.s5),
        Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
          CvButton.ghost(label: tr('Fermer'), onPressed: () => Navigator.of(ctx).pop()),
          CvButton.play(
            label: tr('Lire'),
            autofocus: true,
            onPressed: () {
              Navigator.of(ctx).pop();
              onPlay();
            },
          ),
          if (onForce != null)
            CvButton.ghost(
              label: tr('Télécharger quand même'),
              icon: Icons.download_rounded,
              onPressed: () {
                Navigator.of(ctx).pop();
                onForce();
              },
            ),
        ]),
      ]);
      if (horizontal) {
        return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          SizedBox(width: 280, child: thumb),
          const SizedBox(width: CvSpace.s5),
          Expanded(child: info),
        ]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        thumb,
        const SizedBox(height: CvSpace.s4),
        info,
      ]);
    },
  );
}
