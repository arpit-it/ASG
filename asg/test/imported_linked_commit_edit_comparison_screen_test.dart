// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_commit_edit_comparison_screen.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:asg/views/imported_linked_commit_edit_screen.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;

import 'imported_linked_commit_edit_comparison_controller_test.dart' as f;
import 'imported_linked_commit_edit_comparison_store_test.dart' show ready;
import 'imported_commit_copy_screen_test.dart' show reveal;

void main() {
  testWidgets(
    'opening and cancelling have zero host effects; exact one-use permission publishes dated result',
    (tester) async {
      final records = ready(), host = f.Host();
      final own = f.controller(records, host);
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitEditComparisonScreen(controller: own),
        ),
      );
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await reveal(tester, find.text('Compare current copies'));
      await tester.tap(find.text('Compare current copies'));
      await tester.pumpAndSettle();
      expect(find.text('Read both complete saved copies?'), findsOneWidget);
      expect(host.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.tap(find.text('Compare current copies'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Allow one comparison read'));
      await tester.pumpAndSettle();
      expect(host.calls, 1);
      await reveal(tester, find.text('Completed read: matching'));
      expect(find.text('Completed read: matching'), findsOneWidget);
      expect(records.writes, everyElement(isEmpty));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('reload while consent is open revokes old selected object', (
    tester,
  ) async {
    final host = f.Host();
    final own = f.controller(ready(), host);
    await tester.pumpWidget(
      MaterialApp(
        home: ImportedLinkedCommitEditComparisonScreen(controller: own),
      ),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Compare current copies'));
    await tester.tap(find.text('Compare current copies'));
    await tester.pumpAndSettle();
    await own.load();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow one comparison read'));
    await tester.pumpAndSettle();
    expect(host.calls, 0);
    expect(own.result, isNull);
  });
  testWidgets('unsupported platform retains review without dispatch', (
    tester,
  ) async {
    final host = f.Host()..supported = false;
    await tester.pumpWidget(
      MaterialApp(
        home: ImportedLinkedCommitEditComparisonScreen(
          controller: f.controller(ready(), host),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Compare current copies'));
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Compare current copies'),
          )
          .onPressed,
      isNull,
    );
    expect(host.calls, 0);
    await tester.scrollUntilVisible(
      find.textContaining('unavailable on this platform'),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('unavailable on this platform'), findsOneWidget);
  });
  testWidgets('narrow enlarged disclosure and consent remain scrollable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = f.Host();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedLinkedCommitEditComparisonScreen(
          controller: f.controller(ready(), host),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Compare current copies'));
    await tester.tap(find.text('Compare current copies'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(host.calls, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'saved proposed-copy history opens exact linked comparison review without read effects',
    (tester) async {
      final records = ready();
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(
            inspection: planningInspection(),
            records: records,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.text('Open saved linked proposed-copy history'),
      );
      await tester.tap(find.text('Open saved linked proposed-copy history'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final history = tester
          .widget<ImportedLinkedCommitEditScreen>(
            find.byType(ImportedLinkedCommitEditScreen),
          )
          .controller;
      for (var i = 0; i < 100 && history.busy; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(history.busy, false);
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Compare saved linked proposed copy'));
      await tester.tap(find.text('Compare saved linked proposed copy'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final comparison = tester
          .widget<ImportedLinkedCommitEditComparisonScreen>(
            find.byType(ImportedLinkedCommitEditComparisonScreen),
          )
          .controller;
      for (var i = 0; i < 100 && comparison.busy; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(comparison.busy, false);
      await tester.pumpAndSettle();
      expect(
        find.byType(ImportedLinkedCommitEditComparisonScreen),
        findsOneWidget,
      );
      final selected = comparison.request;
      final route = ModalRoute.of(
        tester.element(find.byType(ImportedLinkedCommitEditComparisonScreen)),
      )!;
      route.changedExternalState();
      await tester.pump();
      expect(
        tester
            .widget<ImportedLinkedCommitEditComparisonScreen>(
              find.byType(ImportedLinkedCommitEditComparisonScreen),
            )
            .controller,
        same(comparison),
      );
      expect(comparison.isDisposed, false);
      expect(comparison.request, same(selected));
      await reveal(tester, find.text('Compare current copies'));
      if (comparison.host.supported) {
        await tester.tap(find.text('Compare current copies'));
        await tester.pumpAndSettle();
        route.changedExternalState();
        await tester.pump();
        expect(comparison.isDisposed, false);
        expect(comparison.request, same(selected));
        expect(find.text('Read both complete saved copies?'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      } else {
        // Linux/web keep the real native host unavailable. Route lifetime still
        // has to remain stable without manufacturing a native read grant.
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Compare current copies'),
              )
              .onPressed,
          isNull,
        );
        expect(find.text('Read both complete saved copies?'), findsNothing);
      }
      expect(records.writes, everyElement(isEmpty));
    },
  );
  testWidgets(
    'SDK handoff requires a current matching comparison and preserves exact objects',
    (tester) async {
      final host = f.Host(), records = ready();
      final c = f.controller(records, host);
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitEditComparisonScreen(
            controller: c,
            onReviewSdk: (request, observation) {
              calls++;
              expect(request, same(c.request));
              expect(observation, same(c.result));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Review linked SDK read'));
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Review linked SDK read'),
            )
            .onPressed,
        isNull,
      );
      await c.compare(c.request!);
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Review linked SDK read'));
      await tester.tap(find.text('Review linked SDK read'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      await c.load();
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Review linked SDK read'));
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Review linked SDK read'),
            )
            .onPressed,
        isNull,
      );
      expect(records.writes, everyElement(isEmpty));
      expect(tester.takeException(), isNull);
    },
  );
}
