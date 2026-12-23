// Logos officiels partagés : un lot pour les cartes construites, jamais une fiche par affiche.
import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../api.dart';
import '../theme.dart' show decodeCap;
import 'cv_tokens.dart';

class CvTitleLogoStore {
  CvTitleLogoStore(this.api);
  final Api api;
  static final _stores = Expando<CvTitleLogoStore>();
  static CvTitleLogoStore of(Api api) => _stores[api] ??= CvTitleLogoStore(api);
  final _cache = <String, ({String path, DateTime until})>{};
  final _pending = <String, Completer<String>>{};
  final _inflight = <String, Completer<String>>{};
  Timer? _timer;
  bool _busy = false;

  Future<String> resolve(String key) {
    if (!RegExp(r'^(movie|tv):[1-9]\d*$').hasMatch(key)) return Future.value('');
    final cached = _cache[key];
    if (cached != null && DateTime.now().isBefore(cached.until)) return Future.value(cached.path);
    final waiting = _pending[key] ?? _inflight[key];
    if (waiting != null) return waiting.future;
    final c = Completer<String>();
    _pending[key] = c;
    if (!_busy) _timer ??= Timer(CvCinema.logoBatchDelay, _flush);
    return c.future;
  }

  Future<void> _flush() async {
    _timer = null;
    if (_busy || _pending.isEmpty) return;
    _busy = true;
    final batch = <String, Completer<String>>{};
    for (final kind in ['movie', 'tv']) {
      for (final key in _pending.keys.where((k) => k.startsWith('$kind:')).take(80).toList()) {
        batch[key] = _pending.remove(key)!;
      }
    }
    _inflight.addAll(batch);
    Map<String, String> found = {};
    try { found = await api.titleLogos(batch.keys); } catch (_) { /* Le titre reste lisible sans réseau. */ }
    for (final entry in batch.entries) {
      final path = found[entry.key] ?? '';
      _cache[entry.key] = (path: path, until: DateTime.now().add(path.isEmpty ? CvCinema.logoMissTtl : CvCinema.logoTtl));
      _inflight.remove(entry.key);
      entry.value.complete(path);
    }
    while (_cache.length > 1200) { _cache.remove(_cache.keys.first); }
    _busy = false;
    if (_pending.isNotEmpty) _timer ??= Timer(CvCinema.logoBatchDelay, _flush);
  }
}

/// Le titre texte est immédiatement présent, y compris si le logo échoue.
class CvMediaTitle extends StatefulWidget {
  const CvMediaTitle({super.key, required this.title, required this.maxHeight,
    this.api, this.tmdbId = 0, this.kind = 'movie', this.logoPath = '', this.style, this.maxLines = 2});
  final String title, kind, logoPath;
  final Api? api;
  final int tmdbId, maxLines;
  final double maxHeight;
  final TextStyle? style;
  @override
  State<CvMediaTitle> createState() => _CvMediaTitleState();
}

class _CvMediaTitleState extends State<CvMediaTitle> {
  String _path = '';
  int _epoch = 0, _attempt = 0;
  Timer? _retry;
  @override
  void initState() { super.initState(); _reset(); }
  @override
  void didUpdateWidget(CvMediaTitle old) {
    super.didUpdateWidget(old);
    if (old.api != widget.api || old.tmdbId != widget.tmdbId || old.kind != widget.kind || old.logoPath != widget.logoPath) _reset();
  }
  void _reset() {
    _retry?.cancel(); _epoch++; _attempt = 0; _path = widget.logoPath;
    if (_path.isEmpty && widget.api != null && widget.tmdbId > 0) _load(_epoch);
  }
  Future<void> _load(int epoch) async {
    final path = await CvTitleLogoStore.of(widget.api!).resolve('${widget.kind}:${widget.tmdbId}');
    if (!mounted || epoch != _epoch) return;
    if (path.isNotEmpty) { setState(() => _path = path); return; }
    // Réponses vides provisoires : trois nouvelles tentatives, arrêtées au départ de la carte.
    if (_attempt < CvCinema.logoRetry.length) _retry = Timer(CvCinema.logoRetry[_attempt++], () => _load(epoch));
  }
  @override
  void dispose() { _retry?.cancel(); _epoch++; super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final fallback = Text(widget.title, maxLines: widget.maxLines, overflow: TextOverflow.ellipsis,
        style: widget.style ?? CvType.title(CvTokens.of(context).format));
    return Semantics(label: widget.title, excludeSemantics: true,
      child: ConstrainedBox(constraints: BoxConstraints(maxHeight: widget.maxHeight),
        child: _path.isEmpty || widget.api == null ? fallback : LayoutBuilder(builder: (context, c) => CachedNetworkImage(
          imageUrl: widget.api!.imageUrl(_path, size: 'w500'), fit: BoxFit.contain, alignment: Alignment.centerLeft,
          memCacheWidth: decodeCap(context, c.maxWidth.isFinite ? c.maxWidth : 420, maxCap: 780),
          fadeInDuration: CvMotion.of(context, CvMotion.base), placeholder: (_, __) => fallback,
          errorWidget: (_, __, ___) => fallback,
        ))));
  }
}
