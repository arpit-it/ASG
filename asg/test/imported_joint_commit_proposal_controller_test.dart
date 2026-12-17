// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/controllers/imported_joint_commit_proposal_controller.dart';
import 'package:asg/services/imported_joint_commit_proposal_store.dart';

import 'imported_joint_commit_proposal_store_test.dart'
    show comparisonStoreFixture, closeComparisonFixture;

void main() {
  test('original approved parent previews and saves separate historical comparison', () async {
    final (_, joint, plan, store) = await comparisonStoreFixture();
    final c = ImportedJointCommitProposalController(parent: plan, store: store);
    await c.load();
    expect(c.canPreview, true);
    await c.preview('lib/main.dart', "String greeting() => 'Changed';\n");
    expect(c.canSave, true);
    await c.save(c.proposal!);
    expect(c.error, isNull);
    expect(c.saved, isNotNull);
    expect(plan.canReviewLinkedProposal, false);
    expect(plan.capturedLinkedCommit, isNull);
    c.dispose();
    closeComparisonFixture(joint, plan);
  });
  test(
    'withdrawal and original parent retirement visibly disable comparison',
    () async {
      for (final action in ['documents', 'source', 'parent']) {
        final (_, joint, plan, store) = await comparisonStoreFixture();
        final c = ImportedJointCommitProposalController(
          parent: plan,
          store: store,
        );
        await c.load();
        await c.preview('lib/main.dart', 'Changed text');
        final prior = c.proposal;
        if (action == 'documents') joint.documents.dispose();
        if (action == 'source') joint.source.dispose();
        if (action == 'parent') plan.dispose();
        expect(c.canSave, false);
        expect(c.stale, true);
        expect(c.proposal, same(prior));
        c.dispose();
        closeComparisonFixture(joint, plan);
      }
    },
  );
  test('Stop and disposal during conditional load retain original pending lease until acknowledgement', () async {
    final (r, joint, plan, store) = await comparisonStoreFixture();
    final c = ImportedJointCommitProposalController(parent: plan, store: store);
    final gate = Completer<void>();
    r.gate = gate;
    final pending = c.load();
    await Future<void>.delayed(Duration.zero);
    expect(store.readBusy, true);
    c.stop();
    c.dispose();
    expect(store.readBusy, true);
    gate.complete();
    await pending;
    expect(store.readBusy, false);
    expect(c.saved, isNull);
    closeComparisonFixture(joint, plan);
  });
  test('history-only controller cannot preview or save from restored approved flag', () async {
    final (_, joint, plan, store) = await comparisonStoreFixture();
    final live = ImportedJointCommitProposalController(
      parent: plan,
      store: store,
    );
    await live.load();
    await live.preview('lib/main.dart', 'Changed text');
    await live.save(live.proposal!);
    final history = ImportedJointCommitProposalController.history(
      root: plan.root,
      store: ImportedJointCommitProposalStore(store.records),
    );
    await history.load();
    expect(history.saved, isNotNull);
    expect(history.canPreview, false);
    expect(history.canSave, false);
    await history.preview('lib/main.dart', 'another');
    expect(history.proposal, isNull);
    history.dispose();
    live.dispose();
    closeComparisonFixture(joint, plan);
  });
  test('throwing parent retirement reporter still retires owner and removes listeners', () async {
    final (_, joint, plan, store) = await comparisonStoreFixture();
    final c = ImportedJointCommitProposalController(parent: plan, store: store);
    await c.load();
    plan.retirement.addListener(() {
      c.dispose();
      plan.dispose();
      throw StateError('retirement observer');
    });
    final previous = FlutterError.onError;
    FlutterError.onError = (_) => throw StateError('reporter');
    try {
      expect(plan.dispose, throwsStateError);
    } finally {
      FlutterError.onError = previous;
    }
    expect(plan.isDisposed, true);
    expect(c.isDisposed, true);
    expect(c.canSave, false);
    expect(store.readBusy, false);
    joint.documents.invalidateSelection();
    closeComparisonFixture(joint, plan);
  });
}
