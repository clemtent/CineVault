import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../api.dart';
import '../app_state.dart';
import '../design/cv_components.dart';
import '../design/cv_tv_text_entry.dart';
import '../i18n.dart';
import '../tv_pair_qr.dart';

class TvPairingScreen extends StatefulWidget {
  const TvPairingScreen({super.key, required this.app});
  final AppState app;

  @override
  State<TvPairingScreen> createState() => _TvPairingScreenState();
}

class _TvPairingScreenState extends State<TvPairingScreen> {
  Timer? _nextPoll;
  String _code = '';
  List<List<bool>>? _qr;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _nextPoll?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    _nextPoll?.cancel();
    setState(() {
      _loading = true;
      _error = null;
      _code = '';
      _qr = null;
    });
    final api = widget.app.api;
    if (api == null) {
      _failure(tr('Serveur injoignable.'));
      return;
    }
    try {
      final data = await api.tvPair('start', {'device_name': widget.app.deviceName});
      if (!mounted) return;
      final code = data['code'] as String?;
      final pollToken = data['poll_token'] as String?;
      final expires = data['expires_in'] as num?;
      if (code == null || pollToken == null || expires == null || expires <= 0) {
        _failure(data['status'] == 'unsupported'
            ? tr('Ce serveur ne propose pas encore la connexion par code.')
            : '${data['error'] ?? tr('Impossible de créer un code. Réessaie dans un instant.')}');
        return;
      }
      final url = Uri.parse(api.baseUrl).resolve('${data['verify_url'] ?? ''}');
      setState(() {
        _code = code;
        _qr = url.hasAuthority && (url.scheme == 'http' || url.scheme == 'https')
            ? tvPairQrModules(url.toString()) : null;
        _loading = false;
      });
      _schedule(api, pollToken, DateTime.now().add(Duration(seconds: expires.toInt())));
    } catch (_) {
      _failure(tr('Serveur injoignable.'));
    }
  }

  void _failure(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _loading = false;
    });
  }

  void _schedule(Api api, String pollToken, DateTime deadline) {
    _nextPoll = Timer(const Duration(seconds: 3), () => _poll(api, pollToken, deadline));
  }

  Future<void> _poll(Api api, String pollToken, DateTime deadline) async {
    if (!mounted) return;
    if (!DateTime.now().isBefore(deadline)) {
      _failure(tr('Le code a expiré. Génère un nouveau code.'));
      return;
    }
    try {
      final data = await api.tvPair('poll', {'poll_token': pollToken});
      if (!mounted) return;
      if (data['status'] == 'expired') {
        _failure(tr('Le code a expiré. Génère un nouveau code.'));
        return;
      }
      if (data['status'] == 'approved') {
        final error = await widget.app.acceptLogin(api, data);
        if (!mounted) return;
        if (error == null) {
          Navigator.of(context).pop();
        } else {
          _failure(error);
        }
        return;
      }
    } catch (_) {
      // Une coupure temporaire ne doit pas annuler le code affiché.
    }
    if (mounted) _schedule(api, pollToken, deadline);
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final qr = _qr;
    return CvTvConnectionLayout(
      title: tr('Connecter\nla télévision'),
      description: tr('Utilise ton téléphone pour confirmer la connexion à ton compte CinéVault.'),
      form: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_loading) const Center(child: CircularProgressIndicator()),
        if (_error case final error?) ...[
          Text(error, style: CvType.body(f), textAlign: TextAlign.center),
          const SizedBox(height: CvSpace.s3),
          CvButton.accent(label: tr('Nouveau code'), autofocus: true, onPressed: _start),
        ],
        if (!_loading && _error == null) ...[
          if (qr != null) Center(child: Semantics(label: tr('Code QR de connexion'),
            child: CustomPaint(size: const Size.square(196), painter: TvPairQrPainter(qr)))),
          const SizedBox(height: CvSpace.s2),
          Text(_code, style: CvType.headline(f).copyWith(letterSpacing: 5), textAlign: TextAlign.center),
          const SizedBox(height: CvSpace.s2),
          Text(qr == null
              ? tr('Dans l’APK du téléphone, ouvre Paramètres → Connecter une TV et entre ce code.')
              : tr('Scanne le QR ou saisis ce code sous Paramètres → Connecter une TV sur ton téléphone.'),
            style: CvType.bodySm(f), textAlign: TextAlign.center),
        ],
        const SizedBox(height: CvSpace.s3),
        CvButton.ghost(label: tr('Retour'), autofocus: _error == null, onPressed: () => Navigator.of(context).pop()),
      ]),
    );
  }
}

Future<void> showTvPairApproval(BuildContext context, Api api) async {
  await CvSheet.show<void>(context, title: tr('Connecter une TV'), builder: (_) => _TvPairApproval(api: api));
}

class _TvPairApproval extends StatefulWidget {
  const _TvPairApproval({required this.api});
  final Api api;

  @override
  State<_TvPairApproval> createState() => _TvPairApprovalState();
}

class _TvPairApprovalState extends State<_TvPairApproval> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _approve() async {
    if (_busy) return;
    final code = _code.text;
    if (code.length != 6) {
      setState(() => _error = tr('Entre les six chiffres affichés sur la TV.'));
      return;
    }
    setState(() { _busy = true; _error = null; });
    String error;
    try {
      final data = await widget.api.tvPair('approve', {'code': code});
      if (!mounted) return;
      if (data['ok'] == true) {
        final name = '${data['device_name'] ?? tr('Télévision')}';
        Navigator.of(context).pop();
        CvToast.show(context, tr('{name} connectée', {'name': name}), kind: CvToastKind.success);
        return;
      }
      error = data['status'] == 'unsupported'
          ? tr('Ce serveur ne propose pas encore la connexion par code.')
          : '${data['error'] ?? tr('Code invalide, expiré ou déjà autorisé.')}';
    } catch (_) {
      error = tr('Serveur injoignable.');
    }
    if (mounted) setState(() { _busy = false; _error = error; });
  }

  @override
  Widget build(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(tr('Saisis le code affiché sur ta télévision pour autoriser cet appareil à utiliser ton compte.')),
      const SizedBox(height: CvSpace.s3),
      TextField(controller: _code, enabled: !_busy, keyboardType: TextInputType.number,
        autocorrect: false, enableSuggestions: false,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
        decoration: InputDecoration(labelText: tr('Code de la TV'), errorText: _error), onSubmitted: (_) => _approve()),
      const SizedBox(height: CvSpace.s3),
      CvButton.accent(label: tr('Autoriser la connexion'), loading: _busy, onPressed: _approve),
    ]);
  }
}
