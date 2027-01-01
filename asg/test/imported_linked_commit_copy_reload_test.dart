// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_copy_controller.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_copy_controller_test.dart'
    show CopyHost, copyRecords;
import 'imported_linked_commit_copy_request_test.dart' show linkedCopyIntent;
import 'imported_linked_commit_proposal_record_test.dart'
    show linkedPreviewRecord;
import 'saved_dart_observation_native_test.dart' show nativeRows;

void main() {
  const root = '/project';
  late StudioDatabase writer, reader;
  late CopyHost host;
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('linked-copy-reload-');
    addTearDown(() => dir.delete(recursive: true));
    final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    writer = await StudioDatabase.migrate(db, prefs);
    for (final entry in (await copyRecords()).values.entries) {
      await writer.setString(entry.key, entry.value);
    }
    reader = await StudioDatabase.migrate(db, prefs);
    host = CopyHost();
  });

  test(
    'reload sees a peer pending copy and acknowledgement without replay',
    () async {
      final owner = ImportedLinkedCommitCopyController(
        root: root,
        store: ImportedLinkedCommitCopyStore(reader),
        host: host,
      );
      addTearDown(owner.dispose);
      await owner.load();
      expect(owner.error, isNull);
      expect(owner.history!.latest, isNull);
      final key = ImportedLinkedCommitCopyStore.key(root);
      final now = DateTime.utc(2026, 12, 31);
      final pending = ImportedLinkedCommitCopyRecord.empty(root)
          .begin(linkedCopyIntent(), now);
      await writer.setString(key, pending.recordJson);
      await owner.load();
      expect(owner.error, isNull);
      expect(owner.history!.recordJson, pending.recordJson);
      expect(owner.canAcknowledge, true);
      final acknowledged = pending.acknowledge(now);
      await writer.setString(key, acknowledged.recordJson);
      await owner.load();
      expect(owner.history!.recordJson, acknowledged.recordJson);
      expect(owner.canAcknowledge, false);
      expect(host.calls, 0);
    },
  );

  test(
    'reload refuses to retarget a selected comparison after replacement',
    () async {
      final store = ImportedLinkedCommitCopyStore(reader);
      final inspection = planningInspection();
      final selected = store.read(inspection).saved;
      final owner = ImportedLinkedCommitCopyController(
        root: root,
        store: store,
        host: host,
        inspection: inspection,
        expectedHistoryDigest: selected.digest,
      );
      addTearDown(owner.dispose);
      await owner.load();
      expect(owner.canReview, true, reason: owner.error);
      final replacement = linkedPreviewRecord();
      final key = ImportedLinkedCommitProposalStore.key(root);
      await writer.setString(key, replacement.encode());
      await owner.load();
      expect(owner.error, isNotNull);
      expect(owner.canReview, false);
      expect(owner.currentProposal, isNull);
      expect(reader.getString(key), replacement.encode());
      await writer.setString(key, selected.encode());
      await owner.load();
      expect(owner.canReview, true);
      expect(owner.draft, isNull);
      expect(host.calls, 0);
    },
  );

  test(
    'copy review sees a repaired original without renewing consent',
    () async {
      final store = ImportedLinkedCommitCopyStore(reader);
      final inspection = planningInspection();
      final selected = store.read(inspection).saved;
      final owner = ImportedLinkedCommitCopyController(
        root: root,
        store: store,
        host: host,
        inspection: inspection,
        expectedHistoryDigest: selected.digest,
      );
      addTearDown(owner.dispose);
      await owner.load();
      await owner.review('/copies');
      expect(owner.canPrepare, isTrue, reason: owner.error);
      final old = owner.draft!;
      final db = writer.database;
      final initial = await nativeRows(db);
      final key = ImportedLinkedCommitSourceStore.key(root);
      await StoreRef<String, String>('records').record(key).delete(db);
      // The source screen in this session already saw the missing original.
      await ImportedLinkedCommitSourceStore(reader).refresh(root);
      await owner.load();
      expect(owner.canReview, isFalse);
      expect(owner.canPrepare, isFalse);
      expect(owner.currentProposal, isNull);
      expect(await nativeRows(db), Map.of(initial)..remove(key));

      await writer.setString(key, initial[key]!);
      final history = ImportedLinkedCommitCopyController(
        root: root,
        store: store,
        host: CopyHost(),
      );
      addTearDown(history.dispose);
      await history.load();
      expect(history.error, isNull);
      expect(history.canReview, isFalse);
      expect(reader.getString(key), isNull);

      await owner.load();
      expect(owner.canReview, isTrue, reason: owner.error);
      expect(owner.canPrepare, isFalse);
      await owner.review('/copies');
      expect(owner.canPrepare, isTrue, reason: owner.error);
      expect(owner.draft!.attemptId, isNot(old.attemptId));
      await owner.prepare(old);
      expect(host.calls, 0);
      expect(await nativeRows(db), initial);
    },
  );

  for (final revokePlan in [true, false]) {
    test('a peer ${revokePlan ? "Plan withdrawal" : "comparison replacement"} '
        'retires copy consent before dispatch', () async {
      final store = ImportedLinkedCommitCopyStore(reader);
      final inspection = planningInspection();
      final selected = store.read(inspection).saved;
      final owner = ImportedLinkedCommitCopyController(
        root: root,
        store: store,
        host: host,
        inspection: inspection,
        expectedHistoryDigest: selected.digest,
      );
      addTearDown(() async {
        owner.dispose();
        await owner.cleanupFuture;
      });
      await owner.load();
      await owner.review('/copies');
      expect(owner.canPrepare, isTrue, reason: owner.error);
      final reviewed = owner.draft!;
      final historyKey = ImportedLinkedCommitCopyStore.key(root);
      final key = revokePlan
          ? ImportedPlanStore.key(root)
          : ImportedLinkedCommitProposalStore.key(root);
      final before = writer.getString(key)!;
      final changed = revokePlan
          ? jsonEncode({...selected.plan.toJson(), 'approved': false})
          : linkedPreviewRecord().encode();
      // The confirmation still sees the old cache. The database must
      // refuse the write even before this window explicitly reloads.
      await writer.setString(key, changed);
      expect(reader.getString(key), before);
      await owner.prepare(reviewed);
      expect(owner.error, isNotNull);
      expect(host.calls, 0);
      expect(writer.getString(key), changed);
      final row = StoreRef<String, String>('records').record(historyKey);
      expect(await row.get(writer.database), isNull);
      await owner.load();
      expect(owner.canReview, isFalse);
      expect(owner.currentProposal, isNull);
      await writer.setString(key, before);
      await owner.load();
      expect(owner.canReview, isTrue, reason: owner.error);
      expect(owner.canPrepare, isFalse);
      await owner.review('/copies');
      final fresh = owner.draft!;
      expect(fresh.historyDigest, selected.digest);
      expect(fresh.attemptId, isNot(reviewed.attemptId));
      await owner.prepare(reviewed);
      expect(host.calls, 0);
      expect(await row.get(writer.database), isNull);
      await owner.prepare(fresh);
      expect(owner.error, isNull);
      expect(host.calls, 1);
      expect(owner.history!.lastPrepared!.request.digest, fresh.digest);
      expect(await row.get(writer.database), owner.history!.recordJson);
      expect(writer.getString(key), before);
    });
  }

  test(
    'corrupt plan blocks review until repaired without discarding history',
    () async {
      final store = ImportedLinkedCommitCopyStore(reader);
      final owner = ImportedLinkedCommitCopyController(
        root: root,
        store: store,
        host: host,
        inspection: planningInspection(),
      );
      addTearDown(owner.dispose);
      await owner.load();
      expect(owner.canReview, true);
      final key = ImportedPlanStore.key(root);
      final original = writer.getString(key)!;
      final row = StoreRef<String, String>('records').record(key);
      await row.put(writer.database, '{');
      await owner.load();
      expect(owner.canReview, false);
      expect(owner.currentProposal, isNull);
      expect(owner.history, isNotNull);
      expect(() => reader.getString(key), throwsFormatException);
      await row.put(writer.database, original);
      await owner.load();
      expect(owner.canReview, true);
      expect(host.calls, 0);
    },
  );

  test(
    'disposing during refresh releases the read lease without publishing',
    () async {
      final store = ImportedLinkedCommitCopyStore(reader);
      final owner = ImportedLinkedCommitCopyController(
        root: root,
        store: store,
        host: host,
        inspection: planningInspection(),
      );
      final loading = owner.load();
      expect(store.readBusy, true);
      owner.dispose();
      await loading;
      await owner.cleanupFuture;
      expect(owner.currentProposal, isNull);
      expect(store.readBusy, false);
      expect(host.calls, 0);
    },
  );
}
