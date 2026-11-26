// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:asg/services/studio_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sembast/sembast_io.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/html/html_reviewed_check_observation.dart';
import 'package:asg/services/html/html_reviewed_check_store.dart';

import 'html_reviewed_registration_test.dart' as f;

HtmlReviewedCheckObservation observation() => HtmlReviewedCheckObservation(
  binding: HtmlReviewedCheckStore.binding(f.saved()),
  at: DateTime.utc(2026, 11, 26),
  files: 2,
  bytes: f.source().files.values.fold(0, (n, s) => n + utf8.encode(s).length),
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native history survives close/reopen and quarantines corruption without source loss', () async {
    final root = await Directory.systemTemp.createTemp('asg_observation_');
    final path = '${root.path}/records.db';
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase(path);
    var records = await StudioDatabase.migrate(db, preferences);
    await HtmlReviewedCheckStore(records)
        .save(f.saved(), observation(), authorize: () {});
    await db.close();
    db = await databaseFactoryIo.openDatabase(path);
    records = await StudioDatabase.migrate(db, preferences);
    expect(
      HtmlReviewedCheckStore(records).load(f.saved())!.encode(),
      observation().encode(),
    );
    await db.close();
    db = await databaseFactoryIo.openDatabase(path);
    await StoreRef<String, String>('records')
        .record(HtmlReviewedCheckStore.key(f.saved()))
        .put(db, 'broken');
    await db.close();
    db = await databaseFactoryIo.openDatabase(path);
    records = await StudioDatabase.migrate(db, preferences);
    expect(
      () => HtmlReviewedCheckStore(records).load(f.saved()),
      throwsFormatException,
    );
    expect(
      await StoreRef<String, String>('records')
          .record(HtmlReviewedCheckStore.key(f.saved()))
          .get(db),
      'broken',
    );
    expect(records.getString('studio.projects.v1'), isNull);
    await db.close();
    await root.delete(recursive: true);
  });

  test(
    'separate exact-bound durable observation roundtrips without source writes',
    () async {
      final records = f.Records();
      final store = HtmlReviewedCheckStore(records);
      final value = observation();
      expect(store.load(f.saved()), isNull);
      await store.save(f.saved(), value, authorize: () {});
      expect(store.load(f.saved())!.encode(), value.encode());
      expect(records.values.keys, [HtmlReviewedCheckStore.key(f.saved())]);
      expect(() => store.load(f.saved(model: 'different')), throwsStateError);
    },
  );
  test(
    'corruption and failed or revoked writes preserve prior history',
    () async {
      final records = f.Records();
      final store = HtmlReviewedCheckStore(records);
      final value = observation();
      await store.save(f.saved(), value, authorize: () {});
      final old = Map.of(records.values);
      records.fail = true;
      await expectLater(
        store.save(f.saved(), value, authorize: () {}),
        throwsStateError,
      );
      expect(records.values, old);
      records.fail = false;
      await expectLater(
        store.save(
          f.saved(),
          value,
          authorize: () => throw StateError('revoked'),
        ),
        throwsStateError,
      );
      expect(records.values, old);
      records.values[HtmlReviewedCheckStore.key(f.saved())] = 'broken';
      await expectLater(
        store.save(f.saved(), value, authorize: () {}),
        throwsFormatException,
      );
      expect(records.values[HtmlReviewedCheckStore.key(f.saved())], 'broken');
    },
  );
  test(
    'strict schema bounds timestamp counts duplicate members and binding',
    () {
      final raw = observation().encode();
      final v = jsonDecode(raw) as Map<String, dynamic>;
      for (final field in v.keys) {
        final bad = Map.of(v)..remove(field);
        expect(
          () => HtmlReviewedCheckObservation.decode(jsonEncode(bad)),
          throwsFormatException,
        );
      }
      for (final bad in [
        {...v, 'files': 0},
        {...v, 'bytes': 140001},
        {...v, 'binding': 'x'},
        {...v, 'at': '2026-11-26T00:00:00'},
        {...v, 'version': 2},
      ]) {
        expect(
          () => HtmlReviewedCheckObservation.decode(jsonEncode(bad)),
          throwsFormatException,
        );
      }
      expect(
        () => HtmlReviewedCheckObservation.decode(
          raw.replaceFirst('{', '{"version":1,'),
        ),
        throwsFormatException,
      );
    },
  );
}
