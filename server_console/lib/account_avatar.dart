import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'controller.dart';
import 'local_image_cache.dart';
import 'regie_theme.dart' as theme;

final _avatarPath = RegExp(
  r'^/static/uploads/avatars/[a-zA-Z0-9_-]+\.(?:jpe?g|png|webp|gif)$',
  caseSensitive: false,
);
final _avatarColor = RegExp(r'^#[a-fA-F0-9]{6}$');
final _caches = Expando<LocalImageCache>();

class AccountAvatar extends StatelessWidget {
  const AccountAvatar({
    super.key,
    required this.controller,
    required this.account,
    required this.size,
  });

  final ServerController controller;
  final Json account;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fallback = _initials();
    final path = account['avatar_url'];
    final runningPort =
        controller.snapshot['port'] ?? controller.connection['server_port'];
    final port = runningPort is int ? runningPort : controller.port;
    Widget child = fallback;
    if (!controller.demo &&
        controller.online &&
        port > 0 &&
        port <= 65535 &&
        path is String &&
        _avatarPath.matchAsPrefix(path)?.end == path.length) {
      final uri = Uri.http('127.0.0.1:$port', path);
      final cache = _caches[controller] ??= LocalImageCache();
      final pixels = (size * MediaQuery.devicePixelRatioOf(context))
          .round()
          .clamp(24, 384);
      final key = (uri, controller.ownedPid);
      child = FutureBuilder<Uint8List?>(
        key: ValueKey(key),
        future: cache.load(uri, controller.ownedPid),
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          if (bytes == null) return fallback;
          return Image.memory(
            bytes,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: pixels,
            excludeFromSemantics: true,
            errorBuilder: (context, error, stack) => fallback,
          );
        },
      );
    }

    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * .27),
        child: SizedBox.square(dimension: size, child: child),
      ),
    );
  }

  Widget _initials() {
    final shown = '${account['display_name'] ?? ''}'.trim();
    final name = shown.isEmpty ? '${account['username'] ?? ''}'.trim() : shown;
    final initials = name
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .take(2)
        .map((part) => part.characters.first.toUpperCase())
        .join();
    final custom = account['avatar_color'];
    final tint =
        custom is String && _avatarColor.matchAsPrefix(custom)?.end == 7
        ? Color(0xff000000 | int.parse(custom.substring(1, 7), radix: 16))
        : theme.gold;
    return ColoredBox(
      color: Color.lerp(theme.panel, tint, .22)!,
      child: Center(
        child: Text(
          initials.isEmpty ? '?' : initials,
          maxLines: 1,
          style: TextStyle(
            color: Color.lerp(theme.foreground, tint, .26),
            fontSize: size * .37,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
