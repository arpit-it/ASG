// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_linked_dart_diagnostics_controller.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/saved_linked_dart_observation_store.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';

import 'imported_linked_commit_edit_comparison_store_test.dart' show ready;
import 'imported_linked_dart_diagnostics_controller_test.dart'
    show Host, close, sdkReady;
import 'saved_linked_dart_observation_store_test.dart' show linkedSavedFixture;
import 'saved_dart_observation_native_test.dart' show nativeRows;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final corrupt in [false, true]) {
    test(
      'linked history reload reads durable peer changes after a stale save, corrupt=$corrupt',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'asg-linked-reload-',
        );
        addTearDown(() => root.delete(recursive: true));
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final db = await databaseFactoryIo.openDatabase(
          '${root.path}/records.db',
        );
        addTearDown(db.close);
        final records = await StudioDatabase.migrate(db, prefs);
        for (final entry in ready().values.entries) {
          await records.setString(entry.key, entry.value);
        }
        final prior = linkedSavedFixture(status: 'incomplete');
        final slot = SavedLinkedDartObservationStore.key(prior.root);
        await records.setString(slot, prior.recordJson);
        final peer = await StudioDatabase.migrate(db, prefs);
        ImportedLinkedDartDiagnosticsStore diagnostics(StudioDatabase cache) =>
            ImportedLinkedDartDiagnosticsStore(
              cache,
              selectionRunner: (job) async =>
                  runLinkedComparisonSelectionJob(job),
            );
        final host = Host();
        final controller = ImportedLinkedDartDiagnosticsController(
          compared: prior.request.comparison,
          observation: prior.request.sdkReviewRequest.comparisonObservation,
          store: diagnostics(records),
          host: host,
        );
        addTearDown(() => close(controller));
        await sdkReady(controller);
        await controller.diagnose(controller.diagnosticRequest!);
        final result = controller.result!;
        final review = (await controller.prepareObservationSave())!;
        expect(review.previous!.recordJson, prior.recordJson);

        final newer = linkedSavedFixture(status: 'issues');
        if (corrupt) {
          await StoreRef<String, String>('records')
              .record(slot)
              .put(db, 'corrupt linked history');
        } else {
          final writer = SavedLinkedDartObservationStore(
            peer,
            diagnostics: diagnostics(peer),
          );
          final replacement = await writer.select(
            newer,
            expectedPrevious: prior,
            alive: () {},
          );
          await writer.save(replacement, consent: true, authorized: () => true);
        }
        final afterPeer = await nativeRows(db);
        expect(records.getString(slot), prior.recordJson);
        expect(await controller.saveObservation(review, consent: true), false);
        expect(controller.saveError, isNotNull);
        expect(await nativeRows(db), afterPeer);

        await controller.reloadSavedObservation();
        expect(await controller.saveObservation(review, consent: true), false);
        if (corrupt) {
          expect(controller.savedHistoryError, isNotNull);
          expect(controller.savedObservation, isNull);
          expect(controller.canPrepareSave, false);
        } else {
          expect(controller.savedHistoryError, isNull);
          expect(controller.savedObservation!.recordJson, newer.recordJson);
          final fresh = (await controller.prepareObservationSave())!;
          expect(fresh.previous!.recordJson, newer.recordJson);
          expect(
            await controller.saveObservation(fresh, consent: false),
            false,
          );
        }
        expect(controller.result, same(result));
        expect(host.reviews, 1);
        expect(host.analyses, 1);
        expect(await nativeRows(db), afterPeer);
      },
    );
  }
  for (final mode in ['slot', 'corrupt', 'input']) {
    test(
      'exact retry rechecks native records behind stale cache mode=$mode',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'asg-history-retry-',
        );
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        var db = await databaseFactoryIo.openDatabase(
          '${root.path}/records.db',
        );
        try {
          final f = linkedSavedFixture(),
              other = linkedSavedFixture(status: 'issues');
          var records = await StudioDatabase.migrate(db, prefs);
          for (final e in ready().values.entries) {
            await records.setString(e.key, e.value);
          }
          final store = SavedLinkedDartObservationStore(
                records,
                diagnostics: ImportedLinkedDartDiagnosticsStore(
                  records,
                  selectionRunner: (job) async =>
                      runLinkedComparisonSelectionJob(job),
                ),
              ),
              selected = await store.select(
                f,
                expectedPrevious: null,
                alive: () {},
              );
          await store.save(selected, consent: true, authorized: () => true);
          final savedMap = await nativeRows(db);
          await store.save(selected, consent: true, authorized: () => true);
          expect(await nativeRows(db), savedMap);
          final slot = SavedLinkedDartObservationStore.key(f.root),
              key = mode == 'input'
                  ? ImportedLinkedCommitEditComparisonStore.runtimeKey
                  : slot;
          final changed = mode == 'input'
              ? jsonEncode({
                  ...jsonDecode(records.getString(key)!)
                      as Map<String, dynamic>,
                  'python': '/changed/python',
                })
              : mode == 'corrupt'
              ? 'corrupt retry record'
              : other.recordJson;
          await StoreRef<String, String>('records')
              .record(key)
              .put(db, changed);
          final expected = await nativeRows(db);
          await expectLater(
            store.save(selected, consent: true, authorized: () => true),
            throwsStateError,
          );
          expect(await nativeRows(db), expected);
          await db.close();
          db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
          records = await StudioDatabase.migrate(db, prefs);
          final reopened = SavedLinkedDartObservationStore(records);
          if (mode == 'corrupt') {
            expect(() => reopened.load(f.root), throwsFormatException);
          } else {
            expect(reopened.load(f.root)!.recordJson, expected[slot]);
          }
          expect(await nativeRows(db), expected);
        } finally {
          await db.close();
          await root.delete(recursive: true);
        }
      },
    );
  }

  for (final corrupt in [false, true]) {
    test('native backing data protection corrupt=$corrupt', () async {
      final root = await Directory.systemTemp.createTemp(
        'asg-linked-history-conflict-',
      );
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      try {
        var records = await StudioDatabase.migrate(db, prefs);
        for (final e in ready().values.entries) {
          await records.setString(e.key, e.value);
        }
        final f = linkedSavedFixture();
        final store = SavedLinkedDartObservationStore(
          records,
          diagnostics: ImportedLinkedDartDiagnosticsStore(
            records,
            selectionRunner: (job) async =>
                runLinkedComparisonSelectionJob(job),
          ),
        );
        final selected = await store.select(
          f,
          expectedPrevious: null,
          alive: () {},
        );
        final key = SavedLinkedDartObservationStore.key(f.root);
        await StoreRef<String, String>('records')
            .record(key)
            .put(
              db,
              corrupt
                  ? 'corrupt linked history'
                  : linkedSavedFixture(status: 'issues').recordJson,
            );
        final expected = await nativeRows(db);
        await expectLater(
          store.save(selected, consent: true, authorized: () => true),
          throwsStateError,
        );
        expect(await nativeRows(db), expected);
        await db.close();
        db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
        records = await StudioDatabase.migrate(db, prefs);
        final reopened = SavedLinkedDartObservationStore(records);
        if (corrupt) {
          expect(() => reopened.load(f.root), throwsFormatException);
        } else {
          expect(reopened.load(f.root)!.recordJson, expected[key]);
        }
        expect(await nativeRows(db), expected);
      } finally {
        await db.close();
        await root.delete(recursive: true);
      }
    });
  }
  for (final status in ['clean', 'issues', 'incomplete']) {
    test(
      'native linked $status history reopens exact bytes and rejects foreign slot',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'asg-linked-history-',
        );
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        var db = await databaseFactoryIo.openDatabase(
          '${root.path}/records.db',
        );
        try {
          var records = await StudioDatabase.migrate(db, prefs);
          for (final e in ready().values.entries) {
            await records.setString(e.key, e.value);
          }
          final f = linkedSavedFixture(status: status);
          final store = SavedLinkedDartObservationStore(
            records,
            diagnostics: ImportedLinkedDartDiagnosticsStore(
              records,
              selectionRunner: (job) async =>
                  runLinkedComparisonSelectionJob(job),
            ),
          );
          final before = await nativeRows(db),
              selected = await store.select(
                f,
                expectedPrevious: null,
                alive: () {},
              );
          await expectLater(
            store.save(selected, consent: false, authorized: () => true),
            throwsStateError,
          );
          expect(await nativeRows(db), before);
          await store.save(selected, consent: true, authorized: () => true);
          final expected = {
            ...before,
            SavedLinkedDartObservationStore.key(f.root): f.recordJson,
          };
          expect(await nativeRows(db), expected);
          await db.close();
          db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
          records = await StudioDatabase.migrate(db, prefs);
          expect(
            SavedLinkedDartObservationStore(records).load(f.root)!.recordJson,
            f.recordJson,
          );
          await expectLater(
            records.setString(
              SavedLinkedDartObservationStore.key('/foreign'),
              f.recordJson,
            ),
            throwsFormatException,
          );
          expect(await nativeRows(db), expected);
        } finally {
          await db.close();
          await root.delete(recursive: true);
        }
      },
    );
  }
}
