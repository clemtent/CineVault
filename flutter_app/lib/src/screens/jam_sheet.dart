import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../invitations.dart';
import '../jam.dart';
import '../music_controller.dart';
import '../widgets.dart' show CvFocusable, CvFocusStyle;

/// Panneau « Écouter à plusieurs » (APK-SEC-23) : créer ou rejoindre une session, voir
/// qui écoute, se parler. La file et la lecture sont partagées avec le web.
/// Feuille v3 (CvSheet : verre respectant le Mode performance, panneau latéral opaque
/// sur TV) ; les retours passent par CvToast (visibles AU-DESSUS de la feuille) ;
/// quitter un Jam dont on est l'hôte demande une confirmation.
class JamSheet extends StatefulWidget {
  const JamSheet({super.key, this.invitationCode});
  final String? invitationCode;

  static Future<void> show(BuildContext context, {String? invitationCode}) {
    final api = context.read<AppState>().api;
    if (api != null) {
      final jam = JamController.instance;
      MusicController.instance.attach(api);
      jam.attach(api);
      unawaited(jam.boot());
    }
    return CvSheet.show<void>(
        context,
        title: tr('Écouter à plusieurs'),
        builder: (_) => JamSheet(invitationCode: invitationCode),
      );
  }

  @override
  State<JamSheet> createState() => _JamSheetState();
}

class _JamSheetState extends State<JamSheet> {
  final _jam = JamController.instance;
  late final _codeCtl = TextEditingController(text: widget.invitationCode);
  final _chatCtl = TextEditingController();
  bool _busy = false;
  late bool _showInvite = widget.invitationCode != null && widget.invitationCode != _jam.code;

  @override
  void initState() {
    super.initState();
    _jam.addListener(_onJam);
  }

  @override
  void dispose() {
    _jam.removeListener(_onJam);
    _codeCtl.dispose();
    _chatCtl.dispose();
    super.dispose();
  }

  void _onJam() { if (mounted) setState(() {}); }

