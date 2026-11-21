// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/views/imported_linked_commit_source_panel.dart';
import 'package:asg/views/imported_plan_screen.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_linked_commit_source_controller_test.dart'
    show readyHead, sourceController, SourceHost, closeSource;

ProjectInspection inspection([String package = 'captured_package']) =>
    ProjectInspection(
      root: '/project',
      packageName: package,
      dartSdk: '^3.11.0',
      runners: ['web'],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'fresh planning review cancels or opens only a local linked plan without IO or writes',
    (t) async {
      t.view.physicalSize = const Size(360, 780);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final records = await indexRecords(), host = SourceHost();
      final head = await readyHead(records),
          c = sourceController(records, head, host);
      // The source controller and its exact upstream chain remain the same owner.
      final r = await c.prepare();
      await c.inspect(r!, confirmed: true);
      final input = inspection(),
          before = Map<String, String>.of(records.values);
      final calls = host.calls, updates = records.updatesSeen.length;
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.4)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: c.head,
                controller: c,
                inspection: input,
              ),
            ),
          ),
        ),
      );
      await t.ensureVisible(find.text('Review linked-source planning'));
      await t.tap(find.text('Review linked-source planning'));
      await t.pumpAndSettle();
      expect(find.text('Review linked-source planning?'), findsOneWidget);
      expect(
        find.textContaining('Saved requirements are planning inputs'),
        findsOneWidget,
      );
      expect(find.textContaining('Source record SHA-256:'), findsOneWidget);
      expect(find.textContaining('does not approve a plan'), findsOneWidget);
      expect(host.calls, calls);
      expect(records.values, before);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.byType(ImportedPlanScreen), findsNothing);
      expect(records.values, before);
      expect(host.calls, calls);
      await t.tap(find.text('Review linked-source planning'));
      await t.pumpAndSettle();
      await t.tap(find.text('Open local plan'));
      await t.pumpAndSettle();
      expect(find.byType(ImportedPlanScreen), findsOneWidget);
      final screen = t.widget<ImportedPlanScreen>(
        find.byType(ImportedPlanScreen),
      );
      expect(screen.controller.capturedLinkedCommit, isNotNull);
      expect(screen.controller.capturedCommit, isNull);
      expect(screen.controller.canReviewCommittedProposal, false);
      expect(screen.onCommittedProposal, isNull);
      await t.scrollUntilVisible(
        find.text('Historical linked commit source'),
        250,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.pumpAndSettle();
      expect(find.text('Historical linked commit source'), findsOneWidget);
      expect(find.text('Review committed-source change'), findsNothing);
      expect(host.calls, calls);
      expect(records.values, before);
      expect(records.updatesSeen.skip(updates).every((u) => u.isEmpty), true);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      closeSource(c, head);
    },
  );

  testWidgets(
    'optional inspection keeps old source panels free of planning entry',
    (t) async {
      final records = await indexRecords(), host = SourceHost();
      final head = await readyHead(records),
          c = sourceController(records, head, host);
      final read = await c.prepare();
      await c.inspect(read!, confirmed: true);
      // Even a current observed source needs a confirmed workspace inspection.
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: head,
                controller: c,
              ),
            ),
          ),
        ),
      );
      expect(find.text('Review linked-source planning'), findsNothing);
      expect(c.observationCurrent, true);
      expect(host.calls, 1);
      await t.pumpWidget(const SizedBox());
      closeSource(c, head);
    },
  );

  testWidgets(
    'inspection identity replacement during review cannot navigate or save',
    (t) async {
      final records = await indexRecords(), host = SourceHost();
      final head = await readyHead(records),
          c = sourceController(records, head, host);
      final owner = c;
      final read = await owner.prepare();
      await owner.inspect(read!, confirmed: true);
      final current = ValueNotifier(inspection());
      await t.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder<ProjectInspection>(
            valueListenable: current,
            builder: (context, input, _) => Scaffold(
              body: SingleChildScrollView(
                child: ImportedLinkedCommitSourcePanel(
                  root: '/project',
                  records: records,
                  head: owner.head,
                  controller: owner,
                  inspection: input,
                ),
              ),
            ),
          ),
        ),
      );
      final before = Map<String, String>.of(records.values), calls = host.calls;
      await t.ensureVisible(find.text('Review linked-source planning'));
      await t.tap(find.text('Review linked-source planning'));
      await t.pumpAndSettle();
      current.value = inspection('changed_package');
      await t.pump();
      await t.tap(find.text('Open local plan'));
      await t.pumpAndSettle();
      expect(find.byType(ImportedPlanScreen), findsNothing);
      expect(records.values, before);
      expect(host.calls, calls);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      current.dispose();
      closeSource(owner, head);
    },
  );

  testWidgets(
    'controller replacement while dialog is open invalidates captured owner',
    (t) async {
      final records = await indexRecords(), host = SourceHost();
      final upstream = await readyHead(records),
          c = sourceController(records, upstream, host);
      final read = await c.prepare();
      await c.inspect(read!, confirmed: true);
      final selected = ValueNotifier<ImportedLinkedCommitSourceController>(c),
          input = inspection();
      await t.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder<ImportedLinkedCommitSourceController>(
            valueListenable: selected,
            builder: (context, owner, _) => Scaffold(
              body: SingleChildScrollView(
                child: ImportedLinkedCommitSourcePanel(
                  root: '/project',
                  records: records,
                  head: owner.head,
                  controller: owner,
                  inspection: input,
                ),
              ),
            ),
          ),
        ),
      );
      final before = Map<String, String>.of(records.values), calls = host.calls;
      await t.ensureVisible(find.text('Review linked-source planning'));
      await t.tap(find.text('Review linked-source planning'));
      await t.pumpAndSettle();
      final next = sourceController(records, c.head, SourceHost());
      selected.value = next;
      await t.pump();
      await t.tap(find.text('Open local plan'));
      await t.pumpAndSettle();
      expect(c.isDisposed, true);
      expect(find.byType(ImportedPlanScreen), findsNothing);
      expect(records.values, before);
      expect(host.calls, calls);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      selected.dispose();
      closeSource(next, upstream);
    },
  );

  testWidgets('disposal during app-record prepare cannot open a dialog', (
    t,
  ) async {
    final records = await indexRecords(), host = SourceHost();
    final head = await readyHead(records),
        c = sourceController(records, head, host);
    final read = await c.prepare();
    await c.inspect(read!, confirmed: true);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedLinkedCommitSourcePanel(
              root: '/project',
              records: records,
              head: c.head,
              controller: c,
              inspection: inspection(),
            ),
          ),
        ),
      ),
    );
    final gate = Completer<void>();
    records.gate = gate;
    await t.ensureVisible(find.text('Review linked-source planning'));
    await t.tap(find.text('Review linked-source planning'));
    await t.pump();
    await t.pumpWidget(const SizedBox());
    gate.complete();
    await t.pumpAndSettle();
    expect(find.text('Review linked-source planning?'), findsNothing);
    expect(t.takeException(), isNull);
    closeSource(c, c.head);
  });

  testWidgets(
    'linked plan hides proposal action even with an erroneous callback',
    (t) async {
      final records = await indexRecords(), host = SourceHost();
      final c = sourceController(records, await readyHead(records), host);
      final read = await c.prepare();
      await c.inspect(read!, confirmed: true);
      final input = inspection();
      final confirmation = await c.preparePlanning(input);
      final captured = await c.reviewPlanning(confirmation!, confirmed: true);
      final controller = ImportedPlanController(
        '/project',
        ImportedPlanStore(records, capturedLinkedCommit: captured!),
        inspection: input,
      );
      var proposals = 0;
      await t.pumpWidget(
        MaterialApp(
          home: ImportedPlanScreen(
            controller: controller,
            onCommittedProposal: () => proposals++,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.drag(find.byType(ListView), const Offset(0, -2000));
      await t.pumpAndSettle();
      expect(find.text('Review committed-source change'), findsNothing);
      expect(proposals, 0);
      expect(controller.capturedCommit, isNull);
      expect(controller.canReviewCommittedProposal, false);
      await t.pumpWidget(const SizedBox());
      closeSource(c, c.head);
    },
  );
}
