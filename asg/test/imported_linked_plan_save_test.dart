// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/advisory_plan_draft_controller.dart';
import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/controllers/imported_linked_commit_copy_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/controllers/imported_workfile_controller.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/services/advisory_plan_draft_store.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/imported_head_index_host_native.dart';
import 'package:asg/services/imported_head_index_store.dart';
import 'package:asg/services/imported_index_host_native.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/imported_linked_commit_source_host_native.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_workfile_host_native.dart';
import 'package:asg/services/imported_workfile_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/advisory_plan_draft_screen.dart';
import 'package:asg/views/imported_linked_commit_copy_screen.dart';
import 'package:asg/views/imported_linked_commit_proposal_screen.dart';
import 'package:asg/views/imported_linked_commit_source_panel.dart';
import 'package:asg/views/imported_plan_screen.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'advisory_plan_draft_store_test.dart' show draftFixture;
import 'imported_linked_commit_context_test.dart'
    show linkedContext, planningInspection;
import 'imported_linked_commit_source_controller_test.dart' show SourceHost;
import 'imported_linked_head_index_flow_test.dart' show LinkedHeadHost;
import 'imported_linked_index_flow_test.dart' show LinkedHost;
import 'imported_linked_workfile_flow_test.dart' show LinkedWorkfileHost;
import 'initial_request_live_readiness.dart';
import 'live_model_config.dart';

const original =
    "import 'package:flutter/widgets.dart';\nvoid main() => runApp(const Text('Before', textDirection: TextDirection.ltr));\n";
const replacement =
    "import 'package:flutter/widgets.dart';\nvoid main() => runApp(const Text('After', textDirection: TextDirection.ltr));\n";
void main() {
  testWidgets(
    'reopened advice requires approval and opens only the saved comparison for copy review',
    (t) async {
      final reviewed = await reviewLinkedPlan(t, planningInspection());
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() async => await reviewed.copy.cleanupFuture);
    },
  );
}

// Reopening the database restores evidence, never a current source read.
// The supplied and native hosts use the same production controller chain.
Future<ImportedLinkedCommitSourceController> _readAgain(
  StudioDatabase records,
  ImportedLinkedCommitContext captured, {
  required bool native,
}) async {
  final root = captured.root;
  final request = captured.sourceRecord.request;
  final index = ImportedIndexController(
    root: root,
    store: ImportedIndexStore(records),
    host: native ? NativeImportedIndexHost() : LinkedHost(),
  );
  final work = ImportedWorkfileController(
    root: root,
    index: index,
    store: ImportedWorkfileStore(records),
    host: native ? NativeImportedWorkfileHost() : LinkedWorkfileHost(),
  );
  final head = ImportedHeadIndexController(
    root: root,
    store: ImportedHeadIndexStore(records),
    workfile: work,
    host: native ? NativeImportedHeadIndexHost() : LinkedHeadHost(),
  )..setCommonRoot(request.commonRoot);
  final source =
      ImportedLinkedCommitSourceController(
          root: root,
          head: head,
          store: ImportedLinkedCommitSourceStore(records),
          host: native ? NativeImportedLinkedCommitSourceHost() : SourceHost(),
        )
        ..setCommit(captured.commit)
        ..setPaths(request.selectedPaths);
  addTearDown(() async {
    source.dispose();
    head.dispose();
    await head.cleanupFuture;
    work.dispose();
    await work.cleanupFuture;
    index.dispose();
    await index.cleanupFuture;
  });
  expect(
    source.lastObserved?.recordJson,
    captured.sourceRecord.observation.recordJson,
  );
  expect(source.canPreparePlanning, false);
  final ir = await index.prepare(metadataRoot: request.roots.metadataRoot);
  expect(ir, isNotNull, reason: index.error);
  await index.inspect(ir!, confirmed: true);
  final wr = await work.prepare(request.selectedPaths);
  expect(wr, isNotNull, reason: work.error);
  await work.inspect(wr!, confirmed: true);
  final hr = await head.prepare();
  expect(hr, isNotNull, reason: head.error);
  await head.inspect(hr!, confirmed: true);
  final sr = await source.prepare();
  expect(sr, isNotNull, reason: source.error);
  expect(sr!.digest, isNot(request.digest));
  await source.inspect(sr, confirmed: true);
  expect(source.canPreparePlanning, true, reason: source.error);
  return source;
}

