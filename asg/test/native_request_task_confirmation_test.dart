// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/published_task_evidence_controller.dart';
import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/controllers/source_review_controller.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/agent_session_admission.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/approved_source_proposer.dart';
import 'package:asg/services/candidate_request_lineage_store.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/published_task_evidence_store.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final staleReport in [false, true]) {
    test(
      'native request confirmation with SUPPLIED named-check observation stale=$staleReport',
      () async {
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
          final after = '$reopenAfter\n// controlled subsequent request';
          review = SourceReviewController(
            project: project,
            generated: current,
            records: records,
            selectedSession: selected,
            proposer: ApprovedSourceProposer(
              records,
              proposer: SourceEditProposer(
                createProvider: (config) {
                  provider.responseId = config.model;
                  return provider;
                },
              ),
            ),
            readSnapshot: (_, _) async => {'lib/main.dart': reopenAfter},
            folderPicker: CandidateFolderPicker(),
            createCandidateHost: () => ReopenInspectionHost(),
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
                    directory: '/lineage-candidate',
                    sdk: generated.sdk,
                    python: generated.python,
                    confined: true,
                    sources: {
                      ...generated.sources,
                      'lib/main.dart': sha256
                          .convert(utf8.encode(after))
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
          final prepared = review.candidateSession!;
          expect(prepared.evidence.initialRequestOrigin, isNotNull);
          expect(prepared.evidence.modelRequest, isNotNull);
          final origin = prepared.evidence.initialRequestOrigin!;
          expect(origin.reference.projectId, project.id);
          expect(origin.reference.sessionId, selected.sessionId);
          expect(origin.reference.number, greaterThan(0));
          expect(
            origin.reference.requestSha256,
            matches(RegExp(r'^[a-f0-9]{64}$')),
          );
          final requestModel = prepared.evidence.modelRequest!;
          expect(provider.responseId, isNotNull);
          expect(provider.responseId, isNotEmpty);
          // The controlled provider reports the captured configured ID; no runtime
          // is contacted and this does not establish loaded model identity.
          expect(requestModel.model, provider.responseId);
          expect(requestModel.responseModel, provider.responseId);
          final journal = CandidateVerificationStore(records, project.id);
          final admission = await journal.start(
            prepared.result.copy(
              phase: SourceGenerationPhase.verifying,
              steps: [],
              pendingOperation: '',
            ),
            () {},
            reopenBasis: prepared.reopenBasis,
            initialRequestOrigin: origin,
            sessionAdmission: AgentSessionRunAdmission(
              records,
              project,
              prepared.sessionBinding!,
            ),
          );
          final initialLineage = CandidateRequestLineageStore(
            records,
            project.id,
          ).load(admission)!;
          expect(
            initialLineage.lineage.origin.reference.requestSha256,
            origin.reference.requestSha256,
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
          expect(
            recovery.evidence!.initialRequestOrigin!.reference.requestSha256,
            origin.reference.requestSha256,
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
          final retainedLineage = CandidateRequestLineageStore(
            records,
            project.id,
          ).load(run)!;
          expect(
            retainedLineage.lineage.origin.reference.requestSha256,
            origin.reference.requestSha256,
          );
          expect(run.snapshot.sourceRequest!.toJson(), requestModel.toJson());
          expect(retainedLineage.request.status.name, 'returnedValidated');
          expect(
            retainedLineage.request.modelRequest.toJson(),
            requestModel.toJson(),
          );
          expect(
            retainedLineage.request.sourceSha256['lib/main.dart'],
            sha256.convert(utf8.encode(reopenAfter)).toString(),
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
          decision = PublishedTaskEvidenceController(
            PublishedTaskEvidenceStore(records, project),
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
          if (staleReport) {
            // A valid SUPPLIED observation changes the selected evidence after consent.
            await reports.recordNamedTestResult(
              project,
              reports.load(project),
              'R1',
              'Auto',
              named.result(false),
              DateTime.utc(2026, 12, 5, 0, 1),
              authorized: () => true,
            );
            final changed = await snapshot();
            expect(await decision.confirm(), isFalse);
            expect(decision.decision, isNull);
            expect(decision.canConfirm, isFalse);
            expect(await snapshot(), changed);
            decision.load();
            expect(decision.canConsent, isFalse);
            expect(await snapshot(), changed);
            expect(
              CandidateRequestLineageStore(
                records,
                project.id,
              ).load(run)!.lineage.origin.reference.requestSha256,
              origin.reference.requestSha256,
            );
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
            sha256.convert(utf8.encode(after)).toString(),
          );
          decision.decision!.evidence.publication.requireRun(run);
          expect(
            decision.decision!.evidence.toJson()['identity'],
            reports.load(project).revisionIdentity!.toJson(),
          );
        } finally {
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
