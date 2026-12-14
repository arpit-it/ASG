// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_workspace_inventory_observation.dart';
import 'package:asg/models/imported_workspace_inventory_read_journal.dart';
import 'package:asg/services/imported_workspace_inventory_read_journal_store.dart';
import 'package:asg/services/imported_workspace_inventory_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_index_observation_test.dart'
    show indexRequest, indexObservationData;

import 'package:asg/models/imported_index_observation.dart';

import 'imported_workspace_inventory_observation_test.dart'
    show inventoryObservationData;
import 'imported_linked_index_wire_test.dart' show linkedRequest;
import 'imported_linked_workspace_inventory_wire_test.dart'
    show linkedInventoryIndex, linkedInventoryObservationData;

class InventoryFaultRecords extends ProposalRecords {
  Object? _token;
  Object get token {
    if (_token == null) {
      _token = ImportedWorkspaceInventoryStore(this).acquire();
      addTearDown(() => ImportedWorkspaceInventoryStore(this).release(_token!));
    }
    return _token!;
  }

  int journalCalls = 0;
  int? failBefore, failAfter, hold;
  Completer<void>? pending;
  void Function(int)? onAcknowledged;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    void Function()? authorize,
  }) async {
    final journal = updates.keys.any(
      (k) => k.startsWith(ImportedWorkspaceInventoryReadJournalStore.prefix),
    );
    final call = journal ? ++journalCalls : 0;
    if (journal && call == hold) await pending!.future;
    if (journal && call == failBefore) throw StateError('PRIVATE_BEFORE');
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (journal) onAcknowledged?.call(call);
    if (journal && call == failAfter) throw StateError('PRIVATE_LOST_ACK');
  }
}

Future<InventoryFaultRecords> inventoryJournalRecords() async {
  final r = InventoryFaultRecords();
  r.values.addAll((await indexRecords()).values);
  return r;
}

ImportedWorkspaceInventoryInputSnapshot inventorySelection(
  RecordStorage records,
  String id,
) {
  final request = indexRequest();
  final observation = ImportedIndexObservation.fromJson(
    jsonEncode(indexObservationData(request)),
    request: request,
  );
  return ImportedWorkspaceInventoryStore(records).read(
    root: '/project',
    indexRequest: request,
    indexObservation: observation,
    scopes: ['lib'],
    inventoryId: id,
  );
}

