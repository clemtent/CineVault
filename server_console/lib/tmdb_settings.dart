import 'dart:async';

import 'package:flutter/material.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'tmdb_key.dart';
import 'ui_kit.dart';

/// Les étapes pour obtenir une clé TMDB gratuite, avec les liens à cliquer.
class TmdbKeySteps extends StatelessWidget {
  const TmdbKeySteps({super.key, required this.controller});

  final ServerController controller;

  static List<(String, String?, String?)> get _steps => [
    (
      tr('Crée un compte TMDB gratuit, puis confirme ton adresse courriel.'),
      tr('Créer un compte TMDB'),
      tmdbSignupPage,
    ),
    (
      tr(
        'Dans ton compte, ouvre Paramètres → API et demande une clé : choisis « Developer », accepte les conditions et remplis le court formulaire (usage personnel).',
      ),
      tr('Ouvrir la page API de TMDB'),
      tmdbKeyPage,
    ),
    (
      tr(
        'Copie la « Clé d’API » (32 lettres et chiffres) et colle-la ici. Le « Jeton d’accès en lecture à l’API » (très long, commence par eyJ) fonctionne aussi.',
      ),
      null,
      null,
    ),
  ];

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final (index, (text, label, url)) in _steps.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: accent.withValues(alpha: .14),
                  border: Border.all(color: accent.withValues(alpha: .45)),
                ),
                child: Text(
                  '${index + 1}',
                  style: const TextStyle(color: accent, fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(text, style: const TextStyle(color: muted, fontSize: 13, height: 1.4)),
                    ),
                    if (label != null && url != null)
                      TextButton.icon(
                        onPressed: () => unawaited(controller.open(url)),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: Text(label),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

String tmdbCheckMessage(bool? accepted) => switch (accepted) {
  true => tr('TMDB accepte cette clé.'),
  false => tr('TMDB refuse cette clé. Vérifie-la dans ton compte TMDB, Paramètres → API.'),
  null => tr('TMDB ne répond pas pour l’instant. Vérifie ta connexion Internet et réessaie.'),
};

/// Carte « Affiches et fiches (TMDB) » des paramètres : état, étapes, champ,
/// « Tester la clé », « Enregistrer » et retrait. La clé est chiffrée par le
/// compte Windows (DPAPI) ; le serveur la reçoit à son démarrage.
class TmdbSettings extends StatefulWidget {
  const TmdbSettings({super.key, required this.controller});

  final ServerController controller;

  @override
  State<TmdbSettings> createState() => _TmdbSettingsState();
}

class _TmdbSettingsState extends State<TmdbSettings> {
  final _key = TextEditingController();
  bool _working = false;
  bool _hidden = true;
  bool _restartNeeded = false;
  (String, Color, IconData)? _message;

  ServerController get c => widget.controller;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  void _show(String text, Color tone, IconData icon) {
    if (mounted) setState(() => _message = (text, tone, icon));
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_working) return;
    setState(() {
      _working = true;
      _message = null;
    });
    try {
      await action();
    } on FormatException catch (error) {
      _show(error.message, warning, Icons.info_outline_rounded);
    } catch (_) {
      _show(tr('Impossible d’enregistrer la clé TMDB dans Windows.'), warning, Icons.info_outline_rounded);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _test() => _run(() async {
    final accepted = await c.testTmdbKey(_key.text);
    _show(
      tmdbCheckMessage(accepted),
      accepted == true ? green : warning,
      accepted == true ? Icons.check_circle_outline : Icons.info_outline_rounded,
    );
  });

  Future<void> _save() => _run(() async {
    final key = _key.text.trim();
    if (key.isEmpty) throw FormatException(tr('Colle d’abord ta clé TMDB.'));
    if (!validTmdbKey(key)) throw FormatException(tmdbKeyFormatError);
    final accepted = await checkTmdbKey(key);
    if (accepted == false) {
      _show(tmdbCheckMessage(false), warning, Icons.info_outline_rounded);
      return;
    }
    final changed = await c.saveTmdbKey(key);
    _key.clear();
    if (mounted) setState(() => _restartNeeded = _restartNeeded || (changed && c.online));
    _show(
      accepted == true
          ? tr('Clé enregistrée. TMDB l’accepte.')
          : tr('Clé enregistrée. TMDB ne répond pas pour l’instant ; le serveur réessaiera tout seul.'),
      green,
      Icons.check_circle_outline,
    );
  });

  Future<void> _clear() => _run(() async {
    await c.clearTmdbKey();
    if (mounted) setState(() => _restartNeeded = c.online);
    _show(tr('Clé retirée.'), muted, Icons.info_outline_rounded);
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final configured = c.tmdbConfigured;
      final shown = c.tmdbKeyShown;
      return box(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                iconBadge(Icons.key_outlined, blue, size: 33),
                const SizedBox(width: 9),
                Expanded(
                  child: section(
                    tr('Affiches et fiches (TMDB)'),
                    tr('Clé gratuite de ce serveur pour les affiches, résumés et distributions.'),
                  ),
                ),
                pill(
                  configured
                      ? (shown.isEmpty ? tr('Clé enregistrée') : tr('Clé ••••{hint}', {'hint': shown}))
                      : tr('Aucune clé'),
                  configured ? green : warning,
                  icon: configured ? Icons.check_circle_outline : Icons.key_off_outlined,
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (c.tmdbKeyMissing) ...[
              notice(
                tr(
                  'Aucune clé TMDB : les nouveaux films et séries n’auront ni affiches ni résumés. Suis les étapes ci-dessous, c’est gratuit.',
                ),
                icon: Icons.key_off_outlined,
              ),
              const SizedBox(height: 14),
            ],
            TmdbKeySteps(controller: c),
            const SizedBox(height: 4),
            TextField(
              key: const ValueKey('tmdb-key-input'),
              controller: _key,
              enabled: !_working,
              obscureText: _hidden,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => unawaited(_save()),
              decoration: InputDecoration(
                labelText: configured ? tr('Nouvelle clé TMDB') : tr('Clé TMDB'),
                helperText: tr('Protégée par ton compte Windows sur ce PC.'),
                suffixIcon: IconButton(
                  tooltip: _hidden ? tr('Afficher la clé') : tr('Masquer la clé'),
                  onPressed: () => setState(() => _hidden = !_hidden),
                  icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 18),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _working ? null : () => unawaited(_save()),
                  icon: const Icon(Icons.save_outlined, size: 17),
                  label: Text(_working ? tr('Vérification…') : tr('Enregistrer')),
                ),
                OutlinedButton.icon(
                  onPressed: _working ? null : () => unawaited(_test()),
                  icon: const Icon(Icons.verified_outlined, size: 17),
                  label: Text(tr('Tester la clé')),
                ),
                if (configured && !c.demo)
                  TextButton(
                    onPressed: _working ? null : () => unawaited(_clear()),
                    child: Text(tr('Retirer la clé')),
                  ),
              ],
            ),
            if (_message case (final text, final tone, final icon)) ...[
              const SizedBox(height: 12),
              notice(text, tone: tone, icon: icon),
            ],
            if (_restartNeeded && c.online) ...[
              const SizedBox(height: 12),
              notice(
                c.restartQueued
                    ? tr('Le serveur redémarrera dès que personne ne regarde, puis utilisera la nouvelle clé.')
                    : tr('Le serveur lit sa clé au démarrage : redémarre-le pour l’appliquer.'),
                tone: blue,
                icon: Icons.restart_alt_rounded,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: c.busy
                        ? null
                        : () {
                            setState(() => _restartNeeded = false);
                            unawaited(c.restart());
                          },
                    icon: const Icon(Icons.restart_alt_rounded, size: 17),
                    label: Text(tr('Redémarrer maintenant')),
                  ),
                  if (c.snapshot['restart_supported'] == true && !c.restartQueued)
                    TextButton(
                      onPressed: c.busy ? null : c.toggleIdleRestart,
                      child: Text(tr('Quand personne ne regarde')),
                    ),
                ],
              ),
            ],
          ],
        ),
        padding: 16,
      );
    },
  );
}
