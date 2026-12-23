import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';
import 'package:palette_generator/palette_generator.dart';
import 'app_state.dart';
import 'i18n.dart';
import 'models.dart';
import 'theme.dart';

/// Met à jour les widgets Android CinéVault. Chaque widget est une **carte
/// Flutter rendue en image** (glass dynamique teinté par la couleur dominante de
/// l'affiche) → look identique à l'app. Le widget natif affiche juste ce PNG.
class HomeWidgetService {
  static const _pkg = 'com.cinevault.cinevault';
  static const _widgets = [
    'ContinueWatchingWidget', 'SuggestionWidget', 'StatsWidget', 'RecentWidget', 'NowWatchingWidget',
  ];
  static bool _busy = false;
  // Une mise à jour demandée PENDANT un rendu n'est plus perdue : rejouée à la fin
  // (sinon, après un retour du lecteur, le widget gardait l'ancienne position).
  static AppState? _pending;
  static final _dio = Dio();

  static Future<void> update(AppState app) async {
    if (app.api == null || !app.loggedIn || !app.serverReachable) return;
    if (_busy) {
      _pending = app;
      return;
    }
    _busy = true;
    try {
      await Future.wait([
        _continue(app),
        _suggestion(app),
        _stats(app),
        _recent(app),
        _nowWatching(app),
      ]);
      for (final w in _widgets) {
        await HomeWidget.updateWidget(qualifiedAndroidName: '$_pkg.$w');
      }
    } catch (_) {}
    _busy = false;
    final next = _pending;
    _pending = null;
    if (next != null) await update(next);
  }

  /// Déconnexion : efface le contenu du compte (titres, affiches, liens de reprise)
  /// de TOUS les widgets. Sans appel réseau (le jeton est en train de disparaître).
  static Future<void> clear() async {
    _pending = null;
    try {
      await HomeWidget.saveWidgetData<int>('cw_count', 0);
      for (var i = 0; i < 8; i++) {
        await HomeWidget.saveWidgetData<String>('cw_uri_$i', '');
      }
      await HomeWidget.saveWidgetData<String>('sg_file', '');
      const accent = CV.accent;
      await _render(_emptyCard('Connecte-toi', accent), 'cw_img_0', const Size(360, 206));
      await _render(_emptyCard('Connecte-toi', accent), 'sg_image', const Size(360, 150));
      await _render(_emptyCard('Connecte-toi', accent), 'st_image', const Size(360, 132));
      await _render(_emptyCard('Connecte-toi', accent), 'rc_image', const Size(360, 178));
      await _render(_emptyCard('Connecte-toi', accent), 'nw_image', const Size(360, 178));
      for (final w in _widgets) {
        await HomeWidget.updateWidget(qualifiedAndroidName: '$_pkg.$w');
      }
    } catch (_) {}
  }

  // ── Helpers image / couleur ───────────────────────────────────────────────
  static Future<Uint8List?> _bytes(AppState app, String posterPath) async {
    if (posterPath.isEmpty) return null;
    try {
      final url = app.api!.imageUrl(posterPath, size: 'w342');
      final r = await _dio.get<List<int>>(url,
          options: Options(responseType: ResponseType.bytes, validateStatus: (s) => true));
      if (r.statusCode == 200 && r.data != null && r.data!.isNotEmpty) {
        return Uint8List.fromList(r.data!);
      }
    } catch (_) {}
    return null;
  }

