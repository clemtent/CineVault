import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey, SystemChannels;
import 'package:provider/provider.dart';
import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'main_shell.dart' show shellBottomInset;
import 'player_screen.dart';
import 'search_screen.dart' show CvSearchField;

/// YOUTUBE — vidéos téléchargées sur le serveur, en grille de vignettes 16:9
/// focalisables (section de la coque sur tablette/TV, page du Profil sur téléphone).
///
/// « + » (contrat Y1) : un lien de vidéo, une chaîne (lien, @pseudo ou simple nom) ou une
/// recherche → téléchargement en qualité maximale SUR LE SERVEUR. Plusieurs vidéos partent
/// en même temps (3 par défaut), les suivantes attendent leur tour et partent seules. La
/// file s'affiche en haut de la page ; elle est relue toutes les 2,5 s tant qu'une tâche
/// est en file ou en cours — jamais quand la page n'est pas à l'écran (section cachée de
/// la coque, lecteur par-dessus, appli en arrière-plan).
class YoutubeScreen extends StatefulWidget {
  const YoutubeScreen({super.key});
  @override
  State<YoutubeScreen> createState() => _YoutubeScreenState();
}

class _YoutubeScreenState extends State<YoutubeScreen> with WidgetsBindingObserver {
  late final Api _api;
  List<dynamic> _items = [];
  bool _loading = true;
  bool _failed = false;

