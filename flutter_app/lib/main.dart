import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';
import 'package:provider/provider.dart';

import 'src/app_state.dart';
import 'src/audio_handler.dart';
import 'src/cast.dart';
import 'src/device_hub.dart';
import 'src/downloads.dart';
import 'src/invitations.dart';
import 'src/local_music.dart';
import 'src/music_controller.dart';
import 'src/network_release.dart';
import 'src/notifications.dart';
import 'src/responsive.dart' show DeviceProfile, SystemUiPolicy;
import 'src/theme.dart';
import 'src/tv_launcher_resume.dart';
import 'src/design/cv_components.dart'
    show CvBreakpoints, CvMotion, CvColors, CvOfflineBanner, CvSkeletonScope, CvToast, CvToastKind;
import 'src/image_cache.dart';
import 'src/i18n.dart';
import 'src/screens/detail_screen.dart' show waitPlayerFinalSave;
import 'src/screens/downloads_screen.dart';
import 'src/screens/jam_sheet.dart';
import 'src/screens/setup_screen.dart';
import 'src/screens/login_screen.dart';
import 'src/screens/main_shell.dart';
import 'src/screens/player_screen.dart';
import 'src/screens/screensaver.dart';
import 'src/screens/video_lists_screen.dart';
import 'src/screens/video_rooms_screen.dart';
import 'src/screens/wake_alarm.dart';
import 'src/design/cv_tv_focus.dart';

/// Clé globale de navigation (reprendre une lecture depuis un widget).
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();
final _pendingInvitation = ValueNotifier<CvInvitation?>(null);

/// Observe les routes → les fiches mettent leur musique d'ambiance EN PAUSE quand
/// un autre écran passe par-dessus (acteur, autre film…), et la reprennent au retour.
final RouteObserver<PageRoute<dynamic>> routeObserver = RouteObserver<PageRoute<dynamic>>();

/// Reprend une lecture depuis un clic de widget :
/// `cinevault://resume?f=<file>&p=<pos>&t=<title>&e=0/1&s=<showKey>`.
///
/// `p` = position AU MOMENT du rendu du widget : elle peut dater d'avant une lecture
/// sur la TV ou le web. On relit donc la position FRAÎCHE (serveur, ou position
/// hors-ligne plus récente) et `p` ne sert que de repli sans réseau. Le lecteur
/// part sinon 40 min trop tôt et sa 1re sauvegarde écrasait la vraie progression.
Future<void> _handleWidgetUri(Uri? uri) async {
  if (uri == null || uri.host != 'resume') return;
  final file = Uri.decodeComponent(uri.queryParameters['f'] ?? '');
  if (file.isEmpty) return;
  final pos = int.tryParse(uri.queryParameters['p'] ?? '0') ?? 0;
  final title = Uri.decodeComponent(uri.queryParameters['t'] ?? '');
  final isEp = uri.queryParameters['e'] == '1';
  final show = uri.queryParameters['s'];
  final showKey = (isEp && show != null && show.isNotEmpty) ? Uri.decodeComponent(show) : null;
  // Attend que l'app soit prête (connectée + serveur résolu OU hors-ligne), ~30 s max.
  for (var i = 0; i < 60; i++) {
    final ctx = appNavigatorKey.currentContext;
    if (ctx != null) {
      // ignore: use_build_context_synchronously
      final app = ctx.read<AppState>();
      // ignore: use_build_context_synchronously
      final dl = ctx.read<Downloads>();
      if (app.loggedIn && app.api != null && !app.booting && !app.resolving) {
        // Lien d'un AUTRE compte (widget pas encore rafraîchi) : on n'ouvre rien.
        final known = app.inProgress.any((x) => x.filePath == file) ||
            app.movies.any((m) => m.filePath == file) ||
            (showKey != null && app.series.any((s) => s.showKey == showKey)) ||
            dl.videoItemFor(file) != null;
        if (!known && (app.movies.isNotEmpty || app.series.isNotEmpty)) return;
        final local = dl.videoPathFor(file);
        final item = dl.videoItemFor(file);
        final start = await app.resumePositionFor(file, isSeries: isEp, fallback: pos);
        if (local == null && !app.serverReachable) return;   // ni fichier local, ni serveur
        appNavigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => PlayerScreen(
              // Téléchargé → lecture du fichier du téléphone (hors-ligne, NAS épargné).
              streamUrl: local != null ? '' : app.api!.streamUrl(file, t: start),
              localPath: local,
              title: title,
              filePath: file,
              startAt: start,
              durationHint: item?.durationHint ?? 0,
              isSeries: isEp,
              showKey: showKey,
            ))).then((_) => waitPlayerFinalSave(app));   // dernière position écrite, puis « Reprendre » relu
        return;
      }
    }
    await Future.delayed(const Duration(milliseconds: 500));
  }
}

