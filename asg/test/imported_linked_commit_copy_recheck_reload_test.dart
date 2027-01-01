// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_linked_commit_copy_recheck_controller.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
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
  final key = ImportedLinkedCommitCopyStore.key(root);
  final row = StoreRef<String, String>('records').record(key);
  late Database db;
  late StudioDatabase viewer;
  late LinkedRecheckHost host;
  late ImportedLinkedCommitCopyRecheckController owner;
  late String raw;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('linked-recheck-');
    addTearDown(() => dir.delete(recursive: true));
    db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final writer = await StudioDatabase.migrate(db, prefs);
    for (final entry in (await linkedRecheckRecords()).values.entries) {
      await writer.setString(entry.key, entry.value);
    }
    viewer = await StudioDatabase.migrate(db, prefs);
    host = LinkedRecheckHost();
    owner = ImportedLinkedCommitCopyRecheckController(
      root: root,
      store: ImportedLinkedCommitCopyRecheckStore(viewer),
      host: host,
    );
    addTearDown(owner.dispose);
    await owner.load();
    expect(owner.canRecheck, true, reason: owner.error);
    raw = writer.getString(key)!;
  });

  test(
    'reload retires the review after peer copy deletion and repair',
    () async {
      final old = owner.request!, history = owner.history!;
      await row.delete(db);
      await owner.load();
      expect(owner.error, isNotNull);
      expect(owner.request, isNull);
      expect(owner.canRecheck, false);
      expect(owner.history, same(history));
      expect(viewer.getString(key), isNull);
      await row.put(db, '{');
      await owner.load();
      expect(owner.request, isNull);
      expect(owner.history, same(history));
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

  test(
    'Stop reload keeps the last receipt while a peer deletion refreshes',
    () async {
      final history = owner.history!, old = owner.request!;
      await row.delete(db);
      final loading = owner.load();
      expect(owner.canStop, isTrue);
      await owner.stop();
      await loading;
      expect(viewer.getString(key), isNull);
      expect(await row.get(db), isNull);
      expect(owner.history, same(history));
      expect(owner.request, isNull);
      expect(owner.canRecheck, isFalse);
      expect(owner.error, contains('stopped'));
      expect((host.calls, host.cancels), (0, 0));

      await row.put(db, raw);
      await owner.load();
      expect(owner.request!.recheckId, isNot(old.recheckId));
      expect(owner.canRecheck, isTrue);
    },
  );

  for (final remove in [true, false]) {
    final change = remove ? 'deletes' : 'replaces';
    for (final during in [false, true]) {
      final timing = during ? 'during' : 'before';
      test('peer $change the saved receipt $timing a recheck', () async {
        await owner.recheck(owner.request!);
        expect(owner.resultCurrent, isTrue);
        final previous = owner.result!;
        await owner.load();
        final reviewed = owner.request!;
        final replacement = ImportedLinkedCommitCopyRecord.empty(root)
            .recordJson;

        Future<void> changeReceipt() async {
          if (remove) {
            await row.delete(db);
          } else {
            await row.put(db, replacement);
          }
        }

        if (during) {
          // Withhold a matching response until the peer write is durable.
          host.gate = Completer();
          host.onRead = () => host.gate!.complete(
            changeReceipt().then((_) => host.value(reviewed)),
          );
        } else {
          await changeReceipt();
        }
        await owner.recheck(reviewed);
        host.onRead = null;
        host.gate = null;

        final calls = during ? 2 : 1;
        expect(host.calls, calls);
        expect(owner.error, isNotNull);
        expect(owner.canRecheck, isFalse);
        expect(owner.resultCurrent, isFalse);
        expect(owner.result, same(previous));
        expect(await row.get(db), remove ? isNull : equals(replacement));

        await row.put(db, raw);
        await owner.load();
        expect(owner.canRecheck, isTrue, reason: owner.error);
        expect(owner.request!.recheckId, isNot(reviewed.recheckId));
        await owner.recheck(reviewed);
        expect(host.calls, calls);
        expect(owner.resultCurrent, isFalse);

        // A rejected stale press consumes the review. Request a fresh one.
        await owner.load();
        final fresh = owner.request!;
        expect(fresh.recheckId, isNot(reviewed.recheckId));
        await owner.recheck(fresh);
        expect(host.calls, calls + 1);
        expect(owner.resultCurrent, isTrue, reason: owner.error);
        expect(owner.resultRequest, same(fresh));
        expect(await row.get(db), raw);
      });
    }
  }
}
