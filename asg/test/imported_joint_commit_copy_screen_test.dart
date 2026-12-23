// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_joint_commit_copy_controller.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/views/imported_joint_commit_copy_recheck_screen.dart';
import 'package:asg/views/imported_joint_commit_copy_screen.dart';
import 'package:asg/views/imported_joint_commit_edit_screen.dart';

import 'imported_joint_commit_copy_store_test.dart'
    show jointCopyFixture, JointCopyHost, activeJointCopy, closeJointCopy;
import 'imported_joint_commit_edit_store_test.dart'
    show jointEditFixture, closeEditFixture;

const _proposed = 'Review separate proposed copy';
const _recheck = 'Review read-only joint copy recheck';
const _history = 'Open joint proposed-copy history';
const _confirm = 'Confirm original-only copy';
const _prepare = 'Prepare original-only copy';
const _recovery = 'Review manual recovery acknowledgement';
const _inspect = 'I inspected and confirmed it stopped';
const _choose = 'Choose destination parent';

class _Picker implements FolderPicker {
  final result = Completer<String?>();
  int calls = 0;
  @override
  bool get supported => true;
  @override
  Future<String?> pick() {
    calls++;
    return result.future;
  }
}

VoidCallback _press(WidgetTester tester, String label) => tester
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    )
    .onPressed!;

class _RouteCounter extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) pushes++;
  }
}

VoidCallback? _entry(WidgetTester tester, String label) => tester
    .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
    .onPressed;

