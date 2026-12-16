// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/saved_linked_source_document_plan_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/saved_linked_source_document_advisory_store.dart';
import 'package:asg/services/saved_linked_source_advisory_store.dart';
import 'package:asg/models/saved_linked_source_document_context.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/controllers/imported_plan_controller.dart';

import 'saved_linked_source_document_advisory_store_test.dart'
    show jointStoreFixture, jointDocumentOwner;
import 'saved_linked_source_advisory_context_test.dart'
    show linkedAdvisoryInspection, linkedAdvisoryContext;
import 'saved_linked_source_advisory_store_test.dart'
    show
        linkedAdvisoryRecords,
        linkedAdvisoryHistory,
        PlainSourceAdvisoryRecords;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;

class PlanOwner implements JointSourceDocumentPlanOwner {
  bool active = true;
  @override
  void requireJointPlanOwnership() {
    if (!active) throw StateError('Original source retired.');
  }
}

class PlanAckRecords extends ProposalRecords {
  bool hold = false;
  final entered = Completer<void>(), resume = Completer<void>();
  void Function()? beforeAuthorize;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    void Function()? authorize,
  }) async {
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: () {
        beforeAuthorize?.call();
        authorize?.call();
      },
    );
    if (hold &&
        updates.keys.any((k) => k.startsWith('studio.importedPlan.v1.'))) {
      entered.complete();
      await resume.future;
    }
  }
}

