// CinéVault · cv_sections.dart · Design system v3 — gabarits des SECTIONS SECONDAIRES
// (lot A5 : Musique, Paramètres, Profil, Demandes, Téléchargements, Direct, Guide,
// Canal, Bilan, écrans admin…).
//
// Contrat entre agents (DESIGN_SYSTEM §6.17, §6.18, §10.3.3) — noms figés :
//  • CvPage / CvPageHeader : gabarit de page poussée (barre du haut transparente →
//    surface au défilement, titre `title-lg`, retour 48 dp ; TV : pas de barre, titre
//    `headline` dans la zone sûre) + largeur de lecture bornée.
//  • CvGroupCard : groupe de réglages (surface-1, r-lg, filet stroke-1, en-tête).
//  • CvSettingTile / CvSwitchTile / CvChoiceTile : ligne de réglage (pastille 36
//    monochrome, titre, description, contrôle à droite ; focus règle « ligne »).
//  • CvListRow : ligne de liste générique (vignette, titre, sous-titre, fin).
//  • CvSwitch : interrupteur v3 (52 × 32 ; OFF surface-3 + contour ; ON accent).
//  • CvSectionTitle, CvStatTile, CvMeter, CvStatusPill, CvSkeletonList.
//  • CvAdmin.check(api) : droit admin décidé par le SERVEUR (`is_admin` de
//    /api/auth/me), jamais par un nom de compte écrit en dur (APK-SEC-14).
//  • cvBytes(n) : taille lisible en français (Ko, Mo, Go, To).
//
// Tout vient des jetons (cv_tokens.dart) : aucune couleur ni taille en dur.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show KeyUpEvent, LogicalKeyboardKey;

import '../api.dart';
import '../i18n.dart';
import '../widgets.dart' show CvFocusable;
import 'cv_components.dart';
import 'cv_tv_focus.dart';
import 'cv_rise.dart';

export 'cv_components.dart';

CvFormat _fmt(BuildContext context) => CvTokens.of(context).format;

// ═══════════════════════════════════════════════════════════════════════════
// DROIT ADMIN (décidé par le serveur)
// ═══════════════════════════════════════════════════════════════════════════

/// Droit « administrateur » du compte courant, lu dans `is_admin` de /api/auth/me
/// (la même règle que le serveur applique à ses routes admin). Mis en cache par
/// (serveur, jeton) : un changement de compte refait la vérification.
abstract final class CvAdmin {
  static final Map<String, bool> _cache = <String, bool>{};
  static final Map<String, Future<bool>> _pending = <String, Future<bool>>{};
  static Dio? _dio;

  static String _key(Api api) => '${api.baseUrl}|${api.token ?? ''}';

  /// Valeur déjà connue (null = pas encore vérifiée).
  static bool? cached(Api? api) => api == null ? null : _cache[_key(api)];

  /// Tests uniquement : fixe le droit admin sans appel réseau.
  @visibleForTesting
  static void debugSet(Api api, bool admin) => _cache[_key(api)] = admin;

  /// Vérifie une fois (réseau KO → false, sans mise en cache : on réessaiera).
  static Future<bool> check(Api? api) {
    if (api == null || api.token == null) return Future<bool>.value(false);
    final String k = _key(api);
    final bool? known = _cache[k];
    if (known != null) return Future<bool>.value(known);
    return _pending[k] ??= _fetch(api, k).whenComplete(() => _pending.remove(k));
  }

  static Future<bool> _fetch(Api api, String k) async {
    try {
      final Dio dio = _dio ??= Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
      ));
      final Response<dynamic> r = await dio.get<dynamic>('${api.baseUrl}/api/auth/me',
          options: Options(
              headers: <String, String>{'X-Auth-Token': api.token ?? ''},
              validateStatus: (_) => true));
      final dynamic d = r.data;
      if (r.statusCode == 200 && d is Map) {
        final bool admin = d['is_admin'] == true;
        _cache[k] = admin;
        return admin;
      }
    } catch (_) {}
    return false;
  }
}

/// Contenu de feuille qui contient un champ : remonte au-dessus du clavier.
class CvKeyboardInset extends StatelessWidget {
  const CvKeyboardInset({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) =>
      Padding(padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom), child: child);
}

