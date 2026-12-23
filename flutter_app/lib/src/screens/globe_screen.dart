import '../i18n.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';

/// Cinéma mondial → globe 3D réaliste (three-globe dans une WebView, comme le web).
/// Retour : bouton icône v3 focalisable (TV : Retour de la télécommande).
class GlobeScreen extends StatefulWidget {
  const GlobeScreen({super.key});
  @override
  State<GlobeScreen> createState() => _GlobeScreenState();
}

class _GlobeScreenState extends State<GlobeScreen> {
  late final WebViewController _ctrl;

  @override
  void initState() {
    super.initState();
    final api = context.read<AppState>().api;
    final base = api?.baseUrl ?? '';
    _ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(CvColors.bg)
      ..setNavigationDelegate(NavigationDelegate(onPageFinished: (_) => _inject()))
      // Servie par le serveur (http) → la texture de la Terre se charge (pas de blocage file://).
      ..loadRequest(Uri.parse('$base/static/globe-mobile.html'));
  }

  Future<void> _inject() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    try {
      final d = await api.countries();
      final countries = (d['countries'] as List?) ?? [];
      final films = (d['films'] as num?)?.toInt() ?? 0;
      await _ctrl.runJavaScript('openWorldGlobe(${jsonEncode(countries)}, $films);');
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: Stack(children: [
        Positioned.fill(child: WebViewWidget(controller: _ctrl)),
        SafeArea(
          child: Padding(
            padding: EdgeInsets.all(f.isTv ? CvSpace.s6 : CvSpace.s2),
            child: Align(
              alignment: Alignment.topLeft,
              child: CvIconButton(
                icon: Icons.arrow_back_rounded,
                tooltip: tr('Retour'),
                autofocus: f.isTv,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}
