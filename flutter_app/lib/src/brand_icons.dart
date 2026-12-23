import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

const _spotify =
    '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="12" fill="#1DB954"/>'
    '<path d="M17.4 10.8c-2.9-1.72-7.7-1.88-10.46-1.04a.86.86 0 1 1-.5-1.64c3.17-.96 8.47-.77 11.8 1.2a.85.85 0 0 1-.84 1.48zm-.1 2.55a.71.71 0 0 1-.98.24c-2.42-1.49-6.1-1.92-8.96-1.05a.71.71 0 1 1-.41-1.36c3.26-.99 7.32-.51 10.1 1.19a.71.71 0 0 1 .25.98zm-1.1 2.45a.57.57 0 0 1-.78.19c-2.11-1.29-4.77-1.58-7.9-.86a.57.57 0 1 1-.25-1.11c3.42-.78 6.36-.45 8.73 1.01.27.16.35.51.2.77z" fill="#fff"/></svg>';

const _apple =
    '<svg viewBox="0 0 24 24"><defs><linearGradient id="amg" x1="0" y1="0" x2="0" y2="1">'
    '<stop offset="0" stop-color="#FB5C74"/><stop offset="1" stop-color="#FA233B"/></linearGradient></defs>'
    '<rect width="24" height="24" rx="6" fill="url(#amg)"/>'
    '<path d="M16 6.4l-6.2 1.3v6.55a2.05 2.05 0 1 0 1.2 1.86V9.7l4.8-1v3.05a2.05 2.05 0 1 0 1.2 1.86V6.4z" fill="#fff"/></svg>';

const _ytmusic =
    '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="12" fill="#FF0000"/>'
    '<circle cx="12" cy="12" r="6.5" fill="none" stroke="#fff" stroke-width="1.4"/>'
    '<polygon points="10.3,8.8 15.2,12 10.3,15.2" fill="#fff"/></svg>';

/// Vrai logo de marque (Spotify / Apple Music / YouTube Music).
class BrandIcon extends StatelessWidget {
  final String service;
  final double size;
  const BrandIcon(this.service, {super.key, this.size = 26});

  @override
  Widget build(BuildContext context) {
    final svg = service == 'apple'
        ? _apple
        : service == 'ytmusic'
            ? _ytmusic
            : _spotify;
    return SvgPicture.string(svg, width: size, height: size);
  }
}
