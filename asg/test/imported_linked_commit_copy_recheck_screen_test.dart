// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/imported_linked_commit_copy_recheck_controller.dart';
import 'package:asg/services/imported_linked_commit_copy_recheck_store.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_commit_copy_recheck_screen.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:asg/views/imported_linked_commit_copy_recheck_screen.dart'
    as view;

import 'imported_linked_commit_copy_recheck_controller_test.dart' as fixture;
import 'imported_linked_commit_copy_recheck_store_test.dart'
    show linkedRecheckRecords;
import 'imported_commit_copy_screen_test.dart' show reveal;
import 'imported_plan_test.dart' show finding;

void main() {
  testWidgets(
    'reload retires the displayed action for an identical linked recheck',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 2600);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = await linkedRecheckRecords();
      final host = fixture.LinkedRecheckHost();
      final owner = ImportedLinkedCommitCopyRecheckController(
        root: '/project',
        store: ImportedLinkedCommitCopyRecheckStore(records),
        host: host,
        recheckId: () => '1' * 32,
      );
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitCopyRecheckScreen(controller: owner),
        ),
      );
      await t.pumpAndSettle();
      VoidCallback action() => t
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Read all copy contents once'),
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
  testWidgets('Stop reload leaves history visible until a new review', (
    t,
  ) async {
    final records = await linkedRecheckRecords();
    final host = fixture.LinkedRecheckHost();
    final owner = fixture.linkedRecheckController(records, host);
    await t.pumpWidget(
      MaterialApp(
        home: ImportedLinkedCommitCopyRecheckScreen(controller: owner),
      ),
    );
    await t.pumpAndSettle();
    final reload = find.text('Reload copy review');
    final read = find.widgetWithText(
      FilledButton,
      'Read all copy contents once',
    );
    await reveal(t, reload);
    records.gate = Completer<void>();
    await t.tap(reload);
    await t.pump();
    try {
      await t.tap(find.text('Stop reload'));
      await t.pump();
      expect(find.text('Stop reload'), findsNothing);
      expect(owner.store.readBusy, isTrue);
    } finally {
      records.gate!.complete();
      await t.pumpAndSettle();
    }
    expect(find.text('Saved original copy — historical'), findsOneWidget);
    expect(t.widget<FilledButton>(read).onPressed, isNull);
    expect(owner.store.readBusy, isFalse);
    await t.tap(reload);
    await t.pumpAndSettle();
    await reveal(t, read);
    expect((host.calls, host.cancels), (0, 0));
    await t.tap(read);
    await t.pumpAndSettle();
    expect(host.calls, 1);
    expect(owner.resultCurrent, isTrue);
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
  });
  testWidgets('retained Stop cannot cancel a later linked recheck', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1200, 2600);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final records = await linkedRecheckRecords();
    final host = fixture.LinkedRecheckHost()..gate = Completer();
    final owner = fixture.linkedRecheckController(records, host);
    await t.pumpWidget(
      MaterialApp(
        home: ImportedLinkedCommitCopyRecheckScreen(controller: owner),
      ),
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
    host.gate!.complete(host.value(request));
    await first;
    final previous = owner.lastObserved!;

    // Start the replacement before the old button repaints.
    await owner.load();
    expect(owner.request, isNot(same(request)));
    host.gate = Completer();
    final next = owner.request!;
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
    host.gate!.complete(host.value(next));
    await pending;
    expect(owner.store.readBusy, isFalse);
    expect(owner.resultCurrent, isFalse);
    expect(owner.result, same(previous));
    expect(owner.resultRequest, same(request));
    expect(owner.lastObserved!.requestDigest, next.digest);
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
      final r = await linkedRecheckRecords(), h = fixture.LinkedRecheckHost();
      final c = fixture.linkedRecheckController(r, h);
      await tester.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitCopyRecheckScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(h.calls, 0);
      expect(find.textContaining('32 KiB per file'), findsOneWidget);
      await reveal(tester, find.text('Read all copy contents once'));
      await tester.tap(find.text('Read all copy contents once'));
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
    final r = await linkedRecheckRecords(), h = fixture.LinkedRecheckHost();
    final c = fixture.linkedRecheckController(r, h);
    await tester.pumpWidget(
      MaterialApp(home: ImportedLinkedCommitCopyRecheckScreen(controller: c)),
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
    final r = await linkedRecheckRecords(), h = fixture.LinkedRecheckHost();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedLinkedCommitCopyRecheckScreen(
          controller: fixture.linkedRecheckController(r, h),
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
      final r = await linkedRecheckRecords();
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(inspection: finding(), records: r),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.text('Open saved linked baseline-copy history'),
      );
      await tester.tap(find.text('Open saved linked baseline-copy history'));
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.text('Review this saved copy for a read-only recheck'),
      );
      await tester.tap(
        find.text('Review this saved copy for a read-only recheck'),
      );
      await tester.pumpAndSettle();
      final screen = tester.widget<view.ImportedLinkedCommitCopyRecheckScreen>(
        find.byType(view.ImportedLinkedCommitCopyRecheckScreen),
      );
      final pinned = screen.controller;
      tester.view.physicalSize = const Size(1100, 850);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<view.ImportedLinkedCommitCopyRecheckScreen>(
              find.byType(view.ImportedLinkedCommitCopyRecheckScreen),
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
