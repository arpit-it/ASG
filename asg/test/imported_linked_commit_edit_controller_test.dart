// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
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
  int calls = 0;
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
    received = request;
    onPrepare?.call(request);
    return last = gate == null
        ? linkedEditReceipt(request)
        : await gate!.future;
  }

  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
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

void main() {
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
  test('receipt cleanup uncertainty retains ownership despite optimistic host flags', () async {
    for (final phase in ['read', 'write']) {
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
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(store.readBusy, true);
    }
  });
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
}
