// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/services/folder_picker.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/services/record_storage.dart';
import 'package:asg/controllers/imported_linked_commit_edit_controller.dart';
import 'package:asg/models/imported_linked_commit_edit_request.dart';
import 'package:asg/models/imported_linked_commit_edit_observation.dart';
import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/services/imported_linked_commit_edit_host.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';

import 'imported_linked_commit_edit_store_test.dart' show readyOriginalCopy;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_copy_recheck_controller_test.dart'
    show LinkedRecheckHost;
import 'imported_linked_commit_edit_observation_test.dart'
    show linkedEditReceipt;
import 'imported_linked_commit_proposal_state_test.dart' show changeInput;

class LinkedEditHost implements ImportedLinkedCommitEditHost {
  int calls = 0, cancels = 0, disposals = 0;
  bool fail = false;
  Future<void> Function()? cancellation, disposal;
  bool clean = true;
  Completer<ImportedLinkedCommitEditObservation>? gate;
  void Function(ImportedLinkedCommitEditRequest)? onPrepare;
  ImportedLinkedCommitEditRequest? received;
  ImportedLinkedCommitEditObservation? last;
  @override
  bool get supported => true;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedLinkedCommitEditObservation? get lastObservation => last;
  @override
  Future<ImportedLinkedCommitEditObservation> prepare(
    ImportedLinkedCommitEditRequest request,
  ) async {
    calls++;
    if (fail) throw StateError('private prepare failure');
    received = request;
    onPrepare?.call(request);
    return last = gate == null
        ? linkedEditReceipt(request)
        : await gate!.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cancellation?.call();
  }

  @override
  Future<void> dispose() async {
    disposals++;
    await disposal?.call();
  }
}

class SyncThrowLinkedEditHost extends LinkedEditHost {
  bool throwSync = true;
  int cancelAttempts = 0, disposeAttempts = 0;
  @override
  Future<void> cancel() {
    cancelAttempts++;
    if (throwSync) throw StateError('private-sync-cleanup');
    return super.cancel();
  }

  @override
  Future<void> dispose() {
    disposeAttempts++;
    if (throwSync) throw StateError('private-sync-cleanup');
    return super.dispose();
  }
}

class CountingLinkedEditReader extends LinkedRecheckHost {
  int disposeAttempts = 0;
  @override
  Future<void> dispose() {
    disposeAttempts++;
    return super.dispose();
  }
}

class HeldLinkedEditStore extends ImportedLinkedCommitEditStore {
  HeldLinkedEditStore(super.records);
  String? hold, entered;
  Completer<void>? fence;
  Object? acquired;
  bool recovered = false;
  @override
  Object acquire() => acquired = super.acquire();
  @override
  Future<void>? refresh(String root, {required bool includeReview}) =>
      hold == 'refresh'
      ? waitFrame('refresh')
      : super.refresh(root, includeReview: includeReview);

  Future<void> waitFrame(String frame) async {
    if (hold == frame) {
      entered = frame;
      await fence!.future;
    }
  }

  @override
  Future<void> verify(
    Map<String, String?> inputs,
    void Function() alive, {
    required Object lease,
  }) async {
    await waitFrame('verify');
    await super.verify(inputs, alive, lease: lease);
    if (inputs.length > 1) await waitFrame('inputs');
  }

  @override
  Future<ImportedLinkedCommitEditRecord> acknowledge(
    ImportedLinkedCommitEditHistory selected,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    await waitFrame('ack');
    return super.acknowledge(selected, at, alive, lease: lease);
  }

  @override
  Future<ImportedLinkedCommitEditRecord> recover(
    ImportedLinkedCommitEditSelection pending,
    ImportedLinkedCommitEditRequest request,
    ImportedLinkedCommitEditObservation? result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    final value = await super.recover(
      pending,
      request,
      result,
      at,
      alive,
      lease: lease,
    );
    recovered = true;
    return value;
  }

  @override
  Future<ImportedLinkedCommitEditRecord> complete(
    ImportedLinkedCommitEditSelection selected,
    ImportedLinkedCommitEditRequest request,
    ImportedLinkedCommitEditObservation result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    await waitFrame('complete');
    return super.complete(selected, request, result, at, alive, lease: lease);
  }
}

