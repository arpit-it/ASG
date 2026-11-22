// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_commit_copy_request.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/models/imported_linked_commit_edit_request.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_request.dart';
import 'package:asg/models/imported_linked_commit_proposal_record.dart';

import 'imported_linked_commit_edit_request_test.dart'
    show editBasis, editRequest;
import 'imported_linked_commit_edit_observation_test.dart'
    show linkedEditReceipt;
import 'imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceipt;
import 'imported_linked_commit_proposal_test.dart'
    show contextWithText, linkedApprovedPlan, preview;

final at = DateTime.utc(2026, 11, 22);
ImportedLinkedCommitEditRecord history(ImportedLinkedCommitEditRequest r) =>
    ImportedLinkedCommitEditRecord.empty(r.root)
        .begin(r, at)
        .settle(r, linkedEditReceipt(r), at);
ImportedLinkedCommitEditComparisonRequest intent({
  ImportedLinkedCommitCopyRecord? copies,
  ImportedLinkedCommitEditRecord? edits,
  String? selected,
  String python = '/trusted/current-python',
  String id = 'f',
}) {
  final b = editBasis(), r = editRequest(editBasis());
  return ImportedLinkedCommitEditComparisonRequest.create(
    copyHistory: copies ?? b.history,
    editHistory: edits ?? history(r),
    selectedAttemptId: selected ?? r.attemptId,
    python: python,
    comparisonId: id * 32,
  );
}

