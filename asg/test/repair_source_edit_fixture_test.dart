// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/source_edit_proposer.dart';
import 'package:asg/services/repair_attempt_store.dart';
import 'package:asg/models/repair_attempt.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/session_proposal_request_store.dart';

import 'approved_source_proposer_test.dart' show serviceFor;
import 'source_edit_proposer_test.dart' show FakeProvider;
import 'planning_conversation_test.dart' show project, tick;
import 'repair_source_edit_fixture.dart';

void main() {
  test(
    'source local supplied diagnostic permits explicit repair proposal',
    () async {
      final f = await repairSourceEditContext();
      expect(
        f.failed.sources['lib/main.dart'],
        SessionProposalRequestStore.fingerprint(
          repairOriginals['lib/main.dart']!,
        ),
      );
      expect(f.failed.steps.last.output, contains('lib/main.dart:1'));
      final before = Map.of(f.records.values);
      expect(
        GeneratedProject.fromJson(jsonDecode(f.working) as Map<String, dynamic>)
            .sources['lib/main.dart'],
        SessionProposalRequestStore.fingerprint('void main() {}'),
      );
      final p = FakeProvider();
      final service = serviceFor(f.records, p);
      final pending = service.propose(
        project: project,
        boardTaskId: 'Tanalyze',
        config: const LocalModelConfig(
          baseUrl: 'http://127.0.0.1:9/v1',
          model: 'supplied',
        ),
        originals: repairOriginals,
        repairCandidate: f.failed,
        repairSessionBinding: f.binding,
        repairWorkingRecord: f.working,
      );
      await tick();
      expect(p.prompt, contains(repairDiagnostic));
      expect(p.prompt, contains('print(READY)'));
      p.stream.add(
        jsonEncode({
          'summary': 'Quote greeting',
          'changes': [
            {
              'path': 'lib/main.dart',
              'before': repairOriginals['lib/main.dart'],
              'after': 'void main() { print("READY"); }',
            },
          ],
        }),
      );
      await p.stream.close();
      final evidence = await pending;
      expect(evidence.proposal.changes.single.after, contains('"READY"'));
      expect(
        evidence.proposal.changes.single.before,
        repairOriginals['lib/main.dart'],
      );
      expect(f.records.values['studio.generation.v1.${project.id}'], f.working);
      final retained = Map.of(f.records.values)
        ..remove('studio.repairAttempts.v1.${project.id}')
        ..remove('studio.selectedRepairRequest.v1.${project.id}.1');
      expect(retained, before);
      await service.cancel();
    },
  );
  for (final withdrawn in [true, false, null]) {
    test(
      'stale repair consent refuses before provider withdrawn=$withdrawn',
      () async {
        final f = await repairSourceEditContext();
        if (withdrawn == null) {
          f.records.values.remove('studio.planApproval.v1.${project.id}');
        } else if (withdrawn) {
          await PlanApprovalStore(
            f.records,
          ).save(project, ConversationStore(f.records).load(project.id), false);
        } else {
          final store = RequirementsStore(f.records);
          final old = store.load(project.id);
          await store.save(
            project.id,
            old,
            RequirementsBoard(
              revision: old.revision,
              requirements: old.requirements,
              tasks: old.tasks,
            ),
          );
        }
        final before = Map.of(f.records.values);
        final p = FakeProvider();
        final service = serviceFor(f.records, p);
        await expectLater(
          service.propose(
            project: project,
            boardTaskId: 'Tanalyze',
            config: const LocalModelConfig(
              baseUrl: 'http://127.0.0.1:9/v1',
              model: 'supplied',
            ),
            originals: repairOriginals,
            repairCandidate: f.failed,
            repairSessionBinding: f.binding,
            repairWorkingRecord: f.working,
          ),
          throwsStateError,
        );
        expect(p.prompt, isNull);
        expect(f.records.values, before);
        await service.cancel();
      },
    );
  }
  for (final failure in ['noChange', 'transport']) {
    test('repair $failure preserves working and candidate records', () async {
      final f = await repairSourceEditContext();
      final before = Map.of(f.records.values);
      final p = FakeProvider();
      final service = serviceFor(f.records, p);
      final pending = service.propose(
        project: project,
        boardTaskId: 'Tanalyze',
        config: const LocalModelConfig(
          baseUrl: 'http://127.0.0.1:9/v1',
          model: 'supplied',
        ),
        originals: repairOriginals,
        repairCandidate: f.failed,
        repairSessionBinding: f.binding,
        repairWorkingRecord: f.working,
      );
      final refused = expectLater(
        pending,
        failure == 'noChange'
            ? throwsA(isA<SourceProposalNoChangesFailure>())
            : throwsA(
                isA<StateError>().having(
                  (e) => e.message,
                  'message',
                  'Supplied late transport failure',
                ),
              ),
      );
      await tick();
      if (failure == 'noChange') {
        p.stream.add(jsonEncode({'summary': 'No change', 'changes': []}));
      } else {
        p.stream.addError(StateError('Supplied late transport failure'));
      }
      await p.stream.close();
      await refused;
      expect(
        RepairAttemptStore(f.records, project.id).load().attempts.single.status,
        RepairAttemptStatus.failed,
      );
      final retained = Map.of(f.records.values)
        ..remove('studio.repairAttempts.v1.${project.id}')
        ..remove('studio.selectedRepairRequest.v1.${project.id}.1');
      expect(retained, before);
      expect(f.records.values['studio.generation.v1.${project.id}'], f.working);
      await service.cancel();
    });
  }
}
