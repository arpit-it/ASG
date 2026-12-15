// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/session_proposal_request.dart';
import 'package:asg/models/session_proposal_reference.dart';
import 'package:asg/models/source_edit_proposal.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/session_proposal_request_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'approved_source_proposer_test.dart' show seed, originals, response;
import 'agent_session_store_test.dart' show selection;
import 'planning_conversation_test.dart' show project;
import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;

/// Holds admission before delegating to the real native transaction.
class GatedRequestRecords implements ConditionalRecordStorage {
  GatedRequestRecords(this.native);
  final StudioDatabase native;
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  String? getString(String key) => native.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      native.setString(key, value);
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    entered.complete();
    await release.future;
    await native.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
  }
}

const model = ModelRequestProvenance(
  model: 'Qwen3.8-27B-4bit',
  outputTokens: 4096,
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AtomicRecords records;
  late AgentSessionBinding binding;
  late SessionProposalRequestStore store;
  late String working;
  const workingKey = 'studio.generation.v1.planning';
  setUp(() async {
    records = AtomicRecords();
    await seed(records);
    final session = await AgentSessionStore(
      records,
      project,
    ).create('initial', selection(records));
    binding = AgentSessionBinding.select(
      session: session,
      projectId: project.id,
      boardTaskId: 'Tanalyze',
    );
    working = jsonEncode(
      GeneratedProject(
        directory: '/working',
        sdk: '/sdk',
        python: 'python3',
        sources: {
          for (final e in originals.entries)
            e.key: SessionProposalRequestStore.fingerprint(e.value),
        },
      ).toJson(),
    );
    await records.setString(workingKey, working);
    store = SessionProposalRequestStore(records, project.id, 'initial');
  });
  Future<SessionProposalRequest> reserve({
    Map<String, String>? source,
    void Function()? authorize,
  }) => store.reserve(
    project: project,
    binding: binding,
    workingRecord: working,
    originals: source ?? originals,
    modelRequest: model,
    authorize: authorize ?? () {},
  );
  test(
    'reservation precedes any transport and touches only exact history key',
    () async {
      final before = Map.of(records.values);
      final request = await reserve();
      expect(request.status, SessionProposalRequestStatus.reserved);
      expect(
        request.workingSha256,
        SessionProposalRequestStore.fingerprint(working),
      );
      expect(
        request.sourceSha256['lib/main.dart'],
        SessionProposalRequestStore.fingerprint(originals.values.single),
      );
      expect(
        request.sessionSha256,
        SessionProposalRequestStore.fingerprint(
          before[binding.session.storageKey]!,
        ),
      );
      expect(store.load().requests.single.toJson(), request.toJson());
      final reopened = SessionProposalRequestStore(
        records,
        project.id,
        'initial',
      );
      final retained = Map.of(records.values);
      expect(
        reopened.load().requests.single.status,
        SessionProposalRequestStatus.reserved,
      );
      expect(records.values, retained);
      expect(Map.of(records.values)..remove(store.key), before);
    },
  );
  test('reservation failures preserve every record', () async {
    for (final kind in [
      'commit',
      'cancel',
      'source',
      'working',
      'session',
      'approval',
    ]) {
      records.failCommit = kind == 'commit';
      final before = Map.of(records.values);
      if (kind == 'working') {
        records.beforeCommit = () async {
          records.values[workingKey] = '$working ';
        };
      }
      if (kind == 'session') {
        records.beforeCommit = () async {
          records.values[binding.session.storageKey] =
              '${before[binding.session.storageKey]} ';
        };
      }
      if (kind == 'approval') {
        records.beforeCommit = () async {
          records.values['studio.planApproval.v1.planning'] = '{}';
        };
      }
      await expectLater(
        reserve(
          source: kind == 'source' ? {'lib/main.dart': 'different'} : null,
          authorize: kind == 'cancel'
              ? () {
                  throw StateError('cancelled');
                }
              : null,
        ),
        throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
      );
      expect(records.values.containsKey(store.key), isFalse, reason: kind);
      records.values
        ..clear()
        ..addAll(before);
      records.beforeCommit = null;
      records.failCommit = false;
    }
  });
  test('terminal history stores fingerprints only and permits next explicit reservation', () async {
    await reserve();
    final proposal = SourceEditProposal.parse(
      jsonDecode(response()),
      originals: originals,
    );
    var authorized = 0;
    await store.finish(
      SessionProposalRequestStatus.returnedValidated,
      proposal: proposal,
      authorizeReturn: () {
        authorized++;
      },
    );
    expect(authorized, 1);
    final value = store.load().requests.single;
    expect(store.returnedOrigin, isNotNull);
    store.returnedOrigin!.requireRequest(value);
    expect(
      store.referenced(store.returnedOrigin!.reference).toJson(),
      value.toJson(),
    );
    expect(value.status, SessionProposalRequestStatus.returnedValidated);
    expect(
      value.returnedSha256.values.single,
      SessionProposalRequestStore.fingerprint(proposal.changes.single.after),
    );
    expect(records.values[store.key], isNot(contains('print(')));
    await reserve();
    await store.finish(SessionProposalRequestStatus.failedLocally);
    expect(store.load().requests.map((r) => r.number), [1, 2]);
  });
  test('outcome persistence failure leaves unresolved intent without fallback rewrite', () async {
    await reserve();
    final reserved = records.values[store.key];
    records.failCommit = true;
    await expectLater(
      store.finish(SessionProposalRequestStatus.failedLocally),
      throwsStateError,
    );
    records.failCommit = false;
    await expectLater(
      store.finish(SessionProposalRequestStatus.cancelledLocally),
      throwsStateError,
    );
    expect(records.values[store.key], reserved);
    expect(store.returnedOrigin, isNull);
    expect(
      SessionProposalRequestStore(
        records,
        project.id,
        'initial',
      ).load().requests.single.status,
      SessionProposalRequestStatus.reserved,
    );
  });
  test('changed owned reservation and return authorization cannot publish false outcome', () async {
    await reserve();
    final before = records.values[store.key]!;
    records.values[store.key] = before.replaceFirst(
      '"boardTaskId":"Tanalyze"',
      '"boardTaskId":"Ttest"',
    );
    await expectLater(
      store.finish(SessionProposalRequestStatus.failedLocally),
      throwsStateError,
    );
    records.values[store.key] = before;
    final proposal = SourceEditProposal.parse(
      jsonDecode(response()),
      originals: originals,
    );
    await expectLater(
      store.finish(
        SessionProposalRequestStatus.returnedValidated,
        proposal: proposal,
        authorizeReturn: () {
          throw StateError('withdrawn');
        },
      ),
      throwsStateError,
    );
    expect(records.values[store.key], before);
  });
  test('local cancellation can be recorded after session withdrawal without changing session', () async {
    await reserve();
    await AgentSessionStore(
      records,
      project,
    ).requestCancellation(binding.session);
    final withdrawn = Map.of(records.values);
    await store.finish(SessionProposalRequestStatus.cancelledLocally);
    expect(
      store.load().requests.single.status,
      SessionProposalRequestStatus.cancelledLocally,
    );
    expect(
      Map.of(records.values)..remove(store.key),
      Map.of(withdrawn)..remove(store.key),
    );
  });
  test('corrupt, foreign and full histories fail before reservation', () async {
    final request = await reserve();
    for (final raw in [
      '{}',
      SessionProposalRequestJournal([request])
          .encode()
          .replaceAll('"sessionId":"initial"', '"sessionId":"other"'),
      SessionProposalRequestJournal([
        for (var i = 1; i <= 32; i++)
          SessionProposalRequest.fromJson({...request.toJson(), 'number': i}),
      ]).encode(),
    ]) {
      records.values[store.key] = raw;
      final fresh = SessionProposalRequestStore(records, project.id, 'initial');
      await expectLater(
        fresh.reserve(
          project: project,
          binding: binding,
          workingRecord: working,
          originals: originals,
          modelRequest: model,
          authorize: () {},
        ),
        throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
      );
      expect(records.values[store.key], raw);
    }
  });
  test(
    'two concurrent reservations cannot append the same intent twice',
    () async {
      final gate = Completer<void>();
      var entered = 0;
      records.beforeCommit = () async {
        entered++;
        if (entered == 2) gate.complete();
        await gate.future;
      };
      final second = SessionProposalRequestStore(
        records,
        project.id,
        'initial',
      );
      final outcomes = await Future.wait([
        reserve().then((_) => true, onError: (_) => false),
        second
            .reserve(
              project: project,
              binding: binding,
              workingRecord: working,
              originals: originals,
              modelRequest: model,
              authorize: () {},
            )
            .then((_) => true, onError: (_) => false),
      ]);
      expect(outcomes.where((value) => value), hasLength(1));
      expect(store.load().requests, hasLength(1));
      expect(store.load().requests.single.number, 1);
      records.beforeCommit = null;
    },
  );

  for (final winner in [0, 1]) {
    test(
      'native initial request race retains winner $winner on reopen',
      () async {
        final root = await Directory.systemTemp.createTemp('asg-request-race-');
        final dbPath = '${root.path}/records.db';
        SharedPreferences.setMockInitialValues({});
        final preferences = await SharedPreferences.getInstance();
        var db = await databaseFactoryIo.openDatabase(dbPath);
        try {
          final first = await StudioDatabase.migrate(db, preferences);
          for (final entry in records.values.entries) {
            await first.setString(entry.key, entry.value);
          }
          // Independent caches over the real durable transaction boundary.
          final second = await StudioDatabase.migrate(db, preferences);
          final adapters = [
            GatedRequestRecords(first),
            GatedRequestRecords(second),
          ];
          final owners = [
            for (final adapter in adapters)
              SessionProposalRequestStore(adapter, project.id, 'initial'),
          ];
          final before = {
            for (final row in await StoreRef<String, String>(
              'records',
            ).find(db))
              row.key: row.value,
          };
          final outcomes = [
            for (final owner in owners)
              owner
                  .reserve(
                    project: project,
                    binding: binding,
                    workingRecord: working,
                    originals: originals,
                    modelRequest: model,
                    authorize: () {},
                  )
                  .then((_) => true, onError: (_) => false),
          ];
          await Future.wait(adapters.map((adapter) => adapter.entered.future));
          adapters[winner].release.complete();
          expect(await outcomes[winner], true);
          final winning = owners[winner].load().encode();
          adapters[1 - winner].release.complete();
          expect(await outcomes[1 - winner], false);
          // A refused reservation owns no terminal outcome or dispatch intent.
          await owners[1 - winner].finish(
            SessionProposalRequestStatus.failedLocally,
          );
          final expected = {...before, owners[winner].key: winning};
          expect({
            for (final row in await StoreRef<String, String>(
              'records',
            ).find(db))
              row.key: row.value,
          }, expected);
          await db.close();
          db = await databaseFactoryIo.openDatabase(dbPath);
          final reopened = await StudioDatabase.migrate(db, preferences);
          final history = SessionProposalRequestStore(
            reopened,
            project.id,
            'initial',
          );
          expect(history.load().requests, hasLength(1));
          expect(history.load().requests.single.number, 1);
          expect(
            history.load().requests.single.status,
            SessionProposalRequestStatus.reserved,
          );
          expect(reopened.getString(history.key), winning);
          expect({
            for (final row in await StoreRef<String, String>(
              'records',
            ).find(db))
              row.key: row.value,
          }, expected);
        } finally {
          await db.close();
          await root.delete(recursive: true);
        }
      },
    );
  }

  for (final status in [
    SessionProposalRequestStatus.failedLocally,
    SessionProposalRequestStatus.cancelledLocally,
  ]) {
    test('native stale $status outcome preserves a newer request', () async {
      final root = await Directory.systemTemp.createTemp(
        'asg-request-outcome-',
      );
      final dbPath = '${root.path}/records.db';
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      var db = await databaseFactoryIo.openDatabase(dbPath);
      try {
        final first = await StudioDatabase.migrate(db, preferences);
        for (final entry in records.values.entries) {
          await first.setString(entry.key, entry.value);
        }
        final old = SessionProposalRequestStore(first, project.id, 'initial');
        Future<SessionProposalRequest> admit(
          SessionProposalRequestStore owner,
        ) => owner.reserve(
          project: project,
          binding: binding,
          workingRecord: working,
          originals: originals,
          modelRequest: model,
          authorize: () {},
        );
        await admit(old);
        final second = await StudioDatabase.migrate(db, preferences);
        final current = SessionProposalRequestStore(
          second,
          project.id,
          'initial',
        );
        await admit(current);
        expect(old.load().requests, hasLength(1));
        expect(current.load().requests, hasLength(2));
        final before = {
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        };
        await expectLater(old.finish(status), throwsStateError);
        await expectLater(old.finish(status), throwsStateError);
        expect(old.returnedOrigin, isNull);
        expect({
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        }, before);
        // The current original owner can settle only its second request.
        await current.finish(status);
        final expected = {...before, current.key: current.load().encode()};
        expect(current.load().requests.map((r) => r.status), [
          SessionProposalRequestStatus.reserved,
          status,
        ]);
        await db.close();
        db = await databaseFactoryIo.openDatabase(dbPath);
        final reopened = await StudioDatabase.migrate(db, preferences);
        final historical = SessionProposalRequestStore(
          reopened,
          project.id,
          'initial',
        );
        expect(historical.load().requests.map((r) => r.status), [
          SessionProposalRequestStatus.reserved,
          status,
        ]);
        await historical.finish(SessionProposalRequestStatus.failedLocally);
        expect(historical.returnedOrigin, isNull);
        expect({
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        }, expected);
      } finally {
        await db.close();
        await root.delete(recursive: true);
      }
    });
  }

  test(
    'native validated return reopens exact provenance without ownership',
    () async {
      final root = await Directory.systemTemp.createTemp('asg-request-return-');
      final dbPath = '${root.path}/records.db';
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      var db = await databaseFactoryIo.openDatabase(dbPath);
      try {
        final native = await StudioDatabase.migrate(db, preferences);
        for (final entry in records.values.entries) {
          await native.setString(entry.key, entry.value);
        }
        final before = {
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        };
        final original = SessionProposalRequestStore(
          native,
          project.id,
          'initial',
        );
        await original.reserve(
          project: project,
          binding: binding,
          workingRecord: working,
          originals: originals,
          modelRequest: model,
          authorize: () {},
        );
        final proposal = SourceEditProposal.parse(
          jsonDecode(response()),
          originals: originals,
        );
        await original.finish(
          SessionProposalRequestStatus.returnedValidated,
          proposal: proposal,
          authorizeReturn: () {},
        );
        final origin = original.returnedOrigin!;
        final completed = original.load().requests.single;
        origin.requireRequest(completed);
        expect(
          completed.returnedSha256.values.single,
          SessionProposalRequestStore.fingerprint(
            proposal.changes.single.after,
          ),
        );
        final raw = native.getString(original.key)!;
        expect(raw, isNot(contains(proposal.changes.single.after)));
        final expected = {...before, original.key: raw};
        await db.close();
        db = await databaseFactoryIo.openDatabase(dbPath);
        final reopened = await StudioDatabase.migrate(db, preferences);
        final historical = SessionProposalRequestStore(
          reopened,
          project.id,
          'initial',
        );
        final reference = SessionProposalRequestReference.decode(
          origin.reference.encode(),
        );
        expect(historical.referenced(reference).toJson(), completed.toJson());
        expect(historical.returnedOrigin, isNull);
        final changed = SessionProposalRequestReference(
          projectId: reference.projectId,
          sessionId: reference.sessionId,
          number: reference.number,
          requestSha256: List.filled(64, '0').join(),
        );
        expect(() => historical.referenced(changed), throwsFormatException);
        // Historical decoding cannot acquire the original request owner.
        await historical.finish(SessionProposalRequestStatus.failedLocally);
        expect(historical.returnedOrigin, isNull);
        expect({
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        }, expected);
      } finally {
        await db.close();
        await root.delete(recursive: true);
      }
    },
  );

  test('actual native database reopen retains unresolved metadata with no replay or writes', () async {
    final root = await Directory.systemTemp.createTemp('asg-initial-request-');
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
    try {
      var native = await StudioDatabase.migrate(db, preferences);
      for (final e in records.values.entries) {
        await native.setString(e.key, e.value);
      }
      var nativeStore = SessionProposalRequestStore(
        native,
        project.id,
        'initial',
      );
      await nativeStore.reserve(
        project: project,
        binding: binding,
        workingRecord: working,
        originals: originals,
        modelRequest: model,
        authorize: () {},
      );
      final raw = native.getString(nativeStore.key);
      // A separately committed session update is invisible to this adapter's
      // cache. Returning a proposal still needs durable session/context CAS.
      final cachedSession = native.getString(binding.session.storageKey);
      await StoreRef<String, String>('records')
          .record(binding.session.storageKey)
          .put(db, jsonEncode(binding.session.requestCancellation().toJson()));
      expect(native.getString(binding.session.storageKey), cachedSession);
      await expectLater(
        nativeStore.finish(
          SessionProposalRequestStatus.returnedValidated,
          proposal: SourceEditProposal.parse(
            jsonDecode(response()),
            originals: originals,
          ),
          authorizeReturn: () {},
        ),
        throwsStateError,
      );
      expect(native.getString(nativeStore.key), raw);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      native = await StudioDatabase.migrate(db, preferences);
      nativeStore = SessionProposalRequestStore(native, project.id, 'initial');
      expect(
        nativeStore.load().requests.single.status,
        SessionProposalRequestStatus.reserved,
      );
      expect(native.getString(nativeStore.key), raw);
      expect(native.getString(workingKey), working);
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
}
