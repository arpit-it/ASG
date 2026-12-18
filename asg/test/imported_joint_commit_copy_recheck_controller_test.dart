// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_joint_commit_copy_recheck_controller.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_observation.dart';
import 'package:asg/services/imported_joint_commit_copy_recheck_host.dart';
import 'package:asg/services/imported_joint_commit_copy_recheck_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;

import 'imported_joint_commit_copy_recheck_store_test.dart'
    show JointRecheckRecords, jointRecheckRecords;
import 'imported_joint_commit_copy_recheck_observation_test.dart'
    show jointRecheckReceiptData;

class JointRecheckHost implements ImportedJointCommitCopyRecheckHost {
  int calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  bool clean = true, fail = false, failCleanup = false, supportedValue = true;
  String? refusal;
  Completer<ImportedJointCommitCopyRecheckObservation>? gate;
  void Function()? onRead;
  ImportedJointCommitCopyRecheckRequest? received;
  @override
  bool get supported => supportedValue;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedJointCommitCopyRecheckObservation? get lastObservation => null;
  ImportedJointCommitCopyRecheckObservation value(
    ImportedJointCommitCopyRecheckRequest request,
  ) {
    final data = jointRecheckReceiptData(request);
    if (refusal != null) {
      data.addAll({
        'status': 'refused',
        'reason': refusal,
        'observed_tree': null,
        'observed_fingerprint': null,
        'files': null,
        'directories': null,
        'bytes': null,
        'descriptor_peak': null,
      });
    }
    return ImportedJointCommitCopyRecheckObservation.fromJson(
      jsonEncode(data),
      request: request,
    );
  }

  @override
  Future<ImportedJointCommitCopyRecheckObservation> recheck(
    ImportedJointCommitCopyRecheckRequest request,
  ) async {
    calls++;
    received = request;
    onRead?.call();
    if (fail) throw StateError('host refused');
    return gate == null ? value(request) : await gate!.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cancellation?.call();
    if (failCleanup) throw StateError('cleanup unknown');
    clean = true;
  }

  @override
  Future<void> dispose() async {
    disposals++;
    if (disposal != null) {
      await disposal!();
      return;
    }
    await cancel();
  }
}

