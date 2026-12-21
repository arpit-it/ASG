// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/controllers/imported_git_remote_controller.dart';
import 'package:asg/views/git_remote_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_git_remote_controller_test.dart';

void main() {
  const direct = 'Read declared remotes';
  for (final entry in [direct, 'Review linked-worktree remotes']) {
    testWidgets('workspace replacement retires only the $entry dialog', (
      tester,
    ) async {
      final first = MetadataHostFixture(), second = MetadataHostFixture();
      Widget workspace(String root, MetadataHostFixture host) => MaterialApp(
        home: Scaffold(
          body: GitRemotePanel(
            root: root,
            records: NoWriteRecords(),
            controller: ImportedGitRemoteController(
              root: root,
              host: host,
              setupStore: SetupFixture(),
            ),
          ),
        ),
      );
      await tester.pumpWidget(workspace('/selected/folder', first));
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
      final prompt = find.text(
        entry == direct ? 'Read declarations' : 'Review three folders',
      );
      expect(prompt, findsOneWidget);
      final page = tester.element(find.byType(GitRemotePanel));
      unawaited(
        showDialog<void>(
          context: page,
          builder: (_) => const AlertDialog(title: Text('Independent dialog')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(workspace('/other/folder', second));
      await tester.pumpAndSettle();
      expect(find.text('Independent dialog'), findsOneWidget);
      Navigator.of(tester.element(find.text('Independent dialog'))).pop();
      await tester.pumpAndSettle();
      expect(prompt, findsNothing);
      expect(first.requests, isEmpty);
      expect(second.requests, isEmpty);
      await tester.tap(find.text(direct));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read declarations'));
      await tester.pumpAndSettle();
      expect(second.requests.single.root, '/other/folder');
      expect(first.requests, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
