// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_workfile_comparison.dart';

import 'imported_workfile_comparison_test.dart'
    show workfileRequest, workfileObservationData;

import 'package:asg/models/imported_workfile_read_journal.dart';

void main() {
  test('rolling settled reads have no lifetime cap', () {
    var journal = ImportedWorkfileReadJournal.empty('imported-${'a' * 64}');
    for (var i = 1; i <= 80; i++) {
      journal = journal.reserve(
        comparisonId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        indexRequestDigest: 'c' * 64,
        indexObservationDigest: 'd' * 64,
        selectedCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
      journal = journal.finish(
        i,
        state: ImportedWorkfileReadState.failedLocally,
        finishedAt: DateTime.utc(2026),
      );
    }
    expect(journal.attempts.length, 32);
    expect(journal.attempts.first.sequence, 49);
    expect(journal.nextSequence, 81);
    expect(
      ImportedWorkfileReadJournal.decode(journal.encode()).encode(),
      journal.encode(),
    );
  });
  test('unknown capacity, strict fields and overflow fail closed', () {
    var j = ImportedWorkfileReadJournal.empty('imported-${'a' * 64}');
    for (var i = 1; i <= 32; i++) {
      j = j.reserve(
        comparisonId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        indexRequestDigest: 'c' * 64,
        indexObservationDigest: 'd' * 64,
        selectedCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
    }
    expect(
      () => j.reserve(
        comparisonId: 'f' * 32,
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        indexRequestDigest: 'c' * 64,
        indexObservationDigest: 'd' * 64,
        selectedCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      ),
      throwsStateError,
    );
    final raw = jsonDecode(j.encode()) as Map<String, dynamic>;
    for (final change in <void Function(Map<String, dynamic>)>[
      (d) => d['next_sequence'] = 1,
      (d) => d['next_sequence'] = 33.0,
      (d) => d['workspace_id'] = '/PRIVATE_ROOT',
      (d) => d['private'] = 'extra',
      (d) => d['last_returned_sequence'] = 1,
      (d) =>
          d['attempts'][0]['finished_at'] = DateTime.utc(2026)
              .toIso8601String(),
      (d) => d['attempts'][0]['comparison_id'] = '0' * 32,
      (d) => d['attempts'][0]['started_at'] = '2026-01-01T00:00:00Z',
      (d) => d['attempts'][0]['request_sha256'] = 'C' * 64,
      (d) =>
          d['attempts'][1]['comparison_id'] = d['attempts'][0]['comparison_id'],
    ]) {
      final copy = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      change(copy);
      expect(
        () => ImportedWorkfileReadJournal.decode(jsonEncode(copy)),
        throwsFormatException,
      );
    }
    expect(
      () => ImportedWorkfileReadJournal.decode(
        '{"version":1,${j.encode().substring(1)}',
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedWorkfileReadJournal.decode(' ' * (128 * 1024 + 1)),
      throwsFormatException,
    );
    final overflow = ImportedWorkfileReadJournal.empty('imported-${'b' * 64}');
    final d = jsonDecode(overflow.encode()) as Map<String, dynamic>;
    d['next_sequence'] = ImportedWorkfileReadJournal.maxSequence;
    final full = ImportedWorkfileReadJournal.decode(jsonEncode(d));
    expect(
      () => full.reserve(
        comparisonId: 'a' * 32,
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        indexRequestDigest: 'c' * 64,
        indexObservationDigest: 'd' * 64,
        selectedCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      ),
      throwsStateError,
    );
  });
  test('last returned metadata is pinned across settled pruning and unknowns survive', () {
    var j = ImportedWorkfileReadJournal.empty('imported-${'a' * 64}');
    final request = workfileRequest();
    final summary = ImportedWorkfileReadSummary.fromObservation(
      ImportedWorkfileObservation.fromJson(
        jsonEncode(workfileObservationData(request)),
        request: request,
      ),
    );
    for (var i = 1; i <= 80; i++) {
      j = j.reserve(
        comparisonId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        indexRequestDigest: 'c' * 64,
        indexObservationDigest: 'd' * 64,
        selectedCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
      if (i == 2) continue;
      j = j.finish(
        i,
        state: i == 1
            ? ImportedWorkfileReadState.returned
            : ImportedWorkfileReadState.failedLocally,
        summary: i == 1 ? summary : null,
        finishedAt: DateTime.utc(2026),
      );
    }
    expect(j.attempts.length, 34);
    expect(j.attempts[0].sequence, 1);
    expect(j.attempts[1].state, ImportedWorkfileReadState.reserved);
    expect(j.lastReturnedSequence, 1);
    expect(j.attempts[2].sequence, 49);
    expect(ImportedWorkfileReadJournal.decode(j.encode()).encode(), j.encode());
  });

  test('strict selected count, aggregate bytes, original index digests and returned count binding', () {
    final request = workfileRequest();
    final observation = ImportedWorkfileObservation.fromJson(
      jsonEncode(workfileObservationData(request)),
      request: request,
    );
    var journal = ImportedWorkfileReadJournal.empty('imported-${'a' * 64}')
        .reserve(
          comparisonId: 'a' * 32,
          requestDigest: request.digest,
          inputDigest: '0123456789abcdef' * 4,
          indexRequestDigest: request.indexRequestDigest,
          indexObservationDigest: request.indexObservationDigest,
          selectedCount: 1,
          linked: false,
          startedAt: DateTime.utc(2026),
        );
    journal = journal.finish(
      1,
      state: ImportedWorkfileReadState.returned,
      finishedAt: DateTime.utc(2026),
      summary: ImportedWorkfileReadSummary.fromObservation(observation),
    );
    final raw = jsonDecode(journal.encode()) as Map<String, dynamic>;
    for (final change in <void Function(Map<String, dynamic>)>[
      (d) => d['attempts'][0]['selected_count'] = 0,
      (d) => d['attempts'][0]['selected_count'] = 2,
      (d) => d['attempts'][0]['index_request_sha256'] = 'PRIVATE',
      (d) => d['attempts'][0]['index_observation_sha256'] = 'C' * 64,
      (d) => d['attempts'][0]['summary']['aggregate_bytes'] = 65537,
      (d) => d['attempts'][0]['summary']['aggregate_bytes'] = 32769,
      (d) => d['attempts'][0]['summary']['returned_file_count'] = 0,
      (d) => d['attempts'][0]['summary']['status'] = 'refused',
      (d) => d['attempts'][0]['summary']['private'] = 'payload',
    ]) {
      final copy = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      change(copy);
      expect(
        () => ImportedWorkfileReadJournal.decode(jsonEncode(copy)),
        throwsFormatException,
      );
    }
    for (final private in [
      'lib/file0.dart',
      'b' * 40,
      'raw_blob',
      '/project',
      '/trusted/python',
    ]) {
      expect(journal.encode(), isNot(contains(private)));
    }
  });
}
