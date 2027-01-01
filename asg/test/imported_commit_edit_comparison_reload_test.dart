// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/imported_commit_edit_comparison_controller.dart';
import 'package:asg/services/imported_commit_copy_store.dart';
import 'package:asg/services/imported_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_commit_edit_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_commit_edit_comparison_controller_test.dart'
    show ComparisonHost, comparisonRecords;

void main() {
  const root = '/project';
  for (final edit in [false, true]) {
    final journal = edit ? 'edit' : 'copy';
    test(
      'reload retires the review after peer $journal deletion and repair',
      () async {
        final dir = await Directory.systemTemp.createTemp('original-review-');
        addTearDown(() => dir.delete(recursive: true));
        final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
        addTearDown(db.close);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final writer = await StudioDatabase.migrate(db, prefs);
        for (final entry in (await comparisonRecords()).values.entries) {
          await writer.setString(entry.key, entry.value);
        }
        final viewer = await StudioDatabase.migrate(db, prefs);
        final host = ComparisonHost();
        final owner = ImportedCommitEditComparisonController(
          root: root,
          store: ImportedCommitEditComparisonStore(viewer),
          host: host,
        );
        addTearDown(owner.dispose);
        await owner.load();
        expect(owner.canCompare, true, reason: owner.error);
        final old = owner.request!;
        final key = edit
            ? ImportedCommitEditStore.key(root)
            : ImportedCommitCopyStore.key(root);
        final raw = writer.getString(key)!;
        final row = StoreRef<String, String>('records').record(key);
        await row.delete(db);
        await owner.load();
        expect(owner.error, isNotNull);
        expect(owner.request, isNull);
        expect(owner.canCompare, false);
        expect(viewer.getString(key), isNull);
        await row.put(db, '{');
        await owner.load();
        expect(owner.request, isNull);
        expect(() => viewer.getString(key), throwsFormatException);
        await row.put(db, raw);
        await owner.load();
        expect(owner.canCompare, true, reason: owner.error);
        expect(owner.request!.comparisonId, isNot(old.comparisonId));
        await owner.compare(old);
        expect(host.calls, 0);
      },
    );
  }
}
