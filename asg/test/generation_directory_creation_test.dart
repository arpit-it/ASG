// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

@TestOn('mac-os || linux')
library;

// Controlled test support only. No Process.start or other command is invoked.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/generation_directory_failure.dart';
import 'package:asg/services/generation_directory_creation_native.dart';

class OwnedDirectoryProcess extends Fake implements Process {
  OwnedDirectoryProcess({
    this.exitOnTerm = true,
    this.exitOnKill = true,
    this.killFailure,
    this.outputCleanup,
    this.errorCleanup,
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
  final bool exitOnTerm, exitOnKill;
  final Object? killFailure;
  final Future<void> Function()? outputCleanup, errorCleanup;
  late final StreamController<List<int>> output, errors;
  final exit = Completer<int>();
  final signals = <ProcessSignal>[];
  int outputCancels = 0, errorCancels = 0;
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
  @override
  Future<int> get exitCode => exit.future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    signals.add(signal);
    if (killFailure != null) throw killFailure!;
    if ((signal == ProcessSignal.sigterm && exitOnTerm) ||
        (signal == ProcessSignal.sigkill && exitOnKill)) {
      finish(-signal.signalNumber);
    }
    return true;
  }

  void finish([int code = 0]) {
    if (!exit.isCompleted) exit.complete(code);
    if (!output.isClosed) unawaited(output.close());
    if (!errors.isClosed) unawaited(errors.close());
  }

  // Call only in test finally after the service result/counters were asserted.
  void releaseFixture() => finish();
}

class HeldDirectoryStart {
  final entered = Completer<void>();
  final delivery = Completer<Process>();
  final destinations = <String>[];
  Future<Process> call(String destination) {
    destinations.add(destination);
    if (!entered.isCompleted) entered.complete();
    return delivery.future;
  }
}

Future<Object?> directoryOutcome(Future<void> work) async {
  try {
    await work;
    return null;
  } catch (error) {
    return error;
  }
}

void main() {
  const first = '/fixture/first';
  const second = '/fixture/second';
  test('confirmed exit and pipe release finish the owned creation', () async {
    final process = OwnedDirectoryProcess();
    final starts = <String>[];
    final service = NativeGenerationDirectoryCreation(
      startDirectoryProcess: (path) async {
        starts.add(path);
        process.finish();
        return process;
      },
    );
    var guards = 0;
    await service.create(first, authorizeWrite: () => guards++);
    expect(starts, [first]);
    expect(guards, 3);
    expect(process.signals, isEmpty);
    expect(service.busy, isFalse);
    expect(service.pendingDestination, isNull);
    expect(process.outputCancels, 1);
    expect(process.errorCancels, 1);
    await service.dispose();
  });

  test(
    'pending acquisition reserves the exact destination without overlap',
    () async {
      final start = HeldDirectoryStart();
      final service = NativeGenerationDirectoryCreation(
        startDirectoryProcess: start.call,
      );
      final firstResult = directoryOutcome(
        service.create(first, authorizeWrite: () {}),
      );
      await start.entered.future;
      final secondResult = await directoryOutcome(
        service.create(second, authorizeWrite: () {}),
      );
      expect(secondResult, isA<GenerationDirectoryFailure>());
      expect((secondResult as GenerationDirectoryFailure).destination, first);
      expect(service.pendingDestination, first);
      expect(start.destinations, [first]);
      final process = OwnedDirectoryProcess()..finish();
      start.delivery.complete(process);
      expect(await firstResult, isNull);
      expect(service.busy, isFalse);
      await service.dispose();
    },
  );

  test(
    'disposal owns and cleans a late acquired handle without success',
    () async {
      final start = HeldDirectoryStart();
      final service = NativeGenerationDirectoryCreation(
        startDirectoryProcess: start.call,
      );
      final work = directoryOutcome(
        service.create(first, authorizeWrite: () {}),
      );
      await start.entered.future;
      final disposed = directoryOutcome(service.dispose());
      final process = OwnedDirectoryProcess();
      start.delivery.complete(process);
      expect(await work, isA<GenerationDirectoryFailure>());
      expect(await disposed, isNull);
      expect(process.signals, [ProcessSignal.sigkill]);
      expect(service.busy, isFalse);
      expect(
        await directoryOutcome(service.create(second, authorizeWrite: () {})),
        isA<GenerationDirectoryFailure>(),
      );
      expect(start.destinations, [first]);
    },
  );

  test(
    'acquisition deadline returns but retains late-handle ownership',
    () async {
      final start = HeldDirectoryStart();
      final service = NativeGenerationDirectoryCreation(
        startDirectoryProcess: start.call,
        timeout: const Duration(milliseconds: 20),
        cleanupTimeout: const Duration(milliseconds: 100),
      );
      final failure = await directoryOutcome(
        service.create(first, authorizeWrite: () {}),
      );
      expect(failure, isA<GenerationDirectoryFailure>());
      expect((failure as GenerationDirectoryFailure).unsettled, isTrue);
      expect(service.busy, isTrue);
      await directoryOutcome(service.create(second, authorizeWrite: () {}));
      expect(start.destinations, [first]);
      final process = OwnedDirectoryProcess();
      start.delivery.complete(process);
      await process.exitCode;
      await Future<void>.delayed(Duration.zero);
      expect(process.signals, [ProcessSignal.sigkill]);
      expect(service.busy, isFalse);
      await service.dispose();
    },
  );

  test('exit alone cannot release a held output cancellation', () async {
    final release = Completer<void>();
    final process = OwnedDirectoryProcess(outputCleanup: () => release.future);
    final service = NativeGenerationDirectoryCreation(
      startDirectoryProcess: (_) async => process,
      timeout: const Duration(milliseconds: 20),
      cleanupTimeout: const Duration(milliseconds: 100),
    );
    final failure = await directoryOutcome(
      service.create(first, authorizeWrite: () {}),
    );
    expect(failure, isA<GenerationDirectoryFailure>());
    expect(process.exit.isCompleted, isTrue);
    expect(service.busy, isTrue);
    expect(service.pendingDestination, first);
    expect(
      await directoryOutcome(service.create(second, authorizeWrite: () {})),
      isA<GenerationDirectoryFailure>(),
    );
    release.complete();
    await Future<void>.delayed(Duration.zero);
    expect(service.busy, isFalse);
    await service.dispose();
  });

  test(
    'signal and exit uncertainty stay private and block another creation',
    () async {
      final process = OwnedDirectoryProcess(
        killFailure: StateError('PRIVATE signal'),
      );
      final service = NativeGenerationDirectoryCreation(
        startDirectoryProcess: (_) async => process,
        timeout: const Duration(milliseconds: 20),
        cleanupTimeout: const Duration(milliseconds: 30),
      );
      final failure = await directoryOutcome(
        service.create(first, authorizeWrite: () {}),
      );
      expect(failure, isA<GenerationDirectoryFailure>());
      expect(failure.toString(), isNot(contains('PRIVATE')));
      expect(service.busy, isTrue);
      expect(
        (await directoryOutcome(
          service.create(second, authorizeWrite: () {}),
        ) as GenerationDirectoryFailure).destination,
        first,
      );
      final disposed = await directoryOutcome(service.dispose());
      expect(disposed, isA<GenerationDirectoryFailure>());
      expect(process.signals, [ProcessSignal.sigkill]);
      process.releaseFixture();
      await Future<void>.delayed(Duration.zero);
      expect(service.busy, isFalse);
    },
  );

  test(
    'reader cleanup failure cannot be replaced by a later exit observation',
    () async {
      final cancellationsRequested = Completer<void>();
      final process = OwnedDirectoryProcess(
        exitOnKill: false,
        outputCleanup: () =>
            Future<void>.error(StateError('PRIVATE output release')),
        errorCleanup: () async => cancellationsRequested.complete(),
      );
      final service = NativeGenerationDirectoryCreation(
        startDirectoryProcess: (_) async => process,
        timeout: const Duration(milliseconds: 20),
        cleanupTimeout: const Duration(milliseconds: 30),
      );
      final failure = await directoryOutcome(
        service.create(first, authorizeWrite: () {}),
      );
      expect(failure, isA<GenerationDirectoryFailure>());
      expect(failure.toString(), isNot(contains('PRIVATE')));
      await cancellationsRequested.future;
      process.releaseFixture();
      await Future<void>.delayed(Duration.zero);
      expect(process.outputCancels, 1);
      expect(process.errorCancels, 1);
      expect(service.busy, isTrue);
      expect(
        await directoryOutcome(service.dispose()),
        isA<GenerationDirectoryFailure>(),
      );
    },
  );

  test('failed exit observation never fabricates confirmed cleanup', () async {
    final process = OwnedDirectoryProcess();
    final service = NativeGenerationDirectoryCreation(
      startDirectoryProcess: (_) async => process,
    );
    final work = directoryOutcome(service.create(first, authorizeWrite: () {}));
    await Future<void>.delayed(Duration.zero);
    process.exit.completeError(StateError('PRIVATE wait failure'));
    final failure = await work;
    expect(failure, isA<GenerationDirectoryFailure>());
    expect(failure.toString(), isNot(contains('PRIVATE')));
    expect(service.busy, isTrue);
    expect(service.pendingDestination, first);
    expect(process.outputCancels, 1);
    expect(process.errorCancels, 1);
    expect(
      await directoryOutcome(service.dispose()),
      isA<GenerationDirectoryFailure>(),
    );
    process.releaseFixture();
  });

  test(
    'failed acquisition retains uncertainty and never retries automatically',
    () async {
      var starts = 0;
      final service = NativeGenerationDirectoryCreation(
        startDirectoryProcess: (_) {
          starts++;
          throw StateError('PRIVATE acquisition');
        },
      );
      final failure = await directoryOutcome(
        service.create(first, authorizeWrite: () {}),
      );
      expect(failure.toString(), isNot(contains('PRIVATE')));
      expect(service.busy, isTrue);
      expect(service.pendingDestination, first);
      await directoryOutcome(service.create(second, authorizeWrite: () {}));
      expect(starts, 1);
      expect(
        await directoryOutcome(service.dispose()),
        isA<GenerationDirectoryFailure>(),
      );
    },
  );

  for (final revokedAt in [1, 2, 3]) {
    test(
      'authorization disposal boundary $revokedAt never publishes success',
      () async {
        var starts = 0, guards = 0;
        final process = OwnedDirectoryProcess()..finish();
        late NativeGenerationDirectoryCreation service;
        Future<Object?>? disposal;
        service = NativeGenerationDirectoryCreation(
          startDirectoryProcess: (_) async {
            starts++;
            return process;
          },
        );
        final result = await directoryOutcome(
          service.create(
            first,
            authorizeWrite: () {
              if (++guards == revokedAt) {
                disposal = directoryOutcome(service.dispose());
              }
            },
          ),
        );
        expect(result, isA<GenerationDirectoryFailure>());
        expect(await disposal, isNull);
        expect(starts, revokedAt == 1 ? 0 : 1);
        expect(service.busy, isFalse);
      },
    );
  }

  test('authorization reserves before reentrant creation and rejects before dispatch', () async {
    var starts = 0;
    final process = OwnedDirectoryProcess()..finish();
    final service = NativeGenerationDirectoryCreation(
      startDirectoryProcess: (_) async {
        starts++;
        return process;
      },
    );
    Future<Object?>? nested;
    await service.create(
      first,
      authorizeWrite: () {
        nested ??= directoryOutcome(
          service.create(second, authorizeWrite: () {}),
        );
      },
    );
    expect(await nested, isA<GenerationDirectoryFailure>());
    expect(starts, 1);
    await service.dispose();
  });

  test(
    'known nonzero exit releases ownership but preserves destination evidence',
    () async {
      final process = OwnedDirectoryProcess()..finish(1);
      final service = NativeGenerationDirectoryCreation(
        startDirectoryProcess: (_) async => process,
      );
      final failure = await directoryOutcome(
        service.create(first, authorizeWrite: () {}),
      );
      expect(failure, isA<GenerationDirectoryFailure>());
      expect((failure as GenerationDirectoryFailure).destination, first);
      expect(failure.unsettled, isFalse);
      expect(service.busy, isFalse);
      expect(process.signals, isEmpty);
      await service.dispose();
    },
  );

  test(
    'pre-dispatch approval refusal preserves identity without a process',
    () async {
      var starts = 0;
      final service = NativeGenerationDirectoryCreation(
        startDirectoryProcess: (_) async {
          starts++;
          return OwnedDirectoryProcess()..finish();
        },
      );
      final refusal = StateError('Approval withdrawn');
      final result = await directoryOutcome(
        service.create(first, authorizeWrite: () => throw refusal),
      );
      expect(result, same(refusal));
      expect(starts, 0);
      expect(service.busy, isFalse);
      await service.dispose();
    },
  );

  test(
    'authorization cannot dispatch after exhausting the original budget',
    () async {
      var starts = 0;
      final service = NativeGenerationDirectoryCreation(
        timeout: const Duration(milliseconds: 5),
        startDirectoryProcess: (_) async {
          starts++;
          return OwnedDirectoryProcess()..finish();
        },
      );
      final failure = await directoryOutcome(
        service.create(
          first,
          authorizeWrite: () {
            final work = Stopwatch()..start();
            while (work.elapsed < const Duration(milliseconds: 20)) {
              // Controlled synchronous guard work, without process or filesystem IO.
            }
          },
        ),
      );
      expect(failure, isA<GenerationDirectoryFailure>());
      expect((failure as GenerationDirectoryFailure).unsettled, isFalse);
      expect(starts, 0);
      expect(service.busy, isFalse);
      await service.dispose();
    },
  );

  test(
    'relative destinations and nonpositive budgets refuse before acquisition',
    () async {
      var starts = 0;
      final service = NativeGenerationDirectoryCreation(
        startDirectoryProcess: (_) async {
          starts++;
          return OwnedDirectoryProcess()..finish();
        },
      );
      await directoryOutcome(service.create('relative', authorizeWrite: () {}));
      expect(starts, 0);
      expect(service.busy, isFalse);
      expect(
        () => NativeGenerationDirectoryCreation(timeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => NativeGenerationDirectoryCreation(cleanupTimeout: Duration.zero),
        throwsArgumentError,
      );
      await service.dispose();
    },
  );
}
