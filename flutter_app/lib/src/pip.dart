import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Picture-in-Picture natif Android (mini-lecteur flottant + contrôles).
class Pip {
  static const _ch = MethodChannel('cinevault/pip');
  static bool _init = false;

  /// Callback appelé quand un bouton de la fenêtre PiP est pressé
  /// ('play' | 'pause' | 'fwd' | 'rwd').
  static void Function(String action)? onAction;

  /// État de la fenêtre flottante, OBSERVABLE : le lecteur s'y abonne pour ne plus
  /// rendre que la vidéo (+ sous-titres réduits) dans la petite fenêtre — les contrôles,
  /// le bouton « Passer », la carte « suivant » et les toasts y étaient illisibles et
  /// inutilisables (PUI-05). Les commandes passent par les RemoteActions natives.
  static final ValueNotifier<bool> active = ValueNotifier<bool>(false);

  /// La fenêtre flottante est-elle affichée ? En PiP, Android met l'activité « en pause »
  /// alors que la vidéo doit CONTINUER : le lecteur s'en sert pour ne pas confondre
  /// « fenêtre flottante » et « app quittée ».
  static bool get isActive => active.value;
  static set isActive(bool v) => active.value = v;

  static void _ensure() {
    if (_init) return;
    _init = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'pipAction') onAction?.call('${call.arguments}');
      if (call.method == 'pipMode') isActive = call.arguments == true;
    });
  }

  /// À appeler dès l'ouverture du lecteur : le callback natif « pipMode » doit être
  /// branché AVANT la première bascule, sinon l'état observable resterait faux.
  static void listen() => _ensure();

  /// Vérification directe (le callback peut arriver après le changement de cycle de vie).
  static Future<bool> checkActive() async {
    _ensure();
    try {
      isActive = (await _ch.invokeMethod<bool>('isInPip')) ?? false;
    } catch (_) {}
    return isActive;
  }

  static Future<bool> isSupported() async {
    _ensure();
    try {
      return (await _ch.invokeMethod<bool>('isSupported')) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Bascule l'activité en PiP avec ratio + état de lecture (pour l'icône play/pause).
  static Future<void> enter({int width = 16, int height = 9, bool playing = true}) async {
    _ensure();
    try {
      await _ch.invokeMethod('enterPip', {'width': width, 'height': height, 'playing': playing});
      // Le callback natif « pipMode » arrive parfois après le premier rendu de la
      // fenêtre : on recale l'état tout de suite (sans flash de l'interface complète).
      await checkActive();
    } catch (_) {}
  }

  /// Met à jour les contrôles PiP (swap play↔pause) sans quitter le mode.
  static Future<void> update({required bool playing}) async {
    try {
      await _ch.invokeMethod('updatePip', {'playing': playing});
    } catch (_) {}
  }

  /// Active/désactive le PiP AUTOMATIQUE : quand `enabled` est vrai, quitter l'app en
  /// pleine lecture bascule tout seul en fenêtre flottante (comme YouTube). À couper
  /// (`enabled: false`) quand on ferme le lecteur.
  static Future<void> setAuto({required bool enabled, bool playing = true, int width = 16, int height = 9}) async {
    _ensure();
    try {
      await _ch.invokeMethod('setAutoPip',
          {'enabled': enabled, 'playing': playing, 'width': width, 'height': height});
    } catch (_) {}
  }
}
