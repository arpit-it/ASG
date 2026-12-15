// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:io';

import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/agent_task_history_store.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'candidate_reopen_context_test.dart' show reopenFixture;
import 'candidate_reopen_context_store_test.dart' show startReopen;
import 'saved_candidate_recovery_native_acceptance_test.dart'
    show ReopenInspectionHost;
import 'planning_conversation_test.dart' show project;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final pending in [false, true]) {
    test('native recovered explicit retry pending=$pending', () async {
      final f = await reopenFixture();
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final folder = await Directory.systemTemp.createTemp(
        'asg-safe-recovery-',
      );
      final dbPath = '${folder.path}/records.db';
      var db = await databaseFactoryIo.openDatabase(dbPath);
      SavedCandidateRecoveryController? recovery;
      try {
        var records = await StudioDatabase.migrate(db, prefs);
        for (final e in f.records.values.entries) {
          await records.setString(e.key, e.value);
        }
        final journal = CandidateVerificationStore(records, project.id);
        final first = await startReopen(f, journal, records: records);
        if (pending) {
          await journal.checkpoint(
            first.snapshot.copy(pendingOperation: 'resolve'),
            () {},
          );
        }
        final oldRun = journal.load().runs.last;
        final oldHistoryKey = AgentTaskHistoryStore(
          records,
          project.id,
        ).keyFor(oldRun.number);
        final oldHistory = records.getString(oldHistoryKey);
        expect(oldHistory, isNotNull);
        final executionKey =
            'studio.agentExecution.v1.${oldRun.dispatchId!.split(':').first}';
        final oldExecution = records.getString(executionKey);
        final workingKey = 'studio.generation.v1.${project.id}';
        final oldWorking = records.getString(workingKey);
        expect(oldExecution, isNotNull);
        expect(oldWorking, isNotNull);
        await db.close();
        db = await databaseFactoryIo.openDatabase(dbPath);
        records = await StudioDatabase.migrate(db, prefs);
        Future<Map<String, String>> snapshot() async => {
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        };
        final beforeOpen = await snapshot();
        final hosts = <ReopenInspectionHost>[];
        recovery = SavedCandidateRecoveryController(
          project: project,
          records: records,
          selectedSession: AgentSessionStore(
            records,
            project,
          ).load(f.session.sessionId)!,
          runNumber: oldRun.number,
          createHost: () {
            final host = ReopenInspectionHost();
            hosts.add(host);
            return host;
          },
        );
        await recovery.open();
        expect(recovery.error, isNull);
        expect(recovery.actionsEnabled, true);
        expect(hosts.length, 2);
        expect(hosts.expand((h) => h.checked).length, 2);
        expect(await snapshot(), beforeOpen);
        final candidate = recovery.candidate!;
        await candidate.verify(approved: false);
        expect(await snapshot(), beforeOpen);
        expect(hosts.last.verifications, 0);
        await candidate.verify(approved: true);
        final runs = CandidateVerificationStore(
          records,
          project.id,
        ).load().runs;
        if (pending) {
          expect(hosts.last.verifications, 0);
          expect(hosts.last.operations, isEmpty);
          expect(runs.length, 1);
          expect(await snapshot(), beforeOpen);
          expect(candidate.canPromote, false);
        } else {
          expect(hosts.last.verifications, 1);
          expect(hosts.last.operations, [
            'resolve',
            'test',
            'analyze',
            'build',
          ]);
          expect(runs.length, 2);
          expect(runs.last.dispatchId, isNot(oldRun.dispatchId));
          expect(runs.last.number, isNot(oldRun.number));
          expect(runs.last.finished, true);
          expect(candidate.canPromote, true);
          expect(
            AgentTaskHistoryStore(
              records,
              project.id,
            ).load(runs.last)!.results.length,
            4,
          );
        }
        expect(records.getString(oldHistoryKey), oldHistory);
        expect(records.getString(executionKey), oldExecution);
        expect(records.getString(workingKey), oldWorking);
        expect(
          (await snapshot()).keys.where(
            (k) => k.startsWith('studio.agentTaskDecision.'),
          ),
          isEmpty,
        );
        expect(
          (await snapshot()).keys.where(
            (k) => k.startsWith(CandidateVerificationStore.recoveryPrefix),
          ),
          isEmpty,
        );
      } finally {
        recovery?.dispose();
        await db.close();
        await folder.delete(recursive: true);
      }
    });
  }
}
