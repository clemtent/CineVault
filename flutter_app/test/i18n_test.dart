// Langue de l'appli : chaque texte passé à tr()/trn() a sa traduction anglaise, les
// gabarits {x} sont conservés, et le français reste la langue par défaut des tests.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault/src/i18n.dart';

/// Chaînes littérales passées à tr( / trn( / trIf( dans lib/ (hors i18n).
Map<String, String> _usedKeys() {
  final out = <String, String>{};
  final lit = RegExp(r'''\'((?:[^\'\\\n]|\\.)*)\'|"((?:[^"\\\n]|\\.)*)"''');
  final call = RegExp(r'\b(tr|trn|trIf)\s*\(');
  for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
    final p = f.path.replaceAll('\\', '/');
    if (!p.endsWith('.dart') || p.contains('/i18n/') || p.endsWith('/i18n.dart')) continue;
    final src = f.readAsStringSync();
    for (final m in call.allMatches(src)) {
      if (m.start > 0 && RegExp(r'[\w.$]').hasMatch(src[m.start - 1])) continue;
      final fn = m.group(1)!;
      // Arguments jusqu'à la parenthèse fermante correspondante (sans entrer dans les chaînes).
      var depth = 1, i = m.end;
      final args = StringBuffer();
      String? quote;
      while (i < src.length && depth > 0) {
        final c = src[i];
        if (quote != null) {
          if (c == '\\') { args.write(c); i++; if (i < src.length) args.write(src[i]); i++; continue; }
          if (c == quote) quote = null;
        } else if (c == "'" || c == '"') {
          quote = c;
        } else if (c == '(' || c == '[' || c == '{') {
          depth++;
        } else if (c == ')' || c == ']' || c == '}') {
          depth--;
          if (depth == 0) break;
        }
        args.write(c);
        i++;
      }
      final strings = lit.allMatches(args.toString()).toList();
      // tr('…') : le 1er argument s'il est littéral ; trn(n, 'a', 'b') : les deux formes.
      // `a['count']` dans le premier argument n'est pas une clé.
      final texts = strings.where((s) => !args.toString().substring(0, s.start).trimRight().endsWith('['));
      final keys = fn == 'trn' ? texts.take(2) : texts.take(1);
      final a = args.toString().trimLeft();
      if (fn != 'trn' && !(a.startsWith("'") || a.startsWith('"'))) continue;
      for (final s in keys) {
        final k = (s.group(1) ?? s.group(2) ?? '')
            .replaceAll(r"\'", "'").replaceAll(r'\"', '"').replaceAll(r'\$', r'$').replaceAll(r'\n', '\n');
        if (k.contains(r'$')) continue; // interpolation : signalée par l'outil d'audit
        out.putIfAbsent(k, () => '$p:${src.substring(0, m.start).split('\n').length}');
      }
    }
  }
  return out;
}

void main() {
  test('le français est la langue par défaut tant que CvLang.load() n’a pas tourné', () {
    expect(CvLang.isEn, isFalse);
    expect(tr('Reprendre'), 'Reprendre');
    expect(trn(0, '{n} film', '{n} films'), '0 film');
    expect(trn(2, '{n} film', '{n} films'), '2 films');
  });

  test('pluriels et gabarits en anglais', () {
    CvLang.debugSet('en');
    addTearDown(() => CvLang.debugSet('fr'));
    final d = cvEnglishDictionary;
    if (d.containsKey('{n} film') && d.containsKey('{n} films')) {
      expect(trn(1, '{n} film', '{n} films'), d['{n} film']!.replaceAll('{n}', '1'));
      expect(trn(0, '{n} film', '{n} films'), d['{n} films']!.replaceAll('{n}', '0'));
    }
    expect(tr('Texte absent du dictionnaire {x}', {'x': 3}), 'Texte absent du dictionnaire 3');
    expect(cvMonthName(12), 'December');
    expect(cvDateLong(DateTime(2026, 12, 14)), 'December 14, 2026');
  });

  test('chaque clé tr()/trn() de lib/ a sa traduction anglaise', () {
    final d = cvEnglishDictionary;
    final missing = <String>[];
    _usedKeys().forEach((k, where) {
      if (!d.containsKey(k)) missing.add('$where  «$k»');
    });
    expect(missing, isEmpty, reason: 'Clés sans anglais :\n${missing.join('\n')}');
  });

  test('les traductions gardent les mêmes gabarits {x}', () {
    final ph = RegExp(r'\{(\w+)\}');
    final bad = <String>[];
    cvEnglishDictionary.forEach((fr, en) {
      final a = ph.allMatches(fr).map((m) => m.group(1)).toSet();
      final b = ph.allMatches(en).map((m) => m.group(1)).toSet();
      if (!b.every(a.contains)) bad.add('«$fr» → «$en»');
    });
    expect(bad, isEmpty, reason: bad.join('\n'));
  });
}
