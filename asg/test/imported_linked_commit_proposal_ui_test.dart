// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/views/imported_linked_commit_proposal_screen.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/controllers/imported_linked_commit_proposal_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dart:async';

import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/views/imported_plan_screen.dart';
import 'package:asg/views/imported_linked_commit_source_panel.dart';
import 'package:asg/views/imported_project_workspace.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_linked_planning_state_test.dart' show readyPlanning, handoff;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_source_controller_test.dart'
    show closeSource, SourceHost;

final contexts = Expando<ImportedLinkedCommitContext>();
final sources = Expando<ImportedLinkedCommitSourceController>();
final hosts = Expando<SourceHost>();
Future<ProposalRecords> previewRecords() async {
  final f = await readyPlanning(), context = await handoff(f.source);
  final plan = ImportedPlanController(
    '/project',
    ImportedPlanStore(f.records, capturedLinkedCommit: context),
    inspection: planningInspection(),
  );
  await plan.load();
  await plan.saveDraft('Reviewed local linked plan');
  await plan.decide(true);
  expect(plan.approved, true);
  contexts[f.records] = context;
  sources[f.records] = f.source;
  hosts[f.records] = f.host;
  addTearDown(() {
    plan.dispose();
    closeSource(f.source, f.head);
  });
  f.records.updatesSeen.clear();
  return f.records;
}

ImportedLinkedCommitProposalController previewController(
  ProposalRecords records,
) => ImportedLinkedCommitProposalController(
  inspection: planningInspection(),
  context: contexts[records]!,
  store: ImportedLinkedCommitProposalStore(records),
);

