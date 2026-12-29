// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/services/generation_host_stub.dart';
import 'package:asg/services/generation_host_native.dart';

import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/services/agent_execution_checkpoint_store.dart';
import 'package:asg/models/agent_execution_checkpoint.dart';

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/agent_session_admission.dart';
import 'package:asg/services/agent_task_history_store.dart';
import 'package:asg/controllers/source_generation_controller.dart';
import 'package:asg/models/approved_source_proposal.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/candidate_failure.dart';
import 'package:asg/models/candidate_verification_run.dart';
import 'package:asg/models/candidate_operation_receipt.dart';
import 'package:asg/models/candidate_launch_observation.dart';
import 'package:asg/models/candidate_recovery_status.dart';
import 'package:asg/models/source_edit_proposal.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/generation_input.dart';
import 'package:asg/services/generation_host.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:asg/views/source_candidate_view.dart';

import 'candidate_operation_receipt_test.dart' show receiptJson;
import 'approved_source_proposer_test.dart' show seed;
import 'board_mapped_build_plan_test.dart' show boardContent, boardContract;
import 'planning_conversation_test.dart' show ControlledRecords, project, tick;
import 'source_generation_controller_test.dart' show FixtureHost;

class AtomicRecords extends ControlledRecords
    implements ConditionalRecordStorage {
  bool failCommit = false;
  Future<void> Function()? beforeCommit;
  Future<void> Function()? afterCommit;
  final unreadableKeys = <String>{};
  final readOverrides = <String, String?>{};
  @override
  String? getString(String key) {
    if (unreadableKeys.contains(key)) throw StateError('PRIVATE_STORAGE_READ');
    if (readOverrides.containsKey(key)) return readOverrides[key];
    return super.getString(key);
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    await beforeCommit?.call();
    if (failCommit || expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Atomic publication refused');
    }
    authorize();
    for (final e in updates.entries) {
      StudioDatabase.validate(e.key, e.value);
    }
    values.addAll(updates);
    await afterCommit?.call();
  }
}

class InterruptedCheckHost extends FixtureHost {
  late void Function() stop;

  @override
  Future<GeneratedProject> verify(
    GeneratedProject project,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    await progress(project.copy(pendingOperation: 'resolve'));
    stop();
    throw StateError('Command outcome unavailable');
  }
}

class FailedOutcomeCheckpointHost extends FixtureHost {
  void Function()? beforeFailure;
  @override
  Future<GeneratedProject> verify(
    GeneratedProject value,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    verifications++;
    await progress(value.copy(pendingOperation: 'resolve'));
    beforeFailure?.call();
    throw StateError('PRIVATE_VERIFY_FAILURE');
  }
}

class ClosingStopSignalHost extends InterruptedCheckHost {
  void Function()? onSignal;
  @override
  void cancelVerification() {
    super.cancelVerification();
    final callback = onSignal;
    onSignal = null;
    callback?.call();
    if (callback != null) throw StateError('PRIVATE_CANDIDATE_SIGNAL');
  }
}

class FailingStopSignalHost extends InterruptedCheckHost {
  bool failNextSignal = true;
  @override
  void cancelVerification() {
    super.cancelVerification();
    if (failNextSignal) {
      failNextSignal = false;
      throw StateError('private runtime signal failure');
    }
  }
}

class ReceiptCheckHost extends InterruptedCheckHost
    implements CandidateReceiptHost {
  bool failPreparation = false, failRead = false, mismatch = false;
  int preparations = 0, reads = 0;
  CandidateVerificationRun? prepared;
  Completer<List<CandidateOperationReceipt>>? deferred;
  Completer<void>? preparation;

  CandidateOperationReceipt receipt(CandidateVerificationRun run) {
    final data = receiptJson();
    (data['context'] as Map<String, Object>)['dispatchId'] = mismatch
        ? 'other:3'
        : run.dispatchId!;
    final hashes = CandidateRecoveryStatus.fingerprints(run);
    final context = data['context'] as Map<String, Object>;
    context['sourceFingerprint'] = hashes['source']!;
    context['approvalFingerprint'] = hashes['approval']!;
    context['executionFingerprint'] = hashes['execution']!;
    data['operation'] = 'resolve';
    return CandidateOperationReceipt.fromJson(data);
  }

  @override
  Future<void> prepareCandidateReceipts(
    CandidateVerificationRun run,
    void Function() authorize,
  ) async {
    preparations++;
    authorize();
    if (failPreparation) throw StateError('private receipt path');
    await preparation?.future;
    authorize();
    prepared = run;
  }

  @override
  Future<List<CandidateOperationReceipt>> readCandidateReceipts(
    CandidateVerificationRun run,
  ) async {
    reads++;
    if (failRead) throw StateError('private receipt path');
    if (deferred case final waiting?) return waiting.future;
    return [receipt(run)];
  }
}

/// Emits the same intent-before-result protocol as the native bound runner.
class IntentCheckHost extends FixtureHost {
  Future<void> Function(String)? beforeResult;
  @override
  Future<GeneratedProject> verify(
    GeneratedProject project,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    verifications++;
    var current = project.copy(
      phase: SourceGenerationPhase.verifying,
      steps: [],
      checkpointVersion: 1,
    );
    for (final task in project.tasks!) {
      current = current.copy(pendingOperation: task.operation.name);
      await progress(current);
      operations.add(task.operation.name);
      await beforeResult?.call(task.operation.name);
      current = current.copy(
        pendingOperation: '',
        steps: [
          ...current.steps,
          GenerationStep(
            operation: task.operation.name,
            exitCode: 0,
            output: 'fixture',
          ),
        ],
      );
      await progress(current);
    }
    current = current.copy(
      phase: SourceGenerationPhase.ready,
      outputs: {'index.html': '0' * 64, 'main.dart.js': '0' * 64},
    );
    await progress(current);
    return current;
  }
}

class FailedCheckHost extends FixtureHost {
  void Function()? beforeFailure;
  @override
  Future<GeneratedProject> verify(
    GeneratedProject project,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    verifications++;
    var current = project.copy(
      phase: SourceGenerationPhase.verifying,
      checkpointVersion: 1,
      steps: [],
    );
    await progress(current);
    // Use the actual approved graph, which may run test before analyze.
    for (final task in project.tasks!) {
      operations.add(task.operation.name);
      final failed = task.operation.name == 'analyze';
      current = current.copy(
        phase: failed
            ? SourceGenerationPhase.failed
            : SourceGenerationPhase.verifying,
        steps: [
          ...current.steps,
          GenerationStep(
            operation: task.operation.name,
            exitCode: failed ? 65 : 0,
            output: failed ? 'Undefined name at lib/main.dart:7' : 'passed',
          ),
        ],
      );
      if (failed) beforeFailure?.call();
      await progress(current);
      if (failed) return current;
    }
    throw StateError('Fixture must stop at analyze');
  }
}

class PrivateCleanupHost extends FixtureHost {
  @override
  Future<void> dispose() async {
    await super.dispose();
    throw StateError('private-prompt token=private-token /private/path');
  }
}

class LaunchCheckHost extends ReceiptCheckHost
    implements CandidateLaunchObservationHost {
  bool failLaunch = false, wrongLaunchSource = false;
  int launchReads = 0;
  Completer<List<CandidateLaunchObservation>>? launchDeferred;

  CandidateLaunchObservation observation(CandidateVerificationRun run) {
    final completion = receipt(run);
    final context = completion.context;
    return CandidateLaunchObservation(
      context: wrongLaunchSource
          ? CandidateReceiptContext(
              dispatchId: context.dispatchId,
              sourceFingerprint: 'f' * 64,
              approvalFingerprint: context.approvalFingerprint,
              executionFingerprint: context.executionFingerprint,
              hostSessionId: context.hostSessionId,
            )
          : context,
      operation: completion.operation,
    );
  }

  @override
  Future<List<CandidateLaunchObservation>> readCandidateLaunchObservations(
    CandidateVerificationRun run, {
    void Function()? checkCurrent,
  }) async {
    checkCurrent?.call();
    launchReads++;
    if (failLaunch) throw StateError('PRIVATE_LAUNCH_PATH');
    final found =
        await (launchDeferred?.future ?? Future.value([observation(run)]));
    checkCurrent?.call();
    return found;
  }
}

class BeforeIntentProbeHost extends IntentCheckHost {
  Future<void> Function()? beforeIntent;
  @override
  Future<GeneratedProject> verify(
    GeneratedProject project,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    await beforeIntent?.call();
    return super.verify(project, progress, resume: resume);
  }
}

class CleanupFailureHost extends FixtureHost {
  CleanupFailureHost(this.mode);
  final String mode;
  int cleanupRequests = 0;
  void Function()? onCancel;
  @override
  void cancelVerification() {
    super.cancelVerification();
    onCancel?.call();
    if (mode == 'cancel') throw StateError('PRIVATE cancellation');
  }

  @override
  Future<void> dispose() {
    cleanupRequests++;
    if (mode == 'dispose-sync') throw StateError('PRIVATE disposal');
    if (mode == 'dispose-async') {
      return Future<void>.error(StateError('PRIVATE disposal'));
    }
    return super.dispose();
  }
}

class CandidateAdmissionHost extends FixtureHost
    implements CandidateVerificationSupport {
  CandidateAdmissionHost(this.confinedVerificationSupported);
  @override
  bool confinedVerificationSupported;
}

class FailedCandidateAdmissionHost extends FixtureHost
    implements CandidateVerificationSupport {
  @override
  bool get confinedVerificationSupported =>
      throw StateError('PRIVATE operation availability');
}

class UnsupportedNativeCandidateHost extends NativeGenerationHost {
  @override
  bool get confinedVerificationSupported => false;
}

class RevokingCandidateAdmissionController extends SourceCandidateController {
  RevokingCandidateAdmissionController({
    required super.project,
    required super.candidate,
    required super.evidence,
    required super.records,
    required super.host,
    required super.publish,
  });
  void Function()? afterNotification;
  @override
  void update() {
    super.update();
    final action = afterNotification;
    afterNotification = null;
    action?.call();
  }
}

