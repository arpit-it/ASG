// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_copy_observation.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_observation.dart';
import 'package:asg/models/imported_linked_commit_edit_request.dart';
import 'package:asg/models/imported_linked_commit_proposal_record.dart';
import 'package:asg/models/imported_plan.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';

import 'imported_linked_commit_source_wire_test.dart'
    show sourceRequest, linkedSourceData, rehashManifest;
import 'imported_linked_commit_context_test.dart' show linkedContext;

import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_copy_request_test.dart' show linkedCopyIntent;
import 'imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceiptData;
import 'imported_linked_commit_copy_recheck_observation_test.dart'
    show linkedRecheckReceiptData;
import 'imported_linked_commit_proposal_record_test.dart'
    show linkedPreviewRecord;
import 'imported_linked_commit_proposal_test.dart'
    show linkedApprovedPlan, preview, contextWithText;

typedef Basis = ({
  ImportedLinkedCommitProposalRecord saved,
  ImportedLinkedCommitCopyRecord history,
  ImportedLinkedCommitCopyRecheckRequest read,
  ImportedLinkedCommitCopyRecheckObservation observed,
});
Basis editBasis({
  ImportedLinkedCommitProposalRecord? saved,
  int? bytes,
  String python = '/trusted/python3',
}) {
  final current = saved ?? linkedPreviewRecord(),
      original = linkedCopyIntent(saved: saved ?? linkedPreviewRecord());
  final data = linkedCopyReceiptData(original);
  if (bytes != null) data['bytes'] = bytes;
  final receipt = ImportedLinkedCommitCopyObservation.fromJson(
    jsonEncode(data),
    request: original,
  );
  final at = DateTime.utc(2026, 11, 22);
  final history = ImportedLinkedCommitCopyRecord.empty(current.root)
      .begin(original, at)
      .settle(original, receipt, at);
  final read = ImportedLinkedCommitCopyRecheckRequest.create(
    history: history,
    python: python,
    recheckId: 'b' * 32,
  );
  final observed = ImportedLinkedCommitCopyRecheckObservation.fromJson(
    jsonEncode(linkedRecheckReceiptData(read)),
    request: read,
  );
  return (saved: current, history: history, read: read, observed: observed);
}

ImportedLinkedCommitEditRequest editRequest(
  Basis b, {
  String destination = '/proposal-output',
  String attempt = 'd',
  ImportedPlan? plan,
  ImportedLinkedCommitProposalRecord? saved,
  ImportedLinkedCommitCopyRecord? history,
  ImportedLinkedCommitCopyRecheckRequest? read,
  ImportedLinkedCommitCopyRecheckObservation? observed,
  String? python,
}) => ImportedLinkedCommitEditRequest.create(
  copyHistory: history ?? b.history,
  saved: saved ?? b.saved,
  currentPlan: plan ?? b.saved.plan,
  reviewed: read ?? b.read,
  observation: observed ?? b.observed,
  python: python ?? b.read.python,
  destination: destination,
  attemptId: attempt * 32,
);
ImportedLinkedCommitEditRequest restore(String raw, Basis b) =>
    ImportedLinkedCommitEditRequest.restore(
      raw,
      copyHistory: b.history,
      saved: b.saved,
      currentPlan: b.saved.plan,
      reviewed: b.read,
      observation: b.observed,
      python: b.read.python,
    );

