// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_linked_commit_proposal_controller.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/imported_plan_store.dart';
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
  for (final historyOnly in [true, false]) {
    testWidgets('a failed reload keeps history read-only until a fresh '
        'review (historyOnly=$historyOnly)', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1100, 3400);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = await previewRecords();
      final original = previewController(records);
      await original.load();
      await original.preview(
        original.context!.files.first.source.path,
        'Saved replacement',
      );
      await original.save(original.proposal!);
      final saved = original.saved!;
      final key = ImportedLinkedCommitProposalStore.key(original.root);
      final raw = records.values[key]!;
      original.dispose();
      final owner = historyOnly
          ? ImportedLinkedCommitProposalController.history(
              root: saved.root,
              store: ImportedLinkedCommitProposalStore(records),
            )
          : previewController(records);
      const copy = 'Review linked original-baseline copy';
      final reload = historyOnly
          ? 'Reload saved comparison'
          : 'Reload plan and saved comparison';
      final calls = <String>[];
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitProposalScreen(
            controller: owner,
            onPrepareCopy: (record) => calls.add(record.digest),
          ),
        ),
      );
      await t.pumpAndSettle();
      if (!historyOnly) {
        _press(t, 'Open saved comparison')();
        await t.pumpAndSettle();
      }
      final oldCopy = _press(t, copy);
      final oldReload = _press(t, reload);
      records.values[key] = '{';
      oldReload();
      await t.pumpAndSettle();
      expect(owner.historyError, isNotNull);
      expect(owner.saved!.encode(), raw);
      expect(
        find.text('Saved comparison SHA-256: ${saved.digest}'),
        findsOneWidget,
      );
      records.values[key] = raw;
      oldCopy();
      expect(calls, isEmpty);
      expect(
        t
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, copy))
            .onPressed,
        isNull,
      );
      oldReload();
      await t.pumpAndSettle();
      expect(owner.historyError, isNotNull);
      _press(t, reload)();
      await t.pumpAndSettle();
      expect(owner.historyError, isNull);
      oldCopy();
      expect(calls, isEmpty);
      final restored = _press(t, copy);
      restored();
      expect(calls, [saved.digest]);
      records.values.remove(key);
      restored();
      expect(calls, [saved.digest]);
      final remove = _press(t, reload);
      remove();
      await t.pumpAndSettle();
      expect(owner.saved, isNull);
      expect(find.text(copy), findsNothing);
      records.values[key] = raw;
      remove();
      await t.pumpAndSettle();
      expect(owner.saved, isNull);
      // History is independently available when the current Plan is gone.
      records.values.remove(ImportedPlanStore.key(saved.root));
      _press(t, reload)();
      await t.pumpAndSettle();
      expect(owner.saved!.encode(), raw);
      expect(owner.canPreview, isFalse);
      _press(t, copy)();
      expect(calls, [saved.digest, saved.digest]);
      expect(records.values[key], raw);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'a blocked history read requires a fresh retry before copy review',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1100, 3100);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = await previewRecords();
      final original = previewController(records);
      await original.load();
      await original.preview(
        original.context!.files.first.source.path,
        'Approved edit',
      );
      await original.save(original.proposal!);
      final saved = original.saved!;
      original.dispose();
      final owner = ImportedLinkedCommitProposalController.history(
        root: saved.root,
        store: ImportedLinkedCommitProposalStore(records),
      );
      var calls = 0;
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitProposalScreen(
            controller: owner,
            onPrepareCopy: (_) => calls++,
          ),
        ),
      );
      await t.pumpAndSettle();
      const copy = 'Review linked original-baseline copy';
      final retained = _press(t, copy);
      final lease = owner.store.acquire();
      try {
        await owner.load();
      } finally {
        owner.store.release(lease);
      }
      await t.pumpAndSettle();
      expect(owner.saved!.digest, saved.digest);
      expect(owner.historyError, isNotNull);
      expect(find.text(owner.historyError!), findsOneWidget);
      retained();
      expect(calls, 0);
      _press(t, 'Reload saved comparison')();
      await t.pumpAndSettle();
      _press(t, copy)();
      expect(calls, 1);
    },
  );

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
