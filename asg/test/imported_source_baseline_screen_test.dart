// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_source_baseline_screen.dart';
import 'package:asg/services/imported_plan_store.dart';

import 'imported_source_baseline_controller_test.dart'
    show BaselineHost, baselineRecords, baselineController;
import 'imported_source_baseline_test.dart' show baselineSaved;

const _entry = 'Recheck captured files';
const _read = 'Read selected files';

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
      final host = BaselineHost(baselineSaved());
      final records = await baselineRecords(host.saved);
      final owner = baselineController(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedSourceBaselineScreen(controller: owner)),
      );
      _action(t, _entry)();
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      final stale = _action(t, reply);
      _action(t, 'Cancel')();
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
      expect(owner.comparison!.matched, isTrue);
      expect(owner.store.readOwned, isFalse);
      expect(records.updatesSeen, everyElement(isEmpty));
      await t.pumpWidget(const SizedBox());
      expect(approve, returnsNormally);
    });
  }

  for (final stage in ['entry', 'preparation', 'approval', 'verification']) {
    testWidgets('covered $stage cannot start a recheck read', (t) async {
      final host = BaselineHost(baselineSaved());
      final records = await baselineRecords(host.saved);
      final owner = baselineController(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedSourceBaselineScreen(controller: owner)),
      );
      final page = t.element(find.byType(ImportedSourceBaselineScreen));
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
    final host = BaselineHost(baselineSaved());
    final records = await baselineRecords(host.saved);
    final owner = baselineController(records, host);
    await t.pumpWidget(
      MaterialApp(home: ImportedSourceBaselineScreen(controller: owner)),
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

void main() {
  group('recheck controls', _recheckControls);
  testWidgets(
    'no automatic read; explicit consent cancel and confirm preserve saved records',
    (tester) async {
      final saved = baselineSaved(), host = BaselineHost(baselineSaved());
      final r = await baselineRecords(saved),
          before = Map<String, String>.of(
            (await baselineRecords(saved)).values,
          );
      final c = baselineController(r, host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedSourceBaselineScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(host.reads, 0);
      await tester.tap(find.text('Recheck captured files'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Read captured files again?'), findsOneWidget);
      expect(find.text('test/peer.dart'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.reads, 0);
      await tester.tap(find.text('Recheck captured files'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Read selected files'));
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
    final saved = baselineSaved(), host = BaselineHost(baselineSaved());
    final r = await baselineRecords(saved);
    final owner = baselineController(r, host);
    await tester.pumpWidget(
      MaterialApp(home: ImportedSourceBaselineScreen(controller: owner)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recheck captured files'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    r.values[ImportedPlanStore.key(saved.root)] = 'changed';
    await tester.tap(find.text('Read selected files'));
    await tester.pumpAndSettle();
    expect(host.reads, 0);
    expect(owner.comparison, isNull);
    expect(owner.error, isNotNull);
  });
  testWidgets('replaced controller cannot inherit old read consent', (
    tester,
  ) async {
    final saved = baselineSaved(),
        firstHost = BaselineHost(baselineSaved()),
        secondHost = BaselineHost(baselineSaved());
    final r = await baselineRecords(saved);
    final original = baselineController(r, firstHost),
        replacement = baselineController(r, secondHost);
    await tester.pumpWidget(
      MaterialApp(home: ImportedSourceBaselineScreen(controller: original)),
    );
    await tester.pumpAndSettle();
    final oldEntry = _action(tester, _entry);
    oldEntry();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(
      MaterialApp(home: ImportedSourceBaselineScreen(controller: replacement)),
    );
    await tester.pumpAndSettle();
    expect(original.isDisposed, true);
    await tester.tap(find.text('Read selected files'));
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
          host = BaselineHost(baselineSaved())..supported = false;
      final c = baselineController(await baselineRecords(saved), host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedSourceBaselineScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Contained source reads are unavailable'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Recheck captured files'),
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
    final saved = baselineSaved(), host = BaselineHost(baselineSaved());
    final c = baselineController(await baselineRecords(saved), host);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedSourceBaselineScreen(controller: c),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Recheck captured files'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Recheck captured files'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Read selected files'));
    await tester.pumpAndSettle();
    expect(c.comparison!.matched, true);
    expect(tester.takeException(), isNull);
  });
}
