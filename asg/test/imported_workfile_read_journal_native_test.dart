// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/models/imported_workfile_read_journal.dart';
import 'package:asg/services/imported_workfile_read_journal_store.dart';
import 'package:asg/services/imported_workfile_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_index_controller_test.dart' as baseline;
import 'imported_workfile_controller_test.dart' show WorkfileHost;

import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/services/imported_index_store.dart';

import 'imported_workfile_read_journal_store_test.dart' show workfileSelection;

import 'package:asg/controllers/imported_workfile_controller.dart';

import 'imported_workfile_comparison_test.dart' show workfileObservationData;

class LostOutcomeAck implements ConditionalRecordStorage {
  LostOutcomeAck(this.delegate);
  final StudioDatabase delegate;
  int writes = 0;
  bool loseOutcomeAck = true;
  Future<void> Function()? reserveAcknowledged;
  @override
  String? getString(String key) => delegate.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      delegate.setString(key, value);
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    final journal = updates.keys.any(
      (k) => k.startsWith(ImportedWorkfileReadJournalStore.prefix),
    );
    if (journal) writes++;
    await delegate.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (journal && writes == 1) await reserveAcknowledged?.call();
    if (journal && writes == 2 && loseOutcomeAck) {
      throw StateError('PRIVATE_LOST_OUTCOME_ACK');
    }
  }
}

ImportedIndexController dormantIndex(RecordStorage records) =>
    ImportedIndexController(
      root: '/project',
      store: ImportedIndexStore(records),
      host: baseline.IndexHost()..available = false,
    );
