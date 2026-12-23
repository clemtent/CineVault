import 'dart:ui' as ui;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../design/cv_components.dart';
import '../design/cv_connection.dart';
import '../theme.dart' show decodeCap;
import '../design/cv_tv_text_entry.dart';
import '../i18n.dart';
import 'setup_screen.dart';
import 'tv_pairing_screen.dart';

/// Connexion (DESIGN_SYSTEM §6.18) : mur d'affiches animé (flou appliqué UNE fois par
/// ImageFiltered sur le mur, jamais de BackdropFilter plein écran ; aucun flou sur TV
/// ni en Mode performance), carte opaque de 420 dp max, champs du thème avec
/// AutofillGroup (gestionnaires de mots de passe), Entrée sur l'identifiant → mot de
/// passe, Entrée sur le mot de passe → connexion, œil afficher / masquer, bouton à
/// largeur fixe avec spinner intégré, erreurs SOUS le champ concerné.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _userFocus = FocusNode(debugLabel: 'login-user');
  final _passFocus = FocusNode(debugLabel: 'login-pass');
  final _submitFocus = FocusNode(debugLabel: 'login-submit');
  bool _loading = false;
  bool _obscure = true;
  String? _userError;
  String? _passError;
  String? _error; // erreur générale (serveur injoignable, réseau)
  List<String> _posters = [];

  @override
  void initState() {
    super.initState();
    _loadPosters();
  }

  Future<void> _loadPosters() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    try {
      final movies = await api.movies();
      final withImg = movies.where((m) => m.posterPath.isNotEmpty).toList()..shuffle();
      final urls = withImg.take(40).map((m) => api.imageUrl(m.posterPath, size: 'w342')).toList();
      if (mounted) setState(() => _posters = urls);
    } catch (_) {}
  }

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    _userFocus.dispose();
    _passFocus.dispose();
    _submitFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_loading) return;
    final u = _user.text.trim();
    final p = _pass.text;
    setState(() {
      _userError = u.isEmpty ? tr('Entre ton identifiant') : null;
      _passError = p.isEmpty ? tr('Entre ton mot de passe') : null;
      _error = null;
    });
    if (u.isEmpty) {
      _userFocus.requestFocus();
      return;
    }
    if (p.isEmpty) {
      _passFocus.requestFocus();
      return;
    }
    setState(() => _loading = true);
    final err = await context.read<AppState>().login(u, p);
    // Succès : on dit au gestionnaire de mots de passe d'enregistrer (avant que l'écran
    // ne soit remplacé par la coque).
    if (err == null) TextInput.finishAutofillContext();
    if (!mounted) return;
    final network = err == tr('Serveur injoignable') || err == tr('Erreur de connexion');
    setState(() {
      _loading = false;
      _passError = (err != null && !network) ? err : null;
      _error = network ? err : null;
    });
    if (err != null && !network) {
      _pass.selection = TextSelection(baseOffset: 0, extentOffset: _pass.text.length);
      _passFocus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final blur = cvGlassAllowed(context) && !CvMotion.reduced(context);
    if (f.isTv) {
      return CvTvConnectionLayout(title: tr('Connexion à CinéVault'),
        description: tr('Connecte-toi à ton compte avec la télécommande pour retrouver tes films et ta progression.'),
        form: _form(f));
    }
    Widget wall = _PosterWall(posters: _posters);
    if (blur) {
      // Flou du MUR lui-même (une passe), pas un BackdropFilter plein écran.
      wall = ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6), child: wall);
    }
    return CvConnectionCard(backdrop: _posters.isNotEmpty ? wall : null, child: _form(f));
  }

  Widget _form(CvFormat f) {
    final fieldStyle = CvType.title(f).copyWith(fontWeight: FontWeight.w400); // 16 min (pas de zoom iOS)
    return AutofillGroup(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!f.isTv) ...[
            const CvConnectionMark(),
            const SizedBox(height: CvSpace.s6),
          ],
          Semantics(
            header: true,
            child: Text(tr('Ton compte CinéVault'), style: CvType.headline(f)),
          ),
          const SizedBox(height: CvSpace.s1),
          if (!f.isTv) Text(tr('Utilise les identifiants créés sur ton serveur.'),
              style: CvType.body(f).copyWith(color: CvColors.text2)),
          SizedBox(height: f.isTv ? CvSpace.s4 : CvSpace.s6),
          if (f.isTv) CvTvEntryField(label: tr('Identifiant'), controller: _user, focusNode: _userFocus,
            autofocus: true, icon: Icons.person_outline_rounded, error: _userError,
            onChanged: (_) => setState(() => _userError = null), onCompleted: () => _passFocus.requestFocus())
          else TextField(
            controller: _user,
            focusNode: _userFocus,
            autofocus: f.isTv, // TV : un point de départ pour la télécommande
            style: fieldStyle,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.username],
            onChanged: (_) {
              if (_userError != null) setState(() => _userError = null);
            },
            onSubmitted: (_) => _passFocus.requestFocus(),
            decoration: InputDecoration(
              labelText: tr('Identifiant'),
              prefixIcon: const Icon(Icons.person_outline_rounded),
              errorText: _userError,
            ),
          ),
          const SizedBox(height: CvSpace.s3),
          if (f.isTv) CvTvEntryField(label: tr('Mot de passe'), controller: _pass, focusNode: _passFocus,
            icon: Icons.lock_outline_rounded, secret: true, obscure: _obscure, error: _passError,
            onChanged: (_) => setState(() => _passError = null), onCompleted: () => _submitFocus.requestFocus())
          else TextField(
            controller: _pass,
            focusNode: _passFocus,
            style: fieldStyle,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.visiblePassword,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.password],
            onChanged: (_) {
              if (_passError != null) setState(() => _passError = null);
            },
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: tr('Mot de passe'),
              prefixIcon: const Icon(Icons.lock_outline_rounded),
              errorText: _passError,
              suffixIcon: IconButton(
                tooltip: _obscure ? tr('Afficher le mot de passe') : tr('Masquer le mot de passe'),
                icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          if (f.isTv) Align(alignment: Alignment.centerRight, child: CvButton.ghost(
            label: _obscure ? tr('Afficher le mot de passe') : tr('Masquer le mot de passe'),
            icon: _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
            onPressed: () => setState(() => _obscure = !_obscure))),
          if (_error != null) ...[
            const SizedBox(height: CvSpace.s4),
            Semantics(
              liveRegion: true,
              child: Row(children: [
                const Icon(Icons.cloud_off_rounded, size: CvSizes.iconMd, color: CvColors.danger),
                const SizedBox(width: CvSpace.s2),
                Expanded(
                  child: Text(tr('{error} — vérifie que le serveur est allumé.', {'error': _error!}),
                      style: CvType.bodySm(f).copyWith(color: CvColors.danger)),
                ),
              ]),
            ),
          ],
          SizedBox(height: f.isTv ? CvSpace.s3 : CvSpace.s6),
          CvButton.accent(
            label: tr('Se connecter'),
            icon: Icons.login_rounded,
            size: CvButtonSize.lg,
            loading: _loading,
            focusNode: _submitFocus,
            expand: true,
            onPressed: _submit,
          ),
          const SizedBox(height: CvSpace.s2),
          if (f.isTv) CvButton.secondary(label: tr('Se connecter avec le téléphone'), icon: Icons.qr_code_rounded,
            onPressed: _loading ? null : () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => TvPairingScreen(app: context.read<AppState>())))),
          CvButton.ghost(label: tr('Changer de serveur'), icon: Icons.dns_outlined,
            onPressed: _loading ? null : () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const SetupScreen(returnOnSuccess: true)))),
        ],
      ),
    );
  }
}

