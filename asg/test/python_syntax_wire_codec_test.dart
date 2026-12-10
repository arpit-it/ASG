// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:collection';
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
    expect(
      PythonSyntaxWireCodec.encodeSupervisorWorkerRequest(
        PythonSyntaxWireCodec.encode(bounded),
      ),
      PythonSyntaxWireCodec.encodeSupervisorRequest(bounded),
    );
    final raw = jsonDecode(utf8.decode(PythonSyntaxWireCodec.encode(bounded)));
    expect(raw, isNot(contains('kind')));
  });

  test(
    'canonical raw input bridges to the identical typed supervisor frame',
    () {
      final raw = PythonSyntaxWireCodec.encode(request);
      final frame = PythonSyntaxWireCodec.encodeSupervisorWorkerRequest(raw);
      expect(frame, PythonSyntaxWireCodec.encodeSupervisorRequest(request));
      expect(() => frame.clear(), throwsUnsupportedError);
      expect(raw, PythonSyntaxWireCodec.encode(request));
    },
  );

  test(
    'raw bridge refuses ambiguity and stale identity with generic errors',
    () {
      final raw = utf8.decode(PythonSyntaxWireCodec.encode(request));
      final stale = raw.replaceFirst(request.digest, '0' * 64);
      final duplicate = raw.replaceFirst('{', '{"version":1,');
      final extra = raw.replaceFirst('{', '{"extra":0,');
      for (final bytes in <List<int>>[
        [],
        [256],
        [-1],
        [255],
        utf8.encode('$raw\n'),
        utf8.encode(' $raw'),
        List<int>.filled(PythonSyntaxWireCodec.maxRequestBytes + 1, 0),
        utf8.encode(raw.replaceFirst('"version":1', '"version":true')),
        utf8.encode(stale),
        utf8.encode(duplicate),
        utf8.encode(extra),
        PythonSyntaxWireCodec.encodeSupervisorRequest(request),
        PythonSyntaxWireCodec.encodeSupervisorStop(),
      ]) {
        expect(
          () => PythonSyntaxWireCodec.encodeSupervisorWorkerRequest(bytes),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'Python syntax raw input was refused.',
            ),
          ),
        );
      }
    },
  );

  test(
    'raw bridge rejects decoded schema and canonical encoding alternatives',
    () {
      final raw = utf8.decode(PythonSyntaxWireCodec.encode(request));
      final alternatives = [
        raw.replaceFirst('"main.py"', r'"\u006dain.py"'),
        raw.replaceFirst('"version":1', '"version":1.0'),
        raw.replaceFirst('"files":{', '"files":{"main.py":"PRIVATE",'),
        jsonEncode({
          'files': request.files,
          'requestDigest': request.digest,
          'version': 1,
        }),
        for (final files in [
          null,
          [],
          {'main.py': 7},
          {'other.py': 'PRIVATE'},
        ])
          jsonEncode({
            'version': 1,
            'requestDigest': request.digest,
            'files': files,
          }),
        jsonEncode({'version': 1, 'requestDigest': 7, 'files': request.files}),
      ];
      for (final raw in alternatives) {
        expect(
          () => PythonSyntaxWireCodec.encodeSupervisorWorkerRequest(
            utf8.encode(raw),
          ),
          throwsFormatException,
        );
      }
    },
  );

  test('raw snapshot is bounded and does not borrow mutable bytes', () {
    final raw = PythonSyntaxWireCodec.encode(request).toList();
    final input = IndexedBytes(raw);
    final frame = PythonSyntaxWireCodec.encodeSupervisorWorkerRequest(input);
    expect(input.reads, raw.length);
    raw.fillRange(0, raw.length, 0);
    expect(frame, PythonSyntaxWireCodec.encodeSupervisorRequest(request));
    final oversized = IndexedBytes(
      [],
      reportedLength: PythonSyntaxWireCodec.maxRequestBytes + 1,
    );
    expect(
      () => PythonSyntaxWireCodec.encodeSupervisorWorkerRequest(oversized),
      throwsFormatException,
    );
    expect(oversized.reads, 0);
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

/// Bounded-index fixture: a bridge must not enumerate an unbounded iterator.
class IndexedBytes extends ListBase<int> {
  IndexedBytes(this.storage, {this.reportedLength});
  final List<int> storage;
  final int? reportedLength;
  int reads = 0;
  @override
  int get length => reportedLength ?? storage.length;
  @override
  set length(int value) => throw UnsupportedError('immutable');
  @override
  int operator [](int index) {
    reads++;
    return storage[index];
  }

  @override
  void operator []=(int index, int value) =>
      throw UnsupportedError('immutable');
  @override
  Iterator<int> get iterator =>
      throw StateError('unbounded iterator forbidden');
}
