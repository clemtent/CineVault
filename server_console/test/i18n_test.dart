import 'dart:io';

import 'package:cinevault_server/controller.dart';
import 'package:cinevault_server/i18n.dart';
import 'package:cinevault_server/i18n_en.dart';
import 'package:cinevault_server/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Une chaîne littérale Dart lue dans le code (avec la concaténation implicite).
class _Literal {
  _Literal(this.value, this.end);
  final String value;
  final int end;
}

int _skipSpace(String src, int i) {
  while (i < src.length) {
    final c = src[i];
    if (c == ' ' || c == '\n' || c == '\r' || c == '\t') {
      i++;
    } else if (src.startsWith('//', i)) {
      final j = src.indexOf('\n', i);
      i = j < 0 ? src.length : j;
    } else {
      break;
    }
  }
  return i;
}

/// Lit une chaîne (ou plusieurs chaînes adjacentes) à partir de [i] ; null si ce
/// n'est pas une chaîne littérale ou si elle contient une interpolation.
_Literal? _readLiteral(String src, int i) {
  final out = StringBuffer();
  var found = false;
  while (true) {
    i = _skipSpace(src, i);
    if (i >= src.length) break;
    var raw = false;
    var j = i;
    if (src[j] == 'r' && j + 1 < src.length && (src[j + 1] == "'" || src[j + 1] == '"')) {
      raw = true;
      j++;
    }
    if (j >= src.length || (src[j] != "'" && src[j] != '"')) break;
    final q = src[j];
    final triple = src.startsWith(q * 3, j);
    final close = triple ? q * 3 : q;
    j += close.length;
    while (j < src.length && !src.startsWith(close, j)) {
      final c = src[j];
      if (!raw && c == r'\') {
        final n = src[j + 1];
        switch (n) {
          case 'n':
            out.write('\n');
          case 't':
            out.write('\t');
          case 'u':
            if (src[j + 2] == '{') {
              final end = src.indexOf('}', j + 3);
              out.writeCharCode(int.parse(src.substring(j + 3, end), radix: 16));
              j = end - 1;
            } else {
              out.writeCharCode(int.parse(src.substring(j + 2, j + 6), radix: 16));
              j += 4;
            }
          default:
            out.write(n);
        }
        j += 2;
        continue;
      }
      if (!raw && c == r'$') return null; // interpolation : pas une clé fixe
      out.write(c);
      j++;
    }
    i = j + close.length;
    found = true;
  }
  return found ? _Literal(out.toString(), i) : null;
}

/// Saute un argument (jusqu'à la virgule de premier niveau) ; rend l'index après la virgule.
int _skipArgument(String src, int i) {
  var depth = 0;
  while (i < src.length) {
    final c = src[i];
    if (c == "'" || c == '"') {
      final lit = _readLiteral(src, i);
      if (lit != null) {
        i = lit.end;
        continue;
      }
      // chaîne avec interpolation : avancer jusqu'à la fermeture simple
      final end = src.indexOf(c, i + 1);
      i = end < 0 ? src.length : end + 1;
      continue;
    }
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') {
      if (depth == 0) return -1;
      depth--;
    }
    if (c == ',' && depth == 0) return i + 1;
    i++;
  }
  return -1;
}

/// Toutes les clés littérales passées à tr()/trIf()/trn() dans lib/.
Map<String, String> _literalKeys() {
  final keys = <String, String>{};
  final call = RegExp(r'(?<![\w.$])(tr|trIf|trn)\s*\(');
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .where((f) => !f.uri.pathSegments.last.startsWith('i18n'))
      .where((f) => !f.uri.pathSegments.contains('i18n'));
  for (final file in files) {
    final src = file.readAsStringSync();
    for (final m in call.allMatches(src)) {
      final line = src.substring(src.lastIndexOf('\n', m.start) + 1, m.start);
      if (line.trimLeft().startsWith('//')) continue;
      final where = '${file.path}:${'\n'.allMatches(src.substring(0, m.start)).length + 1}';
      var i = m.end;
      if (m.group(1) == 'trn') {
        i = _skipArgument(src, i);
        if (i < 0) continue;
        for (var k = 0; k < 2; k++) {
          final lit = _readLiteral(src, i);
          if (lit == null) break;
          keys[lit.value] = where;
          i = _skipSpace(src, lit.end);
          if (i < src.length && src[i] == ',') i++;
        }
      } else {
        final lit = _readLiteral(src, i);
        if (lit != null) keys[lit.value] = where;
      }
    }
  }
  return keys;
}

