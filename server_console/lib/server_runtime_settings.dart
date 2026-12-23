import 'package:flutter/material.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart';
import 'server_runtime_options.dart';
import 'ui_kit.dart';

enum ServerSettingsSection {
  general('Général', Icons.tune_rounded),
  network('Réseau et lecteurs', Icons.lan_outlined, runtime: true),
  household('Foyer et accès', Icons.people_alt_outlined),
  libraries(
    'Bibliothèques et intégrations',
    Icons.video_library_outlined,
    runtime: true,
  ),
  transcoding('Transcodage', Icons.hdr_auto_outlined, runtime: true),
  maintenance(
    'Tâches et maintenance',
    Icons.build_circle_outlined,
    runtime: true,
  ),
  diagnostics('Diagnostics', Icons.monitor_heart_outlined, runtime: true);

  const ServerSettingsSection(this._label, this.icon, {this.runtime = false});
  final String _label;
  final IconData icon;

  /// Nom de la catégorie dans la langue de Régie.
  String get label => trIf(_label);
  final bool runtime;
}

class ServerSettingsView extends StatelessWidget {
  const ServerSettingsView({
    super.key,
    required this.section,
    required this.onSelect,
    required this.children,
  });

  final ServerSettingsSection section;
  final ValueChanged<ServerSettingsSection> onSelect;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 0, 24, 0),
    child: LayoutBuilder(
      builder: (context, bounds) {
        final wide = bounds.maxWidth >= 860;
        final content = ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: true),
          child: SingleChildScrollView(
            key: PageStorageKey('server-settings-${section.name}'),
            padding: const EdgeInsets.only(bottom: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 15,
              children: [
                if (section.runtime) const _RuntimeNotice(),
                ...children,
              ],
            ),
          ),
        );
        final categories = [
          for (final category in ServerSettingsSection.values)
            _SettingsCategoryButton(
              key: ValueKey('settings-section-${category.name}'),
              category: category,
              selected: section == category,
              wide: wide,
              onPressed: () => onSelect(category),
            ),
        ];
        if (!wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(spacing: 5, runSpacing: 5, children: categories),
              const SizedBox(height: 13),
              Expanded(child: content),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 223,
              child: box(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 3,
                  mainAxisSize: MainAxisSize.min,
                  children: categories,
                ),
                padding: 7,
              ),
            ),
            const SizedBox(width: 15),
            Expanded(child: content),
          ],
        );
      },
    ),
  );
}

class _SettingsCategoryButton extends StatelessWidget {
  const _SettingsCategoryButton({
    super.key,
    required this.category,
    required this.selected,
    required this.wide,
    required this.onPressed,
  });

  final ServerSettingsSection category;
  final bool selected;
  final bool wide;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    child: TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        backgroundColor: selected ? accentSoft : (wide ? null : raised),
        foregroundColor: selected ? accent : muted,
        minimumSize: const Size(0, 39),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
          side: BorderSide(
            color: selected
                ? accent.withValues(alpha: .22)
                : Colors.transparent,
          ),
        ),
      ),
      child: Row(
        mainAxisSize: wide ? MainAxisSize.max : MainAxisSize.min,
        children: [
          Icon(category.icon, size: 17),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              category.label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    ),
  );
}

class _RuntimeNotice extends StatelessWidget {
  const _RuntimeNotice();

  @override
  Widget build(BuildContext context) => box(
    Row(
      children: [
        const Icon(Icons.pending_actions_outlined, color: blue, size: 19),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            tr('Régie applique les réglages du serveur au prochain démarrage qu’elle lance.'),
            style: const TextStyle(color: foreground, fontSize: 12),
          ),
        ),
      ],
    ),
    padding: 10,
    color: rail,
    border: lineSoft,
  );
}

class ServerSettingsCard extends StatelessWidget {
  const ServerSettingsCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.children,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => box(
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            iconBadge(icon, blue, size: 33),
            const SizedBox(width: 9),
            Expanded(child: section(title, subtitle)),
          ],
        ),
        const SizedBox(height: 14),
        ...children,
      ],
    ),
    padding: 16,
  );
}

enum _EncoderVendor {
  amd(0x1002, '_amf', 'AMD AMF'),
  nvidia(0x10de, '_nvenc', 'NVIDIA NVENC');