  static Future<ui.Image?> _decode(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      return frame.image;
    } catch (_) {
      return null;
    }
  }

  static Future<Color> _dominant(Uint8List bytes) async {
    try {
      final p = await PaletteGenerator.fromImageProvider(MemoryImage(bytes),
          size: const Size(120, 180), maximumColorCount: 12);
      return p.vibrantColor?.color ??
          p.dominantColor?.color ??
          p.lightVibrantColor?.color ??
          CV.accent;
    } catch (_) {
      return CV.accent;
    }
  }

  // Rend une carte Flutter en PNG + l'enregistre sous [key].
  static Future<void> _render(Widget card, String key, Size size) async {
    await HomeWidget.renderFlutterWidget(card, key: key, logicalSize: size, pixelRatio: 2.0);
  }

  // ── Continuer à regarder (COLLECTION : tous les titres en cours, swipe) ────
  static Future<void> _continue(AppState app) async {
    // Titres terminés (C4) exclus : « Continuer » ne relance jamais un générique de fin.
    final items = app.inProgress.where((ip) => !ip.finished).take(8).toList();
    await HomeWidget.saveWidgetData<int>('cw_count', items.length);
    if (items.isEmpty) {
      await _render(_emptyCard(tr('Rien en cours'), CV.accent), 'cw_img_0', const Size(360, 206));
      await HomeWidget.saveWidgetData<String>('cw_uri_0', '');
      return;
    }
    for (var i = 0; i < items.length; i++) {
      final ip = items[i];
      await _render(await _continueCardFor(app, ip), 'cw_img_$i', const Size(360, 206));
      // URI de reprise (deep-link traité par main.dart). `p` n'est qu'un REPLI
      // hors-ligne : au tap, main.dart relit la position FRAÎCHE sur le serveur (celle
      // d'ici peut dater d'avant une lecture sur la TV ou le web).
      final uri = 'cinevault://resume?f=${Uri.encodeComponent(ip.filePath)}'
          '&p=${ip.resumeAt}&t=${Uri.encodeComponent(ip.title)}'
          '&e=${ip.isEpisode ? 1 : 0}&s=${Uri.encodeComponent(ip.showKey)}';
      await HomeWidget.saveWidgetData<String>('cw_uri_$i', uri);
    }
    // Cartes au-delà de la liste actuelle : liens effacés (plus de reprise fantôme).
    for (var i = items.length; i < 8; i++) {
      await HomeWidget.saveWidgetData<String>('cw_uri_$i', '');
    }
  }

  // Construit la carte d'un item « en cours » (affiche + infos + temps).
  static Future<Widget> _continueCardFor(AppState app, InProgress ip) async {
    final bytes = await _bytes(app, ip.posterPath);
    final img = bytes != null ? await _decode(bytes) : null;
    final color = bytes != null ? await _dominant(bytes) : CV.accent;
    final prog = (ip.duration > 0 ? (ip.position / ip.duration) : (ip.pct / 100)).clamp(0, 1).toDouble();
    String overview = '';
    final genres = <String>[];
    if (ip.isEpisode) {
      final s = _firstWhere(app.series, (x) => x.showKey == ip.showKey);
      if (s != null) overview = s.overview;
    } else {
      final m = _firstWhere(app.movies, (x) => x.filePath == ip.filePath);
      if (m != null) {
        overview = m.overview;
        genres.addAll(m.genres);
      }
    }
    final remainSec = (ip.duration - ip.position).clamp(0, ip.duration);
    final tag = ip.isEpisode
        ? 'S${ip.seasonNumber.toString().padLeft(2, '0')}E${ip.episodeNumber.toString().padLeft(2, '0')}'
        : '';
    final meta = [
      if (tag.isNotEmpty) tag,
      if (genres.isNotEmpty) genres.take(2).join(' · '),
      if (remainSec > 0) tr('{d} restant', {'d': _fmtDur(remainSec)}),
    ].join('   ·   ');
    final elapsed = ip.duration > 0 ? _fmtDur(ip.position) : '';
    final total = ip.duration > 0 ? _fmtDur(ip.duration) : '';
    return _continueCard(image: img, accent: color, title: ip.title, meta: meta,
        overview: overview, progress: prog, elapsed: elapsed, total: total);
  }

  static T? _firstWhere<T>(List<T> list, bool Function(T) test) {
    for (final e in list) {
      if (test(e)) return e;
    }
    return null;
  }

  static String _fmtDur(int sec) {
    final h = sec ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    if (h > 0) return CvLang.isEn ? '${h}h ${m}m' : '${h}h${m.toString().padLeft(2, '0')}';
    return '$m min';
  }

  // ── Suggestion du soir ────────────────────────────────────────────────────
  static Future<void> _suggestion(AppState app) async {
    final pool = app.movies.where((m) => m.hasImage && m.voteAverage >= 7.0).toList();
    final list = pool.isNotEmpty ? pool : app.movies.where((m) => m.hasImage).toList();
    if (list.isEmpty) return;
    final m = list[Random().nextInt(list.length)];
    final bytes = await _bytes(app, m.posterPath.isNotEmpty ? m.posterPath : m.backdropPath);
    final img = bytes != null ? await _decode(bytes) : null;
    final color = bytes != null ? await _dominant(bytes) : CV.accent;
    final meta = [
      if (m.voteAverage > 0) '★ ${m.voteAverage.toStringAsFixed(1)}',
      if (m.year > 0) '${m.year}',
      ...m.genres.take(2),
    ].join('   ·   ');
    await HomeWidget.saveWidgetData<String>('sg_file', m.filePath);
    await _render(
      _mediaCard(
        image: img, accent: color, label: tr('✦  SUGGESTION DU SOIR'), labelColor: const Color(0xFFFFD24A),
        title: m.title, sub: meta, progress: null,
        pillIcon: Icons.casino_outlined, pillText: tr('Découvrir'), pillFilled: false,
      ),
      'sg_image', const Size(360, 150),
    );
  }

  // ── Mon CinéVault (stats) ─────────────────────────────────────────────────
  static Future<void> _stats(AppState app) async {
    try {
      final s = await app.api!.myStats();
      int i(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? 0}') ?? 0;
      final h = s['total_hours'];
      await _render(
        _statsCard(
          films: '${i(s['movies_count'])}',
          episodes: '${i(s['episodes_count'])}',
          series: '${i(s['series_count'])}',
          hours: '${h is num ? h.round() : i(h)}h',
        ),
        'st_image', const Size(360, 132),
      );
    } catch (_) {}
  }

  // ── Récemment ajoutés (3 affiches) ────────────────────────────────────────
  static Future<void> _recent(AppState app) async {
    final recent = app.recentlyAdded(limit: 3);
    final imgs = <ui.Image?>[];
    Color accent = CV.accent;
    for (var k = 0; k < 3; k++) {
      if (k < recent.length) {
        final b = await _bytes(app, _posterOf(recent[k]));
        imgs.add(b != null ? await _decode(b) : null);
        if (k == 0 && b != null) accent = await _dominant(b);
      } else {
        imgs.add(null);
      }
    }
    await _render(_recentCard(imgs, accent), 'rc_image', const Size(360, 178));
  }

  static String _posterOf(Movie m) => m.posterPath.isNotEmpty ? m.posterPath : m.backdropPath;

  // ── Qui regarde quoi (présence live) ──────────────────────────────────────
  static Future<void> _nowWatching(AppState app) async {
    List<Map<String, dynamic>> items = const [];
    try {
      items = (await app.api!.nowWatching()).take(2).toList();
    } catch (_) {}
    final posters = <ui.Image?>[];
    for (final w in items) {
      final b = await _bytes(app, '${w['poster'] ?? ''}');
      posters.add(b != null ? await _decode(b) : null);
    }
    await _render(_nowWatchingCard(items, posters), 'nw_image', const Size(360, 178));
  }

  // ════════════════ CARTES GLASS (rendu Flutter) ════════════════
  // Verre dynamique : base sombre + teinte de la couleur dominante de l'affiche.
  static BoxDecoration _glass(Color accent) => BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(accent.withValues(alpha: 0.42), const Color(0xFF11151D)),
            Color.alphaBlend(accent.withValues(alpha: 0.12), const Color(0xFF080B11)),
          ],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16), width: 1.2),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.55), blurRadius: 30, offset: const Offset(0, 14))],
      );

  static Widget _poster(ui.Image? image, double w, double h) => ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: SizedBox(
          width: w, height: h,
          child: image != null
              ? RawImage(image: image, fit: BoxFit.cover)
              : Container(color: const Color(0xFF0C0D11), child: const Center(child: Text('🎬', style: TextStyle(fontSize: 26)))),
        ),
      );

  // Carte média (Suggestion) : affiche + infos + pilule à icône.
  static Widget _mediaCard({
    required ui.Image? image, required Color accent, required String label, required Color labelColor,
    required String title, required String sub, required double? progress,
    required IconData pillIcon, required String pillText, required bool pillFilled,
  }) {
    return _frame(360, 150, accent, Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      _poster(image, 84, 120),
      const SizedBox(width: 16),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(label, style: TextStyle(color: labelColor, fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.6)),
        const SizedBox(height: 3),
        Text(title, maxLines: progress == null ? 2 : 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900, height: 1.05)),
        const SizedBox(height: 4),
        Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xCCFFFFFF), fontSize: 12.5, fontWeight: FontWeight.w600)),
        if (progress != null) ...[
          const SizedBox(height: 9),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress, minHeight: 5,
              backgroundColor: Colors.white.withValues(alpha: 0.18),
              valueColor: const AlwaysStoppedAnimation(Color(0xFF4FC3FF)),
            ),
          ),
        ],
        const SizedBox(height: 7),
        _pillIcon(pillIcon, pillText, pillFilled),
      ])),
    ]));
  }

  // Carte stats.
  static Widget _statsCard({required String films, required String episodes, required String series, required String hours}) {
    Widget tile(String v, String l, Color c) => Expanded(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(v, style: TextStyle(color: c, fontSize: 28, fontWeight: FontWeight.w900)),
          const SizedBox(height: 2),
          Text(l, style: const TextStyle(color: Color(0xAAFFFFFF), fontSize: 11.5, fontWeight: FontWeight.w600)),
        ]));
    return _frame(360, 132, const Color(0xFF4FC3FF), Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(tr('🎬  MON CINÉVAULT'), style: const TextStyle(color: Color(0xFF7FB8E6), fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 0.6)),
      const SizedBox(height: 16),
      Row(children: [
        tile(films, tr('Films'), const Color(0xFF4FC3FF)),
        tile(episodes, tr('Épisodes'), const Color(0xFF34D399)),
        tile(series, tr('Séries'), const Color(0xFFA78BFA)),
        tile(hours, tr('Heures'), const Color(0xFFFBBF52)),
      ]),
    ]));
  }

  // Carte « récemment ajoutés » (3 affiches).
  static Widget _recentCard(List<ui.Image?> imgs, Color accent) {
    return _frame(360, 178, accent, Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(tr('✨  RÉCEMMENT AJOUTÉS'), style: const TextStyle(color: Color(0xFF7FB8E6), fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 0.6)),
      const SizedBox(height: 12),
      Expanded(child: Row(children: [
        for (var k = 0; k < 3; k++) ...[
          Expanded(child: _poster(imgs[k], double.infinity, double.infinity)),
          if (k < 2) const SizedBox(width: 10),
        ],
      ])),
    ]));
  }

  // Carte « Continuer » enrichie : affiche + titre + (durée · genres · ⏳ restant)
  // + petite description + progression + gros bouton Reprendre.
  static Widget _continueCard({
    required ui.Image? image, required Color accent, required String title,
    required String meta, required String overview, required double progress,
    required String elapsed, required String total,
  }) {
    return _frame(360, 206, accent, Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _poster(image, 100, 150),
      const SizedBox(width: 15),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(tr('CONTINUER À REGARDER'), style: const TextStyle(color: Color(0xFF7FB8E6), fontSize: 10.5, fontWeight: FontWeight.w800, letterSpacing: 0.6)),
        const SizedBox(height: 5),
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900, height: 1.05)),
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFA9D3F0), fontSize: 11.5, fontWeight: FontWeight.w600)),
        ],
        if (overview.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(overview, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xB3FFFFFF), fontSize: 11.5, height: 1.32)),
        ],
        const SizedBox(height: 9),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: progress, minHeight: 6,
            backgroundColor: Colors.white.withValues(alpha: 0.18),
            valueColor: const AlwaysStoppedAnimation(Color(0xFF4FC3FF)),
          ),
        ),
        if (elapsed.isNotEmpty || total.isNotEmpty) ...[
          const SizedBox(height: 5),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(elapsed, style: const TextStyle(color: Color(0xCCFFFFFF), fontSize: 11, fontWeight: FontWeight.w700)),
            Text(total, style: const TextStyle(color: Color(0x99FFFFFF), fontSize: 11, fontWeight: FontWeight.w600)),
          ]),
        ],
        const SizedBox(height: 10),
        _pillIcon(Icons.play_arrow_rounded, tr('Reprendre'), true),
      ])),
    ]));
  }

  // Pilule avec vraie icône Flutter (pas d'emoji).
  static Widget _pillIcon(IconData icon, String text, bool filled) => Container(
        padding: const EdgeInsets.fromLTRB(13, 8, 17, 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(13),
          gradient: filled
              ? const LinearGradient(colors: [Colors.white, Color(0xFFE9EDF2)])
              : LinearGradient(colors: [Colors.white.withValues(alpha: 0.22), Colors.white.withValues(alpha: 0.10)]),
          border: filled ? null : Border.all(color: Colors.white.withValues(alpha: 0.32)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 18, color: filled ? const Color(0xFF0A0E14) : Colors.white),
          const SizedBox(width: 5),
          Text(text, style: TextStyle(
              color: filled ? const Color(0xFF0A0E14) : Colors.white, fontSize: 12.5, fontWeight: FontWeight.w800)),
        ]),
      );

  // Carte « Qui regarde quoi » (présence live).
  static Widget _nowWatchingCard(List<Map<String, dynamic>> items, List<ui.Image?> posters) {
    const green = Color(0xFF34D399);
    Widget row(Map<String, dynamic> w, ui.Image? poster) {
      final name = '${w['username'] ?? '?'}';
      final label = '${w['label'] ?? ''}';
      final pos = (w['position'] as num?)?.toInt() ?? 0;
      final dur = (w['duration'] as num?)?.toInt() ?? 0;
      final prog = dur > 0 ? (pos / dur).clamp(0, 1).toDouble() : 0.0;
      return Padding(padding: const EdgeInsets.only(bottom: 10), child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        _poster(poster, 40, 60),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xB3FFFFFF), fontSize: 12)),
          const SizedBox(height: 5),
          ClipRRect(borderRadius: BorderRadius.circular(3), child: LinearProgressIndicator(
            value: prog, minHeight: 4, backgroundColor: Colors.white.withValues(alpha: 0.16),
            valueColor: const AlwaysStoppedAnimation(green))),
        ])),
      ]));
    }
    return _frame(360, 178, green, Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Container(width: 8, height: 8, decoration: const BoxDecoration(color: green, shape: BoxShape.circle)),
        const SizedBox(width: 7),
        Expanded(child: Text(tr('EN DIRECT  ·  QUI REGARDE QUOI'), maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: green, fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.5))),
      ]),
      const SizedBox(height: 12),
      if (items.isEmpty)
        Expanded(child: Center(child: Text(tr('Personne ne regarde 😴'),
            style: const TextStyle(color: Color(0x99FFFFFF), fontSize: 14, fontWeight: FontWeight.w600))))
      else
        Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.start, children: [
          for (var k = 0; k < items.length; k++) row(items[k], posters[k]),
        ])),
    ]));
  }

  static Widget _emptyCard(String text, Color accent) => _frame(360, 168, accent,
      Center(child: Text('CinéVault — $text', style: const TextStyle(color: Color(0xAAFFFFFF), fontSize: 14, fontWeight: FontWeight.w600))));

  // Cadre verre commun (taille + glass + padding), enveloppé pour le rendu offscreen.
  static Widget _frame(double w, double h, Color accent, Widget child) => Directionality(
        textDirection: TextDirection.ltr,
        child: Container(
          width: w, height: h,
          padding: const EdgeInsets.all(16),
          decoration: _glass(accent),
          child: child,
        ),
      );
}
