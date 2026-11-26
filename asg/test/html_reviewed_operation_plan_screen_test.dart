// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:async';

import 'package:asg/models/html/html_approved_preview_attempt.dart';
import 'package:asg/services/html/html_approved_preview_attempt_store.dart';

import 'html_approved_preview_observation_test.dart' as o;
import 'html_reviewed_operation_plan_controller_test.dart' as controllers;

import 'package:asg/controllers/html_reviewed_operation_plan_controller.dart';
import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/views/html_project_workspace.dart';
import 'package:asg/views/html_reviewed_operation_plan_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_test.dart' as f;
import 'html_reviewed_plan_consent_test.dart' as g;
import 'html_reviewed_preview_test.dart' as p;

import 'package:asg/views/html_reviewed_preview_screen.dart';

Future<void> tapConsent(
  WidgetTester tester,
  String label, {
  bool settle = true,
}) async {
  tester
      .state<ScrollableState>(find.byType(Scrollable).first)
      .position
      .jumpTo(0);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
  final target = find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
  );
  await tester.scrollUntilVisible(
    target,
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.2);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
  await tester.tap(target);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

void main() {
  testWidgets(
    'narrow scaled history remains read-only and labels unknown attempts',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = f.Records();
      final consent = await g.fixture(records);
      final pin = await o.approve(consent);
      await HtmlApprovedPreviewAttemptStore(consent).reserve(pin, () {});
      final store = HtmlApprovedPreviewAttemptStore(consent);
      final handle = await store.reserve(pin, () {});
      await store.finish(
        handle,
        status: HtmlPreviewAttemptStatus.failed,
        phase: HtmlPreviewAttemptPhase.identity,
      );
      final before = Map.of(records.values);
      final controller = controllers.consentOwner(consent);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: HtmlReviewedOperationPlanScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Retained attempts: 2 of 128'),
        findsOneWidget,
      );
      expect(find.textContaining('outcome unknown'), findsOneWidget);
      expect(find.textContaining('No resume authority'), findsOneWidget);
      expect(records.values, before);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      expect(records.values, before);
    },
  );
  for (final narrow in [false, true]) {
    testWidgets(
      'explicit reviewed operation review has no writes or dispatch narrow=$narrow',
      (tester) async {
        tester.view.physicalSize = Size(narrow ? 320 : 1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = f.Records();
        final project = await HtmlReviewedProjectStore(records)
            .register(f.saved(), 'Reviewed site', authorize: () {});
        final before = Map.of(records.values);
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
        Future<void> tap(String label) async {
          tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position
              .jumpTo(0);
          await tester.pumpAndSettle();
          final target = find.ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
          );
          await tester.scrollUntilVisible(
            target,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await Scrollable.ensureVisible(
            tester.element(target),
            alignment: 0.2,
          );
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap('Review operation plan');
        final c = tester
            .widget<HtmlReviewedOperationPlanScreen>(
              find.byType(HtmlReviewedOperationPlanScreen),
            )
            .controller;
        expect(c.plan, isNull);
        expect(c.error, isNull);
        expect(records.values, before);
        await tester.scrollUntilVisible(
          find.text('Source model: unknown. No new inference.'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.text('Source model: unknown. No new inference.'),
          findsOneWidget,
        );
        await tap('Review graph');
        expect(c.plan, isNotNull);
        expect(records.values, before);
        expect(records.commits, 1);
        await tester.scrollUntilVisible(
          find.textContaining('Would serve a script-disabled passive preview'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.textContaining('Would check exact saved file identity'),
          findsOneWidget,
        );
        records.values[RequirementsStore.key(project.id)] = jsonEncode(
          RequirementsBoard(revision: 1).toJson(),
        );
        await tap('Recheck review context');
        expect(c.plan, isNull);
        expect(c.error, contains('changed'));
        expect(
          find.textContaining('Would serve a script-disabled passive preview'),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        expect(c.isDisposed, true);
      },
    );
  }
  testWidgets(
    'malformed graph retains editable buffer and source origin while fresh review recovers',
    (tester) async {
      final records = f.Records();
      final saved = f.saved(model: 'Historical-model');
      final c = HtmlReviewedOperationPlanController(
        saved: saved,
        projectName: 'Reviewed',
        requirements: RequirementsStore(records),
        authorizeSource: () {},
      );
      await tester.pumpWidget(
        MaterialApp(home: HtmlReviewedOperationPlanScreen(controller: c)),
      );
      final field = find.byType(TextField);
      await tester.enterText(field, 'bad graph');
      tester.testTextInput.hide();
      await tester.pumpAndSettle();
      Future<void> review() async {
        final target = find.text('Review graph');
        await tester.scrollUntilVisible(
          target,
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await review();
      expect(c.plan, isNull);
      expect(c.error, isNotNull);
      expect(tester.widget<TextField>(field).controller!.text, 'bad graph');
      await tester.scrollUntilVisible(
        field,
        -150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(field, HtmlReviewedOperationPlan.contract);
      tester.testTextInput.hide();
      await tester.pumpAndSettle();
      await review();
      expect(c.plan, isNotNull);
      expect(records.values, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'changed registration refuses graph review without replacing stored bytes',
    (tester) async {
      final records = f.Records();
      var fresh = true;
      final c = HtmlReviewedOperationPlanController(
        saved: f.saved(),
        projectName: 'Reviewed',
        requirements: RequirementsStore(records),
        authorizeSource: () {
          if (!fresh) throw StateError('stale');
        },
      );
      await tester.pumpWidget(
        MaterialApp(home: HtmlReviewedOperationPlanScreen(controller: c)),
      );
      fresh = false;
      final button = find.text('Review graph');
      await tester.scrollUntilVisible(
        button,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(c.plan, isNull);
      expect(c.error, isNotNull);
      expect(records.values, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
  for (final narrow in [false, true]) {
    testWidgets(
      'explicit approval and separate passive confirmation preserve source narrow=$narrow',
      (tester) async {
        tester.view.physicalSize = Size(narrow ? 320 : 1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = f.Records();
        final store = await g.fixture(records);
        final before = Map.of(records.values);
        final preview = p.Preview()
          ..pending.complete(Uri.parse('http://127.0.0.1:123/approved/'));
        final c = HtmlReviewedOperationPlanController(
          saved: store.saved,
          projectName: store.project.name,
          requirements: RequirementsStore(records),
          authorizeSource: () {},
          consentStore: store,
          previewFactory: (_) => preview,
        );
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(narrow ? 2 : 1)),
              child: child!,
            ),
            home: HtmlReviewedOperationPlanScreen(controller: c),
          ),
        );
        expect(records.values, before);
        expect(preview.starts, 0);
        await tapConsent(tester, 'Review graph');
        await tapConsent(tester, 'Approve this passive plan');
        expect(c.decision!.approved, true);
        expect(records.commits, 2);
        expect(preview.starts, 0);
        await tapConsent(tester, 'Review approved passive preview');
        expect(find.byType(HtmlReviewedPreviewScreen), findsOneWidget);
        expect(preview.starts, 0);
        await tapConsent(tester, 'Confirm script-disabled preview');
        expect(preview.starts, 1);
        await tapConsent(tester, 'Stop passive preview');
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tapConsent(tester, 'Revoke saved plan approval');
        expect(c.decision!.approved, false);
        expect(records.commits, 3);
        expect(preview.starts, 1);
        for (final e in before.entries) {
          expect(records.values[e.key], e.value);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets('saved graph is restored without implicit review or preview', (
    tester,
  ) async {
    final records = f.Records();
    final store = await g.fixture(records);
    final content = '\n${HtmlReviewedOperationPlan.contract}\n';
    await store.save(content, approved: true, authorize: () {});
    final before = Map.of(records.values);
    final c = HtmlReviewedOperationPlanController(
      saved: store.saved,
      projectName: store.project.name,
      requirements: RequirementsStore(records),
      authorizeSource: () {},
      consentStore: store,
    );
    await tester.pumpWidget(
      MaterialApp(home: HtmlReviewedOperationPlanScreen(controller: c)),
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      content,
    );
    expect(c.plan, isNull);
    expect(find.text('Approve this passive plan'), findsNothing);
    expect(records.values, before);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'corrupt decision remains visible and approval cannot overwrite its bytes',
    (tester) async {
      final records = f.Records();
      final store = await g.fixture(records);
      records.values[store.key] = 'broken';
      final c = HtmlReviewedOperationPlanController(
        saved: store.saved,
        projectName: store.project.name,
        requirements: RequirementsStore(records),
        authorizeSource: () {},
        consentStore: store,
      );
      await tester.pumpWidget(
        MaterialApp(home: HtmlReviewedOperationPlanScreen(controller: c)),
      );
      expect(c.decisionStatus, contains('unavailable'));
      await tapConsent(tester, 'Review graph');
      await tapConsent(tester, 'Approve this passive plan');
      expect(c.error, isNotNull);
      expect(records.values[store.key], 'broken');
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        HtmlReviewedOperationPlan.contract,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'pending decision UI keeps buffer and Stop retains write ownership',
    (tester) async {
      final records = f.Records();
      final store = await g.fixture(records);
      final c = HtmlReviewedOperationPlanController(
        saved: store.saved,
        projectName: store.project.name,
        requirements: RequirementsStore(records),
        authorizeSource: () {},
        consentStore: store,
      );
      await tester.pumpWidget(
        MaterialApp(home: HtmlReviewedOperationPlanScreen(controller: c)),
      );
      await tapConsent(tester, 'Review graph');
      records.gate = Completer<void>();
      await tapConsent(tester, 'Approve this passive plan', settle: false);
      expect(c.busy, true);
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, false);
      await tapConsent(tester, 'Stop decision save', settle: false);
      expect(c.busy, true);
      expect(c.notice, isNull);
      records.gate!.complete();
      await tester.pumpAndSettle();
      expect(c.busy, false);
      expect(store.read(), isNull);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        HtmlReviewedOperationPlan.contract,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