  Future<void> _run(Future<bool> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await action();
      if (!mounted) return;
      if (ok) setState(() => _showInvite = false);
      if (!ok) _toast(_jam.error ?? tr('La connexion au Jam a échoué.'), error: true);
    } catch (_) {
      _toast(tr('La connexion au Jam a échoué.'), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    CvToast.show(context, msg, kind: error ? CvToastKind.error : CvToastKind.success);
  }

  Future<void> _copyInvite({required bool link}) async {
    final invite = CvInvitation.fromCode(CvInvitationKind.jam, _jam.code);
    final value = link ? invite?.shareUrl(_jam.inviteUrl) : invite?.code;
    if (value == null) {
      _toast(link ? tr('Lien d’invitation indisponible.') : tr('Code du Jam indisponible.'), error: true);
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: value));
      _toast(link ? tr('Lien d’invitation copié.') : tr('Code copié.'));
    } catch (_) {
      _toast(tr('Le presse-papiers est indisponible.'), error: true);
    }
  }

  Future<void> _pasteInvite() async {
    try {
      final value = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (!mounted) return;
      final invite = value == null ? null : CvInvitation.fromInput(CvInvitationKind.jam, value);
      if (invite == null) {
        _toast(tr('Le presse-papiers ne contient pas d’invitation Jam.'), error: true);
        return;
      }
      _codeCtl.text = invite.code;
    } catch (_) {
      _toast(tr('Le presse-papiers est indisponible.'), error: true);
    }
  }

  Future<void> _leave() async {
    final me = _jam.members.firstWhere((m) => m['me'] == true, orElse: () => const {});
    if (me['host'] == true) {
      final ok = await CvConfirm.show(
        context,
        title: tr('Quitter le Jam ?'),
        message: tr("Tu es l'hôte : les autres membres ne pourront plus prolonger la file."),
        confirmLabel: tr('Quitter'),
        icon: Icons.logout_rounded,
      );
      if (!ok || !mounted) return;
    }
    await _jam.leave();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: _jam.active && !_showInvite ? _live(f) : _start(f),
    );
  }

  // ── Pas encore de session ────────────────────────────────────────────────
  Widget _start(CvFormat f) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        if (!_showInvite) ...[
        Text(
          tr('Lance une session : la personne qui te rejoint entend exactement la même chose, au même moment. Vous pouvez tous les deux ajouter des titres, passer, mettre en pause.'),
          style: CvType.bodySm(f).copyWith(color: CvColors.text2),
        ),
        const SizedBox(height: CvSpace.s5),
        CvButton.play(label: tr('Lancer un Jam'), icon: Icons.groups_rounded, expand: true, autofocus: true,
            loading: _busy, onPressed: () => _run(_jam.create)),
        const SizedBox(height: CvSpace.s5),
        Row(children: [
          const Expanded(child: Divider(color: CvColors.stroke2)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: CvSpace.s3),
            child: Text(tr('OU REJOINDRE'), style: CvType.overline(f).copyWith(color: CvColors.text2)),
          ),
          const Expanded(child: Divider(color: CvColors.stroke2)),
        ]),
        const SizedBox(height: CvSpace.s4),
        ],
        Row(children: [
          Expanded(
            child: TextField(
              controller: _codeCtl,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(hintText: tr('Code ou lien du Jam'), suffixIcon: IconButton(
                tooltip: tr('Coller une invitation'), icon: const Icon(Icons.content_paste_rounded),
                onPressed: _busy ? null : _pasteInvite,
              )),
              onSubmitted: (v) => _run(() => _jam.join(v)),
            ),
          ),
          const SizedBox(width: CvSpace.s3),
          CvButton.secondary(label: tr('Rejoindre'), onPressed: _busy ? null : () => _run(() => _jam.join(_codeCtl.text))),
        ]),
        if (_showInvite && _jam.active)
          CvButton.ghost(label: tr('Revenir au Jam actuel'), onPressed: _busy ? null : () => setState(() => _showInvite = false)),
      ]);

  // ── Session en cours ─────────────────────────────────────────────────────
  Widget _live(CvFormat f) {
    final meUid = (_jam.members.firstWhere((m) => m['me'] == true, orElse: () => const {}))['uid'];
    final link = CvInvitation.fromCode(CvInvitationKind.jam, _jam.code)?.shareUrl(_jam.inviteUrl);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Text(tr("{n} à l'écoute", {'n': _jam.listeners}), style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
      const SizedBox(height: CvSpace.s4),
      // Code à partager : en GRAND (lisible de loin sur TV), copiable.
      Container(
        padding: const EdgeInsets.symmetric(vertical: CvSpace.s4, horizontal: CvSpace.s4),
        decoration: CvDecorations.painted(radius: CvRadius.lg),
        child: Column(children: [
          Text(tr('CODE DU JAM'), style: CvType.overline(f).copyWith(color: CvColors.text2)),
          const SizedBox(height: CvSpace.s2),
          SelectableText(_jam.code, style: CvType.display(f).copyWith(letterSpacing: 8)),
          const SizedBox(height: CvSpace.s3),
          Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
            CvButton.ghost(label: tr('Copier le code'), icon: Icons.copy_rounded, size: CvButtonSize.sm,
              onPressed: () => _copyInvite(link: false)),
            if (link != null)
              CvButton.ghost(label: tr('Copier le lien'), icon: Icons.link_rounded, size: CvButtonSize.sm,
                onPressed: () => _copyInvite(link: true)),
          ]),
        ]),
      ),
      const SizedBox(height: CvSpace.s4),
      Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: _jam.members.map((m) => _memberChip(m, f)).toList()),
      const SizedBox(height: CvSpace.s4),
      // Petit chat
      Container(
        constraints: const BoxConstraints(maxHeight: 180, minHeight: 72),
        padding: const EdgeInsets.all(CvSpace.s3),
        decoration: BoxDecoration(
          color: CvColors.surface1,
          borderRadius: CvRadius.brMd,
          border: Border.all(color: CvColors.stroke1),
        ),
        child: _jam.chat.isEmpty
            ? Center(child: Text(tr('Dites-vous ce que vous en pensez'),
                style: CvType.caption(f).copyWith(color: CvColors.text3)))
            : ListView(
                shrinkWrap: true, reverse: true,
                children: _jam.chat.reversed.map((c) => _msg(c, meUid, f)).toList()),
      ),
      const SizedBox(height: CvSpace.s3),
      Row(children: [
        Expanded(
          child: TextField(
            controller: _chatCtl,
            textInputAction: TextInputAction.send,
            decoration: InputDecoration(hintText: tr('Écrire…'), isDense: true),
            onSubmitted: _send,
          ),
        ),
        const SizedBox(width: CvSpace.s2),
        CvIconButton(icon: Icons.send_rounded, tooltip: tr('Envoyer'), onPressed: () => _send(_chatCtl.text)),
      ]),
      const SizedBox(height: CvSpace.s3),
      // Réactions rapides (contenu envoyé dans le chat).
      Row(children: ['🔥', '❤️', '😂', '🎵', '👏', '🤝'].map((e) => Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: CvFocusable(
                onTap: () => _jam.sendChat(e),
                radius: CvRadius.md,
                focusScale: CvFocusStyle.controlScaleFor(context),
                semanticLabel: tr('Réaction {e}', {'e': e}),
                child: Container(
                  height: CvSizes.hitMin(f),
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(color: CvColors.surface2, borderRadius: CvRadius.brMd),
                  child: Text(e, style: CvType.titleLg(f)),
                ),
              ),
            ),
          )).toList()),
      const SizedBox(height: CvSpace.s5),
      CvButton.danger(label: tr('Quitter le Jam'), icon: Icons.logout_rounded, expand: true, onPressed: _leave),
    ]);
  }

  void _send(String text) {
    final t = text.trim();
    if (t.isEmpty) return;
    _chatCtl.clear();
    _jam.sendChat(t);
  }

  Widget _msg(Map<String, dynamic> c, dynamic meUid, CvFormat f) {
    if (c['sys'] == true) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Text('${c['text']}', textAlign: TextAlign.center,
            style: CvType.caption(f).copyWith(color: CvColors.text3, fontStyle: FontStyle.italic)),
      );
    }
    final me = c['uid'] == meUid;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text.rich(TextSpan(children: [
        TextSpan(text: '${c['name']} ',
            style: CvType.bodySm(f).copyWith(color: me ? CvColors.accent : CvColors.text2, fontWeight: FontWeight.w700)),
        TextSpan(text: '${c['text']}', style: CvType.bodySm(f)),
      ])),
    );
  }

  Widget _memberChip(Map<String, dynamic> m, CvFormat f) {
    final online = m['online'] == true;
    return Container(
      padding: const EdgeInsets.fromLTRB(CvSpace.s1, CvSpace.s1, CvSpace.s3, CvSpace.s1),
      decoration: BoxDecoration(
        color: CvColors.surface2,
        borderRadius: CvRadius.brPill,
        border: Border.all(color: online ? CvColors.stroke2 : CvColors.stroke1),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        jamMemberAvatar(m, 12, _jam.baseUrl),
        const SizedBox(width: CvSpace.s2),
        Text('${m['name']}', style: CvType.caption(f).copyWith(
            color: online ? CvColors.text1 : CvColors.text3, fontWeight: FontWeight.w600)),
        if (m['host'] == true) ...[
          const SizedBox(width: CvSpace.s1),
          const Icon(Icons.star_rounded, size: CvSizes.iconSm, color: CvColors.gold),
        ],
      ]),
    );
  }
}

