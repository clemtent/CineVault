part of '../player_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// TV EN DIRECT : SOUS-TITRES DE LA CHAÎNE (contrat L1)
// ═══════════════════════════════════════════════════════════════════════════
//
// À l'ouverture d'une chaîne, /api/livetv/subs/<cid> liste ses pistes WebVTT (déclarées par
// sa playlist HLS). Elles rejoignent la liste « Audio et sous-titres » comme celles d'un
// film : même choix, même option « Sous-titres automatiques » (la meilleure piste s'active
// seule), même APPARENCE (SubtitleText + SubStyle réglés dans « Apparence des
// sous-titres », sous-titres dynamiques compris). Le suivi et le calage sur l'image sont
// dans live_subtitles.dart ; un décalage manuel (± 0,5 s) est retenu PAR CHAÎNE.
//
// Sous-titres codés dans l'image (CEA-608/708, `cc: true`) : ExoPlayer les décode, mais
// video_player n'expose ni ne dessine AUCUNE piste texte → non affichables sans changer
// de lecteur (voir le rapport du chantier).
//
// Piste « En direct (IA) » (contrat L2, `ai: true`) : le serveur transcrit le son de la
// chaîne (/api/livetv/cc/<cid>/subs.m3u8, chemin du serveur, pas le relais). Listée EN
// DERNIER avec le badge « IA » ; jamais allumée seule, sauf en mode « Toujours » quand la
// chaîne n'a aucune autre piste (_bestSubIdx).

/// « Sous-titres IA disponibles » : dit une seule fois par lancement de l'app (la piste IA
/// existe sur toutes les chaînes, l'avis à chaque zapping serait du bruit).
bool _liveAiHintShown = false;

extension _LiveSubsX on _PlayerScreenState {
  String get _liveOffsetKey => 'cv_live_sub_offset_${widget.liveChannelId}';

