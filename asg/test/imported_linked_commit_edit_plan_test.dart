// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_edit_controller.dart';
import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/imported_linked_commit_edit_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_copy_controller_test.dart'
    show DeferredCopyPicker;
import 'imported_linked_commit_copy_recheck_controller_test.dart'
    show LinkedRecheckHost;
import 'imported_linked_commit_edit_controller_test.dart'
    show LinkedEditHost, HeldLinkedEditStore, heldLinkedEdit, linkedReview;
import 'imported_linked_commit_edit_store_test.dart' show readyOriginalCopy;
import 'saved_dart_observation_native_test.dart' show nativeRows;

enum _PlanChange {
  withdrawn,
  reapproved,
  withdrawnDuringConfirmation,
  withdrawnDuringPick,
  reapprovedDuringPick,
  unchangedDuringPick,
  unseenWithdrawal,
  unchanged,
}

void main() {
  for (final change in _PlanChange.values) {
    testWidgets('proposed copy review with ${change.name} Plan', (t) async {
      final pick =
          change == _PlanChange.withdrawnDuringPick ||
          change == _PlanChange.reapprovedDuringPick ||
          change == _PlanChange.unchangedDuringPick;
      final withdraw =
          change != _PlanChange.unchanged &&
          change != _PlanChange.unchangedDuringPick;
      final approve =
          change == _PlanChange.reapproved ||
          change == _PlanChange.reapprovedDuringPick;
      final picker = DeferredCopyPicker();
      final openDialog = change == _PlanChange.withdrawnDuringConfirmation;
      final observed = change != _PlanChange.unseenWithdrawal;
      await t.binding.setSurfaceSize(const Size(1300, 2600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      const root = '/project';
      final key = ImportedPlanStore.key(root);
      final source = ImportedLinkedCommitSourceStore.key(root);
      final inspection = planningInspection();
      final reader = LinkedRecheckHost(), host = LinkedEditHost();
      late ImportedLinkedCommitEditController owner;
      late ImportedPlanController peerPlan, siblingPlan;
      late StudioDatabase peer, session;
      late Database db;
      late Map<String, String> before, after;
      await t.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('linked-ui-plan-');
        addTearDown(() => dir.delete(recursive: true));
        db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
        addTearDown(db.close);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        peer = await StudioDatabase.migrate(db, prefs);
        final fixture = await readyOriginalCopy();
        final prior = heldLinkedEdit(
          fixture.records,
          LinkedEditHost(),
          LinkedRecheckHost(),
          HeldLinkedEditStore(fixture.records),
        );
        try {
          await prior.load();
          await linkedReview(prior);
          await prior.prepare(prior.draft!);
          expect(prior.history!.lastPrepared, isNotNull, reason: prior.error);
        } finally {
          prior.dispose();
          await prior.cleanupFuture;
        }
        for (final row in fixture.records.values.entries) {
          await peer.setString(row.key, row.value);
        }
        session = await StudioDatabase.migrate(db, prefs);
        before = await nativeRows(db);
        ImportedPlanController open(StudioDatabase records) {
          final plan = ImportedPlanController(
            root,
            ImportedPlanStore(records, capturedLinkedCommit: fixture.context),
            inspection: inspection,
          );
          addTearDown(plan.dispose);
          return plan;
        }

        peerPlan = open(peer);
        siblingPlan = open(session);
        await peerPlan.load();
        expect(peerPlan.approved, isTrue);
        owner = ImportedLinkedCommitEditController(
          root: root,
          inspection: inspection,
          store: ImportedLinkedCommitEditStore(session),
          reader: reader,
          picker: picker,
          host: host,
          expectedCopyDigest: ImportedLinkedCommitCopyStore(session)
              .history(root)
              .record
              .digest,
        );
      });
      Future<void> settle() async {
        await t.pump();
        for (int n = 0; n < 450 && owner.busy; n++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await t.pump(const Duration(milliseconds: 16));
        }
        expect(owner.busy, isFalse);
        await t.pumpAndSettle();
      }

      final comparisons = <String>[];
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitEditScreen(
            controller: owner,
            onCompare: (record, id) => comparisons.add(id),
          ),
        ),
      );
      await settle();
      expect(owner.canReview, isTrue, reason: owner.error);
      final field = find.byType(TextField);
      final review = find.widgetWithText(FilledButton, 'Review proposed copy');
      final dialog = find.text('Read the complete original copy?');
      Future<void> type(String destination) async {
        await t.enterText(field, destination);
        await t.pumpAndSettle();
        await t.ensureVisible(review);
        await t.pumpAndSettle();
      }

      await type('/earlier-choice');
      final revision = owner.operationRevision;
      final queued = t.widget<FilledButton>(review).onPressed!;
      if (pick) {
        await t.tap(find.text('Choose folder'));
        await t.pump();
        expect(owner.busy, isTrue);
      } else if (openDialog) {
        await t.tap(review);
        await t.pumpAndSettle();
        expect(dialog, findsOneWidget);
      }

      // The proposed copy stays open. A sibling Plan view can refresh this
      // session's cached inputs separately from the peer's durable write.
      await t.runAsync(() async {
        final prior = peerPlan.plan!;
        if (withdraw) {
          await peerPlan.decide(false);
          expect(peerPlan.error, isNull);
          if (approve) {
            await siblingPlan.load();
            expect(siblingPlan.approved, isFalse);
            await peerPlan.decide(true);
          }
        }
        if (observed) {
          await siblingPlan.load();
          expect(siblingPlan.approved, approve || !withdraw);
          expect(siblingPlan.plan!.text, prior.text);
          expect(siblingPlan.plan!.recordedAt != prior.recordedAt, withdraw);
        }
        expect(
          session.getString(key),
          observed ? peer.getString(key) : before[key],
        );
        expect(session.getString(source), before[source]);
        after = await nativeRows(db);
        expect(after, {...before, key: peer.getString(key)!});
      });

      if (pick) {
        picker.gate.complete('/picked');
        await settle();
        expect([reader.calls, host.calls], [0, 0]);
        expect(owner.draft, isNull);
        await t.runAsync(() async => expect(await nativeRows(db), after));
        expect(
          t.widget<TextField>(field).controller!.text,
          withdraw ? '/earlier-choice' : '/picked',
        );
      } else if (openDialog) {
        await t.tap(find.text('Read original copy'));
        await settle();
        expect(dialog, findsNothing);
        expect(
          owner.operationRevision,
          revision,
          reason: 'Do not start a stale review.',
        );
      } else if (withdraw && observed) {
        queued();
        await t.pumpAndSettle();
        expect(dialog, findsNothing);
      }

      // Editing the destination forces a fresh render and a fresh tap.
      await type('/proposal-output');
      expect(
        t.widget<FilledButton>(review).onPressed != null,
        !(withdraw && observed),
      );
      await t.tap(review);
      await t.pumpAndSettle();
      if (withdraw && observed) {
        expect(dialog, findsNothing);
        expect(owner.currentProposal, isNull);
        expect(owner.error, contains('Reload'));
      } else {
        expect(dialog, findsOneWidget);
        await t.tap(find.text('Read original copy'));
        await settle();
      }
      if (withdraw) {
        // Even without a sibling refresh the transaction must refuse the
        // read before dispatch. Reload remains available in either case.
        expect(owner.error, isNotNull);
        expect(owner.draft, isNull);
        expect(owner.canPrepare, isFalse);
        final reload = find.text('Reload proposal inputs and history');
        await t.ensureVisible(reload);
        await t.pumpAndSettle();
        final previous = owner.operationRevision;
        await t.tap(reload);
        await settle();
        expect(owner.operationRevision, greaterThan(previous));
        expect(owner.canReview, isFalse);
        expect(t.widget<TextField>(field).controller!.text, '/proposal-output');
      } else {
        expect(owner.canPrepare, isTrue, reason: owner.error);
        expect(owner.draft!.destination, '/proposal-output');
      }
      final compare = find.text('Compare saved linked proposed copy');
      await t.ensureVisible(compare);
      await t.pumpAndSettle();
      await t.tap(compare);
      await t.pumpAndSettle();
      expect(comparisons, [owner.history!.lastPrepared!.request.attemptId]);
      expect([reader.calls, host.calls], [withdraw ? 0 : 1, 0]);
      await t.runAsync(() async {
        expect(await nativeRows(db), after);
      });
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() async {
        await owner.cleanupFuture;
      });
    });
  }
}
