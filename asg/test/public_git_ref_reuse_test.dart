// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart'
    show PublicClient, publicController;
import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;
import 'public_git_ref_screen_test.dart' show showBranch;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;

class _Records extends PublicRecords implements PublicBranchHistoryStorage {
  @override
  Future<void> refreshPublicBranch(String root) async {
    expect(root, '/workspace');
  }
}

void main() {
  const reuse = 'Use saved branch';
  const root = '/workspace';
  final key = PublicGitRefSelectionStore.key(root);

  for (final branch in ['HEAD', '-draft']) {
    test('historical $branch stays display-only', () {
      final records = _Records();
      records.values[key] = publicLocalRecord(root: root, branch: branch);
      final client = PublicClient(), c = publicController(client, records);
      addTearDown(c.dispose);
      expect(c.historical!.observation.request.branch, branch);
      expect(c.savedBranchAction, isNull);
      expect(client.requests, isEmpty);
    });
  }

  test('a queued reuse cannot follow a reload, edit or disposal', () async {
    final records = _Records();
    records.values[key] = publicLocalRecord(root: root);
    final client = PublicClient(), c = publicController(client, records);
    final stale = c.savedBranchAction!;
    records.values[key] = publicLocalRecord(root: root, branch: 'release/v2');
    final pending = c.reloadAction!();
    expect(c.savedBranchAction, isNull);
    expect(stale(), isNull);
    await pending;
    expect(stale(), isNull);
    final next = c.savedBranchAction!;
    expect(next()!.branch, 'release/v2');
    c.inputsChanged();
    expect(next(), isNull);
    final late = c.savedBranchAction!;
    c.dispose();
    expect(late(), isNull);
    expect(client.requests, isEmpty);
  });

  for (final typed in [true, false]) {
    testWidgets('reopen saved branch with ${typed ? 'manual' : 'empty'} form', (
      tester,
    ) async {
      Future<void> tap(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      String field(String label) => tester
          .widget<TextField>(find.widgetWithText(TextField, label))
          .controller!
          .text;
      final records = _Records(), first = PublicClient();
      var writes = 0;
      records.beforeAuthorize = () async {
        writes++;
      };
      final original = await showBranch(tester, first, records);
      await tap('Review public branch');
      await tap('Read public branch');
      await tap('Save historical selection');
      expect(first.requests.single.branch, 'feature/fix');
      expect(writes, 1);
      final saved = original.historical!.encode();
      final before = Map.of(records.values);
      await tester.pumpWidget(const SizedBox());
      final client = PublicClient(), c = publicController(client, records);
      await tester.pumpWidget(
        MaterialApp(
          home: PublicGitRefScreen(
            root: c.root,
            records: records,
            controller: c,
          ),
        ),
      );
      await tester.pumpAndSettle();

      void expectLocalOnly() {
        expect(c.historical!.encode(), saved);
        expect(client.requests, isEmpty);
        expect(c.canSave, isFalse);
        expect(writes, 1);
        expect(records.values, before);
      }

      expectLocalOnly();
      expect(find.text('example/repo · feature/fix'), findsOneWidget);
      expect(field('Public owner'), isEmpty);
      expect(field('Public repository'), isEmpty);
      expect(field('Literal branch'), isEmpty);
      final queued = tester
          .widget<TextButton>(find.widgetWithText(TextButton, reuse))
          .onPressed!;
      if (typed) {
        await tester.enterText(
          find.widgetWithText(TextField, 'Literal branch'),
          'manual/draft',
        );
        queued();
        await tap('Reload saved history');
        expect(field('Literal branch'), 'manual/draft');
        expect(field('Public owner'), isEmpty);
        expect(field('Public repository'), isEmpty);
        final buttons = tester.widgetList<ButtonStyleButton>(
          find.ancestor(
            of: find.text(reuse),
            matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
          ),
        );
        expect(buttons.where((button) => button.enabled), isEmpty);
        expectLocalOnly();
        return;
      }
      expect(find.text(reuse), findsOneWidget);
      var changes = 0;
      void changed() => changes++;
      c.addListener(changed);
      await tap(reuse);
      c.removeListener(changed);
      expect(changes, 1);
      expect(field('Public owner'), 'example');
      expect(field('Public repository'), 'repo');
      expect(field('Literal branch'), 'feature/fix');
      expectLocalOnly();
      await tap('Review public branch');
      expect(find.text('Branch: feature/fix'), findsOneWidget);
      await tap('Cancel');
      expectLocalOnly();
      await tap('Review public branch');
      await tap('Read public branch');
      expect(client.requests.single.branch, 'feature/fix');
      expect(c.canSave, isTrue);
      expect(writes, 1);
      expect(records.values, before);
    });
  }
}
