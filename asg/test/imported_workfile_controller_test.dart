// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/controllers/imported_workfile_controller.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/services/imported_workfile_host.dart';
import 'package:asg/services/imported_workfile_store.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_index_controller_test.dart' as baseline;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_commit_copy_controller_test.dart' show waitUntil;
import 'imported_workfile_comparison_test.dart' show workfileObservationData;

class WorkfileHost implements ImportedWorkfileHost {
  int calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  bool clean = true, available = true, fail = false, failCancel = false;
  Completer<ImportedWorkfileObservation>? gate;
  void Function()? onRead;
  @override
  bool get supported => available;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedWorkfileObservation? get lastObservation => null;
  @override
  Future<ImportedWorkfileObservation> inspect(ImportedWorkfileRequest r) async {
    calls++;
    onRead?.call();
    if (fail) throw StateError('private error');
    return gate == null
        ? ImportedWorkfileObservation.fromJson(
            jsonEncode(workfileObservationData(r)),
            request: r,
          )
        : await gate!.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cancellation?.call();
    if (failCancel) throw StateError('private cleanup');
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

Future<ImportedIndexController> readyIndex(ProposalRecords r) async {
  final index = baseline.indexController(r, baseline.IndexHost());
  final request = await index.prepare();
  await index.inspect(request!, confirmed: true);
  expect(index.observationCurrent, true);
  // Workfile assertions count their own read-only fences, independent of
  // any acknowledged metadata written by the prerequisite index workflow.
  r.updatesSeen.clear();
  return index;
}

ImportedWorkfileController workfileController(
  ProposalRecords r,
  WorkfileHost h,
  ImportedIndexController index,
) {
  var n = 0;
  return ImportedWorkfileController(
    root: '/project',
    store: ImportedWorkfileStore(r),
    host: h,
    index: index,
    comparisonId: () => (++n).toRadixString(16).padLeft(32, '0'),
  );
}

class TrackedWorkfileStore extends ImportedWorkfileStore {
  TrackedWorkfileStore(super.records);
  Object? acquired;
  @override
  Object acquire() => acquired = super.acquire();
}

void main() {
  for (final postHost in [false, true]) {
    test(
      'settled host disposal retains ownership through ${postHost ? 'posthost' : 'prehost'} durable fence',
      () async {
        final records = await baseline.indexRecords(), host = WorkfileHost();
        final index = await readyIndex(records);
        final c = workfileController(records, host, index);
        final request = (await c.prepare(['lib/main.dart']))!;
        final count = records.updatesSeen.where((u) => u.isEmpty).length;
        final fence = Completer<void>();
        if (postHost) {
          host.onRead = () => records.gate = fence;
        } else {
          records.gate = fence;
        }
        var settled = false;
        final pending = c.inspect(request, confirmed: true).then((_) {
          settled = true;
        });
        try {
          await waitUntil(
            () =>
                records.updatesSeen.where((u) => u.isEmpty).length >=
                count + (postHost ? 2 : 1),
          );
          expect(host.calls, postHost ? 1 : 0);
          expect(
            host.cleanupConfirmed,
            true,
          ); // No active native helper is claimed.
          c.dispose();
          await waitUntil(() => host.disposals == 1);
          await Future<void>.delayed(Duration.zero);
          expect(settled, false);
          expect(ImportedWorkfileStore(records).readBusy, true);
          expect(
            () => ImportedWorkfileStore(records).acquire(),
            throwsStateError,
          );
        } finally {
          records.gate = null;
          fence.complete();
          await pending;
          c.dispose();
          index.dispose();
        }
        expect(ImportedWorkfileStore(records).readBusy, false);
        expect(c.observation, isNull);
      },
    );
  }

  test(
    'no auto dispatch exact one-use selection consent and zero writes',
    () async {
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = WorkfileHost();
      final c = workfileController(r, h, index);
      final before = Map.of(r.values);
      expect(h.calls, 0);
      final first = await c.prepare(['lib/main.dart']);
      expect(h.calls, 0);
      await c.inspect(first!, confirmed: false);
      expect(h.calls, 0);
      final next = await c.prepare(['lib/main.dart']);
      expect(next!.comparisonId, isNot(first.comparisonId));
      await c.inspect(
        ImportedWorkfileRequest.restore(next.requestJson),
        confirmed: true,
      );
      expect(h.calls, 0);
      await c.inspect(next, confirmed: true);
      expect(h.calls, 1);
      expect(c.observationCurrent, true);
      await c.inspect(next, confirmed: true);
      expect(h.calls, 1);
      expect(r.values, before);
      expect(r.updatesSeen.every((m) => m.isEmpty), true);
      c.dispose();
      index.dispose();
    },
  );
  test(
    'current index required and unindexed selection never dispatches',
    () async {
      final r = await baseline.indexRecords();
      final index = baseline.indexController(r, baseline.IndexHost());
      final h = WorkfileHost();
      final c = workfileController(r, h, index);
      expect(await c.prepare(['lib/main.dart']), null);
      expect(h.calls, 0);
      final request = await index.prepare();
      await index.inspect(request!, confirmed: true);
      expect(await c.prepare(['lib/missing.dart']), null);
      expect(h.calls, 0);
      c.dispose();
      index.dispose();
    },
  );
  test('replacing or disposing index during consent invalidates exact pending request', () async {
    for (final dispose in [false, true]) {
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = WorkfileHost();
      final c = workfileController(r, h, index);
      final request = await c.prepare(['lib/main.dart']);
      if (dispose) {
        index.dispose();
      } else {
        final newer = await index.prepare();
        await index.inspect(newer!, confirmed: true);
      }
      await c.inspect(request!, confirmed: true);
      expect(h.calls, 0);
      expect(c.observationCurrent, false);
      c.dispose();
      if (!dispose) index.dispose();
    }
  });
  test(
    'each durable input changed during consent or dispatch rejects publication',
    () async {
      for (final key in [
        ImportedWorkfileStore.runtimeKey,
        InspectedFolderStore.key,
      ]) {
        for (final duringRead in [false, true]) {
          final r = await baseline.indexRecords();
          final index = await readyIndex(r);
          final h = WorkfileHost();
          final c = workfileController(r, h, index);
          final request = await c.prepare(['lib/main.dart']);
          if (duringRead) {
            h.onRead = () => r.values[key] = 'changed';
          } else {
            r.values[key] = 'changed';
          }
          await c.inspect(request!, confirmed: true);
          expect(h.calls, duringRead ? 1 : 0);
          expect(c.observationCurrent, false);
          expect(c.observation, null);
          expect(c.error, isNot(contains('private')));
          expect(r.updatesSeen.every((m) => m.isEmpty), true);
          c.dispose();
          index.dispose();
        }
      }
    },
  );
  test('synchronous Stop listener blocks process entry without repeated notifications', () async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = WorkfileHost();
    final c = workfileController(r, h, index);
    final request = await c.prepare(['lib/main.dart']);
    c.addListener(() {
      if (c.canStop) unawaited(c.cancel());
    });
    await c.inspect(request!, confirmed: true);
    expect(h.calls, 0);
    expect(c.observation, null);
    expect(ImportedWorkfileStore(r).readBusy, false);
    c.dispose();
    index.dispose();
  });
  test('pending comparison holds shared source lease through Stop and blocks index reads', () async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = WorkfileHost()..gate = Completer();
    final c = workfileController(r, h, index);
    final request = await c.prepare(['lib/main.dart']);
    final pending = c.inspect(request!, confirmed: true);
    await waitUntil(() => h.calls == 1);
    expect(await index.prepare(), null);
    expect(ImportedWorkfileStore(r).readBusy, true);
    await c.cancel();
    await pending;
    expect(c.observation, null);
    expect(ImportedWorkfileStore(r).readBusy, false);
    c.dispose();
    index.dispose();
  });
  test('dispose pending comparison excludes late completion and releases only clean ownership', () async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = WorkfileHost()..gate = Completer();
    final c = workfileController(r, h, index);
    final request = await c.prepare(['lib/main.dart']);
    final pending = c.inspect(request!, confirmed: true);
    await waitUntil(() => h.calls == 1);
    c.dispose();
    await pending;
    await Future<void>.delayed(Duration.zero);
    expect(c.observation, null);
    expect(ImportedWorkfileStore(r).readBusy, false);
    index.dispose();
  });
  test('failed retry retains historical comparison and uncertain cleanup holds ownership', () async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = WorkfileHost();
    final c = workfileController(r, h, index);
    var request = await c.prepare(['lib/main.dart']);
    await c.inspect(request!, confirmed: true);
    final previous = c.lastObserved;
    request = await c.prepare(['lib/main.dart']);
    h.onRead = () => h.clean = false;
    h.fail = true;
    h.failCancel = true;
    await c.inspect(request!, confirmed: true);
    expect(c.lastObserved, same(previous));
    expect(c.observationCurrent, false);
    expect(c.cleanupUncertain, true);
    expect(await c.prepare(['lib/main.dart']), null);
    expect(ImportedWorkfileStore(r).readBusy, true);
    h.clean = true;
    h.failCancel = false;
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(ImportedWorkfileStore(r).readBusy, false);
    index.dispose();
  });
  test(
    'prepare durable fence after disposal opens no consent or worker',
    () async {
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = WorkfileHost();
      final c = workfileController(r, h, index);
      r.gate = Completer();
      final pending = c.prepare(['lib/main.dart']);
      await Future<void>.delayed(Duration.zero);
      c.dispose();
      r.gate!.complete();
      expect(await pending, null);
      expect(h.calls, 0);
      expect(c.confirming, false);
      index.dispose();
    },
  );
  test('dispose from busy notification retires without suppressing original cleanup', () async {
    final records = await baseline.indexRecords();
    final originalIndex = await readyIndex(records), host = WorkfileHost();
    final c = workfileController(records, host, originalIndex);
    final request = (await c.prepare(['lib/main.dart']))!;
    final errors = <Object>[];
    final previous = FlutterError.onError;
    FlutterError.onError = (details) => errors.add(details.exception);
    addTearDown(() => FlutterError.onError = previous);
    c.addListener(() {
      if (c.canStop) c.dispose();
    });
    await c.inspect(request, confirmed: true);
    await Future<void>.delayed(Duration.zero);
    expect(errors, isEmpty);
    expect(host.calls, 0);
    expect(host.disposals, 1);
    expect(c.observation, isNull);
    expect(c.store.readBusy, false);
    originalIndex.dispose();
  });
  test('coalesced cleanup still immediately announces explicit Stop', () async {
    final records = await baseline.indexRecords(), host = WorkfileHost();
    final index = await readyIndex(records),
        c = workfileController(records, host, index);
    final request = (await c.prepare(['lib/main.dart']))!;
    final ack = Completer<void>();
    host.fail = true;
    host.onRead = () => host.clean = false;
    host.cancellation = () => ack.future;
    final pending = c.inspect(request, confirmed: true);
    await waitUntil(() => host.cancels == 1);
    var sawStopping = false;
    c.addListener(() {
      if (c.stopping) sawStopping = true;
    });
    final stopping = c.cancel();
    try {
      expect(sawStopping, true);
      expect(c.stopping, true);
      expect(host.cancels, 1);
      expect(c.store.readBusy, true);
    } finally {
      ack.complete();
      await pending;
      await stopping;
      c.dispose();
      await c.cleanupFuture;
      index.dispose();
    }
    expect(c.store.readBusy, false);
  });
  for (final disposeFirst in [false, true]) {
    test(
      'crossed cancellation and disposal acknowledgments hold original lease disposeFirst=$disposeFirst',
      () async {
        final records = await baseline.indexRecords(), host = WorkfileHost();
        final index = await readyIndex(records),
            c = workfileController(records, host, index);
        final scope = (await c.prepare(['lib/main.dart']))!;
        final fence = Completer<void>(),
            cancelAck = Completer<void>(),
            disposeAck = Completer<void>();
        final count = records.updatesSeen.where((u) => u.isEmpty).length;
        records.gate = fence;
        host.cancellation = () => cancelAck.future;
        host.disposal = () => disposeAck.future;
        final pending = c.inspect(scope, confirmed: true);
        await waitUntil(
          () => records.updatesSeen.where((u) => u.isEmpty).length > count,
        );
        final stopping = c.cancel();
        await waitUntil(() => host.cancels == 1);
        c.dispose();
        await waitUntil(() => host.disposals == 1);
        records.gate = null;
        fence.complete();
        await Future<void>.delayed(Duration.zero);
        expect(host.calls, 0);
        expect(c.store.readBusy, true);
        expect(c.busy, true);
        if (disposeFirst) {
          disposeAck.complete();
          await c.cleanupFuture;
        } else {
          cancelAck.complete();
          await stopping;
        }
        expect(c.store.readBusy, true);
        if (disposeFirst) {
          cancelAck.complete();
          await stopping;
        } else {
          disposeAck.complete();
          await c.cleanupFuture;
        }
        await pending;
        expect(c.store.readBusy, false);
        expect(c.observation, isNull);
        index.dispose();
      },
    );
  }
  for (final lateCancelFailure in [false, true]) {
    test(
      'failed original acknowledgment retains token lateCancelFailure=$lateCancelFailure',
      () async {
        final records = await baseline.indexRecords(), host = WorkfileHost();
        final index = await readyIndex(records),
            c = workfileController(records, host, index);
        final scope = (await c.prepare(['lib/main.dart']))!;
        final count = records.updatesSeen.where((u) => u.isEmpty).length;
        final fence = Completer<void>(), ack = Completer<void>();
        records.gate = fence;
        host.disposal = () async {
          if (!lateCancelFailure) throw StateError('PRIVATE_DISPOSE');
        };
        if (lateCancelFailure) {
          host.cancellation = () async {
            await ack.future;
            throw StateError('PRIVATE_CANCEL');
          };
        }
        final pending = c.inspect(scope, confirmed: true);
        await waitUntil(
          () => records.updatesSeen.where((u) => u.isEmpty).length > count,
        );
        final stopping = lateCancelFailure ? c.cancel() : null;
        if (lateCancelFailure) await waitUntil(() => host.cancels == 1);
        c.dispose();
        await c.cleanupFuture;
        records.gate = null;
        fence.complete();
        if (lateCancelFailure) {
          ack.complete();
          await stopping;
        }
        await pending;
        expect(
          host.cleanupConfirmed,
          true,
        ); // This is failed app acknowledgment, not an OS claim.
        expect(c.cleanupUncertain, true);
        expect(c.store.readBusy, true);
        expect(c.observation, isNull);
        index.dispose();
      },
    );
  }
  test('Stop behind settled-host posthost fence preserves previous working comparison', () async {
    final records = await baseline.indexRecords(), host = WorkfileHost();
    final index = await readyIndex(records),
        c = workfileController(records, host, index);
    await c.inspect((await c.prepare(['lib/main.dart']))!, confirmed: true);
    final previous = c.lastObserved;
    final scope = (await c.prepare(['lib/main.dart']))!;
    final count = records.updatesSeen.where((u) => u.isEmpty).length;
    final fence = Completer<void>();
    host.onRead = () => records.gate = fence;
    final pending = c.inspect(scope, confirmed: true);
    await waitUntil(
      () => records.updatesSeen.where((u) => u.isEmpty).length >= count + 2,
    );
    await c.cancel();
    expect(c.store.readBusy, true);
    records.gate = null;
    fence.complete();
    await pending;
    expect(c.lastObserved, same(previous));
    expect(c.observationCurrent, false);
    expect(c.store.readBusy, false);
    c.dispose();
    await c.cleanupFuture;
    index.dispose();
  });
  test('lost original token proof cannot release replacement owner', () async {
    final records = await baseline.indexRecords(), host = WorkfileHost();
    final index = await readyIndex(records),
        store = TrackedWorkfileStore(records);
    final c = ImportedWorkfileController(
      root: '/project',
      store: store,
      host: host,
      index: index,
      comparisonId: () => 'a' * 32,
    );
    final scope = (await c.prepare(['lib/main.dart']))!;
    final before = Map.of(records.values),
        count = records.updatesSeen.where((u) => u.isEmpty).length;
    final fence = Completer<void>();
    records.gate = fence;
    final pending = c.inspect(scope, confirmed: true);
    await waitUntil(
      () => records.updatesSeen.where((u) => u.isEmpty).length > count,
    );
    c.dispose();
    await c.cleanupFuture;
    store.release(
      store.acquired!,
    ); // Explicit disposable-test reconciliation only.
    final replacement = ImportedWorkfileStore(records),
        token = replacement.acquire();
    try {
      records.gate = null;
      fence.complete();
      await pending;
      replacement.requireLease(token);
      expect(replacement.readBusy, true);
      expect(c.cleanupUncertain, true);
      expect(records.values, before);
      expect(host.calls, 0);
    } finally {
      replacement.release(token);
      index.dispose();
    }
  });
}
