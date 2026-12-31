// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/services/imported_linked_commit_copy_store.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_edit_store_test.dart' show readyOriginalCopy;

import 'package:asg/controllers/imported_linked_commit_edit_controller.dart';
import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_linked_commit_copy_recheck_controller_test.dart'
    show LinkedRecheckHost;
import 'imported_linked_commit_edit_controller_test.dart' show LinkedEditHost;
import 'imported_linked_commit_edit_request_test.dart'
    show editBasis, editRequest;

void main() {
  for (final acknowledge in [false, true]) {
    final change = acknowledge ? 'acknowledgement' : 'pending edit';
    test(
      'linked edit history reload sees peer $change without replay',
      () async {
        const root = '/project';
        final dir = await Directory.systemTemp.createTemp(
          'linked-edit-reload-',
        );
        addTearDown(() => dir.delete(recursive: true));
        final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
        addTearDown(db.close);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final writer = await StudioDatabase.migrate(db, prefs);
        final key = ImportedLinkedCommitEditStore.key(root);
        final at = DateTime.utc(2026, 12, 31);
        final pending = ImportedLinkedCommitEditRecord.empty(root)
            .begin(editRequest(editBasis()), at);
        if (acknowledge) await writer.setString(key, pending.recordJson);
        final viewer = await StudioDatabase.migrate(db, prefs);
        final reader = LinkedRecheckHost();
        final host = LinkedEditHost();
        final owner = ImportedLinkedCommitEditController(
          root: root,
          store: ImportedLinkedCommitEditStore(viewer),
          reader: reader,
          host: host,
        );
        addTearDown(owner.dispose);
        await owner.load();
        expect(owner.error, isNull);
        expect(owner.canAcknowledge, acknowledge);
        final updated = acknowledge ? pending.acknowledge(at) : pending;
        await writer.setString(key, updated.recordJson);
        await owner.load();
        expect(host.calls, 0);
        expect(reader.calls, 0);
        expect(owner.error, isNull);
        expect(owner.history!.recordJson, updated.recordJson);
        expect(owner.canAcknowledge, !acknowledge);
        expect(owner.canPrepare, false);
      },
    );
  }

  test(
    'changed baseline clears edit selection and repair needs a new review',
    () async {
      const root = '/project';
      final dir = await Directory.systemTemp.createTemp('linked-edit-inputs-');
      addTearDown(() => dir.delete(recursive: true));
      final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final writer = await StudioDatabase.migrate(db, prefs);
      final fixture = await readyOriginalCopy();
      for (final entry in fixture.records.values.entries) {
        await writer.setString(entry.key, entry.value);
      }
      final viewer = await StudioDatabase.migrate(db, prefs);
      final reader = LinkedRecheckHost();
      final host = LinkedEditHost();
      final baseline = ImportedLinkedCommitCopyStore(viewer)
          .history(root)
          .record;
      final owner = ImportedLinkedCommitEditController(
        root: root,
        store: ImportedLinkedCommitEditStore(viewer),
        inspection: planningInspection(),
        expectedCopyDigest: baseline.digest,
        reader: reader,
        host: host,
      );
      addTearDown(owner.dispose);
      await owner.load();
      expect(owner.canReview, true, reason: owner.error);
      final key = ImportedLinkedCommitCopyStore.key(root);
      await StoreRef<String, String>('records').record(key).delete(db);
      await owner.load();
      expect(owner.error, isNotNull);
      expect(owner.readReview, isNull);
      expect(owner.canReview, false);
      await writer.setString(key, baseline.recordJson);
      await owner.load();
      expect(owner.canReview, true);
      expect(owner.canPrepare, false);
      expect(host.calls, 0);
      expect(reader.calls, 0);
    },
  );
}
