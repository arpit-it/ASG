// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_copy_controller.dart';
import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/imported_linked_commit_copy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_copy_controller_test.dart'
    show CopyHost, DeferredCopyPicker;
import 'imported_linked_commit_edit_store_test.dart' show readyOriginalCopy;
import 'saved_dart_observation_native_test.dart' show nativeRows;

void main() {
  const root = '/project';
  final inspection = planningInspection();
  late Database db;
  late StudioDatabase session;
  late ImportedPlanController peer, sibling;
  Future<void> prepareFixture() async {
    final dir = await Directory.systemTemp.createTemp('original-copy-plan-');
    addTearDown(() => dir.delete(recursive: true));
    db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final writer = await StudioDatabase.migrate(db, prefs);
    final fixture = await readyOriginalCopy();
    for (final entry in fixture.records.values.entries) {
      await writer.setString(entry.key, entry.value);
    }
    session = await StudioDatabase.migrate(db, prefs);
    ImportedPlanController plan(StudioDatabase records) {
      final c = ImportedPlanController(
        root,
        ImportedPlanStore(records, capturedLinkedCommit: fixture.context),
        inspection: inspection,
      );
      addTearDown(c.dispose);
      return c;
    }

    peer = plan(writer);
    sibling = plan(session);
    await peer.load();
    expect(peer.approved, isTrue);
  }

  for (final reapprove in [false, true]) {
    testWidgets(
      'original copy retires a ${reapprove ? "reapproved" : "withdrawn"} Plan before first review',
      (t) async {
        await t.runAsync(prepareFixture);
        await t.binding.setSurfaceSize(const Size(1300, 2600));
        addTearDown(() => t.binding.setSurfaceSize(null));
        final host = CopyHost(), picker = DeferredCopyPicker();
        final store = ImportedLinkedCommitCopyStore(session);
        final owner = ImportedLinkedCommitCopyController(
          root: root,
          inspection: inspection,
          expectedHistoryDigest: store.read(inspection).saved.digest,
          store: store,
          host: host,
          picker: picker,
        );
        Future<void> settle() async {
          await t.pump();
          for (var i = 0; i < 450 && owner.busy; i++) {
            await t.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await t.pump(const Duration(milliseconds: 16));
          }
          expect(owner.busy, isFalse);
          await t.pumpAndSettle();
        }

        await t.pumpWidget(
          MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: owner)),
        );
        await settle();
        final field = find.byType(TextField);
        final label = find.textContaining('Current reviewed plan:');
        final review = find.widgetWithText(
          FilledButton,
          'Review original copy',
        );
        VoidCallback? action(String name) => t
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, name))
            .onPressed;
        const pick = 'Choose folder';
        const recheck = 'Review this saved copy for a read-only recheck';
        expect(label, findsOneWidget, reason: owner.error);
        expect(t.widget<FilledButton>(review).onPressed, isNotNull);
        await t.enterText(field, '/before');
        await settle();
        final queued = action(pick)!;
        if (reapprove) {
          await t.tap(find.text(pick));
          await t.pump();
          expect(owner.busy, isTrue);
        }
        final prior = peer.plan!;
        late Map<String, String> after;
        await t.runAsync(() async {
          await peer.decide(false);
          await sibling.load();
          expect(sibling.approved, isFalse);
          if (reapprove) {
            await peer.decide(true);
            await sibling.load();
            expect(sibling.approved, isTrue);
          }
          expect(sibling.plan!.text, prior.text);
          expect(sibling.plan!.recordedAt, isNot(prior.recordedAt));
          after = await nativeRows(db);
        });

        // An old press cannot start the picker. A picker already open cannot
        // replace the typed destination after the approval changes.
        if (!reapprove) {
          queued();
          expect(owner.busy, isFalse);
        }
        picker.gate.complete('/stale-output');
        await settle();
        expect(t.widget<TextField>(field).controller!.text, '/before');
        // This page has not reloaded. A destination edit triggers a fresh render.
        await t.enterText(field, '/typed');
        await settle();
        expect(label, findsNothing);
        expect(action(pick), isNull);
        expect(t.widget<FilledButton>(review).onPressed, isNull);
        expect(owner.error, contains('Reload'));
        expect(action(recheck), isNotNull);
        await t.tap(find.text('Reload copy inputs and history'));
        await settle();
        expect(owner.canReview, isFalse);
        expect(action(recheck), isNotNull);
        expect(t.widget<TextField>(field).controller!.text, '/typed');
        expect(host.calls, 0);
        await t.runAsync(() async => expect(await nativeRows(db), after));
        await t.pumpWidget(const SizedBox());
        await t.runAsync(() async => await owner.cleanupFuture);
      },
    );
  }
}
