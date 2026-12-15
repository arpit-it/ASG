// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/models/approved_source_proposal.dart';
import 'package:asg/models/source_edit_proposal.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/models/candidate_verification_run.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/agent_execution_checkpoint_store.dart';
import 'package:asg/models/agent_execution_checkpoint.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'approved_source_proposer_test.dart' show seed;
import 'planning_conversation_test.dart' show project;
import 'source_generation_controller_test.dart' show FixtureHost;
import 'candidate_failure_test.dart' show failure;
import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;

void main() {
  for (final operation in ['progress', 'complete', 'stop', 'acknowledge']) {
    test('ambiguous execution checkpoint refuses journal $operation', () async {
      final records = AtomicRecords();
      final store = CandidateVerificationStore(records, 'p');
      final initial = failure().copy(
        phase: SourceGenerationPhase.verifying,
        steps: [],
        pendingOperation: operation == 'progress' ? '' : 'resolve',
      );
      final run = await store.start(initial, () {});
      final key =
          'studio.agentExecution.v1.${run.dispatchId!.split(':').first}';
      final original = records.values[key]!;
      records.values[key] = original.replaceFirst(
        '"phase":',
        '"phase":"cancelled","phase":',
      );
      final before = Map.of(records.values);
      var authorized = false;
      var commits = 0;
      records.beforeCommit = () async {
        commits++;
      };
      final pending = () async {
        if (operation == 'progress') {
          await store.checkpoint(initial.copy(pendingOperation: 'resolve'), () {
            authorized = true;
          });
        } else if (operation == 'complete') {
          await store.checkpoint(failure(), () {
            authorized = true;
          }, finished: true);
        } else if (operation == 'stop') {
          await store.requestStop(DateTime.now().toUtc());
        } else {
          await store.acknowledgeStopped(run, () {
            authorized = true;
          });
        }
      }();
      await expectLater(pending, throwsFormatException);
      expect(authorized, isFalse);
      expect(commits, 0);
      expect(records.values, before);
    });
  }
  TestWidgetsFlutterBinding.ensureInitialized();
  Map<String, dynamic> timestampRun(String text) => {
    'number': 1,
    'startedAt': text,
    'snapshot': failure().toJson(),
    'finished': true,
  };

  test(
    'impossible saved timestamp components refuse without changing records',
    () {
      final records = AtomicRecords();
      final store = CandidateVerificationStore(records, 'p');
      for (final text in [
        '2026-02-31T00:00:00Z',
        '2026-02-29T00:00:00Z',
        '1900-02-29T00:00:00Z',
        '2100-02-29T00:00:00Z',
        '2026-04-31T00:00:00Z',
        '2026-00-01T00:00:00Z',
        '2026-13-01T00:00:00Z',
        '2026-01-00T00:00:00Z',
        '2026-01-32T00:00:00Z',
        '20260132T000000Z',
        '2026-01-01T25:00:00Z',
        '2026-01-01T24:01:00Z',
        '2026-01-01T24:00:00.0000001Z',
        '2026-01-01T00:60:00Z',
        '2026-01-01T00:00:60Z',
        '2026-01-01T00:00:00+24:00',
        '2026-01-01T00:00:00-00:60',
        '2026-01-01T00:00:00+99',
        'PRIVATE_INVALID_TIMESTAMP',
        '2026-01-01T00:00:00',
      ]) {
        records.values[store.key] = jsonEncode({
          'version': 1,
          'runs': [timestampRun(text)],
        });
        final before = Map.of(records.values);
        expect(
          store.load,
          throwsA(
            isA<FormatException>().having(
              (error) => error.toString(),
              'private diagnostic',
              isNot(contains(text)),
            ),
          ),
          reason: text,
        );
        expect(records.values, before, reason: text);
      }
    },
  );

  test(
    'valid legacy timestamp syntax retains UTC conversion and precision',
    () {
      for (final text in [
        '2024-02-29T00Z',
        '2000-02-29T00z',
        '1900-02-28T23:59:59.123456789Z',
        '20260228T235959Z',
        '2026-02-28 23:59:59 Z',
        '2026-02-28T23:59:59,123456789z',
        '+002026-02-28T23:59:59+02:30',
        '-000004-02-29T12:00:00Z',
        '0000-02-29T00Z',
        '2026-12-31T24:00:00.000000000Z',
        '2026-12-31T23:59:59-23:59',
        '2026-02-28T00-00',
        '+275760-09-13T00:00:00Z',
        '-271821-04-20T00:00:00Z',
      ]) {
        final value = CandidateVerificationRun.fromJson(timestampRun(text));
        expect(value.startedAt, DateTime.parse(text), reason: text);
        expect(value.startedAt.isUtc, isTrue, reason: text);
        expect(
          CandidateVerificationRun.fromJson(value.toJson()).startedAt,
          value.startedAt,
          reason: text,
        );
      }
    },
  );

  test('controller marks impossible journal time unavailable and retains raw evidence', () async {
    final records = AtomicRecords();
    await seed(records);
    final store = CandidateVerificationStore(records, project.id);
    records.values[store.key] = jsonEncode({
      'version': 1,
      'runs': [timestampRun('2026-02-31T00:00:00Z')],
    });
    final before = Map.of(records.values);
    final host = FixtureHost();
    final approval = PlanApprovalStore(records).load(project.id)!;
    final controller = SourceCandidateController(
      project: project,
      candidate: failure(),
      records: records,
      host: host,
      evidence: ApprovedSourceProposal(
        projectId: project.id,
        boardTaskId: 'Tanalyze',
        approval: approval,
        proposal: SourceEditProposal.parse(
          {
            'summary': 'Change',
            'changes': [
              {'path': 'lib/main.dart', 'before': 'a', 'after': 'b'},
            ],
          },
          originals: {'lib/main.dart': 'a'},
        ),
      ),
      publish: (_, _, _) => throw StateError('History cannot publish'),
    );
    addTearDown(controller.dispose);
    expect(controller.historyError, isNotNull);
    expect(controller.history, isEmpty);
    expect(records.values, before);
    expect(host.verifications, 0);
  });

  test(
    'recovery action commits atomically and never replaces existing evidence',
    () async {
      final records = AtomicRecords();
      final store = CandidateVerificationStore(records, 'p');
      final run = await store.start(
        failure().copy(steps: [], pendingOperation: 'resolve'),
        () {},
      );
      final key =
          '${CandidateVerificationStore.recoveryPrefix}${run.dispatchId}';
      final before = Map.of(records.values);
      records.failCommit = true;
      await expectLater(store.acknowledgeStopped(run, () {}), throwsStateError);
      expect(records.values, before);
      records.failCommit = false;
      records.values[key] = '{private-corrupt';
      final corrupt = Map.of(records.values);
      await expectLater(store.acknowledgeStopped(run, () {}), throwsStateError);
      expect(records.values, corrupt);
      records.values.remove(key);
      await store.acknowledgeStopped(run, () {});
      final stopped = store.load().runs.single;
      final action = store.acknowledgementFor(stopped)!;
      expect(action.matches('p', stopped), isTrue);
      expect(
        () => StudioDatabase.validate(
          '${CandidateVerificationStore.recoveryPrefix}wrong:3',
          jsonEncode(action.toJson()),
        ),
        throwsFormatException,
      );
      expect(stopped.snapshot.steps, isEmpty);
      expect(stopped.snapshot.pendingOperation, 'resolve');
      expect(records.getString(store.candidateKey), before[store.candidateKey]);
      expect(
        jsonDecode(
          records.getString('studio.agentExecution.v1.candidate-p-1')!,
        )['phase'],
        'awaitingApproval',
      );
      final saved = Map.of(records.values);
      await expectLater(store.acknowledgeStopped(run, () {}), throwsStateError);
      expect(records.values, saved);
      records.values[key] = '{private-corrupt';
      try {
        store.acknowledgementFor(stopped);
        fail('Expected unreadable evidence');
      } on FormatException catch (error) {
        expect(error.source, isNull);
        expect('$error', isNot(contains('private-corrupt')));
      }
    },
  );

  test('Stop intent is immutable and leaves journal, checkpoint and actual exits separate', () async {
    final records = AtomicRecords();
    final store = CandidateVerificationStore(records, 'p');
    final run = await store.start(
      failure().copy(steps: [], pendingOperation: 'resolve'),
      () {},
    );
    final before = Map<String, String>.of(records.values);
    final requestedAt = DateTime.now().toUtc();
    final request = await store.requestStop(requestedAt);
    expect(request!.matches('p', run), isTrue);
    for (final entry in before.entries) {
      expect(records.values[entry.key], entry.value);
    }
    expect(records.values.length, before.length + 1);
    expect(
      (await store.requestStop(requestedAt.add(const Duration(days: 1))))!
          .requestedAt,
      requestedAt,
    );
    await store.checkpoint(failure(exitCode: 65), () {}, finished: true);
    final finalRun = store.load().runs.single;
    expect(finalRun.snapshot.steps.last.exitCode, 65);
    expect(finalRun.snapshot.steps.last.cancelled, isFalse);
    expect(store.stopRequestFor(finalRun)!.requestedAt, requestedAt);
    expect(
      () => StudioDatabase.validate(
        'studio.candidateStop.v1.wrong:3',
        jsonEncode(request.toJson()),
      ),
      throwsFormatException,
    );
  });

  test('pending progress orders before Stop intent and failures do not poison the queue', () async {
    final records = AtomicRecords();
    final store = CandidateVerificationStore(records, 'p');
    await store.start(
      failure().copy(steps: [], pendingOperation: 'resolve'),
      () {},
    );
    final gate = Completer<void>();
    final entered = Completer<void>();
    records.beforeCommit = () async {
      records.beforeCommit = null;
      entered.complete();
      await gate.future;
    };
    final progress = store.checkpoint(
      failure(
        operation: 'resolve',
        exitCode: 0,
      ).copy(pendingOperation: 'analyze'),
      () {},
    );
    await entered.future;
    final stop = store.requestStop(DateTime.now().toUtc());
    await Future<void>.delayed(Duration.zero);
    expect(
      records.values.keys.where(
        (key) => key.startsWith(CandidateVerificationStore.stopPrefix),
      ),
      isEmpty,
    );
    gate.complete();
    await progress;
    await stop;
    expect(store.stopRequestFor(store.load().runs.single), isNotNull);
    final another = CandidateVerificationStore(records, 'other');
    await another.start(failure(), () {});
    final before = Map.of(records.values);
    records.failCommit = true;
    await expectLater(
      another.requestStop(DateTime.now().toUtc()),
      throwsStateError,
    );
    expect(records.values, before);
    records.failCommit = false;
    expect(await another.requestStop(DateTime.now().toUtc()), isNotNull);
  });

  test(
    'superseded sessions and changed inputs cannot attach Stop to another run',
    () async {
      final records = AtomicRecords();
      final old = CandidateVerificationStore(records, 'p');
      await old.start(failure().copy(steps: [], pendingOperation: ''), () {});
      final current = CandidateVerificationStore(records, 'p');
      await current.start(
        failure().copy(steps: [], pendingOperation: 'resolve'),
        () {},
      );
      final before = Map.of(records.values);
      await expectLater(
        old.requestStop(DateTime.now().toUtc()),
        throwsStateError,
      );
      expect(records.values, before);
      await current.checkpoint(failure().copy(sdk: '/changed'), () {});
      await expectLater(
        current.requestStop(DateTime.now().toUtc()),
        throwsStateError,
      );
      expect(
        records.values.keys.where(
          (key) => key.startsWith(CandidateVerificationStore.stopPrefix),
        ),
        isEmpty,
      );
    },
  );

  test(
    'reused store does not annotate a previous run when new startup fails',
    () async {
      final records = AtomicRecords();
      final store = CandidateVerificationStore(records, 'p');
      await store.start(failure(), () {});
      await store.checkpoint(failure(), () {}, finished: true);
      final before = Map.of(records.values);
      records.failCommit = true;
      await expectLater(store.start(failure(), () {}), throwsStateError);
      records.failCommit = false;
      expect(await store.requestStop(DateTime.now().toUtc()), isNull);
      expect(records.values, before);
    },
  );

  test('late Stop cannot attach to another or later execution state', () async {
    final records = AtomicRecords();
    final store = CandidateVerificationStore(records, 'p');
    final run = await store.start(failure(), () {});
    await store.checkpoint(failure(), () {}, finished: true);
    final key = 'studio.agentExecution.v1.${run.dispatchId!.split(':').first}';
    final original = jsonDecode(records.values[key]!) as Map<String, dynamic>;
    for (final changed in [
      {...original, 'taskId': 'other-task'},
      {...original, 'revision': 7},
    ]) {
      records.values[key] = jsonEncode(changed);
      final before = Map.of(records.values);
      await expectLater(
        store.requestStop(DateTime.now().toUtc()),
        // A corrupt key/task identity now refuses at strict wire decoding;
        // a valid but later execution still fails the lifecycle comparison.
        changed['taskId'] != original['taskId']
            ? throwsFormatException
            : throwsStateError,
      );
      expect(records.values, before);
    }
  });

  test('failed startup has no dispatch to annotate', () async {
    final records = AtomicRecords()..failCommit = true;
    final store = CandidateVerificationStore(records, 'p');
    final starting = expectLater(
      store.start(failure(), () {}),
      throwsStateError,
    );
    final stop = store.requestStop(DateTime.now().toUtc());
    await starting;
    expect(await stop, isNull);
    expect(records.values, isEmpty);
  });

  test(
    'Stop parser errors redact payloads without replacing evidence',
    () async {
      final records = AtomicRecords();
      final store = CandidateVerificationStore(records, 'p');
      final run = await store.start(failure(), () {});
      final key = '${CandidateVerificationStore.stopPrefix}${run.dispatchId}';
      records.values[key] = '{private malformed stop';
      try {
        store.stopRequestFor(run);
        fail('Malformed evidence accepted');
      } on FormatException catch (error) {
        expect(error.source, isNull);
      }
      expect(records.values[key], '{private malformed stop');
    },
  );

  test('native Stop intent reopens and corrupt evidence stays isolated and preserved', () async {
    SharedPreferences.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp(
      'asg-stop-intent-db-',
    );
    final filename = '${directory.path}/records.db';
    var db = await databaseFactoryIo.openDatabase(filename);
    try {
      var records = await StudioDatabase.migrate(
        db,
        await SharedPreferences.getInstance(),
      );
      final store = CandidateVerificationStore(records, 'p');
      final run = await store.start(
        failure().copy(steps: [], pendingOperation: 'resolve'),
        () {},
      );
      final request = await store.requestStop(DateTime.now().toUtc());
      final journal = records.getString(store.key);
      final stopKey =
          '${CandidateVerificationStore.stopPrefix}${run.dispatchId}';
      await db.close();
      db = await databaseFactoryIo.openDatabase(filename);
      records = await StudioDatabase.migrate(
        db,
        await SharedPreferences.getInstance(),
      );
      final reopened = CandidateVerificationStore(records, 'p');
      expect(
        reopened.stopRequestFor(reopened.load().runs.single)!.toJson(),
        request!.toJson(),
      );
      expect(records.getString(store.key), journal);
      await expectLater(reopened.start(failure(), () {}), throwsStateError);
      await StoreRef<String, String>('records')
          .record(stopKey)
          .put(db, '{retained corrupt');
      await db.close();
      db = await databaseFactoryIo.openDatabase(filename);
      records = await StudioDatabase.migrate(
        db,
        await SharedPreferences.getInstance(),
      );
      expect(
        () => CandidateVerificationStore(records, 'p').stopRequestFor(run),
        throwsFormatException,
      );
      expect(
        CandidateVerificationStore(records, 'p').load().runs.single.finished,
        isFalse,
      );
      expect(
        await StoreRef<String, String>('records').record(stopKey).get(db),
        '{retained corrupt',
      );
    } finally {
      await db.close();
      await directory.delete(recursive: true);
    }
  });

  test('atomic reservation/checkpoints retain exit evidence and refuse stale writers', () async {
    final records = AtomicRecords();
    final first = CandidateVerificationStore(records, 'p');
    final second = CandidateVerificationStore(records, 'p');
    final pending = failure().copy(steps: [], pendingOperation: '');
    await first.start(pending, () {});
    await second.start(pending, () {});
    final preserved = Map.of(records.values);
    await expectLater(
      first.checkpoint(failure(), () {}, finished: true),
      throwsStateError,
    );
    expect(records.values, preserved);
    await second.checkpoint(failure(), () {}, finished: true);
    final runs = second.load().runs;
    expect(runs.map((run) => run.number), [1, 2]);
    expect(runs.first.finished, isFalse);
    expect(runs.first.snapshot.pendingOperation, isEmpty);
    expect(runs.last.snapshot.steps.last.exitCode, 1);
    expect(runs.last.snapshot.steps.last.output, contains('line 2'));
    expect(runs.last.finished, isTrue);
  });

  test(
    'failed atomic writes and authorization leave both records unchanged',
    () async {
      final records = AtomicRecords();
      final store = CandidateVerificationStore(records, 'p');
      records.failCommit = true;
      await expectLater(store.start(failure(), () {}), throwsStateError);
      expect(records.values, isEmpty);
      records.failCommit = false;
      await expectLater(
        store.start(failure(), () => throw StateError('withdrawn')),
        throwsStateError,
      );
      expect(records.values, isEmpty);
      await store.start(failure(), () {});
      final before = Map.of(records.values);
      records.failCommit = true;
      await expectLater(
        store.checkpoint(failure(), () {}, finished: true),
        throwsStateError,
      );
      expect(records.values, before);
    },
  );

  test(
    'more than 32 runs retain evidence and malformed journals fail closed',
    () async {
      final records = AtomicRecords();
      final store = CandidateVerificationStore(records, 'p');
      for (var i = 0; i < 33; i++) {
        final writer = CandidateVerificationStore(records, 'p');
        await writer.start(failure(), () {});
        await writer.checkpoint(failure(), () {}, finished: true);
      }
      expect(store.load().runs.length, 33);
      await store.start(failure(), () {});
      expect(store.load().runs.length, 34);
      final before = records.values[store.key];
      final raw = jsonDecode(before!) as Map<String, dynamic>;
      for (final invalid in [
        {...raw, 'version': 1.0},
        {...raw, 'version': 2},
        {...raw, 'extra': true},
        {
          ...raw,
          'runs': [
            {...((raw['runs'] as List).first as Map), 'number': 2},
          ],
        },
      ]) {
        expect(
          () => CandidateVerificationJournal.fromJson(invalid),
          throwsFormatException,
        );
      }
    },
  );

  for (final missing in [true, false]) {
    for (final duringCommit in [false, true]) {
      test(
        'progress refuses changed execution (missing: $missing, during commit: $duringCommit)',
        () async {
          final records = AtomicRecords();
          final store = CandidateVerificationStore(records, 'p');
          final initial = failure().copy(
            phase: SourceGenerationPhase.verifying,
            steps: [],
            pendingOperation: '',
          );
          final run = await store.start(initial, () {});
          final task = run.dispatchId!.split(':').first;
          final executionKey = 'studio.agentExecution.v1.$task';
          final execution = records.values[executionKey]!;
          Future<void> changeExecution() async {
            if (missing) {
              records.values.remove(executionKey);
            } else {
              final executions = AgentExecutionCheckpointStore(records);
              var saved = executions.load(task)!;
              saved = await executions.advance(
                saved,
                AgentExecutionPhase.recovering,
              );
              saved = await executions.advance(
                saved,
                AgentExecutionPhase.awaitingApproval,
                authorize: () {},
                reconciledDispatchId: run.dispatchId,
              );
              await executions.advance(
                saved,
                AgentExecutionPhase.executing,
                authorize: () {},
              );
            }
          }

          if (duringCommit) {
            records.beforeCommit = () async {
              records.beforeCommit = null;
              await changeExecution();
            };
          } else {
            await changeExecution();
          }
          final before = Map.of(records.values)..remove(executionKey);
          var authorized = false;
          await expectLater(
            store.checkpoint(initial.copy(pendingOperation: 'resolve'), () {
              authorized = true;
            }),
            throwsStateError,
          );
          expect(authorized, isFalse);
          expect(Map.of(records.values)..remove(executionKey), before);
          expect(store.load().runs.single.snapshot.pendingOperation, isEmpty);
          if (missing) {
            expect(records.values.containsKey(executionKey), isFalse);
          } else {
            expect(
              AgentExecutionCheckpointStore(records).load(task)!.dispatchId,
              isNot(run.dispatchId),
            );
          }
          records.values[executionKey] = execution;
          await store.checkpoint(
            initial.copy(pendingOperation: 'resolve'),
            () {},
          );
          expect(store.load().runs.single.snapshot.pendingOperation, 'resolve');
          expect(records.values[executionKey], execution);
        },
      );
    }
  }

  for (final duringCommit in [false, true]) {
    test(
      'terminal save refuses missing execution (during commit: $duringCommit)',
      () async {
        final records = AtomicRecords();
        final store = CandidateVerificationStore(records, 'p');
        await store.start(
          failure().copy(steps: [], pendingOperation: 'resolve'),
          () {},
        );
        final run = store.load().runs.single;
        final executionKey =
            'studio.agentExecution.v1.${run.dispatchId!.split(':').first}';
        final execution = records.values[executionKey]!;
        if (duringCommit) {
          records.beforeCommit = () async {
            records.beforeCommit = null;
            records.values.remove(executionKey);
          };
        } else {
          records.values.remove(executionKey);
        }
        final before = Map.of(records.values)..remove(executionKey);
        var authorized = false;
        await expectLater(
          store.checkpoint(failure(), () {
            authorized = true;
          }, finished: true),
          throwsStateError,
        );
        expect(authorized, isFalse);
        expect(records.values, before);
        expect(store.load().runs.single.finished, isFalse);
        expect(store.load().runs.single.snapshot.pendingOperation, 'resolve');
        expect(store.load().runs.single.snapshot.steps, isEmpty);

        // Refusal must not consume the writer's saved run or invent completion.
        records.values[executionKey] = execution;
        await store.checkpoint(failure(), () {}, finished: true);
        expect(store.load().runs.single.finished, isTrue);
        final checkpoint = jsonDecode(records.values[executionKey]!) as Map;
        expect(checkpoint['phase'], 'verifying');
      },
    );
  }

  test(
    'missing linked execution refuses recovery and preserves unknown exit',
    () async {
      final records = AtomicRecords();
      final store = CandidateVerificationStore(records, 'p');
      await store.start(
        failure().copy(steps: [], pendingOperation: 'resolve'),
        () {},
      );
      final run = store.load().runs.single;
      final key =
          'studio.agentExecution.v1.${run.dispatchId!.split(':').first}';
      records.values.remove(key);
      final before = Map.of(records.values);
      var authorized = false;
      await expectLater(
        store.acknowledgeStopped(run, () {
          authorized = true;
        }),
        throwsStateError,
      );
      expect(authorized, isFalse);
      expect(records.values, before);
      expect(store.load().runs.single.finished, isFalse);
      expect(store.load().runs.single.snapshot.steps, isEmpty);
      await expectLater(
        CandidateVerificationStore(records, 'p').start(failure(), () {}),
        throwsStateError,
      );
      expect(records.values, before);
    },
  );

  test(
    'legacy unlinked interruption still requires explicit acknowledgement',
    () async {
      final records = AtomicRecords();
      final store = CandidateVerificationStore(records, 'p');
      await store.start(
        failure().copy(steps: [], pendingOperation: 'resolve'),
        () {},
      );
      final journal =
          jsonDecode(records.values[store.key]!) as Map<String, dynamic>;
      (journal['runs'] as List).single.remove('dispatchId');
      records.values[store.key] = jsonEncode(journal);
      final run = store.load().runs.single;
      expect(run.dispatchId, isNull);
      var authorized = false;
      await store.acknowledgeStopped(run, () {
        authorized = true;
      });
      expect(authorized, isTrue);
      final stopped = store.load().runs.single;
      expect(stopped.finished, isTrue);
      expect(store.acknowledgementFor(stopped), isNull);
      expect(
        records.values.keys.any(
          (key) => key.startsWith(CandidateVerificationStore.recoveryPrefix),
        ),
        isFalse,
      );
      expect(stopped.snapshot.pendingOperation, 'resolve');
      expect(stopped.snapshot.steps, isEmpty);
    },
  );

  test('native close/reopen retains stopped and uncertain runs; corruption is isolated', () async {
    SharedPreferences.setMockInitialValues({});
    final folder = await Directory.systemTemp.createTemp('asg-check-journal-');
    try {
      final path = '${folder.path}/studio.db';
      var db = await databaseFactoryIo.openDatabase(path);
      var records = await StudioDatabase.migrate(
        db,
        await SharedPreferences.getInstance(),
      );
      final store = CandidateVerificationStore(records, 'p');
      await store.start(failure(), () {});
      await store.checkpoint(failure(cancelled: true), () {}, finished: true);
      final interrupted = CandidateVerificationStore(records, 'p');
      await interrupted.start(
        failure().copy(steps: [], pendingOperation: 'resolve'),
        () {},
      );
      await interrupted.checkpoint(
        failure().copy(steps: [], pendingOperation: 'resolve'),
        () {},
      );
      final before = records.getString(store.key);
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      records = await StudioDatabase.migrate(
        db,
        await SharedPreferences.getInstance(),
      );
      var reopened = CandidateVerificationStore(records, 'p');
      expect(records.getString(store.key), before);
      expect(reopened.load().runs.first.snapshot.steps.last.cancelled, isTrue);
      final first = reopened.load().runs.first;
      expect(first.dispatchId, 'candidate-p-1:3');
      final legacy = first.toJson()..remove('dispatchId');
      expect(CandidateVerificationRun.fromJson(legacy).dispatchId, isNull);
      final execution = jsonDecode(
        records.getString('studio.agentExecution.v1.candidate-p-1')!,
      ) as Map<String, dynamic>;
      expect(execution['phase'], 'verifying');
      expect(execution['revision'], 4);
      expect(reopened.load().runs.last.dispatchId, 'candidate-p-2:3');
      expect(reopened.load().runs.last.finished, isFalse);
      expect(reopened.load().runs.last.snapshot.pendingOperation, 'resolve');
      await expectLater(reopened.start(failure(), () {}), throwsStateError);
      expect(records.getString(store.key), before);
      final pendingRun = reopened.load().runs.last;
      await reopened.acknowledgeStopped(pendingRun, () {});
      expect(reopened.load().runs.last.finished, isTrue);
      expect(reopened.load().runs.last.snapshot.pendingOperation, 'resolve');
      expect(reopened.load().runs.last.snapshot.steps, isEmpty);
      final acknowledgedRun = reopened.load().runs.last;
      final actionKey =
          '${CandidateVerificationStore.recoveryPrefix}${acknowledgedRun.dispatchId}';
      final actionRaw = records.getString(actionKey);
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      records = await StudioDatabase.migrate(
        db,
        await SharedPreferences.getInstance(),
      );
      reopened = CandidateVerificationStore(records, 'p');
      expect(records.getString(actionKey), actionRaw);
      expect(
        reopened
            .acknowledgementFor(reopened.load().runs.last)!
            .matches('p', acknowledgedRun),
        isTrue,
      );
      await expectLater(
        reopened.acknowledgeStopped(pendingRun, () {}),
        throwsStateError,
      );
      await reopened.start(failure(), () {});
      expect(reopened.load().runs.length, 3);
      await StoreRef<String, String>('records')
          .record(actionKey)
          .put(db, '{bad-action');
      await StoreRef<String, String>('records')
          .record(store.key)
          .put(db, '{broken');
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      records = await StudioDatabase.migrate(
        db,
        await SharedPreferences.getInstance(),
      );
      expect(() => records.getString(store.key), throwsFormatException);
      expect(() => records.getString(actionKey), throwsFormatException);
      expect(
        await StoreRef<String, String>('records').record(actionKey).get(db),
        '{bad-action',
      );
      expect(CandidateVerificationStore(records, 'other').load().runs, isEmpty);
      expect(
        await StoreRef<String, String>('records').record(store.key).get(db),
        '{broken',
      );
      await db.close();
    } finally {
      await folder.delete(recursive: true);
    }
  });
}
