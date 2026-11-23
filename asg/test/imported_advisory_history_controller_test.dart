// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/imported_advisory_history_controller.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class HistoryRecords implements RecordStorage {
  int reads = 0;
  String? raw;
  @override
  String? getString(String key) {
    expect(key, ImportedAdvisoryStore.key('/history'));
    reads++;
    return raw;
  }

  @override
  Future<bool> setString(String key, String value) =>
      throw StateError('History must never write');
}

String savedHistory() => jsonEncode({
  'version': 1,
  'root': '/history',
  'question': 'Explain this',
  'contextDigest': 'a' * 64,
  'requestDigest': 'b' * 64,
  'endpoint': 'http://127.0.0.1:8765/v1/',
  'model': 'Qwen3.8-27B-4bit',
  'responseModel': 'Qwen3.8-27B-4bit',
  'outputTokens': 512,
  'answer': 'Retained historical answer',
  'recordedAt': '2026-11-23T20:00:00Z',
});

void main() {
  test('failed reload retains the last successfully loaded answer', () {
    final records = HistoryRecords()..raw = savedHistory();
    final c = ImportedAdvisoryHistoryController(
      root: '/history',
      store: ImportedAdvisoryStore(records),
    );
    c.load();
    expect(c.saved?.answer, 'Retained historical answer');
    final previous = c.saved;
    records.raw = 'PRIVATE corrupted';
    c.load();
    expect(identical(c.saved, previous), isTrue);
    expect(c.error, isNot(contains('PRIVATE')));
    c.dispose();
  });
  test(
    'empty history needs only one root-scoped read; disposed load does nothing',
    () {
      final records = HistoryRecords();
      final c = ImportedAdvisoryHistoryController(
        root: '/history',
        store: ImportedAdvisoryStore(records),
      );
      c.load();
      expect(c.saved, isNull);
      expect(c.error, isNull);
      expect(records.reads, 1);
      c.dispose();
      c.load();
      expect(records.reads, 1);
    },
  );
  test('corrupt history is private and remains untouched', () {
    final records = HistoryRecords()..raw = 'PRIVATE malformed record';
    final c = ImportedAdvisoryHistoryController(
      root: '/history',
      store: ImportedAdvisoryStore(records),
    );
    c.load();
    expect(c.error, isNot(contains('PRIVATE')));
    expect(c.error, contains('could not be loaded'));
    expect(records.raw, 'PRIVATE malformed record');
    c.dispose();
  });
}