void main() {
  test('strict typed intent binds exact original copy current preview and matching read without authority', () {
    final b = editBasis(), r = editRequest(editBasis());
    expect(restore(r.requestJson, b).matches(r), true);
    expect(r.copyHistory.recordJson, b.history.recordJson);
    expect(r.saved.encode(), b.saved.encode());
    expect(r.currentPlan.toJson(), b.saved.plan.toJson());
    expect(r.sourceCopy, b.read.copyPath);
    expect(
      r.expectedProposedBytes,
      b.read.expectedBytes - r.beforeByteLength + r.afterByteLength,
    );
    expect(r.replacement, b.saved.proposal.replacement);
    expect(r.sourceVerified, false);
    expect(r.authorizesCopy, false);
    expect(r.authorizesMutation, false);
    expect(r.authorizesCommit, false);
    expect(r.authorizesExecution, false);
    expect(r.authorizesModelSharing, false);
    expect(r.workingTree, 'unknown');
    expect(r.conflict, 'unknown');
    final data = jsonDecode(r.requestJson) as Map<String, dynamic>;
    expect(data['edit_profile'], ImportedLinkedCommitEditRequest.profile);
    expect(data['copy_history_sha256'], b.history.digest);
    expect(data['recheck_request_sha256'], b.read.digest);
    expect(data['proposal_history_sha256'], b.saved.digest);
    expect(data.containsKey('source_request'), false);
    expect(data.containsKey('saved_comparison'), false);
    expect(data.containsKey('plan'), false);
    expect(utf8.encode(r.requestJson).length, lessThan(65536));
  });
  test('current plan preview runtime and foreign read changes cannot retarget the typed join', () {
    final b = editBasis(),
        changedPlan = linkedApprovedPlan(
          editBasis().saved.context,
          text: 'changed plan',
        );
    final changed = ImportedLinkedCommitProposalRecord.create(
      context: b.saved.context,
      plan: changedPlan,
      proposal: preview(b.saved.context, plan: changedPlan),
      recordedAt: DateTime.utc(2026, 11, 22),
    );
    expect(
      () => editRequest(b, saved: changed, plan: changedPlan),
      throwsFormatException,
    );
    expect(() => editRequest(b, plan: changedPlan), throwsFormatException);
    expect(
      () => editRequest(
        b,
        plan: linkedApprovedPlan(b.saved.context, approved: false),
      ),
      throwsFormatException,
    );
    expect(
      () => editRequest(b, python: '/changed/python'),
      throwsFormatException,
    );
    final other = ImportedLinkedCommitCopyRecheckRequest.create(
      history: b.history,
      python: b.read.python,
      recheckId: 'e' * 32,
    );
    expect(() => editRequest(b, read: other), throwsFormatException);
    final data = linkedRecheckReceiptData(b.read)
      ..addAll({'status': 'changed', 'observed_fingerprint': '1' * 64});
    final changedRead = ImportedLinkedCommitCopyRecheckObservation.fromJson(
      jsonEncode(data),
      request: b.read,
    );
    expect(() => editRequest(b, observed: changedRead), throwsFormatException);
  });
  test('pending unconfirmed and changed whole journals cannot inherit prior matching facts', () {
    final b = editBasis(),
        next = linkedCopyIntent(id: 'c' * 32),
        at = DateTime.utc(2026, 11, 22);
    final pending = b.history.begin(next, at),
        uncertain = pending.settle(
          next,
          ImportedLinkedCommitCopyObservation.fromJson(
            jsonEncode(linkedCopyReceiptData(next)),
            request: next,
          ),
          at,
          unconfirmed: true,
        );
    for (final h in [
      ImportedLinkedCommitCopyRecord.empty('/project'),
      pending,
      uncertain,
      uncertain.acknowledge(at),
    ]) {
      expect(() => editRequest(b, history: h), throwsFormatException);
    }
    final h = uncertain.acknowledge(at),
        fresh = ImportedLinkedCommitCopyRecheckRequest.create(
          history: uncertain.acknowledge(at),
          python: b.read.python,
          recheckId: 'e' * 32,
        );
    final observed = ImportedLinkedCommitCopyRecheckObservation.fromJson(
      jsonEncode(linkedRecheckReceiptData(fresh)),
      request: fresh,
    );
    final r = editRequest(b, history: h, read: fresh, observed: observed);
    expect(r.copyHistoryDigest, h.digest);
    expect(r.reviewed.copyAttemptId, b.history.lastPrepared!.request.attemptId);
  });
  test('all bound wire facts malformed envelopes duplicate ordering and byte overflow refuse', () {
    final b = editBasis(),
        r = editRequest(editBasis()),
        data = jsonDecode(
          editRequest(editBasis()).requestJson,
        ) as Map<String, dynamic>;
    void refuses(String raw) =>
        expect(() => restore(raw, b), throwsFormatException);
    for (final key in data.keys.where(
      (key) => key != 'destination' && key != 'attempt_id',
    )) {
      final value = data[key];
      refuses(
        jsonEncode({
          ...data,
          key: value is String
              ? '${value}x'
              : value is int
              ? value + 1
              : true,
        }),
      );
    }
    refuses(jsonEncode({...data, 'extra': false}));
    refuses('{"version":1,${r.requestJson.substring(1)}');
    refuses(const JsonEncoder.withIndent(' ').convert(data));
    refuses('${r.requestJson}\n');
    refuses(' ' * 65537);
    refuses(
      jsonEncode({
        for (final key in data.keys.toList().reversed) key: data[key],
      }),
    );
    refuses(jsonEncode({...data, 'replacement': '\uD800'}));
    final changed = restore(
      jsonEncode({...data, 'destination': '/other-output'}),
      b,
    );
    expect(changed.matches(r), false);
    expect(changed.authorizesCopy, false);
    expect(editRequest(b, attempt: 'e').matches(r), false);
  });
  test('output overlaps bundles malformed paths and invalid nonces refuse; configured framework runtime is supported', () {
    final b = editBasis();
    for (final destination in [
      '/',
      'relative',
      '/project/sub',
      '/common/output',
      '/common/worktrees/owned/out',
      '/owned-output',
      b.read.copyPath,
      '${b.read.copyPath}/out',
      '/trusted',
      '/trusted/out',
      '/proposal.app/out',
      '/proposal.framework/out',
      '/x/../output',
    ]) {
      expect(
        () => editRequest(b, destination: destination),
        throwsFormatException,
        reason: destination,
      );
    }
    for (final attempt in ['0', 'D', 'x']) {
      expect(() => editRequest(b, attempt: attempt), throwsFormatException);
    }
    expect(
      editRequest(b, destination: '/common-extra').destination,
      '/common-extra',
    );
    final framework = editBasis(
      python:
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
    );
    expect(editRequest(framework).python, contains('Python.framework'));
  });
  test('empty replacement preserves a file and format checks; adjusted materialized bounds reject predictable overflow', () {
    final c = contextWithText('void main() {}\n'),
        plan = linkedApprovedPlan(contextWithText('void main() {}\n'));
    final empty = ImportedLinkedCommitProposalRecord.create(
      context: c,
      plan: plan,
      proposal: preview(c, plan: plan, replacement: ''),
      recordedAt: DateTime.utc(2026, 11, 22),
    );
    expect(
      () => preview(c, plan: plan, replacement: c.files.single.source.text),
      throwsFormatException,
    );
    final r = editRequest(editBasis(saved: empty));
    expect(r.afterByteLength, 0);
    expect(r.selectedPath, 'lib/main.dart');
    for (final text in [
      '\ufeffvoid main() {}\n',
      '// SPDX-License-Identifier: MPL-2.0\r\nvoid main() {}\r\n',
    ]) {
      final context = contextWithText(text),
          current = linkedApprovedPlan(contextWithText(text));
      final saved = ImportedLinkedCommitProposalRecord.create(
        context: context,
        plan: current,
        proposal: preview(context, plan: current, replacement: ''),
        recordedAt: DateTime.utc(2026, 11, 22),
      );
      expect(() => editRequest(editBasis(saved: saved)), throwsFormatException);
    }
    final sourceRead = sourceRequest(),
        sourceData = linkedSourceData(sourceRequest());
    final manifest = sourceData['manifest'] as List;
    for (var i = 0; i < 7; i++) {
      manifest.add({
        'path': 'extra$i.bin',
        'mode': '100644',
        'git_blob': 'a' * 40,
      });
    }
    manifest.sort(
      (a, b) => (a['path'] as String).compareTo(b['path'] as String),
    );
    rehashManifest(sourceData);
    final wideSaved = linkedPreviewRecord(
      context: linkedContext(
        source: ImportedLinkedCommitSourceRecord.capture(
          sourceRead,
          ImportedLinkedCommitSourceObservation.fromJson(
            jsonEncode(sourceData),
            request: sourceRead,
          ),
        ),
      ),
    );
    final base = editRequest(editBasis(saved: wideSaved)),
        growth = base.afterByteLength - base.beforeByteLength;
    expect(growth, greaterThan(0));
    expect(
      editRequest(editBasis(saved: wideSaved, bytes: 262144 - growth))
          .expectedProposedBytes,
      262144,
    );
    expect(
      () => editRequest(editBasis(saved: wideSaved, bytes: 262145 - growth)),
      throwsFormatException,
    );
  });
}