  const _EncoderVendor(this.id, this.suffix, this.label);

  final int id;
  final String suffix;
  final String label;
}

class TranscodingSettings extends StatelessWidget {
  const TranscodingSettings({super.key, required this.controller});

  final ServerController controller;

  @override
  Widget build(BuildContext context) {
    final live = controller.online && !controller.demo;
    final snapshot = live ? controller.snapshot : const <String, dynamic>{};
    final capabilities = object(snapshot['transcoding']);
    final sessions = object(capabilities['sessions']);
    final status = capabilities['status'];
    final hardwareEnabled = capabilities['hardware_enabled'] == true;
    final encoders = switch (capabilities['hardware_encoders']) {
      final List values => values.whereType<String>().toList(),
      _ => const <String>[],
    };
    final adapters = objects(snapshot['gpus']);
    final inventory = adapters.isEmpty ? [object(snapshot['gpu'])] : adapters;
    final vendorNames = {
      for (final vendor in _EncoderVendor.values)
        vendor: inventory
            .where((entry) => entry['vendor_id'] == vendor.id)
            .map((entry) => entry['name'])
            .whereType<String>()
            .where((name) => name.isNotEmpty)
            .toSet(),
    };
    final vendorCodecs = {
      for (final vendor in _EncoderVendor.values)
        vendor: [
          for (final encoder in encoders)
            if (encoder.endsWith(vendor.suffix))
              switch (encoder.split('_').first) {
                'h264' => 'H.264',
                'hevc' => 'HEVC',
                'av1' => 'AV1',
                final codec => codec,
              },
        ],
    };
    final vendors = _EncoderVendor.values.where(
      (vendor) =>
          vendorNames[vendor]!.isNotEmpty || vendorCodecs[vendor]!.isNotEmpty,
    );
    final verified = vendors.where(
      (vendor) => vendorCodecs[vendor]!.isNotEmpty,
    );
    final hdrAvailable = capabilities['hdr'] == 'available';
    final showHdr = hdrAvailable || capabilities['hdr'] == 'disabled';
    final softwareVerified = capabilities['software_verified'] == true;
    final showSoftware = status != 'ready' || softwareVerified;
    final showHardwareSettings = vendors.isNotEmpty;
    final ffmpeg = capabilities['ffmpeg_path'];
    final vendorLabel = verified.map((vendor) => vendor.label).join(' ${tr('et')} ');

    Widget setting(RuntimeSetting option, {String? label, String? current}) =>
        _RuntimeSettingRow(
          key: ValueKey(option.name),
          controller: controller,
          option: option,
          label: label,
          effective: current,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 15,
      children: [
        ServerSettingsCard(
          title: tr('Moteur de transcodage'),
          subtitle: switch (status) {
            'ready' => tr('Encodeurs vérifiés par le serveur avec FFmpeg.'),
            'checking' => tr('Vérification des encodeurs en cours…'),
            _ when live =>
              tr('Informations de transcodage indisponibles sur ce serveur.'),
            _ =>
              tr('Les mesures s’affichent lorsque Régie est connectée au serveur.'),
          },
          icon: Icons.video_settings_outlined,
          children: [
            for (final vendor in vendors) ...[
              _EncoderStatus(
                title: vendor.label,
                detail: vendorNames[vendor]!.join(' · '),
                status: switch (status) {
                  'ready' when !hardwareEnabled =>
                    tr('Accélération désactivée sur le serveur'),
                  'ready' when vendorCodecs[vendor]!.isNotEmpty =>
                    vendorCodecs[vendor]!.join(' · '),
                  'ready' => tr('Aucun encodeur utilisé'),
                  'checking' => tr('Vérification en cours'),
                  _ => tr('Carte détectée'),
                },
                color: vendorCodecs[vendor]!.isNotEmpty ? green : muted,
              ),
              const SizedBox(height: 8),
            ],
            if (status == 'ready') ...[
              _EncoderStatus(
                title: tr('Encodage logiciel'),
                status: softwareVerified
                    ? 'H.264 · libx264'
                    : tr('libx264 indisponible'),
                color: softwareVerified ? green : muted,
              ),
              const Divider(height: 24),
            ],
            if (showHardwareSettings) ...[
              setting(RuntimeSetting.hardwareAcceleration),
              const Divider(height: 24),
            ],
            if (showHdr) ...[
              setting(
                RuntimeSetting.hdrToneMapping,
                current: hdrAvailable
                    ? tr('Chaîne CUDA vérifiée')
                    : tr('Désactivée sur le serveur'),
              ),
              const Divider(height: 24),
            ],
            setting(
              RuntimeSetting.ffmpegPath,
              current: ffmpeg is String
                  ? tr('En service · {path}', {'path': ffmpeg})
                  : status == 'ready'
                  ? tr('FFmpeg introuvable sur le serveur')
                  : null,
            ),
          ],
        ),
        if (verified.isNotEmpty || showSoftware || showHdr)
          ServerSettingsCard(
            title: tr('Sessions simultanées'),
            subtitle: sessions.isNotEmpty
                ? tr('Sessions de CinéVault et plafonds en vigueur sur le serveur.')
                : tr('Les mesures de sessions s’affichent quand le serveur les publie.'),
            icon: Icons.speed_rounded,
            children: [
              if (verified.isNotEmpty) ...[
                setting(
                  RuntimeSetting.gpuSessions,
                  label: tr('Sessions {vendors}', {'vendors': vendorLabel}),
                  current: _sessionState(sessions['hardware']),
                ),
                if (showSoftware || hdrAvailable) const Divider(height: 24),
              ],
              if (showSoftware)
                setting(
                  RuntimeSetting.cpuSessions,
                  current: _sessionState(sessions['software']),
                ),
              if (hdrAvailable) ...[
                if (showSoftware) const Divider(height: 24),
                setting(
                  RuntimeSetting.toneMapSessions,
                  current: _sessionState(sessions['hdr']),
                ),
              ],
            ],
          ),
      ],
    );
  }

