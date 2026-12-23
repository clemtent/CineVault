import '../i18n.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../theme.dart' show PerfMode, kAppVersion, decodeCap;
import 'admin_scan_screen.dart';
import 'downloads_screen.dart';
import 'library_health_screen.dart';
import 'machine_room_screen.dart';
import 'wake_alarm.dart';
import 'music_duplicates_screen.dart';
import 'segments_status_screen.dart';
import 'logs_screen.dart';
import 'screensaver.dart';
import '../music_controller.dart';
import '../radio.dart';
import '../tv_launcher_resume.dart';
import 'tv_pairing_screen.dart';

/// PARAMÈTRES (DESIGN_SYSTEM §6.18) — les PRÉFÉRENCES d'abord (Compte, Lecture,
/// Musique, Affichage, Confidentialité), puis « Administration » réservée aux comptes
/// admin (droit lu sur le SERVEUR : `is_admin`, jamais un nom écrit en dur), puis
/// « À propos ». Groupes CvGroupCard + lignes CvSettingTile, largeur de lecture bornée.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final Api _api;
  Map<String, dynamic> _sys = {};
  Map<String, dynamic> _storage = {};
  Map<String, dynamic> _lib = {};
  bool _admin = false;           // droit admin (serveur)
  bool _diagLoaded = false;
  bool _share = true;            // « Partager mon activité » (Qui regarde quoi)
  bool _sleepDetect = true;      // pause auto si endormissement (le soir)
  bool _screensaver = true;      // écran de veille (TV/tablette)
  int _ssDelay = 5;              // délai d'inactivité avant la veille (min)
  bool _musicScreensaver = true;
  int _musicSsDelay = 2;
  bool _radioScreensaver = true;
  bool _tvTrailers = true, _detailMusic = true;
  int _radioSsDelay = 2;
  bool _surface4k = true;        // TV : « Vraie 4K » (sortie vidéo directe du lecteur)
  String _autoSubs = 'off';      // sous-titres automatiques : off (défaut) | smart | always
  String _audioLang = 'fr';      // langue audio par défaut du COMPTE (le serveur l'applique ; français par défaut)
  bool _musicScanning = false;   // scan de la bibliothèque musique en cours
  bool _uploading = false;       // envoi de la photo de profil
  bool _noticeBusy = false;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _admin = CvAdmin.cached(_api) ?? false;
    CvAdmin.check(_api).then((a) {
      if (!mounted) return;
      setState(() => _admin = a);
      if (a) _loadDiagnostics();
    });
    WakeAlarm.load().then((_) { if (mounted) setState(() {}); });
    _api.playbackAudioLanguage().then((v) { if (mounted && v != null) setState(() => _audioLang = v); });
    _api.getShareWatching().then((v) { if (mounted) setState(() => _share = v); });
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        _sleepDetect = p.getBool('cv_sleep_detect') ?? true;
        _screensaver = p.getBool('cv_screensaver') ?? true;
        _ssDelay = p.getInt('cv_screensaver_delay_min') ?? 5;
        _musicScreensaver = p.getBool('cv_screensaver_music') ?? true;
        _musicSsDelay = p.getInt('cv_screensaver_music_delay_min') ?? 2;
        _radioScreensaver = p.getBool('cv_screensaver_radio') ?? true;
        _radioSsDelay = p.getInt('cv_screensaver_radio_delay_min') ?? 2;
        _surface4k = p.getBool('cv_video_surface_4k') ?? true;
        _tvTrailers = p.getBool('cv_tv_trailer_autoplay') ?? true;
        _detailMusic = p.getBool('cv_bo_autoplay') ?? true;
        final m = p.getString('cv_auto_subs3');
        _autoSubs = (m == 'smart' || m == 'always') ? m! : 'off';
      });
    });
  }

  // Diagnostic serveur (système, disques, bibliothèque) : chargé pour les admins seulement.
  Future<void> _loadDiagnostics() async {
    try {
      final r = await Future.wait([_api.system(), _api.storage(), _api.libraryStats()]);
      if (!mounted) return;
      setState(() { _sys = r[0]; _storage = r[1]; _lib = r[2]; _diagLoaded = true; });
    } catch (_) {
      if (mounted) setState(() => _diagLoaded = true);
    }
  }

  // Même réglage que le menu Sous-titres du lecteur (clé cv_auto_subs3, anciennes clés
  // tenues à jour pour une version précédente de l'app).
  Future<void> _setAutoSubs(String m) async {
    setState(() => _autoSubs = m);
    final p = await SharedPreferences.getInstance();
    await p.setString('cv_auto_subs3', m);
    await p.setString('cv_auto_subs2', m);
    await p.setBool('cv_auto_subs', m == 'always');
  }

  // Getter (et non constante) : les libellés suivent la langue de l'interface.
  static List<(String, String)> get _audioLangs => <(String, String)>[
    ('fr', tr('Français')), ('en', 'English'), ('es', 'Español'), ('de', 'Deutsch'), ('it', 'Italiano'),
    ('pt', 'Português'), ('ja', tr('日本語 (japonais)')), ('ko', tr('한국어 (coréen)')), ('orig', tr('Langue d’origine (1re piste)')),
  ];

  String get _audioLangLabel => _audioLangs.firstWhere((l) => l.$1 == _audioLang, orElse: () => _audioLangs.first).$2;

  // Langue par défaut de l'audio : enregistrée sur le compte (valable sur tous les appareils).
  Future<void> _pickAudioLang() async {
    await CvSheet.show<void>(
      context,
      title: tr('Langue par défaut'),
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, children: [
        for (final (id, label) in _audioLangs)
          CvChoiceTile(
            title: label,
            selected: _audioLang == id,
            onTap: () async {
              Navigator.pop(ctx);
              final before = _audioLang;
              setState(() => _audioLang = id);
              final ok = await _api.setPlaybackAudioLanguage(id);
              if (!mounted) return;
              if (!ok) setState(() => _audioLang = before);
              CvToast.show(context, ok ? tr('Langue par défaut enregistrée') : tr('Impossible d’enregistrer ce réglage'),
                  kind: ok ? CvToastKind.success : CvToastKind.error);
            },
          ),
      ]),
    );
  }

  // Langue de l'interface : celle de l'appareil, ou un choix gardé sur cet appareil.
  static List<(String, String)> get _uiLangs => <(String, String)>[
    ('', tr('Langue de l’appareil')), ('fr', 'Français'), ('en', 'English'),
  ];

  Future<void> _pickUiLang() async {
    await CvSheet.show<void>(
      context,
      title: tr('Langue de l’application'),
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, children: [
        for (final (id, label) in _uiLangs)
          CvChoiceTile(
            title: label,
            selected: CvLang.pref == id,
            onTap: () async {
              Navigator.pop(ctx);
              await CvLang.setPref(id);
              if (mounted) setState(() {});
            },
          ),
      ]),
    );
  }

  Future<void> _setPref(String key, Object v) async {
    final p = await SharedPreferences.getInstance();
    if (v is bool) await p.setBool(key, v);
    if (v is int) await p.setInt(key, v);
  }

  // ── Scan de la bibliothèque musique (admin) avec suivi de progression ──────────
  Future<void> _scanMusic() async {
    setState(() => _musicScanning = true);
    CvToast.show(context, tr('Scan de la musique lancé…'), icon: Icons.sync_rounded);
    try {
      await _api.musicRescan();
      for (var i = 0; i < 280; i++) {                 // suivi ~7 min max
        await Future.delayed(const Duration(milliseconds: 1500));
        // Écran quitté : on arrête de sonder le serveur (le scan continue côté serveur).
        if (!mounted) break;
        final s = await _api.musicStatus();
        if (s['scanning'] != true) {
          if (mounted) {
            CvToast.show(context, tr('Scan terminé · {s} titres', {'s': s['tracks'] ?? 0}), kind: CvToastKind.success);
          }
          break;
        }
      }
    } catch (_) {
      if (mounted) CvToast.show(context, tr('Le scan de la musique a échoué'), kind: CvToastKind.error);
    } finally {
      if (mounted) setState(() => _musicScanning = false);
    }
  }

  // ── Communauté ───────────────────────────────────────────────────────────────
  static const _communityUrl = 'https://lenavireclem.com/v3/#/invitation?code=qkzXDREU';

  Future<void> _openCommunity(bool isTv) async {
    // Une télé n'a souvent aucun navigateur : on affiche l'adresse à recopier.
    if (!isTv) {
      try {
        if (await launchUrl(Uri.parse(_communityUrl), mode: LaunchMode.externalApplication)) return;
      } catch (_) {}
    }
    if (!mounted) return;
    await CvSheet.show<void>(
      context,
      title: tr('Communauté CinéVault'),
      builder: (ctx) {
        final f = CvTokens.of(ctx).format;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Ouvre cette adresse sur ton téléphone ou ton ordinateur (les majuscules comptent) :'),
              style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
          const SizedBox(height: CvSpace.s3),
          const SelectableText(_communityUrl),
          const SizedBox(height: CvSpace.s5),
          Align(
            alignment: Alignment.centerRight,
            child: CvButton.ghost(label: tr('Fermer'), onPressed: () => Navigator.of(ctx).pop()),
          ),
        ]);
      },
    );
  }

  // ── Adresses du serveur ──────────────────────────────────────────────────────
  Future<void> _changeServer() async {
    final app = context.read<AppState>();
    final local = TextEditingController(text: app.localUrl);
    final pub = TextEditingController(text: app.publicUrl);
    await CvSheet.show<void>(
      context,
      title: tr('Adresse du serveur'),
      builder: (ctx) {
        final f = CvTokens.of(ctx).format;
        return CvKeyboardInset(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Adresse locale'), style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text2)),
          const SizedBox(height: CvSpace.s2),
          TextField(controller: local, keyboardType: TextInputType.url, autofocus: true,
              decoration: const InputDecoration(hintText: 'http://192.168.x.x:5174')),
          const SizedBox(height: CvSpace.s4),
          Text(tr('Adresse publique'), style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text2)),
          const SizedBox(height: CvSpace.s2),
          TextField(controller: pub, keyboardType: TextInputType.url,
              decoration: const InputDecoration(hintText: 'https://…')),
          const SizedBox(height: CvSpace.s2),
          Text(tr('L\'app essaie d\'abord l\'adresse locale, puis la publique.'),
              style: CvType.caption(f).copyWith(color: CvColors.text3)),
          const SizedBox(height: CvSpace.s6),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            CvButton.ghost(label: tr('Annuler'), onPressed: () => Navigator.of(ctx).pop()),
            const SizedBox(width: CvSpace.s2),
            CvButton.accent(
              label: tr('Enregistrer'),
              icon: Icons.check_rounded,
              onPressed: () {
                app.saveServers(local.text, pub.text);
                Navigator.of(ctx).pop();
                CvToast.show(context, tr('Adresses enregistrées'), kind: CvToastKind.success);
              },
            ),
          ]),
        ]));
      },
    );
    local.dispose();
    pub.dispose();
  }

  // ── Heure du réveil (feuille D-pad : ± heure, ± 5 min) ────────────────────────
  Future<void> _pickWakeTime() async {
    final res = await CvSheet.show<(int, int)>(
      context,
      title: tr('Heure du réveil'),
      builder: (ctx) => _WakeTimePicker(hour: WakeAlarm.hour, minute: WakeAlarm.minute),
    );
    if (res == null) return;
    await WakeAlarm.apply(en: true, h: res.$1, m: res.$2);
    if (mounted) setState(() {});
  }

  // ── Compte ───────────────────────────────────────────────────────────────────
  Future<void> _changeAvatar() async {
    final app = context.read<AppState>();
    try {
      final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 85, maxWidth: 800);
      if (picked == null) return;
      setState(() => _uploading = true);
      final ok = await app.changeAvatar(picked.path);
      if (!mounted) return;
      setState(() => _uploading = false);
      CvToast.show(context, ok ? 'Photo de profil mise à jour' : "La photo n'a pas pu être envoyée",
          kind: ok ? CvToastKind.success : CvToastKind.error);
    } catch (_) {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _logout() async {
    final app = context.read<AppState>();
    final ok = await CvConfirm.show(
      context,
      title: tr('Se déconnecter ?'),
      message: tr('Tu devras te reconnecter pour retrouver ta bibliothèque sur cet appareil.'),
      confirmLabel: tr('Se déconnecter'),
      icon: Icons.logout_rounded,
    );
    if (ok) app.logout();
  }

  void _push(Widget screen) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));

  Widget _tvLauncherSetting(AppState app) {
    if (app.tvLauncherStatus == TvLauncherStatus.googleTv) {
      return CvSettingTile(icon: Icons.tv_rounded, title: tr('Reprises sur Google TV'),
        subtitle: tr('L’accueil système exige l’approbation de Google. Tes reprises sont disponibles dans Accueil → Reprendre sur CinéVault.'));
    }
    if (app.tvLauncherStatus == TvLauncherStatus.unsupported) {
      return CvSettingTile(icon: Icons.tv_rounded, title: tr('Reprises sur l’accueil Android TV'),
        subtitle: tr('Tes reprises sont disponibles dans Accueil → Reprendre sur CinéVault.'));
    }
    final subtitle = app.tvLauncherResumeEnabled ? switch (app.tvLauncherStatus) {
      TvLauncherStatus.published => tr('{tvLauncherPublishedCount} titre(s) transmis à l’accueil Android TV.', {'tvLauncherPublishedCount': app.tvLauncherPublishedCount}),
      TvLauncherStatus.providerError => tr('Transmission au système impossible. Réactive l’option pour réessayer.'),
      TvLauncherStatus.empty => tr('Les titres entamés apparaîtront ici après quelques minutes de lecture.'),
      _ => tr('Affiche les reprises sur l’écran d’accueil partagé de cette télévision'),
    } : tr('Affiche les reprises sur l’écran d’accueil partagé de cette télévision');
    return CvSwitchTile(icon: Icons.tv_rounded, title: tr('Reprises sur l’accueil Android TV'),
      subtitle: subtitle, value: app.tvLauncherResumeEnabled, onChanged: app.setTvLauncherResume);
  }

  Future<void> _toggleRemoteNotices(AppState app, bool enabled) async {
    if (_noticeBusy) return;
    setState(() => _noticeBusy = true);
    final error = await app.setRemoteNotices(enabled);
    if (!mounted) return;
    setState(() => _noticeBusy = false);
    if (error != null) CvToast.show(context, error, kind: CvToastKind.error);
  }

  String _go(num bytes) => cvBytes(bytes);

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final f = CvTokens.of(context).format;
    final u = app.user;
    return CvPage(
      title: tr('Paramètres'),
      maxWidth: 720,
      children: [
        // ── COMPTE ─────────────────────────────────────────────────────────────
        CvGroupCard(title: tr('Compte'), children: [
          CvSettingTile(
            leading: _avatar(app, f),
            title: u?.displayName ?? '—',
            subtitle: '@${u?.username ?? ''}${_admin ? ' · administrateur' : ''}',
          ),
          if (!f.isTv)
            CvSettingTile(
              icon: Icons.photo_camera_outlined,
              title: tr('Changer la photo de profil'),
              trailing: _uploading ? const _Spinner() : null,
              onTap: _uploading ? null : _changeAvatar,
            ),
          if (!f.isTv && app.serverReachable && app.api != null)
            CvSettingTile(icon: Icons.qr_code_rounded, title: tr('Connecter une TV'),
              subtitle: tr('Autorise la connexion avec le code affiché sur la TV'),
              onTap: () => showTvPairApproval(context, app.api!)),
          CvSettingTile(
            icon: Icons.language_rounded,
            title: tr('Langue de l’application'),
            value: _uiLangs.firstWhere((l) => l.$1 == CvLang.pref, orElse: () => _uiLangs.first).$2,
            onTap: _pickUiLang,
          ),
          CvSettingTile(
            icon: Icons.logout_rounded,
            title: tr('Se déconnecter'),
            destructive: true,
            chevron: false,
            onTap: _logout,
          ),
        ]),

        // ── LECTURE ────────────────────────────────────────────────────────────
        CvGroupCard(title: tr('Lecture'), children: [
          CvSettingTile(
            icon: Icons.translate_rounded,
            title: tr('Langue par défaut'),
            subtitle: tr('Audio des films et séries qui en proposent plusieurs · enregistrée sur ton compte'),
            value: _audioLangLabel,
            onTap: _pickAudioLang,
          ),
          CvSwitchTile(
            icon: Icons.bedtime_outlined,
            autofocus: f.isTv,   // TV : focus initial sur la première entrée (DESIGN_SYSTEM §7.5)
            title: tr('Pause si je m\'endors'),
            subtitle: tr('Le soir (dès 23 h), met en pause si le téléphone ne bouge plus pendant ~10 min'),
            value: _sleepDetect,
            onChanged: (v) { setState(() => _sleepDetect = v); _setPref('cv_sleep_detect', v); },
          ),
          // TV : l'interface est dessinée en 1080p ; la « sortie vidéo directe » envoie
          // l'image 4K (et le HDR) telle quelle à l'écran. Réglage de secours si une TV
          // affichait une image noire dans ce mode.
          if (f.isTv)
            CvSwitchTile(
              icon: Icons.four_k_outlined,
              title: tr('Vraie 4K sur la TV'),
              subtitle: tr('Les films 4K s\'affichent à la définition native de l\'écran (sortie vidéo directe). À couper seulement si l\'image reste noire.'),
              value: _surface4k,
              onChanged: (v) { setState(() => _surface4k = v); _setPref('cv_video_surface_4k', v); },
            ),
        ]),

        // ── SOUS-TITRES ────────────────────────────────────────────────────────
        // « Jamais » par défaut ; couper les sous-titres pendant une vidéo remet ce
        // réglage sur « Jamais » (ils ne reviennent plus tout seuls).
        CvGroupCard(title: tr('Ambiance des fiches'), children: [
          CvSwitchTile(icon: Icons.music_note_rounded, title: tr('Musique des films et séries'),
            subtitle: tr('Un extrait en douceur, sans interrompre une musique ou une radio'),
            value: _detailMusic,
            onChanged: (v) { setState(() => _detailMusic = v); _setPref('cv_bo_autoplay', v); }),
          if (f.isTv) CvSwitchTile(icon: Icons.movie_outlined, title: tr('Bandes-annonces en fond'),
            subtitle: tr('Après 6 secondes sur une fiche · arrêt automatique en quittant la fiche'),
            value: _tvTrailers,
            onChanged: (v) { setState(() => _tvTrailers = v); _setPref('cv_tv_trailer_autoplay', v); }),
        ]),
        CvGroupCard(title: tr('Sous-titres automatiques'), children: [
          CvChoiceTile(
            icon: Icons.subtitles_off_outlined,
            title: tr('Jamais (par défaut)'),
            subtitle: tr('Ils ne s\'allument que si tu les choisis. Les couper pendant une vidéo revient ici.'),
            selected: _autoSubs == 'off',
            onTap: () => _setAutoSubs('off'),
          ),
          CvChoiceTile(
            icon: Icons.translate_rounded,
            title: tr('Si la vidéo est en VO'),
            subtitle: tr('Français quand l\'audio n\'est pas en français'),
            selected: _autoSubs == 'smart',
            onTap: () => _setAutoSubs('smart'),
          ),
          CvChoiceTile(
            icon: Icons.subtitles_outlined,
            title: tr('Toujours'),
            subtitle: tr('Dès le lancement : ta langue d\'abord, sinon n\'importe quelle langue'),
            selected: _autoSubs == 'always',
            onTap: () => _setAutoSubs('always'),
          ),
        ]),

        // ── MUSIQUE ────────────────────────────────────────────────────────────
        CvGroupCard(title: tr('Musique'), children: [
          CvSwitchTile(
            icon: Icons.wb_sunny_outlined,
            title: tr('Réveil musical'),
            subtitle: tr('Chaque jour à l\'heure choisie, ton mix du jour te réveille'),
            value: WakeAlarm.enabled,
            onChanged: (v) async {
              await WakeAlarm.apply(en: v);
              if (mounted) setState(() {});
            },
          ),
          if (WakeAlarm.enabled)
            CvSettingTile(
              icon: Icons.schedule_rounded,
              title: tr('Heure du réveil'),
              value: WakeAlarm.label,
              onTap: _pickWakeTime,
            ),
        ]),

        // ── TÉLÉCHARGEMENTS ────────────────────────────────────────────────────
        CvGroupCard(title: tr('Téléchargements'), children: [
          CvSettingTile(
            icon: Icons.download_for_offline_outlined,
            title: tr('Mes téléchargements'),
            subtitle: tr('Films, épisodes et musique disponibles hors ligne, qualité audio, emplacement'),
            onTap: () => _push(const DownloadsScreen()),
          ),
        ]),

        // ── AFFICHAGE ──────────────────────────────────────────────────────────
        CvGroupCard(title: tr('Affichage'), children: [
          ValueListenableBuilder<bool>(
            valueListenable: PerfMode.on,
            builder: (_, on, __) => CvSwitchTile(
              icon: Icons.speed_rounded,
              title: tr('Mode performance'),
              subtitle: tr('Retire les effets de flou pour plus de fluidité. Activé par défaut sur TV et sur les appareils à faible mémoire.'),
              value: on,
              onChanged: (v) => PerfMode.set(v),
            ),
          ),
          CvSwitchTile(
            icon: Icons.tv_outlined,
            title: tr('Veille cinéma'),
            subtitle: tr('TV et tablette : décors plein écran, titres des films, fondus et horloge après une période d’inactivité.'),
            value: _screensaver,
            onChanged: (v) { setState(() => _screensaver = v); _setPref('cv_screensaver', v); },
          ),
          if (_screensaver)
            Padding(
              padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.s2, CvSpace.padInner(f), CvSpace.s4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr('Se lance après'), style: CvType.caption(f).copyWith(color: CvColors.text2)),
                const SizedBox(height: CvSpace.s2),
                CvSegmented<int>(
                  segments: const [
                    CvSegment(1, '1 min'), CvSegment(2, '2 min'), CvSegment(5, '5 min'),
                    CvSegment(10, '10 min'), CvSegment(15, '15 min'),
                  ],
                  selected: _ssDelay,
                  onChanged: (m) { setState(() => _ssDelay = m); _setPref('cv_screensaver_delay_min', m); },
                ),
              ]),
            ),
          AnimatedBuilder(
            animation: MusicController.instance,
            builder: (_, __) {
              final mc = MusicController.instance;
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                CvSwitchTile(
                  icon: Icons.graphic_eq_rounded,
                  title: tr('Fondu entre les titres'),
                  subtitle: tr('Comme Spotify : la fin d’un titre se mélange au début du suivant. Activé par défaut ({smoothSeconds} s).', {'smoothSeconds': mc.smoothSeconds}),
                  value: mc.smoothEnabled,
                  onChanged: (v) => mc.setSmooth(enabled: v),
                ),
                if (mc.smoothEnabled)
                  Padding(
                    padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.s2, CvSpace.padInner(f), CvSpace.s4),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr('Durée du fondu'), style: CvType.caption(f).copyWith(color: CvColors.text2)),
                      const SizedBox(height: CvSpace.s2),
                      CvSegmented<int>(
                        segments: const [
                          CvSegment(2, '2 s'), CvSegment(4, '4 s'), CvSegment(6, '6 s'),
                          CvSegment(8, '8 s'), CvSegment(12, '12 s'),
                        ],
                        selected: const [2, 4, 6, 8, 12].contains(mc.smoothSeconds) ? mc.smoothSeconds : 6,
                        onChanged: (n) => mc.setSmooth(seconds: n),
                      ),
                    ]),
                  ),
              ]);
            },
          ),
          CvSwitchTile(
            icon: Icons.nightlight_round,
            title: tr('Veille musicale automatique'),
            subtitle: tr('Téléphone, tablette et TV : grande pochette animée, titre et progression. La musique continue et l’écran reste allumé dans l’application.'),
            value: _musicScreensaver,
            onChanged: (v) { setState(() => _musicScreensaver = v); _setPref('cv_screensaver_music', v); },
          ),
          if (_musicScreensaver)
            Padding(padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.s2, CvSpace.padInner(f), CvSpace.s4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr('Veille musicale après'), style: CvType.caption(f)),
                const SizedBox(height: CvSpace.s2),
                CvSegmented<int>(segments: const [CvSegment(1, '1 min'), CvSegment(2, '2 min'),
                  CvSegment(5, '5 min'), CvSegment(10, '10 min')], selected: _musicSsDelay,
                  onChanged: (m) { setState(() => _musicSsDelay = m); _setPref('cv_screensaver_music_delay_min', m); }),
              ])),
          CvSwitchTile(icon: Icons.radio_rounded, title: tr('Veille radio automatique'),
            subtitle: tr('Logo de la station, pochette et titre annoncés, émission, horloge et écoute en direct. Disponible partout dans l’APK.'),
            value: _radioScreensaver,
            onChanged: (v) { setState(() => _radioScreensaver = v); _setPref('cv_screensaver_radio', v); }),
          if (_radioScreensaver)
            Padding(padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.s2, CvSpace.padInner(f), CvSpace.s4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr('Veille radio après'), style: CvType.caption(f)), const SizedBox(height: CvSpace.s2),
                CvSegmented<int>(segments: const [CvSegment(1, '1 min'), CvSegment(2, '2 min'), CvSegment(5, '5 min'), CvSegment(10, '10 min')],
                  selected: _radioSsDelay, onChanged: (m) { setState(() => _radioSsDelay = m); _setPref('cv_screensaver_radio_delay_min', m); }),
              ])),
          CvSettingTile(icon: Icons.auto_awesome_outlined, title: tr('Aperçu du mode veille'),
            subtitle: RadioController.instance.engaged ? tr('Afficher l’ambiance de la radio en cours') :
              MusicController.instance.hasTrack ? tr('Afficher l’ambiance du titre en cours') : tr('Afficher l’ambiance cinéma'),
            onTap: () => ScreensaverHost.preview(context, radio: RadioController.instance.engaged,
              music: MusicController.instance.hasTrack)),
        ]),

        // ── CONFIDENTIALITÉ ────────────────────────────────────────────────────
        CvGroupCard(title: tr('Confidentialité'), children: [
          if (!f.isTv) CvSwitchTile(icon: Icons.notifications_outlined, title: tr('Alertes en arrière-plan'),
            subtitle: tr('Demandes et calendrier, même si tu fermes l’APK. Android décide quand vérifier.'),
            value: app.remoteNoticesEnabled, onChanged: (enabled) => _toggleRemoteNotices(app, enabled)),
          if (f.isTv) _tvLauncherSetting(app),
          CvSwitchTile(
            icon: Icons.visibility_outlined,
            title: tr('Partager mon activité'),
            subtitle: tr('Les autres membres voient ce que tu regardes sur leur accueil'),
            value: _share,
            onChanged: (v) { setState(() => _share = v); _api.setShareWatching(v); },
          ),
        ]),

        // ── ADMINISTRATION (admins seulement, droit décidé par le serveur) ──────
        if (_admin) ..._adminGroups(f),

        // ── À PROPOS ───────────────────────────────────────────────────────────
        CvGroupCard(title: tr('À propos'), children: [
          CvSettingTile(
            icon: Icons.dns_outlined,
            title: tr('Adresse du serveur'),
            subtitle: app.activeUrl == null ? 'Hors ligne' : tr('Connecté à {activeUrl}', {'activeUrl': Uri.tryParse(app.activeUrl!)?.host ?? app.activeUrl}),
            onTap: _changeServer,
          ),
          CvSettingTile(icon: Icons.info_outline_rounded, title: 'Version', value: kAppVersion),
          CvSettingTile(
            icon: Icons.forum_outlined,
            title: tr('Communauté CinéVault'),
            subtitle: tr('Entraide, idées et nouveautés sur Le Navire.'),
            onTap: () => _openCommunity(f.isTv),
          ),
        ]),
        const SizedBox(height: CvSpace.s6),
        Center(
          child: Column(children: [
            Image.asset('assets/cinevault-mark.png', height: 32),
            const SizedBox(height: CvSpace.s2),
            Text('CinéVault · version $kAppVersion', style: CvType.caption(f).copyWith(color: CvColors.text3)),
          ]),
        ),
      ],
    );
  }

  List<Widget> _adminGroups(CvFormat f) {
    final disks = (_storage['disks'] as List?) ?? const [];
    final topGenres = (_lib['top_genres'] as List?) ?? const [];
    return [
      CvGroupCard(
        title: tr('Administration'),
        description: tr('Maintenance de la bibliothèque et du serveur'),
        badge: const CvStatusPill('Admin', tone: CvTone.gold),
        children: [
          CvSettingTile(icon: Icons.sync_rounded, title: tr('Scanner la bibliothèque'),
              subtitle: tr('Nouveaux films et séries, nouvelle association TMDB'),
              onTap: () => _push(const AdminScanScreen())),
          CvSettingTile(icon: Icons.library_music_outlined, title: tr('Scanner la musique'),
              subtitle: _musicScanning ? 'Analyse en cours…' : tr('Détecter les nouveaux titres et albums'),
              trailing: _musicScanning ? const _Spinner() : null,
              onTap: _musicScanning ? null : _scanMusic),
          CvSettingTile(icon: Icons.health_and_safety_outlined, title: tr('Santé de la bibliothèque'),
              subtitle: tr('Espace par disque, doublons, fichiers disparus, non reconnus'),
              onTap: () => _push(const LibraryHealthScreen())),
          CvSettingTile(icon: Icons.queue_music_rounded, title: tr('Doublons musicaux'),
              subtitle: tr('Comparer les versions et choisir quoi garder'),
              onTap: () => _push(const MusicDuplicatesScreen())),
          CvSettingTile(icon: Icons.monitor_heart_outlined, title: tr('La Salle des machines'),
              subtitle: tr('GPU, processeur, mémoire, écrans du foyer, transcodages — en direct'),
              onTap: () => _push(const MachineRoomScreen())),
          CvSettingTile(icon: Icons.graphic_eq_rounded, title: tr('Analyse des génériques'),
              subtitle: tr('Intros, génériques de fin, scènes cachées'),
              onTap: () => _push(const SegmentsStatusScreen())),
          CvSettingTile(icon: Icons.terminal_rounded, title: tr('Journaux serveur'),
              subtitle: tr('En direct, filtrables'),
              onTap: () => _push(const LogsScreen())),
        ],
      ),
      // Diagnostic (système, disques, bibliothèque) — réservé aux admins.
      CvGroupCard(
        title: tr('Diagnostic du serveur'),
        padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), 0, CvSpace.padInner(f), CvSpace.padInner(f)),
        children: !_diagLoaded
            ? [const CvSkeletonList(rows: 3, leading: 0)]
            : [
                _kv(f, tr('Système'), '${_sys['os'] ?? '—'} · ${_sys['hostname'] ?? '—'}'),
                if (_sys['cpu_cores'] != null) _kv(f, 'Processeur', tr('{sys} cœurs · {sys2} %', {'sys': _sys['cpu_cores'], 'sys2': _sys['cpu_pct'] ?? 0})),
                if (_sys['ram_total'] != null)
                  _kv(f, tr('Mémoire'), '${_go((_sys['ram_used'] ?? 0) as num)} / ${_go((_sys['ram_total'] ?? 0) as num)} (${_sys['ram_pct'] ?? 0} %)'),
                _kv(f, 'Python', '${_sys['python'] ?? '—'}'),
                _kv(f, 'Outils', 'ffmpeg ${_sys['ffmpeg'] == true ? tr('présent') : 'absent'} · yt-dlp ${_sys['ytdlp'] == true ? tr('présent') : 'absent'}'),
                _kv(f, 'Bibliothèque',
                    tr('{lib} films · {lib2} séries · {lib3} épisodes', {'lib': _lib['movies'] ?? '—', 'lib2': _lib['shows'] ?? '—', 'lib3': _lib['episodes'] ?? '—'})),
                if (_lib['runtime_min'] != null) _kv(f, tr('Durée totale'), '${(((_lib['runtime_min'] ?? 0) as num) / 60).round()} h'),
                if (topGenres.isNotEmpty)
                  _kv(f, 'Genres phares', topGenres.take(3).map((g) => '${(g as Map)['name']}').join(', ')),
                for (final d in disks) _disk(f, Map<String, dynamic>.from(d as Map)),
              ],
      ),
    ];
  }

  Widget _kv(CvFormat f, String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s1),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 120, child: Text(k, style: CvType.caption(f).copyWith(color: CvColors.text3))),
          Expanded(child: Text(v, style: CvType.bodySm(f))),
        ]),
      );

  Widget _disk(CvFormat f, Map<String, dynamic> m) {
    final pct = ((m['pct'] ?? 0) as num).toDouble();
    return Padding(
      padding: const EdgeInsets.only(top: CvSpace.s3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${m['name'] ?? ''}', style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600))),
          Text('${_go(((m['used'] ?? 0) as num))} / ${_go(((m['total'] ?? 0) as num))}',
              style: CvType.caption(f).copyWith(color: CvColors.text3)),
        ]),
        const SizedBox(height: CvSpace.s1),
        CvMeter(value: pct / 100),
      ]),
    );
  }

  Widget _avatar(AppState app, CvFormat f) {
    final u = app.user;
    final url = app.avatarFullUrl;
    final initial = (u?.displayName.trim().isNotEmpty ?? false) ? u!.displayName.trim()[0].toUpperCase() : '?';
    Widget fallback() => Container(
          color: CvColors.accentSoft,
          alignment: Alignment.center,
          child: Text(initial, style: CvType.title(f).copyWith(color: CvColors.accent)),
        );
    return ClipOval(
      child: SizedBox(
        width: CvSizes.avatarMd,
        height: CvSizes.avatarMd,
        child: url.isEmpty
            ? fallback()
            : CachedNetworkImage(imageUrl: url, fit: BoxFit.cover,
                memCacheWidth: decodeCap(context, CvSizes.avatarMd),
                errorWidget: (_, __, ___) => fallback()),
      ),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();
  @override
  Widget build(BuildContext context) => const SizedBox.square(
        dimension: CvSizes.iconMd,
        child: CircularProgressIndicator(strokeWidth: 2, color: CvColors.accent),
      );
}

/// Sélecteur d'heure utilisable au D-pad : ± 1 h et ± 5 min, puis Enregistrer.
class _WakeTimePicker extends StatefulWidget {
  const _WakeTimePicker({required this.hour, required this.minute});
  final int hour;
  final int minute;
  @override
  State<_WakeTimePicker> createState() => _WakeTimePickerState();
}

class _WakeTimePickerState extends State<_WakeTimePicker> {
  late int _h = widget.hour;
  late int _m = widget.minute;

  String _two(int n) => n.toString().padLeft(2, '0');

  Widget _stepper(CvFormat f, String label, String value, VoidCallback minus, VoidCallback plus, {bool first = false}) =>
      Column(mainAxisSize: MainAxisSize.min, children: [
        Text(label, style: CvType.caption(f).copyWith(color: CvColors.text2)),
        const SizedBox(height: CvSpace.s2),
        Row(mainAxisSize: MainAxisSize.min, children: [
          CvIconButton(icon: Icons.remove_rounded, tooltip: tr('Moins'), onPressed: minus, autofocus: first),
          SizedBox(
            width: 88,
            child: Text(value,
                textAlign: TextAlign.center,
                style: CvType.display(f).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
          ),
          CvIconButton(icon: Icons.add_rounded, tooltip: tr('Plus'), onPressed: plus),
        ]),
      ]);

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(alignment: WrapAlignment.center, spacing: CvSpace.s8, runSpacing: CvSpace.s4, children: [
        _stepper(f, 'Heures', _two(_h), () => setState(() => _h = (_h + 23) % 24), () => setState(() => _h = (_h + 1) % 24), first: true),
        _stepper(f, 'Minutes', _two(_m), () => setState(() => _m = (_m + 55) % 60), () => setState(() => _m = (_m + 5) % 60)),
      ]),
      const SizedBox(height: CvSpace.s6),
      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        CvButton.ghost(label: tr('Annuler'), onPressed: () => Navigator.of(context).pop()),
        const SizedBox(width: CvSpace.s2),
        CvButton.accent(label: tr('Enregistrer'), icon: Icons.check_rounded,
            onPressed: () => Navigator.of(context).pop((_h, _m))),
      ]),
    ]);
  }
}
