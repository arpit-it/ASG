// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/published_task_evidence_controller.dart';
import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/controllers/source_review_controller.dart';
import 'package:asg/controllers/source_generation_controller.dart';
import 'package:asg/models/selected_repair_request.dart';
import 'package:asg/models/agent_task_decision.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/models/prerequisite_preparation_evidence.dart';
import 'package:asg/services/agent_session_admission.dart';
import 'package:asg/services/agent_task_decision_store.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/candidate_request_lineage_store.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/agent_task_history_store.dart';
import 'package:asg/services/approved_source_proposer.dart';
import 'package:asg/services/candidate_repair_lineage_store.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/generation_host.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/published_task_evidence_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirement_check_report_store.dart';
import 'package:asg/services/source_edit_proposer.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'candidate_reopen_context_test.dart' show reopenAfter;
import 'named_check_observation_test.dart' as named;
import 'planning_conversation_test.dart' show project;
import 'published_task_evidence_store_test.dart' show evidenceFixture;
import 'saved_candidate_recovery_native_acceptance_test.dart'
    show ReopenInspectionHost;
import 'source_edit_proposer_test.dart' show FakeProvider;
import 'source_review_native_acceptance_test.dart' show CandidateFolderPicker;

class ControlledRequestIdentityProvider extends FakeProvider
    implements ModelResponseIdentityProvider {
  String? responseId;
  final started = Completer<void>();
  @override
  Stream<String> generate(String prompt) {
    if (!started.isCompleted) {
      started.complete();
    }
    return super.generate(prompt);
  }

  @override
  String? get completedResponseModel => responseId;
}

// SUPPLIED fixed command observations only; no command or source file runs.
class ControlledRepairFailureHost extends ReopenInspectionHost {
  @override
  Future<GeneratedProject> verify(
    GeneratedProject p,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    verifications++;
    var current = p.copy(
      phase: SourceGenerationPhase.verifying,
      steps: [],
      checkpointVersion: 1,
    );
    for (final task in p.tasks!) {
      current = current.copy(pendingOperation: task.operation.name);
      await progress(current);
      operations.add(task.operation.name);
      final failed = task.operation.name == 'analyze';
      current = current.copy(
        phase: failed
            ? SourceGenerationPhase.failed
            : SourceGenerationPhase.verifying,
        pendingOperation: '',
        failedOperation: '',
        steps: [
          ...current.steps,
          GenerationStep(
            operation: task.operation.name,
            exitCode: failed ? 65 : 0,
            output: failed
                ? 'CONTROLLED analyze diagnostic lib/main.dart:7'
                : 'passed',
          ),
        ],
      );
      await progress(current);
      if (failed) return current;
    }
    throw StateError('Controlled fixture expected analysis failure');
  }
}

enum _ConfirmationBoundary {
  reportChangedWhileCommitWaits,
  competingConfirmations,
  sessionCancellation,
  sessionCancellationAfterDecision,
  dependentTaskAfterRepair,
  dependentTaskWithChangedPrerequisite,
  dependentTaskWithCorruptWorking,
  withdrawBeforeSave,
  withdrawAfterSave,
  disposeBeforeSave,
  disposeAfterSave,
}

