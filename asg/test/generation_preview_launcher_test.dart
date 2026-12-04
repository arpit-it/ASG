// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/generation_preview_launcher_native.dart';
import 'package:asg/models/generation_preview_launch_failure.dart';

import 'generation_directory_creation_test.dart'
    show OwnedDirectoryProcess, directoryOutcome;

final uri = Uri.parse('http://127.0.0.1:1234/current/');
void main() {
  test('held acquisition disposal keeps late handle owned', () async {
    final entered = Completer<void>(), delivery = Completer<Process>();
    final p = OwnedDirectoryProcess();
    final s = NativeGenerationPreviewLauncher(
      startLauncher: (_) {
        entered.complete();
        return delivery.future;
      },
      timeout: const Duration(milliseconds: 100),
      cleanupTimeout: const Duration(milliseconds: 30),
    );
    final work = directoryOutcome(s.open(uri, authorizeLaunch: () {}));
    await entered.future;
    final closed = directoryOutcome(s.dispose());
    delivery.complete(p);
    expect(await work, isA<GenerationPreviewLaunchFailure>());
    expect(await closed, isNull);
    expect(p.signals, [ProcessSignal.sigkill]);
    expect(s.busy, false);
  });
  test('authorization disposal prevents acquisition', () async {
    var starts = 0;
    final s = NativeGenerationPreviewLauncher(
      startLauncher: (_) async {
        starts++;
        return OwnedDirectoryProcess()..finish();
      },
    );
    expect(
      await directoryOutcome(
        s.open(
          uri,
          authorizeLaunch: () {
            unawaited(s.dispose());
          },
        ),
      ),
      isA<GenerationPreviewLaunchFailure>(),
    );
    expect(starts, 0);
    expect(s.busy, false);
  });
  test('authorization spends original launch deadline', () async {
    var starts = 0;
    final s = NativeGenerationPreviewLauncher(
      startLauncher: (_) async {
        starts++;
        return OwnedDirectoryProcess()..finish();
      },
      timeout: const Duration(milliseconds: 5),
    );
    expect(
      await directoryOutcome(
        s.open(
          uri,
          authorizeLaunch: () {
            final clock = Stopwatch()..start();
            while (clock.elapsedMilliseconds < 20) {}
          },
        ),
      ),
      isA<GenerationPreviewLaunchFailure>(),
    );
    expect(starts, 0);
    await s.dispose();
  });
  test('exit alone retains ownership until two pipes release', () async {
    final release = Completer<void>();
    final p = OwnedDirectoryProcess(outputCleanup: () => release.future)
      ..finish();
    final s = NativeGenerationPreviewLauncher(
      startLauncher: (_) async => p,
      timeout: const Duration(milliseconds: 20),
      cleanupTimeout: const Duration(milliseconds: 30),
    );
    final failure = await directoryOutcome(s.open(uri, authorizeLaunch: () {}));
    expect(failure, isA<GenerationPreviewLaunchFailure>());
    expect(s.busy, true);
    await expectLater(
      s.open(Uri.parse('http://127.0.0.1:1234/other/'), authorizeLaunch: () {}),
      throwsA(isA<GenerationPreviewLaunchFailure>()),
    );
    release.complete();
    await Future<void>.delayed(Duration.zero);
    expect(s.busy, false);
    expect(p.outputCancels, 1);
    expect(p.errorCancels, 1);
    await s.dispose();
  });
  test('normal success makes no browser cessation claim', () async {
    final p = OwnedDirectoryProcess()..finish();
    var starts = 0;
    final s = NativeGenerationPreviewLauncher(
      startLauncher: (actual) async {
        starts++;
        expect(actual, uri);
        return p;
      },
    );
    await s.open(uri, authorizeLaunch: () {});
    expect(starts, 1);
    expect(s.busy, false);
    await s.dispose();
  });
  test(
    'nonzero launch releases observed resources but never reports success',
    () async {
      final p = OwnedDirectoryProcess()..finish(1);
      final s = NativeGenerationPreviewLauncher(startLauncher: (_) async => p);
      final failure = await directoryOutcome(
        s.open(uri, authorizeLaunch: () {}),
      );
      expect(failure, isA<GenerationPreviewLaunchFailure>());
      expect((failure as GenerationPreviewLaunchFailure).unsettled, isFalse);
      expect(s.busy, isFalse);
      await s.dispose();
    },
  );
  test('unknown acquisition retains exact URI and prevents replay', () async {
    var starts = 0;
    final s = NativeGenerationPreviewLauncher(
      startLauncher: (_) {
        starts++;
        throw StateError('PRIVATE acquisition');
      },
    );
    final failure = await directoryOutcome(s.open(uri, authorizeLaunch: () {}));
    expect(failure.toString(), isNot(contains('PRIVATE')));
    expect(s.pendingUri, uri);
    await directoryOutcome(
      s.open(uri.replace(path: '/other/'), authorizeLaunch: () {}),
    );
    expect(starts, 1);
    expect(
      await directoryOutcome(s.dispose()),
      isA<GenerationPreviewLaunchFailure>(),
    );
  });
  test(
    'deadline retains a late handle and refuses overlapping requests',
    () async {
      final delivery = Completer<Process>();
      var starts = 0;
      final s = NativeGenerationPreviewLauncher(
        startLauncher: (_) {
          starts++;
          return delivery.future;
        },
        timeout: const Duration(milliseconds: 20),
      );
      expect(
        await directoryOutcome(s.open(uri, authorizeLaunch: () {})),
        isA<GenerationPreviewLaunchFailure>(),
      );
      expect(s.pendingUri, uri);
      await directoryOutcome(s.open(uri, authorizeLaunch: () {}));
      expect(starts, 1);
      final p = OwnedDirectoryProcess();
      delivery.complete(p);
      await p.exitCode;
      await Future<void>.delayed(Duration.zero);
      expect(p.signals, [ProcessSignal.sigkill]);
      expect(s.busy, isFalse);
      await s.dispose();
    },
  );
  test('failed signal and unobserved exit cannot fabricate cleanup', () async {
    final p = OwnedDirectoryProcess(killFailure: StateError('PRIVATE kill'));
    final s = NativeGenerationPreviewLauncher(
      startLauncher: (_) async => p,
      timeout: const Duration(milliseconds: 20),
      cleanupTimeout: const Duration(milliseconds: 30),
    );
    final failure = await directoryOutcome(s.open(uri, authorizeLaunch: () {}));
    expect(failure.toString(), isNot(contains('PRIVATE')));
    expect(s.busy, isTrue);
    expect(
      await directoryOutcome(s.dispose()),
      isA<GenerationPreviewLaunchFailure>(),
    );
    p.releaseFixture();
    await Future<void>.delayed(Duration.zero);
    expect(s.busy, isFalse);
  });
  test('failed pipe release remains uncertain despite a known exit', () async {
    final cancellationRequested = Completer<void>();
    final p = OwnedDirectoryProcess(
      outputCleanup: () => Future<void>.error(StateError('PRIVATE release')),
      errorCleanup: () async => cancellationRequested.complete(),
    );
    // Observe exit independently of EOF so failure belongs to explicit cancel,
    // rather than StreamController's automatic onDone cancellation machinery.
    p.exit.complete(0);
    final s = NativeGenerationPreviewLauncher(
      startLauncher: (_) async => p,
      timeout: const Duration(milliseconds: 20),
    );
    expect(
      await directoryOutcome(s.open(uri, authorizeLaunch: () {})),
      isA<GenerationPreviewLaunchFailure>(),
    );
    await cancellationRequested.future;
    expect(s.busy, isTrue);
    expect(p.outputCancels, 1);
    expect(p.errorCancels, 1);
    expect(
      await directoryOutcome(s.dispose()),
      isA<GenerationPreviewLaunchFailure>(),
    );
    p.releaseFixture();
  });
  test(
    'authorization reentry refuses a second launch before dispatch',
    () async {
      var starts = 0;
      final s = NativeGenerationPreviewLauncher(
        startLauncher: (_) async {
          starts++;
          return OwnedDirectoryProcess()..finish();
        },
      );
      Future<Object?>? nested;
      await s.open(
        uri,
        authorizeLaunch: () {
          nested ??= directoryOutcome(s.open(uri, authorizeLaunch: () {}));
        },
      );
      expect(await nested, isA<GenerationPreviewLaunchFailure>());
      expect(starts, 1);
      await s.dispose();
    },
  );
  test(
    'invalid URI and nonpositive deadlines refuse before acquisition',
    () async {
      var starts = 0;
      final s = NativeGenerationPreviewLauncher(
        startLauncher: (_) async {
          starts++;
          return OwnedDirectoryProcess()..finish();
        },
      );
      for (final value in [
        'https://example.com/',
        'http://user@127.0.0.1/',
        'http://127.0.0.1/?PRIVATE',
        'http://127.0.0.1/#fragment',
      ]) {
        expect(
          await directoryOutcome(
            s.open(Uri.parse(value), authorizeLaunch: () {}),
          ),
          isA<GenerationPreviewLaunchFailure>(),
        );
      }
      expect(starts, 0);
      expect(
        () => NativeGenerationPreviewLauncher(timeout: Duration.zero),
        throwsArgumentError,
      );
      await s.dispose();
    },
  );
  for (final revokedAt in [2, 3]) {
    test(
      'authorization revocation after acquisition guard $revokedAt refuses success',
      () async {
        var guards = 0;
        late NativeGenerationPreviewLauncher s;
        Future<Object?>? closed;
        s = NativeGenerationPreviewLauncher(
          startLauncher: (_) async => OwnedDirectoryProcess()..finish(),
        );
        final failure = await directoryOutcome(
          s.open(
            uri,
            authorizeLaunch: () {
              if (++guards == revokedAt) closed = directoryOutcome(s.dispose());
            },
          ),
        );
        expect(failure, isA<GenerationPreviewLaunchFailure>());
        expect(await closed, isNull);
        expect(s.busy, isFalse);
      },
    );
  }
}
