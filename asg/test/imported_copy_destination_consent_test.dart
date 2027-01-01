// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/imported_linked_commit_copy_controller.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/controllers/imported_commit_copy_controller.dart';
import 'package:asg/services/imported_commit_copy_store.dart';
import 'package:asg/views/imported_commit_copy_screen.dart';
import 'package:asg/views/imported_linked_commit_copy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_plan_test.dart' show finding;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_commit_copy_controller_test.dart' as direct;
import 'imported_linked_commit_copy_controller_test.dart' as linked;

Future<void> exercise(
  WidgetTester t,
  Widget screen,
  int Function() calls,
  Listenable owner,
  bool Function() busy,
  bool Function() canPrepare,
  Future<void> Function() reload,
) async {
  await t.binding.setSurfaceSize(const Size(1200, 3600));
  addTearDown(() => t.binding.setSurfaceSize(null));
  await t.pumpWidget(MaterialApp(home: screen));
  await t.pumpAndSettle();
  final field = t.widget<TextField>(find.byType(TextField)).controller!;
  field.text = '/copies';
  await t.pump();
  Future<void> tap(String label) async {
    await t.tap(find.text(label));
    await t.pumpAndSettle();
  }

  void changeWhileBusy() {
    if (!busy()) return;
    owner.removeListener(changeWhileBusy);
    field.text = '/other';
    field.text = '/copies';
  }

  owner.addListener(changeWhileBusy);
  await tap('Review original copy');
  expect(canPrepare(), isFalse);
  await tap('Review original copy');
  expect(canPrepare(), isTrue);
  await tap('Prepare original copy');
  owner.addListener(changeWhileBusy);
  await tap('Create copy');
  expect(calls(), 0);
  expect(busy(), isFalse);
  await reload();
  await t.pumpAndSettle();

  await tap('Review original copy');
  await tap('Prepare original copy');
  field.text = '/other';
  field.text = '/copies';
  await tap('Create copy');
  expect(calls(), 0);
  await tap('Review original copy');
  await tap('Prepare original copy');
  field.selection = const TextSelection.collapsed(offset: 2);
  await tap('Create copy');
  expect(calls(), 1);
}

