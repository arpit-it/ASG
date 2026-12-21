// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'public_git_ref_test.dart';

class _TransactionProbe implements ConditionalRecordStorage {
  _TransactionProbe(this.records);
  final ConditionalRecordStorage records;
  bool authorizing = false;
  bool committed = false;

  @override
  String? getString(String key) => records.getString(key);

  @override
  Future<bool> setString(String key, String value) =>
      records.setString(key, value);

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    await records.commitRecords(
      expected: expected,
      updates: updates,
      authorize: () {
        authorizing = true;
        try {
          authorize();
        } finally {
          authorizing = false;
        }
      },
    );
    committed = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'registry binds exact workspace key and keeps unknown prefixes closed',
    () {
      final raw = publicSelection().encode(),
          key = PublicGitRefSelectionStore.key('/workspace');
      expect(() => StudioDatabase.validate(key, raw), returnsNormally);
      for (final invalid in [
        '$key.extra',
        PublicGitRefSelectionStore.key('/other'),
        'studio.unrecognized.v1.value',
      ]) {
        expect(
          () => StudioDatabase.validate(invalid, raw),
          throwsFormatException,
        );
      }
      expect(
        () => StudioDatabase.validate(key, '{"private":"PRIVATE"}'),
        throwsFormatException,
      );
    },
  );
  test('actual database cold reopen retains exact safe historical selection and refuses durable CAS drift', () async {
    final root = await Directory.systemTemp.createTemp('asg-public-ref-db-');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
    final physical = StoreRef<String, String>('records');
    try {
      final records = await StudioDatabase.migrate(db, prefs);
      await InspectedFolderStore(records).save('/workspace');
      final store = PublicGitRefSelectionStore(records, '/workspace');
      await store.save(publicObservation(), store.capture(), authorize: () {});
      final raw = records.getString(
        PublicGitRefSelectionStore.key('/workspace'),
      )!;
      expect(raw, isNot(contains('PRIVATE')));
      await db.close();
      db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      final reopened = await StudioDatabase.migrate(db, prefs);
      final probe = _TransactionProbe(reopened);
      final again = PublicGitRefSelectionStore(probe, '/workspace');
      expect(again.load()!.encode(), raw);
      final withdrawn = StateError('Consent withdrawn');
      final authSnapshot = again.capture();
      await expectLater(
        again.save(
          publicObservation(),
          authSnapshot,
          authorize: () {
            if (probe.authorizing) throw withdrawn;
          },
        ),
        throwsA(same(withdrawn)),
      );
      expect(probe.committed, isFalse);
      expect(
        await physical
            .record(PublicGitRefSelectionStore.key('/workspace'))
            .get(db),
        raw,
      );
      final target = again.captureLocalSource();
      await InspectedFolderStore(reopened).save('/other');
      expect(() => again.requireLocalSource(target), returnsNormally);
      final snapshot = again.capture();
      await physical.record(InspectedFolderStore.key).put(db, '[]');
      await expectLater(
        again.save(publicObservation(), snapshot, authorize: () {}),
        throwsStateError,
      );
      expect(
        await physical
            .record(PublicGitRefSelectionStore.key('/workspace'))
            .get(db),
        raw,
      );
      await db.close();
      db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      final last = await StudioDatabase.migrate(db, prefs);
      expect(last.getString(PublicGitRefSelectionStore.key('/workspace')), raw);
      final removed = PublicGitRefSelectionStore(last, '/workspace');
      expect(removed.captureLocalSource, throwsStateError);
      expect(() => removed.requireLocalSource(target), throwsStateError);
      expect(
        await physical
            .record(PublicGitRefSelectionStore.key('/workspace'))
            .get(db),
        raw,
      );
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
  test(
    'cold reopen recovers the committed selection after acknowledgement fails',
    () async {
      final root = await Directory.systemTemp.createTemp('asg-public-ref-ack-');
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final path = '${root.path}/records.db';
      var db = await databaseFactoryIo.openDatabase(path);
      try {
        final records = await StudioDatabase.migrate(db, prefs);
        await InspectedFolderStore(records).save('/workspace');
        final probe = _TransactionProbe(records);
        final store = PublicGitRefSelectionStore(
          probe,
          '/workspace',
          now: () => DateTime.utc(2026, 12, 17),
        );
        final lost = StateError('Acknowledgement lost');
        await expectLater(
          store.save(
            publicObservation(),
            store.capture(),
            authorize: () {
              if (probe.committed) throw lost;
            },
          ),
          throwsA(same(lost)),
        );
        await db.close();
        db = await databaseFactoryIo.openDatabase(path);
        final reopened = await StudioDatabase.migrate(db, prefs);
        expect(
          PublicGitRefSelectionStore(reopened, '/workspace').load()!.encode(),
          publicSelection().encode(),
        );
      } finally {
        await db.close();
        await root.delete(recursive: true);
      }
    },
  );
  test('corrupt optional selection is isolated and preserved verbatim across native reopen', () async {
    final root = await Directory.systemTemp.createTemp(
      'asg-public-ref-corrupt-',
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
    final physical = StoreRef<String, String>('records');
    const bad = '{"private":"PRIVATE_CORRUPT"}';
    final key = PublicGitRefSelectionStore.key('/workspace');
    try {
      final records = await StudioDatabase.migrate(db, prefs);
      await records.setString('studio.lastProject.v1', 'unrelated');
      await physical.record(key).put(db, bad);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      final reopened = await StudioDatabase.migrate(db, prefs);
      expect(
        () => PublicGitRefSelectionStore(reopened, '/workspace').load(),
        throwsFormatException,
      );
      expect(reopened.getString('studio.lastProject.v1'), 'unrelated');
      expect(await physical.record(key).get(db), bad);
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
}
