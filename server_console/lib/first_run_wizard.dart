import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'tmdb_key.dart';
import 'tmdb_settings.dart';
import 'ui_kit.dart';

/// Faut-il proposer l'assistant ? Seulement à la première installation : aucun
/// administrateur, ou aucun dossier de bibliothèque. Une installation existante
/// (comptes + dossiers déjà là) ne le voit jamais.
bool firstRunNeeded(ServerController c) =>
    c.config['firstRunDone'] != true &&
    !c.demo &&
    c.online &&
    c.accountsLoaded &&
    c.sourcesLoaded &&
    (c.ownerSetupRequired || !hasMediaFolders(c));

bool hasMediaFolders(ServerController c) =>
    c.sources.any((r) => const {'movies', 'series', 'music'}.contains(r['kind']));

/// Assistant de premier lancement (façon Plex) : 5 étapes, chacune utilise les
/// actions déjà offertes par le canal privé du serveur. L'étape TMDB enregistre la
/// clé de CETTE installation (chiffrée par Windows, passée au serveur par
/// CV_TMDB_KEY) et relance le serveur.
class FirstRunWizard extends StatefulWidget {
  const FirstRunWizard({super.key, required this.controller, required this.onDone});
  final ServerController controller;
  final VoidCallback onDone;

  @override
  State<FirstRunWizard> createState() => _FirstRunWizardState();
}

List<(String, String, IconData)> get _kinds => [
  ('movies', tr('Films'), Icons.movie_outlined),
  ('series', tr('Séries'), Icons.live_tv_outlined),
  ('music', tr('Musique'), Icons.music_note_rounded),
];

class _FirstRunWizardState extends State<FirstRunWizard> {
  int step = 0;
  final form = GlobalKey<FormState>();
  final username = TextEditingController();
  final displayName = TextEditingController();
  final password = TextEditingController();
  final confirm = TextEditingController();
  final tmdb = TextEditingController();
  bool working = false;
  String? error;
  bool startup = true;
  int scanHours = 6;

  ServerController get c => widget.controller;

