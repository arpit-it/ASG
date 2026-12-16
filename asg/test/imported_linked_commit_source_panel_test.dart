// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_commit_source_panel.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_linked_commit_source_controller_test.dart'
    show readyHead, sourceController, SourceHost, closeSource;
import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

void main() {
  testWidgets(
    'public target review prefills data only and final local read needs separate consent',
    (tester) async {
      final records = await indexRecords();
      records.values[PublicGitRefSelectionStore.key('/project')] =
          publicLocalRecord();
      final head = await readyHead(records),
          host = SourceHost(),
          c = sourceController(records, head, host);
      c.setCommit('c' * 40);
      await tester.pumpWidget(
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
      await tester.tap(find.text('Review saved public commit target'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      expect(
        find.text('Historical public repository: example/repo'),
        findsOneWidget,
      );
      expect(c.commit, 'c' * 40);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.commit, 'c' * 40);
      await tester.tap(find.text('Review saved public commit target'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use draft commit target'));
      await tester.pumpAndSettle();
      expect(c.commit, 'b' * 40);
      expect(c.publicTarget, isNotNull);
      expect(host.calls, 0);
      expect(find.widgetWithText(TextField, 'b' * 40), findsOneWidget);
      await tester.tap(find.text('Review committed-source read'));
      await tester.pumpAndSettle();
      expect(
        find.text('Historical public repository: example/repo'),
        findsOneWidget,
      );
      expect(find.text('Common metadata: /common'), findsOneWidget);
      expect(find.text('Explicit commit: ${'b' * 40}'), findsOneWidget);
      expect(host.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.tap(find.text('Review committed-source read'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read committed source'));
      await tester.pumpAndSettle();
      expect(host.calls, 1);
      expect(c.observationCurrent, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      closeSource(c, head);
    },
  );
  testWidgets(
    'changed saved public target after dialog is refused without changing manual draft',
    (tester) async {
      final records = await indexRecords();
      final key = PublicGitRefSelectionStore.key('/project');
      records.values[key] = publicLocalRecord();
      final head = await readyHead(records),
          host = SourceHost(),
          c = sourceController(records, head, host);
      c.setCommit('c' * 40);
      await tester.pumpWidget(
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
      await tester.tap(find.text('Review saved public commit target'));
      await tester.pumpAndSettle();
      records.values.remove(key);
      await tester.tap(find.text('Use draft commit target'));
      await tester.pumpAndSettle();
      expect(c.commit, 'c' * 40);
      expect(c.publicTarget, isNull);
      expect(host.calls, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      closeSource(c, head);
    },
  );
}
