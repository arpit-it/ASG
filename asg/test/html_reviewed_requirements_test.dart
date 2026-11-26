// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_project_controller.dart';
import 'package:asg/models/html/html_reviewed_check_observation.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/html/html_project_store.dart';
import 'package:asg/services/html/html_reviewed_check_store.dart';
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/views/html_project_workspace.dart';
import 'package:asg/views/requirements_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_test.dart' as f;

class Records extends f.Records {
  bool failBoard = false;
  void Function()? beforeRead;
  @override
  String? getString(String key) {
    final callback = beforeRead;
    beforeRead = null;
    callback?.call();
    return super.getString(key);
  }

  Completer<void>? boardGate;
  @override
  Future<bool> setString(String key, String value) async {
    await boardGate?.future;
    if (failBoard) return false;
    return super.setString(key, value);
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (updates.keys.any((key) => key.startsWith('studio.requirements.v1.'))) {
      await boardGate?.future;
      if (failBoard) throw StateError('Simulated board commit failure');
    }
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
  }
}

Future<StudioProject> seed(Records records) async {
  final saved = f.saved(model: 'Original-source-model');
  final project = await HtmlReviewedProjectStore(records)
      .register(saved, 'Reviewed site', authorize: () {});
  await HtmlReviewedCheckStore(records).save(
    saved,
    HtmlReviewedCheckObservation(
      binding: HtmlReviewedCheckStore.binding(saved),
      at: DateTime.utc(2026, 11, 26),
      files: 2,
      bytes: saved.proposal.files.values.fold(
        0,
        (n, s) => n + utf8.encode(s).length,
      ),
    ),
    authorize: () {},
  );
  return project;
}

final requirement = ProjectRequirement(
  id: 'R1',
  title: 'Readable navigation',
  acceptance: 'Keyboard navigation is documented.',
);
final task = DevelopmentTask(
  id: 'T1',
  requirementId: 'R1',
  title: 'Document keyboard acceptance',
  status: TaskStatus.done,
);
Future<void> openBoard(WidgetTester tester) async {
  final button = find.widgetWithText(OutlinedButton, 'Requirements and tasks');
  await tester.scrollUntilVisible(
    button,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
  expect(find.byType(RequirementsScreen), findsOneWidget);
}

void main() {
  for (final narrow in [false, true]) {
    testWidgets(
      'reviewed requirements and manual tasks survive navigation narrow=$narrow',
      (tester) async {
        tester.view.physicalSize = Size(narrow ? 320 : 1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = Records();
        final project = await seed(records);
        final original = Map.of(records.values);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(narrow ? 2 : 1)),
              child: child!,
            ),
            home: HtmlProjectWorkspace(project: project, records: records),
          ),
        );
        expect(records.values, original);
        await openBoard(tester);
        expect(records.values, original);
        final c = tester
            .widget<RequirementsScreen>(find.byType(RequirementsScreen))
            .controller;
        expect(c.projectId, project.id);
        expect(await c.saveRequirement(requirement), true);
        expect(await c.saveTask(task), true);
        await tester.pumpAndSettle();
        final board = RequirementsStore(records).load(project.id);
        expect(board.requirements.single.title, requirement.title);
        expect(board.tasks.single.status, TaskStatus.done);
        for (final entry in original.entries) {
          expect(records.values[entry.key], entry.value);
        }
        expect(records.values.keys.toSet().difference(original.keys.toSet()), {
          RequirementsStore.key(project.id),
        });
        expect(
          () => PlanApprovalStore(records).contextFor(project),
          throwsStateError,
        );
        expect(
          () => PlanApprovalStore(records).requireCurrentApproval(project),
          throwsStateError,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(c.isDisposed, true);
        await openBoard(tester);
        final reopened = tester
            .widget<RequirementsScreen>(find.byType(RequirementsScreen))
            .controller;
        expect(reopened.board!.requirements.single.id, 'R1');
        expect(reopened.board!.tasks.single.id, 'T1');
        expect(
          find.textContaining('Task completion is a manual progress record'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        expect(reopened.isDisposed, true);
      },
    );
  }
  testWidgets('stale registration refuses entry and keeps original records', (
    tester,
  ) async {
    final records = Records();
    final project = await seed(records);
    await tester.pumpWidget(
      MaterialApp(
        home: HtmlProjectWorkspace(project: project, records: records),
      ),
    );
    records.values[HtmlReviewedProjectStore.key(project.id)] = 'corrupt';
    final before = Map.of(records.values);
    final button = find.widgetWithText(
      OutlinedButton,
      'Requirements and tasks',
    );
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byType(RequirementsScreen), findsNothing);
    expect(
      find.textContaining('Reload it before opening requirements'),
      findsOneWidget,
    );
    expect(records.values, before);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'corrupt board is surfaced without replacement or source effects',
    (tester) async {
      final records = Records();
      final project = await seed(records);
      records.values[RequirementsStore.key(project.id)] = 'broken';
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          home: HtmlProjectWorkspace(project: project, records: records),
        ),
      );
      await openBoard(tester);
      final c = tester
          .widget<RequirementsScreen>(find.byType(RequirementsScreen))
          .controller;
      expect(c.board, isNull);
      expect(c.error, contains('unreadable'));
      expect(records.values, before);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'failed and pending board saves retain source and route lifecycle',
    (tester) async {
      final records = Records();
      final project = await seed(records);
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          home: HtmlProjectWorkspace(project: project, records: records),
        ),
      );
      await openBoard(tester);
      final c = tester
          .widget<RequirementsScreen>(find.byType(RequirementsScreen))
          .controller;
      records.failBoard = true;
      expect(await c.saveRequirement(requirement), false);
      expect(c.error, isNotNull);
      expect(records.values, before);
      records.failBoard = false;
      records.boardGate = Completer<void>();
      final pending = c.saveRequirement(requirement);
      await tester.pump();
      expect(c.busy, true);
      expect(await c.saveRequirement(requirement), false);
      await tester.pumpWidget(const SizedBox());
      expect(c.isDisposed, true);
      records.boardGate!.complete();
      await pending;
      for (final entry in before.entries) {
        expect(records.values[entry.key], entry.value);
      }
      expect(tester.takeException(), isNull);
    },
  );
  for (final action in ['dispose', 'reload']) {
    test('registration read reentrant $action refuses stale entry', () async {
      final records = Records();
      final project = await seed(records);
      final c = HtmlProjectController(HtmlProjectStore(records), project);
      final saved = c.reviewed!;
      records.beforeRead = action == 'dispose' ? c.dispose : c.reload;
      expect(c.prepareReviewedRequirements(saved), false);
      if (!c.isDisposed) c.dispose();
    });
  }
  test('disposed workspace cannot authorize requirements entry', () async {
    final records = Records();
    final project = await seed(records);
    final c = HtmlProjectController(HtmlProjectStore(records), project);
    final saved = c.reviewed!;
    c.dispose();
    expect(c.prepareReviewedRequirements(saved), false);
  });
}