void main() {
  test('failed commit and held source lease preserve last draft and release ownership', () async {
    final (r, _, _, selection) = await jointStoreFixture();
    final s = SavedLinkedSourceDocumentPlanStore(selection: selection)
      ..bindOwner(PlanOwner());
    final c = ImportedPlanController(
      selection.context.root,
      s,
      inspection: linkedAdvisoryInspection(),
    );
    await c.load();
    await c.saveDraft('Working');
    final previous = c.plan;
    final before = r.values[ImportedPlanStore.key(c.root)];
    final source = ImportedLinkedCommitSourceStore(r), lease = sourceLease(r);
    await c.decide(true);
    expect(c.approved, false);
    expect(c.plan, same(previous));
    expect(r.values[ImportedPlanStore.key(c.root)], before);
    source.release(lease);
    r.failWrites = true;
    await c.saveDraft('Fails');
    expect(c.plan, same(previous));
    expect(r.values[ImportedPlanStore.key(c.root)], before);
    r.failWrites = false;
    final available = sourceLease(r);
    source.release(available);
    await c.saveDraft('Recovered');
    expect(c.current, true);
    c.dispose();
  });
  test(
    'malformed saved plan refuses load without erasing historical records',
    () async {
      final (r, _, _, selection) = await jointStoreFixture();
      r.values[ImportedPlanStore.key(selection.context.root)] = '{broken';
      final s = SavedLinkedSourceDocumentPlanStore(selection: selection)
        ..bindOwner(PlanOwner());
      final c = ImportedPlanController(
        selection.context.root,
        s,
        inspection: linkedAdvisoryInspection(),
      );
      await c.load();
      expect(c.error, isNotNull);
      expect(c.current, false);
      await c.saveDraft('Do not overwrite');
      expect(r.values[ImportedPlanStore.key(c.root)], '{broken');
      c.dispose();
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  test('unbound and rebound owner fail closed; immutable context survives withdrawal', () async {
    final (_, docs, _, selection) = await jointStoreFixture();
    final s = SavedLinkedSourceDocumentPlanStore(selection: selection);
    expect(() => s.context(linkedAdvisoryInspection()), throwsStateError);
    final owner = PlanOwner();
    s.bindOwner(owner);
    expect(() => s.bindOwner(owner), throwsStateError);
    owner.active = false;
    expect(s.capturedContext, same(selection.context));
    expect(() => s.load(selection.context.root), throwsStateError);
    docs.dispose();
  });
  test(
    'draft then exact approve; competing same-context bytes invalidate',
    () async {
      final (r, _, _, selection) = await jointStoreFixture();
      final s = SavedLinkedSourceDocumentPlanStore(selection: selection)
        ..bindOwner(PlanOwner());
      final c = ImportedPlanController(
        selection.context.root,
        s,
        inspection: linkedAdvisoryInspection(),
      );
      await c.load();
      await c.decide(true);
      expect(c.approved, false);
      await c.saveDraft('Exact joint plan');
      expect(c.current, true);
      await c.decide(true);
      expect(c.approved, true);
      expect(c.canReviewCommittedProposal, false);
      expect(c.canReviewLinkedProposal, false);
      final raw = r.values[ImportedPlanStore.key(c.root)]!;
      r.values[ImportedPlanStore.key(c.root)] = '$raw ';
      expect(c.current, false);
      expect(c.approved, false);
      await c.saveDraft('Replacement');
      expect(c.error, isNotNull);
      expect(r.values[ImportedPlanStore.key(c.root)], '$raw ');
      c.dispose();
    },
  );
  for (final key in [
    'source',
    'runtime',
    'public',
    'folders',
    'requirements',
    'documents',
    'owner',
  ]) {
    test(
      '$key change refuses draft and approval preserving prior plan',
      () async {
        final (r, docs, _, selection) = await jointStoreFixture(
          withPublic: true,
        );
        final owner = PlanOwner(),
            s = SavedLinkedSourceDocumentPlanStore(selection: selection);
        s.bindOwner(owner);
        final c = ImportedPlanController(
          selection.context.root,
          s,
          inspection: linkedAdvisoryInspection(),
        );
        await c.load();
        await c.saveDraft('Previous');
        final previous = r.values[ImportedPlanStore.key(c.root)];
        switch (key) {
          case 'source':
            r.values[ImportedLinkedCommitSourceStore.key(c.root)] = 'changed';
          case 'runtime':
            r.values[ImportedLinkedCommitSourceStore.runtimeKey] = 'changed';
          case 'public':
            r.values[PublicGitRefSelectionStore.key(c.root)] = 'changed';
          case 'folders':
            r.values[InspectedFolderStore.key] = '[]';
          case 'requirements':
            r.values[RequirementsStore.key(
                  InspectedFolderStore.workspaceId(c.root),
                )] =
                'changed';
          case 'documents':
            docs.dispose();
          case 'owner':
            owner.active = false;
        }
        expect(c.current, false);
        await c.decide(true);
        await c.saveDraft('New');
        expect(c.approved, false);
        expect(r.values[ImportedPlanStore.key(c.root)], previous);
        c.dispose();
      },
    );
  }
  test(
    'original document withdrawal in atomic authorize refuses publication',
    () async {
      final r = PlanAckRecords()
        ..values.addAll((await linkedAdvisoryRecords()).values);
      final (_, docs, _, selection) = await jointStoreFixture(seed: r);
      final s = SavedLinkedSourceDocumentPlanStore(selection: selection)
        ..bindOwner(PlanOwner());
      final c = ImportedPlanController(
        selection.context.root,
        s,
        inspection: linkedAdvisoryInspection(),
      );
      await c.load();
      await c.saveDraft('Before');
      final before = r.values[ImportedPlanStore.key(c.root)];
      r.beforeAuthorize = docs.dispose;
      await c.decide(true);
      expect(c.approved, false);
      expect(r.values[ImportedPlanStore.key(c.root)], before);
      final source = ImportedLinkedCommitSourceStore(r), lease = sourceLease(r);
      source.release(lease);
      c.dispose();
    },
  );
  for (final cause in ['documents', 'source', 'controller', 'plan']) {
    test(
      'postpublication ACK $cause withdrawal retains durable bytes but not current UI',
      () async {
        final r = PlanAckRecords()
          ..values.addAll((await linkedAdvisoryRecords()).values);
        final (_, docs, _, selection) = await jointStoreFixture(seed: r);
        final owner = PlanOwner(),
            s = SavedLinkedSourceDocumentPlanStore(selection: selection);
        s.bindOwner(owner);
        final c = ImportedPlanController(
          selection.context.root,
          s,
          inspection: linkedAdvisoryInspection(),
        );
        await c.load();
        await c.saveDraft('Last working');
        final previous = c.plan;
        r.hold = true;
        final pending = c.decide(true);
        await r.entered.future;
        expect(() => sourceLease(r), throwsStateError);
        final published = r.values[ImportedPlanStore.key(c.root)];
        switch (cause) {
          case 'documents':
            docs.dispose();
          case 'source':
            owner.active = false;
          case 'controller':
            c.dispose();
          case 'plan':
            r.values[ImportedPlanStore.key(c.root)] = '$published ';
        }
        r.resume.complete();
        await pending;
        expect(c.plan, same(previous));
        expect(c.approved, false);
        expect(c.current, false);
        expect(
          r.values[ImportedPlanStore.key(c.root)],
          cause == 'plan' ? '$published ' : published,
        );
        final source = ImportedLinkedCommitSourceStore(r),
            lease = sourceLease(r);
        source.release(lease);
        c.dispose();
      },
    );
  }
  test('joint selection prerequisite refuses nonconditional backend before plan construction', () async {
    final (r, docs, _, selection) = await jointStoreFixture();
    final plain = PlainSourceAdvisoryRecords(r);
    expect(plain, isNot(isA<ConditionalRecordStorage>()));
    // Constructor itself refuses the unsupported backend before plan dispatch.
    expect(
      () => SavedLinkedSourceDocumentAdvisoryStore(
        source: SavedLinkedSourceAdvisoryStore(
          plain,
          context: selection.context.source,
          historyRaw: selection.source.historyRaw,
        ),
        documents: selection.documents,
        context: selection.context,
        inspection: linkedAdvisoryInspection(),
      ),
      throwsStateError,
    );
    docs.dispose();
    expect(
      () =>
          selection.documents.requireCurrent(linkedAdvisoryInspection(), plain),
      throwsStateError,
    );
  });
  test('real database cold reopen preserves historical plan but no owner authority', () async {
    final dir = await Directory.systemTemp.createTemp('asg-joint-plan-');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase('${dir.path}/records.db');
    try {
      var records = await StudioDatabase.migrate(db, prefs);
      final seed = await linkedAdvisoryRecords();
      // The original captured fixture runtime is established by this helper.
      final (_, _, _, fixture) = await jointStoreFixture(seed: seed);
      for (final entry in seed.values.entries) {
        await records.setString(entry.key, entry.value);
      }
      final (docs, _) = await jointDocumentOwner(records);
      final capture = docs.captureAdvisory(linkedAdvisoryInspection());
      final context = SavedLinkedSourceDocumentContext(
        source: linkedAdvisoryContext(),
        documents: capture.context,
        inspection: linkedAdvisoryInspection(),
        requirements: RequirementsBoard(),
      );
      final selection = SavedLinkedSourceDocumentAdvisoryStore(
        source: SavedLinkedSourceAdvisoryStore(
          records,
          context: context.source,
          historyRaw: linkedAdvisoryHistory(),
        ),
        documents: capture,
        context: context,
        inspection: linkedAdvisoryInspection(),
      );
      final s = SavedLinkedSourceDocumentPlanStore(selection: selection)
        ..bindOwner(PlanOwner());
      final draft = await s.save(
        linkedAdvisoryInspection(),
        null,
        'Historical plan',
        approved: false,
      );
      final approved = await s.save(
        linkedAdvisoryInspection(),
        draft,
        draft.text,
        approved: true,
      );
      final raw = jsonEncode(approved.toJson());
      docs.dispose();
      expect(() => s.context(linkedAdvisoryInspection()), throwsStateError);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${dir.path}/records.db');
      records = await StudioDatabase.migrate(db, prefs);
      expect(records.getString(ImportedPlanStore.key(context.root)), raw);
      expect(
        ImportedPlanStore(records).load(context.root)!.context,
        context.recordJson,
      );
      expect(
        ImportedPlanStore(records).context(linkedAdvisoryInspection()),
        isNot(context.recordJson),
      );
      expect(fixture.context.source.commit, context.source.commit);
    } finally {
      await db.close();
      await dir.delete(recursive: true);
    }
  });
}

Object sourceLease(RecordStorage r) =>
    ImportedLinkedCommitSourceStore(r).acquire();
