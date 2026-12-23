import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';
import 'account_views.dart';
import 'alert_center.dart';
import 'controller.dart';
import 'dashboard_view.dart';
import 'first_run_wizard.dart';
import 'household_settings.dart';
import 'i18n.dart';
import 'journal_view.dart';
import 'live_playback.dart';
import 'management_views.dart';
import 'media_center.dart';
import 'recording_settings.dart';
import 'regie_masthead.dart';
import 'regie_theme.dart';
import 'community.dart';
import 'tmdb_settings.dart';
import 'server_runtime_settings.dart';
import 'signup_policy_settings.dart';
import 'telemetry_views.dart';
import 'ui_kit.dart';

export 'ui_kit.dart' show bytes, duration, laneName;

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();
  final selfTest = args.contains('--self-test');
  final demoFresh = args.contains('--demo-first-run');
  final demo = args.contains('--demo') || demoFresh || selfTest;
  final controller = ServerController(
    demo: demo,
    demoFresh: demoFresh,
    autoStartOnInitialize: args.contains('--no-autostart') ? false : null,
  );
  await controller.loadLocalConfiguration();
  await RegieLang.load(
    stored: '${controller.config[RegieLang.prefKey] ?? ''}',
    store: (pref) => controller.save({RegieLang.prefKey: pref}),
  );
  final launchFullscreen = !demo && controller.startFullscreen;
  final failures = <String>[];
  if (selfTest) {
    FlutterError.onError = (error) => failures.add(error.exceptionAsString());
  }
  await windowManager.waitUntilReadyToShow(
    WindowOptions(
      size: const Size(1440, 940),
      minimumSize: const Size(960, 660),
      center: true,
      title: tr('CinéVault · Serveur'),
      titleBarStyle: TitleBarStyle.hidden,
      windowButtonVisibility: false,
      backgroundColor: ink,
      fullScreen: launchFullscreen ? true : null,
    ),
  );
  if (!launchFullscreen) await windowManager.setAsFrameless();
  runApp(
    ConsoleApp(
      controller: controller,
      native: true,
      initialFullscreen: launchFullscreen,
    ),
  );
  if (!selfTest && (!args.contains('--startup') || launchFullscreen)) {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await windowManager.show();
      await windowManager.focus();
    });
  }
  if (selfTest) {
    Timer(const Duration(seconds: 3), () async {
      final output = args
          .firstWhere(
            (a) => a.startsWith('--test-output='),
            orElse: () => '--test-output=console-selftest.json',
          )
          .substring(14);
      await File(output).writeAsString(
        jsonEncode({
          'ok': failures.isEmpty && controller.snapshot['pid'] == 4800,
          'errors': failures,
          'native_flutter': true,
          'demo': true,
          'server_started': false,
          'startup_modified': false,
          'version': consoleVersion,
        }),
      );
      await windowManager.destroy();
    });
  }
}

class ConsoleApp extends StatefulWidget {
  const ConsoleApp({
    super.key,
    required this.controller,
    this.native = false,
    this.initialFullscreen = false,
  });
  final ServerController controller;
  final bool native;
  final bool initialFullscreen;
  @override
  State<ConsoleApp> createState() => _ConsoleAppState();
}

class _ConsoleAppState extends State<ConsoleApp> {
  // La console (page ouverte, minuterie, zone de notification) survit au changement de
  // langue : seul ce qu'elle affiche est reconstruit.
  final _shell = GlobalKey();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
    valueListenable: RegieLang.code,
    builder: (context, lang, _) => _app(lang),
  );

  Widget _app(String lang) => MaterialApp(
    key: ValueKey('regie-$lang'),
    debugShowCheckedModeBanner: false,
    title: tr('CinéVault Serveur'),
    theme: ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: ink,
      colorScheme: const ColorScheme.dark(
        primary: accent,
        onPrimary: accentInk,
        primaryContainer: accentSoft,
        onPrimaryContainer: accent,
        surface: panel,
        surfaceContainer: panel,
        surfaceContainerHigh: raised,
        surfaceContainerHighest: raisedHi,
        onSurface: foreground,
        onSurfaceVariant: muted,
        outline: line,
        outlineVariant: lineSoft,
        secondary: blue,
        error: red,
        onError: ink,
      ),
      fontFamily: fontFamily,
      useMaterial3: true,
      textTheme: const TextTheme(
        bodyMedium: TextStyle(fontSize: 14, height: 1.35),
        bodySmall: TextStyle(color: muted, fontSize: 12, height: 1.35),
        titleLarge: TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.w700,
          letterSpacing: -.6,
        ),
        titleMedium: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(milliseconds: 500),
      ),
      dividerColor: lineSoft,
      dialogTheme: DialogThemeData(
        backgroundColor: panel,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: line),
          borderRadius: BorderRadius.circular(radiusLg),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: raised,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          borderSide: const BorderSide(color: line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          borderSide: const BorderSide(color: line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          borderSide: const BorderSide(color: accent, width: 2),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: foreground,
          side: const BorderSide(color: line),
          backgroundColor: raised,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusSm),
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: accentInk,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusSm),
          ),
        ),
      ),
    ),
    home: ConsoleShell(
      key: _shell,
      controller: widget.controller,
      native: widget.native,
      initialFullscreen: widget.initialFullscreen,
    ),
  );
}

class ConsoleShell extends StatefulWidget {
  const ConsoleShell({
    super.key,
    required this.controller,
    required this.native,
    this.initialFullscreen = false,
  });
  final ServerController controller;
  final bool native;
  final bool initialFullscreen;
  @override
  State<ConsoleShell> createState() => _ConsoleShellState();
}

