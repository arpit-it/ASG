// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import 'package:asg/services/imported_linked_dart_diagnostics_host_native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_dart_diagnostics_test.dart' show Fixture;

enum _Action { proceed, stop, dispose, deadline }

void main() {
  test(
    'unavailable diagnostics refuse before starting a deadline or load',
    () async {
      var timers = 0, loads = 0;
      final host = NativeImportedLinkedDartDiagnosticsHost(
        platformSupported: false,
        createTimer: (_, _) {
          timers++;
          throw StateError('Unexpected timer');
        },
        loadAssets: () async {
          loads++;
          return {};
        },
      );
      await expectLater(
        host.diagnose(Fixture().diagnostics()),
        throwsStateError,
      );
      expect((timers, loads), (0, 0));
      expect(host.cleanupConfirmed, isTrue);
      await host.dispose();
    },
  );

  for (final action in _Action.values) {
    test('diagnostics asset loading: ${action.name}', () async {
      final assets = Completer<Map<String, String>>();
      late void Function() expire;
      late Timer timer;
      var acquisitions = 0;
      final host = NativeImportedLinkedDartDiagnosticsHost(
        loadAssets: () => assets.future,
        createTimer: (duration, callback) {
          expire = callback;
          return timer = Timer(duration, callback);
        },
        createDiagnosticsWorkspace: () {
          acquisitions++;
          // Stop the positive control before any filesystem or process work.
          throw StateError('Acquisition reached');
        },
      );
      final failure = expectLater(
        host.diagnose(Fixture().diagnostics()),
        throwsStateError,
      );
      Future<void>? interrupt;
      switch (action) {
        case _Action.proceed:
          break;
        case _Action.stop:
          interrupt = host.cancel();
        case _Action.dispose:
          interrupt = host.dispose();
        case _Action.deadline:
          expire();
      }
      var settled = false;
      final joined = interrupt?.then((_) => settled = true);
      await Future<void>.delayed(Duration.zero);
      expect(settled, isFalse);
      expect(host.cleanupConfirmed, isFalse);
      expect(acquisitions, 0);
      assets.complete({
        for (final name in [
          'imported_linked_dart_diagnostics.py',
          'imported_linked_commit_edit_comparison.py',
          'imported_linked_commit_copy_recheck.py',
          'prepare_self_candidate.py',
        ])
          name: '# inert fixture\n',
      });
      await failure;
      await joined;
      expect(timer.isActive, isFalse);
      if (action == _Action.proceed) {
        expect(acquisitions, 1);
        expect(host.cleanupConfirmed, isFalse);
        await expectLater(host.dispose(), throwsStateError);
      } else {
        expect(acquisitions, 0);
        expect(host.cleanupConfirmed, isTrue);
        await host.dispose();
      }
    }, skip: !Platform.isMacOS);
  }

  test('diagnostics timer setup failure leaves no pending job', () async {
    var loads = 0;
    final host = NativeImportedLinkedDartDiagnosticsHost(
      createTimer: (_, _) => throw StateError('Timer unavailable'),
      loadAssets: () async {
        loads++;
        return {};
      },
    );
    await expectLater(host.diagnose(Fixture().diagnostics()), throwsStateError);
    expect(loads, 0);
    expect(host.cleanupConfirmed, isTrue);
    await host.recover();
    await host.dispose();
  }, skip: !Platform.isMacOS);
}