void main() {
  testWidgets('direct stale picker and review cannot target a replacement', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(1200, 3600));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final records = await direct.copyRecords();
    final picker = direct.DeferredCopyPicker();
    ImportedCommitCopyController create() => ImportedCommitCopyController(
      root: '/project',
      inspection: finding(),
      store: ImportedCommitCopyStore(records),
      host: direct.CopyHost(),
      picker: picker,
    );
    Future<void> showOwner(ImportedCommitCopyController owner) async {
      await t.pumpWidget(
        MaterialApp(home: ImportedCommitCopyScreen(controller: owner)),
      );
      await t.pumpAndSettle();
    }

    VoidCallback action(String label) => t
        .widget<ButtonStyleButton>(
          find.ancestor(
            of: find.text(label),
            matching: find.bySubtype<ButtonStyleButton>(),
          ),
        )
        .onPressed!;
    await showOwner(create());
    final pick = action('Choose folder'),
        review = action('Review original copy');
    final fresh = create();
    await showOwner(fresh);
    await t.enterText(find.byType(TextField), '/newer');
    await t.pumpAndSettle();
    review();
    await t.pumpAndSettle();
    expect(fresh.draft, isNull);
    pick();
    expect(fresh.busy, isFalse);
    action('Choose folder')();
    expect(fresh.busy, isTrue);
    picker.gate.complete('/fresh');
    await t.pumpAndSettle();
    action('Review original copy')();
    await t.pumpAndSettle();
    expect(fresh.draft!.destination, '/fresh');
  });
  testWidgets('linked stale picker and review cannot target a replacement', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(1200, 3600));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final records = await linked.copyRecords();
    final picker = linked.DeferredCopyPicker();
    ImportedLinkedCommitCopyController create() =>
        ImportedLinkedCommitCopyController(
          root: '/project',
          inspection: planningInspection(),
          store: ImportedLinkedCommitCopyStore(records),
          host: linked.CopyHost(),
          picker: picker,
        );
    Future<void> showOwner(ImportedLinkedCommitCopyController owner) async {
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: owner)),
      );
      await t.pumpAndSettle();
    }

    VoidCallback action(String label) => t
        .widget<ButtonStyleButton>(
          find.ancestor(
            of: find.text(label),
            matching: find.bySubtype<ButtonStyleButton>(),
          ),
        )
        .onPressed!;
    await showOwner(create());
    final pick = action('Choose folder'),
        review = action('Review original copy');
    final fresh = create();
    await showOwner(fresh);
    await t.enterText(find.byType(TextField), '/newer');
    await t.pumpAndSettle();
    review();
    await t.pumpAndSettle();
    expect(fresh.draft, isNull);
    pick();
    expect(fresh.busy, isFalse);
    action('Choose folder')();
    expect(fresh.busy, isTrue);
    picker.gate.complete('/fresh');
    await t.pumpAndSettle();
    action('Review original copy')();
    await t.pumpAndSettle();
    expect(fresh.draft!.destination, '/fresh');
  });

  for (final label in ['Choose folder', 'Review original copy']) {
    testWidgets('queued linked $label cannot target edited text', (t) async {
      await t.binding.setSurfaceSize(const Size(1200, 3600));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final records = await linked.copyRecords();
      final before = Map.of(records.values);
      final picker = linked.DeferredCopyPicker();
      final host = linked.CopyHost();
      final owner = ImportedLinkedCommitCopyController(
        root: '/project',
        inspection: planningInspection(),
        store: ImportedLinkedCommitCopyStore(records),
        host: host,
        picker: picker,
      );
      await t.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: owner)),
      );
      await t.pumpAndSettle();
      final field = t.widget<TextField>(find.byType(TextField)).controller!;
      field.text = '/copies';
      await t.pumpAndSettle();
      VoidCallback currentAction() => t
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text(label),
              matching: find.bySubtype<ButtonStyleButton>(),
            ),
          )
          .onPressed!;
      final queued = currentAction();
      field.text = '/newer';
      queued();
      await t.pump();
      expect(owner.busy, isFalse);
      expect(owner.draft, isNull);
      expect(field.text, '/newer');
      expect(currentAction(), isNot(same(queued)));

      // Restoring the old path must not revive the original action.
      field.text = '/copies';
      await t.pump();
      queued();
      await t.idle();
      expect(owner.busy, isFalse);
      expect(owner.draft, isNull);
      expect(field.text, '/copies');
      field.selection = const TextSelection.collapsed(offset: 2);
      await t.tap(find.text(label));
      if (label == 'Choose folder') {
        expect(owner.busy, isTrue);
        picker.gate.complete('/picked');
        await t.pumpAndSettle();
        expect(field.text, '/picked');
        await t.tap(find.text('Review original copy'));
      }
      await t.pumpAndSettle();
      expect(owner.draft?.destination, field.text);
      expect(owner.canPrepare, isTrue);
      expect(host.calls, 0);
      expect(records.values, before);
    });
  }

  test(
    'linked destination edit retires a pending picker and prior approval',
    () async {
      final picker = linked.DeferredCopyPicker();
      final owner = ImportedLinkedCommitCopyController(
        root: '/project',
        inspection: planningInspection(),
        store: ImportedLinkedCommitCopyStore(await linked.copyRecords()),
        host: linked.CopyHost(),
        picker: picker,
      );
      addTearDown(owner.dispose);
      await owner.load();
      await owner.review('/copies');
      expect(owner.canPrepare, isTrue);
      final result = owner.pickDestination();
      owner.invalidateDraft();
      picker.gate.complete('/older');
      expect(await result, isNull);
      expect(owner.canPrepare, isFalse);
      await owner.review('/newer');
      expect(owner.canPrepare, isTrue);
    },
  );

  test(
    'direct destination edit retires a pending picker and prior approval',
    () async {
      final picker = direct.DeferredCopyPicker();
      final owner = ImportedCommitCopyController(
        root: '/project',
        inspection: finding(),
        store: ImportedCommitCopyStore(await direct.copyRecords()),
        host: direct.CopyHost(),
        picker: picker,
      );
      addTearDown(owner.dispose);
      await owner.load();
      await owner.review('/copies');
      expect(owner.canPrepare, isTrue);
      final result = owner.pickDestination();
      owner.invalidateDraft();
      picker.gate.complete('/older');
      expect(await result, isNull);
      expect(owner.canPrepare, isFalse);
      await owner.review('/newer');
      expect(owner.canPrepare, isTrue);
    },
  );

  testWidgets(
    'direct copy rejects destination edits but accepts selection changes',
    (t) async {
      final host = direct.CopyHost();
      final owner = direct.copyController(await direct.copyRecords(), host);
      await exercise(
        t,
        ImportedCommitCopyScreen(controller: owner),
        () => host.calls,
        owner,
        () => owner.busy,
        () => owner.canPrepare,
        owner.load,
      );
    },
  );
  testWidgets(
    'linked copy rejects destination edits but accepts selection changes',
    (t) async {
      final host = linked.CopyHost();
      final owner = linked.copyController(await linked.copyRecords(), host);
      await exercise(
        t,
        ImportedLinkedCommitCopyScreen(controller: owner),
        () => host.calls,
        owner,
        () => owner.busy,
        () => owner.canPrepare,
        owner.load,
      );
    },
  );
}
