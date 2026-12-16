// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/session_proposal_request_store.dart';

import 'initial_source_edit_fixture.dart';
import 'candidate_repair_proposer_test.dart' show boundFailure, saveFailure;
import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;

const repairOriginals = {'lib/main.dart': 'void main() { print(READY); }'};
const repairDiagnostic =
    "Supplied diagnostic fixture: Undefined name 'READY' at lib/main.dart:1";

/// Synthetic check evidence only; no analyzer or candidate is executed.
Future<
  ({
    AtomicRecords records,
    AgentSessionBinding binding,
    GeneratedProject failed,
    String working,
  })
>
repairSourceEditContext() async {
  final records = AtomicRecords();
  final context = await sourceEditContext(records);
  final basis = boundFailure(records, output: repairDiagnostic);
  final failed = GeneratedProject.fromJson({
    ...basis.toJson(),
    'directory': '/supplied-source-local-failure',
    'sources': {
      ...basis.sources,
      for (final entry in repairOriginals.entries)
        entry.key: SessionProposalRequestStore.fingerprint(entry.value),
    },
    'outputs': <String, String>{},
  });
  await saveFailure(records, failed);
  return (
    records: records,
    binding: context.binding,
    failed: failed,
    working: context.working,
  );
}