// Only decision publication is intercepted; native validation/CAS/commit remain real.
class _DecisionBoundaryRecords implements ConditionalRecordStorage {
  _DecisionBoundaryRecords(this.inner);
  final ConditionalRecordStorage inner;
  Future<void> Function()? beforeCommit;
  void Function()? beforeSave, afterSave;
  int commits = 0;
  Map<String, String> updates = {};
  @override
  String? getString(String key) => inner.getString(key);
  @override
  Future<bool> setString(String key, String value) =>
      inner.setString(key, value);
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    this.updates = Map.of(updates);
    await beforeCommit?.call();
    await inner.commitRecords(
      expected: expected,
      updates: updates,
      authorize: () {
        beforeSave?.call();
        authorize();
      },
    );
    afterSave?.call();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final (changedReport, boundary)
      in const <(bool?, _ConfirmationBoundary?)>[
        (null, null),
        (false, null),
        (true, null),
        (null, _ConfirmationBoundary.reportChangedWhileCommitWaits),
        (null, _ConfirmationBoundary.competingConfirmations),
        (null, _ConfirmationBoundary.sessionCancellation),
        (null, _ConfirmationBoundary.sessionCancellationAfterDecision),
        (null, _ConfirmationBoundary.dependentTaskAfterRepair),
        (null, _ConfirmationBoundary.dependentTaskWithChangedPrerequisite),
        (null, _ConfirmationBoundary.dependentTaskWithCorruptWorking),
        (null, _ConfirmationBoundary.withdrawBeforeSave),
        (null, _ConfirmationBoundary.withdrawAfterSave),
        (null, _ConfirmationBoundary.disposeBeforeSave),
        (null, _ConfirmationBoundary.disposeAfterSave),
      ]) {
    test(
      'native selected repair confirmation with SUPPLIED CONTROLLED results changedReport=$changedReport boundary=$boundary',
      () async {
        final dependentWorkflow = const {
          _ConfirmationBoundary.dependentTaskAfterRepair,
          _ConfirmationBoundary.dependentTaskWithChangedPrerequisite,
          _ConfirmationBoundary.dependentTaskWithCorruptWorking,
        }.contains(boundary);
        final seed = await evidenceFixture(
          allAuthoredRules: true,
          taskId: 'Tresolve',
        );
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final root = await Directory.systemTemp.createTemp(
          'asg-lineage-decision-',
        );
        final dbPath = '${root.path}/records.db';
        var db = await databaseFactoryIo.openDatabase(dbPath);
        SourceReviewController? review;
        SavedCandidateRecoveryController? recovery;
        PublishedTaskEvidenceController? decision;
        SourceGenerationController? nextOwner;
        try {
          var records = await StudioDatabase.migrate(db, prefs);
          for (final e in seed.records.values.entries) {
            await records.setString(e.key, e.value);
          }
          final current = SourceGenerationStore(records).load(project.id)!;
          final selected = AgentSessionStore(
            records,
            project,
          ).load(seed.session.sessionId)!;
          final provider = ControlledRequestIdentityProvider();
          final repairProvider = ControlledRequestIdentityProvider();
          var providerCalls = 0, candidateHosts = 0, preparations = 0;
          final after = '$reopenAfter\n// controlled subsequent request';
          final repairAfter = '$after\n// controlled repair';
          review = SourceReviewController(
            project: project,
            generated: current,
            records: records,
            selectedSession: selected,
            proposer: ApprovedSourceProposer(
              records,
              proposer: SourceEditProposer(
                createProvider: (config) {
                  final active = providerCalls++ == 0
                      ? provider
                      : repairProvider;
                  active.responseId = config.model;
                  return active;
                },
              ),
            ),
            readSnapshot: (source, paths) async => {
              'lib/main.dart': source.directory == '/lineage-candidate'
                  ? after
                  : reopenAfter,
            },
            folderPicker: CandidateFolderPicker(),
            createCandidateHost: () => candidateHosts++ == 0
                ? ControlledRepairFailureHost()
                : ReopenInspectionHost(),
            publishCandidate: (_, _, _) async =>
                throw StateError('Unexpected early promotion'),
            prepareCandidate:
                ({
                  required project,
                  required generated,
                  required evidence,
                  required records,
                  required parent,
                  required checkActive,
                }) async {
                  checkActive();
                  return GeneratedProject(
                    directory: ++preparations == 1
                        ? '/lineage-candidate'
                        : '/repair-lineage-candidate',
                    sdk: generated.sdk,
                    python: generated.python,
                    confined: true,
                    sources: {
                      ...generated.sources,
                      'lib/main.dart': sha256
                          .convert(
                            utf8.encode(evidence.proposal.changes.single.after),
                          )
                          .toString(),
                    },
                    sourceRequest: evidence.modelRequest,
                    approval: evidence.approval,
                    tasks: generated.tasks,
                  );
                },
          );
          final requesting = review.request('Tresolve', ['lib/main.dart']);
          await provider.started.future.timeout(const Duration(seconds: 5));
          expect(provider.prompt, isNotNull);
          provider.stream.add(
            jsonEncode({
              'summary': 'Controlled lineage change',
              'changes': [
                {
                  'path': 'lib/main.dart',
                  'before': reopenAfter,
                  'after': after,
                },
              ],
            }),
          );
          unawaited(provider.stream.close());
          await requesting;
          expect(review.error, isNull);
          expect(review.proposal!.initialRequestOrigin, isNotNull);
          await review.selectCandidateParent();
          await review.prepareCandidate();
          expect(review.error, isNull);
          final failedCandidate = review.candidateSession!;
          await failedCandidate.verify(approved: true);
          final failedRun = failedCandidate.history.last;
          expect(failedCandidate.error, isNull);
          expect(failedRun.dispatchId, isNotNull);
          expect(failedRun.number, greaterThan(seed.run.number));
          expect(failedRun.dispatchId, isNot(seed.run.dispatchId));
          expect(failedRun.snapshot.phase, SourceGenerationPhase.failed);
          expect(failedRun.snapshot.steps.map((step) => step.operation), [
            'resolve',
            'test',
            'analyze',
          ]);
          expect(failedRun.finished, true);
          expect(failedRun.snapshot.pendingOperation, isEmpty);
          expect(failedRun.snapshot.steps.last.operation, 'analyze');
          expect(failedRun.snapshot.steps.last.exitCode, 65);
          final failedEncoded = jsonEncode(failedRun.toJson());
          final failedExecutionKey =
              'studio.agentExecution.v1.${failedRun.dispatchId!.split(':').first}';
          final failedExecution = records.getString(failedExecutionKey);
          expect(failedExecution, isNotNull);
          final failedHistoryKey = AgentTaskHistoryStore(
            records,
            project.id,
          ).keyFor(failedRun.number);
          final failedHistory = records.getString(failedHistoryKey);
          expect(failedHistory, isNotNull);
          expect(review.canRequestRepair, true);
          final repairing = review.requestRepair(['lib/main.dart']);
          await repairProvider.started.future.timeout(
            const Duration(seconds: 5),
          );
          expect(
            repairProvider.prompt,
            contains('CONTROLLED analyze diagnostic'),
          );
          repairProvider.stream.add(
            jsonEncode({
              'summary': 'Controlled selected repair',
              'changes': [
                {
                  'path': 'lib/main.dart',
                  'before': after,
                  'after': repairAfter,
                },
              ],
            }),
          );
          unawaited(repairProvider.stream.close());
          await repairing;
          expect(review.error, isNull);
          expect(review.proposal!.repairRun!.number, failedRun.number);
          expect(review.proposal!.repairRequestReference, isNotNull);
          final repairReference = review.proposal!.repairRequestReference!;
          expect(repairReference.attemptNumber, greaterThan(0));
          expect(
            repairReference.attemptSha256,
            matches(RegExp(r'^[a-f0-9]{64}$')),
          );
          expect(
            repairReference.originSha256,
            matches(RegExp(r'^[a-f0-9]{64}$')),
          );
          final repairBudgetKey = 'studio.repairAttempts.v1.${project.id}';
          final repairBudget = records.getString(repairBudgetKey);
          expect(repairBudget, isNotNull);
          final repairOriginKey =
              '${SelectedRepairRequest.prefix}${project.id}.${repairReference.attemptNumber}';
          final repairOrigin = records.getString(repairOriginKey);
          expect(repairOrigin, isNotNull);
          await review.selectCandidateParent();
          await review.prepareCandidate();
          expect(review.error, isNull);
          final prepared = review.candidateSession!;
          expect(prepared.evidence.initialRequestOrigin, isNull);
          expect(
            prepared.evidence.repairRequestReference!.encode(),
            repairReference.encode(),
          );
          final requestModel = prepared.evidence.modelRequest!;
          expect(requestModel.model, repairProvider.responseId);
          expect(requestModel.responseModel, repairProvider.responseId);
          final journal = CandidateVerificationStore(records, project.id);
          final admission = await journal.start(
            prepared.result.copy(
              phase: SourceGenerationPhase.verifying,
              steps: [],
              pendingOperation: '',
            ),
            () {},
            reopenBasis: prepared.reopenBasis,
            repairRequestReference: repairReference,
            sessionAdmission: AgentSessionRunAdmission(
              records,
              project,
              prepared.sessionBinding!,
            ),
          );
          final initialLineage = CandidateRepairLineageStore(
            records,
            project.id,
          ).load(admission);
          expect(initialLineage, isNotNull);
          expect(
            initialLineage!.lineage.repairRequestReference.encode(),
            repairReference.encode(),
          );
          review.dispose();
          review = null;
          await db.close();
          db = await databaseFactoryIo.openDatabase(dbPath);
          records = await StudioDatabase.migrate(db, prefs);
          Future<Map<String, String>> snapshot() async => {
            for (final row in await StoreRef<String, String>(
              'records',
            ).find(db))
              row.key: row.value,
          };
          final initialRecords = await snapshot();
          final hosts = <ReopenInspectionHost>[];
          recovery = SavedCandidateRecoveryController(
            project: project,
            records: records,
            selectedSession: AgentSessionStore(
              records,
              project,
            ).load(selected.sessionId)!,
            runNumber: admission.number,
            createHost: () {
              final h = ReopenInspectionHost();
              hosts.add(h);
              return h;
            },
          );
          await recovery.open();
          expect(recovery.error, isNull);
          expect(recovery.evidence!.initialRequestOrigin, isNull);
          expect(
            recovery.evidence!.repairRequestReference!.encode(),
            repairReference.encode(),
          );
          expect(await snapshot(), initialRecords);
          final candidate = recovery.candidate!;
          await candidate.verify(approved: false);
          expect(await snapshot(), initialRecords);
          await candidate.verify(approved: true);
          expect(candidate.error, isNull);
          expect(hosts.last.operations, [
            'resolve',
            'test',
            'analyze',
            'build',
          ]);
          final run = candidate.history.last;
          expect(run.dispatchId, isNot(admission.dispatchId));
          expect(await candidate.promote(approved: true), true);
          final retainedLineage = CandidateRepairLineageStore(
            records,
            project.id,
          ).load(run);
          expect(retainedLineage, isNotNull);
          expect(
            retainedLineage!.lineage.repairRequestReference.encode(),
            repairReference.encode(),
          );
          expect(retainedLineage.attempt.number, repairReference.attemptNumber);
          expect(
            jsonEncode(retainedLineage.attempt.failure.toJson()),
            failedEncoded,
          );
          expect(
            retainedLineage.origin.failedRunSha256,
            SelectedRepairRequest.fingerprint(failedEncoded),
          );
          expect(run.snapshot.sourceRequest, isNotNull);
          expect(run.snapshot.sourceRequest!.toJson(), requestModel.toJson());
          expect(
            jsonEncode(
              CandidateVerificationStore(records, project.id)
                  .load()
                  .runs
                  .singleWhere((r) => r.number == failedRun.number)
                  .toJson(),
            ),
            failedEncoded,
          );
          final reports = RequirementCheckReportStore(records);
          // SUPPLIED controlled named-test metadata exercises admission only.
          // No named test, generated code, source inspection or inference ran.
          await reports.recordNamedTestResult(
            project,
            reports.load(project),
            'R1',
            'Auto',
            named.result(true),
            DateTime.utc(2026, 12, 5),
            authorized: () => true,
          );
          expect(reports.load(project).revisionIdentity, isNotNull);
          final decisionRecords = _DecisionBoundaryRecords(records);
          decision = PublishedTaskEvidenceController(
            PublishedTaskEvidenceStore(decisionRecords, project),
            candidate.sessionBinding!.session,
            run.number,
          )..load();
          expect(decision.error, isNull);
          expect(decision.evidence, isNotNull);
          expect(decision.canConsent, true);
          final beforeConsent = await snapshot();
          expect(await decision.confirm(), false);
          expect(await snapshot(), beforeConsent);
          decision.setConsent(true);
          if (boundary == _ConfirmationBoundary.reportChangedWhileCommitWaits) {
            final arrived = Completer<void>();
            final release = Completer<void>();
            decisionRecords.beforeCommit = () async {
              arrived.complete();
              await release.future;
            };
            final confirming = decision.confirm();
            try {
              await arrived.future;
              expect(decision.busy, isTrue);
              expect(await snapshot(), beforeConsent);
              // SUPPLIED observation replacement through the real native store.
              await reports.recordNamedTestResult(
                project,
                reports.load(project),
                'R1',
                'Auto',
                named.result(true),
                DateTime.utc(2026, 12, 5, 0, 2),
                authorized: () => true,
              );
              final changed = await snapshot();
              expect(changed, isNot(beforeConsent));
              release.complete();
              expect(await confirming, isFalse);
              expect(decisionRecords.commits, 1);
              expect(decision.decision, isNull);
              expect(decision.consent, isFalse);
              expect(decision.canConfirm, isFalse);
              expect(decision.decisionError, contains('not confirmed'));
              expect(await snapshot(), changed);
              decision.dispose();
              decision = null;
              recovery.dispose();
              recovery = null;
              await db.close();
              db = await databaseFactoryIo.openDatabase(dbPath);
              records = await StudioDatabase.migrate(db, prefs);
              final reopened = AgentSessionStore(
                records,
                project,
              ).load(selected.sessionId)!;
              decision = PublishedTaskEvidenceController(
                PublishedTaskEvidenceStore(records, project),
                reopened,
                run.number,
              )..load();
              expect(decision.decision, isNull);
              expect(decision.consent, isFalse);
              expect(decision.canConsent, isTrue);
              expect(await decision.confirm(), isFalse);
              expect(await snapshot(), changed);
              decision.setConsent(true);
              expect(await decision.confirm(), isTrue);
              final fresh = decision.decision!;
              final raw = records.getString(fresh.storageKey)!;
              expect(raw, jsonEncode(fresh.toJson()));
              expect(
                fresh.evidence.toJson()['identity'],
                reports.load(project).revisionIdentity!.toJson(),
              );
              expect(await snapshot(), {...changed, fresh.storageKey: raw});
              fresh.evidence.publication.requireRun(run);
              expect(await decision.confirm(), isFalse);
              expect(await snapshot(), {...changed, fresh.storageKey: raw});
              expect(
                CandidateRepairLineageStore(
                  records,
                  project.id,
                ).load(run)!.lineage.repairRequestReference.encode(),
                repairReference.encode(),
              );
              expect(records.getString(failedExecutionKey), failedExecution);
              expect(records.getString(failedHistoryKey), failedHistory);
              expect(records.getString(repairBudgetKey), repairBudget);
              expect(records.getString(repairOriginKey), repairOrigin);
            } finally {
              if (!release.isCompleted) release.complete();
              await confirming;
            }
            return;
          }
          if (boundary == _ConfirmationBoundary.competingConfirmations) {
            final firstArrived = Completer<void>();
            final secondArrived = Completer<void>();
            final releaseFirst = Completer<void>();
            final releaseSecond = Completer<void>();
            final otherRecords = _DecisionBoundaryRecords(records);
            final other = PublishedTaskEvidenceController(
              PublishedTaskEvidenceStore(otherRecords, project),
              candidate.sessionBinding!.session,
              run.number,
            )..load();
            Future<bool>? firstResult, secondResult;
            try {
              expect(other.canConsent, isTrue);
              other.setConsent(true);
              decisionRecords.beforeCommit = () async {
                firstArrived.complete();
                await releaseFirst.future;
              };
              otherRecords.beforeCommit = () async {
                secondArrived.complete();
                await releaseSecond.future;
              };
              firstResult = decision.confirm();
              secondResult = other.confirm();
              await Future.wait([firstArrived.future, secondArrived.future]);
              expect(decision.busy, isTrue);
              expect(other.busy, isTrue);
              expect(await snapshot(), beforeConsent);
              releaseFirst.complete();
              expect(await firstResult, isTrue);
              final winner = decision.decision!;
              final winnerRaw = records.getString(winner.storageKey)!;
              final committed = {
                ...beforeConsent,
                winner.storageKey: winnerRaw,
              };
              expect(await snapshot(), committed);
              releaseSecond.complete();
              expect(await secondResult, isFalse);
              expect(other.decision, isNull);
              expect(other.consent, isFalse);
              expect(other.canConfirm, isFalse);
              expect(other.decisionError, contains('not confirmed'));
              expect(await snapshot(), committed);
              expect(decisionRecords.commits, 1);
              expect(otherRecords.commits, 1);
              expect(decisionRecords.updates.keys, [winner.storageKey]);
              expect(otherRecords.updates.keys, [winner.storageKey]);
              other.load();
              expect(other.decision!.fingerprint, winner.fingerprint);
              expect(other.canConsent, isFalse);
              expect(await other.confirm(), isFalse);
              expect(await snapshot(), committed);
              other.dispose();
              decision.dispose();
              decision = null;
              recovery.dispose();
              recovery = null;
              await db.close();
              db = await databaseFactoryIo.openDatabase(dbPath);
              records = await StudioDatabase.migrate(db, prefs);
              final reopened = AgentSessionStore(
                records,
                project,
              ).load(selected.sessionId)!;
              decision = PublishedTaskEvidenceController(
                PublishedTaskEvidenceStore(records, project),
                reopened,
                run.number,
              )..load();
              expect(decision.decision!.fingerprint, winner.fingerprint);
              expect(records.getString(winner.storageKey), winnerRaw);
              expect(decision.consent, isFalse);
              expect(decision.canConsent, isFalse);
              expect(await decision.confirm(), isFalse);
              expect(await snapshot(), committed);
              winner.evidence.publication.requireRun(run);
              expect(
                CandidateRepairLineageStore(
                  records,
                  project.id,
                ).load(run)!.lineage.repairRequestReference.encode(),
                repairReference.encode(),
              );
              expect(records.getString(failedExecutionKey), failedExecution);
              expect(records.getString(failedHistoryKey), failedHistory);
              expect(records.getString(repairBudgetKey), repairBudget);
              expect(records.getString(repairOriginKey), repairOrigin);
            } finally {
              if (!releaseFirst.isCompleted) releaseFirst.complete();
              if (!releaseSecond.isCompleted) releaseSecond.complete();
              await firstResult;
              await secondResult;
              if (!other.isDisposed) other.dispose();
            }
            return;
          }
          if (boundary != null &&
              boundary !=
                  _ConfirmationBoundary.sessionCancellationAfterDecision &&
              !dependentWorkflow) {
            final activeDecision = decision;
            var disposed = false;
            final savedBeforeInterruption =
                boundary == _ConfirmationBoundary.withdrawAfterSave ||
                boundary == _ConfirmationBoundary.disposeAfterSave;
            void interrupt() {
              if (boundary == _ConfirmationBoundary.disposeBeforeSave ||
                  boundary == _ConfirmationBoundary.disposeAfterSave) {
                activeDecision.dispose();
                disposed = true;
              } else {
                activeDecision.cancelConfirmation();
              }
            }

            if (boundary == _ConfirmationBoundary.sessionCancellation) {
              await AgentSessionStore(records, project).requestCancellation(
                AgentSessionStore(records, project).load(selected.sessionId)!,
              );
            } else if (savedBeforeInterruption) {
              decisionRecords.afterSave = interrupt;
            } else {
              decisionRecords.beforeSave = interrupt;
            }
            final beforeConfirmation = await snapshot();
            expect(await activeDecision.confirm(), isFalse);
            expect(activeDecision.isDisposed, disposed);
            expect(decisionRecords.commits, 1);
            expect(decisionRecords.updates, hasLength(1));
            final expected = savedBeforeInterruption
                ? {...beforeConfirmation, ...decisionRecords.updates}
                : beforeConfirmation;
            expect(await snapshot(), expected);
            if (!disposed) activeDecision.dispose();
            decision = null;
            recovery.dispose();
            recovery = null;
            await db.close();
            db = await databaseFactoryIo.openDatabase(dbPath);
            records = await StudioDatabase.migrate(db, prefs);
            final reopenedSession = AgentSessionStore(
              records,
              project,
            ).load(selected.sessionId)!;
            expect(
              reopenedSession.cancellationRequested,
              boundary == _ConfirmationBoundary.sessionCancellation,
            );
            decision = PublishedTaskEvidenceController(
              PublishedTaskEvidenceStore(records, project),
              reopenedSession,
              run.number,
            )..load();
            expect(decision.decision != null, savedBeforeInterruption);
            expect(decision.consent, isFalse);
            expect(
              decision.canConsent,
              !savedBeforeInterruption &&
                  !reopenedSession.cancellationRequested,
            );
            expect(await decision.confirm(), isFalse);
            expect(await snapshot(), expected);
            if (savedBeforeInterruption) {
              final retained = decision.decision!;
              expect(
                records.getString(retained.storageKey),
                jsonEncode(retained.toJson()),
              );
              retained.evidence.publication.requireRun(run);
            }
            expect(
              CandidateRepairLineageStore(
                records,
                project.id,
              ).load(run)!.lineage.repairRequestReference.encode(),
              repairReference.encode(),
            );
            expect(records.getString(failedExecutionKey), failedExecution);
            expect(records.getString(failedHistoryKey), failedHistory);
            expect(records.getString(repairBudgetKey), repairBudget);
            expect(records.getString(repairOriginKey), repairOrigin);
            return;
          }
          if (changedReport != null) {
            // Deliberate SUPPLIED observation update, not an actual named-test run.
            await reports.recordNamedTestResult(
              project,
              reports.load(project),
              'R1',
              'Auto',
              named.result(changedReport),
              DateTime.utc(2026, 12, 5, 0, 1),
              authorized: () => true,
            );
            final changed = await snapshot();
            expect(await decision.confirm(), isFalse);
            expect(decision.decision, isNull);
            expect(decision.canConfirm, isFalse);
            expect(await snapshot(), changed);
            decision.load();
            expect(decision.canConsent, changedReport);
            expect(decision.consent, isFalse);
            expect(await snapshot(), changed);
            final retainedSession = candidate.sessionBinding!.session;
            decision.dispose();
            decision = null;
            recovery.dispose();
            recovery = null;
            await db.close();
            db = await databaseFactoryIo.openDatabase(dbPath);
            records = await StudioDatabase.migrate(db, prefs);
            decision = PublishedTaskEvidenceController(
              PublishedTaskEvidenceStore(records, project),
              retainedSession,
              run.number,
            )..load();
            expect(decision.decision, isNull);
            expect(decision.canConsent, changedReport);
            expect(decision.consent, isFalse);
            expect(await decision.confirm(), isFalse);
            expect(await snapshot(), changed);
            expect(
              CandidateRepairLineageStore(
                records,
                project.id,
              ).load(run)!.lineage.repairRequestReference.encode(),
              repairReference.encode(),
            );
            expect(records.getString(failedExecutionKey), failedExecution);
            expect(records.getString(failedHistoryKey), failedHistory);
            expect(records.getString(repairBudgetKey), repairBudget);
            expect(records.getString(repairOriginKey), repairOrigin);
            if (changedReport) {
              // A newer passing report still needs NEW consent after cold reopen.
              decision.setConsent(true);
              expect(await decision.confirm(), isTrue);
              final fresh = decision.decision!;
              final freshRaw = records.getString(fresh.storageKey)!;
              expect(freshRaw, jsonEncode(fresh.toJson()));
              final committed = {...changed, fresh.storageKey: freshRaw};
              expect(await snapshot(), committed);
              fresh.evidence.publication.requireRun(run);
              expect(await decision.confirm(), isFalse);
              expect(await snapshot(), committed);
              decision.load();
              expect(decision.decision!.fingerprint, fresh.fingerprint);
              expect(decision.canConsent, isFalse);
              expect(await snapshot(), committed);
              expect(records.getString(failedExecutionKey), failedExecution);
              expect(records.getString(failedHistoryKey), failedHistory);
              expect(records.getString(repairBudgetKey), repairBudget);
              expect(records.getString(repairOriginKey), repairOrigin);
            }
            return;
          }
          expect(await decision.confirm(), true);
          expect(decision.decision, isNotNull);
          final retainedDecision = decision.decision!;
          final retainedDecisionRaw = records.getString(
            retainedDecision.storageKey,
          );
          expect(retainedDecisionRaw, isNotNull);
          expect(retainedDecisionRaw, jsonEncode(retainedDecision.toJson()));
          expect(await snapshot(), {
            ...beforeConsent,
            retainedDecision.storageKey: retainedDecisionRaw!,
          });
          expect(
            decision.decision!.evidence.publication.reference.dispatchId,
            run.dispatchId,
          );
          expect(
            decision.decision!.evidence.publication.reference.boardTaskId,
            'Tresolve',
          );
          expect(
            decision.decision!.evidence.publication.session.approval.matches(
              candidate.evidence.approval,
            ),
            true,
          );
          expect(
            run.snapshot.sources['lib/main.dart'],
            sha256.convert(utf8.encode(repairAfter)).toString(),
          );
          decision.decision!.evidence.publication.requireRun(run);
          expect(
            decision.decision!.evidence.toJson()['identity'],
            reports.load(project).revisionIdentity!.toJson(),
          );
          expect(records.getString(failedExecutionKey), failedExecution);
          expect(records.getString(failedHistoryKey), failedHistory);
          expect(records.getString(repairBudgetKey), repairBudget);
          expect(records.getString(repairOriginKey), repairOrigin);
          expect(
            failedRun.snapshot.steps.last.output,
            contains('CONTROLLED analyze diagnostic'),
          );
          if (boundary ==
              _ConfirmationBoundary.sessionCancellationAfterDecision) {
            final confirmed = await snapshot();
            final cancelled = await AgentSessionStore(records, project)
                .requestCancellation(
                  AgentSessionStore(records, project).load(selected.sessionId)!,
                );
            final withdrawn = {
              ...confirmed,
              cancelled.storageKey: jsonEncode(cancelled.toJson()),
            };
            expect(await snapshot(), withdrawn);
            decision.dispose();
            decision = null;
            recovery.dispose();
            recovery = null;
            await db.close();
            db = await databaseFactoryIo.openDatabase(dbPath);
            records = await StudioDatabase.migrate(db, prefs);
            final reopenedSession = AgentSessionStore(
              records,
              project,
            ).load(selected.sessionId)!;
            expect(reopenedSession.cancellationRequested, isTrue);
            decision = PublishedTaskEvidenceController(
              PublishedTaskEvidenceStore(records, project),
              reopenedSession,
              run.number,
            )..load();
            expect(
              decision.decision!.fingerprint,
              retainedDecision.fingerprint,
            );
            expect(
              records.getString(retainedDecision.storageKey),
              retainedDecisionRaw,
            );
            decision.decision!.evidence.publication.requireRun(run);
            expect(decision.canConsent, isFalse);
            expect(decision.consent, isFalse);
            decision.setConsent(true);
            expect(await decision.confirm(), isFalse);
            expect(await snapshot(), withdrawn);
            expect(records.getString(failedExecutionKey), failedExecution);
            expect(records.getString(failedHistoryKey), failedHistory);
            expect(records.getString(repairBudgetKey), repairBudget);
            expect(records.getString(repairOriginKey), repairOrigin);
          }
          if (dependentWorkflow) {
            decision.dispose();
            decision = null;
            recovery?.dispose();
            recovery = null;
            final nextProvider = ControlledRequestIdentityProvider();
            final nextAfter = '$repairAfter\n// controlled dependent task';
            final nextWorking = SourceGenerationStore(records)
                .load(project.id)!;
            nextOwner = SourceGenerationController(
              project: project,
              definition: ApplicationStore(records).load(project).definition,
              store: SourceGenerationStore(records),
              host: ReopenInspectionHost(),
              selectedSession: AgentSessionStore(
                records,
                project,
              ).load(selected.sessionId)!,
            );
            review = SourceReviewController(
              project: project,
              generated: nextWorking,
              publishCandidate: (value, host, authorize) =>
                  nextOwner!.promoteCandidate(
                    value,
                    host,
                    authorize,
                    expectedWorking: nextWorking,
                  ),
              records: records,
              selectedSession: AgentSessionStore(
                records,
                project,
              ).load(selected.sessionId)!,
              proposer: ApprovedSourceProposer(
                records,
                proposer: SourceEditProposer(
                  createProvider: (config) {
                    nextProvider.responseId = config.model;
                    return nextProvider;
                  },
                ),
              ),
              readSnapshot: (_, _) async => {'lib/main.dart': repairAfter},
              folderPicker: CandidateFolderPicker(),
              createCandidateHost: () => ReopenInspectionHost(),
              prepareCandidate:
                  ({
                    required project,
                    required generated,
                    required evidence,
                    required records,
                    required parent,
                    required checkActive,
                  }) async {
                    checkActive();
                    return GeneratedProject(
                      directory: '/dependent-lineage-candidate',
                      sdk: generated.sdk,
                      python: generated.python,
                      confined: true,
                      sources: {
                        ...generated.sources,
                        'lib/main.dart': sha256
                            .convert(utf8.encode(nextAfter))
                            .toString(),
                      },
                      sourceRequest: evidence.modelRequest,
                      approval: evidence.approval,
                      tasks: generated.tasks,
                    );
                  },
            );
            final requestingNext = review.request('Ttest', ['lib/main.dart']);
            await nextProvider.started.future.timeout(
              const Duration(seconds: 5),
            );
            nextProvider.stream.add(
              jsonEncode({
                'summary': 'CONTROLLED dependent task',
                'changes': [
                  {
                    'path': 'lib/main.dart',
                    'before': repairAfter,
                    'after': nextAfter,
                  },
                ],
              }),
            );
            unawaited(nextProvider.stream.close());
            await requestingNext;
            expect(review.error, isNull);
            expect(review.proposal!.boardTaskId, 'Ttest');
            final nextOrigin = review.proposal!.initialRequestOrigin!;
            await review.selectCandidateParent();
            await review.prepareCandidate();
            expect(review.error, isNull);
            final nextCandidate = review.candidateSession!;
            await nextCandidate.verify(approved: true);
            expect(nextCandidate.error, isNull);
            final nextRun = nextCandidate.history.last;
            expect(nextRun.number, greaterThan(run.number));
            expect(
              nextRun.snapshot.sourceRequest!.responseModel,
              nextProvider.responseId,
            );
            expect(
              CandidateRequestLineageStore(
                records,
                project.id,
              ).load(nextRun)!.lineage.origin.reference.requestSha256,
              nextOrigin.reference.requestSha256,
            );
            expect(await nextCandidate.promote(approved: true), isTrue);
            await reports.recordNamedTestResult(
              project,
              reports.load(project),
              'R1',
              'Auto',
              named.result(true),
              DateTime.utc(2026, 12, 5, 1),
              authorized: () => true,
            );
            final nextSession = nextCandidate.sessionBinding!.session;
            decision = PublishedTaskEvidenceController(
              PublishedTaskEvidenceStore(records, project),
              nextSession,
              nextRun.number,
            )..load();
            expect(
              decision.prerequisiteOptions['Tresolve'],
              contains(run.number),
            );
            expect(decision.canConsent, isFalse);
            decision.choosePrerequisite('Tresolve', run.number);
            expect(decision.canConsent, isTrue);
            decision.setConsent(true);
            if (boundary ==
                _ConfirmationBoundary.dependentTaskWithChangedPrerequisite) {
              // Explicit fixture-only replacement; not an app record-edit API.
              final beforeReplacement = await snapshot();
              final replacement = AgentTaskDecision.fromJson({
                ...retainedDecision.toJson(),
                'confirmedAt': retainedDecision.confirmedAt
                    .add(const Duration(milliseconds: 1))
                    .toIso8601String(),
              });
              expect(
                replacement.fingerprint,
                isNot(retainedDecision.fingerprint),
              );
              final replacementRaw = jsonEncode(replacement.toJson());
              await records.setString(
                retainedDecision.storageKey,
                replacementRaw,
              );
              final changedPrerequisite = {
                ...beforeReplacement,
                retainedDecision.storageKey: replacementRaw,
              };
              expect(await snapshot(), changedPrerequisite);
              expect(await decision.confirm(), isFalse);
              expect(decision.decision, isNull);
              expect(decision.canConfirm, isFalse);
              expect(await snapshot(), changedPrerequisite);
              decision.load();
              expect(decision.canConsent, isFalse);
              expect(decision.consent, isFalse);
              expect(await snapshot(), changedPrerequisite);
              await records.setString(
                retainedDecision.storageKey,
                retainedDecisionRaw,
              );
              expect(await snapshot(), beforeReplacement);
              decision.load();
              decision.setConsent(true);
              expect(await decision.confirm(), isFalse);
              expect(await snapshot(), beforeReplacement);
              decision.choosePrerequisite('Tresolve', run.number);
              expect(decision.canConsent, isTrue);
              expect(decision.consent, isFalse);
              expect(await decision.confirm(), isFalse);
              expect(await snapshot(), beforeReplacement);
              decision.setConsent(true);
            }
            expect(await decision.confirm(), isTrue);
            final dependent = decision.decision!;
            expect(
              dependent.evidence.prerequisites.single.sha256,
              retainedDecision.fingerprint,
            );
            expect(
              records.getString(retainedDecision.storageKey),
              retainedDecisionRaw,
            );
            final preparation = AgentPrerequisitePreparationStore(
              records,
              project.id,
            ).load(nextSession, nextRun.number)!;
            expect(
              preparation.prerequisites.single.state,
              PrerequisitePreparationState.directRecordedLink,
            );
            final beforeReopen = await snapshot();
            decision.dispose();
            decision = null;
            review.dispose();
            review = null;
            nextOwner.dispose();
            nextOwner = null;
            await db.close();
            db = await databaseFactoryIo.openDatabase(dbPath);
            records = await StudioDatabase.migrate(db, prefs);
            final reopenedSession = AgentSessionStore(
              records,
              project,
            ).load(selected.sessionId)!;
            final reopened = AgentPrerequisitePreparationStore(
              records,
              project.id,
            ).load(reopenedSession, nextRun.number)!;
            expect(reopened.decisionSha256, dependent.fingerprint);
            expect(
              reopened.prerequisites.single.reference.sha256,
              retainedDecision.fingerprint,
            );
            expect(
              reopened.prerequisites.single.state,
              PrerequisitePreparationState.directRecordedLink,
            );
            expect(await snapshot(), beforeReopen);
            final dependentRaw = records.getString(dependent.storageKey);
            final cancelled = await AgentSessionStore(
              records,
              project,
            ).requestCancellation(reopenedSession);
            final withdrawn = {
              ...beforeReopen,
              cancelled.storageKey: jsonEncode(cancelled.toJson()),
            };
            expect(await snapshot(), withdrawn);
            await db.close();
            db = await databaseFactoryIo.openDatabase(dbPath);
            records = await StudioDatabase.migrate(db, prefs);
            final cancelledSession = AgentSessionStore(
              records,
              project,
            ).load(selected.sessionId)!;
            expect(cancelledSession.cancellationRequested, isTrue);
            final retainedPreparation = AgentPrerequisitePreparationStore(
              records,
              project.id,
            ).load(cancelledSession, nextRun.number)!;
            expect(retainedPreparation.decisionSha256, dependent.fingerprint);
            expect(
              retainedPreparation.prerequisites.single.reference.sha256,
              retainedDecision.fingerprint,
            );
            expect(
              retainedPreparation.prerequisites.single.state,
              PrerequisitePreparationState.directRecordedLink,
            );
            decision = PublishedTaskEvidenceController(
              PublishedTaskEvidenceStore(records, project),
              cancelledSession,
              nextRun.number,
            )..load();
            expect(decision.decision!.fingerprint, dependent.fingerprint);
            expect(decision.canConsent, isFalse);
            decision.setConsent(true);
            expect(await decision.confirm(), isFalse);
            expect(records.getString(dependent.storageKey), dependentRaw);
            expect(
              records.getString(retainedDecision.storageKey),
              retainedDecisionRaw,
            );
            expect(await snapshot(), withdrawn);
            if (boundary ==
                _ConfirmationBoundary.dependentTaskWithCorruptWorking) {
              // Fixture-only raw corruption bypasses normal application writes.
              final workingKey = 'studio.generation.v1.${project.id}';
              const malformedWorking = '{private-current-working-token';
              await StoreRef<String, String>('records')
                  .record(workingKey)
                  .put(db, malformedWorking);
              decision.dispose();
              decision = null;
              await db.close();
              db = await databaseFactoryIo.openDatabase(dbPath);
              records = await StudioDatabase.migrate(db, prefs);
              expect(
                () => SourceGenerationStore(records).load(project.id),
                throwsFormatException,
              );
              final preservedSession = AgentSessionStore(
                records,
                project,
              ).load(selected.sessionId)!;
              final preserved = AgentPrerequisitePreparationStore(
                records,
                project.id,
              ).load(preservedSession, nextRun.number)!;
              expect(preserved.decisionSha256, dependent.fingerprint);
              expect(
                preserved.prerequisites.single.reference.sha256,
                retainedDecision.fingerprint,
              );
              expect(
                preserved.prerequisites.single.state,
                PrerequisitePreparationState.directRecordedLink,
              );
              decision = PublishedTaskEvidenceController(
                PublishedTaskEvidenceStore(records, project),
                preservedSession,
                nextRun.number,
              )..load();
              expect(decision.decision!.fingerprint, dependent.fingerprint);
              expect(
                decision.preparationReview!.decisionSha256,
                dependent.fingerprint,
              );
              expect(decision.evidence, isNull);
              expect(decision.canConsent, isFalse);
              expect(decision.error, isNotNull);
              expect(
                decision.error,
                isNot(contains('private-current-working-token')),
              );
              decision.setConsent(true);
              expect(await decision.confirm(), isFalse);
              expect(await snapshot(), {
                ...withdrawn,
                workingKey: malformedWorking,
              });
              expect(
                records.getString('studio.projects.v1'),
                withdrawn['studio.projects.v1'],
              );
              expect(
                records.getString(retainedDecision.storageKey),
                retainedDecisionRaw,
              );
              expect(records.getString(dependent.storageKey), dependentRaw);
            }
            expect(records.getString(failedExecutionKey), failedExecution);
            expect(records.getString(failedHistoryKey), failedHistory);
            expect(records.getString(repairBudgetKey), repairBudget);
            expect(records.getString(repairOriginKey), repairOrigin);
          }
        } finally {
          nextOwner?.dispose();
          decision?.dispose();
          recovery?.dispose();
          review?.dispose();
          await db.close();
          await root.delete(recursive: true);
        }
      },
    );
  }
}
