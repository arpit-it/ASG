// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/controllers/imported_commit_copy_recheck_controller.dart';
import 'package:asg/models/imported_commit_copy_recheck.dart';
import 'package:asg/services/imported_commit_copy_recheck_host.dart';
import 'package:asg/services/imported_commit_copy_recheck_store.dart';
import 'package:asg/services/imported_commit_copy_store.dart';

import 'imported_commit_copy_recheck_test.dart'
    show preparedCopyHistory, recheckResult;
import 'imported_commit_copy_controller_test.dart'
    show CopyRecords, copyRecords, waitUntil;

Future<CopyRecords> recheckRecords() async {
  final r = await copyRecords();
  r.values[ImportedCommitCopyStore.key('/project')] =
      preparedCopyHistory().recordJson;
  r.updatesSeen.clear();
  return r;
}

class RecheckHost implements ImportedCommitCopyRecheckHost {
  int calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  String status = 'matching';
  bool clean = true, fail = false, failCleanup = false, supportedValue = true;
  Completer<ImportedCommitCopyRecheckObservation>? gate;
  void Function(ImportedCommitCopyRecheckRequest)? onRead;
  @override
  bool get supported => supportedValue;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedCommitCopyRecheckObservation? get lastObservation => null;
  @override
  Future<ImportedCommitCopyRecheckObservation> recheck(
    ImportedCommitCopyRecheckRequest request,
  ) async {
    calls++;
    onRead?.call(request);
    if (fail) throw StateError('private');
    return gate == null
        ? recheckResult(request, status: status)
        : await gate!.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cancellation?.call();
    if (failCleanup) throw StateError('private cleanup');
    clean = true;
    if (gate != null && !gate!.isCompleted) {
      gate!.completeError(StateError('stopped'));
    }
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

ImportedCommitCopyRecheckController recheckController(
  CopyRecords r,
  RecheckHost host, {
  String? expectedDigest,
}) {
  var id = 0;
  return ImportedCommitCopyRecheckController(
    root: '/project',
    store: ImportedCommitCopyRecheckStore(r),
    host: host,
    expectedHistoryDigest: expectedDigest,
    recheckId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

class FramedRecheckStore extends ImportedCommitCopyRecheckStore {
  FramedRecheckStore(super.records);
  String? hold, entered;
  Completer<void>? fence;
  int verifies = 0;
  Object? acquired;
  @override
  Object acquire() => acquired = super.acquire();
  Future<void> waitFrame(String frame) async {
    if (hold == frame) {
      entered = frame;
      await fence!.future;
    }
  }

  @override
  Future<void> verify(
    ImportedCommitCopyRecheckSelection selected,
    void Function() alive,
  ) async {
    final frame = ++verifies == 1 ? 'pre' : 'post';
    await waitFrame(frame);
    await super.verify(selected, alive);
    await waitFrame('${frame}Ack');
  }
}

ImportedCommitCopyRecheckController framedRecheck(
  CopyRecords r,
  RecheckHost h,
  FramedRecheckStore store,
) {
  var id = 0;
  return ImportedCommitCopyRecheckController(
    root: '/project',
    store: store,
    host: h,
    expectedHistoryDigest: preparedCopyHistory().digest,
    recheckId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

void main() {
  test(
    'load and explicit native read use only zero-update durable fences',
    () async {
      final r = await recheckRecords(),
          h = RecheckHost(),
          before = Map<String, String>.of(r.values);
      final c = recheckController(r, h);
      await c.load();
      expect(h.calls, 0);
      expect(c.canRecheck, true);
      await c.recheck(c.request!);
      expect(h.calls, 1);
      expect(c.result!.status, ImportedCommitCopyRecheckStatus.matching);
      expect(c.resultCurrent, true);
      expect(r.values, before);
      expect(r.updatesSeen.every((m) => m.isEmpty), true);
      c.dispose();
    },
  );
  test('clicked history and runtime changes prevent dispatch', () async {
    final r = await recheckRecords(), h = RecheckHost();
    final wrong = recheckController(r, h, expectedDigest: 'f' * 64);
    await wrong.load();
    expect(wrong.canRecheck, false);
    wrong.dispose();
    final c = recheckController(r, h);
    await c.load();
    r.values[ImportedCommitCopyRecheckStore.runtimeKey] = 'changed';
    await c.recheck(c.request!);
    expect(h.calls, 0);
    expect(c.result, isNull);
    c.dispose();
  });
  test(
    'durable admission gate revoked before helper entry has zero dispatch',
    () async {
      final r = await recheckRecords(),
          h = RecheckHost(),
          c = recheckController(r, RecheckHost());
      await c.load();
      final live = recheckController(r, h);
      await live.load();
      r.gate = Completer<void>();
      final pending = live.recheck(live.request!);
      await Future<void>.delayed(Duration.zero);
      r.values[ImportedCommitCopyStore.key('/project')] = 'changed';
      r.gate!.complete();
      await pending;
      expect(h.calls, 0);
      expect(live.result, isNull);
      live.dispose();
      c.dispose();
    },
  );
  test('changed current inputs after host completion cannot publish', () async {
    final r = await recheckRecords(), h = RecheckHost();
    final c = recheckController(r, h);
    await c.load();
    h.onRead = (_) =>
        r.values[ImportedCommitCopyRecheckStore.runtimeKey] = 'changed';
    await c.recheck(c.request!);
    expect(h.calls, 1);
    expect(c.result, isNull);
    expect(c.error, isNotNull);
    c.dispose();
  });
  test(
    'Stop retains previous observation as historical and never writes',
    () async {
      final r = await recheckRecords(), h = RecheckHost();
      final c = recheckController(r, h);
      await c.load();
      await c.recheck(c.request!);
      final old = c.result;
      await c.load();
      h.gate = Completer();
      final pending = c.recheck(c.request!);
      await waitUntil(() => h.calls == 2);
      await c.stop();
      await pending;
      expect(c.result, same(old));
      expect(c.resultCurrent, false);
      expect(r.updatesSeen.every((m) => m.isEmpty), true);
      c.dispose();
    },
  );
  test('failed retry never relabels previous result as current', () async {
    final r = await recheckRecords(), h = RecheckHost();
    final c = recheckController(r, h);
    await c.load();
    await c.recheck(c.request!);
    final old = c.result;
    await c.load();
    h.fail = true;
    await c.recheck(c.request!);
    expect(c.result, same(old));
    expect(c.resultCurrent, false);
    c.dispose();
  });
  test(
    'disposed read cannot publish and retains lease until owned cleanup',
    () async {
      final r = await recheckRecords(), h = RecheckHost();
      final c = recheckController(r, h);
      await c.load();
      await c.load();
      h.gate = Completer();
      final pending = c.recheck(c.request!);
      await waitUntil(() => h.calls == 1);
      c.dispose();
      await pending;
      expect(c.result, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(ImportedCommitCopyRecheckStore(r).readBusy, false);
    },
  );
  test(
    'uncertain cleanup blocks replacement controller and preserves history',
    () async {
      final r = await recheckRecords(),
          h = RecheckHost()
            ..clean = false
            ..fail = true
            ..failCleanup = true;
      final c = recheckController(r, h);
      await c.load();
      h.clean = true;
      final request = c.request!;
      h.onRead = (_) => h.clean = false;
      await c.recheck(request);
      expect(c.cleanupUncertain, true);
      expect(ImportedCommitCopyRecheckStore(r).readBusy, true);
      final other = recheckController(r, RecheckHost());
      await other.load();
      expect(other.canRecheck, false);
      expect(other.workerBlocked, true);
      other.dispose();
      c.dispose();
    },
  );
  test(
    'a refused read retains the previous completed content observation',
    () async {
      final r = await recheckRecords(), h = RecheckHost();
      final c = recheckController(r, h);
      await c.load();
      await c.recheck(c.request!);
      final previous = c.result;
      await c.load();
      h.status = 'refused';
      await c.recheck(c.request!);
      expect(c.result!.status, ImportedCommitCopyRecheckStatus.refused);
      expect(c.lastObserved, same(previous));
      expect(r.updatesSeen.every((m) => m.isEmpty), true);
      c.dispose();
    },
  );
  for (final phase in ['pre', 'preAck', 'post', 'postAck']) {
    test(
      'clean disposal retains original recheck through held $phase durable response',
      () async {
        final r = await recheckRecords(), h = RecheckHost();
        // The controller and every competing worker share the same record store.
        final store = FramedRecheckStore(r), c = framedRecheck(r, h, store);
        await c.load();
        await c.recheck(c.request!);
        final old = c.lastObserved, before = Map.of(r.values);
        await c.load();
        store.verifies = 0;
        store.hold = phase;
        store.fence = Completer<void>();
        final calls = h.calls;
        var settled = false;
        final pending = c.recheck(c.request!).then((_) {
          settled = true;
        });
        try {
          await waitUntil(() => store.entered == phase);
          expect(h.cleanupConfirmed, true);
          c.dispose();
          await waitUntil(() => h.disposals == 1);
          await Future<void>.delayed(Duration.zero);
          expect(settled, false);
          expect(c.busy, true);
          expect(store.readBusy, true);
          expect(
            () => ImportedCommitCopyRecheckStore(r).acquire(),
            throwsStateError,
          );
        } finally {
          store.fence!.complete();
          await pending;
          c.dispose();
        }
        expect(store.readBusy, false);
        expect(c.lastObserved, same(old));
        expect(c.resultCurrent, false);
        expect(h.calls, calls + (phase.startsWith('post') ? 1 : 0));
        expect(r.values, before);
        expect(r.updatesSeen, everyElement(isEmpty));
      },
    );
  }
  for (final disposeFirst in [false, true]) {
    test(
      'crossed original recheck cleanup retains all frames disposeFirst=$disposeFirst',
      () async {
        final r = await recheckRecords(), h = RecheckHost();
        final own = FramedRecheckStore(r), c = framedRecheck(r, h, own);
        await c.load();
        own.verifies = 0;
        own.hold = 'pre';
        own.fence = Completer<void>();
        final cancelAck = Completer<void>(), disposeAck = Completer<void>();
        h.cancellation = () => cancelAck.future;
        h.disposal = () => disposeAck.future;
        final before = Map.of(r.values), pending = c.recheck(c.request!);
        await waitUntil(() => own.entered == 'pre');
        final stopping = c.stop();
        await waitUntil(() => h.cancels == 1);
        c.dispose();
        await waitUntil(() => h.disposals == 1);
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
        final r = await recheckRecords(), h = RecheckHost();
        final store = FramedRecheckStore(r), c = framedRecheck(r, h, store);
        await c.load();
        store.verifies = 0;
        store.hold = 'pre';
        store.fence = Completer<void>();
        final cancelAck = Completer<void>(), disposeAck = Completer<void>();
        h.cancellation = () => cancelAck.future;
        h.disposal = () => disposeAck.future;
        final pending = c.recheck(c.request!);
        await waitUntil(() => store.entered == 'pre');
        final stopping = c.stop();
        await waitUntil(() => h.cancels == 1);
        c.dispose();
        await waitUntil(() => h.disposals == 1);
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
          () => ImportedCommitCopyRecheckStore(r).acquire(),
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
      final r = await recheckRecords(), h = RecheckHost();
      final store = FramedRecheckStore(r), c = framedRecheck(r, h, store);
      await c.load();
      store.verifies = 0;
      store.hold = 'pre';
      store.fence = Completer<void>();
      final before = Map.of(r.values), pending = c.recheck(c.request!);
      await waitUntil(() => store.entered == 'pre');
      store.release(store.acquired!);
      final replacement = ImportedCommitCopyRecheckStore(r),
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
      final r = await recheckRecords(), h = RecheckHost();
      final store = FramedRecheckStore(r), c = framedRecheck(r, h, store);
      await c.load();
      final ack = Completer<void>();
      h.cancellation = () => ack.future;
      h.onRead = (_) {
        h.clean = false;
      };
      h.fail = true;
      final pending = c.recheck(c.request!);
      await waitUntil(() => h.cancels == 1);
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
        final r = await recheckRecords(), h = RecheckHost();
        final store = FramedRecheckStore(r), c = framedRecheck(r, h, store);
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
          await waitUntil(() => store.entered == 'pre');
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
  for (final phase in ['post', 'postAck']) {
    test(
      'Stop during settled-host $phase preserves historical observation and ownership',
      () async {
        final r = await recheckRecords(), h = RecheckHost();
        final store = FramedRecheckStore(r), c = framedRecheck(r, h, store);
        await c.load();
        await c.recheck(c.request!);
        final old = c.lastObserved, before = Map.of(r.values);
        await c.load();
        store.verifies = 0;
        store.hold = phase;
        store.fence = Completer<void>();
        final pending = c.recheck(c.request!);
        await waitUntil(() => store.entered == phase);
        await c.stop();
        expect(c.busy, true);
        expect(c.canStop, false);
        expect(store.readBusy, true);
        expect(
          () => ImportedCommitCopyRecheckStore(r).acquire(),
          throwsStateError,
        );
        store.fence!.complete();
        await pending;
        expect(c.lastObserved, same(old));
        expect(c.result, same(old));
        expect(c.resultCurrent, false);
        expect(store.readBusy, false);
        expect(r.values, before);
        expect(r.updatesSeen, everyElement(isEmpty));
        c.dispose();
        await c.cleanupFuture;
      },
    );
  }
}