  static String? _sessionState(Object? value) {
    final data = object(value);
    final active = data['active'];
    final limit = data['limit'];
    return active is int && limit is int
        ? tr('{active} en cours · Plafond actuel {limit}', {
            'active': active,
            'limit': limit,
          })
        : null;
  }
}

class _EncoderStatus extends StatelessWidget {
  const _EncoderStatus({
    required this.title,
    this.detail = '',
    required this.status,
    required this.color,
  });

  final String title;
  final String detail;
  final String status;
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border.all(color: lineSoft),
      borderRadius: BorderRadius.circular(radiusSm),
      color: rail,
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      child: Row(
        children: [
          Icon(Icons.developer_board_outlined, color: color, size: 18),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (detail.isNotEmpty)
                  Text(
                    detail,
                    style: const TextStyle(color: muted, fontSize: 12),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 9),
          Flexible(
            child: Text(
              status,
              textAlign: TextAlign.right,
              style: TextStyle(color: color, fontSize: 12),
            ),
          ),
        ],
      ),
    ),
  );
}

enum RuntimeSetting {
  hardwareAcceleration(
    'Accélération matérielle',
    'Utilise un encodeur vidéo compatible détecté par le serveur.',
  ),
  hdrToneMapping(
    'Conversion HDR vers SDR',
    'Adapte les couleurs pour un écran SDR sur les transcodages compatibles.',
  ),
  gpuSessions(
    'Sessions de transcodage matériel',
    'Nombre maximal de transcodages matériels simultanés dans CinéVault.',
    min: 1,
    max: 16,
  ),
  cpuSessions(
    'Sessions de transcodage logiciel',
    'Nombre maximal de transcodages vidéo simultanés exécutés par le processeur.',
    min: 1,
    max: 12,
  ),
  toneMapSessions(
    'Sessions HDR vers SDR',
    'Nombre maximal de transcodages simultanés qui convertissent la plage dynamique.',
    min: 1,
    max: 8,
  ),
  ffmpegPath(
    'Chemin de FFmpeg',
    'Exécutable utilisé pour le transcodage et les traitements de média.',
    path: true,
  ),
  apiThreads(
    'Fils d’exécution HTTP',
    'Définit la capacité du serveur HTTP à traiter des requêtes en parallèle.',
    min: 4,
    max: 64,
  ),
  httpAccessLog(
    'Journaliser les requêtes HTTP',
    'Enregistre les accès HTTP que le serveur consigne dans ses journaux.',
  ),
  autoIndex(
    'Indexation automatique',
    'Détecte et ajoute les nouveaux films et épisodes des dossiers surveillés.',
  ),
  autoIndexSeconds(
    'Intervalle de surveillance',
    'Fréquence de vérification des dossiers quand l’indexation automatique est activée.',
    min: 10,
    max: 300,
    unit: 's',
  ),
  prepareSegments(
    'Détecter les génériques',
    'Analyse les épisodes en arrière-plan pour repérer les intros et les génériques de fin.',
  ),
  segmentsNightOnly(
    'Analyser les génériques la nuit',
    'Limite la détection des génériques de 2 h à 7 h, heure du serveur.',
  ),
  prepareSubtitles(
    'Préparer les sous-titres',
    'Prépare les sous-titres en arrière-plan lorsque les traitements automatiques sont actifs.',
  ),
  retainedBackups(
    'Sauvegardes locales conservées',
    'Fixe le nombre de sauvegardes d’index conservées par famille. Avec 0, elles sont toutes conservées.',
    min: 0,
    max: 20,
  ),
  imageCacheMiB(
    'Budget du cache d’images',
    'La maintenance retire les anciennes images au-delà de ce seuil. Avec 0, le cache peut croître librement.',
    min: 0,
    max: 16384,
    unit: 'Mio',
  );

