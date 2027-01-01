// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_advisory_history_controller.dart';
import 'package:asg/models/imported_advisory_record.dart';
import 'package:asg/models/imported_advisory_request.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/saved_diagnostics_advisory_context.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/saved_linked_dart_observation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/views/project_source_panel.dart';
import 'package:asg/views/advisory_plan_draft_screen.dart';
import 'package:asg/views/saved_diagnostic_source.dart';

import 'advisory_plan_draft_store_test.dart' show DraftRecords, draftFixture;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_proposal_test.dart' show contextWithText;
import 'saved_dart_observation_native_test.dart' show nativeRows;
import 'saved_linked_dart_observation_store_test.dart' show linkedSavedFixture;

class _PendingHistory extends DraftRecords implements DiagnosticHistoryStorage {
  final refresh = Completer<void>();
  int reads = 0;

  @override
  Future<void> refreshDiagnosticHistory(String key) {
    reads++;
    return refresh.future;
  }
}

SavedDiagnosticsAdvisoryContext _addDiagnosticAnswer(DraftRecords records) {
  final saved = linkedSavedFixture(status: 'incomplete');
  final context = SavedDiagnosticsAdvisoryContext(saved);
  final request = ImportedAdvisoryRequest.prepare(
    question: 'Explain the import.',
    context: context,
    config: const LocalModelConfig(),
  );
  final answer = ImportedAdvisoryRecord.complete(
    request,
    'Review the import.',
    request.config.model,
  );
  records.values[SavedLinkedDartObservationStore.key(saved.root)] =
      saved.recordJson;
  records.values[ImportedAdvisoryStore.key(saved.root)] = answer.encode();
  return context;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'only explicit review reads findings and disposal retires the lookup',
    () async {
      final records = _PendingHistory()
        ..values.addAll(draftFixture().records.values);
      final context = _addDiagnosticAnswer(records);
      final before = Map.of(records.values);
      final history = ImportedAdvisoryHistoryController(
        root: context.saved.root,
        inspection: planningInspection(),
        store: ImportedAdvisoryStore(records),
      );
      addTearDown(history.dispose);
      await history.load();
      final draft = history.createPlanDraftReview()!;
      expect(records.reads, 0);
      final pending = draft.prepare();
      expect(records.reads, 1);
      draft.dispose();
      records.refresh.complete();
      await pending;
      expect(draft.selection, isNull);
      expect(draft.diagnostic, isNull);
      expect(records.values, before);
    },
  );

  Future<
    ({
      Database db,
      StudioDatabase peer,
      StudioDatabase viewer,
      ImportedAdvisoryHistoryController history,
      SavedDiagnosticsAdvisoryContext context,
    })
  >
  openSessions() async {
    final fixture = draftFixture();
    final context = _addDiagnosticAnswer(fixture.records);
    final saved = context.saved;
    final dir = await Directory.systemTemp.createTemp('asg-draft-observation-');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = await databaseFactoryIo.openDatabase('${dir.path}/records.db');
    addTearDown(db.close);
    final peer = await StudioDatabase.migrate(db, prefs);
    for (final entry in fixture.records.values.entries) {
      await peer.setString(entry.key, entry.value);
    }
    final viewer = await StudioDatabase.migrate(db, prefs);
    final history = ImportedAdvisoryHistoryController(
      root: saved.root,
      inspection: planningInspection(),
      store: ImportedAdvisoryStore(viewer),
    );
    addTearDown(history.dispose);
    await history.load();
    return (
      db: db,
      peer: peer,
      viewer: viewer,
      history: history,
      context: context,
    );
  }

  test('fresh draft review uses a replaced original and retains the historical diagnostic', () async {
    final sessions = await openSessions();
    final context = sessions.context;
    final db = sessions.db;
    final root = context.saved.root;
    final key = ImportedLinkedCommitSourceStore.key(root);
    final row = StoreRef<String, String>('records').record(key);
    final review = sessions.history.createPlanDraftReview()!;
    addTearDown(review.dispose);
    await review.prepare();
    final old = review.selection!;
    final latest = contextWithText(
      'void main() { /* new saved original */ }\n',
    );
    final replacement = draftFixture(captured: latest).records.values[key]!;
    await sessions.peer.setString(key, replacement);
    final changed = await nativeRows(db);
    expect(latest.digest, isNot(old.source.digest));
    await review.save(consent: true);
    expect(review.saved, isNull);
    expect(review.error, isNotNull);
    expect(await nativeRows(db), changed);

    Future<void> retry() async {
      await review.prepare();
      expect(review.error, isNull);
      expect(review.selection!.source.digest, latest.digest);
      expect(review.selection!.previousPlanRaw, old.previousPlanRaw);
      expect(review.diagnostic?.digest, context.digest);
      await review.save(consent: false);
      expect(review.diagnostic, isNull);
      expect(await nativeRows(db), changed);
    }

    await retry();
    for (final damage in [null, '{']) {
      if (damage == null) {
        await row.delete(db);
      } else {
        await row.put(db, damage);
      }
      final damaged = await nativeRows(db);
      await review.prepare();
      expect(review.error, isNotNull);
      expect(review.selection, isNull);
      expect(review.diagnostic, isNull);
      expect(await nativeRows(db), damaged);
      await row.put(db, replacement);
      await retry();
    }
  });

  test('reopened drafts never attribute missing, corrupt or superseded findings to a saved answer', () async {
    final (:db, :peer, :viewer, :history, :context) = await openSessions();
    final saved = context.saved;
    final key = SavedLinkedDartObservationStore.key(saved.root);
    final row = StoreRef<String, String>('records').record(key);
    Future<void> review({required bool matching}) async {
      final before = await nativeRows(db);
      final draft = history.createPlanDraftReview()!;
      try {
        await draft.prepare();
        expect(draft.error, isNull);
        expect(draft.selection!.previous!.approved, isTrue);
        expect(draft.diagnostic?.digest, matching ? context.digest : null);
        await draft.save(consent: false);
        expect(await nativeRows(db), before);
      } finally {
        draft.dispose();
      }
    }

    for (final value in [null, '{', linkedSavedFixture().recordJson]) {
      if (value == null) {
        await row.delete(db);
      } else {
        await row.put(db, value);
      }
      expect(viewer.getString(key), saved.recordJson);
      await review(matching: false);
      await peer.setString(key, saved.recordJson);
      await review(matching: true);
    }
  });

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
  for (final diagnostic in [false, true]) {
    testWidgets(
      'source panel opens saved answer for review, diagnostic=$diagnostic',
      (t) async {
        t.view.physicalSize = const Size(360, 800);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final latest = contextWithText(
          'void main() { /* newer snapshot */ }\n',
        );
        final f = draftFixture(captured: latest);
        final context = diagnostic ? _addDiagnosticAnswer(f.records) : null;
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
        expect(
          find.text(diagnostic ? 'Review the import.' : f.answer.answer),
          findsOneWidget,
        );
        expect(find.byType(SavedDiagnosticSource), findsNothing);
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
            .widget<AdvisoryPlanDraftScreen>(
              find.byType(AdvisoryPlanDraftScreen),
            )
            .controller;
        expect(draft.selection!.previous!.approved, isTrue);
        expect(draft.selection!.source.digest, latest.digest);
        if (context != null) {
          expect(latest.digest, isNot(context.base.digest));
          expect(draft.diagnostic?.digest, context.digest);
          final edit = context.saved.request.comparison;
          for (final label in [
            'Saved file: ${edit.selectedPath}',
            'Source commit: ${edit.commit}',
            'Edited file SHA-256: ${edit.afterHash}',
            'Observed result: incomplete',
            'Saved observation SHA-256: ${context.observationDigest}',
          ]) {
            await t.scrollUntilVisible(
              find.text(label),
              100,
              scrollable: find.byType(Scrollable).first,
            );
            await t.pumpAndSettle();
            expect(find.text(label), findsOneWidget);
          }
          expect(
            find.textContaining('The isolated check reported a URI problem.'),
            findsOneWidget,
          );
        } else {
          expect(draft.diagnostic, isNull);
          expect(find.byType(SavedDiagnosticSource), findsNothing);
        }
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
}
