// CinéVault · cv_feedback.dart · Design system v3 — retours et couches (lot 0, A0).
//
//  • CvToast.show(context, message, kind:, action:, onAction:)  (remplace glassSnack)
//  • CvSheet.show(context, title:, builder:)   feuille du bas / latérale / panneau TV
//  • CvConfirm.show(context, title:, message:, destructive:)   (remplace confirmGlass)
//  • CvMenu.show(context, items:, selected:)   menu ancré (remplace le menu de GlassDropdown)
//
// Règles (DESIGN_SYSTEM §3.8, §6.14-6.16) : voile uni SANS flou derrière les modales ;
// verre vivant seulement hors TV et hors Mode performance (sinon repli opaque) ; jamais
// de flou au-dessus d'une vidéo (`overVideo: true` → surface lecteur opaque) ; Retour /
// Échap ferment la couche la plus haute ; focus piégé dans la couche et rendu au
// déclencheur à la fermeture (routes Navigator).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../i18n.dart';
import '../theme.dart' show GlassBlur;
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'cv_components.dart';

CvFormat _fmt(BuildContext context) => CvTokens.of(context).format;

bool _reduced(BuildContext context) => CvMotion.reduced(context);

// ═══════════════════════════════════════════════════════════════════════════
// TOAST
// ═══════════════════════════════════════════════════════════════════════════

enum CvToastKind { success, info, warning, error }

/// Toast (DESIGN_SYSTEM §6.16) : icône selon le type + texte (2 lignes max) + action
/// facultative (« Annuler »). 3 s, 5 s avec une action ; UN seul à la fois (le nouveau
/// remplace l'ancien). Téléphone / tablette : en bas au centre ; TV : en haut à droite
/// dans la zone sûre. Posé dans l'Overlay RACINE : visible aussi depuis une feuille ou
/// un dialogue (un SnackBar restait caché SOUS la feuille).
abstract final class CvToast {
  static OverlayEntry? _entry;
  static GlobalKey<_CvToastViewState>? _key;
  static Timer? _timer;

  /// Hauteur réservée en bas par la coque (barre d'onglets + mini-lecteur) quand le
  /// toast part de l'écran racine. null = défaut (barre d'onglets sur téléphone).
  /// À renseigner par la coque (A1) quand le mini-lecteur est visible.
  static final ValueNotifier<double?> shellInset = ValueNotifier<double?>(null);

  static void show(
    BuildContext context,
    String message, {
    CvToastKind kind = CvToastKind.info,
    String? action,
    VoidCallback? onAction,
    IconData? icon,
    Duration? duration,
  }) {
    if (!context.mounted) return;
    // Repli : contexte du Navigator LUI-MÊME (appNavigatorKey.currentContext), situé AU-DESSUS
    // de son Overlay — l'ancien glassSnack (ScaffoldMessenger) marchait depuis ce contexte.
    final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true) ??
        Navigator.maybeOf(context, rootNavigator: true)?.overlay;
    if (overlay == null) return;
    // Écran racine (la coque et sa barre d'onglets sont visibles) → on remonte le toast.
    final bool onShell = ModalRoute.of(context)?.isFirst ?? true;
    _removeNow();
    final GlobalKey<_CvToastViewState> key = GlobalKey<_CvToastViewState>();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _CvToastView(
        key: key,
        message: message,
        kind: kind,
        icon: icon,
        action: action,
        onAction: onAction == null
            ? null
            : () {
                onAction();
                dismiss();
              },
        onShell: onShell,
        onClosed: () {
          if (identical(_entry, entry)) _removeNow();
        },
      ),
    );
    // Appelé pendant un build / layout (ex. depuis un callback de construction) : insérer
    // tout de suite lèverait « setState() called during build » → après la frame.
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (identical(_entry, entry) && overlay.mounted && !entry.mounted) overlay.insert(entry);
      });
    } else {
      overlay.insert(entry);
    }
    _entry = entry;
    _key = key;
    final bool withAction = action != null && onAction != null;
    _timer = Timer(duration ?? (withAction ? CvMotion.toastWithAction : CvMotion.toast), dismiss);
  }

  /// Ferme le toast courant (fondu de sortie).
  static void dismiss() {
    _timer?.cancel();
    _timer = null;
    final _CvToastViewState? s = _key?.currentState;
    if (s != null && s.mounted) {
      s.close();
    } else {
      _removeNow();
    }
  }

  static void _removeNow() {
    _timer?.cancel();
    _timer = null;
    final OverlayEntry? e = _entry;
    _entry = null;
    _key = null;
    if (e != null && e.mounted) e.remove();
  }
}