/// Mur d'affiches animé : colonnes qui défilent lentement en boucle (figé en mouvement
/// réduit).
class _PosterWall extends StatefulWidget {
  final List<String> posters;
  const _PosterWall({required this.posters});
  @override
  State<_PosterWall> createState() => _PosterWallState();
}

class _PosterWallState extends State<_PosterWall> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 55));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (CvMotion.reduced(context)) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.posters.isEmpty) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final cols = (size.width / 120).ceil().clamp(3, 7);
    final colW = size.width / cols;
    final posterH = colW * 1.5;
    final perCol = (size.height / posterH).ceil() + 2;
    final loopH = posterH * perCol;
    const gap = CvSpace.s1 / 2;

    return Row(
      children: List.generate(cols, (col) {
        final up = col.isEven;
        // bande tuilée (2e moitié = 1re moitié) → boucle sans saut
        final strip = Column(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(perCol * 2, (i) {
            final url = widget.posters[(col * 5 + (i % perCol)) % widget.posters.length];
            return Padding(
              padding: const EdgeInsets.all(gap),
              child: ClipRRect(
                borderRadius: CvRadius.brSm,
                child: SizedBox(
                  width: colW,
                  height: posterH - 2 * gap,
                  child: CachedNetworkImage(
                    imageUrl: url,
                    fit: BoxFit.cover,
                    memCacheWidth: decodeCap(context, colW, maxCap: 400),
                    placeholder: (c, u) => const ColoredBox(color: CvColors.surface1),
                    errorWidget: (c, u, e) => const ColoredBox(color: CvColors.surface1),
                  ),
                ),
              ),
            );
          }),
        );
        return Expanded(
          child: ClipRect(
            child: OverflowBox(
              maxHeight: double.infinity,
              alignment: Alignment.topCenter,
              child: AnimatedBuilder(
                animation: _c,
                builder: (c, child) {
                  final base = _c.value * loopH;
                  final dy = up ? -base : base - loopH;
                  return Transform.translate(offset: Offset(0, dy), child: child);
                },
                child: strip,
              ),
            ),
          ),
        );
      }),
    );
  }
}
