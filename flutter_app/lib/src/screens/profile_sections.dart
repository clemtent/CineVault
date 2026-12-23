// CinéVault · profile_sections.dart — PROFILS (contrat H1, design/CONTRATS_V3.md).
//
// Blocs partagés par « Mon profil » (profile_screen.dart) et la fiche d'un membre
// (Communauté) : en-tête à fond d'ambiance, chiffres clés, HISTORIQUE daté groupé par jour
// (« Aujourd'hui », « Hier », « Lundi 22 sept. » — quel film, quel épisode, à quelle heure,
// « Vu 4 fois », « Marqué vu »), films vus DÉDOUBLONNÉS (×N), séries avec progression
// (épisodes vus / total, dernier épisode), genres favoris ; écran « Historique » complet
// (filtre Tout / Films / Épisodes, pages successives) et fiche plein écran d'un membre.
//
// Téléphone : une colonne ; tablette / TV : largeur de lecture bornée, séries en 2
// colonnes, rangée d'affiches façon accueil. Chaque ligne est focalisable (D-pad).
// Jetons cv_tokens.dart uniquement (aucune couleur, taille de police ni durée en dur).

import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show KeyUpEvent, LogicalKeyboardKey;
import 'package:provider/provider.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_cards.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';
import '../models.dart';
import '../profile_data.dart';
import '../theme.dart' show decodeCap;
import '../widgets.dart' show CvFocusable, CvFocusStyle;
import 'detail_screen.dart';
import 'series_detail_screen.dart';
import 'tmdb_detail_screen.dart';

// ═══════════════════════════════════════════════════════════════════════════
// NAVIGATION
// ═══════════════════════════════════════════════════════════════════════════

/// Ouvre la fiche d'un titre du profil : fiche LOCALE s'il est dans la bibliothèque
/// (par show_key / id TMDB / nom), sinon fiche TMDB (Demander).
void openProfileTitle(BuildContext context,
    {required bool series, int tmdbId = 0, String showKey = '', String title = '', int year = 0}) {
  final app = context.read<AppState>();
  final nav = Navigator.of(context);
  final t = title.toLowerCase().trim();
  if (series) {
    Series? s;
    if (showKey.isNotEmpty) s = app.series.where((x) => x.showKey == showKey).firstOrNull;
    if (s == null && tmdbId > 0) s = app.series.where((x) => x.tmdbId == tmdbId).firstOrNull;
    if (s == null && t.isNotEmpty) s = app.series.where((x) => x.name.toLowerCase().trim() == t).firstOrNull;
    if (s != null) {
      final found = s;
      nav.push(MaterialPageRoute<void>(builder: (_) => SeriesDetailScreen(series: found)));
      return;
    }
    if (tmdbId > 0) {
      nav.push(MaterialPageRoute<void>(builder: (_) => TmdbDetailScreen(tmdbId: tmdbId, mediaType: 'tv')));
      return;
    }
  } else {
    Movie? m;
    if (tmdbId > 0) m = app.movies.where((x) => x.tmdbId == tmdbId).firstOrNull;
    if (m == null && t.isNotEmpty) {
      m = app.movies.where((x) => x.title.toLowerCase().trim() == t && (year <= 0 || x.year == year)).firstOrNull;
    }
    if (m != null) {
      final found = m;
      nav.push(MaterialPageRoute<void>(builder: (_) => MovieDetailScreen(movie: found)));
      return;
    }
    if (tmdbId > 0) {
      nav.push(MaterialPageRoute<void>(builder: (_) => TmdbDetailScreen(tmdbId: tmdbId, mediaType: 'movie')));
      return;
    }
  }
  CvToast.show(context, tr('Ce titre n\'est plus dans la bibliothèque'));
}

void _openEntry(BuildContext context, HistoryEntry e) => openProfileTitle(context,
    series: e.isEpisode, tmdbId: e.tmdbId, showKey: e.showKey, title: e.headline, year: e.year);

// ═══════════════════════════════════════════════════════════════════════════
// EN-TÊTE
// ═══════════════════════════════════════════════════════════════════════════

/// En-tête de profil : image d'ambiance (fond perso, sinon le dernier titre regardé)
/// assombrie vers le bas, avatar à anneau accent qui chevauche le bord, nom `headline`,
/// @pseudo + pastilles, courte présentation, actions.
class ProfileHero extends StatelessWidget {
  const ProfileHero({
    super.key,
    required this.name,
    required this.username,
    this.avatarUrl = '',
    this.coverUrl = '',
    this.subtitle = '',
    this.bio = '',
    this.admin = false,
    this.onAvatarTap,
    this.uploading = false,
    this.showBack = false,
    this.actions = const <Widget>[],
  });