// ═══════════════════════════════════════════════════════════════════════════
// FORMATS
// ═══════════════════════════════════════════════════════════════════════════

/// Taille lisible (octets → « 12,4 Go »), virgule décimale française
/// (anglais : « 12.4 GB »).
String cvBytes(num bytes) {
  final bool en = CvLang.isEn;
  if (bytes <= 0) return en ? '0 B' : '0 o';
  final List<String> units = en
      ? const <String>['B', 'KB', 'MB', 'GB', 'TB']
      : const <String>['o', 'Ko', 'Mo', 'Go', 'To'];
  double v = bytes.toDouble();
  int i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  final String n = (i <= 1 || v >= 100) ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
  return '${en ? n : n.replaceAll('.', ',')} ${units[i]}';
}

// ═══════════════════════════════════════════════════════════════════════════
// PAGE
// ═══════════════════════════════════════════════════════════════════════════

/// Gabarit de page (DESIGN_SYSTEM §6.18) : barre du haut transparente qui prend la
/// surface au défilement (thème), titre `title-lg`, retour 48 dp ; sur TV, pas de
/// barre : titre `headline` dans la zone sûre (Retour de la télécommande = retour).
///
/// Contenu, au choix :
///  • `children` → liste défilante (SliverList) ;
///  • `slivers` → slivers libres (grilles…) ;
///  • `body` → widget plein cadre (qui gère lui-même son défilement).
/// `maxWidth` borne la largeur de lecture (réglages, listes) sur tablette et TV.
class CvPage extends StatelessWidget {
  const CvPage({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const <Widget>[],
    this.children,
    this.slivers,
    this.body,
    this.maxWidth,
    this.onRefresh,
    this.controller,
    this.bottomBar,
    this.overlay,
    this.showHeaderOnPhone = false,
    this.topSpacing = CvSpace.s2,
  }) : assert(children != null || slivers != null || body != null);

  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final List<Widget>? children;
  final List<Widget>? slivers;
  final Widget? body;
  final double? maxWidth;
  final Future<void> Function()? onRefresh;
  final ScrollController? controller;
  final Widget? bottomBar;
  /// Couche posée au-dessus du contenu (bouton flottant « nouveaux journaux »…).
  final Widget? overlay;
  /// Téléphone/tablette : répète le titre en grand (`headline`) sous la barre.
  final bool showHeaderOnPhone;
  final double topSpacing;

  /// Marge horizontale pour une largeur de lecture bornée.
  static double hPad(BuildContext context, double width, double? maxWidth) {
    final double g = CvSpace.gutter(_fmt(context));
    if (maxWidth == null || width <= maxWidth + 2 * g) return g;
    return (width - maxWidth) / 2;
  }

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final bool tv = f.isTv;
    final double bottomSafe = MediaQuery.viewPaddingOf(context).bottom;

    Widget content = LayoutBuilder(builder: (BuildContext ctx, BoxConstraints c) {
      final double pad = hPad(ctx, c.maxWidth, maxWidth);
      final EdgeInsets inner = EdgeInsets.fromLTRB(pad, 0, pad, 0);
      if (body != null) {
        if (!tv) return Padding(padding: EdgeInsets.only(top: topSpacing), child: body!);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
          Padding(
            padding: EdgeInsets.fromLTRB(pad, CvSpace.tvSafe.top, pad, 0),
            child: CvPageHeader(title: title, subtitle: subtitle, actions: actions),
          ),
          Expanded(child: body!),
        ]);
      }
      final List<Widget> all = <Widget>[
        if (tv || showHeaderOnPhone)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, tv ? CvSpace.tvSafe.top : CvSpace.s2, pad, 0),
            sliver: SliverToBoxAdapter(
              child: CvPageHeader(title: title, subtitle: subtitle, actions: tv ? actions : const <Widget>[]),
            ),
          )
        else
          SliverToBoxAdapter(child: SizedBox(height: topSpacing)),
        if (children != null)
          SliverPadding(
            padding: inner,
            sliver: SliverList(delegate: SliverChildListDelegate(children!)),
          ),
        if (slivers != null)
          for (final Widget s in slivers!) SliverPadding(padding: inner, sliver: s),
        SliverToBoxAdapter(child: SizedBox(height: bottomSafe + (tv ? CvSpace.tvSafe.bottom : CvSpace.s12))),
      ];
      Widget scrollView(ScrollController? sc) => CustomScrollView(
            controller: sc,
            physics: const AlwaysScrollableScrollPhysics(),
            clipBehavior: Clip.hardEdge,
            slivers: all,
          );
      Widget scroll = tv ? _TvDpadScroll(controller: controller, builder: scrollView) : scrollView(controller);
      if (onRefresh != null && !tv) {
        scroll = RefreshIndicator(
          color: CvColors.accent,
          backgroundColor: CvColors.surface2,
          onRefresh: onRefresh!,
          child: scroll,
        );
      }
      return scroll;
    });

    // Chaque page arrive en douceur (rien en « mouvement réduit »).
    content = CvRise(child: content);
    if (overlay != null) content = Stack(children: <Widget>[Positioned.fill(child: content), overlay!]);

    return Scaffold(
      backgroundColor: CvColors.bg,
      appBar: tv
          ? null
          : AppBar(
              titleSpacing: (ModalRoute.of(context)?.canPop ?? false) ? 0 : CvSpace.gutter(f),
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  if (subtitle != null && subtitle!.isNotEmpty && !showHeaderOnPhone)
                    Text(subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: CvType.caption(f).copyWith(color: CvColors.text2)),
                ],
              ),
              actions: <Widget>[...actions, SizedBox(width: CvSpace.gutter(f) - CvSpace.s2)],
            ),
      body: tv ? FocusTraversalGroup(child: content) : content,
      bottomNavigationBar: bottomBar,
    );
  }
}

