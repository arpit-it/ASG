// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_joint_commit_copy_recheck_screen.dart';
import 'package:asg/views/imported_joint_commit_copy_screen.dart';
import 'package:asg/controllers/imported_joint_commit_copy_controller.dart';
import 'package:asg/controllers/imported_joint_commit_copy_recheck_controller.dart';
import 'package:asg/services/imported_joint_commit_copy_recheck_store.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';

import 'imported_joint_commit_copy_store_test.dart' show JointCopyHost;

import 'package:asg/views/imported_joint_commit_copy_recheck_screen.dart'
    as view;

import 'imported_joint_commit_copy_recheck_controller_test.dart' as fixture;
import 'imported_joint_commit_copy_recheck_store_test.dart'
    show jointRecheckRecords;
import 'imported_commit_copy_screen_test.dart' show reveal;

void main() {
  testWidgets('failed reload removes active details and retains history', (
    tester,
  ) async {
    final records = await jointRecheckRecords(),
        host = fixture.JointRecheckHost();
    final c = fixture.jointRecheckController(records, host);
    final before = Map.of(records.values);
    await tester.pumpWidget(
      MaterialApp(home: ImportedJointCommitCopyRecheckScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await c.recheck(c.request!);
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Reload copy review'));
    expect(find.textContaining('Current trusted Python:'), findsOneWidget);
    records.fail = true;
    await tester.tap(find.text('Reload copy review'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Current trusted Python:'), findsNothing);
    expect(find.textContaining('Recheck: '), findsNothing);
    await reveal(tester, find.text('Previous observation — historical'));
    expect(find.text('Dated recheck observation'), findsNothing);
    expect(host.calls, 1);
    expect(records.values, before);
    expect(records.updatesSeen, everyElement(isEmpty));
  });

  testWidgets('a byte-identical reload requires a new read confirmation', (
    tester,
  ) async {
    final records = await jointRecheckRecords(),
        host = fixture.JointRecheckHost();
    final c = ImportedJointCommitCopyRecheckController(
      root: '/project',
      store: ImportedJointCommitCopyRecheckStore(records),
      host: host,
      recheckId: () => '1' * 32,
    );
    final before = Map.of(records.values);
    await tester.pumpWidget(
      MaterialApp(home: ImportedJointCommitCopyRecheckScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    Future<void> prompt() async {
      final action = find.text('Read all copy contents once');
      await reveal(tester, action);
      await tester.tap(action);
      await tester.pumpAndSettle();
    }

    final original = c.request!;
    await prompt();
    await c.load();
    final replacement = c.request!;
    expect(replacement, isNot(same(original)));
    expect(replacement.requestJson, original.requestJson);
    await tester.tap(find.text('Confirm read-only check'));
    await tester.pumpAndSettle();
    expect(host.calls, 0);
    expect(c.error, isNull);
    expect(c.canRecheck, isTrue);
    await prompt();
    expect(host.calls, 0);
    await tester.tap(find.text('Confirm read-only check'));
    await tester.pumpAndSettle();
    expect(host.calls, 1);
    expect(host.received, same(replacement));
    expect(c.resultCurrent, isTrue);
    expect(c.canRecheck, isFalse);
    expect(records.values, before);
    expect(records.updatesSeen, everyElement(isEmpty));
  });

  testWidgets(
    'review opens with zero effects; explicit read publishes dated result only',
    (tester) async {
      final r = await jointRecheckRecords(), h = fixture.JointRecheckHost();
      final c = fixture.jointRecheckController(r, h);
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitCopyRecheckScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(h.calls, 0);
      expect(find.textContaining('32 KiB per file'), findsOneWidget);
      await reveal(tester, find.text('Read all copy contents once'));
      await tester.tap(find.text('Read all copy contents once'));
      await tester.pumpAndSettle();
      expect(h.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.calls, 0);
      await reveal(tester, find.text('Read all copy contents once'));
      await tester.tap(find.text('Read all copy contents once'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm read-only check'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Copy observation: matching'));
      expect(find.text('Copy observation: matching'), findsOneWidget);
      expect(h.calls, 1);
      expect(r.updatesSeen.every((v) => v.isEmpty), true);
    },
  );
  testWidgets('busy read exposes Stop and retains historical observation', (
    tester,
  ) async {
    final r = await jointRecheckRecords(), h = fixture.JointRecheckHost();
    final c = fixture.jointRecheckController(r, h);
    await tester.pumpWidget(
      MaterialApp(home: ImportedJointCommitCopyRecheckScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await c.recheck(c.request!);
    await c.load();
    h.gate = Completer();
    final pending = c.recheck(c.request!);
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Stop recheck'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Stop recheck'));
    h.gate!.complete(h.value(h.received!));
    await pending;
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Previous observation — historical'));
    expect(h.calls, 2);
  });
  testWidgets('narrow enlarged read-only disclosure remains scrollable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final r = await jointRecheckRecords(), h = fixture.JointRecheckHost();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedJointCommitCopyRecheckScreen(
          controller: fixture.jointRecheckController(r, h),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Read all copy contents once'));
    expect(tester.takeException(), isNull);
    expect(h.calls, 0);
  });
  testWidgets(
    'workspace saved-copy history opens pinned recheck without dispatch',
    (tester) async {
      final r = await jointRecheckRecords();
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedJointCommitCopyScreen(
            controller: ImportedJointCommitCopyController(
              root: '/project',
              store: ImportedJointCommitCopyStore(r),
              host: JointCopyHost(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Review read-only joint copy recheck'));
      await tester.tap(find.text('Review read-only joint copy recheck'));
      await tester.pumpAndSettle();
      final screen = tester.widget<view.ImportedJointCommitCopyRecheckScreen>(
        find.byType(view.ImportedJointCommitCopyRecheckScreen),
      );
      final pinned = screen.controller;
      tester.view.physicalSize = const Size(1100, 850);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<view.ImportedJointCommitCopyRecheckScreen>(
              find.byType(view.ImportedJointCommitCopyRecheckScreen),
            )
            .controller,
        same(pinned),
      );
      expect(screen.controller.expectedHistoryDigest, isNotNull);
      expect(screen.controller.result, isNull);
      expect(r.updatesSeen.every((v) => v.isEmpty), true);
    },
  );
}
