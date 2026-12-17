// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_joint_dart_sdk_review_screen.dart';
import 'package:asg/views/imported_joint_commit_edit_comparison_screen.dart';

import 'imported_joint_commit_edit_comparison_controller_test.dart' as pair;
import 'imported_joint_commit_edit_comparison_screen_test.dart' show reveal;
import 'imported_joint_dart_sdk_review_controller_test.dart'
    show controller, SdkHost;
import 'imported_joint_commit_edit_comparison_store_test.dart' show ready;

void main() {
  testWidgets(
    'new SDK screen requires folder preview and separate read consent',
    (t) async {
      final host = SdkHost(), c = controller(ready(), SdkHost());
      c.dispose();
      await c.cleanupFuture;
      final active = controller(ready(), host);
      await t.pumpWidget(
        MaterialApp(home: ImportedJointDartSdkReviewScreen(controller: active)),
      );
      await t.enterText(find.byType(TextField), '/sdk');
      await t.tap(find.text('Prepare SDK identity review'));
      await t.pumpAndSettle();
      expect(host.calls, 0);
      await t.tap(find.text('Review SDK identity'));
      await t.pumpAndSettle();
      expect(find.text('Read SDK identity?'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(host.calls, 0);
      await t.pumpWidget(const SizedBox());
      await active.cleanupFuture;
    },
  );
  testWidgets(
    'pair owner disposal during entry dialog cannot construct SDK route',
    (t) async {
      final c = pair.controller(ready(), pair.Host());
      await t.pumpWidget(
        MaterialApp(
          home: ImportedJointCommitEditComparisonScreen(controller: c),
        ),
      );
      await t.pumpAndSettle();
      await reveal(t, find.text('Compare current copies'));
      await t.tap(find.text('Compare current copies'));
      await t.pumpAndSettle();
      await t.tap(find.text('Allow one comparison read'));
      await t.pumpAndSettle();
      await reveal(t, find.text('Open separate SDK identity review'));
      await t.tap(find.text('Open separate SDK identity review'));
      await t.pumpAndSettle();
      c.dispose();
      await c.cleanupFuture;
      await t.tap(find.text('Open SDK review'));
      await t.pumpAndSettle();
      expect(find.byType(ImportedJointDartSdkReviewScreen), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
}
