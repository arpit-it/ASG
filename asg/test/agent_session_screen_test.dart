// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/controllers/agent_session_controller.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/agent_task_history_store.dart';

import '../tools/fixtures/agent_session_task_history.dart';
import '../tools/fixtures/candidate_reopen.dart'
    show CandidateReopenFixture, selectedRepairFixtureHome;

import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/views/agent_session_screen.dart';
import 'package:asg/views/project_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'candidate_request_lineage_test.dart' show lineageFixture;
import 'candidate_request_lineage_store_test.dart' show admission;

import 'package:asg/models/source_generation.dart';
import 'package:asg/services/candidate_verification_store.dart';

import 'approved_source_proposer_test.dart' show seed;
import 'agent_session_publication_test.dart' show publishedFixture;
import 'agent_session_store_test.dart' show savedRun, selection;
import 'planning_conversation_test.dart' show project;
import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;

Future<void> reveal(WidgetTester tester, Finder target, double delta) async {
  await tester.scrollUntilVisible(
    target,
    delta,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'selected repair source review returns without duplicate disposal',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: await selectedRepairFixtureHome()),
      );
      await tester.pumpAndSettle();
      final open = find.text('Open selected repair history');
      await reveal(tester, open, 200);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final unchanged = find.text('Records unchanged: true');
      await reveal(tester, unchanged, -200);
      expect(unchanged.hitTestable(), findsOneWidget);
      expect(
        find.text(
          'Writes after setup: 0 · Captures: 0 · Providers: 0 · Inspections: 0 · Tools: 0',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'repair fixture navigation and reload preserve records at narrow enlarged text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final home = await selectedRepairFixtureHome(lineageMode: true);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: home,
        ),
      );
      await tester.pumpAndSettle();
      final open = find.text('Open repair candidate lineage');
      await reveal(tester, open, 220);
      await tester.tap(open);
      await tester.pumpAndSettle();
      final link = find.text('Repair request 1 → candidate run 2');
      await reveal(tester, link, 220);
      expect(link.hitTestable(), findsOneWidget);
      expect(
        find.textContaining('Original failed run 1 · analyze'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Initial request lineage is unavailable.'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'No pending operation is recorded, but this run remains unresolved.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('fixture-result-private'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Reload sessions'));
      await tester.pumpAndSettle();
      await reveal(tester, link, 220);
      expect(link.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pageBack();
      await tester.pumpAndSettle();
      final unchanged = find.text('Records unchanged: true');
      await reveal(tester, unchanged, -220);
      expect(unchanged.hitTestable(), findsOneWidget);
      expect(
        find.text(
          'Writes after setup: 0 · Captures: 0 · Providers: 0 · Inspections: 0 · Tools: 0',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'replacement session owner loads history and retires the old owner',
    (tester) async {
      final records = AtomicRecords();
      await seed(records);
      final store = AgentSessionStore(records, project);
      final saved = await store.create('Replacement', selection(records));
      final old = AgentSessionController(store);
      final replacement = AgentSessionController(store);
      Widget screen(AgentSessionController owner) => MaterialApp(
        home: AgentSessionScreen(controller: owner, projectName: project.name),
      );
      await tester.pumpWidget(screen(old));
      await tester.pumpAndSettle();
      expect(old.sessions, isNotEmpty);
      expect(replacement.sessions, isEmpty);
      final consent = find.widgetWithText(
        CheckboxListTile,
        'Save this selection for the approved Plan',
      );
      await reveal(tester, consent, 250);
      await tester.tap(consent);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(consent).value, isTrue);
      final filter = find.widgetWithText(TextField, 'Find saved sessions');
      await reveal(tester, filter, 250);
      await tester.enterText(filter, 'previous filter');
      await tester.pumpAndSettle();
      await tester.pumpWidget(screen(old));
      expect(
        tester.widget<TextField>(filter).controller!.text,
        'previous filter',
      );
      expect(tester.widget<CheckboxListTile>(consent).value, isTrue);
      await tester.pumpWidget(screen(replacement));
      await tester.pumpAndSettle();
      expect(old.isDisposed, isTrue);
      expect(tester.widget<TextField>(filter).controller!.text, isEmpty);
      expect(tester.widget<CheckboxListTile>(consent).value, isFalse);
      expect(replacement.sessions.single.sessionId, saved.sessionId);
      expect(replacement.isDisposed, isFalse);
      await tester.pumpWidget(screen(replacement));
      expect(replacement.isDisposed, isFalse);
      await tester.pumpWidget(const SizedBox());
      expect(replacement.isDisposed, isTrue);
    },
  );
  testWidgets(
    'session finder searches saved identities without changing selection or unavailable history',
    (tester) async {
      final records = AtomicRecords();
      await seed(records);
      final store = AgentSessionStore(records, project);
      final alpha = await store.create('Alpha', selection(records));
      await store.create('Beta', selection(records));
      final damaged = await store.create('Damaged', selection(records));
      records.values[damaged.storageKey] = 'not-json';
      final controller = AgentSessionController(store)..open(alpha.sessionId);
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          home: AgentSessionScreen(
            controller: controller,
            projectName: project.name,
          ),
        ),
      );
      final field = find.widgetWithText(TextField, 'Find saved sessions');
      await reveal(tester, field, 250);
      await tester.enterText(field, ' ALPHA ');
      await tester.pumpAndSettle();
      expect(find.text('Saved sessions: 1 of 2 shown'), findsOneWidget);
      expect(controller.selected!.sessionId, 'Alpha');
      await tester.enterText(field, 'absent-session');
      await tester.pumpAndSettle();
      await reveal(tester, find.textContaining('No saved sessions match'), 150);
      await reveal(tester, find.text('Saved sessions: 0 of 2 shown'), -150);
      expect(find.text('Saved sessions: 0 of 2 shown'), findsOneWidget);
      await reveal(
        tester,
        find.textContaining('Session Damaged is unavailable.'),
        150,
      );
      expect(controller.selected!.sessionId, 'Alpha');
      await reveal(tester, field, -150);
      for (final query in [
        alpha.tasks.items.first.id.toUpperCase(),
        alpha.tasks.items.first.requirementId.toLowerCase(),
      ]) {
        await tester.enterText(field, query);
        await tester.pumpAndSettle();
        expect(find.text('Saved sessions: 2 of 2 shown'), findsOneWidget);
      }
      await tester.enterText(field, 'Beta');
      await tester.pumpAndSettle();
      expect(find.text('Saved sessions: 1 of 2 shown'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear session search'));
      await tester.pumpAndSettle();
      expect(find.text('Saved sessions: 2 of 2 shown'), findsOneWidget);
      expect(records.values, before);
      expect(controller.selected!.sessionId, 'Alpha');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('session finder remains usable at narrow doubled text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final records = AtomicRecords();
    await seed(records);
    final store = AgentSessionStore(records, project);
    await store.create('compact', selection(records));
    final controller = AgentSessionController(store);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: AgentSessionScreen(
          controller: controller,
          projectName: project.name,
        ),
      ),
    );
    final field = find.widgetWithText(TextField, 'Find saved sessions');
    await reveal(tester, field, 250);
    await tester.enterText(field, 'missing');
    await tester.pumpAndSettle();
    await reveal(tester, find.textContaining('No saved sessions match'), 200);
    expect(tester.takeException(), isNull);
    await reveal(tester, find.byTooltip('Clear session search'), -200);
    await tester.tap(find.byTooltip('Clear session search'));
    await tester.pumpAndSettle();
    expect(find.text('Saved sessions: 1 of 1 shown'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'recovery focus hides finished runs without changing saved records',
    (tester) async {
      final f = await publishedFixture();
      final records = f.fixture.records;
      final store = AgentSessionStore(records, project);
      final controller = AgentSessionController(store)
        ..open(f.session.sessionId);
      expect(controller.runStatuses, hasLength(2));
      expect(controller.runsNeedingAttention, hasLength(1));
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          home: AgentSessionScreen(
            controller: controller,
            projectName: project.name,
          ),
        ),
      );
      final toggle = find.text('Show only runs needing attention');
      await reveal(tester, toggle, 250);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await reveal(tester, find.textContaining('Showing 1 of 2'), 200);
      expect(find.textContaining('No saved runs need attention'), findsNothing);
      expect(find.textContaining('Run ${f.run.number} —'), findsNothing);
      await reveal(tester, toggle, -200);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await reveal(tester, find.textContaining('Showing 2 of 2'), 200);
      expect(records.values, before);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('recovery focus retains unresolved evidence', () async {
    final records = AtomicRecords();
    await seed(records);
    final store = AgentSessionStore(records, project);
    final initial = await store.create('attention', selection(records));
    final run = await savedRun(records);
    final session = await store.observeRun(initial, 'Tanalyze', run);
    final controller = AgentSessionController(store)..open(session.sessionId);
    final before = Map.of(records.values);
    expect(controller.runsNeedingAttention, hasLength(1));
    expect(controller.runsNeedingAttention.single.lifecycleUnresolved, isTrue);
    expect(records.values, before);
    records.values.remove('studio.agentExecution.v1.candidate-${project.id}-1');
    final unavailable = Map.of(records.values);
    controller.load();
    expect(controller.runsNeedingAttention, hasLength(1));
    expect(controller.runsNeedingAttention.single.available, isFalse);
    expect(records.values, unavailable);
    controller.dispose();
  });

  test('labelled lineage fixture preserves exact initial reference and stays read-only', () async {
    final f = await CandidateReopenFixture.create(lineageMode: true);
    final controller = AgentSessionController(
      AgentSessionStore(f.uiRecords, TaskHistoryFixture.project),
    )..open('recoverable');
    expect(controller.error, isNull);
    final status = controller.runStatuses.single;
    expect(status.initialLineage!.request.number, 1);
    expect(
      status.initialLineage!.request.modelRequest.model,
      'supplied-lineage-model',
    );
    expect(f.unchanged, isTrue);
    expect(f.effectAttempts, 0);
    controller.dispose();
  });

  testWidgets(
    'production overview shows exact initial request at 320px enlarged text without effects',
    (tester) async {
      final f = await lineageFixture(formatted: true);
      final journal = CandidateVerificationStore(f.records, project.id);
      await journal.start(
        f.basis.prepared.copy(
          phase: SourceGenerationPhase.verifying,
          steps: [],
        ),
        () {},
        sessionAdmission: admission(f),
        reopenBasis: f.basis,
        initialRequestOrigin: f.origin,
      );
      final controller = AgentSessionController(
        AgentSessionStore(f.records, project),
      )..open(f.request.sessionId);
      final before = Map.of(f.records.values);
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: AgentSessionScreen(
            controller: controller,
            projectName: project.name,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.text('Initial request 1 → candidate run 1'),
        300,
      );
      expect(find.text('Initial request 1 → candidate run 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(f.records.values, before);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'overview shows exact retained authored-check decision separately from publication',
    (tester) async {
      final f = await CandidateReopenFixture.create(decisionMode: true);
      final parent = AgentSessionController(
        AgentSessionStore(f.uiRecords, TaskHistoryFixture.project),
      )..open('published');
      final number = parent.selected!.dispatches.last.runNumber;
      final review = parent.createPublishedTaskEvidence(number)!..load();
      review.setConsent(true);
      expect(await review.confirm(), isTrue);
      expect(review.decision, isNotNull);
      review.dispose();
      await f.replaceNamedObservation();
      await f.withdrawPublishedSession();
      parent.open('published');
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      expect(f.retainedDecisions, 1);
      expect(f.fixtureMutations, 2);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: AgentSessionScreen(
            controller: parent,
            projectName: 'Decision overview regression',
          ),
        ),
      );
      await reveal(
        tester,
        find.textContaining('Published candidate for Tresolve.'),
        250,
      );
      expect(
        find.textContaining(
          'Recorded authored-check decision for Tresolve at run $number',
        ),
        findsOneWidget,
      );
      expect(f.decisionRecords.decisionCommits, 1);
      expect(f.decisionRecords.unexpectedWrites, 0);
      expect(f.inspections, 0);
      expect(f.effectAttempts, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'return from actual decision confirmation refreshes only the selected overview',
    (tester) async {
      final f = await CandidateReopenFixture.create(decisionMode: true);
      final parent = AgentSessionController(
        AgentSessionStore(f.uiRecords, TaskHistoryFixture.project),
      )..open('published');
      final number = parent.selected!.dispatches.last.runNumber;
      await tester.pumpWidget(
        MaterialApp(
          home: AgentSessionScreen(
            controller: parent,
            projectName: 'Return regression',
          ),
        ),
      );
      final choices = Set.of(parent.selectedTaskIds);
      final review = find.byKey(ValueKey('review-published-task-$number'));
      await reveal(tester, review, 250);
      await tester.tap(review);
      await tester.pumpAndSettle();
      await reveal(tester, find.byType(CheckboxListTile), 250);
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      final save = find.text('Record authored-check completion decision');
      await reveal(tester, save, 200);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(f.retainedDecisions, 1);
      await tester.pageBack();
      await tester.pumpAndSettle();
      final summary = find.textContaining(
        'Recorded authored-check decision for Tresolve at run $number',
      );
      await reveal(tester, summary, 200);
      expect(summary, findsOneWidget);
      expect(parent.selectedTaskIds, choices);
      expect(f.decisionRecords.decisionCommits, 1);
      expect(f.decisionRecords.unexpectedWrites, 0);
      expect(f.inspections, 0);
      expect(f.effectAttempts, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('labelled decision fixture permits one scoped decision and retains it after supplied evidence changes', () async {
    final f = await CandidateReopenFixture.create(decisionMode: true);
    final parent = AgentSessionController(
      AgentSessionStore(f.uiRecords, TaskHistoryFixture.project),
    )..open('published');
    final number = parent.selected!.dispatches.last.runNumber;
    final c = parent.createPublishedTaskEvidence(number)!..load();
    expect(c.canConsent, isTrue);
    expect(await c.confirm(), isFalse);
    expect(f.decisionRecords.decisionCommits, 0);
    c.setConsent(true);
    expect(await c.confirm(), isTrue);
    final fingerprint = c.decision!.fingerprint;
    expect(f.decisionRecords.decisionCommits, 1);
    expect(f.originalRecordsUnchanged, isTrue);
    expect(f.retainedDecisions, 1);
    c.load();
    expect(c.decision!.fingerprint, fingerprint);
    expect(f.decisionRecords.decisionCommits, 1);
    await f.replaceNamedObservation();
    c.load();
    expect(c.decision!.fingerprint, fingerprint);
    expect(c.evidence!.criteria.first.verdict, contains('not verified'));
    await f.withdrawPublishedSession();
    parent.open('published');
    final withdrawn = parent.createPublishedTaskEvidence(number)!..load();
    expect(withdrawn.decision!.fingerprint, fingerprint);
    expect(withdrawn.canConsent, isFalse);
    expect(f.fixtureMutations, 2);
    expect(f.decisionRecords.unexpectedWrites, 0);
    expect(f.records.writeAttempts, 0);
    expect(f.inspections, 0);
    expect(f.effectAttempts, 0);
    withdrawn.dispose();
    c.dispose();
    parent.dispose();
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'labelled supplied publication fixture retains read-only projected history',
    () async {
      final f = await CandidateReopenFixture.create();
      final controller = AgentSessionController(
        AgentSessionStore(f.records, TaskHistoryFixture.project),
      );
      controller.open('published');
      expect(controller.selected!.cancellationRequested, isTrue);
      expect(controller.runStatuses.last.publication, isNotNull);
      final review = controller.createPublishedTaskEvidence(
        controller.runStatuses.last.reference.runNumber,
      )!;
      review.load();
      expect(review.error, isNull);
      expect(review.evidence!.criteria, hasLength(4));
      expect(
        review.evidence!.criteria.first.verdict,
        contains('verified against authored named tests'),
      );
      review.dispose();
      expect(f.records.writeAttempts, 0);
      expect(f.unchanged, isTrue);
      expect(f.effectAttempts, 0);
      controller.dispose();
    },
  );

  testWidgets(
    'published task has an explicit read-only acceptance evidence review entry',
    (tester) async {
      final f = await publishedFixture();
      final controller = AgentSessionController(
        AgentSessionStore(f.fixture.records, project),
      )..open(f.session.sessionId);
      final before = Map.of(f.fixture.records.values);
      await tester.pumpWidget(
        MaterialApp(
          home: AgentSessionScreen(
            controller: controller,
            projectName: project.name,
          ),
        ),
      );
      await reveal(
        tester,
        find.textContaining('Published candidate for Tanalyze'),
        250,
      );
      expect(
        find.widgetWithText(OutlinedButton, 'Review published task evidence'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'The saved run is finished; this does not prove task completion or process cleanup',
        ),
        findsOneWidget,
      );
      expect(f.fixture.records.values, before);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'published candidate remains a read-only observation at narrow enlarged text after withdrawal',
    (tester) async {
      final f = await publishedFixture();
      final records = f.fixture.records;
      final store = AgentSessionStore(records, project);
      final session = await store.requestCancellation(f.session);
      final controller = AgentSessionController(store)..open(session.sessionId);
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: AgentSessionScreen(
            controller: controller,
            projectName: project.name,
          ),
        ),
      );
      await reveal(
        tester,
        find.byKey(const ValueKey('session-recovery-summary')),
        250,
      );
      expect(
        find.textContaining('this does not prove processes stopped'),
        findsOneWidget,
      );
      await reveal(
        tester,
        find.textContaining('Published candidate for Tanalyze'),
        250,
      );
      expect(
        find.textContaining('separately from task completion'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      expect(records.values, before);
      records.values[f.publication.storageKey] = '{invalid-publication';
      final changed = Map.of(records.values);
      controller.open(session.sessionId);
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.textContaining('Publication evidence is unavailable'),
        250,
      );
      expect(
        find.textContaining('Published candidate for Tanalyze'),
        findsNothing,
      );
      expect(records.values, changed);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'unfinished saved run without a pending operation stays visibly unresolved',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = AtomicRecords();
      await seed(records);
      final store = AgentSessionStore(records, project);
      final initial = await store.create('idle-overview', selection(records));
      final run = await savedRun(records);
      final session = await store.observeRun(initial, 'Tanalyze', run);
      // Saved idle-run fixture: no operation is marked pending, while the
      // retained run/checkpoint remain unfinished/executing.
      final journal = CandidateVerificationStore(records, project.id);
      final raw =
          jsonDecode(records.values[journal.key]!) as Map<String, dynamic>;
      ((raw['runs'] as List).single['snapshot']
              as Map<String, dynamic>)['pendingOperation'] =
          '';
      records.values[journal.key] = jsonEncode(raw);
      final controller = AgentSessionController(store)..open(session.sessionId);
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: AgentSessionScreen(
            controller: controller,
            projectName: project.name,
          ),
        ),
      );
      await reveal(
        tester,
        find.textContaining('but this run remains unresolved'),
        250,
      );
      expect(
        find.textContaining('This does not prove that processes stopped'),
        findsOneWidget,
      );
      expect(find.textContaining('The saved run is finished'), findsNothing);
      await reveal(
        tester,
        find.byKey(const ValueKey('session-recovery-summary')),
        -250,
      );
      expect(
        find.textContaining('Saved recovery summary: 1 unresolved runs'),
        findsOneWidget,
      );
      expect(records.values, before);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'narrow enlarged saved overview distinguishes unresolved and unavailable evidence',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = AtomicRecords();
      await seed(records);
      final store = AgentSessionStore(records, project);
      final initial = await store.create('overview-screen', selection(records));
      final run = await savedRun(records);
      final session = await store.observeRun(initial, 'Tanalyze', run);
      final controller = AgentSessionController(store)..open(session.sessionId);
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: AgentSessionScreen(
            controller: controller,
            projectName: project.name,
          ),
        ),
      );
      await reveal(
        tester,
        find.textContaining('Unresolved operation: resolve'),
        250,
      );
      expect(find.textContaining('checkpoint: executing'), findsOneWidget);
      await reveal(
        tester,
        find.byKey(const ValueKey('session-recovery-summary')),
        -250,
      );
      expect(
        find.textContaining(
          'Saved recovery summary: 1 unresolved runs; 0 runs with unavailable evidence.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      expect(records.values, before);
      records.values.remove(
        'studio.agentExecution.v1.candidate-${project.id}-1',
      );
      controller.load();
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.textContaining('Run evidence is unavailable'),
        250,
      );
      expect(
        find.textContaining('Unresolved operation: resolve'),
        findsNothing,
      );
      await reveal(
        tester,
        find.byKey(const ValueKey('session-recovery-summary')),
        -250,
      );
      expect(
        find.textContaining(
          'Saved recovery summary: 0 unresolved runs; 1 runs with unavailable evidence.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'explicit use returns selected session without dispatch or storage writes',
    (tester) async {
      final records = AtomicRecords();
      await seed(records);
      final controller = AgentSessionController(
        AgentSessionStore(records, project),
        createSessionId: () => 'selected-route',
      );
      controller.load();
      await controller.create(approved: true);
      final before = Map.of(records.values);
      Object? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await Navigator.of(context).push(
                    MaterialPageRoute<Object>(
                      builder: (_) => AgentSessionScreen(
                        controller: controller,
                        projectName: project.name,
                      ),
                    ),
                  );
                },
                child: const Text('Choose session'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Choose session'));
      await tester.pumpAndSettle();
      expect(selected, isNull);
      await reveal(tester, find.text('Use session for source review'), 250);
      await tester.tap(find.text('Use session for source review'));
      await tester.pumpAndSettle();
      expect(selected, isNotNull);
      expect(records.values, before);
      expect(find.text('Choose session'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '320px enlarged consent/create/cancel and reopen remain explicit',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final records = AtomicRecords();
      await seed(records);
      final store = AgentSessionStore(records, project);
      final controller = AgentSessionController(
        store,
        createSessionId: () => 'session-ui',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 600),
              textScaler: TextScaler.linear(2),
            ),
            child: AgentSessionScreen(
              controller: controller,
              projectName: project.name,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.text('Save this selection for the approved Plan'),
        200,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save this selection for the approved Plan'));
      await tester.pump();
      await reveal(tester, find.text('Create saved session'), 100);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create saved session'));
      await tester.pumpAndSettle();
      expect(controller.selected!.sessionId, 'session-ui');
      expect(store.sessionIds(), ['session-ui']);
      await reveal(tester, find.text('Request session cancellation'), 250);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Request session cancellation'));
      await tester.pumpAndSettle();
      expect(controller.selected!.cancellationRequested, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      expect(controller.isDisposed, isTrue);
      final before = Map.of(records.values);
      final reopened = AgentSessionController(store);
      await tester.pumpWidget(
        MaterialApp(
          home: AgentSessionScreen(
            controller: reopened,
            projectName: project.name,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.text('Open session-ui — cancellation requested'),
        200,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open session-ui — cancellation requested'));
      await tester.pump();
      expect(reopened.selected!.cancellationRequested, isTrue);
      expect(records.values, before);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('revoked approval retains history without auto retry', (
    tester,
  ) async {
    final records = AtomicRecords();
    await seed(records);
    final store = AgentSessionStore(records, project);
    final value = await store.create('older', [
      'Tresolve',
      'Tanalyze',
      'Ttest',
      'Tbuild',
    ]);
    await PlanApprovalStore(records)
        .save(project, ConversationStore(records).load(project.id), false);
    final controller = AgentSessionController(store);
    final before = Map.of(records.values);
    await tester.pumpWidget(
      MaterialApp(
        home: AgentSessionScreen(
          controller: controller,
          projectName: project.name,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Approve the current Plan'), findsOneWidget);
    expect(find.text('Create saved session'), findsNothing);
    await tester.tap(find.text('Open older'));
    await tester.pump();
    expect(controller.selected!.sessionId, value.sessionId);
    expect(records.values, before);
    expect(tester.takeException(), isNull);
  });

  testWidgets('workspace entry opens saved sessions without changing records', (
    tester,
  ) async {
    final records = AtomicRecords();
    await seed(records);
    await tester.pumpWidget(
      MaterialApp(
        home: ProjectWorkspace(project: project, records: records),
      ),
    );
    await tester.pumpAndSettle();
    final before = Map.of(records.values);
    await tester.tap(find.byTooltip('Saved work sessions'));
    await tester.pumpAndSettle();
    expect(find.text('Saved work sessions'), findsOneWidget);
    expect(records.values, before);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'failed save is visible and retains consent without automatic publication',
    (tester) async {
      final records = AtomicRecords();
      await seed(records);
      final store = AgentSessionStore(records, project);
      final controller = AgentSessionController(
        store,
        createSessionId: () => 'failed-ui',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: AgentSessionScreen(
            controller: controller,
            projectName: project.name,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final before = Map.of(records.values);
      records.failCommit = true;
      await reveal(
        tester,
        find.text('Save this selection for the approved Plan'),
        200,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save this selection for the approved Plan'));
      await tester.pump();
      await reveal(tester, find.text('Create saved session'), 100);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create saved session'));
      await tester.pumpAndSettle();
      expect(controller.error, contains('could not be confirmed'));
      expect(records.values, before);
      await reveal(
        tester,
        find.textContaining('Session update could not be confirmed'),
        -200,
      );
      await tester.pumpAndSettle();
      expect(
        find
            .textContaining('Session update could not be confirmed')
            .hitTestable(),
        findsOneWidget,
      );
      records.failCommit = false;
      await tester.pumpAndSettle();
      expect(records.values, before);
      expect(tester.takeException(), isNull);
    },
  );
  for (final id in ['unknown', 'late-result']) {
    testWidgets(
      '320px enlarged task observations are truthful and read-only: $id',
      (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final fixture = await TaskHistoryFixture.create();
        final controller = AgentSessionController(
          AgentSessionStore(fixture.records, TaskHistoryFixture.project),
        )..open(id);
        final count = id == 'unknown' ? 5 : 6;
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: AgentSessionScreen(
              controller: controller,
              projectName: TaskHistoryFixture.project.name,
            ),
          ),
        );
        await reveal(tester, find.text('Task observations ($count)'), 250);
        await tester.tap(find.text('Task observations ($count)'));
        await tester.pumpAndSettle();
        expect(find.text('1. Verification admitted'), findsOneWidget);
        expect(
          find.text('3. Resolve dependencies — recorded exit 0'),
          findsOneWidget,
        );
        expect(controller.selected!.cancellationRequested, isTrue);
        expect(
          find.text('Session withdrawal recorded'),
          id == 'late-result' ? findsOneWidget : findsNothing,
        );
        final finalText = id == 'unknown'
            ? 'Run tests has no saved result. Its outcome is unknown.'
            : '6. Verification attempt finished';
        await reveal(tester, find.text(finalText), 220);
        expect(find.text(finalText).hitTestable(), findsOneWidget);
        if (id == 'late-result') {
          expect(
            tester.getTopLeft(find.text('Session withdrawal recorded')).dy,
            lessThan(
              tester.getTopLeft(find.text('5. Run tests — recorded exit 0')).dy,
            ),
          );
        }
        expect(find.textContaining('fixture-result-private'), findsNothing);
        expect(find.textContaining('```asg-build'), findsNothing);
        expect(find.textContaining('Build Flutter web — intent'), findsNothing);
        expect(fixture.records.writeAttempts, 0);
        expect(fixture.unchanged, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'legacy and corrupt task details do not erase retained run facts',
    (tester) async {
      final fixture = await TaskHistoryFixture.create();
      final store = AgentSessionStore(
        fixture.records,
        TaskHistoryFixture.project,
      );
      final controller = AgentSessionController(store)..open('legacy');
      await tester.pumpWidget(
        MaterialApp(
          home: AgentSessionScreen(
            controller: controller,
            projectName: 'Fixture',
          ),
        ),
      );
      await reveal(
        tester,
        find.text('Task observations are unavailable for this saved run.'),
        250,
      );
      expect(find.textContaining('Unresolved operation: test'), findsOneWidget);
      controller.open('unknown');
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Task observations (5)'), 250);
      fixture.records.values[AgentTaskHistoryStore(
            fixture.records,
            TaskHistoryFixture.project.id,
          ).keyFor(1)] =
          '{private-history-token';
      final before = Map.of(fixture.records.values);
      controller.load();
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.text('Task observations are unavailable for this saved run.'),
        250,
      );
      expect(find.textContaining('Unresolved operation: test'), findsOneWidget);
      expect(find.textContaining('private-history-token'), findsNothing);
      expect(find.text('Task observations (5)'), findsNothing);
      expect(fixture.records.values, before);
      expect(fixture.records.writeAttempts, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
