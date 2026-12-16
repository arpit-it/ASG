// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/models/candidate_verification_run.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/plan_approval.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/repair_attempt_store.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int commits = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async =>
      throw StateError('Unexpected legacy write');
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Conflict');
    }
    authorize();
    values.addAll(updates);
  }
}

CandidateVerificationRun failure() => CandidateVerificationRun(
  number: 1,
  startedAt: DateTime.utc(2026),
  finished: true,
  snapshot: GeneratedProject(
    directory: '/supplied/candidate',
    sdk: '/supplied/sdk',
    python: 'python3',
    sources: {'lib/main.dart': 'a' * 64},
    confined: true,
    checkpointVersion: 1,
    phase: SourceGenerationPhase.failed,
    approval: PlanApproval(
      messageIndex: 0,
      content: 'Supplied plan',
      context: 'Supplied context',
      approved: true,
      recordedAt: DateTime.utc(2026),
    ),
    steps: const [
      GenerationStep(operation: 'resolve', exitCode: 0, output: 'passed'),
      GenerationStep(
        operation: 'analyze',
        exitCode: 1,
        output: 'Supplied diagnostic',
      ),
    ],
  ),
);
void main() {
  const provenance = ModelRequestProvenance(
    model: 'selected {"model":"a","model":"b"}',
    outputTokens: 4096,
  );
  for (final member in ['model', r'mo\u0064el']) {
    for (final action in ['load', 'reserve']) {
      test(
        '$member duplicate refuses $action preserving complete journal',
        () async {
          final records = Records();
          final store = RepairAttemptStore(records, 'project');
          await store.reserve(failure(), () {}, modelRequest: provenance);
          records.values[store.key] = records.values[store.key]!.replaceFirst(
            '"model":',
            '"$member":"conflicting","model":',
          );
          final before = Map.of(records.values);
          final commits = records.commits;
          final reopened = RepairAttemptStore(records, 'project');
          if (action == 'load') {
            expect(reopened.load, throwsFormatException);
          } else {
            await expectLater(
              reopened.reserve(failure(), () {}),
              throwsFormatException,
            );
          }
          expect(records.values, before);
          expect(records.commits, commits);
        },
      );
    }
  }
  test(
    'quoted provenance and explicit second reservation remain compatible',
    () async {
      final records = Records();
      final store = RepairAttemptStore(records, 'project');
      await store.reserve(failure(), () {}, modelRequest: provenance);
      final reopened = RepairAttemptStore(records, 'project');
      expect(
        reopened.load().attempts.single.modelRequest!.toJson(),
        provenance.toJson(),
      );
      await reopened.reserve(failure(), () {}, modelRequest: provenance);
      expect(reopened.load().attempts.length, 2);
      expect(records.commits, 2);
      expect(records.values['unrelated'], 'retained');
    },
  );
}
