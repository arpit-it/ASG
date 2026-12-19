// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_commit_context.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/views/imported_commit_comparison_screen.dart';
import 'package:asg/services/imported_plan_store.dart';

import 'imported_commit_comparison_controller_test.dart'
    show CommitHost, baselineRecords, commitController;
import 'imported_source_baseline_test.dart' show baselineSaved;

const _entry = 'Compare with commit';
const _read = 'Read commit content';

VoidCallback _action(WidgetTester t, String label) {
  final type = switch (label) {
    'Cancel' => TextButton,
    'Stop' => OutlinedButton,
    _ => FilledButton,
  };
  return t
      .widget<ButtonStyleButton>(find.widgetWithText(type, label))
      .onPressed!;
}

void _recheckControls() {
  for (final reply in [_read, 'Cancel']) {
    testWidgets('dismissed $reply cannot answer a later recheck', (t) async {
      final host = CommitHost(baselineSaved());
      final records = await baselineRecords(host.saved);
      final owner = commitController(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedCommitComparisonScreen(controller: owner)),
      );
      _action(t, _entry)();
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      final stale = _action(t, reply);
      _action(t, 'Cancel')();
      await t.pump();
      await t.enterText(find.byType(TextField), 'b' * 40);
      await t.pump();
      _action(t, _entry)();
      await t.pump();
      expect(owner.confirming, isTrue);
      stale();
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(host.reads, 0);
      expect(owner.confirming, isTrue);
      final approve = _action(t, _read);
      approve();
      approve();
      await t.pumpAndSettle();
      expect(host.reads, 1);
      expect(owner.comparison!.request.commit, 'b' * 40);
      expect(owner.store.readOwned, isFalse);
      expect(records.updatesSeen, everyElement(isEmpty));
      await t.pumpWidget(const SizedBox());
      expect(approve, returnsNormally);
    });
  }

  for (final stage in ['entry', 'preparation', 'approval', 'verification']) {
    testWidgets('covered $stage cannot start a recheck read', (t) async {
      final host = CommitHost(baselineSaved());
      final records = await baselineRecords(host.saved);
      final owner = commitController(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedCommitComparisonScreen(controller: owner)),
      );
      final page = t.element(find.byType(ImportedCommitComparisonScreen));
      final open = _action(t, _entry);
      if (stage != 'entry') open();
      if (stage == 'approval' || stage == 'verification') {
        await t.pump();
        if (stage == 'verification') records.gate = Completer();
        _action(t, _read)();
        if (stage == 'verification') {
          await t.idle();
          expect(records.updatesSeen, hasLength(2));
        }
      }
      final other = showDialog<void>(
        context: page,
        builder: (_) => const AlertDialog(title: Text('Other task')),
      );
      if (stage == 'entry') open();
      records.gate?.complete();
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(host.reads, 0);
      expect(owner.canRecheck, isTrue);
      expect(owner.store.readOwned, isFalse);
      expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
      Navigator.of(page).pop();
      await t.pumpAndSettle();
      await other;
      _action(t, _entry)();
      await t.pump();
      _action(t, _read)();
      await t.pumpAndSettle();
      expect(host.reads, 1);
      expect(owner.comparison, isNotNull);
    });
  }

  testWidgets('old Stop cannot interrupt a new recheck before repaint', (
    t,
  ) async {
    final host = CommitHost(baselineSaved());
    final records = await baselineRecords(host.saved);
    final owner = commitController(records, host);
    await t.pumpWidget(
      MaterialApp(home: ImportedCommitComparisonScreen(controller: owner)),
    );
    final firstAnswer = Completer<bool>();
    final first = owner.recheck(confirm: (_) => firstAnswer.future);
    await t.pump();
    final stale = _action(t, 'Stop');
    firstAnswer.complete(true);
    await first;
    final previous = owner.comparison!;
    final answer = Completer<bool>();
    final next = owner.recheck(confirm: (_) => answer.future);
    await t.idle();
    expect(owner.confirming, isTrue);
    stale();
    await t.pump();
    expect(owner.canStop, isTrue);
    expect(host.cancels, 1);
    final current = _action(t, 'Stop');
    current();
    current();
    expect(host.cancels, 2);
    expect(owner.store.readOwned, isTrue);
    answer.complete(true);
    await next;
    await t.pumpAndSettle();
    expect(host.reads, 1);
    expect(owner.comparison, same(previous));
    expect(owner.stale, isTrue);
    expect(owner.canRecheck, isTrue);
    expect(owner.store.readOwned, isFalse);
  });
}

