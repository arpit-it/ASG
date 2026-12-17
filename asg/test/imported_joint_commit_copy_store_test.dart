// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_joint_commit_proposal_controller.dart';
import 'package:asg/controllers/imported_joint_commit_copy_controller.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/services/imported_joint_commit_copy_host.dart';
import 'package:asg/models/imported_joint_commit_copy_request.dart';
import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/models/imported_joint_commit_copy_observation.dart';
import 'package:asg/controllers/imported_linked_source_document_advisory_controller.dart';
import 'package:asg/controllers/imported_linked_source_document_plan_controller.dart';

import 'imported_joint_commit_proposal_store_test.dart'
    show comparisonStoreFixture, closeComparisonFixture;
import 'imported_joint_commit_copy_wire_test.dart' show jointCopyReceiptData;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;

class JointCopyHost implements ImportedJointCommitCopyHost {
  int calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  bool supportedValue = true, clean = true, fail = false, failCleanup = false;
  Completer<ImportedJointCommitCopyObservation>? gate;
  void Function(ImportedJointCommitCopyRequest)? onPrepare;
  ImportedJointCommitCopyObservation? last;
  @override
  bool get supported => supportedValue;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedJointCommitCopyObservation? get lastObservation => last;
  @override
  Future<ImportedJointCommitCopyObservation> prepare(
    ImportedJointCommitCopyRequest request,
  ) async {
    calls++;
    onPrepare?.call(request);
    if (fail) throw StateError('private helper failure');
    final value = gate == null
        ? ImportedJointCommitCopyObservation.fromJson(
            jsonEncode(jointCopyReceiptData(request)),
            request: request,
          )
        : await gate!.future;
    last = value;
    return value;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cancellation?.call();
    if (failCleanup) throw StateError('private cleanup failure');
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

class JointCopyRecords extends ProposalRecords {
  Completer<void>? pendingGate, preparedGate, ackGate;
  Completer<void>? entered;
  void Function()? afterPending, afterPrepared, beforePendingAuthorize;
  Completer<void>? preparedAckGate;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    void Function()? authorize,
  }) async {
    final raw = updates[ImportedJointCommitCopyStore.key('/project')];
    final record = raw == null
        ? null
        : ImportedJointCommitCopyRecord.decode(raw);
    if (record?.latest?.phase == ImportedJointCommitCopyPhase.pending) {
      if (entered != null && !entered!.isCompleted) entered!.complete();
      await pendingGate?.future;
    }
    if (record?.latest?.phase == ImportedJointCommitCopyPhase.prepared) {
      await preparedGate?.future;
    }
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: () {
        if (record?.latest?.phase == ImportedJointCommitCopyPhase.pending) {
          beforePendingAuthorize?.call();
        }
        authorize?.call();
      },
    );
    if (record?.latest?.phase == ImportedJointCommitCopyPhase.prepared) {
      afterPrepared?.call();
      await preparedAckGate?.future;
    }
    if (record?.latest?.phase == ImportedJointCommitCopyPhase.pending) {
      afterPending?.call();
      await ackGate?.future;
    }
  }
}

Future<
  (
    JointCopyRecords,
    ImportedLinkedSourceDocumentAdvisoryController,
    ImportedLinkedSourceDocumentPlanController,
    ImportedJointCommitProposalController,
    ImportedJointCommitCopyStore,
  )
>
jointCopyFixture() async {
  final r = JointCopyRecords();
  final (_, joint, plan, _) = await comparisonStoreFixture(records: r);
  final comparison = ImportedJointCommitProposalController.fromPlan(plan);
  await comparison.load();
  await comparison.preview('lib/main.dart', '// replacement never copied');
  await comparison.save(comparison.proposal!);
  final capture = comparison.captureOriginalCopy();
  expect(capture, isNotNull);
  return (
    r,
    joint,
    plan,
    comparison,
    ImportedJointCommitCopyStore(r, original: capture),
  );
}

void closeJointCopy(
  ImportedLinkedSourceDocumentAdvisoryController joint,
  ImportedLinkedSourceDocumentPlanController plan,
  ImportedJointCommitProposalController comparison,
) {
  comparison.dispose();
  closeComparisonFixture(joint, plan);
}

ImportedJointCommitCopyController activeJointCopy(
  ImportedJointCommitCopyStore store,
  ImportedJointCommitProposalController parent,
  JointCopyHost host,
) {
  var nonce = 0;
  return ImportedJointCommitCopyController(
    root: parent.root,
    parent: parent,
    inspection: store.original!.plans.selection.inspection,
    store: store,
    host: host,
    clock: () => DateTime.utc(2026, 12, 18),
    attemptId: () => (++nonce).toRadixString(16).padLeft(32, '0'),
  );
}

