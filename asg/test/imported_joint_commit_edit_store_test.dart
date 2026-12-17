// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/services/saved_linked_source_document_plan_store.dart';
import 'package:asg/models/imported_joint_commit_proposal_record.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_joint_commit_edit_controller.dart';
import 'package:asg/services/imported_joint_commit_edit_store.dart';
import 'package:asg/services/imported_joint_commit_edit_host.dart';
import 'package:asg/models/imported_joint_commit_edit_request.dart';
import 'package:asg/models/imported_joint_commit_edit_observation.dart';
import 'package:asg/controllers/imported_joint_commit_copy_controller.dart';
import 'package:asg/controllers/imported_joint_commit_proposal_controller.dart';
import 'package:asg/controllers/imported_linked_source_document_advisory_controller.dart';
import 'package:asg/controllers/imported_linked_source_document_plan_controller.dart';

import 'imported_joint_commit_copy_store_test.dart'
    show
        jointCopyFixture,
        JointCopyRecords,
        JointCopyHost,
        activeJointCopy,
        closeJointCopy;
import 'imported_joint_commit_copy_recheck_controller_test.dart'
    show JointRecheckHost;
import 'imported_joint_commit_edit_wire_test.dart' show jointEditReceipt;

class JointEditHost implements ImportedJointCommitEditHost {
  int calls = 0, cancels = 0, disposals = 0;
  bool fail = false;
  Future<void> Function()? cancellation, disposal;
  bool clean = true;
  Completer<ImportedJointCommitEditObservation>? gate;
  void Function(ImportedJointCommitEditRequest)? onPrepare;
  ImportedJointCommitEditRequest? received;
  ImportedJointCommitEditObservation? last;
  @override
  bool get supported => true;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedJointCommitEditObservation? get lastObservation => last;
  @override
  Future<ImportedJointCommitEditObservation> prepare(
    ImportedJointCommitEditRequest request,
  ) async {
    calls++;
    if (fail) throw StateError('private prepare failure');
    received = request;
    onPrepare?.call(request);
    return last = gate == null ? jointEditReceipt(request) : await gate!.future;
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

class LastGetterRecords extends ProposalRecords {
  int reads = 0, stopAt = 0;
  bool alive = true;
  @override
  String? getString(String key) {
    final value = super.getString(key);
    if (key == ImportedJointCommitEditStore.key('/project') &&
        ++reads == stopAt) {
      alive = false;
    }
    return value;
  }

  void requireAlive() {
    if (!alive) throw StateError('Caller stopped in last getter.');
  }
}

class WithdrawCopyCapture implements JointOriginalCopyCapture {
  WithdrawCopyCapture(this.inner);
  final JointOriginalCopyCapture inner;
  void Function()? after;
  @override
  SavedLinkedSourceDocumentPlanStore get plans => inner.plans;
  @override
  ImportedJointCommitProposalRecord get comparison => inner.comparison;
  @override
  bool ownsComparison(Object owner) => inner.ownsComparison(owner);
  @override
  void requireCurrent() {
    inner.requireCurrent();
    final action = after;
    after = null;
    action?.call();
  }
}

Future<
  (
    JointCopyRecords,
    ImportedLinkedSourceDocumentAdvisoryController,
    ImportedLinkedSourceDocumentPlanController,
    ImportedJointCommitProposalController,
    ImportedJointCommitCopyController,
    ImportedJointCommitEditStore,
  )
>
jointEditFixture() async {
  final (r, joint, plan, parent, _) = await jointCopyFixture();
  final selected = parent.selection!.context.source.capturedFiles.first;
  await parent.preview(
    selected.path,
    '${selected.text}\n// explicitly approved proposed copy',
  );
  await parent.save(parent.proposal!);
  final copies = ImportedJointCommitCopyStore(
    r,
    original: parent.captureOriginalCopy(),
  );
  final copy = activeJointCopy(copies, parent, JointCopyHost());
  await copy.load();
  await copy.review('/output');
  await copy.prepare(copy.draft!);
  expect(copy.history!.lastPrepared, isNotNull);
  return (
    r,
    joint,
    plan,
    parent,
    copy,
    ImportedJointCommitEditStore(
      r,
      original: copies.original,
      journalRunner: (job) async => runJointEditJournalJob(job),
    ),
  );
}

ImportedJointCommitEditController activeJointEdit(
  ImportedJointCommitEditStore store,
  ImportedJointCommitProposalController parent,
  JointEditHost host,
  JointRecheckHost reader,
) {
  var id = 0;
  return ImportedJointCommitEditController(
    root: parent.root,
    parent: parent,
    inspection: store.original!.plans.selection.inspection,
    store: store,
    host: host,
    reader: reader,
    clock: () => DateTime.utc(2026, 12, 19),
    attemptId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

Future<void> closeEditFixture(
  ImportedLinkedSourceDocumentAdvisoryController joint,
  ImportedLinkedSourceDocumentPlanController plan,
  ImportedJointCommitProposalController parent,
  ImportedJointCommitCopyController copy,
) async {
  copy.dispose();
  await copy.cleanupFuture;
  closeJointCopy(joint, plan, parent);
}

void main() {
  test(
    'direct verify refuses caller Stop in final post-ACK record getter',
    () async {
      final r = LastGetterRecords()..stopAt = 3;
      final actual = ImportedJointCommitEditStore(r), lease = actual.acquire();
      try {
        await expectLater(
          actual.verify(
            {ImportedJointCommitEditStore.key('/project'): null},
            r.requireAlive,
            lease: lease,
          ),
          throwsStateError,
        );
        expect(r.alive, false);
        expect(r.values, isEmpty);
      } finally {
        actual.release(lease);
      }
    },
  );
  test(
    'direct historical decode refuses final getter retirement without writes',
    () async {
      final r = LastGetterRecords()..stopAt = 2;
      final actual = ImportedJointCommitEditStore(
        r,
        journalRunner: (job) async => runJointEditJournalJob(job),
      );
      await expectLater(
        actual.history('/project', alive: r.requireAlive),
        throwsStateError,
      );
      expect(r.alive, false);
      expect(r.values, isEmpty);
    },
  );
  test('copy entry freezes history and rejects caller disposed by final original validation', () async {
    final (_, joint, plan, parent, copy, store) = await jointEditFixture();
    final wrapped = WithdrawCopyCapture(store.original!);
    final caller = ImportedJointCommitCopyController(
      root: parent.root,
      parent: parent,
      inspection: wrapped.plans.selection.inspection,
      store: ImportedJointCommitCopyStore(store.records, original: wrapped),
      host: JointCopyHost(),
    );
    await caller.load();
    expect(caller.isDisposed, false);
    wrapped.after = caller.dispose;
    expect(ImportedJointCommitEditController.canOpenFromCopy(caller), false);
    expect(caller.isDisposed, true);
    expect(parent.isDisposed, false);
    expect(
      () => ImportedJointCommitEditController.fromOriginalCopy(caller),
      throwsStateError,
    );
    expect(
      store.records.getString(ImportedJointCommitEditStore.key(parent.root)),
      isNull,
    );
    await caller.cleanupFuture;
    await closeEditFixture(joint, plan, parent, copy);
  });

  test(
    'copy entry refuses older baseline against a new live comparison',
    () async {
      final (_, joint, plan, parent, copy, store) = await jointEditFixture();
      final selected = parent.selection!.context.source.capturedFiles.first;
      await parent.preview(
        selected.path,
        '${selected.text}\n// another reviewed proposal',
      );
      await parent.save(parent.proposal!);
      final newer = ImportedJointCommitCopyController(
        root: parent.root,
        parent: parent,
        inspection: store.original!.plans.selection.inspection,
        store: ImportedJointCommitCopyStore(
          store.records,
          original: parent.captureOriginalCopy(),
        ),
        host: JointCopyHost(),
      );
      await newer.load();
      expect(newer.history!.lastPrepared, isNotNull);
      expect(ImportedJointCommitEditController.canOpenFromCopy(newer), false);
      expect(
        () => ImportedJointCommitEditController.fromOriginalCopy(newer),
        throwsStateError,
      );
      expect(
        store.records.getString(ImportedJointCommitEditStore.key(parent.root)),
        isNull,
      );
      newer.dispose();
      await newer.cleanupFuture;
      await closeEditFixture(joint, plan, parent, copy);
    },
  );

  test('owned fresh read then separate proposed request dispatch retains complete joint provenance', () async {
    final (_, joint, plan, parent, copy, store) = await jointEditFixture();
    final host = JointEditHost(),
        reader = JointRecheckHost(),
        c = activeJointEdit(store, parent, JointEditHost(), JointRecheckHost());
    c.dispose();
    await c.cleanupFuture;
    final active = activeJointEdit(store, parent, host, reader);
    await active.load();
    expect(reader.calls, 0);
    expect(host.calls, 0);
    await active.review(
      '/proposed',
      readAuthorized: false,
      expectedReview: active.readReview,
    );
    expect(reader.calls, 0);
    await active.review(
      '/proposed',
      readAuthorized: true,
      expectedReview: active.readReview,
    );
    expect(reader.calls, 1);
    expect(active.canPrepare, true);
    expect(host.calls, 0);
    await active.prepare(active.draft!);
    expect(host.calls, 1);
    expect(active.history!.lastPrepared, isNotNull);
    expect(
      active.history!.lastPrepared!.request.saved.encode(),
      parent.saved!.encode(),
    );
    active.dispose();
    await active.cleanupFuture;
    await closeEditFixture(joint, plan, parent, copy);
  });
  test('cold history cannot construct fresh read or edit permission', () async {
    final (_, joint, plan, parent, copy, store) = await jointEditFixture();
    final host = JointEditHost(), reader = JointRecheckHost();
    final c = ImportedJointCommitEditController(
      root: parent.root,
      store: ImportedJointCommitEditStore(store.records),
      host: host,
      reader: reader,
    );
    await c.load();
    expect(c.historyOnly, true);
    expect(c.canReview, false);
    expect(c.canPrepare, false);
    expect(host.calls, 0);
    expect(reader.calls, 0);
    c.dispose();
    await c.cleanupFuture;
    await closeEditFixture(joint, plan, parent, copy);
  });
  test(
    'original document withdrawal after read consumes consent before writer',
    () async {
      final (_, joint, plan, parent, copy, store) = await jointEditFixture();
      final host = JointEditHost(),
          reader = JointRecheckHost(),
          c = activeJointEdit(store, parent, host, reader);
      await c.load();
      await c.review(
        '/proposed',
        readAuthorized: true,
        expectedReview: c.readReview,
      );
      final draft = c.draft!;
      joint.documents.dispose();
      await c.prepare(draft);
      expect(host.calls, 0);
      expect(c.canPrepare, false);
      c.dispose();
      await c.cleanupFuture;
      await closeEditFixture(joint, plan, parent, copy);
    },
  );
}
