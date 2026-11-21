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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('actual database reopen preserves linked plan but new source identity needs fresh draft approval', () async {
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
      String? oldContext;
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
          expect(captured!.recordJson, isNot(oldContext));
          expect(controller.approved, false);
          final before = records.getString(ImportedPlanStore.key('/project'));
          await controller.decide(true);
          expect(controller.approved, false);
          expect(records.getString(ImportedPlanStore.key('/project')), before);
        }
        await controller.saveDraft('Review linked read $turn');
        expect(controller.error, null);
        expect(controller.approved, false);
        expect(controller.plan!.context, captured!.recordJson);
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
}
