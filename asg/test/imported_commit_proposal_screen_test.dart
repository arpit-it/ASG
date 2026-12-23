// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/views/imported_commit_proposal_screen.dart';
import 'package:asg/services/imported_commit_proposal_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/controllers/imported_commit_proposal_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_commit_proposal_controller_test.dart' as fixture;
import 'imported_commit_proposal_record_test.dart' show capturedCommitPlan;
import 'imported_plan_test.dart' as plan_fixture;

import 'dart:convert';

import 'package:asg/models/imported_plan.dart';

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
    final owner = fixture.proposalController(await fixture.proposalRecords());
    final calls = <int>[];
    Future<void> mount(int? id) async {
      await t.pumpWidget(
        MaterialApp(
          home: ImportedCommitProposalScreen(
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
    const label = 'Prepare original commit copy';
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
    testWidgets('direct save ignores $scenario and accepts fresh consent', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1100, 2200);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = await fixture.proposalRecords();
      final before = Map.of(records.values);
      var owner = fixture.proposalController(records);
      Future<void> preview() async {
        await t.tap(find.text('Preview read-only diff'));
        await t.pumpAndSettle();
        expect(owner.canSave, isTrue);
      }

      Future<void> mount() async {
        await t.pumpWidget(
          MaterialApp(home: ImportedCommitProposalScreen(controller: owner)),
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
        owner = fixture.proposalController(records);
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
            final page = t.element(find.byType(ImportedCommitProposalScreen));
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

  testWidgets('file switches preserve exact drafts and invalidate previews', (
    t,
  ) async {
    final r = await fixture.proposalRecords();
    final names = ['lib/main.dart', 'lib/other.dart'];
    final capture = capturedCommitPlan(
      texts: {for (final name in names) name: name},
    );
    r.values[ImportedPlanStore.key('/project')] = jsonEncode(
      ImportedPlan(
        text: 'Review replacement',
        context: capture.recordJson,
        approved: true,
        recordedAt: DateTime.utc(2026),
      ).toJson(),
    );
    ImportedCommitProposalController create() =>
        ImportedCommitProposalController(
          inspection: plan_fixture.finding(),
          context: capture,
          store: ImportedCommitProposalStore(r),
        );
    final c = create();
    await t.pumpWidget(
      MaterialApp(home: ImportedCommitProposalScreen(controller: c)),
    );
    await t.pumpAndSettle();
    TextEditingController editor() =>
        t.widget<TextField>(find.byType(TextField)).controller!;
    Future<void> select(String path) async {
      await reveal(t, find.byType(DropdownButtonFormField<String>));
      t
          .widget<DropdownButtonFormField<String>>(
            find.byType(DropdownButtonFormField<String>),
          )
          .onChanged!(path);
      await t.pumpAndSettle();
    }

    await t.enterText(find.byType(TextField), '  draft A\r\n');
    editor().selection = const TextSelection(baseOffset: 2, extentOffset: 7);
    await select(names.last);
    await t.enterText(find.byType(TextField), '');
    await select(names.first);
    expect(editor().text, '  draft A\r\n');
    expect(
      editor().selection,
      const TextSelection(baseOffset: 2, extentOffset: 7),
    );
    await select(names.first);
    expect(editor().text, '  draft A\r\n');
    await select(names.last);
    expect(editor().text, isEmpty);
    await t.enterText(find.byType(TextField), 'Draft B');
    await reveal(t, find.text('Preview read-only diff'));
    await t.pumpAndSettle();
    await t.tap(find.text('Preview read-only diff'));
    await t.pumpAndSettle();
    expect(c.error, isNull);
    expect(c.proposal, isNotNull);
    expect(c.proposal!.source.source.path, names.last);
    expect(c.proposal!.replacement, 'Draft B');
    await select(names.first);
    expect(c.stale, isTrue);
    expect(c.canSave, isFalse);
    expect(r.updatesSeen, everyElement(isEmpty));
    final next = create();
    await t.pumpWidget(
      MaterialApp(home: ImportedCommitProposalScreen(controller: next)),
    );
    await t.pumpAndSettle();
    expect(editor().text, names.first);
    expect(c.isDisposed, isTrue);
    await t.pumpWidget(const SizedBox());
    expect(next.isDisposed, isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'author preview keeps invalid replacement and previous comparison',
    (tester) async {
      final records = await fixture.proposalRecords();
      final c = fixture.proposalController(records);
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Changed literal source');
      await reveal(
        tester,
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      expect(c.proposal!.replacement, 'Changed literal source');
      final previous = c.proposal;
      await reveal(tester, find.byType(TextField));
      final oversized = List.filled(16385, 'x').join();
      await tester.enterText(find.byType(TextField), oversized);
      await reveal(
        tester,
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      expect(c.proposal, same(previous));
      expect(c.stale, isTrue);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        oversized,
      );
      expect(records.updatesSeen, everyElement(isEmpty));
      await tester.pumpWidget(const SizedBox());
      expect(c.isDisposed, isTrue);
    },
  );
  testWidgets('review scrolls at narrow width and large text', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = fixture.proposalController(await fixture.proposalRecords());
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedCommitProposalScreen(controller: c),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byType(TextField),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(find.byType(TextField), 'Replacement');
    await tester.scrollUntilVisible(
      find.text('Preview read-only diff'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Preview read-only diff'));
    await tester.pumpAndSettle();
    expect(c.proposal, isNotNull);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'save requires explicit storage consent; cancel preserves bytes and history reopens independently',
    (tester) async {
      final r = await fixture.proposalRecords();
      final c = fixture.proposalController(r);
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Saved from consent');
      await reveal(
        tester,
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      expect(find.text('Save committed comparison locally?'), findsOneWidget);
      expect(r.values[ImportedCommitProposalStore.key('/project')], isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.saved, isNull);
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      final raw = c.saved!.encode();
      expect(r.values[ImportedCommitProposalStore.key('/project')], raw);
      await tester.pumpWidget(const SizedBox());
      r.values.remove(ImportedPlanStore.key('/project'));
      final history = ImportedCommitProposalController.history(
        root: '/project',
        store: ImportedCommitProposalStore(r),
      );
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitProposalScreen(controller: history)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Saved committed-source comparison'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(history.saved!.encode(), raw);
      expect(find.text('Preview read-only diff'), findsNothing);
    },
  );
  testWidgets(
    'saved plan changing while consent is open refuses save and retains draft',
    (tester) async {
      final r = await fixture.proposalRecords();
      final c = fixture.proposalController(r);
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Retain draft');
      await reveal(
        tester,
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      r.values.remove(ImportedPlanStore.key('/project'));
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      expect(c.saved, isNull);
      expect(r.values[ImportedCommitProposalStore.key('/project')], isNull);
      expect(c.proposal!.replacement, 'Retain draft');
      expect(c.error, isNotNull);
    },
  );
  testWidgets(
    'replacing controller while save consent is open cannot retarget consent',
    (tester) async {
      final originalRecords = await fixture.proposalRecords();
      final original = fixture.proposalController(originalRecords);
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitProposalScreen(controller: original)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Old pending consent');
      await reveal(
        tester,
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      final staleSave = _press(tester, 'Save comparison');
      final replacementRecords = await fixture.proposalRecords();
      final replacement = ImportedCommitProposalController.history(
        root: '/other',
        store: ImportedCommitProposalStore(replacementRecords),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedCommitProposalScreen(controller: replacement),
        ),
      );
      await tester.pumpAndSettle();
      expect(original.isDisposed, isTrue);
      expect(find.text('Save comparison'), findsNothing);
      staleSave();
      await tester.pumpAndSettle();
      expect(
        originalRecords.values[ImportedCommitProposalStore.key('/project')],
        isNull,
      );
      expect(
        replacementRecords.values[ImportedCommitProposalStore.key('/other')],
        isNull,
      );
      expect(find.text('Saved committed-source comparison'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    },
  );
}

Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(finder);
}
