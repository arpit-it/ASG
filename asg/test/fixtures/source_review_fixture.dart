// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/models/approved_source_proposal.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/candidate_reopen_context.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/models/source_edit_proposal.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/generation_host.dart';
import 'package:asg/services/generation_input.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/studio_store.dart';
import 'package:crypto/crypto.dart';

import 'package:asg/controllers/source_review_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/approved_source_proposer.dart';
import 'package:asg/services/source_edit_proposer.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/services/model_provider.dart';

class RecoveryRecords implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  Completer<void>? entered, admission, committed, acknowledgment;
  @override
  String? getString(String key) {
    onRead?.call(key);
    return values[key];
  }

  void Function(String)? onRead;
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
    entered?.complete();
    await admission?.future;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('conflict');
    }
    authorize();
    values.addAll(updates);
    committed?.complete();
    await acknowledgment?.future;
  }
}

class SuppliedHost implements GenerationHost {
  int disposals = 0, cancellations = 0, verifications = 0, unexpected = 0;
  String? cleanupFailure;
  bool failCancel = false;
  void Function()? onDispose, onCancel;
  Completer<void>? verification;
  @override
  bool get supported => true;
  @override
  Future<GeneratedProject> verify(
    GeneratedProject value,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    verifications++;
    await verification?.future;
    throw StateError('supplied unknown verification outcome');
  }

  @override
  void cancelVerification() {
    cancellations++;
    onCancel?.call();
    if (failCancel) throw StateError('private cancellation failure');
  }

  @override
  Future<void> dispose() {
    disposals++;
    onDispose?.call();
    if (cleanupFailure == 'sync') throw StateError('private disposal failure');
    if (cleanupFailure == 'async') {
      return Future<void>.error(StateError('private disposal failure'));
    }
    return Future<void>.value();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpected++;
    throw StateError('Unexpected generation/preview operation');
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
Future<({RecoveryRecords records, CandidateReopenBasis basis})> seed() async {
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
  return (records: r, basis: basis);
}

class SuppliedProvider implements ModelResponseIdentityProvider {
  int requests = 0, cancellations = 0;
  bool fail = false, noChanges = false;
  Completer<void>? gate;
  @override
  String? get completedResponseModel => LocalModelConfig.defaultModel;
  @override
  Stream<String> generate(String prompt) async* {
    requests++;
    await gate?.future;
    if (fail) throw StateError('supplied private transport failure');
    if (noChanges) {
      yield jsonEncode({'summary': 'Supplied no change', 'changes': []});
      return;
    }
    yield jsonEncode({
      'summary': 'Supplied review',
      'changes': [
        {
          'path': 'lib/main.dart',
          'before': 'void main() {}',
          'after': 'void main() { /* reviewed */ }',
        },
      ],
    });
  }

  @override
  Future<void> cancel() async {
    cancellations++;
  }
}

class SuppliedPicker extends FolderPicker {
  int calls = 0;
  Completer<String?>? gate;
  String? result = '/supplied-parent';
  @override
  bool get supported => true;
  @override
  Future<String?> pick() async {
    calls++;
    return gate == null ? result : await gate!.future;
  }
}

class ReviewFixture {
  ReviewFixture(this.records, this.basis) {
    proposer = ApprovedSourceProposer(
      records,
      proposer: SourceEditProposer(createProvider: (_) => provider),
    );
    controller = SourceReviewController(
      project: project,
      generated: basis.working,
      records: records,
      proposer: proposer,
      readSnapshot: (_, _) async {
        reads++;
        await snapshot?.future;
        return {'lib/main.dart': 'void main() {}'};
      },
      prepareCandidate:
          ({
            required project,
            required generated,
            required evidence,
            required records,
            required parent,
            required checkActive,
          }) async {
            prepares++;
            await preparing?.future;
            checkActive();
            return GeneratedProject.fromJson({
              ...basis.prepared.toJson(),
              'sourceRequest': evidence.modelRequest!.toJson(),
            });
          },
      folderPicker: picker,
      createCandidateHost: () {
        hosts++;
        onCreateHost?.call();
        return nextHost ?? host;
      },
      publishCandidate: (_, _, _) async =>
          throw StateError('unexpected publication'),
    );
  }
  final RecoveryRecords records;
  final CandidateReopenBasis basis;
  final provider = SuppliedProvider(),
      host = SuppliedHost(),
      picker = SuppliedPicker();
  late final ApprovedSourceProposer proposer;
  late final SourceReviewController controller;
  Completer<void>? snapshot, preparing;
  int reads = 0, prepares = 0, hosts = 0;
  void Function()? onCreateHost;
  SuppliedHost? nextHost;
  Future<void> request({
    String task = 'Tanalyze',
    List<String> paths = const ['lib/main.dart'],
  }) => controller.request(task, paths);
}

Future<ReviewFixture> fixture() async {
  final f = await seed();
  return ReviewFixture(f.records, f.basis);
}
