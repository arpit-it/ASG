// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_joint_commit_edit_observation.dart';

import 'imported_joint_commit_edit_store_test.dart'
    show jointEditFixture, JointEditHost, activeJointEdit, closeEditFixture;
import 'imported_joint_commit_copy_recheck_controller_test.dart'
    show JointRecheckHost;

void main() {
  test('original parent retirement consumes proposed-copy consent and preserves shared owner', () async {
    final (_, joint, plan, parent, copy, store) = await jointEditFixture();
    final host = JointEditHost(),
        reader = JointRecheckHost(),
        c = activeJointEdit(store, parent, JointEditHost(), JointRecheckHost());
    c.dispose();
    await c.cleanupFuture;
    final active = activeJointEdit(store, parent, host, reader);
    await active.load();
    await active.review(
      '/proposed',
      readAuthorized: true,
      expectedReview: active.readReview,
    );
    var notices = 0;
    active.addListener(() => notices++);
    parent.dispose();
    expect(notices, greaterThan(0));
    expect(active.canPrepare, false);
    expect(host.calls, 0);
    active.dispose();
    await active.cleanupFuture;
    await closeEditFixture(joint, plan, parent, copy);
  });
  test('Stop cancels owned writer while lease remains exclusive until returned frame settles', () async {
    final (_, joint, plan, parent, copy, store) = await jointEditFixture();
    final host = JointEditHost()
          ..gate = Completer<ImportedJointCommitEditObservation>(),
        reader = JointRecheckHost(),
        c = activeJointEdit(store, parent, JointEditHost(), JointRecheckHost());
    c.dispose();
    await c.cleanupFuture;
    final active = activeJointEdit(store, parent, host, reader);
    await active.load();
    await active.review(
      '/proposed',
      readAuthorized: true,
      expectedReview: active.readReview,
    );
    final entered = Completer<void>();
    host.onPrepare = (_) => entered.complete();
    final pending = active.prepare(active.draft!);
    await entered.future;
    await active.stop();
    expect(host.cancels, greaterThan(0));
    expect(() => store.acquire(), throwsStateError);
    host.gate!.completeError(StateError('owned stopped'));
    await pending;
    expect(active.history!.needsRecovery, true);
    final lease = store.acquire();
    store.release(lease);
    active.dispose();
    await active.cleanupFuture;
    await closeEditFixture(joint, plan, parent, copy);
  });
}