  // ── File de téléchargement (Y1) ─────────────────────────────────────────────
  List<_YtJob> _jobs = const [];
  bool _jobsKnown = false;                 // /api/youtube/jobs a répondu
  bool? _v2;                               // `parallel` présent : chaînes + annulation (null = inconnu)
  int _parallel = 3;                       // téléchargements simultanés côté serveur
  Timer? _pollTimer;
  int _jobsSeq = 0, _jobsApplied = 0;      // réponses appliquées dans l'ordre des demandes
  bool? _onScreen;                         // page à l'écran (TickerMode de la coque / des routes)
  bool _appActive = true;
  bool _primed = false;                    // 1re lecture faite : l'ancien ne relance rien
  final Set<int> _doneSeen = <int>{};      // vidéos terminées déjà vues (→ grille relue)
  final Set<int> _seenActive = <int>{};    // vues en file / en cours pendant cette visite
  final Set<int> _notified = <int>{};      // fin déjà annoncée
  final Set<int> _hidden = <int>{};        // « Masquer les terminés »
  final Set<int> _busyJobs = <int>{};      // annulation / relance en cours
  bool _jobsExpanded = false;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Section cachée de la coque, lecteur ouvert par-dessus… → plus de sondage ; retour à
    // l'écran → la file est relue tout de suite.
    final on = TickerMode.of(context);
    if (on == _onScreen) return;
    _onScreen = on;
    if (on) {
      _pollJobs();
    } else {
      _stopPolling();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;   // volet système, dialogue : rien ne change
    final active = state == AppLifecycleState.resumed;
    if (active == _appActive) return;
    _appActive = active;
    if (active) {
      if (_onScreen == true) _pollJobs();
    } else {
      _stopPolling();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopPolling();
    super.dispose();
  }

  Future<void> _load() async {
    List<dynamic>? l;
    try { l = await _api.youtubeDownloads(); } catch (_) {}
    if (!mounted) return;
    setState(() {
      if (l != null) _items = l;
      // Échec : erreur + « Réessayer » (jamais un faux « aucune vidéo ») ; une liste déjà
      // affichée reste en place.
      _failed = l == null && _items.isEmpty;
      _loading = false;
    });
  }

  Future<void> _refresh() => Future.wait<void>([_load(), _pollJobs()]);

  // ── File de téléchargement ──────────────────────────────────────────────────
  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  /// Relit la file ; se reprogramme (2,5 s) tant qu'une tâche est en file ou en cours ET
  /// que la page est à l'écran.
  Future<void> _pollJobs() async {
    _stopPolling();
    final seq = ++_jobsSeq;
    final r = await _api.youtubeJobs();
    if (!mounted) return;
    if (seq > _jobsApplied) {
      _jobsApplied = seq;
      if (r.ok) {
        _applyJobs(r.data);
      } else if (r.unsupported && _jobsKnown) {
        setState(() {
          _jobs = const [];
          _jobsKnown = false;
        });
      }
    }
    if (seq == _jobsSeq) _schedulePoll();
  }

  void _schedulePoll() {
    _stopPolling();
    if (_onScreen != true || !_appActive) return;
    if (_jobs.any((j) => j.active)) _pollTimer = Timer(const Duration(milliseconds: 2500), _pollJobs);
  }

  void _applyJobs(Map<String, dynamic> d) {
    final list = <_YtJob>[
      for (final m in (d['jobs'] is List ? d['jobs'] as List : const []).whereType<Map>())
        _YtJob(Map<String, dynamic>.from(m)),
    ];
    var newVideo = false;
    final finished = <_YtJob>[];
    for (final j in list) {
      if (j.active) _seenActive.add(j.id);
      if (j.status == 'done' && _doneSeen.add(j.id) && _primed && j.kind == 'video') newVideo = true;
      if ((j.status == 'done' || j.status == 'error') && _seenActive.contains(j.id) && _notified.add(j.id)) {
        finished.add(j);
      }
    }
    final par = d['parallel'];
    setState(() {
      _jobs = list;
      _jobsKnown = true;
      _v2 = d.containsKey('parallel');
      if (par is num && par >= 1) _parallel = par.toInt();
    });
    _primed = true;
    // Une vidéo vient de se terminer : elle apparaît tout de suite dans la grille.
    if (newVideo) _load();
    if (finished.isNotEmpty) _announce(finished);
  }

  void _announce(List<_YtJob> fin) {
    final ok = fin.where((j) => j.status == 'done').toList();
    final ko = fin.where((j) => j.status == 'error').toList();
    if (ko.isNotEmpty) {
      CvToast.show(context,
          ko.length == 1
              ? tr('Échec du téléchargement : {title}', {'title': ko.first.shownTitle})
              : tr('{n} téléchargements ont échoué', {'n': ko.length}),
          kind: CvToastKind.error);
    } else if (ok.isNotEmpty) {
      CvToast.show(context,
          ok.length == 1
              ? tr('Téléchargement terminé : {title}', {'title': ok.first.shownTitle})
              : tr('{n} téléchargements terminés', {'n': ok.length}),
          kind: CvToastKind.success, icon: Icons.download_done_rounded);
    }
  }

  /// Des vidéos viennent d'entrer dans la file (feuille « + », « Réessayer ») : la file est
  /// relue tout de suite et le toast dit où elle en est — plusieurs téléchargements
  /// tournent EN MÊME TEMPS, les autres attendent leur tour.
  Future<void> _afterQueued(List<Map<String, dynamic>> queued, {String channel = '', int refused = 0}) async {
    if (queued.isEmpty) return;
    final before = <int>{for (final j in _jobs) if (j.active) j.id};
    final again = queued.where((m) => before.contains(_YtJob(m).id)).length;
    final added = queued.length - again;
    // Laisse au serveur le temps de démarrer ce qui peut l'être (compte « en cours » juste).
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (!mounted) return;
    await _pollJobs();
    if (!mounted) return;
    final run = _jobs.where((j) => j.status == 'running').length;
    final wait = _jobs.where((j) => j.status == 'queued').length;
    final state = !_jobsKnown
        ? ''
        : (wait > 0
            ? ' ${tr('({run} en cours, {wait} en attente)', {'run': run, 'wait': wait})}'
            : ' ${tr('({run} en cours)', {'run': run})}');
    final String msg;
    if (added == 0) {
      msg = '${tr('Déjà dans la file')}$state';
    } else if (channel.isNotEmpty) {
      msg = '${trn(added, '{channel} : {n} vidéo ajoutée à la file', '{channel} : {n} vidéos ajoutées à la file', {'channel': channel})}$state';
    } else {
      msg = '${added > 1 ? tr('{n} vidéos ajoutées à la file', {'n': added}) : tr('Ajouté à la file')}$state';
    }
    // Une partie refusée par le serveur (trop de demandes en attente pour ce compte…).
    final more = refused > 0 ? ' · ${trn(refused, '{n} refusée', '{n} refusées')}' : '';
    CvToast.show(context, '$msg$more',
        kind: refused > 0 ? CvToastKind.warning : CvToastKind.success, icon: Icons.download_rounded);
  }

  Future<void> _cancelJob(_YtJob j) async {
    setState(() => _busyJobs.add(j.id));
    final r = await _api.youtubeCancelJob(j.id);
    if (!mounted) return;
    setState(() => _busyJobs.remove(j.id));
    if (r.ok) {
      // En file : retirée tout de suite ; en cours : arrêtée au prochain morceau reçu.
      final again = j.canRetry;
      CvToast.show(context, j.status == 'running' ? tr('Annulation du téléchargement…') : tr('Téléchargement annulé'),
          icon: Icons.block_rounded, action: again ? tr('Relancer') : null, onAction: again ? () => _retryJob(j) : null);
    } else if (r.unsupported) {
      setState(() => _v2 = false);
      CvToast.show(context, tr('Annulation indisponible : le serveur doit être mis à jour'), kind: CvToastKind.warning);
    } else if (r.json && r.error.isEmpty) {
      // { ok: false } : la tâche n'est plus en file ni en cours (terminée entre-temps).
      CvToast.show(context, tr('Trop tard : ce téléchargement est déjà terminé'), kind: CvToastKind.warning);
    } else {
      CvToast.show(context, _ytError(r, fallback: tr('Annulation impossible')), kind: CvToastKind.error);
    }
    _pollJobs();
  }

  /// Relance une vidéo en échec ou annulée (nouvelle tâche, même lien).
  Future<void> _retryJob(_YtJob j) async {
    if (!mounted) return;
    setState(() => _busyJobs.add(j.id));
    final r = await _api.youtubeDownload(
        url: j.url, query: j.url.isEmpty ? j.query : '', title: j.title, channel: j.channel);
    if (!mounted) return;
    setState(() {
      _busyJobs.remove(j.id);
      if (r.ok) _hidden.add(j.id);
    });
    if (!r.ok) {
      CvToast.show(context, _ytError(r), kind: CvToastKind.error);
      return;
    }
    final job = r.data['job'];
    await _afterQueued([if (job is Map) Map<String, dynamic>.from(job)]);
  }

  Future<void> _openAdd() async {
    await CvSheet.show<void>(
      context,
      title: tr('Télécharger depuis YouTube'),
      scrollable: false,
      builder: (ctx) => _YtAddSheet(
        api: _api,
        parallel: _parallel,
        channelSupported: _v2 != false,
        onQueued: _afterQueued,
        onChannelUnsupported: () {
          if (mounted) setState(() => _v2 = false);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    if (!context.select<AppState, bool>((app) => app.hasLibrary('youtube'))) {
      return CvPage(title: 'YouTube', body: CvEmpty(title: tr('Bibliothèque indisponible')));
    }
    final tile = f.isTv ? 360.0 : (f.isTablet ? 320.0 : 340.0);
    final gap = CvSpace.cardGap(f);
    final shown = _shownJobs();
    final count = trn(_items.length, '{n} vidéo', '{n} vidéos');
    // Gabarit de page commun (CvPage) : barre du haut sur téléphone/tablette, titre
    // `headline` dans la zone sûre sur TV, défilement D-pad garanti.
    return CvPage(
      title: context.select<AppState, String>((app) => app.libraryLabel('youtube', 'YouTube')),
      subtitle: !_loading && _items.isNotEmpty ? count : null,
      maxWidth: 1400,
      onRefresh: _refresh,
      actions: [
        // « + » : un lien, une chaîne ou une recherche → téléchargé sur le serveur.
        if (f.isPhone)
          CvIconButton(icon: Icons.add_rounded, tooltip: tr('Télécharger depuis YouTube'), round: false, onPressed: _openAdd)
        else
          CvButton.accent(
            label: tr('Ajouter'),
            icon: Icons.add_rounded,
            size: CvButtonSize.sm,
            semanticLabel: tr('Télécharger depuis YouTube'),
            onPressed: _openAdd,
          ),
        CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Actualiser'), round: false,
            onPressed: _loading ? null : _reload),
      ],
      slivers: [
        // File de téléchargement (en cours, en attente, terminés récemment).
        if (shown.isNotEmpty) SliverToBoxAdapter(child: _jobsSection(f, shown)),
        if (shown.isNotEmpty && !_loading && !_failed && _items.isNotEmpty)
          SliverToBoxAdapter(child: CvSectionTitle(tr('Vidéos téléchargées'), subtitle: count)),
        if (_loading)
          SliverLayoutBuilder(builder: (context, sc) {
            final cols = f.isPhone ? 1 : 2;
            final w = (sc.crossAxisExtent - gap * (cols - 1)) / cols;
            return SliverToBoxAdapter(
              child: Wrap(spacing: gap, runSpacing: CvSpace.s6, children: [
                for (var i = 0; i < 4; i++) SizedBox(width: w, child: const CvSkeleton.landscape()),
              ]),
            );
          })
        else if (_failed)
          _stateSliver(
            shown.isNotEmpty,
            CvError(
              title: tr('Vidéos indisponibles'),
              message: tr('La liste des vidéos YouTube n’a pas pu être chargée.'),
              onRetry: _reload,
            ),
          )
        else if (_items.isEmpty)
          _stateSliver(
            shown.isNotEmpty,
            CvEmpty(
              icon: Icons.smart_display_outlined,
              title: tr('Aucune vidéo téléchargée'),
              message: tr(
                  'Colle un lien, choisis une chaîne ou cherche une vidéo : elle est téléchargée sur le serveur en qualité maximale.'),
              actionLabel: tr('Télécharger une vidéo'),
              actionIcon: Icons.add_rounded,
              onAction: _openAdd,
            ),
          )
        else
          SliverLayoutBuilder(builder: (context, sc) {
            // Téléphone : une vignette pleine largeur par ligne (comme YouTube) ; ailleurs, grille.
            final cols = f.isPhone ? 1 : ((sc.crossAxisExtent + gap) / (tile + gap)).ceil().clamp(1, 6);
            final w = (sc.crossAxisExtent - gap * (cols - 1)) / cols;
            final t = CvType.bodySm(f), cap = CvType.caption(f);
            final h = w * 9 / 16 + CvSpace.s2 + 2 * (t.fontSize ?? 13) * (t.height ?? 1.4)
                + (cap.fontSize ?? 12) * (cap.height ?? 1.35) + CvSpace.s2;
            return SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                crossAxisSpacing: gap,
                mainAxisSpacing: CvSpace.s5,
                mainAxisExtent: h,
              ),
              delegate: SliverChildBuilderDelegate(
                (c, i) => _ytCard(Map<String, dynamic>.from(_items[i] as Map), f, w),
                childCount: _items.length,
              ),
            );
          }),
        // Section de la coque (tablette/TV) : place pour le mini-lecteur.
        SliverToBoxAdapter(child: SizedBox(height: shellBottomInset(context))),
      ],
    );
  }

  void _reload() {
    setState(() {
      _loading = true;
      _failed = false;
    });
    _load();
    _pollJobs();
  }

  /// État vide / erreur : centré dans la page seul, simplement posé sous la file quand
  /// elle est affichée (le « remplir le reste » débordait alors : trop peu de place).
  Widget _stateSliver(bool belowJobs, Widget child) => belowJobs
      ? SliverToBoxAdapter(child: child)
      : SliverFillRemaining(hasScrollBody: false, child: child);

  // ── Section « Téléchargements » ─────────────────────────────────────────────
  /// Tâches affichées : en file / en cours, puis terminées depuis moins de 30 min (ou
  /// pendant cette visite), sauf celles masquées. En cours d'abord, puis la file dans
  /// l'ordre, puis les plus récemment terminées.
  List<_YtJob> _shownJobs() {
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    final out = _jobs
        .where((j) => !_hidden.contains(j.id) &&
            (j.active || _seenActive.contains(j.id) || (j.finished > 0 && now - j.finished < 1800)))
        .toList();
    int rank(_YtJob j) => j.status == 'running' ? 0 : (j.status == 'queued' ? 1 : 2);
    out.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      if (r != 0) return r;
      if (a.status == 'running') return a.started.compareTo(b.started);
      if (a.status == 'queued') return a.position.compareTo(b.position);
      return b.finished.compareTo(a.finished);
    });
    return out;
  }

  Widget _jobsSection(CvFormat f, List<_YtJob> shown) {
    final run = _jobs.where((j) => j.status == 'running').length;
    final wait = _jobs.where((j) => j.status == 'queued').length;
    final summary = <String>[
      if (run > 0) tr('{n} en cours', {'n': run}),
      if (wait > 0) tr('{n} en attente', {'n': wait}),
      if (run + wait > 0) tr('jusqu’à {n} en même temps', {'n': _parallel}) else tr('Terminés récemment'),
    ].join(' · ');
    final finished = <int>[for (final j in shown) if (!j.active) j.id];
    void hideFinished() => setState(() => _hidden.addAll(finished));
    const fold = 5;
    final rows = _jobsExpanded || shown.length <= fold ? shown : shown.take(fold - 1).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CvSectionTitle(
        tr('Téléchargements'),
        subtitle: summary,
        trailing: finished.isEmpty
            ? null
            : (f.isPhone
                ? CvIconButton(icon: Icons.clear_all_rounded, tooltip: tr('Masquer les terminés'), round: false,
                    onPressed: hideFinished)
                : CvButton.ghost(label: tr('Masquer les terminés'), icon: Icons.clear_all_rounded,
                    size: CvButtonSize.sm, onPressed: hideFinished)),
      ),
      // Lignes CLÉES par tâche : quand la file se réordonne (une vidéo passe « en cours »),
      // le bouton qui a le focus reste celui de SA vidéo (OK n'annule jamais la voisine).
      CvGroupCard(children: [for (final j in rows) KeyedSubtree(key: ValueKey<int>(j.id), child: _jobRow(f, j))]),
      if (shown.length > fold)
        Align(
          alignment: Alignment.centerLeft,
          child: CvButton.ghost(
            label: _jobsExpanded ? tr('Réduire') : tr('Tout afficher ({n})', {'n': shown.length}),
            icon: _jobsExpanded ? Icons.unfold_less_rounded : Icons.unfold_more_rounded,
            size: CvButtonSize.sm,
            onPressed: () => setState(() => _jobsExpanded = !_jobsExpanded),
          ),
        ),
    ]);
  }

  /// Ligne d'une tâche : vignette, titre + chaîne, état (pastille + détail), barre
  /// d'avancement, et « Annuler » (en file / en cours) ou « Réessayer » (échec, annulée).
  Widget _jobRow(CvFormat f, _YtJob j) {
    final w = f.isTv ? 128.0 : (f.isTablet ? 112.0 : 80.0);
    final (label, tone, icon) = j.pill;
    final busy = _busyJobs.contains(j.id) || j.cancelling;
    Widget? action;
    if (j.active && _v2 != false) {
      action = f.isPhone
          ? CvIconButton(icon: Icons.close_rounded, tooltip: tr('Annuler ce téléchargement'), round: false,
              onPressed: busy ? null : () => _cancelJob(j))
          : CvButton.ghost(label: tr('Annuler'), icon: Icons.close_rounded, size: CvButtonSize.sm, loading: busy,
              semanticLabel: tr('Annuler le téléchargement de {title}', {'title': j.shownTitle}),
              onPressed: () => _cancelJob(j));
    } else if ((j.status == 'error' || j.status == 'cancelled') && j.canRetry) {
      action = f.isPhone
          ? CvIconButton(icon: Icons.refresh_rounded, tooltip: tr('Réessayer'), round: false,
              onPressed: busy ? null : () => _retryJob(j))
          : CvButton.ghost(label: tr('Réessayer'), icon: Icons.refresh_rounded, size: CvButtonSize.sm, loading: busy,
              semanticLabel: tr('Réessayer le téléchargement de {title}', {'title': j.shownTitle}),
              onPressed: () => _retryJob(j));
    } else if (j.status == 'done' && j.kind == 'video' && j.result.isNotEmpty) {
      // Fichier obtenu (champ `result`, s'il est fourni) : on le regarde sans le chercher.
      void play() => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => PlayerScreen(streamUrl: _api.streamUrl(j.result), title: j.shownTitle, filePath: j.result),
          ));
      action = f.isPhone
          ? CvIconButton(icon: Icons.play_arrow_rounded, tooltip: tr('Regarder'), round: false, onPressed: play)
          : CvButton.ghost(label: tr('Regarder'), icon: Icons.play_arrow_rounded, size: CvButtonSize.sm,
              semanticLabel: tr('Regarder {title}', {'title': j.shownTitle}), onPressed: play);
    }
    final detail = j.detail;
    final detailText = detail.isEmpty
        ? null
        : Text(detail,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: CvType.caption(f).copyWith(color: j.status == 'error' ? CvColors.danger : CvColors.text2));
    // Pastille réduite plutôt que coupée si la ligne est étroite (texte agrandi).
    final pill = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: CvStatusPill(label, tone: tone, icon: icon),
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: CvSpace.padInner(f), vertical: CvSpace.s3),
      child: Row(children: [
        SizedBox(
          width: w,
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: CvRadius.brSm,
              child: _ytThumb(context, j.thumb, w,
                  icon: j.kind == 'clip' ? Icons.music_video_outlined : Icons.smart_display_outlined),
            ),
          ),
        ),
        const SizedBox(width: CvSpace.s3),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(j.shownTitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text1)),
            if (j.channel.isNotEmpty)
              Text(j.channel, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(color: CvColors.text2)),
            const SizedBox(height: CvSpace.s2),
            // Téléphone : le détail passe sous la pastille (ligne étroite).
            if (f.isPhone) ...[
              pill,
              if (detailText != null) Padding(padding: const EdgeInsets.only(top: CvSpace.s1), child: detailText),
            ] else
              Row(children: [
                Flexible(child: pill),
                if (detailText != null) ...[const SizedBox(width: CvSpace.s2), Expanded(flex: 2, child: detailText)],
              ]),
            if (j.active) ...[const SizedBox(height: CvSpace.s2), _jobBar(j)],
          ]),
        ),
        if (action != null) ...[const SizedBox(width: CvSpace.s2), action],
      ]),
    );
  }

  Widget _jobBar(_YtJob j) {
    if (j.status == 'running' && j.pct <= 0) {
      // Préparation, analyse… : avancement encore inconnu.
      return ClipRRect(
        borderRadius: BorderRadius.circular(CvSizes.progressHeight / 2),
        child: const LinearProgressIndicator(
          minHeight: CvSizes.progressHeight,
          color: CvColors.progress,
          backgroundColor: CvColors.progressTrack,
        ),
      );
    }
    return CvProgressBar(value: j.status == 'running' ? j.pct / 100 : 0);
  }

  Widget _ytCard(Map<String, dynamic> m, CvFormat f, double w) {
    final fp = '${m['file_path'] ?? ''}';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      AspectRatio(
        aspectRatio: 16 / 9,
        child: CvFocusable(
          onTap: fp.isEmpty ? null : () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => PlayerScreen(streamUrl: _api.streamUrl(fp), title: '${m['title'] ?? ''}', filePath: fp),
              )),
          radius: CvRadius.card(f),
          semanticLabel: '${m['title'] ?? ''}',
          child: ClipRRect(
            borderRadius: CvRadius.brCard(f),
            child: Stack(fit: StackFit.expand, children: [
              CachedNetworkImage(
                imageUrl: _api.youtubeThumbUrl(fp),
                fit: BoxFit.cover,
                memCacheWidth: decodeCap(context, w),
                placeholder: (c, u) => const ColoredBox(color: CvColors.surface2),
                errorWidget: (c, u, e) => const ColoredBox(color: CvColors.surface2,
                    child: Center(child: Icon(Icons.smart_display_outlined, color: CvColors.text3, size: CvSizes.iconXl))),
              ),
              Center(
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: const BoxDecoration(color: CvColors.scrim, shape: BoxShape.circle),
                  child: const Icon(Icons.play_arrow_rounded, color: CvColors.text1, size: CvSizes.iconLg),
                ),
              ),
            ]),
          ),
        ),
      ),
      const SizedBox(height: CvSpace.s2),
      Text('${m['title'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis,
          style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
      if ('${m['channel'] ?? ''}'.isNotEmpty)
        Text('${m['channel']}', maxLines: 1, overflow: TextOverflow.ellipsis,
            style: CvType.caption(f).copyWith(color: CvColors.text2)),
    ]);
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// FILE DE TÉLÉCHARGEMENT (contrat Y1) — tâches et petits outils
// ═══════════════════════════════════════════════════════════════════════════

