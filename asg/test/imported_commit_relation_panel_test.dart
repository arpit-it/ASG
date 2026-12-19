// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_commit_relation_controller.dart';
import 'package:asg/views/imported_commit_relation_panel.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';

import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

import 'imported_commit_relation_controller_test.dart'
    show relationWidgetFixture;

const _review = 'Review commit relationship';
const _read = 'Read commit relationship';

VoidCallback _action(WidgetTester tester, String label) => tester
    .widget<ButtonStyleButton>(
      find.widgetWithText(label == 'Cancel' ? TextButton : FilledButton, label),
    )
    .onPressed!;

Future<void> _show(
  WidgetTester tester,
  ImportedCommitRelationController owner,
) async {
  final head = owner.head;
  addTearDown(() {
    owner.dispose();
    head.dispose();
    head.workfile.dispose();
    head.workfile.index.dispose();
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ImportedCommitRelationPanel(
            head: head,
            records: owner.store.records,
            controller: owner,
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('retained Stop cannot cancel the next relationship read', (
    t,
  ) async {
    final (_, _, host, owner) = await relationWidgetFixture();
    await _show(t, owner);
    VoidCallback stop() => t
        .widget<TextButton>(
          find.widgetWithText(TextButton, 'Stop relationship read'),
        )
        .onPressed!;
    host.gate = Completer();
    final first = owner.inspect((await owner.prepare())!, confirmed: true);
    await t.pump();
    expect(host.calls, 1);
    final stale = stop();
    host.gate!.complete();
    await first;
    final previous = owner.observation!;

    // The first operation finished but its Stop is still on screen.
    host.gate = Completer();
    final next = owner.inspect((await owner.prepare())!, confirmed: true);
    await t.idle();
    expect(host.calls, 2);
    stale();
    await t.pump();
    expect(host.cancels, 0);
    expect(owner.canStop, isTrue);

    final current = stop();
    current();
    current();
    await t.pumpAndSettle();
    await next;
    expect(host.cancels, 1);
    expect(owner.store.readBusy, isFalse);
    expect(owner.observation, same(previous));
    expect(owner.observationCurrent, isFalse);
    expect(owner.canPrepare, isTrue);
    await t.pumpWidget(const SizedBox());
    expect(owner.isDisposed, isTrue);
    expect(current, returnsNormally);
  });

  testWidgets(
    'retired confirmation cannot open after the prepare notification',
    (tester) async {
      final (_, _, host, owner) = await relationWidgetFixture();
      await _show(tester, owner);
      void retire() {
        if (owner.confirming) {
          unawaited(owner.inspect(owner.selection!.request, confirmed: false));
        }
      }

      owner.addListener(retire);
      await tester.tap(find.text(_review));
      await tester.pumpAndSettle();
      owner.removeListener(retire);
      expect(find.byType(AlertDialog), findsNothing);
      expect(owner.canPrepare, isTrue);
      expect(host.calls, 0);
      await tester.tap(find.text(_review));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_read));
      await tester.pumpAndSettle();
      expect(host.calls, 1);
    },
  );

  testWidgets(
    'Stop keeps the previous relationship and allows a fresh review',
    (tester) async {
      final (_, _, host, owner) = await relationWidgetFixture();
      await _show(tester, owner);
      Future<void> read() async {
        await tester.tap(find.text(_review));
        await tester.pumpAndSettle();
        await tester.tap(find.text(_read));
        await tester.pump();
      }

      await read();
      await tester.pumpAndSettle();
      final first = owner.observation!;
      host.gate = Completer<void>();
      await read();
      expect(host.calls, 2);
      await tester.tap(find.text('Stop relationship read'));
      await tester.pumpAndSettle();
      expect(host.cancels, 1);
      expect(owner.observation, same(first));
      expect(owner.observationCurrent, isFalse);
      expect(owner.canPrepare, isTrue);
      await read();
      await tester.pumpAndSettle();
      expect(host.calls, 3);
      expect(owner.observationCurrent, isTrue);
    },
  );

  for (final answer in [_read, 'Cancel']) {
    testWidgets('dismissed $answer cannot answer a replacement review', (
      tester,
    ) async {
      final (records, _, host, owner) = await relationWidgetFixture();
      await _show(tester, owner);
      await tester.tap(find.text(_review));
      await tester.pumpAndSettle();
      final lateAnswer = _action(tester, answer);
      _action(tester, 'Cancel')();
      await tester.pump();
      records.values[PublicGitRefSelectionStore.key('/project')] =
          publicLocalRecord(commit: 'c' * 40);
      // The previous dialog is still mounted during this exit transition.
      _action(tester, _review)();
      await tester.pump();
      expect(owner.confirming, isTrue);
      lateAnswer();
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      expect(owner.confirming, isTrue);
      expect(
        find.text('Historical public commit: ${'c' * 40}'),
        findsOneWidget,
      );
      await tester.tap(find.text(_read));
      await tester.pumpAndSettle();
      expect(host.calls, 1);
      expect(owner.resultRequest!.publicOid, 'c' * 40);
      expect(tester.takeException(), isNull);
    });
  }

  for (final stage in ['entry', 'preparation', 'reply']) {
    testWidgets('covered relationship panel retires $stage and allows retry', (
      tester,
    ) async {
      final (records, _, host, owner) = await relationWidgetFixture();
      await _show(tester, owner);
      final page = tester.element(find.byType(ImportedCommitRelationPanel));
      final open = _action(tester, _review);
      records.updatesSeen.clear();
      if (stage == 'preparation') {
        open();
        expect(owner.busy, isTrue);
      } else if (stage == 'reply') {
        open();
        await tester.pumpAndSettle();
        _action(tester, _read)();
      }
      final other = showDialog<void>(
        context: page,
        builder: (_) => const AlertDialog(title: Text('Other task')),
      );
      if (stage == 'entry') open();
      await tester.pumpAndSettle();
      if (stage == 'entry') expect(records.updatesSeen, isEmpty);
      expect(host.calls, 0);
      expect(owner.canPrepare, isTrue);
      expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
      expect(find.text('Other task'), findsOneWidget);
      Navigator.of(page).pop();
      await tester.pumpAndSettle();
      await other;
      await tester.tap(find.text(_review));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_read));
      await tester.pumpAndSettle();
      expect(host.calls, 1);
      expect(owner.observationCurrent, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a relationship entry cannot transfer to a new owner', (
    tester,
  ) async {
    final (_, _, host, owner) = await relationWidgetFixture();
    final (records, _, nextHost, next) = await relationWidgetFixture();
    await _show(tester, owner);
    final open = _action(tester, _review);
    await _show(tester, next);
    expect(owner.isDisposed, isTrue);
    records.updatesSeen.clear();
    open();
    await tester.pumpAndSettle();
    expect(records.updatesSeen, isEmpty);
    expect(next.canPrepare, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    expect(host.calls, 0);
    expect(nextHost.calls, 0);
    final current = _action(tester, _review);
    current();
    current();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
    await tester.tap(find.text(_read));
    await tester.pumpAndSettle();
    expect(nextHost.calls, 1);
  });

  testWidgets('disposed relationship prompts ignore retained replies', (
    tester,
  ) async {
    final (_, _, host, owner) = await relationWidgetFixture();
    await _show(tester, owner);
    await tester.tap(find.text(_review));
    await tester.pumpAndSettle();
    final yes = _action(tester, _read), no = _action(tester, 'Cancel');
    await tester.pumpWidget(const SizedBox());
    expect(yes, returnsNormally);
    expect(no, returnsNormally);
    expect(host.calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'foreign injected owner refuses without dispatch or record writes',
    (tester) async {
      final (r, h, host, c) = await relationWidgetFixture();
      final (other, otherHead, otherHost, otherController) =
          await relationWidgetFixture();
      final before = Map.of(r.values);
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedCommitRelationPanel(
            head: h,
            records: r,
            controller: otherController,
          ),
        ),
      );
      expect(tester.takeException(), isStateError);
      expect(host.calls, 0);
      expect(otherHost.calls, 0);
      expect(r.values, before);
      expect(other.values, isNotEmpty);
      await tester.pumpWidget(const SizedBox());
      for (final pair in [(c, h), (otherController, otherHead)]) {
        pair.$1.dispose();
        pair.$2.dispose();
        pair.$2.workfile.dispose();
        pair.$2.workfile.index.dispose();
      }
      await tester.pump();
      await tester.pump();
    },
  );

  testWidgets(
    'opening and cancelling separate consent performs no native read',
    (tester) async {
      final (r, h, host, c) = await relationWidgetFixture();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedCommitRelationPanel(
                head: h,
                records: r,
                controller: c,
              ),
            ),
          ),
        ),
      );
      expect(host.calls, 0);
      await tester.tap(find.text('Review commit relationship'));
      await tester.pumpAndSettle();
      expect(find.text('Read local commit relationship?'), findsOneWidget);
      expect(find.textContaining('Expected local HEAD:'), findsOneWidget);
      expect(find.textContaining('Historical public commit:'), findsOneWidget);
      expect(host.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      c.dispose();
      h.dispose();
      h.workfile.dispose();
      h.workfile.index.dispose();
      await tester.pump();
      await tester.pump();
    },
  );
  testWidgets(
    'explicit separate read shows dated result then retains successful history on unknown',
    (tester) async {
      final (r, h, host, c) = await relationWidgetFixture();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedCommitRelationPanel(
                head: h,
                records: r,
                controller: c,
              ),
            ),
          ),
        ),
      );
      Future<void> read() async {
        await tester.tap(find.text('Review commit relationship'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Read commit relationship'));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        });
        await tester.pumpAndSettle();
      }

      await read();
      expect(host.calls, 1);
      expect(find.text('Relationship: local_descendant'), findsOneWidget);
      r.values[PublicGitRefSelectionStore.key('/project')] = publicLocalRecord(
        commit: 'c' * 40,
      );
      host.unknown = true;
      await read();
      expect(
        find.text('Previous successful relationship — historical'),
        findsOneWidget,
      );
      expect(find.text('Relationship: unknown'), findsOneWidget);
      expect(find.text('Unknown: bounds'), findsOneWidget);
      expect(find.text('Historical public tip: ${'b' * 40}'), findsOneWidget);
      expect(
        find.text('Read historical public tip: ${'c' * 40}'),
        findsOneWidget,
      );
      expect(find.text('Historical distances: 1 / 0'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      c.dispose();
      h.dispose();
      h.workfile.dispose();
      h.workfile.index.dispose();
      await tester.pump();
      await tester.pump();
    },
  );
}
