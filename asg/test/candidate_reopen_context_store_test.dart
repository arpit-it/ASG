// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/models/candidate_reopen_context.dart';
import 'package:asg/models/candidate_verification_run.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/agent_session_admission.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/candidate_reopen_context_store.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'candidate_reopen_context_test.dart' show ReopenFixture, reopenFixture;
import 'planning_conversation_test.dart' show project;
import 'source_candidate_native_acceptance_test.dart' show IntentCheckHost;

Future<CandidateVerificationRun> startReopen(
  ReopenFixture f,
  CandidateVerificationStore journal, {
  ConditionalRecordStorage? records,
}) => journal.start(
  f.basis.prepared.copy(phase: SourceGenerationPhase.verifying),
  () {},
  reopenBasis: f.basis,
  sessionAdmission: AgentSessionRunAdmission(
    records ?? f.records,
    project,
    AgentSessionBinding.select(
      session: f.session,
      projectId: project.id,
      boardTaskId: 'Tanalyze',
    ),
  ),
);

void main() {
  for (final delivery in ['normal', 'cancelled', 'lost', 'refused']) {
    final cancellationRace = delivery == 'cancelled';
    test(
      'native acknowledgement preserves cancellation and confirmation delivery=$delivery',
      () async {
        final fixture = await reopenFixture();
        SharedPreferences.setMockInitialValues({});
        final preferences = await SharedPreferences.getInstance();
        final folder = await Directory.systemTemp.createTemp(
          'asg-native-ack-race-',
        );
        final db = await databaseFactoryIo.openDatabase(
          '${folder.path}/records.db',
        );
        SourceCandidateController? controller;
        try {
          final native = await StudioDatabase.migrate(db, preferences);
          // Baseline fixtures are copied; actual admission and both later
          // transactions use native storage, with independently stale caches.
          for (final entry in fixture.records.values.entries) {
            await native.setString(entry.key, entry.value);
          }
          final journal = CandidateVerificationStore(native, project.id);
          final started = await startReopen(fixture, journal, records: native);
          await journal.checkpoint(
            started.snapshot.copy(pendingOperation: 'resolve'),
            () {},
          );
          final pending = journal.load().runs.single;
          final owner = journal.admittedSession!;
          final otherCache = await StudioDatabase.migrate(db, preferences);
          final records = BeforeNativeAcknowledgementRecords(native)
            ..loseDelivery = delivery == 'lost'
            ..refuseCommit = delivery == 'refused';
          final host = IntentCheckHost();
          final raw = StoreRef<String, String>('records');
          Future<Map<String, String>> disk() async => {
            for (final row in await raw.find(db)) row.key: row.value,
          };
          final before = await disk();
          var callbackRan = false;
          if (cancellationRace) {
            records.beforeCommit = () async {
              callbackRan = true;
              final sessions = AgentSessionStore(otherCache, project);
              await sessions.requestCancellation(
                sessions.load(owner.sessionId)!,
              );
              expect(
                AgentSessionStore(
                  native,
                  project,
                ).load(owner.sessionId)!.cancellationRequested,
                isFalse,
                reason: 'Original cache must remain stale for the durable CAS proof.',
              );
            };
          }
          controller = SourceCandidateController(
            project: project,
            candidate: pending.snapshot,
            evidence: fixture.basis.evidence,
            records: records,
            host: host,
            publish: (_, _, _) async =>
                throw StateError('Unexpected promotion'),
            sessionBinding: AgentSessionBinding.select(
              session: owner,
              projectId: project.id,
              boardTaskId: 'Tanalyze',
            ),
          );
          await controller.acknowledgeStopped(pending);
          final after = await disk();
          final fresh = await StudioDatabase.migrate(db, preferences);
          final savedJournal = CandidateVerificationStore(fresh, project.id);
          final retained = savedJournal.load().runs.single;
          if (cancellationRace || delivery == 'refused') {
            expect(callbackRan, cancellationRace);
            expect(controller.error, contains('could not be confirmed'));
            expect(controller.error, isNot(contains('PRIVATE')));
            expect(retained.finished, isFalse);
            expect(retained.snapshot.pendingOperation, 'resolve');
            expect(retained.snapshot.steps, isEmpty);
            expect(savedJournal.acknowledgementFor(retained), isNull);
            if (cancellationRace) {
              expect(
                AgentSessionStore(
                  fresh,
                  project,
                ).load(owner.sessionId)!.cancellationRequested,
                isTrue,
              );
              expect(
                {
                  ...before.keys,
                  ...after.keys,
                }.where((key) => before[key] != after[key]).toSet(),
                {owner.storageKey},
              );
            } else {
              expect(after, before);
            }
          } else {
            expect(callbackRan, isFalse);
            if (delivery == 'lost') {
              expect(controller.error, contains('could not be confirmed'));
              expect(controller.error, isNot(contains('PRIVATE')));
            } else {
              expect(controller.error, isNull);
            }
            expect(retained.finished, isTrue);
            expect(savedJournal.acknowledgementFor(retained), isNotNull);
            expect(controller.history.single.finished, isTrue);
            expect(
              controller.acknowledgementFor(controller.history.single),
              isNotNull,
            );
            final commits = records.commitCalls;
            await controller.acknowledgeStopped(pending);
            expect(records.commitCalls, commits);
            expect(await disk(), after);
          }
          expect(
            fresh.getString('studio.generation.v1.${project.id}'),
            before['studio.generation.v1.${project.id}'],
          );
          expect(host.verifications, 0);
          expect(host.operations, isEmpty);
        } finally {
          controller?.dispose();
          await db.close();
          await folder.delete(recursive: true);
        }
      },
    );
  }

  test('admission publishes context jointly and latest loader reads without mutation', () async {
    final f = await reopenFixture();
    final journal = CandidateVerificationStore(f.records, project.id);
    final run = await startReopen(f, journal);
    final session = journal.admittedSession!;
    final before = Map.of(f.records.values);
    final store = CandidateReopenContextStore(f.records, project);
    final context = store.loadLatest(session, run.number);
    context.requireRun(run);
    expect(
      context.basis.evidence.proposal.changes.single.after,
      contains('reviewed'),
    );
    expect(f.records.values, before);
    store.requireUnchanged(context);
    expect(f.records.values, before);
    final raw = f.records.getString(context.storageKey)!;
    expect(
      () => StudioDatabase.validate(
        '${CandidateReopenContext.prefix}foreign.1',
        raw,
      ),
      throwsFormatException,
    );
    expect(
      () => StudioDatabase.validate(context.storageKey, '{private malformed'),
      throwsFormatException,
    );
    expect(f.records.getString(context.storageKey), raw);
  });

  test('failed startup and original-working race publish no partial context or run', () async {
    for (final race in [false, true]) {
      final f = await reopenFixture();
      final before = Map.of(f.records.values);
      if (race) {
        f.records.beforeCommit = () async {
          f.records.beforeCommit = null;
          f.records.values['studio.generation.v1.${project.id}'] =
              '${before['studio.generation.v1.${project.id}']} ';
        };
      } else {
        f.records.failCommit = true;
      }
      await expectLater(
        startReopen(f, CandidateVerificationStore(f.records, project.id)),
        throwsStateError,
      );
      if (race) {
        expect(
          Map.of(f.records.values)
            ..remove('studio.generation.v1.${project.id}'),
          Map.of(before)..remove('studio.generation.v1.${project.id}'),
        );
      } else {
        expect(f.records.values, before);
      }
      expect(
        f.records.getString('${CandidateReopenContext.prefix}${project.id}.1'),
        isNull,
      );
      expect(
        f.records.getString('studio.candidateChecks.v1.${project.id}'),
        isNull,
      );
    }
  });

  test('bound reopen context cannot downgrade missing history to legacy acknowledgement', () async {
    final f = await reopenFixture();
    final journal = CandidateVerificationStore(f.records, project.id);
    final run = await startReopen(f, journal);
    await journal.checkpoint(
      run.snapshot.copy(pendingOperation: 'resolve'),
      () {},
    );
    final pending = journal.load().runs.single;
    f.records.values.remove(
      'studio.agentTaskHistory.v1.${project.id}.${pending.number}',
    );
    final before = Map.of(f.records.values);
    await expectLater(
      CandidateVerificationStore(
        f.records,
        project.id,
      ).acknowledgeStopped(pending, () {}),
      throwsStateError,
    );
    expect(f.records.values, before);
  });

  test('pending checkpoint and explicit acknowledgment never rewrite context', () async {
    final f = await reopenFixture();
    final journal = CandidateVerificationStore(f.records, project.id);
    final run = await startReopen(f, journal);
    final key = '${CandidateReopenContext.prefix}${project.id}.1';
    final contextRaw = f.records.getString(key);
    await journal.checkpoint(
      run.snapshot.copy(pendingOperation: 'resolve'),
      () {},
    );
    final pending = journal.load().runs.single;
    expect(f.records.getString(key), contextRaw);
    // Supplied operator confirmation only; no actual command or cleanup claim.
    await CandidateVerificationStore(f.records, project.id).acknowledgeStopped(
      pending,
      () {},
      sessionAdmission: AgentSessionRunAdmission(
        f.records,
        project,
        AgentSessionBinding.select(
          session: journal.admittedSession!,
          projectId: project.id,
          boardTaskId: 'Tanalyze',
        ),
      ),
    );
    final after = Map.of(f.records.values);
    final context = CandidateReopenContextStore(
      f.records,
      project,
    ).loadLatest(journal.admittedSession!, 1);
    expect(context.storageKey, key);
    expect(f.records.getString(key), contextRaw);
    expect(f.records.values, after);
  });

  test('superseded immutable context refuses checkpoint and acknowledgment without rewriting it', () async {
    final f = await reopenFixture();
    final journal = CandidateVerificationStore(f.records, project.id);
    final run = await startReopen(f, journal);
    await journal.checkpoint(
      run.snapshot.copy(pendingOperation: 'resolve'),
      () {},
    );
    final pending = journal.load().runs.single;
    final key = '${CandidateReopenContext.prefix}${project.id}.1';
    f.records.values[key] = '{retained damaged context';
    final before = Map.of(f.records.values);
    await expectLater(
      journal.checkpoint(
        pending.snapshot.copy(phase: SourceGenerationPhase.failed),
        () {},
      ),
      throwsStateError,
    );
    await expectLater(
      CandidateVerificationStore(f.records, project.id).acknowledgeStopped(
        pending,
        () {},
        sessionAdmission: AgentSessionRunAdmission(
          f.records,
          project,
          AgentSessionBinding.select(
            session: journal.admittedSession!,
            projectId: project.id,
            boardTaskId: 'Tanalyze',
          ),
        ),
      ),
      throwsFormatException,
    );
    expect(f.records.values, before);
  });

  test('loader refuses missing/foreign/context/working/cancellation changes and preserves bytes', () async {
    for (final change in [
      'missing',
      'foreign',
      'working',
      'cancelled',
      'candidate',
      'history',
    ]) {
      final f = await reopenFixture();
      final journal = CandidateVerificationStore(f.records, project.id);
      await startReopen(f, journal);
      final session = journal.admittedSession!;
      final key = '${CandidateReopenContext.prefix}${project.id}.1';
      if (change == 'missing') f.records.values.remove(key);
      if (change == 'foreign') {
        final value =
            jsonDecode(f.records.getString(key)!) as Map<String, dynamic>;
        (value['basis'] as Map)['projectId'] = 'foreign';
        f.records.values[key] = jsonEncode(value);
      }
      if (change == 'working') {
        f.records.values['studio.generation.v1.${project.id}'] =
            '${f.records.values['studio.generation.v1.${project.id}']} ';
      }
      if (change == 'cancelled') {
        await AgentSessionStore(
          f.records,
          project,
        ).requestCancellation(session);
      }
      if (change == 'candidate') {
        f.records.values[journal.candidateKey] =
            '${f.records.values[journal.candidateKey]} ';
      }
      if (change == 'history') {
        f.records.values['studio.agentTaskHistory.v1.${project.id}.1'] =
            '{unreadable';
      }
      final before = Map.of(f.records.values);
      expect(
        () => CandidateReopenContextStore(
          f.records,
          project,
        ).loadLatest(session, 1),
        throwsFormatException,
      );
      expect(f.records.values, before);
    }
  });

  test('actual native database close/reopen retains admitted context and read-only projection', () async {
    final f = await reopenFixture();
    final root = await Directory.systemTemp.createTemp('asg-reopen-context-');
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
    try {
      var native = await StudioDatabase.migrate(db, preferences);
      for (final entry in f.records.values.entries) {
        await native.setString(entry.key, entry.value);
      }
      final journal = CandidateVerificationStore(native, project.id);
      final run = await startReopen(f, journal, records: native);
      final session = journal.admittedSession!;
      final key = '${CandidateReopenContext.prefix}${project.id}.1';
      final before = native.getString(key);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      native = await StudioDatabase.migrate(db, preferences);
      final context = CandidateReopenContextStore(
        native,
        project,
      ).loadLatest(session, run.number);
      expect(jsonEncode(context.toJson()), before);
      expect(native.getString(key), before);
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
}

// A deterministic delivery seam; all comparison and publication stay in the
// real native transaction. This does not simulate a separate OS process.
class BeforeNativeAcknowledgementRecords implements ConditionalRecordStorage {
  BeforeNativeAcknowledgementRecords(this.source);
  final StudioDatabase source;
  Future<void> Function()? beforeCommit;
  bool loseDelivery = false, refuseCommit = false;
  int commitCalls = 0;
  @override
  String? getString(String key) => source.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      source.setString(key, value);
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commitCalls++;
    if (refuseCommit) throw StateError('PRIVATE_ACK_COMMIT_REFUSED');
    final callback = beforeCommit;
    beforeCommit = null;
    await callback?.call();
    await source.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (loseDelivery) throw StateError('PRIVATE_ACK_DELIVERY_LOST');
  }
}
