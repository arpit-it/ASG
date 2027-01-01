// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_edit_comparison_controller.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_linked_commit_edit_comparison_controller_test.dart'
    show Host, observed;
import 'imported_linked_commit_edit_comparison_request_test.dart' show intent;
import 'imported_linked_commit_edit_comparison_store_test.dart' show ready;

void main() {
  final selection = intent();
  final root = selection.root;
  final baselineKey = ImportedLinkedCommitCopyStore.key(root);
  final editKey = ImportedLinkedCommitEditStore.key(root);
  final rows = StoreRef<String, String>('records');
  late String path;
  late Database db;
  late SharedPreferences prefs;
  late StudioDatabase writer;
  late Map<String, String> originals;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('linked-compare-reload-');
    addTearDown(() => dir.delete(recursive: true));
    path = '${dir.path}/app.db';
    db = await databaseFactoryIo.openDatabase(path);
    addTearDown(() => db.close());
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    writer = await StudioDatabase.migrate(db, prefs);
    originals = ready().values;
    for (final entry in originals.entries) {
      await writer.setString(entry.key, entry.value);
    }
  });

  Future<ImportedLinkedCommitEditComparisonController> open(Host host) async {
    final viewer = await StudioDatabase.migrate(db, prefs);
    final owner = ImportedLinkedCommitEditComparisonController(
      root: root,
      selectedAttemptId: selection.editAttemptId,
      expectedEditHistoryDigest: selection.editHistoryDigest,
      store: ImportedLinkedCommitEditComparisonStore(viewer),
      host: host,
    );
    addTearDown(() async {
      owner.dispose();
      await owner.cleanupFuture;
    });
    await owner.load();
    return owner;
  }

  test('linked comparison reload forgets a deleted edit and sees peer repair without dispatch', () async {
    final host = Host();
    final active = await open(host);
    expect(active.canCompare, true, reason: active.error);
    await rows.record(editKey).delete(db);
    await active.load();
    expect(active.request, isNull);
    expect(active.canCompare, false);
    expect(active.error, isNotNull);
    final reopened = await open(host);
    expect(reopened.request, isNull);
    await writer.setString(editKey, originals[editKey]!);
    for (final owner in [active, reopened]) {
      await owner.load();
      expect(host.calls, 0);
      expect(
        owner.error,
        isNull,
        reason: identical(owner, active)
            ? 'existing session'
            : 'session opened during deletion',
      );
      expect(owner.request!.editHistoryDigest, selection.editHistoryDigest);
      expect(owner.canCompare, true);
    }
    expect(host.calls, 0);
  });

  test(
    'Stop reload during peer restoration cannot revive stale approval',
    () async {
      final host = Host();
      final owner = await open(host);
      final old = owner.request!;
      await rows.record(editKey).delete(db);
      await owner.load();
      expect(owner.canCompare, isFalse);
      await writer.setString(editKey, originals[editKey]!);
      final loading = owner.load();
      expect(owner.canStop, isTrue);
      await owner.stop();
      await loading;
      expect(owner.request, isNull);
      expect(owner.canCompare, isFalse);
      expect(owner.store.readBusy, isFalse);
      expect(owner.error, contains('stopped'));
      expect(await rows.record(editKey).get(db), originals[editKey]);
      await owner.load();
      expect(owner.request!.comparisonId, isNot(old.comparisonId));
      expect(owner.canCompare, isTrue);
      expect((host.calls, host.cancels), (0, 0));
    },
  );

  for (final (label, key, empty) in [
    (
      'baseline',
      baselineKey,
      ImportedLinkedCommitCopyRecord.empty(root).recordJson,
    ),
    (
      'proposed',
      editKey,
      ImportedLinkedCommitEditRecord.empty(root).recordJson,
    ),
  ]) {
    final other = key == baselineKey ? editKey : baselineKey;
    for (final change in ['deletes', 'replaces']) {
      for (final timing in ['before', 'during']) {
        test('peer $change $label receipt $timing comparison', () async {
          final host = Host();
          final active = await open(host);
          await active.compare(active.request!);
          expect(active.resultCurrent, isTrue, reason: active.error);
          final lastGood = active.result!;
          await active.load();
          final reviewed = active.request!;
          final row = rows.record(key);

          Future<void> changeReceipt() async {
            if (change == 'deletes') {
              await row.delete(db);
            } else {
              await writer.setString(key, empty);
            }
          }

          // The viewer still has its old cached records. Both transaction
          // checks must consult the database even if the host reports success.
          if (timing == 'during') {
            host.action = (request) async {
              await changeReceipt();
              return observed(request);
            };
          } else {
            await changeReceipt();
          }
          await active.compare(reviewed);
          final calls = timing == 'during' ? 2 : 1;
          expect(host.calls, calls);
          expect(active.error, isNotNull);
          expect(active.canCompare, isFalse);
          expect(active.resultCurrent, isFalse);
          expect(active.result, same(lastGood));
          expect(active.lastObserved, same(lastGood));
          expect(await row.get(db), change == 'deletes' ? null : empty);
          expect(await rows.record(other).get(db), originals[other]);

          await writer.setString(key, originals[key]!);
          host.action = null;
          await active.load();
          expect(active.canCompare, isTrue, reason: active.error);
          final fresh = active.request!;
          expect(fresh.comparisonId, isNot(reviewed.comparisonId));
          await active.compare(reviewed);
          expect(host.calls, calls);
          expect(active.resultCurrent, isFalse);
          await active.compare(fresh);
          expect(host.calls, calls + 1);
          expect(active.resultCurrent, isTrue, reason: active.error);

          active.dispose();
          await active.cleanupFuture;
          await db.close();
          db = await databaseFactoryIo.openDatabase(path);
          final nextHost = Host();
          final reopened = await open(nextHost);
          expect(reopened.canCompare, isTrue, reason: reopened.error);
          expect(reopened.request!.comparisonId, isNot(fresh.comparisonId));
          expect(reopened.result, isNull);
          expect(reopened.resultCurrent, isFalse);
          expect(nextHost.calls, 0);
          for (final receipt in [baselineKey, editKey]) {
            expect(await rows.record(receipt).get(db), originals[receipt]);
          }
        });
      }
    }
  }
}
