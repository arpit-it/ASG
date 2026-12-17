// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_joint_commit_copy_screen.dart';

import 'imported_joint_commit_copy_store_test.dart'
    show jointCopyFixture, JointCopyHost, activeJointCopy, closeJointCopy;

void main() {
  testWidgets(
    'joint copy screen requires separate exact target review and consent',
    (tester) async {
      final (_, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost(),
          c = activeJointCopy(store, parent, JointCopyHost());
      c.dispose();
      await c.cleanupFuture;
      final active = activeJointCopy(store, parent, host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitCopyScreen(controller: active)),
      );
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.enterText(find.byType(TextField), '/output');
      await tester.tap(find.text('Review exact destination'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.ensureVisible(find.text('Confirm original-only copy'));
      await tester.tap(find.text('Confirm original-only copy'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      expect(find.text('Confirm separate original-only copy'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.pumpWidget(const SizedBox());
      await active.cleanupFuture;
      closeJointCopy(joint, plan, parent);
    },
  );
}
