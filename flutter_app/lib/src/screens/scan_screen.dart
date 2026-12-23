import '../i18n.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../api.dart';
import '../app_state.dart';
import '../glass.dart';
import '../models.dart';
import '../request_actions.dart';
import '../theme.dart';
import 'detail_screen.dart';
import 'series_detail_screen.dart';

/// Scan de pochette : photo d'une jaquette DVD/Blu-ray → OCR du titre (hors-ligne,
/// ML Kit) → recherche TMDB → ouvrir si en biblio, sinon demander le film.
class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});
  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  bool _busy = false;
  String _status = '';
  bool _scanned = false;
  List<Map<String, dynamic>> _results = [];
  final _titleCtrl = TextEditingController();
  final Set<String> _sending = {};
  final Map<String, int> _requestIds = {};
  final Set<int> _listed = {};

  Future<void> _addToList(Map<String, dynamic> m) async {
    final app = context.read<AppState>();
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final fp = '${m['file_path'] ?? ''}';
    Movie? mv;
    for (final x in app.movies) {
      if ((tid > 0 && x.tmdbId == tid) || (fp.isNotEmpty && x.filePath == fp)) { mv = x; break; }
    }
    if (mv == null) return;
    setState(() => _listed.add(tid));
    if (!mv.favorite) await app.toggleFavorite(mv);
    if (mounted) glassSnack(context, tr('Ajouté à ma liste'), color: const Color(0xFF34D399));
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    super.dispose();
  }

  Future<void> _scan(ImageSource source) async {
    final XFile? picked;
    try {
      picked = await ImagePicker().pickImage(source: source, maxWidth: 1600, imageQuality: 92);
    } catch (_) {
      setState(() => _status = tr('Caméra/galerie indisponible.'));
      return;
    }
    if (picked == null) return;
    setState(() { _busy = true; _scanned = true; _status = tr('Lecture du titre…'); _results = []; });
    try {
      final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
      final result = await recognizer.processImage(InputImage.fromFilePath(picked.path));
      await recognizer.close();
      final title = _bestTitle(result);
      _titleCtrl.text = title;
      if (title.isEmpty) {
        setState(() { _busy = false; _status = tr('Aucun texte lisible — réessaie ou saisis le titre.'); });
        return;
      }
      await _search(title);
    } catch (_) {
      setState(() { _busy = false; _status = tr('Échec de la lecture de l’image.'); });
    }
  }

  /// Choisit la ligne la plus « titre » : la plus haute (police la plus grosse),
  /// en ignorant les lignes purement numériques/techniques.
  String _bestTitle(RecognizedText result) {
    TextLine? best;
    double bestH = 0;
    for (final block in result.blocks) {
      for (final line in block.lines) {
        final txt = line.text.trim();
        if (txt.length < 2) continue;
        if (RegExp(r'^[0-9:.\-/+ ©®™]+$').hasMatch(txt)) continue;
        final h = line.boundingBox.height;
        if (h > bestH) { bestH = h; best = line; }
      }
    }
    return (best?.text ?? '').trim();
  }

  Future<void> _search(String q) async {
    final query = q.trim();
    if (query.length < 2) return;
    setState(() { _busy = true; _status = tr('Recherche : « {query} »…', {'query': query}); });
    final api = context.read<AppState>().api;
    try {
      if (api == null) return;
      final snapshot = api.requests();
      final res = await api.tmdbSearch(query);
      final requests = await snapshot;
      if (!mounted) return;
      final me = context.read<AppState>().user?.id;
      _requestIds.clear();
      for (final r in (requests['requests'] as List? ?? const []).whereType<Map>()) {
        if (isMyRequest(r, me) && Api.activeRequestStatuses.contains(r['status'])) {
          _requestIds[Api.requestKey(r)] = int.tryParse('${r['id']}') ?? 0;
        }
      }
      final list = res
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((m) => m['media_type'] == 'movie' || m['media_type'] == 'tv')
          .toList();
      setState(() {
        _busy = false;
        _results = list;
        _status = list.isEmpty ? tr('Aucun résultat pour « {query} ».', {'query': query}) : tr('{list} résultat{s}', {'list': list.length, 's': list.length > 1 ? 's' : ''});
      });
    } catch (_) {
      setState(() { _busy = false; _status = tr('Erreur de recherche.'); });
    }
  }

  Future<void> _request(Map<String, dynamic> m) async {
    final api = context.read<AppState>().api;
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final key = Api.requestKey(m);
    if (api == null || _sending.contains(key) || api.household.value.status(tid, normMediaType(m['media_type'])) != null) return;
    setState(() => _sending.add(key));
    final o = await api.sendRequest({
      'tmdb_id': tid,
      'media_type': m['media_type'] ?? 'movie',
      'title': m['title'] ?? '',
      'year': m['year'] ?? 0,
      'poster_path': m['poster_path'] ?? '',
    });
    if (!mounted) return;
    setState(() {
      // Créée ou déjà demandée (409) → « Déjà demandé ✓ » ; sinon le bouton revient.
      _sending.remove(key);
      if (o.ok || o.alreadyRequested) {
        if (o.requestId > 0) _requestIds[key] = o.requestId;
      } else {
        if (o.inLibrary) m['in_library'] = true;   // → « Ouvrir » (400 déjà dans la bibliothèque)
      }
    });
    final ok = o.ok || o.alreadyRequested;
    glassSnack(context,
        o.ok
            ? 'Demande envoyée'
            : (o.alreadyRequested ? 'Déjà demandé' : (o.inLibrary ? 'Déjà dans ta bibliothèque' : o.error)),
        icon: ok ? Icons.send_rounded : Icons.info_outline_rounded,
        color: ok ? const Color(0xFF34D399) : const Color(0xFFF0B840));
  }

  /// « Retirer ma demande » (confirmation) → le bouton « Demander » revient.
  Future<void> _withdraw(Map<String, dynamic> m) async {
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final id = _requestIds[Api.requestKey(m)] ?? 0;
    final type = '${m['media_type'] ?? 'movie'}';
    final title = '${m['title'] ?? ''}';
    final bool done;
    if (id > 0) {
      done = await withdrawRequest(context, id: id, title: title);
    } else {
      done = await withdrawMyRequestFor(context, tmdbId: tid, mediaType: type, title: title);
    }
    if (!done || !mounted) return;
    await context.read<AppState>().api?.requests();
    if (!mounted) return;
    setState(() {
      _requestIds.remove(Api.requestKey(m));
    });
  }

  void _openInLibrary(Map<String, dynamic> m) {
    final app = context.read<AppState>();
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    if (m['media_type'] == 'tv') {
      for (final s in app.series) {
        if (tid > 0 && s.tmdbId == tid) {
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: s)));
          return;
        }
      }
    } else {
      for (final x in app.movies) {
        if (tid > 0 && x.tmdbId == tid) {
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => MovieDetailScreen(movie: x)));
          return;
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = context.read<AppState>().api;
    return Scaffold(
      backgroundColor: CV.bg,
      appBar: AppBar(
        backgroundColor: CV.bg,
        surfaceTintColor: Colors.transparent,
        leading: const BackButton(color: Colors.white),
        title: Text(tr('Scan de pochette'), style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 120),
        children: [
          // En-tête explicatif
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft, end: Alignment.bottomRight,
                colors: [Color(0x226FD2FF), Color(0x0A6FD2FF)],
              ),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: CV.glassBorder),
            ),
            child: Row(
              children: [
                Container(
                  width: 46, height: 46,
                  decoration: BoxDecoration(
                    color: CV.accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: const Icon(Icons.qr_code_scanner_rounded, color: CV.accent, size: 24),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Text(
                    tr('Photographie la jaquette d’un DVD/Blu-ray : on lit le titre et on le retrouve dans le catalogue.'),
                    style: TextStyle(color: CV.text2, fontSize: 13, height: 1.4),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // Boutons de capture
          Row(
            children: [
              Expanded(
                child: AccentButton(
                  label: tr('Photographier'),
                  icon: Icons.photo_camera_rounded,
                  onTap: _busy ? null : () => _scan(ImageSource.camera),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: AccentButton(
                  label: tr('Galerie'),
                  icon: Icons.photo_library_rounded,
                  filled: false,
                  onTap: _busy ? null : () => _scan(ImageSource.gallery),
                ),
              ),
            ],
          ),
          // Titre détecté (modifiable) + relancer la recherche
          if (_scanned) ...[
            const SizedBox(height: 18),
            TextField(
              controller: _titleCtrl,
              style: const TextStyle(color: CV.text, fontSize: 15),
              decoration: InputDecoration(
                labelText: tr('Titre détecté'),
                labelStyle: const TextStyle(color: CV.text3),
                filled: true,
                fillColor: CV.surface,
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: CV.glassBorder),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: CV.accent),
                ),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.search, color: CV.accent),
                  onPressed: _busy ? null : () => _search(_titleCtrl.text),
                ),
              ),
              onSubmitted: (v) => _search(v),
            ),
          ],
          if (_status.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                if (_busy) ...[
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: CV.accent)),
                  const SizedBox(width: 10),
                ],
                Expanded(child: Text(_status, style: const TextStyle(color: CV.text3, fontSize: 13))),
              ],
            ),
          ],
          // Résultats
          const SizedBox(height: 8),
          ..._results.map((m) => _resultCard(api, m)),
        ],
      ),
    );
  }

  Widget _resultCard(api, Map<String, dynamic> m) {
    final tid = int.tryParse('${m['tmdb_id']}') ?? 0;
    final inLib = m['in_library'] == true;
    final key = Api.requestKey(m);
    final requested = context.read<AppState>().api?.household.value.status(tid, normMediaType(m['media_type'])) != null;
    final year = int.tryParse('${m['year'] ?? ''}') ?? 0;
    final pp = '${m['poster_path'] ?? ''}';
    return Container(
      margin: const EdgeInsets.only(bottom: 11),
      height: 108, // hauteur bornée : sinon la Row s'effondre dans le ListView
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [Color(0x14FFFFFF), Color(0x05FFFFFF)]),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: CV.glassBorder),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: const BorderRadius.horizontal(left: Radius.circular(15)),
            child: SizedBox(
              width: 72, height: 108,
              child: pp.isNotEmpty && api != null
                  ? CachedNetworkImage(imageUrl: api.imageUrl(pp, size: 'w185'), fit: BoxFit.cover,
                      errorWidget: (c, u, e) => Container(color: CV.surface, child: const Center(child: Text('🎬'))))
                  : Container(color: CV.surface, child: const Center(child: Text('🎬'))),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: CV.accent.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(m['media_type'] == 'tv' ? 'Série' : 'Film',
                          style: const TextStyle(color: CV.accent, fontSize: 9.5, fontWeight: FontWeight.w800)),
                    ),
                    if (year > 0) ...[
                      const SizedBox(width: 8),
                      Text('$year', style: const TextStyle(color: CV.text3, fontSize: 11.5)),
                    ],
                  ]),
                  const SizedBox(height: 5),
                  Text('${m['title'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                  const SizedBox(height: 9),
                  // Action : Ouvrir + Ma liste (en biblio) ou Demander
                  if (inLib)
                    Row(children: [
                      _pill(Icons.play_circle_fill_rounded, 'Ouvrir', const Color(0xFF34D399), () => _openInLibrary(m)),
                      const SizedBox(width: 8),
                      _pill(_listed.contains(tid) ? Icons.check_rounded : Icons.add_rounded,
                          _listed.contains(tid) ? tr('Dans ma liste') : 'Ma liste', CV.accent,
                          _listed.contains(tid) ? null : () => _addToList(m)),
                    ])
                  else if (requested)
                    // Contrat R1 : « Déjà demandé ✓ » (inactif) + « Retirer ma demande ».
                    Row(children: [
                      _pill(Icons.check_rounded, 'Déjà demandé', CV.text3, null),
                      if ((_requestIds[key] ?? 0) > 0) ...[
                        const SizedBox(width: 8),
                        _pill(Icons.remove_circle_outline_rounded, 'Retirer', CV.text2, () => _withdraw(m)),
                      ],
                    ])
                  else
                    _pill(Icons.add_box_rounded, _sending.contains(key) ? 'Envoi…' : 'Demander', CV.accent, _sending.contains(key) ? null : () => _request(m)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pill(IconData icon, String label, Color color, VoidCallback? onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: color, size: 16),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 12.5)),
        ]),
      ),
    );
  }
}