VoidCallback _plan(WidgetTester t) => t
    .widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Review committed source and plan'),
    )
    .onPressed!;

void _planningControls() {
  for (final change in ['comparison', 'owner', 'inspection', 'callback']) {
    testWidgets('retained planning action cannot follow a changed $change', (
      t,
    ) async {
      final host = CommitHost(baselineSaved());
      final records = await baselineRecords(host.saved);
      final before = Map.of(records.values);
      var owner = commitController(records, host);
      final plans = <ImportedCommitContext>[];
      final replacementPlans = <ImportedCommitContext>[];
      var onPlan = plans.add;
      ProjectInspection inspect() => ProjectInspection(
        root: host.saved.root,
        packageName: 'example',
        dartSdk: '^3.0.0',
        runners: ['web'],
      );
      var inspection = inspect();
      Future<void> show() => t.pumpWidget(
        MaterialApp(
          home: ImportedCommitComparisonScreen(
            controller: owner,
            inspection: inspection,
            onPlan: onPlan,
          ),
        ),
      );
      await owner.recheck(confirm: (_) async => true);
      final original = owner.comparison!;
      await show();
      final stale = _plan(t);
      switch (change) {
        case 'comparison':
          // A fresh result for the same commit still needs a fresh action.
          await owner.recheck(confirm: (_) async => true);
          expect(owner.comparison, isNot(same(original)));
        case 'owner':
          owner = commitController(records, CommitHost(host.saved));
          await owner.recheck(confirm: (_) async => true);
        case 'inspection':
          inspection = inspect();
        case 'callback':
          onPlan = replacementPlans.add;
      }
      await show();
      records.updatesSeen.clear();
      stale();
      await t.pumpAndSettle();
      expect(records.updatesSeen, isEmpty);
      expect(plans, isEmpty);
      expect(replacementPlans, isEmpty);
      _plan(t)();
      await t.pumpAndSettle();
      final result = (change == 'callback' ? replacementPlans : plans).single;
      expect(result.commit, owner.commit);
      expect(result.sourceVerified, isFalse);
      expect(owner.store.readOwned, isFalse);
      expect(records.values, before);
      expect(records.updatesSeen, everyElement(isEmpty));
    });
  }

  for (final stage in ['entry', 'handoff']) {
    testWidgets('covered planning $stage cannot open a plan', (t) async {
      final host = CommitHost(baselineSaved());
      final records = await baselineRecords(host.saved);
      final owner = commitController(records, host);
      await owner.recheck(confirm: (_) async => true);
      final plans = <ImportedCommitContext>[];
      await t.pumpWidget(
        MaterialApp(
          home: ImportedCommitComparisonScreen(
            controller: owner,
            inspection: ProjectInspection(
              root: host.saved.root,
              packageName: 'example',
              dartSdk: '^3.0.0',
              runners: ['web'],
            ),
            onPlan: plans.add,
          ),
        ),
      );
      final page = t.element(find.byType(ImportedCommitComparisonScreen));
      final plan = _plan(t);
      records.updatesSeen.clear();
      if (stage == 'handoff') {
        records.gate = Completer();
        plan();
        await t.idle();
        expect(owner.store.readOwned, isTrue);
      }
      final other = showDialog<void>(
        context: page,
        builder: (_) => const AlertDialog(title: Text('Other task')),
      );
      if (stage == 'entry') plan();
      records.gate?.complete();
      await t.pumpAndSettle();
      expect(plans, isEmpty);
      expect(owner.store.readOwned, isFalse);
      expect(records.updatesSeen, hasLength(stage == 'entry' ? 0 : 1));
      Navigator.of(page).pop();
      await other;
      await t.pumpAndSettle();
      _plan(t)();
      await t.pumpAndSettle();
      expect(plans.single.commit, owner.commit);
      expect(records.updatesSeen, everyElement(isEmpty));
      expect(host.reads, 1);
    });
  }
}

