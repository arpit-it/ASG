// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_advisory_history_controller.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/project_source_panel.dart';
import 'package:asg/views/advisory_plan_draft_screen.dart';

import 'advisory_plan_draft_store_test.dart' show draftFixture;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'saved_dart_observation_native_test.dart' show nativeRows;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final mode in [
    'cancel',
    'save',
    'replaced',
    'deleted',
    'replaced before review',
    'deleted before review',
  ]) {
    test(
      'cold-reopened history explicit draft review $mode retains exact native records',
      () async {
        final fixture = draftFixture();
        final root = await Directory.systemTemp.createTemp(
          'asg-history-draft-',
        );
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final path = '${root.path}/records.db';
        var db = await databaseFactoryIo.openDatabase(path);
        try {
          var records = await StudioDatabase.migrate(db, prefs);
          for (final entry in fixture.records.values.entries) {
            await records.setString(entry.key, entry.value);
          }
          final original = await nativeRows(db);
          await db.close();
          db = await databaseFactoryIo.openDatabase(path);
          records = await StudioDatabase.migrate(db, prefs);
          final history = ImportedAdvisoryHistoryController(
            root: '/project',
            inspection: planningInspection(),
            store: ImportedAdvisoryStore(records),
          );
          await history.load();
          expect(history.canReviewDraft, true);
          expect(await nativeRows(db), original);
          final draft = history.createPlanDraftReview()!;
          try {
            final answerKey = ImportedAdvisoryStore.key('/project');
            final row = StoreRef<String, String>('records').record(answerKey);
            Future<void> changeAnswer() async {
              if (mode.startsWith('replaced')) {
                await row.put(
                  db,
                  draftFixture(answer: 'Replacement answer').answer.encode(),
                );
              } else if (mode.startsWith('deleted')) {
                await row.delete(db);
              }
            }

            if (mode.endsWith('before review')) {
              await changeAnswer();
              final current = await nativeRows(db);
              await draft.prepare();
              expect(draft.selection, isNull);
              expect(draft.error, isNotNull);
              expect(await nativeRows(db), current);
              await history.load();
              expect(history.canReviewDraft, mode.startsWith('replaced'));
              return;
            }
            await draft.prepare();
            expect(draft.selection, isNotNull);
            expect(await nativeRows(db), original);
            await changeAnswer();
            final beforeSave = await nativeRows(db);
            await draft.save(consent: mode != 'cancel');
            final after = await nativeRows(db);
            if (mode == 'save') {
              expect(draft.saved!.approved, false);
              expect(after, {
                ...beforeSave,
                ImportedPlanStore.key('/project'): jsonEncode(
                  draft.saved!.toJson(),
                ),
              });
            } else {
              expect(draft.saved, isNull);
              expect(after, beforeSave);
              expect(
                after[ImportedPlanStore.key('/project')],
                original[ImportedPlanStore.key('/project')],
              );
            }
          } finally {
            draft.dispose();
            history.dispose();
          }
        } finally {
          await db.close();
          await root.delete(recursive: true);
        }
      },
    );
  }
  testWidgets(
    'source panel passes matching inspection to explicit cold-history entry',
    (t) async {
      t.view.physicalSize = const Size(360, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final f = draftFixture();
      final before = Map.of(f.records.values);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ProjectSourcePanel(
                root: '/project',
                records: f.records,
                inspection: planningInspection(),
              ),
            ),
          ),
        ),
      );
      await t.ensureVisible(find.text('View saved advisory answer'));
      await t.tap(find.text('View saved advisory answer'));
      await t.pumpAndSettle();
      expect(find.text(f.answer.answer), findsOneWidget);
      expect(f.records.values, before);
      await t.scrollUntilVisible(
        find.text('Review as plan draft'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Review as plan draft'));
      await t.pumpAndSettle();
      expect(find.byType(AdvisoryPlanDraftScreen), findsOneWidget);
      expect(f.records.values, before);
      final draft = t
          .widget<AdvisoryPlanDraftScreen>(find.byType(AdvisoryPlanDraftScreen))
          .controller;
      expect(draft.selection, isNotNull);
      await t.scrollUntilVisible(
        find.text('Cancel'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(f.records.values, before);
      expect(t.takeException(), isNull);
    },
  );
}