/// Une tâche de GET /api/youtube/jobs.
class _YtJob {
  _YtJob(this.m);
  final Map<String, dynamic> m;

  String _str(String k) => '${m[k] ?? ''}'.trim();

  int get id => _ytInt(m['id']);
  String get kind => _str('kind') == 'clip' ? 'clip' : 'video';
  String get status => _str('status');
  int get pct => _ytInt(m['pct']).clamp(0, 100);
  String get phase => _str('phase');
  String get channel => _str('channel');
  String get quality => _str('quality');
  String get error => _str('error');
  int get position => _ytInt(m['position']);
  // Annulation demandée pendant le téléchargement : « en cours » jusqu'au prochain morceau.
  bool get cancelling => status == 'running' && phase.toLowerCase().startsWith('annul');
  String get url => _str('url');
  String get query => _str('query');
  String get result => _str('result');   // fichier obtenu (facultatif, hors contrat)
  double get started => _ytDouble(m['started']);
  double get finished => _ytDouble(m['finished']);
  bool get active => status == 'queued' || status == 'running';

  /// Relançable par /api/youtube/download (un clip passe par la musique : pas ici).
  bool get canRetry => kind == 'video' && (url.isNotEmpty || query.isNotEmpty);

  /// Titre lisible : tant que le serveur n'a que le lien collé, « Vidéo YouTube ».
  /// (Valeur renvoyée au serveur par « Réessayer » : le repli reste en français.)
  String get title => _titleOr(kind == 'clip' ? 'Clip musical' : 'Vidéo YouTube');