ImportedLinkedCommitEditComparisonRequest restore(
  String raw, {
  ImportedLinkedCommitCopyRecord? copies,
  ImportedLinkedCommitEditRecord? edits,
  String python = '/trusted/current-python',
}) => ImportedLinkedCommitEditComparisonRequest.restore(
  raw,
  copyHistory: copies ?? editBasis().history,
  editHistory: edits ?? history(editRequest(editBasis())),
  python: python,
);
void main() {
  test('strict request binds both whole journals and selected identities without read or execution authority', () {
    final r = intent(),
        before = editBasis().history.lastPrepared!,
        after = history(editRequest(editBasis())).lastPrepared!;
    expect(restore(r.requestJson).matches(r), true);
    expect(r.copyHistoryDigest, editBasis().history.digest);
    expect(r.editHistoryDigest, history(editRequest(editBasis())).digest);
    expect(r.originalCopy, before.observation!.copyPath);
    expect(r.proposedCopy, after.observation!.copyPath);
    expect(r.originalTree, before.request.tree);
    expect(r.proposedTree, after.observation!.tree);
    expect(r.beforeByteLength, after.request.beforeByteLength);
    expect(r.afterByteLength, after.request.afterByteLength);
    expect(r.proposedBytes, after.request.expectedProposedBytes);
    expect(r.python, isNot(after.request.python));
    expect(r.responseBinding['request_sha256'], r.digest);
    expect(() => r.responseBinding.clear(), throwsUnsupportedError);
    expect(
      r.refusalEnvelopeBytes,
      lessThanOrEqualTo(ImportedLinkedCommitEditComparisonRequest.byteLimit),
    );
    for (final value in [
      r.sourceVerified,
      r.authorizesRead,
      r.authorizesMutation,
      r.authorizesCommit,
      r.authorizesExecution,
      r.authorizesModelSharing,
    ]) {
      expect(value, false);
    }
    expect(r.workingTree, 'unknown');
    expect(r.conflict, 'unknown');
  });
  test('every bound member malformed type unknown duplicate order framing or oversized wire refuses', () {
    final r = intent(),
        data = jsonDecode(intent().requestJson) as Map<String, dynamic>;
    for (final key in data.keys) {
      final changed = Map<String, dynamic>.of(data), v = changed[key];
      changed[key] = v is bool
          ? !v
          : v is int
          ? v + 1
          : '$v-changed';
      expect(
        () => restore(jsonEncode(changed)),
        throwsFormatException,
        reason: key,
      );
    }
    for (final raw in [
      jsonEncode({...data, 'extra': 1}),
      r.requestJson.replaceFirst('{', '{"version":1,'),
      jsonEncode(Map.fromEntries(data.entries.toList().reversed)),
      '${r.requestJson}\n',
      'x' * 32769,
    ]) {
      expect(() => restore(raw), throwsFormatException);
    }
    final changed = Map<String, dynamic>.of(data)..['comparison_id'] = 'a' * 32;
    final routed = restore(jsonEncode(changed));
    expect(routed.matches(r), false);
    expect(routed.authorizesRead, false);
    expect(
      () => restore(r.requestJson, python: '/different/trusted/python'),
      throwsFormatException,
    );
  });
  test('advanced original journal refuses including acknowledged pending with unchanged earlier prepared output', () {
    final b = editBasis(),
        next = ImportedLinkedCommitCopyRequest.create(
          saved: editBasis().saved,
          destination: '/other-original',
          attemptId: 'c' * 32,
        ),
        old = intent();
    final pending = b.history.begin(next, at),
        ready = b.history
            .begin(next, at)
            .settle(next, linkedCopyReceipt(next), at);
    for (final current in [pending, pending.acknowledge(at), ready]) {
      expect(() => intent(copies: current), throwsFormatException);
      expect(
        () => restore(old.requestJson, copies: current),
        throwsFormatException,
      );
    }
  });
  test('proposed journal recovery blocks and acknowledged advance requires fresh whole history and exact prepared attempt', () {
    final b = editBasis(),
        r = editRequest(editBasis()),
        base = history(editRequest(editBasis())),
        next = editRequest(editBasis(), attempt: 'e');
    final pending = base.begin(next, at),
        uncertain = base
            .begin(next, at)
            .settle(next, linkedEditReceipt(next), at, unconfirmed: true);
    for (final e in [pending, uncertain]) {
      expect(() => intent(edits: e), throwsFormatException);
    }
    final acknowledged = uncertain.acknowledge(at), old = intent();
    expect(
      () => restore(old.requestJson, edits: acknowledged),
      throwsFormatException,
    );
    final fresh = intent(edits: acknowledged);
    expect(fresh.editHistoryDigest, acknowledged.digest);
    expect(fresh.editAttemptId, r.attemptId);
    expect(fresh.authorizesRead, false);
    final newer = base
        .begin(next, at)
        .settle(next, linkedEditReceipt(next), at);
    expect(() => intent(edits: newer), throwsFormatException);
    expect(
      intent(
        copies: b.history,
        edits: newer,
        selected: next.attemptId,
      ).editAttemptId,
      next.attemptId,
    );
  });
  test('zero replacement is a preserved selected file with the exact empty Git blob and adjusted bytes', () {
    final c = contextWithText('void main() {}\n'),
        p = linkedApprovedPlan(contextWithText('void main() {}\n'));
    final saved = ImportedLinkedCommitProposalRecord.create(
      context: c,
      plan: p,
      proposal: preview(c, plan: p, replacement: ''),
      recordedAt: at,
    );
    final b = editBasis(saved: saved), r = editRequest(editBasis(saved: saved));
    final value = intent(
      copies: b.history,
      edits: history(r),
      selected: r.attemptId,
    );
    expect(value.afterByteLength, 0);
    expect(value.afterGitBlob, 'e69de29bb2d1d6434b8b29ae775ad8c2e48c5391');
    expect(value.proposedFiles, value.originalFiles);
    expect(value.proposedBytes, value.originalBytes - value.beforeByteLength);
    expect(value.afterMode, value.beforeMode);
    expect(
      restore(
        value.requestJson,
        copies: b.history,
        edits: history(r),
      ).matches(value),
      true,
    );
  });
  test('invalid runtime or nonce and runtime within protected source refuse; framework runtime stays supported as supplied data', () {
    for (final python in [
      '',
      '/',
      'relative/python',
      '/project/python',
      '/trusted/../python',
      '/Apps/Run.app/python',
      '/trusted/\uD800',
    ]) {
      expect(
        () => intent(python: python),
        throwsFormatException,
        reason: python,
      );
    }
    for (final id in ['0', 'Z', 'short']) {
      expect(() => intent(id: id), throwsFormatException);
    }
    final framework = intent(
      python:
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
    );
    expect(framework.python, contains('Python.framework'));
    expect(framework.authorizesRead, false);
  });
}
