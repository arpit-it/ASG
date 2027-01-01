// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_joint_commit_edit_controller.dart';
import 'package:asg/models/imported_joint_commit_edit_observation.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/views/imported_joint_commit_edit_screen.dart';

import 'imported_joint_commit_copy_store_test.dart' show JointCopyRecords;
import 'imported_joint_commit_edit_store_test.dart'
    show jointEditFixture, JointEditHost, activeJointEdit, closeEditFixture;
import 'imported_joint_commit_edit_wire_test.dart' show jointEditReceipt;
import 'imported_joint_commit_copy_recheck_controller_test.dart'
    show JointRecheckHost;

const _review = 'Review proposed copy';
const _read = 'Read original copy';
const _prepare = 'Prepare proposed copy';
const _create = 'Create proposed copy';
const _recover = 'Confirm recovery inspection';
const _acknowledge = 'Acknowledge inspection';

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

VoidCallback _action(WidgetTester tester, String label) => tester
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    )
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

class _Picker implements FolderPicker {
  final requests = <Completer<String?>>[];
  @override
  bool get supported => true;
  @override
  Future<String?> pick() {
    final request = Completer<String?>();
    requests.add(request);
    return request.future;
  }
}

void main() {
  for (final pending in [false, true]) {
    testWidgets(
      'covered proposed copy ignores a ${pending ? "pending" : "queued"} folder choice',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1100, 2400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final (records, joint, plan, parent, copy, store) =
            await jointEditFixture();
        final picker = _Picker(),
            reader = JointRecheckHost(),
            host = JointEditHost();
        final c = ImportedJointCommitEditController(
          root: parent.root,
          parent: parent,
          inspection: store.original!.plans.selection.inspection,
          store: store,
          host: host,
          reader: reader,
          picker: picker,
        );
        try {
          await tester.pumpWidget(
            MaterialApp(home: ImportedJointCommitEditScreen(controller: c)),
          );
          await tester.pumpAndSettle();
          final field = find.byType(TextField);
          await tester.enterText(field, '/typed');
          await tester.pumpAndSettle();
          final destination = tester.widget<TextField>(field).controller!;
          final navigator = Navigator.of(tester.element(field));
          final revision = c.destinationRevision;
          final before = Map.of(records.values);
          const choose = 'Choose folder';
          final press = _action(tester, choose);
          if (pending) {
            press();
            await tester.pump();
            expect(picker.requests, hasLength(1));
          }
          unawaited(
            navigator.push<void>(
              MaterialPageRoute(
                builder: (_) => const Scaffold(body: Text('Other page')),
              ),
            ),
          );
          if (pending) {
            picker.requests.single.complete('/hidden');
          } else {
            press();
            expect(picker.requests, isEmpty);
          }
          await tester.pumpAndSettle();
          expect(find.text('Other page'), findsOneWidget);
          expect(destination.text, '/typed');
          expect(c.destinationRevision, revision);
          navigator.pop();
          await tester.pumpAndSettle();
          await tester.tap(find.text(choose));
          picker.requests.last.complete('/fresh');
          await tester.pumpAndSettle();
          expect(destination.text, '/fresh');
          expect([reader.calls, host.calls], [0, 0]);
          expect(records.values, before);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await c.cleanupFuture;
          await closeEditFixture(joint, plan, parent, copy);
        }
      },
    );
  }

  for (final answer in [_read, 'Cancel', 'disposed']) {
    _screenTest('dismissed read cannot answer creation ($answer)', (
      tester,
      c,
      field,
      reader,
      writer,
      records,
    ) async {
      await _tap(tester, _review);
      await _tap(tester, _read);
      final prepare = _action(tester, _prepare);
      final draft = c.draft!, before = Map.of(records.values);
      records.updatesSeen.clear();
      await _tap(tester, _review);
      final late = _action(tester, answer == 'Cancel' ? 'Cancel' : _read);
      _action(tester, 'Cancel')();
      if (answer == 'disposed') await tester.pumpAndSettle();
      // The outgoing read dialog can still be mounted while creation is on top.
      prepare();
      late();
      await tester.pumpAndSettle();
      expect(writer.calls, 0);
      expect(reader.calls, 1);
      expect(records.updatesSeen, isEmpty);
      expect(records.values, before);
      expect(c.draft, same(draft));
      expect(find.text(_create), findsOneWidget);
      await _tap(tester, _create);
      expect(writer.calls, 1);
      expect(c.history!.lastPrepared!.request.digest, draft.digest);
    });
  }

  for (final label in [_review, _prepare, _recover]) {
    _screenTest('one prompt and one cancel for $label', (
      tester,
      c,
      field,
      reader,
      writer,
      records,
    ) async {
      if (label != _review) {
        await _tap(tester, _review);
        await _tap(tester, _read);
      }
      if (label == _recover) {
        writer.fail = true;
        await _tap(tester, _prepare);
        await _tap(tester, _create);
      }
      final open = _action(tester, label);
      final before = Map.of(records.values);
      final reads = reader.calls, writes = writer.calls;
      records.updatesSeen.clear();
      open();
      open();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
      await _tap(tester, 'Cancel');
      expect(find.byType(AlertDialog), findsNothing);
      expect(records.values, before);
      expect(records.updatesSeen, isEmpty);
      expect(reader.calls, reads);
      expect(writer.calls, writes);
      expect(c.store.readBusy, isFalse);
    });
  }

  _screenTest('only current checked recovery can acknowledge inspection', (
    tester,
    c,
    field,
    reader,
    writer,
    records,
  ) async {
    await _tap(tester, _review);
    await _tap(tester, _read);
    writer.fail = true;
    await _tap(tester, _prepare);
    await _tap(tester, _create);
    final old = _action(tester, _recover);
    await c.load();
    await tester.pumpAndSettle();
    final before = Map.of(records.values);
    records.updatesSeen.clear();
    old();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    final open = _action(tester, _recover);
    open();
    await tester.pumpAndSettle();
    final check = find.byType(CheckboxListTile);
    await tester.tap(check);
    await tester.pumpAndSettle();
    final late = _action(tester, _acknowledge);
    _action(tester, 'Cancel')();
    open();
    late();
    await tester.pumpAndSettle();
    expect(c.history!.needsRecovery, isTrue);
    expect(tester.widget<CheckboxListTile>(check).value, isFalse);
    await tester.tap(check);
    await tester.pumpAndSettle();
    final unchecked = _action(tester, _acknowledge);
    await tester.tap(check);
    await tester.pumpAndSettle();
    unchecked();
    await tester.pumpAndSettle();
    expect(c.history!.needsRecovery, isTrue);
    expect(records.updatesSeen, isEmpty);
    expect(records.values, before);
    await tester.tap(check);
    await tester.pumpAndSettle();
    await _tap(tester, _acknowledge);
    expect(c.history!.needsRecovery, isFalse);
    expect(c.history!.lastPrepared, isNull);
    expect(writer.calls, 1);
    expect(reader.calls, 1);
  });

  _screenTest('single creation prompt keeps Stop and the last working copy', (
    tester,
    c,
    field,
    reader,
    writer,
    records,
  ) async {
    await _tap(tester, _review);
    await _tap(tester, _read);
    await _tap(tester, _prepare);
    await _tap(tester, _create);
    final first = c.history!.lastPrepared!;
    await c.load();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '/next');
    await tester.pumpAndSettle();
    await _tap(tester, _review);
    await _tap(tester, _read);
    final receipt = jointEditReceipt(c.draft!);
    final gate = writer.gate = Completer<ImportedJointCommitEditObservation>();
    try {
      final open = _action(tester, _prepare);
      open();
      open();
      await tester.pumpAndSettle();
      await tester.tap(find.text(_create).last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(writer.calls, 2);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('Stop copy'));
      await tester.pump();
      expect(writer.cancels, 1);
      expect(c.store.readBusy, isTrue);
    } finally {
      gate.complete(receipt);
      await tester.pumpAndSettle();
    }
    expect(c.store.readBusy, isFalse);
    expect(c.history!.needsRecovery, isTrue);
    expect(c.history!.lastPrepared!.request.digest, first.request.digest);
    expect(
      c.history!.latest!.observation!.requestDigest,
      receipt.requestDigest,
    );
  });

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