// Database and process work completes in real time between widget frames.
Future<void> settleLinkedCopy(
  WidgetTester t,
  ImportedLinkedCommitCopyController owner,
) async {
  await t.pump();
  for (int i = 0; i < 1000 && owner.busy; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump(const Duration(milliseconds: 16));
  }
  expect(owner.busy, false, reason: owner.error);
  await t.pumpAndSettle();
}

Future<
  ({
    ImportedLinkedCommitCopyController copy,
    Future<StudioDatabase> Function() reopen,
  })
>
reviewLinkedPlan(
  WidgetTester t,
  ProjectInspection inspection, {
  ImportedLinkedCommitContext? source,
  bool live = false,
}) async {
  final root = inspection.root;
  final f = draftFixture(
    captured: source ?? linkedContext(),
    answer: 'Change the title from Before to After.',
  );
  late AdvisoryPlanDraftController c;
  if (live) {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() {
      HttpOverrides.global = previous;
    });
    f.records.values.remove(ImportedAdvisoryStore.key(root));
  }
  late Database db;
  late StudioDatabase records;
  late Directory dir;
  SharedPreferences.setMockInitialValues({});
  Future<void> open() async {
    db = await databaseFactoryIo.openDatabase('${dir.path}/studio.db');
    records = await StudioDatabase.migrate(
      db,
      await SharedPreferences.getInstance(),
    );
  }

  await t.runAsync(() async {
    dir = await Directory.systemTemp.createTemp('asg-plan-ui-');
    await open();
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    for (final entry in f.records.values.entries) {
      await records.setString(entry.key, entry.value);
    }
    if (live) {
      await checkSourceRequestLiveReadiness(
        timeout: const Duration(seconds: 3),
      );
      await ModelSettingsStore(
        records,
      ).save(const LocalModelConfig(model: liveModelId, chatOutputTokens: 512));
      final owner = ImportedAdvisoryController(
        inspection: inspection,
        context: source!,
        store: ImportedAdvisoryStore(records),
        createProvider: (config) => LiveResponseModelProvider(
          config,
          maxTokens: 512,
          totalTimeout: const Duration(minutes: 2),
        ),
        requestLimit: const Duration(minutes: 2),
      );
      try {
        await owner.load();
        await owner.ask(
          'Suggest changing only the Flutter title from Before to After. Return one sentence only.',
          confirm: (_) async => true,
        );
        expect(owner.error, isNull);
        expect(owner.saved!.responseModel, liveModelId);
        expect(owner.saved!.answer.trim(), isNotEmpty);
        c = AdvisoryPlanDraftController.fromAdvisory(owner);
      } finally {
        owner.dispose();
      }
    }
  });
  if (!live) {
    c = AdvisoryPlanDraftController(
      inspection: inspection,
      answer: f.answer,
      store: AdvisoryPlanDraftStore(records),
    );
  }
  await t.pumpWidget(MaterialApp(home: AdvisoryPlanDraftScreen(controller: c)));
  await t.pumpAndSettle();
  final captured = c.selection!.source;
  final text = c.selection!.text;
  if (live) expect(text, contains(c.answer.answer));
  final save = find.text('Save unapproved draft');
  await t.scrollUntilVisible(
    save,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await t.pumpAndSettle();
  await t.ensureVisible(save);
  await t.pumpAndSettle();
  await t.runAsync(() async {
    await t.tap(save);
    for (int i = 0; i < 100 && c.busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  await t.pumpAndSettle();
  expect(c.saved?.approved, false, reason: c.error);
  await t.pumpWidget(const SizedBox());
  await t.runAsync(() async {
    await db.close();
    await open();
  });
  final planKey = ImportedPlanStore.key(root);
  final prior = records.getString(planKey);
  expect(prior, isNotNull);
  final owner = await t.runAsync(
    () => _readAgain(records, captured, native: source != null),
  );
  expect(owner, isNotNull);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ImportedLinkedCommitSourcePanel(
            root: root,
            records: records,
            head: owner!.head,
            controller: owner,
            inspection: inspection,
          ),
        ),
      ),
    ),
  );
  final enter = find.text('Review linked-source planning');
  for (final decision in ['Cancel', 'Open local plan']) {
    await t.ensureVisible(enter);
    await t.pumpAndSettle();
    await t.tap(enter);
    await t.pumpAndSettle();
    expect(find.text('Review linked-source planning?'), findsOneWidget);
    expect(find.text('Explicit commit: ${captured.commit}'), findsOneWidget);
    await t.tap(find.text(decision));
    await t.pumpAndSettle();
    expect(records.getString(planKey), prior);
    if (decision == 'Cancel') {
      expect(find.byType(ImportedPlanScreen), findsNothing);
      expect(owner.canPreparePlanning, true);
    }
  }
  final p = t
      .widget<ImportedPlanScreen>(find.byType(ImportedPlanScreen))
      .controller;
  expect(p.error, isNull);
  expect(p.approved, false);
  expect(p.current, false);
  final fresh = p.capturedLinkedCommit!;
  expect(fresh.sourceRecordDigest, isNot(captured.sourceRecordDigest));
  expect(fresh.commit, captured.commit);
  expect(fresh.files.single.source.digest, captured.files.single.source.digest);
  await t.scrollUntilVisible(
    find.byType(TextField),
    240,
    scrollable: find.byType(Scrollable).first,
  );
  await t.pumpAndSettle();
  expect(p.busy, false);
  expect(t.widget<TextField>(find.byType(TextField)).controller!.text, text);
  final inactive = find.text(
    'Outdated or unavailable context · approval inactive',
  );
  await t.scrollUntilVisible(
    inactive,
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await t.pumpAndSettle();
  expect(inactive, findsOneWidget);
  expect(
    find.textContaining('Review the draft against the newly read source'),
    findsOneWidget,
  );
  expect(p.canReviewLinkedProposal, false);
  final approveAction = find.widgetWithText(
    OutlinedButton,
    'Approve saved plan',
  );
  await t.scrollUntilVisible(
    approveAction,
    120,
    scrollable: find.byType(Scrollable).first,
  );
  expect(t.widget<OutlinedButton>(approveAction).onPressed, isNull);
  expect(records.getString(planKey), prior);
  final resave = find.text('Save draft');
  await t.scrollUntilVisible(
    resave,
    -160,
    scrollable: find.byType(Scrollable).first,
  );
  await t.ensureVisible(resave);
  await t.pumpAndSettle();
  await t.runAsync(() async {
    await t.tap(resave);
    for (int i = 0; i < 100 && p.busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  await t.pumpAndSettle();
  expect(p.error, isNull);
  expect(p.plan!.context, fresh.recordJson);
  expect(p.plan!.text, text.trim());
  expect(p.current, true);
  expect(p.approved, false);
  expect(p.canReviewLinkedProposal, false);
  expect(find.text('Saved draft · not approved'), findsOneWidget);
  expect(
    find.textContaining('Review the draft against the newly read source'),
    findsNothing,
  );
  final approve = find.text('Approve saved plan');
  await t.scrollUntilVisible(
    approve,
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await t.pumpAndSettle();
  await t.ensureVisible(approve);
  await t.pumpAndSettle();
  await t.runAsync(() async {
    await t.tap(approve);
    for (int i = 0; i < 100 && p.busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  await t.pumpAndSettle();
  expect(p.approved, true, reason: p.error);
  expect(find.byType(ImportedLinkedCommitProposalScreen), findsNothing);
  final review = find.text('Review linked-source comparison');
  await t.scrollUntilVisible(
    review,
    -160,
    scrollable: find.byType(Scrollable).first,
  );
  await t.pumpAndSettle();
  await t.ensureVisible(review);
  await t.pumpAndSettle();
  await t.tap(review);
  await t.pumpAndSettle();
  expect(find.byType(ImportedLinkedCommitProposalScreen), findsOneWidget);
  await t.scrollUntilVisible(
    find.byType(TextField),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await t.pumpAndSettle();
  expect(
    t.widget<TextField>(find.byType(TextField)).controller!.text,
    captured.files.single.source.text,
  );
  expect(
    records.getString(ImportedLinkedCommitProposalStore.key(root)),
    isNull,
  );

  await t.enterText(find.byType(TextField), replacement);
  await t.pumpAndSettle();
  for (final label in [
    'Preview read-only diff',
    'Save comparison locally',
    'Save comparison',
  ]) {
    final button = find.text(label);
    if (label != 'Save comparison') {
      await t.scrollUntilVisible(
        button,
        180,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    if (label != 'Save comparison') {
      await t.pumpAndSettle();
    }
  }
  final key = ImportedLinkedCommitProposalStore.key(root);
  for (int i = 0; i < 100 && records.getString(key) == null; i++) {
    await t.pump(const Duration(milliseconds: 30));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(records.getString(key), isNotNull);
  await t.pumpAndSettle();
  final saved = records.getString(key);
  await t.pumpWidget(const SizedBox());
  await t.runAsync(() async {
    await db.close();
    await open();
  });
  expect(records.getString(key), contains('After'));
  expect(records.getString(key), saved);
  await t.pumpWidget(
    MaterialApp(
      home: ImportedProjectWorkspace(inspection: inspection, records: records),
    ),
  );
  await t.pumpAndSettle();
  final openSaved = find.text('Open saved linked comparison');
  await t.scrollUntilVisible(
    openSaved,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await t.ensureVisible(openSaved);
  await t.pumpAndSettle();
  await t.tap(openSaved);
  await t.pump();
  await t.pump(const Duration(milliseconds: 350));
  final history = t
      .widget<ImportedLinkedCommitProposalScreen>(
        find.byType(ImportedLinkedCommitProposalScreen),
      )
      .controller;
  for (int i = 0; i < 100 && history.saved == null; i++) {
    await t.pump(const Duration(milliseconds: 30));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(history.saved, isNotNull);
  await t.pumpAndSettle();
  final copyKey = ImportedLinkedCommitCopyStore.key(root);
  expect(records.getString(copyKey), isNull);
  expect(find.byType(ImportedLinkedCommitCopyScreen), findsNothing);
  final reviewCopy = find.text('Review linked original-baseline copy');
  await t.scrollUntilVisible(
    reviewCopy,
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await t.ensureVisible(reviewCopy);
  await t.pumpAndSettle();
  await t.tap(reviewCopy);
  await t.pump();
  await t.pump(const Duration(milliseconds: 350));
  final copy = t
      .widget<ImportedLinkedCommitCopyScreen>(
        find.byType(ImportedLinkedCommitCopyScreen),
      )
      .controller;
  await settleLinkedCopy(t, copy);
  expect(copy.error, isNull);
  expect(copy.expectedHistoryDigest, history.saved!.digest);
  expect(copy.currentProposal!.encode(), saved);
  expect(copy.host.lastObservation, isNull);
  expect(copy.draft, isNull);
  expect(records.getString(copyKey), isNull);
  expect(records.getString(key), saved);
  expect(history.saved!.proposal.replacement, replacement);
  expect(history.saved!.context.digest, fresh.digest);
  return (
    copy: copy,
    reopen: () async {
      await db.close();
      await open();
      return records;
    },
  );
}
