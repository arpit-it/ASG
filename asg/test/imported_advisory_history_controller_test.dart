// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/project_inspection.dart';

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
  for (final mode in ['absent', 'mismatched', 'valid']) {
    test('history draft gate requires matching supplied inspection $mode', () {
      final records = HistoryRecords()..raw = savedHistory();
      final c = ImportedAdvisoryHistoryController(
        root: '/history',
        store: ImportedAdvisoryStore(records),
        inspection: mode == 'absent'
            ? null
            : ProjectInspection(
                root: mode == 'valid' ? '/history' : '/other',
                packageName: 'fixture',
                dartSdk: '^3.0.0',
                runners: const ['web'],
              ),
      );
      c.load();
      final reads = records.reads;
      expect(c.canReviewDraft, mode == 'valid');
      final draft = c.createPlanDraftReview();
      expect(draft != null, mode == 'valid');
      expect(records.reads, reads);
      draft?.dispose();
      c.dispose();
      expect(c.createPlanDraftReview(), isNull);
    });
  }
  test('corrupt reload retaining answer cannot hand it off as current', () {
    final records = HistoryRecords()..raw = savedHistory();
    final c = ImportedAdvisoryHistoryController(
      root: '/history',
      store: ImportedAdvisoryStore(records),
      inspection: ProjectInspection(
        root: '/history',
        packageName: 'fixture',
        dartSdk: '^3.0.0',
        runners: const ['web'],
      ),
    );
    c.load();
    final saved = c.saved;
    expect(c.canReviewDraft, true);
    records.raw = 'PRIVATE corrupt';
    c.load();
    expect(c.saved, same(saved));
    expect(c.canReviewDraft, false);
    expect(c.createPlanDraftReview(), isNull);
    c.dispose();
  });
  test('disposal during history load notification prevents draft entry', () {
    final records = HistoryRecords()..raw = savedHistory();
    final c = ImportedAdvisoryHistoryController(
      root: '/history',
      store: ImportedAdvisoryStore(records),
      inspection: ProjectInspection(
        root: '/history',
        packageName: 'fixture',
        dartSdk: '^3.0.0',
        runners: const ['web'],
      ),
    );
    c.addListener(c.dispose);
    c.load();
    expect(c.isDisposed, true);
    expect(c.createPlanDraftReview(), isNull);
  });
}
