// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/project_inspection.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class PlanRecords implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    values[key] = value;
    return true;
  }
}

void main() {
  const root = '/supplied/never-opened';
  final inspection = ProjectInspection(
    root: root,
    packageName: 'Supplied',
    dartSdk: '>=3.0.0 <4.0.0',
    runners: const [],
  );
  for (final field in ['approved', 'text', 'context']) {
    for (final escaped in [false, true]) {
      test('$field duplicate escaped=$escaped refuses load and save', () async {
        final records = PlanRecords();
        await InspectedFolderStore(records).save(root);
        final store = ImportedPlanStore(records);
        final original = await store.save(
          inspection,
          null,
          'Reviewed',
          approved: false,
        );
        final raw = jsonEncode(original.toJson());
        final key = escaped
            ? '${field.substring(0, field.length - 1)}\\u${field.codeUnitAt(field.length - 1).toRadixString(16).padLeft(4, '0')}'
            : field;
        final value = field == 'approved' ? 'true' : jsonEncode('Changed');
        records.values[ImportedPlanStore.key(root)] =
            '${raw.substring(0, raw.length - 1)},"$key":$value}';
        final before = Map.of(records.values), writes = records.writes;
        expect(() => store.load(root), throwsFormatException);
        await expectLater(
          store.save(inspection, original, 'Reviewed', approved: true),
          throwsFormatException,
        );
        expect(records.values, before);
        expect(records.writes, writes);
      });
    }
  }
  test(
    'unique quoted content roundtrips and retains normal approval',
    () async {
      final records = PlanRecords();
      await InspectedFolderStore(records).save(root);
      final store = ImportedPlanStore(records);
      const text = 'Review {"approved":false,"approved":true} as quoted text';
      final draft = await store.save(inspection, null, text, approved: false);
      expect(store.load(root)!.toJson(), draft.toJson());
      final approved = await store.save(
        inspection,
        draft,
        text,
        approved: true,
      );
      expect(store.load(root)!.toJson(), approved.toJson());
      expect(approved.approved, true);
      expect(records.values['unrelated'], 'retained');
    },
  );
}
