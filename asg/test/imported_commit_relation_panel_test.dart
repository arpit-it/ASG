// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_commit_relation_panel.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';

import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

import 'imported_commit_relation_controller_test.dart'
    show relationWidgetFixture;

void main() {
  testWidgets(
    'foreign injected owner refuses without dispatch or record writes',
    (tester) async {
      final (r, h, host, c) = await relationWidgetFixture();
      final (other, otherHead, otherHost, otherController) =
          await relationWidgetFixture();
      final before = Map.of(r.values);
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedCommitRelationPanel(
            head: h,
            records: r,
            controller: otherController,
          ),
        ),
      );
      expect(tester.takeException(), isStateError);
      expect(host.calls, 0);
      expect(otherHost.calls, 0);
      expect(r.values, before);
      expect(other.values, isNotEmpty);
      await tester.pumpWidget(const SizedBox());
      for (final pair in [(c, h), (otherController, otherHead)]) {
        pair.$1.dispose();
        pair.$2.dispose();
        pair.$2.workfile.dispose();
        pair.$2.workfile.index.dispose();
      }
      await tester.pump();
      await tester.pump();
    },
  );

  testWidgets(
    'opening and cancelling separate consent performs no native read',
    (tester) async {
      final (r, h, host, c) = await relationWidgetFixture();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedCommitRelationPanel(
                head: h,
                records: r,
                controller: c,
              ),
            ),
          ),
        ),
      );
      expect(host.calls, 0);
      await tester.tap(find.text('Review commit relationship'));
      await tester.pumpAndSettle();
      expect(find.text('Read local commit relationship?'), findsOneWidget);
      expect(find.textContaining('Expected local HEAD:'), findsOneWidget);
      expect(find.textContaining('Historical public commit:'), findsOneWidget);
      expect(host.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      c.dispose();
      h.dispose();
      h.workfile.dispose();
      h.workfile.index.dispose();
      await tester.pump();
      await tester.pump();
    },
  );
  testWidgets(
    'explicit separate read shows dated result then retains successful history on unknown',
    (tester) async {
      final (r, h, host, c) = await relationWidgetFixture();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedCommitRelationPanel(
                head: h,
                records: r,
                controller: c,
              ),
            ),
          ),
        ),
      );
      Future<void> read() async {
        await tester.tap(find.text('Review commit relationship'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Read commit relationship'));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        });
        await tester.pumpAndSettle();
      }

      await read();
      expect(host.calls, 1);
      expect(find.text('Relationship: local_descendant'), findsOneWidget);
      r.values[PublicGitRefSelectionStore.key('/project')] = publicLocalRecord(
        commit: 'c' * 40,
      );
      host.unknown = true;
      await read();
      expect(
        find.text('Previous successful relationship — historical'),
        findsOneWidget,
      );
      expect(find.text('Relationship: unknown'), findsOneWidget);
      expect(find.text('Unknown: bounds'), findsOneWidget);
      expect(find.text('Historical public tip: ${'b' * 40}'), findsOneWidget);
      expect(
        find.text('Read historical public tip: ${'c' * 40}'),
        findsOneWidget,
      );
      expect(find.text('Historical distances: 1 / 0'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      c.dispose();
      h.dispose();
      h.workfile.dispose();
      h.workfile.index.dispose();
      await tester.pump();
      await tester.pump();
    },
  );
}
