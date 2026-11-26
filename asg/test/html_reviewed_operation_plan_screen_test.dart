// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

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

void main() {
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
}