  /// Titre affiché : le libellé de repli suit la langue de l'interface.
  String get shownTitle => _titleOr(kind == 'clip' ? tr('Clip musical') : tr('Vidéo YouTube'));

  String _titleOr(String fallback) {
    final t = _str('title');
    if (t.isNotEmpty && !t.startsWith('http')) return t;
    final q = query;
    if (q.isNotEmpty && !q.startsWith('http')) return q;
    return fallback;
  }

  /// Miniature YouTube (d'après l'identifiant de la vidéo), '' si inconnue.
  String get thumb {
    final vid = _ytVideoId(url);
    return vid.isEmpty ? '' : 'https://i.ytimg.com/vi/$vid/mqdefault.jpg';
  }

  /// Pastille d'état : libellé (mis en capitales par CvStatusPill), tonalité, icône.
  (String, CvTone, IconData) get pill => switch (status) {
        'queued' => (position > 0 ? tr('En file · n° {n}', {'n': position}) : tr('En file'), CvTone.neutral,
            Icons.schedule_rounded),
        'running' => (pct > 0 ? tr('En cours · {pct} %', {'pct': pct}) : tr('En cours'), CvTone.accent,
            Icons.downloading_rounded),
        'done' => (quality.isNotEmpty ? tr('Terminé · {q}', {'q': _ytQuality(quality)}) : tr('Terminé'), CvTone.success,
            Icons.check_rounded),
        'error' => (tr('Échec'), CvTone.danger, Icons.error_outline_rounded),
        'cancelled' => (tr('Annulé'), CvTone.neutral, Icons.block_rounded),
        _ => (status.isEmpty ? tr('Inconnu') : status, CvTone.neutral, Icons.help_outline_rounded),
      };

  /// Détail de l'état (à côté de la pastille, dessous sur téléphone).
  String get detail => switch (status) {
        'queued' => position <= 1
            ? tr('Part dès qu’une place se libère')
            : trn(position - 1, '{n} téléchargement avant', '{n} téléchargements avant'),
        'running' => phase.isEmpty ? '' : '${phase[0].toUpperCase()}${phase.substring(1)}',
        'done' => kind == 'clip' ? tr('Clip ajouté à la musique') : tr('Dans tes vidéos, ci-dessous'),
        'error' => error.isNotEmpty ? error : tr('Le téléchargement a échoué'),
        'cancelled' => tr('Retiré de la file'),
        _ => '',
      };
}

int _ytInt(dynamic v) => v is num ? v.toInt() : (int.tryParse('${v ?? ''}') ?? 0);
double _ytDouble(dynamic v) => v is num ? v.toDouble() : (double.tryParse('${v ?? ''}') ?? 0);

/// « 2160p » → « 4K », « 4320p » → « 8K », sinon tel quel.
String _ytQuality(String q) => switch (q.toLowerCase()) {
      '2160p' => '4K',
      '4320p' => '8K',
      _ => q,
    };

final RegExp _ytIdRe = RegExp(r'(?:v=|youtu\.be/|/shorts/|/embed/|/live/)([A-Za-z0-9_-]{11})');

/// Identifiant (11 caractères) d'une vidéo YouTube dans un lien, '' sinon.
String _ytVideoId(String url) => _ytIdRe.firstMatch(url)?.group(1) ?? '';

/// Identifiant d'un résultat de recherche (sélection, « déjà ajoutée »).
String _ytRid(Map<String, dynamic> r) {
  final id = '${r['id'] ?? ''}';
  return id.isNotEmpty ? id : '${r['url'] ?? ''}';
}

/// Tâches d'une réponse (`jobs` de /api/youtube/channel-latest).
List<Map<String, dynamic>> _ytJobsOf(Map<String, dynamic> d) => <Map<String, dynamic>>[
      for (final m in (d['jobs'] is List ? d['jobs'] as List : const []).whereType<Map>())
        Map<String, dynamic>.from(m),
    ];

/// Message d'erreur d'une route YouTube : celui du serveur, sinon une phrase lisible.
String _ytError(YtResult r, {String? fallback}) {
  if (r.error.isNotEmpty) return r.error;
  if (r.status == 0) return tr('Serveur injoignable');
  if (r.unsupported) return tr('Fonction indisponible : le serveur doit être mis à jour');
  return tr('{msg} (erreur {code})', {'msg': fallback ?? tr('Le serveur a refusé la demande'), 'code': r.status});
}

/// Miniature YouTube (vidéo à télécharger, tâche de la file) ; icône sur fond uni sinon.
Widget _ytThumb(BuildContext context, String url, double w, {IconData icon = Icons.smart_display_outlined}) {
  final fallback = ColoredBox(
    color: CvColors.surface2,
    child: Center(child: Icon(icon, color: CvColors.text2, size: CvSizes.iconLg)),
  );
  if (url.isEmpty) return fallback;
  return CachedNetworkImage(
    imageUrl: url,
    fit: BoxFit.cover,
    memCacheWidth: decodeCap(context, w),
    placeholder: (c, u) => const ColoredBox(color: CvColors.surface2),
    errorWidget: (c, u, e) => fallback,
  );
}

/// Durée « 12:34 » / « 1:02:03 » ('' si inconnue).
String _ytDuration(int s) {
  if (s <= 0) return '';
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = (s % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$sec' : '$m:$sec';
}

/// Vues « 1,2 M de vues », « 850 k vues » ('' si inconnues) ; « 1.2M views » en anglais.
String _ytViews(int n) {
  if (n <= 0) return '';
  if (CvLang.isEn) {
    String decEn(double v) => v.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '');
    if (n >= 999950000) return '${decEn(n / 1e9)}B views';
    if (n >= 999500) return '${decEn(n / 1e6)}M views';
    if (n >= 1000) return '${(n / 1000).round()}K views';
    return n > 1 ? '$n views' : '1 view';
  }
  String dec(double v) => v.toStringAsFixed(1).replaceAll('.', CvLang.isEn ? '.' : ',').replaceAll(RegExp(r'[.,]0$'), '');
  // (seuils arrondis : 999 999 vues = « 1 M », pas « 1000 k »)
  if (n >= 999950000) return '${dec(n / 1e9)} Md de vues';
  if (n >= 999500) return '${dec(n / 1e6)} M de vues';
  if (n >= 1000) return '${(n / 1000).round()} k vues';
  return n > 1 ? '$n vues' : '1 vue';
}