Future<ImportedIndexController> liveIndex(RecordStorage records) async {
  final index = ImportedIndexController(
    root: '/project',
    store: ImportedIndexStore(records),
    host: baseline.IndexHost(),
  );
  await index.inspect((await index.prepare())!, confirmed: true);
  expect(index.observationCurrent, true);
  return index;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native full map cold reopen restores metadata only and quarantines corrupt root', () async {
    final directory = await Directory.systemTemp.createTemp(
      'asg-index-history-',
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase(
      '${directory.path}/records.db',
    );
    final records = StoreRef<String, String>('records');
    try {
      final native = await StudioDatabase.migrate(db, prefs);
      final seed = await indexRecords();
      for (final entry in seed.values.entries) {
        await native.setString(entry.key, entry.value);
      }
      await native.setString('studio.lastProject.v1', 'unrelated');
      final before = {
        for (final row in await records.find(db)) row.key: row.value,
      };
      final source = ImportedWorkfileStore(native), token = source.acquire();
      final journal = ImportedWorkfileReadJournalStore(
        native,
        '/project',
        clock: () => DateTime.utc(2026),
      );
      final selected = workfileSelection(native, 'a' * 32);
      final reservation = await journal.reserve(
        selected,
        lease: token,
        authorize: () {},
        settlementAuthorize: () {},
      );
      final result = ImportedWorkfileObservation.fromJson(
        jsonEncode(workfileObservationData(selected.request)),
        request: selected.request,
      );
      await journal.finish(reservation, observation: result);
      source.release(token);
      final key = ImportedWorkfileReadJournalStore.key('/project');
      final saved = await records.record(key).get(db);
      expect(
        {
          ...{for (final row in await records.find(db)) row.key: row.value},
        }..remove(key),
        before,
      );
      expect(saved, isNot(contains('/project')));
      final corruptKey = ImportedWorkfileReadJournalStore.key('/other');
      await records.record(corruptKey).put(db, 'PRIVATE_CORRUPTION');
      await db.close();
      db = await databaseFactoryIo.openDatabase('${directory.path}/records.db');
      final reopened = await StudioDatabase.migrate(db, prefs);
      final exact = {
        for (final row in await records.find(db)) row.key: row.value,
      };
      final host = WorkfileHost()..available = false;
      // No filesystem or helper execution: this is a supplied host and native DB.
      final controller = ImportedWorkfileController(
        root: '/project',
        store: ImportedWorkfileStore(reopened),
        index: dormantIndex(reopened),
        host: host,
      );
      controller.reloadHistory();
      expect(
        controller.history!.attempts.single.state,
        ImportedWorkfileReadState.returned,
      );
      expect(controller.observationCurrent, false);
      expect(controller.resultRequest, isNull);
      expect(controller.canPrepare, false);
      expect(host.calls, 0);
      expect(ImportedWorkfileStore(reopened).readBusy, false);
      expect(
        () => ImportedWorkfileReadJournalStore(reopened, '/other').load(),
        throwsFormatException,
      );
      expect(reopened.getString('studio.lastProject.v1'), 'unrelated');
      expect(await records.record(corruptKey).get(db), 'PRIVATE_CORRUPTION');
      expect(await records.record(key).get(db), saved);
      expect({
        for (final row in await records.find(db)) row.key: row.value,
      }, exact);
      controller.dispose();
      await controller.cleanupFuture;
    } finally {
      await db.close();
      await directory.delete(recursive: true);
    }
  });
  test(
    'native stale session cache cannot overwrite a competing journal',
    () async {
      final directory = await Directory.systemTemp.createTemp('asg-index-cas-');
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = await databaseFactoryIo.openDatabase(
        '${directory.path}/records.db',
      );
      try {
        final first = await StudioDatabase.migrate(db, prefs);
        for (final entry in (await indexRecords()).values.entries) {
          await first.setString(entry.key, entry.value);
        }
        final stale = await StudioDatabase.migrate(db, prefs);
        final firstSource = ImportedWorkfileStore(first),
            staleSource = ImportedWorkfileStore(stale);
        final firstToken = firstSource.acquire(),
            staleToken = staleSource.acquire();
        try {
          final j = ImportedWorkfileReadJournalStore(first, '/project');
          await j.reserve(
            workfileSelection(first, 'a' * 32),
            lease: firstToken,
            authorize: () {},
            settlementAuthorize: () {},
          );
          final old = ImportedWorkfileReadJournalStore(stale, '/project');
          expect(
            old.load().attempts,
            isEmpty,
          ); // Explicit session snapshot limitation.
          await expectLater(
            old.reserve(
              workfileSelection(stale, 'b' * 32),
              lease: staleToken,
              authorize: () {},
              settlementAuthorize: () {},
            ),
            throwsStateError,
          );
          expect(j.load().attempts.single.comparisonId, 'a' * 32);
          expect(
            ImportedWorkfileReadJournal.decode(
              (await StoreRef<String, String>('records')
                  .record(ImportedWorkfileReadJournalStore.key('/project'))
                  .get(db))!,
            ).attempts.single.comparisonId,
            'a' * 32,
          );
        } finally {
          firstSource.release(firstToken);
          staleSource.release(staleToken);
        }
      } finally {
        await db.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test('actual committed outcome with lost adapter acknowledgment reopens as history only', () async {
    final directory = await Directory.systemTemp.createTemp(
      'asg-index-lostack-',
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase(
      '${directory.path}/records.db',
    );
    final records = StoreRef<String, String>('records');
    try {
      final native = await StudioDatabase.migrate(db, prefs);
      for (final entry in (await indexRecords()).values.entries) {
        await native.setString(entry.key, entry.value);
      }
      final adapter = LostOutcomeAck(native), host = WorkfileHost();
      final controller = ImportedWorkfileController(
        root: '/project',
        store: ImportedWorkfileStore(adapter),
        index: await liveIndex(adapter),
        host: host,
        comparisonId: () => 'a' * 32,
      );
      final beforeComparison = {
        for (final row in await records.find(db)) row.key: row.value,
      };
      await controller.inspect(
        (await controller.prepare(['lib/main.dart']))!,
        confirmed: true,
      );
      expect(adapter.writes, 2);
      expect(controller.journalUncertain, true);
      expect(controller.observationCurrent, false);
      expect(controller.observation, isNull);
      expect(host.calls, 1);
      expect(controller.store.readBusy, false);
      expect(
        {
          ...{for (final row in await records.find(db)) row.key: row.value},
        }..remove(ImportedWorkfileReadJournalStore.key('/project')),
        beforeComparison,
      );
      final exact = {
        for (final row in await records.find(db)) row.key: row.value,
      };
      controller.dispose();
      await controller.cleanupFuture;
      await db.close();
      db = await databaseFactoryIo.openDatabase('${directory.path}/records.db');
      final reopened = await StudioDatabase.migrate(db, prefs);
      final dormantHost = WorkfileHost()..available = false;
      final restored = ImportedWorkfileController(
        root: '/project',
        store: ImportedWorkfileStore(reopened),
        index: dormantIndex(reopened),
        host: dormantHost,
      );
      restored.reloadHistory();
      expect(
        restored.history!.attempts.single.state,
        ImportedWorkfileReadState.returned,
      );
      expect(restored.observationCurrent, false);
      expect(restored.resultRequest, isNull);
      expect(dormantHost.calls, 0);
      expect({
        for (final row in await records.find(db)) row.key: row.value,
      }, exact);
      restored.dispose();
      await restored.cleanupFuture;
    } finally {
      await db.close();
      await directory.delete(recursive: true);
    }
  });

  for (final changedKey in [
    ImportedWorkfileStore.runtimeKey,
    InspectedFolderStore.key,
  ]) {
    test(
      'durable input changes behind session cache during intent ack refuse helper $changedKey',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'asg-index-input-fence-',
        );
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final db = await databaseFactoryIo.openDatabase(
          '${directory.path}/records.db',
        );
        try {
          final native = await StudioDatabase.migrate(db, prefs);
          for (final entry in (await indexRecords()).values.entries) {
            await native.setString(entry.key, entry.value);
          }
          final adapter = LostOutcomeAck(native)..loseOutcomeAck = false;
          final before = native.getString(changedKey);
          final changed = changedKey == InspectedFolderStore.key
              ? '[]'
              : before!.replaceFirst('/trusted/python', '/trusted/changed');
          adapter.reserveAcknowledged = () async {
            await StoreRef<String, String>('records')
                .record(changedKey)
                .put(db, changed);
          };
          final host = WorkfileHost();
          final c = ImportedWorkfileController(
            root: '/project',
            store: ImportedWorkfileStore(adapter),
            index: await liveIndex(adapter),
            host: host,
            comparisonId: () => 'a' * 32,
          );
          await c.inspect(
            (await c.prepare(['lib/main.dart']))!,
            confirmed: true,
          );
          expect(host.calls, 0);
          expect(c.observationCurrent, false);
          expect(c.store.readBusy, false);
          expect(
            native.getString(changedKey),
            before,
          ); // Deliberately stale session cache.
          expect(
            await StoreRef<String, String>('records')
                .record(changedKey)
                .get(db),
            changed,
          );
          expect(
            ImportedWorkfileReadJournalStore(
              adapter,
              '/project',
            ).load().attempts.single.state,
            ImportedWorkfileReadState.failedLocally,
          );
          c.dispose();
          await c.cleanupFuture;
        } finally {
          await db.close();
          await directory.delete(recursive: true);
        }
      },
    );
  }
}