Future<void> _handleTvLauncherUri(Uri uri) async {
  final account = int.tryParse(uri.queryParameters['account'] ?? '');
  final id = uri.queryParameters['id'];
  if (account == null || id == null || id.isEmpty) return;
  for (var i = 0; i < 40; i++) {
    final ctx = appNavigatorKey.currentContext;
    final app = ctx?.read<AppState>();
    if (app != null && !app.booting && !app.resolving) {
      if (!app.tvLauncherResumeEnabled || app.user?.id != account) return;
      await app.refreshInProgress();
      if (app.user?.id != account) return;
      for (final item in app.inProgress) {
        if (TvLauncherResume.idFor(item) != id || item.finished) continue;
        await _handleWidgetUri(Uri(scheme: 'cinevault', host: 'resume', queryParameters: {
          'f': Uri.encodeComponent(item.filePath), 'p': '${item.resumeAt}',
          't': Uri.encodeComponent(item.title), 'e': item.isEpisode ? '1' : '0',
          's': Uri.encodeComponent(item.showKey),
        }));
        return;
      }
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

/// Ouvre l'écran de réveil (musique du jour) — au tap de la notif du matin ou si
/// l'app est lancée par l'alarme. Attend que le Navigator soit prêt (~16 s max).
Future<void> _openWakeScreen() async {
  for (var i = 0; i < 40; i++) {
    if (appNavigatorKey.currentState != null) {
      appNavigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const WakeScreen()));
      return;
    }
    await Future.delayed(const Duration(milliseconds: 400));
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // CACHE MÉMOIRE D'IMAGES agrandi : par défaut Flutter ne garde que ~100 Mo / 1000
  // images décodées → sur une biblio pleine de pochettes/affiches, il évince sans
  // arrêt et RE-DÉCODE tout à chaque scroll/retour (les images « rechargent »). Avec
  // le décodage déjà plafonné (memCacheWidth), chaque image est petite → on peut en
  // garder des milliers en RAM = plus aucun rechargement, tout devient instantané.
  // (Le cache se vide seul si le système manque vraiment de mémoire — didHaveMemoryPressure.)
  PaintingBinding.instance.imageCache.maximumSizeBytes = 256 << 20; // 256 Mo
  PaintingBinding.instance.imageCache.maximumSize = 3000;           // objets décodés
  // CACHE DISQUE d'images : 6000 affiches (60 j) + vignettes de lecture À PART, clé
  // indépendante de l'hôte (LAN ⇄ public). Voir image_cache.dart.
  installImageCache();
  // Mode performance (réglage Paramètres) : charge la préférence AVANT le 1er frame
  // pour que les flous « verre » soient au bon état d'entrée (pas de scintillement).
  // + PROFIL D'APPAREIL (vraie détection Android TV par le système, quelques ms) : lu
  // AVANT le 1er frame pour que tout l'arbre démarre directement en mode TV / tablette.
  // + LANGUE (français / anglais, réglage Paramètres ou langue de l'appareil) : lue avant
  // le 1er frame pour que tout s'affiche directement dans la bonne langue.
  await Future.wait([PerfMode.load(), DeviceProfile.load(), CvLang.load()]);
  // Appareil à petite mémoire (beaucoup de boîtiers télé) : 256 Mo d'images le
  // poussaient à manquer de mémoire, donc à saccader.
  if (DeviceProfile.lowRam) PaintingBinding.instance.imageCache.maximumSizeBytes = 96 << 20;
  // MEDIASESSION système : l'app est reconnue comme LECTEUR (contrôles média du volet /
  // écran verrouillé, casque/BT). ⚡ PAS de `await` : l'init lie un service Android + un canal
  // de plateforme (~100-300 ms sur appareil lent) et retardait le TOUT PREMIER frame (écran
  // noir avant le logo). On la lance en tâche de fond (la lecture n'arrive que bien plus tard) ;
  // audioHandler est juste gardé en référence, câblé seul via mc.addListener().
  () async {
    try {
      MusicController.instance.audioHandler = await AudioService.init(
        builder: () => CineAudioHandler(),
        // ⚠️ androidStopForegroundOnPause:FALSE = le service RESTE au premier plan entre
        // les titres et en pause → Android ne tue plus la lecture en arrière-plan.
        // (androidNotificationOngoing doit alors être false — assertion d'audio_service.)
        config: AudioServiceConfig(
          androidNotificationChannelId: 'com.cinevault.audio',
          androidNotificationChannelName: tr('Lecture en cours'),
          androidNotificationOngoing: false,
          androidStopForegroundOnPause: false,
          androidNotificationIcon: 'mipmap/ic_launcher',
        ),
      );
    } catch (_) {}
  }();
  // Barres système : EDGE-TO-EDGE, barre de statut ET barre de navigation visibles
  // (transparentes). Avant, la barre du bas était masquée PARTOUT (mode manuel) : en
  // navigation 3 boutons, Retour/Accueil exigeaient un glissement. Seul le lecteur passe
  // en immersif. Politique unique : SystemUiPolicy (responsive.dart).
  SystemUiPolicy.app();
  initCast(); // Chromecast (sûr : ne bloque pas le démarrage)
  initNotifications();
  // RÉVEIL MUSICAL : router le tap de la notif du matin, ré-armer/corriger au
  // démarrage, et ouvrir l'écran de réveil si l'app a été lancée par l'alarme.
  onNotificationTap = (payload) { if (payload == 'wake') _openWakeScreen(); };
  WakeAlarm.reschedule();
  notificationLaunchPayload().then((p) { if (p == 'wake') _openWakeScreen(); });
  LocalMusic.instance.wireLyrics();   // musique locale : paroles embarquées → lecteur
  // Clic sur un widget (Reprendre) → reprend la lecture.
  HomeWidget.widgetClicked.listen(_handleWidgetUri);
  HomeWidget.initiallyLaunchedFromHomeWidget().then(_handleWidgetUri);
  unawaited(TvLauncherResume.listen(_handleTvLauncherUri));
  unawaited(CvInvitationChannel.listen((invite) => _pendingInvitation.value = invite));
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AppState()..init()),
        ChangeNotifierProvider(lazy: false, create: (_) => Downloads()..init()),
      ],
      child: const CineVaultApp(),
    ),
  );
}

