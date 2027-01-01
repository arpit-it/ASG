// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_commit_edit_comparison_screen.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/views/imported_linked_commit_edit_screen.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;

import 'imported_linked_commit_edit_comparison_controller_test.dart' as f;
import 'imported_linked_commit_edit_comparison_store_test.dart'
    show ready, Records;
import 'imported_linked_commit_edit_store_test.dart'
    show readyOriginalCopy, selectedRequest;
import 'imported_linked_commit_edit_comparison_request_test.dart'
    as fixture
    show history;
import 'imported_commit_copy_screen_test.dart' show reveal;

Future<Records> _preparedCopies() async {
  final original = await readyOriginalCopy();
  final store = ImportedLinkedCommitEditStore(
    original.records,
    journalRunner: (job) async => runLinkedEditJournalJob(job),
  );
  final lease = store.acquire();
  try {
    final selection = await store.read(planningInspection(), lease: lease);
    final prepared = fixture.history(selectedRequest(selection));
    final records = Records();
    records.values.addAll(original.records.values);
    records.values[ImportedLinkedCommitEditStore.key(prepared.root)] =
        prepared.recordJson;
    return records;
  } finally {
    store.release(lease);
    original.c.dispose();
    original.plan.dispose();
  }
}

void main() {
  for (final covered in [false, true]) {
    final action = covered ? 'covered' : 'pre-comparison';
    testWidgets('$action reload preserves matching SDK review', (t) async {
      final records = ready(), host = f.Host();
      final owner = f.controller(records, host);
      var reviews = 0;
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitEditComparisonScreen(
            controller: owner,
            onReviewSdk: (request, result) {
              expect(request, same(owner.request));
              expect(result, same(owner.result));
              reviews++;
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      final reload = find.widgetWithText(
        OutlinedButton,
        'Reload comparison review',
      );
      final review = find.widgetWithText(
        OutlinedButton,
        'Review linked SDK read',
      );
      await reveal(t, reload);
      final before = t.widget<OutlinedButton>(reload).onPressed!;
      final request = owner.request!;
      await reveal(t, find.text('Compare current copies'));
      await t.tap(find.text('Compare current copies'));
      await t.pumpAndSettle();
      await t.tap(find.text('Allow one comparison read'));
      await t.pumpAndSettle();
      await reveal(t, review);
      final result = owner.result!;
      expect(owner.resultCurrent, isTrue);
      expect(t.widget<OutlinedButton>(review).onPressed, isNotNull);
      final checks = records.writes.length;

      if (covered) {
        final current = t.widget<OutlinedButton>(reload).onPressed!;
        final navigator = Navigator.of(t.element(reload));
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold()),
        );
        await t.pumpAndSettle();
        current();
        await t.pumpAndSettle();
        navigator.pop();
      } else {
        before();
      }
      await t.pumpAndSettle();
      expect(owner.resultCurrent, isTrue);
      expect(owner.request, same(request));
      expect(owner.result, same(result));
      expect(records.writes, hasLength(checks));
      await t.tap(review);
      await t.pumpAndSettle();
      expect(reviews, 1);

      await t.ensureVisible(reload);
      await t.tap(reload);
      await t.pumpAndSettle();
      expect(owner.request, isNot(same(request)));
      expect(owner.canCompare, isTrue);
      expect(owner.resultCurrent, isFalse);
      expect(owner.lastObserved, same(result));
      expect(t.widget<OutlinedButton>(review).onPressed, isNull);
      expect(host.calls, 1);
      expect(records.writes, everyElement(isEmpty));
    });
  }

  testWidgets('review action cannot follow a later comparison', (t) async {
    final c = f.controller(ready(), f.Host());
    var calls = 0;
    await t.pumpWidget(
      MaterialApp(
        home: ImportedLinkedCommitEditComparisonScreen(
          controller: c,
          onReviewSdk: (request, result) {
            expect(request, same(c.request));
            expect(result, same(c.result));
            calls++;
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    const label = 'Review linked SDK read';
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

  for (final reply in ['Cancel', 'Allow one comparison read']) {
    testWidgets('dismissed $reply cannot answer a new linked read', (t) async {
      final records = ready(), host = f.Host();
      final owner = f.controller(records, host);
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitEditComparisonScreen(controller: owner),
        ),
      );
      await t.pumpAndSettle();
      final open = find.text('Compare current copies');
      await reveal(t, open);
      const approve = 'Allow one comparison read';
      await t.tap(open);
      await t.pumpAndSettle();
      final stale = t
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text(reply),
              matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
            ),
          )
          .onPressed!;
      await t.tap(find.text('Cancel'));
      await t.pump();
      await t.tap(open);
      await t.pump();
      stale();
      await t.pumpAndSettle();
      expect(host.calls, 0);
      expect(find.text(approve), findsOneWidget);
      await t.tap(find.text(approve));
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(records.writes, everyElement(isEmpty));
    });
  }
  testWidgets(
    'old linked comparison button cannot review a replacement request',
    (t) async {
      final host = f.Host(), owner = f.controller(ready(), host);
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitEditComparisonScreen(controller: owner),
        ),
      );
      await t.pumpAndSettle();
      await reveal(t, find.text('Compare current copies'));
      final stale = t
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Compare current copies'),
          )
          .onPressed!;
      final old = owner.request!;
      await owner.load();
      expect(owner.request, isNot(same(old)));
      stale();
      await t.pumpAndSettle();
      expect(find.text('Allow one comparison read'), findsNothing);
      expect(host.calls, 0);
    },
  );

  testWidgets(
    'Stop reload retires SDK review until a new confirmed comparison',
    (t) async {
      await t.binding.setSurfaceSize(const Size(1200, 2600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final records = ready(), host = f.Host();
      final store = f.TrackingComparisonStore(records);
      final owner = f.trackedController(records, host, store);
      var reviews = 0;
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitEditComparisonScreen(
            controller: owner,
            onReviewSdk: (_, _) => reviews++,
          ),
        ),
      );
      await t.pumpAndSettle();
      await owner.compare(owner.request!);
      await t.pumpAndSettle();
      final reload = find.text('Reload comparison review');
      final compare = find.widgetWithText(
        FilledButton,
        'Compare current copies',
      );
      final sdk = find.widgetWithText(OutlinedButton, 'Review linked SDK read');
      final oldReview = t.widget<OutlinedButton>(sdk).onPressed!;
      final gate = Completer<void>();
      store.onRefresh = () => gate.future;
      await t.tap(reload);
      await t.pump();
      try {
        await t.tap(find.text('Stop reload'));
        await t.pump();
        expect(find.text('Stop reload'), findsNothing);
        expect(store.readBusy, isTrue);
      } finally {
        gate.complete();
        await t.pumpAndSettle();
      }
      expect(find.text('Previous read — historical: matching'), findsOneWidget);
      expect(t.widget<FilledButton>(compare).onPressed, isNull);
      expect(t.widget<OutlinedButton>(sdk).onPressed, isNull);
      await t.tap(reload);
      await t.pumpAndSettle();
      await t.tap(compare);
      await t.pumpAndSettle();
      expect((host.calls, host.cancels), (1, 0));
      await t.tap(find.text('Allow one comparison read'));
      await t.pumpAndSettle();
      oldReview();
      expect(reviews, 0);
      await t.tap(sdk);
      expect(reviews, 1);
      expect(host.calls, 2);
      expect(records.writes, everyElement(isEmpty));
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    },
  );

  testWidgets('retained Stop cannot cancel a later linked comparison', (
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
    await t.pumpWidget(
      MaterialApp(
        home: ImportedLinkedCommitEditComparisonScreen(controller: owner),
      ),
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
    gate.complete();
    await first;
    final previous = owner.lastObserved!;

    // Start the replacement before the old button repaints.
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
    final current = stop();
    current();
    current();
    await t.idle();
    expect(host.cancels, 1);
    expect(owner.store.readBusy, isTrue);
    gate.complete();
    await pending;
    expect(owner.store.readBusy, isFalse);
    expect(owner.resultCurrent, isFalse);
    expect(owner.result, same(previous));
    expect(owner.lastObserved, same(previous));
    expect(records.writes, everyElement(isEmpty));
    await t.pumpWidget(const SizedBox());
    await owner.cleanupFuture;
    final cancels = host.cancels;
    stale();
    current();
    await t.idle();
    expect(host.cancels, cancels);
  });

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
  for (final entry in [
    'Open saved linked comparison',
    'Open saved linked baseline-copy history',
    'Open saved linked proposed-copy history',
  ]) {
    testWidgets('$entry pins comparison without reading either copy', (
      tester,
    ) async {
      final active = entry == 'Open saved linked comparison';
      final records = active ? await _preparedCopies() : ready();
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(
            inspection: planningInspection(),
            records: records,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text(entry));
      await tester.tap(find.text(entry));
      if (active) {
        await tester.pumpAndSettle();
        final original = find.text('Review linked original-baseline copy');
        await reveal(tester, original);
        await tester.tap(original);
      }
      VoidCallback? openEdit;
      if (entry != 'Open saved linked proposed-copy history') {
        await tester.pumpAndSettle();
        final edit = active
            ? 'Review a separate linked proposed copy'
            : 'Open linked proposed-copy history';
        await reveal(tester, find.text(edit));
        openEdit = tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, edit))
            .onPressed!;
        await tester.tap(find.text(edit));
      }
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
      final screen = tester.widget<ImportedLinkedCommitEditScreen>(
        find.byType(ImportedLinkedCommitEditScreen),
      );
      expect(history.historyOnly, !active);
      if (openEdit != null) {
        openEdit();
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<ImportedLinkedCommitEditScreen>(
                find.byType(ImportedLinkedCommitEditScreen),
              )
              .controller,
          same(history),
        );
      }
      expect(screen.onCompare, isNotNull);
      final prepared = history.history!.lastPrepared!;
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
      expect(comparison.expectedEditHistoryDigest, history.history!.digest);
      expect(comparison.selectedAttemptId, prepared.request.attemptId);
      expect(comparison.result, isNull);
      expect(comparison.lastObserved, isNull);
      expect(
        tester
            .widget<ImportedLinkedCommitEditComparisonScreen>(
              find.byType(ImportedLinkedCommitEditComparisonScreen),
            )
            .onReviewSdk,
        isNotNull,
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
      expect(comparison.result, isNull);
      expect(comparison.lastObserved, isNull);
      expect(records.values, before);
      expect(records.writes, everyElement(isEmpty));
    });
  }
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
