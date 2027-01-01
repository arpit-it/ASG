// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/views/imported_linked_commit_copy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_copy_controller_test.dart' as fixture;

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
