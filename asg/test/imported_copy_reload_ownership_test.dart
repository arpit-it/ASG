// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/views/imported_commit_copy_screen.dart';
import 'package:asg/views/imported_joint_commit_copy_screen.dart';
import 'package:asg/views/imported_linked_commit_copy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_commit_copy_controller_test.dart' as direct;
import 'imported_linked_commit_copy_controller_test.dart' as linked;
import 'imported_joint_commit_copy_store_test.dart' as joint;

Future<void> exercise(
  WidgetTester t,
  Widget screen,
  bool Function() canPrepare,
) async {
  await t.binding.setSurfaceSize(const Size(1300, 4200));
  addTearDown(() => t.binding.setSurfaceSize(null));
  final nav = GlobalKey<NavigatorState>();
  final isJoint = screen is ImportedJointCommitCopyScreen;
  await t.pumpWidget(MaterialApp(navigatorKey: nav, home: screen));
  await t.pumpAndSettle();
  VoidCallback reload() => t
      .widget<OutlinedButton>(
        find.widgetWithText(
          OutlinedButton,
          isJoint ? 'Reload saved history' : 'Reload copy inputs and history',
        ),
      )
      .onPressed!;
  final stale = reload();
  await t.enterText(find.byType(TextField), '/output');
  await t.pumpAndSettle();
  await t.tap(
    find.text(isJoint ? 'Review exact destination' : 'Review original copy'),
  );
  await t.pumpAndSettle();
  expect(canPrepare(), isTrue);
  stale();
  await t.pumpAndSettle();
  expect(
    canPrepare(),
    isTrue,
    reason: 'Old reload must preserve the newer draft',
  );
  final covered = reload();
  unawaited(
    nav.currentState!.push<void>(
      MaterialPageRoute<void>(builder: (_) => const Scaffold()),
    ),
  );
  await t.pumpAndSettle();
  covered();
  await t.pumpAndSettle();
  expect(
    canPrepare(),
    isTrue,
    reason: 'Covered reload must preserve the current draft',
  );
  nav.currentState!.pop();
  await t.pumpAndSettle();
  reload()();
  await t.pumpAndSettle();
  expect(canPrepare(), isFalse);
}

void main() {
  testWidgets('direct reload belongs to the visible draft', (t) async {
    final c = direct.copyController(
      await direct.copyRecords(),
      direct.CopyHost(),
    );
    await exercise(
      t,
      ImportedCommitCopyScreen(controller: c),
      () => c.canPrepare,
    );
  });
  testWidgets('linked reload belongs to the visible draft', (t) async {
    final c = linked.copyController(
      await linked.copyRecords(),
      linked.CopyHost(),
    );
    await exercise(
      t,
      ImportedLinkedCommitCopyScreen(controller: c),
      () => c.canPrepare,
    );
  });
  testWidgets('joint reload belongs to the visible draft', (t) async {
    final (_, source, plan, parent, store) = await joint.jointCopyFixture();
    final c = joint.activeJointCopy(store, parent, joint.JointCopyHost());
    try {
      await exercise(
        t,
        ImportedJointCommitCopyScreen(controller: c),
        () => c.canPrepare,
      );
    } finally {
      await t.pumpWidget(const SizedBox());
      await c.cleanupFuture;
      joint.closeJointCopy(source, plan, parent);
    }
  });
}