  @override
  void dispose() {
    for (final field in [username, displayName, password, confirm, tmdb]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _createOwner() async {
    if (!c.ownerSetupRequired) {
      setState(() => step = 2);
      return;
    }
    if (form.currentState?.validate() != true) return;
    setState(() {
      working = true;
      error = null;
    });
    try {
      await c.createOwner(
        username: username.text.trim(),
        displayName: displayName.text.trim().isEmpty ? username.text.trim() : displayName.text.trim(),
        password: password.text,
      );
      if (mounted) setState(() => step = 2);
    } catch (e) {
      if (mounted) setState(() => error = e is ConsoleRequestError ? e.message : '$e');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> _addFolder(String kind) async {
    String? directory;
    try {
      directory = await getDirectoryPath(confirmButtonText: tr('Ajouter ce dossier'));
    } catch (_) {
      setState(() => error = tr('Impossible d’ouvrir le sélecteur de dossiers.'));
      return;
    }
    if (directory == null) return;
    setState(() {
      working = true;
      error = null;
    });
    await c.command('/sources/add', {'kind': kind, 'path': directory});
    if (mounted) setState(() => working = false);
  }

  Future<void> _saveTmdb() async {
    final key = tmdb.text.trim();
    if (key.isEmpty) {
      setState(() {
        error = null;
        step = 4;
      });
      return;
    }
    if (!validTmdbKey(key)) {
      setState(() => error = trIf(tmdbKeyFormatError));
      return;
    }
    setState(() {
      working = true;
      error = null;
    });
    try {
      if (await checkTmdbKey(key) == false) {
        if (mounted) setState(() => error = tmdbCheckMessage(false));
        return;
      }
      final changed = await c.saveTmdbKey(key);
      // Le serveur lit sa clé au démarrage : on le relance pendant la dernière étape
      // (premier lancement : personne ne regarde encore).
      if (changed) unawaited(c.restart());
      if (mounted) setState(() => step = 4);
    } on FormatException catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      if (mounted) setState(() => error = tr('Impossible d’enregistrer la clé TMDB dans Windows.'));
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> _finish() async {
    setState(() {
      working = true;
      error = null;
    });
    try {
      await c.setStartup(startup);
    } catch (_) {}
    try {
      await c.request('/schedule', data: {'scan_hours': scanHours}, timeout: const Duration(seconds: 6));
    } catch (_) {}
    if (hasMediaFolders(c)) await c.command('/scan', {'kind': 'all'});
    await c.save({'firstRunDone': true});
    if (mounted) widget.onDone();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) => ColoredBox(
      color: ink,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Image.asset(logoAsset, width: 34, height: 34),
                    const SizedBox(width: 12),
                    Text(tr('CinéVault Serveur'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    TextButton(
                      onPressed: working
                          ? null
                          : () async {
                              await c.save({'firstRunDone': true});
                              widget.onDone();
                            },
                      child: Text(tr('Passer')),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                _Steps(current: step),
                const SizedBox(height: 22),
                box(
                  AnimatedSwitcher(
                    duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : motionStandard,
                    switchInCurve: motionCurve,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween(begin: const Offset(.04, 0), end: Offset.zero).animate(animation),
                        child: child,
                      ),
                    ),
                    child: KeyedSubtree(key: ValueKey(step), child: _page()),
                  ),
                  padding: 24,
                ),
                if (error != null) ...[const SizedBox(height: 12), notice(error!)],
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _page() => switch (step) {
    0 => _welcome(),
    1 => _owner(),
    2 => _folders(),
    3 => _tmdb(),
    _ => _ready(),
  };

  Widget _actions({String? back, required String next, VoidCallback? onNext}) => Padding(
    padding: const EdgeInsets.only(top: 22),
    child: Row(
      children: [
        if (back != null) TextButton(onPressed: working ? null : () => setState(() => step--), child: Text(back)),
        const Spacer(),
        FilledButton(
          onPressed: working ? null : onNext,
          child: working
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(next),
        ),
      ],
    ),
  );

  Widget _welcome() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(tr('Bienvenue'), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: -.6)),
      const SizedBox(height: 10),
      Text(
        tr('Ton serveur est installé et fonctionne. On va le préparer en quatre petites étapes : ton compte, tes dossiers, ta clé TMDB, puis le démarrage.'),
        style: const TextStyle(color: muted, fontSize: 14, height: 1.45),
      ),
      const SizedBox(height: 18),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          pill(tr('FFmpeg inclus'), green, icon: Icons.check_rounded),
          pill(c.online ? tr('Serveur en ligne') : tr('Démarrage du serveur…'), c.online ? green : warning,
              icon: c.online ? Icons.check_rounded : Icons.hourglass_top_rounded),
        ],
      ),
      _actions(next: tr('Commencer'), onNext: c.online ? () => setState(() => step = 1) : null),
    ],
  );

  Widget _owner() => Form(
    key: form,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('Ton compte administrateur'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        Text(
          c.ownerSetupRequired
              ? tr('C’est le compte qui gère le serveur, les membres du foyer et leurs accès.')
              : tr('Un administrateur existe déjà sur ce serveur. Tu peux continuer.'),
          style: const TextStyle(color: muted, fontSize: 13),
        ),
        if (c.ownerSetupRequired) ...[
          const SizedBox(height: 16),
          TextFormField(
            controller: username,
            autofocus: true,
            decoration: InputDecoration(labelText: tr('Nom d’utilisateur')),
            validator: (v) => (v ?? '').trim().length < 2 ? tr('Au moins 2 caractères.') : null,
          ),
          const SizedBox(height: 12),
          TextFormField(controller: displayName, decoration: InputDecoration(labelText: tr('Nom affiché (facultatif)'))),
          const SizedBox(height: 12),
          TextFormField(
            controller: password,
            obscureText: true,
            decoration: InputDecoration(labelText: tr('Mot de passe')),
            validator: (v) => (v ?? '').length < 6 ? tr('Au moins 6 caractères.') : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: confirm,
            obscureText: true,
            decoration: InputDecoration(labelText: tr('Confirme le mot de passe')),
            validator: (v) => v != password.text ? tr('Les mots de passe ne correspondent pas.') : null,
          ),
        ],
        _actions(back: tr('Retour'), next: c.ownerSetupRequired ? tr('Créer le compte') : tr('Continuer'), onNext: _createOwner),
      ],
    ),
  );

  Widget _folders() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(tr('Tes dossiers'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      Text(
        tr('Indique où sont rangés tes films, tes séries et ta musique. Tu pourras en ajouter d’autres plus tard dans « Bibliothèques ».'),
        style: const TextStyle(color: muted, fontSize: 13, height: 1.4),
      ),
      const SizedBox(height: 16),
      for (final (kind, label, icon) in _kinds) ...[
        Row(
          children: [
            iconBadge(icon, accent, size: 36),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
                  for (final row in c.sources.where((r) => r['kind'] == kind))
                    Text('${row['path']}', style: const TextStyle(color: muted, fontSize: 12)),
                  if (!c.sources.any((r) => r['kind'] == kind))
                    Text(tr('Aucun dossier'), style: const TextStyle(color: subtle, fontSize: 12)),
                ],
              ),
            ),
            OutlinedButton.icon(
              onPressed: working ? null : () => _addFolder(kind),
              icon: const Icon(Icons.create_new_folder_outlined, size: 18),
              label: Text(tr('Ajouter')),
            ),
          ],
        ),
        const SizedBox(height: 12),
      ],
      _actions(back: tr('Retour'), next: hasMediaFolders(c) ? tr('Continuer') : tr('Plus tard'), onNext: () => setState(() => step = 3)),
    ],
  );

  Widget _tmdb() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(tr('Affiches et fiches'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      Text(
        tr('Les affiches, résumés et distributions viennent de TMDB, un service gratuit. Chaque serveur utilise sa propre clé, gratuite elle aussi.'),
        style: const TextStyle(color: muted, fontSize: 13, height: 1.4),
      ),
      const SizedBox(height: 14),
      TmdbKeySteps(controller: c),
      TextField(
        controller: tmdb,
        enabled: !working,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        onSubmitted: (_) => _saveTmdb(),
        decoration: InputDecoration(
          labelText: c.tmdbConfigured ? tr('Nouvelle clé TMDB') : tr('Clé TMDB'),
          helperText: c.tmdbConfigured
              ? tr('Une clé est déjà enregistrée{shown}. Laisse vide pour la garder.', {
                  'shown': c.tmdbKeyShown.isEmpty ? '' : ' (••••${c.tmdbKeyShown})',
                })
              : tr('Protégée par ton compte Windows.'),
        ),
      ),
      const SizedBox(height: 12),
      notice(
        tr('Sans clé, tes fichiers restent lisibles, mais sans affiches ni résumés. Tu pourras l’ajouter plus tard dans Paramètres → Bibliothèques.'),
        tone: blue,
        icon: Icons.info_outline_rounded,
      ),
      ListenableBuilder(
        listenable: tmdb,
        builder: (context, _) => _actions(
          back: tr('Retour'),
          next: tmdb.text.trim().isNotEmpty
              ? tr('Enregistrer la clé')
              : c.tmdbConfigured
              ? tr('Continuer')
              : tr('Plus tard'),
          onNext: _saveTmdb,
        ),
      ),
    ],
  );

  Widget _ready() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(tr('Tout est prêt'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      Text(
        tr('Dernier réglage. Ensuite, CinéVault analyse tes dossiers et récupère les affiches.'),
        style: const TextStyle(color: muted, fontSize: 13),
      ),
      const SizedBox(height: 10),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: startup,
        onChanged: (v) => setState(() => startup = v),
        title: Text(tr('Démarrer avec Windows')),
        subtitle: Text(tr('Le serveur reste disponible sans ouvrir la console.')),
      ),
      Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('Analyser les bibliothèques automatiquement')),
                Text(tr('Repère les nouveaux fichiers ajoutés sur tes disques.'), style: const TextStyle(color: muted, fontSize: 12)),
              ],
            ),
          ),
          DropdownButton<int>(
            value: scanHours,
            underline: const SizedBox.shrink(),
            items: [
              DropdownMenuItem(value: 0, child: Text(tr('Jamais'))),
              DropdownMenuItem(value: 1, child: Text(tr('Toutes les heures'))),
              DropdownMenuItem(value: 6, child: Text(tr('Toutes les 6 h'))),
              DropdownMenuItem(value: 24, child: Text(tr('Chaque jour'))),
            ],
            onChanged: (v) => setState(() => scanHours = v ?? 6),
          ),
        ],
      ),
      const SizedBox(height: 14),
      notice(
        tr('Pour regarder ailleurs qu’à la maison, ouvre plus tard la page « Accès à distance ».'),
        tone: blue,
        icon: Icons.public_rounded,
      ),
      if (!c.online) ...[
        const SizedBox(height: 10),
        notice(
          tr('Le serveur redémarre pour appliquer ta clé TMDB…'),
          tone: warning,
          icon: Icons.hourglass_top_rounded,
        ),
      ],
      _actions(back: tr('Retour'), next: tr('Terminer'), onNext: c.online ? _finish : null),
    ],
  );
}