  final String name, username;
  /// URL COMPLÈTES (déjà résolues par l'appelant).
  final String avatarUrl, coverUrl;
  /// Ligne discrète sous le pseudo (« Membre depuis mars 2026 · actif il y a 2 h »).
  final String subtitle;
  final String bio;
  final bool admin;
  /// Changer la photo (mon profil, hors TV) ; null = avatar non interactif.
  final VoidCallback? onAvatarTap;
  final bool uploading;
  final bool showBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final top = MediaQuery.paddingOf(context).top;
    final size = f.isTv ? 112.0 : (f.isTablet ? 104.0 : 88.0);
    final double coverH = f.isTv ? CvSpace.tvSafe.top + 196 : top + (f.isTablet ? 200 : 164);
    return LayoutBuilder(builder: (context, c) {
      final pad = CvPage.hPad(context, c.maxWidth, f.isPhone ? null : 1100);
      return Stack(children: [
        Positioned(left: 0, right: 0, top: 0, height: coverH, child: _cover(f, c.maxWidth)),
        Padding(
          padding: EdgeInsets.fromLTRB(pad, coverH - size * 0.62, pad, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              _avatar(context, f, size),
              const SizedBox(width: CvSpace.s4),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: CvSpace.s1),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(name.isEmpty ? '—' : name, maxLines: 2, overflow: TextOverflow.ellipsis, style: CvType.headline(f)),
                    const SizedBox(height: CvSpace.s1),
                    Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s1, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      if (username.isNotEmpty)
                        Text('@$username', style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
                      if (admin) const CvStatusPill('Admin', tone: CvTone.gold, icon: Icons.verified_rounded),
                    ]),
                  ]),
                ),
              ),
            ]),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: CvSpace.s3),
              Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(color: CvColors.text3)),
            ],
            if (bio.isNotEmpty) ...[
              const SizedBox(height: CvSpace.s2),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Text(bio, maxLines: 3, overflow: TextOverflow.ellipsis,
                    style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
              ),
            ],
            if (actions.isNotEmpty) ...[
              const SizedBox(height: CvSpace.s4),
              Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: actions),
            ],
          ]),
        ),
        if (showBack && !f.isTv)
          Positioned(
            top: top + CvSpace.s1,
            left: CvSpace.s1,
            child: CvIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: tr('Retour'),
              round: false,
              onImage: true,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ),
      ]);
    });
  }

  Widget _cover(CvFormat f, double width) {
    final Widget img = coverUrl.isEmpty
        ? const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [CvColors.accentSoft, CvColors.surface1, CvColors.goldSoft],
              ),
            ),
          )
        : CachedNetworkImage(
            imageUrl: coverUrl,
            fit: BoxFit.cover,
            alignment: const Alignment(0, -0.3),
            memCacheWidth: (width * 1.5).clamp(480, 1600).round(),
            fadeOutDuration: Duration.zero,
            placeholder: (_, __) => const ColoredBox(color: CvColors.surface1),
            errorWidget: (_, __, ___) => const ColoredBox(color: CvColors.surface1),
          );
    return RepaintBoundary(
      child: Stack(fit: StackFit.expand, children: [
        img,
        const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroTop)),
        const DecoratedBox(decoration: BoxDecoration(gradient: CvGradients.heroBottom)),
      ]),
    );
  }

  Widget _avatar(BuildContext context, CvFormat f, double size) {
    final initial = name.trim().isNotEmpty ? name.trim().characters.first.toUpperCase() : '?';
    Widget fallback() => Container(
          color: CvColors.accentSoft,
          alignment: Alignment.center,
          child: Text(initial, style: CvType.display(f).copyWith(color: CvColors.accent)),
        );
    final circle = Container(
      width: size + 10,
      height: size + 10,
      padding: const EdgeInsets.all(3),
      decoration: const BoxDecoration(shape: BoxShape.circle, color: CvColors.accent, boxShadow: CvShadows.e2),
      child: Container(
        padding: const EdgeInsets.all(2),
        decoration: const BoxDecoration(shape: BoxShape.circle, color: CvColors.bg),
        child: ClipOval(
          child: avatarUrl.isEmpty
              ? fallback()
              : CachedNetworkImage(
                  imageUrl: avatarUrl,
                  fit: BoxFit.cover,
                  memCacheWidth: decodeCap(context, size),
                  placeholder: (_, __) => fallback(),
                  errorWidget: (_, __, ___) => fallback()),
        ),
      ),
    );
    final Widget stack = Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
      circle,
      if (uploading)
        const SizedBox.square(
            dimension: CvSizes.iconXl, child: CircularProgressIndicator(strokeWidth: 3, color: CvColors.text1)),
      if (onAvatarTap != null)
        Positioned(
          right: 2,
          bottom: 2,
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: CvColors.surface2,
              shape: BoxShape.circle,
              border: Border.all(color: CvColors.bg, width: 2),
            ),
            child: const Icon(Icons.photo_camera_rounded, size: CvSizes.iconSm, color: CvColors.text1),
          ),
        ),
    ]);
    if (onAvatarTap == null) return stack;
    return CvFocusable(
      onTap: uploading ? null : onAvatarTap,
      radius: size,
      focusScale: CvFocusStyle.controlScaleFor(context),
      semanticLabel: tr('Changer la photo de profil'),
      child: stack,
    );
  }
}

/// Ligne discrète de l'en-tête : « Membre depuis mars 2026 · actif il y a 2 h ».
String profileSubtitle(ProfileBundle? b) {
  if (b == null) return '';
  final parts = <String>[];
  if (b.createdAt > 0) parts.add(tr('Membre depuis {date}', {'date': cvMonthYear(cvFromEpoch(b.createdAt))}));
  if (b.lastActivityAt > 0) parts.add(tr('Actif {ago}', {'ago': cvAgo(b.lastActivityAt)}));
  return parts.join(' · ');
}

