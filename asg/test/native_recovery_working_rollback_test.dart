// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/agent_session_controller.dart';
import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/controllers/source_generation_controller.dart';
import 'package:asg/models/agent_execution_checkpoint.dart';
import 'package:asg/services/agent_execution_checkpoint_store.dart';
import 'package:asg/services/agent_session_publication_store.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/agent_task_history_store.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'candidate_reopen_context_store_test.dart' show startReopen;
import 'candidate_reopen_context_test.dart' show reopenFixture;
import 'planning_conversation_test.dart' show project;
import 'saved_candidate_recovery_native_acceptance_test.dart'
    show ReopenInspectionHost;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native recovered verification publishes and rolls back with retained ownership', () async {
    final f = await reopenFixture();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final folder = await Directory.systemTemp.createTemp('asg-safe-recovery-');
    final dbPath = '${folder.path}/records.db';
    var db = await databaseFactoryIo.openDatabase(dbPath);
    SavedCandidateRecoveryController? recovery;
    try {
      var records = await StudioDatabase.migrate(db, prefs);
      for (final e in f.records.values.entries) {
        await records.setString(e.key, e.value);
      }
      final journal = CandidateVerificationStore(records, project.id);
      await startReopen(f, journal, records: records);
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
      final runs = CandidateVerificationStore(records, project.id).load().runs;
      expect(hosts.last.verifications, 1);
      expect(hosts.last.operations, ['resolve', 'test', 'analyze', 'build']);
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
      final beforePromotionConsent = await snapshot();
      expect(await candidate.promote(approved: false), false);
      expect(await snapshot(), beforePromotionConsent);
      expect(await candidate.promote(approved: true), true);
      final published = records.getString(workingKey)!;
      expect(published, isNot(oldWorking));
      expect(
        records.getString('studio.generationPrevious.v1.${project.id}'),
        oldWorking,
      );
      final completedRun = runs.last;
      final owner = AgentSessionStore(
        records,
        project,
      ).load(f.session.sessionId)!;
      final executionId = completedRun.dispatchId!.split(':').first;
      final completedExecution = AgentExecutionCheckpointStore(records)
          .load(executionId)!;
      expect(completedExecution.phase, AgentExecutionPhase.completed);
      final publication = AgentSessionPublicationStore(
        records,
        project.id,
      ).load(session: owner, run: completedRun, execution: completedExecution);
      expect(publication, isNotNull);
      final ownershipBefore = {
        for (final row in (await snapshot()).entries)
          if (row.key.startsWith('studio.agent') ||
              row.key.startsWith('studio.candidate'))
            row.key: row.value,
      };
      expect(ownershipBefore, isNotEmpty);
      expect(
        ownershipBefore.keys,
        containsAll([
          oldHistoryKey,
          executionKey,
          'studio.agentExecution.v1.$executionId',
          owner.storageKey,
          publication!.storageKey,
        ]),
      );
      recovery.dispose();
      recovery = null;
      await db.close();
      db = await databaseFactoryIo.openDatabase(dbPath);
      records = await StudioDatabase.migrate(db, prefs);
      final workingStore = SourceGenerationStore(records);
      expect(records.getString(workingKey), published);
      final workingHost = ReopenInspectionHost(),
          rollbackHost = ReopenInspectionHost();
      final working = SourceGenerationController(
        project: project,
        definition: ApplicationStore(records).load(project).definition,
        store: workingStore,
        host: workingHost,
        createRollbackHost: () => rollbackHost,
      );
      try {
        expect(working.error, isNull);
        await working.startPreview();
        final current = working.result!;
        final selected = workingStore
            .history(project.id)
            .singleWhere(
              (entry) => entry.project.directory == f.basis.working.directory,
            );
        final fullHistory = jsonDecode(published)['buildHistory'];
        expect(fullHistory, hasLength(2));
        final beforeRollback = await snapshot();
        expect(
          await working.rollback(
            selected,
            expectedWorking: current,
            confirmed: false,
          ),
          false,
        );
        expect(await snapshot(), beforeRollback);
        expect(rollbackHost.server, false);
        expect(
          await working.rollback(
            selected,
            expectedWorking: current,
            confirmed: true,
          ),
          true,
        );
        expect(working.result!.toJson(), f.basis.working.toJson());
        expect(
          records.getString('studio.generationPrevious.v1.${project.id}'),
          published,
        );
        expect(
          jsonDecode(records.getString(workingKey)!)['buildHistory'],
          fullHistory,
        );
        for (final entry in ownershipBefore.entries) {
          expect(records.getString(entry.key), entry.value);
        }
        expect(records.getString(oldHistoryKey), oldHistory);
        expect(records.getString(executionKey), oldExecution);
        expect(
          AgentExecutionCheckpointStore(records).load(executionId)!.phase,
          AgentExecutionPhase.completed,
        );
        expect(workingHost.server, false);
        expect(rollbackHost.server, true);
        expect(workingHost.verifications + rollbackHost.verifications, 0);
        expect(workingHost.generations + rollbackHost.generations, 0);
        final beforeProjection = await snapshot();
        final sessionView =
            AgentSessionController(AgentSessionStore(records, project))
              ..load()
              ..open(owner.sessionId);
        try {
          expect(sessionView.runStatuses, hasLength(2));
          final latest = sessionView.runStatuses.singleWhere(
            (status) => status.reference.runNumber == completedRun.number,
          );
          expect(latest.available, isTrue);
          expect(latest.executionPhase, AgentExecutionPhase.completed);
          expect(latest.lifecycleUnresolved, isFalse);
          expect(
            latest.publication!.publishedWorkingSha256,
            publication.publishedWorkingSha256,
          );
          expect(sessionView.recoverySummary!.unresolved, 1);
          expect(sessionView.canOpenCandidate(completedRun.number), isFalse);
          expect(
            sessionView.canReviewPublishedTask(completedRun.number),
            isTrue,
          );
          final evidence = sessionView.createPublishedTaskEvidence(
            completedRun.number,
          )!;
          try {
            evidence.load();
            expect(evidence.evidence, isNull);
            expect(evidence.canConsent, isFalse);
            expect(evidence.canConfirm, isFalse);
            expect(evidence.error, isNotNull);
          } finally {
            evidence.dispose();
          }
          expect(await snapshot(), beforeProjection);
        } finally {
          sessionView.dispose();
        }
        expect(
          (await snapshot()).keys.where(
            (k) => k.startsWith('studio.agentTaskDecision.'),
          ),
          isEmpty,
        );
      } finally {
        working.dispose();
      }
    } finally {
      recovery?.dispose();
      await db.close();
      await folder.delete(recursive: true);
    }
  });
}
