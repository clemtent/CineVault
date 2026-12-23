import 'dart:convert';
import 'dart:io';

import 'package:cinevault_server/controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const base = r'C:\Program Files\CineVault';

  test('chemins relatifs du paquet autonome : résolus sous le dossier de l’appli', () {
    expect(resolveBundledPath('server', base: base), r'C:\Program Files\CineVault\server');
    expect(resolveBundledPath(r'runtime\python\python.exe', base: base),
        r'C:\Program Files\CineVault\runtime\python\python.exe');
    expect(resolveBundledPath('runtime/python/python.exe', base: base),
        r'C:\Program Files\CineVault\runtime\python\python.exe');
  });

  test('chemins absolus et commandes nues inchangés', () {
    expect(resolveBundledPath(r'D:\CineVault\.venv\Scripts\python.exe', base: base),
        r'D:\CineVault\.venv\Scripts\python.exe');
    expect(resolveBundledPath(r'\\nas\cinevault', base: base), r'\\nas\cinevault');
    expect(resolveBundledPath('python', base: base), 'python');
    expect(resolveBundledPath('', base: base), '');
  });

  test('paquet autonome : ses chemins passent avant d’anciens réglages et ne sont pas réécrits',
      () async {
    final dir = await Directory.systemTemp.createTemp('cv-packaged-');
    final settingsFolder = Directory('${dir.path}/settings')..createSync();
    final defaults = File('${dir.path}/server-config.json')
      ..writeAsStringSync(jsonEncode({
        'root': 'server',
        'python': r'runtime\python\python.exe',
        'port': 5174,
        'packaged': true,
      }));
    File('${settingsFolder.path}/settings.json').writeAsStringSync(jsonEncode({
      'root': r'C:\ancienne-console',
      'python': r'C:\ancienne-console\.venv\Scripts\python.exe',
      'port': 5180,
    }));
    final c = ServerController(settingsFolder: settingsFolder, defaultsFile: defaults);
    addTearDown(() async {
      c.dispose();
      await dir.delete(recursive: true);
    });
    await c.loadLocalConfiguration();
    expect(c.root, endsWith(r'\server'));
    expect(c.root, isNot(contains('ancienne-console')));
    expect(c.python, endsWith(r'\runtime\python\python.exe'));
    expect(c.port, 5180, reason: 'les autres réglages de l’utilisateur restent');

    await c.save({'closeToTray': false});
    final stored = jsonDecode(File('${settingsFolder.path}/settings.json').readAsStringSync()) as Map;
    expect(stored.containsKey('root'), isFalse);
    expect(stored.containsKey('python'), isFalse);
    expect(stored['closeToTray'], false);
    expect(c.root, endsWith(r'\server'));
  });
}
