// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/imported_linked_commit_proposal_controller.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/views/imported_linked_commit_proposal_screen.dart';

import 'dart:io';

import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/model_settings_store.dart';

import 'live_model_config.dart';
import 'initial_request_live_readiness.dart';

import 'package:asg/services/studio_database.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/advisory_plan_draft_store.dart';
import 'package:asg/controllers/advisory_plan_draft_controller.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'advisory_plan_draft_store_test.dart' show draftFixture;

import 'package:flutter/material.dart';
import 'package:asg/views/advisory_plan_draft_screen.dart';
import 'package:asg/views/imported_plan_screen.dart';
import 'package:asg/controllers/imported_plan_controller.dart';

import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/imported_linked_commit_proposal_record.dart';
import 'package:asg/models/project_inspection.dart';

const original =
    "import 'package:flutter/widgets.dart';\nvoid main() => runApp(const Text('Before', textDirection: TextDirection.ltr));\n";
const replacement =
    "import 'package:flutter/widgets.dart';\nvoid main() => runApp(const Text('After', textDirection: TextDirection.ltr));\n";
void main() {
  testWidgets(
    'reopened advice requires approval before a linked comparison can be saved and reopened',
    (t) async {
      await reviewLinkedPlan(t, planningInspection());
    },
  );
}

Future<
  ({
    ImportedLinkedCommitProposalRecord proposal,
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
    captured: source,
    sourceText: original,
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
  final nav = GlobalKey<NavigatorState>();
  int calls = 0;
  final p = ImportedPlanController(
    root,
    ImportedPlanStore(records, capturedLinkedCommit: captured),
    inspection: inspection,
  );
  await t.pumpWidget(
    MaterialApp(
      navigatorKey: nav,
      home: ImportedPlanScreen(
        controller: p,
        onLinkedProposal: () {
          calls++;
          final q = ImportedLinkedCommitProposalController(
            inspection: inspection,
            context: captured,
            store: ImportedLinkedCommitProposalStore(records),
          );
          nav.currentState!.push(
            MaterialPageRoute(
              builder: (_) => ImportedLinkedCommitProposalScreen(controller: q),
            ),
          );
        },
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(p.error, isNull);
  expect(p.approved, false);
  await t.scrollUntilVisible(
    find.byType(TextField),
    240,
    scrollable: find.byType(Scrollable).first,
  );
  await t.pumpAndSettle();
  expect(p.busy, false);
  expect(t.widget<TextField>(find.byType(TextField)).controller!.text, text);
  await t.scrollUntilVisible(
    find.text("Saved draft · not approved"),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await t.pumpAndSettle();
  expect(find.text('Saved draft · not approved'), findsOneWidget);
  expect(p.canReviewLinkedProposal, false);
  expect(calls, 0);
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
  expect(calls, 0);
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
  expect(calls, 1);
  expect(find.byType(ImportedLinkedCommitProposalScreen), findsOneWidget);
  await t.scrollUntilVisible(
    find.byType(TextField),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await t.pumpAndSettle();
  expect(
    t.widget<TextField>(find.byType(TextField)).controller!.text,
    original,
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
  final history = ImportedLinkedCommitProposalController.history(
    root: root,
    store: ImportedLinkedCommitProposalStore(records),
  );
  final delivered = <String>[];
  await t.pumpWidget(
    MaterialApp(
      home: ImportedLinkedCommitProposalScreen(
        controller: history,
        onPrepareCopy: (record) => delivered.add(record.encode()),
      ),
    ),
  );
  for (int i = 0; i < 100 && history.saved == null; i++) {
    await t.pump(const Duration(milliseconds: 30));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(history.saved, isNotNull);
  await t.pumpAndSettle();
  expect(delivered, isEmpty);
  final reviewCopy = find.text('Review linked original-baseline copy');
  await t.scrollUntilVisible(
    reviewCopy,
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await t.ensureVisible(reviewCopy);
  await t.pumpAndSettle();
  await t.tap(reviewCopy);
  expect(delivered, [saved]);
  expect(history.saved!.proposal.replacement, replacement);
  final reviewed = history.saved!;
  await t.pumpWidget(const SizedBox());
  return (
    proposal: reviewed,
    reopen: () async {
      await db.close();
      await open();
      return records;
    },
  );
}