Set<String> _placeholders(String s) =>
    RegExp(r'\{(\w+)\}').allMatches(s).map((m) => m.group(1)!).toSet();

void main() {
  tearDown(() => RegieLang.debugSet('fr'));

  test('Chaque clé tr()/trn() de lib/ a sa traduction anglaise', () {
    final keys = _literalKeys();
    expect(keys.length, greaterThan(500), reason: 'le balayage du code a échoué');
    final missing = [
      for (final e in keys.entries)
        if (!regieEn.containsKey(e.key)) '${e.value}  ${e.key}',
    ];
    expect(missing, isEmpty, reason: missing.join('\n'));
  });

  test('Les gabarits {x} sont les mêmes en français et en anglais', () {
    final wrong = [
      for (final e in regieEn.entries)
        if (e.value.trim().isEmpty ||
            !_sameSet(_placeholders(e.key), _placeholders(e.value)))
          '${e.key}  →  ${e.value}',
    ];
    expect(wrong, isEmpty, reason: wrong.join('\n'));
  });

  test('Le dictionnaire n’a aucune clé en double', () {
    final line = RegExp(r"""^\s*'((?:[^'\\]|\\.)*)'\s*:""");
    final seen = <String>{};
    final dupes = <String>[];
    for (final l in File('lib/i18n_en.dart').readAsLinesSync()) {
      final m = line.firstMatch(l);
      if (m != null && !seen.add(m.group(1)!)) dupes.add(m.group(1)!);
    }
    expect(seen.length, greaterThan(500));
    expect(dupes, isEmpty, reason: dupes.join('\n'));
  });

  test('tr et trn suivent la langue active', () {
    expect(tr('Paramètres'), 'Paramètres');
    expect(trn(0, '{n} compte', '{n} comptes'), '0 compte');
    RegieLang.debugSet('en');
    expect(tr('Paramètres'), 'Settings');
    expect(trn(0, '{n} compte', '{n} comptes'), '0 accounts');
    expect(trn(1, '{n} compte', '{n} comptes'), '1 account');
    expect(tr('Texte absent du dictionnaire'), 'Texte absent du dictionnaire');
    expect(cvUnit('Go'), 'GB');
    expect(cvDateLong(DateTime(2026, 12, 14)), 'December 14, 2026');
    expect(cvTime(DateTime(2026, 12, 14, 21, 5)), '9:05 PM');
    RegieLang.debugSet('fr');
    expect(cvUnit('Go'), 'Go');
    expect(cvDateLong(DateTime(2026, 12, 1)), '1er décembre 2026');
    expect(cvTime(DateTime(2026, 12, 14, 21, 5)), '21 h 05');
  });

  testWidgets('La console s’affiche en anglais et revient en français', (
    tester,
  ) async {
    // La largeur vient de la vue (MediaQuery) : sous 1180 px, le menu n’a que des icônes.
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    final controller = ServerController(demo: true);
    addTearDown(controller.dispose);
    RegieLang.debugSet('en');
    await tester.pumpWidget(ConsoleApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 400));
    for (final label in const ['Overview', 'Settings', 'Accounts', 'Libraries']) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    expect(find.text('Paramètres'), findsNothing);
    expect(find.text('Comptes'), findsNothing);
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.title, 'CinéVault Server');

    RegieLang.debugSet('fr');
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Paramètres'), findsWidgets);
    expect(find.text('Comptes'), findsWidgets);
    expect(find.text('Settings'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}

bool _sameSet(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);
