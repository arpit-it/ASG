// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/models/html/html_reference_report.dart';
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/views/html_project_workspace.dart';
import 'package:asg/views/html_reviewed_project_reference_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_project_reference_test.dart' as f;
import 'html_reviewed_registration_test.dart' as registration;

void main() {
  for (final narrow in [false, true]) {
    testWidgets(
      'explicit saved snapshot analysis and bounded findings narrow=$narrow',
      (tester) async {
        if (narrow) {
          tester.view.physicalSize = const Size(320, 600);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
        }
        final inspect = f.Inspector()
          ..value = HtmlReferenceReport(
            elements: 3,
            references: 102,
            findings: 102,
            messages: List.generate(100, (i) => 'Recorded finding $i'),
          );
        final c = f.owner(inspect);
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                textScaler: TextScaler.linear(narrow ? 2 : 1),
              ),
              child: HtmlReviewedProjectReferenceScreen(controller: c),
            ),
          ),
        );
        expect(inspect.calls, 0);
        expect(c.report, isNull);
        final analyze = find.text('Analyze saved references');
        await tester.scrollUntilVisible(
          analyze,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(analyze);
        await tester.tap(analyze);
        await tester.pumpAndSettle();
        expect(inspect.calls, 1);
        expect(c.report!.messages.length, 100);
        expect(c.report!.truncated, true);
        await tester.scrollUntilVisible(
          find.text('Only the first 100 findings are shown.'),
          300,
          maxScrolls: 150,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.text('Only the first 100 findings are shown.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        expect(c.isDisposed, true);
      },
    );
  }
  testWidgets(
    'zero findings is advisory and a failed retry identifies retained report',
    (tester) async {
      final inspect = f.Inspector()
        ..value = HtmlReferenceReport(
          elements: 3,
          references: 0,
          findings: 0,
          messages: [],
        );
      final c = f.owner(inspect);
      await tester.pumpWidget(
        MaterialApp(home: HtmlReviewedProjectReferenceScreen(controller: c)),
      );
      final analyze = find.text('Analyze saved references');
      await tester.ensureVisible(analyze);
      await tester.tap(analyze);
      await tester.pumpAndSettle();
      final verdict = find.textContaining('No listed reference findings');
      await tester.scrollUntilVisible(
        verdict,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(verdict, findsOneWidget);
      expect(
        find.textContaining('This is not a safety or syntax verdict'),
        findsOneWidget,
      );
      inspect.fail = true;
      await c.analyze();
      await tester.pumpAndSettle();
      expect(c.retained, true);
      await tester.scrollUntilVisible(
        find.text(
          'Previous report retained; a new result has not been published.',
        ),
        -150,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.text(
          'Previous report retained; a new result has not been published.',
        ),
        findsOneWidget,
      );
      expect(c.report!.findings, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'restored workspace opens diagnostics without analysis; changed binding refuses request',
    (tester) async {
      final records = registration.Records();
      final p = await HtmlReviewedProjectStore(records)
          .register(registration.saved(), 'Saved references', authorize: () {});
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          home: HtmlProjectWorkspace(project: p, records: records),
        ),
      );
      await tester.pumpAndSettle();
      final open = find.text('Inspect saved-source references');
      await tester.scrollUntilVisible(
        open,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(open);
      await tester.pumpAndSettle();
      final c = tester
          .widget<HtmlReviewedProjectReferenceScreen>(
            find.byType(HtmlReviewedProjectReferenceScreen),
          )
          .controller;
      expect(c.busy, false);
      expect(c.report, isNull);
      expect(records.values, before);
      records.values[HtmlReviewedProjectStore.key(p.id)] = 'corrupt';
      await c.analyze();
      await tester.pumpAndSettle();
      expect(c.report, isNull);
      expect(c.error, isNotNull);
      expect(records.values[HtmlReviewedProjectStore.key(p.id)], 'corrupt');
      expect(records.commits, 1);
      await tester.pumpWidget(const SizedBox());
      expect(c.isDisposed, true);
      expect(tester.takeException(), isNull);
    },
  );
}
