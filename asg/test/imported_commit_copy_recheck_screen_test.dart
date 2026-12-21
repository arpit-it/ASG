// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/imported_commit_copy_recheck_controller.dart';
import 'package:asg/services/imported_commit_copy_recheck_store.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_commit_copy_recheck_screen.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:asg/views/imported_commit_copy_recheck_screen.dart' as view;

import 'imported_commit_copy_recheck_controller_test.dart' as fixture;
import 'imported_commit_copy_recheck_test.dart' show recheckResult;
import 'imported_commit_copy_screen_test.dart' show reveal;
import 'imported_plan_test.dart' show finding;

void main() {
  testWidgets(
    'reload retires the displayed action for an identical direct recheck',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 2600);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = await fixture.recheckRecords();
      final host = fixture.RecheckHost();
      final owner = ImportedCommitCopyRecheckController(
        root: '/project',
        store: ImportedCommitCopyRecheckStore(records),
        host: host,
        recheckId: () => '1' * 32,
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedCommitCopyRecheckScreen(controller: owner)),
      );
      await t.pumpAndSettle();
      VoidCallback action() => t
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Recheck current copy'),
          )
          .onPressed!;
      final old = action(), shown = owner.request!;
      await owner.load();
      expect(owner.request, isNot(same(shown)));
      expect(owner.request!.requestJson, shown.requestJson);
      old();
      await t.pumpAndSettle();
      expect(host.calls, 0);
      action()();
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(owner.resultCurrent, isTrue);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    },
  );
  testWidgets('retained Stop cannot cancel a later direct recheck', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1200, 2600);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final records = await fixture.recheckRecords();
    final host = fixture.RecheckHost()..gate = Completer();
    final owner = fixture.recheckController(records, host);
    await t.pumpWidget(
      MaterialApp(home: ImportedCommitCopyRecheckScreen(controller: owner)),
    );
    await t.pumpAndSettle();
    VoidCallback stop() => t
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Stop recheck'))
        .onPressed!;
    final request = owner.request!;
    final first = owner.recheck(request);
    await t.idle();
    await t.pump();
    final stale = stop();
    host.gate!.complete(recheckResult(request));
    await first;
    final previous = owner.lastObserved!;

    // Start the replacement before the old button repaints.
    await owner.load();
    expect(owner.request, isNot(same(request)));
    host.gate = Completer();
    final cleanup = Completer<void>();
    host.cancellation = () => cleanup.future;
    final pending = owner.recheck(owner.request!);
    await t.idle();
    expect(host.calls, 2);
    stale();
    await t.pump();
    expect(host.cancels, 0);
    expect(owner.canStop, isTrue);
    final current = stop();
    current();
    current();
    await t.idle();
    expect(host.cancels, 1);
    expect(owner.store.readBusy, isTrue);
    cleanup.complete();
    await pending;
    expect(owner.store.readBusy, isFalse);
    expect(owner.resultCurrent, isFalse);
    expect(owner.result, same(previous));
    expect(owner.lastObserved, same(previous));
    expect(records.updatesSeen, everyElement(isEmpty));
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
    final cancels = host.cancels;
    stale();
    current();
    await t.idle();
    expect(host.cancels, cancels);
  });

  testWidgets(
    'review opens with zero effects; explicit read publishes dated result only',
    (tester) async {
      final r = await fixture.recheckRecords(), h = fixture.RecheckHost();
      final c = fixture.recheckController(r, h);
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitCopyRecheckScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(h.calls, 0);
      await reveal(tester, find.text('Recheck current copy'));
      await tester.tap(find.text('Recheck current copy'));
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
    final r = await fixture.recheckRecords(), h = fixture.RecheckHost();
    final c = fixture.recheckController(r, h);
    await tester.pumpWidget(
      MaterialApp(home: ImportedCommitCopyRecheckScreen(controller: c)),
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
    final r = await fixture.recheckRecords(), h = fixture.RecheckHost();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedCommitCopyRecheckScreen(
          controller: fixture.recheckController(r, h),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Recheck current copy'));
    expect(tester.takeException(), isNull);
    expect(h.calls, 0);
  });
  testWidgets(
    'workspace saved-copy history opens pinned recheck without dispatch',
    (tester) async {
      final r = await fixture.recheckRecords();
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(inspection: finding(), records: r),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Open baseline-copy history'));
      await tester.tap(find.text('Open baseline-copy history'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Review current copy recheck'));
      await tester.tap(find.text('Review current copy recheck'));
      await tester.pumpAndSettle();
      final screen = tester.widget<view.ImportedCommitCopyRecheckScreen>(
        find.byType(view.ImportedCommitCopyRecheckScreen),
      );
      expect(screen.controller.expectedHistoryDigest, isNotNull);
      expect(screen.controller.result, isNull);
      expect(r.updatesSeen.every((v) => v.isEmpty), true);
    },
  );
}
