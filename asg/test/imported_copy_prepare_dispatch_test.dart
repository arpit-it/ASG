// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/services/imported_commit_copy_store.dart';
import 'package:asg/views/imported_commit_copy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_commit_copy_controller_test.dart' as fixture;
import 'imported_commit_copy_screen_test.dart' show reveal, review;

void main() {
  testWidgets(
    'covered copy preparation cannot journal or dispatch before fresh consent',
    (t) async {
      final records = await fixture.copyRecords(), host = fixture.CopyHost();
      final owner = fixture.copyController(records, host);
      final navigator = GlobalKey<NavigatorState>();
      await t.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: ImportedCommitCopyScreen(controller: owner),
        ),
      );
      await t.pumpAndSettle();

      Future<void> confirm() async {
        await review(t);
        final prepare = find.text('Prepare original copy');
        await reveal(t, prepare);
        await t.tap(prepare);
        await t.pumpAndSettle();
        await t.tap(find.text('Create copy'));
        await t.pumpAndSettle();
      }

      void cover() {
        if (!owner.canStop) return;
        owner.removeListener(cover);
        unawaited(
          navigator.currentState!.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Other page')),
            ),
          ),
        );
      }

      owner.addListener(cover);
      await confirm();
      expect(find.text('Other page'), findsOneWidget);
      expect(owner.busy, isFalse);
      expect(host.calls, 0);
      expect(records.values[ImportedCommitCopyStore.key('/project')], isNull);

      navigator.currentState!.pop();
      await t.pumpAndSettle();
      await owner.load();
      t
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .jumpTo(0);
      await t.pumpAndSettle();
      await confirm();
      expect(host.calls, 1);
      expect(owner.history!.lastPrepared, isNotNull);
    },
  );
}
