import 'package:flutter/material.dart';

import 'i18n.dart';
import 'theme.dart';

/// Le héros et les titres partagent un seul défilement natif. La liste construit
/// uniquement les lignes proches de l'écran, même pour les longues compilations.
class MusicAlbumView extends StatelessWidget {
  const MusicAlbumView({
    super.key,
    required this.title,
    required this.artist,
    required this.art,
    required this.background,
    required this.actions,
    required this.onArtist,
    required this.itemCount,
    required this.itemBuilder,
    this.subtitle = '',
    this.bottomInset = 24,
    this.loading = false,
  });
  final String title, artist, subtitle;
  final Widget art, background, actions;
  final VoidCallback onArtist;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double bottomInset;
  final bool loading;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 650;
      final textScale = MediaQuery.textScalerOf(context).scale(1);
      final coverHeight = wide
          ? 272.0
          : (box.maxHeight * .47).clamp(190.0, 300.0);
      final info = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            tr('ALBUM'),
            style: TextStyle(
              color: CvColors.text2,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 2,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            title,
            style: TextStyle(
              color: CvColors.text1,
              fontSize: wide ? 34 : 27,
              fontWeight: FontWeight.w800,
              height: 1.08,
            ),
          ),
          if (artist.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: TextButton(
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  alignment: Alignment.centerLeft,
                  minimumSize: const Size(48, 40),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: onArtist,
                child: Text(
                  artist,
                  style: const TextStyle(
                    color: CvColors.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          if (subtitle.isNotEmpty)
            Text(
              subtitle,
              style: const TextStyle(color: CvColors.text2, fontSize: 13),
            ),
          const SizedBox(height: 14),
          actions,
        ],
      );
      return CustomScrollView(
        key: const PageStorageKey('native-album-scroll'),
        slivers: [
          SliverToBoxAdapter(
            child: Stack(
              children: [
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Opacity(opacity: .22, child: background),
                  ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          CvColors.bg.withValues(alpha: .40),
                          CvColors.bg,
                        ],
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                  child: wide && textScale < 1.6
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            SizedBox(
                              width: box.maxWidth * .43,
                              height: coverHeight,
                              child: art,
                            ),
                            const SizedBox(width: 24),
                            Expanded(child: info),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              height: coverHeight,
                              width: double.infinity,
                              child: art,
                            ),
                            const SizedBox(height: 16),
                            info,
                          ],
                        ),
                ),
              ],
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('Dans cet album'),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: CvColors.text1,
                      ),
                    ),
                  ),
                  if (!loading)
                    Text(
                      '$itemCount',
                      style: const TextStyle(
                        fontSize: 13,
                        color: CvColors.text3,
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (loading)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: Center(child: CircularProgressIndicator()),
              ),
            )
          else if (itemCount == 0)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(tr('Aucun titre disponible dans cet album.')),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              sliver: SliverList.builder(
                itemCount: itemCount,
                itemBuilder: itemBuilder,
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
        ],
      );
    },
  );
}
