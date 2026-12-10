// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/python/python_syntax_review.dart';
import 'package:asg/services/python/python_syntax_reply_channels.dart';

class _Channels {
  final request = PythonSyntaxRequest({'main.py': 'print("😀")\n'});
  final out = StreamController<List<int>>();
  final err = StreamController<List<int>>();
  final exit = Completer<int>();
  int refused = 0;
  bool settled = false;
  Object? failure;
  PythonSyntaxReport? report;
  late final Future<void> done;

  String get raw =>
      '${jsonEncode({'version': 1, 'requestDigest': request.digest, 'status': 'parsed', 'parserVersion': '3.12.8', 'diagnostics': []})}\n';

  void start({bool callbackThrows = false}) {
    done =
        PythonSyntaxReplyChannels.read(
              request: request,
              stdout: out.stream,
              stderr: err.stream,
              exitCode: exit.future,
              onRefused: () {
                refused++;
                if (callbackThrows) throw StateError('Owner failed');
              },
            )
            .then<void>(
              (value) {
                report = value;
              },
              onError: (Object e) {
                failure = e;
              },
            )
            .whenComplete(() {
              settled = true;
            });
  }

  Future<void> close({int code = 0}) async {
    if (!exit.isCompleted) exit.complete(code);
    await Future.wait([out.close(), err.close()]);
    await done;
  }
}

Future<void> _tick() => Future<void>.delayed(Duration.zero);