/// TV : ↑/↓ déplacent d'abord le focus (politique directionnelle normale) ; quand
/// plus AUCUN élément focalisable n'existe dans cette direction (tuiles de chiffres,
/// graphiques, texte sous le dernier bouton…), la page défile de 60 % d'écran au lieu
/// de rester bloquée — sinon ce contenu serait inatteignable à la télécommande.
/// Les champs de saisie gardent leurs flèches.
class _TvDpadScroll extends StatefulWidget {
  const _TvDpadScroll({required this.controller, required this.builder});

  final ScrollController? controller;
  final Widget Function(ScrollController controller) builder;

  @override
  State<_TvDpadScroll> createState() => _TvDpadScrollState();
}

class _TvDpadScrollState extends State<_TvDpadScroll> {
  ScrollController? _own;

  ScrollController get _c => widget.controller ?? (_own ??= ScrollController());

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final bool down = k == LogicalKeyboardKey.arrowDown;
    if (!down && k != LogicalKeyboardKey.arrowUp) return KeyEventResult.ignored;
    final p = FocusManager.instance.primaryFocus;
    if (p?.context?.findAncestorWidgetOfExactType<EditableText>() != null) return KeyEventResult.ignored;
    // 1) Focus voisin dans la direction demandée (comportement habituel).
    if (p != null && CvTvFocus.move(p, down ? TraversalDirection.down : TraversalDirection.up)) {
      return KeyEventResult.handled;
    }
    // 2) Plus rien de focalisable par là : on fait défiler la page.
    if (!_c.hasClients) return KeyEventResult.ignored;
    final ScrollPosition pos = _c.position;
    final double step = pos.viewportDimension * 0.6;
    final double to = (pos.pixels + (down ? step : -step)).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if ((to - pos.pixels).abs() < 1) return KeyEventResult.ignored; // butée : la coque décide (rail…)
    final Duration d = CvMotion.of(context, CvMotion.slow);
    if (d == Duration.zero) {
      _c.jumpTo(to);
    } else {
      _c.animateTo(to, duration: d, curve: CvMotion.inOut);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: widget.builder(_c),
      );
}

/// En-tête de page `.cv-page-head` : titre `headline` + sous-titre `body-sm` text-2 +
/// actions à droite (téléphone : sous le titre). Marge basse 24.
class CvPageHeader extends StatelessWidget {
  const CvPageHeader({super.key, required this.title, this.subtitle, this.actions = const <Widget>[], this.kicker});

