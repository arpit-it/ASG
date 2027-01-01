// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/controllers/imported_workfile_controller.dart';
import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/controllers/imported_linked_commit_proposal_controller.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/imported_workfile_store.dart';
import 'package:asg/services/imported_head_index_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/studio_database.dart';

import 'imported_linked_index_flow_test.dart' show LinkedHost;
import 'imported_linked_workfile_flow_test.dart' show LinkedWorkfileHost;
import 'imported_linked_head_index_flow_test.dart' show LinkedHeadHost;
import 'imported_linked_commit_source_controller_test.dart'
    show SourceHost, closeSource;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_proposal_record_test.dart'
    show linkedPreviewRecord;
import 'imported_linked_commit_proposal_test.dart' show contextWithText;
import 'saved_dart_observation_native_test.dart' show nativeRows;

import 'package:asg/services/advisory_plan_draft_store.dart';

import 'advisory_plan_draft_store_test.dart' show draftFixture;
import 'imported_plan_test.dart' show PausedPlanRead;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('comparison refresh supports a Plan-only storage adapter', () async {
    final records = PausedPlanRead();
    await ImportedLinkedCommitProposalStore(records).refreshPlan('/project');
    expect(records.reads, 1);
  });

  test(
    'comparison reload recovers a repaired original without reviving a preview',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'asg-proposal-repair-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final db = await databaseFactoryIo.openDatabase('${temp.path}/app.db');
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final writer = await StudioDatabase.migrate(db, prefs);
      for (final entry in draftFixture().records.values.entries) {
        await writer.setString(entry.key, entry.value);
      }
      final reader = await StudioDatabase.migrate(db, prefs);
      final store = ImportedLinkedCommitProposalStore(reader);
      final inspection = planningInspection();
      final owner = ImportedLinkedCommitProposalController(
        inspection: inspection,
        context: contextWithText('void main() {}\n'),
        store: store,
      );
      addTearDown(owner.dispose);
      await owner.load();
      await owner.preview('lib/main.dart', '// saved comparison\n');
      await owner.save(owner.proposal!);
      final saved = owner.saved!.encode();
      await owner.preview('lib/main.dart', '// pending change\n');
      expect(owner.canSave, isTrue, reason: owner.error);
      final old = owner.proposal!;
      final initial = await nativeRows(db);
      final root = inspection.root;
      final key = ImportedLinkedCommitSourceStore.key(root);
      await StoreRef<String, String>('records').record(key).delete(db);
      // Another view in this session has seen the missing original.
      await ImportedLinkedCommitSourceStore(reader).refresh(root);
      await owner.load();
      expect(owner.canPreview, isFalse);
      expect(owner.canSave, isFalse);
      expect(owner.saved!.encode(), saved);
      expect(await nativeRows(db), Map.of(initial)..remove(key));

      await writer.setString(key, initial[key]!);
      final history = ImportedLinkedCommitProposalController.history(
        root: root,
        store: store,
      );
      addTearDown(history.dispose);
      await history.load();
      expect(history.saved!.encode(), saved);
      expect(history.canPreview, isFalse);
      expect(reader.getString(key), isNull);

      await owner.load();
      expect(owner.canPreview, isTrue, reason: owner.error);
      expect(owner.stale, isTrue);
      expect(owner.canSave, isFalse);
      await owner.save(old);
      expect(await nativeRows(db), initial);
      await owner.preview('lib/main.dart', '// pending change\n');
      expect(owner.canSave, isTrue, reason: owner.error);
      final fresh = owner.proposal!;
      expect(fresh, isNot(same(old)));
      await owner.save(old);
      expect(await nativeRows(db), initial);
      await owner.save(fresh);
      expect(owner.error, isNull);
      expect(owner.saved!.encode(), isNot(saved));
      expect(await nativeRows(db), {
        ...initial,
        ImportedLinkedCommitProposalStore.key(root): owner.saved!.encode(),
      });
    },
  );

  for (final revoked in [true, false]) {
    test(
      'active comparison preserves newly saved history; approval revoked=$revoked',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'comparison-active-',
        );
        addTearDown(() => root.delete(recursive: true));
        final db = await databaseFactoryIo.openDatabase('${root.path}/app.db');
        addTearDown(db.close);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final writer = await StudioDatabase.migrate(db, prefs);
        final f = draftFixture();
        for (final e in f.records.values.entries) {
          await writer.setString(e.key, e.value);
        }
        final reader = await StudioDatabase.migrate(db, prefs);
        final context = contextWithText('void main() {}\n');
        final inspection = planningInspection();
        ImportedLinkedCommitProposalController open(StudioDatabase d) {
          final c = ImportedLinkedCommitProposalController(
            inspection: inspection,
            context: context,
            store: ImportedLinkedCommitProposalStore(d),
          );
          addTearDown(c.dispose);
          return c;
        }

        final a = open(reader), b = open(writer);
        await a.load();
        await a.preview('lib/main.dart', '// first local edit\n');
        expect(a.canSave, true);
        final stale = a.proposal!;
        await b.load();
        await b.preview('lib/main.dart', '// second edit\n');
        expect(b.canSave, true);
        await b.save(b.proposal!);
        expect(b.error, isNull);
        final expected = b.saved!.encode();
        if (revoked) {
          final drafts = AdvisoryPlanDraftStore(writer);
          final selected = await drafts.prepare(inspection, f.answer, () {});
          final draft = await drafts.save(selected, () {});
          expect(draft.approved, false);
        }
        final before = await nativeRows(db);
        await a.save(stale);
        expect(a.error, isNotNull);
        expect(await nativeRows(db), before);
        await a.load();
        expect(a.canSave, false);
        expect(a.stale, true);
        await a.save(stale);
        expect(await nativeRows(db), before);
        expect(
          a.historyError,
          isNull,
          reason: 'Reload must recover current saved comparison with or without active plan',
        );
        expect(a.saved?.encode() == expected, true);
        expect(a.canPreview, !revoked);
      },
    );
  }
  final previous = linkedPreviewRecord();
  final next = linkedPreviewRecord(
    context: contextWithText('void main() {}\n'),
  );
  const corrupt = 'malformed comparison';
  for (final (change, initial, updated) in [
    ('first save', null, next.encode()),
    ('replacement', previous.encode(), next.encode()),
    ('deletion', previous.encode(), null),
    ('repair', corrupt, next.encode()),
    ('corruption', previous.encode(), corrupt),
  ]) {
    test(
      'linked history reload reflects peer $change without authority',
      () async {
        final temp = await Directory.systemTemp.createTemp('asg-linked-peer-');
        addTearDown(() => temp.delete(recursive: true));
        final db = await databaseFactoryIo.openDatabase('${temp.path}/app.db');
        addTearDown(db.close);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final writer = await StudioDatabase.migrate(db, prefs);
        final key = ImportedLinkedCommitProposalStore.key(previous.root);
        final row = StoreRef<String, String>('records').record(key);
        Future<void> replace(String? value) async {
          if (value == null) {
            await row.delete(db);
          } else if (value == corrupt) {
            await row.put(db, corrupt);
          } else {
            await writer.setString(key, value);
          }
        }

        if (initial != null) await replace(initial);
        final reader = await StudioDatabase.migrate(db, prefs);
        final history = ImportedLinkedCommitProposalController.history(
          root: previous.root,
          store: ImportedLinkedCommitProposalStore(reader),
        );
        addTearDown(history.dispose);
        await history.load();
        expect(history.historyError != null, initial == corrupt);
        expect(history.saved?.encode(), initial == corrupt ? null : initial);

        await replace(updated);
        final before = await nativeRows(db);
        expect(before[key], updated);
        await history.load();
        if (updated == corrupt) {
          expect(history.historyError, isNotNull);
          expect(history.saved?.encode(), previous.encode());
        } else {
          expect(history.historyError, isNull);
          expect(history.error, isNull);
          expect(history.saved?.encode(), updated);
        }
        expect(history.canPreview, isFalse);
        expect(history.canSave, isFalse);
        await history.preview('lib/main.dart', 'void main() {}\n');
        expect(history.proposal, isNull);
        await history.save(previous.proposal);
        expect(await nativeRows(db), before);
      },
    );
  }

  test('actual database reopen retains linked comparison but new read requires fresh plan and explicit new preview save', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final base = await Directory.systemTemp.createTemp(
      'asg-linked-planning-db-',
    );
    var db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
    try {
      var records = await StudioDatabase.migrate(db, prefs);
      await InspectedFolderStore(records).save('/project');
      await RuntimeSetupStore(records)
          .save(const RuntimeSetup(python: '/trusted/python'));
      final keys = [
        InspectedFolderStore.key,
        ImportedLinkedCommitSourceStore.runtimeKey,
      ];
      final original = {for (final key in keys) key: records.getString(key)};
      String? oldContext, oldPreview;
      for (var turn = 0; turn < 2; turn++) {
        String nonce(int stage) =>
            (turn * 10 + stage).toRadixString(16).padLeft(32, '0');
        final index = ImportedIndexController(
          root: '/project',
          store: ImportedIndexStore(records),
          host: LinkedHost(),
          readId: () => nonce(1),
        );
        final work = ImportedWorkfileController(
          root: '/project',
          store: ImportedWorkfileStore(records),
          host: LinkedWorkfileHost(),
          index: index,
          comparisonId: () => nonce(2),
        );
        final head = ImportedHeadIndexController(
          root: '/project',
          store: ImportedHeadIndexStore(records),
          host: LinkedHeadHost(),
          workfile: work,
          readId: () => nonce(3),
        );
        head.setCommonRoot('/common');
        final host = SourceHost();
        final source =
            ImportedLinkedCommitSourceController(
                root: '/project',
                head: head,
                store: ImportedLinkedCommitSourceStore(records),
                host: host,
                readId: () => nonce(4),
              )
              ..setCommit('b' * 40)
              ..setPaths(['lib/main.dart']);
        expect(source.canPreparePlanning, false);
        expect(await source.preparePlanning(planningInspection()), null);
        expect(host.calls, 0);
        if (turn == 1) {
          expect(source.lastObserved!.observed, true);
          final persisted = ImportedLinkedCommitContext.restore(
            ImportedPlanStore(records).load('/project')!.context,
          );
          expect(persisted.recordJson, oldContext);
          expect(persisted.sourceVerified, false);
          final historical = ImportedLinkedCommitProposalController.history(
            root: '/project',
            store: ImportedLinkedCommitProposalStore(records),
          );
          await historical.load();
          expect(historical.historyError, null);
          expect(historical.saved!.encode(), oldPreview);
          expect(historical.saved!.context.recordJson, oldContext);
          expect(historical.canPreview, false);
          expect(historical.canSave, false);
          historical.dispose();
        }
        final ir = await index.prepare(metadataRoot: '/common/worktrees/owned');
        await index.inspect(ir!, confirmed: true);
        final wr = await work.prepare(['lib/main.dart']);
        await work.inspect(wr!, confirmed: true);
        final hr = await head.prepare();
        await head.inspect(hr!, confirmed: true);
        final sr = await source.prepare();
        await source.inspect(sr!, confirmed: true);
        expect(source.error, null);
        final cancelled = await source.preparePlanning(planningInspection());
        expect(await source.reviewPlanning(cancelled!, confirmed: false), null);
        final selected = await source.preparePlanning(planningInspection());
        final captured = await source.reviewPlanning(
          selected!,
          confirmed: true,
        );
        expect(captured, isNotNull);
        final reviewed = captured!;
        expect(host.calls, 1);
        final store = ImportedPlanStore(
          records,
          capturedLinkedCommit: captured,
        );
        final controller = ImportedPlanController(
          '/project',
          store,
          inspection: planningInspection(),
        );
        await controller.load();
        if (turn == 1) {
          expect(captured.recordJson, isNot(oldContext));
          expect(controller.approved, false);
          final before = records.getString(ImportedPlanStore.key('/project'));
          await controller.decide(true);
          expect(controller.approved, false);
          expect(records.getString(ImportedPlanStore.key('/project')), before);
        }
        if (turn == 1) {
          final stale = ImportedLinkedCommitProposalController(
            inspection: planningInspection(),
            context: reviewed,
            store: ImportedLinkedCommitProposalStore(records),
          );
          await stale.load();
          expect(stale.canPreview, false);
          expect(
            records.getString(
              ImportedLinkedCommitProposalStore.key('/project'),
            ),
            oldPreview,
          );
          stale.dispose();
        }
        await controller.saveDraft('Review linked read $turn');
        expect(controller.error, null);
        expect(controller.approved, false);
        expect(controller.plan!.context, captured.recordJson);
        expect(controller.capturedCommit, null);
        expect(controller.canReviewCommittedProposal, false);
        await controller.decide(true);
        expect(controller.error, null);
        expect(controller.approved, true);
        expect(controller.canReviewCommittedProposal, false);
        expect(
          ImportedLinkedCommitContext.restore(store.load('/project')!.context)
              .sourceRecordDigest,
          captured.sourceRecordDigest,
        );
        expect({for (final key in keys) key: records.getString(key)}, original);
        expect(host.calls, 1);
        final comparison = ImportedLinkedCommitProposalController(
          inspection: planningInspection(),
          context: reviewed,
          store: ImportedLinkedCommitProposalStore(records),
        );
        await comparison.load();
        expect(comparison.error, null);
        await comparison.preview(
          'lib/main.dart',
          '// owned replacement $turn\r\n',
        );
        expect(comparison.canSave, true);
        await comparison.save(comparison.proposal!);
        expect(comparison.error, null);
        expect(comparison.saved!.context.recordJson, captured.recordJson);
        expect(comparison.saved!.proposal.authorizesMutation, false);
        expect(comparison.saved!.proposal.authorizesExecution, false);
        expect(comparison.canSave, false);
        expect(host.calls, 1);
        oldPreview = comparison.saved!.encode();
        comparison.dispose();
        oldContext = captured.recordJson;
        controller.dispose();
        closeSource(source, head);
        await Future<void>.delayed(Duration.zero);
        if (turn == 0) {
          await db.close();
          db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
          records = await StudioDatabase.migrate(db, prefs);
        }
      }
    } finally {
      await db.close();
      await base.delete(recursive: true);
    }
  });
  test('production database validates linked root identity and preserves scoped corrupt history on reopen', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final base = await Directory.systemTemp.createTemp(
      'asg-linked-preview-corruption-',
    );
    var db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
    final scoped = StoreRef<String, String>('records');
    try {
      final records = await StudioDatabase.migrate(db, prefs);
      await InspectedFolderStore(records).save('/project');
      final record = linkedPreviewRecord(),
          key = ImportedLinkedCommitProposalStore.key('/project');
      StudioDatabase.validate(key, record.encode());
      expect(
        () => StudioDatabase.validate(
          ImportedLinkedCommitProposalStore.key('/foreign'),
          record.encode(),
        ),
        throwsFormatException,
      );
      await records.setString(key, record.encode());
      await expectLater(
        records.setString(key, 'corrupt replacement'),
        throwsFormatException,
      );
      expect(records.getString(key), record.encode());
      final badKey = ImportedLinkedCommitProposalStore.key('/bad');
      final foreignKey = ImportedLinkedCommitProposalStore.key('/foreign');
      await scoped.record(badKey).put(db, 'corrupt owned history');
      await scoped.record(foreignKey).put(db, record.encode());
      await db.close();
      db = await databaseFactoryIo.openDatabase('${base.path}/app.db');
      final reopened = await StudioDatabase.migrate(db, prefs);
      expect(InspectedFolderStore(reopened).load(), contains('/project'));
      expect(reopened.getString(key), record.encode());
      for (final root in ['/bad', '/foreign']) {
        final c = ImportedLinkedCommitProposalController.history(
          root: root,
          store: ImportedLinkedCommitProposalStore(reopened),
        );
        await c.load();
        expect(c.historyError, isNotNull);
        expect(c.canSave, false);
        c.dispose();
      }
      expect(await scoped.record(badKey).get(db), 'corrupt owned history');
      expect(await scoped.record(foreignKey).get(db), record.encode());
    } finally {
      await db.close();
      await base.delete(recursive: true);
    }
  });
}
