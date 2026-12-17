// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_document_context.dart';
import 'package:asg/models/project_instruction_observation.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/models/saved_linked_source_advisory_context.dart';
import 'package:asg/models/saved_linked_source_document_context.dart';
import 'package:asg/models/imported_plan.dart';
import 'package:asg/models/imported_joint_commit_proposal.dart';
import 'package:asg/models/imported_joint_commit_proposal_record.dart';

import 'saved_linked_source_document_context_test.dart' show jointDocuments;

import 'package:asg/models/imported_joint_commit_copy_request.dart';
import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/models/imported_joint_commit_copy_observation.dart';

import 'imported_joint_commit_proposal_test.dart' show comparisonRecord;
import 'saved_linked_source_advisory_context_test.dart'
    show linkedAdvisoryRecord;

ImportedJointCommitCopyRequest jointCopyRequest({
  String destination = '/output',
}) => ImportedJointCommitCopyRequest.create(
  saved: comparisonRecord(),
  sourceRecord: linkedAdvisoryRecord(),
  destination: destination,
  attemptId: '1' * 32,
);

ImportedJointCommitProposalRecord jointComparisonForSource(
  ImportedLinkedCommitSourceRecord source,
  ProjectInspection inspection,
) {
  final board = RequirementsBoard();
  final docs = ImportedDocumentContext.capture(
    inspection: inspection,
    requirements: board,
    request: ProjectInstructionReadRequest(
      root: inspection.root,
      python: source.request.roots.python,
      selectedPaths: ['AGENTS.md'],
    ),
    observation: jointDocuments(),
  );
  final context = SavedLinkedSourceDocumentContext(
    source: SavedLinkedSourceAdvisoryContext(
      sourceRecord: source,
      inspection: inspection,
      requirements: board,
    ),
    documents: docs,
    inspection: inspection,
    requirements: board,
  );
  final raw = jsonEncode(
    ImportedPlan(
      text: 'Preserve original baseline',
      context: context.recordJson,
      approved: true,
      recordedAt: DateTime.utc(2026),
    ).toJson(),
  );
  final file = context.source.capturedFiles.first;
  return ImportedJointCommitProposalRecord.create(
    proposal: ImportedJointCommitProposal.create(
      context: context,
      planRaw: raw,
      path: file.path,
      replacement: '${file.text}\n// proposed but never copied',
    ),
    recordedAt: DateTime.utc(2026),
  );
}

Map<String, dynamic> jointCopyReceiptData(
  ImportedJointCommitCopyRequest r, {
  String? reason,
}) {
  final prepared = reason == null;
  final source = jsonDecode(r.sourceRequestJson) as Map<String, dynamic>;
  return {
    'version': 1,
    'scope': 'imported-joint-commit-copy',
    'copy_profile': ImportedJointCommitCopyRequest.profile,
    'request_sha256': r.digest,
    'attempt_id': r.attemptId,
    'root': r.root,
    'metadata_root': r.metadataRoot,
    'common_root': r.commonRoot,
    'destination': r.destination,
    'commit': r.commit,
    'tree': r.tree,
    'source_request_sha256': r.sourceRequestDigest,
    'source_record_sha256': r.sourceRecordDigest,
    'joint_context_sha256': r.contextDigest,
    'document_context_sha256': r.documentContextDigest,
    'joint_plan_sha256': r.planDigest,
    'joint_proposal_sha256': r.proposalDigest,
    'joint_history_sha256': r.historyDigest,
    'manifest_sha256': r.manifestDigest,
    'manifest_files': r.manifestFiles,
    'manifest_directories': r.manifestDirectories,
    'status': prepared ? 'prepared' : 'refused',
    'reason': reason,
    'run_name': 'asg-self-candidate-abcdef12',
    'copy_path': prepared
        ? '${r.destination}/asg-self-candidate-abcdef12/source-${r.commit}'
        : null,
    'fingerprint': prepared ? 'f' * 64 : null,
    'files': prepared ? r.manifestFiles : null,
    'directories': prepared ? r.manifestDirectories : null,
    'bytes': prepared ? 1024 : null,
    'index_sha256': prepared ? r.sourceRequest.indexHash : null,
    'index_byte_length': prepared ? r.sourceRequest.indexByteLength : null,
    'layout_acquisition': prepared ? source['layout_acquisition'] : null,
    'object_acquisition': prepared
        ? {
            'profile': 'bounded-loose-pack2-index2-v1',
            'loose_object_count': 5,
            'packed_object_count': 0,
            'encoded_bytes': 0,
            'expanded_bytes': 2048,
            'max_delta_depth': 0,
            'indexes': [],
            'whole_pack_integrity_verified': false,
          }
        : null,
    'object_count': prepared ? 5 : null,
    'object_bytes': prepared ? 2048 : null,
    'descriptor_peak': prepared ? 128 : null,
    'source_verified': false,
    'applies_replacement': false,
    'working_tree': 'unknown',
    'conflict': 'unknown',
    'recorded_at': DateTime.utc(2026, 11, 22).toIso8601String(),
  };
}

