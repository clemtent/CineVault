import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'account_avatar.dart';
import 'controller.dart';
import 'i18n.dart';
import 'local_image_cache.dart';
import 'regie_theme.dart';
import 'ui_kit.dart';

const _activeStates = {'playing', 'paused', 'buffering'};
final _artworkCache = Expando<LocalImageCache>();
final _coverRoute = RegExp(r'^/api/music/cover/[a-zA-Z0-9_-]{1,96}$');
final _tmdbPath = RegExp(r'^/[a-zA-Z0-9_-]{1,160}\.(?:jpe?g|png|webp)$');
final _tvMazePath = RegExp(r'^/uploads/images/(?:[\w-]+/)+\d+\.jpg$');

List<Json> currentPlaybacks(Json snapshot) {
  final measuredAt = _seconds(snapshot['ts']);
  return objects(snapshot['devices'])
      .where((row) {
        final seen = _seconds(row['last_seen']);
        return _activeStates.contains(row['state']) &&
            _text(object(row['now'])['title']).isNotEmpty &&
            (measuredAt == null || seen == null || measuredAt - seen <= 45);
      })
      .toList(growable: false);
}

/// Artwork is served by the configured local media server. Never fetch an
/// arbitrary URL or forward query parameters supplied by a playback client.
Uri? playbackArtworkUri(Object? artwork, int port) {
  if (artwork is! String || artwork.length > 750 || port < 1 || port > 65535) {
    return null;
  }
  final uri = Uri.tryParse(artwork);
  if (uri == null || uri.hasScheme || uri.hasAuthority || uri.hasFragment) {
    return null;
  }
  final authority = '127.0.0.1:$port';
  if (_coverRoute.hasMatch(artwork)) return Uri.http(authority, artwork);

  final String? image;
  if (_tmdbPath.hasMatch(artwork)) {
    image = artwork;
  } else if (uri.path == '/api/image' &&
      uri.queryParametersAll['path']?.length == 1) {
    image = uri.queryParameters['path'];
  } else {
    return null;
  }
  if (image == null || !_allowedImage(image)) return null;
  return Uri.http(authority, '/api/image', {'path': image, 'size': 'w185'});
}

bool _allowedImage(String image) {
  if (_tmdbPath.hasMatch(image)) return true;
  final uri = Uri.tryParse(image);
  return uri != null &&
      uri.scheme == 'https' &&
      uri.host == 'static.tvmaze.com' &&
      !uri.hasPort &&
      uri.userInfo.isEmpty &&
      !uri.hasQuery &&
      !uri.hasFragment &&
      _tvMazePath.hasMatch(uri.path);
}

String _text(Object? value) => value is String ? value.trim() : '';

