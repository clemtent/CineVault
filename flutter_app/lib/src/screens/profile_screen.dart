import 'dart:async';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../i18n.dart';
import '../design/cv_sections.dart';
import '../profile_data.dart';
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'bilan_screen.dart';
import 'main_shell.dart' show shellBottomInset;
import 'profile_sections.dart';
import 'tv_guide_screen.dart';
import 'live_tv_screen.dart';
import 'requests_screen.dart';
import 'suggestions_screen.dart';
import 'scan_screen.dart';
import 'wrapped_screen.dart';
import 'globe_screen.dart';
import 'downloads_screen.dart';
import 'community_screen.dart';
import 'settings_screen.dart';
import 'favorites_screen.dart';
import 'watched_screen.dart';
import 'youtube_screen.dart';
import 'music_screen.dart';
import 'viewing_calendar_screen.dart';

/// Une entrée du Profil : icône MONOCHROME, titre, sous-titre, écran ouvert.
class _Entry {
  const _Entry(this.icon, this.title, this.subtitle, this.builder);
  final IconData icon;
  final String title;
  final String subtitle;
  final WidgetBuilder builder;
}

/// MON PROFIL (contrat H1) — en-tête à fond d'ambiance (le dernier titre regardé), avatar
/// à anneau accent, nom, @pseudo, « membre depuis / actif il y a… », actions Mon bilan et
/// Historique ; bandeau chiffré (films, épisodes, séries, heures) et faits marquants ;
/// HISTORIQUE daté groupé par jour (« Aujourd'hui », « Hier », « Lundi 22 sept. »), séries
/// avec progression, films vus dédoublonnés (×N), genres ; puis « Mon espace » : Ma
/// bibliothèque · Regarder · Mes stats · Communauté · Réglages (téléphone : lignes ;
/// tablette : 2 colonnes ; TV : 3 colonnes de tuiles focalisables).
/// Un « Marquer comme vu » (n'importe où dans l'app) recharge l'historique : il apparaît
/// aussitôt, daté, avec la pastille « Marqué vu ». La déconnexion vit dans Paramètres › Compte.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});
  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  ProfileBundle? _bundle;
  bool _loading = true;
  bool _failed = false;
  bool _uploading = false;
  bool _admin = false;
  int _seq = 0;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _load();
    WatchHistory.revision.addListener(_onHistoryChanged);
  }

  @override
  void dispose() {
    WatchHistory.revision.removeListener(_onHistoryChanged);
    _debounce?.cancel();
    super.dispose();
  }

  // Plusieurs marquages d'affilée (une saison cochée) = UN rechargement.
  void _onHistoryChanged() {
    _debounce?.cancel();
    _debounce = Timer(CvMotion.hero, _load);
  }

  Future<void> _load() async {
    final app = context.read<AppState>();
    final api = app.api;
    if (api == null) return;
    // Droit admin : celui de /api/auth/me déjà lu au démarrage (AppState) en attendant la
    // vérification ; un échec réseau de la vérification (false NON mis en cache) ne
    // retire plus la pastille « Admin ».
    _admin = CvAdmin.cached(api) ?? app.isAdmin;
    CvAdmin.check(api).then((a) {
      if (mounted && a != _admin && (a || CvAdmin.cached(api) != null)) setState(() => _admin = a);
    });
    final seq = ++_seq;
    setState(() { _loading = true; _failed = false; });
    final b = await ProfileRepo.load(api);
    if (!mounted || seq != _seq) return;
    // Échec réseau : on GARDE le profil déjà affiché (jamais d'écran vidé par un hoquet).
    setState(() { _bundle = b ?? _bundle; _failed = b == null; _loading = false; });
  }

  Future<void> _changeAvatar() async {
    final app = context.read<AppState>();
    try {
      final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 85, maxWidth: 800);
      if (picked == null) return;
      setState(() => _uploading = true);
      final ok = await app.changeAvatar(picked.path);
      if (!mounted) return;
      setState(() => _uploading = false);
      CvToast.show(context, ok ? tr('Photo de profil mise à jour') : tr("La photo n'a pas pu être envoyée"),
          kind: ok ? CvToastKind.success : CvToastKind.error);
    } catch (_) {
      if (mounted) setState(() => _uploading = false);
    }
  }

  List<(String, List<_Entry>)> _sections() {
    final app = context.read<AppState>();
    return [
        (tr('Ma bibliothèque'), [
          _Entry(Icons.bookmark_rounded, tr('Ma liste'), tr('Tes films favoris'), (_) => const FavoritesScreen()),
          _Entry(Icons.check_circle_outline_rounded, tr('Déjà vu'), tr('Les films et séries que tu as vus'), (_) => const WatchedScreen()),
          _Entry(Icons.history_rounded, tr('Mon historique'), tr('Chaque film, chaque épisode, daté'), (_) => const HistoryScreen()),
          _Entry(Icons.download_for_offline_outlined, tr('Téléchargements'), tr('À regarder et écouter hors ligne'), (_) => const DownloadsScreen()),
          if (app.hasLibrary('series'))
            _Entry(Icons.event_note_outlined, tr('Mon calendrier'), tr('Épisodes des séries suivies et réponses aux demandes'),
                (_) => const ViewingCalendarScreen()),
        ]),
        (tr('Regarder'), [
          _Entry(Icons.view_timeline_outlined, tr('Guide TV'), tr('Toutes tes chaînes, façon vraie télé'), (_) => const TvGuideScreen()),
          _Entry(Icons.live_tv_rounded, tr('TV en direct'), tr('Chaînes d\'info en direct'), (_) => const LiveTvScreen()),
          if (app.hasLibrary('youtube'))
            _Entry(Icons.smart_display_outlined, app.libraryLabel('youtube', 'YouTube'), tr('Vidéos téléchargées'), (_) => const YoutubeScreen()),
          if (app.hasLibrary('clips'))
            _Entry(Icons.music_video_outlined, app.libraryLabel('clips', tr('Clips vidéo')), tr('Tes clips musicaux'), (_) => const MusicScreen(initialTab: 3)),
        ]),
        (tr('Mes stats'), [
          _Entry(Icons.bar_chart_rounded, tr('Mon bilan'), tr('Semaine, mois, année : heures, titres, records'), (_) => const BilanScreen()),
          _Entry(Icons.auto_awesome_outlined, 'CinéVault Wrapped', tr('Ta rétro de l\'année en story'), (_) => const WrappedScreen()),
          _Entry(Icons.public_rounded, tr('Cinéma mondial'), tr('Ta planète des pays vus'), (_) => const GlobeScreen()),
        ]),
        (tr('Communauté'), [
          _Entry(Icons.add_circle_outline_rounded, tr('Demander un film'), tr('Recherche et suivi de tes demandes'), (_) => const RequestsScreen()),
          _Entry(Icons.lightbulb_outline_rounded, tr('Boîte à idées'),
              _admin ? tr('Voir et gérer les suggestions') : tr('Suggère une amélioration'), (_) => const SuggestionsScreen()),
          _Entry(Icons.groups_outlined, tr('Communauté'), tr('Les autres membres et ce qu\'ils regardent'), (_) => const CommunityScreen()),
          _Entry(Icons.document_scanner_outlined, tr('Scan de pochette'), tr('Scanne une jaquette DVD ou Blu-ray'), (_) => const ScanScreen()),
        ]),
        (tr('Réglages'), [
          _Entry(Icons.settings_outlined, tr('Paramètres'), tr('Compte, lecture, affichage, confidentialité'), (_) => const SettingsScreen()),
        ]),
      ];
  }

  void _open(_Entry e) => Navigator.of(context).push(MaterialPageRoute(builder: e.builder));

  void _push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final f = CvTokens.of(context).format;
    final u = app.user;
    final b = _bundle;
    final name = (b?.displayName.isNotEmpty ?? false) ? b!.displayName : (u?.displayName ?? '');
    final username = (b?.username.isNotEmpty ?? false) ? b!.username : (u?.username ?? '');
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: LayoutBuilder(builder: (context, c) {
        final pad = CvPage.hPad(context, c.maxWidth, f.isPhone ? null : 1100);
        final cols = f.isTv ? 3 : (f.isTablet ? 2 : 1);
        return CustomScrollView(slivers: [
          SliverToBoxAdapter(
            child: ProfileHero(
              name: name,
              username: username,
              avatarUrl: app.avatarFullUrl,
              coverUrl: profileCoverUrl(app.api, b),
              subtitle: profileSubtitle(b),
              bio: b?.bio ?? '',
              admin: _admin,
              // Choisir une photo n'a pas de sens à la télécommande.
              onAvatarTap: f.isTv ? null : _changeAvatar,
              uploading: _uploading,
              actions: [
                CvButton.secondary(
                  label: tr('Mon bilan'),
                  icon: Icons.insights_rounded,
                  size: f.isPhone ? CvButtonSize.sm : CvButtonSize.md,
                  onPressed: () => _push(const BilanScreen()),
                ),
                CvButton.ghost(
                  label: tr('Historique'),
                  icon: Icons.history_rounded,
                  size: f.isPhone ? CvButtonSize.sm : CvButtonSize.md,
                  onPressed: () => _push(const HistoryScreen()),
                ),
              ],
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, CvSpace.s5, pad, 0),
            sliver: SliverToBoxAdapter(
              child: (_failed && b == null) ? const SizedBox.shrink() : ProfileStatsStrip(bundle: b),
            ),
          ),
          ...profileActivitySlivers(
            context,
            bundle: b,
            loading: _loading,
            failed: _failed,
            onRetry: _load,
            pad: pad,
            width: c.maxWidth,
            name: name,
            historyPreview: 6,
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, CvSpace.s2, pad, 0),
            sliver: SliverToBoxAdapter(child: CvSectionTitle(tr('Mon espace'))),
          ),
          for (final (title, entries) in _sections())
            SliverPadding(
              padding: EdgeInsets.fromLTRB(pad, 0, pad, 0),
              sliver: SliverToBoxAdapter(
                child: cols == 1
                    ? Padding(
                        padding: const EdgeInsets.only(bottom: CvSpace.s4),
                        child: CvGroupCard(title: title, margin: EdgeInsets.zero, children: [
                          for (final e in entries)
                            CvSettingTile(icon: e.icon, title: e.title, subtitle: e.subtitle, onTap: () => _open(e)),
                        ]),
                      )
                    : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        CvSectionTitle(title, padding: const EdgeInsets.only(top: CvSpace.s3, bottom: CvSpace.s3)),
                        _grid(entries, cols, f),
                      ]),
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(height: shellBottomInset(context) + CvSpace.s6)),
        ]);
      }),
    );
  }

  // ── Grille de tuiles (tablette 2 colonnes, TV 3 colonnes) ─────────────────────
  Widget _grid(List<_Entry> entries, int cols, CvFormat f) {
    final gap = CvSpace.cardGap(f);
    final h = f.isTv ? 96.0 : 72.0;
    return LayoutBuilder(builder: (context, c) {
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(spacing: gap, runSpacing: gap, children: [
        for (final e in entries)
          SizedBox(width: w, height: h, child: _tile(e, f)),
      ]);
    });
  }

  Widget _tile(_Entry e, CvFormat f) => CvFocusable(
        onTap: () => _open(e),
        radius: CvRadius.lg,
        focusScale: CvFocusStyle.controlScaleFor(context),
        semanticLabel: e.title,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: CvSpace.padInner(f)),
          decoration: BoxDecoration(
            color: CvColors.surface1,
            borderRadius: CvRadius.brLg,
            border: Border.all(color: CvColors.stroke1),
          ),
          child: Row(children: [
            Container(
              width: f.isTv ? 52 : 40,
              height: f.isTv ? 52 : 40,
              decoration: const BoxDecoration(color: CvColors.surface2, borderRadius: CvRadius.brMd),
              alignment: Alignment.center,
              // Pastille MONOCHROME (§6.18) : le cyan reste réservé à l'état d'interaction.
              child: Icon(e.icon, size: f.isTv ? CvSizes.iconXl : CvSizes.iconLg, color: CvColors.text2),
            ),
            const SizedBox(width: CvSpace.s3),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.title(f)),
                const SizedBox(height: 2),
                Text(e.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: CvType.caption(f).copyWith(color: CvColors.text2)),
              ]),
            ),
          ]),
        ),
      );
}
