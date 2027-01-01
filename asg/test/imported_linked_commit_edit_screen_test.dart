// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_linked_commit_edit_controller.dart';
import 'package:asg/views/imported_linked_commit_edit_screen.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';

import 'imported_linked_commit_edit_store_test.dart' show readyOriginalCopy;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_edit_controller_test.dart' show LinkedEditHost;
import 'imported_linked_commit_copy_recheck_controller_test.dart'
    show LinkedRecheckHost;
import 'imported_linked_commit_proposal_state_test.dart' show changeInput;
import 'imported_commit_copy_screen_test.dart' show reveal;
import 'imported_linked_commit_edit_comparison_store_test.dart' show ready;
import 'imported_linked_commit_edit_comparison_request_test.dart' show intent;

Future<void> read(WidgetTester t) async {
  await reveal(t, find.byType(TextField));
  await t.enterText(find.byType(TextField), '/proposal-output');
  await reveal(t, find.text('Review proposed copy'));
  await t.tap(find.text('Review proposed copy'));
  await t.pumpAndSettle();
}

Future<void> create(WidgetTester t) async {
  await reveal(t, find.text('Prepare proposed copy'));
  await t.tap(find.text('Prepare proposed copy'));
  await t.pumpAndSettle();
}

VoidCallback _action(WidgetTester t, String label) => t
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    )
    .onPressed!;

CheckboxListTile _inspection(WidgetTester t) =>
    t.widget<CheckboxListTile>(find.byType(CheckboxListTile));

class _Picker implements FolderPicker {
  int calls = 0;
  @override
  bool get supported => true;
  @override
  Future<String?> pick() async {
    calls++;
    return '/picked';
  }
}

