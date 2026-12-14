// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/models/imported_workfile_read_journal.dart';
import 'package:asg/services/imported_workfile_read_journal_store.dart';
import 'package:asg/services/imported_workfile_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_index_observation_test.dart'
    show indexRequest, indexObservationData;

import 'package:asg/models/imported_index_observation.dart';

import 'imported_workfile_comparison_test.dart' show workfileObservationData;
import 'imported_linked_index_wire_test.dart' show linkedRequest;
import 'imported_linked_workfile_intent_test.dart' show observation;
import 'imported_linked_workfile_wire_test.dart' show linkedWorkfileData;

class WorkfileFaultRecords extends ProposalRecords {
  Object? _token;
  Object get token {
    if (_token == null) {
      _token = ImportedWorkfileStore(this).acquire();
      addTearDown(() => ImportedWorkfileStore(this).release(_token!));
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
      (k) => k.startsWith(ImportedWorkfileReadJournalStore.prefix),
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

Future<WorkfileFaultRecords> workfileJournalRecords() async {
  final r = WorkfileFaultRecords();
  r.values.addAll((await indexRecords()).values);
  return r;
}

ImportedWorkfileInputSnapshot workfileSelection(
  RecordStorage records,
  String id,
) {
  final request = indexRequest();
  final observation = ImportedIndexObservation.fromJson(
    jsonEncode(indexObservationData(request)),
    request: request,
  );
  return ImportedWorkfileStore(records).read(
    root: '/project',
    indexRequest: request,
    indexObservation: observation,
    paths: ['lib/main.dart'],
    comparisonId: id,
  );
}

void main() {
  test(
    'intent and outcome CAS contain exact inputs; metadata excludes payload',
    () async {
      final r = await workfileJournalRecords();
      final selected = workfileSelection(r, 'a' * 32);
      final journal = ImportedWorkfileReadJournalStore(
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
        ImportedWorkfileReadState.reserved,
      );
      final stranger = ImportedWorkfileReadJournalStore(r, '/project');
      await expectLater(
        stranger.finish(
          reservation,
          localState: ImportedWorkfileReadState.failedLocally,
        ),
        throwsStateError,
      );
      expect(reservation.finishAttempted, false);
      final value = ImportedWorkfileObservation.fromJson(
        jsonEncode(workfileObservationData(selected.request)),
        request: selected.request,
      );
      final result = await journal.finish(reservation, observation: value);
      expect(result.attempts.single.summary!.observationDigest, hasLength(64));
      final raw = r.values[ImportedWorkfileReadJournalStore.key('/project')]!;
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
        {...r.values}..remove(ImportedWorkfileReadJournalStore.key('/project')),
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
    final r = await workfileJournalRecords();
    final selected = workfileSelection(r, 'a' * 32);
    final journal = ImportedWorkfileReadJournalStore(r, '/project');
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
        localState: ImportedWorkfileReadState.stoppedLocally,
      ),
      throwsStateError,
    );
    expect(r.journalCalls, 1);
    final next = workfileSelection(r, 'b' * 32);
    final token = await journal.reserve(
      next,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    r.values[ImportedWorkfileStore.runtimeKey] = 'PRIVATE_CHANGED';
    await journal.finish(
      token,
      localState: ImportedWorkfileReadState.failedLocally,
    );
    expect(
      journal.load().attempts.last.state,
      ImportedWorkfileReadState.failedLocally,
    );
  });
  for (final after in [false, true]) {
    test(
      'reservation ${after ? 'lost acknowledgement' : 'before-write failure'} yields no capability',
      () async {
        final r = await workfileJournalRecords();
        if (after) {
          r.failAfter = 1;
        } else {
          r.failBefore = 1;
        }
        final journal = ImportedWorkfileReadJournalStore(r, '/project');
        final selected = workfileSelection(r, 'a' * 32);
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
        final r = await workfileJournalRecords();
        final journal = ImportedWorkfileReadJournalStore(r, '/project');
        final selected = workfileSelection(r, 'a' * 32);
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
            localState: ImportedWorkfileReadState.failedLocally,
          ),
          throwsStateError,
        );
        await expectLater(
          journal.finish(
            token,
            localState: ImportedWorkfileReadState.stoppedLocally,
          ),
          throwsStateError,
        );
        expect(r.journalCalls, 2);
        expect(
          journal.load().attempts.single.state,
          after
              ? ImportedWorkfileReadState.failedLocally
              : ImportedWorkfileReadState.reserved,
        );
      },
    );
  }
  test('wrong typed response consumes finish without a write', () async {
    final r = await workfileJournalRecords();
    final journal = ImportedWorkfileReadJournalStore(r, '/project');
    final selected = workfileSelection(r, 'a' * 32);
    final token = await journal.reserve(
      selected,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    final other = workfileSelection(r, 'b' * 32).request;
    final value = ImportedWorkfileObservation.fromJson(
      jsonEncode(workfileObservationData(other)),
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
        final r = await workfileJournalRecords();
        final journal = ImportedWorkfileReadJournalStore(r, '/project');
        final selected = workfileSelection(r, 'a' * 32);
        final token = await journal.reserve(
          selected,
          lease: r.token,
          authorize: () {},
          settlementAuthorize: () {},
        );
        final key = changedInput
            ? InspectedFolderStore.key
            : ImportedWorkfileReadJournalStore.key('/project');
        r.values[key] = 'PRIVATE_COMPETING';
        final before = Map.of(r.values);
        final value = ImportedWorkfileObservation.fromJson(
          jsonEncode(workfileObservationData(selected.request)),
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
      ImportedWorkfileStore.runtimeKey: null,
      InspectedFolderStore.key: 'null',
    };
    final second = {
      ImportedWorkfileStore.runtimeKey: 'null',
      InspectedFolderStore.key: null,
    };
    expect(
      ImportedWorkfileReadJournalStore.inputDigest(first),
      isNot(ImportedWorkfileReadJournalStore.inputDigest(second)),
    );
    expect(
      () => ImportedWorkfileReadJournalStore.inputDigest({
        ...first,
        'extra': 'private',
      }),
      throwsStateError,
    );
  });
  test(
    'corrupt or wrong-root journal blocks only its own key without writes',
    () async {
      final r = await workfileJournalRecords();
      final journal = ImportedWorkfileReadJournalStore(r, '/project');
      final selected = workfileSelection(r, 'a' * 32);
      for (final raw in [
        'PRIVATE_CORRUPTION',
        ImportedWorkfileReadJournal.empty('imported-${'c' * 64}').encode(),
      ]) {
        r.values[ImportedWorkfileReadJournalStore.key('/project')] = raw;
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
        expect(r.values[ImportedWorkfileReadJournalStore.key('/project')], raw);
      }
    },
  );
  test(
    'actual invalid or replaced source token refuses even with no-op callbacks',
    () async {
      final r = await workfileJournalRecords(),
          source = ImportedWorkfileStore(await indexRecords());
      final journal = ImportedWorkfileReadJournalStore(r, '/project');
      final selected = workfileSelection(r, 'a' * 32);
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
      final original = ImportedWorkfileStore(r).acquire();
      final reservation = await journal.reserve(
        selected,
        lease: original,
        authorize: () {},
        settlementAuthorize: () {},
      );
      ImportedWorkfileStore(r).release(original);
      final replacement = ImportedWorkfileStore(r).acquire();
      try {
        await expectLater(
          journal.finish(
            reservation,
            localState: ImportedWorkfileReadState.failedLocally,
          ),
          throwsStateError,
        );
        ImportedWorkfileStore(r).requireLease(replacement);
        expect(r.journalCalls, 1);
      } finally {
        ImportedWorkfileStore(r).release(replacement);
      }
    },
  );

  test('linked profile binds original index digests without persisting acquisition or file payloads', () async {
    final r = await workfileJournalRecords(), index = linkedRequest();
    final selected = ImportedWorkfileStore(r).read(
      root: '/project',
      indexRequest: index,
      indexObservation: observation(index),
      paths: ['lib/a.dart'],
      comparisonId: 'a' * 32,
    );
    final store = ImportedWorkfileReadJournalStore(r, '/project');
    final token = await store.reserve(
      selected,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    final value = ImportedWorkfileObservation.fromJson(
      jsonEncode(linkedWorkfileData(selected.request)),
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
    expect(attempt.selectedCount, 1);
    expect(attempt.summary!.returnedFileCount, 1);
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
}