class CineVaultApp extends StatelessWidget {
  const CineVaultApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Langue : la changer reconstruit toute l'appli (MaterialApp a la langue pour clé),
    // pour que chaque tr() relise le bon dictionnaire.
    return ValueListenableBuilder<String>(
      valueListenable: CvLang.code,
      builder: (context, lang, _) => _app(context, lang),
    );
  }

  Widget _app(BuildContext context, String lang) {
    return MaterialApp(
      key: ValueKey<String>('cv-lang-$lang'),
      title: 'CinéVault',
      debugShowCheckedModeBanner: false,
      navigatorKey: appNavigatorKey,
      navigatorObservers: [routeObserver, screensaverObserver],
      theme: buildTheme(), // = cvTheme() téléphone ; le format réel est posé ci-dessous
      builder: (context, child) => ValueListenableBuilder<int>(
        valueListenable: DeviceProfile.changes,
        builder: (context, _, __) {
        // DESIGN SYSTEM v3 (§10.3.2) : thème du FORMAT réel (téléphone / tablette / TV —
        // TV décidée par le système, jamais par la seule largeur), tailles de texte
        // bornées à ×1,3 (au-delà, les rangées et boutons 10-foot débordent), et
        // l'unique contrôleur d'animation des squelettes.
        final size = MediaQuery.sizeOf(context);
        final format = CvFormat.resolve(
            width: size.width, isTv: DeviceProfile.isTvFor(size.width, size.height));
        Widget app = Theme(
          data: cvThemeFor(format),
          // Veille APK au-dessus du Navigator : cinéma TV/tablette et musique tous
          // formats. Le contrôleur audio garde sa file et continue la lecture.
          child: CvSkeletonScope(
            child: ScreensaverHost(child: child ?? const SizedBox.shrink()),
          ),
        );
        app = MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3, child: app);
        // TV : flèches prévisibles (même ligne pour ←/→, rangée voisine pour ↑/↓).
        return CvTvFocusActions(enabled: format.isTv, child: app);
      }),
      home: const _Root(),
    );
  }
}

