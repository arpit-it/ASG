// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/imported_joint_commit_edit_comparison_controller.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_joint_commit_edit_comparison_controller_test.dart' show Host;
import 'imported_joint_commit_edit_comparison_store_test.dart' show ready;
import 'imported_joint_commit_edit_comparison_request_test.dart' show intent;

void main() {
  for (final changed in [false, true]) {
    test(
      'SDK handoff rechecks the reopened database with changed folders = $changed',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final dir = await Directory.systemTemp.createTemp('asg-sdk-handoff-');
        final file = '${dir.path}/records.db';
        var db = await databaseFactoryIo.openDatabase(file);
        final rows = StoreRef<String, String>('records');
        Future<Map<String, String>> snapshot() async => {
          for (final row in await rows.find(db)) row.key: row.value,
        };
        addTearDown(() async {
          await db.close();
          await dir.delete(recursive: true);
        });
        final seed = await StudioDatabase.migrate(db, prefs);
        for (final entry in ready().values.entries) {
          await seed.setString(entry.key, entry.value);
        }
        await db.close();
        db = await databaseFactoryIo.openDatabase(file);
        final current = await StudioDatabase.migrate(db, prefs);
        final other = await StudioDatabase.migrate(db, prefs);
        final r = intent(), host = Host();
        final store = ImportedJointCommitEditComparisonStore(current);
        final owner = ImportedJointCommitEditComparisonController(
          root: r.root,
          selectedAttemptId: r.editAttemptId,
          store: store,
          host: host,
          comparisonId: () => r.comparisonId,
        );
        addTearDown(() async {
          if (!owner.isDisposed) owner.dispose();
          await owner.cleanupFuture;
        });
        await owner.load();
        await owner.compare(owner.request!);
        final request = owner.resultRequest!, observation = owner.result!;
        if (changed) {
          await other.setString(InspectedFolderStore.key, '[]');
          expect(current.getString(InspectedFolderStore.key), isNot('[]'));
        }
        // The synchronous store still has the snapshot read before the dialog.
        expect(owner.resultCurrent, isTrue);
        final before = await snapshot();
        final admitted = await owner.verifySdkHandoff(request, observation);
        expect(admitted, !changed);
        expect(owner.resultCurrent, !changed);
        expect(owner.result, same(observation));
        expect(store.readBusy, isFalse);
        expect(host.calls, 1);
        expect(await snapshot(), before);
        owner.dispose();
        await owner.cleanupFuture;
        await db.close();
        db = await databaseFactoryIo.openDatabase(file);
        await StudioDatabase.migrate(db, prefs);
        expect(await snapshot(), before);
      },
    );
  }
}
