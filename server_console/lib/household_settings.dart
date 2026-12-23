import 'dart:io';

import 'package:flutter/material.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

class HouseholdSettings extends StatefulWidget {
  const HouseholdSettings({
    super.key,
    required this.controller,
    required this.onSave,
  });

  final ServerController controller;
  final Future<void> Function(Json) onSave;

  @override
  State<HouseholdSettings> createState() => _HouseholdSettingsState();
}

class _HouseholdSettingsState extends State<HouseholdSettings> {
  late final TextEditingController _origin;
  String? _originError;

  @override
  void initState() {
    super.initState();
    _origin = TextEditingController(text: widget.controller.invitationOrigin);
  }

  @override
  void dispose() {
    _origin.dispose();
    super.dispose();
  }

  Future<void> _saveOrigin() async {
    final value = _origin.text.trim();
    final uri = Uri.tryParse(value);
    if (value.isNotEmpty &&
        (uri == null ||
            !const {'http', 'https'}.contains(uri.scheme) ||
            uri.host.isEmpty ||
            uri.port < 1 ||
            uri.port > 65535 ||
            uri.userInfo.isNotEmpty ||
            uri.hasQuery ||
            uri.hasFragment ||
            (uri.path.isNotEmpty && uri.path != '/'))) {
      setState(
        () => _originError = tr(
          'Entre l’adresse du serveur, par exemple https://cinevault.exemple.ca.',
        ),
      );
      return;
    }
    setState(() => _originError = null);
    await widget.onSave({'invitationOrigin': value});
  }

  Future<void> _saveAccess(String library, bool allowed) async {
    try {
      await widget.controller.saveDefaultInvitationAccess(library, allowed);
    } on FileSystemException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('Impossible d’enregistrer les accès par défaut.')),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final grants = c.defaultInvitationAccess;
    final labels = <String, String>{
      'movies': tr('Films'),
      'series': tr('Séries'),
      'music': tr('Musique'),
      'clips': tr('Clips musicaux'),
      'youtube': 'YouTube',
      'other': tr('Autres médias'),
      for (final library in c.accountLibraries)
        if (library['id'] case final String id) id: '${library['label'] ?? id}',
    };
    final days = c.invitationDays;
    return box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              iconBadge(Icons.group_add_outlined, gold, size: 35),
              const SizedBox(width: 10),
              Expanded(
                child: section(
                  tr('Foyer et invitations'),
                  tr('Réglages par défaut pour les nouveaux liens.'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('invitation-origin'),
            controller: _origin,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _saveOrigin(),
            onChanged: (_) {
              if (_originError != null) setState(() => _originError = null);
            },
            decoration: InputDecoration(
              labelText: tr('Adresse utilisée dans les invitations'),
              hintText: tr('Adresse du serveur'),
              errorText: _originError,
              prefixIcon: const Icon(Icons.link_rounded, size: 19),
              suffixIcon: IconButton(
                tooltip: tr('Enregistrer l’adresse des invitations'),
                onPressed: _saveOrigin,
                icon: const Icon(Icons.save_outlined, size: 19),
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            tr(
              'Laisse vide pour utiliser l’adresse publique détectée par le serveur.',
            ),
            style: const TextStyle(color: muted, fontSize: 12),
          ),
          const SizedBox(height: 15),
          InputDecorator(
            decoration: InputDecoration(
              labelText: tr('Durée de validité par défaut'),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<int>(
                value: days,
                isDense: true,
                isExpanded: true,
                items: [
                  for (final value in const [1, 3, 7])
                    DropdownMenuItem(
                      value: value,
                      child: Text(
                        value == 1
                            ? tr('1 jour')
                            : tr('{n} jours', {'n': value}),
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) widget.onSave({'invitationDays': value});
                },
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            tr('Bibliothèques proposées par défaut'),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 7),
          Wrap(
            spacing: 6,
            runSpacing: 5,
            children: [
              for (final entry in labels.entries)
                FilterChip(
                  label: Text(entry.value),
                  selected: grants[entry.key] == true,
                  onSelected: (value) => _saveAccess(entry.key, value),
                ),
            ],
          ),
        ],
      ),
      padding: 17,
    );
  }
}
