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
import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/approved_source_proposer.dart';
import 'package:asg/services/source_edit_proposer.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class RecoveryRecords implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  Completer<void>? entered, admission, committed, acknowledgment;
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

class SuppliedProposer extends ApprovedSourceProposer {
  SuppliedProposer(super.records, this.value)
    : super(
        proposer: SourceEditProposer(
          createProvider: (_) =>
              throw StateError('provider must never be created'),
        ),
      );
  final ApprovedSourceProposal value;
  int proposals = 0, cancellations = 0;
  Completer<void>? pending;
  String? cancelFailure;
  void Function()? onCancel;
  @override
  Future<ApprovedSourceProposal> propose({
    required StudioProject project,
    required String boardTaskId,
    required LocalModelConfig config,
    required Map<String, String> originals,
    GeneratedProject? repairCandidate,
    AgentSessionBinding? sessionBinding,
    AgentSessionBinding? repairSessionBinding,
    String? repairWorkingRecord,
    String? requestWorkingRecord,
    void Function()? authorizeSession,
  }) async {
    proposals++;
    await pending?.future;
    return value;
  }

  @override
  Future<void> cancel() {
    cancellations++;
    onCancel?.call();
    if (cancelFailure == 'sync') throw StateError('supplied cancel failure');
    if (cancelFailure == 'async') {
      return Future<void>.error(StateError('supplied cancel failure'));
    }
    return Future<void>.value();
  }
}

class SuppliedPicker extends FolderPicker {
  @override
  bool get supported => true;
  @override
  Future<String?> pick() async => '/supplied-parent';
}

class ReviewFixture {
  ReviewFixture(this.records, this.basis) {
    proposer = SuppliedProposer(records, basis.evidence);
    controller = SourceReviewController(
      project: project,
      generated: basis.working,
      records: records,
      proposer: proposer,
      readSnapshot: (_, _) async {
        reads++;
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
            checkActive();
            return basis.prepared;
          },
      folderPicker: SuppliedPicker(),
      createCandidateHost: () => host,
      publishCandidate: (_, _, _) async =>
          throw StateError('unexpected publication'),
    );
  }
  final RecoveryRecords records;
  final CandidateReopenBasis basis;
  final host = SuppliedHost();
  late final SuppliedProposer proposer;
  late final SourceReviewController controller;
  int reads = 0, prepares = 0;
  Future<void> request() => controller.request('Tanalyze', ['lib/main.dart']);
  Future<void> child() async {
    await request();
    expect(controller.proposal, isNotNull);
    await controller.selectCandidateParent();
    await controller.prepareCandidate();
    expect(controller.candidateSession, isNotNull);
  }
}

Future<ReviewFixture> fixture() async {
  final f = await seed();
  return ReviewFixture(f.records, f.basis);
}

Future<void> capture(
  Future<void> Function(List<FlutterErrorDetails>) body,
) async {
  final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await body(errors);
  } finally {
    FlutterError.onError = old;
  }
}

void main() {
  for (final finalNotification in [false, true]) {
    test(
      'parent request ${finalNotification ? 'final' : 'busy'} notification retirement',
      () async {
        final f = await fixture();
        final before = Map.of(f.records.values);
        var sawBusy = false;
        await capture((errors) async {
          f.controller.addListener(() {
            if (f.controller.busy) sawBusy = true;
            if ((!finalNotification && f.controller.busy) ||
                (finalNotification && sawBusy && !f.controller.busy)) {
              f.controller.dispose();
            }
          });
          await f.request();
          expect((errors.length, f.proposer.cancellations), (0, 1));
          expect(f.proposer.proposals, finalNotification ? 1 : 0);
          expect(f.records.values, before);
          f.controller.dispose();
          expect(f.proposer.cancellations, 1);
        });
      },
    );
  }
  test(
    'real public child forwarding retires parent and original host safely',
    () async {
      final f = await fixture();
      await f.child();
      final before = Map.of(f.records.values);
      await capture((errors) async {
        f.controller.addListener(f.controller.dispose);
        await f.controller.candidateSession!.verify(approved: true);
        expect(
          (
            errors.length,
            f.proposer.cancellations,
            f.host.cancellations,
            f.host.disposals,
          ),
          (0, 1, 1, 1),
        );
        expect(f.host.verifications, 0);
        expect(f.host.unexpected, 0);
        expect(f.records.values, before);
        f.controller.dispose();
        expect(f.proposer.cancellations, 1);
      });
    },
  );
  test(
    'parent Stop notification retires once while original request settles',
    () async {
      final f = await fixture();
      final before = Map.of(f.records.values);
      f.proposer.pending = Completer<void>();
      final pending = f.request();
      try {
        for (var turn = 0; turn < 50 && f.proposer.proposals == 0; turn++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(f.proposer.proposals, 1);
        await capture((errors) async {
          f.controller.addListener(f.controller.dispose);
          await f.controller.cancel();
          expect(errors, isEmpty);
          expect(f.controller.isDisposed, true);
        });
      } finally {
        if (!f.proposer.pending!.isCompleted) f.proposer.pending!.complete();
        await pending;
        f.controller.dispose();
      }
      expect(f.records.values, before);
      expect(f.controller.proposal, isNull);
    },
  );
  for (final failure in ['none', 'sync', 'async']) {
    test(
      'forwarded retirement isolates $failure cleanup and reentry',
      () async {
        final f = await fixture();
        await f.child();
        final before = Map.of(f.records.values);
        f.proposer.cancelFailure = failure;
        f.host.cleanupFailure = failure;
        f.proposer.onCancel = () {
          f.controller.dispose();
          f.controller.update();
        };
        f.host.onDispose = f.controller.dispose;
        await capture((errors) async {
          var nested = false;
          f.controller.addListener(() {
            if (!nested) {
              nested = true;
              f.controller.update();
            }
            f.controller.dispose();
          });
          await f.controller.candidateSession!.verify(approved: true);
          await Future<void>.delayed(Duration.zero);
          expect(
            (errors.length, f.proposer.cancellations, f.host.disposals),
            (0, 1, 1),
          );
          expect(f.host.verifications, 0);
          expect(f.records.values, before);
          f.controller.dispose();
          expect(f.proposer.cancellations, 1);
        });
      },
    );
  }
}