  final String title;
  final String? subtitle;
  final List<Widget> actions;
  /// Surtitre éditorial (or, capitales), ex. « TON ANNÉE ».
  final String? kicker;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final Widget texts = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (kicker != null && kicker!.isNotEmpty) ...<Widget>[
          Text(kicker!.toUpperCase(), style: CvType.overline(f).copyWith(color: CvColors.gold)),
          const SizedBox(height: CvSpace.s1),
        ],
        Text(title, style: CvType.headline(f), maxLines: 2, overflow: TextOverflow.ellipsis),
        if (subtitle != null && subtitle!.isNotEmpty) ...<Widget>[
          const SizedBox(height: CvSpace.s1),
          Text(subtitle!, style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
        ],
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: CvSpace.s6),
      child: actions.isEmpty
          ? texts
          : f.isPhone
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                  texts,
                  const SizedBox(height: CvSpace.s3),
                  Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: actions),
                ])
              : Row(crossAxisAlignment: CrossAxisAlignment.end, children: <Widget>[
                  Expanded(child: texts),
                  const SizedBox(width: CvSpace.s4),
                  Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: actions),
                ]),
    );
  }
}

/// Titre de section (`title-lg`) + action « Tout voir » facultative.
class CvSectionTitle extends StatelessWidget {
  const CvSectionTitle(this.title,
      {super.key, this.subtitle, this.actionLabel, this.onAction, this.padding, this.trailing});

  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;
  final EdgeInsetsGeometry? padding;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    return Padding(
      padding: padding ?? EdgeInsets.only(top: CvSpace.rowGap(f) - CvSpace.s2, bottom: CvSpace.s3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: <Widget>[
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: <Widget>[
            Text(title, style: CvType.titleLg(f), maxLines: 1, overflow: TextOverflow.ellipsis),
            if (subtitle != null && subtitle!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(subtitle!, style: CvType.caption(f).copyWith(color: CvColors.text2)),
              ),
          ]),
        ),
        if (trailing != null) trailing!,
        if (actionLabel != null && onAction != null)
          CvButton.ghost(label: actionLabel!, size: CvButtonSize.sm, onPressed: onAction),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// GROUPES ET LIGNES
// ═══════════════════════════════════════════════════════════════════════════

/// Groupe `.cv-group` : surface-1, r-lg, filet stroke-1, en-tête `title` + description
/// `caption` text-3, lignes à l'intérieur séparées par un filet. Aucun « lift » au survol.
class CvGroupCard extends StatelessWidget {
  const CvGroupCard({
    super.key,
    this.title,
    this.description,
    this.trailing,
    required this.children,
    this.padding,
    this.divided = true,
    this.margin,
    this.badge,
  });

  final String? title;
  final String? description;
  final Widget? trailing;
  /// Pastille à côté du titre (ex. ADMIN).
  final Widget? badge;
  final List<Widget> children;
  /// Marge intérieure du CONTENU (null = lignes collées aux bords, filets entre elles).
  final EdgeInsetsGeometry? padding;
  final bool divided;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final List<Widget> rows = <Widget>[];
    for (int i = 0; i < children.length; i++) {
      if (i > 0 && divided && padding == null) {
        rows.add(const Divider(height: 1, thickness: 1, color: CvColors.stroke1));
      }
      rows.add(children[i]);
    }
    final bool hasHead = (title != null && title!.isNotEmpty) || trailing != null;
    return Container(
      margin: margin ?? EdgeInsets.only(bottom: CvSpace.rowGap(f) / 2),
      decoration: CvDecorations.solid(color: CvColors.surface1, radius: CvRadius.lg),
      foregroundDecoration: BoxDecoration(
        borderRadius: CvRadius.brLg,
        border: Border.all(color: CvColors.stroke1),
      ),
      child: ClipRRect(
        borderRadius: CvRadius.brLg,
        child: Material(
          type: MaterialType.transparency,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: <Widget>[
            if (hasHead)
              Padding(
                padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.padInner(f), CvSpace.s3, CvSpace.s2),
                child: Row(children: <Widget>[
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                      Row(children: <Widget>[
                        Flexible(
                          child: Text(title ?? '', style: CvType.title(f), maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                        if (badge != null) ...<Widget>[const SizedBox(width: CvSpace.s2), badge!],
                      ]),
                      if (description != null && description!.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(description!, style: CvType.caption(f).copyWith(color: CvColors.text3)),
                        ),
                    ]),
                  ),
                  if (trailing != null) trailing!,
                ]),
              ),
            if (padding != null)
              Padding(
                padding: padding!,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
              )
            else
              ...rows,
          ]),
        ),
      ),
    );
  }
}

