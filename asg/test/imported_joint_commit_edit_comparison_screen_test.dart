// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_joint_commit_edit_comparison_screen.dart';
import 'package:asg/views/imported_joint_dart_sdk_review_screen.dart';
import 'package:asg/controllers/imported_joint_commit_edit_controller.dart';
import 'package:asg/services/imported_joint_commit_edit_store.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_joint_commit_edit_store_test.dart' show JointEditHost;
import 'imported_joint_commit_copy_recheck_controller_test.dart'
    show JointRecheckHost;

import 'package:asg/views/imported_joint_commit_edit_screen.dart';

import 'imported_joint_commit_edit_comparison_controller_test.dart' as f;
import 'imported_joint_commit_edit_comparison_store_test.dart' show ready;

Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    400,
    maxScrolls: 150,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final sdk in [false, true]) {
    for (final when in ['tap', 'confirm', 'cancel']) {
      testWidgets('silent Python change at $when retires review sdk=$sdk', (
        t,
      ) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(1200, 2600);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetPhysicalSize);
        final records = ready(), host = f.Host();
        final c = f.controller(records, host);
        await t.pumpWidget(
          MaterialApp(
            home: ImportedJointCommitEditComparisonScreen(controller: c),
          ),
        );
        await t.pumpAndSettle();
        final request = c.request!;
        if (sdk) {
          await c.compare(request);
          await t.pumpAndSettle();
        }
        final result = c.result, writes = records.writes.length;
        final action = find.text(
          sdk ? 'Open separate SDK identity review' : 'Compare current copies',
        );
        final interpreter = find.text(
          'Current trusted Python: ${request.python}',
        );
        expect(interpreter, findsOneWidget);
        if (when != 'tap') {
          await t.tap(action);
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
        }

        // No notification until the user taps or returns from the dialog.
        const key = ImportedJointCommitEditComparisonStore.runtimeKey;
        final initial = records.values[key]!;
        records.values[key] = jsonEncode(
          RuntimeSetup(python: '/trusted/other-python').toJson(),
        );
        await t.tap(switch (when) {
          'tap' => action,
          'cancel' => find.text('Cancel'),
          _ => find.text(sdk ? 'Open SDK review' : 'Allow one comparison read'),
        });
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(ImportedJointDartSdkReviewScreen), findsNothing);
        expect(interpreter, findsNothing);
        expect(find.text('Comparison: ${request.comparisonId}'), findsNothing);
        expect(
          find.textContaining('Current input selection is unavailable'),
          findsOneWidget,
        );
        expect(
          t
              .widget<ButtonStyleButton>(
                find.ancestor(
                  of: action,
                  matching: find.bySubtype<ButtonStyleButton>(),
                ),
              )
              .onPressed,
          isNull,
        );
        if (sdk) {
          expect(
            find.text('Previous read — historical: matching'),
            findsOneWidget,
          );
          expect(find.text('Completed read: matching'), findsNothing);
        }
        expect(c.result, same(result));
        expect(records.writes, hasLength(writes));
        expect(c.store.readBusy, isFalse);

        // Restoring the original configuration cannot revive a retired request.
        records.values[key] = initial;
        c.update();
        await t.pumpAndSettle();
        expect(interpreter, findsNothing);
        expect(c.canCompare, isFalse);
        expect(c.canOpenSdk, isFalse);
        await t.tap(find.text('Reload comparison review'));
        await t.pumpAndSettle();
        expect(c.request, isNot(same(request)));
        expect(interpreter, findsOneWidget);
        expect(c.canCompare, isTrue);
        expect(c.canOpenSdk, isFalse);
        expect(host.calls, sdk ? 1 : 0);
        expect(records.writes, everyElement(isEmpty));
        await t.pumpWidget(const SizedBox());
        await c.cleanupFuture;
        expect(t.takeException(), isNull);
      });
    }

    testWidgets(
      'witnessed conflict revokes open consent after restoration sdk=$sdk',
      (t) async {
        final records = ready(), host = f.Host();
        final c = f.controller(records, host);
        await t.pumpWidget(
          MaterialApp(
            home: ImportedJointCommitEditComparisonScreen(controller: c),
          ),
        );
        await t.pumpAndSettle();
        if (sdk) {
          await c.compare(c.request!);
          await t.pumpAndSettle();
        }
        final action = find.text(
          sdk ? 'Open separate SDK identity review' : 'Compare current copies',
        );
        await reveal(t, action);
        await t.tap(action);
        await t.pumpAndSettle();
        final count = records.writes.length, original = Map.of(records.values);
        records.values[InspectedFolderStore.key] = '[]';
        c.update();
        await t.pumpAndSettle();
        records.values.addAll(original);
        c.update();
        await t.pumpAndSettle();
        await t.tap(
          find.text(sdk ? 'Open SDK review' : 'Allow one comparison read'),
        );
        await t.pumpAndSettle();
        expect(find.byType(ImportedJointDartSdkReviewScreen), findsNothing);
        expect(host.calls, sdk ? 1 : 0);
        expect(records.writes, hasLength(count));
        expect(records.values, original);
        expect(c.store.readBusy, isFalse);
        if (sdk) {
          expect(
            find.text('Previous read — historical: matching'),
            findsOneWidget,
          );
        }
        expect(
          find.textContaining('Current input selection is unavailable'),
          findsOneWidget,
        );
        await t.pumpWidget(const SizedBox());
        await c.cleanupFuture;
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final mode in [
    'current',
    'cancel',
    'conflict',
    'retire',
    'foreign lease',
  ]) {
    testWidgets('SDK entry checks the saved pair at confirmation with $mode', (
      t,
    ) async {
      final records = ready(), host = f.Host();
      final c = f.controller(records, host);
      await t.pumpWidget(
        MaterialApp(
          home: ImportedJointCommitEditComparisonScreen(controller: c),
        ),
      );
      await t.pumpAndSettle();
      await reveal(t, find.text('Compare current copies'));
      await t.tap(find.text('Compare current copies'));
      await t.pumpAndSettle();
      await t.tap(find.text('Allow one comparison read'));
      await t.pumpAndSettle();
      await reveal(t, find.text('Open separate SDK identity review'));
      await t.tap(find.text('Open separate SDK identity review'));
      await t.pumpAndSettle();
      final other = mode == 'foreign lease' ? c.store.acquire() : null;
      var checks = 0;
      records.beforeCommit = () {
        checks++;
        expect(c.store.acquire, throwsStateError);
        if (mode == 'conflict') throw StateError('private record conflict');
        if (mode == 'retire') c.dispose();
      };
      await t.tap(find.text(mode == 'cancel' ? 'Cancel' : 'Open SDK review'));
      await t.pumpAndSettle();
      expect(
        find.byType(ImportedJointDartSdkReviewScreen),
        mode == 'current' ? findsOneWidget : findsNothing,
      );
      expect(checks, mode == 'cancel' || other != null ? 0 : 1);
      if (other != null) {
        c.store.requireLease(other);
        c.store.release(other);
      }
      expect(host.calls, 1);
      expect(c.store.readBusy, isFalse);
      expect(records.writes, everyElement(isEmpty));
      if (mode == 'conflict') {
        expect(c.resultCurrent, isFalse);
        expect(c.error, isNot(contains('private')));
      }
      await t.pumpWidget(const SizedBox());
      await c.cleanupFuture;
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'opening and cancelling have zero host effects; exact one-use permission publishes dated result',
    (tester) async {
      final records = ready(), host = f.Host();
      final own = f.controller(records, host);
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedJointCommitEditComparisonScreen(controller: own),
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
        home: ImportedJointCommitEditComparisonScreen(controller: own),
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
        home: ImportedJointCommitEditComparisonScreen(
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
        home: ImportedJointCommitEditComparisonScreen(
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
          home: ImportedJointCommitEditScreen(
            controller: ImportedJointCommitEditController(
              root: '/project',
              store: ImportedJointCommitEditStore(records),
              host: JointEditHost(),
              reader: JointRecheckHost(),
            ),
          ),
        ),
      );
      await tester.pump();
      final history = tester
          .widget<ImportedJointCommitEditScreen>(
            find.byType(ImportedJointCommitEditScreen),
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
      await reveal(
        tester,
        find.text('Review joint original and proposed copies'),
      );
      await tester.tap(find.text('Review joint original and proposed copies'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final comparison = tester
          .widget<ImportedJointCommitEditComparisonScreen>(
            find.byType(ImportedJointCommitEditComparisonScreen),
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
        find.byType(ImportedJointCommitEditComparisonScreen),
        findsOneWidget,
      );
      final selected = comparison.request;
      final route = ModalRoute.of(
        tester.element(find.byType(ImportedJointCommitEditComparisonScreen)),
      )!;
      route.changedExternalState();
      await tester.pump();
      expect(
        tester
            .widget<ImportedJointCommitEditComparisonScreen>(
              find.byType(ImportedJointCommitEditComparisonScreen),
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
  testWidgets('matching joint comparison exposes no SDK or execution handoff', (
    tester,
  ) async {
    final host = f.Host(),
        records = ready(),
        c = f.controller(ready(), f.Host());
    c.dispose();
    await c.cleanupFuture;
    final active = f.controller(records, host);
    await tester.pumpWidget(
      MaterialApp(
        home: ImportedJointCommitEditComparisonScreen(controller: active),
      ),
    );
    await tester.pumpAndSettle();
    await active.compare(active.request!);
    await tester.pumpAndSettle();
    expect(find.text('Review linked SDK read'), findsNothing);
    expect(records.writes, everyElement(isEmpty));
  });
}
