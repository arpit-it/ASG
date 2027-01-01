// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_joint_commit_copy_controller.dart';
import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_joint_commit_copy_store_test.dart' show JointCopyHost;
import 'imported_joint_commit_copy_wire_test.dart' show jointCopyRequest;

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;

class _DelayedRecords extends ProposalRecords
    implements JointCopyHistoryStorage {
  final refresh = Completer<void>();

  @override
  Future<void> refreshJointCopyHistory(String root) => refresh.future;
}

void main() {
  test(
    'disposal during joint reload releases the lease without publishing',
    () async {
      final records = _DelayedRecords();
      final store = ImportedJointCommitCopyStore(records);
      final host = JointCopyHost();
      final owner = ImportedJointCommitCopyController(
        root: jointCopyRequest().root,
        host: host,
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

  test('joint copy reload follows peer recovery without replay', () async {
    final dir = await Directory.systemTemp.createTemp('joint-copy-reload-');
    addTearDown(() => dir.delete(recursive: true));
    final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final writer = await StudioDatabase.migrate(db, prefs);
    final reader = await StudioDatabase.migrate(db, prefs);
    final request = jointCopyRequest();
    final root = request.root;
    final host = JointCopyHost();
    final owner = ImportedJointCommitCopyController(
      root: root,
      host: host,
      store: ImportedJointCommitCopyStore(reader),
    );
    addTearDown(owner.dispose);
    await owner.load();
    expect(owner.error, isNull);
    expect(owner.canAcknowledge, isFalse);
    final key = ImportedJointCommitCopyStore.key(root);
    final now = DateTime.utc(2026, 12, 31);
    final pending = ImportedJointCommitCopyRecord.empty(root)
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
      ImportedJointCommitCopyRecord.empty(root).recordJson,
    );
    expect(host.calls, 0);
  });
}
