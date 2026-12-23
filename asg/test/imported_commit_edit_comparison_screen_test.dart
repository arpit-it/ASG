// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_commit_edit_comparison_screen.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:asg/views/imported_dart_diagnostics_screen.dart';
import 'package:asg/models/imported_commit_edit_comparison.dart';
import 'package:asg/views/imported_commit_edit_comparison_screen.dart' as view;

import 'imported_commit_edit_comparison_controller_test.dart' as fixture;
import 'imported_commit_copy_screen_test.dart' show reveal;
import 'imported_plan_test.dart' show finding;

void main() {
  testWidgets('old compare action cannot start a reloaded request', (t) async {
    final host = fixture.ComparisonHost();
    final c = fixture.comparisonController(
      await fixture.comparisonRecords(),
      host,
    );
    await t.pumpWidget(
      MaterialApp(home: ImportedCommitEditComparisonScreen(controller: c)),
    );
    await t.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, 'Compare current copies');
    await reveal(t, button);
    final old = t.widget<FilledButton>(button).onPressed!;
    final previous = c.request;
    await c.load();
    await t.pumpAndSettle();
    expect(c.request, isNot(same(previous)));
    old();
    await t.pumpAndSettle();
    expect(host.calls, 0);
    await reveal(t, button);
    await t.tap(button);
    await t.pumpAndSettle();
    expect(host.calls, 1);
  });

  testWidgets('review action cannot follow a later comparison', (t) async {
    final c = fixture.comparisonController(
      await fixture.comparisonRecords(),
      fixture.ComparisonHost(),
    );
    var calls = 0;
    await t.pumpWidget(
      MaterialApp(
        home: ImportedCommitEditComparisonScreen(
          controller: c,
          onDiagnostics: (request, result) {
            expect(request, same(c.resultRequest));
            expect(result, same(c.result));
            calls++;
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    const label = 'Review isolated Dart diagnostics';
    VoidCallback action() => t
        .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
        .onPressed!;
    await c.compare(c.request!);
    await t.pumpAndSettle();
    await reveal(t, find.text(label));
    final previous = action();
    final first = c.result;
    await c.load();
    await t.pumpAndSettle();
    await c.compare(c.request!);
    await t.pumpAndSettle();
    expect(c.result, isNot(same(first)));
    previous();
    expect(calls, 0);
    await reveal(t, find.text(label));
    final current = action();
    current();
    expect(calls, 1);
    await c.load();
    await t.pumpAndSettle();
    current();
    expect(calls, 1);
  });

  testWidgets('retained Stop cannot cancel a later direct comparison', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1200, 2600);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final records = await fixture.comparisonRecords();
    final host = fixture.ComparisonHost()..gate = Completer();
    final owner = fixture.comparisonController(records, host);
    await t.pumpWidget(
      MaterialApp(home: ImportedCommitEditComparisonScreen(controller: owner)),
    );
    await t.pumpAndSettle();
    VoidCallback stop() => t
        .widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Stop comparison'),
        )
        .onPressed!;
    final request = owner.request!;
    final first = owner.compare(request);
    await t.idle();
    await t.pump();
    final stale = stop();
    host.gate!.complete(fixture.comparisonResult(request));
    await first;
    final previous = owner.lastObserved!;

    // Start the replacement before the old button repaints.
    await owner.load();
    expect(owner.request, isNot(same(request)));
    host.gate = Completer();
    final cleanup = Completer<void>();
    host.cancellation = () => cleanup.future;
    final pending = owner.compare(owner.request!);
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
      final r = await fixture.comparisonRecords(), h = fixture.ComparisonHost();
      final c = fixture.comparisonController(r, h);
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitEditComparisonScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(h.calls, 0);
      await reveal(tester, find.text('Compare current copies'));
      await tester.tap(find.text('Compare current copies'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Completed read: matching'));
      expect(find.text('Completed read: matching'), findsOneWidget);
      expect(h.calls, 1);
      expect(r.updatesSeen.every((v) => v.isEmpty), true);
    },
  );
  testWidgets('busy read exposes Stop and retains historical observation', (
    tester,
  ) async {
    final r = await fixture.comparisonRecords(), h = fixture.ComparisonHost();
    final c = fixture.comparisonController(r, h);
    await tester.pumpWidget(
      MaterialApp(home: ImportedCommitEditComparisonScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await c.compare(c.request!);
    await c.load();
    h.gate = Completer();
    final pending = c.compare(c.request!);
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Stop comparison'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Stop comparison'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Stop comparison'));
    await pending;
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Previous read — historical: matching'));
    expect(h.calls, 2);
  });
  testWidgets('narrow enlarged read-only disclosure remains scrollable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final r = await fixture.comparisonRecords(), h = fixture.ComparisonHost();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedCommitEditComparisonScreen(
          controller: fixture.comparisonController(r, h),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Compare current copies'));
    expect(tester.takeException(), isNull);
    expect(h.calls, 0);
  });
  testWidgets(
    'workspace saved-copy history opens pinned recheck without dispatch',
    (tester) async {
      final r = await fixture.comparisonRecords();
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(inspection: finding(), records: r),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Open proposed-copy history'));
      await tester.tap(find.text('Open proposed-copy history'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Compare saved proposed copy'));
      await tester.tap(find.text('Compare saved proposed copy'));
      await tester.pumpAndSettle();
      final screen = tester.widget<view.ImportedCommitEditComparisonScreen>(
        find.byType(view.ImportedCommitEditComparisonScreen),
      );
      expect(screen.controller.expectedEditHistoryDigest, isNotNull);
      expect(screen.controller.result, isNull);
      final selected = screen.controller.request;
      ModalRoute.of(
        tester.element(find.byType(view.ImportedCommitEditComparisonScreen)),
      )!.changedExternalState();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<view.ImportedCommitEditComparisonScreen>(
              find.byType(view.ImportedCommitEditComparisonScreen),
            )
            .controller,
        same(screen.controller),
      );
      expect(screen.controller.isDisposed, false);
      expect(screen.controller.request, same(selected));
      expect(r.updatesSeen.every((v) => v.isEmpty), true);
    },
  );
  testWidgets(
    'workspace diagnostic review preserves controller across external route rebuild',
    (tester) async {
      final records = await fixture.comparisonRecords();
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(
            inspection: finding(),
            records: records,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Open proposed-copy history'));
      await tester.tap(find.text('Open proposed-copy history'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Compare saved proposed copy'));
      await tester.tap(find.text('Compare saved proposed copy'));
      await tester.pumpAndSettle();
      final screen = tester.widget<view.ImportedCommitEditComparisonScreen>(
        find.byType(view.ImportedCommitEditComparisonScreen),
      );
      final request = fixture.sampleComparisonRequest();
      final observed = ImportedCommitEditComparisonObservation.fromJson(
        jsonEncode(fixture.comparisonData(request)),
        request: request,
      );
      screen.onDiagnostics!(request, observed);
      await tester.pumpAndSettle();
      final diagnostic = find.byType(ImportedDartDiagnosticsScreen);
      final before = tester
          .widget<ImportedDartDiagnosticsScreen>(diagnostic)
          .controller;
      ModalRoute.of(tester.element(diagnostic))!.changedExternalState();
      await tester.pumpAndSettle();
      expect(
        tester.widget<ImportedDartDiagnosticsScreen>(diagnostic).controller,
        same(before),
      );
      expect(before.isDisposed, false);
      expect(records.updatesSeen.every((v) => v.isEmpty), true);
    },
  );
}
