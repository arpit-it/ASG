// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_joint_commit_edit_screen.dart';

import 'imported_joint_commit_edit_store_test.dart'
    show jointEditFixture, JointEditHost, activeJointEdit, closeEditFixture;
import 'imported_joint_commit_copy_recheck_controller_test.dart'
    show JointRecheckHost;

void main() {
  testWidgets(
    'fresh full read requires explicit consent before separate proposed-output consent',
    (tester) async {
      final (_, joint, plan, parent, copy, store) = await jointEditFixture();
      final host = JointEditHost(),
          reader = JointRecheckHost(),
          c = activeJointEdit(store, parent, host, reader);
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitEditScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      expect(reader.calls, 0);
      expect(find.textContaining('separate'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      await c.cleanupFuture;
      await closeEditFixture(joint, plan, parent, copy);
    },
  );
}
