// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_linked_commit_copy_recheck_controller.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_observation.dart';
import 'package:asg/services/imported_linked_commit_copy_recheck_host.dart';
import 'package:asg/services/imported_linked_commit_copy_recheck_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;

import 'imported_linked_commit_copy_recheck_store_test.dart'
    show LinkedRecheckRecords, linkedRecheckRecords;
import 'imported_linked_commit_copy_recheck_observation_test.dart'
    show linkedRecheckReceiptData;

class LinkedRecheckHost implements ImportedLinkedCommitCopyRecheckHost {
  int calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  bool clean = true, fail = false, failCleanup = false, supportedValue = true;
  String? refusal;
  Completer<ImportedLinkedCommitCopyRecheckObservation>? gate;
  void Function()? onRead;
  ImportedLinkedCommitCopyRecheckRequest? received;
  @override
  bool get supported => supportedValue;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedLinkedCommitCopyRecheckObservation? get lastObservation => null;
  ImportedLinkedCommitCopyRecheckObservation value(
    ImportedLinkedCommitCopyRecheckRequest request,
  ) {
    final data = linkedRecheckReceiptData(request);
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
    return ImportedLinkedCommitCopyRecheckObservation.fromJson(
      jsonEncode(data),
      request: request,
    );
  }

  @override
  Future<ImportedLinkedCommitCopyRecheckObservation> recheck(
    ImportedLinkedCommitCopyRecheckRequest request,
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

ImportedLinkedCommitCopyRecheckController linkedRecheckController(
  LinkedRecheckRecords records,
  LinkedRecheckHost host,
) {
  var id = 0;
  return ImportedLinkedCommitCopyRecheckController(
    root: '/project',
    store: ImportedLinkedCommitCopyRecheckStore(records),
    host: host,
    recheckId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

Future<void> entered(LinkedRecheckHost host) async {
  for (var i = 0; i < 100 && host.received == null; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(host.received, isNotNull);
}

class FramedLinkedRecheckStore extends ImportedLinkedCommitCopyRecheckStore {
  FramedLinkedRecheckStore(super.records);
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

  @override
  Future<void>? refresh(String root) =>
      hold == 'refresh' ? waitFrame('refresh') : super.refresh(root);

  Future<void> waitFrame(String frame) async {
    if (hold == frame) {
      entered = frame;
      await fence!.future;
    }
  }

  @override
  Future<void> verify(
    ImportedLinkedCommitCopyRecheckSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
    final frame = ++verifies == 1 ? 'pre' : 'post';
    await waitFrame(frame);
    await super.verify(selected, alive, lease: lease);
    await waitFrame('${frame}Ack');
  }
}

ImportedLinkedCommitCopyRecheckController framedLinked(
  LinkedRecheckRecords r,
  LinkedRecheckHost h,
  FramedLinkedRecheckStore store,
) {
  var id = 0;
  return ImportedLinkedCommitCopyRecheckController(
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
  test('load reviews without host IO then one-use read uses pre/post zero-update CAS', () async {
    final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
    final c = linkedRecheckController(records, host),
        before = Map.of(records.values);
    await c.load();
    expect(host.calls, 0);
    expect(c.canRecheck, true);
    expect(c.store.readBusy, false);
    final shown = c.request!;
    await c.recheck(shown);
    expect(host.calls, 1);
    expect(c.result!.status, ImportedLinkedCommitCopyRecheckStatus.matching);
    expect(c.resultCurrent, true);
    expect(c.lastObserved, c.result);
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
    final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
    final c = linkedRecheckController(records, host);
    await c.load();
    final shown = c.request!,
        equivalent = ImportedLinkedCommitCopyRecheckRequest.restore(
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
    records.values[ImportedLinkedCommitCopyRecheckStore.runtimeKey] = 'changed';
    await c.recheck(c.request!);
    expect(host.calls, 0);
    expect(c.resultCurrent, false);
    c.dispose();
  });
  test('changed saved inputs during host read keep dated facts historical and never write history', () async {
    final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
    final c = linkedRecheckController(records, host),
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
      final records = await linkedRecheckRecords(),
          host = LinkedRecheckHost()..gate = Completer();
      final c = linkedRecheckController(records, host);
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
      final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
      final c = linkedRecheckController(records, host);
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
      expect(c.store.readBusy, true);
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(c.store.readBusy, true);
      final replacement = linkedRecheckController(records, LinkedRecheckHost());
      await replacement.load();
      expect(replacement.canRecheck, false);
      expect(replacement.workerBlocked, true);
      replacement.dispose();
    }
  });
  test(
    'disposal retains lease until a late cleanup-uncertain receipt settles',
    () async {
      final records = await linkedRecheckRecords(),
          host = LinkedRecheckHost()..gate = Completer();
      final c = linkedRecheckController(records, host);
      await c.load();
      final running = c.recheck(c.request!);
      await entered(host);
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(c.store.readBusy, true);
      final replacement = linkedRecheckController(records, LinkedRecheckHost());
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
    final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
    final c = linkedRecheckController(records, host);
    await c.load();
    await c.recheck(c.request!);
    final old = c.lastObserved;
    await c.load();
    expect(c.resultCurrent, false);
    host.refusal = 'stopped';
    await c.recheck(c.request!);
    expect(c.result!.status, ImportedLinkedCommitCopyRecheckStatus.refused);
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
  for (final phase in ['refresh', 'pre', 'preAck']) {
    test('Stop reload during $phase retires only that review', () async {
      final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
      final store = FramedLinkedRecheckStore(records);
      final owner = framedLinked(records, host, store);
      addTearDown(owner.dispose);
      await owner.load();
      final request = owner.request!, history = owner.history!;
      await owner.recheck(request);
      final result = owner.result!, before = Map.of(records.values);
      var acquisitions = 0;
      store.onAcquire = () => acquisitions++;
      store.verifies = 0;
      store.hold = phase;
      store.fence = Completer<void>();
      final pending = owner.load();
      final leased = phase != 'refresh';
      late Future<void> Function() oldStop;
      try {
        await waitFrameUntil(() => store.entered == phase);
        expect(owner.canStop, isTrue);
        oldStop = owner.stopAction!;
        await oldStop();
        expect(owner.stopAction, isNull);
        expect(owner.busy, isTrue);
        expect(owner.history, same(history));
        expect(owner.request, isNull);
        expect(owner.resultCurrent, isFalse);
        expect(store.readBusy, leased);
        if (leased) store.requireLease(store.acquired!);
      } finally {
        store.fence!.complete();
        await pending;
      }
      expect(acquisitions, leased ? 1 : 0);
      expect(store.readBusy, isFalse);
      expect(owner.error, contains('stopped'));
      expect(owner.canRecheck, isFalse);
      expect(owner.request, isNull);
      expect(owner.result, same(result));
      expect(owner.resultCurrent, isFalse);
      expect((host.calls, host.cancels), (1, 0));

      store.hold = null;
      await owner.load();
      expect(owner.canRecheck, isTrue);
      expect(owner.request!.recheckId, isNot(request.recheckId));
      host.gate = Completer();
      host.received = null;
      final retry = owner.recheck(owner.request!);
      await entered(host);
      await oldStop();
      host.gate!.complete(host.value(owner.request!));
      await retry;
      expect((host.calls, host.cancels), (2, 0));
      expect(owner.resultCurrent, isTrue);
      expect(records.values, before);
      expect(records.updatesSeen, everyElement(isEmpty));
    });
  }
  for (final phase in ['pre', 'preAck']) {
    test(
      'linked load original $phase response retains token after clean disposal',
      () async {
        final r = await linkedRecheckRecords(), h = LinkedRecheckHost();
        final store = FramedLinkedRecheckStore(r),
            c = framedLinked(r, h, store);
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
            () => ImportedLinkedCommitCopyRecheckStore(r).acquire(),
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
      final r = await linkedRecheckRecords(), h = LinkedRecheckHost();
      final store = FramedLinkedRecheckStore(r), c = framedLinked(r, h, store);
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
        final r = await linkedRecheckRecords(), h = LinkedRecheckHost();
        final store = FramedLinkedRecheckStore(r),
            c = framedLinked(r, h, store);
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
            () => ImportedLinkedCommitCopyRecheckStore(r).acquire(),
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
        final r = await linkedRecheckRecords(), h = LinkedRecheckHost();
        final own = FramedLinkedRecheckStore(r), c = framedLinked(r, h, own);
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
        final r = await linkedRecheckRecords(), h = LinkedRecheckHost();
        final store = FramedLinkedRecheckStore(r),
            c = framedLinked(r, h, store);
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
          () => ImportedLinkedCommitCopyRecheckStore(r).acquire(),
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
      final r = await linkedRecheckRecords(), h = LinkedRecheckHost();
      final store = FramedLinkedRecheckStore(r), c = framedLinked(r, h, store);
      await c.load();
      store.verifies = 0;
      store.hold = 'pre';
      store.fence = Completer<void>();
      final before = Map.of(r.values), pending = c.recheck(c.request!);
      await waitFrameUntil(() => store.entered == 'pre');
      store.release(store.acquired!);
      final replacement = ImportedLinkedCommitCopyRecheckStore(r),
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
      final r = await linkedRecheckRecords(), h = LinkedRecheckHost();
      final store = FramedLinkedRecheckStore(r), c = framedLinked(r, h, store);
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
        final r = await linkedRecheckRecords(), h = LinkedRecheckHost();
        final store = FramedLinkedRecheckStore(r),
            c = framedLinked(r, h, store);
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
      final r = await linkedRecheckRecords(), h = LinkedRecheckHost();
      final store = FramedLinkedRecheckStore(r), c = framedLinked(r, h, store);
      store.hold = 'pre';
      store.fence = Completer<void>();
      final before = Map.of(r.values), pending = c.load();
      await waitFrameUntil(() => store.entered == 'pre');
      store.release(store.acquired!);
      final replacement = ImportedLinkedCommitCopyRecheckStore(r),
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
