// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_commit_copy_host_native_test.dart' as copy;
import 'imported_joint_commit_copy_recheck_host_test.dart' as recheck;
import 'imported_joint_commit_edit_host_native_test.dart' as edit;

typedef _CreateTimer = Timer Function(Duration, void Function());
typedef _Worker = ({
  Future<Object> Function() run,
  Future<void> Function() cancel,
  Future<void> Function() dispose,
  bool Function() cleanupConfirmed,
  String? Function() status,
  (int, int, int) Function() effects,
});

class _Deadline implements Timer {
  @override
  bool isActive = true;
  @override
  int get tick => 0;
  @override
  void cancel() => isActive = false;
}

void _checkDeadline(
  String operation,
  Future<_Worker> Function(_CreateTimer) setup,
) {
  for (final mode in ['failure', 'Stop', 'disposal', 'immediate deadline']) {
    test(
      '$operation settles timer setup on $mode before acquiring resources',
      () async {
        late final _Worker worker;
        Future<void>? settlement;
        final timers = <_Deadline>[];
        var attempts = 0;
        worker = await setup((_, fire) {
          if (++attempts == 1) {
            if (mode == 'Stop') settlement = worker.cancel();
            if (mode == 'disposal') settlement = worker.dispose();
            if (mode != 'immediate deadline') {
              throw StateError('private timer details');
            }
            fire();
          }
          final timer = _Deadline();
          timers.add(timer);
          return timer;
        });
        const limit = Duration(seconds: 1);
        final message = mode == 'failure'
            ? 'could not be confirmed'
            : 'stopped';
        await expectLater(
          worker.run().timeout(limit),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains(message),
                isNot(contains('private timer details')),
              ),
            ),
          ),
        );
        if (mode == 'Stop' || mode == 'disposal') {
          await settlement!.timeout(limit);
        }
        expect(worker.cleanupConfirmed(), isTrue);
        expect(worker.status(), isNull);
        expect(worker.effects(), (0, 0, 0));
        expect(timers.every((timer) => !timer.isActive), isTrue);

        if (mode == 'disposal') {
          await expectLater(worker.run(), throwsStateError);
          expect(attempts, 1);
          expect(worker.effects(), (0, 0, 0));
        } else {
          // Only the retry reaches the supplied child and its refusal receipt.
          await worker.run();
          expect(worker.status(), 'refused');
          expect(attempts, 2);
          expect(worker.effects(), (1, 1, 1));
          expect(timers.last.isActive, isFalse);
          expect(worker.cleanupConfirmed(), isTrue);
        }
        await worker.dispose().timeout(limit);
      },
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _checkDeadline('baseline copy', (createTimer) async {
    final f = await copy.fixture();
    addTearDown(f.clean);
    final host = f.host(createTimer: createTimer);
    return (
      run: () => host.prepare(f.request),
      cancel: host.cancel,
      dispose: host.dispose,
      cleanupConfirmed: () => host.cleanupConfirmed,
      status: () => host.lastObservation?.status.name,
      effects: () => (f.assetReads, f.temps.length, f.starts),
    );
  });
  _checkDeadline('baseline recheck', (createTimer) async {
    final f = await recheck.fixture();
    addTearDown(f.clean);
    final host = f.host(createTimer: createTimer);
    return (
      run: () => host.recheck(f.request),
      cancel: host.cancel,
      dispose: host.dispose,
      cleanupConfirmed: () => host.cleanupConfirmed,
      status: () => host.lastObservation?.status.name,
      effects: () => (f.assetReads, f.temps.length, f.starts),
    );
  });
  _checkDeadline('proposed copy', (createTimer) async {
    final f = await edit.fixture();
    addTearDown(f.clean);
    final host = f.host(createTimer: createTimer);
    return (
      run: () => host.prepare(f.request),
      cancel: host.cancel,
      dispose: host.dispose,
      cleanupConfirmed: () => host.cleanupConfirmed,
      status: () => host.lastObservation?.status.name,
      effects: () => (f.assetReads, f.temps.length, f.starts),
    );
  });
}
