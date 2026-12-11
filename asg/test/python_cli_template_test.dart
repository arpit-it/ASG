// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/models/output_stack.dart';
import 'package:asg/models/python/python_cli_draft.dart';
import 'package:asg/services/python/python_cli_template.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('actual rendered source matches the shared Python AST fixture', () {
    final fixture = jsonDecode(
      File('test/fixtures/python_cli_scaffold.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(fixture['version'], 1);
    final cases = fixture['cases'] as List<dynamic>;
    expect(cases, hasLength(9));
    for (final value in cases) {
      final entry = value as Map<String, dynamic>;
      final draft = PythonCliDraft(
        name: entry['name'] as String,
        description: entry['description'] as String,
      );
      expect(PythonCliTemplate.render(draft), entry['files']);
    }
  });

  test('fixed independent source map is deterministic and immutable', () {
    final draft = PythonCliDraft(name: ' gallery ', description: ' Local art ');
    final first = PythonCliTemplate.render(draft);
    expect(draft.name, 'gallery');
    expect(draft.description, 'Local art');
    expect(first, PythonCliTemplate.render(draft));
    expect(first.keys.toList(), ['main.py', 'test_main.py', 'README.md']);
    expect(() => first['injected.py'] = 'print(1)', throwsUnsupportedError);
    expect(first['main.py'], contains('import argparse'));
    expect(first['test_main.py'], contains('from main import greeting'));
    expect(
      first['README.md'],
      contains('not a model-generated implementation'),
    );
    expect(first['README.md'], contains('have not been executed'));
    expect(OutputStack.forType('Python')!.canCreate, isFalse);
  });

  for (final name in [
    '',
    '   ',
    '../site',
    'site-name',
    '1site',
    'Site',
    'café',
    'class',
    'import',
    'async',
    'site\nprint',
    'a' * 51,
  ]) {
    test('invalid project name is refused: ${jsonEncode(name)}', () {
      expect(
        () => PythonCliDraft(name: name, description: 'A site'),
        throwsFormatException,
      );
    });
  }

  for (final description in [
    '',
    ' \n ',
    'x' * 2001,
    'bad\u0000value',
    'bad\u000bvalue',
    'bad\u007fvalue',
    'bad\u0085value',
    'bad\rvalue',
    String.fromCharCode(0xd800),
    String.fromCharCode(0xdc00),
  ]) {
    test(
      'invalid description is refused: ${jsonEncode(description.substring(0, description.length.clamp(0, 20)))}',
      () {
        expect(
          () => PythonCliDraft(name: 'site', description: description),
          throwsFormatException,
        );
      },
    );
  }

  test('bounded names and descriptions accept exact maximum lengths', () {
    final draft = PythonCliDraft(name: 'a' * 50, description: 'x' * 2000);
    expect(PythonCliTemplate.render(draft)['main.py'], contains('x' * 2000));
  });

  test(
    'maximum escaped and Unicode data keep the complete scaffold bounded',
    () {
      for (final description in ['"' * 2000, '\\' * 2000, '庭' * 2000]) {
        final files = PythonCliTemplate.render(
          PythonCliDraft(name: 'a' * 50, description: description),
        );
        final bytes = files.values.fold<int>(
          0,
          (total, source) => total + utf8.encode(source).length,
        );
        expect(bytes, lessThan(32768));
      }
    },
  );

  for (final description in [
    'A "quoted" gallery\nwith tabs\tand backslash \\ paths',
    '日本語 🐍 café \u2028 \u2029 end',
    '"; __import__("os").system("unapproved"); #',
    "'''\nraise RuntimeError('injected')\n#",
  ]) {
    test(
      'description stays one encoded data assignment: ${jsonEncode(description)}',
      () {
        final files = PythonCliTemplate.render(
          PythonCliDraft(name: 'gallery', description: description),
        );
        final line = files['main.py']!
            .split('\n')
            .singleWhere((line) => line.startsWith('PROJECT_DESCRIPTION = '));
        expect(
          jsonDecode(line.substring('PROJECT_DESCRIPTION = '.length)),
          description,
        );
        expect(
          files['main.py']!.split('\n').length,
          PythonCliTemplate.render(
            PythonCliDraft(name: 'gallery', description: 'Safe'),
          )['main.py']!.split('\n').length,
        );
        expect(files['test_main.py'], isNot(contains(description)));
        expect(files['README.md'], isNot(contains(description)));
      },
    );
  }
}
