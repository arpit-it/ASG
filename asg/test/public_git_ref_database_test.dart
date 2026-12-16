// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';

import 'package:asg/services/studio_database.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'public_git_ref_test.dart';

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
      final again = PublicGitRefSelectionStore(reopened, '/workspace');
      expect(again.load()!.encode(), raw);
      var authorizations = 0;
      final authSnapshot = again.capture();
      await expectLater(
        again.save(
          publicObservation(),
          authSnapshot,
          authorize: () {
            authorizations++;
            if (authorizations == 2) throw StateError('Consent withdrawn');
          },
        ),
        throwsStateError,
      );
      expect(authorizations, 2);
      expect(
        await physical
            .record(PublicGitRefSelectionStore.key('/workspace'))
            .get(db),
        raw,
      );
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
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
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
