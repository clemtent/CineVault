// Saisie TV : aucun clavier système ni écran tactile requis, mot de passe masqué.
import '../i18n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets.dart' show CvFocusable;
import 'cv_components.dart';
import 'cv_connection.dart';

class CvTvEntryField extends StatelessWidget {
  const CvTvEntryField({super.key, required this.label, required this.controller,
    required this.focusNode, this.icon = Icons.edit_outlined, this.secret = false,
    this.obscure = true, this.address = false, this.autofocus = false, this.error,
    this.onChanged, this.onCompleted});
  final String label;
  final TextEditingController controller;
  final FocusNode focusNode;
  final IconData icon;
  final bool secret, obscure, address, autofocus;
  final String? error;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onCompleted;

  Future<void> _edit(BuildContext context) async {
    final value = await showDialog<TextEditingValue>(context: context,
      useSafeArea: false, barrierDismissible: false,
      builder: (_) => CvTvTextEntry(label: label, initial: controller.value, secret: secret, address: address));
    if (!context.mounted) return;
    if (value != null) {
      controller.value = value; onChanged?.call(value.text); onCompleted?.call();
    } else { focusNode.requestFocus(); }
  }
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<TextEditingValue>(
    valueListenable: controller, builder: (context, value, _) {
      final f = CvTokens.of(context).format;
      final text = secret && obscure ? List.filled(value.text.characters.length, '•').join() : value.text;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        CvFocusable(focusNode: focusNode, autofocus: autofocus, onTap: () => _edit(context),
          semanticLabel: secret ? tr('{label}, {characters} caractères, OK pour modifier', {'label': label, 'characters': value.text.characters.length}) : tr('{label} : {text}, OK pour modifier', {'label': label, 'text': value.text}),
          radius: CvRadius.md,
          builder: (context, focused) => AnimatedContainer(
            duration: CvMotion.of(context, CvMotion.fast), curve: CvMotion.standard,
            constraints: const BoxConstraints(minHeight: 60),
            padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4, vertical: CvSpace.s3),
            decoration: BoxDecoration(color: focused ? CvColors.accentSoft : CvColors.surface1,
              borderRadius: CvRadius.brMd, border: Border.all(color: error != null ? CvColors.danger : CvColors.stroke2)),
            child: Row(children: [Icon(icon, color: focused ? CvColors.accent : CvColors.text2),
              const SizedBox(width: CvSpace.s3),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(label, style: CvType.caption(f)),
                Text(text.isEmpty ? tr('OK pour saisir') : text, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: CvType.title(f).copyWith(color: text.isEmpty ? CvColors.text3 : CvColors.text1)),
              ])), const SizedBox(width: CvSpace.s2),
              const Icon(Icons.keyboard_outlined, color: CvColors.text2),
            ]))),
        if (error != null) Padding(padding: const EdgeInsets.only(top: CvSpace.s1),
          child: Text(error!, style: CvType.bodySm(f).copyWith(color: CvColors.danger))),
      ]);
    });
}