  Future<void> _initLiveSubs() async {
    final api = _api;
    if (api == null) return;
    final d = await api.liveTvSubs(widget.liveChannelId);
    if (!mounted || d == null) return;
    final tracks = (d['tracks'] as List? ?? const []).whereType<Map>().toList();
    if (tracks.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    _liveSubOffset = p.getInt(_liveOffsetKey) ?? 0;
    final list = <Map<String, dynamic>>[];
    for (final t in tracks) {
      final url = '${t['url'] ?? ''}';
      if (url.isEmpty) continue;
      final name = '${t['name'] ?? ''}'.trim();
      final lang = '${t['lang'] ?? ''}'.trim();
      final ai = t['ai'] == true;
      list.add({
        'label': name.isNotEmpty
            ? name
            : (ai ? tr('En direct (IA)') : (lang.isNotEmpty ? lang.toUpperCase() : tr('Sous-titres'))),
        'name': name,
        'lang': lang,
        'url': url,
        'forced': t['forced'] == true,
        'default': t['default'] == true,
        'live': true,
        'ai': ai,
      });
    }
    if (list.isEmpty) return;
    // Piste IA toujours EN DERNIER (après celles de la chaîne).
    final ordered = [...list.where((s) => s['ai'] != true), ...list.where((s) => s['ai'] == true)];
    _rebuild(() => _subs = ordered);
    // Comme une télé : pistes DÉTECTÉES et proposées ; elles s'allument seules en mode
    // « toujours » (sinon un simple avis). (_loadSubPrefs le fait aussi s'il lit la
    // préférence après nous.) La piste IA seule ne s'allume qu'en mode « toujours ».
    final onlyAi = ordered.every((s) => s['ai'] == true);
    if (_autoMode == 'always' && _subSel == -1) {
      final best = _bestSubIdx();
      if (best >= 0) await _selectSub(best, remember: false);
    } else if (_subSel == -1 && !onlyAi) {
      _showToast(tr('Sous-titres disponibles sur cette chaîne'), icon: Icons.subtitles_rounded);
    } else if (_subSel == -1 && !_liveAiHintShown) {
      _liveAiHintShown = true;
      _showToast(tr('Sous-titres IA disponibles (Audio et sous-titres)'), icon: Icons.auto_awesome_rounded);
    }
  }

  Future<void> _selectLiveSub(int i) async {
    final api = _api;
    if (api == null || i < 0 || i >= _subs.length) return;
    final s = Map<String, dynamic>.from(_subs[i] as Map);
    final ai = s['ai'] == true;
    _liveSubs?.dispose();
    // Chemin du serveur (/api/livetv/p/… pour les pistes de la chaîne, /api/livetv/cc/…
    // pour la piste IA) → même adresse + jeton `tk` que les autres ressources du direct.
    final eng = LiveSubtitles(url: api.liveResourceUrl('${s['url']}'), fetch: api.fetchLiveText, ai: ai)
      ..offsetMs = _liveSubOffset;
    eng.start();
    _rebuild(() {
      _liveSubs = eng;
      _subSel = i;
      _cues = [];
      _subLoading = false;
    });
    // La transcription démarre à la 1re lecture de la playlist : les répliques arrivent
    // après quelques secondes.
    _showToast(ai ? tr('Sous-titres IA : la transcription démarre…') : tr('Sous-titres : {label}', {'label': s['label']}),
        icon: ai ? Icons.auto_awesome_rounded : Icons.subtitles_rounded);
  }

  void _stopLiveSubs() {
    final eng = _liveSubs;
    if (eng == null) return;
    eng.dispose();
    _liveSubs = null;
  }

  Future<void> _nudgeLiveSubs(int deltaMs) async {
    final int v = deltaMs == 0 ? 0 : max(-10000, min(10000, _liveSubOffset + deltaMs));
    _rebuild(() => _liveSubOffset = v);
    _liveSubs?.offsetMs = v;
    final p = await SharedPreferences.getInstance();
    await p.setInt(_liveOffsetKey, v);
  }

  static String _offsetLabel(int ms) {
    if (ms == 0) return tr('Synchronisés');
    final raw = (ms.abs() / 1000).toStringAsFixed(1);
    final s = CvLang.isEn ? raw : raw.replaceAll('.', ',');
    return ms > 0 ? tr('Plus tard de {s} s', {'s': s}) : tr('Plus tôt de {s} s', {'s': s});
  }

  /// Ligne « Synchronisation » de la feuille Audio et sous-titres (direct seulement) :
  /// − / + 0,5 s, remise à zéro ; retenu pour cette chaîne.
  Widget _liveSyncRow(PlayerMetrics m, StateSetter setSheet) {
    final f = m.f;
    Future<void> nudge(int d) async {
      await _nudgeLiveSubs(d);
      setSheet(() {});
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.s2, CvSpace.s2, CvSpace.s2),
      child: Row(children: [
        Icon(Icons.av_timer_rounded, size: f.isTv ? CvSizes.iconLg : CvSizes.iconMd, color: CvColors.text2),
        const SizedBox(width: CvSpace.s3),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(tr('Synchronisation'), style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text1)),
            Text(_offsetLabel(_liveSubOffset),
                style: CvType.caption(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular)),
          ]),
        ),
        CvIconButton(
          icon: Icons.remove_rounded,
          tooltip: tr('Sous-titres plus tôt (0,5 s)'),
          round: false,
          onPressed: () => nudge(-500),
        ),
        CvIconButton(
          icon: Icons.add_rounded,
          tooltip: tr('Sous-titres plus tard (0,5 s)'),
          round: false,
          onPressed: () => nudge(500),
        ),
        if (_liveSubOffset != 0)
          CvIconButton(
            icon: Icons.restart_alt_rounded,
            tooltip: tr('Remettre la synchronisation à zéro'),
            round: false,
            onPressed: () => nudge(0),
          ),
      ]),
    );
  }
}
