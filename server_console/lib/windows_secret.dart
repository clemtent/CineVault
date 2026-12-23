import 'dart:convert';
import 'dart:io';

import 'i18n.dart';

/// Coffre Windows (DPAPI, portée « utilisateur courant ») des clés de services :
/// settings.json ne garde que la version chiffrée, lisible seulement par ce compte
/// Windows sur ce PC. [label] nomme la clé dans le message d'erreur
/// (« de la clé TMDB »…).
Future<String> protectSecret(String value, {required String label}) =>
    _windowsSecret(base64Encode(utf8.encode(value)), protect: true, label: label);

Future<String> readSecret(String encrypted, {required String label}) async =>
    utf8.decode(
      base64Decode(await _windowsSecret(encrypted, protect: false, label: label)),
    );

Future<String> _windowsSecret(
  String input, {
  required bool protect,
  required String label,
}) async {
  final unavailable = FormatException(
    tr('Le coffre Windows {label} est indisponible.', {'label': label}),
  );
  final windows = Platform.environment['SystemRoot'];
  if (!Platform.isWindows || windows == null) throw unavailable;

  const script = r'''
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security
$data = [Convert]::FromBase64String([Console]::In.ReadLine())
$scope = [Security.Cryptography.DataProtectionScope]::CurrentUser
''';
  final action = protect ? 'Protect' : 'Unprotect';
  final process = await Process.start(
    '$windows/System32/WindowsPowerShell/v1.0/powershell.exe',
    [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      '$script\n[Console]::Write([Convert]::ToBase64String('
          '[Security.Cryptography.ProtectedData]::$action('
          r'$data, $null, $scope)))',
    ],
  ).timeout(const Duration(seconds: 4), onTimeout: () => throw unavailable);

  try {
    final streams = Future.wait<Object?>([
      process.exitCode,
      process.stdout.transform(utf8.decoder).join(),
      process.stderr.drain<Object?>(),
    ]);
    process.stdin.writeln(input);
    await process.stdin.close();
    final result = await streams.timeout(const Duration(seconds: 4));
    final value = (result[1] as String).trim();
    if (result[0] != 0 || value.isEmpty) throw unavailable;
    return value;
  } catch (_) {
    process.kill();
    throw unavailable;
  }
}
