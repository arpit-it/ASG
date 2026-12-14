// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_head_index_observation.dart';

import 'imported_head_index_observation_test.dart'
    show headIndexRequest, headIndexObservationData;

import 'package:asg/models/imported_head_index_read_journal.dart';

void main() {
  test('rolling settled reads have no lifetime cap', () {
    var journal = ImportedHeadIndexReadJournal.empty('imported-${'a' * 64}');
    for (var i = 1; i <= 80; i++) {
      journal = journal.reserve(
        readId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        workfileRequestDigest: 'c' * 64,
        workfileObservationDigest: 'd' * 64,
        selectedCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
      journal = journal.finish(
        i,
        state: ImportedHeadIndexReadState.failedLocally,
        finishedAt: DateTime.utc(2026),
      );
    }
    expect(journal.attempts.length, 32);
    expect(journal.attempts.first.sequence, 49);
    expect(journal.nextSequence, 81);
    expect(
      ImportedHeadIndexReadJournal.decode(journal.encode()).encode(),
      journal.encode(),
    );
  });
  test('unknown capacity, strict fields and overflow fail closed', () {
    var j = ImportedHeadIndexReadJournal.empty('imported-${'a' * 64}');
    for (var i = 1; i <= 32; i++) {
      j = j.reserve(
        readId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        workfileRequestDigest: 'c' * 64,
        workfileObservationDigest: 'd' * 64,
        selectedCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
    }
    expect(
      () => j.reserve(
        readId: 'f' * 32,
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        workfileRequestDigest: 'c' * 64,
        workfileObservationDigest: 'd' * 64,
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
      (d) => d['attempts'][0]['read_id'] = '0' * 32,
      (d) => d['attempts'][0]['started_at'] = '2026-01-01T00:00:00Z',
      (d) => d['attempts'][0]['request_sha256'] = 'C' * 64,
      (d) => d['attempts'][1]['read_id'] = d['attempts'][0]['read_id'],
    ]) {
      final copy = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      change(copy);
      expect(
        () => ImportedHeadIndexReadJournal.decode(jsonEncode(copy)),
        throwsFormatException,
      );
    }
    expect(
      () => ImportedHeadIndexReadJournal.decode(
        '{"version":1,${j.encode().substring(1)}',
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedHeadIndexReadJournal.decode(' ' * (128 * 1024 + 1)),
      throwsFormatException,
    );
    final overflow = ImportedHeadIndexReadJournal.empty('imported-${'b' * 64}');
    final d = jsonDecode(overflow.encode()) as Map<String, dynamic>;
    d['next_sequence'] = ImportedHeadIndexReadJournal.maxSequence;
    final full = ImportedHeadIndexReadJournal.decode(jsonEncode(d));
    expect(
      () => full.reserve(
        readId: 'a' * 32,
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        workfileRequestDigest: 'c' * 64,
        workfileObservationDigest: 'd' * 64,
        selectedCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      ),
      throwsStateError,
    );
  });
  test('last returned metadata is pinned across settled pruning and unknowns survive', () {
    var j = ImportedHeadIndexReadJournal.empty('imported-${'a' * 64}');
    final request = headIndexRequest();
    final summary = ImportedHeadIndexReadSummary.fromObservation(
      ImportedHeadIndexObservation.fromJson(
        jsonEncode(headIndexObservationData(request)),
        request: request,
      ),
    );
    for (var i = 1; i <= 80; i++) {
      j = j.reserve(
        readId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        workfileRequestDigest: 'c' * 64,
        workfileObservationDigest: 'd' * 64,
        selectedCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
      if (i == 2) continue;
      j = j.finish(
        i,
        state: i == 1
            ? ImportedHeadIndexReadState.returned
            : ImportedHeadIndexReadState.failedLocally,
        summary: i == 1 ? summary : null,
        finishedAt: DateTime.utc(2026),
      );
    }
    expect(j.attempts.length, 34);
    expect(j.attempts[0].sequence, 1);
    expect(j.attempts[1].state, ImportedHeadIndexReadState.reserved);
    expect(j.lastReturnedSequence, 1);
    expect(j.attempts[2].sequence, 49);
    expect(
      ImportedHeadIndexReadJournal.decode(j.encode()).encode(),
      j.encode(),
    );
  });

  test('declared-object summary strict selection object counts bytes and private fields', () {
    final request = headIndexRequest();
    final value = ImportedHeadIndexObservation.fromJson(
      jsonEncode(headIndexObservationData(request)),
      request: request,
    );
    var j =
        ImportedHeadIndexReadJournal.empty('imported-${'0123456789abcdef' * 4}')
            .reserve(
              readId: 'a' * 32,
              requestDigest: request.digest,
              inputDigest: '0123456789abcdef' * 4,
              workfileRequestDigest: request.workfileRequestDigest,
              workfileObservationDigest: request.workfileObservationDigest,
              selectedCount: 1,
              linked: false,
              startedAt: DateTime.utc(2026),
            );
    j = j.finish(
      1,
      state: ImportedHeadIndexReadState.returned,
      finishedAt: DateTime.utc(2026),
      summary: ImportedHeadIndexReadSummary.fromObservation(value),
    );
    final raw = jsonDecode(j.encode()) as Map<String, dynamic>;
    for (final change in <void Function(Map<String, dynamic>)>[
      (d) => d['attempts'][0]['selected_count'] = 0,
      (d) => d['attempts'][0]['selected_count'] = 2,
      (d) => d['attempts'][0]['summary']['object_count'] = 1,
      (d) => d['attempts'][0]['summary']['object_count'] = 71,
      (d) => d['attempts'][0]['summary']['object_bytes'] = 0,
      (d) => d['attempts'][0]['summary']['object_bytes'] = 262145,
      (d) => d['attempts'][0]['summary']['returned_file_count'] = 0,
      (d) => d['attempts'][0]['summary']['status'] = 'refused',
      (d) => d['attempts'][0]['summary']['head_oid'] = 'a' * 40,
    ]) {
      final copy = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      change(copy);
      expect(
        () => ImportedHeadIndexReadJournal.decode(jsonEncode(copy)),
        throwsFormatException,
      );
    }
    for (final secret in [
      '/project',
      'lib/file0.dart',
      'a' * 40,
      'refs/heads/main',
      'tree_oid',
      'acquisition',
      'raw_blob',
    ]) {
      expect(j.encode(), isNot(contains(secret)));
    }
  });
}
