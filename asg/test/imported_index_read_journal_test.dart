// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_index_observation.dart';

import 'imported_index_observation_test.dart'
    show indexRequest, indexObservationData;

import 'package:asg/models/imported_index_read_journal.dart';

void main() {
  test('rolling settled reads have no lifetime cap', () {
    var journal = ImportedIndexReadJournal.empty('imported-${'a' * 64}');
    for (var i = 1; i <= 80; i++) {
      journal = journal.reserve(
        readId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: 'b' * 64,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
      journal = journal.finish(
        i,
        state: ImportedIndexReadState.failedLocally,
        finishedAt: DateTime.utc(2026),
      );
    }
    expect(journal.attempts.length, 32);
    expect(journal.attempts.first.sequence, 49);
    expect(journal.nextSequence, 81);
    expect(
      ImportedIndexReadJournal.decode(journal.encode()).encode(),
      journal.encode(),
    );
  });
  test('unknown capacity, strict fields and overflow fail closed', () {
    var j = ImportedIndexReadJournal.empty('imported-${'a' * 64}');
    for (var i = 1; i <= 32; i++) {
      j = j.reserve(
        readId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: 'b' * 64,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
    }
    expect(
      () => j.reserve(
        readId: 'f' * 32,
        requestDigest: 'a' * 64,
        inputDigest: 'b' * 64,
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
        () => ImportedIndexReadJournal.decode(jsonEncode(copy)),
        throwsFormatException,
      );
    }
    expect(
      () => ImportedIndexReadJournal.decode(
        '{"version":1,${j.encode().substring(1)}',
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedIndexReadJournal.decode(' ' * (128 * 1024 + 1)),
      throwsFormatException,
    );
    final overflow = ImportedIndexReadJournal.empty('imported-${'b' * 64}');
    final d = jsonDecode(overflow.encode()) as Map<String, dynamic>;
    d['next_sequence'] = ImportedIndexReadJournal.maxSequence;
    final full = ImportedIndexReadJournal.decode(jsonEncode(d));
    expect(
      () => full.reserve(
        readId: 'a' * 32,
        requestDigest: 'a' * 64,
        inputDigest: 'b' * 64,
        linked: false,
        startedAt: DateTime.utc(2026),
      ),
      throwsStateError,
    );
  });
  test('last returned metadata is pinned across settled pruning and unknowns survive', () {
    var j = ImportedIndexReadJournal.empty('imported-${'a' * 64}');
    final request = indexRequest();
    final summary = ImportedIndexReadSummary.fromObservation(
      ImportedIndexObservation.fromJson(
        jsonEncode(indexObservationData(request)),
        request: request,
      ),
    );
    for (var i = 1; i <= 80; i++) {
      j = j.reserve(
        readId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: 'b' * 64,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
      if (i == 2) continue;
      j = j.finish(
        i,
        state: i == 1
            ? ImportedIndexReadState.returned
            : ImportedIndexReadState.failedLocally,
        summary: i == 1 ? summary : null,
        finishedAt: DateTime.utc(2026),
      );
    }
    expect(j.attempts.length, 34);
    expect(j.attempts[0].sequence, 1);
    expect(j.attempts[1].state, ImportedIndexReadState.reserved);
    expect(j.lastReturnedSequence, 1);
    expect(j.attempts[2].sequence, 49);
    expect(ImportedIndexReadJournal.decode(j.encode()).encode(), j.encode());
  });
}