/// Image d'ambiance de l'en-tête (URL complète) : fond perso, sinon dernier titre regardé.
String profileCoverUrl(Api? api, ProfileBundle? b) {
  if (api == null || b == null) return '';
  if (b.coverPath.isNotEmpty) return api.fullUrl(b.coverPath);
  final p = b.ambientBackdrop;
  return p.isEmpty ? '' : api.imageUrl(p, size: 'w1280');
}

// ═══════════════════════════════════════════════════════════════════════════
// CHIFFRES CLÉS
// ═══════════════════════════════════════════════════════════════════════════

/// Bandeau chiffré : Films · Épisodes · Séries · Heures (un seul panneau, filets entre les
/// colonnes), puis les faits marquants (série d'affilée, dernière activité, note…).
class ProfileStatsStrip extends StatelessWidget {
  const ProfileStatsStrip({super.key, required this.bundle});

  /// null = chargement (squelette).
  final ProfileBundle? bundle;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final b = bundle;
    if (b == null) return CvSkeleton(height: f.isTv ? 92 : 76, radius: CvRadius.lg);
    final items = <(String, String)>[
      ('${b.moviesCount}', trn(b.moviesCount, 'Film', 'Films')),
      ('${b.episodesCount}', trn(b.episodesCount, 'Épisode', 'Épisodes')),
      ('${b.seriesCount}', trn(b.seriesCount, 'Série', 'Séries')),
      (cvHoursLabel(b.totalHours), tr('Visionnage')),
    ];
    final facts = <(IconData, String)>[
      if (b.streakDays >= 2) (Icons.local_fire_department_outlined, tr('{n} jours d\'affilée', {'n': b.streakDays})),
      if (b.currentSeries != null)
        (Icons.play_circle_outline_rounded, tr('En cours : {title}', {'title': b.currentSeries!.title})),
      if (b.seriesInProgress > 1) (Icons.video_library_outlined, tr('{n} séries en cours', {'n': b.seriesInProgress})),
      if (b.avgRating > 0)
        (Icons.star_outline_rounded, tr('Note moyenne {r} / 5', {'r': CvLang.isEn ? b.avgRating.toStringAsFixed(1) : b.avgRating.toStringAsFixed(1).replaceAll('.', ',')})),
      if (b.markedHours > 0 && b.watchedHoursReal > 0)
        (Icons.timer_outlined, tr('{watched} regardées · {marked} marquées vues', {'watched': cvHoursLabel(b.watchedHoursReal), 'marked': cvHoursLabel(b.markedHours)})),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: EdgeInsets.symmetric(vertical: f.isTv ? CvSpace.s4 : CvSpace.s3),
        decoration: CvDecorations.solid(color: CvColors.surface1, radius: CvRadius.lg),
        child: IntrinsicHeight(
          child: Row(children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) const VerticalDivider(width: 1, thickness: 1, color: CvColors.stroke1),
              Expanded(
                child: Semantics(
                  label: '${items[i].$1} ${items[i].$2}',
                  excludeSemantics: true,
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(items[i].$1,
                          maxLines: 1,
                          style: CvType.titleLg(f).copyWith(fontFeatures: CvType.tabular)),
                    ),
                    const SizedBox(height: 2),
                    Text(items[i].$2,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: CvType.caption(f).copyWith(color: CvColors.text2)),
                  ]),
                ),
              ),
            ],
          ]),
        ),
      ),
      if (facts.isNotEmpty) ...[
        const SizedBox(height: CvSpace.s3),
        Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
          for (final x in facts) _Fact(icon: x.$1, text: x.$2),
        ]),
      ],
    ]);
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: CvSpace.s3, vertical: CvSpace.s1 + 2),
      decoration: const BoxDecoration(color: CvColors.surface2, borderRadius: CvRadius.brPill),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: CvSizes.iconSm, color: CvColors.text2),
        const SizedBox(width: CvSpace.s1 + 2),
        Flexible(
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: CvType.caption(f).copyWith(color: CvColors.text1)),
        ),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// HISTORIQUE DATÉ
// ═══════════════════════════════════════════════════════════════════════════

/// Lignes à afficher : en-têtes de JOUR (DateTime) et entrées (HistoryEntry), dans l'ordre.
List<Object> historyRows(List<HistoryEntry> items) {
  final out = <Object>[];
  DateTime? day;
  for (final e in items) {
    final d = cvDayOf(e.when);
    if (day == null || d != day) {
      day = d;
      out.add(d);
    }
    out.add(e);
  }
  return out;
}

/// En-tête de jour : « Aujourd'hui · 3 titres · 2 h 10 ».
class HistoryDayHeader extends StatelessWidget {
  const HistoryDayHeader({super.key, required this.day, required this.entries, this.first = false});

  final DateTime day;
  /// Entrées de CE jour (compteur et durée cumulée).
  final List<HistoryEntry> entries;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    var secs = 0;
    for (final e in entries) {
      if (!e.manual) secs += e.duration;
    }
    final meta = [cvPlural(entries.length, 'titre'), if (secs >= 60) cvSecondsLabel(secs)].join(' · ');
    return Padding(
      padding: EdgeInsets.only(top: first ? CvSpace.s1 : CvSpace.s5, bottom: CvSpace.s2),
      child: Semantics(
        header: true,
        child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
          Text(cvDayLabel(day), style: CvType.title(f)),
          const SizedBox(width: CvSpace.s2),
          Flexible(
            child: Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: CvType.caption(f).copyWith(color: CvColors.text3, fontFeatures: CvType.tabular)),
          ),
        ]),
      ),
    );
  }
}