class CvTvTextEntry extends StatefulWidget {
  const CvTvTextEntry({super.key, required this.label, required this.initial, this.secret = false, this.address = false});
  final String label;
  final TextEditingValue initial;
  final bool secret, address;
  @override
  State<CvTvTextEntry> createState() => _CvTvTextEntryState();
}
class _CvTvTextEntryState extends State<CvTvTextEntry> {
  late String _text = widget.initial.text;
  bool _upper = false, _symbols = false, _visible = false;
  final _nodes = List.generate(4, (r) => List.generate(10, (c) => FocusNode(debugLabel: 'tv-key-$r-$c')));
  final _shift = FocusNode(debugLabel: 'tv-key-shift');
  final _done = FocusNode(debugLabel: 'tv-key-done');
  static const _letters = ['1234567890', 'qwertyuiop', 'asdfghjkl@', 'zxcvbnm._-'];
  static const _special = ['!@#\$%^&*()', '[]{}<>+=/?', '\\|:;\'",~`€', 'áàâäéèêëîï'];
  void _add(String text) => setState(() => _text += text);
  void _erase() { if (_text.isNotEmpty) setState(() => _text = _text.characters.skipLast(1).toString()); }
  void _finish() => Navigator.of(context).pop(TextEditingValue(text: _text, selection: TextSelection.collapsed(offset: _text.length)));
  KeyEventResult _physical(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) { Navigator.of(context).pop(); return KeyEventResult.handled; }
    if (event.logicalKey == LogicalKeyboardKey.backspace) { _erase(); return KeyEventResult.handled; }
    final char = event.character;
    if (char != null && char.isNotEmpty && char.runes.first >= 32 &&
        event.logicalKey != LogicalKeyboardKey.space && event.logicalKey != LogicalKeyboardKey.select) {
      _add(char); return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
  KeyEventResult _gridKey(int row, int col, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft) { _nodes[row][(col + 9) % 10].requestFocus(); }
    else if (key == LogicalKeyboardKey.arrowRight) { _nodes[row][(col + 1) % 10].requestFocus(); }
    else if (key == LogicalKeyboardKey.arrowUp) { _nodes[(row + 3) % 4][col].requestFocus(); }
    else if (key == LogicalKeyboardKey.arrowDown) {
      if (row == 3) { _shift.requestFocus(); } else { _nodes[row + 1][col].requestFocus(); }
    } else { return KeyEventResult.ignored; }
    return KeyEventResult.handled;
  }
  @override
  void dispose() {
    for (final row in _nodes) { for (final node in row) { node.dispose(); } }
    _shift.dispose(); _done.dispose(); super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final rows = _symbols ? _special : _letters;
    final display = widget.secret && !_visible ? List.filled(_text.characters.length, '•').join() : _text;
    return Scaffold(backgroundColor: CvColors.bg, body: SafeArea(child: Focus(onKeyEvent: _physical,
      child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(CvSpace.s4),
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 780), child: Column(mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [Expanded(child: Text(widget.label, style: CvType.titleLg(f))),
              Text(tr('Retour pour annuler'), style: CvType.caption(f))]),
            const SizedBox(height: CvSpace.s2),
            Semantics(label: widget.secret && !_visible ? tr('Mot de passe, {characters} caractères', {'characters': _text.characters.length}) : _text,
              excludeSemantics: true, child: Container(height: 56, padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4),
                alignment: Alignment.centerLeft, decoration: const BoxDecoration(color: CvColors.surface1, borderRadius: CvRadius.brMd),
                child: Text(display.isEmpty ? tr('Saisis avec la télécommande ou un clavier') : display,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.title(f)))),
            const SizedBox(height: CvSpace.s2),
            for (int r = 0; r < 4; r++) ...[
              if (r > 0) const SizedBox(height: CvSpace.s1),
              Row(children: [for (int c = 0; c < 10; c++) ...[
                if (c > 0) const SizedBox(width: CvSpace.s1),
                Expanded(child: Focus(canRequestFocus: false, onKeyEvent: (_, e) => _gridKey(r, c, e),
                  child: CvFocusable(focusNode: _nodes[r][c], autofocus: r == 2 && c == 0,
                    onTap: () => _add(_upper ? rows[r][c].toUpperCase() : rows[r][c]),
                    semanticLabel: _upper ? rows[r][c].toUpperCase() : rows[r][c], radius: CvRadius.md,
                    builder: (_, focused) => Container(height: 48, alignment: Alignment.center,
                      decoration: BoxDecoration(color: focused ? CvColors.cta : CvColors.surface2, borderRadius: CvRadius.brMd),
                      child: Text(_upper ? rows[r][c].toUpperCase() : rows[r][c], style: CvType.title(f).copyWith(color: focused ? CvColors.ctaInk : CvColors.text1)))))),
              ]]),
            ],
            const SizedBox(height: CvSpace.s2),
            Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s1, children: [
              CvButton.secondary(label: _upper ? 'abc' : 'ABC', focusNode: _shift, onPressed: () => setState(() => _upper = !_upper)),
              CvButton.secondary(label: _symbols ? 'Lettres' : 'Symboles', onPressed: () => setState(() => _symbols = !_symbols)),
              CvButton.secondary(label: tr('Espace'), onPressed: () => _add(' ')),
              CvButton.secondary(label: tr('Effacer'), icon: Icons.backspace_outlined, onPressed: _erase),
              CvButton.ghost(label: tr('Tout effacer'), onPressed: () => setState(() => _text = '')),
              if (widget.secret) CvButton.ghost(label: _visible ? 'Masquer' : 'Afficher', onPressed: () => setState(() => _visible = !_visible)),
            ]),
            if (widget.address) ...[
              const SizedBox(height: CvSpace.s1),
              Wrap(spacing: CvSpace.s2, children: [for (final text in ['http://', 'https://', ':5174'])
                CvButton.ghost(label: text, onPressed: () => _add(text))]),
            ],
            const SizedBox(height: CvSpace.s2),
            Row(children: [Expanded(child: CvButton.play(label: tr('Valider'), icon: Icons.check_rounded, focusNode: _done, onPressed: _finish)),
              const SizedBox(width: CvSpace.s3), CvButton.ghost(label: tr('Annuler'), onPressed: () => Navigator.of(context).pop())]),
          ])))))));
  }
}

/// Présentation TV commune aux deux étapes de connexion ; formulaire toujours lisible.
class CvTvConnectionLayout extends StatelessWidget {
  const CvTvConnectionLayout({super.key, required this.title, required this.description, required this.form});
  final String title, description;
  final Widget form;
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: DecoratedBox(
        decoration: const BoxDecoration(gradient: CvGradients.connection),
        child: SafeArea(
          child: Padding(
            padding: CvSpace.tvSafe,
            child: Row(
              children: [
                Expanded(
                  flex: 5,
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.only(right: CvSpace.s8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const CvConnectionMark(),
                          const SizedBox(height: CvSpace.s8),
                          Text(title, style: CvType.headline(f)),
                          const SizedBox(height: CvSpace.s3),
                          Text(description, style: CvType.body(f).copyWith(color: CvColors.text2)),
                          const SizedBox(height: CvSpace.s6),
                          Row(
                            children: [
                              const Icon(Icons.settings_remote_rounded, color: CvColors.accent, size: CvSizes.iconMd),
                              const SizedBox(width: CvSpace.s2),
                              Flexible(child: Text(tr('Flèches pour naviguer · OK pour choisir'), style: CvType.caption(f))),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Expanded(
                  flex: 6,
                  child: FocusTraversalGroup(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(CvSpace.s2),
                      child: DecoratedBox(
                        decoration: CvDecorations.solid(radius: CvRadius.xl).copyWith(
                          border: Border.all(color: CvColors.stroke2),
                          gradient: CvGradients.painted,
                        ),
                        child: Padding(padding: const EdgeInsets.all(CvSpace.s5), child: form),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