/// Ce qui est écrit dans le champ de la feuille « + ».
enum _YtKind { empty, video, channel, text, notYoutube, otherYoutube }

final RegExp _ytHostRe = RegExp(
    r'^(?:https?://)?(?:[a-z0-9-]+\.)*(?:youtube\.com|youtu\.be|youtube-nocookie\.com)(?:[/?#:]|$)',
    caseSensitive: false);
final RegExp _ytChannelRe =
    RegExp(r'youtube\.com/(?:@[^/?#\s]+|channel/[^/?#\s]+|c/[^/?#\s]+|user/[^/?#\s]+)', caseSensitive: false);
final RegExp _ytUrlLikeRe =
    RegExp(r'^(?:[a-z][a-z0-9+.-]*://|www\.)|^[a-z0-9-]+(?:\.[a-z0-9-]+)+/', caseSensitive: false);

/// Lien de vidéo (watch, youtu.be, shorts, live) → vidéo ; lien de chaîne (@pseudo,
/// /channel/, /c/, /user/) ou « @pseudo » seul → chaîne ; autre lien → refusé ; texte →
/// nom de chaîne OU recherche (les deux sont proposés).
_YtKind _ytClassify(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return _YtKind.empty;
  if (RegExp(r'^@[^\s/?#]+$').hasMatch(s)) return _YtKind.channel;
  if (_ytHostRe.hasMatch(s)) {
    if (_ytVideoId(s).isNotEmpty) return _YtKind.video;
    if (_ytChannelRe.hasMatch(s)) return _YtKind.channel;
    return _YtKind.otherYoutube;
  }
  if (!s.contains(' ') && _ytUrlLikeRe.hasMatch(s)) return _YtKind.notYoutube;
  return _YtKind.text;
}

/// Lien collé sans « https:// » (« youtu.be/… », « www.youtube.com/… ») : le serveur l'exige.
String _ytWithScheme(String s) => RegExp(r'^https?://', caseSensitive: false).hasMatch(s) ? s : 'https://$s';

/// Chaîne à afficher : « @pseudo » d'un lien, nom d'un lien /c/ ou /user/, '' pour un lien
/// /channel/ (identifiant illisible), sinon le texte tel quel.
String _ytChannelLabel(String s) {
  final at = RegExp(r'youtube\.com/(@[^/?#\s]+)', caseSensitive: false).firstMatch(s);
  final named = RegExp(r'youtube\.com/(?:c|user)/([^/?#\s]+)', caseSensitive: false).firstMatch(s);
  final raw = at?.group(1) ?? named?.group(1);
  if (raw == null) return RegExp(r'youtube\.com/channel/', caseSensitive: false).hasMatch(s) ? '' : s;
  try {
    return Uri.decodeComponent(raw);
  } catch (_) {
    return raw;
  }
}

/// Nom de la chaîne TROUVÉE par le serveur (`channel.name`), sinon ce qui a été écrit.
String _ytChannelName(Map<String, dynamic> d, String typed) {
  final c = d['channel'];
  final n = c is Map ? '${c['name'] ?? ''}'.trim() : '';
  if (n.isNotEmpty) return n;
  final l = _ytChannelLabel(typed);
  return l.isEmpty ? tr('La chaîne') : l;
}

// ═══════════════════════════════════════════════════════════════════════════
// FEUILLE « + » : lien, chaîne ou recherche → file de téléchargement
// ═══════════════════════════════════════════════════════════════════════════

/// Feuille « Télécharger depuis YouTube » : UN champ (lien, chaîne ou recherche), l'action
/// qui correspond à ce qui est écrit, et les résultats de recherche à cocher (plusieurs
/// vidéos d'un coup, ou une par une avec « Télécharger » au bout de la ligne).
/// Télécommande : ↓ quitte le champ, OK coche / décoche une ligne, Retour ferme.
class _YtAddSheet extends StatefulWidget {
  const _YtAddSheet({
    required this.api,
    required this.parallel,
    required this.channelSupported,
    required this.onQueued,
    required this.onChannelUnsupported,
  });

  final Api api;
  final int parallel;
  final bool channelSupported;
  final Future<void> Function(List<Map<String, dynamic>> jobs, {String channel, int refused}) onQueued;
  final VoidCallback onChannelUnsupported;

  @override
  State<_YtAddSheet> createState() => _YtAddSheetState();
}

class _YtAddSheetState extends State<_YtAddSheet> {
  static const List<int> _counts = <int>[1, 3, 5, 10];

  final TextEditingController _ctrl = TextEditingController();
  final FocusNode _field = FocusNode(debugLabel: 'lien, chaîne ou recherche YouTube');
  final FocusNode _primary = FocusNode(debugLabel: 'action principale YouTube');
  final FocusNode _firstResult = FocusNode(debugLabel: 'premier résultat YouTube');
  _YtKind _kind = _YtKind.empty;
  int _count = 1;                 // dernières vidéos de la chaîne : 1, 3, 5 ou 10
  bool _busy = false;             // lien ou chaîne en cours d'envoi
  String? _error;                 // sous l'action : chaîne introuvable, lien refusé…
  late bool _channelOk = widget.channelSupported;
  // Recherche + sélection multiple
  bool _searching = false;
  String _searched = '';
  String? _searchError;
  List<Map<String, dynamic>> _results = const [];
  int _firstIdx = -1;                        // 1re ligne cochable (focus après la recherche)
  final Set<String> _selected = <String>{};
  final Set<String> _added = <String>{};     // déjà envoyées à la file depuis cette feuille
  final Set<String> _adding = <String>{};
  bool _batch = false;
  String? _batchError;

