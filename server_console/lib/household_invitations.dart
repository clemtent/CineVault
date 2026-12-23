import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart' as tokens;

Future<void> showHouseholdInvitations(
  BuildContext context, {
  required ServerController controller,
  VoidCallback? onSettings,
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) =>
      _HouseholdInvitations(controller: controller, onSettings: onSettings),
);

class _HouseholdInvitations extends StatefulWidget {
  const _HouseholdInvitations({required this.controller, this.onSettings});

  final ServerController controller;
  final VoidCallback? onSettings;

  @override
  State<_HouseholdInvitations> createState() => _HouseholdInvitationsState();
}

class _HouseholdInvitationsState extends State<_HouseholdInvitations> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  late List<Json> _libraries;
  late Map<String, bool> _access;
  late int _days;
  List<Json> _rows = const [];
  String? _publicOrigin;
  String? _listError;
  String? _issueError;
  String? _feedback;
  ({int id, String email, String link, int days})? _issued;
  bool _loading = false;
  bool _creating = false;
  bool _mailing = false;
  int? _revoking;

  ServerController get _controller => widget.controller;
  bool get _busy => _loading || _creating || _revoking != null;
  String? get _origin => _text(_controller.invitationOrigin) ?? _publicOrigin;

  @override
  void initState() {
    super.initState();
    _libraries = _controller.accountLibraries;
    _access = _libraryDefaults(_libraries);
    _access.addAll(_controller.defaultInvitationAccess);
    _days = const {1, 3, 7}.contains(_controller.invitationDays)
        ? _controller.invitationDays
        : 3;
    unawaited(_load());
  }

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Map<String, bool> _libraryDefaults(List<Json> libraries) => {
    for (final library in libraries)
      if (library['id'] case final String id) id: library['private'] != true,
  };

  Future<void> _load() async {
    if (_busy) return;
    setState(() {
      _loading = true;
      _listError = null;
    });
    try {
      final result = await _controller.listInvitations();
      if (!mounted) return;
      setState(() {
        _rows = objects(result['items']);
        _publicOrigin = _text(result['public_origin']);
        if (result['libraries'] is List) {
          _libraries = objects(result['libraries']);
          _access = {..._libraryDefaults(_libraries), ..._access};
        }
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _listError = _message(
            error,
            tr('Impossible de charger les invitations.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _create() async {
    if (_busy ||
        _origin == null ||
        !(_form.currentState?.validate() ?? false)) {
      return;
    }
    final email = _email.text.trim();
    final days = _days;
    final access = {
      for (final library in _libraries)
        if (library['id'] case final String id) id: _access[id] == true,
    };
    setState(() {
      _creating = true;
      _issueError = null;
      _feedback = null;
    });
    try {
      final result = await _controller.createInvitation(
        email: email,
        expiresDays: days,
        libraryAccess: access,
      );
      if (!mounted) return;
      final row = object(result['invitation']);
      final id = _id(row);
      final link = _text(result['link']);
      if (id == null || link == null) {
        throw FormatException(
          tr('La réponse du serveur est incomplète. Actualise les invitations.'),
        );
      }
      setState(() {
        _issued = (id: id, email: email, link: link, days: days);
        _rows = [row, ..._rows.where((other) => _id(other) != id)];
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _issueError = _message(
            error,
            tr('Impossible de créer le lien.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _copy(String link) async {
    try {
      await Clipboard.setData(ClipboardData(text: link));
      if (mounted) setState(() => _feedback = tr('Lien copié.'));
    } catch (_) {
      if (mounted) {
        setState(() => _feedback = tr('Sélectionne le lien pour le copier.'));
      }
    }
  }

  Future<void> _mail() async {
    final invitation = _issued;
    if (invitation == null || invitation.email.isEmpty || _mailing) return;
    setState(() {
      _mailing = true;
      _feedback = null;
    });
    try {
      await _controller.openInvitationEmail(
        email: invitation.email,
        link: invitation.link,
        days: invitation.days,
      );
      if (mounted) {
        setState(
          () => _feedback = tr(
            'Brouillon ouvert dans ton application de courriel.',
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _feedback = _message(
            error,
            tr('Impossible d’ouvrir l’application de courriel.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _mailing = false);
    }
  }

  Future<void> _revoke(Json row) async {
    final id = _id(row);
    if (_busy || id == null || row['status'] != 'pending') return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Révoquer cette invitation ?')),
        content: Text(tr('Le lien sera désactivé immédiatement.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('Annuler')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Révoquer le lien')),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || _busy) return;
    setState(() {
      _revoking = id;
      _listError = null;
    });
    try {
      await _controller.revokeInvitation(id);
      if (!mounted) return;
      setState(() {
        _rows = [
          for (final current in _rows)
            _id(current) == id ? {...current, 'status': 'revoked'} : current,
        ];
        if (_issued?.id == id) _issued = null;
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _listError = _message(
            error,
            tr('Impossible de révoquer l’invitation.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _revoking = null);
    }
  }

  void _settings() {
    final callback = widget.onSettings;
    if (callback == null) return;
    Navigator.pop(context);
    callback();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return PopScope(
      canPop: !_creating && _revoking == null,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: SizedBox(
          width: 760,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 17, 22, 15),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.mark_email_unread_outlined,
                      color: scheme.primary,
                      size: 23,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        tr('Invitations du foyer'),
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Fermer'),
                      onPressed: _creating || _revoking != null
                          ? null
                          : () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: LayoutBuilder(
                      builder: (context, bounds) => bounds.maxWidth >= 640
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 5, child: _compose()),
                                const SizedBox(width: 12),
                                Expanded(flex: 4, child: _history()),
                              ],
                            )
                          : Column(
                              spacing: 12,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [_compose(), _history()],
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

  Widget _compose() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final origin = _origin;
    return _surface(
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr('Créer une invitation'), style: theme.textTheme.titleMedium),
            const SizedBox(height: 5),
            Text(
              tr(
                'La personne invitée pourra créer son compte ou utiliser son compte CinéVault.',
              ),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 11),
            if (origin != null)
              Row(
                children: [
                  Icon(
                    Icons.link_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: SelectableText(
                      origin,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  if (widget.onSettings != null)
                    IconButton(
                      tooltip: tr('Modifier l’adresse publique'),
                      onPressed: !_busy ? _settings : null,
                      icon: const Icon(Icons.tune_rounded, size: 17),
                    ),
                ],
              )
            else if (!_loading)
              Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    tr('Configure l’adresse du serveur accessible aux invités.'),
                  ),
                  if (widget.onSettings != null)
                    TextButton(
                      onPressed: _settings,
                      child: Text(tr('Paramètres du foyer')),
                    ),
                ],
              ),
            const SizedBox(height: 8),
            TextFormField(
              key: const ValueKey('household-invitation-email'),
              controller: _email,
              enabled: !_busy,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              inputFormatters: [LengthLimitingTextInputFormatter(254)],
              decoration: InputDecoration(
                labelText: tr('Adresse courriel (facultatif)'),
                hintText: tr('exemple@domaine.ca'),
              ),
              validator: (value) {
                final email = (value ?? '').trim();
                return email.isEmpty ||
                        RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)
                    ? null
                    : tr('Entre une adresse courriel valide.');
              },
            ),
            const SizedBox(height: 13),
            Text(tr('Expiration du lien'), style: theme.textTheme.titleSmall),
            const SizedBox(height: 5),
            Wrap(
              spacing: 5,
              runSpacing: 5,
              children: [
                for (final days in const [1, 3, 7])
                  ChoiceChip(
                    key: ValueKey('household-invitation-days-$days'),
                    label: Text(
                      days == 1 ? tr('1 jour') : tr('{n} jours', {'n': days}),
                    ),
                    selected: _days == days,
                    onSelected: _busy
                        ? null
                        : (_) => setState(() => _days = days),
                  ),
              ],
            ),
            const SizedBox(height: 11),
            Text(
              tr('Bibliothèques autorisées'),
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 5),
            Wrap(
              spacing: 6,
              runSpacing: 5,
              children: [
                for (final library in _libraries)
                  if (library['id'] case final String id)
                    FilterChip(
                      key: ValueKey('household-invitation-access-$id'),
                      label: Text('${library['label'] ?? id}'),
                      selected: _access[id] == true,
                      onSelected: _busy
                          ? null
                          : (checked) => setState(() => _access[id] = checked),
                    ),
              ],
            ),
            if (_issueError case final error?) ...[
              const SizedBox(height: 7),
              Text(
                error,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: const ValueKey('household-invitation-create'),
                onPressed: _busy || origin == null ? null : _create,
                icon: const Icon(Icons.add_link_rounded, size: 17),
                label: Text(_creating ? tr('Création…') : tr('Générer le lien')),
              ),
            ),
            if (_issued case final invitation?) ...[
              const Divider(height: 22),
              Text(
                tr('Lien créé'),
                style: theme.textTheme.titleSmall?.copyWith(
                  color: tokens.green,
                ),
              ),
              const SizedBox(height: 5),
              SelectableText(
                invitation.link,
                key: const ValueKey('household-invitation-link'),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 5),
              Wrap(
                spacing: 5,
                runSpacing: 5,
                children: [
                  TextButton.icon(
                    onPressed: () => _copy(invitation.link),
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    label: Text(tr('Copier le lien')),
                  ),
                  if (invitation.email.isNotEmpty)
                    TextButton.icon(
                      onPressed: _mailing ? null : _mail,
                      icon: const Icon(Icons.mail_outline_rounded, size: 16),
                      label: Text(tr('Ouvrir le courriel')),
                    ),
                ],
              ),
              if (_feedback case final feedback?)
                Semantics(
                  liveRegion: true,
                  child: Text(feedback, style: theme.textTheme.bodySmall),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _history() {
    final theme = Theme.of(context);
    final pending = _rows.where((row) => row['status'] == 'pending').length;
    return _surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('Invitations créées'),
                  style: theme.textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: tr('Actualiser les invitations'),
                onPressed: _busy ? null : _load,
                icon: const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
          if (_loading)
            const LinearProgressIndicator(minHeight: 2)
          else if (_listError case final error?)
            Text(
              error,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          if (_rows.isEmpty && !_loading && _listError == null)
            Text(
              tr('Aucune invitation créée.'),
              style: theme.textTheme.bodySmall,
            ),
          if (_rows.isNotEmpty) ...[
            Text(
              tr('{n} en attente', {'n': pending}),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            for (final row in _rows)
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: _inviteRow(row),
              ),
          ],
        ],
      ),
    );
  }

  Widget _inviteRow(Json row) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final id = _id(row);
    final status = row['status'];
    final (label, tone) = switch (status) {
      'pending' => (tr('En attente'), scheme.primary),
      'accepted' => (tr('Acceptée'), tokens.green),
      'revoked' => (tr('Révoquée'), scheme.error),
      'expired' => (tr('Expirée'), scheme.onSurfaceVariant),
      _ => (tr('État inconnu'), scheme.onSurfaceVariant),
    };
    final expiry = _expiry(row['expires_at']);
    final access = object(row['library_access']);
    final allowed = [
      for (final library in _libraries)
        if (access[library['id']] == true)
          '${library['label'] ?? library['id']}',
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _text(row['email']) ?? tr('Lien à partager'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    expiry == null
                        ? label
                        : tr('{label} · Échéance {date}', {
                            'label': label,
                            'date': expiry,
                          }),
                    style: theme.textTheme.bodySmall?.copyWith(color: tone),
                  ),
                  if (allowed.isNotEmpty)
                    Text(
                      allowed.join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              ),
            ),
            if (status == 'pending' && id != null)
              IconButton(
                key: ValueKey('household-invitation-revoke-$id'),
                tooltip: tr('Révoquer l’invitation'),
                onPressed: !_busy ? () => _revoke(row) : null,
                icon: Icon(
                  Icons.link_off_rounded,
                  size: 20,
                  color: !_busy ? scheme.error : null,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _surface({required Widget child}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: .52),
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      child: child,
    );
  }

  static int? _id(Json row) => row['id'] is int ? row['id'] as int : null;

  static String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  static String? _expiry(Object? timestamp) {
    if (timestamp is! num ||
        !timestamp.isFinite ||
        timestamp <= 0 ||
        timestamp > 253402300799) {
      return null;
    }
    final time = DateTime.fromMillisecondsSinceEpoch(
      (timestamp * 1000).round(),
    );
    String two(int value) => value.toString().padLeft(2, '0');
    if (RegieLang.isEn) {
      return '${cvMonthName(time.month, short: true)} ${time.day}, ${time.year} ${cvTime(time)}';
    }
    return '${two(time.day)}/${two(time.month)}/${time.year} ${two(time.hour)}:${two(time.minute)}';
  }

  static String _message(Object error, String fallback) => switch (error) {
    StateError(:final message) => message,
    FormatException(:final message) => message,
    ConsoleRequestError(:final message, :final statusCode)
        when const {400, 403, 404, 409, 429, 503}.contains(statusCode) =>
      message,
    _ => fallback,
  };
}
