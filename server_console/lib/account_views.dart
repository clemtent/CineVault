import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'account_avatar.dart';
import 'account_avatar_picker.dart';
import 'controller.dart';
import 'household_invitations.dart';
import 'i18n.dart';
import 'regie_theme.dart' as tokens;

enum _Mode { details, create, owner, edit }

class AccountsView extends StatefulWidget {
  const AccountsView({
    super.key,
    required this.controller,
    this.query = '',
    this.createRequest = 0,
    this.onInvitationSettings,
  });

  final ServerController controller;
  final String query;
  final int createRequest;
  final VoidCallback? onInvitationSettings;

  @override
  State<AccountsView> createState() => _AccountsViewState();
}

class _AccountsViewState extends State<AccountsView> {
  ServerController get _controller => widget.controller;

  final _form = GlobalKey<FormState>();
  final _displayName = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _passwordConfirmation = TextEditingController();
  final _nameFocus = FocusNode();
  final _profileAnchor = GlobalKey();

  List<Json> _accounts = const [];
  List<Json> _libraries = const [];
  Map<String, bool> _access = {};
  AccountAvatarDraft _avatarDraft = const AccountAvatarDraft();
  int? _selected;
  _Mode _mode = _Mode.details;
  bool _loading = false;
  bool _saving = false;
  bool _mayCreate = false;
  bool _openCreation = false;
  bool _showPassword = false;
  String? _connection;
  int _generation = 0;
  String? _loadError;
  String? _saveError;
  String? _confirmation;

  @override
  void initState() {
    super.initState();
    _openCreation = widget.createRequest > 0;
    _controller.addListener(_connectionChanged);
    _connectionChanged();
  }