  @override
  void initState() {
    super.initState();
    _field.addListener(_onFieldFocus);
    _field.onKeyEvent = _onFieldKey;
    // Le champ prend la main tout de suite (clavier ouvert : on colle ou on écrit).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _field.requestFocus();
    });
  }

  @override
  void dispose() {
    _field.removeListener(_onFieldFocus);
    _ctrl.dispose();
    _field.dispose();
    _primary.dispose();
    _firstResult.dispose();
    super.dispose();
  }

  void _onFieldFocus() {
    if (mounted) setState(() {});   // bordure accent du champ
  }

  KeyEventResult _onFieldKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    // TV : ↓ quitte le champ vers les actions (sinon le curseur « mange » la touche).
    if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
      node.focusInDirection(TraversalDirection.down);
      return KeyEventResult.handled;
    }
    // TV : OK sur le champ (clavier refermé par Retour) → le clavier revient.
    if (e.logicalKey == LogicalKeyboardKey.select) {
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onChanged(String v) {
    setState(() {
      _kind = _ytClassify(v);
      _error = null;
    });
  }

  void _clear() {
    _ctrl.clear();
    setState(() {
      _kind = _YtKind.empty;
      _error = null;
    });
    _field.requestFocus();
  }

  /// Entrée / touche du clavier : un lien part tout de suite, un texte lance la recherche,
  /// une chaîne amène au choix du nombre de vidéos.
  void _submit() {
    switch (_kind) {
      case _YtKind.video:
        _downloadLink();
      case _YtKind.text:
        _search();
      case _YtKind.channel:
        if (_channelOk) {
          _primary.requestFocus();
        } else {
          _search();
        }
      case _YtKind.empty:
      case _YtKind.notYoutube:
      case _YtKind.otherYoutube:
        break;
    }
  }

  bool _selectable(Map<String, dynamic> r) => r['live'] != true && !_added.contains(_ytRid(r));

  // ── Actions ─────────────────────────────────────────────────────────────────
  Future<void> _downloadLink() async {
    final url = _ctrl.text.trim();
    if (_busy || url.isEmpty) return;
    final notify = widget.onQueued;
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await widget.api.youtubeDownload(url: _ytWithScheme(url));
    if (!r.ok) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = _ytError(r, fallback: tr('Téléchargement refusé'));
        });
      }
      return;
    }
    final job = r.data['job'];
    if (mounted) Navigator.of(context).pop();
    await notify([if (job is Map) Map<String, dynamic>.from(job)]);
  }

  /// Les N dernières vidéos de la chaîne (lien, @pseudo ou nom) ; le nom de la chaîne
  /// TROUVÉE est annoncé (toast) et figure sur chaque ligne de la file.
  Future<void> _channelLatest() async {
    final text = _ctrl.text.trim();
    if (_busy || text.length < 2) return;
    final notify = widget.onQueued;
    final unsupported = widget.onChannelUnsupported;
    setState(() {
      _busy = true;
      _error = null;
    });
    final channel = _kind == _YtKind.channel && _ytHostRe.hasMatch(text) ? _ytWithScheme(text) : text;
    final r = await widget.api.youtubeChannelLatest(channel, _count);
    // Vidéos refusées une à une par le serveur (`errors`, ex. trop de demandes en attente).
    final errs = r.data['errors'];
    final refused = r.ok && errs is List ? errs.length : 0;
    if (!mounted) {
      // Feuille déjà refermée : les vidéos sont quand même dans la file.
      if (r.ok) await notify(_ytJobsOf(r.data), channel: _ytChannelName(r.data, text), refused: refused);
      return;
    }
    if (r.unsupported) {
      unsupported();
      setState(() {
        _busy = false;
        _channelOk = false;
        _error = tr(
            'Ce serveur ne sait pas encore récupérer les dernières vidéos d’une chaîne (mise à jour nécessaire). Cherche la vidéo à la place.');
      });
      return;
    }
    if (!r.ok) {
      // Chaîne trouvée mais rien à prendre (`channel` fourni avec l'erreur) : on la nomme.
      final c = r.data['channel'];
      final found = c is Map ? '${c['name'] ?? ''}'.trim() : '';
      final why = _ytError(r, fallback: tr('Chaîne introuvable'));
      setState(() {
        _busy = false;
        _error = found.isEmpty ? why : tr('Chaîne trouvée : {found} — {why}', {'found': found, 'why': why});
      });
      return;
    }
    final jobs = _ytJobsOf(r.data);
    final name = _ytChannelName(r.data, text);
    if (jobs.isEmpty) {
      setState(() {
        _busy = false;
        _error = tr('Chaîne trouvée : {name} — aucune vidéo récente à télécharger (hors Shorts et directs).',
            {'name': name});
      });
      return;
    }
    Navigator.of(context).pop();
    await notify(jobs, channel: name, refused: refused);
  }

  Future<void> _search() async {
    final q = _ctrl.text.trim();
    if (q.length < 2 || _searching) return;
    setState(() {
      _searching = true;
      _searchError = null;
      _searched = q;
      _results = const [];
      _selected.clear();
      _batchError = null;
    });
    final r = await widget.api.youtubeSearch(q);
    if (!mounted) return;
    final list = <Map<String, dynamic>>[
      if (r.ok)
        for (final m in (r.data['results'] is List ? r.data['results'] as List : const []).whereType<Map>())
          if ('${m['url'] ?? ''}'.isNotEmpty) Map<String, dynamic>.from(m),
    ];
    setState(() {
      _searching = false;
      _results = list;
      _firstIdx = list.indexWhere(_selectable);
      _searchError = r.ok ? null : _ytError(r, fallback: tr('La recherche YouTube a échoué'));
    });
    // Le focus descend sur le premier résultat : le clavier se range, la liste se voit
    // (défilée jusqu'à lui : un focus donné par programme ne fait pas défiler seul).
    if (_firstIdx >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _firstResult.context;
        if (!mounted || c == null) return;
        _firstResult.requestFocus();
        Scrollable.ensureVisible(c,
            alignment: 0.3, duration: CvMotion.of(context, CvMotion.base), curve: CvMotion.standard);
      });
    }
  }

  void _toggle(Map<String, dynamic> r) {
    final id = _ytRid(r);
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
      _batchError = null;
    });
  }

  void _toggleAll() {
    final ids = <String>[for (final r in _results) if (_selectable(r)) _ytRid(r)];
    final all = ids.isNotEmpty && ids.every(_selected.contains);
    setState(() {
      if (all) {
        _selected.removeAll(ids);
      } else {
        _selected.addAll(ids);
      }
    });
  }

  /// Bouton « Télécharger » d'une ligne. Il reste focalisable quand la vidéo est en cours
  /// d'envoi ou déjà ajoutée (TV : le focus ne disparaît pas sous la télécommande).
  void _onRowDownload(Map<String, dynamic> r) {
    final id = _ytRid(r);
    if (_added.contains(id)) {
      CvToast.show(context, tr('Déjà dans la file de téléchargement'), icon: Icons.download_done_rounded);
      return;
    }
    if (_adding.contains(id) || _batch) return;
    _addOne(r);
  }

  /// « Télécharger » sur une ligne : cette vidéo seule, la feuille reste ouverte.
  Future<void> _addOne(Map<String, dynamic> r) async {
    final id = _ytRid(r);
    if (_adding.contains(id) || _added.contains(id)) return;
    final notify = widget.onQueued;
    setState(() => _adding.add(id));
    final res = await widget.api.youtubeDownload(
        url: '${r['url']}', title: '${r['title'] ?? ''}'.trim(), channel: '${r['channel'] ?? ''}'.trim());
    if (mounted) {
      setState(() {
        _adding.remove(id);
        if (res.ok) {
          _added.add(id);
          _selected.remove(id);
        }
      });
    }
    if (!res.ok) {
      if (mounted) {
        CvToast.show(context, _ytError(res, fallback: tr('Téléchargement refusé')), kind: CvToastKind.error);
      }
      return;
    }
    final job = res.data['job'];
    await notify([if (job is Map) Map<String, dynamic>.from(job)]);
  }

  /// Envoie chaque vidéo cochée à la file (une demande par vidéo) : le serveur en lance
  /// plusieurs en même temps et garde les autres en attente.
  Future<void> _addSelected() async {
    final todo = <Map<String, dynamic>>[
      for (final r in _results)
        if (_selected.contains(_ytRid(r)) && _selectable(r)) r,
    ];
    if (todo.isEmpty || _batch) return;
    final api = widget.api;
    final notify = widget.onQueued;
    setState(() {
      _batch = true;
      _batchError = null;
      _adding.addAll(todo.map(_ytRid));
    });
    final jobs = <Map<String, dynamic>>[];
    String? err;
    for (final r in todo) {
      final id = _ytRid(r);
      final res = await api.youtubeDownload(
          url: '${r['url']}', title: '${r['title'] ?? ''}'.trim(), channel: '${r['channel'] ?? ''}'.trim());
      if (res.ok) {
        final job = res.data['job'];
        if (job is Map) jobs.add(Map<String, dynamic>.from(job));
      } else {
        err ??= _ytError(res, fallback: tr('Téléchargement refusé'));
      }
      if (mounted) {
        setState(() {
          _adding.remove(id);
          if (res.ok) {
            _added.add(id);
            _selected.remove(id);
          }
        });
      }
      // Trop de demandes en attente pour ce compte : inutile d'insister.
      if (res.status == 429) break;
    }
    final refused = todo.length - jobs.length;
    if (mounted) {
      final why = err;
      setState(() {
        _batch = false;
        _adding.clear();
        if (why != null) {
          _batchError = trn(refused, '{n} vidéo non ajoutée : {why}', '{n} vidéos non ajoutées : {why}', {'why': why});
        }
      });
      if (why == null) Navigator.of(context).pop();
    }
    if (jobs.isNotEmpty) await notify(jobs);
  }

  // ── Interface ───────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    // Marge de l'anneau de focus (écart + anneau) : la liste défile et couperait sinon
    // l'anneau des éléments collés à ses bords.
    const ring = CvFocusStyle.ringGap + CvFocusStyle.ringWidth;
    final slivers = <Widget>[
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: ring),
          child: CvSearchField(
            controller: _ctrl,
            focusNode: _field,
            // (téléphone : libellé raccourci, sinon coupé dans la pilule)
            hint: f.isPhone ? tr('Lien YouTube, chaîne ou recherche') : tr('Lien YouTube, nom de chaîne ou recherche'),
            onChanged: _onChanged,
            onSubmitted: (_) => _submit(),
            onClear: _clear,
          ),
        ),
      ),
      SliverToBoxAdapter(child: _actions(f)),
      ..._resultSlivers(f),
    ];
    final scroll = CustomScrollView(
      shrinkWrap: f.isPhone,
      slivers: [
        for (final s in slivers) SliverPadding(padding: const EdgeInsets.symmetric(horizontal: ring), sliver: s),
        const SliverToBoxAdapter(child: SizedBox(height: CvSpace.s4)),
      ],
    );
    // Téléphone : la feuille prend la hauteur de son contenu ; tablette / TV : panneau
    // pleine hauteur, « Télécharger la sélection » collé en bas.
    return CvKeyboardInset(
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (f.isPhone) Flexible(child: scroll) else Expanded(child: scroll),
        if (_results.isNotEmpty) _selectionBar(f),
      ]),
    );
  }

  /// Bloc sous le champ : ce qu'on peut faire avec ce qui est écrit.
  Widget _actions(CvFormat f) {
    final text = _ctrl.text.trim();
    final items = <Widget>[];
    switch (_kind) {
      case _YtKind.empty:
        items.add(_help(f));
      case _YtKind.video:
        items
          ..add(_videoPreview(f, text))
          ..add(const SizedBox(height: CvSpace.s4))
          ..add(CvButton.accent(
            label: tr('Télécharger'),
            icon: Icons.download_rounded,
            expand: true,
            loading: _busy,
            focusNode: _primary,
            onPressed: _downloadLink,
          ))
          ..add(_note(f, tr('Meilleure qualité disponible (définition, images par seconde), en MP4.')));
      case _YtKind.channel:
        if (_channelOk) {
          items.add(_channelBlock(f, text));
        } else {
          items.add(_searchButton(f, text, primary: true));
          if (_error == null) {
            items.add(_note(f,
                tr('Les dernières vidéos d’une chaîne demandent une mise à jour du serveur : cherche la vidéo à la place.')));
          }
        }
      case _YtKind.text:
        if (_channelOk) {
          items
            ..add(_channelBlock(f, text))
            ..add(_orDivider(f));
        }
        items.add(_searchButton(f, text, primary: !_channelOk));
      case _YtKind.notYoutube:
        items.add(_note(f, tr('Ce lien n’est pas un lien YouTube (youtube.com ou youtu.be).'), error: true));
      case _YtKind.otherYoutube:
        items.add(_note(f, tr('Colle le lien d’une vidéo ou d’une chaîne YouTube (les playlists ne sont pas prises en charge).'),
            error: true));
    }
    final err = _error;
    if (err != null) items.add(_note(f, err, error: true));
    return Padding(
      padding: const EdgeInsets.only(top: CvSpace.s4),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: items),
    );
  }

  Widget _help(CvFormat f) {
    Widget line(IconData icon, String title, String sub) => Padding(
          padding: const EdgeInsets.symmetric(vertical: CvSpace.s2),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: CvSizes.iconMd, color: CvColors.text2),
            const SizedBox(width: CvSpace.s3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(title, style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text1)),
                Text(sub, style: CvType.caption(f).copyWith(color: CvColors.text2)),
              ]),
            ),
          ]),
        );
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      line(Icons.link_rounded, tr('Un lien de vidéo'),
          tr('Téléchargée en meilleure qualité (définition, images par seconde).')),
      line(Icons.alternate_email_rounded, tr('Une chaîne : lien, @pseudo ou nom'),
          tr('Ses dernières vidéos : 1, 3, 5 ou 10 d’un coup.')),
      line(Icons.search_rounded, tr('Une recherche'), tr('Coche une ou plusieurs vidéos dans les résultats.')),
      _note(
          f,
          tr('Jusqu’à {n} téléchargements en même temps ; les suivants attendent leur tour et partent tout seuls.',
              {'n': widget.parallel}),
          icon: Icons.bolt_rounded),
    ]);
  }

  Widget _videoPreview(CvFormat f, String url) {
    final vid = _ytVideoId(url);
    final w = f.isTv ? 160.0 : 128.0;
    return Row(children: [
      SizedBox(
        width: w,
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: CvRadius.brSm,
            child: _ytThumb(context, vid.isEmpty ? '' : 'https://i.ytimg.com/vi/$vid/mqdefault.jpg', w),
          ),
        ),
      ),
      const SizedBox(width: CvSpace.s3),
      Expanded(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(url.contains('/shorts/') ? tr('Short YouTube') : tr('Vidéo YouTube'), style: CvType.title(f)),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(url, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: CvType.caption(f).copyWith(color: CvColors.text2)),
          ),
        ]),
      ),
    ]);
  }

  /// Dernières vidéos d'une chaîne : combien (1, 3, 5, 10) puis « Télécharger ».
  Widget _channelBlock(CvFormat f, String text) {
    final who = _kind == _YtKind.channel ? _ytChannelLabel(text) : text;
    final label = _count == 1 ? tr('Télécharger la dernière vidéo') : tr('Télécharger les {n} dernières', {'n': _count});
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        const Icon(Icons.subscriptions_outlined, size: CvSizes.iconMd, color: CvColors.text2),
        const SizedBox(width: CvSpace.s2),
        Expanded(
          child: Text(who.isEmpty ? tr('Dernières vidéos de cette chaîne') : tr('Dernières vidéos de « {who} »', {'who': who}),
              maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
        ),
      ]),
      Padding(
        padding: const EdgeInsets.only(top: CvSpace.s1),
        child: Text(tr('Les plus récentes de la chaîne (hors Shorts et directs), en qualité maximale.'),
            style: CvType.caption(f).copyWith(color: CvColors.text2)),
      ),
      Padding(
        padding: const EdgeInsets.only(top: CvSpace.s3, bottom: CvSpace.s1),
        child: Text(tr('Combien de vidéos ?'), style: CvType.caption(f).copyWith(color: CvColors.text2)),
      ),
      CvSegmented<int>(
        segments: [for (final n in _counts) CvSegment<int>(n, '$n')],
        selected: _count,
        onChanged: _busy ? null : (n) => setState(() => _count = n),
      ),
      const SizedBox(height: CvSpace.s3),
      CvButton.accent(
        label: label,
        icon: Icons.download_rounded,
        expand: true,
        loading: _busy,
        focusNode: _primary,
        disabledReason: tr('Écris au moins 2 lettres'),
        onPressed: text.length < 2 ? null : _channelLatest,
      ),
    ]);
  }

  Widget _orDivider(CvFormat f) => Padding(
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s4),
        child: Row(children: [
          const Expanded(child: Divider(height: 1, thickness: 1, color: CvColors.stroke1)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: CvSpace.s3),
            child: Text(tr('ou'), style: CvType.caption(f).copyWith(color: CvColors.text2)),
          ),
          const Expanded(child: Divider(height: 1, thickness: 1, color: CvColors.stroke1)),
        ]),
      );

  Widget _searchButton(CvFormat f, String text, {bool primary = false}) {
    final q = text.length > 32 ? '${text.substring(0, 31)}…' : text;
    final label = tr('Chercher « {q} » sur YouTube', {'q': q});
    final VoidCallback? go = text.length < 2 ? null : _search;
    return primary
        ? CvButton.accent(label: label, icon: Icons.search_rounded, expand: true, loading: _searching,
            focusNode: _primary, disabledReason: tr('Écris au moins 2 lettres'), onPressed: go)
        : CvButton.secondary(label: label, icon: Icons.search_rounded, expand: true, loading: _searching,
            disabledReason: tr('Écris au moins 2 lettres'), onPressed: go);
  }

  Widget _note(CvFormat f, String text, {bool error = false, IconData? icon}) => Semantics(
        liveRegion: error,
        child: Padding(
          padding: const EdgeInsets.only(top: CvSpace.s2),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon ?? (error ? Icons.error_outline_rounded : Icons.info_outline_rounded),
                size: CvSizes.iconSm, color: error ? CvColors.danger : CvColors.text2),
            const SizedBox(width: CvSpace.s2),
            Expanded(
              child: Text(text, style: CvType.caption(f).copyWith(color: error ? CvColors.danger : CvColors.text2)),
            ),
          ]),
        ),
      );

  List<Widget> _resultSlivers(CvFormat f) {
    if (!_searching && _searched.isEmpty) return const <Widget>[];
    final selectable = <String>[for (final r in _results) if (_selectable(r)) _ytRid(r)];
    final allOn = selectable.isNotEmpty && selectable.every(_selected.contains);
    final thumbW = _YtResultRow.thumbWidth(f);
    final n = _results.length;
    return <Widget>[
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: CvSpace.s6, bottom: CvSpace.s2),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(tr('Résultats'), style: CvType.title(f)),
                Text(
                  _searching
                      ? tr('Recherche de « {q} »…', {'q': _searched})
                      : trn(n, '« {q} » · {n} vidéo', '« {q} » · {n} vidéos', {'q': _searched}),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(color: CvColors.text2),
                ),
              ]),
            ),
            if (!_searching && selectable.length > 1)
              CvButton.ghost(
                label: allOn ? tr('Tout décocher') : tr('Tout cocher'),
                icon: allOn ? Icons.remove_done_rounded : Icons.done_all_rounded,
                size: CvButtonSize.sm,
                onPressed: _toggleAll,
              ),
          ]),
        ),
      ),
      if (_searching)
        SliverToBoxAdapter(
          child: CvSkeletonList(rows: 4, leading: thumbW, rowHeight: thumbW * 9 / 16 + CvSpace.s4),
        )
      else if (_searchError != null)
        SliverToBoxAdapter(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            _note(f, _searchError ?? '', error: true),
            const SizedBox(height: CvSpace.s3),
            CvButton.secondary(
                label: tr('Réessayer'), icon: Icons.refresh_rounded, size: CvButtonSize.sm, onPressed: _search),
          ]),
        )
      else if (_results.isEmpty)
        SliverToBoxAdapter(child: _note(f, tr('Aucune vidéo trouvée pour « {q} ».', {'q': _searched})))
      else
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (c, i) {
              final r = _results[i];
              final id = _ytRid(r);
              final live = r['live'] == true;
              final added = _added.contains(id);
              final adding = _adding.contains(id);
              return _YtResultRow(
                r: r,
                selected: _selected.contains(id),
                added: added,
                adding: adding,
                focusNode: i == _firstIdx ? _firstResult : null,
                onToggle: live || added ? null : () => _toggle(r),
                onDownload: live ? null : () => _onRowDownload(r),
              );
            },
            childCount: n,
          ),
        ),
    ];
  }

  /// « Télécharger la sélection (N) », collé sous la liste.
  Widget _selectionBar(CvFormat f) {
    final n = _selected.length;
    final err = _batchError;
    return Padding(
      padding: EdgeInsets.only(top: CvSpace.s2, bottom: f.isPhone ? CvSpace.s4 : CvSpace.padInner(f)),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (err != null) ...[_note(f, err, error: true), const SizedBox(height: CvSpace.s2)],
        CvButton.accent(
          label: tr('Télécharger la sélection ({n})', {'n': n}),
          icon: Icons.download_rounded,
          expand: true,
          loading: _batch,
          disabledReason: tr('Coche les vidéos à télécharger'),
          onPressed: n == 0 ? null : _addSelected,
        ),
      ]),
    );
  }
}

