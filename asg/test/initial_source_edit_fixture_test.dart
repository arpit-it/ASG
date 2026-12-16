// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/session_proposal_request.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/session_proposal_request_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'initial_source_edit_fixture.dart';
import 'approved_source_proposer_test.dart' show originals, serviceFor;
import 'source_edit_proposer_test.dart' show FakeProvider;
import 'planning_conversation_test.dart' show project, tick;
import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;

void main() {
  for (final changed in [true, false]) {
    test(
      'source-edit context preserves normal proposal policy changed=$changed',
      () async {
        final records = AtomicRecords();
        final selected = await sourceEditContext(records);
        final board = RequirementsStore(records).load(project.id);
        expect(
          board.tasks.singleWhere((t) => t.id == 'Tanalyze').title,
          contains('prints READY'),
        );
        expect(board.requirements.single.acceptance, contains('prints READY'));
        final before = Map.of(records.values);
        final provider = FakeProvider();
        final service = serviceFor(records, provider);
        final pending = service.propose(
          project: project,
          boardTaskId: 'Tanalyze',
          config: const LocalModelConfig(
            baseUrl: 'http://127.0.0.1:9/v1',
            model: 'supplied-model',
          ),
          originals: originals,
          sessionBinding: selected.binding,
          requestWorkingRecord: selected.working,
          authorizeSession: () {},
        );
        // Observe failure immediately so refused responses cannot escape the test.
        final refused = changed ? null : expectLater(pending, throwsStateError);
        await tick();
        expect(provider.prompt, contains('prints READY'));
        provider.stream.add(
          jsonEncode({
            'summary': changed ? 'Add greeting' : 'No changes',
            'changes': changed
                ? [
                    {
                      'path': 'lib/main.dart',
                      'before': originals.values.single,
                      'after': 'void main() { print("READY"); }',
                    },
                  ]
                : [],
          }),
        );
        await provider.stream.close();
        if (changed) {
          final evidence = await pending;
          expect(
            evidence.proposal.changes.single.after,
            contains('print("READY")'),
          );
        } else {
          await refused;
        }
        final history = SessionProposalRequestStore(
          records,
          project.id,
          selected.binding.session.sessionId,
        );
        final journal = history.load();
        expect(journal.requests, hasLength(1));
        expect(
          journal.requests.single.status,
          changed
              ? SessionProposalRequestStatus.returnedValidated
              : SessionProposalRequestStatus.returnedNoChanges,
        );
        expect(records.values, {
          ...before,
          history.key: records.values[history.key]!,
        });
        expect(
          records.values['studio.candidateChecks.v1.${project.id}'],
          isNull,
        );
        await service.cancel();
      },
    );
  }

  for (final withdrawn in [true, false]) {
    test(
      'withdrawn or stale fixture cannot dispatch withdrawn=$withdrawn',
      () async {
        final records = AtomicRecords();
        final selected = await sourceEditContext(records);
        if (withdrawn) {
          await PlanApprovalStore(
            records,
          ).save(project, ConversationStore(records).load(project.id), false);
        } else {
          final store = RequirementsStore(records),
              old = RequirementsStore(records).load(project.id);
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
        final before = Map.of(records.values);
        final provider = FakeProvider();
        final observed = serviceFor(records, provider);
        await expectLater(
          observed.propose(
            project: project,
            boardTaskId: 'Tanalyze',
            config: const LocalModelConfig(
              baseUrl: 'http://127.0.0.1:9/v1',
              model: 'supplied-model',
            ),
            originals: originals,
            sessionBinding: selected.binding,
            requestWorkingRecord: selected.working,
            authorizeSession: () {},
          ),
          throwsStateError,
        );
        expect(provider.prompt, isNull);
        expect(records.values, before);
        await observed.cancel();
        final drain = provider.stream.stream.listen((_) {});
        await provider.stream.close();
        await drain.cancel();
      },
    );
  }
}
