// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/repair_attempt.dart';
import 'package:asg/services/selected_repair_request_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

// Only supplied memory setup helpers execute; imported test mains are excluded.
import 'selected_repair_request_test.dart' show selectedRepairFixture;

class HistoryRecords implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Unexpected history write');
}

void main() {
  for (final raw in [
    '{"version":1,"attempts":[],"attempts":[]}',
    r'{"version":1,"attempts":[],"att\u0065mpts":[]}',
    '{"version":0,"version":1,"attempts":[]}',
    r'{"version":0,"v\u0065rsion":1,"attempts":[]}',
  ]) {
    test('ambiguous journal refuses without replacing raw records: $raw', () {
      final records = HistoryRecords();
      records.values['studio.repairAttempts.v1.p'] = raw;
      final before = Map.of(records.values);
      expect(
        () => SelectedRepairRequestStore(records, 'p').load('session'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'private guidance',
            'Saved repair history is unavailable. Retry loading it.',
          ),
        ),
      );
      expect(records.values, before);
    });
  }
  for (final raw in [null, '{"version":1,"attempts":[]}']) {
    test('missing or unique empty journal remains readable: $raw', () {
      final records = HistoryRecords();
      if (raw != null) records.values['studio.repairAttempts.v1.p'] = raw;
      final before = Map.of(records.values);
      final page = SelectedRepairRequestStore(records, 'p').load('session');
      expect(page.entries, isEmpty);
      expect(page.omittedProjectAttempts, 0);
      expect(records.values, before);
    });
  }

  for (final escaped in [false, true]) {
    test(
      'nested model identity duplicate refuses nonempty journal escaped=$escaped',
      () async {
        final f = await selectedRepairFixture();
        final records = HistoryRecords();
        final raw = jsonEncode(RepairAttemptJournal([f.proposed]).toJson());
        const original = '"model":"supplied-origin-model"';
        expect(raw, contains(original));
        final duplicate = escaped ? r'"m\u006fdel"' : '"model"';
        records.values['studio.repairAttempts.v1.${f.origin.projectId}'] = raw
            .replaceFirst(original, '$original,$duplicate:"different-model"');
        final before = Map.of(records.values);
        expect(
          () => SelectedRepairRequestStore(
            records,
            f.origin.projectId,
          ).load(f.origin.requestSession.sessionId),
          throwsStateError,
        );
        expect(records.values, before);
      },
    );
  }
  test('nonempty history retains model identity and optional corrupt origin stays historical', () async {
    final f = await selectedRepairFixture();
    final records = HistoryRecords();
    records.values['studio.repairAttempts.v1.${f.origin.projectId}'] =
        jsonEncode(RepairAttemptJournal([f.proposed]).toJson());
    final store = SelectedRepairRequestStore(records, f.origin.projectId);
    for (final origin in [null, f.origin.encode(), '{PRIVATE_CORRUPT']) {
      if (origin == null) {
        records.values.remove(f.origin.storageKey);
      } else {
        records.values[f.origin.storageKey] = origin;
      }
      final before = Map.of(records.values);
      final page = store.load(f.origin.requestSession.sessionId);
      expect(page.entries.single.attempt.toJson(), f.proposed.toJson());
      expect(page.entries.single.origin != null, origin == f.origin.encode());
      expect(
        page.entries.single.reference != null,
        origin == f.origin.encode(),
      );
      expect(records.values, before);
    }
  });
}
