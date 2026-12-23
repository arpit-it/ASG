// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_index_read_journal.dart';

import 'imported_index_read_journal_store_test.dart' show journalRecords;

import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_index_host.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/imported_index_read_journal_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/runtime_setup_store.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_commit_copy_controller_test.dart' show waitUntil;
import 'imported_index_observation_test.dart'
    show indexObservationData, unmergedIndexData;

Future<ProposalRecords> indexRecords() async {
  final r = ProposalRecords();
  await InspectedFolderStore(r).save('/project');
  await RuntimeSetupStore(r)
      .save(const RuntimeSetup(python: '/trusted/python'));
  r.updatesSeen.clear();
  return r;
}

class IndexHost implements ImportedIndexHost {
  int calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  bool clean = true, available = true, fail = false, failCancel = false;
  Completer<ImportedIndexObservation>? gate;
  void Function()? onRead;
  @override
  bool get supported => available;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedIndexObservation? get lastObservation => null;
  @override
  Future<ImportedIndexObservation> inspect(ImportedIndexReadRequest r) async {
    calls++;
    onRead?.call();
    if (fail) throw StateError('private reader error');
    return gate == null
        ? ImportedIndexObservation.fromJson(
            jsonEncode(indexObservationData(r)),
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
    } else {
      await cancel();
    }
  }
}

ImportedIndexController indexController(
  ProposalRecords records,
  IndexHost host,
) {
  var n = 0;
  return ImportedIndexController(
    root: '/project',
    store: ImportedIndexStore(records),
    host: host,
    readId: () => (++n).toRadixString(16).padLeft(32, '0'),
  );
}

class TrackedIndexStore extends ImportedIndexStore {
  TrackedIndexStore(super.records);
  Object? acquired;
  @override
  Object acquire() => acquired = super.acquire();
}

