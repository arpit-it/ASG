// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_joint_commit_edit_controller.dart';
import 'package:asg/models/imported_joint_commit_edit_record.dart';
import 'package:asg/services/imported_joint_commit_edit_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_joint_commit_edit_store_test.dart' show JointEditHost;
import 'imported_joint_commit_edit_wire_test.dart' show jointEditRequest;

import 'imported_joint_commit_copy_recheck_controller_test.dart'
    show JointRecheckHost;

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;

class _DelayedRecords extends ProposalRecords
    implements JointEditHistoryStorage {
  final refresh = Completer<void>();

  @override
  Future<void> refreshJointEditHistory(String root) => refresh.future;
}

void main() {
  test(
    'disposal during joint reload releases the lease without publishing',
    () async {
      final records = _DelayedRecords();
      final store = ImportedJointCommitEditStore(records);
      final host = JointEditHost();
      final owner = ImportedJointCommitEditController(
        root: jointEditRequest().root,
        host: host,
        reader: JointRecheckHost(),
        store: store,
      );
      final loading = owner.load();
      expect(store.readBusy, isTrue);
      owner.dispose();
      records.refresh.complete();
      await loading;
      await owner.cleanupFuture;
      expect(owner.history, isNull);
      expect(store.readBusy, isFalse);
      expect(host.calls, 0);
    },
  );

  test('joint edit reload follows peer recovery without replay', () async {
    final dir = await Directory.systemTemp.createTemp('joint-edit-reload-');
    addTearDown(() => dir.delete(recursive: true));
    final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final writer = await StudioDatabase.migrate(db, prefs);
    final reader = await StudioDatabase.migrate(db, prefs);
    final request = jointEditRequest();
    final root = request.root;
    final host = JointEditHost();
    final recheck = JointRecheckHost();
    final owner = ImportedJointCommitEditController(
      root: root,
      host: host,
      reader: recheck,
      store: ImportedJointCommitEditStore(reader),
    );
    addTearDown(owner.dispose);
    await owner.load();
    expect(owner.error, isNull);
    expect(owner.canAcknowledge, isFalse);
    final key = ImportedJointCommitEditStore.key(root);
    final now = DateTime.utc(2026, 12, 31);
    final pending = ImportedJointCommitEditRecord.empty(root)
        .begin(request, now);
    await writer.setString(key, pending.recordJson);
    await owner.load();
    expect(owner.error, isNull);
    expect(owner.canAcknowledge, isTrue);
    final row = StoreRef<String, String>('records').record(key);
    await row.put(db, '{');
    await owner.load();
    expect(owner.error, isNotNull);
    expect(owner.canAcknowledge, isFalse);
    expect(await row.get(db), '{');

    final acknowledged = pending.acknowledge(now);
    await writer.setString(key, acknowledged.recordJson);
    await owner.load();
    expect(owner.error, isNull);
    expect(owner.history!.recordJson, acknowledged.recordJson);
    expect(owner.canAcknowledge, isFalse);
    await row.delete(db);
    await owner.load();
    expect(owner.error, isNull);
    expect(
      owner.history!.recordJson,
      ImportedJointCommitEditRecord.empty(root).recordJson,
    );
    expect(host.calls, 0);
    expect(recheck.calls, 0);
  });
}
