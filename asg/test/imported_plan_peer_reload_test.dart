// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_proposal_controller.dart';
import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/models/imported_plan.dart';
import 'package:asg/services/advisory_plan_draft_store.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'advisory_plan_draft_store_test.dart' show DraftRecords, draftFixture;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_proposal_test.dart' show contextWithText;
import 'saved_dart_observation_native_test.dart' show nativeRows;

class _PausedSource extends DraftRecords
    implements LinkedCommitSourceHistoryStorage {
  final requested = Completer<(String, bool)>();
  final resume = Completer<void>();

  @override
  Future<void> refreshLinkedCommitSource(
    String root, {
    required bool includePlan,
  }) {
    requested.complete((root, includePlan));
    return resume.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = draftFixture();
  final inspection = planningInspection();
  final context = contextWithText('void main() {}\n');
  final key = ImportedPlanStore.key(inspection.root);
  final slot = StoreRef<String, String>('records').record(key);
  late Database db;
  late StudioDatabase reader, writer;
  late ImportedPlanController plan;

  Future<ImportedPlanController> openPlan(StudioDatabase records) async {
    final controller = ImportedPlanController(
      inspection.root,
      ImportedPlanStore(records, capturedLinkedCommit: context),
      inspection: inspection,
    );
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.error, isNull);
    return controller;
  }

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('asg-plan-reload-');
    addTearDown(() => temp.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = await databaseFactoryIo.openDatabase('${temp.path}/records.db');
    addTearDown(db.close);
    writer = await StudioDatabase.migrate(db, prefs);
    for (final entry in fixture.records.values.entries) {
      await writer.setString(entry.key, entry.value);
    }
    // Independent session snapshots share one durable transaction boundary.
    reader = await StudioDatabase.migrate(db, prefs);
    plan = await openPlan(reader);
    expect(plan.approved, isTrue);
    expect(plan.canReviewLinkedProposal, isTrue);
  });

  Future<ImportedPlan> saveDraft(StudioDatabase records) async {
    final store = AdvisoryPlanDraftStore(records);
    final before = await nativeRows(db);
    final selection = await store.prepare(inspection, fixture.answer, () {});
    expect(selection.previous!.approved, isTrue);
    expect(await nativeRows(db), before);
    final saved = await store.save(selection, () {});
    expect(saved.approved, isFalse);
    expect(await nativeRows(db), {...before, key: jsonEncode(saved.toJson())});
    return saved;
  }

  void expectDraft(ImportedPlanController owner, ImportedPlan saved) {
    expect(owner.error, isNull);
    expect(owner.approved, isFalse);
    expect(owner.canReviewLinkedProposal, isFalse);
    expect(owner.current, isTrue);
    expect(owner.plan!.toJson(), saved.toJson());
  }

  final originalKey = ImportedLinkedCommitSourceStore.key(inspection.root);
  final original = StoreRef<String, String>('records').record(originalKey);
  for (final change in ['replacement', 'deletion', 'corruption']) {
    test(
      'linked plan reload rejects peer original $change and recovers on repair',
      () async {
        final approved = plan.plan!;
        final initial = reader.getString(originalKey)!;
        switch (change) {
          case 'replacement':
            final newer = draftFixture(
              sourceText: 'void main() { /* newer */ }\n',
            );
            await writer.setString(
              originalKey,
              newer.records.values[originalKey]!,
            );
          case 'deletion':
            await original.delete(db);
          case 'corruption':
            await original.put(db, '{');
        }
        final changed = await nativeRows(db);
        expect(changed[originalKey], isNot(initial));
        expect(reader.getString(originalKey), initial);
        await plan.load();
        expect(plan.approved, isFalse);
        expect(plan.canReviewLinkedProposal, isFalse);
        expect(plan.current, isFalse);
        expect(plan.error, isNotNull);
        expect(plan.plan, same(approved));
        expect(await nativeRows(db), changed);

        await writer.setString(originalKey, initial);
        expect(plan.approved, isFalse);
        await plan.load();
        expect(plan.error, isNull);
        expect(plan.plan!.toJson(), approved.toJson());
        expect(plan.approved, isTrue);
        expect(plan.canReviewLinkedProposal, isTrue);
        expect(await nativeRows(db), {...changed, originalKey: initial});
      },
    );
  }

  test(
    'refreshing the original alone never refreshes a plan or another root',
    () async {
      final source = ImportedLinkedCommitSourceStore(reader);
      final before = reader.getString(key);
      await saveDraft(writer);
      await original.delete(db);
      final after = await nativeRows(db);
      await source.refresh('/another');
      expect(reader.getString(originalKey), isNotNull);
      await source.refresh(inspection.root);
      expect(reader.getString(originalKey), isNull);
      expect(reader.getString(key), before);
      expect(await nativeRows(db), after);
    },
  );

  test(
    'unlinked review and Plan-only refresh leave saved originals alone',
    () async {
      await original.delete(db);
      final after = await nativeRows(db);
      await ImportedPlanStore(reader).refreshForReview(inspection.root);
      await plan.store.refresh(inspection.root);
      expect(
        reader.getString(originalKey),
        fixture.records.values[originalKey],
      );
      expect(await nativeRows(db), after);
    },
  );

  test('disposal retires a pending linked review before a late read', () async {
    final records = _PausedSource()..values.addAll(fixture.records.values);
    final owner = ImportedPlanController(
      inspection.root,
      ImportedPlanStore(records, capturedLinkedCommit: context),
      inspection: inspection,
    );
    addTearDown(owner.dispose);
    var notifications = 0;
    owner.addListener(() => notifications++);
    final load = owner.load();
    expect(await records.requested.future, (inspection.root, true));
    expect(owner.busy, isTrue);
    expect(owner.approved, isFalse);
    expect(notifications, 1);
    owner.dispose();
    records.resume.complete();
    await load;
    expect(notifications, 1);
    expect(owner.plan, isNull);
    expect(owner.canReviewLinkedProposal, isFalse);
    expect(records.values, fixture.records.values);
  });

  test('refresh rejects unrelated records without replacing them', () async {
    final before = await nativeRows(db);
    await expectLater(
      reader.refreshImportedPlan('studio.localModel.v1'),
      throwsArgumentError,
    );
    expect(await nativeRows(db), before);
    expect(plan.approved, isTrue);
  });

  test(
    'reload replaces approved plan with the exact unapproved peer draft',
    () async {
      final saved = await saveDraft(writer);
      final after = await nativeRows(db);
      await plan.load();
      expectDraft(plan, saved);
      expect(await nativeRows(db), after);
    },
  );

  test(
    'new plan window reads a peer draft despite an older session snapshot',
    () async {
      final saved = await saveDraft(writer);
      final after = await nativeRows(db);
      expectDraft(await openPlan(reader), saved);
      expect(await nativeRows(db), after);
    },
  );

  test(
    'same-session replacement immediately invalidates the previous approval',
    () async {
      final saved = await saveDraft(reader);
      expect(plan.current, isFalse);
      expect(plan.approved, isFalse);
      expect(plan.canReviewLinkedProposal, isFalse);
      await plan.load();
      expectDraft(plan, saved);
    },
  );

  test(
    'a fresh draft review shows the peer draft as the previous plan',
    () async {
      final saved = await saveDraft(writer);
      final after = await nativeRows(db);
      final drafts = AdvisoryPlanDraftStore(reader);
      final fresh = await drafts.prepare(inspection, fixture.answer, () {});
      expect(fresh.previous!.approved, isFalse);
      expect(fresh.previous!.toJson(), saved.toJson());
      expect(fresh.previousPlanRaw, after[key]);
      expect(plan.canReviewLinkedProposal, isFalse);
      expect(await nativeRows(db), after);
    },
  );

  test(
    'a draft selection made before the peer change cannot overwrite it',
    () async {
      final drafts = AdvisoryPlanDraftStore(reader);
      final stale = await drafts.prepare(inspection, fixture.answer, () {});
      await saveDraft(writer);
      final after = await nativeRows(db);
      await expectLater(drafts.save(stale, () {}), throwsStateError);
      expect(await nativeRows(db), after);
    },
  );

  for (final approve in [true, false]) {
    test(
      'stale ${approve ? 'approval' : 'draft save'} preserves the peer draft and blocks proposal review',
      () async {
        await saveDraft(writer);
        final after = await nativeRows(db);
        if (approve) {
          await plan.decide(true);
        } else {
          await plan.saveDraft('Replace the local draft');
        }
        expect(plan.error, isNotNull);
        expect(plan.approved, isFalse);
        expect(plan.canReviewLinkedProposal, isFalse);
        expect(await nativeRows(db), after);
      },
    );
  }

  test(
    'opening a retained proposal action cannot bypass the peer draft',
    () async {
      final review = ImportedLinkedCommitProposalController(
        inspection: inspection,
        context: context,
        store: ImportedLinkedCommitProposalStore(reader),
      );
      addTearDown(review.dispose);
      await saveDraft(writer);
      final after = await nativeRows(db);
      await review.load();
      expect(review.canPreview, isFalse);
      expect(review.canSave, isFalse);
      expect(await nativeRows(db), after);
    },
  );

  for (final corrupt in [true, false]) {
    test(
      'reload revokes approval for a ${corrupt ? 'corrupt' : 'deleted'} plan and recovers on repair',
      () async {
        final saved = await saveDraft(writer);
        final after = await nativeRows(db);
        if (corrupt) {
          await slot.put(db, 'unreadable plan');
        } else {
          await slot.delete(db);
        }
        final changed = await nativeRows(db);
        await plan.load();
        expect(plan.approved, isFalse);
        expect(plan.canReviewLinkedProposal, isFalse);
        if (corrupt) {
          expect(plan.error, isNotNull);
        } else {
          expect(plan.error, isNull);
          expect(plan.plan, isNull);
        }
        expect(await nativeRows(db), changed);
        await slot.put(db, after[key]!);
        await plan.load();
        expectDraft(plan, saved);
        expect(await nativeRows(db), after);
      },
    );
  }
}
