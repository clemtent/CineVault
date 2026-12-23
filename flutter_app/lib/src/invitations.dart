import 'package:flutter/services.dart';

enum CvInvitationKind {
  list('cvList'), room('cvRoom'), jam('jam');

  const CvInvitationKind(this.queryKey);
  final String queryKey;
}

class CvInvitation {
  const CvInvitation._(this.kind, this.code);
  final CvInvitationKind kind;
  final String code;

  static CvInvitation? fromCode(CvInvitationKind kind, String input) {
    var code = input.trim();
    if (kind != CvInvitationKind.list) {
      code = code.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    }
    final format = switch (kind) {
      CvInvitationKind.list => RegExp(r'^[A-Za-z0-9_-]{1,64}$'),
      CvInvitationKind.room => RegExp(r'^[A-Z0-9]{8}$'),
      CvInvitationKind.jam => RegExp(r'^[A-Z0-9]{6}$'),
    };
    return format.hasMatch(code) ? CvInvitation._(kind, code) : null;
  }

  static CvInvitation? parseLink(String input) {
    if (input.length > 4096) return null;
    final uri = Uri.tryParse(input.trim());
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
    try {
      final segments = uri.pathSegments;
      final native = uri.scheme == 'cinevault' && uri.host == 'invite' && segments.length == 1;
      final web = uri.scheme == 'https' || uri.scheme == 'http';
      if (!native && !web) return null;
      final query = uri.queryParametersAll;
      for (final kind in CvInvitationKind.values) {
        if (web && segments.length == 3 && segments[0] == 'invitation' && segments[1] == kind.name) {
          return fromCode(kind, segments[2]);
        }
        final routed = (native && segments[0] == kind.name) ||
            (web && segments.length == 2 && segments[0] == 'invite' && segments[1] == kind.name);
        final candidates = routed ? query['code'] : kind == CvInvitationKind.jam && web
            ? Uri(query: uri.fragment).queryParametersAll[kind.queryKey] ?? query['cvJam'] ?? query[kind.queryKey]
            : query[kind.queryKey];
        if ((routed || web) && candidates != null && candidates.length == 1) {
          return fromCode(kind, candidates.single);
        }
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  static CvInvitation? fromInput(CvInvitationKind expected, String input) {
    final link = parseLink(input);
    if (link != null) return link.kind == expected ? link : null;
    return fromCode(expected, input);
  }

  String? shareUrl(Object? serverLink) {
    if (serverLink is String && serverLink.isNotEmpty) {
      final link = Uri.tryParse(serverLink);
      final invitation = parseLink(serverLink);
      if (link != null && (link.scheme == 'http' || link.scheme == 'https') &&
          invitation?.kind == kind && invitation?.code == code) {
        return link.toString();
      }
    }
    return null;
  }
}

abstract final class CvInvitationChannel {
  static const _channel = MethodChannel('cinevault/invitations');

  static Future<void> listen(void Function(CvInvitation) onInvite) async {
    Future<void> take() async {
      try {
        final uri = await _channel.invokeMethod<String>('take');
        final invite = uri == null ? null : CvInvitation.parseLink(uri);
        if (invite != null) onInvite(invite);
      } on PlatformException {
        // The Android intent bridge is optional on desktop.
      } on MissingPluginException {
        // The Android intent bridge is optional on desktop.
      }
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'available') await take();
    });
    await take();
  }
}
