// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/services/generation_process_capture.dart';
import 'package:flutter_test/flutter_test.dart';

class _CaptureProcess extends Fake implements Process {
  _CaptureProcess({
    Future<void> Function()? outputCleanup,
    Future<void> Function()? errorCleanup,
  }) {
    output = StreamController<List<int>>(
      onCancel: () {
        outputCancels++;
        return outputCleanup?.call();
      },
    );
    errors = StreamController<List<int>>(
      onCancel: () {
        errorCancels++;
        return errorCleanup?.call();
      },
    );
  }

  late final StreamController<List<int>> output, errors;
  final exit = Completer<int>();
  int outputCancels = 0, errorCancels = 0, kills = 0;

  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
  @override
  Future<int> get exitCode => exit.future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills++;
    return false;
  }

  void finish([List<int> bytes = const [52, 50]]) {
    output.add(bytes);
    unawaited(output.close());
    unawaited(errors.close());
    exit.complete(0);
  }
}

class _FailedListenStream extends Stream<List<int>> {
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => throw StateError('PRIVATE subscription setup');
}

class _PartialCaptureProcess extends _CaptureProcess {
  @override
  Stream<List<int>> get stderr => _FailedListenStream();
}

Future<Object> _captureOutcome(Future<Object> operation) async {
  try {
    return await operation;
  } catch (error) {
    return error;
  }
}