  const RuntimeSetting(
    this._label,
    this._detail, {
    this.min,
    this.max,
    String? unit,
    this.path = false,
  }) : _unit = unit;

  final String _label;
  final String _detail;
  final int? min;
  final int? max;
  final String? _unit;
  final bool path;

  /// Libellé, description et unité dans la langue de Régie.
  String get label => trIf(_label);
  String get detail => trIf(_detail);
  String? get unit => _unit == null ? null : cvUnit(_unit);

  bool get isToggle => min == null && !path;

  String describe(Object? value) => switch (value) {
    final int number when unit != null => '$number $unit',
    final int number => '$number',
    final String text => text,
    _ => tr('Par défaut'),
  };
}

class RuntimeSettingsRows extends StatelessWidget {
  const RuntimeSettingsRows({
    super.key,
    required this.controller,
    required this.options,
  });

  final ServerController controller;
  final List<RuntimeSetting> options;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (final (index, option) in options.indexed) ...[
        if (index > 0) const Divider(height: 24),
        _RuntimeSettingRow(
          key: ValueKey(option.name),
          controller: controller,
          option: option,
        ),
      ],
    ],
  );
}

enum _ToggleValue {
  inherited(null, 'Par défaut'),
  enabled(true, 'Activé'),
  disabled(false, 'Désactivé');

  const _ToggleValue(this.value, this._label);
  final bool? value;
  final String _label;
  String get label => trIf(_label);
}

class _RuntimeSettingRow extends StatefulWidget {
  const _RuntimeSettingRow({
    super.key,
    required this.controller,
    required this.option,
    this.label,
    this.effective,
  });

  final ServerController controller;
  final RuntimeSetting option;
  final String? label;
  final String? effective;

  @override
  State<_RuntimeSettingRow> createState() => _RuntimeSettingRowState();
}

class _RuntimeSettingRowState extends State<_RuntimeSettingRow> {
  bool _saving = false;

