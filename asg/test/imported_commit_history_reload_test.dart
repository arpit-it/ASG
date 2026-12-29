// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_commit_proposal_controller.dart';
import 'package:asg/services/imported_commit_proposal_store.dart';
import 'package:asg/services/studio_database.dart';

import 'imported_commit_proposal_record_test.dart' show historicalRecord;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final phase in ['first', 'replace', 'delete', 'repair', 'corrupt']) {
    test('comparison peer change $phase', () async {
      final root = await Directory.systemTemp.createTemp('comparison-peer-');
      addTearDown(() => root.delete(recursive: true));
      final db = await databaseFactoryIo.openDatabase('${root.path}/app.db');
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final writer = await StudioDatabase.migrate(db, prefs);
      final key = ImportedCommitProposalStore.key('/project');
      final raw = historicalRecord().encode();
      final row = StoreRef<String, String>('records').record(key);
      if (phase == 'repair') {
        await row.put(db, 'malformed');
      } else if (phase == 'replace') {
        await writer.setString(
          key,
          historicalRecord(planText: 'Earlier').encode(),
        );
      } else if (phase != 'first') {
        await writer.setString(key, raw);
      }
      final viewer = await StudioDatabase.migrate(db, prefs);
      final c = ImportedCommitProposalController.history(
        root: '/project',
        store: ImportedCommitProposalStore(viewer),
      );
      addTearDown(c.dispose);
      await c.load();
      if (phase == 'delete' || phase == 'corrupt') {
        expect(c.saved?.encode() == raw, isTrue);
      }
      if (phase == 'repair') expect(c.historyError, isNotNull);
      if (phase == 'delete') {
        await row.delete(db);
      } else if (phase == 'corrupt') {
        await row.put(db, 'malformed');
      } else {
        await writer.setString(key, raw);
      }
      final before = await row.get(db);
      await c.load();
      expect(await row.get(db), before);
      expect(c.canSave || c.canPreview, false);
      if (phase == 'corrupt') {
        expect(c.historyError, isNotNull);
        expect(c.saved?.encode() == raw, isTrue);
        return;
      }
      expect(
        c.historyError,
        isNull,
        reason: 'valid peer changes should reload without a history error',
      );
      expect(
        c.saved?.encode() == before,
        true,
        reason: 'display must match peer row',
      );
    });
  }
}