void main() {
  test('exit plus stdout EOF does not pass before stderr settles', () async {
    final c = _Channels()..start();
    c.out.add(utf8.encode(c.raw));
    c.exit.complete(0);
    await c.out.close();
    await _tick();
    expect(c.settled, false);
    expect(c.report, null);
    c.err.add(utf8.encode('late warning'));
    await _tick();
    expect(c.refused, 1);
    expect(c.settled, false);
    await c.err.close();
    await c.done;
    expect(c.failure, isFormatException);
  });

  test('both EOFs do not pass before successful exit', () async {
    final c = _Channels()..start();
    for (final b in utf8.encode(c.raw)) {
      c.out.add([b]);
    }
    await Future.wait([c.out.close(), c.err.close()]);
    await _tick();
    expect(c.settled, false);
    c.exit.complete(0);
    await c.done;
    expect(c.failure, null);
    expect(c.report!.status, PythonSyntaxStatus.parsed);
    expect(c.report!.grantsExecution, false);
    expect(c.refused, 0);
  });

  for (final code in [-1, 2, 3, 130]) {
    test(
      'exit $code immediately refuses but waits for both channels',
      () async {
        final c = _Channels()..start();
        c.exit.complete(code);
        await _tick();
        expect(c.refused, 1);
        expect(c.settled, false);
        c.out.add(utf8.encode(c.raw));
        await c.close();
        expect(c.failure, isFormatException);
        expect(c.report, null);
        expect(c.refused, 1);
      },
    );
  }

  for (final exitFirst in [false, true]) {
    test('buffered replay around failed exit drains both channels ($exitFirst)', () async {
      final c = _Channels()..start();
      final raw = utf8.encode(c.raw);
      if (!exitFirst) {
        c.out.add(raw.sublist(0, 2));
        await _tick();
        expect(c.settled, false);
      }
      c.exit.complete(3);
      await _tick();
      expect(c.refused, 1);
      expect(c.settled, false);
      if (exitFirst) c.out.add(raw.sublist(0, 2));
      // A buffered retry may resend the full payload after an uncertain prefix.
      c.out.add(raw);
      c.err.add(utf8.encode('Python syntax worker failed.\n'));
      await c.out.close();
      await _tick();
      expect(c.settled, false);
      await c.err.close();
      await c.done;
      expect(c.failure, isFormatException);
      expect(c.report, null);
      expect(c.refused, 1);
    });
  }

  test('exit errors observed while output remains open', () async {
    final c = _Channels()..start();
    c.exit.completeError(StateError('private exit details'));
    await _tick();
    expect(c.refused, 1);
    expect(c.settled, false);
    await c.close();
    expect(c.failure.toString(), isNot(contains('private')));
  });

  for (final stderr in [false, true]) {
    test(
      'stream error on stderr=$stderr refuses once and waits for owner',
      () async {
        final c = _Channels()..start();
        (stderr ? c.err : c.out).addError(StateError('stream error'));
        await _tick();
        expect(c.refused, 1);
        expect(c.settled, false);
        // The other channel still drains; no later valid-looking data can pass.
        (stderr ? c.out : c.err).add(List.filled(20000, 0));
        await c.close();
        expect(c.failure, isFormatException);
        expect(c.report, null);
        expect(c.refused, 1);
      },
    );
  }

  test('stdout overflow immediately notifies before exit/EOF', () async {
    final c = _Channels()..start();
    c.out.add(List.filled(16385, 32));
    await _tick();
    expect(c.refused, 1);
    expect(c.settled, false);
    c.err.add([1]);
    c.out.add(utf8.encode(c.raw));
    await c.close();
    expect(c.failure, isFormatException);
    expect(c.refused, 1);
  });

  test('empty stderr chunks are harmless but any error bytes refuse', () async {
    final c = _Channels()..start();
    c.err.add([]);
    await _tick();
    expect(c.refused, 0);
    c.err.add([255]);
    await _tick();
    expect(c.refused, 1);
    await c.close();
    expect(c.failure, isFormatException);
  });

  test('throwing refusal callback cannot hide remaining exit errors', () async {
    final c = _Channels()..start(callbackThrows: true);
    c.err.add([1]);
    await _tick();
    expect(c.refused, 1);
    c.exit.completeError(StateError('late error'));
    await c.close();
    expect(c.refused, 1);
    expect(c.failure, isFormatException);
  });

  for (final bytes in [
    [255, 10],
    utf8.encode('{}\n'),
    <int>[],
  ]) {
    test(
      'malformed completed reply refuses without evidence ${bytes.length}',
      () async {
        final c = _Channels()..start();
        c.out.add(bytes);
        await c.close();
        expect(c.refused, 1);
        expect(c.failure, isFormatException);
        expect(c.report, null);
      },
    );
  }

  test(
    'async owner notification failure is observed before refusal settles',
    () async {
      final c = _Channels();
      final notified = Completer<void>();
      var settled = false;
      final done =
          PythonSyntaxReplyChannels.read(
                request: c.request,
                stdout: c.out.stream,
                stderr: c.err.stream,
                exitCode: c.exit.future,
                onRefused: () async {
                  c.refused++;
                  await notified.future;
                  throw StateError('async owner failure');
                },
              )
              .then<void>(
                (_) {
                  fail('Must refuse');
                },
                onError: (Object error) {
                  expect(error, isFormatException);
                },
              )
              .whenComplete(() {
                settled = true;
              });
      c.err.add([1]);
      c.exit.complete(0);
      await Future.wait([c.out.close(), c.err.close()]);
      await _tick();
      expect(c.refused, 1);
      expect(settled, false);
      notified.complete();
      await done;
      expect(settled, true);
    },
  );

  test(
    'stream error notifies before pending subscription cancellation',
    () async {
      final c = _Channels();
      final cancellation = Completer<void>();
      var cancelled = 0, refused = 0, settled = false;
      final errors = StreamController<List<int>>(
        onCancel: () {
          cancelled++;
          return cancellation.future;
        },
      );
      final done =
          PythonSyntaxReplyChannels.read(
                request: c.request,
                stdout: c.out.stream,
                stderr: errors.stream,
                exitCode: c.exit.future,
                onRefused: () {
                  refused++;
                },
              )
              .then<void>(
                (_) {
                  fail('Must refuse');
                },
                onError: (Object error) {
                  expect(error, isFormatException);
                },
              )
              .whenComplete(() {
                settled = true;
              });
      errors.addError(StateError('worker error'));
      await _tick();
      expect(refused, 1);
      expect(cancelled, 0);
      expect(settled, false);
      // Error does not unsubscribe; the owner can drain and settle the channel.
      errors.add([1]);
      c.exit.complete(0);
      await c.out.close();
      final closed = errors.close();
      cancellation.complete();
      await closed;
      await done;
      expect(refused, 1);
      c.err.stream.listen((_) {});
      await c.err.close();
    },
  );

  test('cold streams already completed before reader are supported', () async {
    final request = PythonSyntaxRequest({'main.py': 'x=1'});
    var refused = 0;
    final report = await PythonSyntaxReplyChannels.read(
      request: request,
      stdout: Stream.value(
        utf8.encode(
          '${jsonEncode({'version': 1, 'requestDigest': request.digest, 'status': 'parsed', 'parserVersion': '3.12.8', 'diagnostics': []})}\n',
        ),
      ),
      stderr: const Stream.empty(),
      exitCode: Future.value(0),
      onRefused: () {
        refused++;
      },
    );
    expect(report.grantsExecution, false);
    expect(refused, 0);
  });
}
