// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/services/model_hardware_native.dart';
import 'package:asg/models/model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

class _OwnedProbeProcess extends Fake implements Process {
  _OwnedProbeProcess({
    bool exited = false,
    this.killFails = false,
    String output = '',
    Stream<List<int>>? outputStream,
    Stream<List<int>>? errorStream,
  }) : stdout = outputStream ?? Stream.value(utf8.encode(output)),
       stderr = errorStream ?? const Stream.empty() {
    if (exited) _exit.complete(0);
  }
  final _exit = Completer<int>();
  final bool killFails;
  int kills = 0, exitReads = 0;
  @override
  final Stream<List<int>> stdout, stderr;
  @override
  Future<int> get exitCode {
    exitReads++;
    return _exit.future;
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills++;
    if (killFails) throw StateError('PRIVATE_KILL');
    if (_exit.isCompleted) return false;
    _exit.complete(-9);
    return true;
  }
}

Future<Object> _outcome(Future<String> operation) async {
  try {
    return await operation;
  } catch (error) {
    return error;
  }
}

void main() {
  test(
    'malformed architecture flags stay unknown before memory probes',
    () async {
      for (final flag in [
        '',
        ' ',
        '2',
        '-1',
        '01',
        '1.0',
        'true',
        '1\n0',
        'PRIVATE',
      ]) {
        final calls = <String>[];
        final result = await probeModelHardware(
          isMacOS: true,
          runProbe: (command, args) async {
            calls.add(command);
            return args.lastOrNull == 'hw.optional.arm64'
                ? flag
                : '38654705664';
          },
        );
        expect(result.appleSilicon, isFalse);
        expect(result.memoryBytes, isNull, reason: flag);
        expect(result.availableBytes, isNull, reason: flag);
        expect(result.detail, contains('Hardware detection failed'));
        expect(result.detail, isNot(contains('PRIVATE')));
        expect(result.detail, isNot(contains('Intel')));
        expect(calls, ['/usr/sbin/sysctl']);
      }
    },
  );

  test(
    'valid architecture flags preserve Apple Silicon and Intel observations',
    () async {
      for (final flag in ['0', '1']) {
        final result = await probeModelHardware(
          isMacOS: true,
          runProbe: (command, args) async => command.endsWith('vm_stat')
              ? 'Mach Virtual Memory Statistics: (page size of 16384 bytes)\n'
                    'Pages free: 1.\nPages inactive: 2.\nPages speculative: 3.'
              : args.last == 'hw.optional.arm64'
              ? ' $flag\n'
              : '38654705664',
        );
        expect(result.appleSilicon, flag == '1');
        expect(result.memoryBytes, 38654705664);
        expect(result.availableBytes, 6 * 16384);
        expect(
          result.detail,
          contains(flag == '1' ? 'Apple Silicon' : 'Intel'),
        );
      }
    },
  );

  test('pending launch times out and late owned handle is reaped', () async {
    final launch = Completer<Process>();
    var completed = false;
    final result =
        _outcome(
          runHardwareProbe(
            '/fixture',
            [],
            timeout: const Duration(milliseconds: 20),
            start: (_, _) => launch.future,
          ),
        ).then((value) {
          completed = true;
          return value;
        });
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final beforeRelease = completed;
    final child = _OwnedProbeProcess();
    launch.complete(child);
    final value = await result.timeout(const Duration(seconds: 2));
    await child.exitCode.timeout(const Duration(seconds: 2));
    expect(beforeRelease, isTrue);
    expect(value, isA<StateError>());
    expect(child.kills, 1);
  });

  test(
    'late completed handle cannot publish output or receive another signal',
    () async {
      final launch = Completer<Process>();
      final result = _outcome(
        runHardwareProbe(
          '/fixture',
          [],
          timeout: const Duration(milliseconds: 20),
          start: (_, _) => launch.future,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final child = _OwnedProbeProcess(exited: true, output: 'PRIVATE');
      launch.complete(child);
      final value = await result.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      expect(value, isA<StateError>());
      expect(value.toString(), isNot(contains('PRIVATE')));
      expect(child.exitReads, greaterThan(0));
      expect(child.kills, 0);
    },
  );

  test(
    'late launch failure stays observed and private after timeout',
    () async {
      final launch = Completer<Process>();
      var completed = false;
      final result =
          _outcome(
            runHardwareProbe(
              '/fixture',
              [],
              timeout: const Duration(milliseconds: 20),
              start: (_, _) => launch.future,
            ),
          ).then((value) {
            completed = true;
            return value;
          });
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final beforeRelease = completed;
      launch.completeError(ProcessException('PRIVATE', [], 'PRIVATE'));
      final value = await result.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      expect(beforeRelease, isTrue);
      expect(value, isA<StateError>());
      expect(value.toString(), isNot(contains('PRIVATE')));
    },
  );

  test(
    'capture cleanup errors stay private and both readers are cancelled',
    () async {
      var outputCancels = 0, errorCancels = 0;
      final output = StreamController<List<int>>(
        onCancel: () {
          outputCancels++;
          return Future<void>.error(StateError('PRIVATE_OUTPUT_CANCEL'));
        },
      );
      final errors = StreamController<List<int>>(
        onCancel: () {
          errorCancels++;
          return Future<void>.error(StateError('PRIVATE_ERROR_CANCEL'));
        },
      );
      final child = _OwnedProbeProcess(
        exited: true,
        outputStream: output.stream,
        errorStream: errors.stream,
      );
      final value = await _outcome(
        runHardwareProbe(
          '/fixture',
          [],
          timeout: const Duration(milliseconds: 20),
          start: (_, _) => Future.value(child),
        ),
      );
      expect(value, isA<StateError>());
      expect(value.toString(), isNot(contains('PRIVATE')));
      expect(outputCancels, 1);
      expect(errorCancels, 1);
      expect(child.kills, 0);
      unawaited(output.close());
      unawaited(errors.close());
    },
  );

  testWidgets(
    'stalled reader cleanup has one bounded grace and stays private',
    (tester) async {
      var outputCancels = 0, errorCancels = 0;
      final outputCleanup = Completer<void>();
      final errorCleanup = Completer<void>();
      final output = StreamController<List<int>>(
        onCancel: () {
          outputCancels++;
          return outputCleanup.future;
        },
      );
      final errors = StreamController<List<int>>(
        onCancel: () {
          errorCancels++;
          return errorCleanup.future;
        },
      );
      final child = _OwnedProbeProcess(
        exited: true,
        outputStream: output.stream,
        errorStream: errors.stream,
      );
      Object? result;
      unawaited(
        _outcome(
          runHardwareProbe(
            '/fixture',
            [],
            timeout: const Duration(milliseconds: 20),
            start: (_, _) => Future.value(child),
          ),
        ).then<void>((value) {
          result = value;
        }),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      final bothRequested = outputCancels == 1 && errorCancels == 1;
      await tester.pump(const Duration(seconds: 2));
      final boundedResult = result;
      // Settle owned fixtures even on baseline failure; late errors stay observed.
      outputCleanup.completeError(StateError('PRIVATE_OUTPUT_CLEANUP'));
      errorCleanup.completeError(StateError('PRIVATE_ERROR_CLEANUP'));
      await tester.pump();
      unawaited(output.close());
      unawaited(errors.close());
      await tester.pump();
      expect(bothRequested, isTrue);
      expect(boundedResult, isA<StateError>());
      expect(boundedResult.toString(), isNot(contains('PRIVATE')));
      expect(child.kills, 0);
    },
  );

  for (final overflow in [true, false]) {
    test(
      'callback termination errors stay private for overflow=$overflow',
      () async {
        var outputCancels = 0, errorCancels = 0;
        final output = StreamController<List<int>>(
          onCancel: () {
            outputCancels++;
          },
        );
        final errors = StreamController<List<int>>(
          onCancel: () {
            errorCancels++;
          },
        );
        final child = _OwnedProbeProcess(
          killFails: true,
          outputStream: output.stream,
          errorStream: errors.stream,
        );
        final escaped = <Object>[];
        final done = Completer<Object>();
        runZonedGuarded(() async {
          final result = _outcome(
            runHardwareProbe(
              '/fixture',
              [],
              timeout: const Duration(milliseconds: 30),
              maxOutputBytes: 1,
              start: (_, _) => Future.value(child),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          if (overflow) {
            output.add([1, 2]);
          } else {
            errors.addError(StateError('PRIVATE_STREAM'));
          }
          done.complete(await result);
        }, (error, _) => escaped.add(error));
        final value = await done.future.timeout(const Duration(seconds: 1));
        expect(escaped, isEmpty);
        expect(value, isA<StateError>());
        expect(value.toString(), isNot(contains('PRIVATE')));
        expect(child.kills, 2);
        expect(outputCancels, 1);
        expect(errorCancels, 1);
        unawaited(output.close());
        unawaited(errors.close());
      },
    );
  }

  test('synchronous launch errors are sanitized', () async {
    final value = await _outcome(
      runHardwareProbe(
        '/fixture',
        [],
        start: (_, _) => throw ProcessException('PRIVATE', [], 'PRIVATE'),
      ),
    );
    expect(value, isA<StateError>());
    expect(value.toString(), isNot(contains('PRIVATE')));
  });

  test('launch work consumes the same total deadline as capture', () async {
    final child = _OwnedProbeProcess(exited: true, output: '42');
    final value = await _outcome(
      runHardwareProbe(
        '/fixture',
        [],
        timeout: const Duration(milliseconds: 10),
        start: (_, _) {
          final clock = Stopwatch()..start();
          while (clock.elapsed < const Duration(milliseconds: 30)) {}
          return Future.value(child);
        },
      ),
    );
    expect(value, isA<StateError>());
    expect(child.kills, 0);
  });

  test('expired budget refuses before requesting any process', () async {
    for (final timeout in [Duration.zero, const Duration(milliseconds: -1)]) {
      var starts = 0;
      final value = await _outcome(
        runHardwareProbe(
          '/fixture',
          [],
          timeout: timeout,
          start: (_, _) {
            starts++;
            return Future.value(_OwnedProbeProcess(exited: true));
          },
        ),
      );
      expect(value, isA<StateError>());
      expect(starts, 0);
    }
  });

  test(
    'fast completed helper retains output without a cleanup signal',
    () async {
      final child = _OwnedProbeProcess(exited: true, output: '42');
      expect(
        await runHardwareProbe(
          '/fixture',
          [],
          start: (_, _) => Future.value(child),
        ),
        '42',
      );
      expect(child.kills, 0);
    },
  );

  test(
    'late native helper is reaped after launch deadline without publishing',
    () async {
      final launch = Completer<Process>();
      final result = _outcome(
        runHardwareProbe(
          '/bin/sleep',
          ['30'],
          timeout: const Duration(milliseconds: 20),
          start: (_, _) => launch.future,
        ),
      );
      expect(
        await result.timeout(const Duration(seconds: 2)),
        isA<StateError>(),
      );
      Process? child;
      var reaped = false;
      try {
        child = await Process.start('/bin/sleep', ['30'], runInShell: false);
        launch.complete(child);
        final exit = await child.exitCode.timeout(const Duration(seconds: 2));
        reaped = true;
        expect(exit, isNot(0));
      } finally {
        if (child != null && !reaped) {
          child.kill(ProcessSignal.sigkill);
          await child.exitCode.timeout(const Duration(seconds: 2));
        }
      }
    },
    skip: Platform.isWindows,
  );

  test('actual macOS read-only snapshot preserves detected memory', () async {
    final result = await probeModelHardware();
    expect(result.memoryBytes, greaterThan(0));
    expect(result.availableBytes, anyOf(isNull, greaterThanOrEqualTo(0)));
  }, skip: !Platform.isMacOS);

  test(
    'fixed helper captures stdout, discards stderr and checks exit',
    () async {
      expect(
        await runHardwareProbe('/bin/sh', [
          '-c',
          'printf 42; printf PRIVATE >&2',
        ]),
        '42',
      );
      await expectLater(
        runHardwareProbe('/bin/sh', ['-c', 'printf PRIVATE >&2; exit 7']),
        throwsA(
          isA<StateError>().having(
            (e) => e.toString(),
            'sanitized',
            isNot(contains('PRIVATE')),
          ),
        ),
      );
    },
    skip: Platform.isWindows,
  );
  for (final script in [
    'exec /bin/sleep 30',
    'while :; do printf 1234567890; done',
    'while :; do printf PRIVATE >&2; done',
  ]) {
    test('owned helper is reaped for $script', () async {
      Process? child;
      final clock = Stopwatch()..start();
      await expectLater(
        runHardwareProbe(
          '/bin/sh',
          ['-c', script],
          timeout: script.startsWith('exec')
              ? const Duration(milliseconds: 200)
              : const Duration(seconds: 30),
          maxOutputBytes: 1024,
          start: (executable, arguments) async => child = await Process.start(
            executable,
            arguments,
            runInShell: false,
          ),
        ),
        throwsStateError,
      );
      expect(child, isNotNull);
      expect(
        await child!.exitCode.timeout(const Duration(milliseconds: 200)),
        isNot(0),
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    }, skip: Platform.isWindows);
  }
  test('failed headroom keeps total and normal snapshot remains usable', () async {
    for (final fail in [true, false]) {
      final calls = <List<String>>[];
      final result = await probeModelHardware(
        isMacOS: true,
        runProbe: (command, args) async {
          calls.add([command, ...args]);
          if (command.endsWith('vm_stat')) {
            if (fail) throw StateError('PRIVATE /path');
            return 'Mach Virtual Memory Statistics: (page size of 16384 bytes)\nPages free: 10.\nPages inactive: 20.\nPages speculative: 30.\n';
          }
          return args.last == 'hw.memsize' ? '38654705664\n' : '1\n';
        },
      );
      expect(result.appleSilicon, isTrue);
      expect(result.memoryBytes, 38654705664);
      expect(result.availableBytes, fail ? null : 60 * 16384);
      expect(result.detail, isNot(contains('PRIVATE')));
      expect(calls, [
        ['/usr/sbin/sysctl', '-n', 'hw.optional.arm64'],
        ['/usr/sbin/sysctl', '-n', 'hw.memsize'],
        ['/usr/bin/vm_stat'],
      ]);
    }
  });
  test('malformed memory observations remain unavailable without losing host identity', () async {
    const header = 'Mach Virtual Memory Statistics: (page size of 16384 bytes)';
    const counters =
        'Pages free: 10.\nPages inactive: 20.\nPages speculative: 30.';
    for (final report in [
      header,
      '$header\nPages free: 10.\nPages inactive: 20.',
      '$header\n$counters\nPages free: 9.',
      '$header\n$counters\nPages free: PRIVATE',
      '$header\n${counters.replaceFirst('10.', '10.PRIVATE')}',
      '$header\n${counters.replaceFirst('10.', '-10.')}',
      '$header\n${counters.replaceFirst('10.', '999999999999999999999999999999.')}',
      '${header.replaceFirst('16384', '0')}\n$counters',
      '$header\n$header\n$counters',
      '$header\n${counters.replaceFirst('10.', '3000000.')}',
    ]) {
      final result = await probeModelHardware(
        isMacOS: true,
        runProbe: (command, args) async => command.endsWith('vm_stat')
            ? report
            : args.last == 'hw.memsize'
            ? '38654705664'
            : '1',
      );
      expect(result.appleSilicon, isTrue);
      expect(result.memoryBytes, 38654705664);
      expect(result.availableBytes, isNull, reason: report);
      expect(result.detail, isNot(contains('PRIVATE')));
      final assessment = ModelAssessment.assess(
        result,
        ModelCatalogMetadata(
          revision: 'revision',
          license: 'license',
          architecture: 'Qwen3_5ForConditionalGeneration',
          bits: 4,
          mlxFormat: true,
          weightBytes: gib,
          downloadBytes: gib,
          checkedAt: DateTime.utc(2026),
        ),
      );
      expect(assessment.fit, ModelFit.memoryPressure);
      expect(assessment.detail, contains('unknown'));
    }
  });
  test('nonpositive or overflowing total memory is unknown; real zero headroom is valid', () async {
    for (final total in [
      '0',
      '-1',
      '+38654705664',
      '0x900000000',
      '999999999999999999999999',
      'PRIVATE',
      '38654705664',
    ]) {
      final result = await probeModelHardware(
        isMacOS: true,
        runProbe: (command, args) async => command.endsWith('vm_stat')
            ? 'Mach Virtual Memory Statistics: (page size of 16384 bytes)\nPages free: 0.\nPages inactive: 0.\nPages speculative: 0.\n'
            : args.last == 'hw.memsize'
            ? total
            : '1',
      );
      expect(result.appleSilicon, isTrue);
      expect(result.memoryBytes, total == '38654705664' ? 38654705664 : null);
      expect(result.availableBytes, total == '38654705664' ? 0 : null);
      expect(result.detail, isNot(contains('PRIVATE')));
    }
  });
  test('failed host probe and unsupported hosts never expose errors', () async {
    var calls = 0;
    Future<String> fail(String _, List<String> _) async {
      calls++;
      throw StateError('PRIVATE /path');
    }

    expect(
      (await probeModelHardware(isMacOS: false, runProbe: fail)).memoryBytes,
      isNull,
    );
    expect(calls, 0);
    final unknown = await probeModelHardware(isMacOS: true, runProbe: fail);
    expect(unknown.memoryBytes, isNull);
    expect(unknown.availableBytes, isNull);
    expect(unknown.detail, isNot(contains('PRIVATE')));
    expect(calls, 1);
  });
}
