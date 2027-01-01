// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/views/imported_joint_commit_copy_screen.dart';
import 'package:asg/views/imported_linked_commit_copy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_joint_commit_copy_store_test.dart'
    show jointCopyFixture, JointCopyHost, activeJointCopy, closeJointCopy;
import 'imported_linked_commit_copy_controller_test.dart' as fixture;

Future<void> _exercise(
  WidgetTester t,
  Widget screen,
  Listenable owner, {
  required bool Function() canStop,
  required Future<void> Function() reload,
  required VoidCallback checkCovered,
  required bool joint,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(1200, 2600);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  final navigator = GlobalKey<NavigatorState>();
  await t.pumpWidget(MaterialApp(navigatorKey: navigator, home: screen));
  await t.pumpAndSettle();
  Future<void> confirm() async {
    await t.enterText(find.byType(TextField), joint ? '/output' : '/copies');
    await t.pump();
    for (final label in [
      joint ? 'Review exact destination' : 'Review original copy',
      joint ? 'Confirm original-only copy' : 'Prepare original copy',
      joint ? 'Prepare original-only copy' : 'Create copy',
    ]) {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }
  }

  void cover() {
    if (!canStop()) return;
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
  checkCovered();
  navigator.currentState!.pop();
  await t.pumpAndSettle();
  await reload();
  t.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
  await t.pumpAndSettle();
  await confirm();
}

void main() {
  testWidgets(
    'covered linked copy cannot journal or dispatch before fresh consent',
    (t) async {
      final records = await fixture.copyRecords(), host = fixture.CopyHost();
      final owner = fixture.copyController(records, host);
      final before = Map.of(records.values);
      await _exercise(
        t,
        ImportedLinkedCommitCopyScreen(controller: owner),
        owner,
        joint: false,
        canStop: () => owner.canStop,
        reload: owner.load,
        checkCovered: () {
          expect(owner.busy, isFalse);
          expect(host.calls, 0);
          expect(records.values, before);
        },
      );
      expect(host.calls, 1);
      expect(owner.history!.lastPrepared, isNotNull);
    },
  );
  testWidgets(
    'covered joint copy cannot journal or dispatch before fresh consent',
    (t) async {
      final (records, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost(),
          owner = activeJointCopy(store, parent, host);
      final before = Map.of(records.values);
      try {
        await _exercise(
          t,
          ImportedJointCommitCopyScreen(controller: owner),
          owner,
          joint: true,
          canStop: () => owner.canStop,
          reload: owner.load,
          checkCovered: () {
            expect(owner.busy, isFalse);
            expect(host.calls, 0);
            expect(records.values, before);
          },
        );
        expect(host.calls, 1);
        expect(owner.history!.lastPrepared, isNotNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
        closeJointCopy(joint, plan, parent);
      }
    },
  );
}
