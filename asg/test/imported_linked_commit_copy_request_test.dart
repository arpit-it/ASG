// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_commit_copy_request.dart';
import 'package:asg/models/imported_linked_commit_copy_request.dart';
import 'package:asg/models/imported_linked_commit_proposal_record.dart';
import 'package:asg/models/requirements_board.dart';

import 'imported_linked_commit_context_test.dart'
    show linkedContext, planningSource;
import 'imported_linked_commit_proposal_record_test.dart'
    show linkedPreviewRecord;
import 'imported_commit_proposal_record_test.dart' show capturedCommitPlan;

import 'package:asg/models/imported_commit_proposal_record.dart';
import 'package:asg/models/imported_commit_proposal.dart';
import 'package:asg/models/imported_plan.dart';

ImportedLinkedCommitCopyRequest linkedCopyIntent({
  ImportedLinkedCommitProposalRecord? saved,
  String destination = '/owned-output',
  String id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
}) => ImportedLinkedCommitCopyRequest.create(
  saved: saved ?? linkedPreviewRecord(),
  destination: destination,
  attemptId: id,
);
void main() {
  test('canonical intent retains typed comparison and exact linked roots source proof and identity', () {
    final saved = linkedPreviewRecord(),
        r = linkedCopyIntent(),
        d = jsonDecode(linkedCopyIntent().requestJson) as Map<String, dynamic>;
    expect(r.saved.encode(), saved.encode());
    expect(r.sourceRequestJson, saved.context.sourceRecord.request.requestJson);
    expect(r.sourceRequestDigest, saved.context.sourceRecord.request.digest);
    expect(r.protectedRoots, [
      '/project',
      '/common/worktrees/owned',
      '/common',
    ]);
    expect(r.python, '/trusted/python');
    expect(r.commit, saved.context.commit);
    expect(r.tree, saved.context.tree);
    expect(r.manifestDigest, saved.context.manifestDigest);
    expect(r.manifestFiles, 2);
    expect(r.manifestDirectories, 2);
    expect(r.sourceRecordDigest, saved.context.sourceRecordDigest);
    expect(r.contextDigest, saved.context.digest);
    expect(r.planDigest, saved.proposal.planDigest);
    expect(r.proposalDigest, saved.proposal.digest);
    expect(r.historyDigest, saved.digest);
    expect(r.digest, sha256.convert(utf8.encode(r.requestJson)).toString());
    expect(
      ImportedLinkedCommitCopyRequest.restore(
        r.requestJson,
        saved: saved,
      ).matches(r),
      true,
    );
    expect(d['copy_profile'], ImportedLinkedCommitCopyRequest.profile);
    final source =
        jsonDecode(d['source_request'] as String) as Map<String, dynamic>;
    expect(
      source['layout_acquisition'],
      jsonDecode(r.sourceRequestJson)['layout_acquisition'],
    );
    expect(
      source['index_sha256'],
      jsonDecode(r.sourceRequestJson)['index_sha256'],
    );
    expect((d['selected_files'] as List).single, {
      'path': r.selectedFiles.single.source.path,
      'mode': r.selectedFiles.single.mode,
      'git_blob': r.selectedFiles.single.gitBlob,
      'sha256': r.selectedFiles.single.source.digest,
      'byte_length': r.selectedFiles.single.source.byteLength,
    });
  });
  test('copy intent does not carry replacement text or establish host consent availability or currentness', () {
    final r = linkedCopyIntent(),
        d = jsonDecode(linkedCopyIntent().requestJson) as Map<String, dynamic>;
    expect([
      r.sourceVerified,
      r.appliesReplacement,
      r.authorizesCopy,
      r.authorizesMutation,
      r.authorizesCommit,
      r.authorizesExecution,
      r.authorizesModelSharing,
    ], everyElement(false));
    expect(r.workingTree, 'unknown');
    expect(r.conflict, 'unknown');
    expect(d.containsKey('replacement'), false);
    expect(d.containsKey('plan'), false);
    expect(r.requestJson.contains(r.saved.plan.text), false);
    expect(r.requestJson.contains(r.saved.proposal.replacement), false);
    expect(r.selectedFiles.length, lessThan(r.manifestFiles));
    expect(() => r.selectedFiles.clear(), throwsUnsupportedError);
    expect(() => r.protectedRoots.clear(), throwsUnsupportedError);
    expect(
      () => r.selectedFiles.single.source.bytes.clear(),
      throwsUnsupportedError,
    );
  });
  test('fresh read parent proof source receipt and saved history identities remain separate', () {
    final original = linkedCopyIntent();
    for (final source in [
      planningSource(id: 'b'),
      planningSource(datedHead: true),
      planningSource(proof: true),
      planningSource(datedSource: true),
    ]) {
      final saved = linkedPreviewRecord(context: linkedContext(source: source)),
          r = linkedCopyIntent(
            saved: linkedPreviewRecord(context: linkedContext(source: source)),
          );
      expect(
        r.selectedFiles.single.source.bytes,
        original.selectedFiles.single.source.bytes,
      );
      expect(r.digest, isNot(original.digest));
      expect(r.historyDigest, isNot(original.historyDigest));
      expect(
        () => ImportedLinkedCommitCopyRequest.restore(
          original.requestJson,
          saved: saved,
        ),
        throwsFormatException,
      );
    }
    final saved = original.saved;
    final changedTime = ImportedLinkedCommitProposalRecord.create(
      context: saved.context,
      plan: saved.plan,
      proposal: saved.proposal,
      recordedAt: saved.recordedAt.add(const Duration(seconds: 1)),
    );
    expect(
      linkedCopyIntent(saved: changedTime).historyDigest,
      isNot(original.historyDigest),
    );
    expect(linkedCopyIntent(id: 'b' * 32).digest, isNot(original.digest));
    expect(
      linkedCopyIntent(destination: '/another-output').digest,
      isNot(original.digest),
    );
  });
  test('all root overlaps interpreter storage bundles malformed aliases and invalid attempts refuse', () {
    for (final d in [
      '/project',
      '/project/output',
      '/PROJECT/output',
      '/common',
      '/common/output',
      '/common/worktrees/owned/output',
      '/COMMON/output',
      '/',
      '/trusted',
      '/trusted/output',
      '/trusted/python',
      '/trusted/python/child',
      'relative',
      '//owned',
      '/owned/../out',
      '/owned/out/',
      '/owned\u0000bad',
      '/owned\uD800',
      '/owned/X.APP/out',
      '/owned/X.framework/out',
      '/owned/X.bundle/out',
      '/owned/X.xctest/out',
      '/owned/X.plugin/out',
      '/owned/X.appex/out',
    ]) {
      expect(
        () => linkedCopyIntent(destination: d),
        throwsFormatException,
        reason: d,
      );
    }
    for (final d in [
      '/output',
      '/projected',
      '/commonality',
      '/trusted-other',
      '/owned/é',
    ]) {
      expect(linkedCopyIntent(destination: d).destination, d);
    }
    for (final id in ['0' * 32, 'A' * 32, 'g' * 32, 'a' * 31, 'a' * 33, '']) {
      expect(() => linkedCopyIntent(id: id), throwsFormatException);
    }
    expect(linkedCopyIntent(id: '0' * 31 + '1').attemptId, '0' * 31 + '1');
  });
  test('restore rederives every serialized fact and rejects authority unknown fields duplicates and noncanonical forms', () {
    final r = linkedCopyIntent(), saved = linkedPreviewRecord();
    for (final key in [
      'version',
      'scope',
      'copy_profile',
      'source_request',
      'source_request_sha256',
      'root',
      'metadata_root',
      'common_root',
      'python',
      'commit',
      'tree',
      'manifest_sha256',
      'manifest_files',
      'manifest_directories',
      'source_record_sha256',
      'context_sha256',
      'plan_sha256',
      'proposal_sha256',
      'history_sha256',
      'selected_files',
      'source_verified',
      'applies_replacement',
    ]) {
      final d = jsonDecode(r.requestJson) as Map<String, dynamic>;
      d[key] = d[key] is bool
          ? true
          : d[key] is int
          ? 999
          : 'tampered';
      expect(
        () => ImportedLinkedCommitCopyRequest.restore(
          jsonEncode(d),
          saved: saved,
        ),
        throwsFormatException,
        reason: key,
      );
    }
    final d = jsonDecode(r.requestJson) as Map<String, dynamic>;
    d['copy_authorized'] = true;
    expect(
      () =>
          ImportedLinkedCommitCopyRequest.restore(jsonEncode(d), saved: saved),
      throwsFormatException,
    );
    for (final raw in [
      '',
      '{}',
      '${r.requestJson} ',
      '{"version":1,${r.requestJson.substring(1)}',
      jsonEncode(
        Map.fromEntries(
          (jsonDecode(r.requestJson) as Map<String, dynamic>).entries
              .toList()
              .reversed,
        ),
      ),
      'x' * (ImportedLinkedCommitCopyRequest.requestByteLimit + 1),
      'é' * ImportedLinkedCommitCopyRequest.requestByteLimit,
    ]) {
      expect(
        () => ImportedLinkedCommitCopyRequest.restore(raw, saved: saved),
        throwsFormatException,
      );
    }
  });
  test('compact wire stays separate from full comparison budget and legacy request types', () {
    final board = RequirementsBoard(
          revision: 1,
          requirements: [
            for (var i = 0; i < 2; i++)
              ProjectRequirement(
                id: 'R$i',
                title: 'Owned',
                acceptance: '"' * 1900,
              ),
          ],
        ),
        saved = linkedPreviewRecord(
          context: linkedContext(
            board: RequirementsBoard(
              revision: 1,
              requirements: [
                for (var i = 0; i < 2; i++)
                  ProjectRequirement(
                    id: 'R$i',
                    title: 'Owned',
                    acceptance: '"' * 1900,
                  ),
              ],
            ),
          ),
        );
    board.validate();
    final ordinary = linkedCopyIntent(), large = linkedCopyIntent(saved: saved);
    expect(large.requestJson.length, ordinary.requestJson.length);
    expect(
      large.saved.encode().length,
      greaterThan(ordinary.saved.encode().length),
    );
    expect(
      utf8.encode(large.requestJson).length,
      lessThan(ImportedLinkedCommitCopyRequest.requestByteLimit),
    );
    expect(
      () => ImportedCommitCopyRequest.restore(ordinary.requestJson),
      throwsFormatException,
    );
    final c = capturedCommitPlan(),
        p = ImportedPlan(
          text: 'Review',
          context: capturedCommitPlan().recordJson,
          approved: true,
          recordedAt: DateTime.utc(2026),
        );
    final old = ImportedCommitProposalRecord.create(
      context: c,
      plan: p,
      proposal: ImportedCommitProposal.create(
        context: c,
        plan: p,
        path: c.files.single.source.path,
        replacement: '// changed\n',
      ),
      recordedAt: DateTime.utc(2026),
    );
    final legacy = ImportedCommitCopyRequest.create(
      saved: old,
      python: '/trusted/python',
      destination: '/owned-output',
      attemptId: 'a' * 32,
    );
    expect(
      () => ImportedLinkedCommitCopyRequest.restore(
        legacy.requestJson,
        saved: ordinary.saved,
      ),
      throwsFormatException,
    );
  });
}
