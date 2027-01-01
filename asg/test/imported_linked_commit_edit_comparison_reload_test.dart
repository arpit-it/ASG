// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_edit_comparison_controller.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_linked_commit_edit_comparison_controller_test.dart' show Host;
import 'imported_linked_commit_edit_comparison_request_test.dart' show intent;
import 'imported_linked_commit_edit_comparison_store_test.dart' show ready;

void main() {
  test('linked comparison reload forgets a deleted edit and sees peer repair without dispatch', () async {
    final dir = await Directory.systemTemp.createTemp('linked-compare-reload-');
    addTearDown(() => dir.delete(recursive: true));
    final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final writer = await StudioDatabase.migrate(db, prefs);
    for (final e in ready().values.entries) {
      await writer.setString(e.key, e.value);
    }
    final r = intent();
    final key = ImportedLinkedCommitEditStore.key(r.root);
    final original = writer.getString(key)!;
    final host = Host();
    Future<ImportedLinkedCommitEditComparisonController> open() async {
      final viewer = await StudioDatabase.migrate(db, prefs);
      final owner = ImportedLinkedCommitEditComparisonController(
        root: r.root,
        selectedAttemptId: r.editAttemptId,
        expectedEditHistoryDigest: r.editHistoryDigest,
        store: ImportedLinkedCommitEditComparisonStore(viewer),
        host: host,
      );
      addTearDown(owner.dispose);
      await owner.load();
      return owner;
    }

    final active = await open();
    expect(active.canCompare, true, reason: active.error);
    await StoreRef<String, String>('records').record(key).delete(db);
    await active.load();
    expect(active.request, isNull);
    expect(active.canCompare, false);
    expect(active.error, isNotNull);
    final reopened = await open();
    expect(reopened.request, isNull);
    await writer.setString(key, original);
    for (final owner in [active, reopened]) {
      await owner.load();
      expect(host.calls, 0);
      expect(
        owner.error,
        isNull,
        reason: identical(owner, active)
            ? "existing session"
            : "session opened during deletion",
      );
      expect(owner.request!.editHistoryDigest, r.editHistoryDigest);
      expect(owner.canCompare, true);
    }
    expect(host.calls, 0);
  });
}
