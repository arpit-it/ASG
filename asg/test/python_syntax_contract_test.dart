// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/python/python_syntax_review.dart';
import 'package:asg/services/python/python_syntax_report_codec.dart';
import 'package:flutter_test/flutter_test.dart';

PythonSyntaxRequest request([String source = 'x = 1\n']) =>
    PythonSyntaxRequest({'main.py': source});

Map<String, Object?> reply(PythonSyntaxRequest input) => PythonSyntaxReport(
  request: input,
  status: PythonSyntaxStatus.parsed,
  parserVersion: '3.12.8',
).toJson();

Map<String, Object?> diagnostic() => {
  'file': 'main.py',
  'line': 1,
  'column': 1,
  'message': 'invalid syntax',
};

void main() {
  test('source snapshot is immutable, order-independent and byte-exact', () {
    final files = {'test_main.py': 'import main\n', 'main.py': 'x = 1\n'};
    final input = PythonSyntaxRequest(files);
    final same = PythonSyntaxRequest({
      'main.py': 'x = 1\n',
      'test_main.py': 'import main\n',
    });
    expect(input.digest, same.digest);
    expect(input.digest, matches(RegExp(r'^[0-9a-f]{64}$')));
    files['main.py'] = 'changed';
    expect(input.files['main.py'], 'x = 1\n');
    expect(() => input.files.clear(), throwsUnsupportedError);
    expect(input.bytes, utf8.encode('x = 1\nimport main\n').length);
    expect(request('x = 1\r\n').digest, isNot(request('x = 1\n').digest));
    expect(
      request('import os\nos.system("UNEXECUTED")\n').files['main.py'],
      contains('UNEXECUTED'),
    );
  });

  for (final files in <Map<String, String>>[
    {},
    {'test_main.py': 'x=1'},
    {'../main.py': 'x=1'},
    {'main.py': 'x=1', '/tmp/test_main.py': 'x=2'},
    {'main.py': 'x=1', 'README.md': 'not Python'},
    {'main.py': ''},
    {'main.py': ' \n\t'},
    {'main.py': String.fromCharCode(0xd800)},
    {'main.py': String.fromCharCode(0xdc00)},
    {'main.py': 'x' * (PythonSyntaxRequest.maxFileBytes + 1)},
  ]) {
    test('invalid source map refuses without access: ${files.keys}', () {
      expect(() => PythonSyntaxRequest(files), throwsFormatException);
    });
  }

  test('limits count UTF8 bytes and total files, not characters', () {
    final max = PythonSyntaxRequest({
      'main.py': '🐍' * 4096,
      'test_main.py': 'x' * 8192,
    });
    expect(max.bytes, PythonSyntaxRequest.maxTotalBytes);
    expect(() => request('🐍' * 4097), throwsFormatException);
    expect(
      () => PythonSyntaxRequest({
        'main.py': '🐍' * 4096,
        'test_main.py': 'x' * 8193,
      }),
      throwsFormatException,
    );
  });

  for (final status in PythonSyntaxStatus.values) {
    test('$status roundtrip never grants execution', () {
      final input = request();
      final values = <PythonSyntaxDiagnostic>[];
      if (status == PythonSyntaxStatus.syntaxError) {
        values.add(
          PythonSyntaxDiagnostic(
            file: 'main.py',
            line: 1,
            message: 'invalid syntax',
          ),
        );
      }
      final parsed =
          status == PythonSyntaxStatus.parsed ||
          status == PythonSyntaxStatus.syntaxError;
      final report = PythonSyntaxReport(
        request: input,
        status: status,
        parserVersion: parsed ? '3.12.8' : null,
        diagnostics: values,
      );
      values.clear();
      final decoded = PythonSyntaxReportCodec.decode(
        jsonEncode(report.toJson()),
        request: input,
      );
      expect(decoded.status, status);
      expect(decoded.requestDigest, input.digest);
      expect(decoded.grantsExecution, isFalse);
      expect(decoded.summary, isNotEmpty);
      expect(() => decoded.diagnostics.clear(), throwsUnsupportedError);
      expect(
        decoded.diagnostics.length,
        status == PythonSyntaxStatus.syntaxError ? 1 : 0,
      );
      if (status == PythonSyntaxStatus.parsed) {
        expect(decoded.summary, contains('not executed or approved'));
        expect(decoded.summary, contains('AST parsing completed'));
        expect(
          decoded.summary,
          contains('Compiler context checks were not performed'),
        );
      }
    });
  }

  test('changed source never accepts a previous report', () {
    final first = request();
    expect(
      () => PythonSyntaxReportCodec.decode(
        jsonEncode(reply(first)),
        request: request('x = 2\n'),
      ),
      throwsFormatException,
    );
  });

  final invalidReplies = <String, void Function(Map<String, Object?>)>{
    'version': (v) => v['version'] = 2,
    'floating version': (v) => v['version'] = 1.0,
    'missing digest': (v) => v.remove('requestDigest'),
    'unknown status': (v) => v['status'] = 'safe',
    'missing parser': (v) => v['parserVersion'] = null,
    'wrong parser type': (v) => v['parserVersion'] = true,
    'wrong parser version': (v) => v['parserVersion'] = '3.12.8 extra',
    'parser newline': (v) => v['parserVersion'] = '3.12.8\n',
    'execution claim': (v) => v['executed'] = true,
    'approval claim': (v) => v['grantsExecution'] = true,
    'invalid diagnostics': (v) => v['diagnostics'] = null,
    'parsed with error': (v) => v['diagnostics'] = [diagnostic()],
    'syntax error without detail': (v) => v['status'] = 'syntaxError',
    'not run with parser': (v) => v['status'] = 'notRun',
  };
  for (final entry in invalidReplies.entries) {
    test('refuses ${entry.key}', () {
      final input = request();
      final data = reply(input);
      entry.value(data);
      expect(
        () => PythonSyntaxReportCodec.decode(jsonEncode(data), request: input),
        throwsFormatException,
      );
    });
  }

  final invalidDiagnostics = <String, void Function(Map<String, Object?>)>{
    'unrequested file': (v) => v['file'] = 'test_main.py',
    'path escape': (v) => v['file'] = '../main.py',
    'zero line': (v) => v['line'] = 0,
    'far line': (v) => v['line'] = 100,
    'floating line': (v) => v['line'] = 1.0,
    'zero column': (v) => v['column'] = 0,
    'far column': (v) => v['column'] = 20000,
    'wrong column type': (v) => v['column'] = '1',
    'oversize message': (v) => v['message'] = '🐍' * 129,
    'empty message': (v) => v['message'] = ' ',
    'terminal control': (v) => v['message'] = 'bad\u001b[31m',
    'malformed Unicode': (v) => v['message'] = String.fromCharCode(0xd800),
    'unknown permission': (v) => v['approved'] = true,
  };
  for (final entry in invalidDiagnostics.entries) {
    test('refuses diagnostic ${entry.key}', () {
      final input = request();
      final value = diagnostic();
      entry.value(value);
      final data = reply(input)
        ..['status'] = 'syntaxError'
        ..['diagnostics'] = [value];
      expect(
        () => PythonSyntaxReportCodec.decode(jsonEncode(data), request: input),
        throwsFormatException,
      );
    });
  }

  test('bounded diagnostics accept universal newline positions and optional columns', () {
    final input = request('x=1\ry=2\r\nz=3\n');
    final data = reply(input)
      ..['status'] = 'syntaxError'
      ..['diagnostics'] = [
        {'file': 'main.py', 'line': 4, 'column': null, 'message': '🐍' * 128},
      ];
    final report = PythonSyntaxReportCodec.decode(
      jsonEncode(data),
      request: input,
    );
    expect(report.diagnostics.single.line, 4);
    expect(report.diagnostics.single.column, isNull);
  });

  test('direct report construction bounds lazy diagnostic iteration', () {
    final input = request();
    final value = PythonSyntaxDiagnostic(
      file: 'main.py',
      line: 1,
      message: 'invalid syntax',
    );
    var visited = 0;
    Iterable<PythonSyntaxDiagnostic> values() sync* {
      for (var i = 0; i <= PythonSyntaxReport.maxDiagnostics; i++) {
        visited++;
        yield value;
      }
      fail('Unbounded diagnostic iterator was exhausted.');
    }

    expect(
      () => PythonSyntaxReport(
        request: input,
        status: PythonSyntaxStatus.syntaxError,
        parserVersion: '3.12.8',
        diagnostics: values(),
      ),
      throwsFormatException,
    );
    expect(visited, PythonSyntaxReport.maxDiagnostics + 1);
  });

  test(
    'reply depth is bounded without treating quoted brackets as structure',
    () {
      final input = request();
      expect(
        () => PythonSyntaxReportCodec.decode(
          '[' * 1000 + ']' * 1000,
          request: input,
        ),
        throwsFormatException,
      );
      final data = reply(input)
        ..['status'] = 'syntaxError'
        ..['diagnostics'] = [
          {
            'file': 'main.py',
            'line': 1,
            'column': null,
            'message': r'bad "quoted" { [ ] } \\ text',
          },
        ];
      expect(
        PythonSyntaxReportCodec.decode(
          jsonEncode(data),
          request: input,
        ).diagnostics,
        hasLength(1),
      );
    },
  );

  test(
    'duplicate root and diagnostic fields refuse before last-value overwrite',
    () {
      final input = request();
      final valid = jsonEncode(reply(input));
      for (final duplicate in [
        r'"status":"syntaxError","status":"parsed"',
        r'"sta\u0074us":"syntaxError","status":"parsed"',
      ]) {
        final raw = valid.replaceFirst('"status":"parsed"', duplicate);
        expect(
          () => PythonSyntaxReportCodec.decode(raw, request: input),
          throwsFormatException,
        );
      }
      final data = reply(input)
        ..['status'] = 'syntaxError'
        ..['diagnostics'] = [diagnostic()];
      final validError = jsonEncode(data);
      for (final duplicate in [
        r'"line":0,"line":1',
        r'"l\u0069ne":0,"line":1',
      ]) {
        expect(
          () => PythonSyntaxReportCodec.decode(
            validError.replaceFirst('"line":1', duplicate),
            request: input,
          ),
          throwsFormatException,
        );
      }
      data['diagnostics'] = [diagnostic(), diagnostic()];
      expect(
        PythonSyntaxReportCodec.decode(
          jsonEncode(data),
          request: input,
        ).diagnostics,
        hasLength(2),
      );
    },
  );

  test('positions use actual lines, Unicode scalars and exact EOF only', () {
    PythonSyntaxReport position(
      PythonSyntaxRequest input,
      int line,
      int? column,
    ) => PythonSyntaxReport(
      request: input,
      status: PythonSyntaxStatus.syntaxError,
      parserVersion: '3.12.8',
      diagnostics: [
        PythonSyntaxDiagnostic(
          file: 'main.py',
          line: line,
          column: column,
          message: 'invalid syntax',
        ),
      ],
    );
    final short = request('x=1\n');
    expect(() => position(short, 1, 16000), throwsFormatException);
    expect(() => position(short, 3, 1), throwsFormatException);
    expect(() => position(short, 2, 2), throwsFormatException);
    expect(position(short, 1, 4).diagnostics.single.column, 4);
    expect(position(short, 2, 1).diagnostics.single.line, 2);
    expect(() => position(request('x=1'), 2, null), throwsFormatException);
    final unicode = request('🐍=1\r\nx\t=1\rz=3\n');
    expect(position(unicode, 1, 4).diagnostics.single.column, 4);
    expect(() => position(unicode, 1, 5), throwsFormatException);
    expect(position(unicode, 2, 5).diagnostics.single.column, 5);
    expect(() => position(unicode, 2, 6), throwsFormatException);
    expect(position(unicode, 4, 1).diagnostics.single.line, 4);
    expect(() => position(unicode, 5, 1), throwsFormatException);
  });

  test('malformed, oversized and flooded responses refuse', () {
    final input = request();
    for (final raw in [
      '{',
      'null',
      '[]',
      '"text"',
      'x' * (PythonSyntaxReportCodec.maxReplyBytes + 1),
    ]) {
      expect(
        () => PythonSyntaxReportCodec.decode(raw, request: input),
        throwsFormatException,
      );
    }
    final data = reply(input)
      ..['status'] = 'syntaxError'
      ..['diagnostics'] = List.generate(21, (_) => diagnostic());
    expect(
      () => PythonSyntaxReportCodec.decode(jsonEncode(data), request: input),
      throwsFormatException,
    );
  });
}
