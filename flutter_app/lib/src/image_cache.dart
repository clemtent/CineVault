// flutter_cache_manager (dépendance directe du pubspec, même version que celle de
// cached_network_image) : on l'utilise pour dimensionner le cache DISQUE des images.
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api.dart';

/// CACHE DISQUE des images de l'app.
///
/// Avant : TOUTES les images (≈ 85 `CachedNetworkImage`) passaient par le
/// DefaultCacheManager = 200 objets max, clé = URL complète (hôte compris). Les ~150
/// vignettes `/api/frame` préchargées à chaque lecture occupaient l'essentiel des
/// places → le lendemain, affiches et fonds étaient re-téléchargés ; et passer du LAN
/// à l'URL publique invalidait TOUT le cache.
///
/// Maintenant :
///  - affiches / fonds / logos / acteurs → [cvImages] (6000 objets, 60 jours) ;
///  - vignettes de lecture `/api/frame` → [cvFrames] (400 objets, 3 jours), séparé :
///    elles ne chassent plus jamais les affiches ;
///  - clé SANS hôte ni jeton (`Api.cacheKeyFor`) : LAN ⇄ public ⇄ reconnexion = même cache.
///
/// Installé comme gestionnaire PAR DÉFAUT de cached_network_image dans main() : les
/// écrans n'ont rien à changer (un `cacheManager:` explicite reste prioritaire).
class CvImageCacheManager extends CacheManager with ImageCacheManager {
  CvImageCacheManager._(super.config, {this.frames});

  /// Gestionnaire séparé vers lequel on aiguille les vignettes `/api/frame`.
  final CvImageCacheManager? frames;

  static bool _isFrame(String url) => url.contains('/api/frame?');

  @override
  Stream<FileResponse> getImageFile(String url, {
    String? key, Map<String, String>? headers, bool withProgress = false,
    int? maxHeight, int? maxWidth,
  }) {
    final f = frames;
    if (f != null && _isFrame(url)) {
      return f.getImageFile(url, key: key, headers: headers, withProgress: withProgress,
          maxHeight: maxHeight, maxWidth: maxWidth);
    }
    return super.getImageFile(url, key: key ?? Api.cacheKeyFor(url), headers: headers,
        withProgress: withProgress, maxHeight: maxHeight, maxWidth: maxWidth);
  }

  @override
  Stream<FileResponse> getFileStream(String url, {
    String? key, Map<String, String>? headers, bool withProgress = false,
  }) {
    final f = frames;
    if (f != null && _isFrame(url)) {
      return f.getFileStream(url, key: key, headers: headers, withProgress: withProgress);
    }
    return super.getFileStream(url, key: key ?? Api.cacheKeyFor(url), headers: headers,
        withProgress: withProgress);
  }

  @override
  Future<void> removeFile(String key) {
    // evictFromCache(url) passe l'URL brute : on retire aussi la clé normalisée.
    final norm = Api.cacheKeyFor(key);
    final f = frames;
    return Future.wait([
      super.removeFile(key),
      if (norm != key) super.removeFile(norm),
      if (f != null && _isFrame(key)) f.removeFile(key),
    ]).then((_) {});
  }
}

/// Vignettes de lecture (aperçu de seek / chapitres) : jetables, courte durée.
final CvImageCacheManager cvFrames = CvImageCacheManager._(Config(
  'cv_frames',
  stalePeriod: const Duration(days: 3),
  maxNrOfCacheObjects: 400,
));

/// Affiches, fonds, logos, photos d'acteurs, pochettes.
final CvImageCacheManager cvImages = CvImageCacheManager._(
  Config(
    'cv_img',
    stalePeriod: const Duration(days: 60),
    maxNrOfCacheObjects: 6000,
  ),
  frames: cvFrames,
);

/// À appeler UNE fois au démarrage (avant runApp).
void installImageCache() {
  CachedNetworkImageProvider.defaultCacheManager = cvImages;
  // Libère UNE fois l'ancien cache par défaut (« libCachedImageData »), devenu inutile.
  () async {
    try {
      final p = await SharedPreferences.getInstance();
      if (p.getBool('cv_img_cache_v2') == true) return;
      await DefaultCacheManager().emptyCache();
      await p.setBool('cv_img_cache_v2', true);
    } catch (_) {}
  }();
}