ImportedLinkedCommitEditController heldLinkedEdit(
  RecordStorage records,
  LinkedEditHost host,
  LinkedRecheckHost reader,
  HeldLinkedEditStore store, {
  FolderPicker? picker,
}) {
  var id = 0;
  return ImportedLinkedCommitEditController(
    root: '/project',
    inspection: planningInspection(),
    store: store,
    host: host,
    reader: reader,
    picker: picker,
    clock: () => DateTime.utc(2026),
    attemptId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

Future<void> linkedReview(ImportedLinkedCommitEditController c) async {
  await c.review(
    '/proposal-output',
    readAuthorized: true,
    expectedReview: c.readReview,
  );
}

Future<void> waitHeld(bool Function() condition) async {
  for (var i = 0; i < 1000; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('Original supplied frame not reached.');
}

class _DelayedPicker implements FolderPicker {
  final result = Completer<String?>();
  @override
  bool get supported => true;
  @override
  Future<String?> pick() => result.future;
}

void main() {
  for (final outcome in ['current', 'edited', 'reverted', 'failed']) {
    test('delayed edit picker respects destination changes $outcome', () async {
      final picker = _DelayedPicker();
      final f = await readyOriginalCopy();
      final c = heldLinkedEdit(
        f.records,
        LinkedEditHost(),
        LinkedRecheckHost(),
        HeldLinkedEditStore(f.records),
        picker: picker,
      );
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      await c.load();
      expect(c.canPick, isTrue);
      final pending = c.pickDestination();
      if (outcome != 'current') c.invalidateDraft();
      if (outcome == 'reverted') c.invalidateDraft();
      if (outcome == 'failed') {
        picker.result.completeError(StateError('private picker'));
      } else {
        picker.result.complete('/chosen');
      }
      expect(await pending, outcome == 'current' ? '/chosen' : null);
      expect(c.error, isNull);
      expect(c.canPick, isTrue);
    });
  }

  test('destination edit during original read requires fresh review', () async {
    final f = await readyOriginalCopy(),
        host = LinkedEditHost(),
        reader = LinkedRecheckHost();
    final store = HeldLinkedEditStore(f.records),
        c = heldLinkedEdit(f.records, host, reader, store);
    reader.onRead = c.invalidateDraft;
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
    });
    await c.load();
    await linkedReview(c);
    expect(reader.calls, 1);
    expect(c.canPrepare, isFalse);
    expect(store.readBusy, isFalse);
    reader.onRead = null;
    await linkedReview(c);
    expect(c.canPrepare, isTrue);
  });
  test('queued destination reversal prevents edit admission', () async {
    final f = await readyOriginalCopy(),
        host = LinkedEditHost(),
        reader = LinkedRecheckHost();
    final store = HeldLinkedEditStore(f.records),
        c = heldLinkedEdit(f.records, host, reader, store);
    await c.load();
    await linkedReview(c);
    final records = f.records;
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
    });
    final before = Map.of(records.values);
    void edit() {
      if (!c.busy) return;
      c.removeListener(edit);
      c.invalidateDraft();
      c.invalidateDraft();
    }

    c.addListener(edit);
    await c.prepare(c.draft!);
    expect(host.calls, 0);
    expect(records.values, before);
    expect(c.canPrepare, isFalse);
    expect(store.readBusy, isFalse);
  });

  for (final (phase, recovery) in [
    ('refresh', false),
    ('verify', true),
    ('inputs', false),
    ('inputs', true),
  ]) {
    test(
      'Stop reload at $phase revokes edit actions recovery=$recovery',
      () async {
        final fixture = await readyOriginalCopy();
        final store = HeldLinkedEditStore(fixture.records);
        final host = LinkedEditHost(), reader = LinkedRecheckHost();
        final c = heldLinkedEdit(fixture.records, host, reader, store);
        addTearDown(c.dispose);
        await c.load();
        await linkedReview(c);
        host.fail = recovery;
        final draft = c.draft!;
        await c.prepare(draft);
        final previous = c.history!, reported = c.reported;
        expect(previous.needsRecovery, recovery);
        expect(c.canAcknowledge, recovery);
        expect(c.canCompareReceipt(previous), !recovery);
        final before = Map.of(fixture.records.values);
        store.hold = phase;
        store.fence = Completer<void>();
        final pending = c.load();
        late Future<void> Function() stop;
        try {
          await waitHeld(() => store.entered == phase);
          expect(c.canStop, isTrue);
          stop = c.stopAction!;
          await stop();
          expect(c.stopAction, isNull);
          expect(c.busy, isTrue);
          store.requireLease(store.acquired!);
        } finally {
          store.fence!.complete();
          await pending;
        }
        expect(store.readBusy, isFalse);
        expect(c.error, contains('stopped'));
        expect(c.history, same(previous));
        expect(c.reported, same(reported));
        expect(c.readReview, isNull);
        expect(c.canCompareReceipt(previous), isFalse);
        expect(c.canAcknowledge, isFalse);
        expect(c.canReview, isFalse);
        expect(c.canPrepare, isFalse);
        await c.acknowledge(previous, inspectedAndStopped: true);
        await c.prepare(draft);
        expect(fixture.records.values, before);

        store.hold = null;
        final retry = c.load();
        await stop();
        await retry;
        expect(c.error, isNull);
        expect(c.canAcknowledge, recovery);
        expect(c.canCompareReceipt(c.history!), !recovery);
        expect(c.canReview, !recovery);
        expect(c.canPrepare, isFalse);
        expect((host.calls, reader.calls), (1, 1));
        expect((host.cancels, reader.cancels), (0, 0));
        expect(fixture.records.values, before);
      },
    );
  }

  for (final fromReview in [false, true]) {
    test(
      'retained Stop cannot cancel the next edited copy fromReview=$fromReview',
      () async {
        final f = await readyOriginalCopy(),
            host = LinkedEditHost(),
            reader = LinkedRecheckHost();
        final store = HeldLinkedEditStore(f.records),
            c = heldLinkedEdit(f.records, host, reader, store);
        await c.load();
        await linkedReview(c);
        final first = c.prepare(c.draft!);
        final previousStop = c.stopAction!;
        await first;
        final previous = c.history!.lastPrepared!.request.digest;

        await c.load();
        final review = linkedReview(c);
        final reviewStop = c.stopAction!;
        await review;
        expect(c.stopAction, isNull);
        store.hold = 'complete';
        store.fence = Completer<void>();
        final second = c.prepare(c.draft!);
        await waitHeld(() => store.entered == 'complete');
        final receipt = c.reported!;
        final current = c.stopAction!;
        try {
          await (fromReview ? reviewStop : previousStop)();
          expect([host.cancels, reader.cancels], [0, 0]);
          expect(c.canStop, isTrue);
          await Future.wait([current(), current()]);
          expect([host.cancels, reader.cancels], [1, 1]);
          expect(c.stopAction, isNull);
          expect(store.readBusy, isTrue);
        } finally {
          store.fence!.complete();
          await second;
          c.dispose();
          await c.cleanupFuture;
        }
        final cancels = [host.cancels, reader.cancels];
        await current();
        expect([host.cancels, reader.cancels], cancels);
        expect([host.calls, reader.calls], [2, 2]);
        expect(store.readBusy, isFalse);
        expect(c.history!.needsRecovery, isTrue);
        expect(c.history!.lastPrepared!.request.digest, previous);
        expect(c.reported, same(receipt));
      },
    );
  }

  for (final dispose in [false, true]) {
    test(
      'synchronous cleanup failure still signals linked reader dispose=$dispose',
      () async {
        final f = await readyOriginalCopy();
        final store = ImportedLinkedCommitEditStore(f.records);
        final host = SyncThrowLinkedEditHost();
        final reader = CountingLinkedEditReader()..gate = Completer();
        final c = ImportedLinkedCommitEditController(
          root: '/project',
          inspection: planningInspection(),
          store: store,
          host: host,
          reader: reader,
        );
        Future<void>? pending;
        try {
          await c.load();
          final before = Map.of(f.records.values);
          pending = c.review(
            '/proposal-output',
            readAuthorized: true,
            expectedReview: c.readReview,
          );
          for (var i = 0; i < 100 && reader.calls == 0; i++) {
            await Future<void>.delayed(Duration.zero);
          }
          expect(reader.calls, 1);
          expect(store.readBusy, isTrue);
          host.clean = false;
          if (dispose) {
            expect(c.dispose, returnsNormally);
            expect(c.isDisposed, isTrue);
            await Future<void>.delayed(Duration.zero);
            expect(host.disposeAttempts, 1);
            expect(reader.disposeAttempts, 1);
          } else {
            await c.stop();
            expect(host.cancelAttempts, greaterThanOrEqualTo(1));
            expect(reader.cancels, greaterThanOrEqualTo(1));
            expect(c.error, isNot(contains('private-sync-cleanup')));
          }
          if (!reader.gate!.isCompleted) {
            reader.gate!.completeError(StateError('owned read stopped'));
          }
          await pending;
          expect(c.busy, isFalse);
          expect(c.draft, isNull);
          expect(host.calls, 0);
          expect(f.records.values, before);
          expect(c.cleanupUncertain, isTrue);
          expect(store.readBusy, isTrue);
          expect(c.canReview, isFalse);
          expect(c.error, isNot(contains('private-sync-cleanup')));
        } finally {
          if (!reader.gate!.isCompleted) {
            reader.gate!.completeError(StateError('owned fixture drained'));
          }
          await pending;
          host.throwSync = false;
          host.clean = true;
          reader.clean = true;
          if (!c.isDisposed) c.dispose();
          await Future<void>.delayed(Duration.zero);
        }
      },
    );
  }

  TestWidgetsFlutterBinding.ensureInitialized();
  test('separate authorized read then exact one-use confirmation persists before dispatch', () async {
    final f = await readyOriginalCopy(),
        store = ImportedLinkedCommitEditStore(f.records),
        host = LinkedEditHost(),
        reader = LinkedRecheckHost();
    final c = ImportedLinkedCommitEditController(
      root: '/project',
      inspection: planningInspection(),
      store: store,
      host: host,
      reader: reader,
    );
    addTearDown(c.dispose);
    await c.load();
    expect(c.canReview, true);
    expect(reader.calls, 0);
    await c.review(
      '/proposal-output',
      readAuthorized: false,
      expectedReview: c.readReview,
    );
    expect(reader.calls, 0);
    await c.review(
      '/proposal-output',
      readAuthorized: true,
      expectedReview: c.readReview,
    );
    final draft = c.draft!;
    expect(reader.calls, 1);
    expect(host.calls, 0);
    expect(c.canPrepare, true);
    host.onPrepare = (_) {
      final record = ImportedLinkedCommitEditRecord.decode(
        f.records.values[ImportedLinkedCommitEditStore.key('/project')]!,
      );
      expect(record.latest!.phase, ImportedLinkedCommitEditPhase.pending);
      expect(store.readBusy, true);
    };
    await c.prepare(draft);
    expect(c.history!.latest!.phase, ImportedLinkedCommitEditPhase.prepared);
    expect(c.history!.lastPrepared!.request.digest, draft.digest);
    expect(store.readBusy, false);
    await c.prepare(draft);
    expect(host.calls, 1);
  });
  test('equal restored intent is not the exact reviewed confirmation and changed input revokes it', () async {
    final f = await readyOriginalCopy(),
        store = ImportedLinkedCommitEditStore(f.records),
        host = LinkedEditHost();
    final c = ImportedLinkedCommitEditController(
      root: '/project',
      inspection: planningInspection(),
      store: store,
      host: host,
      reader: LinkedRecheckHost(),
    );
    addTearDown(c.dispose);
    await c.load();
    await c.review(
      '/proposal-output',
      readAuthorized: true,
      expectedReview: c.readReview,
    );
    final r = c.draft!;
    final restored = ImportedLinkedCommitEditRequest.restore(
      r.requestJson,
      copyHistory: r.copyHistory,
      saved: r.saved,
      currentPlan: r.currentPlan,
      reviewed: r.reviewed,
      observation: r.observation,
      python: r.python,
    );
    await c.prepare(restored);
    expect(host.calls, 0);
    changeInput(f.records, 'plan-text');
    await c.prepare(r);
    expect(host.calls, 0);
    expect(c.canPrepare, false);
  });
  test('input change during original read refuses a draft and releases only settled worker', () async {
    final f = await readyOriginalCopy(),
        store = ImportedLinkedCommitEditStore(f.records),
        reader = LinkedRecheckHost();
    reader.onRead = () => changeInput(f.records, 'runtime');
    final c = ImportedLinkedCommitEditController(
      root: '/project',
      inspection: planningInspection(),
      store: store,
      host: LinkedEditHost(),
      reader: reader,
    );
    addTearDown(c.dispose);
    await c.load();
    await c.review(
      '/proposal-output',
      readAuthorized: true,
      expectedReview: c.readReview,
    );
    expect(c.draft, isNull);
    expect(c.error, isNotNull);
    expect(store.readBusy, false);
  });
  test('changed input after dispatch retains uncertain output and acknowledgement never promotes it', () async {
    final f = await readyOriginalCopy(),
        store = ImportedLinkedCommitEditStore(f.records),
        host = LinkedEditHost();
    final c = ImportedLinkedCommitEditController(
      root: '/project',
      inspection: planningInspection(),
      store: store,
      host: host,
      reader: LinkedRecheckHost(),
    );
    addTearDown(c.dispose);
    await c.load();
    await c.review(
      '/proposal-output',
      readAuthorized: true,
      expectedReview: c.readReview,
    );
    host.onPrepare = (_) => changeInput(f.records, 'plan-text');
    await c.prepare(c.draft!);
    expect(c.history!.latest!.phase, ImportedLinkedCommitEditPhase.unconfirmed);
    expect(c.history!.lastPrepared, isNull);
    final old = c.history!;
    await c.acknowledge(old, inspectedAndStopped: false);
    expect(c.history!.needsRecovery, true);
    await c.acknowledge(old, inspectedAndStopped: true);
    expect(c.history!.needsRecovery, false);
    expect(c.history!.lastPrepared, isNull);
  });
  test('disposal retains shared ownership until late uncertain writer receipt settles', () async {
    final f = await readyOriginalCopy(),
        store = ImportedLinkedCommitEditStore(f.records),
        host = LinkedEditHost()..gate = Completer();
    final c = ImportedLinkedCommitEditController(
      root: '/project',
      inspection: planningInspection(),
      store: store,
      host: host,
      reader: LinkedRecheckHost(),
    );
    await c.load();
    await c.review(
      '/proposal-output',
      readAuthorized: true,
      expectedReview: c.readReview,
    );
    final pending = c.prepare(c.draft!);
    while (host.calls == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(store.readBusy, true);
    // Keep optimistic clean flags; the late receipt alone retains ownership.
    host.gate!.complete(
      linkedEditReceipt(host.received!, reason: 'cleanup_uncertain'),
    );
    await pending;
    expect(store.readBusy, true);
    expect(
      (await store.history('/project')).record.latest!.phase,
      ImportedLinkedCommitEditPhase.pending,
    );
  });
  test(
    'history-only unsupported workflow never reads or writes originals',
    () async {
      final f = await readyOriginalCopy(),
          store = ImportedLinkedCommitEditStore(f.records),
          host = LinkedEditHost(),
          reader = LinkedRecheckHost()..supportedValue = false;
      final c = ImportedLinkedCommitEditController(
        root: '/project',
        store: store,
        host: host,
        reader: reader,
      );
      addTearDown(c.dispose);
      await c.load();
      expect(c.history, isNotNull);
      expect(c.canReview, false);
      await c.review(
        '/proposal-output',
        readAuthorized: true,
        expectedReview: c.readReview,
      );
      expect(reader.calls, 0);
      expect(host.calls, 0);
      expect(store.readBusy, false);
    },
  );
  for (final phase in ['read', 'write']) {
    test(
      'receipt cleanup uncertainty retains ownership despite optimistic host flags in $phase',
      () async {
        final f = await readyOriginalCopy(),
            store = ImportedLinkedCommitEditStore(f.records),
            host = LinkedEditHost(),
            reader = LinkedRecheckHost();
        final c = ImportedLinkedCommitEditController(
          root: '/project',
          inspection: planningInspection(),
          store: store,
          host: host,
          reader: reader,
        );
        await c.load();
        if (phase == 'read') reader.refusal = 'cleanup_uncertain';
        await c.review(
          '/proposal-output',
          readAuthorized: true,
          expectedReview: c.readReview,
        );
        if (phase == 'write') {
          host.onPrepare = (r) =>
              host.gate = Completer()
                ..complete(linkedEditReceipt(r, reason: 'cleanup_uncertain'));
          await c.prepare(c.draft!);
        }
        expect(host.cleanupConfirmed, true);
        expect(reader.cleanupConfirmed, true);
        expect(c.cleanupUncertain, true);
        expect(store.readBusy, true);
        expect(c.canReview, false);
        expect(c.canAcknowledge, false);
        expect(c.error, contains('cleanup is unconfirmed'));
        if (phase == 'write') expect(c.error, contains('destination'));
        c.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(store.readBusy, true);
      },
    );
  }
  test(
    'reloaded equal selection cannot inherit an earlier read confirmation',
    () async {
      final f = await readyOriginalCopy(),
          store = ImportedLinkedCommitEditStore(f.records),
          reader = LinkedRecheckHost();
      final c = ImportedLinkedCommitEditController(
        root: '/project',
        inspection: planningInspection(),
        store: store,
        host: LinkedEditHost(),
        reader: reader,
      );
      addTearDown(c.dispose);
      await c.load();
      final old = c.readReview;
      await c.load();
      expect(identical(old, c.readReview), false);
      await c.review(
        '/proposal-output',
        readAuthorized: true,
        expectedReview: old,
      );
      expect(reader.calls, 0);
      expect(c.draft, isNull);
    },
  );
  for (final operation in ['load', 'review', 'prepare', 'ack']) {
    for (final disposing in [false, true]) {
      if (!disposing && (operation == 'load' || operation == 'ack')) continue;
      for (final hostFirst in [false, true]) {
        test(
          'linked $operation original cleanup responses retained dispose=$disposing hostFirst=$hostFirst',
          () async {
            final f = await readyOriginalCopy(),
                host = LinkedEditHost(),
                reader = LinkedRecheckHost();
            final store = HeldLinkedEditStore(f.records),
                c = heldLinkedEdit(f.records, host, reader, store);
            if (operation != 'load') {
              await c.load();
            }
            if (operation == 'prepare' || operation == 'ack') {
              await linkedReview(c);
              expect(c.draft, isNotNull, reason: c.error);
            }
            if (operation == 'ack') {
              host.fail = true;
              await c.prepare(c.draft!);
              host.fail = false;
            }
            final hostAck = Completer<void>(), readerAck = Completer<void>();
            if (disposing) {
              host.disposal = () => hostAck.future;
              reader.disposal = () => readerAck.future;
            } else {
              host.cancellation = () => hostAck.future;
              reader.cancellation = () => readerAck.future;
            }
            store.hold = operation == 'ack' ? 'ack' : 'verify';
            store.fence = Completer<void>();
            final before = Map.of(f.records.values),
                calls = host.calls,
                reads = reader.calls;
            final pending = operation == 'load'
                ? c.load()
                : operation == 'review'
                ? linkedReview(c)
                : operation == 'prepare'
                ? c.prepare(c.draft!)
                : c.acknowledge(c.history!, inspectedAndStopped: true);
            await waitHeld(() => store.entered == store.hold);
            expect(host.cleanupConfirmed, true);
            expect(reader.cleanupConfirmed, true);
            if (operation == 'ack') {
              final hc = host.cancels, rc = reader.cancels;
              expect(c.canStop, false);
              await c.stop();
              expect(host.cancels, hc);
              expect(reader.cancels, rc);
            }
            Future<void>? stopping;
            if (disposing) {
              c.dispose();
              await waitHeld(
                () => host.disposals == 1 && reader.disposals == 1,
              );
            } else {
              stopping = c.stop();
              await waitHeld(() => host.cancels == 1 && reader.cancels == 1);
            }
            store.fence!.complete();
            if (operation == 'prepare' && !disposing) {
              await waitHeld(() => store.recovered);
            }
            await Future<void>.delayed(Duration.zero);
            if (hostFirst) {
              hostAck.complete();
            } else {
              readerAck.complete();
            }
            await Future<void>.delayed(Duration.zero);
            try {
              expect(c.busy, true);
              expect(store.readBusy, true);
              expect(
                () => ImportedLinkedCommitEditStore(f.records).acquire(),
                throwsStateError,
              );
            } finally {
              if (hostFirst) {
                readerAck.complete();
              } else {
                hostAck.complete();
              }
              await stopping;
              await pending;
              c.dispose();
              await Future<void>.delayed(Duration.zero);
            }
            expect(store.readBusy, false);
            expect(host.calls, calls);
            expect(reader.calls, reads);
            final key = ImportedLinkedCommitEditStore.key('/project');
            expect(
              {...f.records.values}..remove(key),
              {...before}..remove(key),
            );
            if (operation != 'prepare') expect(f.records.values, before);
          },
        );
      }
    }
  }
  for (final fromStop in [false, true]) {
    test(
      'linked edit notifier retirement is safe fromStop=$fromStop',
      () async {
        final f = await readyOriginalCopy(),
            host = LinkedEditHost(),
            reader = LinkedRecheckHost();
        final store = HeldLinkedEditStore(f.records),
            c = heldLinkedEdit(f.records, host, reader, store);
        await c.load();
        store.hold = 'verify';
        store.fence = Completer<void>();
        final errors = <Object>[], oldHandler = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details.exception);
        addTearDown(() => FlutterError.onError = oldHandler);
        var notifications = 0;
        c.addListener(() {
          notifications++;
          if (c.busy && (fromStop ? notifications == 2 : c.canStop)) {
            c.dispose();
          }
        });
        final pending = linkedReview(c);
        if (fromStop) {
          await waitHeld(() => store.entered == 'verify');
          await c.stop();
        }
        store.fence!.complete();
        await pending;
        await Future<void>.delayed(Duration.zero);
        expect(errors, isEmpty);
        expect(host.disposals, 1);
        expect(reader.disposals, 1);
        expect(store.readBusy, false);
        expect(host.calls, 0);
        expect(reader.calls, 0);
      },
    );
  }
  for (final readerFails in [false, true]) {
    test(
      'linked dual cleanup failure stays sticky without replay readerFails=$readerFails',
      () async {
        final f = await readyOriginalCopy(),
            host = LinkedEditHost(),
            reader = LinkedRecheckHost();
        final store = HeldLinkedEditStore(f.records),
            c = heldLinkedEdit(f.records, host, reader, store);
        await c.load();
        store.hold = 'verify';
        store.fence = Completer<void>();
        final hostAck = Completer<void>(), readerAck = Completer<void>();
        host.cancellation = () => hostAck.future;
        reader.cancellation = () => readerAck.future;
        final pending = linkedReview(c);
        await waitHeld(() => store.entered == 'verify');
        final stopping = c.stop();
        await waitHeld(() => host.cancels == 1 && reader.cancels == 1);
        host.disposal = () async {};
        reader.disposal = () async {};
        c.dispose();
        await c.cleanupFuture;
        if (readerFails) {
          hostAck.complete();
          readerAck.completeError(StateError('private reader'));
        } else {
          readerAck.complete();
          hostAck.completeError(StateError('private host'));
        }
        await stopping;
        store.fence!.complete();
        await pending;
        expect(c.cleanupUncertain, true);
        expect(store.readBusy, true);
        expect(host.cancels, 1);
        expect(reader.cancels, 1);
        expect(
          () => ImportedLinkedCommitEditStore(f.records).acquire(),
          throwsStateError,
        );
        store.release(store.acquired!);
      },
    );
  }
  for (final operation in ['load', 'prepare', 'ack']) {
    test(
      'linked edit $operation original cleanup cannot release replacement owner',
      () async {
        final f = await readyOriginalCopy(),
            host = LinkedEditHost(),
            reader = LinkedRecheckHost();
        final store = HeldLinkedEditStore(f.records),
            c = heldLinkedEdit(f.records, host, reader, store);
        if (operation != 'load') {
          await c.load();
          await linkedReview(c);
        }
        if (operation == 'ack') {
          host.fail = true;
          await c.prepare(c.draft!);
          host.fail = false;
        }
        store.hold = operation == 'ack' ? 'ack' : 'verify';
        store.fence = Completer<void>();
        final pending = operation == 'load'
            ? c.load()
            : operation == 'prepare'
            ? c.prepare(c.draft!)
            : c.acknowledge(c.history!, inspectedAndStopped: true);
        await waitHeld(() => store.entered == store.hold);
        final held = Map.of(f.records.values);
        store.release(store.acquired!);
        final replacement = ImportedLinkedCommitEditStore(f.records),
            token = replacement.acquire();
        try {
          c.dispose();
          store.fence!.complete();
          await pending;
          await c.cleanupFuture;
          replacement.requireLease(token);
          expect(c.cleanupUncertain, true);
          expect(f.records.values, held);
        } finally {
          replacement.release(token);
        }
      },
    );
  }
  test('linked automatic cleanup coalesces Stop while waiting both original workers', () async {
    final f = await readyOriginalCopy(),
        host = LinkedEditHost(),
        reader = LinkedRecheckHost();
    final store = HeldLinkedEditStore(f.records),
        c = heldLinkedEdit(f.records, host, reader, store);
    await c.load();
    final hostAck = Completer<void>(), readerAck = Completer<void>();
    host.cancellation = () => hostAck.future;
    reader.cancellation = () => readerAck.future;
    reader.onRead = () {
      reader.clean = false;
    };
    reader.fail = true;
    final pending = linkedReview(c);
    await waitHeld(() => host.cancels == 1 && reader.cancels == 1);
    var notifications = 0;
    c.addListener(() {
      notifications++;
    });
    final stopping = c.stop();
    expect(c.canStop, false);
    expect(notifications, 1);
    await c.stop();
    expect(host.cancels, 1);
    expect(reader.cancels, 1);
    hostAck.complete();
    await Future<void>.delayed(Duration.zero);
    expect(store.readBusy, true);
    readerAck.complete();
    await stopping;
    await pending;
    expect(store.readBusy, false);
    c.dispose();
    await c.cleanupFuture;
  });
  test('linked Stop completion keeps prior prepared output and original ACK authority', () async {
    final f = await readyOriginalCopy(),
        host = LinkedEditHost(),
        reader = LinkedRecheckHost();
    final store = HeldLinkedEditStore(f.records),
        c = heldLinkedEdit(f.records, host, reader, store);
    await c.load();
    await linkedReview(c);
    await c.prepare(c.draft!);
    final previous = c.history!.lastPrepared!.request.digest;
    await c.load();
    await linkedReview(c);
    store.hold = 'complete';
    store.fence = Completer<void>();
    final pending = c.prepare(c.draft!);
    await waitHeld(() => store.entered == 'complete');
    await c.stop();
    store.fence!.complete();
    await pending;
    expect(c.history!.latest!.phase, ImportedLinkedCommitEditPhase.unconfirmed);
    expect(c.history!.lastPrepared!.request.digest, previous);
    expect(c.reported, isNotNull);
    final calls = host.calls, reads = reader.calls;
    await c.acknowledge(c.history!, inspectedAndStopped: true);
    expect(c.history!.latest!.acknowledgedAt, isNotNull);
    expect(c.history!.lastPrepared!.request.digest, previous);
    expect(host.calls, calls);
    expect(reader.calls, reads);
    expect(c.canStop, false);
    c.dispose();
    await c.cleanupFuture;
  });
}