class _Steps extends StatelessWidget {
  const _Steps({required this.current});
  final int current;

  @override
  Widget build(BuildContext context) {
    final labels = [tr('Bienvenue'), tr('Compte'), tr('Dossiers'), 'TMDB', tr('Démarrage')];
    return LayoutBuilder(builder: (context, bounds) {
      // Cinq étiquettes : si elles ne tiennent pas sur la largeur, seule l'étape en
      // cours garde la sienne (les pastilles numérotées restent toutes visibles).
      final style = DefaultTextStyle.of(context).style.merge(const TextStyle(fontSize: 12));
      final scaler = MediaQuery.textScalerOf(context);
      var needed = (labels.length - 1) * 28.0;
      for (final label in labels) {
        final painter = TextPainter(
          text: TextSpan(text: label, style: style),
          textDirection: TextDirection.ltr,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        needed += 32 + painter.width;
        painter.dispose();
      }
      final compact = needed > bounds.maxWidth;
      return Row(
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0)
              Expanded(
                child: AnimatedContainer(
                  duration: motionStandard,
                  height: 2,
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  color: i <= current ? accent : lineSoft,
                ),
              ),
            AnimatedContainer(
              duration: motionStandard,
              curve: motionCurve,
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i < current ? accent : i == current ? accentSoft : raised,
                border: Border.all(color: i <= current ? accent : line),
              ),
              child: i < current
                  ? const Icon(Icons.check_rounded, size: 15, color: accentInk)
                  : Text('${i + 1}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: i == current ? accent : subtle)),
            ),
            if (!compact || i == current) ...[
              const SizedBox(width: 6),
              Text(labels[i], style: TextStyle(fontSize: 12, color: i == current ? foreground : subtle)),
            ],
          ],
        ],
      );
    });
  }
}
