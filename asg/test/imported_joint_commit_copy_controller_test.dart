// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_joint_commit_copy_controller.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/services/imported_joint_commit_proposal_store.dart';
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

class _DispatchStore extends ImportedJointCommitCopyStore {
  _DispatchStore(ImportedJointCommitCopyStore source)
    : super(source.records, original: source.original);
  bool verified = false;
  void Function()? duringCheck;
  @override
  void requireInputs(Map<String, String?> inputs) {
    super.requireInputs(inputs);
    final callback = duringCheck;
    duringCheck = null;
    callback?.call();
  }

  @override
  Future<void> verify(
    Map<String, String?> inputs,
    void Function() alive, {
    required Object lease,
  }) async {
    await super.verify(inputs, alive, lease: lease);
    verified = true;
  }
}

void main() {
  test(
    'destination reversal during final input check prevents dispatch',
    () async {
      final (_, joint, plan, parent, source) = await jointCopyFixture();
      final store = _DispatchStore(source), host = JointCopyHost();
      final c = activeJointCopy(store, parent, host);
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
        closeJointCopy(joint, plan, parent);
      });
      await c.load();
      await c.review('/copies');
      store.verified = false;

      var edited = false;
      await c.prepare(
        c.draft!,
        stillCurrent: () {
          if (store.verified && !edited) {
            store.duringCheck = () {
              edited = true;
              c.invalidateDraft();
              c.invalidateDraft();
            };
          }
          return true;
        },
      );
      expect(edited, isTrue);
      expect(host.calls, 0);
      expect(c.history!.lastPrepared, isNull);
      expect(c.history!.needsRecovery, isTrue);
      expect(c.canPrepare, isFalse);
      expect(store.readBusy, isFalse);
    },
  );

  for (final input in ['runtime', 'pending record']) {
    test(
      '$input removal during final page check prevents copy dispatch',
      () async {
        final (r, joint, plan, parent, source) = await jointCopyFixture();
        final store = _DispatchStore(source), host = JointCopyHost();
        final c = activeJointCopy(store, parent, host);
        addTearDown(() async {
          c.dispose();
          await c.cleanupFuture;
          closeJointCopy(joint, plan, parent);
        });
        await c.load();
        await c.review('/copies');
        store.verified = false;
        var changed = false;
        await c.prepare(
          c.draft!,
          stillCurrent: () {
            if (store.verified && !changed) {
              changed = true;
              r.values.remove(
                input == 'runtime'
                    ? 'studio.runtimeSetup.v1'
                    : ImportedJointCommitCopyStore.key(c.root),
              );
            }
            return true;
          },
        );
        expect(changed, isTrue);
        expect(host.calls, 0);
        expect(c.history!.lastPrepared, isNull);
        if (input == 'runtime') {
          expect(c.history!.needsRecovery, isTrue);
        } else {
          expect(
            r.values.containsKey(ImportedJointCommitCopyStore.key(c.root)),
            isFalse,
          );
        }
        expect(c.canPrepare, isFalse);
        expect(store.readBusy, isFalse);
      },
    );
  }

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

  for (final change in ['comparison', 'journal', 'listener']) {
    test(
      'a joint copy folder requires the same saved inputs ($change)',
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
        await c.review('/previous');
        await c.prepare(c.draft!);
        await c.load();
        await c.review('/typed');
        final previous = c.history!.lastPrepared!;
        final draft = c.draft!;
        final before = Map.of(records.values);
        final key = change == 'journal'
            ? ImportedJointCommitCopyStore.key(c.root)
            : ImportedJointCommitProposalStore.key(c.root);
        final pending = c.pickDestination();
        expect(c.busy, isTrue);
        void removeSavedInput() {
          records.values.remove(key);
        }

        // A separate local view can refresh the cache without notifying the parent.
        if (change == 'listener') {
          c.addListener(removeSavedInput);
        } else {
          removeSavedInput();
        }
        picker.result.complete('/picked');
        final choice = await pending;
        c.removeListener(removeSavedInput);
        expect(choice, isNull);
        expect(c.error, contains('Reload'));
        expect(records.values, Map.of(before)..remove(key));
        records.values[key] = before[key]!;
        expect(c.draft, same(draft));
        expect(c.canPrepare, isFalse);
        expect(c.history!.lastPrepared, same(previous));
        expect(host.calls, 1);
        await c.load();
        expect(c.error, isNull);
        expect(await c.pickDestination(), '/picked');
        expect(records.values, before);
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

  test('failed joint Stop retains warning after late worker failure', () async {
    final (_, joint, plan, parent, store) = await jointCopyFixture();
    final host = JointCopyHost();
    final c = activeJointCopy(store, parent, host);
    addTearDown(() async {
      host.failCleanup = false;
      c.dispose();
      await c.cleanupFuture;
      closeJointCopy(joint, plan, parent);
    });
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
    host.failCleanup = true;
    try {
      await c.stop();
    } finally {
      host.gate!.completeError(StateError('private worker failure'));
      await pending;
    }
    expect(c.history!.lastPrepared!.request.digest, original.request.digest);
    expect(c.history!.needsRecovery, isTrue);
    expect(c.cleanupUncertain, isTrue);
    expect(store.acquire, throwsStateError);
    expect(c.canReview, isFalse);
    expect(c.canAcknowledge, isFalse);
    expect(c.error, contains('cleanup is unconfirmed'));
    expect(c.error, contains('destination'));
    expect(c.error, isNot(contains('private')));
  });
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
