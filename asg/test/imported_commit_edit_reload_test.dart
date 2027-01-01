// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/imported_commit_edit_controller.dart';
import 'package:asg/models/imported_commit_edit_record.dart';
import 'package:asg/services/imported_commit_edit_store.dart';
import 'package:asg/services/imported_commit_copy_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_plan_test.dart' show finding;
import 'imported_commit_edit_controller_test.dart' show EditHost, editRecords;
import 'imported_commit_edit_observation_test.dart' show sampleEditRequest;
import 'imported_commit_copy_recheck_controller_test.dart' show RecheckHost;

import 'package:asg/models/imported_commit_copy_record.dart';

void main() {
  const root = '/project';
  late StudioDatabase writer, reader;
  late EditHost host;
  late RecheckHost checker;
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('original-copy-reload-');
    addTearDown(() => dir.delete(recursive: true));
    final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    writer = await StudioDatabase.migrate(db, prefs);
    for (final entry in (await editRecords()).values.entries) {
      await writer.setString(entry.key, entry.value);
    }
    reader = await StudioDatabase.migrate(db, prefs);
    host = EditHost();
    checker = RecheckHost();
  });

  test(
    'reload sees a peer pending edit and acknowledgement without replay',
    () async {
      final owner = ImportedCommitEditController(
        root: root,
        store: ImportedCommitEditStore(reader),
        host: host,
        reader: checker,
      );
      addTearDown(owner.dispose);
      await owner.load();
      expect(owner.error, isNull);
      expect(owner.history!.latest, isNull);
      final key = ImportedCommitEditStore.key(root);
      final now = DateTime.utc(2026, 12, 31);
      final pending = ImportedCommitEditRecord.empty(root)
          .begin(sampleEditRequest(), now);
      await writer.setString(key, pending.recordJson);
      await owner.load();
      expect(owner.error, isNull);
      expect(owner.history!.recordJson, pending.recordJson);
      expect(owner.canAcknowledge, true);
      final acknowledged = pending.acknowledge(now);
      await writer.setString(key, acknowledged.recordJson);
      await owner.load();
      expect(owner.history!.recordJson, acknowledged.recordJson);
      expect(owner.canAcknowledge, false);
      expect(host.calls, 0);
      expect(checker.calls, 0);
    },
  );

  test(
    'reload refuses to retarget a selected copy after replacement',
    () async {
      final store = ImportedCommitEditStore(reader);
      final inspection = finding();
      final selected = store.read(inspection).copyHistory;
      final owner = ImportedCommitEditController(
        root: root,
        store: store,
        host: host,
        reader: checker,
        inspection: inspection,
        expectedCopyDigest: selected.digest,
      );
      addTearDown(owner.dispose);
      await owner.load();
      expect(owner.canReview, true, reason: owner.error);
      final replacement = ImportedCommitCopyRecord.empty(root);
      final key = ImportedCommitCopyStore.key(root);
      await writer.setString(key, replacement.recordJson);
      await owner.load();
      expect(owner.error, isNotNull);
      expect(owner.canReview, false);
      expect(owner.currentProposal, isNull);
      expect(reader.getString(key), replacement.recordJson);
      await writer.setString(key, selected.recordJson);
      await owner.load();
      expect(owner.canReview, true);
      expect(owner.draft, isNull);
      expect(host.calls, 0);
      expect(checker.calls, 0);
    },
  );
  test(
    'corrupt plan blocks review until repaired without discarding history',
    () async {
      final store = ImportedCommitEditStore(reader);
      final owner = ImportedCommitEditController(
        root: root,
        store: store,
        host: host,
        reader: checker,
        inspection: finding(),
      );
      addTearDown(owner.dispose);
      await owner.load();
      expect(owner.canReview, true);
      final key = ImportedPlanStore.key(root);
      final original = writer.getString(key)!;
      final row = StoreRef<String, String>('records').record(key);
      await row.put(writer.database, '{');
      await owner.load();
      expect(owner.canReview, false);
      expect(owner.currentProposal, isNull);
      expect(owner.history, isNotNull);
      expect(() => reader.getString(key), throwsFormatException);
      await row.put(writer.database, original);
      await owner.load();
      expect(owner.canReview, true);
      expect(host.calls, 0);
      expect(checker.calls, 0);
    },
  );

  test('disposing during refresh never publishes a selection', () async {
    final store = ImportedCommitEditStore(reader);
    final owner = ImportedCommitEditController(
      root: root,
      store: store,
      host: host,
      reader: checker,
      inspection: finding(),
    );
    final loading = owner.load();
    expect(owner.busy, true);
    owner.dispose();
    await loading;
    await owner.cleanupFuture;
    expect(owner.currentProposal, isNull);
    expect(store.readBusy, false);
    expect(host.calls, 0);
    expect(checker.calls, 0);
  });
}
