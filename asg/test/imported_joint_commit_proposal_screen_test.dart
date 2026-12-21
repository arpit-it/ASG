// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';
import 'dart:async';

import 'package:asg/services/record_storage.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_joint_commit_proposal_controller.dart';
import 'package:asg/controllers/project_source_controller.dart';
import 'package:asg/services/imported_joint_commit_proposal_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/views/imported_joint_commit_copy_screen.dart';
import 'package:asg/views/imported_joint_commit_proposal_screen.dart';
import 'package:asg/views/imported_linked_source_document_advisory_screen.dart';
import 'package:asg/views/project_source_panel.dart';

import 'imported_joint_commit_proposal_store_test.dart'
    show comparisonStoreFixture, closeComparisonFixture;
import 'imported_joint_commit_proposal_test.dart' show comparisonRecord;
import 'project_source_controller_test.dart' as working;

/// Test scheduling only: every guarded read is a real database transaction.
class WidgetDatabaseRecords implements ConditionalRecordStorage {
  WidgetDatabaseRecords(this.actual);
  final StudioDatabase actual;
  Future<void> Function()? _queued;
  int realCommits = 0;
  @override
  String? getString(String key) => actual.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      throw StateError('History must not write records.');
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) {
    expect(updates, isEmpty);
    if (_queued != null) {
      throw StateError('Unexpected overlapping history transactions.');
    }
    final done = Completer<void>();
    _queued = () async {
      try {
        realCommits++;
        await actual.commitRecords(
          expected: expected,
          updates: updates,
          authorize: authorize,
        );
        done.complete();
      } catch (e, st) {
        done.completeError(e, st);
      }
    };
    return done.future;
  }

  Future<void> drainInsideRealAsync() async {
    final operation = _queued;
    if (operation == null) {
      throw StateError('Expected real history transaction.');
    }
    _queued = null;
    await operation();
  }
}

Future<void> reveal(WidgetTester tester, String text) async {
  await tester.scrollUntilVisible(
    find.text(text),
    400,
    scrollable: find.byType(Scrollable).first,
  );
}

Future<ImportedJointCommitProposalController> showComparison(
  WidgetTester tester, {
  bool twoFiles = false,
}) async {
  final (_, joint, plan, store) = await comparisonStoreFixture(
    twoFiles: twoFiles,
  );
  addTearDown(() => closeComparisonFixture(joint, plan));
  final owner = ImportedJointCommitProposalController(
    parent: plan,
    store: store,
  );
  await tester.pumpWidget(
    MaterialApp(home: ImportedJointCommitProposalScreen(controller: owner)),
  );
  await tester.pumpAndSettle();
  return owner;
}

