// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:asg/models/imported_joint_commit_proposal.dart';
import 'package:asg/models/imported_joint_commit_proposal_record.dart';
import 'package:asg/models/imported_plan.dart';
import 'package:asg/models/imported_document_context.dart';
import 'package:asg/models/project_instruction_observation.dart';
import 'package:asg/models/saved_linked_source_document_context.dart';
import 'package:asg/models/requirements_board.dart';

import 'saved_linked_source_document_context_test.dart' show jointContext;
import 'saved_linked_source_advisory_context_test.dart'
    show linkedAdvisoryContext, linkedAdvisoryInspection;

String jointComparisonPlanRaw({SavedLinkedSourceDocumentContext? context}) =>
    jsonEncode(
      ImportedPlan(
        text: 'Review greeting only and preserve captured repository guidance',
        context: (context ?? jointContext()).recordJson,
        approved: true,
        recordedAt: DateTime.utc(2026, 12, 17),
      ).toJson(),
    );
ImportedJointCommitProposal comparisonFixture() =>
    ImportedJointCommitProposal.create(
      context: jointContext(),
      planRaw: jointComparisonPlanRaw(),
      path: 'lib/main.dart',
      replacement: "String greeting() => 'Reviewed';\n",
    );
ImportedJointCommitProposalRecord comparisonRecord() =>
    ImportedJointCommitProposalRecord.create(
      proposal: comparisonFixture(),
      recordedAt: DateTime.utc(2026, 12, 17),
    );
