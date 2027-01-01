// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/imported_joint_commit_copy_recheck_controller.dart';
import 'package:asg/services/imported_joint_commit_copy_recheck_store.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_joint_commit_copy_recheck_controller_test.dart'
    show JointRecheckHost;
import 'imported_joint_commit_copy_recheck_store_test.dart'
    show jointRecheckRecords;

import 'imported_joint_commit_edit_comparison_reload_test.dart'
    show DelayedJointReview;

void main() {
  test('recheck disposal during copy refresh releases the lease', () async {
    final records = DelayedJointReview();
    final store = ImportedJointCommitCopyRecheckStore(records);
    final host = JointRecheckHost();
    final owner = ImportedJointCommitCopyRecheckController(
      root: '/project',
      store: store,
      host: host,
    );
    final loading = owner.load();
    expect(records.requestedEdit, isFalse);
    expect(store.readBusy, isTrue);
    owner.dispose();
    records.gate.complete();
    await loading;
    await owner.cleanupFuture;
    expect(store.readBusy, isFalse);
    expect(owner.history, isNull);
    expect(host.calls, 0);
  });

  test(
    'joint recheck reload sees peer save and deletion without dispatch',
    () async {
      final dir = await Directory.systemTemp.createTemp('joint-read-reload-');
      addTearDown(() => dir.delete(recursive: true));
      final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final writer = await StudioDatabase.migrate(db, prefs);
      final fixture = await jointRecheckRecords();
      const root = '/project';
      final key = ImportedJointCommitCopyStore.key(root);
      final prepared = fixture.values.remove(key)!;
      for (final entry in fixture.values.entries) {
        await writer.setString(entry.key, entry.value);
      }
      final reader = await StudioDatabase.migrate(db, prefs);
      final host = JointRecheckHost();
      final owner = ImportedJointCommitCopyRecheckController(
        root: root,
        store: ImportedJointCommitCopyRecheckStore(reader),
        host: host,
      );
      addTearDown(owner.dispose);
      await owner.load();
      expect(owner.canRecheck, isFalse);
      await writer.setString(key, prepared);
      final reopened = await StudioDatabase.migrate(db, prefs);
      expect(reopened.getString(key), prepared);
      final control = ImportedJointCommitCopyRecheckController(
        root: root,
        store: ImportedJointCommitCopyRecheckStore(reopened),
        host: host,
      );
      addTearDown(control.dispose);
      await control.load();
      expect(control.error, isNull, reason: 'fresh session');
      expect(control.canRecheck, isTrue, reason: 'fresh session');
      await owner.load();
      expect(owner.error, isNull, reason: 'already-open session');
      expect(owner.canRecheck, isTrue);
      expect(owner.history!.recordJson, prepared);
      await StoreRef<String, String>('records').record(key).delete(db);
      await owner.load();
      expect(owner.canRecheck, isFalse);
      expect(owner.history?.lastPrepared, isNull);
      expect(host.calls, 0);
    },
  );
}
