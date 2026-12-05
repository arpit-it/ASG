// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/saved_linked_dart_observation_store.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';

import 'imported_linked_commit_edit_comparison_store_test.dart' show ready;
import 'saved_linked_dart_observation_store_test.dart' show linkedSavedFixture;
import 'saved_dart_observation_native_test.dart' show nativeRows;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