void main() {
  test(
    'intent and outcome CAS contain exact inputs; metadata excludes payload',
    () async {
      final r = await inventoryJournalRecords();
      final selected = inventorySelection(r, 'a' * 32);
      final journal = ImportedWorkspaceInventoryReadJournalStore(
        r,
        '/project',
        clock: () => DateTime.utc(2026),
      );
      final before = Map.of(r.values);
      var live = true, settled = true;
      final reservation = await journal.reserve(
        selected,
        lease: r.token,
        authorize: () {
          if (!live) throw StateError('closed');
        },
        settlementAuthorize: () {
          if (!settled) throw StateError('closed');
        },
      );
      expect(
        journal.load().attempts.single.state,
        ImportedWorkspaceInventoryReadState.reserved,
      );
      final stranger = ImportedWorkspaceInventoryReadJournalStore(
        r,
        '/project',
      );
      await expectLater(
        stranger.finish(
          reservation,
          localState: ImportedWorkspaceInventoryReadState.failedLocally,
        ),
        throwsStateError,
      );
      expect(reservation.finishAttempted, false);
      final value = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode(inventoryObservationData(selected.request)),
        request: selected.request,
      );
      final result = await journal.finish(reservation, observation: value);
      expect(result.attempts.single.summary!.observationDigest, hasLength(64));
      final raw =
          r.values[ImportedWorkspaceInventoryReadJournalStore.key('/project')]!;
      for (final secret in [
        '/project',
        '/trusted/python',
        'lib/main.dart',
        'b' * 40,
        'runtimeSetup',
        'python',
        'approved',
      ]) {
        expect(raw, isNot(contains(secret)));
      }
      expect(
        {...r.values}
          ..remove(ImportedWorkspaceInventoryReadJournalStore.key('/project')),
        before,
      );
      expect(r.journalCalls, 2);
      expect(
        () => journal.finish(reservation, observation: value),
        throwsStateError,
      );
      live = false;
      settled = false;
    },
  );
  test('bound original authorization cannot be replaced and local outcome survives changed inputs', () async {
    final r = await inventoryJournalRecords();
    final selected = inventorySelection(r, 'a' * 32);
    final journal = ImportedWorkspaceInventoryReadJournalStore(r, '/project');
    var live = true;
    final reservation = await journal.reserve(
      selected,
      lease: r.token,
      authorize: () {
        if (!live) throw StateError('closed');
      },
      settlementAuthorize: () {
        if (!live) throw StateError('closed');
      },
    );
    live = false;
    await expectLater(
      journal.finish(
        reservation,
        localState: ImportedWorkspaceInventoryReadState.stoppedLocally,
      ),
      throwsStateError,
    );
    expect(r.journalCalls, 1);
    final next = inventorySelection(r, 'b' * 32);
    final token = await journal.reserve(
      next,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    r.values[ImportedWorkspaceInventoryStore.runtimeKey] = 'PRIVATE_CHANGED';
    await journal.finish(
      token,
      localState: ImportedWorkspaceInventoryReadState.failedLocally,
    );
    expect(
      journal.load().attempts.last.state,
      ImportedWorkspaceInventoryReadState.failedLocally,
    );
  });
  for (final after in [false, true]) {
    test(
      'reservation ${after ? 'lost acknowledgement' : 'before-write failure'} yields no capability',
      () async {
        final r = await inventoryJournalRecords();
        if (after) {
          r.failAfter = 1;
        } else {
          r.failBefore = 1;
        }
        final journal = ImportedWorkspaceInventoryReadJournalStore(
          r,
          '/project',
        );
        final selected = inventorySelection(r, 'a' * 32);
        await expectLater(
          journal.reserve(
            selected,
            lease: r.token,
            authorize: () {},
            settlementAuthorize: () {},
          ),
          throwsStateError,
        );
        expect(r.journalCalls, 1);
        expect(journal.load().attempts.length, after ? 1 : 0);
      },
    );
    test(
      'finish ${after ? 'lost acknowledgement' : 'before-write failure'} is one-shot',
      () async {
        final r = await inventoryJournalRecords();
        final journal = ImportedWorkspaceInventoryReadJournalStore(
          r,
          '/project',
        );
        final selected = inventorySelection(r, 'a' * 32);
        final token = await journal.reserve(
          selected,
          lease: r.token,
          authorize: () {},
          settlementAuthorize: () {},
        );
        if (after) {
          r.failAfter = 2;
        } else {
          r.failBefore = 2;
        }
        await expectLater(
          journal.finish(
            token,
            localState: ImportedWorkspaceInventoryReadState.failedLocally,
          ),
          throwsStateError,
        );
        await expectLater(
          journal.finish(
            token,
            localState: ImportedWorkspaceInventoryReadState.stoppedLocally,
          ),
          throwsStateError,
        );
        expect(r.journalCalls, 2);
        expect(
          journal.load().attempts.single.state,
          after
              ? ImportedWorkspaceInventoryReadState.failedLocally
              : ImportedWorkspaceInventoryReadState.reserved,
        );
      },
    );
  }
  test('wrong typed response consumes finish without a write', () async {
    final r = await inventoryJournalRecords();
    final journal = ImportedWorkspaceInventoryReadJournalStore(r, '/project');
    final selected = inventorySelection(r, 'a' * 32);
    final token = await journal.reserve(
      selected,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    final other = inventorySelection(r, 'b' * 32).request;
    final value = ImportedWorkspaceInventoryObservation.fromJson(
      jsonEncode(inventoryObservationData(other)),
      request: other,
    );
    await expectLater(
      journal.finish(token, observation: value),
      throwsFormatException,
    );
    expect(r.journalCalls, 1);
    expect(token.finishAttempted, true);
  });
  test(
    'competing journal and changed returned inputs are preserved by CAS',
    () async {
      for (final changedInput in [false, true]) {
        final r = await inventoryJournalRecords();
        final journal = ImportedWorkspaceInventoryReadJournalStore(
          r,
          '/project',
        );
        final selected = inventorySelection(r, 'a' * 32);
        final token = await journal.reserve(
          selected,
          lease: r.token,
          authorize: () {},
          settlementAuthorize: () {},
        );
        final key = changedInput
            ? InspectedFolderStore.key
            : ImportedWorkspaceInventoryReadJournalStore.key('/project');
        r.values[key] = 'PRIVATE_COMPETING';
        final before = Map.of(r.values);
        final value = ImportedWorkspaceInventoryObservation.fromJson(
          jsonEncode(inventoryObservationData(selected.request)),
          request: selected.request,
        );
        await expectLater(
          journal.finish(token, observation: value),
          throwsStateError,
        );
        expect(r.values, before);
      }
    },
  );
  test('input hashing distinguishes exact nullable strings and rejects extra inputs', () {
    final first = {
      ImportedWorkspaceInventoryStore.runtimeKey: null,
      InspectedFolderStore.key: 'null',
    };
    final second = {
      ImportedWorkspaceInventoryStore.runtimeKey: 'null',
      InspectedFolderStore.key: null,
    };
    expect(
      ImportedWorkspaceInventoryReadJournalStore.inputDigest(first),
      isNot(ImportedWorkspaceInventoryReadJournalStore.inputDigest(second)),
    );
    expect(
      () => ImportedWorkspaceInventoryReadJournalStore.inputDigest({
        ...first,
        'extra': 'private',
      }),
      throwsStateError,
    );
  });
  test(
    'corrupt or wrong-root journal blocks only its own key without writes',
    () async {
      final r = await inventoryJournalRecords();
      final journal = ImportedWorkspaceInventoryReadJournalStore(r, '/project');
      final selected = inventorySelection(r, 'a' * 32);
      for (final raw in [
        'PRIVATE_CORRUPTION',
        ImportedWorkspaceInventoryReadJournal.empty('imported-${'c' * 64}')
            .encode(),
      ]) {
        r.values[ImportedWorkspaceInventoryReadJournalStore.key('/project')] =
            raw;
        await expectLater(
          journal.reserve(
            selected,
            lease: r.token,
            authorize: () {},
            settlementAuthorize: () {},
          ),
          throwsFormatException,
        );
        expect(r.journalCalls, 0);
        expect(
          r.values[ImportedWorkspaceInventoryReadJournalStore.key('/project')],
          raw,
        );
      }
    },
  );
  test(
    'actual invalid or replaced source token refuses even with no-op callbacks',
    () async {
      final r = await inventoryJournalRecords(),
          source = ImportedWorkspaceInventoryStore(await indexRecords());
      final journal = ImportedWorkspaceInventoryReadJournalStore(r, '/project');
      final selected = inventorySelection(r, 'a' * 32);
      final foreign = source.acquire();
      try {
        await expectLater(
          journal.reserve(
            selected,
            lease: foreign,
            authorize: () {},
            settlementAuthorize: () {},
          ),
          throwsStateError,
        );
      } finally {
        source.release(foreign);
      }
      expect(r.journalCalls, 0);
      final original = ImportedWorkspaceInventoryStore(r).acquire();
      final reservation = await journal.reserve(
        selected,
        lease: original,
        authorize: () {},
        settlementAuthorize: () {},
      );
      ImportedWorkspaceInventoryStore(r).release(original);
      final replacement = ImportedWorkspaceInventoryStore(r).acquire();
      try {
        await expectLater(
          journal.finish(
            reservation,
            localState: ImportedWorkspaceInventoryReadState.failedLocally,
          ),
          throwsStateError,
        );
        ImportedWorkspaceInventoryStore(r).requireLease(replacement);
        expect(r.journalCalls, 1);
      } finally {
        ImportedWorkspaceInventoryStore(r).release(replacement);
      }
    },
  );

  test('linked profile binds original index digests without persisting acquisition or file payloads', () async {
    final r = await inventoryJournalRecords(), index = linkedRequest();
    final selected = ImportedWorkspaceInventoryStore(r).read(
      root: '/project',
      indexRequest: index,
      indexObservation: linkedInventoryIndex(index),
      scopes: ['lib'],
      inventoryId: 'a' * 32,
    );
    final store = ImportedWorkspaceInventoryReadJournalStore(r, '/project');
    final token = await store.reserve(
      selected,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    final value = ImportedWorkspaceInventoryObservation.fromJson(
      jsonEncode(linkedInventoryObservationData(selected.request)),
      request: selected.request,
    );
    final result = await store.finish(token, observation: value);
    final attempt = result.attempts.single;
    expect(attempt.linked, true);
    expect(attempt.indexRequestDigest, index.digest);
    expect(
      attempt.indexObservationDigest,
      selected.request.indexObservationDigest,
    );
    expect(attempt.selectedScopeCount, 1);
    expect(attempt.summary!.observedFileCount, 2);
    for (final secret in [
      '/private/metadata',
      'lib/a.dart',
      'gitfile_sha256',
      'backlink',
      'selected_files',
      'raw_blob',
      'b' * 40,
    ]) {
      expect(result.encode(), isNot(contains(secret)));
    }
  });
  test('structurally valid membership missing-set and namespace attacks fail one-shot store finish', () async {
    for (final attack in [
      'membership',
      'omitted',
      'invented',
      'alias',
      'fileParent',
    ]) {
      final r = await inventoryJournalRecords(), upstream = indexRequest();
      final entries = attack == 'alias'
          ? [
              {'path': 'Lib/main.dart', 'mode': '100644', 'oid': 'b' * 40},
            ]
          : attack == 'fileParent'
          ? [
              {'path': 'lib', 'mode': '100644', 'oid': 'b' * 40},
              {'path': 'lib/main.dart', 'mode': '100644', 'oid': 'c' * 40},
            ]
          : [
              {'path': 'lib/main.dart', 'mode': '100644', 'oid': 'b' * 40},
            ];
      final index = ImportedIndexObservation.fromJson(
        jsonEncode(indexObservationData(upstream, entries: entries)),
        request: upstream,
      );
      final selected = ImportedWorkspaceInventoryStore(r).read(
        root: '/project',
        indexRequest: upstream,
        indexObservation: index,
        scopes: ['lib'],
        inventoryId: 'a' * 32,
      );
      final request = selected.request;
      final payload = <String, Object?>{...inventoryObservationData(request)};
      if (attack == 'membership' || attack == 'alias') {
        payload['files'] = [
          {'path': 'lib/main.dart', 'index_declaration': 'not_declared'},
        ];
      } else if (attack == 'omitted') {
        payload['files'] = <Object>[];
      } else if (attack == 'invented') {
        payload['index_paths_not_seen'] = ['lib/not-indexed.dart'];
      }
      // This is genuinely valid structure/request binding; only original
      // upstream membership/namespace verification can reject the claim.
      final typed = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode(payload),
        request: request,
      );
      final source = ImportedWorkspaceInventoryStore(r),
          lease = source.acquire();
      try {
        final journal = ImportedWorkspaceInventoryReadJournalStore(
          r,
          '/project',
        );
        final reservation = await journal.reserve(
          selected,
          lease: lease,
          authorize: () {},
          settlementAuthorize: () {},
        );
        final prior = r
            .values[ImportedWorkspaceInventoryReadJournalStore.key('/project')];
        await expectLater(
          journal.finish(reservation, observation: typed),
          throwsFormatException,
          reason: attack,
        );
        expect(reservation.finishAttempted, true);
        expect(r.journalCalls, 1);
        expect(
          r.values[ImportedWorkspaceInventoryReadJournalStore.key('/project')],
          prior,
        );
        expect(
          journal.load().attempts.single.state,
          ImportedWorkspaceInventoryReadState.reserved,
        );
        await expectLater(
          journal.finish(
            reservation,
            localState: ImportedWorkspaceInventoryReadState.failedLocally,
          ),
          throwsStateError,
        );
        expect(r.journalCalls, 1);
      } finally {
        source.release(lease);
      }
    }
  });
  test('observed empty index and every nonobserved status produce names-only metadata', () async {
    for (final status in ImportedWorkspaceInventoryStatus.values) {
      final r = await inventoryJournalRecords(), upstream = indexRequest();
      final index = ImportedIndexObservation.fromJson(
        jsonEncode(indexObservationData(upstream, entries: [])),
        request: upstream,
      );
      final selected = ImportedWorkspaceInventoryStore(r).read(
        root: '/project',
        indexRequest: upstream,
        indexObservation: index,
        scopes: ['lib'],
        inventoryId: 'a' * 32,
      );
      final payload = <String, Object?>{
        ...inventoryObservationData(selected.request),
        'files': <Object>[],
        'index_paths_not_seen': <String>[],
        'status': status.name,
      };
      if (status != ImportedWorkspaceInventoryStatus.observed) {
        const reasons = {
          ImportedWorkspaceInventoryStatus.unsupported: 'unsupported_layout',
          ImportedWorkspaceInventoryStatus.invalid: 'bounds',
          ImportedWorkspaceInventoryStatus.changed: 'changed',
          ImportedWorkspaceInventoryStatus.unavailable: 'unavailable',
          ImportedWorkspaceInventoryStatus.stopped: 'stopped',
        };
        payload.addAll({
          'reason': reasons[status],
          'index_sha256': null,
          'index_byte_length': null,
          'scope_paths': <String>[],
        });
      }
      final value = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode(payload),
        request: selected.request,
      );
      final store = ImportedWorkspaceInventoryReadJournalStore(r, '/project');
      final token = await store.reserve(
        selected,
        lease: r.token,
        authorize: () {},
        settlementAuthorize: () {},
      );
      final result = await store.finish(token, observation: value);
      final summary = result.attempts.single.summary!;
      expect(summary.status, status);
      expect(summary.observedFileCount, 0);
      expect(summary.indexedFileCount, 0);
      expect(summary.indexPathsNotSeenCount, 0);
      expect(
        result.attempts.single.state,
        ImportedWorkspaceInventoryReadState.returned,
      );
      for (final secret in [
        'lib/main.dart',
        'lib/new.dart',
        '"scope_paths":',
        '"index_paths_not_seen":',
        'aggregate_bytes',
        '/project',
        'b' * 40,
      ]) {
        expect(result.encode(), isNot(contains(secret)));
      }
    }
  });

  test('maximum observed names and joint missing declaration bounds are valid metadata', () async {
    for (final allIndexed in [false, true]) {
      final r = await inventoryJournalRecords(), upstream = indexRequest();
      final names = List.generate(
        128,
        (i) => 'lib/m${i.toString().padLeft(3, '0')}.dart',
      );
      final index = ImportedIndexObservation.fromJson(
        jsonEncode(
          indexObservationData(
            upstream,
            entries: [
              for (final name in names)
                {'path': name, 'mode': '100644', 'oid': 'b' * 40},
            ],
          ),
        ),
        request: upstream,
      );
      final selected = ImportedWorkspaceInventoryStore(r).read(
        root: '/project',
        indexRequest: upstream,
        indexObservation: index,
        scopes: ['lib'],
        inventoryId: 'a' * 32,
      );
      final files = allIndexed
          ? names
          : List.generate(
              128,
              (i) => 'lib/f${i.toString().padLeft(3, '0')}.dart',
            );
      final value = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode({
          ...inventoryObservationData(selected.request),
          'files': [
            for (final name in files)
              {
                'path': name,
                'index_declaration': allIndexed ? 'indexed' : 'not_declared',
              },
          ],
          'index_paths_not_seen': allIndexed ? <String>[] : names,
        }),
        request: selected.request,
      );
      final store = ImportedWorkspaceInventoryReadJournalStore(r, '/project');
      final reservation = await store.reserve(
        selected,
        lease: r.token,
        authorize: () {},
        settlementAuthorize: () {},
      );
      final history = await store.finish(reservation, observation: value);
      final summary = history.attempts.single.summary!;
      expect(summary.observedFileCount, 128);
      expect(summary.indexedFileCount, allIndexed ? 128 : 0);
      expect(summary.indexPathsNotSeenCount, allIndexed ? 0 : 128);
      expect(history.encode(), isNot(contains('lib/m000.dart')));
      expect(history.encode(), isNot(contains('lib/f000.dart')));
    }
  });
}