void main() {
  group('planning controls', _planningControls);
  group('recheck controls', _recheckControls);
  testWidgets(
    'no automatic read; explicit consent cancel and confirm preserve saved records',
    (tester) async {
      final saved = baselineSaved(), host = CommitHost(baselineSaved());
      final r = await baselineRecords(saved),
          before = Map<String, String>.of(
            (await baselineRecords(saved)).values,
          );
      final c = commitController(r, host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitComparisonScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(host.reads, 0);
      await tester.tap(find.text('Compare with commit'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Read selected commit content?'), findsOneWidget);
      expect(find.text('test/peer.dart'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.reads, 0);
      await tester.tap(find.text('Compare with commit'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Read commit content'));
      await tester.pumpAndSettle();
      expect(c.comparison!.matched, true);
      expect(host.reads, 1);
      expect(r.values, before);
      expect(r.updatesSeen, everyElement(isEmpty));
    },
  );
  testWidgets('changed inputs during read consent prevent source dispatch', (
    tester,
  ) async {
    final saved = baselineSaved(), host = CommitHost(baselineSaved());
    final r = await baselineRecords(saved);
    final owner = commitController(r, host);
    await tester.pumpWidget(
      MaterialApp(home: ImportedCommitComparisonScreen(controller: owner)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compare with commit'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    r.values[ImportedPlanStore.key(saved.root)] = 'changed';
    await tester.tap(find.text('Read commit content'));
    await tester.pumpAndSettle();
    expect(host.reads, 0);
    expect(owner.comparison, isNull);
    expect(owner.error, isNotNull);
  });
  testWidgets('replaced controller cannot inherit old read consent', (
    tester,
  ) async {
    final saved = baselineSaved(),
        firstHost = CommitHost(baselineSaved()),
        secondHost = CommitHost(baselineSaved());
    final r = await baselineRecords(saved);
    final original = commitController(r, firstHost),
        replacement = commitController(r, secondHost);
    await tester.pumpWidget(
      MaterialApp(home: ImportedCommitComparisonScreen(controller: original)),
    );
    await tester.pumpAndSettle();
    final oldEntry = _action(tester, _entry);
    oldEntry();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(
      MaterialApp(
        home: ImportedCommitComparisonScreen(controller: replacement),
      ),
    );
    await tester.pumpAndSettle();
    expect(original.isDisposed, true);
    await tester.tap(find.text('Read commit content'));
    await tester.pumpAndSettle();
    expect(firstHost.reads, 0);
    expect(secondHost.reads, 0);
    expect(replacement.comparison, isNull);
    oldEntry();
    await tester.pump();
    expect(replacement.canRecheck, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
  });
  testWidgets(
    'unsupported host does not offer a read or lose historical context',
    (tester) async {
      final saved = baselineSaved(),
          host = CommitHost(baselineSaved())..supported = false;
      final c = commitController(await baselineRecords(saved), host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitComparisonScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Immutable commit reads are unavailable'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Compare with commit'),
            )
            .onPressed,
        isNull,
      );
      expect(host.reads, 0);
    },
  );
  testWidgets('narrow large-text read consent and result remain scrollable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final saved = baselineSaved(), host = CommitHost(baselineSaved());
    final c = commitController(await baselineRecords(saved), host);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedCommitComparisonScreen(controller: c),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Compare with commit'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Compare with commit'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Read commit content'));
    await tester.pumpAndSettle();
    expect(c.comparison!.matched, true);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'full commit input is required and never resolves a branch automatically',
    (tester) async {
      final saved = baselineSaved(), host = CommitHost(baselineSaved());
      final c = commitController(await baselineRecords(saved), host)
        ..setCommit('');
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitComparisonScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      final button = find.widgetWithText(FilledButton, 'Compare with commit');
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.enterText(find.byType(TextField), 'HEAD');
      await tester.pump();
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      expect(host.reads, 0);
      await tester.enterText(find.byType(TextField), 'a' * 40);
      await tester.pump();
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      expect(host.reads, 0);
    },
  );
}
