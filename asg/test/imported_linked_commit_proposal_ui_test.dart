// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/services/advisory_plan_draft_store.dart';
import 'package:asg/services/imported_advisory_store.dart';

import 'advisory_plan_draft_store_test.dart' show draftFixture;

import 'package:asg/views/imported_linked_commit_proposal_screen.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/controllers/imported_linked_commit_proposal_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dart:async';
import 'dart:convert';

import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';

import 'imported_linked_commit_source_wire_test.dart'
    show linkedSourceData, rehashManifest;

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
Future<ProposalRecords> previewRecords({bool twoFiles = false}) async {
  final f = await readyPlanning();
  var context = await handoff(f.source);
  if (twoFiles) {
    final original = context.sourceRecord.request;
    final request = ImportedLinkedCommitSourceIntent(
      headRequest: original.headRequest,
      headObservation: original.headObservation,
      commit: original.commit,
      paths: ['lib/main.dart', 'lib/new.dart'],
      readId: 'd' * 32,
    );
    final data = linkedSourceData(request);
    final first = Map<String, dynamic>.from((data['files'] as List).single);
    (data['files'] as List).add({...first, 'path': 'lib/new.dart'});
    (data['manifest'] as List).add({
      'path': 'lib/new.dart',
      'mode': first['mode'],
      'git_blob': first['git_blob'],
    });
    rehashManifest(data);
    final record = ImportedLinkedCommitSourceRecord.capture(
      request,
      ImportedLinkedCommitSourceObservation.fromJson(
        jsonEncode(data),
        request: request,
      ),
    );
    context = ImportedLinkedCommitContext.capture(
      sourceRecord: record,
      inspection: planningInspection(),
      requirements: RequirementsBoard(),
    );
    f.records.values[ImportedLinkedCommitSourceStore.key(
      '/project',
    )] = ImportedLinkedCommitSourceHistory(
      latest: record,
      lastObserved: record,
    ).recordJson;
  }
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

Future<void> openPlanningReview(WidgetTester t, ProposalRecords records) async {
  final source = sources[records]!;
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
}

void main() {
  testWidgets('linked file switching preserves independent authored drafts', (
    tester,
  ) async {
    final records = await previewRecords(twoFiles: true);
    final c = previewController(records);
    await tester.pumpWidget(
      MaterialApp(home: ImportedLinkedCommitProposalScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField)).controller!;
    const draft = TextEditingValue(
      text: 'Authored A',
      selection: TextSelection(baseOffset: 2, extentOffset: 6),
    );
    field.value = draft;
    final dropdown = tester.widget<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>),
    );
    dropdown.onChanged!('lib/new.dart');
    await tester.pumpAndSettle();
    field.text = '';
    dropdown.onChanged!('lib/main.dart');
    await tester.pumpAndSettle();
    expect(field.value, draft);
    dropdown.onChanged!('lib/new.dart');
    await tester.pumpAndSettle();
    expect(field.text, isEmpty);
    await c.preview('lib/new.dart', field.text);
    expect(c.proposal!.source.source.path, 'lib/new.dart');
    expect(c.proposal!.replacement, isEmpty);
    final invalid = List.filled(16385, 'x').join();
    field.text = invalid;
    dropdown.onChanged!('lib/main.dart');
    await tester.pumpAndSettle();
    expect(field.value, draft);
    expect(c.stale, isTrue);
    dropdown.onChanged!('lib/new.dart');
    await tester.pumpAndSettle();
    expect(field.text, invalid);
    dropdown.onChanged!('lib/new.dart');
    await tester.pumpAndSettle();
    expect(field.text, invalid);
    await c.preview('lib/new.dart', field.text);
    expect(c.proposal!.replacement, isEmpty);
    expect(c.stale, isTrue);
    expect(records.updatesSeen, everyElement(isEmpty));
    final replacement = previewController(records);
    await tester.pumpWidget(
      MaterialApp(
        home: ImportedLinkedCommitProposalScreen(controller: replacement),
      ),
    );
    await tester.pumpAndSettle();
    expect(c.isDisposed, isTrue);
    final reset = tester.widget<TextField>(find.byType(TextField)).controller!;
    expect(reset.text, contexts[records]!.files.first.source.text);
    final switched = tester.widget<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>),
    );
    switched.onChanged!('lib/new.dart');
    await tester.pumpAndSettle();
    expect(reset.text, contexts[records]!.files.last.source.text);
    expect(records.updatesSeen, everyElement(isEmpty));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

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
      final staleSave = tester
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text('Save comparison'),
              matching: find.bySubtype<ButtonStyleButton>(),
            ),
          )
          .onPressed!;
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
      expect(find.text('Save comparison'), findsNothing);
      staleSave();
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

  testWidgets('saved advisory needs fresh approval before linked comparison', (
    t,
  ) async {
    final records = await previewRecords();
    final answer = draftFixture(answer: 'Repair the title.  \n').answer;
    records.values[ImportedAdvisoryStore.key('/project')] = answer.encode();
    final drafts = AdvisoryPlanDraftStore(records);
    final selection = await drafts.prepare(planningInspection(), answer, () {});
    final draft = await drafts.save(selection, () {});
    expect(draft.text, endsWith(answer.answer));
    final before = Map.of(records.values);
    final host = hosts[records]!;
    final calls = host.calls;
    await openPlanningReview(t, records);
    expect(find.textContaining('saved advisory draft'), findsOneWidget);
    await t.tap(find.text('Open local plan'));
    await t.pumpAndSettle();
    final plan = t
        .widget<ImportedPlanScreen>(find.byType(ImportedPlanScreen))
        .controller;
    expect(plan.plan?.text, draft.text);
    expect(plan.canReviewLinkedProposal, false);
    expect(records.values, before);
    await reveal(t, find.text('Approve saved plan'));
    await t.pumpAndSettle();
    await t.tap(find.text('Approve saved plan'));
    await t.pumpAndSettle();
    expect(plan.canReviewLinkedProposal, true);
    expect(plan.store.load(plan.root)!.text, draft.text);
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
    await reveal(t, find.byType(TextField));
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      contexts[records]!.files.first.source.text,
    );
    expect(host.calls, calls);
    expect(
      records.values[ImportedLinkedCommitProposalStore.key('/project')],
      isNull,
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'source planning opens only the separate linked route after current plan approval',
    (t) async {
      final records = await previewRecords(), host = hosts[records]!;
      final calls = host.calls, before = Map.of(records.values);
      await openPlanningReview(t, records);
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
