// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/models/agent_session.dart';
import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/models/approved_source_proposal.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/candidate_reopen_context.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/models/source_edit_proposal.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/agent_session_admission.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/generation_host.dart';
import 'package:asg/services/generation_input.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/studio_store.dart';
import 'package:crypto/crypto.dart';

class RecoveryRecords implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('conflict');
    }
    authorize();
    values.addAll(updates);
  }
}

class SuppliedHost implements GenerationHost, CandidateSourceInspectionHost {
  int disposals = 0, cancellations = 0, unexpected = 0;
  bool available = true, failDispose = false;
  void Function()? onDispose, onSupport;
  Completer<void>? inspection;
  final inspected = <String>[];
  @override
  bool get supported {
    onSupport?.call();
    return available;
  }

  @override
  Future<void> checkSources(GeneratedProject value) async {
    inspected.add(value.directory);
    await inspection?.future;
  }

  @override
  void cancelVerification() {
    cancellations++;
  }

  @override
  Future<void> dispose() async {
    disposals++;
    onDispose?.call();
    if (failDispose) throw StateError('private cleanup failure');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpected++;
    throw StateError('Unexpected generation/verification/preview operation');
  }
}

const project = StudioProject(
  id: 'recovery',
  name: 'Recovery',
  description: 'Supplied fixture',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
String hash(String value) => sha256.convert(utf8.encode(value)).toString();
Future<({RecoveryRecords records, AgentSession session})> seed({
  String pendingOperation = '',
}) async {
  final r = RecoveryRecords();
  await StudioStore(r).save([project]);
  const raw = [
    {'id': 'deps', 'operation': 'resolve', 'dependencies': <String>[]},
    {
      'id': 'unit',
      'operation': 'test',
      'dependencies': ['deps'],
    },
    {
      'id': 'lint',
      'operation': 'analyze',
      'dependencies': ['deps'],
    },
    {
      'id': 'release',
      'operation': 'build',
      'dependencies': ['unit', 'lint'],
    },
  ];
  final board = RequirementsBoard(
    requirements: [
      ProjectRequirement(
        id: 'R1',
        title: 'Starter',
        acceptance: 'Verify output',
      ),
    ],
    tasks: [
      for (final task in raw)
        DevelopmentTask(
          id: 'T${task['operation']}',
          requirementId: 'R1',
          title: '${task['operation']}',
          dependencies: [
            for (final dep in task['dependencies'] as List)
              for (final prior in raw)
                if (prior['id'] == dep) 'T${prior['operation']}',
          ],
        ),
    ],
  );
  final requirements = RequirementsStore(r);
  await requirements.save(project.id, requirements.load(project.id), board);
  final content =
      '```asg-build\n${jsonEncode({
        'version': 3,
        'adapter': 'flutter-starter',
        'tasks': [
          for (final task in raw) {...task, 'boardTaskId': 'T${task['operation']}'},
        ],
      })}\n```';
  final approvals = PlanApprovalStore(r),
      messages = [
        ChatMessage(
          role: 'assistant',
          content: content,
          planContext: PlanApprovalStore(r).contextFor(project),
        ),
      ];
  await ConversationStore(r).save(project.id, messages);
  await approvals.save(project, messages, true);
  final approval = approvals.load(project.id)!,
      tasks = BuildPlan.parse(
        approval.content,
        board: RequirementsStore(r).load(project.id),
      ).tasks;
  const before = 'void main() {}', after = 'void main() { /* reviewed */ }';
  final working = GeneratedProject(
    directory: '/working',
    sdk: '/sdk',
    python: 'python3',
    confined: true,
    approval: approval,
    tasks: tasks,
    sources: {
      ...GenerationInput(
        project,
        ApplicationStore(r).load(project).definition,
      ).fingerprints,
      'lib/main.dart': hash(before),
    },
    outputs: {'index.html': 'a' * 64, 'main.dart.js': 'b' * 64},
    steps: [
      for (final task in tasks)
        GenerationStep(
          operation: task.operation.name,
          exitCode: 0,
          output: 'supplied',
        ),
    ],
    phase: SourceGenerationPhase.ready,
  );
  await SourceGenerationStore(r).save(project.id, working);
  final proposal = SourceEditProposal.parse(
    {
      'summary': 'Reviewed',
      'changes': [
        {'path': 'lib/main.dart', 'before': before, 'after': after},
      ],
    },
    originals: {'lib/main.dart': before},
    responseModel: 'supplied-response',
  );
  const request = ModelRequestProvenance(
    model: 'supplied-request',
    outputTokens: 4096,
    responseModel: 'supplied-response',
  );
  final evidence = ApprovedSourceProposal(
    projectId: project.id,
    boardTaskId: 'Tanalyze',
    approval: approval,
    proposal: proposal,
    modelRequest: request,
  );
  final prepared = GeneratedProject(
    directory: '/candidate',
    checkpointVersion: pendingOperation.isEmpty ? 0 : 1,
    sdk: working.sdk,
    python: working.python,
    confined: true,
    approval: approval,
    tasks: tasks,
    sourceRequest: request,
    sources: {...working.sources, 'lib/main.dart': hash(after)},
  );
  final basis = CandidateReopenBasis.capture(
    projectId: project.id,
    workingRecord: r.getString('studio.generation.v1.${project.id}')!,
    working: working,
    sourceBase: working,
    prepared: prepared,
    evidence: evidence,
  );
  final session = await AgentSessionStore(
    r,
    project,
  ).create('reopen', board.tasks.map((t) => t.id).toList());
  final journal = CandidateVerificationStore(r, project.id);
  await journal.start(
    prepared.copy(
      phase: SourceGenerationPhase.verifying,
      pendingOperation: pendingOperation,
    ),
    () {},
    reopenBasis: basis,
    sessionAdmission: AgentSessionRunAdmission(
      r,
      project,
      AgentSessionBinding.select(
        session: session,
        projectId: project.id,
        boardTaskId: 'Tanalyze',
      ),
    ),
  );
  return (records: r, session: journal.admittedSession!);
}

SavedCandidateRecoveryController owner(
  RecoveryRecords r,
  AgentSession session,
  GenerationHost Function() factory,
) => SavedCandidateRecoveryController(
  project: project,
  records: r,
  selectedSession: session,
  runNumber: 1,
  createHost: factory,
);
