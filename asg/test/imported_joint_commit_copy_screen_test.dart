// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_joint_commit_copy_screen.dart';

import 'imported_joint_commit_copy_store_test.dart'
    show jointCopyFixture, JointCopyHost, activeJointCopy, closeJointCopy;

void main() {
  testWidgets(
    'queued edits withdraw a pending destination even after reversal',
    (tester) async {
      final (records, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitCopyScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      await tester.enterText(field, '/output');
      final queued = tester.widget<TextField>(field).onChanged!;
      final before = Map.of(records.values);
      records.gate = Completer<void>();
      await tester.tap(find.text('Review exact destination'));
      await tester.pump();
      final enabled = tester.widget<TextField>(field).enabled;
      queued('/other');
      queued('/output');
      records.gate!.complete();
      await tester.pumpAndSettle();
      expect(enabled, isFalse);
      expect(c.canPrepare, isFalse);
      expect(find.text('Confirm original-only copy'), findsNothing);
      expect(host.calls, 0);
      expect(records.values, before);
      await tester.pumpWidget(const SizedBox());
      await c.cleanupFuture;
      closeJointCopy(joint, plan, parent);
    },
  );

  testWidgets('a delayed confirmation cannot consume a replacement review', (
    tester,
  ) async {
    final (records, joint, plan, parent, store) = await jointCopyFixture();
    final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
    await tester.pumpWidget(
      MaterialApp(home: ImportedJointCommitCopyScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '/output');
    await tester.tap(find.text('Review exact destination'));
    await tester.pumpAndSettle();
    final before = Map.of(records.values), old = c.draft!;
    await tester.ensureVisible(find.text('Confirm original-only copy'));
    await tester.tap(find.text('Confirm original-only copy'));
    await tester.pumpAndSettle();
    c.invalidateDraft();
    await c.review('/output');
    expect(c.draft, isNot(same(old)));
    await tester.tap(find.text('Prepare original-only copy'));
    await tester.pumpAndSettle();
    expect(c.error, isNull);
    expect(c.canPrepare, isTrue);
    expect(host.calls, 0);
    expect(records.values, before);
    await tester.pumpWidget(const SizedBox());
    await c.cleanupFuture;
    closeJointCopy(joint, plan, parent);
  });

  testWidgets('confirmation requires the displayed path and a fresh review', (
    tester,
  ) async {
    final (records, joint, plan, parent, store) = await jointCopyFixture();
    final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
    await tester.pumpWidget(
      MaterialApp(home: ImportedJointCommitCopyScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField)).controller!;
    await tester.enterText(find.byType(TextField), '/output');
    final before = Map.of(records.values);
    Future<void> openConfirmation() async {
      await tester.ensureVisible(find.text('Review exact destination'));
      await tester.tap(find.text('Review exact destination'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Confirm original-only copy'));
      await tester.tap(find.text('Confirm original-only copy'));
      await tester.pumpAndSettle();
    }

    await openConfirmation();
    // A controller update does not trigger TextField.onChanged.
    field.text = '/other-output';
    await tester.tap(find.text('Prepare original-only copy'));
    await tester.pumpAndSettle();
    expect(c.canPrepare, isFalse);
    expect(host.calls, 0);
    expect(records.values, before);
    await openConfirmation();
    expect(host.calls, 0);
    await tester.tap(find.text('Prepare original-only copy'));
    await tester.pumpAndSettle();
    expect(host.calls, 1);
    expect(c.history!.lastPrepared!.request.destination, '/other-output');
    await tester.pumpWidget(const SizedBox());
    await c.cleanupFuture;
    closeJointCopy(joint, plan, parent);
  });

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