void main() {
  test('actual joint context and exact approved plan yield a historical-only diff roundtrip', () {
    final p = comparisonFixture(),
        r = comparisonRecord(),
        again = ImportedJointCommitProposalRecord.decode(r.encode());
    expect(again.encode(), r.encode());
    expect(p.context.documentContextDigest, jointContext().documents.digest);
    expect(
      p.planDigest,
      sha256.convert(utf8.encode(jointComparisonPlanRaw())).toString(),
    );
    expect(p.diff.display, contains('Reviewed'));
    expect(jsonDecode(p.recordJson)['copy_authorized'], false);
    expect(p.context, isNot(isA<ImportedDocumentContext>()));
  });
  test('canonical document digest reconstructs ordered BOM Unicode empty document and nonempty board', () {
    final board = RequirementsBoard(
      revision: 1,
      requirements: [
        ProjectRequirement(
          id: 'R1',
          title: 'Preserve Unicode greeting',
          acceptance: 'Keep the literal greeting unchanged outside review',
        ),
      ],
      tasks: const [],
    );
    final inspection = linkedAdvisoryInspection();
    final docs = <String, String>{
      'AGENTS.md': '\ufeffKeep café literal.\n',
      'README.md': '',
    };
    final observation = ProjectInstructionObservation.fromJson(
      jsonEncode({
        'version': 1,
        'scope': 'project-instruction-documents',
        'status': 'observed',
        'reason': null,
        'selected_paths': docs.keys.toList(),
        'source_verified': false,
        'documents': [
          for (final e in docs.entries)
            {
              'path': e.key,
              'byte_length': utf8.encode(e.value).length,
              'sha256': sha256.convert(utf8.encode(e.value)).toString(),
              'content_base64': base64Encode(utf8.encode(e.value)),
            },
        ],
      }),
    );
    final documents = ImportedDocumentContext.capture(
      inspection: inspection,
      requirements: board,
      request: ProjectInstructionReadRequest(
        root: inspection.root,
        python: '/trusted/python',
        selectedPaths: docs.keys.toList(),
      ),
      observation: observation,
    );
    final context = SavedLinkedSourceDocumentContext(
      source: linkedAdvisoryContext(board: board),
      documents: documents,
      inspection: inspection,
      requirements: board,
    );
    final decoded = JointComparisonContext.decode(
      inspection.root,
      context.recordJson,
    );
    expect(decoded.documentContextDigest, documents.digest);
    expect(decoded.documentFiles.first.text, docs.values.first);
    expect(decoded.documentFiles.last.byteLength, 0);
    for (final change in [
      'root',
      'order',
      'text',
      'metadata',
      'requirements',
    ]) {
      final d = jsonDecode(context.recordJson) as Map<String, dynamic>;
      var root = context.root;
      if (change == 'root') root = '/other';
      if (change == 'order') {
        d['documents'] = (d['documents'] as List).reversed.toList();
      }
      if (change == 'text') d['documents'][0]['text'] = 'changed';
      if (change == 'metadata') d['source']['metadata']['package'] = 'other';
      if (change == 'requirements') d['source']['requirements']['revision'] = 2;
      expect(
        () => JointComparisonContext.decode(root, jsonEncode(d)),
        throwsFormatException,
      );
    }
  });
  test('unknown paths unchanged invalid Unicode and text bounds refuse', () {
    final c = jointContext();
    for (final path in ['AGENTS.md', 'lib/unknown.dart']) {
      expect(
        () => ImportedJointCommitProposal.create(
          context: c,
          planRaw: jointComparisonPlanRaw(),
          path: path,
          replacement: 'changed',
        ),
        throwsFormatException,
      );
    }
    for (final text in [
      c.source.capturedFiles.first.text,
      'a' * 16385,
      '\u0000',
      '\ud800',
      List.filled(501, 'a').join('\n'),
    ]) {
      expect(
        () => ImportedJointCommitProposal.create(
          context: c,
          planRaw: jointComparisonPlanRaw(),
          path: 'lib/main.dart',
          replacement: text,
        ),
        throwsFormatException,
      );
    }
  });
  test('saved comparison rejects tampered plan source documents authority versions and duplicate fields', () {
    final raw = comparisonRecord().encode();
    for (final field in [
      'version',
      'root',
      'plan_raw',
      'proposal',
      'execution_authorized',
    ]) {
      final d = jsonDecode(raw) as Map<String, dynamic>;
      if (field == 'version') d[field] = 1.0;
      if (field == 'root') d[field] = '/other';
      if (field == 'execution_authorized') d[field] = true;
      if (field == 'plan_raw') {
        final plan = jsonDecode(d[field] as String) as Map<String, dynamic>;
        plan['approved'] = false;
        d[field] = jsonEncode(plan);
      }
      if (field == 'proposal') {
        final p = jsonDecode(d[field] as String) as Map<String, dynamic>;
        p['after_sha256'] = 'f' * 64;
        d[field] = jsonEncode(p);
      }
      expect(
        () => ImportedJointCommitProposalRecord.decode(jsonEncode(d)),
        throwsFormatException,
      );
    }
    expect(
      () => ImportedJointCommitProposalRecord.decode(
        raw.replaceFirst('"version":1', '"version":1,"version":1'),
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedJointCommitProposalRecord.decode(
        ' ' * (ImportedJointCommitProposalRecord.byteLimit + 1),
      ),
      throwsFormatException,
    );
  });
  test('exact byte and line text boundaries and128KiB historical record are enforced', () {
    final context = jointContext();
    final byteBoundary = ImportedJointCommitProposal.create(
      context: context,
      planRaw: jointComparisonPlanRaw(),
      path: 'lib/main.dart',
      replacement: 'a' * 16384,
    );
    expect(byteBoundary.afterByteLength, 16384);
    expect(
      ImportedJointCommitProposal.create(
        context: context,
        planRaw: jointComparisonPlanRaw(),
        path: 'lib/main.dart',
        replacement: List.filled(500, 'a').join('\n'),
      ).replacement,
      isNotEmpty,
    );
    final planRaw = jsonEncode(
      ImportedPlan(
        text: 'P${'\u0001' * 11999}',
        context: context.recordJson,
        approved: true,
        recordedAt: DateTime.utc(2026, 12, 17),
      ).toJson(),
    );
    ImportedJointCommitProposalRecord build(String text) =>
        ImportedJointCommitProposalRecord.create(
          proposal: ImportedJointCommitProposal.create(
            context: context,
            planRaw: planRaw,
            path: 'lib/main.dart',
            replacement: text,
          ),
          recordedAt: DateTime.utc(2026, 12, 17),
        );
    var exact = false;
    for (var padding = 0; padding < 4 && !exact; padding++) {
      var low = 0, high = 16385;
      while (low + 1 < high) {
        final mid = (low + high) ~/ 2;
        try {
          build('a' * padding + '"' * mid);
          low = mid;
        } on FormatException {
          high = mid;
        }
      }
      final text = 'a' * padding + '"' * low, record = build(text);
      if (utf8.encode(record.encode()).length ==
          ImportedJointCommitProposalRecord.byteLimit) {
        exact = true;
        expect(() => build('${text}a'), throwsFormatException);
      }
    }
    expect(exact, true);
  });
}