double? _seconds(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value.toDouble() : null;

class LivePlaybackCard extends StatelessWidget {
  const LivePlaybackCard({super.key, required this.device, this.controller});

  final Json device;
  final ServerController? controller;

  @override
  Widget build(BuildContext context) {
    final now = object(device['now']);
    final title = _text(now['title']);
    final music = const {'music', 'audio', 'radio'}.contains(now['kind']);
    final episode = const {'episode', 'series', 'tv'}.contains(now['kind']);
    final details = [
      now['artist'],
      now['series_title'],
      now['subtitle'],
    ].map(_text).where((text) => text.isNotEmpty && text != title).firstOrNull;
    final (label, tone) = switch (device['state']) {
      'paused' => (tr('En pause'), warning),
      'buffering' => (tr('Chargement'), blue),
      _ => (music ? tr('En écoute') : tr('En lecture'), green),
    };
    final position = _seconds(now['position']);
    final total = _seconds(now['duration']);
    final fraction = position != null && total != null && total > 0
        ? (position / total).clamp(0.0, 1.0).toDouble()
        : null;
    final account = _account();
    final name = _text(account['display_name']);
    final deviceName = _text(device['name']);
    final fileKey = _text(now['file_key']);
    final deviceId = _text(device['device']);
    final hasFile =
        controller?.online == true &&
        controller?.snapshot['playing_files_supported'] == true &&
        now['file_available'] == true &&
        fileKey.isNotEmpty &&
        deviceId.isNotEmpty;

    final media = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _artwork(now, music: music, episode: episode),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  dot(tone, size: 6),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: tone, fontSize: 11),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Tooltip(
                message: title,
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    height: 1.15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (details != null) ...[
                const SizedBox(height: 3),
                Text(
                  details,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: muted, fontSize: 11),
                ),
              ],
            ],
          ),
        ),
      ],
    );
    final listener = Row(
      children: [
        if (controller != null && name.isNotEmpty)
          AccountAvatar(controller: controller!, account: account, size: 23)
        else
          iconBadge(Icons.person_outline_rounded, blue, size: 23),
        const SizedBox(width: 7),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name.isEmpty ? tr('Compte inconnu') : name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
              if (deviceName.isNotEmpty)
                Text(
                  deviceName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: muted, fontSize: 11),
                ),
            ],
          ),
        ),
      ],
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: raised,
        border: Border.all(color: lineSoft),
        borderRadius: BorderRadius.circular(radiusMd),
      ),
      child: Padding(
        padding: const EdgeInsets.all(11),
        child: LayoutBuilder(
          builder: (context, bounds) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (bounds.maxWidth >= 420)
                Row(
                  children: [
                    Expanded(flex: 5, child: media),
                    const SizedBox(width: 14),
                    const SizedBox(
                      height: 30,
                      child: VerticalDivider(width: 1),
                    ),
                    const SizedBox(width: 14),
                    Expanded(flex: 3, child: listener),
                  ],
                )
              else ...[
                media,
                const SizedBox(height: 10),
                listener,
              ],
              if (fraction != null) ...[
                const SizedBox(height: 9),
                Semantics(
                  label: tr('Progression'),
                  value: tr('{n} %', {'n': (fraction * 100).round()}),
                  child: progress(fraction, tone),
                ),
                const SizedBox(height: 4),
                Text(
                  '${duration(position!)} / ${duration(total!)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: muted,
                    fontSize: 10,
                    fontFeatures: tabular,
                  ),
                ),
              ],
              if (hasFile) ...[
                const SizedBox(height: 5),
                _fileActions(
                  context,
                  deviceId,
                  fileKey,
                  compact: bounds.maxWidth < 365,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _fileActions(
    BuildContext context,
    String deviceId,
    String fileKey, {
    required bool compact,
  }) {
    Future<void> show(bool directory) async {
      try {
        await controller!.openPlayingFile(
          device: deviceId,
          fileKey: fileKey,
          directory: directory,
        );
      } catch (error) {
        if (!context.mounted) return;
        final message = error is ConsoleRequestError
            ? error.message
            : tr('Impossible d’afficher le fichier en cours.');
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    }

    if (compact) {
      return Align(
        alignment: Alignment.centerRight,
        child: PopupMenuButton<bool>(
          tooltip: tr('Actions du fichier'),
          icon: const Icon(Icons.folder_copy_outlined, size: 17, color: muted),
          onSelected: show,
          itemBuilder: (_) => [
            PopupMenuItem(value: false, child: Text(tr('Voir le fichier'))),
            PopupMenuItem(value: true, child: Text(tr('Ouvrir le dossier'))),
          ],
        ),
      );
    }
    final style = TextButton.styleFrom(
      foregroundColor: blue,
      minimumSize: const Size(0, 32),
      padding: const EdgeInsets.symmetric(horizontal: 7),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 5,
      children: [
        TextButton.icon(
          onPressed: () => show(false),
          style: style,
          icon: const Icon(Icons.insert_drive_file_outlined, size: 15),
          label: Text(tr('Voir le fichier')),
        ),
        TextButton.icon(
          onPressed: () => show(true),
          style: style,
          icon: const Icon(Icons.folder_open_outlined, size: 15),
          label: Text(tr('Ouvrir le dossier')),
        ),
      ],
    );
  }

  Json _account() {
    final username = _text(device['username']);
    final accounts = controller?.accountSummaries ?? const <Json>[];
    final userId = device['user_id'];
    final matched = accounts.where((account) {
      if (userId is int) return account['id'] == userId;
      return username.isNotEmpty &&
          _text(account['username']).toLowerCase() == username.toLowerCase();
    }).firstOrNull;
    final verifiedName = _text(device['display_name']);
    final accountName = _text(matched?['display_name']);
    return {
      ...?matched,
      if (device['avatar_url'] != null) 'avatar_url': device['avatar_url'],
      if (device['avatar_color'] != null)
        'avatar_color': device['avatar_color'],
      'display_name': verifiedName.isNotEmpty
          ? verifiedName
          : accountName.isNotEmpty
          ? accountName
          : username,
    };
  }

  Widget _artwork(Json now, {required bool music, required bool episode}) {
    final server = controller;
    final fallback = ColoredBox(
      color: (music ? gold : blue).withValues(alpha: .13),
      child: Center(
        child: Icon(
          music
              ? Icons.album_outlined
              : episode
              ? Icons.tv_rounded
              : Icons.movie_outlined,
          size: 24,
          color: music ? gold : blue,
        ),
      ),
    );
    Widget image = fallback;
    if (server != null && server.online && !server.demo) {
      final reportedPort = server.snapshot['port'];
      final port = reportedPort is int ? reportedPort : server.port;
      final uri =
          playbackArtworkUri(now['artwork_url'], port) ??
          playbackArtworkUri(now['poster'], port);
      if (uri != null) {
        final cache = _artworkCache[server] ??= LocalImageCache();
        final key = (uri, server.ownedPid);
        image = FutureBuilder<Uint8List?>(
          key: ValueKey(key),
          future: cache.load(uri, server.ownedPid),
          builder: (context, snapshot) {
            final pixels = (58 * MediaQuery.devicePixelRatioOf(context))
                .round()
                .clamp(58, 384);
            final bytes = snapshot.data;
            return bytes == null
                ? fallback
                : Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    cacheWidth: pixels,
                    errorBuilder: (_, _, _) => fallback,
                  );
          },
        );
      }
    }
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radiusSm),
        child: SizedBox(width: 58, height: music ? 58 : 73, child: image),
      ),
    );
  }
}
