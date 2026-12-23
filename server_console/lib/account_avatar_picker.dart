import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import 'account_avatar.dart';
import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart' as tokens;

const maxAvatarSourceBytes = 12 * 1024 * 1024;
const maxAvatarUploadBytes = 1536 * 1024;
const maxAvatarSide = 512;
const _maxSourcePixels = 50 * 1000 * 1000;

class AccountAvatarDraft {
  const AccountAvatarDraft({this.image, this.color});

  final Uint8List? image;
  final String? color;
}

Future<Uint8List?> pickAccountAvatar() async {
  final file = await openFile(
    acceptedTypeGroups: [
      XTypeGroup(
        label: tr('Photos de profil'),
        extensions: ['jpg', 'jpeg', 'png', 'webp'],
      ),
    ],
  );
  if (file == null) return null;
  if (await file.length() > maxAvatarSourceBytes) {
    throw FormatException(tr('Choisis une image qui fait 12 Mio ou moins.'));
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in file.openRead()) {
    if (bytes.length + chunk.length > maxAvatarSourceBytes) {
      throw FormatException(
        tr('Choisis une image qui fait 12 Mio ou moins.'),
      );
    }
    bytes.add(chunk);
  }
  return prepareAccountAvatar(bytes.takeBytes());
}

/// Normalise l’image avant la prévisualisation et l’envoi au serveur.
Future<Uint8List> prepareAccountAvatar(Uint8List bytes) async {
  if (bytes.isEmpty) throw FormatException(tr('Ce fichier est vide.'));
  if (bytes.length > maxAvatarSourceBytes) {
    throw FormatException(tr('Choisis une image qui fait 12 Mio ou moins.'));
  }
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (width <= 0 || height <= 0 || width * height > _maxSourcePixels) {
      throw FormatException(
        tr('L’image dépasse 50 mégapixels. Choisis une photo plus petite.'),
      );
    }
    final scale = math.min(1, maxAvatarSide / math.max(width, height));
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (width * scale).round()),
      targetHeight: math.max(1, (height * scale).round()),
    );
    image = (await codec.getNextFrame()).image;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    if (png == null || png.lengthInBytes > maxAvatarUploadBytes) {
      throw FormatException(
        tr('Impossible de préparer l’image. Choisis une photo plus petite.'),
      );
    }
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } on FormatException {
    rethrow;
  } catch (_) {
    throw FormatException(
      tr('Cette image ne peut pas être lue. Essaie un fichier JPG, PNG ou WebP.'),
    );
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

class AccountAvatarPicker extends StatefulWidget {
  const AccountAvatarPicker({
    super.key,
    required this.controller,
    required this.displayName,
    required this.username,
    required this.value,
    required this.onChanged,
    required this.enabled,
    this.pickImage = pickAccountAvatar,
  });

  final ServerController controller;
  final String displayName;
  final String username;
  final AccountAvatarDraft value;
  final ValueChanged<AccountAvatarDraft> onChanged;
  final bool enabled;
  final Future<Uint8List?> Function() pickImage;

  @override
  State<AccountAvatarPicker> createState() => _AccountAvatarPickerState();
}

class _AccountAvatarPickerState extends State<AccountAvatarPicker> {
  static const _colors = [
    ('Ambre', '#FFC583', Color(0xffffc583)),
    ('Bleu', '#9AB7D2', Color(0xff9ab7d2)),
    ('Vert', '#8ADDB2', Color(0xff8addb2)),
    ('Corail', '#FF9DAA', Color(0xffff9daa)),
    ('Ardoise', '#BFC2CA', Color(0xffbfc2ca)),
  ];

  bool _picking = false;
  String? _error;

  Future<void> _pick() async {
    if (_picking || !widget.enabled) return;
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final image = await widget.pickImage();
      if (!mounted || image == null || !widget.enabled) return;
      widget.onChanged(
        AccountAvatarDraft(image: image, color: widget.value.color),
      );
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = tr('Impossible d’ouvrir cette image.'));
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final image = widget.value.image;
    final pickedColor = widget.value.color;
    final preview = AccountAvatar(
      controller: widget.controller,
      account: {
        'display_name': widget.displayName,
        'username': widget.username,
        'avatar_color': pickedColor,
      },
      size: 57,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: .39),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(11),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (image == null)
                  preview
                else
                  ClipRRect(
                    key: const ValueKey('account-avatar-preview'),
                    borderRadius: BorderRadius.circular(15),
                    child: Image.memory(
                      image,
                      width: 57,
                      height: 57,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) => preview,
                    ),
                  ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('Photo de profil'),
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        tr('JPG, PNG ou WebP. Maximum 12 Mio.'),
                        style: theme.textTheme.bodySmall,
                      ),
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          TextButton.icon(
                            key: const ValueKey('account-pick-avatar'),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: widget.enabled && !_picking
                                ? _pick
                                : null,
                            icon: const Icon(Icons.photo_outlined, size: 16),
                            label: Text(
                              _picking
                                  ? tr('Chargement…')
                                  : image == null
                                  ? tr('Choisir une image')
                                  : tr('Changer l’image'),
                            ),
                          ),
                          if (image != null)
                            TextButton(
                              onPressed: widget.enabled && !_picking
                                  ? () => widget.onChanged(
                                      AccountAvatarDraft(color: pickedColor),
                                    )
                                  : null,
                              child: Text(tr('Retirer')),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 6),
              Text(
                error,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
            if (image == null) ...[
              const SizedBox(height: 6),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                runSpacing: 3,
                children: [
                  Text(
                    tr('Couleur des initiales'),
                    style: theme.textTheme.bodySmall,
                  ),
                  for (final (label, hex, color) in _colors)
                    _swatch(
                      label,
                      hex,
                      color,
                      pickedColor ?? _colors.first.$2,
                      scheme,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _swatch(
    String label,
    String hex,
    Color color,
    String active,
    ColorScheme scheme,
  ) => Tooltip(
    message: trIf(label),
    child: Semantics(
      label: trIf(label),
      selected: active == hex,
      button: true,
      child: InkWell(
        key: ValueKey('account-avatar-color-$hex'),
        onTap: widget.enabled
            ? () => widget.onChanged(AccountAvatarDraft(color: hex))
            : null,
        customBorder: const CircleBorder(),
        child: Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
            border: Border.all(
              color: active == hex ? scheme.onSurface : scheme.outline,
              width: active == hex ? 2 : 1,
            ),
          ),
          child: active == hex
              ? const Icon(Icons.check_rounded, size: 14, color: tokens.goldInk)
              : null,
        ),
      ),
    ),
  );
}