ImportedJointCommitCopyObservation linkedCopyReceipt(
  ImportedJointCommitCopyRequest r, {
  String? reason,
}) => ImportedJointCommitCopyObservation.fromJson(
  jsonEncode(jointCopyReceiptData(r, reason: reason)),
  request: r,
);
void main() {
  test('strict joint request and receipt reject every altered provenance and unknown authority', () {
    final r = jointCopyRequest();
    final data = jsonDecode(r.requestJson) as Map<String, dynamic>;
    for (final key in [
      'joint_context_sha256',
      'document_context_sha256',
      'joint_plan_sha256',
      'joint_proposal_sha256',
      'joint_history_sha256',
      'source_record_sha256',
    ]) {
      final changed = {...data, key: '0' * 64};
      expect(
        () => ImportedJointCommitCopyRequest.restore(
          jsonEncode(changed),
          saved: r.saved,
          sourceRecord: r.sourceRecord,
        ),
        throwsFormatException,
      );
      final receipt = jointCopyReceiptData(r)..[key] = '0' * 64;
      expect(
        () => ImportedJointCommitCopyObservation.fromJson(
          jsonEncode(receipt),
          request: r,
        ),
        throwsFormatException,
      );
    }
    expect(
      () => ImportedJointCommitCopyRequest.restore(
        jsonEncode({...data, 'authority': true}),
        saved: r.saved,
        sourceRecord: r.sourceRecord,
      ),
      throwsFormatException,
    );
    final pending = ImportedJointCommitCopyRecord.empty(r.root)
        .begin(r, DateTime.utc(2026));
    expect(
      () => ImportedJointCommitCopyRecord.decode(
        pending.recordJson.replaceFirst('"version":1', '"version":1.0'),
      ),
      throwsFormatException,
    );
  });

  test('closed joint request and strict history preserve original joint provenance', () {
    final request = jointCopyRequest();
    final raw = jsonDecode(request.requestJson) as Map<String, dynamic>;
    expect(raw['copy_profile'], 'explicit-joint-original-baseline-v1');
    expect(
      raw['document_context_sha256'],
      comparisonRecord().proposal.context.documentContextDigest,
    );
    expect(raw.containsKey('replacement'), false);
    expect(raw.containsKey('documents'), false);
    expect(
      ImportedJointCommitCopyRequest.restore(
        request.requestJson,
        saved: request.saved,
        sourceRecord: request.sourceRecord,
      ).digest,
      request.digest,
    );
    final pending = ImportedJointCommitCopyRecord.empty(request.root)
        .begin(request, DateTime.utc(2026));
    expect(
      ImportedJointCommitCopyRecord.decode(pending.recordJson)
          .latest!
          .request
          .requestJson,
      request.requestJson,
    );
    expect(pending.needsRecovery, true);
    expect(
      () => ImportedJointCommitCopyRequest.restore(
        request.requestJson.replaceFirst('explicit-joint-', 'explicit-linked-'),
        saved: request.saved,
        sourceRecord: request.sourceRecord,
      ),
      throwsFormatException,
    );
  });
  for (final target in [
    '/project',
    '/project/child',
    '/',
    '/trusted/python',
    '/trusted/out',
    '/output.app',
    '/output/../other',
    '//output',
  ]) {
    test('protected or noncanonical target $target refuses', () {
      expect(
        () => jointCopyRequest(destination: target),
        throwsFormatException,
      );
    });
  }
  test('foreign source record and altered raw request refuse', () {
    final r = jointCopyRequest();
    expect(
      () => ImportedJointCommitCopyRequest.create(
        saved: r.saved,
        sourceRecord: linkedAdvisoryRecord(text: 'foreign'),
        destination: '/output',
        attemptId: '1' * 32,
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedJointCommitCopyRequest.restore(
        '${r.requestJson} ',
        saved: r.saved,
        sourceRecord: r.sourceRecord,
      ),
      throwsFormatException,
    );
  });
  test('joint receipt cannot accept another profile or provenance', () {
    final r = jointCopyRequest();
    expect(
      () => ImportedJointCommitCopyObservation.fromJson('{}', request: r),
      throwsFormatException,
    );
  });
}
