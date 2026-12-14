// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_index_read_journal.dart';
import 'package:asg/services/imported_index_read_journal_store.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_index_observation_test.dart' show indexObservationData;

class JournalFaultRecords extends ProposalRecords {
  Object? _token;
  Object get token {
    if (_token == null) {
      _token = ImportedIndexStore(this).acquire();
      addTearDown(() => ImportedIndexStore(this).release(_token!));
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
      (k) => k.startsWith(ImportedIndexReadJournalStore.prefix),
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

Future<JournalFaultRecords> journalRecords() async {
  final r = JournalFaultRecords();
  r.values.addAll((await indexRecords()).values);
  return r;
}

void main() {
  test(
    'intent and outcome CAS contain exact inputs; metadata excludes payload',
    () async {
      final r = await journalRecords();
      final selected = ImportedIndexStore(r).read('/project', 'a' * 32);
      final journal = ImportedIndexReadJournalStore(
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
        ImportedIndexReadState.reserved,
      );
      final stranger = ImportedIndexReadJournalStore(r, '/project');
      await expectLater(
        stranger.finish(
          reservation,
          localState: ImportedIndexReadState.failedLocally,
        ),
        throwsStateError,
      );
      expect(reservation.finishAttempted, false);
      final value = ImportedIndexObservation.fromJson(
        jsonEncode(indexObservationData(selected.request)),
        request: selected.request,
      );
      final result = await journal.finish(reservation, observation: value);
      expect(result.attempts.single.summary!.observationDigest, hasLength(64));
      final raw = r.values[ImportedIndexReadJournalStore.key('/project')]!;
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
        {...r.values}..remove(ImportedIndexReadJournalStore.key('/project')),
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
    final r = await journalRecords(),
        source = ImportedIndexStore(await indexRecords());
    final selected = source.read('/project', 'a' * 32);
    final journal = ImportedIndexReadJournalStore(r, '/project');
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
        localState: ImportedIndexReadState.stoppedLocally,
      ),
      throwsStateError,
    );
    expect(r.journalCalls, 1);
    final next = ImportedIndexStore(r).read('/project', 'b' * 32);
    final token = await journal.reserve(
      next,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    r.values[ImportedIndexStore.runtimeKey] = 'PRIVATE_CHANGED';
    await journal.finish(
      token,
      localState: ImportedIndexReadState.failedLocally,
    );
    expect(
      journal.load().attempts.last.state,
      ImportedIndexReadState.failedLocally,
    );
  });
  for (final after in [false, true]) {
    test(
      'reservation ${after ? 'lost acknowledgement' : 'before-write failure'} yields no capability',
      () async {
        final r = await journalRecords();
        if (after) {
          r.failAfter = 1;
        } else {
          r.failBefore = 1;
        }
        final journal = ImportedIndexReadJournalStore(r, '/project');
        final selected = ImportedIndexStore(r).read('/project', 'a' * 32);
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
        final r = await journalRecords();
        final journal = ImportedIndexReadJournalStore(r, '/project');
        final selected = ImportedIndexStore(r).read('/project', 'a' * 32);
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
            localState: ImportedIndexReadState.failedLocally,
          ),
          throwsStateError,
        );
        await expectLater(
          journal.finish(
            token,
            localState: ImportedIndexReadState.stoppedLocally,
          ),
          throwsStateError,
        );
        expect(r.journalCalls, 2);
        expect(
          journal.load().attempts.single.state,
          after
              ? ImportedIndexReadState.failedLocally
              : ImportedIndexReadState.reserved,
        );
      },
    );
  }
  test('wrong typed response consumes finish without a write', () async {
    final r = await journalRecords();
    final journal = ImportedIndexReadJournalStore(r, '/project');
    final selected = ImportedIndexStore(r).read('/project', 'a' * 32);
    final token = await journal.reserve(
      selected,
      lease: r.token,
      authorize: () {},
      settlementAuthorize: () {},
    );
    final other = ImportedIndexStore(r).read('/project', 'b' * 32).request;
    final value = ImportedIndexObservation.fromJson(
      jsonEncode(indexObservationData(other)),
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
        final r = await journalRecords();
        final journal = ImportedIndexReadJournalStore(r, '/project');
        final selected = ImportedIndexStore(r).read('/project', 'a' * 32);
        final token = await journal.reserve(
          selected,
          lease: r.token,
          authorize: () {},
          settlementAuthorize: () {},
        );
        final key = changedInput
            ? InspectedFolderStore.key
            : ImportedIndexReadJournalStore.key('/project');
        r.values[key] = 'PRIVATE_COMPETING';
        final before = Map.of(r.values);
        final value = ImportedIndexObservation.fromJson(
          jsonEncode(indexObservationData(selected.request)),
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
      ImportedIndexStore.runtimeKey: null,
      InspectedFolderStore.key: 'null',
    };
    final second = {
      ImportedIndexStore.runtimeKey: 'null',
      InspectedFolderStore.key: null,
    };
    expect(
      ImportedIndexReadJournalStore.inputDigest(first),
      isNot(ImportedIndexReadJournalStore.inputDigest(second)),
    );
    expect(
      () => ImportedIndexReadJournalStore.inputDigest({
        ...first,
        'extra': 'private',
      }),
      throwsStateError,
    );
  });
  test(
    'corrupt or wrong-root journal blocks only its own key without writes',
    () async {
      final r = await journalRecords();
      final journal = ImportedIndexReadJournalStore(r, '/project');
      final selected = ImportedIndexStore(r).read('/project', 'a' * 32);
      for (final raw in [
        'PRIVATE_CORRUPTION',
        ImportedIndexReadJournal.empty('imported-${'c' * 64}').encode(),
      ]) {
        r.values[ImportedIndexReadJournalStore.key('/project')] = raw;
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
        expect(r.values[ImportedIndexReadJournalStore.key('/project')], raw);
      }
    },
  );
  test(
    'actual invalid or replaced source token refuses even with no-op callbacks',
    () async {
      final r = await journalRecords(),
          source = ImportedIndexStore(await indexRecords());
      final journal = ImportedIndexReadJournalStore(r, '/project');
      final selected = ImportedIndexStore(r).read('/project', 'a' * 32);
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
      final original = ImportedIndexStore(r).acquire();
      final reservation = await journal.reserve(
        selected,
        lease: original,
        authorize: () {},
        settlementAuthorize: () {},
      );
      ImportedIndexStore(r).release(original);
      final replacement = ImportedIndexStore(r).acquire();
      try {
        await expectLater(
          journal.finish(
            reservation,
            localState: ImportedIndexReadState.failedLocally,
          ),
          throwsStateError,
        );
        ImportedIndexStore(r).requireLease(replacement);
        expect(r.journalCalls, 1);
      } finally {
        ImportedIndexStore(r).release(replacement);
      }
    },
  );
}