void main() {
  for (final scenario in [
    'verification refusal',
    'corrupt history',
    'Stop reload',
  ]) {
    testWidgets(
      'compare receipt after $scenario requires a fresh load and new action',
      (t) async {
        await t.binding.setSurfaceSize(const Size(1200, 2600));
        addTearDown(() => t.binding.setSurfaceSize(null));
        final records = ready();
        Completer<void>? gate;
        final before = Map.of(records.values);
        final root = intent().root;
        final key = ImportedLinkedCommitEditStore.key(root);
        final host = LinkedEditHost();
        final reader = LinkedRecheckHost();
        final c = ImportedLinkedCommitEditController(
          root: root,
          host: host,
          reader: reader,
          store: ImportedLinkedCommitEditStore(
            records,
            journalRunner: (job) async {
              await gate?.future;
              return runLinkedEditJournalJob(job);
            },
          ),
        );
        final compared = <String>[];
        await t.pumpWidget(
          MaterialApp(
            home: ImportedLinkedCommitEditScreen(
              controller: c,
              onCompare: (record, id) {
                expect(record.recordJson, before[key]);
                compared.add(id);
              },
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(c.error, isNull);
        final history = c.history!;
        final attempt = history.lastPrepared!.request.attemptId;
        final button = find.widgetWithText(
          OutlinedButton,
          'Compare saved linked proposed copy',
        );
        VoidCallback? current() => t.widget<OutlinedButton>(button).onPressed;
        final queued = current()!;
        if (scenario == 'Stop reload') {
          gate = Completer();
          await t.tap(find.text('Reload proposal inputs and history'));
          await t.pump();
          try {
            expect(
              t
                  .widget<OutlinedButton>(
                    find.widgetWithText(
                      OutlinedButton,
                      'Reload proposal inputs and history',
                    ),
                  )
                  .onPressed,
              isNull,
            );
            await t.tap(find.text('Stop reload'));
            await t.pump();
            expect(find.text('Stop reload'), findsNothing);
            expect(c.store.readBusy, isTrue);
          } finally {
            gate.complete();
            await t.pumpAndSettle();
          }
          expect((host.cancels, reader.cancels), (0, 0));
          expect(c.store.readBusy, isFalse);
          expect(c.error, contains('stopped'));
        } else {
          if (scenario == 'verification refusal') {
            records.beforeCommit = () => throw StateError('refused');
          } else {
            records.values[key] = '{';
          }
          await c.load();
        }
        expect(c.error, isNotNull);
        expect(c.history, same(history));
        records.beforeCommit = null;
        records.values[key] = before[key]!;
        queued();
        expect(compared, isEmpty);
        await t.pumpAndSettle();
        expect(
          find.text('Last durably confirmed proposed copy — historical'),
          findsOneWidget,
        );
        expect(current(), isNull);

        await c.load();
        await t.pumpAndSettle();
        expect(c.error, isNull);
        expect(c.history!.recordJson, history.recordJson);
        queued();
        expect(compared, isEmpty);
        current()!();
        expect(compared, [attempt]);

        final fresh = current()!;
        records.values.remove(key);
        fresh();
        expect(compared, [attempt]);
        records.values[key] = before[key]!;
        await t.pumpWidget(const SizedBox());
        await c.cleanupFuture;
        expect(host.calls, 0);
        expect(reader.calls, 0);
        expect(records.values, before);
        expect(records.writes.every((row) => row.isEmpty), isTrue);
      },
    );
  }

  const choose = 'Choose folder';
  for (final label in [choose, 'Reload proposal inputs and history']) {
    for (final scenario in ['earlier review', 'covered page']) {
      testWidgets('linked edit $label ignores $scenario', (t) async {
        await t.binding.setSurfaceSize(const Size(1200, 2800));
        addTearDown(() => t.binding.setSurfaceSize(null));
        final f = await readyOriginalCopy();
        final before = Map.of(f.records.values);
        final reader = LinkedRecheckHost(), writer = LinkedEditHost();
        final picker = _Picker();
        final owner = ImportedLinkedCommitEditController(
          root: '/project',
          inspection: planningInspection(),
          store: ImportedLinkedCommitEditStore(
            f.records,
            journalRunner: (job) async => runLinkedEditJournalJob(job),
          ),
          host: writer,
          reader: reader,
          picker: picker,
        );
        await t.pumpWidget(
          MaterialApp(home: ImportedLinkedCommitEditScreen(controller: owner)),
        );
        await t.pumpAndSettle();
        final field = t.widget<TextField>(find.byType(TextField)).controller!;
        await t.enterText(find.byType(TextField), '/proposal-output');
        await t.pumpAndSettle();
        final earlier = _action(t, label);
        await t.tap(find.text('Review proposed copy'));
        await t.pumpAndSettle();
        await t.tap(find.text('Read original copy'));
        await t.pumpAndSettle();
        expect(owner.canPrepare, isTrue);
        final draft = owner.draft;
        if (scenario == 'covered page') {
          final covered = _action(t, label);
          await t.tap(find.text('Prepare proposed copy'));
          await t.pumpAndSettle();
          covered();
          await t.pumpAndSettle();
          await t.tap(find.text('Cancel'));
        } else {
          earlier();
        }
        await t.pumpAndSettle();
        expect(picker.calls, 0);
        expect(owner.canPrepare, isTrue);
        expect(owner.draft, same(draft));
        expect(field.text, '/proposal-output');

        await t.tap(find.text(label));
        await t.pumpAndSettle();
        expect(owner.canPrepare, isFalse);
        expect(owner.canReview, isTrue);
        expect(picker.calls, label == choose ? 1 : 0);
        expect(field.text, label == choose ? '/picked' : '/proposal-output');
        expect(reader.calls, 1);
        expect(writer.calls, 0);
        expect(f.records.values, before);
      });
    }
  }

  testWidgets('saved comparison ignores replaced and removed handlers', (
    t,
  ) async {
    final f = await readyOriginalCopy();
    final owner = ImportedLinkedCommitEditController(
      root: '/project',
      inspection: planningInspection(),
      store: ImportedLinkedCommitEditStore(
        f.records,
        journalRunner: (job) async => runLinkedEditJournalJob(job),
      ),
      host: LinkedEditHost(),
      reader: LinkedRecheckHost(),
    );
    await owner.load();
    await owner.review(
      '/proposal-output',
      readAuthorized: true,
      expectedReview: owner.readReview,
    );
    await owner.prepare(owner.draft!);
    expect(owner.history!.lastPrepared, isNotNull);
    final calls = <int>[];
    Future<void> mount(int? id) async {
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitEditScreen(
            controller: owner,
            onCompare: id == null
                ? null
                : (history, _) {
                    expect(history, same(owner.history));
                    calls.add(id);
                  },
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    await mount(1);
    final label = find.text('Compare saved linked proposed copy');
    await reveal(t, label);
    VoidCallback action() => t
        .widget<ButtonStyleButton>(
          find.ancestor(
            of: label,
            matching: find.bySubtype<ButtonStyleButton>(),
          ),
        )
        .onPressed!;
    final old = action();
    await mount(2);
    old();
    expect(calls, isEmpty);
    final current = action();
    current();
    expect(calls, [2]);
    await mount(null);
    current();
    expect(calls, [2]);
  });

  for (final (open, approve) in const [
    ('Review proposed copy', 'Read original copy'),
    ('Prepare proposed copy', 'Create proposed copy'),
    ('Confirm recovery inspection', 'Acknowledge inspection'),
  ]) {
    final recovery = approve == 'Acknowledge inspection';
    final creating = approve == 'Create proposed copy';
    for (final scenario in [
      'dismissed approval',
      'dismissed cancel',
      'covered page',
      'old controller',
      'old request',
      if (recovery) 'withdrawn inspection' else 'reverted destination',
    ]) {
      testWidgets('linked edit $approve ignores $scenario', (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(1200, 2800);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetPhysicalSize);
        final f = await readyOriginalCopy();
        final store = ImportedLinkedCommitEditStore(
          f.records,
          journalRunner: (job) async => runLinkedEditJournalJob(job),
        );
        final writer = LinkedEditHost(), reader = LinkedRecheckHost();
        ImportedLinkedCommitEditController controller() =>
            ImportedLinkedCommitEditController(
              root: '/project',
              inspection: planningInspection(),
              store: store,
              host: writer,
              reader: reader,
            );
        var owner = controller();
        Future<void> review() => owner.review(
          '/proposal-output',
          readAuthorized: true,
          expectedReview: owner.readReview,
        );
        if (recovery) {
          await owner.load();
          await review();
          writer.fail = true;
          await owner.prepare(owner.draft!);
          writer.fail = false;
          expect(owner.history!.needsRecovery, isTrue);
        }
        Future<void> mount() async {
          await t.pumpWidget(
            MaterialApp(
              home: ImportedLinkedCommitEditScreen(controller: owner),
            ),
          );
          await t.pumpAndSettle();
          if (!recovery) {
            await t.enterText(find.byType(TextField), '/proposal-output');
            if (creating) await review();
            await t.pumpAndSettle();
          }
        }

        await mount();
        final entry = _action(t, open);
        if (scenario == 'old controller') {
          owner = controller();
          await mount();
        } else if (scenario == 'old request') {
          await owner.load();
          if (creating) await review();
          await t.pumpAndSettle();
        }
        final calls = [reader.calls, writer.calls];
        final before = Map.of(f.records.values);
        f.records.updatesSeen.clear();
        void unchanged() {
          expect([reader.calls, writer.calls], calls);
          expect(f.records.updatesSeen, everyElement(isEmpty));
          expect(f.records.values, before);
        }

        entry();
        await t.pumpAndSettle();
        if (scenario == 'old controller' || scenario == 'old request') {
          expect(find.byType(AlertDialog), findsNothing);
          _action(t, open)();
        } else {
          if (recovery) {
            _inspection(t).onChanged!(true);
            await t.pump();
          }
          final yes = _action(t, approve), cancel = _action(t, 'Cancel');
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
                find.byType(ImportedLinkedCommitEditScreen),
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
              unchanged();
              expect(_inspection(t).value, isFalse);
              _inspection(t).onChanged!(true);
              await t.pump();
              yes();
            case 'reverted destination':
              final field = t
                  .widget<TextField>(find.byType(TextField))
                  .controller!;
              field.text = '/other';
              field.text = '/proposal-output';
              yes();
              await t.pumpAndSettle();
              unchanged();
              if (creating) {
                await review();
                calls[0]++;
                await t.pumpAndSettle();
              }
              _action(t, open)();
          }
        }
        await t.pumpAndSettle();
        unchanged();
        expect(find.text(approve), findsOneWidget);
        if (recovery && scenario != 'withdrawn inspection') {
          expect(_inspection(t).value, isFalse);
          _inspection(t).onChanged!(true);
          await t.pump();
        }
        final yes = _action(t, approve), cancel = _action(t, 'Cancel');
        final change = recovery ? _inspection(t).onChanged : null;
        yes();
        yes();
        await t.pumpAndSettle();
        expect(reader.calls, calls[0] + (creating || recovery ? 0 : 1));
        expect(writer.calls, calls[1] + (creating ? 1 : 0));
        expect(owner.history!.needsRecovery, isFalse);
        expect(owner.history!.lastPrepared != null, creating);
        if (!creating && !recovery) expect(owner.canPrepare, isTrue);
        await t.pumpWidget(const SizedBox());
        await owner.cleanupFuture;
        yes();
        cancel();
        change?.call(false);
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'read and create each require their own consent; Cancel never dispatches',
    (t) async {
      final f = await readyOriginalCopy(),
          host = LinkedEditHost(),
          reader = LinkedRecheckHost();
      final c = ImportedLinkedCommitEditController(
        root: '/project',
        inspection: planningInspection(),
        store: ImportedLinkedCommitEditStore(
          f.records,
          journalRunner: (job) async => runLinkedEditJournalJob(job),
        ),
        host: host,
        reader: reader,
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitEditScreen(controller: c)),
      );
      await t.pumpAndSettle();
      await read(t);
      expect(reader.calls, 0);
      expect(host.calls, 0);
      expect(find.text('Read the complete original copy?'), findsOneWidget);
      expect(
        find.textContaining('nonselected and binary data'),
        findsOneWidget,
      );
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(reader.calls, 0);
      await read(t);
      await t.tap(find.text('Read original copy'));
      await t.pumpAndSettle();
      expect(reader.calls, 1);
      expect(host.calls, 0);
      await create(t);
      expect(find.text('Create isolated proposed copy?'), findsOneWidget);
      expect(find.textContaining('32 KiB per file'), findsOneWidget);
      expect(find.textContaining('command-free'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(host.calls, 0);
      await create(t);
      await t.tap(find.text('Create proposed copy'));
      await t.pumpAndSettle();
      expect(host.calls, 1);
      expect(c.history!.lastPrepared, isNotNull);
    },
  );
  testWidgets(
    'changed input during either dialog cannot retarget the read or write',
    (t) async {
      for (final phase in ['read', 'create']) {
        final f = await readyOriginalCopy(),
            host = LinkedEditHost(),
            reader = LinkedRecheckHost();
        final c = ImportedLinkedCommitEditController(
          root: '/project',
          inspection: planningInspection(),
          store: ImportedLinkedCommitEditStore(
            f.records,
            journalRunner: (job) async => runLinkedEditJournalJob(job),
          ),
          host: host,
          reader: reader,
        );
        await t.pumpWidget(
          MaterialApp(
            home: ImportedLinkedCommitEditScreen(
              key: ValueKey(phase),
              controller: c,
            ),
          ),
        );
        await t.pumpAndSettle();
        await read(t);
        if (phase == 'create') {
          await t.tap(find.text('Read original copy'));
          await t.pumpAndSettle();
          await create(t);
        }
        await RuntimeSetupStore(f.records)
            .save(const RuntimeSetup(python: '/other/trusted/python'));
        await t.tap(
          find.text(
            phase == 'read' ? 'Read original copy' : 'Create proposed copy',
          ),
        );
        await t.pumpAndSettle();
        expect(host.calls, 0);
        expect(reader.calls, phase == 'read' ? 0 : 1);
        expect(
          f.records.values[ImportedLinkedCommitEditStore.key('/project')],
          isNull,
        );
      }
    },
  );
  testWidgets('replacement controller cannot inherit open read confirmation', (
    t,
  ) async {
    final f = await readyOriginalCopy(),
        store = ImportedLinkedCommitEditStore(
          f.records,
          journalRunner: (job) async => runLinkedEditJournalJob(job),
        ),
        oldReader = LinkedRecheckHost(),
        nextReader = LinkedRecheckHost();
    final old = ImportedLinkedCommitEditController(
          root: '/project',
          inspection: planningInspection(),
          store: store,
          host: LinkedEditHost(),
          reader: oldReader,
        ),
        next = ImportedLinkedCommitEditController(
          root: '/project',
          inspection: planningInspection(),
          store: store,
          host: LinkedEditHost(),
          reader: nextReader,
        );
    final current = ValueNotifier(old);
    addTearDown(current.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder(
          valueListenable: current,
          builder: (context, c, _) =>
              ImportedLinkedCommitEditScreen(controller: c),
        ),
      ),
    );
    await t.pumpAndSettle();
    await read(t);
    current.value = next;
    await t.pumpAndSettle();
    await t.tap(find.text('Read original copy'));
    await t.pumpAndSettle();
    expect(oldReader.calls, 0);
    expect(nextReader.calls, 0);
    expect(next.draft, isNull);
  });
  testWidgets(
    'historical view remains readable without an available runtime and has no action form',
    (t) async {
      final f = await readyOriginalCopy(),
          reader = LinkedRecheckHost()..supportedValue = false;
      changeInput(f.records, 'runtime');
      final c = ImportedLinkedCommitEditController(
        root: '/project',
        store: ImportedLinkedCommitEditStore(
          f.records,
          journalRunner: (job) async => runLinkedEditJournalJob(job),
        ),
        host: LinkedEditHost(),
        reader: reader,
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitEditScreen(controller: c)),
      );
      await t.pumpAndSettle();
      expect(find.text('Saved linked proposed-copy history'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(c.history, isNotNull);
      expect(reader.calls, 0);
    },
  );
}