void main() {
  Future<Process> start(String script, [List<String> arguments = const []]) =>
      Process.start('python3', ['-I', '-B', '-c', script, ...arguments]);
  Future<void> cleanup(Process process) async {
    process.kill(ProcessSignal.sigkill);
    await process.exitCode;
  }

  for (final observerThrows in [false, true]) {
    test(
      'two released pipes notify privately observerThrows=$observerThrows',
      () async {
        final process = _CaptureProcess();
        var released = false;
        final work = captureGenerationProcess(
          process,
          timeout: const Duration(seconds: 1),
          onOutputReleased: () {
            released = true;
            if (observerThrows) throw StateError('PRIVATE release observer');
          },
        );
        process.finish();
        final result = await work;
        expect(result.stdout, '42');
        expect(released, isTrue);
        expect(process.kills, 0);
      },
    );
  }

  test('partial subscription setup cannot confirm both output pipes', () async {
    final process = _PartialCaptureProcess();
    var released = false;
    final result = await _captureOutcome(
      captureGenerationProcess(
        process,
        timeout: const Duration(seconds: 1),
        onOutputReleased: () => released = true,
      ),
    );
    expect(result, isA<StateError>());
    expect(released, isFalse);
    expect(process.outputCancels, 1);
    process.finish();
  });

  testWidgets(
    'late successful pipe release observes without changing settled failure',
    (tester) async {
      final output = Completer<void>(), error = Completer<void>();
      final process = _CaptureProcess(
        outputCleanup: () => output.future,
        errorCleanup: () => error.future,
      );
      var released = false;
      Object? result;
      unawaited(
        _captureOutcome(
          captureGenerationProcess(
            process,
            timeout: const Duration(milliseconds: 20),
            onOutputReleased: () => released = true,
          ),
        ).then((value) => result = value),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(seconds: 2));
      final settled = result;
      expect(settled, isA<StateError>());
      expect(released, isFalse);
      output.complete();
      error.complete();
      process.finish();
      await tester.pump();
      expect(released, isTrue);
      expect(identical(result, settled), isTrue);
      expect(process.kills, 0);
    },
  );

  test('reader cleanup failures refuse privately and attempt both pipes', () async {
    final process = _CaptureProcess(
      outputCleanup: () => Future.error(StateError('PRIVATE_OUTPUT_CLEANUP')),
      errorCleanup: () => Future.error(StateError('PRIVATE_ERROR_CLEANUP')),
    );
    final cancellation = Completer<void>();
    var released = false;
    final operation = _captureOutcome(
      captureGenerationProcess(
        process,
        timeout: const Duration(seconds: 5),
        cancellation: cancellation.future,
        onOutputReleased: () => released = true,
      ),
    );
    cancellation.completeError(StateError('PRIVATE_CANCELLATION'));
    final result = await operation;
    process.finish();
    await Future<void>.delayed(Duration.zero);
    expect(process.outputCancels, 1);
    expect(process.errorCancels, 1);
    expect(released, isFalse);
    expect(process.kills, 0);
    expect(
      result,
      isA<StateError>().having(
        (error) => error.message,
        'private cleanup refusal',
        'Generation helper output cleanup failed. Process cleanup is required.',
      ),
    );
  });

  testWidgets('stalled reader cleanup cannot retain capture indefinitely', (
    tester,
  ) async {
    final outputCleanup = Completer<void>();
    final errorCleanup = Completer<void>();
    final process = _CaptureProcess(
      outputCleanup: () => outputCleanup.future,
      errorCleanup: () => errorCleanup.future,
    );
    Object? result;
    unawaited(
      _captureOutcome(
        captureGenerationProcess(
          process,
          timeout: const Duration(milliseconds: 20),
        ),
      ).then<void>((value) {
        result = value;
      }),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    final bothRequested =
        process.outputCancels == 1 && process.errorCancels == 1;
    await tester.pump(const Duration(seconds: 2));
    final boundedResult = result;
    outputCleanup.completeError(StateError('PRIVATE_LATE_OUTPUT_CLEANUP'));
    errorCleanup.completeError(StateError('PRIVATE_LATE_ERROR_CLEANUP'));
    process.finish();
    await tester.pump();
    expect(bothRequested, isTrue);
    expect(boundedResult, isA<StateError>());
    expect(boundedResult.toString(), isNot(contains('PRIVATE')));
    expect(process.kills, 0);
  });

  test(
    'active cancellation errors refuse privately without process control',
    () async {
      final process = _CaptureProcess();
      final escaped = <Object>[];
      final done = Completer<Object>();
      runZonedGuarded(() async {
        final cancellation = Completer<void>();
        final result = _captureOutcome(
          captureGenerationProcess(
            process,
            timeout: const Duration(seconds: 5),
            cancellation: cancellation.future,
          ),
        );
        cancellation.completeError(StateError('PRIVATE_CANCELLATION'));
        await Future<void>.delayed(Duration.zero);
        process.finish();
        done.complete(await result);
      }, (error, _) => escaped.add(error));
      final result = await done.future.timeout(const Duration(seconds: 1));
      expect(escaped, isEmpty);
      expect(
        result,
        isA<StateError>().having(
          (error) => error.message,
          'fixed cancellation failure',
          'Generation helper cancellation failed. Process cleanup is required.',
        ),
      );
      expect(process.outputCancels, 1);
      expect(process.errorCancels, 1);
      expect(process.kills, 0);
    },
  );

  for (final failed in [false, true]) {
    test('late cancellation errors preserve settled failure=$failed', () async {
      final process = _CaptureProcess();
      final escaped = <Object>[];
      final done = Completer<Object>();
      runZonedGuarded(() async {
        final cancellation = Completer<void>();
        final operation = _captureOutcome(
          captureGenerationProcess(
            process,
            timeout: const Duration(seconds: 5),
            cancellation: cancellation.future,
          ),
        );
        process.finish(
          failed ? List.filled(512 * 1024 + 1, 32) : const [52, 50],
        );
        final result = await operation;
        cancellation.completeError(StateError('PRIVATE_LATE_CANCELLATION'));
        await Future<void>.delayed(Duration.zero);
        done.complete(result);
      }, (error, _) => escaped.add(error));
      final result = await done.future.timeout(const Duration(seconds: 1));
      expect(escaped, isEmpty);
      if (failed) {
        expect(
          result,
          isA<FormatException>().having(
            (error) => error.message,
            'original output limit failure',
            'Generation helper exceeded its output limit.',
          ),
        );
      } else {
        expect(result, (exitCode: 0, stdout: '42', stderr: ''));
      }
      expect(process.outputCancels, 1);
      expect(process.errorCancels, 1);
      expect(process.kills, 0);
    });
  }

  test(
    'actual exit with retained descendant pipes observes whole deadline',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'asg retained pipes ',
      );
      final marker = File('${folder.path}/child');
      final process = await start(
        '''import os, sys, time
pid = os.fork()
if pid == 0:
    time.sleep(30)
    os._exit(0)
with open(sys.argv[1], 'w') as stream:
    stream.write(str(pid))
os._exit(0)
''',
        [marker.path],
      );
      int? child;
      try {
        expect(await process.exitCode.timeout(const Duration(seconds: 3)), 0);
        child = int.parse(await marker.readAsString());
        final watch = Stopwatch()..start();
        await expectLater(
          captureGenerationProcess(
            process,
            timeout: const Duration(milliseconds: 200),
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'private deadline',
              'Generation helper exceeded its deadline.',
            ),
          ),
        );
        expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      } finally {
        if (child != null) Process.killPid(child, ProcessSignal.sigkill);
        await cleanup(process);
        await folder.delete(recursive: true);
      }
    },
  );

  test('cancellation interrupts capture before the helper deadline', () async {
    final process = await start('import time; time.sleep(30)');
    final cancellation = Completer<void>();
    try {
      final captured = captureGenerationProcess(
        process,
        timeout: const Duration(seconds: 30),
        cancellation: cancellation.future,
      );
      final stopped = expectLater(captured, throwsStateError);
      cancellation.complete();
      await stopped.timeout(const Duration(seconds: 5));
    } finally {
      await cleanup(process);
    }
  });

  test(
    'aggregate stdout and stderr flood refused before exit, retry succeeds',
    () async {
      final process = await start('''import os, time
os.write(1, b'a' * 300000)
os.write(2, b'b' * 300000)
time.sleep(30)
''');
      try {
        await expectLater(
          captureGenerationProcess(
            process,
            timeout: const Duration(seconds: 3),
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'private ceiling',
              'Generation helper exceeded its output limit.',
            ),
          ),
        );
      } finally {
        await cleanup(process);
      }
      final retry = await start('print("retry")');
      try {
        final result = await captureGenerationProcess(
          retry,
          timeout: const Duration(seconds: 3),
        );
        expect(result.exitCode, 0);
        expect(result.stdout, 'retry\n');
      } finally {
        await cleanup(retry);
      }
    },
  );

  test(
    'valid escaped maximum tool output and split UTF8 preserve protocol',
    () async {
      final process = await start(r'''import json, os
value = json.dumps({'output': chr(0) * 65536, 'text': 'é🤖'}, ensure_ascii=False)
for byte in value.encode('utf-8'):
    os.write(1, bytes([byte]))
os.write(2, b'\xff')
''');
      try {
        final result = await captureGenerationProcess(
          process,
          timeout: const Duration(seconds: 10),
        );
        expect(result.exitCode, 0);
        final value = jsonDecode(result.stdout) as Map<String, dynamic>;
        expect(value['output'], '\u0000' * 65536);
        expect(value['text'], 'é🤖');
        expect(result.stderr, '\ufffd');
      } finally {
        await cleanup(process);
      }
    },
  );

  test(
    'invalid protocol UTF8 is rejected and nonzero stderr retained',
    () async {
      final invalid = await start(r"import os; os.write(1, b'\xff')");
      try {
        await expectLater(
          captureGenerationProcess(
            invalid,
            timeout: const Duration(seconds: 3),
          ),
          throwsFormatException,
        );
      } finally {
        await cleanup(invalid);
      }
      final failure = await start(
        "import sys; sys.stderr.write('tool unavailable'); sys.exit(7)",
      );
      try {
        final result = await captureGenerationProcess(
          failure,
          timeout: const Duration(seconds: 3),
        );
        expect(result.exitCode, 7);
        expect(result.stderr, 'tool unavailable');
      } finally {
        await cleanup(failure);
      }
    },
  );
}