class _Root extends StatefulWidget {
  const _Root();
  @override
  State<_Root> createState() => _RootState();
}

class _RootState extends State<_Root> {
  bool _invitationScheduled = false;

  @override
  void initState() {
    super.initState();
    _pendingInvitation.addListener(_scheduleInvitation);
  }

  @override
  void dispose() {
    _pendingInvitation.removeListener(_scheduleInvitation);
    super.dispose();
  }

  void _scheduleInvitation() {
    if (_invitationScheduled || _pendingInvitation.value == null) return;
    _invitationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _invitationScheduled = false;
      if (!mounted) return;
      final invite = _pendingInvitation.value;
      final app = context.read<AppState>();
      final navigator = appNavigatorKey.currentState;
      if (invite == null || navigator == null || !app.loggedIn || !app.serverReachable ||
          app.api == null || app.booting || app.resolving || !app.configured) {
        return;
      }
      _pendingInvitation.value = null;
      switch (invite.kind) {
        case CvInvitationKind.list:
          unawaited(navigator.push<void>(MaterialPageRoute(builder: (_) => VideoListsScreen(invitationCode: invite.code))));
        case CvInvitationKind.room:
          unawaited(navigator.push<void>(MaterialPageRoute(builder: (_) => VideoRoomsScreen(invitationCode: invite.code))));
        case CvInvitationKind.jam:
          unawaited(JamSheet.show(navigator.context, invitationCode: invite.code));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    _scheduleInvitation();
    // HUB D'APPAREILS : dès que l'app est connectée, on s'enregistre et on ouvre le
    // canal temps réel (idempotent — attach se garde de tout relancer inutilement).
    // (Pas en mode hors-ligne : le canal temps réel ne ferait que échouer en boucle.)
    if (app.loggedIn && app.api != null && app.deviceId != null && app.serverReachable) {
      DeviceHub.instance.attach(app.api!,
          deviceId: '${app.deviceId!}-${app.user!.id}', name: app.deviceName, kind: app.deviceKind,
          navKey: appNavigatorKey);
    } else {
      DeviceHub.instance.stop();
    }
    // Jeton refusé par le serveur (401) → on est revenu à la connexion : on dit POURQUOI.
    if (app.authExpired) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !app.consumeAuthExpired()) return;
        // Les écrans empilés (fiche, lecteur…) masqueraient l'écran de connexion.
        appNavigatorKey.currentState?.popUntil((r) => r.isFirst);
        CvToast.show(appNavigatorKey.currentContext ?? context,
            tr('Session expirée — reconnecte-toi pour retrouver ta progression.'),
            kind: CvToastKind.warning, duration: CvMotion.toastWithAction);
      });
    }
    final Widget page;
    if (app.booting || app.resolving) {
      page = const _Splash();
    } else if (!app.configured) {
      page = const SetupScreen();
    } else if (!app.loggedIn) {
      page = const LoginScreen();
    } else {
      // Toujours enveloppé (type stable → pas de reconstruction de tout le shell quand
      // on passe hors-ligne / en ligne) ; la bannière n'apparaît que hors-ligne.
      page = const _OfflineFrame(child: MainShell());
    }
    // Fondu doux du splash vers l'écran suivant (au lieu d'une coupe sèche).
    return NetworkReleaseMonitor(
      origin: app.loggedIn && app.serverReachable ? app.api?.baseUrl : null,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        // Plein cadre imposé (le Stack par défaut donnerait des contraintes lâches aux écrans).
        layoutBuilder: (current, previous) => Stack(
          fit: StackFit.expand,
          children: [...previous, if (current != null) current],
        ),
        child: KeyedSubtree(key: ValueKey(page.runtimeType), child: page),
      ),
    );
  }
}

