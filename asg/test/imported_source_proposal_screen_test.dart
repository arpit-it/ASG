// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:asg/models/imported_plan.dart';
import 'package:asg/models/imported_source_context.dart';
import 'package:asg/models/project_source_observation.dart';
import 'package:asg/models/requirements_board.dart';

import 'imported_plan_test.dart' as plan_fixture;

import 'package:asg/views/imported_source_proposal_screen.dart';
import 'package:asg/services/imported_source_proposal_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/controllers/imported_source_proposal_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_source_proposal_controller_test.dart' as fixture;

VoidCallback _press(WidgetTester t, String label) => t
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    )
    .onPressed!;

void main() {
  for (final label in ['Recheck captured files', 'Compare with a commit']) {
    testWidgets('saved source proposal ignores obsolete $label actions', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1100, 3000);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final owner = fixture.proposalController(await fixture.proposalRecords());
      final calls = <int>[];
      Future<void> mount(int? id) async {
        await t.pumpWidget(
          MaterialApp(
            home: ImportedSourceProposalScreen(
              controller: owner,
              onBaseline: id == null || label != 'Recheck captured files'
                  ? null
                  : (record) {
                      expect(record, same(owner.saved));
                      calls.add(id);
                    },
              onCommitComparison: id == null || label != 'Compare with a commit'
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
  }

  const open = 'Save comparison locally';
  const save = 'Save comparison';
  for (final scenario in [
    'dismissed save',
    'dismissed cancel',
    'covered page',
    'covered dialog',
    'replaced owner',
    'new preview',
    'reverted edit',
  ]) {
    testWidgets('source save ignores $scenario and accepts fresh consent', (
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
          MaterialApp(home: ImportedSourceProposalScreen(controller: owner)),
        );
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField), 'Reviewed replacement');
        await t.pumpAndSettle();
        await preview();
      }

      await mount();
      final entry = _press(t, open);
      if (scenario == 'replaced owner') {
        owner = fixture.proposalController(records);
        await mount();
      } else if (scenario == 'new preview') {
        await preview();
      }
      entry();
      await t.pumpAndSettle();
      if (scenario == 'replaced owner' || scenario == 'new preview') {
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
            final page = t.element(find.byType(ImportedSourceProposalScreen));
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
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(
          of: dialog,
          matching: find.text('Target: lib/main.dart'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dialog,
          matching: find.text('Proposal SHA-256: ${owner.proposal!.digest}'),
        ),
        findsOneWidget,
      );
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

  testWidgets(
    'reverting an edit during preview still requires a fresh review',
    (t) async {
      final records = await fixture.proposalRecords();
      final owner = fixture.proposalController(records);
      await t.pumpWidget(
        MaterialApp(home: ImportedSourceProposalScreen(controller: owner)),
      );
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Pending replacement');
      final editor = t.widget<TextField>(find.byType(TextField)).controller!;
      final gate = records.gate = Completer<void>();
      _press(t, 'Preview read-only diff')();
      expect(owner.busy, isTrue);
      editor.text = 'Other replacement';
      editor.text = 'Pending replacement';
      gate.complete();
      await t.pumpAndSettle();
      expect(owner.canSave, isFalse);
      expect(owner.stale, isTrue);
      _press(t, 'Preview read-only diff')();
      await t.pumpAndSettle();
      expect(owner.canSave, isTrue);
      expect(records.updatesSeen, everyElement(isEmpty));
    },
  );

  testWidgets('file switches preserve exact drafts and invalidate previews', (
    t,
  ) async {
    final r = await fixture.proposalRecords();
    final names = ['lib/main.dart', 'lib/other.dart'];
    final capture = ImportedSourceContext.capture(
      inspection: plan_fixture.finding(),
      requirements: RequirementsBoard(),
      request: ProjectSourceReadRequest(
        root: '/project',
        python: '/python',
        selectedPaths: names,
      ),
      observation: ProjectSourceObservation.fromJson(
        jsonEncode({
          'version': 1,
          'scope': 'project-source-files',
          'status': 'observed',
          'reason': null,
          'source_verified': false,
          'selected_paths': names,
          'files': [
            for (final path in names)
              {
                'path': path,
                'byte_length': utf8.encode(path).length,
                'sha256': sha256.convert(utf8.encode(path)).toString(),
                'content_base64': base64Encode(utf8.encode(path)),
              },
          ],
        }),
      ),
    );
    r.values[ImportedPlanStore.key('/project')] = jsonEncode(
      ImportedPlan(
        text: 'Review replacement',
        context: capture.recordJson,
        approved: true,
        recordedAt: DateTime.utc(2026),
      ).toJson(),
    );
    ImportedSourceProposalController create() =>
        ImportedSourceProposalController(
          inspection: plan_fixture.finding(),
          context: capture,
          store: ImportedSourceProposalStore(r),
        );
    final c = create();
    await t.pumpWidget(
      MaterialApp(home: ImportedSourceProposalScreen(controller: c)),
    );
    await t.pumpAndSettle();
    TextEditingController editor() =>
        t.widget<TextField>(find.byType(TextField)).controller!;
    Future<void> select(String path) async {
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
    await t.ensureVisible(find.text('Preview read-only diff'));
    await t.pumpAndSettle();
    await t.tap(find.text('Preview read-only diff'));
    await t.pumpAndSettle();
    expect(c.error, isNull);
    expect(c.proposal, isNotNull);
    expect(c.proposal!.source.path, names.last);
    expect(c.proposal!.replacement, 'Draft B');
    await select(names.first);
    expect(c.stale, isTrue);
    expect(c.canSave, isFalse);
    expect(r.updatesSeen, everyElement(isEmpty));
    final next = create();
    await t.pumpWidget(
      MaterialApp(home: ImportedSourceProposalScreen(controller: next)),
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
        MaterialApp(home: ImportedSourceProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Changed literal source');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      expect(c.proposal!.replacement, 'Changed literal source');
      final previous = c.proposal;
      await tester.ensureVisible(find.byType(TextField));
      final oversized = List.filled(16385, 'x').join();
      await tester.enterText(find.byType(TextField), oversized);
      await tester.ensureVisible(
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
        home: ImportedSourceProposalScreen(controller: c),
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
        MaterialApp(home: ImportedSourceProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Saved from consent');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      expect(find.text('Save comparison locally?'), findsOneWidget);
      expect(r.values[ImportedSourceProposalStore.key('/project')], isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.saved, isNull);
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      final raw = c.saved!.encode();
      expect(r.values[ImportedSourceProposalStore.key('/project')], raw);
      await tester.pumpWidget(const SizedBox());
      r.values.remove(ImportedPlanStore.key('/project'));
      final history = ImportedSourceProposalController.history(
        root: '/project',
        store: ImportedSourceProposalStore(r),
      );
      await tester.pumpWidget(
        MaterialApp(home: ImportedSourceProposalScreen(controller: history)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Saved source comparison'), findsOneWidget);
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
        MaterialApp(home: ImportedSourceProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Retain draft');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      r.values.remove(ImportedPlanStore.key('/project'));
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      expect(c.saved, isNull);
      expect(r.values[ImportedSourceProposalStore.key('/project')], isNull);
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
        MaterialApp(home: ImportedSourceProposalScreen(controller: original)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Old pending consent');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Preview read-only diff'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      final replacementRecords = await fixture.proposalRecords();
      final replacement = ImportedSourceProposalController.history(
        root: '/other',
        store: ImportedSourceProposalStore(replacementRecords),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedSourceProposalScreen(controller: replacement),
        ),
      );
      await tester.pumpAndSettle();
      expect(original.isDisposed, isTrue);
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      expect(
        originalRecords.values[ImportedSourceProposalStore.key('/project')],
        isNull,
      );
      expect(
        replacementRecords.values[ImportedSourceProposalStore.key('/other')],
        isNull,
      );
      expect(find.text('Saved source comparison'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    },
  );
}
