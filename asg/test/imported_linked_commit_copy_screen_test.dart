// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/imported_linked_commit_copy_controller.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/views/imported_linked_commit_copy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_copy_controller_test.dart' as fixture;
import 'imported_linked_commit_copy_recheck_store_test.dart'
    show linkedRecheckRecords;

VoidCallback _press(WidgetTester tester, String label) => tester
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    )
    .onPressed!;

CheckboxListTile _inspection(WidgetTester tester) =>
    tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));

Future<fixture.CopyRecords> _records(bool recovery) async {
  final records = await fixture.copyRecords();
  if (recovery) {
    final original = fixture.copyController(
      records,
      fixture.CopyHost()..fail = true,
    );
    await original.load();
    await original.review('/copies');
    await original.prepare(original.draft!);
    original.dispose();
    await original.cleanupFuture;
    records.updatesSeen.clear();
  }
  return records;
}

void main() {
  for (final (action, historyOnly) in [
    ('Review this saved copy for a read-only recheck', true),
    ('Open linked proposed-copy history', true),
    ('Review a separate linked proposed copy', false),
  ]) {
    testWidgets('saved receipt requires a verified reload for $action', (
      t,
    ) async {
      await t.binding.setSurfaceSize(const Size(1200, 2600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      // The receipt remains readable independently of an active Plan.
      final records = await linkedRecheckRecords();
      final before = Map.of(records.values);
      final host = fixture.CopyHost();
      final owner = ImportedLinkedCommitCopyController(
        root: '/project',
        inspection: historyOnly ? null : planningInspection(),
        store: ImportedLinkedCommitCopyStore(records),
        host: host,
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: owner)),
      );
      await t.pumpAndSettle();
      final button = find.widgetWithText(OutlinedButton, action);
      final route = ModalRoute.of(t.element(button))!;
      final receipt = owner.history!;
      final queued = _press(t, action);

      // A refused transaction leaves even the cached bytes unchanged.
      records.fail = true;
      await owner.load();
      records.fail = false;
      expect(owner.error, isNotNull);
      expect(owner.history, same(receipt));
      queued();
      expect(route.isCurrent, isTrue);
      await t.pumpAndSettle();
      expect(
        find.text('Last durably confirmed original copy — historical'),
        findsOneWidget,
      );
      expect(t.widget<OutlinedButton>(button).onPressed, isNull);

      _press(t, 'Reload copy inputs and history')();
      await t.pumpAndSettle();
      expect(owner.history!.recordJson, receipt.recordJson);
      expect(owner.canReview, isFalse);
      queued();
      expect(route.isCurrent, isTrue);

      // A controller update can retire a press without replacing the receipt.
      final previous = _press(t, action);
      owner.invalidateDraft();
      previous();
      expect(route.isCurrent, isTrue);
      await t.pumpAndSettle();

      final fresh = _press(t, action);
      records.values.remove(ImportedLinkedCommitCopyStore.key(owner.root));
      fresh();
      expect(route.isCurrent, isTrue);
      expect(host.calls, 0);
      expect(records.updatesSeen.every((entry) => entry.isEmpty), isTrue);
      records.values[ImportedLinkedCommitCopyStore.key(owner.root)] =
          receipt.recordJson;
      expect(records.values, before);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    });
  }

  for (final action in [
    'Reload copy inputs and history',
    'Review original copy',
    'Choose folder',
  ]) {
    testWidgets('failed copy reload retires queued $action', (t) async {
      await t.binding.setSurfaceSize(const Size(1200, 2600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final records = await fixture.copyRecords();
      final before = Map.of(records.values);
      final host = fixture.CopyHost();
      final picker = fixture.DeferredCopyPicker();
      final owner = ImportedLinkedCommitCopyController(
        root: '/project',
        inspection: planningInspection(),
        store: ImportedLinkedCommitCopyStore(records),
        host: host,
        picker: picker,
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: owner)),
      );
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '/copies');
      await t.pumpAndSettle();
      final queued = _press(t, action);
      final history = owner.history;
      final key = ImportedLinkedCommitCopyStore.key(owner.root);
      records.values[key] = '{';
      await owner.load();
      expect(owner.history, same(history));
      expect(owner.canReview, isFalse);
      expect(owner.error, isNotNull);
      records.values.remove(key);

      // The failure retains the old history. A successful reload restores
      // the same path and a null draft. Neither revives a queued press.
      const reload = 'Reload copy inputs and history';
      if (action == reload) {
        queued();
        await t.pumpAndSettle();
        expect(owner.error, isNotNull);
      }
      await t.pumpAndSettle();
      _press(t, reload)();
      await t.pumpAndSettle();
      expect(owner.error, isNull);
      expect(owner.canReview, isTrue);
      if (action != reload) {
        queued();
        await t.idle();
        expect(owner.busy, isFalse);
        expect(owner.draft, isNull);
      }
      final field = t.widget<TextField>(find.byType(TextField)).controller!;
      expect(field.text, '/copies');
      _press(t, 'Choose folder')();
      expect(owner.busy, isTrue);
      picker.gate.complete('/picked');
      await t.pumpAndSettle();
      expect(field.text, '/picked');
      _press(t, 'Review original copy')();
      await t.pumpAndSettle();
      expect(owner.draft?.destination, '/picked');
      expect(owner.canPrepare, isTrue);
      expect(host.calls, 0);
      expect(records.values, before);
      await t.pumpWidget(const SizedBox());
      await owner.cleanupFuture;
    });
  }

  for (final recovery in [false, true]) {
    final open = recovery
        ? 'Confirm recovery inspection'
        : 'Prepare original copy';
    final approve = recovery ? 'Acknowledge inspection' : 'Create copy';
    for (final scenario in [
      'dismissed approval',
      'dismissed cancel',
      'covered page',
      'replaced controller',
      'reloaded request',
      if (recovery) 'withdrawn inspection',
    ]) {
      testWidgets('$approve ignores $scenario and accepts fresh consent', (
        t,
      ) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(1200, 2600);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetPhysicalSize);
        final records = await _records(recovery);
        final before = Map.of(records.values);
        var host = fixture.CopyHost();
        var owner = fixture.copyController(records, host);

        Future<void> showPage() async {
          await t.pumpWidget(
            MaterialApp(
              home: ImportedLinkedCommitCopyScreen(controller: owner),
            ),
          );
          await t.pumpAndSettle();
          if (!recovery) {
            await t.enterText(find.byType(TextField), '/copies');
            await t.pump();
            await t.tap(find.text('Review original copy'));
            await t.pumpAndSettle();
          }
        }

        await showPage();
        final entry = _press(t, open);
        if (scenario == 'replaced controller' ||
            scenario == 'reloaded request') {
          if (scenario == 'replaced controller') {
            host = fixture.CopyHost();
            owner = fixture.copyController(records, host);
            await showPage();
          } else if (recovery) {
            await owner.load();
          } else {
            await owner.review('/copies');
          }
          entry();
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          _press(t, open)();
        } else {
          entry();
          await t.pumpAndSettle();
          if (recovery) {
            _inspection(t).onChanged!(true);
            await t.pump();
          }
          final yes = _press(t, approve);
          final cancel = _press(t, 'Cancel');
          switch (scenario) {
            case 'dismissed approval':
            case 'dismissed cancel':
              cancel();
              await t.pump();
              entry();
              await t.pump();
              (scenario == 'dismissed approval' ? yes : cancel)();
            case 'covered page':
              final page = t.element(
                find.byType(ImportedLinkedCommitCopyScreen),
              );
              yes();
              final other = showDialog<void>(
                context: page,
                builder: (_) => const AlertDialog(title: Text('Other action')),
              );
              await t.pumpAndSettle();
              entry();
              await t.pumpAndSettle();
              expect(find.byType(AlertDialog), findsOneWidget);
              Navigator.of(page).pop();
              await t.pumpAndSettle();
              await other;
              entry();
            case 'withdrawn inspection':
              final change = _inspection(t).onChanged!;
              change(false);
              yes();
              change(true);
              await t.pumpAndSettle();
              expect(_inspection(t).value, isFalse);
              _inspection(t).onChanged!(true);
              await t.pump();
              yes();
          }
        }
        await t.pumpAndSettle();
        expect(host.calls, 0);
        expect(records.updatesSeen, everyElement(isEmpty));
        expect(records.values, before);
        expect(find.text(approve), findsOneWidget);
        if (recovery && scenario != 'withdrawn inspection') {
          expect(_inspection(t).value, isFalse);
          _inspection(t).onChanged!(true);
          await t.pump();
        }
        final consent = _press(t, approve);
        final cancel = _press(t, 'Cancel');
        final change = recovery ? _inspection(t).onChanged : null;
        consent();
        consent();
        await t.pumpAndSettle();
        expect(host.calls, recovery ? 0 : 1);
        expect(owner.history!.needsRecovery, isFalse);
        expect(owner.history!.lastPrepared != null, !recovery);
        await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
        consent();
        cancel();
        change?.call(false);
        expect(t.takeException(), isNull);
      });
    }
  }
}
