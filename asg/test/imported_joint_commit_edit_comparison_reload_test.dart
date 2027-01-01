// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_joint_commit_edit_comparison_controller.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_joint_commit_edit_store.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_joint_commit_edit_comparison_controller_test.dart' show Host;
import 'imported_joint_commit_edit_comparison_request_test.dart' show intent;
import 'imported_joint_commit_edit_comparison_store_test.dart'
    show Records, ready;

class DelayedJointReview extends Records implements JointReviewStorage {
  final gate = Completer<void>();
  bool? requestedEdit;

  @override
  Future<void> refreshJointReview(String root, {required bool includeEdit}) {
    requestedEdit = includeEdit;
    return gate.future;
  }
}

void main() {
  test('comparison disposal during journal read releases the lease', () async {
    final records = DelayedJointReview();
    final store = ImportedJointCommitEditComparisonStore(records);
    final host = Host();
    final r = intent();
    final owner = ImportedJointCommitEditComparisonController(
      root: r.root,
      selectedAttemptId: r.editAttemptId,
      store: store,
      host: host,
    );
    final loading = owner.load();
    expect(records.requestedEdit, isTrue);
    expect(store.readBusy, isTrue);
    owner.dispose();
    records.gate.complete();
    await loading;
    await owner.cleanupFuture;
    expect(store.readBusy, isFalse);
    expect(owner.request, isNull);
    expect(host.calls, 0);
  });

  for (final original in [false, true]) {
    test(
      'joint comparison reload agrees with fresh session after peer save, original=$original',
      () async {
        final dir = await Directory.systemTemp.createTemp('joint-compare-');
        addTearDown(() => dir.delete(recursive: true));
        final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
        addTearDown(db.close);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final writer = await StudioDatabase.migrate(db, prefs);
        final r = intent();
        final fixture = ready();
        final key = original
            ? ImportedJointCommitCopyStore.key(r.root)
            : ImportedJointCommitEditStore.key(r.root);
        final saved = fixture.values.remove(key)!;
        for (final entry in fixture.values.entries) {
          await writer.setString(entry.key, entry.value);
        }
        final host = Host();
        Future<ImportedJointCommitEditComparisonController> open() async {
          final owner = ImportedJointCommitEditComparisonController(
            root: r.root,
            selectedAttemptId: r.editAttemptId,
            store: ImportedJointCommitEditComparisonStore(
              await StudioDatabase.migrate(db, prefs),
            ),
            host: host,
            comparisonId: () => r.comparisonId,
          );
          addTearDown(owner.dispose);
          await owner.load();
          return owner;
        }

        final owner = await open();
        expect(owner.canCompare, isFalse);
        await writer.setString(key, saved);
        final control = await open();
        expect(control.canCompare, isTrue, reason: control.error);
        await owner.load();
        expect(owner.canCompare, isTrue, reason: owner.error);
        final row = StoreRef<String, String>('records').record(key);
        await row.put(db, '{');
        await owner.load();
        expect(owner.canCompare, isFalse);
        expect(owner.request, isNull);
        expect(await row.get(db), '{');
        await writer.setString(key, saved);
        await owner.load();
        expect(owner.canCompare, isTrue);
        await row.delete(db);
        await owner.load();
        expect(owner.canCompare, isFalse);
        expect(owner.request, isNull);
        expect(host.calls, 0);
      },
    );
  }
}
