// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:asg/models/python/python_syntax_review.dart';
import 'package:asg/services/python/python_syntax_wire_codec.dart';

void main() {
  final request = PythonSyntaxRequest({'main.py': 'print("😀")\n'});
  String reply({String? digest, String message = 'Unicode 😀'}) => jsonEncode({
    'version': 1,
    'requestDigest': digest ?? request.digest,
    'status': 'syntaxError',
    'parserVersion': '3.12.8',
    'diagnostics': [
      {'file': 'main.py', 'line': 1, 'column': 1, 'message': message},
    ],
  });
  PythonSyntaxReplyCollector collect(List<int> bytes) {
    final collector = PythonSyntaxReplyCollector(request);
    // Every byte separately also splits multibyte Unicode sequences.
    for (final byte in bytes) {
      collector.addStdout([byte]);
    }
    collector.closeStdout();
    collector.closeStderr();
    return collector;
  }

  test(
    'request bytes preserve exact Unicode and digest without mutable aliases',
    () {
      final bytes = PythonSyntaxWireCodec.encode(request);
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      expect(data, {
        'version': 1,
        'requestDigest': request.digest,
        'files': request.files,
      });
      expect(() => bytes.add(0), throwsUnsupportedError);
      expect(
        bytes.length,
        lessThanOrEqualTo(PythonSyntaxWireCodec.maxRequestBytes),
      );
    },
  );

  test('supervisor frames preserve typed request and logical controls', () {
    final bytes = PythonSyntaxWireCodec.encodeSupervisorRequest(request);
    // Shared actual-byte contract with Python ControlDecoder's fixture.
    expect(
      base64Encode(bytes),
      'eyJ2ZXJzaW9uIjoxLCJraW5kIjoicmVxdWVzdCIsInJlcXVlc3QiOnsidmVyc2lvbiI6MSwicmVxdWVzdERpZ2VzdCI6IjEzZDVhNDFhY2RjNTMxMTUyYzMwN2IzNWNiY2EwYThjMjkxNmRlYjAyN2U0MzIwYWYwYjEyNzE4N2MyNDA2OTQiLCJmaWxlcyI6eyJtYWluLnB5IjoicHJpbnQoXCLwn5iAXCIpXG4ifX19Cg==',
    );
    final line = utf8.decode(bytes);
    expect(line.endsWith('\n'), true);
    expect(line.substring(0, line.length - 1), isNot(contains('\n')));
    expect(jsonDecode(line), {
      'version': 1,
      'kind': 'request',
      'request': {
        'version': 1,
        'requestDigest': request.digest,
        'files': request.files,
      },
    });
    expect(() => bytes.add(0), throwsUnsupportedError);
    final eof = PythonSyntaxWireCodec.encodeSupervisorEof();
    final stop = PythonSyntaxWireCodec.encodeSupervisorStop();
    expect(utf8.decode(eof), '{"version":1,"kind":"eof"}\n');
    expect(utf8.decode(stop), '{"version":1,"kind":"stop"}\n');
    expect(() => eof[0] = 0, throwsUnsupportedError);
    expect(() => stop.clear(), throwsUnsupportedError);
    expect(
      bytes.length,
      lessThanOrEqualTo(PythonSyntaxWireCodec.maxRequestBytes),
    );
  });

  test('maximal escaped source fits the full supervisor envelope and LF', () {
    final source = String.fromCharCode(0) * PythonSyntaxRequest.maxFileBytes;
    final bounded = PythonSyntaxRequest({
      'main.py': source,
      'test_main.py': source.substring(
        0,
        PythonSyntaxRequest.maxTotalBytes - source.length,
      ),
    });
    expect(
      PythonSyntaxWireCodec.encodeSupervisorRequest(bounded).length,
      lessThanOrEqualTo(PythonSyntaxWireCodec.maxRequestBytes),
    );
    final raw = jsonDecode(utf8.decode(PythonSyntaxWireCodec.encode(bounded)));
    expect(raw, isNot(contains('kind')));
  });

  test('maximal escaped sources fit worker request bound', () {
    final source = String.fromCharCode(0) * PythonSyntaxRequest.maxFileBytes;
    final bounded = PythonSyntaxRequest({
      'main.py': source,
      'test_main.py': source.substring(
        0,
        PythonSyntaxRequest.maxTotalBytes - source.length,
      ),
    });
    expect(
      PythonSyntaxWireCodec.encode(bounded).length,
      lessThanOrEqualTo(PythonSyntaxWireCodec.maxRequestBytes),
    );
  });

  test('fragmented UTF8 reply stays source bound and grants no execution', () {
    final value = collect(utf8.encode('${reply()}\n')).finish(exitCode: 0);
    expect(value.status, PythonSyntaxStatus.syntaxError);
    expect(value.diagnostics.single.message, 'Unicode 😀');
    expect(value.grantsExecution, false);
  });

  for (final raw in [
    '',
    reply(),
    '${reply()}\n\n',
    '${reply()}\n{}\n',
    '${reply()}\r\n',
  ]) {
    test('incomplete or multiple wire lines refused: ${raw.length}', () {
      expect(
        () => collect(utf8.encode(raw)).finish(exitCode: 0),
        throwsFormatException,
      );
    });
  }

  test('exact stdout byte limit accepts one clean response', () {
    final raw = reply();
    final padding = ' ' * (16384 - utf8.encode(raw).length - 1);
    final bytes = utf8.encode('$raw$padding\n');
    expect(bytes.length, 16384);
    expect(
      collect(bytes).finish(exitCode: 0).status,
      PythonSyntaxStatus.syntaxError,
    );
  });

  test('malformed UTF8 and stale replies never become evidence', () {
    expect(() => collect([255, 10]).finish(exitCode: 0), throwsFormatException);
    expect(
      () =>
          collect(utf8.encode('${reply(digest: '0' * 64)}\n'))
              .finish(exitCode: 0),
      throwsFormatException,
    );
  });

  test('nonzero exit refuses an otherwise valid report', () {
    expect(
      () => collect(utf8.encode('${reply()}\n')).finish(exitCode: 2),
      throwsFormatException,
    );
  });

  test('stderr stays separate and invalidates an otherwise valid report', () {
    final collector = PythonSyntaxReplyCollector(request);
    collector.addStdout(utf8.encode('${reply()}\n'));
    collector.addStderr(utf8.encode('warning'));
    collector.closeStdout();
    collector.closeStderr();
    expect(() => collector.finish(exitCode: 0), throwsFormatException);
  });

  test('both channels must settle; early finish is permanently refused', () {
    final collector = PythonSyntaxReplyCollector(request);
    collector.addStdout(utf8.encode('${reply()}\n'));
    collector.closeStdout();
    expect(() => collector.finish(exitCode: 0), throwsFormatException);
    expect(collector.closeStderr, throwsFormatException);
  });

  test(
    'channel limits include all chunks and reject before retaining overflow',
    () {
      final stdout = PythonSyntaxReplyCollector(request);
      stdout.addStdout(List.filled(16384, 32));
      expect(() => stdout.addStdout([10]), throwsFormatException);
      final stderr = PythonSyntaxReplyCollector(request);
      stderr.addStderr(
        List.filled(PythonSyntaxReplyCollector.maxStderrBytes, 0),
      );
      expect(() => stderr.addStderr([0]), throwsFormatException);
    },
  );

  for (final byte in [-1, 256]) {
    test('out of range bytes refused on both channels: $byte', () {
      expect(
        () => PythonSyntaxReplyCollector(request).addStdout([byte]),
        throwsFormatException,
      );
      expect(
        () => PythonSyntaxReplyCollector(request).addStderr([byte]),
        throwsFormatException,
      );
    });
  }

  test('copied chunks cannot mutate collected reply', () {
    final bytes = utf8.encode('${reply()}\n');
    final collector = PythonSyntaxReplyCollector(request)..addStdout(bytes);
    bytes.fillRange(0, bytes.length, 255);
    collector.closeStdout();
    collector.closeStderr();
    expect(
      collector.finish(exitCode: 0).status,
      PythonSyntaxStatus.syntaxError,
    );
  });

  test('late data and duplicate closure poison the reply', () {
    final collector = PythonSyntaxReplyCollector(request);
    collector.addStdout(utf8.encode('${reply()}\n'));
    collector.closeStdout();
    expect(() => collector.addStdout([]), throwsFormatException);
    expect(collector.closeStdout, throwsFormatException);
    expect(() => collector.finish(exitCode: 0), throwsFormatException);
  });

  test('abort and repeated completion refuse further evidence', () {
    final aborted = collect(utf8.encode('${reply()}\n'))..abort();
    expect(() => aborted.finish(exitCode: 0), throwsFormatException);
    final done = collect(utf8.encode('${reply()}\n'));
    done.finish(exitCode: 0);
    expect(() => done.finish(exitCode: 0), throwsFormatException);
    expect(() => done.addStderr([]), throwsFormatException);
  });
}