void main() {
  test(
    'foreign same-byte store selection cannot begin a copy journal',
    () async {
      final (_, joint, plan, parent, store) = await jointCopyFixture();
      final other = ImportedJointCommitCopyStore(
        store.records,
        original: store.original,
      );
      final selected = other.read(store.original!.plans.selection.inspection);
      final request = ImportedJointCommitCopyRequest.create(
        saved: selected.saved,
        sourceRecord: selected.sourceRecord,
        destination: '/output',
        attemptId: '1' * 32,
      );
      final lease = store.acquire();
      await expectLater(
        store.begin(
          selected,
          request,
          DateTime.utc(2026, 12, 18),
          () {},
          lease: lease,
        ),
        throwsStateError,
      );
      expect(store.history(parent.root).record.attempts, isEmpty);
      store.release(lease);
      closeJointCopy(joint, plan, parent);
    },
  );

  test('later failed worker preserves last prepared historical output and blocks retry until recovery', () async {
    final (_, joint, plan, parent, store) = await jointCopyFixture();
    final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
    await c.load();
    await c.review('/output');
    await c.prepare(c.draft!);
    final first = c.history!.lastPrepared!;
    await c.load();
    await c.review('/other-output');
    host.fail = true;
    await c.prepare(c.draft!);
    expect(host.calls, 2);
    expect(c.history!.needsRecovery, true);
    expect(c.history!.lastPrepared!.request.digest, first.request.digest);
    expect(
      c.history!.lastPrepared!.observation!.copyPath,
      first.observation!.copyPath,
    );
    expect(c.canPrepare, false);
    final prior = c.history!;
    await c.acknowledge(prior, inspectedAndStopped: true);
    expect(c.history!.needsRecovery, false);
    expect(c.history!.lastPrepared!.request.digest, first.request.digest);
    expect(c.history!.latest!.phase, ImportedJointCommitCopyPhase.unconfirmed);
    c.dispose();
    await c.cleanupFuture;
    closeJointCopy(joint, plan, parent);
  });

  test('atomic pending authorize rejects original document retirement with no native dispatch', () async {
    final (r, joint, plan, parent, store) = await jointCopyFixture();
    final host = JointCopyHost(),
        c = activeJointCopy(store, parent, JointCopyHost());
    c.dispose();
    await c.cleanupFuture;
    final active = activeJointCopy(store, parent, host);
    await active.load();
    await active.review('/output');
    r.beforePendingAuthorize = joint.documents.dispose;
    await active.prepare(active.draft!);
    expect(host.calls, 0);
    expect(r.values[ImportedJointCommitCopyStore.key(active.root)], isNull);
    active.dispose();
    await active.cleanupFuture;
    closeJointCopy(joint, plan, parent);
  });
  test('late prepared ACK withdrawal preserves committed historical receipt without current UI success', () async {
    final (r, joint, plan, parent, store) = await jointCopyFixture();
    final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
    await c.load();
    await c.review('/output');
    r.preparedAckGate = Completer<void>();
    final entered = Completer<void>();
    r.afterPrepared = () => entered.complete();
    final pending = c.prepare(c.draft!);
    await entered.future;
    expect(() => store.acquire(), throwsStateError);
    final committed = r.values[ImportedJointCommitCopyStore.key(c.root)];
    joint.documents.dispose();
    r.preparedAckGate!.complete();
    await pending;
    expect(c.canPrepare, false);
    expect(c.history!.lastPrepared, isNull);
    expect(c.error, isNotNull);
    expect(r.values[ImportedJointCommitCopyStore.key(c.root)], committed);
    expect(
      ImportedJointCommitCopyRecord.decode(committed!).lastPrepared,
      isNotNull,
    );
    final lease = store.acquire();
    store.release(lease);
    c.dispose();
    await c.cleanupFuture;
    closeJointCopy(joint, plan, parent);
  });
  test(
    'runtime change after worker cannot promote a supplied prepared result',
    () async {
      final (r, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
      await c.load();
      await c.review('/output');
      host.onPrepare = (_) => r.values['studio.runtimeSetup.v1'] = 'changed';
      await c.prepare(c.draft!);
      expect(host.calls, 1);
      expect(c.canPrepare, false);
      expect(
        c.history!.latest!.phase,
        ImportedJointCommitCopyPhase.unconfirmed,
      );
      expect(c.history!.lastPrepared, isNull);
      c.dispose();
      await c.cleanupFuture;
      closeJointCopy(joint, plan, parent);
    },
  );
  test(
    'failed pending write preserves exact comparison and never launches',
    () async {
      final (r, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
      await c.load();
      await c.review('/output');
      final previous = parent.saved!.encode();
      r.failWrites = true;
      await c.prepare(c.draft!);
      expect(host.calls, 0);
      expect(parent.saved!.encode(), previous);
      expect(r.values[ImportedJointCommitCopyStore.key(c.root)], isNull);
      r.failWrites = false;
      final lease = store.acquire();
      store.release(lease);
      c.dispose();
      await c.cleanupFuture;
      closeJointCopy(joint, plan, parent);
    },
  );

  test('original saved owner survives its own lease and foreign lease blocks action', () async {
    final (_, joint, plan, parent, store) = await jointCopyFixture();
    final capture = store.original!;
    final lease = store.acquire();
    expect(parent.canPreview, false);
    expect(() => capture.requireCurrent(), returnsNormally);
    expect(parent.captureOriginalCopy(), isNull);
    expect(() => store.acquire(), throwsStateError);
    store.release(lease);
    final selected = store.read(store.original!.plans.selection.inspection);
    expect(selected.saved.encode(), parent.saved!.encode());
    parent.invalidateDraft();
    expect(() => capture.requireCurrent(), throwsStateError);
    closeJointCopy(joint, plan, parent);
  });
  test('draft review and pending journal precede one owned dispatch with joint-only receipt', () async {
    final (r, joint, plan, parent, store) = await jointCopyFixture();
    final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
    await c.load();
    expect(host.calls, 0);
    await c.review('/output');
    expect(c.canPrepare, true);
    expect(host.calls, 0);
    host.onPrepare = (_) {
      expect(
        ImportedJointCommitCopyRecord.decode(
          r.values[ImportedJointCommitCopyStore.key(c.root)]!,
        ).latest!.phase,
        ImportedJointCommitCopyPhase.pending,
      );
    };
    await c.prepare(c.draft!);
    expect(host.calls, 1);
    expect(c.history!.lastPrepared, isNotNull);
    expect(
      c.history!.lastPrepared!.request.documentContextDigest,
      parent.saved!.proposal.context.documentContextDigest,
    );
    c.dispose();
    await c.cleanupFuture;
    closeJointCopy(joint, plan, parent);
  });
  for (final changed in ['documents', 'parent', 'draft', 'plan']) {
    test(
      '$changed withdrawal after native admission cancels owned worker and retains recovery',
      () async {
        final (_, joint, plan, parent, store) = await jointCopyFixture();
        final host = JointCopyHost()
              ..gate = Completer<ImportedJointCommitCopyObservation>(),
            c = activeJointCopy(store, parent, JointCopyHost());
        c.dispose();
        await c.cleanupFuture;
        final active = activeJointCopy(store, parent, host);
        await active.load();
        await active.review('/output');
        final started = Completer<void>();
        host.onPrepare = (_) => started.complete();
        final pending = active.prepare(active.draft!);
        await started.future;
        switch (changed) {
          case 'documents':
            joint.documents.dispose();
          case 'parent':
            parent.dispose();
          case 'draft':
            parent.invalidateDraft();
          case 'plan':
            await plan.decide(false);
        }
        await pending;
        expect(host.cancels, greaterThan(0));
        expect(active.canPrepare, false);
        expect(active.history!.needsRecovery, true);
        expect(active.history!.lastPrepared, isNull);
        active.dispose();
        await active.cleanupFuture;
        closeJointCopy(joint, plan, parent);
      },
    );
  }
  test(
    'pending commit failure or owner withdrawal before ACK never dispatches',
    () async {
      final (r, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
      await c.load();
      await c.review('/output');
      r.ackGate = Completer<void>();
      r.afterPending = joint.documents.dispose;
      final pending = c.prepare(c.draft!);
      await Future<void>.delayed(Duration.zero);
      r.ackGate!.complete();
      await pending;
      expect(host.calls, 0);
      expect(c.canPrepare, false);
      expect(
        ImportedJointCommitCopyRecord.decode(
          r.values[ImportedJointCommitCopyStore.key(c.root)]!,
        ).needsRecovery,
        true,
      );
      c.dispose();
      await c.cleanupFuture;
      closeJointCopy(joint, plan, parent);
    },
  );
  test(
    'history reopen restores no comparison capability or native action',
    () async {
      final (_, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost();
      final c = ImportedJointCommitCopyController(
        root: parent.root,
        store: ImportedJointCommitCopyStore(store.records),
        host: host,
      );
      await c.load();
      expect(c.historyOnly, true);
      expect(c.canReview, false);
      expect(c.canPrepare, false);
      expect(host.calls, 0);
      c.dispose();
      await c.cleanupFuture;
      closeJointCopy(joint, plan, parent);
    },
  );
}
