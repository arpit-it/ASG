// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/agent_execution_checkpoint_store.dart';
import 'package:asg/models/agent_execution_checkpoint.dart';
import 'package:asg/models/source_generation.dart';

import 'candidate_failure_test.dart' show failure;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final settled in [false, true]) {
    test('native reopen preserves pending retry boundary settled=$settled', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final folder = await Directory.systemTemp.createTemp(
        'asg-native-pending-',
      );
      final path = '${folder.path}/studio.db';
      var db = await databaseFactoryIo.openDatabase(path);
      try {
        var records = await StudioDatabase.migrate(db, preferences);
        final initial = failure().copy(
          phase: SourceGenerationPhase.verifying,
          steps: [],
          pendingOperation: '',
        );
        const workingKey = 'studio.generation.v1.p';
        final retainedWorking = jsonEncode(
          failure()
              .copy(
                phase: SourceGenerationPhase.ready,
                steps: [
                  for (final operation in [
                    'resolve',
                    'analyze',
                    'test',
                    'build',
                  ])
                    GenerationStep(
                      operation: operation,
                      exitCode: 0,
                      output: 'retained working',
                    ),
                ],
                outputs: {'index.html': 'a' * 64, 'main.dart.js': 'b' * 64},
              )
              .toJson(),
        );
        await records.commitRecords(
          expected: {workingKey: null},
          updates: {workingKey: retainedWorking},
          authorize: () {},
        );
        final originalStore = CandidateVerificationStore(records, 'p');
        final original = await originalStore.start(initial, () {});
        await originalStore.checkpoint(
          initial.copy(pendingOperation: 'resolve'),
          () {},
        );
        if (settled) {
          // A supplied result is an observation, not an actual process fixture.
          await originalStore.checkpoint(
            failure(operation: 'resolve'),
            () {},
            finished: true,
          );
        }
        final raw = StoreRef<String, String>('records');
        Future<Map<String, String>> disk() async => {
          for (final row in await raw.find(db)) row.key: row.value,
        };
        final before = await disk();
        await db.close();
        db = await databaseFactoryIo.openDatabase(path);
        records = await StudioDatabase.migrate(db, preferences);
        final reopenedStore = CandidateVerificationStore(records, 'p');
        final reopened = reopenedStore.load().runs.single;
        expect(reopened.dispatchId, original.dispatchId);
        expect(reopened.finished, settled);
        expect(
          reopened.snapshot.pendingOperation,
          settled ? isEmpty : 'resolve',
        );
        expect(reopened.snapshot.steps, hasLength(settled ? 1 : 0));
        expect(await disk(), before);
        if (settled) {
          // Settled history permits a new admission only with current authority.
          await expectLater(
            reopenedStore.start(initial, () {
              throw StateError('Current approval withdrawn');
            }),
            throwsA(
              isA<StateError>().having(
                (error) => error.message,
                'reason',
                'Current approval withdrawn',
              ),
            ),
          );
          expect(await disk(), before);
          final next = await reopenedStore.start(initial, () {});
          expect(next.number, original.number + 1);
          expect(next.dispatchId, isNot(original.dispatchId));
          expect(reopenedStore.load().runs.first.toJson(), reopened.toJson());
        } else {
          for (var attempt = 0; attempt < 2; attempt++) {
            final retryStore = CandidateVerificationStore(records, 'p');
            var authorized = false;
            await expectLater(
              retryStore.start(initial, () {
                authorized = true;
              }),
              throwsA(
                isA<StateError>().having(
                  (error) => error.message,
                  'reason',
                  'Reconcile the interrupted candidate operation first.',
                ),
              ),
            );
            expect(authorized, isFalse);
            expect(await disk(), before);
            expect(retryStore.load().runs, hasLength(1));
            await db.close();
            db = await databaseFactoryIo.openDatabase(path);
            records = await StudioDatabase.migrate(db, preferences);
            expect(await disk(), before);
          }
        }
        expect(records.getString(workingKey), retainedWorking);
        expect(await raw.record(workingKey).get(db), retainedWorking);
      } finally {
        await db.close();
        await folder.delete(recursive: true);
      }
    });
  }
  for (final missing in [true, false]) {
    test(
      'native stale-cache execution refusal survives close/reopen missing=$missing',
      () async {
        SharedPreferences.setMockInitialValues({});
        final folder = await Directory.systemTemp.createTemp(
          'asg-native-refusal-',
        );
        final path = '${folder.path}/studio.db';
        var db = await databaseFactoryIo.openDatabase(path);
        try {
          final preferences = await SharedPreferences.getInstance();
          var records = await StudioDatabase.migrate(db, preferences);
          final initial = failure().copy(
            phase: SourceGenerationPhase.verifying,
            steps: [],
            pendingOperation: '',
          );
          final store = CandidateVerificationStore(records, 'p');
          final run = await store.start(initial, () {});
          final task = run.dispatchId!.split(':').first;
          final executionKey = 'studio.agentExecution.v1.$task';
          const workingKey = 'studio.generation.v1.p';
          final working = failure().copy(
            phase: SourceGenerationPhase.ready,
            steps: [
              for (final operation in ['resolve', 'analyze', 'test', 'build'])
                GenerationStep(
                  operation: operation,
                  exitCode: 0,
                  output: 'last working',
                ),
            ],
            outputs: {'index.html': 'a' * 64, 'main.dart.js': 'b' * 64},
          );
          await records.commitRecords(
            expected: {workingKey: null},
            updates: {workingKey: jsonEncode(working.toJson())},
            authorize: () {},
          );
          final oldExecution = records.getString(executionKey);
          final raw = StoreRef<String, String>('records');
          if (missing) {
            await raw.record(executionKey).delete(db);
          } else {
            // A separate native cache commits legal transitions to the same database.
            final other = await StudioDatabase.migrate(db, preferences);
            final executions = AgentExecutionCheckpointStore(other);
            var checkpoint = executions.load(task)!;
            checkpoint = await executions.advance(
              checkpoint,
              AgentExecutionPhase.recovering,
            );
            checkpoint = await executions.advance(
              checkpoint,
              AgentExecutionPhase.awaitingApproval,
              authorize: () {},
              reconciledDispatchId: run.dispatchId,
            );
            await executions.advance(
              checkpoint,
              AgentExecutionPhase.executing,
              authorize: () {},
            );
          }
          expect(
            records.getString(executionKey),
            oldExecution,
          ); // Deliberately stale native cache.
          final keys = [
            store.key,
            store.candidateKey,
            executionKey,
            workingKey,
          ];
          Future<Map<String, String?>> disk() async => {
            for (final key in keys) key: await raw.record(key).get(db),
          };
          final before = await disk();
          var authorized = false;
          await expectLater(
            store.checkpoint(initial.copy(pendingOperation: 'resolve'), () {
              authorized = true;
            }),
            throwsStateError,
          );
          expect(authorized, isFalse);
          expect(await disk(), before);
          await db.close();
          db = await databaseFactoryIo.openDatabase(path);
          records = await StudioDatabase.migrate(db, preferences);
          expect(await disk(), before);
          for (final key in keys) {
            expect(records.getString(key), before[key]);
          }
          final reopened = CandidateVerificationStore(
            records,
            'p',
          ).load().runs.single;
          expect(reopened.finished, isFalse);
          expect(reopened.snapshot.pendingOperation, isEmpty);
          expect(reopened.snapshot.steps, isEmpty);
          if (missing) {
            expect(records.getString(executionKey), isNull);
          } else {
            expect(
              AgentExecutionCheckpointStore(records).load(task)!.dispatchId,
              isNot(run.dispatchId),
            );
          }
        } finally {
          await db.close();
          await folder.delete(recursive: true);
        }
      },
    );
  }
}
