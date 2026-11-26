// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/html_reviewed_project_check_controller.dart';
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/services/html/html_reviewed_check_store.dart';
import 'package:asg/services/html/html_reviewed_runner.dart';
import 'package:asg/views/html_project_workspace.dart';
import 'package:asg/views/html_reviewed_project_check_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_project_check_test.dart' as f;
import 'html_reviewed_runner_test.dart' as r;
import 'html_reviewed_registration_test.dart' as registration;

void main() {
  for (final narrow in [false, true]) {
    testWidgets(
      'reopened historical observation is readable without a new check narrow=$narrow',
      (tester) async {
        if (narrow) {
          tester.view.physicalSize = const Size(320, 600);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
        }
        final records = registration.Records();
        final checker = f.Checker();
        final preview = r.Preview();
        HtmlReviewedProjectCheckController create() =>
            HtmlReviewedProjectCheckController(
              saved: registration.saved(),
              authorizeSource: () {},
              historyStore: HtmlReviewedCheckStore(records),
              runner: HtmlReviewedRunner(checker: checker, preview: preview),
              now: () => DateTime.utc(2026, 11, 26),
            );
        var c = create();
        c.prepareReview();
        await c.confirm(c.review!);
        c.dispose();
        c = create();
        final before = Map.of(records.values);
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                textScaler: TextScaler.linear(narrow ? 2 : 1),
              ),
              child: HtmlReviewedProjectCheckScreen(controller: c),
            ),
          ),
        );
        await tester.scrollUntilVisible(
          find.text('Saved historical identity observation'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.scrollUntilVisible(
          find.textContaining('2026-11-26T00:00:00.000Z'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.textContaining('2026-11-26T00:00:00.000Z'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.textContaining('Files were not rechecked on opening.'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(checker.calls, 1);
        expect(c.result, isNull);
        expect(records.values, before);
        expect(preview.starts + preview.stops + preview.opens, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        expect(c.isDisposed, true);
      },
    );
  }
  for (final narrow in [false, true]) {
    testWidgets(
      'separate review and confirm with no preview effects narrow=$narrow',
      (tester) async {
        if (narrow) {
          tester.view.physicalSize = const Size(320, 600);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
        }
        final checker = f.Checker();
        final preview = r.Preview();
        final c = f.owner(checker, preview);
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                textScaler: TextScaler.linear(narrow ? 2 : 1),
              ),
              child: HtmlReviewedProjectCheckScreen(controller: c),
            ),
          ),
        );
        expect(checker.calls, 0);
        expect(find.text('Confirm read-only identity check'), findsNothing);
        Future<void> tap(String text) async {
          final target = find.text(text);
          await tester.scrollUntilVisible(
            target,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(target);
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap('Review identity check');
        expect(checker.calls, 0);
        expect(c.review, isNotNull);
        await tap('Confirm read-only identity check');
        expect(checker.calls, 1);
        expect(preview.starts + preview.opens + preview.stops, 0);
        await tester.scrollUntilVisible(
          find.textContaining('At the last confirmed check:'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.textContaining('Point-in-time identity only'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        expect(c.isDisposed, true);
      },
    );
  }
  testWidgets(
    'registered workspace opens independent read review and changed binding refuses confirmation',
    (tester) async {
      final records = registration.Records();
      final project = await HtmlReviewedProjectStore(
        records,
      ).register(registration.saved(), 'Registered review', authorize: () {});
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          home: HtmlProjectWorkspace(project: project, records: records),
        ),
      );
      await tester.pumpAndSettle();
      final open = find.text('Review file identity check');
      await tester.scrollUntilVisible(
        open,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(open);
      await tester.pumpAndSettle();
      final c = tester
          .widget<HtmlReviewedProjectCheckScreen>(
            find.byType(HtmlReviewedProjectCheckScreen),
          )
          .controller;
      expect(c.busy, false);
      expect(c.result, isNull);
      expect(c.review, isNull);
      expect(records.values, before);
      if (c.supported) {
        final review = find.text('Review identity check');
        await tester.ensureVisible(review);
        await tester.tap(review);
        await tester.pumpAndSettle();
        expect(c.review, isNotNull);
        records.values[HtmlReviewedProjectStore.key(project.id)] = 'corrupt';
        await c.confirm(c.review!);
        await tester.pumpAndSettle();
        expect(c.result, isNull);
        expect(c.error, isNotNull);
        expect(
          records.values[HtmlReviewedProjectStore.key(project.id)],
          'corrupt',
        );
        expect(records.commits, 1);
      }
      await tester.pumpWidget(const SizedBox());
      expect(c.isDisposed, true);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('unavailable host labels disabled read action without effects', (
    tester,
  ) async {
    final checker = f.Checker()..supported = false;
    final preview = r.Preview();
    final HtmlReviewedProjectCheckController c = f.owner(checker, preview);
    await tester.pumpWidget(
      MaterialApp(home: HtmlReviewedProjectCheckScreen(controller: c)),
    );
    expect(
      find.text('File identity checks require the macOS reviewed-source host.'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Review identity check'),
          )
          .onPressed,
      isNull,
    );
    expect(checker.calls + preview.starts + preview.opens + preview.stops, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
