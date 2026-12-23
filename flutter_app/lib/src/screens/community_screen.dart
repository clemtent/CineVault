import '../i18n.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable;
import 'profile_sections.dart' show MemberProfileScreen;

/// COMMUNAUTÉ — les membres du foyer en grille d'avatars focalisables (téléphone 3,
/// tablette 4, TV 5 colonnes) ; un membre ouvre son PROFIL complet (historique daté,
/// séries, films vus, genres — profile_sections.dart).
class CommunityScreen extends StatefulWidget {
  const CommunityScreen({super.key});
  @override
  State<CommunityScreen> createState() => _CommunityScreenState();
}

class _CommunityScreenState extends State<CommunityScreen> {
  late final Api _api;
  List<dynamic> _users = [];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _api = context.read<AppState>().api!;
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _failed = false; });
    // try/finally : quoi qu'il arrive, le squelette s'arrête (avant : bloqué à vie si erreur).
    List<dynamic> u = const [];
    var failed = false;
    try {
      u = await _api.users();
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() { _users = u; _failed = failed; _loading = false; });
    }
  }

  /// Nom affichable : display_name, sinon username, sinon « ? » — un nom VIDE ("")
  /// n'est plus retenu (avant : `characters.first` sur "" → StateError = écran planté).
  static String _nameOf(Map<String, dynamic> u) {
    for (final k in const ['display_name', 'username']) {
      final v = '${u[k] ?? ''}'.trim();
      if (v.isNotEmpty) return v;
    }
    return '?';
  }

  // Fiche COMPLÈTE du membre (contrat H1) : historique daté, séries, films vus (×N),
  // genres — à la place de l'ancienne feuille à 3 chiffres.
  void _openUser(Map<String, dynamic> u) {
    final uid = (u['id'] is num) ? (u['id'] as num).toInt() : int.tryParse('${u['id']}') ?? 0;
    if (uid <= 0) return;
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MemberProfileScreen(userId: uid, seed: u)));
  }

  Widget _avatar(Map<String, dynamic> u, double size, CvFormat f) {
    final url = '${u['avatar_url'] ?? ''}';
    final name = _nameOf(u);
    Widget initial() => Container(
          color: CvColors.accentSoft,
          alignment: Alignment.center,
          child: Text(name.characters.first.toUpperCase(),
              style: (size >= 80 ? CvType.display(f) : CvType.headline(f)).copyWith(color: CvColors.accent)),
        );
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: url.isNotEmpty
            ? CachedNetworkImage(imageUrl: _api.fullUrl(url), fit: BoxFit.cover,
                memCacheWidth: decodeCap(context, size), errorWidget: (_, __, ___) => initial())
            : initial(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final cols = f.isTv ? 5 : (f.isTablet ? 4 : 3);
    final avatar = f.isTv ? 112.0 : (f.isTablet ? 96.0 : 80.0);
    final users = _users.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    return CvPage(
      title: tr('Communauté'),
      subtitle: users.isEmpty ? null : '${users.length} membre${users.length > 1 ? 's' : ''}',
      maxWidth: 1100,
      onRefresh: _load,
      slivers: [
        if (_loading)
          SliverToBoxAdapter(
            child: Wrap(spacing: CvSpace.s6, runSpacing: CvSpace.s6, children: [
              for (var i = 0; i < cols * 2; i++) CvSkeleton.circle(size: avatar),
            ]),
          )
        else if (_failed)
          SliverToBoxAdapter(child: CvError(message: tr('La liste des membres ne répond pas.'), onRetry: _load))
        else if (users.isEmpty)
          SliverToBoxAdapter(
            child: CvEmpty(icon: Icons.groups_outlined, title: tr('Aucun membre à afficher')),
          )
        else
          SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: CvSpace.s4,
              crossAxisSpacing: CvSpace.cardGap(f),
              mainAxisExtent: avatar + CvSpace.s3 + 44 + CvSpace.s4,
            ),
            delegate: SliverChildBuilderDelegate(
              (c, i) {
                final u = users[i];
                return Column(children: [
                  CvFocusable(
                    onTap: () => _openUser(u),
                    radius: avatar,
                    semanticLabel: _nameOf(u),
                    child: _avatar(u, avatar, f),
                  ),
                  const SizedBox(height: CvSpace.s3),
                  Text(_nameOf(u), maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                      style: CvType.label(f)),
                  Text('@${u['username'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center, style: CvType.caption(f).copyWith(color: CvColors.text2)),
                ]);
              },
              childCount: users.length,
            ),
          ),
      ],
    );
  }
}