/// Ligne d'un résultat : vignette (coche, durée), titre, chaîne · vues, et « Télécharger »
/// au bout. Toute la ligne coche / décoche (OK de la télécommande) ; règle « ligne » du
/// focus (surface-3 + barre blanche à gauche ; TV : inversion blanche).
class _YtResultRow extends StatelessWidget {
  const _YtResultRow({
    required this.r,
    required this.selected,
    required this.added,
    required this.adding,
    this.focusNode,
    this.onToggle,
    this.onDownload,
  });

  final Map<String, dynamic> r;
  final bool selected, added, adding;
  final FocusNode? focusNode;
  final VoidCallback? onToggle, onDownload;

  static double thumbWidth(CvFormat f) => f.isTv ? 112 : (f.isTablet ? 120 : 96);

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final live = r['live'] == true;
    final title = '${r['title'] ?? ''}'.trim();
    final dur = _ytDuration(_ytInt(r['duration']));
    final meta = <String>['${r['channel'] ?? ''}'.trim(), _ytViews(_ytInt(r['views']))]
        .where((s) => s.isNotEmpty)
        .join(' · ');
    final w = thumbWidth(f);
    final state = added
        ? tr('déjà dans la file')
        : (live ? tr('en direct, impossible à télécharger') : (selected ? tr('cochée') : tr('non cochée')));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(children: [
        Expanded(
          child: CvFocusable(
            onTap: onToggle,
            focusNode: focusNode,
            radius: CvRadius.md,
            focusScale: 1.0,
            showRing: false,
            halo: false,
            semanticLabel: '${title.isEmpty ? tr('Vidéo YouTube') : title}, $state',
            builder: (context, focused) {
              final inv = f.isTv && focused;
              final white = inv || (selected && !f.isTv);
              final fg = white ? CvColors.ctaInk : CvColors.text1;
              final fg2 = white ? CvColors.ctaInk : CvColors.text2;
              final bg = white
                  ? CvColors.cta
                  : (focused ? CvColors.surface3 : (selected ? CvColors.accentSoft : Colors.transparent));
              final body = AnimatedContainer(
                duration: CvMotion.of(context, CvMotion.fast),
                curve: CvMotion.standard,
                padding: const EdgeInsets.all(CvSpace.s2),
                decoration: BoxDecoration(color: bg, borderRadius: CvRadius.brMd),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    width: w,
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: ClipRRect(
                        borderRadius: CvRadius.brSm,
                        child: Stack(fit: StackFit.expand, children: [
                          _ytThumb(context, '${r['thumb'] ?? ''}', w),
                          if (!live) Positioned(left: CvSpace.s1, top: CvSpace.s1, child: _check()),
                          if (live)
                            const Positioned(
                                right: CvSpace.s1, bottom: CvSpace.s1, child: CvBadge(kind: CvBadgeKind.live))
                          else if (dur.isNotEmpty)
                            Positioned(
                                right: CvSpace.s1,
                                bottom: CvSpace.s1,
                                child: CvBadge(kind: CvBadgeKind.tech, label: dur)),
                        ]),
                      ),
                    ),
                  ),
                  const SizedBox(width: CvSpace.s3),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text(title.isEmpty ? tr('Vidéo YouTube') : title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: CvType.bodySm(f).copyWith(
                              fontWeight: FontWeight.w600, color: selected && !inv ? CvColors.accent : fg)),
                      if (meta.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: CvType.caption(f).copyWith(color: fg2)),
                        ),
                      if (added || live)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(added ? tr('Dans la file de téléchargement') : tr('Direct : impossible à télécharger'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: CvType.caption(f).copyWith(
                                  color: inv ? CvColors.ctaInk : (added ? CvColors.success : CvColors.text2))),
                        ),
                    ]),
                  ),
                ]),
              );
              if (!focused || inv) return body;
              return Stack(children: [
                body,
                Positioned(
                  left: 0,
                  top: CvSpace.s2,
                  bottom: CvSpace.s2,
                  child: Container(
                    width: CvShadows.focusRingWidth,
                    decoration: const BoxDecoration(color: CvColors.focusRing, borderRadius: CvRadius.brXs),
                  ),
                ),
              ]);
            },
          ),
        ),
        const SizedBox(width: CvSpace.s1),
        // Toujours le MÊME bouton (sablier pendant l'envoi) : il garde le focus.
        CvIconButton(
          icon: adding
              ? Icons.hourglass_top_rounded
              : (added ? Icons.download_done_rounded : Icons.download_rounded),
          tooltip: live
              ? tr('Direct : impossible à télécharger')
              : (added ? tr('Déjà dans la file') : (adding ? tr('Ajout à la file…') : tr('Télécharger cette vidéo'))),
          round: false,
          toggled: added || adding,
          toggledColor: added ? CvColors.success : CvColors.accent,
          onPressed: onDownload,
        ),
      ]),
    );
  }

  /// Coche posée sur la vignette : vide (non cochée), accent (cochée), verte (ajoutée).
  Widget _check() {
    final on = selected || added;
    return Container(
      width: CvSizes.iconLg,
      height: CvSizes.iconLg,
      decoration: BoxDecoration(
        color: on ? (added ? CvColors.success : CvColors.accent) : CvColors.scrim,
        shape: BoxShape.circle,
        border: on ? null : Border.all(color: CvColors.text1, width: 2),
      ),
      child: on
          ? Icon(Icons.check_rounded, size: CvSizes.iconSm, color: added ? CvColors.watchedInk : CvColors.accentInk)
          : null,
    );
  }
}
