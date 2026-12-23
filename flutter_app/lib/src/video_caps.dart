import 'package:flutter/services.dart';
import 'i18n.dart';

/// CAPACITÉS VIDÉO RÉELLES de l'appareil (décodeurs MediaCodec + écran), lues UNE fois
/// via le canal natif `cinevault/device` (méthode `videoCaps`, MainActivity.kt).
///
/// Sert à la VRAIE 4K : le lecteur ne la demande que si un décodeur MATÉRIEL sait la lire
/// (sinon 1080p d'emblée, au lieu d'un échec suivi du mode de secours), et n'annonce le
/// HEVC au serveur que si l'appareil le décode. Inconnues (ancien APK natif, autre
/// plateforme, délai dépassé) → comportement historique : HEVC annoncé, 4K permise.
abstract final class VideoCaps {
  static const MethodChannel _ch = MethodChannel('cinevault/device');

  static bool _loaded = false;
  static Map<String, dynamic> _raw = const {};
  static Future<void>? _pending;

  /// Le natif a répondu (sinon valeurs par défaut prudentes = comportement historique).
  static bool get loaded => _loaded;

  /// Charge les capacités (quelques dizaines de ms la 1re fois). Jamais d'exception ;
  /// appels simultanés fusionnés ; un appel ultérieur retente si le natif n'avait pas répondu.
  static Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _pending ??= _load().whenComplete(() => _pending = null);
  }

  static Future<void> _load() async {
    try {
      final m = await _ch
          .invokeMapMethod<String, dynamic>('videoCaps')
          .timeout(const Duration(seconds: 2));
      if (m != null && m.isNotEmpty) {
        _raw = m;
        _loaded = true;
      }
    } catch (_) {
      // Pas de méthode (APK natif plus ancien), délai dépassé… → valeurs par défaut.
    }
  }

  static Map<dynamic, dynamic> _codec(String k) {
    final v = _raw[k];
    return v is Map ? v : const {};
  }

  static int _int(Object? v) => v is num ? v.toInt() : (int.tryParse('${v ?? ''}') ?? 0);

  /// Décodeur HEVC (H.265) MATÉRIEL présent → `hevc=1` pour le serveur (vraie 4K, 10 bits,
  /// HDR en copie). Inconnu → true (comportement historique).
  static bool get hevc => !_loaded || _codec('hevc')['hw'] == true;

  /// Valeur du paramètre `hevc` des URL de lecture (1 = je décode le HEVC).
  static int get hevcFlag => hevc ? 1 : 0;

  /// N'annonce l'AV1 que si MediaCodec a confirmé un décodeur matériel.
  static int get av1Flag => _loaded && _codec('av1')['hw'] == true ? 1 : 0;

  /// « Automatique » commence à la définition source sur les appareils HEVC UHD.
  /// Les paliers explicites et le secours restent prioritaires. Le lecteur peut
  /// ensuite réduire d'un cran si des mises en tampon répétées le justifient.
  static String playbackQuality(String quality, {bool compat = false}) =>
    quality == 'native' && !compat && hevc && uhd ? 'original' : quality;

  /// La VRAIE 4K (3840 × 2160) est décodable par un décodeur matériel (HEVC, à défaut AV1).
  /// Inconnu → true : on laisse le serveur décider, comme avant.
  static bool get uhd =>
      !_loaded || _codec('hevc')['uhd'] == true || _codec('av1')['uhd'] == true;

  /// HEVC 10 bits (Main10, HDR10) décodable en matériel. Inconnu → true.
  static bool get hevcMain10 => !_loaded || _codec('hevc')['main10'] == true;

  /// L'écran sait afficher de la 4K (mode physique ≥ 3200 px ou ≥ 2000 lignes). Faux si
  /// inconnu : on ne change alors rien au rendu.
  static bool get display4k =>
      _loaded && (_int(_raw['displayW']) >= 3200 || _int(_raw['displayH']) >= 2000);

  /// L'écran annonce le HDR10.
  static bool get hdr10 => _loaded && _raw['hdr10'] == true;

  /// Résumé lisible (panneau « Infos » du lecteur, journaux).
  static String describe() {
    if (!_loaded) return tr('inconnues');
    final h = _codec('hevc');
    final parts = <String>[
      'HEVC ${h['hw'] == true ? (h['uhd'] == true ? '4K' : '≤ ${_int(h['maxH'])}p') : tr('absent')}',
      if (_codec('av1')['hw'] == true) 'AV1 ${_codec('av1')['uhd'] == true ? '4K' : 'HD'}',
      '${tr('écran {w}×{h}', {'w': _int(_raw['displayW']), 'h': _int(_raw['displayH'])})}${hdr10 ? ' HDR' : ''}',
    ];
    return parts.join(' · ');
  }
}
