// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_workspace_inventory_observation.dart';

import 'imported_workspace_inventory_observation_test.dart'
    show inventoryObservationData;
import 'imported_index_observation_test.dart'
    show indexRequest, indexObservationData;

import 'package:asg/models/imported_index_observation.dart';

import 'package:asg/models/imported_workspace_inventory_read_journal.dart';

ImportedWorkspaceInventoryRequest inventoryRequest() {
  final r = indexRequest();
  final o = ImportedIndexObservation.fromJson(
    jsonEncode(indexObservationData(r)),
    request: r,
  );
  return ImportedWorkspaceInventoryRequest.create(
    indexRequest: r,
    indexObservation: o,
    scopes: ['lib'],
    inventoryId: 'd' * 32,
  );
}

void main() {
  test('rolling settled reads have no lifetime cap', () {
    var journal = ImportedWorkspaceInventoryReadJournal.empty(
      'imported-${'a' * 64}',
    );
    for (var i = 1; i <= 80; i++) {
      journal = journal.reserve(
        inventoryId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        indexRequestDigest: 'c' * 64,
        indexObservationDigest: 'd' * 64,
        selectedScopeCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
      journal = journal.finish(
        i,
        state: ImportedWorkspaceInventoryReadState.failedLocally,
        finishedAt: DateTime.utc(2026),
      );
    }
    expect(journal.attempts.length, 32);
    expect(journal.attempts.first.sequence, 49);
    expect(journal.nextSequence, 81);
    expect(
      ImportedWorkspaceInventoryReadJournal.decode(journal.encode()).encode(),
      journal.encode(),
    );
  });
  test('unknown capacity, strict fields and overflow fail closed', () {
    var j = ImportedWorkspaceInventoryReadJournal.empty('imported-${'a' * 64}');
    for (var i = 1; i <= 32; i++) {
      j = j.reserve(
        inventoryId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        indexRequestDigest: 'c' * 64,
        indexObservationDigest: 'd' * 64,
        selectedScopeCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
    }
    expect(
      () => j.reserve(
        inventoryId: 'f' * 32,
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        indexRequestDigest: 'c' * 64,
        indexObservationDigest: 'd' * 64,
        selectedScopeCount: 1,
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
      (d) => d['attempts'][0]['inventory_id'] = '0' * 32,
      (d) => d['attempts'][0]['started_at'] = '2026-01-01T00:00:00Z',
      (d) => d['attempts'][0]['request_sha256'] = 'C' * 64,
      (d) =>
          d['attempts'][1]['inventory_id'] = d['attempts'][0]['inventory_id'],
    ]) {
      final copy = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      change(copy);
      expect(
        () => ImportedWorkspaceInventoryReadJournal.decode(jsonEncode(copy)),
        throwsFormatException,
      );
    }
    expect(
      () => ImportedWorkspaceInventoryReadJournal.decode(
        '{"version":1,${j.encode().substring(1)}',
      ),
      throwsFormatException,
    );
    expect(
      () =>
          ImportedWorkspaceInventoryReadJournal.decode(' ' * (128 * 1024 + 1)),
      throwsFormatException,
    );
    final overflow = ImportedWorkspaceInventoryReadJournal.empty(
      'imported-${'b' * 64}',
    );
    final d = jsonDecode(overflow.encode()) as Map<String, dynamic>;
    d['next_sequence'] = ImportedWorkspaceInventoryReadJournal.maxSequence;
    final full = ImportedWorkspaceInventoryReadJournal.decode(jsonEncode(d));
    expect(
      () => full.reserve(
        inventoryId: 'a' * 32,
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        indexRequestDigest: 'c' * 64,
        indexObservationDigest: 'd' * 64,
        selectedScopeCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      ),
      throwsStateError,
    );
  });
  test('last returned metadata is pinned across settled pruning and unknowns survive', () {
    var j = ImportedWorkspaceInventoryReadJournal.empty('imported-${'a' * 64}');
    final request = inventoryRequest();
    final summary = ImportedWorkspaceInventoryReadSummary.fromObservation(
      ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode(inventoryObservationData(request)),
        request: request,
      ),
    );
    for (var i = 1; i <= 80; i++) {
      j = j.reserve(
        inventoryId: i.toRadixString(16).padLeft(32, '0'),
        requestDigest: 'a' * 64,
        inputDigest: '0123456789abcdef' * 4,
        indexRequestDigest: 'c' * 64,
        indexObservationDigest: 'd' * 64,
        selectedScopeCount: 1,
        linked: false,
        startedAt: DateTime.utc(2026),
      );
      if (i == 2) continue;
      j = j.finish(
        i,
        state: i == 1
            ? ImportedWorkspaceInventoryReadState.returned
            : ImportedWorkspaceInventoryReadState.failedLocally,
        summary: i == 1 ? summary : null,
        finishedAt: DateTime.utc(2026),
      );
    }
    expect(j.attempts.length, 34);
    expect(j.attempts[0].sequence, 1);
    expect(j.attempts[1].state, ImportedWorkspaceInventoryReadState.reserved);
    expect(j.lastReturnedSequence, 1);
    expect(j.attempts[2].sequence, 49);
    expect(
      ImportedWorkspaceInventoryReadJournal.decode(j.encode()).encode(),
      j.encode(),
    );
  });

  test(
    'strict names-only counts and scope bounds reject malformed summaries',
    () {
      final request = inventoryRequest();
      final value = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode(inventoryObservationData(request)),
        request: request,
      );
      var j =
          ImportedWorkspaceInventoryReadJournal.empty('imported-${'a' * 64}')
              .reserve(
                inventoryId: 'a' * 32,
                requestDigest: request.digest,
                inputDigest: '0123456789abcdef' * 4,
                indexRequestDigest: request.indexRequestDigest,
                indexObservationDigest: request.indexObservationDigest,
                selectedScopeCount: 1,
                linked: false,
                startedAt: DateTime.utc(2026),
              );
      j = j.finish(
        1,
        state: ImportedWorkspaceInventoryReadState.returned,
        finishedAt: DateTime.utc(2026),
        summary: ImportedWorkspaceInventoryReadSummary.fromObservation(value),
      );
      final raw = jsonDecode(j.encode()) as Map<String, dynamic>;
      for (final change in <void Function(Map<String, dynamic>)>[
        (d) => d['attempts'][0]['selected_scope_count'] = 0,
        (d) => d['attempts'][0]['selected_scope_count'] = 5,
        (d) => d['attempts'][0]['summary']['observed_file_count'] = 129,
        (d) => d['attempts'][0]['summary']['indexed_file_count'] = -1,
        (d) => d['attempts'][0]['summary']['indexed_file_count'] = 3,
        (d) => d['attempts'][0]['summary']['index_paths_not_seen_count'] = 255,
        (d) => d['attempts'][0]['summary']['status'] = 'invalid',
        (d) => d['attempts'][0]['summary']['aggregate_bytes'] = 0,
        (d) => d['attempts'][0]['summary']['observed_file_count'] = 2.0,
      ]) {
        final copy = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
        change(copy);
        expect(
          () => ImportedWorkspaceInventoryReadJournal.decode(jsonEncode(copy)),
          throwsFormatException,
        );
      }
      for (final private in [
        'lib/main.dart',
        'lib/new.dart',
        'b' * 40,
        'scope_paths',
        'raw_blob',
        'aggregate_bytes',
        '/project',
      ]) {
        expect(j.encode(), isNot(contains(private)));
      }
    },
  );
}
