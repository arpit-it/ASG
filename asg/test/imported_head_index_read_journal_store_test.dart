// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/models/imported_head_index_read_journal.dart';
import 'package:asg/services/imported_head_index_read_journal_store.dart';
import 'package:asg/services/imported_head_index_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_workfile_comparison_test.dart'
    show workfileRequest, workfileObservationData;
import 'imported_head_index_observation_test.dart'
    show headIndexObservationData;
import 'imported_linked_head_index_intent_test.dart' as linked;
import 'imported_linked_head_index_wire_test.dart' show linkedHeadData;

class HeadFaultRecords extends ProposalRecords {
  Object? _token;
  Object get token {
    if (_token == null) {
      _token = ImportedHeadIndexStore(this).acquire();
      addTearDown(() => ImportedHeadIndexStore(this).release(_token!));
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
      (k) => k.startsWith(ImportedHeadIndexReadJournalStore.prefix),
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

Future<HeadFaultRecords> headJournalRecords() async {
  final r = HeadFaultRecords();
  r.values.addAll((await indexRecords()).values);
  return r;
}

ImportedHeadIndexInputSnapshot headSelection(RecordStorage records, String id) {
  final request = workfileRequest();
  final observation = ImportedWorkfileObservation.fromJson(
    jsonEncode(workfileObservationData(request)),
    request: request,
  );
  return ImportedHeadIndexStore(records).read(
    root: '/project',
    workfileRequest: request,
    workfileObservation: observation,
    readId: id,
  );
}

void main() {
  test(
    'intent and outcome CAS contain exact inputs; metadata excludes payload',
    () async {
      final r = await headJournalRecords();
      final selected = headSelection(r, 'a' * 32);
      final journal = ImportedHeadIndexReadJournalStore(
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
        ImportedHeadIndexReadState.reserved,
      );
      final stranger = ImportedHeadIndexReadJournalStore(r, '/project');
      await expectLater(
        stranger.finish(
          reservation,
          localState: ImportedHeadIndexReadState.failedLocally,
        ),
        throwsStateError,
      );
      expect(reservation.finishAttempted, false);
      final value = ImportedHeadIndexObservation.fromJson(
        jsonEncode(headIndexObservationData(selected.request)),
        request: selected.request,
      );
      final result = await journal.finish(reservation, observation: value);
      expect(result.attempts.single.summary!.observationDigest, hasLength(64));
      final raw = r.values[ImportedHeadIndexReadJournalStore.key('/project')]!;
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
          ..remove(ImportedHeadIndexReadJournalStore.key('/project')),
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
    final r = await headJournalRecords();
    final selected = headSelection(r, 'a' * 32);
    final journal = ImportedHeadIndexReadJournalStore(r, '/project');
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
        localState: ImportedHeadIndexReadState.stoppedLocally,
      ),
      throwsStateError,
    );
    expect(r.journalCalls, 1);
    final next = headSelection(r, 'b' * 32);
    final token = await journal.reserve(
      next,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    r.values[ImportedHeadIndexStore.runtimeKey] = 'PRIVATE_CHANGED';
    await journal.finish(
      token,
      localState: ImportedHeadIndexReadState.failedLocally,
    );
    expect(
      journal.load().attempts.last.state,
      ImportedHeadIndexReadState.failedLocally,
    );
  });
  for (final after in [false, true]) {
    test(
      'reservation ${after ? 'lost acknowledgement' : 'before-write failure'} yields no capability',
      () async {
        final r = await headJournalRecords();
        if (after) {
          r.failAfter = 1;
        } else {
          r.failBefore = 1;
        }
        final journal = ImportedHeadIndexReadJournalStore(r, '/project');
        final selected = headSelection(r, 'a' * 32);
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
        final r = await headJournalRecords();
        final journal = ImportedHeadIndexReadJournalStore(r, '/project');
        final selected = headSelection(r, 'a' * 32);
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
            localState: ImportedHeadIndexReadState.failedLocally,
          ),
          throwsStateError,
        );
        await expectLater(
          journal.finish(
            token,
            localState: ImportedHeadIndexReadState.stoppedLocally,
          ),
          throwsStateError,
        );
        expect(r.journalCalls, 2);
        expect(
          journal.load().attempts.single.state,
          after
              ? ImportedHeadIndexReadState.failedLocally
              : ImportedHeadIndexReadState.reserved,
        );
      },
    );
  }
  test('wrong typed response consumes finish without a write', () async {
    final r = await headJournalRecords();
    final journal = ImportedHeadIndexReadJournalStore(r, '/project');
    final selected = headSelection(r, 'a' * 32);
    final token = await journal.reserve(
      selected,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    final other = headSelection(r, 'b' * 32).request;
    final value = ImportedHeadIndexObservation.fromJson(
      jsonEncode(headIndexObservationData(other)),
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
        final r = await headJournalRecords();
        final journal = ImportedHeadIndexReadJournalStore(r, '/project');
        final selected = headSelection(r, 'a' * 32);
        final token = await journal.reserve(
          selected,
          lease: r.token,
          authorize: () {},
          settlementAuthorize: () {},
        );
        final key = changedInput
            ? InspectedFolderStore.key
            : ImportedHeadIndexReadJournalStore.key('/project');
        r.values[key] = 'PRIVATE_COMPETING';
        final before = Map.of(r.values);
        final value = ImportedHeadIndexObservation.fromJson(
          jsonEncode(headIndexObservationData(selected.request)),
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
      ImportedHeadIndexStore.runtimeKey: null,
      InspectedFolderStore.key: 'null',
    };
    final second = {
      ImportedHeadIndexStore.runtimeKey: 'null',
      InspectedFolderStore.key: null,
    };
    expect(
      ImportedHeadIndexReadJournalStore.inputDigest(first),
      isNot(ImportedHeadIndexReadJournalStore.inputDigest(second)),
    );
    expect(
      () => ImportedHeadIndexReadJournalStore.inputDigest({
        ...first,
        'extra': 'private',
      }),
      throwsStateError,
    );
  });
  test(
    'corrupt or wrong-root journal blocks only its own key without writes',
    () async {
      final r = await headJournalRecords();
      final journal = ImportedHeadIndexReadJournalStore(r, '/project');
      final selected = headSelection(r, 'a' * 32);
      for (final raw in [
        'PRIVATE_CORRUPTION',
        ImportedHeadIndexReadJournal.empty('imported-${'c' * 64}').encode(),
      ]) {
        r.values[ImportedHeadIndexReadJournalStore.key('/project')] = raw;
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
          r.values[ImportedHeadIndexReadJournalStore.key('/project')],
          raw,
        );
      }
    },
  );
  test(
    'actual invalid or replaced source token refuses even with no-op callbacks',
    () async {
      final r = await headJournalRecords(),
          source = ImportedHeadIndexStore(await indexRecords());
      final journal = ImportedHeadIndexReadJournalStore(r, '/project');
      final selected = headSelection(r, 'a' * 32);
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
      final original = ImportedHeadIndexStore(r).acquire();
      final reservation = await journal.reserve(
        selected,
        lease: original,
        authorize: () {},
        settlementAuthorize: () {},
      );
      ImportedHeadIndexStore(r).release(original);
      final replacement = ImportedHeadIndexStore(r).acquire();
      try {
        await expectLater(
          journal.finish(
            reservation,
            localState: ImportedHeadIndexReadState.failedLocally,
          ),
          throwsStateError,
        );
        ImportedHeadIndexStore(r).requireLease(replacement);
        expect(r.journalCalls, 1);
      } finally {
        ImportedHeadIndexStore(r).release(replacement);
      }
    },
  );

  test('linked profile binds original index digests without persisting acquisition or file payloads', () async {
    final r = await headJournalRecords(), index = linked.parent();
    final selected = ImportedHeadIndexStore(r).read(
      root: '/project',
      workfileRequest: index,
      workfileObservation: linked.value(index),
      readId: 'a' * 32,
      commonRoot: '/common',
    );
    final store = ImportedHeadIndexReadJournalStore(r, '/project');
    final token = await store.reserve(
      selected,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    final value = ImportedHeadIndexObservation.fromJson(
      jsonEncode(linkedHeadData(selected.request)),
      request: selected.request,
    );
    final result = await store.finish(token, observation: value);
    final attempt = result.attempts.single;
    expect(attempt.linked, true);
    expect(attempt.workfileRequestDigest, index.digest);
    expect(
      attempt.workfileObservationDigest,
      selected.request.workfileObservationDigest,
    );
    expect(attempt.selectedCount, 2);
    expect(attempt.summary!.returnedFileCount, 2);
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
  test('raw semantic contradictions fail existing parser before a typed finish capability exists', () async {
    final r = await headJournalRecords();
    final selected = headSelection(r, 'a' * 32);
    final request = selected.request,
        data = headIndexObservationData(selected.request);
    final file = Map<String, Object?>.from(
      (data['files'] as List).first as Map,
    );
    final variants = <Map<String, Object?>>[
      {
        ...data,
        'files': [
          {...file, 'index_matches_tree': false},
        ],
      },
      {
        ...data,
        'files': [
          {...file, 'working_bytes_match_tree': false},
        ],
      },
      {
        ...data,
        'files': [
          {...file, 'working_executable_matches_tree': false},
        ],
      },
      {
        ...data,
        'files': [
          {...file, 'tree_oid': null},
        ],
      },
      {
        ...data,
        'files': [
          {...file, 'tree_oid': null, 'tree_mode': null},
        ],
      },
      {...data, 'object_count': 5},
      {...data, 'object_bytes': 101},
      {...data, 'head_form': 'symbolic', 'declared_ref': 'refs/heads/main'},
      {...data, 'head_form': 'direct_oid', 'declared_ref': 'refs/heads/main'},
    ];
    final journal = ImportedHeadIndexReadJournalStore(r, '/project');
    final reservation = await journal.reserve(
      selected,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    final raw = r.values[ImportedHeadIndexReadJournalStore.key('/project')];
    for (final payload in variants) {
      expect(
        () => ImportedHeadIndexObservation.fromJson(
          jsonEncode(payload),
          request: request,
        ),
        throwsFormatException,
      );
    }
    expect(reservation.finishAttempted, false);
    expect(r.journalCalls, 1);
    expect(r.values[ImportedHeadIndexReadJournalStore.key('/project')], raw);
  });
  test('valid foreign common-root typed response consumes original finish without adopting scope', () async {
    final r = await headJournalRecords(), parent = linked.parent();
    final selected = ImportedHeadIndexStore(r).read(
      root: '/project',
      workfileRequest: parent,
      workfileObservation: linked.value(parent),
      readId: 'a' * 32,
      commonRoot: '/common',
    );
    final otherParent = linked.parent(
      metadata: '/other/worktrees/owned',
      nonce: 'e',
    );
    final other = ImportedHeadIndexStore(r).read(
      root: '/project',
      workfileRequest: otherParent,
      workfileObservation: linked.value(otherParent),
      readId: 'b' * 32,
      commonRoot: '/other',
    );
    final response = ImportedHeadIndexObservation.fromJson(
      jsonEncode(linkedHeadData(other.request)),
      request: other.request,
    );
    final journal = ImportedHeadIndexReadJournalStore(r, '/project');
    final reservation = await journal.reserve(
      selected,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    final before = Map.of(r.values);
    await expectLater(
      journal.finish(reservation, observation: response),
      throwsFormatException,
    );
    expect(reservation.finishAttempted, true);
    expect(r.values, before);
    expect(r.journalCalls, 1);
    await expectLater(
      journal.finish(
        reservation,
        localState: ImportedHeadIndexReadState.failedLocally,
      ),
      throwsStateError,
    );
    final inputs = {
      ImportedHeadIndexStore.runtimeKey: r.getString(
        ImportedHeadIndexStore.runtimeKey,
      ),
      InspectedFolderStore.key: r.getString(InspectedFolderStore.key),
    };
    expect(
      ImportedHeadIndexReadJournalStore.inputDigest(
        inputs,
        commonRoot: '/common',
      ),
      isNot(
        ImportedHeadIndexReadJournalStore.inputDigest(
          inputs,
          commonRoot: '/other',
        ),
      ),
    );
    expect(
      ImportedHeadIndexReadJournalStore.inputDigest(inputs),
      isNot(
        ImportedHeadIndexReadJournalStore.inputDigest(
          inputs,
          commonRoot: 'null',
        ),
      ),
    );
    for (final secret in [
      '/common',
      '/other',
      'worktrees',
      'lib/a.dart',
      'test/z.dart',
    ]) {
      expect(journal.load().encode(), isNot(contains(secret)));
    }
  });

  test('typed observed maximum totals and refused stopped zero summaries are bounded', () async {
    for (final status in ImportedHeadIndexStatus.values) {
      final r = await headJournalRecords();
      final selected = headSelection(r, 'a' * 32);
      final request = selected.request;
      final payload = <String, Object?>{
        ...headIndexObservationData(request),
        'status': status.name,
      };
      if (status == ImportedHeadIndexStatus.observed) {
        payload['object_count'] = 70;
        payload['object_bytes'] = 262144;
        payload['object_acquisition'] = {
          ...payload['object_acquisition'] as Map,
          'loose_object_count': 70,
          'expanded_bytes': 262144,
        };
      } else {
        payload.addAll({
          'reason': status == ImportedHeadIndexStatus.stopped
              ? 'stopped'
              : 'unavailable',
          'files': <Object>[],
          'object_count': 0,
          'object_bytes': 0,
          'object_acquisition': null,
          for (final key in [
            'acquisition',
            'reference_acquisition',
            'head_form',
            'declared_ref',
            'head_oid',
            'tree_oid',
            'index_sha256',
          ])
            key: null,
        });
      }
      final value = ImportedHeadIndexObservation.fromJson(
        jsonEncode(payload),
        request: request,
      );
      final store = ImportedHeadIndexReadJournalStore(r, '/project');
      final reservation = await store.reserve(
        selected,
        lease: r.token,
        authorize: () {},
        settlementAuthorize: () {},
      );
      final result = await store.finish(reservation, observation: value),
          summary = result.attempts.single.summary!;
      expect(summary.status, status);
      expect(
        summary.returnedFileCount,
        status == ImportedHeadIndexStatus.observed ? 1 : 0,
      );
      expect(
        summary.objectCount,
        status == ImportedHeadIndexStatus.observed ? 70 : 0,
      );
      expect(
        summary.objectBytes,
        status == ImportedHeadIndexStatus.observed ? 262144 : 0,
      );
      for (final secret in [
        '/project',
        'lib/file0.dart',
        'a' * 40,
        'refs/heads',
        '"object_acquisition":',
        'raw_blob',
      ]) {
        expect(result.encode(), isNot(contains(secret)));
      }
    }
  });
  test('valid legacy-profile typed response cannot adopt the current reserved profile', () async {
    final r = await headJournalRecords();
    final selected = headSelection(r, 'a' * 32);
    final json =
        jsonDecode(selected.request.requestJson) as Map<String, dynamic>;
    json['version'] = 1;
    json.remove('object_profile');
    final legacy = ImportedHeadIndexRequest.restore(jsonEncode(json));
    expect(legacy.supportsPackedObjects, false);
    expect(selected.request.supportsPackedObjects, true);
    final response = ImportedHeadIndexObservation.fromJson(
      jsonEncode(headIndexObservationData(legacy)),
      request: legacy,
    );
    final store = ImportedHeadIndexReadJournalStore(r, '/project');
    final reservation = await store.reserve(
      selected,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    final before = Map.of(r.values);
    await expectLater(
      store.finish(reservation, observation: response),
      throwsFormatException,
    );
    expect(reservation.finishAttempted, true);
    expect(r.journalCalls, 1);
    expect(r.values, before);
  });
}
