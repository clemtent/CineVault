import 'dart:async';
import 'dart:io';

import 'i18n.dart';

/// Création d'un compte TMDB gratuit.
const tmdbSignupPage = 'https://www.themoviedb.org/signup';

/// Page du compte TMDB qui affiche la clé (Paramètres → API).
const tmdbKeyPage = 'https://www.themoviedb.org/settings/api';

/// Clé TMDB telle que TMDB l'affiche : « Clé d'API » (32 caractères) ou
/// « Jeton d'accès en lecture à l'API » (long, commence par eyJ). Le serveur
/// accepte les deux.
bool validTmdbKey(String value) => RegExp(
  r'^(?:[0-9a-fA-F]{32}|eyJ[\w-]+\.[\w-]+\.[\w-]+)$',
).hasMatch(value.trim());

/// Les 4 derniers caractères, seuls montrés à l'écran une fois la clé enregistrée.
String tmdbKeyHint(String key) {
  final value = key.trim();
  return value.length > 8 ? value.substring(value.length - 4) : '';
}

/// Message d'erreur de format, dans la langue de Régie.
String get tmdbKeyFormatError => tr(
  'Colle la « Clé d’API » (32 lettres et chiffres) ou le « Jeton d’accès en lecture à l’API » de TMDB.',
);

/// Vérifie une clé TMDB auprès de TMDB : `true` acceptée, `false` refusée (401),
/// `null` TMDB injoignable (la clé est gardée ; le serveur réessaiera lui-même).
Future<bool?> checkTmdbKey(String key, {HttpClient? client}) async {
  final value = key.trim();
  final bearer = value.startsWith('eyJ');
  final uri = Uri.https(
    'api.themoviedb.org',
    '/3/configuration',
    bearer ? null : {'api_key': value},
  );
  final http = client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 6));
  try {
    final request = await http.getUrl(uri).timeout(const Duration(seconds: 8));
    if (bearer) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $value');
    }
    final response = await request.close().timeout(const Duration(seconds: 8));
    await response.drain<void>();
    return switch (response.statusCode) {
      200 => true,
      401 => false,
      _ => null,
    };
  } catch (_) {
    return null;
  } finally {
    if (client == null) http.close(force: true);
  }
}