class _CvToastView extends StatefulWidget {
  const _CvToastView({
    super.key,
    required this.message,
    required this.kind,
    required this.onShell,
    required this.onClosed,
    this.icon,
    this.action,
    this.onAction,
  });

  final String message;
  final CvToastKind kind;
  final IconData? icon;
  final String? action;
  final VoidCallback? onAction;
  final bool onShell;
  final VoidCallback onClosed;

  @override
  State<_CvToastView> createState() => _CvToastViewState();
}

class _CvToastViewState extends State<_CvToastView> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: CvMotion.base, reverseDuration: CvMotion.fast);
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _c.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_reduced(context)) _c.value = _closing ? 0 : 1;
  }

  void close() {
    if (_closing) return;
    _closing = true;
    if (_reduced(context)) {
      widget.onClosed();
      return;
    }
    _c.reverse().whenComplete(() {
      if (mounted) widget.onClosed();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  ({IconData icon, Color color}) get _look => switch (widget.kind) {
        CvToastKind.success => (icon: Icons.check_circle_rounded, color: CvColors.success),
        CvToastKind.info => (icon: Icons.info_rounded, color: CvColors.info),
        CvToastKind.warning => (icon: Icons.warning_amber_rounded, color: CvColors.warning),
        CvToastKind.error => (icon: Icons.error_outline_rounded, color: CvColors.danger),
      };

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final MediaQueryData mq = MediaQuery.of(context);
    final look = _look;
    final bool glass = cvGlassAllowed(context);

    Widget card = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48, maxWidth: 420),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4, vertical: CvSpace.s3),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(widget.icon ?? look.icon, size: CvSizes.iconMd, color: look.color),
          const SizedBox(width: CvSpace.s3),
          Flexible(
            child: Text(widget.message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: CvType.bodySm(f).copyWith(color: CvColors.text1, fontWeight: FontWeight.w600)),
          ),
          if (widget.action != null && widget.onAction != null) ...[
            const SizedBox(width: CvSpace.s2),
            CvFocusable(
              onTap: widget.onAction,
              radius: CvRadius.sm,
              focusScale: CvFocusStyle.controlScaleFor(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s2),
                child: Text(widget.action!, style: CvType.label(f).copyWith(color: CvColors.accent)),
              ),
            ),
          ],
        ]),
      ),
    );
    card = DecoratedBox(
      decoration: (glass
              ? CvDecorations.glass(radius: CvRadius.md)
              : CvDecorations.solid(color: CvColors.surface2, radius: CvRadius.md)
                  .copyWith(border: Border.all(color: CvColors.stroke2)))
          .copyWith(boxShadow: CvShadows.e2),
      child: card,
    );
    if (glass) {
      card = ClipRRect(borderRadius: CvRadius.brMd, child: GlassBlur(sigma: 20, child: card));
    }
    card = Semantics(
      liveRegion: true,
      container: true,
      label: widget.message,
      child: Material(type: MaterialType.transparency, child: card),
    );

    final Animation<double> a = CurvedAnimation(parent: _c, curve: CvMotion.standard, reverseCurve: CvMotion.exit);
    card = FadeTransition(
      opacity: a,
      child: AnimatedBuilder(
        animation: a,
        child: card,
        builder: (_, c) => Transform.translate(offset: Offset(0, 8 * (1 - a.value)), child: c),
      ),
    );

    if (f.isTv) {
      return Positioned(
        top: mq.padding.top + CvSpace.tvSafe.top,
        right: CvSpace.tvSafe.right,
        child: card,
      );
    }
    final bool keyboard = mq.viewInsets.bottom > 0;
    final double shell = widget.onShell && !keyboard
        ? (CvToast.shellInset.value ?? (f.isPhone ? CvSizes.tabBarHeight : 0))
        : 0;
    final double bottom = math.max(mq.viewPadding.bottom, mq.viewInsets.bottom) + shell + CvSpace.s4;
    return Positioned(
      left: CvSpace.gutter(f),
      right: CvSpace.gutter(f),
      bottom: bottom,
      child: Center(child: card),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// FEUILLE (bas / latérale / panneau TV)
// ═══════════════════════════════════════════════════════════════════════════

/// Feuille modale (DESIGN_SYSTEM §6.15) :
///  • téléphone : feuille du BAS, coins r-xl en haut, poignée, 85 % de haut max,
///    verre vivant (repli opaque en Mode performance) ;
///  • tablette : feuille LATÉRALE droite 420 dp, pleine hauteur ;
///  • TV : panneau latéral droit 420 dp, OPAQUE, focus piégé, Retour ferme.
/// `overVideo: true` (lecteur) → surface lecteur opaque, jamais de flou.
/// `scrollable: false` si le contenu défile déjà lui-même (ListView…).
abstract final class CvSheet {
  static const double sideWidth = 420;

  static Future<T?> show<T>(
    BuildContext context, {
    String? title,
    required WidgetBuilder builder,
    bool overVideo = false,
    bool scrollable = true,
    bool isDismissible = true,
  }) {
    final CvFormat f = _fmt(context);
    if (f.isPhone) {
      final double maxH = MediaQuery.sizeOf(context).height * 0.85;
      return showModalBottomSheet<T>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        isDismissible: isDismissible,
        enableDrag: isDismissible,
        showDragHandle: false,
        backgroundColor: Colors.transparent,
        elevation: 0,
        barrierColor: CvColors.veil,
        constraints: BoxConstraints(maxHeight: maxH),
        sheetAnimationStyle: _reduced(context)
            ? AnimationStyle.noAnimation
            : AnimationStyle(
                duration: CvMotion.slow,
                reverseDuration: CvMotion.base,
                curve: CvMotion.sheet,
                reverseCurve: CvMotion.exit,
              ),
        builder: (ctx) => _CvSheetFrame(
          title: title,
          side: false,
          overVideo: overVideo,
          scrollable: scrollable,
          child: Builder(builder: builder),
        ),
      );
    }
    final String barrierLabel = MaterialLocalizations.of(context).modalBarrierDismissLabel;
    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: isDismissible,
      barrierLabel: barrierLabel,
      barrierColor: CvColors.veil,
      transitionDuration: _reduced(context) ? Duration.zero : CvMotion.slow,
      pageBuilder: (ctx, _, __) => Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          width: math.min(sideWidth, MediaQuery.sizeOf(ctx).width),
          height: double.infinity,
          child: _CvSheetFrame(
            title: title,
            side: true,
            overVideo: overVideo,
            scrollable: scrollable,
            child: Builder(builder: builder),
          ),
        ),
      ),
      transitionBuilder: (ctx, anim, _, child) {
        final Animation<double> a =
            CurvedAnimation(parent: anim, curve: CvMotion.sheet, reverseCurve: CvMotion.exit);
        return SlideTransition(
          position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero).animate(a),
          child: child,
        );
      },
    );
  }
}

