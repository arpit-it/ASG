// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_joint_commit_edit_comparison_screen.dart';
import 'package:asg/views/imported_joint_dart_sdk_review_screen.dart';
import 'package:asg/controllers/imported_joint_commit_edit_controller.dart';
import 'package:asg/controllers/imported_joint_commit_edit_comparison_controller.dart';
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

Future<ImportedJointCommitEditComparisonController> _openedComparison(
  WidgetTester tester,
) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  final screens = find.byType(
    ImportedJointCommitEditComparisonScreen,
    skipOffstage: false,
  );
  expect(screens, findsOneWidget);
  final comparison = tester
      .widget<ImportedJointCommitEditComparisonScreen>(screens)
      .controller;
  // The journal is decoded on a real isolate, outside the test clock.
  for (var i = 0; i < 100 && comparison.busy; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  expect(comparison.busy, false);
  await tester.pumpAndSettle();
  expect(find.byType(ImportedJointCommitEditComparisonScreen), findsOneWidget);
  return comparison;
}

VoidCallback _press(WidgetTester tester, String label) => tester
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    )
    .onPressed!;

void main() {
  for (final sdk in [false, true]) {
    final label = sdk
        ? 'Open separate SDK identity review'
        : 'Compare current copies';
    for (final change in [
      'repeat',
      'reload',
      'replacement',
      'closure',
      'late cancel',
    ]) {
      testWidgets('pair consent protects $label against $change', (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(1200, 2600);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetPhysicalSize);
        final records = ready();
        var host = f.Host(), owner = f.controller(records, host);
        Widget home() => MaterialApp(
          home: ImportedJointCommitEditComparisonScreen(controller: owner),
        );
        try {
          await t.pumpWidget(home());
          await t.pumpAndSettle();
          final request = owner.request!;
          if (sdk) {
            await owner.compare(request);
            await t.pumpAndSettle();
          }
          final open = _press(t, label), result = owner.result;
          if (change == 'replacement' || change == 'reload') {
            if (change == 'replacement') {
              host = f.Host();
              owner = f.controller(records, host);
              await t.pumpWidget(home());
            } else {
              await owner.load();
            }
            await t.pumpAndSettle();
            expect(owner.request, isNot(same(request)));
            expect(owner.request!.digest, request.digest);
            if (sdk) {
              await owner.compare(owner.request!);
              await t.pumpAndSettle();
              expect(owner.result, isNot(same(result)));
            }
          } else if (change == 'closure') {
            await t.pumpWidget(const SizedBox());
            await owner.cleanupFuture;
          }
          final calls = host.calls, checks = records.writes.length;
          final before = Map.of(records.values);
          open();
          if (change == 'repeat') open();
          await t.pumpAndSettle();
          final dialogs = find.byType(AlertDialog, skipOffstage: false);
          if (change == 'repeat' || change == 'late cancel') {
            expect(dialogs, findsOneWidget);
            final cancel = _press(t, 'Cancel');
            cancel();
            await t.pumpAndSettle();
            expect(dialogs, findsNothing);
            await t.tap(find.text(label));
            await t.pumpAndSettle();
            if (change == 'late cancel') {
              cancel();
              await t.pumpAndSettle();
            }
            expect(dialogs, findsOneWidget);
            await t.tap(find.text('Cancel'));
            await t.pumpAndSettle();
          }
          expect(t.takeException(), isNull);
          expect(dialogs, findsNothing);
          expect(find.byType(ImportedJointDartSdkReviewScreen), findsNothing);
          expect(host.calls, calls);
          expect(records.writes, hasLength(checks));
          expect(records.values, before);
          expect(owner.store.readBusy, isFalse);
          if (change != 'closure') {
            expect(sdk ? owner.canOpenSdk : owner.canCompare, isTrue);
          }
        } finally {
          await t.pumpWidget(const SizedBox());
          await owner.cleanupFuture;
        }
      });
    }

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

  for (final verify in [false, true]) {
    final next = verify ? 'SDK verification' : 'comparison';
    testWidgets('retained Stop comparison cannot interrupt a new $next', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 2600);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = ready(), host = f.Host();
      final owner = f.controller(records, host);
      var gate = Completer<void>();
      host.action = (request) async {
        await gate.future;
        return f.observed(request);
      };
      try {
        await t.pumpWidget(
          MaterialApp(
            home: ImportedJointCommitEditComparisonScreen(controller: owner),
          ),
        );
        await t.pumpAndSettle();
        final first = owner.compare(owner.request!);
        await t.idle();
        await t.pump();
        final stale = _press(t, 'Stop comparison');
        gate.complete();
        await first;
        final previous = owner.lastObserved!;
        final request = owner.resultRequest!;

        // The old button is still on screen until the next frame.
        if (verify) {
          final pending = owner.verifySdkHandoff(request, previous);
          expect(owner.verifyingHandoff, isTrue);
          stale();
          expect(await pending, isTrue);
          expect(owner.canOpenSdk, isTrue);
          expect(host.calls, 1);
          expect(host.cancels, 0);
        } else {
          await owner.load();
          expect(owner.request, isNot(same(request)));
          expect(owner.request!.digest, request.digest);
          gate = Completer<void>();
          final pending = owner.compare(owner.request!);
          await t.idle();
          expect(host.calls, 2);
          stale();
          await t.pump();
          expect(host.cancels, 0);
          expect(owner.canStop, isTrue);
          final stop = _press(t, 'Stop comparison');
          stop();
          stop();
          await t.idle();
          expect(host.cancels, 1);
          expect(owner.store.readBusy, isTrue);
          gate.complete();
          await pending;
          expect(owner.resultCurrent, isFalse);
        }
        expect(owner.store.readBusy, isFalse);
        expect(owner.result, same(previous));
        expect(owner.lastObserved, same(previous));
        expect(owner.lastObservedRequest, same(request));
        expect(records.writes, everyElement(isEmpty));
        await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
        stale();
        await t.idle();
        expect(host.cancels, verify ? 0 : 1);
      } finally {
        if (!gate.isCompleted) gate.complete();
        if (!owner.isDisposed) await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
      }
    });
  }

  testWidgets(
    'one comparison prompt leaves Stop visible during an approved read',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 2600);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = ready(), host = f.Host(), gate = Completer<void>();
      final owner = f.controller(records, host);
      host.action = (request) async {
        await gate.future;
        return f.observed(request);
      };
      try {
        await t.pumpWidget(
          MaterialApp(
            home: ImportedJointCommitEditComparisonScreen(controller: owner),
          ),
        );
        await t.pumpAndSettle();
        final open = _press(t, 'Compare current copies');
        open();
        open();
        await t.pumpAndSettle();
        await t.tap(find.text('Allow one comparison read').last);
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        expect(host.calls, 1);
        expect(find.byType(AlertDialog), findsNothing);
        expect(owner.canStop, isTrue);
        await t.tap(find.text('Stop comparison'));
        await t.pump();
        expect(host.cancels, 1);
        gate.complete();
        await t.pumpAndSettle();
        expect(owner.result, isNull);
        expect(owner.store.readBusy, isFalse);
        expect(records.writes, everyElement(isEmpty));
      } finally {
        if (!gate.isCompleted) gate.complete();
        await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
      }
    },
  );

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
  for (final change in [
    'reload',
    'replacement',
    'closure',
    'foreign lease',
    'rapid repeat',
  ]) {
    testWidgets('comparison entry stays pinned across $change', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 1800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const label = 'Review joint original and proposed copies';
      final records = ready();
      ImportedJointCommitEditController makeOwner() =>
          ImportedJointCommitEditController(
            root: '/project',
            store: ImportedJointCommitEditStore(
              records,
              journalRunner: (job) async => runJointEditJournalJob(job),
            ),
            host: JointEditHost(),
            reader: JointRecheckHost(),
          );
      var owner = makeOwner();
      Widget home() =>
          MaterialApp(home: ImportedJointCommitEditScreen(controller: owner));
      VoidCallback? entry() => tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
          .onPressed;
      Object? lease;
      try {
        await tester.pumpWidget(home());
        await tester.pumpAndSettle();
        final old = entry()!, shown = owner.history!;
        if (change == 'closure') {
          await tester.pumpWidget(const SizedBox());
        } else if (change == 'replacement') {
          owner = makeOwner();
          await tester.pumpWidget(home());
        } else if (change == 'reload') {
          await owner.load();
        }
        await tester.pumpAndSettle();
        final current = owner.history!;
        if (change == 'reload' || change == 'replacement') {
          expect(current, isNot(same(shown)));
          expect(current.digest, shown.digest);
        }
        final before = Map.of(records.values), checks = records.writes.length;
        if (change == 'rapid repeat') {
          // The second activation arrives before the first route builds.
          old();
          old();
          final first = await _openedComparison(tester);
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(entry(), isNotNull);
          await tester.tap(find.text(label));
          final retry = await _openedComparison(tester);
          expect(retry, isNot(same(first)));
          expect(retry.expectedEditHistoryDigest, current.digest);
          expect(retry.result, isNull);
          expect(records.writes, everyElement(isEmpty));
          expect(records.values, before);
          return;
        }
        if (change == 'foreign lease') {
          lease = owner.store.acquire();
          await tester.tap(find.text(label));
          expect(tester.takeException(), isNull);
          expect(
            tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
            isFalse,
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('Another source worker'), findsOneWidget);
          expect(find.textContaining('retry the comparison'), findsOneWidget);
          owner.store.requireLease(lease);
          owner.store.release(lease);
          lease = null;
        }
        expect(old, returnsNormally);
        expect(owner.history, same(current));
        expect(owner.error, isNull);
        expect(records.writes, hasLength(checks));
        expect(records.values, before);
        expect((owner.host as JointEditHost).calls, 0);
        expect((owner.reader as JointRecheckHost).calls, 0);
        if (change == 'closure') return;
        expect(
          tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
          isFalse,
        );
        expect(entry(), isNotNull);
        if (change == 'foreign lease') {
          await tester.tap(find.text(label));
          final comparison = await _openedComparison(tester);
          expect(
            comparison.selectedAttemptId,
            current.lastPrepared!.request.attemptId,
          );
          expect(comparison.expectedEditHistoryDigest, current.digest);
          expect(comparison.result, isNull);
          expect(records.writes, everyElement(isEmpty));
          expect(records.values, before);
        }
      } finally {
        if (lease != null) owner.store.release(lease);
        await tester.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
      }
    });
  }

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
      final comparison = await _openedComparison(tester);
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