void main() {
  late AtomicRecords records;
  late FixtureHost workingHost, candidateHost;
  late SourceGenerationController working;
  late SourceCandidateController candidate;
  late GeneratedProject saved;
  test(
    'bound cancellation retains the running command unknown outcome',
    () async {
      final sessions = AgentSessionStore(records, project);
      final selected = await sessions.create(
        'bound',
        RequirementsStore(records)
            .load(project.id)
            .tasks
            .map((task) => task.id)
            .toList(),
      );
      final host = InterruptedCheckHost();
      final bound = SourceCandidateController(
        project: project,
        candidate: candidate.result,
        evidence: candidate.evidence,
        records: records,
        host: host,
        publish: candidate.publish,
        sessionBinding: AgentSessionBinding.select(
          session: selected,
          projectId: project.id,
          boardTaskId: 'Tanalyze',
        ),
      );
      host.stop = () {
        unawaited(sessions.requestCancellation(bound.sessionBinding!.session));
      };
      await bound.verify(approved: true);
      expect(sessions.load('bound')!.cancellationRequested, isTrue);
      final run = CandidateVerificationStore(
        records,
        project.id,
      ).load().runs.single;
      expect(run.finished, isFalse);
      expect(run.snapshot.pendingOperation, 'resolve');
      expect(run.snapshot.steps, isEmpty);
      final history = AgentTaskHistoryStore(records, project.id).load(run)!;
      expect(history.pendingOperation?.name, 'resolve');
      expect(history.observations.last.kind.name, 'interrupted');
      expect(history.observations.last.exitCode, isNull);
      expect(history.withdrawalSequence, isNotNull);
      expect(bound.canPromote, isFalse);
      expect(
        SourceGenerationStore(records).load(project.id)!.directory,
        saved.directory,
      );
      bound.dispose();
    },
  );

  test('bound late actual result is durable after withdrawal with no later command', () async {
    final sessions = AgentSessionStore(records, project);
    final selected = await sessions.create(
      'late-history',
      RequirementsStore(records)
          .load(project.id)
          .tasks
          .map((task) => task.id)
          .toList(),
    );
    final host = IntentCheckHost();
    final bound = SourceCandidateController(
      project: project,
      candidate: candidate.result,
      evidence: candidate.evidence,
      records: records,
      host: host,
      publish: candidate.publish,
      sessionBinding: AgentSessionBinding.select(
        session: selected,
        projectId: project.id,
        boardTaskId: 'Tanalyze',
      ),
    );
    host.beforeResult = (_) async {
      await sessions.requestCancellation(bound.sessionBinding!.session);
    };
    await bound.verify(approved: true);
    final run = CandidateVerificationStore(
      records,
      project.id,
    ).load().runs.single;
    final history = AgentTaskHistoryStore(records, project.id).load(run)!;
    expect(host.operations, ['resolve']);
    expect(history.results.single.exitCode, 0);
    expect(history.results.single.cancelled, isFalse);
    expect(history.finished, isTrue);
    expect(history.withdrawalSequence, isNotNull);
    expect(run.snapshot.phase, SourceGenerationPhase.failed);
    expect(bound.canPromote, isFalse);
    expect(
      SourceGenerationStore(records).load(project.id)!.directory,
      saved.directory,
    );
    bound.dispose();
  });

  test(
    'bound disposal retains pending history and starts no later command',
    () async {
      final sessions = AgentSessionStore(records, project);
      final selected = await sessions.create(
        'disposed-history',
        RequirementsStore(records)
            .load(project.id)
            .tasks
            .map((task) => task.id)
            .toList(),
      );
      final host = InterruptedCheckHost();
      final bound = SourceCandidateController(
        project: project,
        candidate: candidate.result,
        evidence: candidate.evidence,
        records: records,
        host: host,
        publish: candidate.publish,
        sessionBinding: AgentSessionBinding.select(
          session: selected,
          projectId: project.id,
          boardTaskId: 'Tanalyze',
        ),
      );
      host.stop = bound.dispose;
      await bound.verify(approved: true);
      final run = CandidateVerificationStore(
        records,
        project.id,
      ).load().runs.single;
      final history = AgentTaskHistoryStore(records, project.id).load(run)!;
      expect(history.pendingOperation?.name, 'resolve');
      expect(history.results, isEmpty);
      expect(history.finished, isFalse);
      expect(host.operations, isEmpty);
      expect(
        SourceGenerationStore(records).load(project.id)!.directory,
        saved.directory,
      );
    },
  );

  for (final cancelAtPreview in [false, true]) {
    test(
      'bound verification and promotion cancellation race $cancelAtPreview',
      () async {
        final sessions = AgentSessionStore(records, project);
        final selected = await sessions.create(
          'bound',
          RequirementsStore(records)
              .load(project.id)
              .tasks
              .map((task) => task.id)
              .toList(),
        );
        final boundWorking = SourceGenerationController(
          project: project,
          definition: ApplicationStore(records).load(project).definition,
          store: SourceGenerationStore(records),
          host: FixtureHost(),
          selectedSession: selected,
        );
        final host = IntentCheckHost();
        final bound = SourceCandidateController(
          project: project,
          candidate: candidate.result,
          evidence: candidate.evidence,
          records: records,
          host: host,
          publish: (value, candidateHost, authorize) =>
              boundWorking.promoteCandidate(
                value,
                candidateHost,
                authorize,
                expectedWorking: saved,
              ),
          sessionBinding: AgentSessionBinding.select(
            session: selected,
            projectId: project.id,
            boardTaskId: 'Tanalyze',
          ),
        );
        await bound.verify(approved: true);
        expect(bound.error, isNull);
        expect(bound.canPromote, isTrue);
        expect(
          bound.sessionBinding!.session.dispatches.single.dispatchId,
          bound.history.single.dispatchId,
        );
        if (cancelAtPreview) {
          records.beforeCommit = () async {
            records.beforeCommit = null;
            await sessions.requestCancellation(sessions.load('bound')!);
          };
        }
        await bound.promote(approved: true);
        expect(bound.promoted, !cancelAtPreview);
        expect(
          SourceGenerationStore(records).load(project.id)!.directory,
          cancelAtPreview ? saved.directory : bound.result.directory,
        );
        bound.dispose();
        boundWorking.dispose();
      },
    );
  }

  for (final refusal in ['cancelled', 'commit', 'wrong task']) {
    test(
      'bound $refusal refuses before receipt preparation or host entry',
      () async {
        final sessions = AgentSessionStore(records, project);
        final selected = await sessions.create(
          'bound',
          RequirementsStore(records)
              .load(project.id)
              .tasks
              .map((task) => task.id)
              .toList(),
        );
        final receiptHost = ReceiptCheckHost();
        final bound = SourceCandidateController(
          project: project,
          candidate: candidate.result,
          evidence: candidate.evidence,
          records: records,
          host: receiptHost,
          publish: candidate.publish,
          sessionBinding: AgentSessionBinding.select(
            session: selected,
            projectId: project.id,
            boardTaskId: refusal == 'wrong task' ? 'Tresolve' : 'Tanalyze',
          ),
        );
        if (refusal == 'cancelled') {
          await sessions.requestCancellation(selected);
        }
        if (refusal == 'commit') records.failCommit = true;
        final before = Map.of(records.values);
        await bound.verify(approved: true);
        expect(receiptHost.preparations, 0);
        expect(records.values, before);
        expect(bound.error, isNotNull);
        expect(bound.history, isEmpty);
        bound.dispose();
      },
    );
  }

  setUp(() async {
    records = AtomicRecords();
    final contract = boardContract();
    final tasks = contract['tasks'] as List;
    final test = tasks[1];
    tasks[1] = tasks[2];
    tasks[2] = test;
    await seed(records, content: boardContent(contract));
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
  tearDown(() {
    if (!candidate.isDisposed) candidate.dispose();
    if (!working.isDisposed) working.dispose();
  });

  for (final oldSessionAction in ['none', 'cancelCurrent', 'rejectStale']) {
    test(
      'fresh approved session follows reapproval without replaying old history: $oldSessionAction',
      () async {
        final sessions = AgentSessionStore(records, project);
        final selection = RequirementsStore(records)
            .load(project.id)
            .tasks
            .map((task) => task.id)
            .toList();
        final admitted = await sessions.create('before-reapproval', selection);
        final oldHost = IntentCheckHost();
        final old = SourceCandidateController(
          project: project,
          candidate: candidate.result,
          evidence: candidate.evidence,
          records: records,
          host: oldHost,
          publish: candidate.publish,
          sessionBinding: AgentSessionBinding.select(
            session: admitted,
            projectId: project.id,
            boardTaskId: 'Tanalyze',
          ),
        );
        addTearDown(old.dispose);
        var replacedApproval = false;
        oldHost.beforeResult = (_) async {
          if (replacedApproval) return;
          replacedApproval = true;
          final approvals = PlanApprovalStore(records);
          final content = boardContent();
          final replacement = BuildPlan.parse(
            content,
            board: RequirementsStore(records).load(project.id),
          );
          expect(replacement.tasks.map((task) => task.operation.name), [
            'resolve',
            'test',
            'analyze',
            'build',
          ]);
          final messages = [
            ...ConversationStore(records).load(project.id),
            ChatMessage(
              role: 'assistant',
              content: content,
              planContext: approvals.contextFor(project),
            ),
          ];
          await ConversationStore(records).save(project.id, messages);
          await approvals.save(project, messages, true);
          expect(
            approvals
                .requireCurrentApproval(project)
                .matches(admitted.approval),
            isFalse,
          );
        };
        await old.verify(approved: true);
        expect(replacedApproval, isTrue);
        expect(oldHost.operations, ['resolve']);
        expect(old.canPromote, isFalse);
        final journal = CandidateVerificationStore(records, project.id);
        final previous = journal.load().runs.single;
        final histories = AgentTaskHistoryStore(records, project.id);
        final history = histories.load(previous)!;
        expect(history.results.single.exitCode, 0);
        expect(history.operationOrder.map((operation) => operation.name), [
          'resolve',
          'analyze',
          'test',
          'build',
        ]);
        final previousHistoryKey = histories.keyFor(previous.number);
        final previousHistoryRaw = records.getString(previousHistoryKey);
        expect(previousHistoryRaw, isNotNull);
        final previousExecutionKey =
            'studio.agentExecution.v1.${previous.dispatchId!.split(':').first}';
        final previousExecutionRaw = records.getString(previousExecutionKey);
        expect(previousExecutionRaw, isNotNull);

        final approval = PlanApprovalStore(records)
            .requireCurrentApproval(project);
        final plan = BuildPlan.parse(
          approval.content,
          board: RequirementsStore(records).load(project.id),
        );
        final current = await sessions.create('after-reapproval', selection);
        final freshHost = IntentCheckHost();
        var oldActionRan = false;
        freshHost.beforeResult = (_) async {
          if (oldActionRan || oldSessionAction == 'none') return;
          oldActionRan = true;
          final before = Map.of(records.values);
          final freshRaw = records.getString(current.storageKey);
          if (oldSessionAction == 'cancelCurrent') {
            final oldCurrent = sessions.load(admitted.sessionId)!;
            await sessions.requestCancellation(oldCurrent);
            final changedKeys = {
              ...before.keys,
              ...records.values.keys,
            }.where((key) => before[key] != records.values[key]).toSet();
            expect(changedKeys, {oldCurrent.storageKey});
            expect(records.getString(current.storageKey), freshRaw);
            expect(
              sessions.load(current.sessionId)!.cancellationRequested,
              isFalse,
            );
          } else {
            await expectLater(
              sessions.requestCancellation(admitted),
              throwsStateError,
            );
            expect(records.values, before);
          }
        };
        final fresh = SourceCandidateController(
          project: project,
          candidate: GeneratedProject(
            directory: '/fresh-candidate',
            sdk: candidate.result.sdk,
            python: candidate.result.python,
            sources: candidate.result.sources,
            confined: true,
            approval: approval,
            tasks: plan.tasks,
          ),
          evidence: ApprovedSourceProposal(
            projectId: project.id,
            boardTaskId: 'Tanalyze',
            approval: approval,
            proposal: candidate.evidence.proposal,
          ),
          records: records,
          host: freshHost,
          publish: candidate.publish,
          sessionBinding: AgentSessionBinding.select(
            session: current,
            projectId: project.id,
            boardTaskId: 'Tanalyze',
          ),
        );
        addTearDown(fresh.dispose);
        final beforeConsent = Map.of(records.values);
        await fresh.verify(approved: false);
        expect(freshHost.operations, isEmpty);
        expect(records.values, beforeConsent);
        await fresh.verify(approved: true);
        final latest = journal.load().runs.last;
        final latestHistory = histories.load(latest)!;
        expect(latest.number, isNot(previous.number));
        expect(latest.dispatchId, isNot(previous.dispatchId));
        expect(freshHost.operations, ['resolve', 'test', 'analyze', 'build']);
        expect(
          latestHistory.operationOrder.map((operation) => operation.name),
          freshHost.operations,
        );
        expect(latestHistory.results, hasLength(4));
        expect(latestHistory.withdrawalSequence, isNull);
        if (oldSessionAction != 'none') expect(oldActionRan, isTrue);
        expect(fresh.canPromote, isTrue);
        expect(records.getString(previousHistoryKey), previousHistoryRaw);
        expect(records.getString(previousExecutionKey), previousExecutionRaw);
        expect(
          histories
              .load(journal.load().runs.first)!
              .operationOrder
              .map((operation) => operation.name),
          ['resolve', 'analyze', 'test', 'build'],
        );
        final beforePromotionConsent = Map.of(records.values);
        expect(await fresh.promote(approved: false), isFalse);
        expect(records.values, beforePromotionConsent);
        expect(
          SourceGenerationStore(records).load(project.id)!.toJson(),
          saved.toJson(),
        );
        expect(workingHost.server, isTrue);
        expect(
          records.values.keys.where(
            (key) => key.startsWith('studio.agentTaskDecision.'),
          ),
          isEmpty,
        );
      },
    );
  }

  for (final wire in ['canonical', 'conflicting', 'identical', 'escaped']) {
    test('promotion requires unambiguous execution wire: $wire', () async {
      await candidate.verify(approved: true);
      final run = candidate.history.last;
      final key =
          'studio.agentExecution.v1.${run.dispatchId!.split(':').first}';
      if (wire != 'canonical') {
        final prefix = switch (wire) {
          'conflicting' => '"phase":"cancelled","phase":',
          'identical' => '"phase":"verifying","phase":',
          _ => r'"ph\u0061se":"cancelled","phase":',
        };
        records.values[key] = records.values[key]!.replaceFirst(
          '"phase":',
          prefix,
        );
      }
      final before = Map.of(records.values);
      final promoted = await candidate.promote(approved: true);
      expect(promoted, wire == 'canonical');
      if (wire == 'canonical') {
        expect(working.result!.directory, '/candidate');
      } else {
        expect(records.values, before);
        expect(working.result!.directory, '/working');
        expect(workingHost.server, isTrue);
      }
    });
  }

  for (final mode in ['cancel', 'dispose-sync', 'dispose-async', 'reentry']) {
    test('candidate disposal isolates owned cleanup $mode', () async {
      final previous = candidate;
      final host = CleanupFailureHost(mode);
      candidate = SourceCandidateController(
        project: project,
        candidate: previous.result,
        evidence: previous.evidence,
        records: records,
        host: host,
        publish: previous.publish,
      );
      previous.dispose();
      final before = Map.of(records.values);
      var notifications = 0;
      var revokedAtCleanup = false;
      candidate.addListener(() => notifications++);
      host.onCancel = () {
        revokedAtCleanup = candidate.isDisposed;
        if (mode == 'reentry') candidate.dispose();
      };
      expect(candidate.dispose, returnsNormally);
      expect(candidate.isDisposed, isTrue);
      expect(revokedAtCleanup, isTrue);
      await tick();
      expect(host.cleanupRequests, 1);
      expect(host.cancellations, 1);
      await candidate.verify(approved: true);
      expect(host.verifications, 0);
      candidate.update();
      candidate.dispose();
      expect(host.cleanupRequests, 1);
      expect(host.cancellations, 1);
      expect(notifications, 0);
      expect(records.values, before);
      expect(workingHost.server, isTrue);
    });
  }

  for (final mode in [
    'unsupported',
    'starter-only',
    'broad-unsupported',
    'support-error',
  ]) {
    test('known $mode candidate refusal creates no admitted run', () async {
      final previous = candidate;
      final GenerationHost denied = mode == 'unsupported'
          ? UnsupportedGenerationHost()
          : mode == 'starter-only'
          ? CandidateAdmissionHost(false)
          : mode == 'support-error'
          ? FailedCandidateAdmissionHost()
          : (FixtureHost()..supported = false);
      candidate = SourceCandidateController(
        project: project,
        candidate: previous.result,
        evidence: previous.evidence,
        records: records,
        host: denied,
        publish: previous.publish,
      );
      previous.dispose();
      final before = Map.of(records.values);
      final snapshot = jsonEncode(candidate.result.toJson());
      expect(candidate.verificationSupported, isFalse);
      await candidate.verify(approved: true);
      expect(records.values, before);
      expect(jsonEncode(candidate.result.toJson()), snapshot);
      expect(candidate.history, isEmpty);
      expect(candidate.busy, isFalse);
      expect(
        candidate.error,
        SourceCandidateController.verificationUnavailable,
      );
      if (denied is FixtureHost) expect(denied.verifications, 0);
      expect(workingHost.server, isTrue);
    });
  }

  test(
    'affirmative operation support still requires explicit consent',
    () async {
      final previous = candidate;
      final host = CandidateAdmissionHost(true);
      candidate = SourceCandidateController(
        project: project,
        candidate: previous.result,
        evidence: previous.evidence,
        records: records,
        host: host,
        publish: previous.publish,
      );
      previous.dispose();
      final before = Map.of(records.values);
      await candidate.verify(approved: false);
      expect(records.values, before);
      expect(host.verifications, 0);
      await candidate.verify(approved: true);
      expect(host.verifications, 1);
      expect(candidate.result.phase, SourceGenerationPhase.ready);
      expect(workingHost.server, isTrue);
    },
  );

  test(
    'startup confinement revocation refuses before journal admission',
    () async {
      final previous = candidate;
      final host = CandidateAdmissionHost(true);
      final revoking = RevokingCandidateAdmissionController(
        project: project,
        candidate: previous.result,
        evidence: previous.evidence,
        records: records,
        host: host,
        publish: previous.publish,
      );
      candidate = revoking;
      previous.dispose();
      final before = Map.of(records.values);
      revoking.afterNotification = () =>
          host.confinedVerificationSupported = false;
      await candidate.verify(approved: true);
      expect(host.verifications, 0);
      expect(records.values, before);
      expect(candidate.history, isEmpty);
      expect(candidate.busy, isFalse);
      expect(
        candidate.error,
        SourceCandidateController.verificationUnavailable,
      );
    },
  );

  test(
    'native confined entry refuses unsupported operation before source IO',
    () async {
      final host = UnsupportedNativeCandidateHost();
      addTearDown(host.dispose);
      expect(candidate.result.confined, isTrue);
      await expectLater(
        host.verify(candidate.result, (_) async {}),
        throwsUnsupportedError,
      );
      final native = NativeGenerationHost();
      addTearDown(native.dispose);
      expect(native.confinedVerificationSupported, Platform.isMacOS);
      expect(
        UnsupportedGenerationHost().confinedVerificationSupported,
        isFalse,
      );
    },
  );

  const privateFailure = 'private-prompt token=private-token /private/path';
  void expectPrivate(String? message) {
    expect(message, isNotNull);
    for (final marker in ['private-prompt', 'private-token', '/private/path']) {
      expect(message, isNot(contains(marker)));
    }
  }

  Future<LaunchCheckHost> openLaunchHistory({
    bool failure = false,
    bool wrongSource = false,
    bool deferred = false,
  }) async {
    final initial = candidate.result.copy(
      phase: SourceGenerationPhase.verifying,
      steps: [],
      pendingOperation: 'resolve',
    );
    final evidence = candidate.evidence;
    candidate.dispose();
    await CandidateVerificationStore(records, project.id).start(initial, () {});
    final host = LaunchCheckHost()
      ..failLaunch = failure
      ..wrongLaunchSource = wrongSource;
    if (deferred) {
      host.launchDeferred = Completer<List<CandidateLaunchObservation>>();
    }
    candidateHost = host;
    candidate = SourceCandidateController(
      project: project,
      candidate: initial,
      evidence: evidence,
      records: records,
      host: host,
      publish: candidate.publish,
    );
    await tick();
    return host;
  }

  test('historical launch and actual completion stay separate from unknown journal', () async {
    await openLaunchHistory();
    final run = candidate.history.single;
    final before = Map.of(records.values);
    expect(
      candidate.launchObservationsFor(run).single.context.dispatchId,
      run.dispatchId,
    );
    expect(candidate.receiptsFor(run).single.result.exitCode, -1);
    expect(run.snapshot.steps, isEmpty);
    expect(run.snapshot.pendingOperation, 'resolve');
    expect(candidate.launchHistoryError, isNull);
    expect(candidate.canPromote, isFalse);
    expect(records.values, before);
    expect(workingHost.server, isTrue);
  });

  test(
    'launch lookup refuses another run identity with the same run number',
    () async {
      await openLaunchHistory();
      final run = candidate.history.single;
      final other = CandidateVerificationRun(
        number: run.number,
        startedAt: run.startedAt,
        snapshot: run.snapshot,
        finished: run.finished,
        dispatchId: 'another:3',
      );
      expect(candidate.launchObservationsFor(run), hasLength(1));
      expect(candidate.launchObservationsFor(other), isEmpty);
    },
  );

  test(
    'unreadable journal does not relabel unavailable launch evidence as absent',
    () async {
      await openLaunchHistory();
      final run = candidate.history.single;
      final key = CandidateVerificationStore(records, project.id).key;
      records.values[key] = '{PRIVATE_BAD_JOURNAL';
      final before = Map.of(records.values);
      await candidate.acknowledgeStopped(run);
      await tick();
      expect(candidate.historyError, isNotNull);
      expect(candidate.launchObservationsFor(run), isEmpty);
      expect(candidate.launchEvidenceSummaryFor(run), contains('unavailable'));
      expect(
        candidate.launchEvidenceSummaryFor(run),
        isNot(contains('No process-creation')),
      );
      expect(records.values, before);
    },
  );

  for (final wrongSource in [false, true]) {
    test(
      'invalid optional launch cannot erase completion wrongSource=$wrongSource',
      () async {
        await openLaunchHistory(
          failure: !wrongSource,
          wrongSource: wrongSource,
        );
        final run = candidate.history.single;
        final before = Map.of(records.values);
        expect(candidate.launchObservationsFor(run), isEmpty);
        expect(candidate.launchHistoryError, isNotNull);
        expect(
          candidate.launchHistoryError,
          isNot(contains('PRIVATE_LAUNCH_PATH')),
        );
        expect(candidate.receiptsFor(run).single.result.exitCode, -1);
        expect(candidate.receiptHistoryError, isNull);
        expect(run.snapshot.steps, isEmpty);
        expect(records.values, before);
      },
    );
  }

  test('disposed launch cache suppresses late reads and publication', () async {
    final host = await openLaunchHistory(deferred: true);
    final run = candidate.history.single;
    final before = Map.of(records.values);
    var notifications = 0;
    candidate.addListener(() {
      notifications++;
    });
    candidate.dispose();
    host.launchDeferred!.complete([host.observation(run)]);
    await tick();
    expect(candidate.launchObservationsFor(run), isEmpty);
    expect(host.launchReads, 1);
    expect(notifications, 0);
    expect(records.values, before);
  });

  test(
    'unbound candidate cannot acknowledge cancelled bound project history',
    () async {
      final sessions = AgentSessionStore(records, project);
      final owner = await sessions.create(
        'ack-owner',
        RequirementsStore(records)
            .load(project.id)
            .tasks
            .map((task) => task.id)
            .toList(),
      );
      final admission = AgentSessionRunAdmission(
        records,
        project,
        AgentSessionBinding.select(
          session: owner,
          projectId: project.id,
          boardTaskId: candidate.evidence.boardTaskId,
        ),
      );
      final journal = CandidateVerificationStore(records, project.id);
      final run = await journal.start(
        candidate.result.copy(
          phase: SourceGenerationPhase.verifying,
          steps: [],
          pendingOperation: 'resolve',
        ),
        () {},
        sessionAdmission: admission,
      );
      await sessions.requestCancellation(sessions.load('ack-owner')!);
      final before = Map.of(records.values);
      await candidate.acknowledgeStopped(run);
      expect(candidate.error, isNotNull);
      expect(records.values, before);
      expect(journal.load().runs.single.finished, isFalse);
      expect(
        records.getString(
          '${CandidateVerificationStore.recoveryPrefix}${run.dispatchId}',
        ),
        isNull,
      );
    },
  );

  test('acknowledgement keeps matched historical launch without accepting stale refresh', () async {
    final host = await openLaunchHistory(deferred: true);
    final old = candidate.history.single;
    await candidate.acknowledgeStopped(old);
    expect(candidate.error, isNull);
    expect(host.launchReads, 2);
    final before = Map.of(records.values);
    final pending = host.launchDeferred!;
    host.launchDeferred = null;
    pending.complete([host.observation(candidate.history.single)]);
    await tick();
    final run = candidate.history.single;
    expect(run.finished, isTrue);
    expect(
      candidate.launchObservationsFor(run).single.context.dispatchId,
      old.dispatchId,
    );
    expect(run.snapshot.steps, isEmpty);
    expect(records.values, before);
  });

  testWidgets(
    'history displays process creation separately from saved actual result',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await openLaunchHistory();
      });
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: SourceCandidateView(controller: candidate),
            ),
          ),
        ),
      );
      await tester.ensureVisible(find.text('Saved candidate check runs'));
      await tester.tap(find.text('Saved candidate check runs'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.textContaining('Run 1:').first);
      await tester.tap(find.textContaining('Run 1:').first);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Historical process-creation report for resolve.'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Tool execution, current activity and cleanup are not confirmed',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('Retained resolve result: exit -1'),
        findsOneWidget,
      );
      expect(candidate.history.single.snapshot.steps, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('host exception stays private in diagnostics and saved history; retry succeeds', () async {
    final original = records.values['studio.generation.v1.${project.id}'];
    candidateHost.afterResolve = () async => throw StateError(privateFailure);
    await candidate.verify(approved: true);
    expectPrivate(candidate.error);
    expectPrivate(candidate.result.error);
    expectPrivate(candidate.history.single.snapshot.error);
    expect(candidate.history.single.snapshot.steps, isEmpty);
    expect(candidate.canPromote, isFalse);
    expect(records.values['studio.generation.v1.${project.id}'], original);
    expect(workingHost.server, isTrue);
    candidateHost.afterResolve = null;
    await candidate.verify(approved: true);
    expect(candidate.error, isNull);
    expect(candidate.result.phase, SourceGenerationPhase.ready);
    expect(candidate.history.length, 2);
  });

  test(
    'checkpoint exceptions retain observed exits without private diagnostics',
    () async {
      candidateHost.afterResolve = () async {
        records.beforeCommit = () async => throw StateError(privateFailure);
      };
      await candidate.verify(approved: true);
      expectPrivate(candidate.error);
      expectPrivate(candidate.result.error);
      expect(candidate.error, contains('checkpoint could not be saved'));
      expect(candidate.result.steps.single.operation, 'resolve');
      expect(candidate.result.steps.single.exitCode, 0);
      expect(workingHost.server, isTrue);
      records.beforeCommit = null;
      candidateHost.afterResolve = null;
      await candidate.verify(approved: true);
      expect(candidate.error, isNull);
      expect(candidate.result.phase, SourceGenerationPhase.ready);
    },
  );

  for (final cleanup in ['dispose-sync', 'dispose-async']) {
    for (final lost in [false, true]) {
      test(
        'committed promotion contains old-host cleanup $cleanup lost=$lost',
        () async {
          await candidate.verify(approved: true);
          working.dispose();
          final retired = CleanupFailureHost(cleanup);
          workingHost = retired;
          working = SourceGenerationController(
            project: project,
            definition: ApplicationStore(records).load(project).definition,
            store: SourceGenerationStore(records),
            host: retired,
          );
          await working.startPreview();
          if (lost) {
            records.afterCommit = () async {
              records.afterCommit = null;
              throw StateError('PRIVATE_PROMOTION_DELIVERY');
            };
          }
          expect(await candidate.promote(approved: true), isTrue);
          await tick();
          expect(retired.cleanupRequests, 1);
          expect(candidate.promoted, isTrue);
          expect(candidate.error, isNull);
          expect(candidateHost.server, isTrue);
          expect(working.result!.directory, '/candidate');
          expect(
            SourceGenerationStore(records).load(project.id)!.directory,
            '/candidate',
          );
          candidate.dispose();
          expect(candidateHost.server, isTrue);
          expect(candidateHost.disposed, isFalse);
        },
      );
    }
  }

  for (final outcome in ['exact', 'closedReview', 'changedPublication']) {
    test(
      'bound promotion lost delivery preserves publication outcome=$outcome',
      () async {
        final prepared = candidate.result;
        final evidence = candidate.evidence;
        candidate.dispose();
        working.dispose();
        final sessions = AgentSessionStore(records, project);
        final selected = await sessions.create(
          'publication-owner',
          RequirementsStore(records)
              .load(project.id)
              .tasks
              .map((task) => task.id)
              .toList(),
        );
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
        expect(candidate.error, isNull);
        final run = candidate.history.single;
        final previous = records.getString(
          'studio.generation.v1.${project.id}',
        );
        Map<String, String>? published;
        var deliveries = 0;
        records.afterCommit = () async {
          records.afterCommit = null;
          deliveries++;
          if (outcome == 'closedReview') candidate.dispose();
          if (outcome == 'changedPublication') {
            final key = records.values.keys.singleWhere(
              (key) => key.startsWith('studio.agentSessionPublication.v1.'),
            );
            records.values[key] = '${records.values[key]} ';
          }
          published = Map.of(records.values);
          throw StateError('PRIVATE_BOUND_PROMOTION_DELIVERY');
        };
        final confirmed = outcome != 'changedPublication';
        expect(await candidate.promote(approved: true), confirmed);
        expect(deliveries, 1);
        expect(records.values, published);
        expect(candidate.promoted, confirmed);
        expect(candidateHost.server, isTrue);
        expect(workingHost.server, !confirmed);
        expect(
          working.result!.directory,
          confirmed ? '/candidate' : '/working',
        );
        expect(
          records.getString('studio.generationPrevious.v1.${project.id}'),
          previous,
        );
        expect(
          records.values.keys.where(
            (key) => key.startsWith('studio.agentSessionPublication.v1.'),
          ),
          hasLength(1),
        );
        expect(
          AgentExecutionCheckpointStore(records)
              .load(run.dispatchId!.split(':').first)!
              .phase,
          AgentExecutionPhase.completed,
        );
        if (!confirmed) {
          expect(candidate.promotionUnconfirmed, isTrue);
          expect(candidate.canPromote, isFalse);
          expect(await candidate.promote(approved: true), isFalse);
          expect(records.values, published);
        }
      },
    );
  }

  test('committed promotion with lost delivery transfers the published preview once', () async {
    await candidate.verify(approved: true);
    var deliveries = 0;
    records.afterCommit = () async {
      records.afterCommit = null;
      deliveries++;
      throw StateError('PRIVATE_PROMOTION_DELIVERY_LOST');
    };
    expect(await candidate.promote(approved: true), isTrue);
    expect(deliveries, 1);
    expect(
      SourceGenerationStore(records).load(project.id)!.directory,
      '/candidate',
    );
    expect(working.result!.directory, '/candidate');
    expect(candidate.promoted, isTrue);
    expect(candidate.error, isNull);
    expect(workingHost.server, isFalse);
    expect(candidateHost.server, isTrue);
    final saved = Map.of(records.values);
    expect(await candidate.promote(approved: true), isFalse);
    expect(records.values, saved);
  });

  for (final changed in [
    'working',
    'execution',
    'context',
    'unreadable',
    'staleRead',
  ]) {
    test(
      'changed publication outcome $changed requires reload without retry or rollback',
      () async {
        await candidate.verify(approved: true);
        final executionKey =
            'studio.agentExecution.v1.${candidate.history.last.dispatchId!.split(':').first}';
        final beforeCache = Map.of(records.values);
        records.afterCommit = () async {
          records.afterCommit = null;
          final key = switch (changed) {
            'execution' => executionKey,
            'context' => 'studio.planApproval.v1.${project.id}',
            _ => 'studio.generation.v1.${project.id}',
          };
          if (changed == 'unreadable') {
            records.unreadableKeys.add(key);
          } else if (changed == 'staleRead') {
            records.readOverrides.addAll({
              for (final key in records.values.keys) key: beforeCache[key],
            });
          } else {
            records.values[key] = '${records.values[key]} ';
          }
          throw StateError('PRIVATE_PUBLICATION_DELIVERY');
        };
        expect(await candidate.promote(approved: true), isFalse);
        expect(candidate.promotionUnconfirmed, isTrue);
        expect(candidate.canPromote, isFalse);
        expect(working.available, isFalse);
        expect(working.createSourceReview(), isNull);
        expect(candidate.error, contains('Reopen Build'));
        expect(candidate.error, isNot(contains('working output retained')));
        expect(candidate.error, isNot(contains('PRIVATE')));
        expect(workingHost.server, isTrue);
        expect(candidateHost.server, isTrue);
        final saved = Map.of(records.values);
        final operations = List.of(candidateHost.operations);
        expect(await candidate.promote(approved: true), isFalse);
        await candidate.verify(approved: true);
        expect(records.values, saved);
        expect(candidateHost.operations, operations);
        records.unreadableKeys.clear();
        records.readOverrides.clear();
        expect(
          SourceGenerationStore(records).load(project.id)!.directory,
          '/candidate',
        );
        expect(working.result!.directory, '/working');
      },
    );
  }

  test('promotion exception stays private, preserves working output and allows retry', () async {
    await candidate.verify(approved: true);
    final initial = candidate.result;
    final evidence = candidate.evidence;
    candidate.dispose();
    candidateHost = FixtureHost();
    var failing = true;
    candidate = SourceCandidateController(
      project: project,
      candidate: initial,
      evidence: evidence,
      records: records,
      host: candidateHost,
      publish: (value, host, guard) async {
        if (failing) throw StateError(privateFailure);
        return working.promoteCandidate(
          value,
          host,
          guard,
          expectedWorking: saved,
        );
      },
    );
    expect(await candidate.promote(approved: true), isFalse);
    expectPrivate(candidate.error);
    expect(candidate.canPromote, isTrue);
    expect(working.result!.directory, '/working');
    expect(workingHost.server, isTrue);
    failing = false;
    expect(await candidate.promote(approved: true), isTrue);
    expect(candidate.error, isNull);
    expect(working.result!.directory, '/candidate');
  });

  test(
    'disposed host failure publishes no diagnostic or late notification',
    () async {
      var notifications = 0;
      candidate.addListener(() => notifications++);
      candidateHost.afterResolve = () async {
        candidate.dispose();
        throw StateError(privateFailure);
      };
      await candidate.verify(approved: true);
      expect(candidate.error, isNull);
      expect(notifications, 3);
      expect(workingHost.server, isTrue);
    },
  );

  test(
    'disposed failed promotion contains cleanup failure and clears busy',
    () async {
      await candidate.verify(approved: true);
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      candidateHost = PrivateCleanupHost();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: candidateHost,
        publish: (value, host, guard) async {
          candidate.dispose();
          throw StateError(privateFailure);
        },
      );
      var notifications = 0;
      candidate.addListener(() => notifications++);
      expect(await candidate.promote(approved: true), isFalse);
      expect(candidate.error, isNull);
      expect(candidate.busy, isFalse);
      expect(candidate.promoting, isFalse);
      expect(candidate.promoted, isFalse);
      expect(notifications, 1);
      expect(candidateHost.disposed, isTrue);
      expect(working.result!.directory, '/working');
      expect(workingHost.server, isTrue);
      expect(
        SourceGenerationStore(records).load(project.id)!.directory,
        '/working',
      );
    },
  );

  Future<void> advanceToNewDispatch(CandidateVerificationRun run) async {
    final executions = AgentExecutionCheckpointStore(records);
    var checkpoint = executions.load(run.dispatchId!.split(':').first)!;
    checkpoint = await executions.advance(
      checkpoint,
      AgentExecutionPhase.awaitingApproval,
    );
    checkpoint = await executions.advance(
      checkpoint,
      AgentExecutionPhase.executing,
      authorize: () {},
    );
    await executions.advance(checkpoint, AgentExecutionPhase.verifying);
  }

  for (final mismatch in ['cross-task', 'newer-dispatch']) {
    test('promotion refuses $mismatch execution without publishing', () async {
      await candidate.verify(approved: true);
      final run = candidate.history.last;
      final key =
          'studio.agentExecution.v1.${run.dispatchId!.split(':').first}';
      if (mismatch == 'newer-dispatch') {
        // Exercise a legal later execution through the actual store.
        await advanceToNewDispatch(run);
      } else {
        final record =
            jsonDecode(records.getString(key)!) as Map<String, dynamic>;
        record['taskId'] = 'other-task';
        records.values[key] = jsonEncode(record);
      }
      final before = Map.of(records.values);
      var commits = 0;
      records.beforeCommit = () async {
        commits++;
      };
      expect(await candidate.promote(approved: true), isFalse);
      expect(commits, 0);
      expect(records.values, before);
      expect(working.result!.directory, '/working');
      expect(workingHost.server, isTrue);
      expect(candidate.promoted, isFalse);
      expect(candidate.busy, isFalse);
    });
  }

  for (final recovered in [false, true]) {
    test('matching dispatch promotes with recovered=$recovered', () async {
      await candidate.verify(approved: true);
      final run = candidate.history.last;
      final parts = run.dispatchId!.split(':');
      final key = 'studio.agentExecution.v1.${parts.first}';
      if (recovered) {
        // The state machine also permits executing -> recovering -> verifying.
        // Construct that alternate persisted history for the same dispatch.
        final executing = AgentExecutionCheckpoint.fromJson({
          'version': 1,
          'taskId': parts.first,
          'revision': int.parse(parts.last),
          'phase': 'executing',
        });
        records.values[key] = jsonEncode(
          executing
              .advance(AgentExecutionPhase.recovering)
              .advance(AgentExecutionPhase.verifying)
              .toJson(),
        );
      }
      final revision = jsonDecode(records.getString(key)!)['revision'] as int;
      expect(await candidate.promote(approved: true), isTrue);
      final completed = AgentExecutionCheckpointStore(records)
          .load(parts.first)!;
      expect(completed.phase, AgentExecutionPhase.completed);
      expect(completed.revision, revision + 2);
      expect(working.result!.directory, '/candidate');
    });
  }

  test(
    'newer dispatch at atomic commit preserves working and newer checkpoint',
    () async {
      await candidate.verify(approved: true);
      final run = candidate.history.last;
      final key =
          'studio.agentExecution.v1.${run.dispatchId!.split(':').first}';
      final workingBefore = records.getString(
        'studio.generation.v1.${project.id}',
      );
      String? newer;
      records.beforeCommit = () async {
        records.beforeCommit = null;
        await advanceToNewDispatch(run);
        newer = records.getString(key);
      };
      expect(await candidate.promote(approved: true), isFalse);
      expect(records.getString(key), newer);
      expect(
        records.getString('studio.generation.v1.${project.id}'),
        workingBefore,
      );
      expect(workingHost.server, isTrue);
      expect(candidate.promoted, isFalse);
    },
  );

  for (final missing in [true, false]) {
    test(
      'observed old exit survives local refusal with missing=$missing checkpoint',
      () async {
        final initial = candidate.result, evidence = candidate.evidence;
        candidate.dispose();
        final host = IntentCheckHost();
        candidateHost = host;
        candidate = SourceCandidateController(
          project: project,
          candidate: initial,
          evidence: evidence,
          records: records,
          host: host,
          publish: candidate.publish,
        );
        String? changedExecution, journalBeforeResult;
        late String executionKey;
        host.beforeResult = (_) async {
          final run = CandidateVerificationStore(
            records,
            project.id,
          ).load().runs.single;
          final task = run.dispatchId!.split(':').first;
          executionKey = 'studio.agentExecution.v1.$task';
          if (missing) {
            records.values.remove(executionKey);
          } else {
            final executions = AgentExecutionCheckpointStore(records);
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
          changedExecution = records.getString(executionKey);
          journalBeforeResult = records.getString(
            CandidateVerificationStore(records, project.id).key,
          );
        };
        final workingBefore = records.getString(
          'studio.generation.v1.${project.id}',
        );
        await candidate.verify(approved: true);
        expect(host.operations, ['resolve']);
        expect(candidate.result.steps.single.operation, 'resolve');
        expect(candidate.result.steps.single.exitCode, 0);
        expect(candidate.result.phase, SourceGenerationPhase.failed);
        expect(candidate.result.pendingOperation, isEmpty);
        expect(candidate.error, contains('checkpoint could not be saved'));
        expect(candidate.canPromote, isFalse);
        expect(candidate.busy, isFalse);
        expect(records.getString(executionKey), changedExecution);
        expect(
          records.getString(
            CandidateVerificationStore(records, project.id).key,
          ),
          journalBeforeResult,
        );
        expect(candidate.history.single.snapshot.steps, isEmpty);
        expect(candidate.history.single.snapshot.pendingOperation, 'resolve');
        expect(candidate.savedExecutionFor(candidate.history.single), isNull);
        expect(
          records.getString('studio.generation.v1.${project.id}'),
          workingBefore,
        );
        expect(workingHost.server, isTrue);
      },
    );
  }

  for (final missing in [true, false]) {
    test(
      'refused precommand checkpoint launches zero operations missing=$missing',
      () async {
        final initial = candidate.result, evidence = candidate.evidence;
        candidate.dispose();
        final host = BeforeIntentProbeHost();
        candidateHost = host;
        candidate = SourceCandidateController(
          project: project,
          candidate: initial,
          evidence: evidence,
          records: records,
          host: host,
          publish: candidate.publish,
        );
        Map<String, String>? before;
        host.beforeIntent = () async {
          final run = CandidateVerificationStore(
            records,
            project.id,
          ).load().runs.single;
          final task = run.dispatchId!.split(':').first;
          if (missing) {
            records.values.remove('studio.agentExecution.v1.$task');
          } else {
            final executions = AgentExecutionCheckpointStore(records);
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
          before = Map.of(records.values);
        };
        await candidate.verify(approved: true);
        expect(host.operations, isEmpty);
        expect(candidate.result.steps, isEmpty);
        expect(candidate.result.pendingOperation, isEmpty);
        expect(candidate.result.phase, SourceGenerationPhase.failed);
        expect(candidate.error, contains('checkpoint could not be saved'));
        expect(candidate.busy, isFalse);
        expect(candidate.canPromote, isFalse);
        expect(records.values, before);
        expect(workingHost.server, isTrue);
      },
    );
  }

  test(
    'disposed receipt loop must not start another historical disk read',
    () async {
      final initial = candidate.result.copy(
        phase: SourceGenerationPhase.verifying,
        steps: [],
        pendingOperation: 'resolve',
      );
      final evidence = candidate.evidence;
      candidate.dispose();
      final first = CandidateVerificationStore(records, project.id);
      final old = await first.start(initial, () {});
      await first.acknowledgeStopped(old, () {});
      await CandidateVerificationStore(
        records,
        project.id,
      ).start(initial, () {});
      final host = ReceiptCheckHost()
        ..deferred = Completer<List<CandidateOperationReceipt>>();
      final reopened = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: candidate.publish,
      );
      expect(reopened.history, hasLength(2));
      expect(host.reads, 1);
      final before = Map.of(records.values);
      reopened.dispose();
      host.deferred!.complete([host.receipt(reopened.history.first)]);
      await tick();
      expect(records.values, before);
      expect(
        host.reads,
        1,
        reason: 'A disposed reader must not initiate the next run read.',
      );
    },
  );

  for (final superseded in [false, true]) {
    test(
      'current receipt batch completes history without stale continuation superseded=$superseded',
      () async {
        final initial = candidate.result.copy(
          phase: SourceGenerationPhase.verifying,
          steps: [],
          pendingOperation: 'resolve',
        );
        final evidence = candidate.evidence;
        candidate.dispose();
        final first = CandidateVerificationStore(records, project.id);
        final old = await first.start(initial, () {});
        await first.acknowledgeStopped(old, () {});
        await CandidateVerificationStore(
          records,
          project.id,
        ).start(initial, () {});
        final pending = Completer<List<CandidateOperationReceipt>>();
        final host = ReceiptCheckHost()..deferred = pending;
        final reopened = SourceCandidateController(
          project: project,
          candidate: initial,
          evidence: evidence,
          records: records,
          host: host,
          publish: candidate.publish,
        );
        addTearDown(reopened.dispose);
        expect(host.reads, 1);
        if (superseded) {
          await reopened.acknowledgeStopped(reopened.history.last);
          expect(reopened.error, isNull);
          expect(host.reads, 2);
        }
        final before = Map.of(records.values);
        // Later current reads receive their own matching run evidence.
        host.deferred = null;
        pending.complete([host.receipt(reopened.history.first)]);
        await tick();
        expect(host.reads, superseded ? 3 : 2);
        expect(records.values, before);
        for (final run in reopened.history) {
          expect(
            reopened.receiptsFor(run).single.context.dispatchId,
            run.dispatchId,
          );
        }
        expect(reopened.receiptHistoryError, isNull);
        expect(workingHost.server, isTrue);
      },
    );
  }

  test('separate consent, candidate evidence, atomic promotion and host ownership', () async {
    final original = records.getString('studio.generation.v1.${project.id}');
    await candidate.verify(approved: false);
    expect(candidateHost.verifications, 0);
    expect(await candidate.promote(approved: true), isFalse);
    await candidate.verify(approved: true);
    expect(candidate.result.phase, SourceGenerationPhase.ready);
    expect(candidateHost.operations, ['resolve', 'analyze', 'test', 'build']);
    expect(records.getString('studio.generation.v1.${project.id}'), original);
    expect(
      SourceGenerationStore(
        records,
        prefix: 'studio.sourceCandidate.v1.',
      ).load(project.id)!.phase,
      SourceGenerationPhase.ready,
    );
    expect(workingHost.server, isTrue);
    expect(await candidate.promote(approved: false), isFalse);
    final executionKey =
        'studio.agentExecution.v1.${candidate.history.last.dispatchId!.split(':').first}';
    expect(jsonDecode(records.getString(executionKey)!)['phase'], 'verifying');
    expect(await candidate.promote(approved: true), isTrue);
    expect(jsonDecode(records.getString(executionKey)!)['phase'], 'completed');
    SharedPreferences.setMockInitialValues({});
    final folder = await Directory.systemTemp.createTemp(
      'asg-promoted-reopen-',
    );
    try {
      final path = '${folder.path}/studio.db';
      var database = await databaseFactoryIo.openDatabase(path);
      final native = await StudioDatabase.migrate(
        database,
        await SharedPreferences.getInstance(),
      );
      await native.commitRecords(
        expected: {for (final key in records.values.keys) key: null},
        updates: Map<String, String>.from(records.values),
        authorize: () {},
      );
      await database.close();
      database = await databaseFactoryIo.openDatabase(path);
      try {
        final reopened = await StudioDatabase.migrate(
          database,
          await SharedPreferences.getInstance(),
        );
        expect(
          SourceGenerationStore(reopened).load(project.id)!.toJson(),
          candidate.result.toJson(),
        );
        final execution = await AgentExecutionCheckpointStore(reopened)
            .reopen(candidate.history.last.dispatchId!.split(':').first);
        expect(execution!.phase.name, 'completed');
        expect(
          reopened.getString(executionKey),
          records.getString(executionKey),
        );
      } finally {
        await database.close();
      }
    } finally {
      await folder.delete(recursive: true);
    }

    expect(
      records.getString('studio.generationPrevious.v1.${project.id}'),
      original,
    );
    expect(
      SourceGenerationStore(records).load(project.id)!.directory,
      '/candidate',
    );
    final history = SourceGenerationStore(records).history(project.id);
    expect(history.last.project.directory, '/candidate');
    expect(history.last.project.phase, SourceGenerationPhase.ready);
    expect(working.result!.directory, '/candidate');
    expect(working.preview, isNotNull);
    expect(await working.verifyAgain(approved: true), isFalse);
    expect(candidateHost.server, isTrue);
    expect(
      SourceGenerationStore(records).load(project.id)!.phase,
      SourceGenerationPhase.ready,
    );
    candidate.dispose();
    expect(candidateHost.disposed, isFalse);
    await tick();
    expect(workingHost.disposed, isTrue);
    working.dispose();
    expect(candidateHost.disposed, isTrue);
  });

  test('verification failure, cancel, withdrawal and checkpoint failure keep working preview', () async {
    candidateHost.throwAnalyze = true;
    await candidate.verify(approved: true);
    expect(candidate.result.phase, SourceGenerationPhase.failed);
    expect(candidate.result.steps.length, 1);
    expect(candidate.canPromote, isFalse);
    expect(workingHost.server, isTrue);
    expect(working.result!.directory, '/working');
    expect(
      SourceGenerationStore(records).load(project.id)!.directory,
      '/working',
    );
  });

  test(
    'cancel after resolve prevents remaining checks and publication',
    () async {
      candidateHost.afterResolve = () async => candidate.cancel();
      final pending = candidate.verify(approved: true);
      await candidate.verify(approved: true);
      await pending;
      expect(candidateHost.verifications, 1);
      expect(candidateHost.operations, ['resolve']);
      expect(candidate.canPromote, isFalse);
      expect(workingHost.server, isTrue);
      expect(
        SourceGenerationStore(records).load(project.id)!.directory,
        '/working',
      );
    },
  );

  testWidgets(
    'actual failed callback shows conservative diagnosis at 320px and 200%',
    (tester) async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      candidateHost = FailedCheckHost();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: candidateHost,
        publish: (value, host, guard) => working.promoteCandidate(
          value,
          host,
          guard,
          expectedWorking: saved,
        ),
      );
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: candidate,
              builder: (_, _) => SingleChildScrollView(
                child: SourceCandidateView(controller: candidate),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Candidate failure diagnosis'), findsNothing);
      await candidate.verify(approved: true);
      await tester.pumpAndSettle();
      expect(
        candidate.failureDiagnosis!.kind,
        CandidateFailureKind.sourceCheckFailure,
      );
      expect(candidate.failureDiagnosis!.step!.exitCode, 65);
      final persisted = SourceGenerationStore(
        records,
        prefix: 'studio.sourceCandidate.v1.',
      ).load(project.id)!;
      expect(
        CandidateFailure.inspect(persisted, active: false)!.message,
        candidate.failureDiagnosis!.message,
      );
      final diagnosis = find.text(candidate.failureDiagnosis!.message);
      await tester.ensureVisible(diagnosis);
      await tester.pumpAndSettle();
      expect(diagnosis, findsOneWidget);
      expect(
        find.textContaining(
          'Source repairs require separate consent in source review.',
        ),
        findsOneWidget,
      );
      expect(candidate.canPromote, isFalse);
      expect(workingHost.server, isTrue);
      expect(working.result!.directory, '/working');
      expect(candidateHost.operations, ['resolve', 'analyze']);
      final history = find.text('Saved candidate check runs');
      await tester.ensureVisible(history);
      await tester.tap(history);
      await tester.pumpAndSettle();
      final run = find.text('Run 1: stopped');
      await tester.ensureVisible(run);
      await tester.tap(run);
      await tester.pumpAndSettle();
      final exit = find.text('analyze: exit 65');
      await tester.ensureVisible(exit);
      await tester.tap(exit);
      await tester.pumpAndSettle();
      expect(find.text('Undefined name at lib/main.dart:7'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'late Stop retains actual failed exit without authorizing more checks',
    () async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      final failedHost = FailedCheckHost();
      candidateHost = failedHost;
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: candidateHost,
        publish: (value, host, guard) => working.promoteCandidate(
          value,
          host,
          guard,
          expectedWorking: saved,
        ),
      );
      failedHost.beforeFailure = candidate.cancel;
      await candidate.verify(approved: true);
      expect(candidate.history.single.snapshot.steps.last.exitCode, 65);
      expect(
        candidate.history.single.snapshot.steps.last.output,
        contains('Undefined name'),
      );
      expect(candidate.history.single.status, 'stopped');
      expect(candidateHost.operations, ['resolve', 'analyze']);
      expect(candidate.canPromote, isFalse);
      expect(workingHost.server, isTrue);
    },
  );

  test(
    'transient exit checkpoint failure retains observed result in fallback',
    () async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      final failedHost = FailedCheckHost();
      candidateHost = failedHost;
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: candidateHost,
        publish: (value, host, guard) => working.promoteCandidate(
          value,
          host,
          guard,
          expectedWorking: saved,
        ),
      );
      failedHost.beforeFailure = () {
        records.beforeCommit = () async {
          records.beforeCommit = null;
          throw StateError('transient result write refusal');
        };
      };
      await candidate.verify(approved: true);
      final retained = candidate.history.single;
      expect(retained.finished, isTrue);
      expect(retained.snapshot.steps.last.operation, 'analyze');
      expect(retained.snapshot.steps.last.exitCode, 65);
      expect(retained.snapshot.steps.last.output, contains('Undefined name'));
      expect(candidate.result.steps.last.exitCode, 65);
      expect(candidateHost.operations, ['resolve', 'analyze']);
      expect(candidate.canPromote, isFalse);
      expect(workingHost.server, isTrue);
    },
  );

  for (final close in [false, true]) {
    test(
      'failed outcome checkpoint retains closed state close=$close',
      () async {
        final initial = candidate.result, evidence = candidate.evidence;
        final publish = candidate.publish;
        candidate.dispose();
        final host = FailedOutcomeCheckpointHost();
        candidate = SourceCandidateController(
          project: project,
          candidate: initial,
          evidence: evidence,
          records: records,
          host: host,
          publish: publish,
        );
        final entered = Completer<void>(), release = Completer<void>();
        host.beforeFailure = () {
          records.beforeCommit = () async {
            records.beforeCommit = null;
            entered.complete();
            await release.future;
            throw StateError('PRIVATE_FAILURE_CHECKPOINT');
          };
        };
        var notifications = 0;
        candidate.addListener(() {
          notifications++;
        });
        final running = candidate.verify(approved: true);
        await entered.future;
        final priorError = candidate.error;
        expect(priorError, isNotNull);
        final before = Map.of(records.values);
        if (close) candidate.dispose();
        final count = notifications;
        release.complete();
        await running;
        expect(records.values, before);
        expect(candidate.busy, isFalse);
        expect(candidate.error, isNot(contains('PRIVATE')));
        expect(host.operations, isEmpty);
        if (close) {
          expect(candidate.error, priorError);
          expect(notifications, count);
        } else {
          expect(candidate.error, contains('checkpoint could not be saved'));
        }
      },
    );
  }

  for (final fail in [false, true]) {
    test(
      'recovery acknowledgement retains closed error state failure=$fail',
      () async {
        final initial = candidate.result, evidence = candidate.evidence;
        final publish = candidate.publish;
        candidate.dispose();
        final host = InterruptedCheckHost()..stop = () {};
        candidate = SourceCandidateController(
          project: project,
          candidate: initial,
          evidence: evidence,
          records: records,
          host: host,
          publish: publish,
        );
        await candidate.verify(approved: true);
        final run = candidate.history.single;
        final priorError = candidate.error;
        expect(priorError, isNotNull);
        final before = Map.of(records.values);
        final workingKey = 'studio.generation.v1.${project.id}';
        final entered = Completer<void>(), release = Completer<void>();
        Future<void> hold() async {
          records.beforeCommit = null;
          records.afterCommit = null;
          entered.complete();
          await release.future;
          if (fail) throw StateError('PRIVATE_ACK_STORAGE');
        }

        if (fail) {
          records.beforeCommit = hold;
        } else {
          records.afterCommit = hold;
        }
        var notifications = 0;
        candidate.addListener(() {
          notifications++;
        });
        final acknowledgement = candidate.acknowledgeStopped(run);
        await entered.future;
        candidate.dispose();
        final closedNotifications = notifications;
        release.complete();
        await acknowledgement;
        expect(candidate.error, priorError);
        expect(notifications, closedNotifications);
        expect(candidate.busy, isFalse);
        expect(records.getString(workingKey), before[workingKey]);
        if (fail) expect(records.values, before);
      },
    );
  }

  for (final mode in ['signalDispose', 'lateStopWrite']) {
    test('candidate Stop retains closed error state $mode', () async {
      final initial = candidate.result, evidence = candidate.evidence;
      final publish = candidate.publish;
      candidate.dispose();
      final host = ClosingStopSignalHost();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: publish,
      );
      final workingKey = 'studio.generation.v1.${project.id}';
      final workingBefore = records.getString(workingKey);
      expect(workingBefore, isNotNull);
      final release = Completer<void>();
      var notifications = 0, closedNotifications = 0;
      candidate.addListener(() {
        notifications++;
      });
      host.stop = () {
        if (mode == 'signalDispose') {
          host.onSignal = candidate.dispose;
          candidate.cancel();
        } else {
          records.beforeCommit = () async {
            records.beforeCommit = null;
            await release.future;
            throw StateError('PRIVATE_STOP_STORAGE');
          };
          candidate.cancel();
          candidate.dispose();
          release.complete();
        }
        closedNotifications = notifications;
      };
      await candidate.verify(approved: true);
      expect(candidate.isDisposed, isTrue);
      expect(notifications, closedNotifications);
      expect(candidate.error, isNull);
      expect(candidate.stopRequestSaveError, isNull);
      expect(candidate.stopRequestSaving, isFalse);
      expect(host.operations, isEmpty);
      expect(records.getString(workingKey), workingBefore);
    });
  }

  test(
    'runtime signalling failure does not discard the durable Stop request',
    () async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      final host = FailingStopSignalHost();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: (_, _, _) => throw StateError('Unexpected promotion'),
      );
      host.stop = candidate.cancel;
      await candidate.verify(approved: true);
      expect(host.cancellations, greaterThanOrEqualTo(1));
      expect(candidate.stopRequestFor(candidate.history.single), isNotNull);
      expect(candidate.stopRequestSaveError, isNull);
      expect(candidate.error, isNot(contains('private runtime')));
      expect(candidate.history.single.snapshot.steps, isEmpty);
      expect(candidate.history.single.finished, isFalse);
    },
  );

  test(
    'late Stop retains actual successful exits and a separate request',
    () async {
      records.beforeCommit = () async {
        final journal = CandidateVerificationStore(records, project.id).load();
        if (journal.runs.isNotEmpty &&
            journal.runs.last.snapshot.steps.length == 4) {
          records.beforeCommit = null;
          candidate.cancel();
        }
      };
      await candidate.verify(approved: true);
      final run = candidate.history.single;
      expect(run.snapshot.steps.length, 4);
      expect(
        run.snapshot.steps.every(
          (step) => step.exitCode == 0 && !step.cancelled,
        ),
        isTrue,
      );
      expect(candidate.stopRequestFor(run), isNotNull);
      expect(candidate.stopRequestSaveError, isNull);
      expect(candidate.canPromote, isFalse);
      expect(candidate.savedExecutionFor(run)!.phase.name, 'verifying');
    },
  );

  test(
    'Stop save failure still signals immediately and retains unknown exits',
    () async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      final workingBefore = records.getString(
        'studio.generation.v1.${project.id}',
      );
      candidate.dispose();
      final host = InterruptedCheckHost();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: (_, _, _) => throw StateError('Unexpected promotion'),
      );
      host.stop = () {
        records.failCommit = true;
        candidate.cancel();
        expect(host.cancellations, 1);
        expect(candidate.stopRequestSaving, isTrue);
      };
      await candidate.verify(approved: true);
      records.failCommit = false;
      expect(candidate.stopRequestSaveError, contains('could not be saved'));
      expect(candidate.history.single.finished, isFalse);
      expect(candidate.history.single.snapshot.steps, isEmpty);
      expect(candidate.stopRequestFor(candidate.history.single), isNull);
      expect(
        records.getString('studio.generation.v1.${project.id}'),
        workingBefore,
      );
    },
  );

  test(
    'Stop during startup refuses dispatch without inventing a saved request',
    () async {
      final gate = Completer<void>();
      final entered = Completer<void>();
      records.beforeCommit = () async {
        records.beforeCommit = null;
        entered.complete();
        await gate.future;
      };
      final verification = candidate.verify(approved: true);
      await entered.future;
      candidate.cancel();
      expect(candidateHost.cancellations, 1);
      gate.complete();
      await verification;
      expect(candidateHost.verifications, 0);
      expect(candidate.history, isEmpty);
      expect(candidate.stopRequestSaveError, isNull);
      expect(
        records.values.keys.where(
          (key) => key.startsWith(CandidateVerificationStore.stopPrefix),
        ),
        isEmpty,
      );
    },
  );

  test(
    'Stop intent persists through disposal while its write is pending',
    () async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      final host = InterruptedCheckHost();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: (_, _, _) => throw StateError('Unexpected promotion'),
      );
      final gate = Completer<void>();
      final entered = Completer<void>();
      host.stop = () {
        records.beforeCommit = () async {
          records.beforeCommit = null;
          entered.complete();
          await gate.future;
        };
        candidate.cancel();
        expect(host.cancellations, 1);
        candidate.dispose();
      };
      var notifications = 0;
      candidate.addListener(() => notifications++);
      final verification = candidate.verify(approved: true);
      await entered.future;
      notifications = 0;
      gate.complete();
      await verification;
      expect(notifications, 0);
      final store = CandidateVerificationStore(records, project.id);
      final run = store.load().runs.single;
      expect(store.stopRequestFor(run), isNotNull);
      expect(run.finished, isFalse);
      expect(run.snapshot.pendingOperation, 'resolve');
      expect(run.snapshot.steps, isEmpty);
    },
  );

  testWidgets(
    'reopened history shows saved Stop separately without mutating journal',
    (tester) async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      final host = InterruptedCheckHost();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: (_, _, _) => throw StateError('Unexpected promotion'),
      );
      host.stop = candidate.cancel;
      await candidate.verify(approved: true);
      final run = candidate.history.single;
      final request = candidate.stopRequestFor(run)!;
      candidate.dispose();
      candidate = SourceCandidateController(
        project: project,
        candidate: run.snapshot,
        evidence: evidence,
        records: records,
        host: FixtureHost(),
        publish: (_, _, _) => throw StateError('Unexpected promotion'),
      );
      expect(
        candidate.stopRequestFor(candidate.history.single)!.toJson(),
        request.toJson(),
      );
      final before = Map.of(records.values);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SourceCandidateView(
                controller: candidate,
                actionsEnabled: false,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Saved candidate check runs'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.textContaining('Run 1:'));
      await tester.tap(find.textContaining('Run 1:'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Saved Stop request. This does not confirm command exit or cleanup.',
        ),
        findsOneWidget,
      );
      expect(records.values, before);
      expect(candidate.canPromote, isFalse);
      expect(candidate.history.single.snapshot.steps, isEmpty);
    },
  );

  test(
    'corrupt Stop evidence remains separate from valid interrupted history',
    () async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      final host = InterruptedCheckHost();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: (_, _, _) => throw StateError('Unexpected promotion'),
      );
      host.stop = candidate.cancel;
      await candidate.verify(approved: true);
      final run = candidate.history.single;
      final key = '${CandidateVerificationStore.stopPrefix}${run.dispatchId}';
      records.values[key] = '{private damaged stop evidence';
      candidate.dispose();
      candidate = SourceCandidateController(
        project: project,
        candidate: run.snapshot,
        evidence: evidence,
        records: records,
        host: FixtureHost(),
        publish: (_, _, _) => throw StateError('Unexpected promotion'),
      );
      expect(candidate.historyError, isNull);
      expect(candidate.stopRequestHistoryError, isNotNull);
      expect(
        candidate.stopRequestHistoryError,
        isNot(contains('private damaged')),
      );
      expect(candidate.stopRequestFor(candidate.history.single), isNull);
      expect(records.values[key], '{private damaged stop evidence');
      expect(candidate.history.single.finished, isFalse);
    },
  );

  test(
    'Stop preserves a pending command as interrupted in saved history',
    () async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      final host = InterruptedCheckHost();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: (value, host, guard) =>
            throw StateError('Unexpected publication'),
      );
      host.stop = candidate.cancel;

      await candidate.verify(approved: true);
      final retained = candidate.history.single;
      expect(retained.finished, isFalse);
      expect(retained.snapshot.pendingOperation, 'resolve');
      final before = Map<String, String>.of(records.values);
      expect(candidate.savedExecutionFor(retained)!.phase.name, 'executing');
      expect(records.values, before);
      expect(retained.snapshot.steps, isEmpty);
      expect(candidate.canPromote, isFalse);
    },
  );

  for (final complete in [false, true]) {
    testWidgets('saved execution visible without replay: completed=$complete', (
      tester,
    ) async {
      await candidate.verify(approved: true);
      if (complete) expect(await candidate.promote(approved: true), isTrue);
      final run = candidate.history.single;
      final before = Map<String, String>.of(records.values);
      final calls = candidateHost.verifications;
      final previous = candidate;
      candidate = SourceCandidateController(
        project: project,
        candidate: previous.result,
        evidence: previous.evidence,
        records: records,
        host: candidateHost,
        publish: (value, host, guard) => throw StateError('Unexpected replay'),
      );
      previous.dispose();
      final phase = complete ? 'completed' : 'verifying';
      expect(candidate.savedExecutionFor(run)!.phase.name, phase);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SourceCandidateView(controller: candidate),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Saved candidate check runs'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Run 1: checks passed'));
      await tester.tap(find.text('Run 1: checks passed'));
      await tester.pumpAndSettle();
      expect(find.text('Saved dispatch: ${run.dispatchId}'), findsOneWidget);
      expect(find.textContaining('Saved execution: $phase'), findsOneWidget);
      expect(records.values, before);
      expect(candidateHost.verifications, calls);
    });
  }

  test('missing and corrupt execution evidence remains unavailable', () async {
    await candidate.verify(approved: true);
    final run = candidate.history.single;
    final key = 'studio.agentExecution.v1.${run.dispatchId!.split(':').first}';
    final legacy = CandidateVerificationRun.fromJson(
      Map<String, dynamic>.from(run.toJson())..remove('dispatchId'),
    );
    expect(candidate.savedExecutionFor(legacy), isNull);
    final saved = records.values.remove(key)!;
    expect(candidate.savedExecutionFor(run), isNull);
    records.values[key] = saved.replaceFirst('"taskId":"', '"taskId":"other-');
    expect(candidate.savedExecutionFor(run), isNull);
    records.values[key] = 'unreadable';
    expect(candidate.savedExecutionFor(run), isNull);
    expect(records.values[key], 'unreadable');
  });

  testWidgets(
    'interrupted receipts display separately without rewriting unknown exits',
    (tester) async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      final host = ReceiptCheckHost();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: (_, _, _) => throw StateError('Unexpected publication'),
      );
      host.stop = candidate.cancel;
      await candidate.verify(approved: true);
      await tester.pump();
      final run = candidate.history.single;
      expect(host.prepared!.dispatchId, run.dispatchId);
      expect(host.preparations, 1);
      expect(candidate.receiptsFor(run).single.result.exitCode, -1);
      expect(
        candidate.recoveryStatusFor(run)!.reason,
        CandidateRecoveryReason.retainedExit,
      );
      expect(candidate.recoveryStatusFor(run)!.exitCode, -1);
      expect(run.finished, isFalse);
      expect(run.snapshot.steps, isEmpty);
      expect(run.snapshot.pendingOperation, 'resolve');
      expect(candidate.canPromote, isFalse);
      final before = Map.of(records.values);
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child ?? const SizedBox(),
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: SourceCandidateView(controller: candidate),
            ),
          ),
        ),
      );
      await tester.ensureVisible(find.text('Saved candidate check runs'));
      await tester.tap(find.text('Saved candidate check runs'));
      await tester.pumpAndSettle();
      final label = find.text('Run 1: interrupted or still active');
      await tester.ensureVisible(label);
      await tester.tap(label);
      await tester.pumpAndSettle();
      expect(
        find.text('Retained resolve result: exit -1 (cancelled)'),
        findsOneWidget,
      );
      expect(
        find.text('Cleanup remains unknown in this retained record.'),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is SelectableText &&
              (widget.data?.startsWith(
                    'Recovery: The retained resolve exit is -1.',
                  ) ??
                  false),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      expect(records.values, before);
      expect(candidate.canPromote, isFalse);
    },
  );

  test(
    'receipt preparation failure starts no check and preserves working output',
    () async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      final workingBefore = records.getString(
        'studio.generation.v1.${project.id}',
      );
      candidate.dispose();
      final host = ReceiptCheckHost()..failPreparation = true;
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: (_, _, _) => throw StateError('Unexpected publication'),
      );
      await candidate.verify(approved: true);
      expect(host.prepared, isNull);
      expect(candidate.history.single.snapshot.pendingOperation, isEmpty);
      expect(candidate.receiptsFor(candidate.history.single), isEmpty);
      expect(
        records.getString('studio.generation.v1.${project.id}'),
        workingBefore,
      );
      expect(candidate.error, isNot(contains('private receipt path')));
    },
  );

  for (final close in [false, true]) {
    test(
      'pending receipt preparation honors ${close ? 'disposal' : 'Stop'} before commands',
      () async {
        final initial = candidate.result;
        final evidence = candidate.evidence;
        final workingBefore = records.getString(
          'studio.generation.v1.${project.id}',
        );
        candidate.dispose();
        final host = ReceiptCheckHost()..preparation = Completer<void>();
        candidate = SourceCandidateController(
          project: project,
          candidate: initial,
          evidence: evidence,
          records: records,
          host: host,
          publish: (_, _, _) => throw StateError('Unexpected publication'),
        );
        final verification = candidate.verify(approved: true);
        await tick();
        expect(host.preparations, 1);
        final before = Map.of(records.values);
        if (close) {
          candidate.dispose();
        } else {
          candidate.cancel();
        }
        host.preparation!.complete();
        await verification;
        expect(host.prepared, isNull);
        expect(
          records.getString('studio.generation.v1.${project.id}'),
          workingBefore,
        );
        if (close) {
          expect(records.values, before);
        } else {
          expect(candidate.history.single.snapshot.pendingOperation, isEmpty);
          expect(candidate.history.single.snapshot.steps, isEmpty);
        }
      },
    );
  }

  test(
    'recovery summary tracks async evidence without writing or stale input',
    () async {
      final initial = candidate.result;
      final evidence = candidate.evidence;
      candidate.dispose();
      final host = ReceiptCheckHost()
        ..deferred = Completer<List<CandidateOperationReceipt>>();
      candidate = SourceCandidateController(
        project: project,
        candidate: initial,
        evidence: evidence,
        records: records,
        host: host,
        publish: (_, _, _) => throw StateError('Unexpected publication'),
      );
      host.stop = candidate.cancel;
      await candidate.verify(approved: true);
      final run = candidate.history.single;
      final before = Map.of(records.values);
      expect(
        candidate.recoveryStatusFor(run)!.reason,
        CandidateRecoveryReason.loading,
      );
      host.deferred!.complete([host.receipt(run)]);
      await tick();
      expect(
        candidate.recoveryStatusFor(run)!.reason,
        CandidateRecoveryReason.retainedExit,
      );
      final stale = CandidateVerificationRun(
        number: run.number,
        startedAt: run.startedAt,
        dispatchId: run.dispatchId,
        finished: run.finished,
        snapshot: GeneratedProject.fromJson({
          ...run.snapshot.toJson(),
          'directory': '/different',
        }),
      );
      expect(candidate.recoveryStatusFor(stale), isNull);
      expect(records.values, before);
      final journalKey = 'studio.candidateChecks.v1.${project.id}';
      records.values[journalKey] = 'unreadable history';
      await candidate.verify(approved: true);
      expect(candidate.historyError, isNotNull);
      expect(
        candidate.recoveryStatusFor(run)!.reason,
        CandidateRecoveryReason.evidenceUnavailable,
      );
      expect(candidate.recoveryStatusFor(run)!.exitCode, isNull);
      expect(records.values[journalKey], 'unreadable history');
    },
  );

  test('mismatched receipt reader cannot relabel another dispatch', () async {
    final initial = candidate.result;
    final evidence = candidate.evidence;
    candidate.dispose();
    final host = ReceiptCheckHost()..mismatch = true;
    candidate = SourceCandidateController(
      project: project,
      candidate: initial,
      evidence: evidence,
      records: records,
      host: host,
      publish: (_, _, _) => throw StateError('Unexpected publication'),
    );
    host.stop = candidate.cancel;
    await candidate.verify(approved: true);
    final before = Map.of(records.values);
    await tick();
    expect(candidate.receiptHistoryError, isNotNull);
    expect(candidate.receiptsFor(candidate.history.single), isEmpty);
    expect(candidate.history.single.finished, isFalse);
    expect(records.values, before);
  });

  test('receipt read errors preserve journal and late reads cannot notify disposed controller', () async {
    final initial = candidate.result;
    final evidence = candidate.evidence;
    candidate.dispose();
    final host = ReceiptCheckHost()..failRead = true;
    candidate = SourceCandidateController(
      project: project,
      candidate: initial,
      evidence: evidence,
      records: records,
      host: host,
      publish: (_, _, _) => throw StateError('Unexpected publication'),
    );
    host.stop = candidate.cancel;
    await candidate.verify(approved: true);
    await tick();
    expect(candidate.receiptHistoryError, isNotNull);
    expect(
      candidate.receiptHistoryError,
      isNot(contains('private receipt path')),
    );
    final before = Map.of(records.values);
    final run = candidate.history.single;
    candidate.dispose();
    host.failRead = false;
    host.deferred = Completer<List<CandidateOperationReceipt>>();
    candidate = SourceCandidateController(
      project: project,
      candidate: run.snapshot,
      evidence: evidence,
      records: records,
      host: host,
      publish: (_, _, _) => throw StateError('Unexpected publication'),
    );
    var notifications = 0;
    candidate.addListener(() => notifications++);
    candidate.dispose();
    host.deferred!.complete([host.receipt(run)]);
    await tick();
    expect(notifications, 0);
    expect(records.values, before);
  });

  for (final state in ['retained', 'missing', 'unavailable']) {
    testWidgets(
      'recovery dialog describes $state evidence and dismissal at narrow2x',
      (tester) async {
        final initial = candidate.result;
        final evidence = candidate.evidence;
        candidate.dispose();
        final host = ReceiptCheckHost();
        if (state == 'missing') {
          host.deferred = Completer<List<CandidateOperationReceipt>>()
            ..complete([]);
        }
        if (state == 'unavailable') host.failRead = true;
        candidate = SourceCandidateController(
          project: project,
          candidate: initial,
          evidence: evidence,
          records: records,
          host: host,
          publish: (_, _, _) => throw StateError('Unexpected publication'),
        );
        host.stop = candidate.cancel;
        await candidate.verify(approved: true);
        await tester.pump();
        final before = Map.of(records.values);
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child ?? const SizedBox(),
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: SourceCandidateView(controller: candidate),
              ),
            ),
          ),
        );
        final resolve = find.widgetWithText(
          TextButton,
          'Resolve interrupted verification',
        );
        await tester.ensureVisible(resolve);
        await tester.tap(resolve);
        await tester.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        final description = tester
            .widget<Text>(
              find.descendant(
                of: dialog,
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is Text &&
                      (widget.data?.startsWith(
                            'Check that the previous resolve',
                          ) ??
                          false),
                ),
              ),
            )
            .data!;
        expect(description, contains('inspect any candidate changes'));
        expect(description, contains('Confirm only after checking'));
        if (state == 'retained') {
          expect(description, contains('retained resolve exit is -1'));
          expect(description, contains('cleanup remain unknown'));
          expect(description, isNot(contains('Its exit outcome is unknown')));
        } else if (state == 'missing') {
          expect(
            description,
            contains('No actual exit was retained for resolve'),
          );
        } else {
          expect(description, contains('completion evidence is unavailable'));
        }
        expect(description, contains('Stop request is saved'));
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.text('Keep interrupted'));
        await tester.tap(find.text('Keep interrupted'));
        await tester.pumpAndSettle();
        expect(records.values, before);
        expect(candidate.history.single.finished, isFalse);
        expect(candidate.canPromote, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('recovery dialog preserves dismissal and requires fresh consent', (
    tester,
  ) async {
    final initial = candidate.result;
    final evidence = candidate.evidence;
    candidate.dispose();
    final host = InterruptedCheckHost();
    candidate = SourceCandidateController(
      project: project,
      candidate: initial,
      evidence: evidence,
      records: records,
      host: host,
      publish: (value, host, guard) =>
          throw StateError('Unexpected publication'),
    );
    host.stop = candidate.cancel;
    await candidate.verify(approved: true);
    final before = candidate.history.single.toJson();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: candidate,
              builder: (_, _) => SourceCandidateView(controller: candidate),
            ),
          ),
        ),
      ),
    );
    final resolve = find.widgetWithText(
      TextButton,
      'Resolve interrupted verification',
    );
    await tester.ensureVisible(resolve);
    await tester.tap(resolve);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep interrupted'));
    await tester.pumpAndSettle();
    expect(candidate.history.single.toJson(), before);
    final checkbox = find.byType(CheckboxListTile).first;
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
    await tester.ensureVisible(resolve);
    await tester.tap(resolve);
    await tester.pumpAndSettle();
    await tester.tap(find.text('I checked the process and changes'));
    await tester.pumpAndSettle();
    expect(candidate.history.single.finished, isTrue);
    final acknowledgedRun = candidate.history.single;
    expect(candidate.acknowledgementFor(acknowledgedRun), isNotNull);
    expect(candidate.history.single.snapshot.steps, isEmpty);
    final verify = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Verify candidate in sandbox'),
    );
    expect(verify.onPressed, isNull);
    final after = Map.of(records.values);
    final working = records.getString('studio.generation.v1.${project.id}');
    candidate.dispose();
    candidate = SourceCandidateController(
      project: project,
      candidate: acknowledgedRun.snapshot,
      evidence: evidence,
      records: records,
      host: FixtureHost(),
      publish: (_, _, _) => throw StateError('Unexpected publication'),
    );
    expect(
      candidate
          .acknowledgementFor(candidate.history.single)!
          .matches(project.id, acknowledgedRun),
      isTrue,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SourceCandidateView(controller: candidate),
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Saved candidate check runs'));
    await tester.tap(find.text('Saved candidate check runs'));
    await tester.pumpAndSettle();
    final label = find.text('Run 1: stopped');
    await tester.ensureVisible(label);
    await tester.tap(label);
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            (widget.data?.startsWith(
                  'Operator recovery acknowledgement saved at',
                ) ??
                false),
      ),
      findsOneWidget,
    );
    expect(records.values, after);
    expect(records.getString('studio.generation.v1.${project.id}'), working);
    expect(tester.takeException(), isNull);
    final actionKey =
        '${CandidateVerificationStore.recoveryPrefix}${acknowledgedRun.dispatchId}';
    records.values[actionKey] = '{private-corrupt-action';
    final corrupt = Map.of(records.values);
    candidate.dispose();
    candidate = SourceCandidateController(
      project: project,
      candidate: acknowledgedRun.snapshot,
      evidence: evidence,
      records: records,
      host: FixtureHost(),
      publish: (_, _, _) => throw StateError('Unexpected publication'),
    );
    expect(candidate.historyError, isNull);
    expect(candidate.history.single.finished, isTrue);
    expect(candidate.acknowledgementHistoryError, contains('unreadable'));
    expect(
      candidate.acknowledgementHistoryError,
      isNot(contains('private-corrupt-action')),
    );
    expect(candidate.acknowledgementFor(candidate.history.single), isNull);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SourceCandidateView(controller: candidate),
          ),
        ),
      ),
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            (widget.data?.startsWith(
                  'Saved recovery acknowledgement is unreadable.',
                ) ??
                false),
      ),
      findsOneWidget,
    );
    expect(records.values, corrupt);
    expect(tester.takeException(), isNull);
  });

  testWidgets('stale recovery dialog preserves changed saved evidence', (
    tester,
  ) async {
    final initial = candidate.result;
    final evidence = candidate.evidence;
    candidate.dispose();
    final host = InterruptedCheckHost();
    candidate = SourceCandidateController(
      project: project,
      candidate: initial,
      evidence: evidence,
      records: records,
      host: host,
      publish: (value, host, guard) =>
          throw StateError('Unexpected publication'),
    );
    host.stop = candidate.cancel;
    await candidate.verify(approved: true);
    final before = candidate.history.single.toJson();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: candidate,
              builder: (_, _) => SourceCandidateView(controller: candidate),
            ),
          ),
        ),
      ),
    );
    final resolve = find.widgetWithText(
      TextButton,
      'Resolve interrupted verification',
    );
    await tester.ensureVisible(resolve);
    await tester.tap(resolve);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep interrupted'));
    await tester.pumpAndSettle();
    expect(candidate.history.single.toJson(), before);
    final checkbox = find.byType(CheckboxListTile).first;
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
    await tester.ensureVisible(resolve);
    await tester.tap(resolve);
    await tester.pumpAndSettle();
    final key = 'studio.candidateChecks.v1.${project.id}';
    final changed = jsonDecode(records.getString(key)!) as Map<String, dynamic>;
    (changed['runs'] as List).last['startedAt'] = '2026-11-17T00:00:00.000Z';
    final replacement = jsonEncode(changed);
    records.values[key] = replacement;
    await tester.tap(find.text('I checked the process and changes'));
    await tester.pumpAndSettle();
    expect(candidate.history.single.finished, isFalse);
    expect(records.getString(key), replacement);
    expect(
      candidate.error,
      contains('Recovery acknowledgement could not be confirmed'),
    );
    expect(candidate.history.single.snapshot.steps, isEmpty);
    final verify = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Verify candidate in sandbox'),
    );
    expect(verify.onPressed, isNull);
  });

  test('retries preserve actual results in separate saved runs', () async {
    candidateHost.throwAnalyze = true;
    await candidate.verify(approved: true);
    final first = candidate.history.single.snapshot.toJson();
    expect(candidate.history.single.finished, isTrue);
    candidateHost.throwAnalyze = false;
    await candidate.verify(approved: true);
    expect(candidate.history.length, 2);
    expect(candidate.history.first.snapshot.toJson(), first);
    expect(candidate.history.last.status, 'checks passed');
    expect(candidate.history.last.number, 2);
    expect(workingHost.server, isTrue);
  });

  test(
    'corrupt journal blocks host entry without replacing evidence',
    () async {
      final key = 'studio.candidateChecks.v1.${project.id}';
      records.values[key] = '{broken';
      await candidate.verify(approved: true);
      expect(candidateHost.verifications, 0);
      expect(records.values[key], '{broken');
      expect(candidate.historyError, contains('unreadable'));
      expect(workingHost.server, isTrue);
    },
  );

  test(
    'approval withdrawal during verification rejects later commands',
    () async {
      candidateHost.afterResolve = () async => PlanApprovalStore(records)
          .save(project, ConversationStore(records).load(project.id), false);
      await candidate.verify(approved: true);
      expect(candidateHost.operations, ['resolve']);
      expect(candidate.error, contains('stopped'));
      expect(workingHost.server, isTrue);
    },
  );

  test('preview failure and atomic save failure retain old pointer and live server', () async {
    await candidate.verify(approved: true);
    final old = records.getString('studio.generation.v1.${project.id}');
    candidateHost.previewGate = Completer<Uri>()
      ..completeError(StateError('preview unavailable'));
    expect(await candidate.promote(approved: true), isFalse);
    expect(workingHost.server, isTrue);
    candidateHost.previewGate = null;
    records.failCommit = true;
    final executionKey =
        'studio.agentExecution.v1.${candidate.history.last.dispatchId!.split(':').first}';
    final executionBefore = records.getString(executionKey);
    expect(await candidate.promote(approved: true), isFalse);
    expect(records.getString(executionKey), executionBefore);
    expect(jsonDecode(executionBefore!)['phase'], 'verifying');
    expect(candidateHost.server, isFalse);
    expect(workingHost.server, isTrue);
    expect(records.getString('studio.generation.v1.${project.id}'), old);
    expect(working.result!.directory, '/working');
  });

  test(
    'concurrent approval/build changes at commit refuse without overwriting',
    () async {
      await candidate.verify(approved: true);
      records.beforeCommit = () async {
        // Approval withdrawal itself commits through this store.
        records.beforeCommit = null;
        await PlanApprovalStore(records)
            .save(project, ConversationStore(records).load(project.id), false);
      };
      expect(await candidate.promote(approved: true), isFalse);
      expect(PlanApprovalStore(records).load(project.id)!.approved, isFalse);
      expect(workingHost.server, isTrue);
      expect(
        SourceGenerationStore(records).load(project.id)!.directory,
        '/working',
      );
      expect(candidateHost.server, isFalse);
    },
  );

  test(
    'checkpoint write failure never executes and disposal stops owned host',
    () async {
      records.failCommit = true;
      await candidate.verify(approved: true);
      expect(candidateHost.operations, isEmpty);
      expect(candidate.canPromote, isFalse);
      expect(workingHost.server, isTrue);
      candidate.dispose();
      expect(candidateHost.disposed, isTrue);
      expect(
        jsonDecode(
          records.getString('studio.generation.v1.${project.id}')!,
        )['directory'],
        '/working',
      );
    },
  );
  test('working build changed since review cannot be replaced', () async {
    await candidate.verify(approved: true);
    await SourceGenerationStore(records)
        .save(project.id, saved.copy(error: 'changed working record'));
    expect(await candidate.promote(approved: true), isFalse);
    expect(workingHost.server, isTrue);
    expect(candidateHost.server, isFalse);
  });

  testWidgets('narrow enlarged candidate consent and explicit promotion flow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: candidate,
            builder: (_, _) => ListView(
              padding: const EdgeInsets.all(16),
              children: [SourceCandidateView(controller: candidate)],
            ),
          ),
        ),
      ),
    );
    Future<void> tapText(String text) async {
      await tester.scrollUntilVisible(
        find.text(text),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text(text));
      await tester.pumpAndSettle();
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await tapText('I approve confined candidate verification');
    await tapText('Verify candidate in sandbox');
    expect(candidate.result.phase, SourceGenerationPhase.ready);
    expect(working.result!.directory, '/working');
    await tapText('Promote verified candidate and refresh preview');
    expect(candidate.promoted, isTrue);
    expect(working.result!.directory, '/candidate');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  test('confinement marker survives roundtrip and rejects unsupported types/versions', () {
    final raw = candidate.result.toJson();
    expect(GeneratedProject.fromJson(raw).confined, isTrue);
    for (final bad in [null, true, 1.0, '1', 2]) {
      expect(
        () => GeneratedProject.fromJson({...raw, 'confinementVersion': bad}),
        throwsFormatException,
      );
    }
  });
  test('publication refuses reuse of the live working preview host', () async {
    await candidate.verify(approved: true);
    await expectLater(
      working.promoteCandidate(
        candidate.result,
        workingHost,
        () {},
        expectedWorking: saved,
      ),
      throwsStateError,
    );
    expect(workingHost.server, isTrue);
    expect(working.result!.directory, '/working');
  });
}
