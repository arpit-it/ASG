// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_joint_commit_copy_controller.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/models/imported_joint_commit_copy_observation.dart';

import 'imported_joint_commit_copy_store_test.dart'
    show jointCopyFixture, JointCopyHost, activeJointCopy, closeJointCopy;

class _DelayedPicker implements FolderPicker {
  final result = Completer<String?>();
  @override
  bool get supported => true;
  @override
  Future<String?> pick() => result.future;
}

void main() {
  for (final witness in ['stale', 'canPrepare']) {
    test(
      'restoring a changed journal cannot revive an original destination ($witness)',
      () async {
        final (records, joint, plan, parent, store) = await jointCopyFixture();
        final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
        addTearDown(() async {
          c.dispose();
          await c.cleanupFuture;
          closeJointCopy(joint, plan, parent);
        });
        await c.load();
        if (witness == 'canPrepare') {
          await c.review('/previous');
          await c.prepare(c.draft!);
          await c.load();
          expect(c.history!.lastPrepared, isNotNull);
        }
        await c.review('/output');
        final old = c.draft!, calls = host.calls;
        final key = ImportedJointCommitCopyStore.key(parent.root);
        final before = Map.of(records.values), saved = records.values[key];
        records.updatesSeen.clear();
        var notifications = 0;
        c.addListener(() => notifications++);
        records.values[key] = 'changed';
        if (witness == 'stale') {
          expect(c.stale, isTrue);
        } else {
          expect(c.canPrepare, isFalse);
        }
        if (saved == null) {
          records.values.remove(key);
        } else {
          records.values[key] = saved;
        }
        expect(c.canPrepare, isFalse);
        expect(notifications, 0);
        await c.prepare(old);
        expect(host.calls, calls);
        expect(store.readBusy, isFalse);
        expect(records.updatesSeen, isEmpty);
        expect(records.values, before);

        await c.review('/output');
        expect(c.draft, isNot(same(old)));
        await c.prepare(old);
        expect(c.canPrepare, isTrue);
        expect(host.calls, calls);
        expect(records.updatesSeen, everyElement(isEmpty));
      },
    );
  }

  for (final edits in [1, 2]) {
    test(
      'a pending review cannot publish after destination edits (count $edits)',
      () async {
        final (records, joint, plan, parent, store) = await jointCopyFixture();
        final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
        addTearDown(() async {
          c.dispose();
          await c.cleanupFuture;
          closeJointCopy(joint, plan, parent);
        });
        await c.load();
        final before = Map.of(records.values);
        records.updatesSeen.clear();
        records.gate = Completer<void>();
        final pending = c.review('/output');
        for (var i = 0; i < edits; i++) {
          c.invalidateDraft();
        }
        expect(c.busy, isTrue);
        expect(store.acquire, throwsStateError);
        records.gate!.complete();
        await pending;
        expect(c.canPrepare, isFalse);
        expect(c.draft, isNull);
        expect(store.readBusy, isFalse);
        expect(host.calls, 0);
        expect(records.updatesSeen, everyElement(isEmpty));
        expect(records.values, before);

        await c.review('/output');
        expect(c.canPrepare, isTrue);
        expect(host.calls, 0);
        await c.prepare(c.draft!);
        expect(host.calls, 1);
        expect(c.history!.lastPrepared!.request.destination, '/output');
      },
    );
  }

  test(
    'a late folder choice cannot replace a newer typed destination',
    () async {
      final (records, joint, plan, parent, store) = await jointCopyFixture();
      final picker = _DelayedPicker(), host = JointCopyHost();
      final c = ImportedJointCommitCopyController(
        root: parent.root,
        parent: parent,
        inspection: store.original!.plans.selection.inspection,
        store: store,
        host: host,
        picker: picker,
      );
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
        closeJointCopy(joint, plan, parent);
      });
      await c.load();
      await c.review('/output');
      final before = Map.of(records.values);
      final picked = c.pickDestination();
      c.invalidateDraft();
      picker.result.complete('/old-choice');
      expect(await picked, isNull);
      expect(c.canPrepare, isFalse);
      expect(c.canReview, isTrue);
      expect(host.calls, 0);
      expect(records.values, before);
    },
  );

  test(
    'Stop owns cleanup while source lease excludes a replacement worker',
    () async {
      final (_, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost();
      final c = activeJointCopy(store, parent, host);
      await c.load();
      await c.review('/output');
      await c.prepare(c.draft!);
      final original = c.history!.lastPrepared!;
      await c.load();
      await c.review('/other-output');
      host.gate = Completer<ImportedJointCommitCopyObservation>();
      final entered = Completer<void>();
      host.onPrepare = (_) => entered.complete();
      final pending = c.prepare(c.draft!);
      await entered.future;
      c.invalidateDraft();
      expect(c.canStop, isTrue);
      expect(() => store.acquire(), throwsStateError);
      await c.stop();
      await pending;
      expect(host.calls, 2);
      expect(c.history!.lastPrepared!.request.digest, original.request.digest);
      expect(
        c.history!.lastPrepared!.observation!.copyPath,
        original.observation!.copyPath,
      );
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