/// Couleurs d'une ligne focalisable selon l'état (règle « ligne », §7.1) : focus clavier
/// = fond surface-3 + barre blanche 3 dp à gauche ; TV = inversion (fond blanc, encre).
class _RowColors {
  const _RowColors(this.bg, this.title, this.sub, this.icon, this.bar);
  final Color bg, title, sub, icon;
  final bool bar;

  factory _RowColors.of(CvFormat f, bool focused, {bool destructive = false, bool selected = false}) {
    if (focused && f.isTv) {
      return const _RowColors(CvColors.cta, CvColors.ctaInk, CvColors.ctaInk, CvColors.ctaInk, false);
    }
    if (selected && !f.isTv && !destructive) {
      return const _RowColors(CvColors.cta, CvColors.ctaInk, CvColors.ctaInk, CvColors.ctaInk, false);
    }
    final Color t = destructive ? CvColors.danger : (selected ? CvColors.accent : CvColors.text1);
    return _RowColors(
      focused ? CvColors.surface3 : Colors.transparent,
      t,
      CvColors.text3,
      destructive ? CvColors.danger : CvColors.text2,
      focused,
    );
  }
}

/// Ligne focalisable générique : applique la règle « ligne » et rend `build(colors)`.
class _FocusRow extends StatelessWidget {
  const _FocusRow({
    required this.builder,
    this.onTap,
    this.onLongPress,
    this.enabled = true,
    this.autofocus = false,
    this.focusNode,
    this.destructive = false,
    this.selected = false,
    this.minHeight,
    this.semanticLabel,
    this.radius = 0,
  });

  final Widget Function(BuildContext context, _RowColors c) builder;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool enabled;
  final bool autofocus;
  final FocusNode? focusNode;
  final bool destructive;
  final bool selected;
  final double? minHeight;
  final String? semanticLabel;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double h = minHeight ?? CvSpace.listRowHeight(f);
    Widget paint(BuildContext ctx, bool focused) {
      final _RowColors c = _RowColors.of(f, focused, destructive: destructive, selected: selected);
      // Barre blanche de focus dessinée à part (une bordure d'un seul côté est
      // incompatible avec des coins arrondis dans une BoxDecoration).
      Widget row = AnimatedContainer(
        duration: CvMotion.of(ctx, CvMotion.fast),
        curve: CvMotion.standard,
        constraints: BoxConstraints(minHeight: h),
        decoration: BoxDecoration(
          color: c.bg,
          borderRadius: radius > 0 ? BorderRadius.circular(radius) : null,
        ),
        child: builder(ctx, c),
      );
      if (c.bar) {
        row = Stack(children: <Widget>[
          row,
          const Positioned(left: 0, top: 0, bottom: 0, width: 3, child: ColoredBox(color: CvColors.focusRing)),
        ]);
        if (radius > 0) row = ClipRRect(borderRadius: BorderRadius.circular(radius), child: row);
      }
      return row;
    }

    if (onTap == null && onLongPress == null) return paint(context, false);
    return CvFocusable(
      onTap: enabled ? onTap : null,
      onLongPress: enabled ? onLongPress : null,
      enabled: enabled,
      autofocus: autofocus,
      focusNode: focusNode,
      focusScale: 1.0,
      showRing: false,
      halo: false,
      radius: radius,
      semanticLabel: semanticLabel,
      builder: paint,
    );
  }
}

/// Ligne de réglage `.cv-setting` (§6.18) : pastille 36 surface-2 r-md + icône 20 text-2
/// MONOCHROME ; titre `body-sm` 600 text-1 + description `caption` text-3 ; contrôle à
/// droite (sinon chevron si la ligne ouvre un écran). Focus : règle « ligne ».
class CvSettingTile extends StatelessWidget {
  const CvSettingTile({
    super.key,
    this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.enabled = true,
    this.destructive = false,
    this.autofocus = false,
    this.focusNode,
    this.chevron,
    this.leading,
    this.value,
  });