  Future<void> _save(Object? value) async {
    setState(() => _saving = true);
    try {
      await widget.controller.saveRuntimeSetting(widget.option.name, value);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Réglage du serveur enregistré.'))),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Impossible d’enregistrer ce réglage.'))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _edit(Object? current) async {
    final result = await showDialog<_SettingEdit>(
      context: context,
      builder: (context) => _RuntimeEditDialog(
        option: widget.option,
        current: current,
        label: widget.label,
      ),
    );
    if (mounted && result != null && result.value != current) {
      await _save(result.value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final option = widget.option;
    final label = widget.label ?? option.label;
    final current = widget.controller.runtimeSettings[option.name];
    final disabled = _saving;
    final description = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 3),
        Text(option.detail, style: const TextStyle(color: muted, fontSize: 12)),
        if (widget.effective case final effective?) ...[
          const SizedBox(height: 5),
          Tooltip(
            message: effective,
            child: Text(
              effective,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: blue, fontSize: 12),
            ),
          ),
        ],
      ],
    );
    final control = option.isToggle
        ? InputDecorator(
            isEmpty: false,
            decoration: const InputDecoration(
              contentPadding: EdgeInsets.symmetric(horizontal: 10),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<_ToggleValue>(
                key: ValueKey('runtime-setting-${option.name}'),
                isExpanded: true,
                value: _ToggleValue.values.firstWhere(
                  (choice) => choice.value == current,
                ),
                onChanged: disabled
                    ? null
                    : (choice) {
                        if (choice != null && choice.value != current) {
                          _save(choice.value);
                        }
                      },
                items: [
                  for (final choice in _ToggleValue.values)
                    DropdownMenuItem(value: choice, child: Text(choice.label)),
                ],
              ),
            ),
          )
        : Tooltip(
            message: tr('Modifier {label}', {'label': label.toLowerCase()}),
            child: OutlinedButton(
              key: ValueKey('runtime-setting-${option.name}'),
              onPressed: disabled ? null : () => _edit(current),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      option.describe(current),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                  const SizedBox(width: 6),
                  const Icon(Icons.edit_outlined, size: 15),
                ],
              ),
            ),
          );
    return LayoutBuilder(
      builder: (context, bounds) => bounds.maxWidth < 420
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [description, const SizedBox(height: 8), control],
            )
          : Row(
              children: [
                Expanded(child: description),
                const SizedBox(width: 16),
                SizedBox(width: 171, child: control),
              ],
            ),
    );
  }
}

class _SettingEdit {
  const _SettingEdit(this.value);
  final Object? value;
}

class _RuntimeEditDialog extends StatefulWidget {
  const _RuntimeEditDialog({
    required this.option,
    required this.current,
    this.label,
  });

  final RuntimeSetting option;
  final Object? current;
  final String? label;

  @override
  State<_RuntimeEditDialog> createState() => _RuntimeEditDialogState();
}

class _RuntimeEditDialogState extends State<_RuntimeEditDialog> {
  final _form = GlobalKey<FormState>();
  late final _text = TextEditingController(text: widget.current?.toString());

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    if (_form.currentState?.validate() != true) return;
    final input = _text.text.trim();
    final value = widget.option.path ? input : int.parse(input);
    Navigator.pop(context, _SettingEdit(value));
  }

  String? _validate(String? raw) {
    final option = widget.option;
    final input = raw?.trim() ?? '';
    if (option.path) {
      return validRuntimeSetting(option.name, input)
          ? null
          : tr('Entre le chemin Windows complet vers ffmpeg.exe.');
    }
    final value = int.tryParse(input);
    return value != null && validRuntimeSetting(option.name, value)
        ? null
        : tr('Entre un nombre entier de {min} à {max}.', {
            'min': option.min,
            'max': option.max,
          });
  }

  @override
  Widget build(BuildContext context) {
    final option = widget.option;
    return AlertDialog(
      title: Text(widget.label ?? option.label),
      content: SizedBox(
        width: 400,
        child: Form(
          key: _form,
          child: TextFormField(
            key: const ValueKey('runtime-setting-input'),
            controller: _text,
            autofocus: true,
            keyboardType: option.path
                ? TextInputType.text
                : TextInputType.number,
            onFieldSubmitted: (_) => _submit(),
            validator: _validate,
            decoration: InputDecoration(
              labelText: option.path ? tr('Chemin de l’exécutable') : tr('Valeur'),
              helperText: option.path
                  ? tr('Exemple {path}', {'path': r'C:\ffmpeg\bin\ffmpeg.exe'})
                  : tr('De {min} à {max}{unit}', {
                      'min': option.min,
                      'max': option.max,
                      'unit': option.unit == null ? '' : ' ${option.unit}',
                    }),
              errorMaxLines: 2,
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: widget.current == null
              ? null
              : () => Navigator.pop(context, const _SettingEdit(null)),
          child: Text(tr('Par défaut')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Annuler')),
        ),
        FilledButton(onPressed: _submit, child: Text(tr('Enregistrer'))),
      ],
    );
  }
}