void main() {
  test(
    'explicit Stop immediately notifies during coalesced automatic cleanup',
    () async {
      final records = await indexRecords(), host = IndexHost();
      final ack = Completer<void>();
      host.fail = true;
      host.onRead = () => host.clean = false;
      host.cancellation = () => ack.future;
      final c = indexController(records, host);
      final scope = (await c.prepare())!;
      final pending = c.inspect(scope, confirmed: true);
      await waitUntil(() => host.cancels == 1);
      expect(c.canStop, true);
      var observedStopping = false;
      c.addListener(() {
        if (c.stopping) observedStopping = true;
      });
      final stopping = c.cancel();
      try {
        expect(observedStopping, true);
        expect(c.stopping, true);
        expect(host.cancels, 1);
        expect(c.store.readBusy, true);
      } finally {
        ack.complete();
        await pending;
        await stopping;
        c.dispose();
        await c.cleanupFuture;
      }
      expect(c.store.readBusy, false);
    },
  );

  for (final disposeFirst in [false, true]) {
    test(
      'original lease waits cancel and disposal frames disposeFirst=$disposeFirst',
      () async {
        final records = await indexRecords(), host = IndexHost();
        final c = indexController(records, host);
        final scope = (await c.prepare())!;
        final fence = Completer<void>(),
            cancelAck = Completer<void>(),
            disposeAck = Completer<void>();
        records.gate = fence;
        host.cancellation = () => cancelAck.future;
        host.disposal = () => disposeAck.future;
        final pending = c.inspect(scope, confirmed: true);
        await waitUntil(
          () => records.updatesSeen.where((u) => u.isEmpty).length >= 2,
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
        expect(c.busy, false);
        expect(c.observation, isNull);
      },
    );
  }
  test(
    'failed Stop acknowledgement keeps cleanup warning after verification',
    () async {
      final records = await indexRecords();

      final host = IndexHost();
      final c = indexController(records, host);
      addTearDown(() async {
        host.failCancel = false;
        c.dispose();
        await c.cleanupFuture;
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
      'failed original cleanup acknowledgment retains lease lateCancel=$lateCancelFailure',
      () async {
        final records = await indexRecords(), host = IndexHost();
        final c = indexController(records, host);
        final scope = (await c.prepare())!;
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
          () => records.updatesSeen.where((u) => u.isEmpty).length >= 2,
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
        ); // Failure is logical acknowledgment.
        expect(c.cleanupUncertain, true);
        expect(c.store.readBusy, true);
        expect(c.observation, isNull);
      },
    );
  }
  test(
    'lost original lease proof never releases a replacement owner',
    () async {
      final records = await indexRecords(), host = IndexHost();
      final before = Map.of(records.values);
      final store = TrackedIndexStore(records);
      // Use the same exact record store for the tracked owner and replacement.
      final c = ImportedIndexController(
        root: '/project',
        store: store,
        host: host,
        readId: () => 'a' * 32,
      );
      final scope = (await c.prepare())!;
      final trackedRecords = store.records as ProposalRecords;
      final fence = Completer<void>();
      trackedRecords.gate = fence;
      final pending = c.inspect(scope, confirmed: true);
      await waitUntil(
        () => trackedRecords.updatesSeen.where((u) => u.isEmpty).length >= 2,
      );
      c.dispose();
      await c.cleanupFuture;
      store.release(
        store.acquired!,
      ); // Explicit disposable-test reconciliation only.
      final replacement = ImportedIndexStore(trackedRecords),
          token = replacement.acquire();
      trackedRecords.gate = null;
      fence.complete();
      await pending;
      replacement.requireLease(token);
      expect(replacement.readBusy, true);
      expect(c.cleanupUncertain, true);
      replacement.release(token);
      expect(records.values, before);
    },
  );
  test(
    'Stop during posthost fence preserves earlier working observation',
    () async {
      final records = await indexRecords(), host = IndexHost();
      final c = indexController(records, host);
      await c.inspect((await c.prepare())!, confirmed: true);
      final previous = c.lastObserved;
      final scope = (await c.prepare())!;
      final fence = Completer<void>();
      host.onRead = () => records.gate = fence;
      final count = records.updatesSeen.where((u) => u.isEmpty).length;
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
    },
  );
  for (final postHost in [false, true]) {
    test(
      'disposal retains original lease through ${postHost ? 'posthost' : 'prehost'} storage fence',
      () async {
        final records = await indexRecords(), host = IndexHost();
        final c = indexController(records, host);
        final scope = (await c.prepare())!;
        final fence = Completer<void>();
        if (postHost) {
          host.onRead = () => records.gate = fence;
        } else {
          records.gate = fence;
        }
        var settled = false;
        final pending = c.inspect(scope, confirmed: true).then((_) {
          settled = true;
        });
        final other = indexController(records, IndexHost());
        try {
          await waitUntil(
            () =>
                records.updatesSeen.where((u) => u.isEmpty).length >=
                (postHost ? 4 : 2),
          );
          expect(host.calls, postHost ? 1 : 0);
          expect(
            host.cleanupConfirmed,
            true,
          ); // No active native resource claim.
          c.dispose();
          await Future<void>.delayed(Duration.zero);
          expect(settled, false);
          expect(ImportedIndexStore(records).readBusy, true);
          expect(other.canPrepare, false);
        } finally {
          records.gate = null;
          if (!fence.isCompleted) fence.complete();
          await pending;
          c.dispose();
          other.dispose();
        }
        expect(ImportedIndexStore(records).readBusy, false);
      },
    );
  }

  test('prepare and cancelled consent never dispatch; exact single-use consent writes only bounded journal metadata', () async {
    final r = await indexRecords(), h = IndexHost();
    final c = indexController(r, h), before = Map<String, String>.of(r.values);
    expect(h.calls, 0);
    final first = await c.prepare();
    expect(h.calls, 0);
    expect(c.confirming, true);
    await c.inspect(first!, confirmed: false);
    expect(h.calls, 0);
    final second = await c.prepare();
    expect(second!.readId, isNot(first.readId));
    await c.inspect(
      ImportedIndexReadRequest.restore(second.requestJson),
      confirmed: true,
    );
    expect(h.calls, 0);
    await c.inspect(second, confirmed: true);
    expect(h.calls, 1);
    expect(c.observationCurrent, true);
    expect(c.observation!.authorizesCommit, false);
    await c.inspect(second, confirmed: true);
    expect(h.calls, 1);
    expect(
      {...r.values}..remove(ImportedIndexReadJournalStore.key('/project')),
      before,
    );
    expect(
      r.updatesSeen.every(
        (m) => m.keys.every(
          (k) => k == ImportedIndexReadJournalStore.key('/project'),
        ),
      ),
      true,
    );
    c.dispose();
  });
  test(
    'runtime or inspected-folder change while consent is open prevents startup',
    () async {
      for (final key in [
        ImportedIndexStore.runtimeKey,
        InspectedFolderStore.key,
      ]) {
        final r = await indexRecords(), h = IndexHost();
        final c = indexController(r, h);
        final request = await c.prepare();
        r.values[key] = 'changed';
        await c.inspect(request!, confirmed: true);
        expect(h.calls, 0);
        expect(c.observationCurrent, false);
        expect(c.error, isNot(contains('private')));
        c.dispose();
      }
    },
  );
  test(
    'completion rereads both durable inputs before publishing any observation',
    () async {
      for (final key in [
        ImportedIndexStore.runtimeKey,
        InspectedFolderStore.key,
      ]) {
        final r = await indexRecords(), h = IndexHost();
        final c = indexController(r, h);
        final request = await c.prepare();
        h.onRead = () => r.values[key] = 'changed';
        await c.inspect(request!, confirmed: true);
        expect(h.calls, 1);
        expect(c.observation, isNull);
        expect(c.observationCurrent, false);
        expect(
          r.updatesSeen.every(
            (m) => m.keys.every(
              (k) => k == ImportedIndexReadJournalStore.key('/project'),
            ),
          ),
          true,
        );
        c.dispose();
      }
    },
  );
  test('Stop from busy listener prevents process entry and releases its shared lease', () async {
    final r = await indexRecords(), h = IndexHost();
    final c = indexController(r, h);
    final request = await c.prepare();
    c.addListener(() {
      if (c.canStop) unawaited(c.cancel());
    });
    await c.inspect(request!, confirmed: true);
    expect(h.calls, 0);
    expect(c.observation, isNull);
    expect(ImportedIndexStore(r).readBusy, false);
    c.dispose();
  });
  test('in-flight read owns shared source lease until Stop settles', () async {
    final r = await indexRecords(), h = IndexHost()..gate = Completer();
    final c = indexController(r, h);
    final request = await c.prepare();
    final pending = c.inspect(request!, confirmed: true);
    await waitUntil(() => h.calls == 1);
    final other = indexController(r, IndexHost());
    expect(await other.prepare(), isNull);
    expect(ImportedIndexStore(r).readBusy, true);
    await c.cancel();
    await pending;
    expect(c.observation, isNull);
    expect(ImportedIndexStore(r).readBusy, false);
    c.dispose();
    other.dispose();
  });
  test('dispose while pending cannot promote a late result', () async {
    final r = await indexRecords(), h = IndexHost()..gate = Completer();
    final c = indexController(r, h);
    final request = await c.prepare();
    final pending = c.inspect(request!, confirmed: true);
    await waitUntil(() => h.calls == 1);
    c.dispose();
    await pending;
    await Future<void>.delayed(Duration.zero);
    expect(c.observation, isNull);
    expect(ImportedIndexStore(r).readBusy, false);
  });
  test('failed retry retains prior dated evidence and unknown cleanup blocks new reads', () async {
    final r = await indexRecords(), h = IndexHost();
    final c = indexController(r, h);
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
    expect(ImportedIndexStore(r).readBusy, true);
    expect(await c.prepare(), isNull);
    h.clean = true;
    h.failCancel = false;
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(ImportedIndexStore(r).readBusy, false);
  });
  test(
    'prepare fence that settles after disposal never opens consent or a worker',
    () async {
      final r = await indexRecords(), h = IndexHost();
      r.gate = Completer();
      final c = indexController(r, h);
      final pending = c.prepare();
      await Future<void>.delayed(Duration.zero);
      c.dispose();
      r.gate!.complete();
      expect(await pending, isNull);
      expect(h.calls, 0);
      expect(c.confirming, false);
    },
  );
  for (final key in [ImportedIndexStore.runtimeKey, InspectedFolderStore.key]) {
    test(
      'reserved history notification revalidates original input $key before host',
      () async {
        final r = await journalRecords(), host = IndexHost();
        final c = indexController(r, host);
        final request = (await c.prepare())!;
        c.addListener(() {
          if (c.history?.attempts.last.state ==
              ImportedIndexReadState.reserved) {
            r.values[key] = 'PRIVATE_CHANGED';
          }
        });
        await c.inspect(request, confirmed: true);
        expect(host.calls, 0);
        expect(c.observationCurrent, false);
        expect(
          c.history!.attempts.single.state,
          ImportedIndexReadState.failedLocally,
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
          final r = await journalRecords(), host = IndexHost();
          final c = indexController(r, host);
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
          final r = await journalRecords(), host = IndexHost();
          final c = indexController(r, host);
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
        final r = await journalRecords(), host = IndexHost();
        final c = indexController(r, host);
        final scope = (await c.prepare())!;
        final notificationErrors = <Object>[];
        final oldHandler = FlutterError.onError;
        FlutterError.onError = (details) =>
            notificationErrors.add(details.exception);
        addTearDown(() => FlutterError.onError = oldHandler);
        c.addListener(() {
          if (c.history?.attempts.last.state ==
                  ImportedIndexReadState.reserved &&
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
        expect(notificationErrors, isEmpty);
        expect(host.disposals, dispose ? 1 : 0);
        c.dispose();
        await c.cleanupFuture;
      },
    );
  }
  test('malformed full and overflow journals refuse before helper and preserve bytes', () async {
    final r = await journalRecords(), host = IndexHost();
    var full = ImportedIndexReadJournal.empty(
      InspectedFolderStore.workspaceId('/project'),
    );
    for (var i = 1; i <= 32; i++) {
      full = full.reserve(
        readId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: 'b' * 64,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
    }
    final overflow = jsonDecode(
      ImportedIndexReadJournal.empty(full.workspaceId).encode(),
    ) as Map<String, dynamic>;
    overflow['next_sequence'] = ImportedIndexReadJournal.maxSequence;
    for (final raw in ['PRIVATE_BAD', full.encode(), jsonEncode(overflow)]) {
      final c = indexController(r, host);
      r.values[ImportedIndexReadJournalStore.key('/project')] = raw;
      await c.inspect((await c.prepare())!, confirmed: true);
      expect(host.calls, 0);
      expect(r.journalCalls, 0);
      expect(r.values[ImportedIndexReadJournalStore.key('/project')], raw);
      c.dispose();
      await c.cleanupFuture;
    }
  });

  for (final key in [ImportedIndexStore.runtimeKey, InspectedFolderStore.key]) {
    test(
      'input changed during reservation ack $key never dispatches',
      () async {
        final r = await journalRecords(), host = IndexHost();
        final c = indexController(r, host);
        final scope = (await c.prepare())!;
        r.onAcknowledged = (call) {
          if (call == 1) r.values[key] = 'PRIVATE_ACK_CHANGE';
        };
        await c.inspect(scope, confirmed: true);
        expect(host.calls, 0);
        expect(c.observationCurrent, false);
        expect(
          c.history!.attempts.single.state,
          ImportedIndexReadState.failedLocally,
        );
        expect(r.journalCalls, 2);
        c.dispose();
        await c.cleanupFuture;
      },
    );
  }

  test('eighty normally acknowledged reads continue with rolling metadata retention', () async {
    final r = await journalRecords(), host = IndexHost();
    final c = indexController(r, host);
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
  });
  test('validated unmerged refusal retains history but withdraws current observation', () async {
    final records = await indexRecords(), host = IndexHost();
    final c = indexController(records, host);
    await c.inspect((await c.prepare())!, confirmed: true);
    final previous = c.lastObserved;
    final request = (await c.prepare())!;
    host.gate = Completer<ImportedIndexObservation>()
      ..complete(
        ImportedIndexObservation.fromJson(
          jsonEncode(unmergedIndexData(request)),
          request: request,
        ),
      );
    await c.inspect(request, confirmed: true);
    expect(c.observation!.reason, 'unmerged');
    expect(c.observation!.entries, isEmpty);
    expect(c.lastObserved, same(previous));
    expect(c.observationCurrent, true);
    expect(c.observation!.observed, false);
    expect(c.observation, isNot(same(previous)));
    expect(c.resultRequest!.requestJson, request.requestJson);
    c.dispose();
    await c.cleanupFuture;
  });
}
