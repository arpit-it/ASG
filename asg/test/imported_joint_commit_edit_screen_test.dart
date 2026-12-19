// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_joint_commit_edit_controller.dart';
import 'package:asg/views/imported_joint_commit_edit_screen.dart';

import 'imported_joint_commit_copy_store_test.dart' show JointCopyRecords;
import 'imported_joint_commit_edit_store_test.dart'
    show jointEditFixture, JointEditHost, activeJointEdit, closeEditFixture;
import 'imported_joint_commit_copy_recheck_controller_test.dart'
    show JointRecheckHost;

const _review = 'Review proposed copy';
const _read = 'Read original copy';
const _prepare = 'Prepare proposed copy';
const _create = 'Create proposed copy';

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

VoidCallback _action(WidgetTester tester, String label) => tester
    .widget<FilledButton>(find.widgetWithText(FilledButton, label))
    .onPressed!;

void _screenTest(
  String name,
  Future<void> Function(
    WidgetTester tester,
    ImportedJointCommitEditController c,
    TextField field,
    JointRecheckHost reader,
    JointEditHost writer,
    JointCopyRecords records,
  )
  exercise,
) {
  testWidgets(name, (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 2400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final (records, joint, plan, parent, copy, store) =
        await jointEditFixture();
    final writer = JointEditHost(), reader = JointRecheckHost();
    final c = activeJointEdit(store, parent, writer, reader);
    try {
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitEditScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '/proposed');
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      records.updatesSeen.clear();
      await exercise(tester, c, field, reader, writer, records);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await c.cleanupFuture;
      await closeEditFixture(joint, plan, parent, copy);
    }
  });
}

void main() {
  for (final change in ['queued', 'programmatic', 'before tap']) {
    _screenTest('edit and reversal withdraw original read consent ($change)', (
      tester,
      c,
      field,
      reader,
      writer,
      records,
    ) async {
      final before = Map.of(records.values);
      final prior = _action(tester, _review);
      if (change != 'before tap') await _tap(tester, _review);
      if (change == 'queued') {
        field.onChanged!('/other');
        field.onChanged!('/proposed');
      } else {
        field.controller!.text = '/other';
        field.controller!.text = '/proposed';
      }
      if (change == 'before tap') {
        prior();
        await tester.pumpAndSettle();
      } else {
        await _tap(tester, _read);
      }
      expect(find.byType(AlertDialog), findsNothing);
      expect(reader.calls, 0);
      expect(writer.calls, 0);
      expect(records.updatesSeen, isEmpty);
      expect(records.values, before);
      expect(c.draft, isNull);
      expect(c.store.readBusy, isFalse);
      await _tap(tester, _review);
      await _tap(tester, _read);
      expect(reader.calls, 1);
      expect(c.canPrepare, isTrue);
    });
  }

  for (final change in ['before tap', 'confirm', 'cancel', 'reverse']) {
    _screenTest('destination change withdraws proposed creation on $change', (
      tester,
      c,
      field,
      reader,
      writer,
      records,
    ) async {
      await _tap(tester, _review);
      await _tap(tester, _read);
      final before = Map.of(records.values);
      final prior = _action(tester, _prepare);
      if (change != 'before tap') await _tap(tester, _prepare);
      // Controller writes do not trigger TextField.onChanged.
      field.controller!.text = '/other';
      if (change == 'reverse') field.controller!.text = '/proposed';
      if (change == 'before tap') {
        prior();
        await tester.pumpAndSettle();
      } else {
        await _tap(tester, change == 'cancel' ? 'Cancel' : _create);
      }
      expect(find.byType(AlertDialog), findsNothing);
      expect(reader.calls, 1);
      expect(writer.calls, 0);
      expect(records.updatesSeen, everyElement(isEmpty));
      expect(records.values, before);
      expect(c.canPrepare, isFalse);
      expect(c.store.readBusy, isFalse);
      await _tap(tester, _review);
      await _tap(tester, _read);
      await _tap(tester, _prepare);
      field.controller!.selection = const TextSelection.collapsed(offset: 1);
      await _tap(tester, _create);
      expect(reader.calls, 2);
      expect(writer.calls, 1);
      expect(
        c.history!.lastPrepared!.request.destination,
        field.controller!.text,
      );
      expect(c.canPrepare, isFalse);
    });
  }

  for (final action in ['review', 'prepare', 'confirm', 'queued edit']) {
    _screenTest('obsolete $action leaves a new same-path review untouched', (
      tester,
      c,
      field,
      reader,
      writer,
      records,
    ) async {
      await _tap(tester, _review);
      await _tap(tester, _read);
      final old = c.draft!;
      final queued = tester
          .widget<TextField>(find.byType(TextField))
          .onChanged!;
      final prior = _action(tester, action == 'review' ? _review : _prepare);
      if (action == 'confirm') await _tap(tester, _prepare);
      await c.review(
        old.destination,
        readAuthorized: true,
        expectedReview: c.readReview,
      );
      final replacement = c.draft!;
      expect(replacement, isNot(same(old)));
      final before = Map.of(records.values);
      if (action == 'confirm') {
        await _tap(tester, _create);
      } else if (action == 'queued edit') {
        queued('/other');
        await tester.pumpAndSettle();
      } else {
        prior();
        await tester.pumpAndSettle();
      }
      expect(find.byType(AlertDialog), findsNothing);
      expect(c.error, isNull);
      expect(c.draft, same(replacement));
      expect(c.canPrepare, isTrue);
      expect(reader.calls, 2);
      expect(writer.calls, 0);
      expect(records.updatesSeen, everyElement(isEmpty));
      expect(records.values, before);
    });
  }

  _screenTest('closed screen ignores both displayed copy actions', (
    tester,
    c,
    field,
    reader,
    writer,
    records,
  ) async {
    await _tap(tester, _review);
    await _tap(tester, _read);
    final review = _action(tester, _review),
        prepare = _action(tester, _prepare);
    await tester.pumpWidget(const SizedBox());
    await c.cleanupFuture;
    review();
    prepare();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(reader.calls, 1);
    expect(writer.calls, 0);
    expect(records.updatesSeen, everyElement(isEmpty));
  });

  testWidgets(
    'fresh full read requires explicit consent before separate proposed-output consent',
    (tester) async {
      final (_, joint, plan, parent, copy, store) = await jointEditFixture();
      final host = JointEditHost(),
          reader = JointRecheckHost(),
          c = activeJointEdit(store, parent, host, reader);
      await tester.pumpWidget(
        MaterialApp(home: ImportedJointCommitEditScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      expect(reader.calls, 0);
      expect(find.textContaining('separate'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      await c.cleanupFuture;
      await closeEditFixture(joint, plan, parent, copy);
    },
  );
}
