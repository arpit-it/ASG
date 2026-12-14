// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/services/imported_plan_store.dart';

import 'package:asg/controllers/requirements_controller.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/requirements_store.dart';

import 'package:asg/controllers/project_inspection_controller.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'project_inspection_controller_test.dart' show Picker, result;

import 'project_metadata_import_test.dart' as consent;

class Records implements RecordStorage {
  String? value;
  bool fail = false;
  Completer<bool>? pending;
  @override
  String? getString(String key) => value;
  @override
  Future<bool> setString(String key, String value) async {
    if (fail || (pending != null && !await pending!.future)) return false;
    this.value = value;
    return true;
  }
}

class HeldFolderRecords implements ConditionalRecordStorage {
  HeldFolderRecords(this.records);
  final ConditionalRecordStorage records;
  final entered = Completer<void>();
  final release = Completer<void>();
  Future<void> hold() async {
    entered.complete();
    await release.future;
  }

  @override
  String? getString(String key) => records.getString(key);
  @override
  Future<bool> setString(String key, String value) async {
    await hold();
    return records.setString(key, value);
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    await hold();
    await records.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native competing folder save preserves the later root and retries after reopen', () async {
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('asg-folder-race-');
    final path = '${root.path}/records.db';
    final preferences = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase(path);
    try {
      final first = await StudioDatabase.migrate(db, preferences);
      await InspectedFolderStore(first).save('/seed');
      final held = HeldFolderRecords(first);
      final pending = InspectedFolderStore(held).save('/first');
      final outcome = pending.then<Object?>(
        (_) => null,
        onError: (Object error) => error,
      );
      await held.entered.future;
      final other = await StudioDatabase.migrate(db, preferences);
      await InspectedFolderStore(other).save('/second');
      final before = {
        for (final row in await StoreRef<String, String>('records').find(db))
          row.key: row.value,
      };
      expect(InspectedFolderStore(first).load(), ['/seed']);
      held.release.complete();
      final failure = await outcome;
      expect({
        for (final row in await StoreRef<String, String>('records').find(db))
          row.key: row.value,
      }, before);
      expect(failure, isA<StateError>());
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      final reopened = await StudioDatabase.migrate(db, preferences);
      expect(InspectedFolderStore(reopened).load(), ['/seed', '/second']);
      expect(await InspectedFolderStore(reopened).save('/first'), [
        '/seed',
        '/second',
        '/first',
      ]);
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      final retry = await StudioDatabase.migrate(db, preferences);
      expect(InspectedFolderStore(retry).load(), [
        '/seed',
        '/second',
        '/first',
      ]);
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
  test(
    'native database reopen retains references and freshly inspects',
    () async {
      SharedPreferences.setMockInitialValues({});
      final temp = await Directory.systemTemp.createTemp('asg-folders-');
      addTearDown(() => temp.delete(recursive: true));
      final path = '${temp.path}/records.db';
      final legacy = await SharedPreferences.getInstance();
      var db = await StudioDatabase.migrate(
        await databaseFactoryIo.openDatabase(path),
        legacy,
      );
      final c = ProjectInspectionController(
        setupStore: consent.ImportSetup(),
        store: InspectedFolderStore(db),
        picker: Picker(),
        inspect: (root) async => result(root),
      );
      await c.chooseFolder(confirm: consent.approve);
      expect(c.savedFolders, isEmpty);
      await c.saveFolder();
      await c.saveFolder();
      expect(c.savedFolders, ['/project']);
      final workspaceId = InspectedFolderStore.workspaceId(c.findings!.root);
      final board = RequirementsController(workspaceId, RequirementsStore(db))
        ..load();
      expect(
        await board.saveRequirement(
          ProjectRequirement(
            id: 'R1',
            title: 'Import acceptance',
            acceptance: 'Files stay untouched',
          ),
        ),
        isTrue,
      );
      expect(
        await board.saveTask(
          DevelopmentTask(
            id: 'T1',
            title: 'Inspect',
            requirementId: 'R1',
            dependencies: [],
            status: TaskStatus.queued,
          ),
        ),
        isTrue,
      );
      final plan = ImportedPlanController(
        '/project',
        ImportedPlanStore(db),
        inspect: (root) async => result(root),
      );
      await plan.load();
      await plan.saveDraft(
        'Review imported requirements before any modification',
      );
      await plan.decide(true);
      expect(plan.approved, isTrue);
      plan.dispose();
      board.dispose();
      c.dispose();
      await db.database.close();
      db = await StudioDatabase.migrate(
        await databaseFactoryIo.openDatabase(path),
        legacy,
      );
      final reopenedPlan = ImportedPlanController(
        '/project',
        ImportedPlanStore(db),
        inspect: (root) async => result(root),
      );
      await reopenedPlan.load();
      expect(reopenedPlan.approved, isTrue);
      expect(reopenedPlan.plan!.text, contains('before any modification'));
      reopenedPlan.dispose();
      var reads = 0;
      var missing = false;
      final reopened = ProjectInspectionController(
        setupStore: consent.ImportSetup(),
        store: InspectedFolderStore(db),
        picker: Picker(),
        inspect: (root) async {
          reads++;
          if (missing) throw const FormatException('Folder is missing');
          return result(root);
        },
      );
      expect(reopened.findings, isNull);
      expect(reopened.savedFolders, ['/project']);
      await reopened.reopen('/project', confirm: consent.approve);
      expect(reads, 1);
      final reopenedBoard = RequirementsStore(db)
          .load(InspectedFolderStore.workspaceId(reopened.findings!.root));
      expect(reopenedBoard.requirements.single.title, 'Import acceptance');
      expect(reopenedBoard.tasks.single.id, 'T1');
      expect(
        RequirementsStore(db)
            .load(InspectedFolderStore.workspaceId('/another'))
            .requirements,
        isEmpty,
      );
      expect(
        RequirementsStore(db).load('generated-project').requirements,
        isEmpty,
      );
      expect(reopened.findings?.root, '/project');
      missing = true;
      await reopened.reopen('/project', confirm: consent.approve);
      expect(reopened.findings?.root, '/project');
      expect(reopened.stale, isTrue);
      expect(reopened.error, contains('Folder metadata could not be read'));
      expect(reopened.savedFolders, ['/project']);
      reopened.dispose();
      await db.database.close();
    },
  );
  test(
    'failed save retries and pending save excludes other operations',
    () async {
      final records = Records()..fail = true;
      final picker = Picker();
      final c = ProjectInspectionController(
        setupStore: consent.ImportSetup(),
        store: InspectedFolderStore(records),
        picker: picker,
        inspect: (root) async => result(root),
      );
      await c.chooseFolder(confirm: consent.approve);
      await c.saveFolder();
      expect(c.savedFolders, isEmpty);
      expect(c.error, contains('could not be saved'));
      records.fail = false;
      records.pending = Completer<bool>();
      final save = c.saveFolder();
      await c.chooseFolder(confirm: consent.approve);
      await c.saveFolder();
      expect(picker.calls, 1);
      expect(c.savedFolders, isEmpty);
      records.pending!.complete(true);
      await save;
      expect(c.savedFolders, ['/project']);
      expect(c.error, isNull);
      c.dispose();
    },
  );
  test('corruption remains untouched and cannot be overwritten', () async {
    for (final raw in ['{}', '[1]', '["/a","/a"]', '[""]', 'invalid']) {
      final records = Records()..value = raw;
      final store = InspectedFolderStore(records);
      final c = ProjectInspectionController(
        setupStore: consent.ImportSetup(),
        store: store,
        picker: Picker(),
        inspect: (root) async => result(root),
      );
      expect(c.storageError, isNotNull);
      await c.chooseFolder(confirm: consent.approve);
      await c.saveFolder();
      expect(records.value, raw);
      await expectLater(store.save('/project'), throwsFormatException);
      c.dispose();
    }
  });
  test('disposal during save ignores late state publication', () async {
    final records = Records()..pending = Completer<bool>();
    final c = ProjectInspectionController(
      setupStore: consent.ImportSetup(),
      store: InspectedFolderStore(records),
      picker: Picker(),
      inspect: (root) async => result(root),
    );
    await c.chooseFolder(confirm: consent.approve);
    final save = c.saveFolder();
    c.dispose();
    records.pending!.complete(true);
    await save;
    expect(c.savedFolders, isEmpty);
    expect(InspectedFolderStore(records).load(), ['/project']);
  });
}
