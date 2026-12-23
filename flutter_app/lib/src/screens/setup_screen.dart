import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../design/cv_components.dart';
import '../design/cv_connection.dart';
import '../downloads.dart';
import 'downloads_screen.dart';
import '../design/cv_tv_text_entry.dart';
import '../i18n.dart';

/// Premier lancement : adresses du serveur CinéVault (réseau local puis publique).
/// Même carte que la connexion (opaque, 460 dp max), champs du thème, Entrée passe au
/// champ suivant puis valide, erreur annoncée sous les champs, bouton avec spinner
/// intégré, et accès direct aux TÉLÉCHARGEMENTS (lisibles sans serveur ni compte).
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, this.returnOnSuccess = false});
  final bool returnOnSuccess;
  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  late final TextEditingController _local;
  late final TextEditingController _public;
  final _publicFocus = FocusNode(debugLabel: 'setup-public');
  final _localFocus = FocusNode(debugLabel: 'setup-local');
  final _submitFocus = FocusNode(debugLabel: 'setup-submit');
  String? _localError, _publicError;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    _local = TextEditingController(text: app.localUrl);
    _public = TextEditingController(text: app.publicUrl);
  }

  @override
  void dispose() {
    _local.dispose();
    _public.dispose();
    _publicFocus.dispose();
    _localFocus.dispose(); _submitFocus.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final app = context.read<AppState>();
    if (app.resolving) return;
    String normalize(String text) {
      var value = text.trim();
      if (value.isNotEmpty && !value.contains('://')) value = 'http://$value';
      while (value.endsWith('/')) { value = value.substring(0, value.length - 1); }
      return value;
    }
    bool valid(String value) {
      try { final uri = Uri.parse(value); return ['http', 'https'].contains(uri.scheme) && uri.host.isNotEmpty && uri.port > 0 && uri.port <= 65535; }
      catch (_) { return false; }
    }
    final local = normalize(_local.text), public = normalize(_public.text);
    setState(() {
      _localError = local.isEmpty && public.isEmpty ? tr('Renseigne au moins une adresse serveur') : local.isNotEmpty && !valid(local) ? tr('Adresse locale invalide') : null;
      _publicError = public.isNotEmpty && !valid(public) ? tr('Adresse publique invalide') : null;
    });
    if (_localError != null || _publicError != null) {
      (_localError != null ? _localFocus : _publicFocus).requestFocus(); return;
    }
    _local.text = local; _public.text = public;
    if (!CvTokens.of(context).isTv) FocusManager.instance.primaryFocus?.unfocus();
    await app.saveServers(local, public);
    if (mounted && widget.returnOnSuccess && app.serverReachable && app.api != null) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final f = CvTokens.of(context).format;
    final hasDownloads = context.select<Downloads, bool>(
        (dl) => dl.videoItems.any((it) => it.status == DlStatus.done));
    final fieldStyle = CvType.title(f).copyWith(fontWeight: FontWeight.w400); // 16 min
    if (f.isTv) {
      return CvTvConnectionLayout(title: tr('Connecte ton téléviseur'),
        description: tr('Choisis le serveur qui héberge ta bibliothèque. Sélectionne une adresse avec OK pour la modifier.'),
        form: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Adresses du serveur'), style: CvType.headline(f)), const SizedBox(height: CvSpace.s4),
          CvTvEntryField(label: tr('Adresse locale'), controller: _local, focusNode: _localFocus,
            address: true, autofocus: true, icon: Icons.home_outlined, error: _localError,
            onChanged: (_) => setState(() => _localError = null), onCompleted: () => _publicFocus.requestFocus()),
          const SizedBox(height: CvSpace.s3),
          CvTvEntryField(label: tr('Adresse publique · facultative'), controller: _public, focusNode: _publicFocus,
            address: true, icon: Icons.public_rounded, error: _publicError,
            onChanged: (_) => setState(() => _publicError = null), onCompleted: () => _submitFocus.requestFocus()),
          if (app.error != null && !app.resolving) Padding(padding: const EdgeInsets.only(top: CvSpace.s3),
            child: Text(tr('{error} — vérifie l’adresse et le serveur.', {'error': app.error!}), style: CvType.bodySm(f).copyWith(color: CvColors.danger))),
          const SizedBox(height: CvSpace.s4),
          CvButton.accent(label: tr('Se connecter au serveur'), icon: Icons.wifi_tethering_rounded, focusNode: _submitFocus,
            loading: app.resolving, expand: true, onPressed: _save),
          if (widget.returnOnSuccess) CvButton.ghost(label: tr('Retour à la connexion'), icon: Icons.arrow_back_rounded,
            onPressed: () => Navigator.of(context).pop()),
          if (hasDownloads) CvButton.ghost(label: tr('Mes téléchargements'), icon: Icons.download_done_rounded,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()))),
        ]));
    }
    return CvConnectionCard(
      child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const CvConnectionMark(),
        const SizedBox(height: CvSpace.s6),
        Semantics(header: true, child: Text(tr('Serveur CinéVault'), style: CvType.headline(f))),
        const SizedBox(height: CvSpace.s2),
        Text(
          tr("L'app essaie d'abord le réseau local, puis l'adresse publique si tu es ailleurs."),
          style: CvType.body(f).copyWith(color: CvColors.text2),
        ),
        const SizedBox(height: CvSpace.s6),
        TextField(
          controller: _local,
          focusNode: _localFocus,
          autofocus: f.isTv,
          style: fieldStyle,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.next,
          onSubmitted: (_) => _publicFocus.requestFocus(),
          decoration: InputDecoration(
            labelText: tr('Adresse locale (Wi-Fi maison)'),
            hintText: 'http://192.168.1.10:5174',
            prefixIcon: Icon(Icons.home_outlined),
            errorText: _localError,
          ),
        ),
        const SizedBox(height: CvSpace.s3),
        TextField(
          controller: _public,
          focusNode: _publicFocus,
          style: fieldStyle,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _save(),
          decoration: InputDecoration(
            labelText: tr('Adresse publique (à distance)'),
            hintText: 'https://…',
            helperText: tr('Facultative'),
            prefixIcon: Icon(Icons.public_rounded),
            errorText: _publicError,
          ),
        ),
        if (app.error != null && !app.resolving) ...[
          const SizedBox(height: CvSpace.s4),
          Semantics(
            liveRegion: true,
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.cloud_off_rounded, size: CvSizes.iconMd, color: CvColors.danger),
              const SizedBox(width: CvSpace.s2),
              Expanded(
                child: Text(
                  tr('{error} — vérifie l’adresse et que le serveur est allumé.', {'error': app.error!}),
                  style: CvType.bodySm(f).copyWith(color: CvColors.danger),
                ),
              ),
            ]),
          ),
        ],
        const SizedBox(height: CvSpace.s6),
        CvButton.accent(
          label: tr('Se connecter au serveur'),
          icon: Icons.wifi_tethering_rounded,
          size: CvButtonSize.lg,
          loading: app.resolving,
          expand: true,
          onPressed: _save,
        ),
        // Jamais connecté + serveur injoignable : les films/épisodes déjà
        // TÉLÉCHARGÉS restent lisibles — accès direct, sans compte ni réseau.
        if (hasDownloads && !app.resolving) ...[
          const SizedBox(height: CvSpace.s4),
          const Divider(height: 1, color: CvColors.stroke1),
          const SizedBox(height: CvSpace.s3),
          Center(
            child: CvButton.ghost(
              label: tr('Mes téléchargements'),
              icon: Icons.download_done_rounded,
              onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const DownloadsScreen())),
            ),
          ),
        ],
      ],
      ),
    );
  }
}