class _ConsoleShellState extends State<ConsoleShell>
    with WindowListener, TrayListener {
  ServerController get c => widget.controller;
  int page = 0;
  int createAccountRequest = 0;
  String? ownerSetupShownFor;
  String query = '';
  bool startup = false;
  bool windowMaximized = false;
  bool windowFullscreen = false;
  bool _changingFullscreen = false;
  bool readingAddresses = false;
  List<String>? readerAddresses;
  String? readerAddressError;
  double? pendingBudget;
  final search = TextEditingController();
  final searchFocus = FocusNode();
  final _householdSettings = GlobalKey();
  final _tmdbSettings = GlobalKey();
  ServerSettingsSection _settingsSection = ServerSettingsSection.general;
  static List<String> get titles => [
    tr('Vue d’ensemble'),
    tr('Lectures en direct'),
    tr('Téléchargements'),
    tr('Performances'),
    tr('Tâches de fond'),
    tr('Journaux'),
    tr('Paramètres'),
    tr('Bibliothèques'),
    tr('Demandes'),
    tr('Incidents'),
    tr('Comptes'),
    tr('Historique de lecture'),
    tr('Correspondances'),
    tr('Tâches planifiées'),
    tr('Accès à distance'),
    tr('Alertes'),
  ];
  static const icons = [
    Icons.space_dashboard_outlined,
    Icons.sensors_rounded,
    Icons.downloading_rounded,
    Icons.insights_rounded,
    Icons.layers_outlined,
    Icons.terminal_rounded,
    Icons.tune_rounded,
    Icons.storage_rounded,
    Icons.inbox_outlined,
    Icons.warning_amber_rounded,
    Icons.group_outlined,
    Icons.history_rounded,
    Icons.auto_fix_high_outlined,
    Icons.event_repeat_outlined,
    Icons.public_rounded,
    Icons.notifications_none_rounded,
  ];
  static List<(String, List<int>)> get railGroups => [
    (tr('Supervision'), const [0, 1, 11, 3, 15, 9]),
    (tr('Médiathèque'), const [7, 12, 13, 2, 8, 4]),
    (tr('Administration'), const [10, 14, 5, 6]),
  ];

  void openPage(
    int index, {
    bool createAccount = false,
    ServerSettingsSection settingsSection = ServerSettingsSection.general,
  }) {
    setState(() {
      page = index;
      if (index == 6) _settingsSection = settingsSection;
      createAccountRequest = createAccount ? createAccountRequest + 1 : 0;
      query = '';
      search.clear();
      c.overviewVisible = index == 0;
      c.managementVisible = index == 7 || index == 8;
      c.incidentsVisible = index == 9;
      c.journalVisible = index == 5;
    });
    if (index == 15) alertCenter.markRead();
    if (c.overviewVisible) unawaited(c.loadOverview());
    if (c.incidentsVisible) unawaited(c.loadIncidents());
    if (c.managementVisible) unawaited(c.loadManagement());
    if (c.journalVisible) {
      unawaited(c.loadJournal());
      unawaited(c.loadConnections(force: true));
    }
  }

  void _openSettingsSection(ServerSettingsSection section, GlobalKey anchor) {
    openPage(6, settingsSection: section);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = anchor.currentContext;
      if (mounted &&
          page == 6 &&
          _settingsSection == section &&
          target != null) {
        unawaited(
          Scrollable.ensureVisible(
            target,
            alignment: .12,
            duration: motionStandard,
            curve: motionCurve,
          ),
        );
      }
    });
  }

  @override
  void initState() {
    super.initState();
    windowFullscreen = widget.initialFullscreen;
    alertCenter = AlertCenter(c, poll: !c.demo);
    alertCenter.addListener(_alertsChanged);
    c.addListener(changed);
    RegieLang.code.addListener(_languageChanged);
    if (widget.native) HardwareKeyboard.instance.addHandler(_handleWindowKey);
    unawaited(initialize());
  }

  Future<void> initialize() async {
    await c.initialize();
    startup = await c.startupEnabled();
    if (widget.native && mounted) {
      windowManager.addListener(this);
      await _syncWindowMode();
    }
    if (widget.native && !c.demo) {
      trayManager.addListener(this);
      await windowManager.setPreventClose(true);
      try {
        await trayManager.setIcon('assets/cinevault.ico');
        await _applyTrayMenu();
        _trayReady = true;
      } catch (_) {
        c.closeToTray = false;
      }
    }
    if (mounted) setState(() {});
  }

  bool _trayReady = false;

  Future<void> _applyTrayMenu() async {
    await trayManager.setToolTip(tr('CinéVault · Serveur'));
    await trayManager.setContextMenu(
      Menu(
        items: [
          MenuItem(key: 'show', label: tr('Ouvrir CinéVault Serveur')),
          MenuItem(key: 'site', label: tr('Ouvrir la bibliothèque')),
          MenuItem(key: 'restart', label: tr('Redémarrer le serveur de force')),
          MenuItem(key: 'stop', label: tr('Arrêter le serveur de force')),
          MenuItem.separator(),
          MenuItem(
            key: 'exit',
            label: tr('Quitter la console (serveur maintenu)'),
          ),
        ],
      ),
    );
  }

  /// Titre de la fenêtre et menu de la zone de notification dans la nouvelle langue.
  void _languageChanged() {
    if (!widget.native) return;
    unawaited(
      windowManager.setTitle(tr('CinéVault · Serveur')).catchError((_) {}),
    );
    if (_trayReady && !c.demo) {
      unawaited(_applyTrayMenu().catchError((_) {}));
    }
  }

  late final AlertCenter alertCenter;
  bool _wizardDismissed = false;
  bool _wizardProbed = false;
  // Une fois ouvert, l'assistant reste jusqu'à « Terminer » ou « Passer » : sinon il
  // disparaissait dès le premier dossier ajouté, ou pendant le redémarrage du serveur.
  bool _wizardOpen = false;

  bool get _showWizard {
    if (_wizardDismissed) return false;
    if (!_wizardOpen && firstRunNeeded(c)) _wizardOpen = true;
    return _wizardOpen;
  }

  void _alertsChanged() {
    if (mounted) setState(() {});
  }

  /// Première installation du paquet autonome : charge comptes et dossiers une fois
  /// pour savoir s'il faut proposer l'assistant de premier lancement. Une installation
  /// de développement (dossier du projet) n'en a jamais besoin.
  void _probeFirstRun() {
    if (_wizardProbed ||
        c.demo ||
        !c.online ||
        c.config['packaged'] != true ||
        c.config['firstRunDone'] == true) {
      return;
    }
    _wizardProbed = true;
    unawaited(c.listAccounts().then((_) {}, onError: (_) {}));
    unawaited(c.loadManagement());
  }

  void changed() {
    if (!mounted) return;
    _probeFirstRun();
    final server = c.root;
    if (c.online && c.ownerSetupRequired && ownerSetupShownFor != server) {
      ownerSetupShownFor = server;
      if (page != 10) {
        openPage(10);
        return;
      }
    }
    setState(() {});
  }

  @override
  void onWindowClose() async {
    if (c.demo) return;
    if (c.closeToTray) {
      await windowManager.hide();
    } else {
      await windowManager.destroy();
    }
  }

  @override
  void onWindowMaximize() {
    if (mounted) setState(() => windowMaximized = true);
  }

  @override
  void onWindowUnmaximize() {
    if (mounted) setState(() => windowMaximized = false);
  }

  Future<void> _toggleMaximized() async {
    if (await windowManager.isMaximized()) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }

  @override
  void onWindowEnterFullScreen() => unawaited(_syncWindowMode());

  @override
  void onWindowLeaveFullScreen() => unawaited(_syncWindowMode());

  Future<void> _syncWindowMode() async {
    final fullscreen = await windowManager.isFullScreen();
    final maximized = await windowManager.isMaximized();
    if (mounted) {
      setState(() {
        windowFullscreen = fullscreen;
        windowMaximized = maximized;
      });
    }
  }

  Future<void> _toggleFullscreen() async {
    if (_changingFullscreen) return;
    _changingFullscreen = true;
    try {
      final alreadyFullscreen = await windowManager.isFullScreen();
      if (!alreadyFullscreen) {
        // The Windows plugin skips monitor resizing when its frameless flag
        // is already set. Restore its hidden-caption mode before entering.
        await windowManager.setTitleBarStyle(
          TitleBarStyle.hidden,
          windowButtonVisibility: false,
        );
      }
      try {
        await windowManager.setFullScreen(!alreadyFullscreen);
      } finally {
        if (!await windowManager.isFullScreen()) {
          await windowManager.setAsFrameless();
        }
        await _syncWindowMode();
      }
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('Le mode plein écran est indisponible.')),
          ),
        );
      }
    } finally {
      _changingFullscreen = false;
    }
  }

  bool _handleWindowKey(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (event is! KeyDownEvent ||
        keys.isAltPressed ||
        keys.isControlPressed ||
        keys.isMetaPressed ||
        keys.isShiftPressed) {
      return false;
    }
    final toggle = event.logicalKey == LogicalKeyboardKey.f11;
    final exit =
        event.logicalKey == LogicalKeyboardKey.escape &&
        windowFullscreen &&
        Navigator.maybeOf(context)?.canPop() == false;
    if (!toggle && !exit) return false;
    unawaited(_toggleFullscreen());
    return true;
  }

  @override
  void onTrayIconMouseDown() {
    windowManager.show();
    windowManager.focus();
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem item) {
    if (item.key == 'show') onTrayIconMouseDown();
    if (item.key == 'site') c.open(c.webUrl);
    if (item.key == 'restart') c.restart();
    if (item.key == 'stop') c.stop();
    if (item.key == 'exit') {
      trayManager.destroy();
      windowManager.destroy();
    }
  }

  @override
  void dispose() {
    c.removeListener(changed);
    RegieLang.code.removeListener(_languageChanged);
    alertCenter.removeListener(_alertsChanged);
    alertCenter.dispose();
    search.dispose();
    searchFocus.dispose();
    if (widget.native) {
      HardwareKeyboard.instance.removeHandler(_handleWindowKey);
      windowManager.removeListener(this);
    }
    if (widget.native && !c.demo) {
      trayManager.removeListener(this);
    }
    super.dispose();
  }

  Json get system => object(c.snapshot['system']);
  List<Json> list(String key) => objects(c.snapshot[key]);
  bool match(Json item) =>
      query.isEmpty ||
      item.toString().toLowerCase().contains(query.toLowerCase());
  bool get data => c.snapshot.isNotEmpty;
  bool get pageIsSearchable => const {1, 2, 4, 5, 7, 8, 10, 11}.contains(page);

  // Changer de langue reconstruit tout ce que la console affiche, sans perdre son état.
  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: ValueKey('regie-shell-${RegieLang.code.value}'),
    child: _content(context),
  );

  Widget _content(BuildContext context) => Shortcuts(
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.keyF, control: true): ActivateIntent(),
    },
    child: Actions(
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            if (pageIsSearchable) searchFocus.requestFocus();
            return null;
          },
        ),
      },
      child: Scaffold(
        body: windowFrame(
          _showWizard
              ? FirstRunWizard(
                  controller: c,
                  onDone: () => setState(() => _wizardDismissed = true),
                )
              : Column(
            children: [
              masthead(),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    sidebar(),
                    Expanded(
                      child: Column(
                        children: [
                          if (page != 0) header(),
                          if (c.error.isNotEmpty) connectionNotice(),
                          Expanded(
                            child: AnimatedSwitcher(
                              duration: MediaQuery.disableAnimationsOf(context)
                                  ? Duration.zero
                                  : motionStandard,
                              switchInCurve: motionCurve,
                              switchOutCurve: Curves.easeIn,
                              transitionBuilder: (child, animation) =>
                                  FadeTransition(
                                    opacity: animation,
                                    child: child,
                                  ),
                              layoutBuilder: (current, previous) => Stack(
                                fit: StackFit.expand,
                                children: [
                                  ...previous,
                                  if (current != null) current,
                                ],
                              ),
                              child: KeyedSubtree(
                                key: ValueKey(page),
                                child: content(),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              footer(),
            ],
          ),
        ),
      ),
    ),
  );

  Widget windowFrame(Widget content) {
    if (!widget.native) return content;
    final resize = !windowMaximized && !windowFullscreen;
    return DragToResizeArea(
      resizeEdgeSize: 6,
      enableResizeEdges: resize ? null : const [],
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: resize ? Border.all(color: line) : null,
        ),
        child: content,
      ),
    );
  }

  String get serverDisplayName {
    final custom = c.config['regieServerName'];
    if (custom is String && custom.trim().isNotEmpty) return custom.trim();
    final hostname = system['hostname'];
    return hostname == null ? tr('Serveur maison') : '$hostname';
  }

  Future<void> _renameServerDisplay() async {
    var name = serverDisplayName;
    final chosen = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Personnaliser l’en-tête')),
        content: SizedBox(
          width: 410,
          child: TextFormField(
            initialValue: name,
            autofocus: true,
            maxLength: 48,
            onChanged: (value) => name = value,
            onFieldSubmitted: (value) =>
                Navigator.of(context).pop(value.trim()),
            decoration: InputDecoration(
              labelText: tr('Nom affiché dans Régie'),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(''),
            child: Text(tr('Nom d’origine')),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('Annuler')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(name.trim()),
            child: Text(tr('Enregistrer')),
          ),
        ],
      ),
    );
    if (!mounted || chosen == null) return;
    try {
      await c.save({'regieServerName': chosen});
    } on FileSystemException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('Impossible d’enregistrer le nom affiché.')),
          ),
        );
      }
    }
  }

  Widget masthead() => RegieMasthead(
    serverName: serverDisplayName,
    status: c.online
        ? tr('En ligne')
        : c.launching
        ? tr('Démarrage…')
        : tr('Hors ligne'),
    statusColor: c.online ? green : warning,
    port: (c.snapshot['port'] as num?)?.toInt() ?? c.port,
    native: widget.native,
    maximized: windowMaximized,
    onToggleMaximized: _toggleMaximized,
    onOpen: () => c.open(c.webUrl),
    onCommunity: () => unawaited(c.open(communityUrl)),
    fullscreen: windowFullscreen,
    onToggleFullscreen: _toggleFullscreen,
    serverActions: RegieServerMenu(
      online: c.online,
      busy: c.busy,
      canStart: !c.busy && !c.launching,
      canDefer: c.snapshot['restart_supported'] == true,
      restartQueued: c.restartQueued,
      onSelected: (action) {
        switch (action) {
          case RegieServerAction.rename:
            unawaited(_renameServerDisplay());
          case RegieServerAction.start:
            unawaited(c.start());
          case RegieServerAction.deferredRestart:
            c.toggleIdleRestart();
          case RegieServerAction.restart:
            unawaited(c.restart());
          case RegieServerAction.stop:
            unawaited(c.stop());
        }
      },
    ),
  );

  Widget sidebar() {
    final expanded = MediaQuery.sizeOf(context).width >= 1180;
    return Container(
      width: expanded ? 214 : 72,
      decoration: const BoxDecoration(
        color: rail,
        border: Border(right: BorderSide(color: lineSoft)),
      ),
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          expanded ? 12 : 10,
          13,
          expanded ? 12 : 10,
          14,
        ),
        children: [
          for (final (group, items) in railGroups) ...[
            if (expanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 0, 6),
                child: Text(
                  group,
                  style: const TextStyle(
                    color: subtle,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            else if (group != railGroups.first.$1)
              const Divider(height: 16, indent: 9, endIndent: 9),
            for (final index in items) navigationItem(index, expanded),
          ],
        ],
      ),
    );
  }

  Widget navigationItem(int index, bool expanded) {
    final selected = page == index;
    final incidentCount = c.online && c.incidentsLoaded ? c.alerts.length : 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Semantics(
        label: expanded ? null : titles[index],
        selected: selected,
        child: Tooltip(
          message: titles[index],
          excludeFromSemantics: true,
          child: TextButton(
            key: ValueKey('nav-$index'),
            onPressed: () => openPage(index),
            style: TextButton.styleFrom(
              backgroundColor: selected ? accentSoft : null,
              foregroundColor: selected ? accent : muted,
              minimumSize: const Size(0, 39),
              padding: EdgeInsets.symmetric(
                horizontal: expanded ? 10 : 0,
                vertical: 6,
              ),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radiusSm),
              ),
            ),
            child: Row(
              mainAxisAlignment: expanded
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              children: [
                Icon(icons[index], size: 19),
                if (expanded) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      titles[index],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (index == 9 && incidentCount > 0) ...[
                    const SizedBox(width: 5),
                    dot(warning, size: 6),
                  ],
                  if (index == 15 && alertCenter.unread > 0) ...[
                    const SizedBox(width: 5),
                    dot(warning, size: 6),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget header() => Padding(
    padding: const EdgeInsets.fromLTRB(24, 24, 24, 17),
    child: Row(
      children: [
        Expanded(
          child: Text(
            titles[page],
            style: const TextStyle(
              fontSize: 30,
              letterSpacing: -.9,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (pageIsSearchable)
          SizedBox(
            width: 218,
            child: TextField(
              controller: search,
              focusNode: searchFocus,
              onChanged: (value) => setState(() => query = value),
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                hintText: tr('Rechercher…'),
                prefixIcon: const Icon(Icons.search_rounded, size: 18),
                suffixIcon: const Tooltip(
                  message: 'Ctrl F',
                  child: Icon(Icons.keyboard_rounded, size: 15),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget connectionNotice() => Padding(
    padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
    child: box(
      Row(
        children: [
          const Icon(Icons.info_outline, size: 18, color: gold),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              c.error,
              style: const TextStyle(color: gold, fontSize: 12),
            ),
          ),
          IconButton(
            tooltip: tr('Actualiser la connexion'),
            onPressed: c.refresh,
            icon: const Icon(Icons.refresh, size: 18),
          ),
        ],
      ),
      padding: 8,
    ),
  );

  Widget footer() => Container(
    height: 35,
    padding: const EdgeInsets.symmetric(horizontal: 22),
    decoration: const BoxDecoration(
      color: rail,
      border: Border(top: BorderSide(color: line)),
    ),
    child: Row(
      children: [
        dot(c.online ? green : gold, size: 6),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            c.status,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: foreground, fontSize: 11),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            c.online
                ? tr('PID {pid} · Actif depuis {time}', {
                    'pid': '${c.snapshot['pid']}',
                    'time': duration(number(c.snapshot['uptime'])),
                  })
                : '',
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: muted, fontSize: 10),
          ),
        ),
        const SizedBox(width: 12),
        const SizedBox(height: 13, child: VerticalDivider(width: 1)),
        const SizedBox(width: 12),
        Text(
          c.demo ? tr('DÉMONSTRATION') : tr('Actualisation · 2 s'),
          style: const TextStyle(color: muted, fontSize: 9),
        ),
      ],
    ),
  );

  Widget content() {
    if (page == 10) {
      return AccountsView(
        controller: c,
        query: query,
        createRequest: createAccountRequest,
        onInvitationSettings: () => _openSettingsSection(
          ServerSettingsSection.household,
          _householdSettings,
        ),
      );
    }
    if (page == 6) return settings();
    final child = switch (page) {
      0 => DashboardView(
        controller: c,
        serverName: serverDisplayName,
        onCreateAccount: () => openPage(10, createAccount: true),
        onConfigureTmdb: () => _openSettingsSection(
          ServerSettingsSection.libraries,
          _tmdbSettings,
        ),
        onOpen: (target) => openPage(switch (target) {
          DashboardDestination.performance => 3,
          DashboardDestination.sessions => 1,
          DashboardDestination.incidents => 9,
          DashboardDestination.tasks => 4,
          DashboardDestination.libraries => 7,
          DashboardDestination.accounts => 10,
        }),
      ),
      1 => sessions(),
      2 => downloads(),
      3 => DetailedTelemetry(snapshot: c.online ? c.snapshot : const {}),
      4 => Column(
        children: [
          tasks(),
          const SizedBox(height: 26),
          ProcessesView(snapshot: c.snapshot, query: query),
        ],
      ),
      5 => JournalView(
        entries: c.journalEntries,
        snapshot: c.snapshot,
        online: c.online,
        controller: c,
        onOpenPlaybacks: () => openPage(1),
        query: query,
        onExport: export,
        loading: c.journalLoading,
        loadError: c.journalError,
        connections: c.connections,
        connectionsSupported: c.connectionsSupported,
        connectionsLoading: c.connectionsLoading,
        connectionsError: c.connectionsError,
        locationAvailable: c.connectionLocationAvailable,
        connectionsHasMore: c.connectionsHasMore,
        onLoadOlderConnections: () => unawaited(c.loadConnections(older: true)),
      ),
      7 => ManagementView(controller: c, query: query),
      8 => ManagementView(
        controller: c,
        query: query,
        requestsOnly: true,
      ),
      9 => incidents(),
      11 => WatchHistoryView(controller: c, query: query),
      12 => MatchFixView(controller: c),
      13 => ScheduleView(controller: c),
      14 => RemoteAccessView(controller: c),
      15 => AlertsView(center: alertCenter, onOpenIncidents: () => openPage(9)),
      _ => const SizedBox.shrink(),
    };
    if (page == 5) return _JournalScroll(child: child);
    return SingleChildScrollView(
      key: PageStorageKey(page),
      padding: EdgeInsets.fromLTRB(24, page == 0 ? 20 : 0, 24, 26),
      child: child,
    );
  }

  Widget incidents() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 14,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.icon(
            onPressed:
                c.online && !c.busy && c.snapshot['restart_supported'] == true
                ? c.toggleIdleRestart
                : null,
            icon: Icon(
              c.restartQueued ? Icons.cancel_outlined : Icons.schedule,
            ),
            label: Text(
              c.restartQueued
                  ? tr('Annuler le redémarrage')
                  : tr('Redémarrer après les lectures'),
            ),
          ),
          if (c.restartQueued)
            Text(
              tr('En attente de la fin des lectures. Garde la console ouverte.'),
            ),
          IconButton(
            tooltip: tr('Actualiser'),
            onPressed: c.online ? c.loadIncidents : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      const SizedBox(height: 20),
      updateCenter(),
      const SizedBox(height: 20),
      for (final period in c.playbackHealth) ...[
        Text(
          tr('Bilan des lectures sur {days} jours', {
            'days': '${period['days']}',
          }),
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        Text(
          tr('{total} signalements envoyés par les utilisateurs', {
            'total': '${period['total']}',
          }),
        ),
        for (final category in objects(period['categories']))
          Text('${_playbackCategory(category['kind'])} · ${category['count']}'),
        for (final start in objects(period['starts']))
          Text(
            tr(
              '{device} · démarrage moyen {average} s sur {samples} mesures signalées',
              {
                'device': '${start['device']}',
                'average': '${start['average']}',
                'samples': '${start['samples']}',
              },
            ),
          ),
        const SizedBox(height: 12),
      ],
      Text(
        tr('Alertes opérateur'),
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
      ),
      if (c.alerts.isEmpty) Text(tr('Aucune alerte récente.')),
      for (final item in c.alerts)
        ListTile(
          leading: const Icon(Icons.warning_amber_rounded),
          title: Text('${item['kind']} · ${item['status']}'),
          subtitle: Text('${item['detail']}'),
        ),
      const SizedBox(height: 20),
      Text(
        tr('Signalements de lecture'),
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
      ),
      if (c.reports.isEmpty) Text(tr('Aucun signalement récent.')),
      for (final item in c.reports)
        ExpansionTile(
          title: Text('#${item['id']} · ${item['title']}'),
          subtitle: Text(
            '${item['account']} · ${item['device']} · ${item['position']} s · ${item['mode']}',
          ),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          children: [
            Text(
              tr('Motif {category} · Audio {audio} · Sous-titres {subtitles}', {
                'category': '${item['category']}',
                'audio': '${item['audio']}',
                'subtitles': '${item['subtitles']}',
              }),
            ),
            if ('${item['note']}'.isNotEmpty) SelectableText('${item['note']}'),
            ...playbackTimeline(item),
          ],
        ),
    ],
  );

  String _playbackCategory(dynamic key) => switch (key) {
    'video' => tr('Image'),
    'audio' => tr('Son'),
    'subtitles' => tr('Sous-titres'),
    'buffering' => tr('Coupures et chargement'),
    _ => tr('Autres'),
  };

  Widget updateCenter() {
    final catalog = object(c.snapshot['catalog']);
    final releases = object(catalog['releases']);
    String packageLine(String channel, {String? installed}) {
      final release = object(releases[channel]);
      return [
        if (installed != null) tr('Version locale {v}', {'v': installed}),
        if (release['published'] != null)
          tr('Publiée {v}', {'v': '${release['published']}'})
        else if (release['latest_package'] != null)
          tr('Paquet local {v}', {'v': '${release['latest_package']}'})
        else
          tr('Aucun paquet détecté'),
        if (release['previous'] != null)
          tr('Archive {v}', {'v': '${release['previous']}'}),
      ].join(' · ');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tr('Centre de mises à jour'),
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        ListTile(
          dense: true,
          title: Text(tr('Serveur')),
          subtitle: Text(
            [
              releases['server'] == null
                  ? tr('Version en attente')
                  : '${releases['server']}',
              c.online ? tr('En ligne') : tr('Hors ligne'),
            ].join(' · '),
          ),
        ),
        ListTile(
          dense: true,
          title: Text(tr('Console Windows')),
          subtitle: Text(packageLine('console', installed: consoleVersion)),
        ),
        ListTile(
          dense: true,
          title: Text(tr('Lecteur Windows')),
          subtitle: Text(packageLine('windows')),
        ),
        ListTile(
          dense: true,
          title: Text(tr('Android et Android TV')),
          subtitle: Text(packageLine('android')),
        ),
      ],
    );
  }

  List<Widget> playbackTimeline(Json item) {
    final events =
        [
          for (final event in objects(item['trace']))
            {...event, 'source': 'Serveur'},
          for (final event in objects(item['timeline']))
            {...event, 'source': 'Lecteur'},
        ]..sort(
          (a, b) =>
              ((a['time'] as num?) ?? 0).compareTo((b['time'] as num?) ?? 0),
        );
    if (events.isEmpty) {
      return [Text(tr('Aucun événement de lecture pour cette session.'))];
    }
    String description(Json event) {
      if (event['source'] == 'Serveur') {
        return '${event['route']} · HTTP ${event['http']} · ${event['result']} · ${event['mode']} · ${event['ms']} ms';
      }
      return switch (event['kind']) {
        'start' => tr('Ouverture du lecteur'),
        'playing' => tr('Première image en lecture'),
        'buffer-empty' => tr('Tampon vide'),
        'buffer-end' => tr('Reprise après le tampon'),
        'seek' => tr('Saut à {position} s', {'position': '${event['position']}'}),
        'error' => tr('Erreur vidéo {value}', {'value': '${event['value']}'}),
        'mode' => tr('Mode {value}', {'value': '${event['value']}'}),
        'bandwidth' => tr('Débit estimé {value} Mb/s', {
          'value': '${event['value']}',
        }),
        _ => tr('Événement de lecture'),
      };
    }

    final start = (events.first['time'] as num?)?.toDouble() ?? 0;
    return [
      const SizedBox(height: 8),
      Text(tr('Chronologie de la lecture')),
      for (final event in events)
        SelectableText(
          '+${(((event['time'] as num?)?.toDouble() ?? start) - start).toStringAsFixed(1)} s'
          '   ${_eventSource(event)}   ${description(event)}',
        ),
    ];
  }

  // La source reste « Serveur » / « Lecteur » en interne ; seul l'affichage est traduit.
  String _eventSource(Json event) =>
      event['source'] == 'Serveur' ? tr('Serveur') : tr('Lecteur');

  Widget layoutPlaybacks(List<Json> devices) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = 10.0;
      final capacity = ((constraints.maxWidth + gap) / 245).floor().clamp(1, 4);
      final columns = math.min(capacity, devices.length);
      final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final device in devices)
            SizedBox(
              width: width,
              child: LivePlaybackCard(
                key: ValueKey(device['device']),
                device: device,
                controller: c,
              ),
            ),
        ],
      );
    },
  );

  List<Json> get activeDevices =>
      c.online ? currentPlaybacks(c.snapshot) : const [];

  Widget sessions() {
    final active = activeDevices;
    final activeKeys = active.map((device) => device['device']).toSet();
    final matching = list('devices').where(match);
    final matches = active.where(match).toList();
    final others = matching.where(
      (device) => !activeKeys.contains(device['device']),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (matches.isNotEmpty) ...[
          section(tr('En cours'), ''),
          const SizedBox(height: 12),
          layoutPlaybacks(matches),
          const SizedBox(height: 18),
        ],
        section(
          tr('Les écrans du foyer'),
          tr('Appareils vus au cours des dernières minutes'),
        ),
        const SizedBox(height: 18),
        if (matching.isEmpty)
          box(
            empty(
              tr('Aucun appareil connecté ne correspond à cette recherche.'),
              icon: Icons.devices_other,
            ),
          ),
        for (final d in others)
          Padding(padding: const EdgeInsets.only(bottom: 12), child: device(d)),
        if (list('watching').isNotEmpty) ...[
          const SizedBox(height: 20),
          section(
            tr('Présence vidéo'),
            tr('Dernières positions signalées'),
          ),
          const SizedBox(height: 14),
          for (final d in list('watching').where(match))
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: box(
                Row(
                  children: [
                    const Icon(Icons.movie_outlined, color: gold),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        '${d['username'] ?? ''}  ·  ${d['label'] ?? ''}',
                      ),
                    ),
                    Text(
                      duration(number(d['position'])),
                      style: const TextStyle(color: muted),
                    ),
                  ],
                ),
              ),
            ),
        ],
        const SizedBox(height: 12),
        Text(
          tr(
            'Les lectures web et mobiles s’affichent quand leur application signale son activité. Un appareil silencieux disparaît automatiquement.',
          ),
          style: const TextStyle(color: muted, fontSize: 11),
        ),
      ],
    );
  }

  Widget device(Json d) {
    final now = object(d['now']);
    final noPlayback = tr('Aucune lecture');
    final title =
        '${now['title'] ?? (d['view'] == null || d['view'] == '' ? noPlayback : d['view'])}';
    final art =
        '${now['artist'] ?? now['series_title'] ?? now['subtitle'] ?? ''}';
    final kind = '${d['kind'] ?? ''}';
    final playing = d['state'] == 'playing';
    return box(
      Row(
        children: [
          Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              color: green.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(
              kind == 'tv'
                  ? Icons.tv
                  : kind == 'web'
                  ? Icons.desktop_windows_outlined
                  : Icons.phone_android,
              color: green,
              size: 23,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  d['username'] == null ? tr('Invité') : '${d['username']}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 5),
                Text(
                  d['name'] == null ? tr('Appareil') : '${d['name']}',
                  style: const TextStyle(color: muted, fontSize: 11),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (art.isNotEmpty)
                  Text(art, style: const TextStyle(color: muted, fontSize: 11)),
                const SizedBox(height: 9),
                progress(
                  number(now['position']) /
                      math.max(1, number(now['duration'])),
                  green,
                ),
              ],
            ),
          ),
          const SizedBox(width: 24),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              pill(
                playing
                    ? tr('En lecture')
                    : now.isEmpty
                    ? tr('Disponible')
                    : tr('En pause'),
                playing ? green : muted,
              ),
              const SizedBox(height: 7),
              Text(
                '${duration(number(now['position']))} / ${duration(number(now['duration']))}',
                style: const TextStyle(color: muted, fontSize: 10),
              ),
            ],
          ),
        ],
      ),
      padding: 18,
    );
  }

  Widget downloads() {
    final workers = object(c.snapshot['workers']);
    final paused = workers['paused'] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        box(
          Row(
            children: [
              const Icon(Icons.verified_user_outlined, color: green, size: 25),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('La lecture garde la priorité'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      paused
                          ? tr(
                              'Nouveaux travaux différés · transferts actifs limités à 128 Kio/s.',
                            )
                          : tr(
                              'Débit réduit automatiquement pendant une lecture. Les recherches et téléchargements tournent hors du serveur.',
                            ),
                      style: const TextStyle(color: muted, fontSize: 11),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 20),
              OutlinedButton.icon(
                onPressed: c.online
                    ? () => c.command('/pause', {'paused': !paused})
                    : null,
                icon: Icon(paused ? Icons.play_arrow : Icons.pause, size: 17),
                label: Text(
                  paused ? tr('Reprendre') : tr('Différer les travaux'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        section(
          tr('File des téléchargements'),
          tr('{running} en cours · {queued} en attente', {
            'running': list(
              'downloads',
            ).where((d) => d['status'] == 'running').length,
            'queued': list(
              'downloads',
            ).where((d) => d['status'] == 'queued').length,
          }),
        ),
        const SizedBox(height: 16),
        if (list('downloads').where(match).isEmpty)
          box(
            empty(
              tr('La file des téléchargements est vide.'),
              icon: Icons.download_done,
            ),
          ),
        for (final j in list('downloads').where(match))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: box(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        j['kind'] == 'track'
                            ? Icons.music_note_outlined
                            : Icons.video_library_outlined,
                        color: gold,
                        size: 23,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              j['title'] == null
                                  ? tr('Téléchargement #{id}', {
                                      'id': '${j['id']}',
                                    })
                                  : '${j['title']}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              '${j['user'] ?? ''}  ·  ${j['channel'] ?? j['kind'] ?? ''}',
                              style: const TextStyle(
                                color: muted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      pill(
                        jobName('${j['status']}'),
                        j['status'] == 'error'
                            ? red
                            : j['status'] == 'done'
                            ? green
                            : gold,
                      ),
                      if (['queued', 'running'].contains(j['status']))
                        IconButton(
                          tooltip: tr('Annuler ce téléchargement'),
                          onPressed: () =>
                              c.command('/cancel', {'id': j['id']}),
                          icon: const Icon(Icons.close, size: 18),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  progress(
                    number(j['pct']) / 100,
                    j['status'] == 'error' ? red : gold,
                  ),
                  const SizedBox(height: 9),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${j['error'] ?? j['phase'] ?? ''}',
                          style: TextStyle(
                            fontSize: 11,
                            color: j['status'] == 'error' ? red : muted,
                          ),
                        ),
                      ),
                      Text(
                        '${number(j['pct']).toStringAsFixed(0)}%',
                        style: const TextStyle(fontSize: 11, color: muted),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget tasks() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (object(c.snapshot['catalog']).isNotEmpty) ...[
        box(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              section(
                tr('Bibliothèques enregistrées'),
                tr('Comptages de l’index · actualisation toutes les 30 secondes'),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 30,
                runSpacing: 20,
                children: [
                  for (final entry in object(c.snapshot['catalog']).entries)
                    if (entry.value is num)
                      SizedBox(
                        width: 105,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${entry.value}',
                              style: const TextStyle(
                                fontSize: 24,
                                color: gold,
                                fontWeight: FontWeight.w300,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              entry.key,
                              style: const TextStyle(
                                color: muted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                ],
              ),
              if (object(
                object(c.snapshot['catalog'])['local_disk'],
              ).isNotEmpty) ...[
                const SizedBox(height: 18),
                Text(
                  tr('Disque système : {free} libres', {
                    'free': bytes(
                      number(
                        object(
                          object(c.snapshot['catalog'])['local_disk'],
                        )['free'],
                      ),
                    ),
                  }),
                  style: const TextStyle(color: muted, fontSize: 11),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),
      ],
      section(
        tr('Traitements autonomes'),
        tr('État des travailleurs du serveur'),
      ),
      const SizedBox(height: 16),
      for (final t in list('tasks').where(match))
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: box(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.hub_outlined, color: gold, size: 25),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${t['name']}',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 9),
                      Text(
                        t['phase'] == null && t['detail'] == null
                            ? tr('En veille')
                            : '${t['phase'] ?? t['detail']}',
                        style: const TextStyle(color: muted),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 16,
                        runSpacing: 6,
                        children: [
                          for (final key in [
                            'movies',
                            'series',
                            'episodes',
                            'done',
                            'total',
                            'processed',
                            'errors',
                          ])
                            if (t[key] != null)
                              Text(
                                RegieLang.isEn
                                    ? '$key: ${t[key]}'
                                    : '$key : ${t[key]}',
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 10,
                                ),
                              ),
                        ],
                      ),
                    ],
                  ),
                ),
                pill(
                  t['running'] == true ? tr('Actif') : tr('En veille'),
                  t['running'] == true ? green : muted,
                ),
              ],
            ),
          ),
        ),
      if (list('tasks').isEmpty)
        box(empty(tr('Les tâches apparaîtront après connexion.'))),
      const SizedBox(height: 18),
      box(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            section(
              tr('Stockage protégé'),
              tr('Vérifications dans des processus séparés'),
            ),
            const SizedBox(height: 18),
            Text(
              data
                  ? tr(
                      '{active} / 4 processus · {cached} résultats en cache · délai {timeout} s par opération',
                      {
                        'active': '${object(c.snapshot['storage'])['active']}',
                        'cached': '${object(c.snapshot['storage'])['cached']}',
                        'timeout': '${object(c.snapshot['storage'])['timeout']}',
                      },
                    )
                  : tr('En attente de mesures'),
              style: const TextStyle(color: gold),
            ),
            const SizedBox(height: 10),
            Text(
              tr(
                'Les requêtes identiques partagent un résultat. Un partage lent passe temporairement en attente sans bloquer toute l’interface.',
              ),
              style: const TextStyle(color: muted, fontSize: 12),
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      OutlinedButton.icon(
        onPressed: () => c.open('${c.webUrl}/#admin'),
        icon: const Icon(Icons.open_in_new, size: 16),
        label: Text(tr('Ouvrir l’administration de la bibliothèque')),
      ),
    ],
  );

  Future<void> export() async {
    try {
      final file = await c.export();
      await c.open(File(file).parent.path);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('Diagnostic enregistré : {file}', {'file': file})),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  Future<void> _saveConsoleSetting(Json values) async {
    try {
      await c.save(values);
    } on FileSystemException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('Impossible d’enregistrer le réglage de Régie.')),
          ),
        );
      }
    }
  }

  Widget settings() => ServerSettingsView(
    section: _settingsSection,
    onSelect: (section) => setState(() => _settingsSection = section),
    children: switch (_settingsSection) {
      ServerSettingsSection.general => [
        _startupSettings(),
        _languageSettings(),
        ServerSettingsCard(
          title: tr('Communauté CinéVault'),
          subtitle: tr('Entraide, idées et nouveautés, sur {site}.', {
            'site': communitySite,
          }),
          icon: Icons.forum_outlined,
          children: [
            Text(
              tr(
                'Une question, un problème ou une idée pour CinéVault? Rejoins la communauté pour trouver de l’aide, partager tes idées et suivre les nouveautés.',
              ),
              style: const TextStyle(color: muted, fontSize: 12, height: 1.4),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: const ValueKey('settings-community'),
                onPressed: () => unawaited(c.open(communityUrl)),
                icon: const Icon(Icons.open_in_new_rounded, size: 17),
                label: Text(tr('Rejoindre la communauté')),
              ),
            ),
          ],
        ),
      ],
      ServerSettingsSection.network => [
        ServerSettingsCard(
          title: tr('Connexion et lancement'),
          subtitle: tr('Dossier, interpréteur et port du serveur CinéVault.'),
          icon: Icons.dns_outlined,
          children: [
            configField(tr('Dossier du serveur'), 'root', c.root),
            const SizedBox(height: 15),
            configField(tr('Exécutable Python'), 'python', c.python),
            const SizedBox(height: 15),
            configField(tr('Port du serveur'), 'port', '${c.port}'),
            const SizedBox(height: 13),
            Text(
              tr(
                'Choisis le dossier qui contient le serveur et ses dépendances. Régie peut aussi se connecter à un serveur déjà lancé.',
              ),
              style: const TextStyle(color: muted, fontSize: 12),
            ),
          ],
        ),
        readerSetup(),
        _runtimeCard(
          tr('Capacité HTTP'),
          tr('Traitement des connexions simultanées.'),
          Icons.hub_outlined,
          const [RuntimeSetting.apiThreads],
        ),
      ],
      ServerSettingsSection.household => [
        SignupPolicySettings(controller: c),
        HouseholdSettings(
          key: _householdSettings,
          controller: c,
          onSave: _saveConsoleSetting,
        ),
        ServerSettingsCard(
          title: tr('Membres du foyer'),
          subtitle: tr('Gère les profils et leurs accès aux bibliothèques.'),
          icon: Icons.manage_accounts_outlined,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => openPage(10),
                icon: const Icon(Icons.people_alt_outlined, size: 17),
                label: Text(tr('Gérer les comptes')),
              ),
            ),
          ],
        ),
      ],
      ServerSettingsSection.libraries => [
        _runtimeCard(
          tr('Indexation de la médiathèque'),
          tr('Surveillance des dossiers et détection des nouveaux médias.'),
          Icons.library_add_check_outlined,
          const [RuntimeSetting.autoIndex, RuntimeSetting.autoIndexSeconds],
          action: OutlinedButton.icon(
            onPressed: () => openPage(7),
            icon: const Icon(Icons.storage_rounded, size: 17),
            label: Text(tr('Gérer les bibliothèques')),
          ),
        ),
        TmdbSettings(key: _tmdbSettings, controller: c),
        RecordingSettings(key: const ValueKey('recording-settings'), controller: c),
      ],
      ServerSettingsSection.transcoding => [TranscodingSettings(controller: c)],
      ServerSettingsSection.maintenance => [
        _runtimeCard(
          tr('Préparation des médias'),
          tr('Analyses lancées en arrière-plan par le serveur.'),
          Icons.schedule_rounded,
          const [
            RuntimeSetting.prepareSegments,
            RuntimeSetting.segmentsNightOnly,
            RuntimeSetting.prepareSubtitles,
          ],
          action: OutlinedButton.icon(
            onPressed: () => openPage(4),
            icon: const Icon(Icons.layers_outlined, size: 17),
            label: Text(tr('Voir les tâches de fond')),
          ),
        ),
        _runtimeCard(
          tr('Sauvegardes et cache'),
          tr(
            'Conservation des sauvegardes d’index et entretien du cache d’images.',
          ),
          Icons.inventory_2_outlined,
          const [RuntimeSetting.retainedBackups, RuntimeSetting.imageCacheMiB],
        ),
        _downloadBudgetSettings(),
      ],
      ServerSettingsSection.diagnostics => [
        _runtimeCard(
          tr('Journalisation'),
          tr('Détail des requêtes traitées par le serveur.'),
          Icons.terminal_rounded,
          const [RuntimeSetting.httpAccessLog],
        ),
        _diagnosticSettings(),
      ],
    },
  );

  Widget _runtimeCard(
    String title,
    String subtitle,
    IconData icon,
    List<RuntimeSetting> options, {
    Widget? action,
  }) => ServerSettingsCard(
    title: title,
    subtitle: subtitle,
    icon: icon,
    children: [
      RuntimeSettingsRows(controller: c, options: options),
      if (action != null) ...[
        const SizedBox(height: 14),
        Align(alignment: Alignment.centerLeft, child: action),
      ],
    ],
  );

  Widget _startupSettings() => ServerSettingsCard(
    title: tr('Démarrage'),
    subtitle: tr('Lancement du serveur et de la console.'),
    icon: Icons.power_settings_new_rounded,
    children: [
      setting(
        tr('Démarrer avec Windows'),
        c.startFullscreen
            ? tr('Ouvre Régie en plein écran à la connexion Windows.')
            : tr(
                'Ouvre Régie dans la zone de notification à la connexion Windows.',
              ),
        startup,
        (value) async {
          try {
            await c.setStartup(value);
            if (mounted) setState(() => startup = value);
          } catch (error) {
            if (mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text('$error')));
            }
          }
        },
      ),
      const Divider(height: 28),
      setting(
        tr('Démarrer en plein écran'),
        tr(
          'Appliqué à la prochaine ouverture de Régie. F11 ou Échap pour quitter ce mode.',
        ),
        c.startFullscreen,
        (value) => _saveConsoleSetting({'startFullscreen': value}),
      ),
      const Divider(height: 28),
      setting(
        tr('Lancer automatiquement le serveur'),
        tr(
          'Au lancement de la console, sauf si un serveur répond déjà sur le port configuré.',
        ),
        c.autoStart,
        (value) => _saveConsoleSetting({'autoStart': value}),
      ),
      const Divider(height: 28),
      setting(
        tr('Réduire dans la zone de notification'),
        tr(
          'Fermer la fenêtre masque la console. Le serveur continue de fonctionner.',
        ),
        c.closeToTray,
        (value) => _saveConsoleSetting({'closeToTray': value}),
      ),
      const Divider(height: 28),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: _renameServerDisplay,
          icon: const Icon(Icons.badge_outlined, size: 17),
          label: Text(tr('Modifier le nom affiché dans Régie')),
        ),
      ),
    ],
  );

  // « Français » et « English » restent écrits dans leur propre langue.
  Widget _languageSettings() => ServerSettingsCard(
    key: const ValueKey('settings-language'),
    title: tr('Langue'),
    subtitle: tr('Langue de l’interface de Régie.'),
    icon: Icons.translate_rounded,
    children: [
      InputDecorator(
        decoration: InputDecoration(labelText: tr('Langue')),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: const ValueKey('settings-language-choice'),
            value: RegieLang.pref,
            isDense: true,
            isExpanded: true,
            items: [
              DropdownMenuItem(
                value: '',
                child: Text(tr('Automatique (langue de l’appareil)')),
              ),
              const DropdownMenuItem(value: 'fr', child: Text('Français')),
              const DropdownMenuItem(value: 'en', child: Text('English')),
            ],
            onChanged: (value) {
              if (value != null) unawaited(RegieLang.setPref(value));
            },
          ),
        ),
      ),
      const SizedBox(height: 7),
      Text(
        tr(
          'Automatique suit la langue de Windows. Le serveur répond aussi dans cette langue.',
        ),
        style: const TextStyle(color: muted, fontSize: 12),
      ),
    ],
  );

  Widget _downloadBudgetSettings() {
    final budget =
        (pendingBudget ??
                number(object(c.snapshot['workers'])['download_mbps'] ?? 8))
            .clamp(1, 32)
            .toDouble();
    return ServerSettingsCard(
      title: tr('Budget des téléchargements'),
      subtitle: tr('Limite globale, réduite automatiquement pendant une lecture.'),
      icon: Icons.downloading_rounded,
      children: [
        Row(
          children: [
            Expanded(
              child: Slider(
                value: budget,
                min: 1,
                max: 32,
                divisions: 31,
                label: '${budget.round()} ${cvUnit('Mio/s')}',
                onChanged: c.online
                    ? (value) => setState(() => pendingBudget = value)
                    : null,
                onChangeEnd: c.online
                    ? (value) async {
                        await c.command('/budget', {'mbps': value.round()});
                        if (mounted) setState(() => pendingBudget = null);
                      }
                    : null,
              ),
            ),
            SizedBox(
              width: 70,
              child: Text(
                '${budget.round()} ${cvUnit('Mio/s')}',
                style: const TextStyle(color: gold),
              ),
            ),
          ],
        ),
        Text(
          tr(
            'Tu peux différer les nouveaux travaux et annuler les transferts actifs dans Téléchargements.',
          ),
          style: const TextStyle(color: muted, fontSize: 12),
        ),
      ],
    );
  }

  Widget _diagnosticSettings() => ServerSettingsCard(
    title: tr('Outils de diagnostic'),
    subtitle: tr(
      'Consulte les incidents, ouvre les fichiers locaux ou exporte un rapport.',
    ),
    icon: Icons.monitor_heart_outlined,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: () => openPage(5),
            icon: const Icon(Icons.receipt_long_outlined, size: 17),
            label: Text(tr('Ouvrir les journaux')),
          ),
          OutlinedButton.icon(
            onPressed: () => openPage(9),
            icon: const Icon(Icons.warning_amber_rounded, size: 17),
            label: Text(tr('Voir les incidents')),
          ),
          OutlinedButton.icon(
            onPressed: () => c.open('${c.root}/logs'),
            icon: const Icon(Icons.folder_open, size: 17),
            label: Text(tr('Dossier des journaux')),
          ),
          OutlinedButton.icon(
            onPressed: export,
            icon: const Icon(Icons.save_alt, size: 17),
            label: Text(tr('Diagnostic complet')),
          ),
          OutlinedButton.icon(
            onPressed: () => c.open(c.folder.path),
            icon: const Icon(Icons.settings_backup_restore, size: 17),
            label: Text(tr('Préférences locales')),
          ),
        ],
      ),
    ],
  );

  Future<void> findReaderAddresses() async {
    setState(() {
      readingAddresses = true;
      readerAddressError = null;
    });
    try {
      final interfaces = c.demo
          ? const <NetworkInterface>[]
          : await NetworkInterface.list(type: InternetAddressType.IPv4);
      final addresses =
          c.demo
                ? ['192.168.1.50']
                : {
                    for (final item in interfaces)
                      for (final address in item.addresses)
                        if (!address.isLinkLocal && !address.isLoopback)
                          address.address,
                  }.toList()
            ..sort();
      if (mounted) setState(() => readerAddresses = addresses);
    } on SocketException {
      if (mounted) {
        setState(
          () =>
              readerAddressError = tr('Les adresses du réseau sont indisponibles.'),
        );
      }
    } finally {
      if (mounted) setState(() => readingAddresses = false);
    }
  }

  Widget readerSetup() => box(
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        section(
          tr('Connecter les lecteurs'),
          tr('Utilise un compte CinéVault sur chaque appareil.'),
        ),
        const SizedBox(height: 12),
        Text(
          tr(
            'Sur Windows ou Android, saisis l’adresse du serveur dans le lecteur, puis l’identifiant et le mot de passe du membre.',
          ),
        ),
        const SizedBox(height: 6),
        Text(
          tr(
            'Sur Android TV, connecte-toi sur la télé ou confirme le code à six chiffres depuis Paramètres → Connecter une TV sur ton téléphone.',
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: readingAddresses ? null : findReaderAddresses,
          icon: const Icon(Icons.lan_outlined, size: 17),
          label: Text(
            readingAddresses
                ? tr('Recherche…')
                : tr('Afficher les adresses du réseau local'),
          ),
        ),
        if (readerAddressError case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(error, style: const TextStyle(color: muted)),
          ),
        if (readerAddresses case final addresses?) ...[
          if (addresses.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(tr('Aucune adresse IPv4 locale détectée.')),
            ),
          for (final address in addresses)
            Row(
              children: [
                SelectableText(
                  'http://$address:${c.port}',
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                IconButton(
                  tooltip: tr('Copier l’adresse'),
                  icon: const Icon(Icons.copy, size: 16),
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: 'http://$address:${c.port}'),
                    );
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(tr('Adresse copiée'))),
                      );
                    }
                  },
                ),
              ],
            ),
        ],
      ],
    ),
    padding: 15,
  );

  Widget configField(String label, String key, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: const TextStyle(color: muted, fontSize: 11)),
      const SizedBox(height: 8),
      TextFormField(
        key: ValueKey('$key-$value'),
        initialValue: value,
        style: const TextStyle(fontSize: 12),
        onFieldSubmitted: (v) async {
          if (key == 'port') {
            final p = int.tryParse(v);
            if (p == null || p < 1 || p > 65535) return;
            await c.save({key: p});
          } else {
            await c.save({key: v.trim()});
          }
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(tr('Préférence enregistrée'))),
            );
          }
        },
        decoration: InputDecoration(
          suffixIcon: Tooltip(
            message: tr('Appuyer sur Entrée pour enregistrer'),
            child: const Icon(Icons.keyboard_return, size: 17),
          ),
        ),
      ),
    ],
  );

  Widget setting(
    String title,
    String detail,
    bool value,
    ValueChanged<bool> change,
  ) => Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 7),
            Text(detail, style: const TextStyle(color: muted, fontSize: 12)),
          ],
        ),
      ),
      const SizedBox(width: 30),
      Switch(value: value, onChanged: change),
    ],
  );
}

class _JournalScroll extends StatefulWidget {
  const _JournalScroll({required this.child});

  final Widget child;

  @override
  State<_JournalScroll> createState() => _JournalScrollState();
}

class _JournalScrollState extends State<_JournalScroll> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
    controller: _scroll,
    thumbVisibility: true,
    thickness: 5,
    radius: const Radius.circular(8),
    child: ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: SingleChildScrollView(
        key: const PageStorageKey('journaux'),
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 26),
        child: widget.child,
      ),
    ),
  );
}
