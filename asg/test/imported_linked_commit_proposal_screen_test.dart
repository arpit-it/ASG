// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_commit_proposal_screen.dart';

import 'imported_linked_commit_proposal_ui_test.dart'
    show previewController, previewRecords;

VoidCallback _press(WidgetTester t, String label) => t
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    )
    .onPressed!;

void main() {
  testWidgets('saved proposal ignores obsolete copy actions', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1100, 3000);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final owner = previewController(await previewRecords());
    final calls = <int>[];
    Future<void> mount(int? id) async {
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitProposalScreen(
            controller: owner,
            onPrepareCopy: id == null
                ? null
                : (record) {
                    expect(record, same(owner.saved));
                    calls.add(id);
                  },
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    await mount(1);
    await t.enterText(find.byType(TextField), 'Reviewed replacement');
    await t.pumpAndSettle();
    await t.tap(find.text('Preview read-only diff'));
    await t.pumpAndSettle();
    _press(t, 'Save comparison locally')();
    await t.pumpAndSettle();
    _press(t, 'Save comparison')();
    await t.pumpAndSettle();
    expect(owner.saved, isNotNull);
    const label = 'Review linked original-baseline copy';
    final old = _press(t, label);
    await mount(2);
    old();
    expect(calls, isEmpty);
    final current = _press(t, label);
    current();
    expect(calls, [2]);
    await mount(null);
    current();
    expect(calls, [2]);
  });

  const open = 'Save comparison locally';
  const save = 'Save comparison';
  for (final scenario in [
    'dismissed save',
    'dismissed cancel',
    'covered page',
    'covered dialog',
    'replaced owner',
    'replaced during save',
    'new preview',
    'reverted edit',
  ]) {
    testWidgets('linked save ignores $scenario and accepts fresh consent', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1100, 2200);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = await previewRecords();
      final before = Map.of(records.values);
      var owner = previewController(records);
      Future<void> preview() async {
        await t.tap(find.text('Preview read-only diff'));
        await t.pumpAndSettle();
        expect(owner.canSave, isTrue);
      }

      Future<void> mount() async {
        await t.pumpWidget(
          MaterialApp(
            home: ImportedLinkedCommitProposalScreen(controller: owner),
          ),
        );
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        await t.enterText(find.byType(TextField), 'Reviewed replacement');
        await t.pumpAndSettle();
        await preview();
      }

      await mount();
      final entry = _press(t, open);
      if (scenario == 'replaced during save') {
        entry();
        await t.pumpAndSettle();
        expect(find.text(save), findsOneWidget);
      }
      if (scenario == 'replaced owner' || scenario == 'replaced during save') {
        owner = previewController(records);
        await mount();
      } else if (scenario == 'new preview') {
        await preview();
      }
      entry();
      await t.pumpAndSettle();
      if (scenario == 'replaced owner' ||
          scenario == 'replaced during save' ||
          scenario == 'new preview') {
        expect(find.byType(AlertDialog), findsNothing);
        _press(t, open)();
      } else {
        final yes = _press(t, save), cancel = _press(t, 'Cancel');
        switch (scenario) {
          case 'dismissed save':
          case 'dismissed cancel':
            cancel();
            await t.pump();
            entry();
            await t.pump();
            (scenario == 'dismissed save' ? yes : cancel)();
          case 'covered page':
          case 'covered dialog':
            final page = t.element(
              find.byType(ImportedLinkedCommitProposalScreen),
            );
            final coverPage = scenario == 'covered page';
            if (coverPage) yes();
            final other = showDialog<void>(
              context: page,
              builder: (_) => const AlertDialog(title: Text('Other action')),
            );
            await t.pumpAndSettle();
            if (coverPage) {
              entry();
            } else {
              yes();
            }
            await t.pumpAndSettle();
            expect(find.text('Other action'), findsOneWidget);
            expect(find.byType(AlertDialog), findsNWidgets(coverPage ? 1 : 2));
            Navigator.of(page).pop();
            await t.pumpAndSettle();
            await other;
            if (coverPage) entry();
          case 'reverted edit':
            final editor = t
                .widget<TextField>(find.byType(TextField))
                .controller!;
            editor.text = 'Withdrawn';
            editor.text = 'Reviewed replacement';
            yes();
            await t.pumpAndSettle();
            expect(owner.stale, isTrue);
            await preview();
            _press(t, open)();
        }
      }
      await t.pumpAndSettle();
      expect(records.values, before);
      expect(records.updatesSeen, everyElement(isEmpty));
      expect(owner.saved, isNull);
      expect(find.text(save), findsOneWidget);
      final consent = _press(t, save), cancel = _press(t, 'Cancel');
      consent();
      consent();
      await t.pumpAndSettle();
      expect(
        records.updatesSeen.where((write) => write.isNotEmpty),
        hasLength(1),
      );
      expect(owner.saved!.proposal.matches(owner.proposal!), isTrue);
      expect(owner.saved!.proposal.replacement, 'Reviewed replacement');
      await t.pumpWidget(const SizedBox());
      entry();
      consent();
      cancel();
      expect(t.takeException(), isNull);
    });
  }
}
