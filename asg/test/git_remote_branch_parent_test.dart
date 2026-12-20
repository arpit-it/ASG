// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/views/git_remote_panel.dart';
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_git_remote_controller_test.dart';

import 'public_git_ref_controller_test.dart' show PublicClient;
import 'public_git_ref_screen_test.dart' show showBranch;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;

void main() {
  testWidgets('retiring the review removes its own pending prompt', (t) async {
    final client = PublicClient();
    final controller = await showBranch(t, client, PublicRecords());
    final review = find.text('Review public branch');
    await t.ensureVisible(review);
    await t.tap(review);
    await t.pumpAndSettle();
    expect(find.text('Read public branch'), findsOneWidget);
    await t.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('Replacement'))),
    );
    await t.pumpAndSettle();
    expect(controller.isDisposed, isTrue);
    expect(find.text('Read public branch'), findsNothing);
    expect(find.text('Replacement'), findsOneWidget);
    expect(client.requests, isEmpty);
  });

  for (final change in ['workspace', 'records']) {
    testWidgets('replacing parent $change retires only its branch review', (
      t,
    ) async {
      final host = MetadataHostFixture(), setup = SetupFixture();
      final controller = controllerFixture(host, setup);
      var root = controller.root;
      var records = NoWriteRecords();
      late StateSetter rebuild;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return SingleChildScrollView(
                  child: GitRemotePanel(
                    root: root,
                    records: records,
                    controller: controller,
                  ),
                );
              },
            ),
          ),
        ),
      );
      final screen = find.byType(PublicGitRefScreen);
      Future<void> open() async {
        final entry = find.text('Review a public GitHub branch');
        await t.ensureVisible(entry);
        await t.tap(entry);
        await t.pumpAndSettle();
        final page = t.widget<PublicGitRefScreen>(screen);
        expect(page.root, root);
        expect(page.records, same(records));
      }

      await open();
      final nav = Navigator.of(t.element(screen));
      if (change == 'records') {
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Other page')),
          ),
        );
        await t.pumpAndSettle();
      }
      rebuild(() {
        if (change == 'workspace') {
          root = '/other-workspace';
        } else {
          records = NoWriteRecords();
        }
      });
      await t.pumpAndSettle();
      if (change == 'records') {
        expect(find.text('Other page'), findsOneWidget);
        nav.pop();
        await t.pumpAndSettle();
      }
      expect(screen, findsNothing);
      await open();
      expect(host.requests, isEmpty);
      expect(setup.loads, 0);
      await t.pumpWidget(const SizedBox());
    });
  }
}