void _largeView(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1050, 2000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('retained Stop cannot cancel a later joint copy', (t) async {
    _largeView(t);
    final (records, joint, plan, parent, store) = await jointCopyFixture();
    final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
    addTearDown(() {
      closeJointCopy(joint, plan, parent);
    });
    await t.pumpWidget(
      MaterialApp(home: ImportedJointCommitCopyScreen(controller: c)),
    );
    await t.pumpAndSettle();
    await c.review('/output');
    records.pendingGate = Completer<void>();
    final first = c.prepare(c.draft!);
    await t.pump();
    final old = _press(t, 'Stop owned copy');
    records.pendingGate!.complete();
    await first;
    await t.pumpAndSettle();
    final completed = c.history!.lastPrepared!.request.digest;
    await c.load();
    await c.review('/other-output');
    host.gate = Completer();
    final second = c.prepare(c.draft!);
    await t.pump();
    expect(host.calls, 2);
    final current = _press(t, 'Stop owned copy');
    old();
    await t.pump();
    final staleCancels = host.cancels;
    current();
    await second;
    await t.pumpAndSettle();
    expect(staleCancels, 0);
    expect(host.cancels, 1);
    expect(c.history!.needsRecovery, isTrue);
    expect(c.history!.lastPrepared!.request.digest, completed);
    expect(store.readBusy, isFalse);
    await t.pumpWidget(const SizedBox());
    await c.cleanupFuture;
  });

  for (final action in [
    'queued edit',
    'queued picker',
    'pending picker',
    'new typed path',
  ]) {
    testWidgets('original prompt: stale $action preserves new destination', (
      tester,
    ) async {
      _largeView(tester);
      final (records, joint, plan, parent, store) = await jointCopyFixture();
      final picker = _Picker(), next = _Picker(), host = JointCopyHost();
      ImportedJointCommitCopyController owner(_Picker picker) =>
          ImportedJointCommitCopyController(
            root: parent.root,
            parent: parent,
            inspection: store.original!.plans.selection.inspection,
            store: store,
            host: host,
            picker: picker,
          );
      var active = owner(picker);
      Widget home() =>
          MaterialApp(home: ImportedJointCommitCopyScreen(controller: active));
      try {
        await tester.pumpWidget(home());
        await tester.pumpAndSettle();
        final old = tester.widget<TextField>(find.byType(TextField));
        final choose = _entry(tester, _choose)!;
        final before = Map.of(records.values);
        if (action == 'pending picker' || action == 'new typed path') {
          choose();
          await tester.pump();
          expect(picker.calls, 1);
        }
        if (action == 'new typed path') {
          old.controller!.text = '/new';
          picker.result.complete('/old-choice');
          await tester.pumpAndSettle();
          choose();
          await tester.pumpAndSettle();
          expect(picker.calls, 1);
        } else {
          active = owner(next);
          await tester.pumpWidget(home());
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), '/new');
        }
        await tester.tap(find.text('Review exact destination'));
        await tester.pumpAndSettle();
        final draft = active.draft!;
        records.updatesSeen.clear();
        if (action == 'queued edit') old.onChanged!('/old');
        if (action == 'queued picker') {
          next.result.complete('/old-choice');
          choose();
        }
        if (action == 'pending picker') picker.result.complete('/old-choice');
        await tester.pumpAndSettle();
        expect(next.calls, 0);
        expect(draft.destination, '/new');
        expect(active.draft, same(draft));
        expect(active.canPrepare, isTrue);
        expect(host.calls, 0);
        expect(records.values, before);
        expect(records.updatesSeen, isEmpty);
        if (action == 'queued edit') {
          next.result.complete('/picked');
          await tester.tap(find.text(_choose));
          await tester.pumpAndSettle();
          expect(find.text('/picked'), findsOneWidget);
          expect(active.canPrepare, isFalse);
        }
      } finally {
        await tester.pumpWidget(const SizedBox());
        await active.cleanupFuture;
        closeJointCopy(joint, plan, parent);
      }
    });
  }

  for (final recovery in [false, true]) {
    final trigger = recovery ? _recovery : _confirm;
    final accept = recovery ? _inspect : _prepare;
    for (final action in [
      'replacement during consent',
      'double tap',
      'late Yes',
      'late Cancel',
      'closed',
      if (recovery) 'reload' else 'destination reversal',
    ]) {
      testWidgets('original prompt: $trigger after $action', (tester) async {
        _largeView(tester);
        final (records, joint, plan, parent, store) = await jointCopyFixture();
        final host = JointCopyHost(),
            copy = activeJointCopy(store, parent, host);
        try {
          await tester.pumpWidget(
            MaterialApp(home: ImportedJointCommitCopyScreen(controller: copy)),
          );
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), '/output');
          await tester.tap(find.text('Review exact destination'));
          await tester.pumpAndSettle();
          if (recovery) {
            host.fail = true;
            await copy.prepare(copy.draft!);
            await tester.pumpAndSettle();
            expect(copy.history!.needsRecovery, isTrue);
          }
          final open = _press(tester, trigger);
          final before = Map.of(records.values), calls = host.calls;
          records.updatesSeen.clear();
          if (action == 'replacement during consent') {
            open();
            await tester.pumpAndSettle();
            final stale = _press(tester, accept);
            final nextHost = JointCopyHost();
            final next = activeJointCopy(store, parent, nextHost);
            await tester.pumpWidget(
              MaterialApp(
                home: ImportedJointCommitCopyScreen(controller: next),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.byType(AlertDialog), findsNothing);
            stale();
            await tester.pumpAndSettle();
            expect(host.calls, calls);
            expect(nextHost.calls, 0);
            expect(records.values, before);
            expect(records.updatesSeen, everyElement(isEmpty));
            expect(tester.takeException(), isNull);
            return;
          }
          if (action == 'closed') {
            await tester.pumpWidget(const SizedBox());
            open();
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(host.calls, calls);
            expect(records.updatesSeen, isEmpty);
            return;
          }
          if (action == 'reload') {
            final saved = copy.history!;
            await copy.load();
            await tester.pumpAndSettle();
            expect(copy.history, isNot(same(saved)));
            expect(copy.history!.digest, saved.digest);
            records.updatesSeen.clear();
            open();
            await tester.pumpAndSettle();
            expect(find.byType(AlertDialog), findsNothing);
            await tester.tap(find.text(trigger));
          } else if (action == 'double tap') {
            open();
            open();
          } else {
            open();
            await tester.pumpAndSettle();
            if (action == 'destination reversal') {
              final field = tester
                  .widget<TextField>(find.byType(TextField))
                  .controller!;
              field.text = '/other';
              field.text = '/output';
              await tester.tap(find.text(accept));
              await tester.pumpAndSettle();
              expect(copy.canPrepare, isFalse);
              expect(host.calls, 0);
              expect(records.updatesSeen, isEmpty);
              await tester.tap(find.text('Review exact destination'));
              await tester.pumpAndSettle();
              field.selection = const TextSelection.collapsed(offset: 1);
              await tester.tap(find.text(trigger));
            } else {
              final late = _press(
                tester,
                action == 'late Cancel' ? 'Cancel' : accept,
              );
              _press(tester, 'Cancel')();
              open();
              late();
            }
          }
          await tester.pumpAndSettle();
          expect(host.calls, calls);
          expect(records.values, before);
          expect(records.updatesSeen, everyElement(isEmpty));
          expect(copy.history!.needsRecovery, recovery);
          expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
          if (action == 'double tap' && !recovery) {
            host.gate = Completer();
            await tester.tap(find.text(accept));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            expect(host.calls, 1);
            expect(find.byType(AlertDialog), findsNothing);
            await tester.tap(find.text('Stop owned copy'));
            await tester.pumpAndSettle();
            expect(host.cancels, 1);
            expect(store.readBusy, isFalse);
            expect(copy.history!.needsRecovery, isTrue);
            expect(copy.history!.lastPrepared, isNull);
          } else {
            await tester.tap(find.text(accept));
            await tester.pumpAndSettle();
            expect(host.calls, 1);
            expect(copy.history!.needsRecovery, isFalse);
            expect(copy.history!.lastPrepared != null, !recovery);
          }
        } finally {
          await tester.pumpWidget(const SizedBox());
          await copy.cleanupFuture;
          closeJointCopy(joint, plan, parent);
        }
      });
    }
  }

  for (final label in [_proposed, _recheck]) {
    for (final change in ['lease', if (label == _proposed) 'journal']) {
      testWidgets('$label refuses a changed $change and allows a fresh retry', (
        tester,
      ) async {
        _largeView(tester);
        final (records, joint, plan, parent, copy, _) =
            await jointEditFixture();
        final store = copy.store,
            key = ImportedJointCommitCopyStore.key(copy.root);
        final original = records.values[key]!;
        Object? lease;
        try {
          await tester.pumpWidget(
            MaterialApp(home: ImportedJointCommitCopyScreen(controller: copy)),
          );
          await tester.pumpAndSettle();
          final shown = copy.history!;
          final prior = _entry(tester, label)!;
          if (change == 'lease') {
            lease = store.acquire();
          } else {
            records.values[key] = 'changed';
          }
          final before = Map.of(records.values);
          records.updatesSeen.clear();
          await tester.tap(find.text(label));
          expect(tester.takeException(), isNull);
          expect(
            tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
            isFalse,
          );
          await tester.pumpAndSettle();
          expect(_entry(tester, label), isNull);
          expect(find.byType(SnackBar), findsOneWidget);
          expect(copy.history, same(shown));
          expect(records.values, before);
          expect(records.updatesSeen, isEmpty);
          if (lease != null) {
            store.requireLease(lease);
            store.release(lease);
            lease = null;
          }
          records.values[key] = original;
          prior();
          expect(
            tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
            isFalse,
          );
          expect(records.updatesSeen, isEmpty);
          await tester.tap(find.text('Reload saved history'));
          await tester.pumpAndSettle();
          expect(_entry(tester, label), isNotNull);
          await tester.tap(find.text(label));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          if (label == _proposed) {
            final screen = tester.widget<ImportedJointCommitEditScreen>(
              find.byType(ImportedJointCommitEditScreen),
            );
            expect(screen.controller.expectedCopyDigest, shown.digest);
          } else {
            final screen = tester.widget<ImportedJointCommitCopyRecheckScreen>(
              find.byType(ImportedJointCommitCopyRecheckScreen),
            );
            expect(screen.controller.expectedHistoryDigest, shown.digest);
          }
          expect(records.updatesSeen, everyElement(isEmpty));
        } finally {
          if (lease != null) store.release(lease);
          await tester.pumpWidget(const SizedBox());
          await closeEditFixture(joint, plan, parent, copy);
        }
      });
    }
  }

  for (final label in [_proposed, _recheck, _history]) {
    testWidgets('$label opens once until the original screen returns', (
      tester,
    ) async {
      _largeView(tester);
      final (records, joint, plan, parent, copy, _) = await jointEditFixture();
      final routes = _RouteCounter();
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routes],
            home: ImportedJointCommitCopyScreen(controller: copy),
          ),
        );
        await tester.pumpAndSettle();
        final before = Map.of(records.values), shown = copy.history!;
        final open = _entry(tester, label)!;
        records.updatesSeen.clear();
        open();
        open();
        expect(routes.pushes, 1);
        expect(records.updatesSeen, isEmpty);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        if (label == _recheck) {
          final recheck = tester
              .widget<ImportedJointCommitCopyRecheckScreen>(
                find.byType(ImportedJointCommitCopyRecheckScreen),
              )
              .controller;
          expect(recheck.expectedHistoryDigest, shown.digest);
          expect(recheck.result, isNull);
        } else {
          final edit = tester
              .widget<ImportedJointCommitEditScreen>(
                find.byType(ImportedJointCommitEditScreen),
              )
              .controller;
          expect(edit.historyOnly, label == _history);
          expect(
            edit.expectedCopyDigest,
            label == _history ? isNull : shown.digest,
          );
          expect(edit.draft, isNull);
          // Let the history codec finish before returning to the original copy.
          for (var i = 0; i < 100 && edit.busy; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
          }
          expect(edit.busy, isFalse);
        }
        await tester.pumpAndSettle();
        open();
        expect(routes.pushes, 1);
        expect(find.byType(SnackBar), findsNothing);
        routes.navigator!.pop();
        await tester.pumpAndSettle();
        expect(copy.history, same(shown));
        await tester.tap(find.text(label));
        expect(routes.pushes, 2);
        await tester.pump();
        expect(records.values, before);
        expect(records.updatesSeen, everyElement(isEmpty));
      } finally {
        await tester.pumpWidget(const SizedBox());
        await closeEditFixture(joint, plan, parent, copy);
      }
    });

    for (final change in ['reload', 'replacement', 'closure']) {
      testWidgets('$label ignores an old action after $change', (tester) async {
        _largeView(tester);
        final (records, joint, plan, parent, copy, _) =
            await jointEditFixture();
        var active = copy;
        Widget home() => MaterialApp(
          home: ImportedJointCommitCopyScreen(controller: active),
        );
        try {
          await tester.pumpWidget(home());
          await tester.pumpAndSettle();
          final old = _entry(tester, label)!, shown = copy.history!;
          if (change == 'closure') {
            await tester.pumpWidget(const SizedBox());
          } else if (change == 'replacement') {
            active = activeJointCopy(copy.store, parent, JointCopyHost());
            await tester.pumpWidget(home());
          } else {
            await copy.load();
          }
          await tester.pumpAndSettle();
          final current = active.history;
          if (change != 'closure') {
            expect(current, isNot(same(shown)));
            expect(current!.digest, shown.digest);
            expect(_entry(tester, label), isNotNull);
          }
          final before = Map.of(records.values);
          records.updatesSeen.clear();
          expect(old, returnsNormally);
          if (change != 'closure') {
            expect(
              tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
              isFalse,
            );
            await tester.pumpAndSettle();
            expect(_entry(tester, label), isNotNull);
            expect(find.byType(SnackBar), findsNothing);
          }
          expect(active.history, same(current));
          expect(active.error, isNull);
          expect(records.updatesSeen, isEmpty);
          expect(records.values, before);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await active.cleanupFuture;
          await closeEditFixture(joint, plan, parent, copy);
        }
      });
    }
  }

  testWidgets(
    'recovery keeps history available after inspection is dismissed',
    (tester) async {
      _largeView(tester);
      final (records, joint, plan, parent, copy, _) = await jointEditFixture();
      try {
        await copy.load();
        await copy.review('/pending-output');
        final pending = copy.history!.begin(
          copy.draft!,
          DateTime.utc(2026, 12, 19),
        );
        records.values[ImportedJointCommitCopyStore.key(copy.root)] =
            pending.recordJson;
        final before = Map.of(records.values);
        records.updatesSeen.clear();
        final routes = _RouteCounter();
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routes],
            home: ImportedJointCommitCopyScreen(controller: copy),
          ),
        );
        await tester.pumpAndSettle();
        expect(copy.history!.needsRecovery, isTrue);
        expect(_entry(tester, _proposed), isNull);
        expect(_entry(tester, _recheck), isNull);
        final open = _entry(tester, _history)!;
        await tester.tap(find.text('Review manual recovery acknowledgement'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        open();
        expect(routes.pushes, 1);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(_history));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final edit = tester
            .widget<ImportedJointCommitEditScreen>(
              find.byType(ImportedJointCommitEditScreen),
            )
            .controller;
        expect(edit.historyOnly, isTrue);
        expect(copy.history!.recordJson, pending.recordJson);
        expect(records.values, before);
        expect(records.updatesSeen, everyElement(isEmpty));
      } finally {
        await tester.pumpWidget(const SizedBox());
        await closeEditFixture(joint, plan, parent, copy);
      }
    },
  );

  testWidgets(
    'queued edits withdraw a pending destination even after reversal',
    (tester) async {
      final (records, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitCopyScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      await tester.enterText(field, '/output');
      final queued = tester.widget<TextField>(field).onChanged!;
      final before = Map.of(records.values);
      records.gate = Completer<void>();
      await tester.tap(find.text('Review exact destination'));
      await tester.pump();
      final enabled = tester.widget<TextField>(field).enabled;
      queued('/other');
      queued('/output');
      records.gate!.complete();
      await tester.pumpAndSettle();
      expect(enabled, isFalse);
      expect(c.canPrepare, isFalse);
      expect(find.text('Confirm original-only copy'), findsNothing);
      expect(host.calls, 0);
      expect(records.values, before);
      await tester.pumpWidget(const SizedBox());
      await c.cleanupFuture;
      closeJointCopy(joint, plan, parent);
    },
  );

  testWidgets('a delayed confirmation cannot consume a replacement review', (
    tester,
  ) async {
    final (records, joint, plan, parent, store) = await jointCopyFixture();
    final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
    await tester.pumpWidget(
      MaterialApp(home: ImportedJointCommitCopyScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '/output');
    await tester.tap(find.text('Review exact destination'));
    await tester.pumpAndSettle();
    final before = Map.of(records.values), old = c.draft!;
    await tester.ensureVisible(find.text('Confirm original-only copy'));
    await tester.tap(find.text('Confirm original-only copy'));
    await tester.pumpAndSettle();
    c.invalidateDraft();
    await c.review('/output');
    expect(c.draft, isNot(same(old)));
    await tester.tap(find.text('Prepare original-only copy'));
    await tester.pumpAndSettle();
    expect(c.error, isNull);
    expect(c.canPrepare, isTrue);
    expect(host.calls, 0);
    expect(records.values, before);
    await tester.pumpWidget(const SizedBox());
    await c.cleanupFuture;
    closeJointCopy(joint, plan, parent);
  });

  testWidgets('confirmation requires the displayed path and a fresh review', (
    tester,
  ) async {
    final (records, joint, plan, parent, store) = await jointCopyFixture();
    final host = JointCopyHost(), c = activeJointCopy(store, parent, host);
    await tester.pumpWidget(
      MaterialApp(home: ImportedJointCommitCopyScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField)).controller!;
    await tester.enterText(find.byType(TextField), '/output');
    final before = Map.of(records.values);
    Future<void> openConfirmation() async {
      await tester.ensureVisible(find.text('Review exact destination'));
      await tester.tap(find.text('Review exact destination'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Confirm original-only copy'));
      await tester.tap(find.text('Confirm original-only copy'));
      await tester.pumpAndSettle();
    }

    await openConfirmation();
    // A controller update does not trigger TextField.onChanged.
    field.text = '/other-output';
    await tester.tap(find.text('Prepare original-only copy'));
    await tester.pumpAndSettle();
    expect(c.canPrepare, isFalse);
    expect(host.calls, 0);
    expect(records.values, before);
    await openConfirmation();
    expect(host.calls, 0);
    await tester.tap(find.text('Prepare original-only copy'));
    await tester.pumpAndSettle();
    expect(host.calls, 1);
    expect(c.history!.lastPrepared!.request.destination, '/other-output');
    await tester.pumpWidget(const SizedBox());
    await c.cleanupFuture;
    closeJointCopy(joint, plan, parent);
  });

  testWidgets(
    'joint copy screen requires separate exact target review and consent',
    (tester) async {
      final (_, joint, plan, parent, store) = await jointCopyFixture();
      final host = JointCopyHost(),
          c = activeJointCopy(store, parent, JointCopyHost());
      c.dispose();
      await c.cleanupFuture;
      final active = activeJointCopy(store, parent, host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitCopyScreen(controller: active)),
      );
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.enterText(find.byType(TextField), '/output');
      await tester.tap(find.text('Review exact destination'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.ensureVisible(find.text('Confirm original-only copy'));
      await tester.tap(find.text('Confirm original-only copy'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      expect(find.text('Confirm separate original-only copy'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.pumpWidget(const SizedBox());
      await active.cleanupFuture;
      closeJointCopy(joint, plan, parent);
    },
  );
}
