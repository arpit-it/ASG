// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/imported_head_index_read_journal_store.dart';
import 'package:asg/models/imported_head_index_read_journal.dart';
import 'package:asg/services/imported_index_store.dart';

import 'imported_head_index_read_journal_store_test.dart'
    show headJournalRecords;

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/controllers/imported_workfile_controller.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/services/imported_workfile_store.dart';
import 'package:asg/controllers/imported_index_controller.dart';

import 'imported_linked_head_index_intent_test.dart' as linked;
import 'imported_linked_head_index_wire_test.dart' show linkedHeadData;

import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/services/imported_head_index_host.dart';
import 'package:asg/services/imported_head_index_store.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_index_controller_test.dart' as baseline;
import 'imported_workfile_controller_test.dart' as previous;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_commit_copy_controller_test.dart' show waitUntil;
import 'imported_head_index_observation_test.dart'
    show headIndexObservationData;

class HeadIndexHost implements ImportedHeadIndexHost {
  int calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  bool clean = true, available = true, fail = false, failCancel = false;
  Completer<ImportedHeadIndexObservation>? gate;
  void Function()? onRead;
  Map<String, Object?> Function(ImportedHeadIndexRequest)? reply;
  @override
  bool get supported => available;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedHeadIndexObservation? get lastObservation => null;
  @override
  Future<ImportedHeadIndexObservation> inspect(
    ImportedHeadIndexRequest r,
  ) async {
    calls++;
    onRead?.call();
    if (fail) throw StateError('private error');
    return gate == null
        ? ImportedHeadIndexObservation.fromJson(
            jsonEncode(reply?.call(r) ?? headIndexObservationData(r)),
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

Future<ImportedWorkfileController> readyWorkfile(ProposalRecords r) async {
  final index = await previous.readyIndex(r);
  final workfile = previous.workfileController(
    r,
    previous.WorkfileHost(),
    index,
  );
  final request = await workfile.prepare(['lib/main.dart']);
  await workfile.inspect(request!, confirmed: true);
  expect(workfile.observationCurrent, true);
  // Measure only this reader's fences, independently of prerequisite journals.
  r.updatesSeen.clear();
  return workfile;
}

void closeWorkfile(ImportedWorkfileController c) {
  c.dispose();
  c.index.dispose();
}

ImportedHeadIndexController headIndexController(
  ProposalRecords r,
  HeadIndexHost host,
  ImportedWorkfileController workfile,
) {
  var n = 0;
  return ImportedHeadIndexController(
    root: '/project',
    store: ImportedHeadIndexStore(r),
    host: host,
    workfile: workfile,
    readId: () => (++n).toRadixString(16).padLeft(32, '0'),
  );
}

class TrackedHeadIndexStore extends ImportedHeadIndexStore {
  TrackedHeadIndexStore(super.records);
  Object? acquired;
  @override
  Object acquire() => acquired = super.acquire();
}

class SuppliedLinkedWorkfile extends ImportedWorkfileController {
  SuppliedLinkedWorkfile(ProposalRecords records, ImportedIndexController index)
    : super(
        root: '/project',
        store: ImportedWorkfileStore(records),
        host: previous.WorkfileHost(),
        index: index,
      );
  final ImportedWorkfileRequest evidenceRequest = linked.parent();
  late final ImportedWorkfileObservation evidence = linked.value(
    evidenceRequest,
  );
  ImportedWorkfileObservation? replacement;
  bool valid = true;
  void invalidate() {
    valid = false;
    update();
  }

  @override
  bool get observationCurrent => !isDisposed && valid;
  @override
  ImportedWorkfileRequest? get resultRequest => evidenceRequest;
  @override
  ImportedWorkfileObservation? get observation => replacement ?? evidence;
}

Future<ImportedHeadIndexController> journalController(
  ProposalRecords records,
  HeadIndexHost host,
) async {
  final index = ImportedIndexController(
    root: '/project',
    store: ImportedIndexStore(records),
    host: baseline.IndexHost(),
  );
  await index.inspect((await index.prepare())!, confirmed: true);
  final workfile = ImportedWorkfileController(
    root: '/project',
    store: ImportedWorkfileStore(records),
    host: previous.WorkfileHost(),
    index: index,
  );
  await workfile.inspect(
    (await workfile.prepare(['lib/main.dart']))!,
    confirmed: true,
  );
  expect(workfile.observationCurrent, true);
  addTearDown(() async {
    workfile.dispose();
    await workfile.cleanupFuture;
    index.dispose();
    await index.cleanupFuture;
  });
  records.updatesSeen.clear();
  return headIndexController(records, host, workfile);
}

void main() {
  for (final postHost in [false, true]) {
    test(
      'settled host disposal retains ownership through ${postHost ? 'posthost' : 'prehost'} durable fence',
      () async {
        final records = await baseline.indexRecords(), host = HeadIndexHost();
        final index = await readyWorkfile(records);
        final c = headIndexController(records, host, index);
        final request = (await c.prepare())!;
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
                count + (postHost ? 3 : 1),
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
          expect(ImportedHeadIndexStore(records).readBusy, true);
          expect(
            () => ImportedHeadIndexStore(records).acquire(),
            throwsStateError,
          );
        } finally {
          records.gate = null;
          fence.complete();
          await pending;
          c.dispose();
          closeWorkfile(index);
        }
        expect(ImportedHeadIndexStore(records).readBusy, false);
        expect(c.observation, isNull);
      },
    );
  }

  test('dispose from busy notification retires without suppressing original cleanup', () async {
    final records = await baseline.indexRecords();
    final originalIndex = await readyWorkfile(records), host = HeadIndexHost();
    final c = headIndexController(records, host, originalIndex);
    final request = (await c.prepare())!;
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
    closeWorkfile(originalIndex);
  });

  test('no automatic dispatch cancelled consent and exact single-use read preserve records', () async {
    final r = await baseline.indexRecords();
    final workfile = await readyWorkfile(r);
    final h = HeadIndexHost();
    final c = headIndexController(r, h, workfile);
    final before = Map.of(r.values);
    expect(h.calls, 0);
    final first = await c.prepare();
    expect(h.calls, 0);
    await c.inspect(first!, confirmed: false);
    expect(h.calls, 0);
    final request = await c.prepare();
    expect(request!.readId, isNot(first.readId));
    expect(request.objectProfile, 'bounded-loose-pack2-index2-v1');
    await c.inspect(
      ImportedHeadIndexRequest.restore(request.requestJson),
      confirmed: true,
    );
    expect(h.calls, 0);
    await c.inspect(request, confirmed: true);
    expect(h.calls, 1);
    expect(c.observationCurrent, true);
    await c.inspect(request, confirmed: true);
    expect(h.calls, 1);
    expect(
      {...r.values}..remove(ImportedHeadIndexReadJournalStore.key('/project')),
      before,
    );
    expect(
      r.updatesSeen.every(
        (m) => m.keys.every(
          (key) => key == ImportedHeadIndexReadJournalStore.key('/project'),
        ),
      ),
      true,
    );
    c.dispose();
    closeWorkfile(workfile);
  });
  test('a current selected-file comparison is required before any declared-object consent', () async {
    final r = await baseline.indexRecords();
    final index = await previous.readyIndex(r);
    final workfile = previous.workfileController(
      r,
      previous.WorkfileHost(),
      index,
    );
    final h = HeadIndexHost();
    final c = headIndexController(r, h, workfile);
    expect(await c.prepare(), null);
    expect(h.calls, 0);
    final request = await workfile.prepare(['lib/main.dart']);
    await workfile.inspect(request!, confirmed: true);
    expect(await c.prepare(), isNotNull);
    expect(h.calls, 0);
    c.dispose();
    closeWorkfile(workfile);
  });
  test(
    'new or disposed selected-file evidence invalidates open exact consent',
    () async {
      for (final dispose in [false, true]) {
        final r = await baseline.indexRecords();
        final workfile = await readyWorkfile(r);
        final h = HeadIndexHost();
        final c = headIndexController(r, h, workfile);
        final request = await c.prepare();
        if (dispose) {
          workfile.dispose();
        } else {
          final next = await workfile.prepare(['lib/main.dart']);
          await workfile.inspect(next!, confirmed: true);
        }
        await c.inspect(request!, confirmed: true);
        expect(h.calls, 0);
        expect(c.observationCurrent, false);
        c.dispose();
        closeWorkfile(workfile);
      }
    },
  );
  test('changed durable runtime or folder before or during dispatch excludes current results', () async {
    for (final key in [
      ImportedHeadIndexStore.runtimeKey,
      InspectedFolderStore.key,
    ]) {
      for (final duringRead in [false, true]) {
        final r = await baseline.indexRecords();
        final workfile = await readyWorkfile(r);
        final h = HeadIndexHost();
        final c = headIndexController(r, h, workfile);
        final request = await c.prepare();
        if (duringRead) {
          h.onRead = () => r.values[key] = 'changed';
        } else {
          r.values[key] = 'changed';
        }
        await c.inspect(request!, confirmed: true);
        expect(h.calls, duringRead ? 1 : 0);
        expect(c.observation, null);
        expect(c.observationCurrent, false);
        expect(c.error, isNot(contains('private')));
        expect(
          r.updatesSeen.every(
            (m) => m.keys.every(
              (key) => key == ImportedHeadIndexReadJournalStore.key('/project'),
            ),
          ),
          true,
        );
        c.dispose();
        closeWorkfile(workfile);
      }
    }
  });
  test(
    'synchronous Stop listener prevents startup and remains idempotent',
    () async {
      final r = await baseline.indexRecords();
      final workfile = await readyWorkfile(r);
      final h = HeadIndexHost();
      final c = headIndexController(r, h, workfile);
      final request = await c.prepare();
      c.addListener(() {
        if (c.canStop) unawaited(c.cancel());
      });
      await c.inspect(request!, confirmed: true);
      expect(h.calls, 0);
      expect(c.observation, null);
      expect(ImportedHeadIndexStore(r).readBusy, false);
      c.dispose();
      closeWorkfile(workfile);
    },
  );
  test(
    'shared ownership blocks upstream work until Stop cleanup settles',
    () async {
      final r = await baseline.indexRecords();
      final workfile = await readyWorkfile(r);
      final h = HeadIndexHost()..gate = Completer();
      final c = headIndexController(r, h, workfile);
      final request = await c.prepare();
      final pending = c.inspect(request!, confirmed: true);
      await waitUntil(() => h.calls == 1);
      expect(await workfile.prepare(['lib/main.dart']), null);
      expect(await workfile.index.prepare(), null);
      expect(ImportedHeadIndexStore(r).readBusy, true);
      await c.cancel();
      await pending;
      expect(c.observation, null);
      expect(ImportedHeadIndexStore(r).readBusy, false);
      c.dispose();
      closeWorkfile(workfile);
    },
  );
  test('disposal during read suppresses late result and releases only confirmed ownership', () async {
    final r = await baseline.indexRecords();
    final workfile = await readyWorkfile(r);
    final h = HeadIndexHost()..gate = Completer();
    final c = headIndexController(r, h, workfile);
    final request = await c.prepare();
    final pending = c.inspect(request!, confirmed: true);
    await waitUntil(() => h.calls == 1);
    c.dispose();
    await pending;
    await Future<void>.delayed(Duration.zero);
    expect(c.observation, null);
    expect(ImportedHeadIndexStore(r).readBusy, false);
    closeWorkfile(workfile);
  });
  test('failed retry preserves dated history and uncertain cleanup holds the source lease', () async {
    final r = await baseline.indexRecords();
    final workfile = await readyWorkfile(r);
    final h = HeadIndexHost();
    final c = headIndexController(r, h, workfile);
    var request = await c.prepare();
    await c.inspect(request!, confirmed: true);
    final previous = c.lastObserved;
    request = await c.prepare();
    h.onRead = () => h.clean = false;
    h.fail = true;
    h.failCancel = true;
    await c.inspect(request!, confirmed: true);
    expect(c.lastObserved, same(previous));
    expect(c.observationCurrent, false);
    expect(c.cleanupUncertain, true);
    expect(await c.prepare(), null);
    expect(ImportedHeadIndexStore(r).readBusy, true);
    h.clean = true;
    h.failCancel = false;
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(ImportedHeadIndexStore(r).readBusy, false);
    closeWorkfile(workfile);
  });
  test(
    'durable preparation that finishes after disposal cannot open consent',
    () async {
      final r = await baseline.indexRecords();
      final workfile = await readyWorkfile(r);
      final h = HeadIndexHost();
      final c = headIndexController(r, h, workfile);
      r.gate = Completer();
      final pending = c.prepare();
      await Future<void>.delayed(Duration.zero);
      c.dispose();
      r.gate!.complete();
      expect(await pending, null);
      expect(h.calls, 0);
      expect(c.confirming, false);
      closeWorkfile(workfile);
    },
  );
  test('coalesced cleanup still immediately announces explicit Stop', () async {
    final records = await baseline.indexRecords(), host = HeadIndexHost();
    final index = await readyWorkfile(records),
        c = headIndexController(records, host, index);
    final request = (await c.prepare())!;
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
      closeWorkfile(index);
    }
    expect(c.store.readBusy, false);
  });
  for (final disposeFirst in [false, true]) {
    test(
      'crossed cancellation and disposal acknowledgments hold original lease disposeFirst=$disposeFirst',
      () async {
        final records = await baseline.indexRecords(), host = HeadIndexHost();
        final index = await readyWorkfile(records),
            c = headIndexController(records, host, index);
        final scope = (await c.prepare())!;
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
        closeWorkfile(index);
      },
    );
  }
  test(
    'failed Stop acknowledgement keeps cleanup warning after verification',
    () async {
      final records = await baseline.indexRecords();
      final workfile = await readyWorkfile(records);
      final host = HeadIndexHost();
      final c = headIndexController(records, host, workfile);
      addTearDown(() async {
        host.failCancel = false;
        c.dispose();
        await c.cleanupFuture;
        closeWorkfile(workfile);
      });
      final request = (await c.prepare())!;
      final count = records.updatesSeen.where((u) => u.isEmpty).length;
      final fence = Completer<void>();
      records.gate = fence;
      host.failCancel = true;
      final pending = c.inspect(request, confirmed: true);
      try {
        await waitUntil(
          () => records.updatesSeen.where((u) => u.isEmpty).length > count,
        );
        await c.cancel();
      } finally {
        records.gate = null;
        fence.complete();
        await pending;
      }
      expect(host.calls, 0);
      expect(host.cleanupConfirmed, isTrue);
      expect(c.cleanupUncertain, isTrue);
      expect(c.store.readBusy, isTrue);
      expect(c.canPrepare, isFalse);
      expect(c.error, contains('cleanup is unconfirmed'));
      expect(c.error, isNot(contains('private')));
    },
  );
  for (final lateCancelFailure in [false, true]) {
    test(
      'failed original acknowledgment retains token lateCancelFailure=$lateCancelFailure',
      () async {
        final records = await baseline.indexRecords(), host = HeadIndexHost();
        final index = await readyWorkfile(records),
            c = headIndexController(records, host, index);
        final scope = (await c.prepare())!;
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
        closeWorkfile(index);
      },
    );
  }
  test('Stop behind settled-host posthost fence preserves previous working comparison', () async {
    final records = await baseline.indexRecords(), host = HeadIndexHost();
    final index = await readyWorkfile(records),
        c = headIndexController(records, host, index);
    await c.inspect((await c.prepare())!, confirmed: true);
    final previous = c.lastObserved;
    final scope = (await c.prepare())!;
    final count = records.updatesSeen.where((u) => u.isEmpty).length;
    final fence = Completer<void>();
    host.onRead = () => records.gate = fence;
    final pending = c.inspect(scope, confirmed: true);
    await waitUntil(
      () => records.updatesSeen.where((u) => u.isEmpty).length >= count + 3,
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
    closeWorkfile(index);
  });
  test('lost original token proof cannot release replacement owner', () async {
    final records = await baseline.indexRecords(), host = HeadIndexHost();
    final index = await readyWorkfile(records),
        store = TrackedHeadIndexStore(records);
    final c = ImportedHeadIndexController(
      root: '/project',
      store: store,
      host: host,
      workfile: index,
      readId: () => 'a' * 32,
    );
    final scope = (await c.prepare())!;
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
    final replacement = ImportedHeadIndexStore(records),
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
      closeWorkfile(index);
    }
  });

  for (final isLinked in [false, true]) {
    for (final postHost in [false, true]) {
      for (final changeRoot in [false, true]) {
        test(
          'upstream or common-root change Stops original held frame linked=$isLinked postHost=$postHost rootChange=$changeRoot',
          () async {
            final r = await baseline.indexRecords(), host = HeadIndexHost();
            final original = await readyWorkfile(r);
            final ImportedWorkfileController upstream = isLinked
                ? SuppliedLinkedWorkfile(r, original.index)
                : original;
            if (isLinked) host.reply = linkedHeadData;
            final c = headIndexController(r, host, upstream);
            if (isLinked) c.setCommonRoot('/common');
            await c.inspect((await c.prepare())!, confirmed: true);
            final previousValue = c.lastObserved;
            expect(previousValue!.directDirectory, !isLinked);
            final scope = (await c.prepare())!;
            final count = r.updatesSeen.where((u) => u.isEmpty).length;
            final fence = Completer<void>();
            if (postHost) {
              host.onRead = () => r.gate = fence;
            } else {
              r.gate = fence;
            }
            var sawStop = false;
            c.addListener(() {
              if (c.stopping) sawStop = true;
            });
            final pending = c.inspect(scope, confirmed: true);
            await waitUntil(
              () =>
                  r.updatesSeen.where((u) => u.isEmpty).length >=
                  count + (postHost ? 3 : 1),
            );
            expect(host.cleanupConfirmed, true);
            if (changeRoot) {
              c.setCommonRoot('/changed-common');
            } else if (isLinked) {
              (upstream as SuppliedLinkedWorkfile).invalidate();
            } else {
              r.values[ImportedHeadIndexStore.runtimeKey] = 'PRIVATE_CHANGED';
              upstream.update();
            }
            expect(sawStop, true);
            await waitUntil(() => host.cancels == 1);
            expect(c.store.readBusy, true);
            expect(c.observationCurrent, false);
            r.gate = null;
            fence.complete();
            await pending;
            expect(c.store.readBusy, false);
            expect(c.lastObserved, same(previousValue));
            expect(c.observationCurrent, false);
            expect(host.calls, postHost ? 2 : 1);
            expect(host.cancels, 1);
            c.dispose();
            await c.cleanupFuture;
            if (isLinked) {
              upstream.dispose();
              await upstream.cleanupFuture;
            }
            closeWorkfile(original);
          },
        );
      }
    }
  }
  for (final key in [
    ImportedHeadIndexStore.runtimeKey,
    InspectedFolderStore.key,
  ]) {
    test(
      'reserved history notification revalidates original input $key before host',
      () async {
        final r = await headJournalRecords(), host = HeadIndexHost();
        final c = await journalController(r, host);
        final request = (await c.prepare())!;
        c.addListener(() {
          if (c.history?.attempts.last.state ==
              ImportedHeadIndexReadState.reserved) {
            r.values[key] = 'PRIVATE_CHANGED';
          }
        });
        await c.inspect(request, confirmed: true);
        expect(host.calls, 0);
        expect(c.observationCurrent, false);
        expect(
          c.history!.attempts.single.state,
          ImportedHeadIndexReadState.failedLocally,
        );
        expect(r.journalCalls, 2);
        c.dispose();
        await c.cleanupFuture;
      },
    );
  }
  for (final phase in [1, 2]) {
    for (final after in [false, true]) {
      test(
        'journal phase $phase ${after ? 'lost ack' : 'before write'} never retries or publishes',
        () async {
          final r = await headJournalRecords(), host = HeadIndexHost();
          final c = await journalController(r, host);
          final scope = (await c.prepare())!;
          if (after) {
            r.failAfter = phase;
          } else {
            r.failBefore = phase;
          }
          await c.inspect(scope, confirmed: true);
          expect(host.calls, phase == 1 ? 0 : 1);
          expect(r.journalCalls, phase);
          expect(c.observationCurrent, false);
          expect(c.journalUncertain, true);
          c.reloadHistory();
          expect(c.journalUncertain, true);
          expect(c.observationCurrent, false);
          expect(c.store.readBusy, false);
          expect(c.error, isNot(contains('PRIVATE')));
          c.dispose();
          await c.cleanupFuture;
        },
      );
    }
    for (final dispose in [false, true]) {
      test(
        '${dispose ? 'Dispose' : 'Stop'} while journal phase $phase pending keeps original lease',
        () async {
          final r = await headJournalRecords(), host = HeadIndexHost();
          final c = await journalController(r, host);
          final scope = (await c.prepare())!;
          r.hold = phase;
          r.pending = Completer<void>();
          final pending = c.inspect(scope, confirmed: true);
          await waitUntil(() => r.journalCalls == phase);
          if (dispose) {
            c.dispose();
            await c.cleanupFuture;
          } else {
            await c.cancel();
          }
          expect(c.store.readBusy, true);
          expect(c.observationCurrent, false);
          r.pending!.complete();
          await pending;
          expect(host.calls, phase == 1 ? 0 : 1);
          expect(c.observationCurrent, false);
          expect(c.store.readBusy, false);
          expect(
            r.journalCalls,
            phase,
          ); // No fallback settlement after attempted CAS.
          c.dispose();
          await c.cleanupFuture;
        },
      );
    }
  }
  for (final dispose in [false, true]) {
    test(
      '${dispose ? 'Dispose' : 'Stop'} from reserved history notification prevents helper',
      () async {
        final r = await headJournalRecords(), host = HeadIndexHost();
        final c = await journalController(r, host);
        final scope = (await c.prepare())!;
        c.addListener(() {
          if (c.history?.attempts.last.state ==
                  ImportedHeadIndexReadState.reserved &&
              !c.stopping) {
            if (dispose) {
              c.dispose();
            } else {
              unawaited(c.cancel());
            }
          }
        });
        await c.inspect(scope, confirmed: true);
        expect(host.calls, 0);
        expect(c.observationCurrent, false);
        expect(r.journalCalls, dispose ? 1 : 2);
        c.dispose();
        await c.cleanupFuture;
      },
    );
  }
  test('malformed full and overflow journals refuse before helper and preserve bytes', () async {
    final r = await headJournalRecords(), host = HeadIndexHost();
    var full = ImportedHeadIndexReadJournal.empty(
      InspectedFolderStore.workspaceId('/project'),
    );
    for (var i = 1; i <= 32; i++) {
      full = full.reserve(
        readId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: 'b' * 64,
        workfileRequestDigest: 'c' * 64,
        workfileObservationDigest: 'd' * 64,
        selectedCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
    }
    final overflow = jsonDecode(
      ImportedHeadIndexReadJournal.empty(full.workspaceId).encode(),
    ) as Map<String, dynamic>;
    overflow['next_sequence'] = ImportedHeadIndexReadJournal.maxSequence;
    for (final raw in ['PRIVATE_BAD', full.encode(), jsonEncode(overflow)]) {
      final c = await journalController(r, host);
      r.values[ImportedHeadIndexReadJournalStore.key('/project')] = raw;
      await c.inspect((await c.prepare())!, confirmed: true);
      expect(host.calls, 0);
      expect(r.journalCalls, 0);
      expect(r.values[ImportedHeadIndexReadJournalStore.key('/project')], raw);
      c.dispose();
      await c.cleanupFuture;
    }
  });

  for (final rootChange in [false, true]) {
    for (final boundary in [
      'intentAck',
      'history',
      'outcomeBefore',
      'outcomeAck',
    ]) {
      test(
        'original linked workfile digest or common root revokes journal boundary rootChange=$rootChange at $boundary',
        () async {
          final r = await headJournalRecords();
          final actual = await readyWorkfile(r),
              upstream = SuppliedLinkedWorkfile(r, actual.index),
              host = HeadIndexHost()..reply = linkedHeadData;
          final c = headIndexController(r, host, upstream)
            ..setCommonRoot('/common');
          final scope = (await c.prepare())!;
          final data =
              jsonDecode(upstream.evidence.recordJson) as Map<String, dynamic>;
          data['recorded_at'] = DateTime.utc(2026, 2).toIso8601String();
          final changed = ImportedWorkfileObservation.fromJson(
            jsonEncode(data),
            request: upstream.evidenceRequest,
          );
          expect(changed.indexHash, upstream.evidence.indexHash);
          expect(changed.recordJson, isNot(upstream.evidence.recordJson));
          var changedOnce = false;
          void revoke() {
            if (changedOnce) return;
            changedOnce = true;
            if (rootChange) {
              c.setCommonRoot('/changed-common');
            } else {
              upstream.replacement = changed;
            }
          }

          if (boundary == 'intentAck' || boundary == 'outcomeAck') {
            r.onAcknowledged = (call) {
              if (call == (boundary == 'intentAck' ? 1 : 2)) revoke();
            };
          } else if (boundary == 'history') {
            c.addListener(() {
              if (c.history?.attempts.last.state ==
                  ImportedHeadIndexReadState.reserved) {
                revoke();
              }
            });
          } else {
            r.hold = 2;
            r.pending = Completer<void>();
          }
          final pending = c.inspect(scope, confirmed: true);
          if (boundary == 'outcomeBefore') {
            await waitUntil(() => r.journalCalls == 2);
            revoke();
            expect(c.store.readBusy, true);
            r.pending!.complete();
          }
          await pending;
          expect(host.calls, boundary.startsWith('outcome') ? 1 : 0);
          expect(c.observationCurrent, false);
          expect(c.resultRequest, isNull);
          expect(c.store.readBusy, false);
          expect(r.journalCalls, boundary == 'intentAck' ? 1 : 2);
          final state = ImportedHeadIndexReadJournalStore(
            r,
            '/project',
          ).load().attempts.single.state;
          expect(
            state,
            boundary == 'outcomeAck'
                ? ImportedHeadIndexReadState.returned
                : boundary == 'history'
                ? (rootChange
                      ? ImportedHeadIndexReadState.stoppedLocally
                      : ImportedHeadIndexReadState.failedLocally)
                : ImportedHeadIndexReadState.reserved,
          );
          c.dispose();
          await c.cleanupFuture;
          upstream.dispose();
          await upstream.cleanupFuture;
          closeWorkfile(actual);
        },
      );
    }
  }
  for (final phase in [1, 2]) {
    test(
      'actual original workfile disposal without notification at journal ack $phase blocks authority',
      () async {
        final r = await headJournalRecords(), host = HeadIndexHost();
        final c = await journalController(r, host);
        // The real scope belongs only to this original controller.
        final own = (await c.prepare())!;
        r.onAcknowledged = (call) {
          if (call == phase) c.workfile.dispose();
        };
        await c.inspect(own, confirmed: true);
        expect(host.calls, phase == 1 ? 0 : 1);
        expect(c.observationCurrent, false);
        expect(c.resultRequest, isNull);
        expect(r.journalCalls, phase);
        expect(c.store.readBusy, false);
        c.dispose();
        await c.cleanupFuture;
      },
    );
  }
  test(
    'eighty acknowledged declared-object reads retain rolling32 summaries',
    () async {
      final r = await headJournalRecords(), host = HeadIndexHost();
      final c = await journalController(r, host);
      for (var i = 0; i < 80; i++) {
        await c.inspect((await c.prepare())!, confirmed: true);
        expect(c.observationCurrent, true);
      }
      expect(host.calls, 80);
      expect(r.journalCalls, 160);
      expect(c.history!.attempts.length, 32);
      expect(c.history!.attempts.first.sequence, 49);
      expect(c.history!.nextSequence, 81);
      c.dispose();
      await c.cleanupFuture;
    },
  );
}
