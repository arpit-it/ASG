// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_joint_commit_copy_observation.dart';

import 'imported_joint_commit_copy_store_test.dart'
    show jointCopyFixture, JointCopyHost, activeJointCopy, closeJointCopy;

void main() {
  test(
    'Stop owns cleanup while source lease excludes a replacement worker',
    () async {
      final (_, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost()
        ..gate = Completer<ImportedJointCommitCopyObservation>();
      final c = activeJointCopy(store, parent, host);
      await c.load();
      await c.review('/output');
      final entered = Completer<void>();
      host.onPrepare = (_) => entered.complete();
      final pending = c.prepare(c.draft!);
      await entered.future;
      expect(() => store.acquire(), throwsStateError);
      await c.stop();
      await pending;
      expect(host.calls, 1);
      expect(host.cancels, greaterThan(0));
      expect(c.history!.needsRecovery, true);
      final lease = store.acquire();
      store.release(lease);
      c.dispose();
      await c.cleanupFuture;
      closeJointCopy(joint, plan, parent);
    },
  );
  test('disposed parent revokes visible review without releasing foreign ownership', () async {
    final (_, joint, plan, parent, store) = await jointCopyFixture();
    final c = activeJointCopy(store, parent, JointCopyHost());
    await c.load();
    await c.review('/output');
    var updates = 0;
    c.addListener(() => updates++);
    parent.dispose();
    expect(updates, greaterThan(0));
    expect(c.canPrepare, false);
    c.dispose();
    await c.cleanupFuture;
    closeJointCopy(joint, plan, parent);
  });
}
