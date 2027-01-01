// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_joint_commit_edit_controller.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/services/imported_joint_commit_edit_store.dart';
import 'package:asg/services/imported_joint_commit_proposal_store.dart';
import 'package:asg/models/imported_joint_commit_edit_observation.dart';

import 'imported_joint_commit_edit_wire_test.dart' show jointEditReceipt;
import 'imported_joint_commit_edit_store_test.dart'
    show jointEditFixture, JointEditHost, activeJointEdit, closeEditFixture;
import 'imported_joint_commit_copy_recheck_controller_test.dart'
    show JointRecheckHost;

class _DelayedPicker implements FolderPicker {
  final result = Completer<String?>();
  @override
  bool get supported => true;
  @override
  Future<String?> pick() => result.future;
}

void main() {
  test('queued destination reversal prevents edit admission', () async {
    final (records, joint, plan, parent, copy, store) =
        await jointEditFixture();
    final host = JointEditHost(), reader = JointRecheckHost();
    final c = activeJointEdit(store, parent, host, reader);
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
      await closeEditFixture(joint, plan, parent, copy);
    });
    await c.load();
    await c.review(
      '/proposed',
      readAuthorized: true,
      expectedReview: c.readReview,
    );
    final before = Map.of(records.values);
    void edit() {
      if (!c.busy) return;
      c.removeListener(edit);
      c.invalidateDraft();
      c.invalidateDraft();
    }

    c.addListener(edit);
    await c.prepare(c.draft!);
    expect(host.calls, 0);
    expect(records.values, before);
    expect(c.canPrepare, isFalse);
    expect(store.readBusy, isFalse);
  });

  for (final reading in [true, false]) {
    test(
      'joint edit uncertain cleanup blocks recovery reading=$reading',
      () async {
        final (_, joint, plan, parent, copy, store) = await jointEditFixture();
        final host = JointEditHost(), reader = JointRecheckHost();
        final active = activeJointEdit(store, parent, host, reader);
        addTearDown(() async {
          active.dispose();
          await active.cleanupFuture;
          await closeEditFixture(joint, plan, parent, copy);
        });
        await active.load();
        if (reading) reader.refusal = 'cleanup_uncertain';
        await active.review(
          '/proposed',
          readAuthorized: true,
          expectedReview: active.readReview,
        );
        if (!reading) {
          host.onPrepare = (r) =>
              host.gate = Completer()
                ..complete(jointEditReceipt(r, reason: 'cleanup_uncertain'));
          await active.prepare(active.draft!);
        }
        expect(host.cleanupConfirmed, isTrue);
        expect(reader.cleanupConfirmed, isTrue);
        expect(active.cleanupUncertain, isTrue);
        expect(store.readBusy, isTrue);
        expect(active.canReview, isFalse);
        expect(active.canAcknowledge, isFalse);
        expect(active.error, contains('cleanup is unconfirmed'));
        if (!reading) expect(active.error, contains('destination'));
      },
    );
  }

  for (final reading in [true, false]) {
    test(
      'retained Stop cannot cancel a later joint edit reading=$reading',
      () async {
        final (_, joint, plan, parent, copy, store) = await jointEditFixture();
        final host = JointEditHost(), reader = JointRecheckHost();
        final active = activeJointEdit(store, parent, host, reader);
        addTearDown(() async {
          active.dispose();
          await active.cleanupFuture;
          await closeEditFixture(joint, plan, parent, copy);
        });
        Future<void> review(String destination) => active.review(
          destination,
          readAuthorized: true,
          expectedReview: active.readReview,
        );

        await active.load();
        final firstRead = review('/proposed');
        final oldReviewStop = active.stopAction!;
        await firstRead;
        final firstCopy = active.prepare(active.draft!);
        final oldCopyStop = active.stopAction!;
        await firstCopy;
        expect(active.stopAction, isNull);
        final previous = active.history!.lastPrepared!.request.digest;
        await active.load();

        final entered = Completer<void>();
        final Future<void> pending;
        if (reading) {
          reader.gate = Completer();
          reader.onRead = entered.complete;
          pending = review('/next');
        } else {
          await review('/next');
          host.gate = Completer();
          host.onPrepare = (_) => entered.complete();
          pending = active.prepare(active.draft!);
        }
        await entered.future;
        final current = active.stopAction!;
        try {
          await oldReviewStop();
          await oldCopyStop();
          expect([host.cancels, reader.cancels], [0, 0]);
          expect(active.canStop, isTrue);
          active.invalidateDraft();
          await Future.wait([current(), current()]);
          expect([host.cancels, reader.cancels], [1, 1]);
          expect(active.stopAction, isNull);
          expect(store.acquire, throwsStateError);
        } finally {
          if (reading) {
            reader.gate!.complete(reader.value(reader.received!));
          } else {
            host.gate!.complete(jointEditReceipt(host.received!));
          }
          await pending;
        }
        expect(store.readBusy, isFalse);
        expect(active.canPrepare, isFalse);
        expect(active.history!.needsRecovery, !reading);
        expect(active.history!.lastPrepared!.request.digest, previous);
        if (!reading) expect(active.reported, same(host.last));
        active.dispose();
        await active.cleanupFuture;
        final cancels = [host.cancels, reader.cancels];
        await current();
        expect([host.cancels, reader.cancels], cancels);
      },
    );
  }

  test(
    'restoring a changed journal cannot revive a proposed destination',
    () async {
      final (records, joint, plan, parent, copy, store) =
          await jointEditFixture();
      final host = JointEditHost(), reader = JointRecheckHost();
      final active = activeJointEdit(store, parent, host, reader);
      addTearDown(() async {
        active.dispose();
        await active.cleanupFuture;
        await closeEditFixture(joint, plan, parent, copy);
      });
      await active.load();
      Future<void> review() => active.review(
        '/proposed',
        readAuthorized: true,
        expectedReview: active.readReview,
      );
      await review();
      final old = active.draft!;
      final key = ImportedJointCommitEditStore.key(parent.root);
      final before = Map.of(records.values);
      final saved = records.values[key];
      records.updatesSeen.clear();
      var notifications = 0;
      active.addListener(() => notifications++);
      records.values[key] = 'changed';
      expect(active.stale, isTrue);
      if (saved == null) {
        records.values.remove(key);
      } else {
        records.values[key] = saved;
      }
      expect(active.canPrepare, isFalse);
      expect(notifications, 0);
      await active.prepare(old);
      expect(host.calls, 0);
      expect(store.readBusy, isFalse);
      expect(records.updatesSeen, everyElement(isEmpty));
      expect(records.values, before);
      await review();
      expect(active.canPrepare, isTrue);
      expect(active.draft, isNot(same(old)));
      expect(reader.calls, 2);
    },
  );

  for (final phase in [
    'before read',
    'during read',
    'edit and restore',
    'after review',
  ]) {
    test('destination change withdraws proposed copy ($phase)', () async {
      final (records, joint, plan, parent, copy, store) =
          await jointEditFixture();
      final host = JointEditHost(), reader = JointRecheckHost();
      final active = activeJointEdit(store, parent, host, reader);
      addTearDown(() async {
        active.dispose();
        await active.cleanupFuture;
        await closeEditFixture(joint, plan, parent, copy);
      });
      await active.load();
      final before = Map.of(records.values), history = active.history!;
      records.updatesSeen.clear();
      void queuedEdit() {
        if (!active.reviewing) return;
        active.removeListener(queuedEdit);
        active.invalidateDraft();
        if (phase == 'edit and restore') active.invalidateDraft();
      }

      if (phase == 'before read') {
        active.addListener(queuedEdit);
      } else if (phase != 'after review') {
        reader.onRead = queuedEdit;
      }
      Future<void> review() => active.review(
        '/proposed',
        readAuthorized: true,
        expectedReview: active.readReview,
      );
      await review();
      if (phase == 'after review') {
        final draft = active.draft!;
        active.invalidateDraft();
        await active.prepare(draft);
      }
      expect(active.canPrepare, isFalse);
      expect(reader.calls, phase == 'before read' ? 0 : 1);
      expect(host.calls, 0);
      expect(store.readBusy, isFalse);
      expect(active.history!.recordJson, history.recordJson);
      expect(records.updatesSeen, everyElement(isEmpty));
      expect(records.values, before);

      reader.onRead = null;
      await review();
      expect(active.canPrepare, isTrue);
      await active.prepare(active.draft!);
      expect(host.calls, 1);
      expect(active.history!.lastPrepared!.request.destination, '/proposed');
    });
  }

  for (final change in ['comparison', 'journal', 'listener']) {
    test(
      'a joint edit folder requires the same saved inputs ($change)',
      () async {
        final (records, joint, plan, parent, copy, store) =
            await jointEditFixture();
        final picker = _DelayedPicker(),
            host = JointEditHost(),
            reader = JointRecheckHost();
        final c = ImportedJointCommitEditController(
          root: parent.root,
          parent: parent,
          inspection: store.original!.plans.selection.inspection,
          store: store,
          host: host,
          reader: reader,
          picker: picker,
        );
        addTearDown(() async {
          c.dispose();
          await c.cleanupFuture;
          await closeEditFixture(joint, plan, parent, copy);
        });
        await c.load();
        await c.review(
          '/previous',
          readAuthorized: true,
          expectedReview: c.readReview,
        );
        await c.prepare(c.draft!);
        await c.load();
        await c.review(
          '/typed',
          readAuthorized: true,
          expectedReview: c.readReview,
        );
        final previous = c.history!.lastPrepared!;
        final draft = c.draft!;
        final before = Map.of(records.values);
        final key = change == 'journal'
            ? ImportedJointCommitEditStore.key(c.root)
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
        expect(reader.calls, 2);
        await c.load();
        expect(c.error, isNull);
        expect(await c.pickDestination(), '/picked');
        expect(records.values, before);
      },
    );
  }

  test(
    'a late folder pick cannot replace a typed proposed destination',
    () async {
      final (records, joint, plan, parent, copy, store) =
          await jointEditFixture();
      final picker = _DelayedPicker(), host = JointEditHost();
      final active = ImportedJointCommitEditController(
        root: parent.root,
        parent: parent,
        inspection: store.original!.plans.selection.inspection,
        store: store,
        host: host,
        reader: JointRecheckHost(),
        picker: picker,
      );
      addTearDown(() async {
        active.dispose();
        await active.cleanupFuture;
        await closeEditFixture(joint, plan, parent, copy);
      });
      await active.load();
      await active.review(
        '/proposed',
        readAuthorized: true,
        expectedReview: active.readReview,
      );
      final before = Map.of(records.values);
      final pending = active.pickDestination();
      active.invalidateDraft();
      picker.result.complete('/old-choice');
      expect(await pending, isNull);
      expect(active.canPrepare, isFalse);
      expect(active.canReview, isTrue);
      expect(records.values, before);
      expect(host.calls, 0);
    },
  );

  test(
    'a queued edit preserves Stop, late evidence and the last working copy',
    () async {
      final (_, joint, plan, parent, copy, store) = await jointEditFixture();
      final host = JointEditHost();
      final active = activeJointEdit(store, parent, host, JointRecheckHost());
      addTearDown(() async {
        active.dispose();
        await active.cleanupFuture;
        await closeEditFixture(joint, plan, parent, copy);
      });
      await active.load();
      await active.review(
        '/proposed',
        readAuthorized: true,
        expectedReview: active.readReview,
      );
      await active.prepare(active.draft!);
      final first = active.history!.lastPrepared!;
      await active.load();
      await active.review(
        '/next',
        readAuthorized: true,
        expectedReview: active.readReview,
      );
      final draft = active.draft!;
      final entered = Completer<void>();
      host.onPrepare = (_) => entered.complete();
      host.gate = Completer<ImportedJointCommitEditObservation>();
      final pending = active.prepare(draft);
      await entered.future;
      active.invalidateDraft();
      expect(active.canStop, isTrue);
      await active.stop();
      expect(store.acquire, throwsStateError);
      final late = jointEditReceipt(draft);
      host.gate!.complete(late);
      await pending;
      expect(active.draft, same(draft));
      expect(active.reported, same(late));
      expect(active.canPrepare, isFalse);
      expect(active.history!.needsRecovery, isTrue);
      expect(active.history!.latest!.observation!.requestDigest, draft.digest);
      expect(
        active.history!.lastPrepared!.request.digest,
        first.request.digest,
      );
      expect(
        active.history!.lastPrepared!.observation!.copyPath,
        first.observation!.copyPath,
      );
      expect(store.readBusy, isFalse);
      expect(host.calls, 2);
    },
  );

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
