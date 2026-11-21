// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_commit_proposal_record.dart';
import 'package:asg/models/imported_linked_commit_proposal_record.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/requirements_board.dart';

import 'imported_linked_commit_context_test.dart'
    show linkedContext, planningSource;
import 'imported_linked_commit_proposal_test.dart'
    show preview, linkedApprovedPlan;

ImportedLinkedCommitProposalRecord linkedPreviewRecord({
  ImportedLinkedCommitContext? context,
}) {
  final c = context ?? linkedContext(),
      p = linkedApprovedPlan(context ?? linkedContext());
  return ImportedLinkedCommitProposalRecord.create(
    context: c,
    plan: p,
    proposal: preview(c, plan: p),
    recordedAt: DateTime.utc(2026, 11, 22),
  );
}

void main() {
  test('strict history retains complete linked plan context source bytes and rederived preview', () {
    final record = linkedPreviewRecord(),
        restored = ImportedLinkedCommitProposalRecord.decode(
          linkedPreviewRecord().encode(),
        );
    expect(restored.encode(), record.encode());
    expect(restored.digest, record.digest);
    expect(restored.context.recordJson, record.context.recordJson);
    expect(
      restored.context.sourceRecord.data,
      record.context.sourceRecord.data,
    );
    expect(restored.plan.toJson(), record.plan.toJson());
    expect(restored.proposal.recordJson, record.proposal.recordJson);
    expect(restored.sourceVerified, false);
    expect(
      restored.proposal.source.source.bytes,
      utf8.encode('\ufeff// café\r\n'),
    );
    expect(restored.proposal.authorizesMutation, false);
    expect(restored.proposal.authorizesExecution, false);
    expect(
      () => restored.proposal.source.source.bytes.clear(),
      throwsUnsupportedError,
    );
  });
  test('strict history rejects malformed duplicate noncanonical foreign and legacy records', () {
    final raw = linkedPreviewRecord().encode();
    for (final bad in [
      '',
      '{}',
      '$raw ',
      '{"version":1,${raw.substring(1)}',
      raw.replaceFirst(
        'historical-imported-linked-commit-proposal',
        'historical-imported-commit-proposal',
      ),
    ]) {
      expect(
        () => ImportedLinkedCommitProposalRecord.decode(bad),
        throwsFormatException,
      );
    }
    for (final mode in ['root', 'date', 'extra', 'version', 'missing']) {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (mode == 'root') data['root'] = '/foreign';
      if (mode == 'date') data['recordedAt'] = 'not-date';
      if (mode == 'extra') data['execution_authorized'] = true;
      if (mode == 'version') data['version'] = true;
      if (mode == 'missing') data.remove('proposal');
      expect(
        () => ImportedLinkedCommitProposalRecord.decode(jsonEncode(data)),
        throwsFormatException,
        reason: mode,
      );
    }
    expect(
      () => ImportedCommitProposalRecord.decode(raw),
      throwsFormatException,
    );
  });
  test('all serialized preview facts must match reconstruction from full linked plan', () {
    final raw = linkedPreviewRecord().encode();
    for (final key in [
      'root',
      'context_sha256',
      'source_record_sha256',
      'plan_sha256',
      'commit',
      'tree',
      'manifest_sha256',
      'path',
      'before_mode',
      'before_git_blob',
      'before_sha256',
      'before_byte_length',
      'after_sha256',
      'after_byte_length',
      'replacement',
      'mutation_authorized',
      'execution_authorized',
      'model_sharing_authorized',
      'scope',
    ]) {
      final data = jsonDecode(raw) as Map<String, dynamic>,
          p = jsonDecode(
            (jsonDecode(raw) as Map)['proposal'],
          ) as Map<String, dynamic>;
      p[key] = p[key] is bool
          ? true
          : p[key] is int
          ? 999
          : 'tampered';
      data['proposal'] = jsonEncode(p);
      expect(
        () => ImportedLinkedCommitProposalRecord.decode(jsonEncode(data)),
        throwsFormatException,
        reason: key,
      );
    }
  });
  test('full plan approval timestamp text and linked context cannot drift under the same preview', () {
    final raw = linkedPreviewRecord().encode();
    for (final mode in [
      'approval',
      'text',
      'time',
      'context',
      'keys',
      'unicode',
    ]) {
      final d = jsonDecode(raw) as Map<String, dynamic>,
          p = (jsonDecode(raw) as Map)['plan'] as Map<String, dynamic>;
      if (mode == 'approval') p['approved'] = false;
      if (mode == 'text') p['text'] = 'Another review';
      if (mode == 'time') {
        p['recordedAt'] = DateTime.utc(2027).toIso8601String();
      }
      if (mode == 'context') {
        p['context'] = linkedContext(source: planningSource(id: 'b'))
            .recordJson;
      }
      if (mode == 'keys') p['authority'] = true;
      if (mode == 'unicode') p['text'] = '\uD800';
      d['plan'] = p;
      expect(
        () => ImportedLinkedCommitProposalRecord.decode(jsonEncode(d)),
        throwsFormatException,
        reason: mode,
      );
    }
    final c = linkedContext(), p = linkedApprovedPlan(linkedContext());
    expect(
      () => ImportedLinkedCommitProposalRecord.create(
        context: c,
        plan: p,
        proposal: preview(linkedContext(source: planningSource(id: 'b'))),
        recordedAt: DateTime.utc(2026),
      ),
      throwsFormatException,
    );
  });
  test('valid linked planning context may exceed the independent whole-history cap', () {
    final board = RequirementsBoard(
      revision: 1,
      requirements: [
        for (var i = 0; i < 34; i++)
          ProjectRequirement(id: 'R$i', title: 'Owned', acceptance: '"' * 1900),
      ],
    );
    board.validate();
    final c = linkedContext(board: board),
        p = linkedApprovedPlan(c),
        value = preview(c, plan: p);
    expect(
      utf8.encode(c.recordJson).length,
      lessThan(ImportedLinkedCommitContext.byteLimit),
    );
    expect(value.recordJson, isNotEmpty);
    expect(
      () => ImportedLinkedCommitProposalRecord.create(
        context: c,
        plan: p,
        proposal: value,
        recordedAt: DateTime.utc(2026),
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedLinkedCommitProposalRecord.decode(
        'x' * (ImportedLinkedCommitProposalRecord.byteLimit + 1),
      ),
      throwsFormatException,
    );
  });
}
