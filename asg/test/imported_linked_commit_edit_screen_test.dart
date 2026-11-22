// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_linked_commit_edit_controller.dart';
import 'package:asg/views/imported_linked_commit_edit_screen.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';

import 'imported_linked_commit_edit_store_test.dart' show readyOriginalCopy;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_edit_controller_test.dart' show LinkedEditHost;
import 'imported_linked_commit_copy_recheck_controller_test.dart'
    show LinkedRecheckHost;
import 'imported_linked_commit_proposal_state_test.dart' show changeInput;
import 'imported_commit_copy_screen_test.dart' show reveal;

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

void main() {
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
