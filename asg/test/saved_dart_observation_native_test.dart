// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/imported_dart_diagnostics_controller.dart';
import 'package:asg/services/imported_dart_diagnostics_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/saved_dart_observation_store.dart';
import 'package:asg/services/imported_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_dart_diagnostics_controller_test.dart' show DiagnosticHost;
import 'saved_dart_observation_test.dart' show savedObservationFixture;

Future<Map<String, String>> nativeRows(Database db) async => {
  for (final row in await StoreRef<String, String>('records').find(db))
    row.key: row.value,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('reload after a peer save reads the durable history and revokes stale review', () async {
    final fixture = await savedObservationFixture(run: 'b', status: 'issues');
    final folder = await Directory.systemTemp.createTemp('asg-history-reload-');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = await databaseFactoryIo.openDatabase(
      '${folder.path}/records.db',
    );
    try {
      final local = await StudioDatabase.migrate(db, prefs);
      for (final entry in fixture.records.values.entries) {
        await local.setString(entry.key, entry.value);
      }
      final peer = SavedDartObservationStore(
        await StudioDatabase.migrate(db, prefs),
      );
      final host = DiagnosticHost();
      final controller = ImportedDartDiagnosticsController(
        comparison: fixture.record.request.comparison,
        observation: fixture.comparison,
        store: ImportedDartDiagnosticsStore(local),
        host: host,
      );
      try {
        await controller.load();
        await controller.reviewSdk('/trusted/sdk');
        await controller.diagnose(controller.request!);
        final result = controller.result!;
        final stale = controller.prepareObservationSave()!;
        final key = SavedDartObservationStore.key(fixture.record.root);
        await expectLater(
          local.refreshDiagnosticHistory(
            ImportedCommitEditComparisonStore.runtimeKey,
          ),
          throwsArgumentError,
        );
        final winner = peer.select(
          fixture.record,
          comparisonObservation: fixture.comparison,
          expectedPrevious: null,
        );
        await peer.save(winner, consent: true, authorized: () => true);
        final committed = await nativeRows(db);
        expect(local.getString(key), isNull);
        expect(await controller.saveObservation(stale, consent: true), isFalse);
        expect(controller.saveError, isNotNull);
        await controller.reloadSavedObservation();
        expect(
          controller.savedObservation?.recordJson,
          fixture.record.recordJson,
        );
        expect(controller.saveError, isNull);
        expect(controller.result, same(result));
        expect(await controller.saveObservation(stale, consent: true), isFalse);
        expect(await nativeRows(db), committed);

        final next = controller.prepareObservationSave()!;
        expect(next.previous?.recordJson, fixture.record.recordJson);
        await StoreRef<String, String>('records').record(key).delete(db);
        await controller.reloadSavedObservation();
        expect(controller.savedObservation, isNull);
        expect(local.getString(key), isNull);
        expect(controller.savedHistoryError, isNull);
        expect(await controller.saveObservation(next, consent: true), isFalse);
        expect(await nativeRows(db), Map.of(committed)..remove(key));
        expect(host.calls, 1);
        expect(host.reviews, 1);
      } finally {
        controller.dispose();
        await controller.cleanupFuture;
      }
    } finally {
      await db.close();
      await folder.delete(recursive: true);
    }
  });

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
          final f = await savedObservationFixture(),
              other = await savedObservationFixture(run: 'b');
          var records = await StudioDatabase.migrate(db, prefs);
          for (final e in f.records.values.entries) {
            await records.setString(e.key, e.value);
          }
          final store = SavedDartObservationStore(records),
              selected = store.select(
                f.record,
                comparisonObservation: f.comparison,
                expectedPrevious: null,
              );
          await store.save(selected, consent: true, authorized: () => true);
          final savedMap = await nativeRows(db);
          await store.save(selected, consent: true, authorized: () => true);
          expect(await nativeRows(db), savedMap);
          final slot = SavedDartObservationStore.key(f.record.root),
              key = mode == 'input'
                  ? ImportedCommitEditComparisonStore.runtimeKey
                  : slot;
          final changed = mode == 'input'
              ? jsonEncode({
                  ...jsonDecode(records.getString(key)!)
                      as Map<String, dynamic>,
                  'python': '/changed/python',
                })
              : mode == 'corrupt'
              ? 'corrupt retry record'
              : other.record.recordJson;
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
          final reopened = SavedDartObservationStore(records);
          if (mode == 'corrupt') {
            expect(() => reopened.load(f.record.root), throwsFormatException);
          } else {
            expect(reopened.load(f.record.root)!.recordJson, expected[slot]);
          }
          expect(await nativeRows(db), expected);
        } finally {
          await db.close();
          await root.delete(recursive: true);
        }
      },
    );
  }

  for (final support in [false, true]) {
    for (final status in ['clean', 'issues', 'incomplete']) {
      test(
        'native saved $status support=$support reopens exact historical bytes without current consent',
        () async {
          final fixture = await savedObservationFixture(
            status: status,
            support: support,
          );
          final root = await Directory.systemTemp.createTemp(
            'asg-saved-observation-',
          );
          final file = '${root.path}/records.db';
          SharedPreferences.setMockInitialValues({});
          final prefs = await SharedPreferences.getInstance();
          var db = await databaseFactoryIo.openDatabase(file);
          try {
            var records = await StudioDatabase.migrate(db, prefs);
            for (final entry in fixture.records.values.entries) {
              await records.setString(entry.key, entry.value);
            }
            var store = SavedDartObservationStore(records);
            final before = await nativeRows(db);
            final selected = store.select(
              fixture.record,
              comparisonObservation: fixture.comparison,
              expectedPrevious: null,
            );
            await expectLater(
              store.save(selected, consent: false, authorized: () => true),
              throwsStateError,
            );
            expect(await nativeRows(db), before);
            await store.save(selected, consent: true, authorized: () => true);
            final expected = {
              ...before,
              SavedDartObservationStore.key('/project'):
                  fixture.record.recordJson,
            };
            expect(await nativeRows(db), expected);
            await db.close();
            db = await databaseFactoryIo.openDatabase(file);
            records = await StudioDatabase.migrate(db, prefs);
            store = SavedDartObservationStore(records);
            final saved = store.load('/project')!;
            expect(saved.recordJson, fixture.record.recordJson);
            expect(saved.request.supportManifest != null, support);
            expect(saved.request.digest, saved.observation.requestDigest);
            expect(saved.request.authorizesProjectExecution, isFalse);
            expect(saved.request.authorizesMutation, isFalse);
            expect(await nativeRows(db), expected);
            await expectLater(
              records.setString(
                SavedDartObservationStore.key('/foreign'),
                saved.recordJson,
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
  for (final slotChanged in [false, true]) {
    test(
      'native physical DB conflict behind cache refuses slotChanged=$slotChanged',
      () async {
        final f = await savedObservationFixture(),
            next = await savedObservationFixture(run: 'c'),
            winner = await savedObservationFixture(run: 'b');
        final root = await Directory.systemTemp.createTemp(
          'asg-history-conflict-',
        );
        final file = '${root.path}/records.db';
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        var db = await databaseFactoryIo.openDatabase(file);
        try {
          var records = await StudioDatabase.migrate(db, prefs);
          for (final e in f.records.values.entries) {
            await records.setString(e.key, e.value);
          }
          var store = SavedDartObservationStore(records);
          await store.save(
            store.select(
              f.record,
              comparisonObservation: f.comparison,
              expectedPrevious: null,
            ),
            consent: true,
            authorized: () => true,
          );
          final selected = store.select(
            next.record,
            comparisonObservation: f.comparison,
            expectedPrevious: f.record,
          );
          final key = slotChanged
              ? SavedDartObservationStore.key('/project')
              : ImportedCommitEditComparisonStore.runtimeKey;
          final value = slotChanged
              ? winner.record.recordJson
              : jsonEncode({
                  ...jsonDecode(records.getString(key)!)
                      as Map<String, dynamic>,
                  'python': '/trusted/changed-python',
                });
          final cached = records.getString(key);
          await StoreRef<String, String>('records').record(key).put(db, value);
          expect(records.getString(key), cached);
          final changed = await nativeRows(db);
          await expectLater(
            store.save(selected, consent: true, authorized: () => true),
            throwsStateError,
          );
          expect(await nativeRows(db), changed);
          await db.close();
          db = await databaseFactoryIo.openDatabase(file);
          records = await StudioDatabase.migrate(db, prefs);
          store = SavedDartObservationStore(records);
          expect(
            store.load('/project')!.recordJson,
            slotChanged ? winner.record.recordJson : f.record.recordJson,
          );
          expect(await nativeRows(db), changed);
        } finally {
          await db.close();
          await root.delete(recursive: true);
        }
      },
    );
  }
  test(
    'corrupt initialized historical record is isolated and never overwritten',
    () async {
      final f = await savedObservationFixture();
      final root = await Directory.systemTemp.createTemp(
        'asg-history-corruption-',
      );
      final file = '${root.path}/records.db';
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var db = await databaseFactoryIo.openDatabase(file);
      try {
        var records = await StudioDatabase.migrate(db, prefs);
        for (final e in f.records.values.entries) {
          await records.setString(e.key, e.value);
        }
        final key = SavedDartObservationStore.key('/project');
        await StoreRef<String, String>('records')
            .record(key)
            .put(db, 'private-corrupt-observation');
        final corrupted = await nativeRows(db);
        await db.close();
        db = await databaseFactoryIo.openDatabase(file);
        records = await StudioDatabase.migrate(db, prefs);
        final store = SavedDartObservationStore(records);
        expect(() => store.load('/project'), throwsFormatException);
        expect(
          () => store.select(
            f.record,
            comparisonObservation: f.comparison,
            expectedPrevious: null,
          ),
          throwsFormatException,
        );
        expect(InspectedFolderStore(records).load(), contains('/project'));
        expect(await nativeRows(db), corrupted);
      } finally {
        await db.close();
        await root.delete(recursive: true);
      }
    },
  );
}