  final IconData? icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool enabled;
  final bool destructive;
  final bool autofocus;
  final FocusNode? focusNode;
  /// null = chevron automatique quand la ligne ouvre quelque chose et n'a pas de contrôle.
  final bool? chevron;
  /// Remplace la pastille d'icône (avatar…).
  final Widget? leading;
  /// Valeur courte affichée à droite (`body-sm` text-2), avant le chevron.
  final String? value;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final bool showChevron = chevron ?? (onTap != null && trailing == null);
    return Opacity(
      opacity: enabled ? 1 : 0.38,
      child: _FocusRow(
        onTap: onTap,
        onLongPress: onLongPress,
        enabled: enabled,
        autofocus: autofocus,
        focusNode: focusNode,
        destructive: destructive,
        semanticLabel: title,
        builder: (BuildContext ctx, _RowColors c) => Padding(
          padding: EdgeInsets.symmetric(horizontal: CvSpace.padInner(f), vertical: CvSpace.s3),
          child: Row(children: <Widget>[
            if (leading != null) ...<Widget>[leading!, const SizedBox(width: CvSpace.s3)]
            else if (icon != null) ...<Widget>[
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: c.bg == CvColors.cta ? CvColors.ctaHover : CvColors.surface2,
                  borderRadius: CvRadius.brMd,
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: CvSizes.iconMd, color: c.icon),
              ),
              const SizedBox(width: CvSpace.s3),
            ],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: <Widget>[
                Text(title,
                    style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600, color: c.title),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(subtitle!,
                        style: CvType.caption(f).copyWith(color: c.sub),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis),
                  ),
              ]),
            ),
            if (value != null) ...<Widget>[
              const SizedBox(width: CvSpace.s3),
              Text(value!, style: CvType.bodySm(f).copyWith(color: c.bg == CvColors.cta ? CvColors.ctaInk : CvColors.text2)),
            ],
            if (trailing != null) ...<Widget>[const SizedBox(width: CvSpace.s3), trailing!],
            if (showChevron) ...<Widget>[
              const SizedBox(width: CvSpace.s2),
              Icon(Icons.chevron_right_rounded, size: CvSizes.iconLg, color: c.bg == CvColors.cta ? CvColors.ctaInk : CvColors.text3),
            ],
          ]),
        ),
      ),
    );
  }
}

/// Interrupteur v3 `.cv-switch` (visuel seul : c'est la LIGNE qui bascule).
class CvSwitch extends StatelessWidget {
  const CvSwitch({super.key, required this.value, this.inverted = false});

  final bool value;
  /// Ligne focalisée sur TV (fond blanc) : contour encre pour rester lisible.
  final bool inverted;

  @override
  Widget build(BuildContext context) {
    final Duration d = CvMotion.of(context, CvMotion.fast);
    final Color track = value ? CvColors.accent : CvColors.surface3;
    final Color border = value ? CvColors.accent : (inverted ? CvColors.ctaInk : CvColors.stroke3);
    final Color thumb = value ? CvColors.text1 : CvColors.text3;
    return ExcludeSemantics(
      child: AnimatedContainer(
        duration: d,
        curve: CvMotion.standard,
        width: 52,
        height: 32,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: track,
          borderRadius: CvRadius.brPill,
          border: Border.all(color: border, width: 2),
        ),
        child: AnimatedAlign(
          duration: d,
          curve: CvMotion.standard,
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: value ? 20 : 16,
            height: value ? 20 : 16,
            decoration: BoxDecoration(color: thumb, shape: BoxShape.circle),
          ),
        ),
      ),
    );
  }
}

/// Ligne de réglage à interrupteur : la ligne ENTIÈRE bascule (clic, OK, Entrée).
class CvSwitchTile extends StatelessWidget {
  const CvSwitchTile({
    super.key,
    this.icon,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
    this.autofocus = false,
  });

  final IconData? icon;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      toggled: value,
      child: CvSettingTile(
        icon: icon,
        title: title,
        subtitle: subtitle,
        autofocus: autofocus,
        enabled: onChanged != null,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        chevron: false,
        trailing: CvSwitch(value: value),
      ),
    );
  }
}

/// Ligne de choix unique (radio) : coche accent à droite quand sélectionnée.
class CvChoiceTile extends StatelessWidget {
  const CvChoiceTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.selected,
    required this.onTap,
    this.icon,
    this.autofocus = false,
  });

  final String title;
  final String? subtitle;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: CvSettingTile(
        icon: icon,
        title: title,
        subtitle: subtitle,
        onTap: onTap,
        autofocus: autofocus || selected,
        chevron: false,
        trailing: Icon(
          selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
          size: CvSizes.iconLg,
          // La rangée reste sombre : c'est la coche elle-même qui est blanche.
          color: selected ? CvSelected.fill(CvTokens.of(context).format, CvColors.accent) : CvColors.text3,
        ),
      ),
    );
  }
}

