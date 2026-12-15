// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:io';

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/controllers/source_generation_controller.dart';
import 'package:asg/models/agent_execution_checkpoint.dart';
import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/models/approved_source_proposal.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/source_edit_proposal.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/agent_execution_checkpoint_store.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/services/generation_input.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'board_mapped_build_plan_test.dart'
    show boardContent, boardContract, mappedBoard;
import 'planning_conversation_test.dart' show project;
import 'source_candidate_native_acceptance_test.dart' show IntentCheckHost;
import 'source_generation_controller_test.dart' show FixtureHost;

// All writes delegate to actual private native transactions. The second cache
// shares one Sembast handle; this is not cross-process or crash recovery proof.
class NativePromotionRecords implements ConditionalRecordStorage {
  NativePromotionRecords(this.primary);
  final StudioDatabase primary;
  late StudioDatabase alternate;
  bool lose = false, stale = false;
  int failedDeliveries = 0;
  @override
  String? getString(String k) => primary.getString(k);
  @override
  Future<bool> setString(String k, String v) => primary.setString(k, v);
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    await (lose && stale ? alternate : primary).commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (lose) {
      failedDeliveries++;
      throw StateError('PRIVATE_NATIVE_DELIVERY');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late NativePromotionRecords records;
  late Database nativeDb;
  late Directory nativeFolder;
  late SharedPreferences prefs;
  late FixtureHost workingHost, candidateHost;
  late SourceGenerationController working;
  late SourceCandidateController candidate;
  late GeneratedProject saved;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    nativeFolder = await Directory.systemTemp.createTemp(
      'asg-promotion-native-cache-',
    );
    nativeDb = await databaseFactoryIo.openDatabase(
      '${nativeFolder.path}/records.db',
    );
    records = NativePromotionRecords(
      await StudioDatabase.migrate(nativeDb, prefs),
    );
    final contract = boardContract();
    final tasks = contract['tasks'] as List;
    final test = tasks[1];
    tasks[1] = tasks[2];
    tasks[2] = test;
    await StudioStore(records).save([project]);
    final requirements = RequirementsStore(records);
    await requirements.save(
      project.id,
      requirements.load(project.id),
      mappedBoard(),
    );
    final approvals = PlanApprovalStore(records);
    final messages = [
      ChatMessage(
        role: 'assistant',
        content: boardContent(contract),
        planContext: approvals.contextFor(project),
      ),
    ];
    await ConversationStore(records).save(project.id, messages);
    await approvals.save(project, messages, true);
    final approval = PlanApprovalStore(records).load(project.id)!;
    final plan = BuildPlan.parse(
      approval.content,
      board: RequirementsStore(records).load(project.id),
    );
    final sources = GenerationInput(
      project,
      ApplicationStore(records).load(project).definition,
    ).fingerprints;
    saved = GeneratedProject(
      directory: '/working',
      sdk: '/sdk',
      python: 'python3',
      sources: sources,
      approval: approval,
      tasks: plan.tasks,
      phase: SourceGenerationPhase.ready,
      steps: [
        for (final task in plan.tasks)
          GenerationStep(
            operation: task.operation.name,
            exitCode: 0,
            output: 'working',
          ),
      ],
      outputs: {'index.html': 'a' * 64, 'main.dart.js': 'b' * 64},
    );
    await SourceGenerationStore(records).save(project.id, saved);
    workingHost = FixtureHost();
    candidateHost = FixtureHost();
    working = SourceGenerationController(
      project: project,
      definition: ApplicationStore(records).load(project).definition,
      store: SourceGenerationStore(records),
      host: workingHost,
    );
    await working.startPreview();
    candidate = SourceCandidateController(
      project: project,
      candidate: GeneratedProject(
        directory: '/candidate',
        sdk: '/sdk',
        python: 'python3',
        sources: sources,
        confined: true,
        approval: approval,
        tasks: plan.tasks,
      ),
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
      records: records,
      host: candidateHost,
      publish: (value, host, guard) =>
          working.promoteCandidate(value, host, guard, expectedWorking: saved),
    );
  });
  tearDown(() async {
    if (!candidate.isDisposed) candidate.dispose();
    if (!working.isDisposed) working.dispose();
    await nativeDb.close();
    await nativeFolder.delete(recursive: true);
  });

  for (final staleCache in [false, true]) {
    test('native publication staleCache=$staleCache', () async {
      final sessions = AgentSessionStore(records, project);
      final selected = await sessions.create(
        'bound-promotion',
        RequirementsStore(records)
            .load(project.id)
            .tasks
            .map((t) => t.id)
            .toList(),
      );
      final prepared = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      working.dispose();
      workingHost = FixtureHost();
      candidateHost = IntentCheckHost();
      working = SourceGenerationController(
        project: project,
        definition: ApplicationStore(records).load(project).definition,
        store: SourceGenerationStore(records),
        host: workingHost,
        selectedSession: selected,
      );
      await working.startPreview();
      candidate = SourceCandidateController(
        project: project,
        candidate: prepared,
        evidence: evidence,
        records: records,
        host: candidateHost,
        publish: (value, host, guard) => working.promoteCandidate(
          value,
          host,
          guard,
          expectedWorking: saved,
        ),
        sessionBinding: AgentSessionBinding.select(
          session: selected,
          projectId: project.id,
          boardTaskId: 'Tanalyze',
        ),
      );
      await candidate.verify(approved: true);
      expect(candidate.canPromote, true);
      expect(candidateHost.operations, ['resolve', 'analyze', 'test', 'build']);
      final previous = records.getString('studio.generation.v1.${project.id}');
      final run = candidate.history.last;
      final storage = records;
      storage.alternate = await StudioDatabase.migrate(nativeDb, prefs);
      storage.lose = true;
      storage.stale = staleCache;
      final ok = await candidate.promote(approved: true);
      await Future<void>.delayed(Duration.zero);
      final durable = await StudioDatabase.migrate(nativeDb, prefs);
      final publicationRows =
          (await StoreRef<String, String>('records').find(nativeDb))
              .where((r) => r.key.startsWith('studio.agentSessionPublication.'))
              .toList();
      expect(
        SourceGenerationStore(durable).load(project.id)!.directory,
        '/candidate',
      );
      expect(
        durable.getString('studio.generationPrevious.v1.${project.id}'),
        previous,
      );
      expect(publicationRows.length, 1);
      expect(
        AgentExecutionCheckpointStore(durable)
            .load(run.dispatchId!.split(':').first)!
            .phase,
        AgentExecutionPhase.completed,
      );
      expect(storage.failedDeliveries, 1);
      if (staleCache) {
        expect(
          records.getString('studio.generation.v1.${project.id}'),
          previous,
        );
        expect(ok, false);
        expect(candidate.promotionUnconfirmed, true);
        expect(candidate.promoted, false);
        expect(working.available, false);
        expect(working.result!.directory, '/working');
        expect(candidateHost.server, true);
        expect(workingHost.server, true);
        expect(candidate.error, contains('could not be confirmed'));
        final before = {
          for (final r in await StoreRef<String, String>(
            'records',
          ).find(nativeDb))
            r.key: r.value,
        };
        final operations = List.of(candidateHost.operations);
        final verifications = candidateHost.verifications;
        await candidate.verify(approved: true);
        expect(await candidate.promote(approved: true), false);
        expect(candidateHost.operations, operations);
        expect(candidateHost.verifications, verifications);
        expect(storage.failedDeliveries, 1);
        expect({
          for (final r in await StoreRef<String, String>(
            'records',
          ).find(nativeDb))
            r.key: r.value,
        }, before);
      } else {
        expect(ok, true);
        expect(candidate.promoted, true);
        expect(working.result!.directory, '/candidate');
        expect(candidateHost.server, true);
        expect(workingHost.server, false);
      }
    });
  }
}
