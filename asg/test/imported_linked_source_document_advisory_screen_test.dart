// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_source_document_advisory_screen.dart';
import 'package:asg/views/imported_linked_commit_source_panel.dart';
import 'package:asg/controllers/imported_linked_source_document_advisory_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/views/project_instruction_panel.dart';
import 'package:asg/models/project_inspection.dart';

import 'imported_linked_source_document_advisory_controller_test.dart'
    show jointControllerFixture;
import 'imported_linked_commit_source_controller_test.dart'
    show sourceInspection;
import 'imported_advisory_test.dart' show AdvisoryProvider;

Future<void> settleJoint(
  WidgetTester tester,
  ImportedLinkedSourceDocumentAdvisoryController c,
  ImportedLinkedCommitSourceController source,
) async {
  await tester.pumpWidget(const SizedBox());
  c.dispose();
  source.dispose();
  source.head.dispose();
  source.head.workfile.dispose();
  source.head.workfile.index.dispose();
  await tester.pump();
  await tester.pump();
}

void main() {
  for (final plan in [false, true]) {
    final label = plan
        ? 'Review joint change plan'
        : 'Review joint question context';
    testWidgets(
      '$label ignores covered and disposed callbacks and permits retry',
      (tester) async {
        final (r, source, _, host, c) = await jointControllerFixture();
        final reads = host.reads;
        await tester.pumpWidget(
          MaterialApp(
            home: ImportedLinkedSourceDocumentAdvisoryScreen(
              source: source,
              inspection: sourceInspection,
              records: r,
              controller: c,
            ),
          ),
        );

        VoidCallback entry() => plan
            ? tester
                  .widget<OutlinedButton>(
                    find.widgetWithText(OutlinedButton, label),
                  )
                  .onPressed!
            : tester
                  .widget<FilledButton>(
                    find.widgetWithText(FilledButton, label),
                  )
                  .onPressed!;
        final navigator = Navigator.of(tester.element(find.text(label)));
        final stale = entry();
        stale();
        await tester.pumpAndSettle();
        expect(navigator.canPop(), isTrue);
        stale();
        await tester.pumpAndSettle();
        navigator.pop();
        await tester.pumpAndSettle();
        expect(navigator.canPop(), isFalse);
        expect(find.text(label), findsOneWidget);
        final retry = entry();
        retry();
        await tester.pumpAndSettle();
        expect(navigator.canPop(), isTrue);
        expect(host.reads, reads);
        await settleJoint(tester, c, source);
        expect(retry, returnsNormally);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'explicit joint plan entry opens nonexecuting review without new reads',
    (tester) async {
      final (r, source, _, host, c) = await jointControllerFixture();
      final reads = host.reads;
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedLinkedSourceDocumentAdvisoryScreen(
            source: source,
            inspection: sourceInspection,
            records: r,
            controller: c,
          ),
        ),
      );
      await tester.ensureVisible(find.text('Review joint change plan'));
      await tester.tap(find.text('Review joint change plan'));
      await tester.pumpAndSettle();
      expect(find.text('Imported project plan'), findsOneWidget);
      expect(
        find.text('Review separately captured repository documents'),
        findsOneWidget,
      );
      expect(find.text('Review committed-source change'), findsNothing);
      expect(find.text('Review linked-source comparison'), findsNothing);
      expect(host.reads, reads);
      await settleJoint(tester, c, source);
    },
  );
  testWidgets(
    'production source entry opens joint review without reading documents or sending',
    (tester) async {
      final (r, source, _, host, c) = await jointControllerFixture(
        readDocuments: false,
      );
      final initialReads = host.reads;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: source.root,
                records: r,
                head: source.head,
                controller: source,
                inspection: sourceInspection,
              ),
            ),
          ),
        ),
      );
      await tester.ensureVisible(find.text('Ask with repository documents'));
      await tester.tap(find.text('Ask with repository documents'));
      await tester.pumpAndSettle();
      expect(
        find.text('Review source with repository documents'),
        findsOneWidget,
      );
      expect(host.reads, initialReads);
      final opened = tester
          .widget<ProjectInstructionPanel>(find.byType(ProjectInstructionPanel))
          .controller!;
      expect(opened.findings, isNull);
      expect(opened.busy, false);
      expect(opened.error, isNull);
      expect(find.text('Review joint question context'), findsOneWidget);
      await settleJoint(tester, c, source);
    },
  );
  testWidgets(
    'separate document read and final sharing are both required for joint question',
    (tester) async {
      final provider = AdvisoryProvider();
      final (r, source, docs, host, c) = await jointControllerFixture(
        readDocuments: false,
        createProvider: (_) => provider,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedLinkedSourceDocumentAdvisoryScreen(
            source: source,
            inspection: sourceInspection,
            records: r,
            controller: c,
          ),
        ),
      );
      expect(host.reads, 0);
      expect(provider.calls, 0);
      await tester.tap(find.text('Review selected documents'));
      await tester.pumpAndSettle();
      expect(find.text('Confirm document read'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.reads, 0);
      expect(c.canPrepare, false);
      await tester.tap(find.text('Review selected documents'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read selected files'));
      await tester.pumpAndSettle();
      expect(host.reads, 1);
      expect(docs.canPreparePlan, true);
      expect(provider.calls, 0);
      await tester.ensureVisible(find.text('Review joint question context'));
      await tester.tap(find.text('Review joint question context'));
      await tester.pumpAndSettle();
      expect(provider.calls, 0);
      expect(find.textContaining('Document context SHA-256:'), findsOneWidget);
      expect(
        find.textContaining('Repository document: AGENTS.md'),
        findsOneWidget,
      );
      await tester.enterText(
        find.byType(TextField),
        'Explain this source under the captured repository guidance',
      );
      await tester.scrollUntilVisible(
        find.text('Review and send question'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Review and send question'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('This sends BOTH selected historical source'),
        findsOneWidget,
      );
      expect(provider.calls, 0);
      await tester.tap(find.text('Send question'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pumpAndSettle();
      expect(provider.calls, 1);
      expect(provider.prompt, contains('AGENTS.md'));
      expect(provider.prompt, contains('lib/main.dart'));
      await settleJoint(tester, c, source);
    },
  );
  testWidgets(
    'widget identity replacement retires old document owner without automatic read',
    (tester) async {
      final (r, source, docs, _, c) = await jointControllerFixture(
        readDocuments: false,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedLinkedSourceDocumentAdvisoryScreen(
            source: source,
            inspection: sourceInspection,
            records: r,
            controller: c,
          ),
        ),
      );
      final changed = ProjectInspection(
        root: sourceInspection.root,
        packageName: sourceInspection.packageName,
        dartSdk: sourceInspection.dartSdk,
        runners: sourceInspection.runners,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedLinkedSourceDocumentAdvisoryScreen(
            source: source,
            inspection: changed,
            records: r,
          ),
        ),
      );
      await tester.pump();
      expect(c.isDisposed, true);
      expect(docs.isDisposed, true);
      final fresh = tester
          .widget<ProjectInstructionPanel>(find.byType(ProjectInstructionPanel))
          .controller!;
      expect(fresh, isNot(same(docs)));
      expect(fresh.findings, isNull);
      expect(fresh.busy, false);
      expect(fresh.error, isNull);
      await settleJoint(tester, c, source);
    },
  );
}