/// Une ligne d'historique : vignette 16:9 (image de l'épisode, sinon fond du film),
/// titre, « S1 · É3 — Titre de l'épisode » ou « Film · 2025 · 2 h 06 », pastilles
/// « Vu 4 fois » / « Marqué vu », heure à droite. Focalisable → fiche du titre.
class HistoryRow extends StatelessWidget {
  const HistoryRow({super.key, required this.entry, this.showDate = false, this.autofocus = false});

  final HistoryEntry entry;
  /// Date complète au lieu de l'heure seule (listes non groupées par jour).
  final bool showDate;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final api = context.read<AppState>().api;
    final e = entry;
    final w = f.isTv ? 160.0 : (f.isTablet ? 136.0 : 112.0);
    final h = w * 9 / 16;
    final when = e.when;
    final time = showDate ? '${cvShortDate(when)} · ${cvClock(when)}' : cvClock(when);
    final sub = e.isEpisode
        ? e.episodeLine
        : [
            tr('Film'),
            if (e.year > 0) '${e.year}',
            if (e.duration > 0) cvSecondsLabel(e.duration),
          ].join(' · ');
    final pills = <Widget>[
      if (e.times > 1) CvStatusPill(tr('Vu {n} fois', {'n': e.times}), tone: CvTone.gold, icon: Icons.replay_rounded),
      if (e.manual) CvStatusPill(tr('Marqué vu'), tone: CvTone.neutral, icon: Icons.check_rounded),
    ];
    final semantics = [
      e.headline,
      if (sub.isNotEmpty) sub,
      e.manual
          ? tr('marqué vu {day} à {time}', {'day': cvDayLabel(when).toLowerCase(), 'time': cvClock(when)})
          : tr('vu {day} à {time}', {'day': cvDayLabel(when).toLowerCase(), 'time': cvClock(when)}),
      if (e.times > 1) tr('vu {n} fois', {'n': e.times}),
    ].join(', ');
    return Semantics(
      label: semantics,
      excludeSemantics: true,
      child: CvListRow(
        autofocus: autofocus,
        radius: CvRadius.md,
        height: h + CvSpace.s4,
        padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s2),
        onTap: () => _openEntry(context, e),
        leading: ClipRRect(
          borderRadius: CvRadius.brSm,
          child: SizedBox(width: w, height: h, child: _thumb(context, api, e, w, h)),
        ),
        title: e.headline,
        titleWidget: Text(e.headline, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: CvType.body(f).copyWith(fontWeight: FontWeight.w600, height: 1.25)),
        subtitleWidget: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          if (sub.isNotEmpty)
            Text(sub, maxLines: f.isPhone ? 2 : 1, overflow: TextOverflow.ellipsis,
                style: CvType.caption(f).copyWith(color: CvColors.text2)),
          if (pills.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s1 + 2),
            Wrap(spacing: CvSpace.s1 + 2, runSpacing: CvSpace.s1, children: pills),
          ],
        ]),
        meta: time,
      ),
    );
  }

  static Widget _thumb(BuildContext context, Api? api, HistoryEntry e, double w, double h) {
    final land = e.landscapePath;
    if (api != null && land.isNotEmpty) {
      return CvNetworkArt(url: api.imageUrl(land, size: 'w300'), title: e.headline, logicalWidth: w, maxCap: 600);
    }
    if (api != null && e.posterPath.isNotEmpty) {
      // Pas d'image paysage : l'affiche, centrée sur la surface.
      return ColoredBox(
        color: CvColors.surface2,
        child: Center(
          child: SizedBox(
            width: h * 2 / 3,
            height: h,
            child: CvNetworkArt(url: api.imageUrl(e.posterPath, size: 'w185'), title: e.headline, logicalWidth: h * 2 / 3),
          ),
        ),
      );
    }
    return CvArtFallback(title: e.headline, icon: e.isEpisode ? Icons.live_tv_outlined : Icons.movie_outlined);
  }
}

/// Historique groupé par jour (colonne simple, pour un aperçu borné).
class HistoryPreview extends StatelessWidget {
  const HistoryPreview({super.key, required this.entries, this.autofocusFirst = false});

  final List<HistoryEntry> entries;
  /// TV : la première ligne prend le focus (page poussée sans autre élément focalisable).
  final bool autofocusFirst;

  @override
  Widget build(BuildContext context) {
    final rows = historyRows(entries);
    final children = <Widget>[];
    var first = autofocusFirst;
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      if (r is DateTime) {
        children.add(HistoryDayHeader(
          day: r,
          first: i == 0,
          entries: entries.where((e) => cvDayOf(e.when) == r).toList(),
        ));
      } else if (r is HistoryEntry) {
        children.add(HistoryRow(entry: r, autofocus: first));
        first = false;
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }
}

/// TV : ↑/↓ déplacent d'abord le focus ; quand plus rien n'est focalisable dans cette
/// direction (genres, textes), la page défile de 60 % d'écran au lieu de rester bloquée.
class ProfileDpadScroll extends StatefulWidget {
  const ProfileDpadScroll({super.key, required this.builder});