ImportedJointCommitCopyRecheckController jointRecheckController(
  JointRecheckRecords records,
  JointRecheckHost host,
) {
  var id = 0;
  return ImportedJointCommitCopyRecheckController(
    root: '/project',
    store: ImportedJointCommitCopyRecheckStore(records),
    host: host,
    recheckId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

Future<void> entered(JointRecheckHost host) async {
  for (var i = 0; i < 100 && host.received == null; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(host.received, isNotNull);
}

class FramedJointRecheckStore extends ImportedJointCommitCopyRecheckStore {
  FramedJointRecheckStore(super.records);
  String? hold, entered;
  Completer<void>? fence;
  Object? acquired;
  void Function()? onAcquire;
  int verifies = 0;
  @override
  Object acquire() {
    onAcquire?.call();
    return acquired = super.acquire();
  }

  Future<void> waitFrame(String frame) async {
    if (hold == frame) {
      entered = frame;
      await fence!.future;
    }
  }

  @override
  Future<void> verify(
    ImportedJointCommitCopyRecheckSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
    final frame = ++verifies == 1 ? 'pre' : 'post';
    await waitFrame(frame);
    await super.verify(selected, alive, lease: lease);
    await waitFrame('${frame}Ack');
  }
}

ImportedJointCommitCopyRecheckController framedLinked(
  JointRecheckRecords r,
  JointRecheckHost h,
  FramedJointRecheckStore store,
) {
  var id = 0;
  return ImportedJointCommitCopyRecheckController(
    root: '/project',
    store: store,
    host: h,
    recheckId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

Future<void> waitFrameUntil(bool Function() condition) async {
  for (var i = 0; i < 100; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('Expected supplied original frame was not reached.');
}

void main() {
  test(
    'a stale dialog action leaves an identical replacement usable',
    () async {
      final records = await jointRecheckRecords(), host = JointRecheckHost();
      final c = ImportedJointCommitCopyRecheckController(
        root: '/project',
        store: ImportedJointCommitCopyRecheckStore(records),
        host: host,
        recheckId: () => '1' * 32,
      );
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      await c.load();
      final first = c.request!;
      await c.load();
      final replacement = c.request!, checks = records.updatesSeen.length;
      expect(replacement, isNot(same(first)));
      expect(replacement.requestJson, first.requestJson);
      expect(c.checkRecheckAction(first), isFalse);
      expect(host.calls, 0);
      expect(records.updatesSeen, hasLength(checks));
      expect(c.request, same(replacement));
      expect(c.canRecheck, isTrue);
      expect(c.error, isNull);
      await c.recheck(replacement);
      expect(host.calls, 1);
      expect(host.received, same(replacement));
      expect(c.resultCurrent, isTrue);
      expect(records.updatesSeen, everyElement(isEmpty));
    },
  );

  for (final witness in ['canRecheck', 'resultCurrent', 'stale']) {
    test(
      'witnessed conflict through $witness survives byte restoration',
      () async {
        final records = await jointRecheckRecords(), host = JointRecheckHost();
        final c = jointRecheckController(records, host);
        addTearDown(() async {
          c.dispose();
          await c.cleanupFuture;
        });
        await c.load();
        final shown = c.request!, before = Map.of(records.values);
        if (witness != 'canRecheck') await c.recheck(shown);
        final observed = c.result, checks = records.updatesSeen.length;
        var notifications = 0;
        c.addListener(() => notifications++);
        records.values[InspectedFolderStore.key] = 'changed';
        expect(switch (witness) {
          'canRecheck' => !c.canRecheck,
          'resultCurrent' => !c.resultCurrent,
          _ => c.stale,
        }, isTrue);
        records.values.addAll(before);
        expect(c.stale, isTrue);
        expect(c.canRecheck, isFalse);
        expect(c.resultCurrent, isFalse);
        expect(notifications, 0);
        expect(c.result, same(observed));
        expect(records.updatesSeen, hasLength(checks));
        await c.load();
        expect(c.request, isNot(same(shown)));
        expect(c.canRecheck, isTrue);
        expect(c.resultCurrent, isFalse);
        await c.recheck(c.request!);
        expect(c.resultCurrent, isTrue);
        expect(host.calls, observed == null ? 1 : 2);
        expect(records.values, before);
        expect(records.updatesSeen, everyElement(isEmpty));
      },
    );
  }

  for (final phase in ['before dispatch', 'during read']) {
    test('restoration $phase cannot revive a witnessed conflict', () async {
      final records = await jointRecheckRecords(), host = JointRecheckHost();
      final c = jointRecheckController(records, host);
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      await c.load();
      final before = Map.of(records.values), shown = c.request!;
      var stale = false;
      void change() {
        records.values[InspectedFolderStore.key] = 'changed';
        stale = c.stale;
        records.values.addAll(before);
      }

      if (phase == 'before dispatch') {
        records.beforeAuthorize = change;
      } else {
        host.onRead = change;
      }
      await c.recheck(shown);
      expect(stale, isTrue);
      expect(host.calls, phase == 'before dispatch' ? 0 : 1);
      expect(c.result, isNull);
      expect(c.resultCurrent, isFalse);
      if (phase == 'during read') {
        expect(c.lastObservedRequest, same(shown));
        expect(c.lastObserved, isNotNull);
      }
      expect(c.store.readBusy, isFalse);
      expect(c.canRecheck, isFalse);
      expect(records.values, before);
      expect(records.updatesSeen, everyElement(isEmpty));
      await c.load();
      expect(c.canRecheck, isTrue);
    });
  }

  test(
    'reload withdraws the request immediately but retains dated evidence',
    () async {
      final records = await jointRecheckRecords(), host = JointRecheckHost();
      final c = jointRecheckController(records, host);
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      final before = Map.of(records.values);
      await c.load();
      final first = c.request!;
      await c.recheck(first);
      final observed = c.result!, copy = c.history!.recordJson;
      records.gate = Completer<void>();
      final reload = c.load();
      try {
        expect(c.busy, isTrue);
        expect(c.request, isNull);
        expect(c.canRecheck, isFalse);
        expect(c.resultCurrent, isFalse);
        expect(c.store.acquire, throwsStateError);
        expect(c.history!.recordJson, copy);
        expect(c.result, same(observed));
        expect(c.resultRequest, same(first));
      } finally {
        records.gate!.complete();
        await reload;
      }
      expect(c.store.readBusy, isFalse);
      expect(c.request, isNot(same(first)));
      expect(c.canRecheck, isTrue);
      expect(c.resultCurrent, isFalse);
      expect(c.lastObserved, same(observed));
      expect(host.calls, 1);
      expect(records.values, before);
      expect(records.updatesSeen, everyElement(isEmpty));
    },
  );

  for (final denied in ['transaction', 'foreign lease']) {
    test('failed reload withdraws the old request on $denied', () async {
      final records = await jointRecheckRecords(), host = JointRecheckHost();
      final c = jointRecheckController(records, host);
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      final before = Map.of(records.values);
      await c.load();
      final first = c.request!;
      final other = ImportedJointCommitCopyRecheckStore(records);
      final token = denied == 'foreign lease' ? other.acquire() : null;
      records.fail = denied == 'transaction';
      try {
        await c.load();
        expect(c.request, isNull);
        expect(c.error, isNotNull);
        expect(c.canRecheck, isFalse);
        expect(c.workerBlocked, token != null);
        if (token != null) other.requireLease(token);
      } finally {
        if (token != null) other.release(token);
      }
      records.fail = false;
      expect(c.canRecheck, isFalse);
      await c.load();
      expect(c.request, isNot(same(first)));
      expect(c.canRecheck, isTrue);
      expect(host.calls, 0);
      expect(records.values, before);
      expect(records.updatesSeen, everyElement(isEmpty));
    });
  }

  test('last fixed getter cannot revive disposed controller consent', () async {
    final r = await jointRecheckRecords(), h = JointRecheckHost();
    final c = jointRecheckController(r, h);
    await c.load();
    final lease = c.store.acquire();
    final selected = c.store.read('/project', 'f' * 32, lease: lease);
    c.store.release(lease);
    r.trigger = selected.inputs.keys.last;
    r.onGet = c.dispose;
    final reviewed = c.request!;
    await c.recheck(reviewed);
    await c.cleanupFuture;
    expect(c.isDisposed, isTrue);
    expect(h.calls, 0);
    expect(c.store.readBusy, isFalse);
  });
  for (final retire in ['Stop', 'dispose']) {
    test(
      'actual $retire inside atomic authorization prevents native dispatch',
      () async {
        final r = await jointRecheckRecords(), h = JointRecheckHost();
        final c = jointRecheckController(r, h);
        await c.load();
        r.beforeAuthorize = () {
          if (retire == 'Stop') {
            unawaited(c.stop());
          } else {
            c.dispose();
          }
        };
        await c.recheck(c.request!);
        await c.cleanupFuture;
        expect(h.calls, 0);
        expect(c.store.readBusy, isFalse);
        expect(r.updatesSeen, everyElement(isEmpty));
        c.dispose();
        await c.cleanupFuture;
      },
    );
  }

  test('load reviews without host IO then one-use read uses pre/post zero-update CAS', () async {
    final records = await jointRecheckRecords(), host = JointRecheckHost();
    final c = jointRecheckController(records, host),
        before = Map.of(records.values);
    await c.load();
    expect(host.calls, 0);
    expect(c.canRecheck, true);
    expect(c.store.readBusy, false);
    final shown = c.request!;
    await c.recheck(shown);
    expect(host.calls, 1);
    expect(c.result!.status, ImportedJointCommitCopyRecheckStatus.matching);
    expect(c.resultCurrent, true);
    expect(c.lastObserved, c.result);
    expect(c.lastObservedRequest, same(shown));
    expect(c.canRecheck, false);
    await c.recheck(shown);
    expect(host.calls, 1);
    expect(records.values, before);
    expect(records.updatesSeen.length, 3);
    expect(records.updatesSeen.every((m) => m.isEmpty), true);
    c.dispose();
    expect(c.resultCurrent, false);
  });
  test('equivalent request cannot replace reviewed object and changed inputs prevent dispatch', () async {
    final records = await jointRecheckRecords(), host = JointRecheckHost();
    final c = jointRecheckController(records, host);
    await c.load();
    final shown = c.request!,
        equivalent = ImportedJointCommitCopyRecheckRequest.restore(
          c.request!.requestJson,
          history: c.request!.history,
          python: c.request!.python,
        );
    await c.recheck(equivalent);
    expect(host.calls, 0);
    expect(c.canRecheck, false);
    await c.recheck(shown);
    expect(host.calls, 0);
    await c.load();
    records.values[ImportedJointCommitCopyRecheckStore.runtimeKey] = 'changed';
    await c.recheck(c.request!);
    expect(host.calls, 0);
    expect(c.resultCurrent, false);
    c.dispose();
  });
  test('changed saved inputs during host read keep dated facts historical and never write history', () async {
    final records = await jointRecheckRecords(), host = JointRecheckHost();
    final c = jointRecheckController(records, host),
        before = Map.of(records.values);
    await c.load();
    host.onRead = () => records.values[InspectedFolderStore.key] = 'changed';
    await c.recheck(c.request!);
    expect(host.calls, 1);
    expect(c.result, isNull);
    expect(c.resultCurrent, false);
    expect(c.lastObserved, isNotNull);
    expect(c.store.readBusy, false);
    expect(
      records.values.keys
          .where((k) => k != InspectedFolderStore.key)
          .every((k) => records.values[k] == before[k]),
      true,
    );
    expect(records.updatesSeen.every((m) => m.isEmpty), true);
    c.dispose();
  });
  test('late Stop and disposal cannot publish a current observation', () async {
    for (final dispose in [false, true]) {
      final records = await jointRecheckRecords(),
          host = JointRecheckHost()..gate = Completer();
      final c = jointRecheckController(records, host);
      await c.load();
      final running = c.recheck(c.request!);
      await entered(host);
      if (dispose) {
        c.dispose();
      } else {
        await c.stop();
      }
      host.gate!.complete(host.value(host.received!));
      await running;
      expect(c.result, isNull);
      expect(c.resultCurrent, false);
      expect(host.cancels, greaterThan(0));
      expect(c.store.readBusy, false);
      if (!dispose) c.dispose();
    }
  });
  test('cleanup uncertainty stays sticky across reload disposal and a replacement controller', () async {
    for (final receipt in [false, true]) {
      final records = await jointRecheckRecords(), host = JointRecheckHost();
      final c = jointRecheckController(records, host);
      await c.load();
      if (receipt) {
        host.refusal = 'cleanup_uncertain'; // Even a falsely optimistic host flag cannot release ownership.
      } else {
        host.clean = false;
        host.failCleanup = true;
      }
      // Non-receipt host failure becomes uncertain only after admission.
      if (!receipt) {
        host.clean = true;
        host.onRead = () => host.clean = false;
      }
      await c.recheck(c.request!);
      expect(c.cleanupUncertain, true);
      expect(c.lastObserved, isNull);
      expect(c.store.readBusy, true);
      expect(c.resultCurrent, false);
      await c.load();
      expect(c.request, isNull);
      expect(c.store.readBusy, true);
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(c.store.readBusy, true);
      final replacement = jointRecheckController(records, JointRecheckHost());
      await replacement.load();
      expect(replacement.canRecheck, false);
      expect(replacement.workerBlocked, true);
      replacement.dispose();
    }
  });
  test(
    'disposal retains lease until a late cleanup-uncertain receipt settles',
    () async {
      final records = await jointRecheckRecords(),
          host = JointRecheckHost()..gate = Completer();
      final c = jointRecheckController(records, host);
      await c.load();
      final running = c.recheck(c.request!);
      await entered(host);
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(c.store.readBusy, true);
      final replacement = jointRecheckController(records, JointRecheckHost());
      await replacement.load();
      expect(replacement.canRecheck, false);
      host.refusal = 'cleanup_uncertain';
      host.gate!.complete(host.value(host.received!));
      await running;
      expect(c.cleanupUncertain, true);
      expect(c.store.readBusy, true);
      expect(c.resultCurrent, false);
      expect(c.lastObserved, isNull);
      replacement.dispose();
    },
  );
  test('refusal and failed admission consume review while previous observation stays historical', () async {
    final records = await jointRecheckRecords(), host = JointRecheckHost();
    final c = jointRecheckController(records, host);
    await c.load();
    await c.recheck(c.request!);
    final old = c.lastObserved;
    await c.load();
    expect(c.resultCurrent, false);
    host.refusal = 'stopped';
    await c.recheck(c.request!);
    expect(c.result!.status, ImportedJointCommitCopyRecheckStatus.refused);
    expect(c.lastObserved, old);
    expect(c.canRecheck, false);
    await c.load();
    records.fail = true;
    await c.recheck(c.request!);
    expect(host.calls, 2);
    expect(c.lastObserved, old);
    expect(c.resultCurrent, false);
    c.dispose();
  });
  for (final phase in ['pre', 'preAck']) {
    test(
      'linked load original $phase response retains token after clean disposal',
      () async {
        final r = await jointRecheckRecords(), h = JointRecheckHost();
        final store = FramedJointRecheckStore(r), c = framedLinked(r, h, store);
        store.hold = phase;
        store.fence = Completer<void>();
        final before = Map.of(r.values);
        var settled = false;
        final pending = c.load().then((_) {
          settled = true;
        });
        try {
          await waitFrameUntil(() => store.entered == phase);
          c.dispose();
          await waitFrameUntil(() => h.disposals == 1);
          await Future<void>.delayed(Duration.zero);
          expect(settled, false);
          expect(c.busy, true);
          expect(store.readBusy, true);
          expect(
            () => ImportedJointCommitCopyRecheckStore(r).acquire(),
            throwsStateError,
          );
        } finally {
          store.fence!.complete();
          await pending;
          c.dispose();
        }
        expect(store.readBusy, false);
        expect(h.calls, 0);
        expect(r.values, before);
        expect(r.updatesSeen, everyElement(isEmpty));
        expect(c.resultCurrent, false);
      },
    );
  }
  test(
    'linked load busy notification never acquires after retirement',
    () async {
      final r = await jointRecheckRecords(), h = JointRecheckHost();
      final store = FramedJointRecheckStore(r), c = framedLinked(r, h, store);
      final errors = <Object>[], oldHandler = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details.exception);
      addTearDown(() => FlutterError.onError = oldHandler);
      var lateAcquisitions = 0;
      store.onAcquire = () {
        if (c.isDisposed) lateAcquisitions++;
      };
      c.addListener(() {
        if (c.busy) c.dispose();
      });
      await c.load();
      await Future<void>.delayed(Duration.zero);
      expect(errors, isEmpty);
      expect(lateAcquisitions, 0);
      expect(store.readBusy, false);
      expect(h.calls, 0);
    },
  );
  for (final disposing in [false, true]) {
    test(
      'linked recheck original cleanup response remains owned disposing=$disposing',
      () async {
        final r = await jointRecheckRecords(), h = JointRecheckHost();
        final store = FramedJointRecheckStore(r), c = framedLinked(r, h, store);
        await c.load();
        store.verifies = 0;
        store.hold = 'pre';
        store.fence = Completer<void>();
        final ack = Completer<void>();
        if (disposing) {
          h.disposal = () => ack.future;
        } else {
          h.cancellation = () => ack.future;
        }
        final before = Map.of(r.values), pending = c.recheck(c.request!);
        await waitFrameUntil(() => store.entered == 'pre');
        Future<void>? stopping;
        if (disposing) {
          c.dispose();
          await waitFrameUntil(() => h.disposals == 1);
        } else {
          stopping = c.stop();
          await waitFrameUntil(() => h.cancels == 1);
        }
        store.fence!.complete();
        await Future<void>.delayed(Duration.zero);
        try {
          expect(c.busy, true);
          expect(store.readBusy, true);
          expect(
            () => ImportedJointCommitCopyRecheckStore(r).acquire(),
            throwsStateError,
          );
        } finally {
          ack.complete();
          await stopping;
          await pending;
          c.dispose();
          await Future<void>.delayed(Duration.zero);
        }
        expect(store.readBusy, false);
        expect(h.calls, 0);
        expect(r.values, before);
        expect(r.updatesSeen, everyElement(isEmpty));
      },
    );
  }
  for (final disposeFirst in [false, true]) {
    test(
      'crossed original recheck cleanup retains all frames disposeFirst=$disposeFirst',
      () async {
        final r = await jointRecheckRecords(), h = JointRecheckHost();
        final own = FramedJointRecheckStore(r), c = framedLinked(r, h, own);
        await c.load();
        own.verifies = 0;
        own.hold = 'pre';
        own.fence = Completer<void>();
        final cancelAck = Completer<void>(), disposeAck = Completer<void>();
        h.cancellation = () => cancelAck.future;
        h.disposal = () => disposeAck.future;
        final before = Map.of(r.values), pending = c.recheck(c.request!);
        await waitFrameUntil(() => own.entered == 'pre');
        final stopping = c.stop();
        await waitFrameUntil(() => h.cancels == 1);
        c.dispose();
        await waitFrameUntil(() => h.disposals == 1);
        own.fence!.complete();
        await Future<void>.delayed(Duration.zero);
        expect(own.readBusy, true);
        if (disposeFirst) {
          disposeAck.complete();
          await c.cleanupFuture;
        } else {
          cancelAck.complete();
          await stopping;
        }
        expect(own.readBusy, true);
        if (disposeFirst) {
          cancelAck.complete();
          await stopping;
        } else {
          disposeAck.complete();
          await c.cleanupFuture;
        }
        await pending;
        expect(own.readBusy, false);
        expect(h.calls, 0);
        expect(r.values, before);
        expect(r.updatesSeen, everyElement(isEmpty));
      },
    );
  }
  for (final lateCancel in [false, true]) {
    test(
      'failed original recheck cleanup remains sticky lateCancel=$lateCancel',
      () async {
        final r = await jointRecheckRecords(), h = JointRecheckHost();
        final store = FramedJointRecheckStore(r), c = framedLinked(r, h, store);
        await c.load();
        store.verifies = 0;
        store.hold = 'pre';
        store.fence = Completer<void>();
        final cancelAck = Completer<void>(), disposeAck = Completer<void>();
        h.cancellation = () => cancelAck.future;
        h.disposal = () => disposeAck.future;
        final pending = c.recheck(c.request!);
        await waitFrameUntil(() => store.entered == 'pre');
        final stopping = c.stop();
        await waitFrameUntil(() => h.cancels == 1);
        c.dispose();
        await waitFrameUntil(() => h.disposals == 1);
        if (lateCancel) {
          disposeAck.complete();
          await c.cleanupFuture;
          cancelAck.completeError(StateError('private late cancel'));
        } else {
          cancelAck.complete();
          await stopping;
          disposeAck.completeError(StateError('private late dispose'));
        }
        await stopping;
        await c.cleanupFuture;
        store.fence!.complete();
        await pending;
        expect(c.cleanupUncertain, true);
        expect(store.readBusy, true);
        expect(
          () => ImportedJointCommitCopyRecheckStore(r).acquire(),
          throwsStateError,
        );
        store.release(
          store.acquired!,
        ); // Reconcile only this fixture's original token.
      },
    );
  }
  test(
    'lost original recheck token never releases replacement owner',
    () async {
      final r = await jointRecheckRecords(), h = JointRecheckHost();
      final store = FramedJointRecheckStore(r), c = framedLinked(r, h, store);
      await c.load();
      store.verifies = 0;
      store.hold = 'pre';
      store.fence = Completer<void>();
      final before = Map.of(r.values), pending = c.recheck(c.request!);
      await waitFrameUntil(() => store.entered == 'pre');
      store.release(store.acquired!);
      final replacement = ImportedJointCommitCopyRecheckStore(r),
          token = replacement.acquire();
      try {
        store.fence!.complete();
        await pending;
        c.dispose();
        await c.cleanupFuture;
        replacement.requireLease(token);
        expect(c.cleanupUncertain, true);
        expect(h.calls, 0);
        expect(r.values, before);
      } finally {
        replacement.release(token);
      }
    },
  );
  test(
    'coalesced automatic recheck cleanup announces Stop immediately',
    () async {
      final r = await jointRecheckRecords(), h = JointRecheckHost();
      final store = FramedJointRecheckStore(r), c = framedLinked(r, h, store);
      await c.load();
      final ack = Completer<void>();
      h.cancellation = () => ack.future;
      h.onRead = () {
        h.clean = false;
      };
      h.fail = true;
      final pending = c.recheck(c.request!);
      await waitFrameUntil(() => h.cancels == 1);
      expect(c.canStop, true);
      var notifications = 0;
      c.addListener(() {
        notifications++;
      });
      final stopping = c.stop();
      expect(c.canStop, false);
      expect(notifications, 1);
      expect(c.busy, true);
      await c.stop();
      expect(h.cancels, 1);
      ack.complete();
      await stopping;
      await pending;
      expect(store.readBusy, false);
      expect(c.resultCurrent, false);
      expect(r.updatesSeen, everyElement(isEmpty));
      c.dispose();
      await c.cleanupFuture;
    },
  );
  for (final fromStop in [false, true]) {
    test(
      'recheck notification retirement is safe fromStop=$fromStop',
      () async {
        final r = await jointRecheckRecords(), h = JointRecheckHost();
        final store = FramedJointRecheckStore(r), c = framedLinked(r, h, store);
        await c.load();
        store.verifies = 0;
        store.hold = 'pre';
        store.fence = Completer<void>();
        final errors = <Object>[], oldHandler = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details.exception);
        addTearDown(() => FlutterError.onError = oldHandler);
        c.addListener(() {
          if (fromStop ? c.busy && !c.canStop : c.canStop) c.dispose();
        });
        final pending = c.recheck(c.request!);
        if (fromStop) {
          await waitFrameUntil(() => store.entered == 'pre');
          await c.stop();
        }
        store.fence!.complete();
        await pending;
        await c.cleanupFuture;
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        expect(store.readBusy, false);
        expect(h.calls, 0);
        expect(h.disposals, 1);
        expect(r.updatesSeen, everyElement(isEmpty));
      },
    );
  }

  test(
    'linked load lost original token cannot release replacement owner',
    () async {
      final r = await jointRecheckRecords(), h = JointRecheckHost();
      final store = FramedJointRecheckStore(r), c = framedLinked(r, h, store);
      store.hold = 'pre';
      store.fence = Completer<void>();
      final before = Map.of(r.values), pending = c.load();
      await waitFrameUntil(() => store.entered == 'pre');
      store.release(store.acquired!);
      final replacement = ImportedJointCommitCopyRecheckStore(r),
          token = replacement.acquire();
      try {
        store.fence!.complete();
        await pending;
        c.dispose();
        await c.cleanupFuture;
        replacement.requireLease(token);
        expect(c.cleanupUncertain, true);
        expect(r.values, before);
        expect(h.calls, 0);
      } finally {
        replacement.release(token);
      }
    },
  );
}
