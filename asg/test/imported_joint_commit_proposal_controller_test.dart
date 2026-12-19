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
  for (final operation in ['load', 'preview', 'save']) {
    test(
      'retained Stop cannot cancel a later joint proposal $operation',
      () async {
        final (r, joint, plan, store) = await comparisonStoreFixture();
        final c = ImportedJointCommitProposalController(
          parent: plan,
          store: store,
        );
        addTearDown(() {
          c.dispose();
          closeComparisonFixture(joint, plan);
        });
        await c.load();
        await c.preview('lib/main.dart', 'Previously saved');
        final first = c.save(c.proposal!);
        final retained = c.stopAction!;
        await first;
        expect(c.stopAction, isNull);
        final previous = c.saved!;
        await c.preview('lib/main.dart', 'New draft');

        final gate = Completer<void>();
        r.gate = gate;
        final pending = switch (operation) {
          'load' => c.load(),
          'preview' => c.preview('lib/main.dart', 'Pending preview'),
          _ => c.save(c.proposal!),
        };
        final current = c.stopAction!;
        var notifications = 0;
        c.addListener(() => notifications++);
        try {
          retained();
          expect(c.canStop, isTrue);
          expect(notifications, 0);
          c.invalidateDraft();
          current();
          current();
          expect(notifications, 1);
          expect(c.stopAction, isNull);
          expect(store.readBusy, isTrue);
        } finally {
          gate.complete();
          await pending;
        }
        expect(store.readBusy, isFalse);
        expect(c.saved, same(previous));
        expect(store.history(plan.root).raw, previous.encode());
        expect(c.canSave, isFalse);
        expect(c.captureOriginalCopy(), isNull);
        c.dispose();
        final count = notifications;
        current();
        expect(notifications, count);
      },
    );
  }

  for (final saving in [false, true]) {
    for (final revert in [false, true]) {
      test('${revert ? 'edit and revert' : 'edit'} during pending '
          '${saving ? 'save' : 'preview'} requires a fresh preview', () async {
        final (r, joint, plan, store) = await comparisonStoreFixture();
        final c = ImportedJointCommitProposalController(
          parent: plan,
          store: store,
        );
        await c.load();
        await c.preview('lib/main.dart', 'Reviewed draft');
        final prior = c.proposal!;
        final gate = Completer<void>();
        r.gate = gate;
        final pending = saving
            ? c.save(prior)
            : c.preview('lib/main.dart', 'Pending draft');
        expect(store.readBusy, true);
        c.invalidateDraft();
        if (revert) c.invalidateDraft();
        expect(c.busy, true);
        expect(c.canStop, true);
        expect(store.readBusy, true);
        gate.complete();
        await pending;
        expect(store.readBusy, false);
        expect(c.error, isNull);
        expect(c.proposal, same(prior));
        expect(c.stale, true);
        expect(c.canSave, false);
        expect(c.captureOriginalCopy(), isNull);
        await c.save(prior);
        expect(store.history(plan.root).raw, c.saved?.encode());
        if (saving) {
          expect(c.saved!.proposal.matches(prior), true);
        } else {
          expect(c.saved, isNull);
        }
        expect(c.canPreview, true);
        final text = revert
            ? (saving ? 'Reviewed draft' : 'Pending draft')
            : 'Current draft';
        await c.preview('lib/main.dart', text);
        expect(c.proposal!.replacement, text);
        expect(c.stale, false);
        expect(c.canSave, !(saving && revert));
        expect(c.canReviewOriginalCopy, saving && revert);
        c.dispose();
        closeComparisonFixture(joint, plan);
      });
    }
  }

  for (final action in ['Stop', 'dispose', 'write failure']) {
    test('pending save edit preserves prior history on $action', () async {
      final (r, joint, plan, store) = await comparisonStoreFixture();
      final c = ImportedJointCommitProposalController(
        parent: plan,
        store: store,
      );
      await c.load();
      await c.preview('lib/main.dart', 'First review');
      await c.save(c.proposal!);
      final prior = c.saved!;
      await c.preview('lib/main.dart', 'Second review');
      final gate = Completer<void>();
      r.writeGate = gate;
      final pending = c.save(c.proposal!);
      c.invalidateDraft();
      if (action == 'Stop') c.stop();
      if (action == 'dispose') c.dispose();
      if (action == 'write failure') r.failWrites = true;
      expect(store.readBusy, true);
      gate.complete();
      await pending;
      expect(store.readBusy, false);
      expect(c.saved, same(prior));
      expect(store.history(plan.root).raw, prior.encode());
      expect(c.canPreview, false);
      expect(c.canSave, false);
      expect(c.canReviewOriginalCopy, false);
      if (!c.isDisposed) {
        expect(c.error, contains('could not be confirmed'));
        c.dispose();
      }
      closeComparisonFixture(joint, plan);
    });
  }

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