/// Ligne de liste générique `CvListRow` (titre de musique, téléchargement, demande…) :
/// vignette à gauche, titre `body` 600 (accent si `selected` = en lecture), sous-titre
/// `caption` text-2, méta `caption` tnum text-3, fin (⋮ 48, bouton…). Hauteur 64 par
/// défaut (TV 72). Focus : règle « ligne » (aucun zoom, barre blanche ; TV : inversion).
class CvListRow extends StatelessWidget {
  const CvListRow({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    this.meta,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.selected = false,
    this.height,
    this.autofocus = false,
    this.focusNode,
    this.titleWidget,
    this.subtitleWidget,
    this.padding,
    this.radius = 0,
    this.enabled = true,
  });

  final Widget? leading;
  final String title;
  final String? subtitle;
  final String? meta;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected;
  final double? height;
  final bool autofocus;
  final FocusNode? focusNode;
  /// Remplace le titre (surlignage de recherche…).
  final Widget? titleWidget;
  final Widget? subtitleWidget;
  final EdgeInsetsGeometry? padding;
  final double radius;
  final bool enabled;

  static double defaultHeight(CvFormat f) => f.isTv ? 72 : 64;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    return _FocusRow(
      onTap: onTap,
      onLongPress: onLongPress,
      enabled: enabled,
      autofocus: autofocus,
      focusNode: focusNode,
      selected: selected,
      minHeight: height ?? defaultHeight(f),
      semanticLabel: title,
      radius: radius,
      builder: (BuildContext ctx, _RowColors c) {
        final bool inv = c.bg == CvColors.cta;
        return Padding(
          padding: padding ?? EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s2),
          child: Row(children: <Widget>[
            if (leading != null) ...<Widget>[leading!, const SizedBox(width: CvSpace.s3)],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: <Widget>[
                titleWidget ??
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: CvType.body(f).copyWith(fontWeight: FontWeight.w600, color: c.title, height: 1.25)),
                if (subtitleWidget != null)
                  Padding(padding: const EdgeInsets.only(top: 2), child: subtitleWidget!)
                else if (subtitle != null && subtitle!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: CvType.caption(f).copyWith(color: inv ? CvColors.ctaInk : CvColors.text2)),
                  ),
              ]),
            ),
            if (meta != null && meta!.isNotEmpty) ...<Widget>[
              const SizedBox(width: CvSpace.s2),
              Text(meta!,
                  style: CvType.caption(f).copyWith(
                      color: inv ? CvColors.ctaInk : CvColors.text3,
                      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()])),
            ],
            if (trailing != null) ...<Widget>[const SizedBox(width: CvSpace.s1), trailing!],
          ]),
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// CHIFFRES, JAUGES, PASTILLES
// ═══════════════════════════════════════════════════════════════════════════

/// Tuile chiffrée (Bilan, Profil, admin) : valeur `headline` tabulaire + libellé
/// `caption` text-2, icône monochrome facultative. surface-1, r-lg, filet.
class CvStatTile extends StatelessWidget {
  const CvStatTile({super.key, required this.value, required this.label, this.icon, this.valueColor, this.compact = false});

  final String value;
  final String label;
  final IconData? icon;
  final Color? valueColor;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    return Container(
      padding: EdgeInsets.all(compact ? CvSpace.s3 : CvSpace.padInner(f)),
      decoration: BoxDecoration(
        color: CvColors.surface1,
        borderRadius: CvRadius.brLg,
        border: Border.all(color: CvColors.stroke1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: <Widget>[
        if (icon != null) ...<Widget>[
          Icon(icon, size: CvSizes.iconMd, color: CvColors.text2),
          const SizedBox(height: CvSpace.s2),
        ],
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(value,
              maxLines: 1,
              style: (compact ? CvType.titleLg(f) : CvType.headline(f)).copyWith(
                  color: valueColor ?? CvColors.text1,
                  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()])),
        ),
        const SizedBox(height: 2),
        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text2)),
      ]),
    );
  }
}