  final Widget Function(ScrollController controller) builder;

  @override
  State<ProfileDpadScroll> createState() => _ProfileDpadScrollState();
}

class _ProfileDpadScrollState extends State<ProfileDpadScroll> {
  final ScrollController _c = ScrollController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final down = k == LogicalKeyboardKey.arrowDown;
    if (!down && k != LogicalKeyboardKey.arrowUp) return KeyEventResult.ignored;
    final p = FocusManager.instance.primaryFocus;
    if (p != null && p.focusInDirection(down ? TraversalDirection.down : TraversalDirection.up)) {
      return KeyEventResult.handled;
    }
    if (!_c.hasClients) return KeyEventResult.ignored;
    final pos = _c.position;
    final to = (pos.pixels + (down ? 1 : -1) * pos.viewportDimension * 0.6).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if ((to - pos.pixels).abs() < 1) return KeyEventResult.ignored;
    final d = CvMotion.of(context, CvMotion.slow);
    if (d == Duration.zero) {
      _c.jumpTo(to);
    } else {
      _c.animateTo(to, duration: d, curve: CvMotion.inOut);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKey, child: widget.builder(_c));
}

// ═══════════════════════════════════════════════════════════════════════════
// FILMS VUS (dédoublonnés, ×N)
// ═══════════════════════════════════════════════════════════════════════════

/// Affiche d'un film vu : badge « ×4 » (or) s'il a été vu plusieurs fois, titre et
/// dernière date dessous.
class WatchedPosterTile extends StatelessWidget {
  const WatchedPosterTile({super.key, required this.movie, required this.width});

  final WatchedTitle movie;
  final double width;

  static double extent(BuildContext context, double width) {
    final f = CvTokens.of(context).format;
    return width * 1.5 + CvSpace.s2 + 2 * cvLineHeight(context, CvType.caption(f));
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final api = context.read<AppState>().api;
    final m = movie;
    final r = CvRadius.card(f);
    final inset = f.isTv ? CvSpace.s2 : CvSpace.s1 + 2;
    final url = (api != null && m.posterPath.isNotEmpty) ? api.imageUrl(m.posterPath, size: cvPosterSize(context)) : '';
    final when = m.lastWatchedAt > 0 ? tr('Vu {ago}', {'ago': cvAgo(m.lastWatchedAt)}) : (m.year > 0 ? '${m.year}' : '');
    return SizedBox(
      width: width,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          width: width,
          height: width * 1.5,
          child: CvFocusable(
            radius: r,
            semanticLabel: [m.title, if (m.times > 1) tr('vu {n} fois', {'n': m.times}), if (when.isNotEmpty) when].join(', '),
            onTap: () => openProfileTitle(context, series: false, tmdbId: m.tmdbId, title: m.title, year: m.year),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(r),
              child: Stack(fit: StackFit.expand, children: [
                const ColoredBox(color: CvColors.surface2),
                CvNetworkArt(url: url, title: m.title, logicalWidth: width, maxCap: 800),
                if (m.times > 1)
                  Positioned(
                    top: inset,
                    left: inset,
                    child: CvBadge(kind: CvBadgeKind.top, label: '×${m.times}', onImage: true),
                  ),
              ]),
            ),
          ),
        ),
        const SizedBox(height: CvSpace.s2),
        Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: CvType.caption(f).copyWith(fontWeight: FontWeight.w600, color: CvColors.text1)),
        Text(when, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: CvType.caption(f).copyWith(color: CvColors.text3)),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SÉRIES (progression)
// ═══════════════════════════════════════════════════════════════════════════

/// Une série suivie : affiche, nom, « 12 / 125 épisodes · 10 % », jauge, dernier épisode.
class SeriesProgressTile extends StatelessWidget {
  const SeriesProgressTile({super.key, required this.series});

  final SeriesProgress series;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final api = context.read<AppState>().api;
    final s = series;
    final pw = f.isTv ? 64.0 : 52.0;
    final count = s.total > 0
        ? tr('{watched} / {total} épisodes · {status}', {
            'watched': s.watched,
            'total': s.total,
            'status': s.finished ? tr('terminée') : '${(s.ratio * 100).round()} %',
          })
        : cvPlural(s.watched, 'épisode vu', 'épisodes vus');
    final last = [
      if (s.hasLast)
        s.lastTitle.isNotEmpty
            ? tr('Dernier : {code} — {title}', {'code': s.lastCode, 'title': s.lastTitle})
            : tr('Dernier : {code}', {'code': s.lastCode}),
      if (s.lastAt > 0) cvAgo(s.lastAt),
    ].join(' · ');
    return CvListRow(
      radius: CvRadius.md,
      height: pw * 1.5 + CvSpace.s4,
      padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2, vertical: CvSpace.s2),
      onTap: () => openProfileTitle(context, series: true, tmdbId: s.tmdbId, showKey: s.showKey, title: s.title),
      leading: ClipRRect(
        borderRadius: CvRadius.brSm,
        child: SizedBox(
          width: pw,
          height: pw * 1.5,
          child: CvNetworkArt(
            url: (api != null && s.posterPath.isNotEmpty) ? api.imageUrl(s.posterPath, size: 'w185') : '',
            title: s.title,
            logicalWidth: pw,
            fallbackIcon: Icons.live_tv_outlined, // vignette trop petite pour un titre lisible
          ),
        ),
      ),
      title: s.title,
      subtitleWidget: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(count, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: CvType.caption(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular)),
        if (s.total > 0) ...[
          const SizedBox(height: CvSpace.s1 + 2),
          CvMeter(value: s.ratio, height: 4, color: s.finished ? CvColors.watched : CvColors.accent),
        ],
        if (last.isNotEmpty) ...[
          const SizedBox(height: CvSpace.s1 + 2),
          Text(last, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: CvType.caption(f).copyWith(color: CvColors.text3)),
        ],
      ]),
    );
  }
}