void main() {
  testWidgets('reloading an identical selection dismisses its open file menu', (
    tester,
  ) async {
    final owner = await showComparison(tester, twoFiles: true);
    await tester.enterText(find.byType(TextField), 'Keep this draft');
    final route = ModalRoute.of(
      tester.element(find.byType(ImportedJointCommitProposalScreen)),
    )!;
    final selector = find.byType(DropdownButton<String>);
    await tester.tap(selector);
    await tester.pumpAndSettle();
    expect(route.isCurrent, false);
    await owner.load();
    await tester.pumpAndSettle();
    expect(route.isCurrent, true);
    expect(
      tester.widget<DropdownButton<String>>(selector).value,
      'lib/main.dart',
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Keep this draft',
    );
    await tester.pumpWidget(const SizedBox());
  });

  for (final change in ['replacement', 'reload', 'disposal']) {
    testWidgets('a queued file selection has no effect after $change', (
      tester,
    ) async {
      final first = await showComparison(tester, twoFiles: true);
      final selector = find.byType(DropdownButton<String>);
      final choose = tester.widget<DropdownButton<String>>(selector).onChanged!;
      if (change == 'disposal') {
        await tester.pumpWidget(const SizedBox());
        expect(() => choose('lib/other.dart'), returnsNormally);
        return;
      }
      final owner = change == 'replacement'
          ? await showComparison(tester)
          : first;
      if (change == 'reload') {
        final prior = owner.selection;
        await owner.load();
        await tester.pumpAndSettle();
        expect(owner.selection, isNot(same(prior)));
      } else {
        expect(first.isDisposed, true);
      }
      final field = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      field.text = 'New draft';
      await owner.preview('lib/main.dart', field.text);
      await tester.pumpAndSettle();
      expect(owner.canSave, true);
      choose('lib/other.dart');
      expect(field.text, 'New draft');
      await tester.pumpAndSettle();
      expect(
        tester.widget<DropdownButton<String>>(selector).value,
        'lib/main.dart',
      );
      expect(owner.canSave, true);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final action in [
    'replaced during save',
    'double tap',
    'late Save',
    'late Cancel',
    'disposed',
    'covered page',
  ]) {
    testWidgets('joint save prompt ignores $action', (tester) async {
      var owner = await showComparison(tester);
      await tester.enterText(find.byType(TextField), 'Manual change');
      await owner.preview('lib/main.dart', 'Manual change');
      await tester.pumpAndSettle();
      const label = 'Review comparison save';
      await reveal(tester, label);
      final open = tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
          .onPressed!;
      final save = find.widgetWithText(FilledButton, 'Save comparison');
      final cancel = find.widgetWithText(TextButton, 'Cancel');
      open();
      if (action == 'double tap') {
        open();
      } else {
        await tester.pumpAndSettle();
        final late = action == 'late Cancel'
            ? tester.widget<TextButton>(cancel).onPressed!
            : tester.widget<FilledButton>(save).onPressed!;
        if (action == 'disposed') {
          await tester.pumpWidget(const SizedBox());
          expect(late, returnsNormally);
          return;
        }
        if (action == 'replaced during save') {
          final previous = owner;
          owner = await showComparison(tester);
          expect(find.byType(AlertDialog), findsNothing);
          late();
          await tester.pumpAndSettle();
          expect(previous.store.history(previous.root).raw, isNull);
          await tester.enterText(find.byType(TextField), 'Manual change');
          await owner.preview('lib/main.dart', 'Manual change');
          await tester.pumpAndSettle();
          await reveal(tester, label);
          await tester.tap(find.text(label));
        } else if (action == 'covered page') {
          // Cover the page again before it receives the approval.
          late();
          open();
        } else {
          // The first dialog is still mounted while its dismissal animates.
          tester.widget<TextButton>(cancel).onPressed!();
          open();
          late();
        }
      }
      await tester.pumpAndSettle();
      expect(owner.store.history(owner.root).raw, isNull);
      expect(owner.canSave, isTrue);
      expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(owner.saved!.proposal.replacement, 'Manual change');
      expect(owner.store.history(owner.root).raw, owner.saved!.encode());
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final copy in [false, true]) {
    final label = copy
        ? 'Review separate original-only copy'
        : 'Review comparison save';
    testWidgets('$label stays with the displayed comparison', (tester) async {
      final first = await showComparison(tester);
      final button = find.widgetWithText(OutlinedButton, label);
      Future<void> preview(ImportedJointCommitProposalController owner) async {
        await owner.preview('lib/main.dart', 'Same text');
        if (copy && owner.canSave) await owner.save(owner.proposal!);
        await tester.pumpAndSettle();
        expect(copy ? owner.canReviewOriginalCopy : owner.canSave, true);
      }

      await tester.enterText(find.byType(TextField), 'Same text');
      await preview(first);
      await reveal(tester, label);
      final delayed = tester.widget<OutlinedButton>(button).onPressed!;
      final prior = first.proposal;
      await preview(first);
      expect(first.proposal, isNot(same(prior)));
      delayed();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(ImportedJointCommitCopyScreen), findsNothing);

      final oldOwnerAction = tester.widget<OutlinedButton>(button).onPressed!;
      final second = await showComparison(tester);
      await tester.enterText(find.byType(TextField), 'Same text');
      await preview(second);
      oldOwnerAction();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(ImportedJointCommitCopyScreen), findsNothing);
      await reveal(tester, label);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(
        copy
            ? find.byType(ImportedJointCommitCopyScreen)
            : find.byType(AlertDialog),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(oldOwnerAction, returnsNormally);
    });
  }
  testWidgets(
    'a replacement edit during verification retires the pending preview',
    (tester) async {
      final (r, joint, plan, store) = await comparisonStoreFixture();
      final c = ImportedJointCommitProposalController(
        parent: plan,
        store: store,
      );
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      final field = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      await tester.enterText(find.byType(TextField), 'Pending preview');
      await reveal(tester, 'Preview joint comparison');
      final gate = Completer<void>();
      r.gate = gate;
      await tester.tap(find.text('Preview joint comparison'));
      await tester.pump();
      expect(c.busy, true);
      field.text = 'Latest replacement';
      gate.complete();
      await tester.pumpAndSettle();
      expect(c.proposal, isNull);
      expect(c.canSave, false);
      expect(field.text, 'Latest replacement');
      await tester.tap(find.text('Preview joint comparison'));
      await tester.pumpAndSettle();
      expect(c.proposal!.replacement, 'Latest replacement');
      expect(c.canSave, true);
      await tester.pumpWidget(const SizedBox());
      closeComparisonFixture(joint, plan);
    },
  );

  testWidgets(
    'selection keeps the review current and a reverted edit retires it',
    (tester) async {
      final (_, joint, plan, store) = await comparisonStoreFixture();
      final c = ImportedJointCommitProposalController(
        parent: plan,
        store: store,
      );
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      final field = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      await tester.enterText(find.byType(TextField), 'Reviewed text');
      await reveal(tester, 'Preview joint comparison');
      await tester.tap(find.text('Preview joint comparison'));
      await tester.pumpAndSettle();
      await reveal(tester, 'Review comparison save');
      await tester.tap(find.text('Review comparison save'));
      await tester.pumpAndSettle();
      field.selection = const TextSelection.collapsed(offset: 1);
      expect(c.canSave, true);
      field.text = 'Different text';
      field.text = 'Reviewed text';
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      expect(store.history(plan.root).raw, isNull);
      expect(c.stale, true);
      expect(c.canSave, false);
      expect(c.canReviewOriginalCopy, false);
      await tester.pumpWidget(const SizedBox());
      closeComparisonFixture(joint, plan);
    },
  );

  testWidgets(
    'production approved joint plan opens explicit manual diff and Cancel preserves history',
    (tester) async {
      final (r, joint, plan, _) = await comparisonStoreFixture();
      final sourceCalls = joint.source.host.lastObservation,
          documentFindings = joint.documents.findings;
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedLinkedSourceDocumentAdvisoryScreen(
            source: joint.source,
            inspection: joint.inspection,
            records: r,
            controller: joint,
          ),
        ),
      );
      await tester.ensureVisible(find.text('Review joint change plan'));
      await tester.tap(find.text('Review joint change plan'));
      await tester.pumpAndSettle();
      await reveal(tester, 'Review joint source comparison');
      const label = 'Review joint source comparison';
      final retained = tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
          .onPressed!;
      final navigator = Navigator.of(tester.element(find.text(label)));
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Cover page')),
        ),
      );
      await tester.pumpAndSettle();
      retained();
      await tester.pumpAndSettle();
      expect(find.text('Cover page'), findsOneWidget);
      expect(find.byType(ImportedJointCommitProposalScreen), findsNothing);
      navigator.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review joint source comparison'));
      await tester.pumpAndSettle();
      expect(find.byType(ImportedJointCommitProposalScreen), findsOneWidget);
      expect(find.text('Review committed source proposal'), findsNothing);
      await tester.enterText(
        find.byType(TextField),
        "String greeting() => 'Manual reviewed';\n",
      );
      await reveal(tester, 'Preview joint comparison');
      await tester.tap(find.text('Preview joint comparison'));
      await tester.pumpAndSettle();
      await reveal(tester, 'Review comparison save');
      await tester.tap(find.text('Review comparison save'));
      await tester.pumpAndSettle();
      expect(find.text('Save joint comparison locally?'), findsOneWidget);
      expect(
        find.textContaining('Reconstructed document context SHA-256:'),
        findsWidgets,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(r.values[ImportedJointCommitProposalStore.key(plan.root)], isNull);
      await reveal(tester, 'Review comparison save');
      await tester.tap(find.text('Review comparison save'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      expect(
        r.values[ImportedJointCommitProposalStore.key(plan.root)],
        isNotNull,
      );
      expect(joint.documents.findings, same(documentFindings));
      expect(joint.source.host.lastObservation, same(sourceCalls));
      navigator.pop();
      await tester.pumpAndSettle();
      navigator.pop();
      await tester.pumpAndSettle();
      expect(retained, returnsNormally);
      await tester.pumpAndSettle();
      expect(navigator.canPop(), isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      closeComparisonFixture(joint, plan);
      await tester.pump();
    },
  );
  testWidgets(
    'a queued path change retires a pending preview with the same text',
    (tester) async {
      final (r, joint, plan, store) = await comparisonStoreFixture(
        twoFiles: true,
      );
      final c = ImportedJointCommitProposalController(
        parent: plan,
        store: store,
      );
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      final field = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      final switchFile = tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .onChanged!;
      field.text = 'Shared replacement';
      switchFile('lib/other.dart');
      field.text = 'Shared replacement';
      await tester.pumpAndSettle();
      await reveal(tester, 'Preview joint comparison');
      final gate = Completer<void>();
      r.gate = gate;
      await tester.tap(find.text('Preview joint comparison'));
      await tester.pump();
      expect(c.busy, true);
      switchFile('lib/main.dart');
      gate.complete();
      await tester.pumpAndSettle();
      expect(c.proposal, isNull);
      expect(c.canSave, false);
      expect(field.text, 'Shared replacement');
      await tester.tap(find.text('Preview joint comparison'));
      await tester.pumpAndSettle();
      expect(c.proposal!.source.path, 'lib/main.dart');
      expect(c.canSave, true);
      await tester.pumpWidget(const SizedBox());
      closeComparisonFixture(joint, plan);
    },
  );

  testWidgets('switching selected source files preserves each manual draft', (
    tester,
  ) async {
    final (_, joint, plan, store) = await comparisonStoreFixture(
      twoFiles: true,
    );
    final c = ImportedJointCommitProposalController(parent: plan, store: store);
    await tester.pumpWidget(
      MaterialApp(home: ImportedJointCommitProposalScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'First unsaved draft');
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('lib/other.dart').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Second unsaved draft');
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('lib/main.dart').last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'First unsaved draft',
    );
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('lib/other.dart').last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Second unsaved draft',
    );
    await tester.pumpWidget(const SizedBox());
    closeComparisonFixture(joint, plan);
    await tester.pump();
  });
  testWidgets(
    'owner-first parent retirement visibly marks retained preview stale',
    (tester) async {
      final (_, joint, plan, store) = await comparisonStoreFixture();
      final c = ImportedJointCommitProposalController(
        parent: plan,
        store: store,
      );
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitProposalScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Retained draft');
      await reveal(tester, 'Preview joint comparison');
      await tester.tap(find.text('Preview joint comparison'));
      await tester.pumpAndSettle();
      final old = c.proposal;
      expect(old, isNotNull);
      plan.dispose();
      await tester.pump();
      expect(c.proposal, same(old));
      expect(c.canSave, false);
      await reveal(
        tester,
        'Draft preview is stale; review current inputs and preview again.',
      );
      expect(
        find.text(
          'Draft preview is stale; review current inputs and preview again.',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      closeComparisonFixture(joint, plan);
      await tester.pump();
    },
  );
  testWidgets(
    'cold reopened source-panel history has no current plan or mutation controls',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final prepared = (await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp(
          'asg-joint-comparison-ui-',
        );
        final path = '${dir.path}/records.db';
        var database = await databaseFactoryIo.openDatabase(path);
        var records = await StudioDatabase.migrate(database, prefs);
        final saved = comparisonRecord();
        await records.setString(
          ImportedJointCommitProposalStore.key(saved.root),
          saved.encode(),
        );
        await database.close();
        database = await databaseFactoryIo.openDatabase(path);
        records = await StudioDatabase.migrate(database, prefs);
        final before = {
          for (final row in await StoreRef<String, String>(
            'records',
          ).find(database))
            row.key: row.value,
        };
        return (dir, database, records, saved, before);
      }))!;
      final (dir, database, actual, saved, before) = prepared;
      final records = WidgetDatabaseRecords(actual);
      try {
        final host = working.SourceHost(),
            source = ProjectSourceController(
              root: saved.root,
              setupStore: RuntimeSetupStore(records),
              host: host,
            );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: ProjectSourcePanel(
                  root: saved.root,
                  records: records,
                  controller: source,
                ),
              ),
            ),
          ),
        );
        await tester.ensureVisible(find.text('View saved joint comparison'));
        await tester.tap(find.text('View saved joint comparison'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        final screen = tester.widget<ImportedJointCommitProposalScreen>(
          find.byType(ImportedJointCommitProposalScreen),
        );
        await tester.runAsync(records.drainInsideRealAsync);
        await tester.pump();
        expect(screen.controller.busy, false);
        expect(screen.controller.error, isNull);
        await tester.pumpAndSettle();
        expect(host.reads, 0);
        expect(records.realCommits, 1);
        final after = await tester.runAsync(
          () async => {
            for (final row in await StoreRef<String, String>(
              'records',
            ).find(database))
              row.key: row.value,
          },
        );
        expect(after, before);
        expect(
          records.getString(ImportedLinkedCommitSourceStore.key(saved.root)),
          isNull,
        );
        expect(find.text('Saved joint comparison history'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(find.text('Preview joint comparison'), findsNothing);
        expect(find.text('Review comparison save'), findsNothing);
        expect(screen.controller.saved!.encode(), saved.encode());
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      } finally {
        await tester.runAsync(() async {
          await database.close();
          await dir.delete(recursive: true);
        });
      }
    },
  );
}
