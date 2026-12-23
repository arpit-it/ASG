// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter_test/flutter_test.dart';

import 'imported_commit_copy_controller_test.dart' as direct;
import 'imported_linked_commit_copy_controller_test.dart' as linked;
import 'imported_joint_commit_copy_store_test.dart' as joint_copy;

void main() {
  test('direct destination edit after pending write blocks dispatch and retains last prepared copy', () async {
    final r = await direct.copyRecords(), host = direct.CopyHost();
    final c = direct.copyController(r, host);
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
    });
    await c.load();
    await c.review('/output');
    await c.prepare(c.draft!);
    final original = c.history!.lastPrepared!;
    await c.load();
    await c.review('/other-output');
    final request = c.draft!;
    r.afterCopyWrite = (_) {
      r.afterCopyWrite = null;
      c.invalidateDraft();
    };
    await c.prepare(request);
    expect(host.calls, 1);
    expect(c.busy, isFalse);
    await c.load();
    expect(c.history!.latest!.request.digest, request.digest);
    expect(c.history!.needsRecovery, isTrue);
    expect(c.history!.lastPrepared!.request.digest, original.request.digest);
    expect(
      c.history!.lastPrepared!.observation!.copyPath,
      original.observation!.copyPath,
    );
    expect(c.canPrepare, isFalse);
    await c.prepare(request);
    expect(host.calls, 1);
    expect(c.canAcknowledge, isTrue);
  });
  test('linked destination edit after pending write blocks dispatch and retains last prepared copy', () async {
    final r = await linked.copyRecords(), host = linked.CopyHost();
    final c = linked.copyController(r, host);
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
    });
    await c.load();
    await c.review('/output');
    await c.prepare(c.draft!);
    final original = c.history!.lastPrepared!;
    await c.load();
    await c.review('/other-output');
    final request = c.draft!;
    r.afterCopyWrite = (_) {
      r.afterCopyWrite = null;
      c.invalidateDraft();
    };
    await c.prepare(request);
    expect(host.calls, 1);
    expect(c.busy, isFalse);
    await c.load();
    expect(c.history!.latest!.request.digest, request.digest);
    expect(c.history!.needsRecovery, isTrue);
    expect(c.history!.lastPrepared!.request.digest, original.request.digest);
    expect(
      c.history!.lastPrepared!.observation!.copyPath,
      original.observation!.copyPath,
    );
    expect(c.canPrepare, isFalse);
    await c.prepare(request);
    expect(host.calls, 1);
    expect(c.canAcknowledge, isTrue);
  });
  test('joint destination edit after pending write blocks dispatch and retains last prepared copy', () async {
    final (r, joint, plan, parent, store) = await joint_copy.jointCopyFixture();
    final host = joint_copy.JointCopyHost(),
        c = joint_copy.activeJointCopy(store, parent, host);
    addTearDown(() => joint_copy.closeJointCopy(joint, plan, parent));
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
    });
    await c.load();
    await c.review('/output');
    await c.prepare(c.draft!);
    final original = c.history!.lastPrepared!;
    await c.load();
    await c.review('/other-output');
    final request = c.draft!;
    r.afterPending = c.invalidateDraft;
    await c.prepare(request);
    expect(host.calls, 1);
    expect(c.busy, isFalse);
    await c.load();
    expect(c.history!.latest!.request.digest, request.digest);
    expect(c.history!.needsRecovery, isTrue);
    expect(c.history!.lastPrepared!.request.digest, original.request.digest);
    expect(
      c.history!.lastPrepared!.observation!.copyPath,
      original.observation!.copyPath,
    );
    expect(c.canPrepare, isFalse);
    await c.prepare(request);
    expect(host.calls, 1);
    expect(c.canAcknowledge, isTrue);
  });
}
