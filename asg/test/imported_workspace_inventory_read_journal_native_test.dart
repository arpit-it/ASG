// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:async';

import 'package:asg/models/imported_index_observation.dart';

import 'imported_index_observation_test.dart' show indexObservationData;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/models/imported_workspace_inventory_observation.dart';
import 'package:asg/models/imported_workspace_inventory_read_journal.dart';
import 'package:asg/services/imported_workspace_inventory_read_journal_store.dart';
import 'package:asg/services/imported_workspace_inventory_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_index_controller_test.dart' as baseline;
import 'imported_workspace_inventory_controller_test.dart' show InventoryHost;

import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/services/imported_index_store.dart';

import 'imported_workspace_inventory_read_journal_store_test.dart'
    show inventorySelection;

import 'package:asg/controllers/imported_workspace_inventory_controller.dart';

import 'imported_workspace_inventory_observation_test.dart'
    show inventoryObservationData;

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
      (k) => k.startsWith(ImportedWorkspaceInventoryReadJournalStore.prefix),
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
Future<ImportedIndexController> liveIndex(
  RecordStorage records, {
  bool empty = false,
}) async {
  final host = baseline.IndexHost();
  final index = ImportedIndexController(
    root: '/project',
    store: ImportedIndexStore(records),
    host: host,
  );
  final request = (await index.prepare())!;
  if (empty) {
    host.gate = Completer<ImportedIndexObservation>()
      ..complete(
        ImportedIndexObservation.fromJson(
          jsonEncode(indexObservationData(request, entries: [])),
          request: request,
        ),
      );
  }
  await index.inspect(request, confirmed: true);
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
      final source = ImportedWorkspaceInventoryStore(native),
          token = source.acquire();
      final journal = ImportedWorkspaceInventoryReadJournalStore(
        native,
        '/project',
        clock: () => DateTime.utc(2026),
      );
      final selected = inventorySelection(native, 'a' * 32);
      final reservation = await journal.reserve(
        selected,
        lease: token,
        authorize: () {},
        settlementAuthorize: () {},
      );
      final result = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode(inventoryObservationData(selected.request)),
        request: selected.request,
      );
      await journal.finish(reservation, observation: result);
      source.release(token);
      final key = ImportedWorkspaceInventoryReadJournalStore.key('/project');
      final saved = await records.record(key).get(db);
      expect(
        {
          ...{for (final row in await records.find(db)) row.key: row.value},
        }..remove(key),
        before,
      );
      expect(saved, isNot(contains('/project')));
      final corruptKey = ImportedWorkspaceInventoryReadJournalStore.key(
        '/other',
      );
      await records.record(corruptKey).put(db, 'PRIVATE_CORRUPTION');
      await db.close();
      db = await databaseFactoryIo.openDatabase('${directory.path}/records.db');
      final reopened = await StudioDatabase.migrate(db, prefs);
      final exact = {
        for (final row in await records.find(db)) row.key: row.value,
      };
      final host = InventoryHost()..available = false;
      // No filesystem or helper execution: this is a supplied host and native DB.
      final controller = ImportedWorkspaceInventoryController(
        root: '/project',
        store: ImportedWorkspaceInventoryStore(reopened),
        index: dormantIndex(reopened),
        host: host,
      );
      controller.reloadHistory();
      expect(
        controller.history!.attempts.single.state,
        ImportedWorkspaceInventoryReadState.returned,
      );
      expect(controller.observationCurrent, false);
      expect(controller.resultRequest, isNull);
      expect(controller.canPrepare, false);
      expect(host.calls, 0);
      expect(ImportedWorkspaceInventoryStore(reopened).readBusy, false);
      expect(
        () => ImportedWorkspaceInventoryReadJournalStore(
          reopened,
          '/other',
        ).load(),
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
        final firstSource = ImportedWorkspaceInventoryStore(first),
            staleSource = ImportedWorkspaceInventoryStore(stale);
        final firstToken = firstSource.acquire(),
            staleToken = staleSource.acquire();
        try {
          final j = ImportedWorkspaceInventoryReadJournalStore(
            first,
            '/project',
          );
          await j.reserve(
            inventorySelection(first, 'a' * 32),
            lease: firstToken,
            authorize: () {},
            settlementAuthorize: () {},
          );
          final old = ImportedWorkspaceInventoryReadJournalStore(
            stale,
            '/project',
          );
          expect(
            old.load().attempts,
            isEmpty,
          ); // Explicit session snapshot limitation.
          await expectLater(
            old.reserve(
              inventorySelection(stale, 'b' * 32),
              lease: staleToken,
              authorize: () {},
              settlementAuthorize: () {},
            ),
            throwsStateError,
          );
          expect(j.load().attempts.single.inventoryId, 'a' * 32);
          expect(
            ImportedWorkspaceInventoryReadJournal.decode(
              (await StoreRef<String, String>('records')
                  .record(
                    ImportedWorkspaceInventoryReadJournalStore.key('/project'),
                  )
                  .get(db))!,
            ).attempts.single.inventoryId,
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
      final adapter = LostOutcomeAck(native), host = InventoryHost();
      final controller = ImportedWorkspaceInventoryController(
        root: '/project',
        store: ImportedWorkspaceInventoryStore(adapter),
        index: await liveIndex(adapter),
        host: host,
        inventoryId: () => 'a' * 32,
      );
      final beforeComparison = {
        for (final row in await records.find(db)) row.key: row.value,
      };
      await controller.inspect(
        (await controller.prepare(['lib']))!,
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
        }..remove(ImportedWorkspaceInventoryReadJournalStore.key('/project')),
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
      final dormantHost = InventoryHost()..available = false;
      final restored = ImportedWorkspaceInventoryController(
        root: '/project',
        store: ImportedWorkspaceInventoryStore(reopened),
        index: dormantIndex(reopened),
        host: dormantHost,
      );
      restored.reloadHistory();
      expect(
        restored.history!.attempts.single.state,
        ImportedWorkspaceInventoryReadState.returned,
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
    ImportedWorkspaceInventoryStore.runtimeKey,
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
          final host = InventoryHost();
          final c = ImportedWorkspaceInventoryController(
            root: '/project',
            store: ImportedWorkspaceInventoryStore(adapter),
            index: await liveIndex(adapter),
            host: host,
            inventoryId: () => 'a' * 32,
          );
          await c.inspect((await c.prepare(['lib']))!, confirmed: true);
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
            ImportedWorkspaceInventoryReadJournalStore(
              adapter,
              '/project',
            ).load().attempts.single.state,
            ImportedWorkspaceInventoryReadState.failedLocally,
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

  test('native empty observed inventory cold-reopens zero counts without current index authority', () async {
    final directory = await Directory.systemTemp.createTemp(
      'asg-inventory-empty-',
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase(
      '${directory.path}/records.db',
    );
    final rows = StoreRef<String, String>('records');
    try {
      final native = await StudioDatabase.migrate(db, prefs);
      for (final entry in (await indexRecords()).values.entries) {
        await native.setString(entry.key, entry.value);
      }
      await native.setString('studio.lastProject.v1', 'unrelated');
      final index = await liveIndex(native, empty: true);
      expect(index.observation!.entries, isEmpty);
      final before = {
        for (final row in await rows.find(db)) row.key: row.value,
      };
      final host = InventoryHost()
        ..reply = (q) => {
          ...inventoryObservationData(q),
          'files': <Object>[],
          'index_paths_not_seen': <String>[],
        };
      final c = ImportedWorkspaceInventoryController(
        root: '/project',
        store: ImportedWorkspaceInventoryStore(native),
        host: host,
        index: index,
        inventoryId: () => 'a' * 32,
      );
      await c.inspect((await c.prepare(['lib']))!, confirmed: true);
      expect(c.observationCurrent, true);
      expect(c.observation!.files, isEmpty);
      expect(host.calls, 1);
      final key = ImportedWorkspaceInventoryReadJournalStore.key('/project');
      final saved = (await rows.record(key).get(db))!;
      final summary = ImportedWorkspaceInventoryReadJournal.decode(saved)
          .attempts
          .single
          .summary!;
      expect(summary.status, ImportedWorkspaceInventoryStatus.observed);
      expect(summary.observedFileCount, 0);
      expect(summary.indexedFileCount, 0);
      expect(summary.indexPathsNotSeenCount, 0);
      final exact = {for (final row in await rows.find(db)) row.key: row.value};
      expect({...exact}..remove(key), before);
      c.dispose();
      await c.cleanupFuture;
      index.dispose();
      await index.cleanupFuture;
      await db.close();
      db = await databaseFactoryIo.openDatabase('${directory.path}/records.db');
      final reopened = await StudioDatabase.migrate(db, prefs);
      final dormant = dormantIndex(reopened);
      final unused = InventoryHost()..available = false;
      final restored = ImportedWorkspaceInventoryController(
        root: '/project',
        store: ImportedWorkspaceInventoryStore(reopened),
        host: unused,
        index: dormant,
      );
      restored.reloadHistory();
      expect(restored.history!.attempts.single.summary!.observedFileCount, 0);
      expect(restored.lastObserved, isNull);
      expect(restored.resultRequest, isNull);
      expect(restored.observationCurrent, false);
      expect(restored.canPrepare, false);
      expect(unused.calls, 0);
      expect(restored.store.readBusy, false);
      expect({
        for (final row in await rows.find(db)) row.key: row.value,
      }, exact);
      restored.dispose();
      await restored.cleanupFuture;
      dormant.dispose();
      await dormant.cleanupFuture;
    } finally {
      await db.close();
      await directory.delete(recursive: true);
    }
  });
}