  @override
  void didUpdateWidget(covariant AccountsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != _controller) {
      oldWidget.controller.removeListener(_connectionChanged);
      _controller.addListener(_connectionChanged);
      _connection = null;
      _connectionChanged();
    }
    if (widget.createRequest > 0 &&
        widget.createRequest != oldWidget.createRequest) {
      _openCreation = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _openIfReady());
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_connectionChanged);
    _displayName.dispose();
    _username.dispose();
    _password.dispose();
    _passwordConfirmation.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  void _connectionChanged() {
    final connection = _controller.demo
        ? 'demo'
        : _controller.online
        ? '${_controller.root}:${_controller.port}:${_controller.snapshot['pid']}'
        : 'offline';
    if (_connection == connection) return;
    _connection = connection;
    _generation++;
    _clearDraft();
    setState(() {
      _accounts = const [];
      _libraries = const [];
      _selected = null;
      _mode = _Mode.details;
      _mayCreate = false;
      _loading = false;
      _saving = false;
      _loadError = null;
      _confirmation = null;
    });
    if (connection != 'offline') {
      final generation = _generation;
      unawaited(
        Future<void>.microtask(() async {
          if (mounted && generation == _generation) await _load();
        }),
      );
    }
  }

  void _clearDraft() {
    _displayName.clear();
    _username.clear();
    _password.clear();
    _passwordConfirmation.clear();
    _access = {};
    _avatarDraft = const AccountAvatarDraft();
    _showPassword = false;
    _saveError = null;
  }

  Future<void> _load() async {
    if (_loading || _saving || _connection == 'offline') return;
    final generation = _generation;
    setState(() {
      _loading = true;
      _loadError = null;
      if (_mode == _Mode.details) _saveError = null;
    });
    try {
      final accounts = await _controller.listAccounts();
      if (!mounted || generation != _generation) return;
      final libraries = _controller.accountLibraries;
      final needsOwner = _controller.ownerSetupRequired;
      final changingSetup = needsOwner != (_mode == _Mode.owner);
      if (changingSetup) _clearDraft();
      setState(() {
        _accounts = accounts;
        _libraries = libraries;
        _mayCreate = libraries.isNotEmpty;
        if (needsOwner) {
          _mode = _Mode.owner;
          _openCreation = false;
        } else if (_mode == _Mode.owner) {
          _mode = _Mode.details;
          _confirmation = tr('Le premier administrateur est déjà configuré.');
        }
        if (!accounts.any((account) => account['id'] == _selected)) {
          _selected = accounts.isEmpty ? null : _id(accounts.first);
        }
      });
      if (changingSetup && needsOwner) _focusName(_Mode.owner);
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadError = _message(
          error,
          tr('Les comptes sont actuellement inaccessibles.'),
        );
        _mayCreate = false;
      });
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
        _openIfReady();
      }
    }
  }

  void _openIfReady() {
    if (!mounted ||
        !_openCreation ||
        !_mayCreate ||
        _loading ||
        _saving ||
        _mode != _Mode.details ||
        _controller.ownerSetupRequired) {
      return;
    }
    _openCreation = false;
    _startCreation();
  }

  void _startCreation() {
    if (_controller.ownerSetupRequired) return;
    _clearDraft();
    setState(() {
      _confirmation = null;
      _mode = _Mode.create;
      _access = {
        for (final library in _libraries)
          if (library['id'] is String)
            library['id'] as String: library['private'] != true,
      };
    });
    _focusName(_Mode.create);
  }

  void _focusName(_Mode mode) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _mode == mode) _nameFocus.requestFocus();
    });
  }

  void _edit(Json account) {
    if (account['role'] != 'member' || !_mayCreate || _saving) return;
    _clearDraft();
    final access = object(account['library_access']);
    setState(() {
      _mode = _Mode.edit;
      _confirmation = null;
      _access = {
        for (final library in _libraries)
          if (library['id'] is String)
            library['id'] as String: access[library['id']] == true,
      };
    });
    _revealProfile();
  }

  void _show(Json account, {required bool compact}) {
    _clearDraft();
    setState(() {
      _mode = _Mode.details;
      _selected = _id(account);
      _confirmation = null;
    });
    _revealProfile(compact: compact);
  }

  void _revealProfile({bool compact = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _profileAnchor.currentContext;
      if (!mounted || target == null) return;
      unawaited(
        Scrollable.ensureVisible(
          target,
          alignmentPolicy: compact
              ? ScrollPositionAlignmentPolicy.explicit
              : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : tokens.motionFast,
          curve: tokens.motionCurve,
        ),
      );
    });
  }

  void _cancel() {
    _clearDraft();
    setState(() => _mode = _Mode.details);
  }

  Future<void> _save() async {
    final mode = _mode;
    if (_saving || _loading || mode == _Mode.details) return;
    if (mode == _Mode.owner && !_controller.ownerSetupRequired) {
      await _load();
      return;
    }
    if (mode != _Mode.owner && !_mayCreate) return;
    if (!(_form.currentState?.validate() ?? false)) return;
    final id = _selected;
    if (mode == _Mode.edit && id == null) return;
    final generation = _generation;
    final permissions = Map<String, bool>.of(_access);
    final avatar = _controller.avatarUploadSupported
        ? _avatarDraft
        : const AccountAvatarDraft();
    var refreshOwnerSetup = false;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final account = await switch (mode) {
        _Mode.owner => _controller.createOwner(
          username: _username.text.trim(),
          displayName: _displayName.text.trim(),
          password: _password.text,
          avatar: avatar.image,
          avatarColor: avatar.color,
        ),
        _Mode.create => _controller.createAccount(
          username: _username.text.trim(),
          displayName: _displayName.text.trim(),
          password: _password.text,
          libraryAccess: permissions,
          avatar: avatar.image,
          avatarColor: avatar.color,
        ),
        _Mode.edit => _controller.updateAccountAccess(
          id: id!,
          libraryAccess: permissions,
        ),
        _Mode.details => throw StateError(tr('Aucun compte à enregistrer.')),
      };
      if (!mounted || generation != _generation) return;
      final savedId = _id(account);
      if (savedId == null) {
        throw FormatException(tr('La réponse du serveur est incomplète.'));
      }
      _clearDraft();
      setState(() {
        _accounts =
            [..._accounts.where((entry) => _id(entry) != savedId), account]
              ..sort(
                (left, right) => _name(
                  left,
                ).toLowerCase().compareTo(_name(right).toLowerCase()),
              );
        _selected = savedId;
        _mode = _Mode.details;
        _confirmation = switch (mode) {
          _Mode.owner =>
            _controller.demo
                ? tr('Administrateur de démonstration créé pour {name}.', {
                    'name': _name(account),
                  })
                : tr('Compte administrateur créé pour {name}.', {
                    'name': _name(account),
                  }),
          _Mode.create =>
            _controller.demo
                ? tr('Compte de démonstration créé pour {name}.', {
                    'name': _name(account),
                  })
                : tr('Compte créé pour {name}.', {'name': _name(account)}),
          _ => tr('Accès enregistrés pour {name}.', {'name': _name(account)}),
        };
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      refreshOwnerSetup =
          mode == _Mode.owner &&
          (!_controller.ownerSetupRequired ||
              error is ConsoleRequestError && error.statusCode == 409);
      setState(() {
        _saveError = _message(error, tr('Impossible d’enregistrer le compte.'));
      });
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _saving = false);
      }
    }
    if (refreshOwnerSetup && mounted && generation == _generation) {
      await _load();
    }
  }

  Future<void> _delete(Json account) async {
    final id = _id(account);
    final username = account['username'];
    if (_saving ||
        _loading ||
        !_controller.memberDeletionSupported ||
        account['role'] != 'member' ||
        id == null ||
        username is! String ||
        username.isEmpty) {
      return;
    }
    final generation = _generation;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Supprimer ce membre?')),
        content: Text(
          tr(
            '{name} (@{username}) perdra son accès. Ses favoris vidéo, sa progression, son historique de visionnage, ses demandes et ses suggestions seront supprimés.',
            {'name': _name(account), 'username': username},
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(tr('Annuler')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(tr('Supprimer')),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        generation != _generation ||
        _saving ||
        _loading ||
        _selected != id ||
        !_controller.memberDeletionSupported) {
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
      _confirmation = null;
    });
    try {
      await _controller.deleteMember(id: id, username: username);
      if (!mounted || generation != _generation) return;
      final visible = _visibleAccounts;
      final position = visible.indexWhere((entry) => _id(entry) == id);
      final next = [
        ...visible.skip(position + 1),
        if (position > 0) ...visible.take(position).toList().reversed,
      ].where((entry) => entry['role'] == 'member').firstOrNull;
      setState(() {
        _accounts = _accounts.where((entry) => _id(entry) != id).toList();
        _selected = next == null ? null : _id(next);
        _confirmation = tr('Compte supprimé pour {name}.', {
          'name': _name(account),
        });
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _saveError = _deletionMessage(error);
      });
      _revealProfile();
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _saving = false);
      }
    }
  }

  static int? _id(Json account) => switch (account['id']) {
    final num id => id.toInt(),
    _ => null,
  };

  static String _name(Json account) =>
      '${account['display_name'] ?? account['username'] ?? tr('Compte')}';

  static String _message(Object error, String fallback) => switch (error) {
    StateError(:final message) => message,
    FormatException(:final message) => message,
    ConsoleRequestError(:final message, :final statusCode)
        when statusCode == 400 ||
            statusCode == 403 ||
            statusCode == 404 ||
            statusCode == 409 ||
            statusCode == 503 =>
      message,
    _ => fallback,
  };

  static String _deletionMessage(Object error) => switch (error) {
    TimeoutException() => tr(
      'Le serveur a mis trop de temps à confirmer la suppression. Actualise les comptes avant de réessayer.',
    ),
    ConsoleRequestError(:final statusCode)
        when statusCode == HttpStatus.notImplemented =>
      tr(
        'Redémarre le serveur avec la version à jour pour activer la suppression.',
      ),
    ConsoleRequestError(:final statusCode)
        when statusCode >= 500 && statusCode != HttpStatus.serviceUnavailable =>
      tr(
        'Le serveur a rencontré une erreur pendant la suppression. Actualise les comptes avant de réessayer.',
      ),
    ConsoleRequestError() => _message(
      error,
      tr('La demande de suppression a été refusée.'),
    ),
    SocketException() || HttpException() => tr(
      'La connexion au serveur a été interrompue. Actualise les comptes avant de réessayer.',
    ),
    _ => _message(error, tr('Impossible de supprimer ce membre.')),
  };

  Json? get _current {
    for (final account in _accounts) {
      if (_id(account) == _selected) return account;
    }
    return null;
  }

  List<Json> get _visibleAccounts {
    final query = widget.query.trim().toLowerCase();
    return _accounts
        .where(
          (account) =>
              query.isEmpty ||
              _name(account).toLowerCase().contains(query) ||
              '${account['username']}'.toLowerCase().contains(query),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    if (_mode == _Mode.owner) return _ownerSetup();
    final enabled = _mayCreate && !_saving && !_loading;
    final visible = _visibleAccounts;
    final current = _current;
    final admins = _accounts
        .where((account) => account['role'] == 'admin')
        .length;
    final members = _accounts.length - admins;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (_accounts.isNotEmpty) ...[
                    _badge(
                      admins == 1
                          ? tr('{n} administrateur', {'n': admins})
                          : tr('{n} administrateurs', {'n': admins}),
                      Theme.of(context).colorScheme.primary,
                      Icons.admin_panel_settings_outlined,
                    ),
                    _badge(
                      members == 1
                          ? tr('{n} membre', {'n': members})
                          : tr('{n} membres', {'n': members}),
                      Theme.of(context).colorScheme.onSurfaceVariant,
                      Icons.group_outlined,
                    ),
                  ],
                  if (_controller.demo) _secondary(tr('Comptes de démonstration')),
                ],
              ),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton(
                    tooltip: tr('Actualiser les comptes'),
                    onPressed:
                        _saving ||
                            _loading ||
                            _mode != _Mode.details ||
                            _connection == 'offline'
                        ? null
                        : _load,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                  if (_controller.invitationsSupported)
                    OutlinedButton.icon(
                      key: const ValueKey('account-invitations'),
                      onPressed: enabled && _mode == _Mode.details
                          ? () => showHouseholdInvitations(
                              context,
                              controller: _controller,
                              onSettings: widget.onInvitationSettings,
                            )
                          : null,
                      icon: const Icon(Icons.mail_outline_rounded, size: 17),
                      label: Text(tr('Invitations')),
                    ),
                  FilledButton.icon(
                    onPressed: enabled && _mode == _Mode.details
                        ? _startCreation
                        : null,
                    icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
                    label: Text(tr('Créer un compte')),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_confirmation case final confirmation?) ...[
            _notice(confirmation, Icons.check_circle_outline_rounded),
            const SizedBox(height: 12),
          ],
          if (_connection == 'offline')
            _notice(
              tr('Démarre le serveur local pour gérer les comptes.'),
              Icons.cloud_off_outlined,
            )
          else if (_loading && _accounts.isEmpty)
            const LinearProgressIndicator()
          else ...[
            if (_loadError case final error?) ...[
              _notice(error, Icons.info_outline_rounded),
              const SizedBox(height: 12),
            ],
            if (_loadError == null || _accounts.isNotEmpty)
              LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 680;
                  final list = _list(visible, compact: compact);
                  final profile = KeyedSubtree(
                    key: _profileAnchor,
                    child: _mode == _Mode.details
                        ? _profile(current)
                        : _formPanel(current),
                  );
                  if (compact) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: _mode == _Mode.details
                          ? [list, const SizedBox(height: 12), profile]
                          : [profile, const SizedBox(height: 12), list],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 4, child: list),
                      const SizedBox(width: 14),
                      Expanded(flex: 7, child: profile),
                    ],
                  );
                },
              ),
          ],
        ],
      ),
    );
  }

  Widget _ownerSetup() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: _panel(
            title: tr('Premier démarrage'),
            trailing: Icon(
              Icons.admin_panel_settings_outlined,
              color: scheme.primary,
            ),
            child: Form(
              key: _form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    tr('Ton compte administrateur'),
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: 6),
                  _secondary(
                    tr(
                      'Crée ton compte sur cet ordinateur. Il te servira à te connecter aux lecteurs CinéVault et à gérer les membres et les bibliothèques.',
                    ),
                  ),
                  if (_controller.demo) ...[
                    const SizedBox(height: 9),
                    _secondary(tr('Mode démonstration · compte fictif')),
                  ],
                  const SizedBox(height: 20),
                  if (_controller.avatarUploadSupported) ...[
                    _avatarEditor(),
                    const SizedBox(height: 16),
                  ],
                  ..._credentialFields(owner: true),
                  if ((_loadError ?? _saveError) case final error?) ...[
                    const SizedBox(height: 12),
                    _notice(error, Icons.error_outline),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilledButton.icon(
                        onPressed: _saving || _loading || _loadError != null
                            ? null
                            : _save,
                        icon: const Icon(
                          Icons.person_add_alt_1_outlined,
                          size: 18,
                        ),
                        label: Text(
                          _saving
                              ? tr('Création en cours…')
                              : tr('Créer le premier administrateur'),
                        ),
                      ),
                      if (_loadError != null || _saveError != null)
                        TextButton(
                          onPressed: _saving || _loading ? null : _load,
                          child: Text(tr('Actualiser l’état')),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _list(List<Json> visible, {required bool compact}) {
    return _panel(
      title: tr('Membres du foyer'),
      trailing: Text(
        visible.length == _accounts.length
            ? (visible.length == 1
                  ? tr('{n} compte', {'n': visible.length})
                  : tr('{n} comptes', {'n': visible.length}))
            : tr('{n} sur {total}', {
                'n': visible.length,
                'total': _accounts.length,
              }),
        style: Theme.of(context).textTheme.bodySmall,
      ),
      child: visible.isEmpty
          ? _secondary(
              widget.query.trim().isEmpty
                  ? tr('Aucun compte pour le moment.')
                  : tr('Aucun compte ne correspond à la recherche.'),
            )
          : Column(
              spacing: 5,
              children: [
                for (final account in visible) _accountTile(account, compact),
              ],
            ),
    );
  }

  Widget _accountTile(Json account, bool compact) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _selected == _id(account) && _mode != _Mode.create;
    return Material(
      color: Colors.transparent,
      child: ListTile(
        selected: selected,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10),
        minTileHeight: 56,
        minLeadingWidth: 38,
        horizontalTitleGap: 10,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          side: BorderSide(
            color: selected
                ? scheme.primary.withValues(alpha: .25)
                : Colors.transparent,
          ),
        ),
        selectedTileColor: scheme.primary.withValues(alpha: .085),
        leading: AccountAvatar(
          controller: _controller,
          account: account,
          size: 38,
        ),
        title: Text(
          _name(account),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          '@${account['username']}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        trailing: _role(account, compact: true),
        onTap: _saving ? null : () => _show(account, compact: compact),
      ),
    );
  }

  Widget _profile(Json? account) {
    if (account == null) {
      return _panel(
        title: tr('Profil et accès'),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Row(
            children: [
              Icon(
                Icons.person_outline_rounded,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _secondary(
                  _accounts.isEmpty
                      ? tr('Crée un compte pour lui attribuer ses bibliothèques.')
                      : tr('Sélectionne un compte pour consulter ses accès.'),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final member = account['role'] == 'member';
    final canRemove = _controller.memberDeletionSupported;
    final username = '${account['username'] ?? ''}';
    final created = _createdDate(account['created_at']);
    final access = object(account['library_access']);
    final libraries = [
      for (final library in _libraries)
        if (library['id'] case final String key)
          (
            id: key,
            label: '${library['label'] ?? key}',
            allowed: access[key] is bool ? access[key] as bool : null,
          ),
    ];
    final allowed = libraries
        .where((library) => library.allowed == true)
        .length;
    final known = libraries.every((library) => library.allowed != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color.lerp(scheme.surface, scheme.primary, .06)!,
                scheme.surface,
              ],
            ),
            border: Border.all(color: scheme.outline),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
          ),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AccountAvatar(
                      controller: _controller,
                      account: account,
                      size: 72,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _name(account),
                            style: theme.textTheme.headlineSmall,
                          ),
                          if (username.isNotEmpty) ...[
                            const SizedBox(height: 3),
                            SelectableText(
                              '@$username',
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                          ],
                          const SizedBox(height: 9),
                          Wrap(
                            spacing: 9,
                            runSpacing: 7,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _role(account),
                              if (created != null)
                                _secondary(
                                  tr('Créé le {date}', {'date': created}),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (member) ...[
                  const Divider(height: 26),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      OutlinedButton.icon(
                        onPressed: !canRemove || _saving || _loading
                            ? null
                            : () => _delete(account),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: scheme.error,
                        ),
                        icon: const Icon(
                          Icons.person_remove_outlined,
                          size: 17,
                        ),
                        label: Text(
                          _saving ? tr('Suppression…') : tr('Supprimer le membre'),
                        ),
                      ),
                      if (!canRemove)
                        _secondary(
                          tr(
                            'Redémarre le serveur avec la version à jour pour activer la suppression.',
                          ),
                        ),
                    ],
                  ),
                  if (_saveError case final error?) ...[
                    const SizedBox(height: 10),
                    _notice(error, Icons.error_outline),
                  ],
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        _panel(
          title: tr('Accès aux bibliothèques'),
          trailing: member
              ? OutlinedButton.icon(
                  onPressed: _mayCreate && !_saving && !_loading
                      ? () => _edit(account)
                      : null,
                  icon: const Icon(Icons.tune_rounded, size: 16),
                  label: Text(tr('Modifier les accès')),
                )
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (libraries.isEmpty)
                _secondary(tr('Aucune bibliothèque configurée.'))
              else ...[
                if (known) ...[
                  _secondary(
                    tr('{n} sur {total} autorisées', {
                      'n': allowed,
                      'total': libraries.length,
                    }),
                  ),
                  const SizedBox(height: 10),
                ],
                LayoutBuilder(
                  builder: (context, constraints) {
                    const spacing = 8.0;
                    final columns = switch (constraints.maxWidth) {
                      >= 576 => 3,
                      >= 330 => 2,
                      _ => 1,
                    };
                    final width =
                        (constraints.maxWidth - spacing * (columns - 1)) /
                        columns;
                    return Wrap(
                      spacing: spacing,
                      runSpacing: spacing,
                      children: [
                        for (final library in libraries)
                          SizedBox(
                            width: width,
                            child: _accessTile(
                              library.id,
                              library.label,
                              library.allowed,
                            ),
                          ),
                      ],
                    );
                  },
                ),
                if (account['role'] == 'admin') ...[
                  const SizedBox(height: 12),
                  _secondary(
                    tr('Les administrateurs ont accès à toutes les bibliothèques.'),
                  ),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }

  static String? _createdDate(Object? value) {
    if (value is! num ||
        !value.isFinite ||
        value <= 0 ||
        value > 253402300799) {
      return null;
    }
    final date = DateTime.fromMillisecondsSinceEpoch(value.toInt() * 1000);
    if (RegieLang.isEn) return cvDateLong(date);
    return '${date.day} ${cvMonthName(date.month)} ${date.year}';
  }

  List<Widget> _credentialFields({required bool owner}) => [
    TextFormField(
      controller: _displayName,
      focusNode: _nameFocus,
      enabled: !_saving,
      textInputAction: TextInputAction.next,
      inputFormatters: [LengthLimitingTextInputFormatter(80)],
      decoration: InputDecoration(
        labelText: tr('Nom affiché'),
        hintText: tr('Ex. Alex Roy'),
      ),
      validator: (value) {
        final length = (value ?? '').trim().runes.length;
        if (length == 0) return tr('Saisis un nom affiché.');
        if (length > 80) return tr('Utilise au maximum 80 caractères.');
        return null;
      },
    ),
    const SizedBox(height: 12),
    TextFormField(
      controller: _username,
      enabled: !_saving,
      autocorrect: false,
      enableSuggestions: false,
      textInputAction: TextInputAction.next,
      inputFormatters: [LengthLimitingTextInputFormatter(40)],
      decoration: InputDecoration(
        labelText: tr('Identifiant'),
        hintText: tr('Ex. alex.roy'),
      ),
      validator: (value) =>
          RegExp(r'^[a-zA-Z0-9_.-]{3,40}$').hasMatch((value ?? '').trim())
          ? null
          : tr(
              'De 3 à 40 caractères. Lettres, chiffres, point, tiret ou soulignement.',
            ),
    ),
    const SizedBox(height: 12),
    TextFormField(
      controller: _password,
      enabled: !_saving,
      obscureText: !_showPassword,
      autocorrect: false,
      enableSuggestions: false,
      textInputAction: owner ? TextInputAction.next : TextInputAction.done,
      inputFormatters: [LengthLimitingTextInputFormatter(128)],
      decoration: InputDecoration(
        labelText: tr('Mot de passe'),
        suffixIcon: IconButton(
          tooltip: _showPassword
              ? tr('Masquer le mot de passe')
              : tr('Afficher le mot de passe'),
          onPressed: _saving
              ? null
              : () => setState(() => _showPassword = !_showPassword),
          icon: Icon(
            _showPassword
                ? Icons.visibility_off_outlined
                : Icons.visibility_outlined,
          ),
        ),
        helperText: _controller.demo
            ? tr('Utilise un mot de passe fictif.')
            : tr('Au moins 8 caractères.'),
      ),
      validator: (value) {
        final length = (value ?? '').runes.length;
        if (length < 8) return tr('Entre au moins 8 caractères.');
        if (length > 128) return tr('Utilise au maximum 128 caractères.');
        return null;
      },
      onFieldSubmitted: owner ? null : (_) => _save(),
    ),
    if (owner) ...[
      const SizedBox(height: 12),
      TextFormField(
        controller: _passwordConfirmation,
        enabled: !_saving,
        obscureText: !_showPassword,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.done,
        inputFormatters: [LengthLimitingTextInputFormatter(128)],
        decoration: InputDecoration(
          labelText: tr('Confirmer le mot de passe'),
        ),
        validator: (value) =>
            value == _password.text && value?.isNotEmpty == true
            ? null
            : tr('Les mots de passe doivent être identiques.'),
        onFieldSubmitted: (_) => _save(),
      ),
    ],
  ];

  Widget _avatarEditor() => AnimatedBuilder(
    animation: Listenable.merge([_displayName, _username]),
    builder: (context, _) => AccountAvatarPicker(
      controller: _controller,
      displayName: _displayName.text,
      username: _username.text,
      value: _avatarDraft,
      onChanged: (value) => setState(() => _avatarDraft = value),
      enabled: !_saving,
    ),
  );

  Widget _formPanel(Json? account) {
    final creating = _mode == _Mode.create;
    return _panel(
      title: creating ? tr('Nouveau membre') : tr('Modifier les accès'),
      trailing: creating
          ? const Icon(Icons.person_add_alt_outlined, size: 18)
          : null,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (creating) ...[
              if (_controller.avatarUploadSupported) ...[
                _avatarEditor(),
                const SizedBox(height: 16),
              ],
              ..._credentialFields(owner: false),
            ] else if (account != null)
              Row(
                children: [
                  AccountAvatar(
                    controller: _controller,
                    account: account,
                    size: 44,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _name(account),
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        _secondary('@${account['username']}'),
                      ],
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 14),
            Text(
              tr('Bibliothèques autorisées'),
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 5),
            Wrap(
              runSpacing: 5,
              spacing: 6,
              children: [
                for (final library in _libraries)
                  if (library['id'] case final String key)
                    FilterChip(
                      label: Text('${library['label'] ?? key}'),
                      selected: _access[key] == true,
                      onSelected: _saving
                          ? null
                          : (enabled) => setState(() => _access[key] = enabled),
                    ),
              ],
            ),
            if (_saveError case final error?) ...[
              const SizedBox(height: 12),
              _notice(error, Icons.error_outline),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(
                    _saving
                        ? tr('Enregistrement…')
                        : creating
                        ? tr('Créer le compte')
                        : tr('Enregistrer les accès'),
                  ),
                ),
                OutlinedButton(
                  onPressed: _saving ? null : _cancel,
                  child: Text(tr('Annuler')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _panel({
    required String title,
    required Widget child,
    Widget? trailing,
  }) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border.all(color: theme.colorScheme.outline),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (trailing == null)
              Text(title, style: theme.textTheme.titleMedium)
            else
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 6,
                children: [
                  Text(title, style: theme.textTheme.titleMedium),
                  trailing,
                ],
              ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Divider(height: 1),
            ),
            child,
          ],
        ),
      ),
    );
  }

  Widget _role(Json account, {bool compact = false}) {
    final admin = account['role'] == 'admin';
    return _badge(
      admin ? (compact ? 'Admin' : tr('Administrateur')) : tr('Membre'),
      admin
          ? Theme.of(context).colorScheme.primary
          : Theme.of(context).colorScheme.onSurfaceVariant,
      compact
          ? null
          : admin
          ? Icons.admin_panel_settings_outlined
          : Icons.person_outline,
    );
  }

  Widget _accessTile(String id, String label, bool? allowed) {
    final theme = Theme.of(context);
    final scheme = Theme.of(context).colorScheme;
    final (accessLabel, tone) = switch (allowed) {
      true => (tr('Autorisé'), tokens.green),
      false => (tr('Bloqué'), scheme.onSurfaceVariant),
      null => (tr('État inconnu'), scheme.onSurfaceVariant),
    };
    final icon = switch (id) {
      'movies' => Icons.movie_outlined,
      'series' => Icons.tv_outlined,
      'music' => Icons.music_note_outlined,
      'clips' => Icons.video_library_outlined,
      'youtube' => Icons.ondemand_video_outlined,
      _ => Icons.folder_outlined,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: .025),
        border: Border.all(color: scheme.outline.withValues(alpha: .6)),
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        child: Row(
          children: [
            Icon(icon, size: 19, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: theme.textTheme.labelLarge),
                  const SizedBox(height: 3),
                  Text(
                    accessLabel,
                    style: TextStyle(color: tone, fontSize: 11),
                  ),
                ],
              ),
            ),
            Icon(
              switch (allowed) {
                true => Icons.check_circle_outline_rounded,
                false => Icons.lock_outline_rounded,
                null => Icons.help_outline_rounded,
              },
              size: 15,
              color: tone,
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge(String label, Color color, [IconData? icon]) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .09),
        borderRadius: BorderRadius.circular(tokens.radiusSm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
          ],
          Text(label, style: TextStyle(fontSize: 11, color: color)),
        ],
      ),
    );
  }

  Widget _notice(String message, IconData icon) {
    final theme = Theme.of(context);
    final color = icon == Icons.error_outline
        ? theme.colorScheme.error
        : theme.colorScheme.primary;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        color: color.withValues(alpha: .08),
        child: Row(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 9),
            Expanded(
              child: Text(message, style: TextStyle(color: color)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _secondary(String text) =>
      Text(text, style: Theme.of(context).textTheme.bodySmall);
}