/// Jauge d'occupation (disque, RAM, GPU…) : piste 6, accent < 75 %, avertissement
/// ≥ 75 %, erreur ≥ 90 % (les signaux gardent leur sens, jamais de vert « décoratif »).
class CvMeter extends StatelessWidget {
  const CvMeter({super.key, required this.value, this.height = 6, this.color});

  /// 0..1
  final double value;
  final double height;
  final Color? color;

  static Color colorFor(double v) =>
      v >= 0.9 ? CvColors.danger : (v >= 0.75 ? CvColors.warning : CvColors.accent);

  @override
  Widget build(BuildContext context) {
    final double v = value.isNaN ? 0 : value.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: SizedBox(
        height: height,
        child: Stack(fit: StackFit.expand, children: <Widget>[
          const ColoredBox(color: CvColors.progressTrack),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: v,
            child: ColoredBox(color: color ?? colorFor(v)),
          ),
        ]),
      ),
    );
  }
}

/// Tonalité d'une pastille d'état.
enum CvTone { neutral, accent, success, warning, danger, gold }

/// Pastille d'état en CAPITALES (« EN ATTENTE », « AJOUTÉE »…) : fond doux + texte
/// de la tonalité (jamais de blanc sur rouge). `icon` facultative.
class CvStatusPill extends StatelessWidget {
  const CvStatusPill(this.label, {super.key, this.tone = CvTone.neutral, this.icon});

  final String label;
  final CvTone tone;
  final IconData? icon;

  static (Color, Color) colors(CvTone t) => switch (t) {
        CvTone.accent => (CvColors.accentSoft, CvColors.accent),
        CvTone.success => (CvColors.watchedSoft, CvColors.watched),
        CvTone.warning => (CvColors.warningSoft, CvColors.warning),
        CvTone.danger => (CvColors.dangerSoft, CvColors.danger),
        CvTone.gold => (CvColors.goldSoft, CvColors.gold),
        CvTone.neutral => (CvColors.surface3, CvColors.text2),
      };

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final (Color bg, Color fg) = colors(tone);
    return Container(
      height: CvSizes.badgeHeight(f),
      padding: const EdgeInsets.symmetric(horizontal: CvSizes.badgePadX),
      decoration: BoxDecoration(color: bg, borderRadius: CvRadius.brXs),
      child: Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
        if (icon != null) ...<Widget>[Icon(icon, size: CvSizes.iconSm - 4, color: fg), const SizedBox(width: 3)],
        Text(label.toUpperCase(), style: CvType.badge(f).copyWith(color: fg)),
      ]),
    );
  }
}

/// Liste squelette (§6.17) à la forme de lignes : vignette + 2 lignes de texte.
class CvSkeletonList extends StatelessWidget {
  const CvSkeletonList({super.key, this.rows = 6, this.leading = 48, this.circle = false, this.rowHeight});

  final int rows;
  final double leading;
  final bool circle;
  final double? rowHeight;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final double h = rowHeight ?? CvListRow.defaultHeight(f);
    // Vignette bornée à la ligne ; au-delà de 64 dp de large, forme 16:9 (miniature vidéo).
    final double lh = leading > 64 ? (leading * 9 / 16).clamp(0.0, h - CvSpace.s2) : leading.clamp(0.0, h - CvSpace.s2);
    final bool twoLines = h >= 44;
    return Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
      for (int i = 0; i < rows; i++)
        SizedBox(
          height: h,
          child: Row(children: <Widget>[
            if (leading > 0) ...<Widget>[
              circle
                  ? CvSkeleton.circle(size: lh)
                  : CvSkeleton(width: leading > 64 ? leading : lh, height: lh, radius: CvRadius.sm),
              const SizedBox(width: CvSpace.s3),
            ],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: <Widget>[
                FractionallySizedBox(widthFactor: i.isEven ? 0.62 : 0.48, child: const CvSkeleton.line(height: 13)),
                if (twoLines) ...<Widget>[
                  const SizedBox(height: CvSpace.s2),
                  FractionallySizedBox(widthFactor: i.isEven ? 0.36 : 0.30, child: const CvSkeleton.line(height: 10)),
                ],
              ]),
            ),
          ]),
        ),
    ]);
  }
}