/// Séries en liste (téléphone) ou en 2 colonnes (tablette, TV). Les plus récentes d'abord.
class SeriesProgressGrid extends StatelessWidget {
  const SeriesProgressGrid({super.key, required this.series});

  final List<SeriesProgress> series;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final list = [...series]..sort((a, b) => b.lastAt.compareTo(a.lastAt));
    if (f.isPhone) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final s in list) SeriesProgressTile(series: s),
      ]);
    }
    return LayoutBuilder(builder: (context, c) {
      final gap = CvSpace.cardGap(f);
      final w = (c.maxWidth - gap) / 2;
      return Wrap(spacing: gap, runSpacing: CvSpace.s1, children: [
        for (final s in list) SizedBox(width: w, child: SeriesProgressTile(series: s)),
      ]);
    });
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// GENRES
// ═══════════════════════════════════════════════════════════════════════════

/// Genres favoris : barres proportionnelles au premier (6 au plus).
class ProfileGenres extends StatelessWidget {
  const ProfileGenres({super.key, required this.genres});

  final List<(String, int)> genres;

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final top = genres.take(6).toList();
    final max = top.isEmpty ? 1 : top.map((g) => g.$2).reduce((a, b) => a > b ? a : b);
    final total = genres.fold<int>(0, (s, g) => s + g.$2);
    return CvGroupCard(
      margin: EdgeInsets.zero,
      padding: EdgeInsets.all(CvSpace.padInner(f)),
      children: [
        for (var i = 0; i < top.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: CvSpace.s2),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text(top[i].$1, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600)),
                ),
                Text(total > 0 ? '${(top[i].$2 * 100 / total).round()} %' : '${top[i].$2}',
                    style: CvType.caption(f).copyWith(color: CvColors.text2, fontFeatures: CvType.tabular)),
              ]),
              const SizedBox(height: CvSpace.s2),
              CvMeter(value: max > 0 ? top[i].$2 / max : 0, color: i == 0 ? CvColors.gold : CvColors.accent),
            ]),
          ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SECTIONS D'ACTIVITÉ (profil complet)
// ═══════════════════════════════════════════════════════════════════════════

/// Slivers d'activité d'un profil : historique récent (+ « Tout l'historique »), séries,
/// films vus (rangée d'affiches ×N), genres. [pad] = marge de lecture (bornée).
List<Widget> profileActivitySlivers(
  BuildContext context, {
  required ProfileBundle? bundle,
  required bool loading,
  required bool failed,
  required VoidCallback onRetry,
  required double pad,
  required double width,
  int? uid,
  String name = '',
  int historyPreview = 8,
  bool autofocusFirst = false,
}) {
  EdgeInsets inner([double top = 0]) => EdgeInsets.fromLTRB(pad, top, pad, 0);
  final b = bundle;
  if (b == null) {
    if (loading) {
      return [
        SliverPadding(
          padding: inner(CvSpace.s6),
          sliver: const SliverToBoxAdapter(child: CvSkeletonList(rows: 5, leading: 112)),
        ),
      ];
    }
    if (failed) {
      return [
        SliverPadding(
          padding: inner(CvSpace.s6),
          sliver: SliverToBoxAdapter(
            child: CvError(message: tr('L\'activité de ce profil ne répond pas pour le moment.'), onRetry: onRetry),
          ),
        ),
      ];
    }
    return const [];
  }
  final empty = b.recent.isEmpty && b.topMovies.isEmpty && b.topSeries.isEmpty;
  if (empty) {
    return [
      SliverPadding(
        padding: inner(CvSpace.s6),
        sliver: SliverToBoxAdapter(
          child: CvEmpty(
            icon: Icons.history_rounded,
            title: tr('Aucun visionnage pour l\'instant'),
            message: uid == null
                ? tr('Tes films et épisodes apparaîtront ici, datés, dès ta première séance.')
                : tr('Les films et épisodes de {name} apparaîtront ici.', {'name': name.isEmpty ? tr('ce membre') : name}),
          ),
        ),
      ),
    ];
  }
  void openHistory([String kind = 'all']) => Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => HistoryScreen(uid: uid, name: name, initialKind: kind)));
  // Rangée d'affiches alignée sur la largeur de lecture des autres sections.
  final railInset = math.max(0.0, pad - CvSpace.gutterFor(MediaQuery.sizeOf(context).width,
      isTv: CvTokens.of(context).format.isTv));
  final m = CvCardMetrics.of(context, width: width - 2 * railInset);
  final recent = b.recent.take(historyPreview).toList();
  return [
    if (recent.isNotEmpty) ...[
      SliverPadding(
        padding: inner(),
        sliver: SliverToBoxAdapter(
          child: CvSectionTitle(
            tr('Historique'),
            subtitle: b.legacy ? tr('Derniers visionnages') : tr('Quel titre, quel jour, à quelle heure'),
            actionLabel: tr('Tout voir'),
            onAction: openHistory,
          ),
        ),
      ),
      SliverPadding(
        padding: inner(),
        sliver: SliverToBoxAdapter(child: HistoryPreview(entries: recent, autofocusFirst: autofocusFirst)),
      ),
    ],
    if (b.topSeries.isNotEmpty) ...[
      SliverPadding(
        padding: inner(),
        sliver: SliverToBoxAdapter(
          child: CvSectionTitle(tr('Séries'), subtitle: cvPlural(b.topSeries.length, tr('série suivie'), tr('séries suivies'))),
        ),
      ),
      SliverPadding(padding: inner(), sliver: SliverToBoxAdapter(child: SeriesProgressGrid(series: b.topSeries))),
    ],
    if (b.topMovies.isNotEmpty)
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: railInset),
        sliver: SliverToBoxAdapter(
          child: CvRow(
            title: tr('Films vus'),
            count: '${b.topMovies.length}',
            metrics: m,
            itemCount: b.topMovies.length,
            itemWidth: m.poster,
            itemHeight: WatchedPosterTile.extent(context, m.poster),
            onSeeAll: () => openHistory('movie'),
            seeAllLabel: tr('Tout l\'historique des films'),
            seeAllHeight: m.posterHeight,
            itemBuilder: (ctx, i) => WatchedPosterTile(movie: b.topMovies[i], width: m.poster),
          ),
        ),
      ),
    if (b.topGenres.isNotEmpty) ...[
      SliverPadding(
        padding: inner(),
        sliver: SliverToBoxAdapter(child: CvSectionTitle(tr('Genres favoris'))),
      ),
      SliverPadding(padding: inner(), sliver: SliverToBoxAdapter(child: ProfileGenres(genres: b.topGenres))),
    ],
  ];
}