void main() {
  testWidgets(
    'author preview keeps invalid replacement and previous comparison',
    (tester) async {
      final records = await previewRecords();
      final c = previewController(records);
      await tester.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Changed literal source');
      await reveal(
        tester,
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      expect(c.proposal!.replacement, 'Changed literal source');
      final previous = c.proposal;
      await reveal(tester, find.byType(TextField));
      final oversized = List.filled(16385, 'x').join();
      await tester.enterText(find.byType(TextField), oversized);
      await reveal(
        tester,
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      expect(c.proposal, same(previous));
      expect(c.stale, isTrue);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        oversized,
      );
      expect(records.updatesSeen, everyElement(isEmpty));
      await tester.pumpWidget(const SizedBox());
      expect(c.isDisposed, isTrue);
    },
  );
  testWidgets('review scrolls at narrow width and large text', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = previewController(await previewRecords());
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedLinkedCommitProposalScreen(controller: c),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byType(TextField),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(find.byType(TextField), 'Replacement');
    await tester.scrollUntilVisible(
      find.text('Preview read-only diff'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Preview read-only diff'));
    await tester.pumpAndSettle();
    expect(c.proposal, isNotNull);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'save requires explicit storage consent; cancel preserves bytes and history reopens independently',
    (tester) async {
      final r = await previewRecords();
      final c = previewController(r);
      await tester.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Saved from consent');
      await reveal(
        tester,
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      expect(find.text('Save linked comparison locally?'), findsOneWidget);
      expect(
        r.values[ImportedLinkedCommitProposalStore.key('/project')],
        isNull,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.saved, isNull);
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      final raw = c.saved!.encode();
      expect(r.values[ImportedLinkedCommitProposalStore.key('/project')], raw);
      await tester.pumpWidget(const SizedBox());
      r.values.remove(ImportedPlanStore.key('/project'));
      final history = ImportedLinkedCommitProposalController.history(
        root: '/project',
        store: ImportedLinkedCommitProposalStore(r),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitProposalScreen(controller: history),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Saved linked-source comparison'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(history.saved!.encode(), raw);
      expect(find.text('Preview read-only diff'), findsNothing);
    },
  );
  testWidgets(
    'saved plan changing while consent is open refuses save and retains draft',
    (tester) async {
      final r = await previewRecords();
      final c = previewController(r);
      await tester.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Retain draft');
      await reveal(
        tester,
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      r.values.remove(ImportedPlanStore.key('/project'));
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      expect(c.saved, isNull);
      expect(
        r.values[ImportedLinkedCommitProposalStore.key('/project')],
        isNull,
      );
      expect(c.proposal!.replacement, 'Retain draft');
      expect(c.error, isNotNull);
    },
  );
  testWidgets(
    'replacing controller while save consent is open cannot retarget consent',
    (tester) async {
      final originalRecords = await previewRecords();
      final original = previewController(originalRecords);
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitProposalScreen(controller: original),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Old pending consent');
      await reveal(
        tester,
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      final replacementRecords = await previewRecords();
      final replacement = ImportedLinkedCommitProposalController.history(
        root: '/other',
        store: ImportedLinkedCommitProposalStore(replacementRecords),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitProposalScreen(controller: replacement),
        ),
      );
      await tester.pumpAndSettle();
      expect(original.isDisposed, isTrue);
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      expect(
        originalRecords.values[ImportedLinkedCommitProposalStore.key(
          '/project',
        )],
        isNull,
      );
      expect(
        replacementRecords.values[ImportedLinkedCommitProposalStore.key(
          '/other',
        )],
        isNull,
      );
      expect(find.text('Saved linked-source comparison'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    },
  );
  testWidgets(
    'Stop and failed preview retain authored path and replacement without saving',
    (t) async {
      final records = await previewRecords(),
          owner = previewController(records);
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitProposalScreen(controller: owner),
        ),
      );
      await t.pumpAndSettle();
      await reveal(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), 'Retained authored draft');
      final gate = Completer<void>();
      records.gate = gate;
      await reveal(t, find.text('Preview read-only diff'));
      await t.tap(find.text('Preview read-only diff'));
      await t.pump();
      expect(owner.busy, true);
      expect(owner.canStop, true);
      await t.ensureVisible(find.text('Stop comparison'));
      await t.tap(find.text('Stop comparison'));
      gate.complete();
      await t.pumpAndSettle();
      expect(owner.saved, isNull);
      expect(owner.stale, true);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Retained authored draft',
      );
      expect(
        records.values[ImportedLinkedCommitProposalStore.key('/project')],
        isNull,
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'source planning opens only the separate linked route after current plan approval',
    (t) async {
      final records = await previewRecords(),
          source = sources[records]!,
          host = hosts[records]!;
      final calls = host.calls, before = Map.of(records.values);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: source.head,
                controller: source,
                inspection: planningInspection(),
              ),
            ),
          ),
        ),
      );
      await t.ensureVisible(find.text('Review linked-source planning'));
      await t.tap(find.text('Review linked-source planning'));
      await t.pumpAndSettle();
      await t.tap(find.text('Open local plan'));
      await t.pumpAndSettle();
      final plan = t.widget<ImportedPlanScreen>(
        find.byType(ImportedPlanScreen),
      );
      expect(plan.onCommittedProposal, isNull);
      expect(plan.onLinkedProposal, isNotNull);
      expect(plan.controller.canReviewLinkedProposal, true);
      await reveal(
        t,
        find.widgetWithText(OutlinedButton, 'Review linked-source comparison'),
      );
      await t.pumpAndSettle();
      await t.drag(find.byType(ListView), const Offset(0, -100));
      await t.pumpAndSettle();
      await t.tap(find.text('Review linked-source comparison'));
      await t.pumpAndSettle();
      expect(find.byType(ImportedLinkedCommitProposalScreen), findsOneWidget);
      expect(find.text('Manual linked-source comparison'), findsOneWidget);
      final stableOwner = t
          .widget<ImportedLinkedCommitProposalScreen>(
            find.byType(ImportedLinkedCommitProposalScreen),
          )
          .controller;
      await reveal(t, find.byType(TextField));
      await t.enterText(
        find.byType(TextField),
        'Retained across route rebuild',
      );
      ModalRoute.of(t.element(find.byType(ImportedLinkedCommitProposalScreen)))!
          .changedExternalState();
      await t.pumpAndSettle();
      expect(
        t
            .widget<ImportedLinkedCommitProposalScreen>(
              find.byType(ImportedLinkedCommitProposalScreen),
            )
            .controller,
        same(stableOwner),
      );
      expect(stableOwner.isDisposed, false);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Retained across route rebuild',
      );
      expect(find.text('Prepare original commit copy'), findsNothing);
      expect(host.calls, calls);
      expect(records.values, before);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'workspace opens separate saved linked history without current approval or copy route',
    (t) async {
      final records = await previewRecords(), c = previewController(records);
      await c.load();
      await c.preview(
        contexts[records]!.files.first.source.path,
        'Saved linked history',
      );
      await c.save(c.proposal!);
      final raw = c.saved!.encode();
      c.dispose();
      records.values.remove(ImportedPlanStore.key('/project'));
      final calls = hosts[records]!.calls;
      await t.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(
            inspection: planningInspection(),
            records: records,
          ),
        ),
      );
      await t.pumpAndSettle();
      await reveal(t, find.text('Open saved linked comparison'));
      await t.tap(find.text('Open saved linked comparison'));
      await t.pumpAndSettle();
      final history = t
          .widget<ImportedLinkedCommitProposalScreen>(
            find.byType(ImportedLinkedCommitProposalScreen),
          )
          .controller;
      expect(history.historyOnly, true);
      expect(history.saved!.encode(), raw);
      expect(history.canSave, false);
      expect(history.canPreview, false);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Preview read-only diff'), findsNothing);
      expect(find.text('Prepare original commit copy'), findsNothing);
      expect(hosts[records]!.calls, calls);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
}

Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(finder);
}
