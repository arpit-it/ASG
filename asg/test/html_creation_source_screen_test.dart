// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/controllers/html_source_review_controller.dart';
import 'package:asg/models/html/html_creation_draft.dart';
import 'package:asg/services/html/html_source_proposer.dart';
import 'package:asg/views/html_source_review_screen.dart';
import 'package:asg/views/html_reviewed_export_screen.dart';
import 'package:asg/views/project_wizard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_creation_source_controller_test.dart' show report;
import 'html_source_draft_test.dart' show Records;
import 'html_source_proposer_test.dart' show Provider;
import 'html_source_review_test.dart' show response;
import 'html_planning_test.dart' as html;

void main() {
  testWidgets(
    'failed idea request shows actionable recovery and retries only explicitly',
    (tester) async {
      final records = Records();
      var provider = Provider();
      var calls = 0;
      final c = HtmlSourceReviewController.creation(
        draft: HtmlCreationDraft(idea: 'A local art gallery'),
        records: records,
        proposer: HtmlSourceProposer(
          createProvider: (_) {
            calls++;
            return provider;
          },
        ),
        inspectReferences: (_) async => report(),
      );
      await tester.pumpWidget(
        MaterialApp(home: HtmlSourceReviewScreen(controller: c)),
      );
      expect(
        find.textContaining(
          'Request source uses the current HTML idea, selected choices',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('from instructions alone'), findsNothing);
      final request = find.text('Request source for review');
      await tester.ensureVisible(request);
      await tester.tap(request);
      await tester.pump();
      provider.stream.add('{bad JSON');
      await provider.stream.close();
      await tester.pumpAndSettle();
      final recovery = find.textContaining(
        'Check the current idea and local model settings',
      );
      await tester.ensureVisible(recovery);
      expect(recovery, findsOneWidget);
      expect(find.textContaining('project records'), findsNothing);
      expect(calls, 1);
      expect(find.text('Export reviewed source…'), findsNothing);
      expect(records.values, isEmpty);
      provider = Provider();
      await tester.ensureVisible(request);
      await tester.tap(request);
      await tester.pump();
      expect(calls, 2);
      provider.stream.add(response());
      await provider.stream.close();
      await tester.pumpAndSettle();
      expect(c.error, isNull);
      expect(c.proposal, isNotNull);
      expect(records.values, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'wizard opens experimental idea review and cancel preserves choices without effects',
    (tester) async {
      final records = Records();
      var calls = 0;
      HtmlCreationDraft? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => ProjectWizard(
                    onOpenHtmlCreation: (draft) async {
                      opened = draft;
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => HtmlSourceReviewScreen(
                            controller: HtmlSourceReviewController.creation(
                              draft: draft,
                              records: records,
                              proposer: HtmlSourceProposer(
                                createProvider: (_) {
                                  calls++;
                                  return Provider();
                                },
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                child: const Text('New project'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('New project'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).first,
        'A portfolio for local artists',
      );
      await tester.tap(find.text('Show my options'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('HTML / CSS / JavaScript · Planned').last);
      await tester.pumpAndSettle();
      final entry = find.text('Review HTML from idea (experimental)');
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(opened?.idea, 'A portfolio for local artists');
      expect(find.byType(HtmlSourceReviewScreen), findsOneWidget);
      expect(calls, 0);
      expect(records.values, isEmpty);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(entry, findsOneWidget);
      expect(
        find.text('You want to create: A portfolio for local artists'),
        findsOneWidget,
      );
      expect(calls, 0);
      expect(records.values, isEmpty);
    },
  );

  testWidgets(
    'over-budget Unicode idea revokes consent without callback failure or stale request',
    (tester) async {
      final records = Records();
      final provider = Provider();
      var calls = 0;
      final c = HtmlSourceReviewController.creation(
        draft: HtmlCreationDraft(idea: 'Original valid portfolio'),
        records: records,
        proposer: HtmlSourceProposer(
          createProvider: (_) {
            calls++;
            return provider;
          },
        ),
        inspectReferences: (_) async => report(),
      );
      final pending = c.request('First source');
      provider.stream.add(response());
      await provider.stream.close();
      await pending;
      final first = c.proposal!;
      await tester.pumpWidget(
        MaterialApp(home: HtmlSourceReviewScreen(controller: c)),
      );
      final input = find.widgetWithText(TextField, 'HTML creation idea');
      // Below the field's grapheme count, above the domain's UTF-16 bound.
      await tester.enterText(input, '😀' * 1500);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(c.proposal, isNull);
      expect(c.lastCompletedSource, same(first));
      expect(() => c.authorizeProposal(first), throwsStateError);
      expect(c.error, isNotNull);
      await c.request('Do not use the previous valid idea');
      expect(calls, 1);
      expect(records.values, isEmpty);
      await tester.enterText(input, 'Corrected portfolio');
      await tester.pump();
      expect(c.creationDraft?.idea, 'Corrected portfolio');
      expect(c.proposal, isNull);
      expect(c.lastCompletedSource, same(first));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'controller replacement refreshes transient idea and detaches old lifecycle across registered review',
    (tester) async {
      final records = Records();
      final a = HtmlSourceReviewController.creation(
        draft: HtmlCreationDraft(idea: 'First idea'),
        records: records,
      );
      final b = HtmlSourceReviewController.creation(
        draft: HtmlCreationDraft(idea: 'Second idea'),
        records: records,
      );
      Future<void> show(HtmlSourceReviewController controller) =>
          tester.pumpWidget(
            MaterialApp(
              home: HtmlSourceReviewScreen(
                key: const ValueKey('review'),
                controller: controller,
              ),
            ),
          );
      await show(a);
      expect(
        tester
            .widget<TextField>(
              find.widgetWithText(TextField, 'HTML creation idea'),
            )
            .controller
            ?.text,
        'First idea',
      );
      await show(b);
      expect(
        tester
            .widget<TextField>(
              find.widgetWithText(TextField, 'HTML creation idea'),
            )
            .controller
            ?.text,
        'Second idea',
      );
      expect(a.isDisposed, true);
      a.changeCreationDraft(HtmlCreationDraft(idea: 'Old notification'));
      await tester.pump();
      expect(
        tester
            .widget<TextField>(
              find.widgetWithText(TextField, 'HTML creation idea'),
            )
            .controller
            ?.text,
        'Second idea',
      );
      final registered = HtmlSourceReviewController(
        project: html.project,
        records: records,
      );
      await show(registered);
      expect(
        find.widgetWithText(TextField, 'HTML creation idea'),
        findsNothing,
      );
      expect(b.isDisposed, true);
      expect(
        find.widgetWithText(TextField, 'HTML instructions'),
        findsOneWidget,
      );
      final c = HtmlSourceReviewController.creation(
        draft: HtmlCreationDraft(idea: 'Third idea'),
        records: records,
      );
      await show(c);
      expect(registered.isDisposed, true);
      expect(
        tester
            .widget<TextField>(
              find.widgetWithText(TextField, 'HTML creation idea'),
            )
            .controller
            ?.text,
        'Third idea',
      );
      expect(records.values, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final width in [320.0, 1100.0]) {
    testWidgets('explicit request and reviewed export at width $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = Records();
      final provider = Provider();
      var calls = 0;
      final c = HtmlSourceReviewController.creation(
        draft: HtmlCreationDraft(idea: 'A portfolio for local artists'),
        records: records,
        proposer: HtmlSourceProposer(
          createProvider: (_) {
            calls++;
            return provider;
          },
        ),
        inspectReferences: (_) async => report(),
      );
      await tester.pumpWidget(
        MaterialApp(home: HtmlSourceReviewScreen(controller: c)),
      );
      expect(calls, 0);
      expect(find.text('Restore saved source draft'), findsNothing);
      expect(find.text('Save source draft locally'), findsNothing);
      final request = find.text('Request source for review');
      await tester.ensureVisible(request);
      await tester.tap(request);
      await tester.pump();
      expect(calls, 1);
      provider.stream.add(response());
      await provider.stream.close();
      await tester.pumpAndSettle();
      expect(c.proposal, isNotNull);
      expect(records.values, isEmpty);
      final export = find.text('Export reviewed source…');
      await tester.scrollUntilVisible(
        export,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(export);
      await tester.pumpAndSettle();
      expect(find.byType(HtmlReviewedExportScreen), findsOneWidget);
      expect(records.values, isEmpty);
      await tester.pageBack();
      await tester.pumpAndSettle();
      final input = find.widgetWithText(TextField, 'HTML creation idea');
      await tester.scrollUntilVisible(
        input,
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(input, 'An updated portfolio');
      await tester.pumpAndSettle();
      expect(c.proposal, isNull);
      expect(c.lastCompletedSource, isNotNull);
      expect(find.text('Export reviewed source…'), findsNothing);
      final retained = find.text(
        'Last completed source (read only). Request a current review before exporting.',
      );
      await tester.scrollUntilVisible(
        retained,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(retained, findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(calls, 1);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