class _CvSheetFrame extends StatelessWidget {
  const _CvSheetFrame({
    required this.title,
    required this.side,
    required this.overVideo,
    required this.scrollable,
    required this.child,
  });

  final String? title;
  final bool side;
  final bool overVideo;
  final bool scrollable;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final bool glass = !overVideo && cvGlassAllowed(context);
    final BorderRadius radius = side ? BorderRadius.zero : CvRadius.sheetTop;
    final Color fill = overVideo
        ? CvColors.surfacePlayer
        : glass
            ? CvColors.glassFill
            : (f.isTv ? CvColors.surface2 : CvColors.surfaceOverlay);
    final double pad = CvSpace.padInner(f);

    Widget content = scrollable
        ? SingleChildScrollView(padding: EdgeInsets.fromLTRB(pad, 0, pad, pad), child: child)
        : Padding(padding: EdgeInsets.fromLTRB(pad, 0, pad, 0), child: child);

    Widget body = Column(
      mainAxisSize: side ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!side)
          // Poignée 36 × 4 (blanc .30) — glisser vers le bas pour fermer.
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: CvSpace.s2, bottom: CvSpace.s2),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: CvColors.text1.withValues(alpha: 0.30),
                borderRadius: CvRadius.brXs,
              ),
            ),
          )
        else
          SizedBox(height: pad),
        if (title != null)
          Padding(
            padding: EdgeInsets.fromLTRB(pad, CvSpace.s2, pad, CvSpace.s3),
            child: Semantics(
              header: true,
              child: Text(title!, style: CvType.titleLg(f)),
            ),
          ),
        Flexible(fit: side ? FlexFit.tight : FlexFit.loose, child: content),
      ],
    );
    body = SafeArea(top: side, left: false, right: side, child: body);

    Widget sheet = DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: radius,
        border: side
            ? const Border(left: BorderSide(color: CvColors.stroke2))
            : const Border(top: BorderSide(color: CvColors.stroke2)),
        boxShadow: CvShadows.e3,
      ),
      child: Material(type: MaterialType.transparency, child: body),
    );
    if (glass) {
      sheet = ClipRRect(borderRadius: radius, child: GlassBlur(sigma: 24, child: sheet));
    }
    return Semantics(scopesRoute: true, explicitChildNodes: true, child: FocusTraversalGroup(child: sheet));
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// CONFIRMATION D'ACTION DESTRUCTIVE
// ═══════════════════════════════════════════════════════════════════════════