/// MODE HORS-LIGNE (DESIGN_SYSTEM §6.17) : l'app s'ouvre quand même (catalogue en
/// cache) et un BANDEAU (CvOfflineBanner : fond orange doux, barre orange à gauche,
/// icône cloud_off) rappelle que seuls les TÉLÉCHARGEMENTS restent lisibles, avec
/// [Téléchargements] et [Réessayer]. Il POUSSE la coque vers le bas (il ne recouvre plus
/// les en-têtes des pages) ; structure stable → la coque n'est jamais reconstruite
/// quand on passe hors-ligne / en ligne.
class _OfflineFrame extends StatelessWidget {
  final Widget child;
  const _OfflineFrame({required this.child});

  @override
  Widget build(BuildContext context) {
    final offline = context.select<AppState, bool>((a) => a.serverOffline);
    final busy = context.select<AppState, bool>((a) => a.reconnecting);
    return Column(children: [
      AnimatedSize(
        duration: CvMotion.of(context, CvMotion.base),
        curve: CvMotion.standard,
        alignment: Alignment.topCenter,
        child: offline
            ? Material(
                color: CvColors.warningSoft,
                child: SafeArea(
                  bottom: false,
                  child: CvOfflineBanner(
                    // Téléphone : message court (les deux actions doivent tenir).
                    message: MediaQuery.sizeOf(context).width < CvBreakpoints.medium
                        ? tr('Hors ligne')
                        : tr('Hors ligne — seuls les téléchargements sont lisibles'),
                    busy: busy,
                    actionLabel: tr('Téléchargements'),
                    onAction: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => const DownloadsScreen())),
                    onRetry: () => context.read<AppState>().retryConnection(),
                  ),
                ),
              )
            : const SizedBox(width: double.infinity),
      ),
      // La zone sûre du haut est déjà consommée par le bandeau quand il est là.
      Expanded(
        child: MediaQuery.removePadding(
          context: context,
          removeTop: offline,
          child: child,
        ),
      ),
    ]);
  }
}

/// Splash Flutter = CONTINUITÉ exacte de l'écran de lancement natif (res/drawable*/
/// launch_background.xml + values-v31) : même fond #101113 (CV.bg = CvColors.bg =
/// @color/cv_bg), même logo « C » de 112 dp
/// CENTRÉ → aucun saut visuel entre les deux. Le spinner n'apparaît qu'après 600 ms
/// (un démarrage rapide ne montre jamais de spinner).
class _Splash extends StatefulWidget {
  const _Splash();
  @override
  State<_Splash> createState() => _SplashState();
}

class _SplashState extends State<_Splash> {
  bool _slow = false;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: CV.bg,
      body: Stack(
        alignment: Alignment.center,
        children: [
          Image.asset('assets/cinevault-mark.png', width: 112, height: 112),
          Align(
            alignment: const Alignment(0, 0.42),
            child: AnimatedOpacity(
              opacity: _slow ? 1 : 0,
              duration: CvMotion.of(context, CvMotion.slow),
              child: const SizedBox(
                width: 26, height: 26,
                child: CircularProgressIndicator(color: CV.accent, strokeWidth: 2.6),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
