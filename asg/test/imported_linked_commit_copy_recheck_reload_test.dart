// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_copy_recheck_controller.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_copy_recheck_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_linked_commit_copy_recheck_controller_test.dart'
    show LinkedRecheckHost;
import 'imported_linked_commit_copy_recheck_store_test.dart'
    show linkedRecheckRecords;

void main() {
  const root = '/project';
  test(
    'reload retires the review after peer copy deletion and repair',
    () async {
      final dir = await Directory.systemTemp.createTemp('linked-recheck-');
      addTearDown(() => dir.delete(recursive: true));
      final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final writer = await StudioDatabase.migrate(db, prefs);
      for (final entry in (await linkedRecheckRecords()).values.entries) {
        await writer.setString(entry.key, entry.value);
      }
      final viewer = await StudioDatabase.migrate(db, prefs);
      final host = LinkedRecheckHost();
      final owner = ImportedLinkedCommitCopyRecheckController(
        root: root,
        store: ImportedLinkedCommitCopyRecheckStore(viewer),
        host: host,
      );
      addTearDown(owner.dispose);
      await owner.load();
      expect(owner.canRecheck, true, reason: owner.error);
      final old = owner.request!;
      final key = ImportedLinkedCommitCopyStore.key(root);
      final raw = writer.getString(key)!;
      final row = StoreRef<String, String>('records').record(key);
      await row.delete(db);
      await owner.load();
      expect(owner.error, isNotNull);
      expect(owner.request, isNull);
      expect(owner.canRecheck, false);
      expect(viewer.getString(key), isNull);
      await row.put(db, '{');
      await owner.load();
      expect(owner.request, isNull);
      expect(() => viewer.getString(key), throwsFormatException);
      await row.put(db, raw);
      await owner.load();
      expect(owner.canRecheck, true, reason: owner.error);
      expect(owner.request!.recheckId, isNot(old.recheckId));
      await owner.recheck(old);
      expect(host.calls, 0);
      final loading = owner.load();
      expect(owner.request, isNull);
      owner.dispose();
      await loading;
      expect(owner.request, isNull);
      expect(owner.history, isNull);
      expect(host.calls, 0);
    },
  );
}