/// Confirmation (DESIGN_SYSTEM §6.15) : titre, message, [Annuler] (fantôme, FOCUS
/// INITIAL) [Confirmer] (danger si destructif, sinon accent). Téléphone : feuille du bas ;
/// tablette et TV : dialogue centré sur voile uni. Renvoie true si l'utilisateur confirme.
/// Une action RÉVERSIBLE n'a pas de confirmation : toast « Annuler » à la place.
abstract final class CvConfirm {
  static Future<bool> show(
    BuildContext context, {
    required String title,
    String? message,
    String confirmLabel = 'Confirmer',
    String cancelLabel = 'Annuler',
    bool destructive = true,
    IconData? icon,
  }) async {
    final CvFormat f = _fmt(context);
    Widget buttons(BuildContext ctx, {required bool expand}) {
      // Défauts en français (= clés) : traduits à l'affichage.
      final Widget cancel = CvButton.ghost(
        label: tr(cancelLabel),
        autofocus: true,
        expand: expand,
        onPressed: () => Navigator.of(ctx).pop(false),
      );
      final Widget ok = destructive
          ? CvButton.danger(label: tr(confirmLabel), expand: expand, onPressed: () => Navigator.of(ctx).pop(true))
          : CvButton.accent(label: tr(confirmLabel), expand: expand, onPressed: () => Navigator.of(ctx).pop(true));
      return expand
          ? Row(children: [
              Expanded(child: cancel),
              const SizedBox(width: CvSpace.s3),
              Expanded(child: ok),
            ])
          : Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              cancel,
              const SizedBox(width: CvSpace.s3),
              ok,
            ]);
    }

    final Color iconColor = destructive ? CvColors.danger : CvColors.accent;

    if (f.isPhone) {
      final bool? r = await CvSheet.show<bool>(
        context,
        builder: (ctx) => Semantics(
          namesRoute: true,
          label: title,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: CvSpace.s2),
            if (icon != null) ...[
              Icon(icon, size: CvSizes.iconXl, color: iconColor),
              const SizedBox(height: CvSpace.s3),
            ],
            Text(title, textAlign: TextAlign.center, style: CvType.titleLg(f)),
            if (message != null) ...[
              const SizedBox(height: CvSpace.s2),
              Text(message,
                  textAlign: TextAlign.center, style: CvType.body(f).copyWith(color: CvColors.text2)),
            ],
            const SizedBox(height: CvSpace.s6),
            buttons(ctx, expand: true),
          ]),
        ),
      );
      return r == true;
    }

    final bool? r = await showGeneralDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: CvColors.veil,
      transitionDuration: _reduced(context) ? Duration.zero : CvMotion.slow,
      pageBuilder: (ctx, _, __) => Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: f.isTv ? 520 : 560),
          child: Padding(
            padding: const EdgeInsets.all(CvSpace.s6),
            child: Semantics(
              scopesRoute: true,
              explicitChildNodes: true,
              namesRoute: true,
              label: title,
              child: Material(
                color: CvColors.surface1,
                shape: const RoundedRectangleBorder(
                  borderRadius: CvRadius.brXl,
                  side: BorderSide(color: CvColors.stroke2),
                ),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.all(CvSpace.s6),
                  child: FocusTraversalGroup(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          if (icon != null) ...[
                            Icon(icon, size: CvSizes.iconLg, color: iconColor),
                            const SizedBox(width: CvSpace.s3),
                          ],
                          Expanded(child: Text(title, style: CvType.titleLg(f))),
                        ]),
                        if (message != null) ...[
                          const SizedBox(height: CvSpace.s3),
                          Text(message, style: CvType.body(f).copyWith(color: CvColors.text2)),
                        ],
                        const SizedBox(height: CvSpace.s6),
                        buttons(ctx, expand: false),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      transitionBuilder: (ctx, anim, _, child) {
        final Animation<double> a =
            CurvedAnimation(parent: anim, curve: CvMotion.standard, reverseCurve: CvMotion.exit);
        return FadeTransition(
          opacity: a,
          child: ScaleTransition(scale: Tween<double>(begin: 0.98, end: 1).animate(a), child: child),
        );
      },
    );
    return r == true;
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// MENU
// ═══════════════════════════════════════════════════════════════════════════

/// Une entrée de [CvMenu].
class CvMenuItem<T> {
  const CvMenuItem(this.value, this.label, {this.icon, this.trailing, this.destructive = false, this.enabled = true});
  final T value;
  final String label;
  final IconData? icon;
  /// Valeur ou raccourci affiché à droite (text-3).
  final String? trailing;
  /// Action destructive : texte danger, séparée par un filet.
  final bool destructive;
  final bool enabled;
}

/// Résultat d'un menu : distingue « choisi null » (T nullable) de « fermé sans choix »
/// (CvMenu.show renvoie alors null).
class CvMenuPick<T> {
  const CvMenuPick(this.value);
  final T value;
}

/// Menu (DESIGN_SYSTEM §6.14) : surface-2 opaque, r-md, bord stroke-2, e2. Ancré sous
/// (ou au-dessus de) son déclencheur — `context` = celui du DÉCLENCHEUR — et borné à
/// l'écran. Vraie route : Retour le ferme, focus piégé, l'élément sélectionné prend le
/// focus. Téléphone ou TV avec plus de 5 entrées → feuille d'actions / panneau latéral.
abstract final class CvMenu {
  static Future<CvMenuPick<T>?> show<T>(
    BuildContext context, {
    required List<CvMenuItem<T>> items,
    T? selected,
    bool hasSelection = true,
    double maxHeight = 320,
    String? title,
  }) async {
    if (items.isEmpty) return null;
    final CvFormat f = _fmt(context);
    if ((f.isPhone || f.isTv) && items.length > 5) {
      return CvSheet.show<CvMenuPick<T>>(
        context,
        title: title,
        scrollable: true,
        builder: (ctx) => _CvMenuList<T>(
          items: items,
          selected: selected,
          hasSelection: hasSelection,
          shrinkWrap: true,
        ),
      );
    }
    final NavigatorState nav = Navigator.of(context);
    final RenderBox? box = context.findRenderObject() as RenderBox?;
    final RenderBox? overlayBox = nav.overlay?.context.findRenderObject() as RenderBox?;
    if (box == null || overlayBox == null || !box.hasSize) return null;
    final Rect anchor = box.localToGlobal(Offset.zero, ancestor: overlayBox) & box.size;
    return nav.push<CvMenuPick<T>>(_CvMenuRoute<T>(
      anchor: anchor,
      items: items,
      selected: selected,
      hasSelection: hasSelection,
      maxHeight: maxHeight,
      padding: MediaQuery.paddingOf(context),
      reduced: _reduced(context),
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ));
  }
}

class _CvMenuRoute<T> extends PopupRoute<CvMenuPick<T>> {
  _CvMenuRoute({
    required this.anchor,
    required this.items,
    required this.selected,
    required this.hasSelection,
    required this.maxHeight,
    required this.padding,
    required this.reduced,
    required this.barrierLabel,
  });

  final Rect anchor;
  final List<CvMenuItem<T>> items;
  final T? selected;
  final bool hasSelection;
  final double maxHeight;
  final EdgeInsets padding;
  final bool reduced;
  @override
  final String? barrierLabel;

  static const double _margin = 12;
  static const double _gap = 6;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  Duration get transitionDuration => reduced ? Duration.zero : CvMotion.fast;
  @override
  Duration get reverseTransitionDuration => reduced ? Duration.zero : CvMotion.instant;

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    final CvFormat f = _fmt(context);
    final Size screen = MediaQuery.sizeOf(context);
    // Marges système du NAVIGATOR (plein écran) et du déclencheur : la plus grande.
    final EdgeInsets rp = MediaQuery.paddingOf(context);
    final EdgeInsets pad = EdgeInsets.fromLTRB(
      math.max(rp.left, padding.left),
      math.max(rp.top, padding.top),
      math.max(rp.right, padding.right),
      math.max(rp.bottom, padding.bottom),
    );
    final double itemH = _CvMenuList.itemHeight(f);
    final double spaceBelow = screen.height - anchor.bottom - _margin - pad.bottom - _gap;
    final double spaceAbove = anchor.top - _margin - pad.top - _gap;
    final double wanted = (items.length * itemH + 12).clamp(0.0, maxHeight);
    final bool openUp = spaceBelow < wanted && spaceAbove > spaceBelow;
    final double avail = (openUp ? spaceAbove : spaceBelow)
        .clamp(math.min(itemH * 2, maxHeight), maxHeight)
        .toDouble();
    // Largeur : au moins celle du déclencheur, 200 à 320 dp, jamais plus que l'écran.
    final double maxW = math.max(0.0, screen.width - 2 * _margin);
    final double minW = math.min(math.max(anchor.width, 200.0), maxW);
    final double menuMaxW = math.min(maxW, math.max(minW, 320.0));

    final Animation<double> a =
        CurvedAnimation(parent: animation, curve: CvMotion.standard, reverseCurve: CvMotion.exit);
    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeBottom: true,
      removeLeft: true,
      removeRight: true,
      child: CustomSingleChildLayout(
        delegate: _CvMenuLayout(anchor: anchor, openUp: openUp, margin: _margin, gap: _gap, padding: pad),
        child: FadeTransition(
          opacity: a,
          child: AnimatedBuilder(
            animation: a,
            builder: (_, c) =>
                Transform.translate(offset: Offset(0, (openUp ? 4 : -4) * (1 - a.value)), child: c),
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: minW, maxWidth: menuMaxW, maxHeight: avail),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: CvColors.surface2,
                  borderRadius: CvRadius.brMd,
                  border: Border.all(color: CvColors.stroke2),
                  boxShadow: CvShadows.e2,
                ),
                child: ClipRRect(
                  borderRadius: CvRadius.brMd,
                  child: Material(
                    type: MaterialType.transparency,
                    child: _CvMenuList<T>(items: items, selected: selected, hasSelection: hasSelection),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Place le menu sous (ou au-dessus de) son déclencheur, aligné à gauche sur lui, puis
/// le BORNE à l'écran (un déclencheur collé au bord droit ouvre vers la gauche).
class _CvMenuLayout extends SingleChildLayoutDelegate {
  _CvMenuLayout({
    required this.anchor,
    required this.openUp,
    required this.margin,
    required this.gap,
    required this.padding,
  });

  final Rect anchor;
  final bool openUp;
  final double margin;
  final double gap;
  final EdgeInsets padding;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(constraints.biggest);

  @override
  Offset getPositionForChild(Size size, Size child) {
    final double maxX = math.max(margin, size.width - child.width - margin);
    final double x = anchor.left.clamp(margin, maxX);
    final double y0 = openUp ? anchor.top - gap - child.height : anchor.bottom + gap;
    final double minY = margin + padding.top;
    final double maxY = math.max(minY, size.height - child.height - margin - padding.bottom);
    return Offset(x, y0.clamp(minY, maxY));
  }

  @override
  bool shouldRelayout(_CvMenuLayout old) =>
      anchor != old.anchor || openUp != old.openUp || margin != old.margin || padding != old.padding;
}

/// Liste d'entrées (menu ancré ou feuille d'actions) : l'entrée sélectionnée prend le
/// focus et est amenée à l'écran ; OK = choisir ; focus = règle « ligne » (fond
/// surface-3 + barre blanche 3 dp à gauche, sans zoom) ; TV = inversion blanche.
class _CvMenuList<T> extends StatefulWidget {
  const _CvMenuList({
    required this.items,
    required this.selected,
    required this.hasSelection,
    this.shrinkWrap = false,
  });

  final List<CvMenuItem<T>> items;
  final T? selected;
  final bool hasSelection;
  final bool shrinkWrap;

  static double itemHeight(CvFormat f) => switch (f) {
        CvFormat.phone => 48,
        CvFormat.tablet => 44,
        CvFormat.tv => 56,
      };

  @override
  State<_CvMenuList<T>> createState() => _CvMenuListState<T>();
}

class _CvMenuListState<T> extends State<_CvMenuList<T>> {
  final GlobalKey _selKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    // Longue liste (années…) : l'entrée courante est amenée à l'écran à l'ouverture.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final BuildContext? c = _selKey.currentContext;
      if (c != null && c.mounted) Scrollable.ensureVisible(c, alignment: 0.4);
    });
  }

  bool _isSel(CvMenuItem<T> it) => widget.hasSelection && it.value == widget.selected;

  @override
  Widget build(BuildContext context) {
    final CvFormat f = _fmt(context);
    final bool anySel = widget.items.any(_isSel);
    int firstEnabled = widget.items.indexWhere((it) => it.enabled);
    if (firstEnabled < 0) firstEnabled = 0;
    final List<Widget> rows = <Widget>[];
    for (int i = 0; i < widget.items.length; i++) {
      final CvMenuItem<T> it = widget.items[i];
      if (it.destructive && i > 0 && !widget.items[i - 1].destructive) {
        rows.add(const Divider(height: 1, thickness: 1, color: CvColors.stroke1));
      }
      rows.add(_row(context, f, it, autofocus: anySel ? _isSel(it) : i == firstEnabled));
    }
    final Widget column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
    return FocusTraversalGroup(
      child: widget.shrinkWrap
          ? column
          : SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: IntrinsicWidth(child: column),
            ),
    );
  }

  Widget _row(BuildContext context, CvFormat f, CvMenuItem<T> it, {required bool autofocus}) {
    final bool sel = _isSel(it);
    return Semantics(
      checked: widget.hasSelection ? sel : null,
      inMutuallyExclusiveGroup: widget.hasSelection,
      child: CvFocusable(
        key: sel ? _selKey : null,
        onTap: it.enabled ? () => Navigator.of(context).pop(CvMenuPick<T>(it.value)) : null,
        enabled: it.enabled,
        autofocus: autofocus && it.enabled,
        radius: 0,
        focusScale: 1.0,
        showRing: false,
        halo: false,
        semanticLabel: it.label,
        builder: (context, focused) {
          final bool inverted = f.isTv && focused;
          final Color base = it.destructive ? CvColors.danger : CvColors.text1;
          final Color fg = inverted ? CvColors.ctaInk : (it.enabled ? base : CvColors.textDisabled);
          final Color bg = inverted ? CvColors.cta : (focused ? CvColors.surface3 : Colors.transparent);
          return AnimatedContainer(
            duration: CvMotion.of(context, CvMotion.fast),
            curve: CvMotion.standard,
            constraints: BoxConstraints(minHeight: _CvMenuList.itemHeight(f)),
            padding: const EdgeInsets.symmetric(horizontal: CvSpace.s4),
            decoration: BoxDecoration(
              color: bg,
              // Règle « ligne » : barre blanche de 3 dp à gauche au focus (hors TV).
              border: Border(
                left: BorderSide(
                  color: focused && !inverted ? CvColors.focusRing : Colors.transparent,
                  width: 3,
                ),
              ),
            ),
            child: Row(children: [
              if (it.icon != null) ...[
                Icon(it.icon, size: CvSizes.iconMd, color: inverted ? CvColors.ctaInk : CvColors.text2),
                const SizedBox(width: CvSpace.s3),
              ],
              Flexible(
                fit: FlexFit.tight,
                child: Text(it.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: CvType.bodySm(f).copyWith(color: fg, fontWeight: FontWeight.w600)),
              ),
              if (it.trailing != null) ...[
                const SizedBox(width: CvSpace.s3),
                Text(it.trailing!,
                    style: CvType.caption(f).copyWith(color: inverted ? CvColors.ctaInk : CvColors.text3)),
              ],
              if (widget.hasSelection) ...[
                const SizedBox(width: CvSpace.s3),
                // Place de la coche réservée sur toutes les lignes → largeur stable.
                SizedBox(
                  width: CvSizes.iconMd,
                  child: sel
                      ? Icon(Icons.check_rounded,
                          size: CvSizes.iconMd, color: inverted ? CvColors.ctaInk : CvColors.accent)
                      : null,
                ),
              ],
            ]),
          );
        },
      ),
    );
  }
}
