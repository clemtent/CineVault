import 'package:flutter/material.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'server_runtime_settings.dart';

/// « Qui peut créer un compte » : le serveur garde le réglage et l'applique au
/// formulaire d'inscription. Les liens d'invitation n'en dépendent pas.
class SignupPolicySettings extends StatefulWidget {
  const SignupPolicySettings({super.key, required this.controller});

  final ServerController controller;

  @override
  State<SignupPolicySettings> createState() => _SignupPolicySettingsState();
}

class _SignupPolicySettingsState extends State<SignupPolicySettings> {
  String? _policy;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_sync);
    super.dispose();
  }

  bool get _available {
    final c = widget.controller;
    return c.signupPolicySupported && (c.demo || c.online);
  }

  /// Lit le réglage dès que le serveur est là ; l'oublie quand il disparaît.
  void _sync() {
    final c = widget.controller;
    if (!_available) {
      _policy = null;
      _error = null;
    } else if (_policy == null && _error == null && !_busy && (c.demo || !c.busy)) {
      _run(c.loadSignupPolicy);
    }
    if (mounted) setState(() {});
  }

  Future<void> _run(Future<String> Function() action) async {
    _busy = true;
    try {
      final policy = await action();
      _policy = policy;
      _error = null;
    } catch (_) {
      _error = tr('Impossible de joindre le réglage des comptes.');
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  void _choose(String? value) {
    if (value == null || value == _policy || _busy) return;
    setState(() {
      _run(() => widget.controller.saveSignupPolicy(value));
    });
  }

  @override
  Widget build(BuildContext context) {
    final choices = [
      (
        'home',
        tr('Réseau de la maison seulement'),
        tr('À distance, il faut une invitation.'),
      ),
      (
        'invite',
        tr('Sur invitation seulement'),
        tr('Personne ne s’inscrit seul, même à la maison.'),
      ),
      (
        'open',
        tr('Ouvert à tous'),
        tr(
          'N’importe qui atteignant le serveur, même par Internet, peut créer un compte.',
        ),
      ),
    ];
    return ServerSettingsCard(
      title: tr('Qui peut créer un compte'),
      subtitle: tr('Depuis l’écran de connexion du serveur.'),
      icon: Icons.person_add_alt_1_outlined,
      children: [
        if (!_available)
          Text(
            widget.controller.online
                ? tr(
                    'Le serveur doit charger la mise à jour pour offrir ce réglage.',
                  )
                : tr('Démarre le serveur pour changer ce réglage.'),
            style: const TextStyle(color: muted, fontSize: 12),
          )
        else
          Material(
            type: MaterialType.transparency,
            child: RadioGroup<String>(
              groupValue: _policy,
              onChanged: _choose,
              child: Column(
                children: [
                  for (final (value, title, detail) in choices)
                    RadioListTile<String>(
                      key: ValueKey('signup-policy-$value'),
                      value: value,
                      enabled: _policy != null && !_busy,
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(title),
                      subtitle: Text(
                        detail,
                        style: const TextStyle(color: muted, fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (_error != null) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  _error!,
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
              ),
              TextButton(
                onPressed: () {
                  _policy = null;
                  _error = null;
                  _sync();
                },
                child: Text(tr('Réessayer')),
              ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        Text(
          tr('Les liens d’invitation fonctionnent de partout, peu importe ce choix.'),
          style: const TextStyle(color: muted, fontSize: 12),
        ),
      ],
    );
  }
}