// ═══════════════════════════════════════════════════════════════════════════
// FICHE D'UN MEMBRE (Communauté)
// ═══════════════════════════════════════════════════════════════════════════

/// Profil plein écran d'un membre du foyer : en-tête, chiffres, historique daté, séries,
/// films vus (×N), genres. Se recharge si l'historique change (marquage, fin de lecture).
class MemberProfileScreen extends StatefulWidget {
  const MemberProfileScreen({super.key, required this.userId, this.seed = const <String, dynamic>{}});

  final int userId;
  /// Fiche déjà connue (liste des membres) : nom et avatar tout de suite.
  final Map<String, dynamic> seed;

  @override
  State<MemberProfileScreen> createState() => _MemberProfileScreenState();
}

class _MemberProfileScreenState extends State<MemberProfileScreen> {
  ProfileBundle? _b;
  bool _loading = true, _failed = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
    WatchHistory.revision.addListener(_load);
  }

  @override
  void dispose() {
    WatchHistory.revision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    final seq = ++_seq;
    setState(() { _loading = true; _failed = false; });
    final b = await ProfileRepo.load(api, uid: widget.userId);
    if (!mounted || seq != _seq) return;
    setState(() { _b = b ?? _b; _failed = b == null; _loading = false; });
  }

  String _seedStr(String k) {
    final v = widget.seed[k];
    return (v == null || '$v' == 'null') ? '' : '$v'.trim();
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final api = context.read<AppState>().api;
    final b = _b;
    final name = (b?.displayName.isNotEmpty ?? false)
        ? b!.displayName
        : (_seedStr('display_name').isNotEmpty ? _seedStr('display_name') : _seedStr('username'));
    final username = (b?.username.isNotEmpty ?? false) ? b!.username : _seedStr('username');
    final avatar = (b?.avatarPath.isNotEmpty ?? false) ? b!.avatarPath : _seedStr('avatar_url');
    final bio = (b?.bio.isNotEmpty ?? false) ? b!.bio : _seedStr('bio');
    return Scaffold(
      backgroundColor: CvColors.bg,
      body: LayoutBuilder(builder: (context, c) {
        final pad = CvPage.hPad(context, c.maxWidth, f.isPhone ? null : 1100);
        Widget scroll([ScrollController? sc]) => CustomScrollView(controller: sc, slivers: [
          SliverToBoxAdapter(
            child: ProfileHero(
              name: name,
              username: username,
              avatarUrl: api == null || avatar.isEmpty ? '' : api.fullUrl(avatar),
              coverUrl: profileCoverUrl(api, b),
              subtitle: profileSubtitle(b),
              bio: bio,
              showBack: true,
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, CvSpace.s5, pad, 0),
            sliver: SliverToBoxAdapter(
              child: (_failed && b == null) ? const SizedBox.shrink() : ProfileStatsStrip(bundle: b),
            ),
          ),
          ...profileActivitySlivers(
            context,
            bundle: b,
            loading: _loading,
            failed: _failed,
            onRetry: _load,
            pad: pad,
            width: c.maxWidth,
            uid: widget.userId,
            name: name,
            autofocusFirst: f.isTv,
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: MediaQuery.paddingOf(context).bottom + (f.isTv ? CvSpace.tvSafe.bottom : CvSpace.s12)),
          ),
        ]);
        if (f.isTv) return FocusTraversalGroup(child: ProfileDpadScroll(builder: scroll));
        return RefreshIndicator(
          color: CvColors.accent,
          backgroundColor: CvColors.surface2,
          onRefresh: _load,
          child: scroll(),
        );
      }),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// HISTORIQUE COMPLET
// ═══════════════════════════════════════════════════════════════════════════

/// Tout l'historique d'un compte, groupé par jour, filtre Tout / Films / Épisodes, pages
/// successives (60 lignes) chargées en arrivant en bas — au doigt comme au D-pad.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, this.uid, this.name = '', this.initialKind = 'all'});

  /// null = mon historique.
  final int? uid;
  final String name;
  /// all | movie | episode
  final String initialKind;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  late String _kind = widget.initialKind;
  final List<HistoryEntry> _items = [];
  int? _next;
  bool _loading = true, _more = false, _failed = false, _legacy = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _reload();
    WatchHistory.revision.addListener(_reload);
  }

  @override
  void dispose() {
    WatchHistory.revision.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    final seq = ++_seq;
    setState(() { _loading = true; _failed = false; });
    final p = await ProfileRepo.history(api, uid: widget.uid, kind: _kind);
    if (!mounted || seq != _seq) return;
    setState(() {
      _loading = false;
      _failed = p == null;
      _items
        ..clear()
        ..addAll(p?.items ?? const []);
      _next = p?.nextBefore;
      _legacy = p?.legacy ?? false;
    });
  }

  Future<void> _loadMore() async {
    final api = context.read<AppState>().api;
    final before = _next;
    if (api == null || before == null || _more || _loading) return;
    final seq = _seq;
    setState(() => _more = true);
    final p = await ProfileRepo.history(api, uid: widget.uid, kind: _kind, before: before);
    if (!mounted || seq != _seq) return;
    setState(() {
      _more = false;
      if (p == null) return; // réseau KO : on réessaiera au prochain passage en bas
      final seen = _items.map((e) => '${e.id}:${e.watchedAt}:${e.titleKey}').toSet();
      _items.addAll(p.items.where((e) => seen.add('${e.id}:${e.watchedAt}:${e.titleKey}')));
      _next = (p.nextBefore != null && p.nextBefore != before) ? p.nextBefore : null;
    });
  }

  void _setKind(String k) {
    if (k == _kind) return;
    setState(() => _kind = k);
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final rows = historyRows(_items);
    final byDay = <DateTime, List<HistoryEntry>>{};
    for (final e in _items) {
      (byDay[cvDayOf(e.when)] ??= <HistoryEntry>[]).add(e);
    }
    final title = widget.uid == null
        ? tr('Mon historique')
        : (widget.name.isEmpty ? tr('Historique') : tr('Historique de {name}', {'name': widget.name}));
    return CvPage(
      title: title,
      subtitle: _loading || _items.isEmpty ? null : cvPlural(_items.length, 'titre'),
      maxWidth: 900,
      onRefresh: _reload,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: CvSpace.s3),
            child: CvSegmented<String>(
              segments: [
                CvSegment('all', tr('Tout')),
                CvSegment('movie', tr('Films'), icon: Icons.movie_outlined),
                CvSegment('episode', tr('Épisodes'), icon: Icons.live_tv_outlined),
              ],
              selected: _kind,
              autofocusSelected: f.isTv,
              onChanged: _setKind,
            ),
          ),
        ),
        if (_loading)
          const SliverToBoxAdapter(child: CvSkeletonList(rows: 8, leading: 112))
        else if (_failed)
          SliverToBoxAdapter(child: CvError(message: tr('L\'historique ne répond pas pour le moment.'), onRetry: _reload))
        else if (_items.isEmpty)
          SliverToBoxAdapter(
            child: CvEmpty(
              icon: Icons.history_rounded,
              title: _kind == 'movie'
                  ? tr('Aucun film dans l\'historique')
                  : (_kind == 'episode' ? tr('Aucun épisode dans l\'historique') : tr('Historique vide')),
              message: tr('Chaque visionnage terminé, et chaque « Marquer comme vu », apparaît ici avec sa date.'),
            ),
          )
        else ...[
          SliverList.builder(
            itemCount: rows.length,
            itemBuilder: (ctx, i) {
              // Bas de liste en vue (doigt OU focus D-pad) → page suivante.
              if (i >= rows.length - 6 && _next != null && !_more) {
                WidgetsBinding.instance.addPostFrameCallback((_) => _loadMore());
              }
              final r = rows[i];
              if (r is DateTime) {
                return HistoryDayHeader(day: r, first: i == 0, entries: byDay[r] ?? const []);
              }
              return HistoryRow(entry: r as HistoryEntry);
            },
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: CvSpace.s6),
              child: Center(
                child: _more
                    ? const SizedBox.square(
                        dimension: CvSizes.iconXl,
                        child: CircularProgressIndicator(strokeWidth: 3, color: CvColors.accent))
                    : Text(
                        _legacy
                            ? tr('Derniers visionnages seulement : l\'historique complet arrive avec la mise à jour du serveur.')
                            : (_next == null ? tr('Début de l\'historique') : ''),
                        textAlign: TextAlign.center,
                        style: CvType.caption(f).copyWith(color: CvColors.text3),
                      ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
