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
