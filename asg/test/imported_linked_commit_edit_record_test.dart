// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/models/imported_linked_commit_proposal_record.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_edit_request_test.dart'
    show editBasis, editRequest, restore;
import 'imported_linked_commit_edit_observation_test.dart'
    show linkedEditReceipt;
import 'imported_linked_commit_context_test.dart' show linkedContext;
import 'imported_linked_commit_proposal_test.dart'
    show linkedApprovedPlan, preview;

void main() {
  final at = DateTime.utc(2026, 11, 22);
  test('pending restores full strict original history read proofs and replacement without replay', () {
    final r = editRequest(editBasis()),
        pending = ImportedLinkedCommitEditRecord.empty('/project')
            .begin(editRequest(editBasis()), at);
    final value = ImportedLinkedCommitEditRecord.decode(pending.recordJson);
    expect(
      value.latest!.request.copyHistory.recordJson,
      r.copyHistory.recordJson,
    );
    expect(value.latest!.request.reviewed.requestJson, r.reviewed.requestJson);
    expect(
      value.latest!.request.observation.recordJson,
      r.observation.recordJson,
    );
    expect(value.latest!.request.saved.encode(), r.saved.encode());
    expect(value.latest!.request.replacement, r.replacement);
    expect(value.needsRecovery, true);
    expect(value.canBegin, false);
    expect(value.lastPrepared, isNull);
    expect(() => value.attempts.clear(), throwsUnsupportedError);
    final ack = value.acknowledge(at);
    expect(ack.latest!.phase, ImportedLinkedCommitEditPhase.pending);
    expect(ack.lastPrepared, isNull);
    expect(() => ack.settle(r, linkedEditReceipt(r), at), throwsStateError);
    expect(() => ack.begin(r, at), throwsStateError);
  });
  test('confirmed prior output survives unconfirmed or cleanup-uncertain later receipt without promotion', () {
    final r = editRequest(editBasis()),
        next = editRequest(editBasis(), attempt: 'e');
    final ready = ImportedLinkedCommitEditRecord.empty('/project')
        .begin(r, at)
        .settle(r, linkedEditReceipt(r), at);
    final uncertain = ready
        .begin(next, at)
        .settle(next, linkedEditReceipt(next, reason: 'cleanup_uncertain'), at);
    expect(uncertain.latest!.phase, ImportedLinkedCommitEditPhase.unconfirmed);
    expect(uncertain.lastPrepared!.request.digest, r.digest);
    expect(uncertain.needsRecovery, true);
    final gap = ready
        .begin(next, at)
        .settle(next, linkedEditReceipt(next), at, unconfirmed: true);
    expect(gap.lastPrepared!.request.digest, r.digest);
    final ack = gap.acknowledge(at);
    expect(ack.latest!.phase, ImportedLinkedCommitEditPhase.unconfirmed);
    expect(ack.lastPrepared!.request.digest, r.digest);
    expect(ack.canBegin, true);
  });
  test('strict retained proof schema dates duplicate attempts and chronology cannot be retargeted', () {
    final r = editRequest(editBasis()),
        pending = ImportedLinkedCommitEditRecord.empty('/project')
            .begin(editRequest(editBasis()), at);
    expect(
      () => pending.settle(
        r,
        linkedEditReceipt(r),
        at.subtract(const Duration(seconds: 1)),
      ),
      throwsFormatException,
    );
    final done = pending.settle(
      r,
      linkedEditReceipt(r),
      at.add(const Duration(seconds: 2)),
    );
    expect(
      () => done.begin(editRequest(editBasis(), attempt: 'e'), at),
      throwsFormatException,
    );
    final original = jsonDecode(done.recordJson) as Map<String, dynamic>;
    for (final field in [
      'copy_history',
      'recheck_request',
      'recheck_observation',
      'request',
    ]) {
      final changed = jsonDecode(done.recordJson) as Map<String, dynamic>;
      (changed['attempts'] as List).single[field] = '{}';
      expect(
        () => ImportedLinkedCommitEditRecord.decode(jsonEncode(changed)),
        throwsFormatException,
      );
    }
    (original['attempts'] as List).add((original['attempts'] as List).single);
    expect(
      () => ImportedLinkedCommitEditRecord.decode(jsonEncode(original)),
      throwsFormatException,
    );
    expect(
      () => ImportedLinkedCommitEditRecord.decode('${done.recordJson} '),
      throwsFormatException,
    );
    expect(
      () => ImportedLinkedCommitEditRecord.decode(
        done.recordJson.replaceFirst(
          'imported-linked-commit-edit-history',
          'imported-commit-edit-history',
        ),
      ),
      throwsFormatException,
    );
  });
  test('sixteen-attempt limit is enforced with distinct retained request identities', () {
    final b = editBasis(), r = editRequest(editBasis());
    var h = ImportedLinkedCommitEditRecord.empty('/project');
    for (var i = 1; i <= 16; i++) {
      final data = jsonDecode(r.requestJson) as Map<String, dynamic>;
      data['attempt_id'] = i.toRadixString(16).padLeft(32, '0');
      final request = restore(jsonEncode(data), b);
      h = h.begin(request, at).settle(request, linkedEditReceipt(request), at);
    }
    expect(h.attempts.length, 16);
    expect(h.canBegin, false);
    expect(() => h.begin(editRequest(b, attempt: 'f'), at), throwsStateError);
  });
  test('quote-rich retained history hits natural settlement reserve before dispatch without pruning', () {
    final c = linkedContext(),
        p = linkedApprovedPlan(linkedContext(), text: r'\"' * 6000);
    final saved = ImportedLinkedCommitProposalRecord.create(
      context: c,
      plan: p,
      proposal: preview(c, plan: p),
      recordedAt: at,
    );
    final b = editBasis(saved: saved), r = editRequest(editBasis(saved: saved));
    var h = ImportedLinkedCommitEditRecord.empty('/project');
    var limited = false;
    for (var i = 1; i <= 16; i++) {
      final data = jsonDecode(r.requestJson) as Map<String, dynamic>;
      data['attempt_id'] = i.toRadixString(16).padLeft(32, '0');
      final request = restore(jsonEncode(data), b), before = h.recordJson;
      try {
        final pending = h.begin(request, at);
        expect(
          utf8.encode(pending.recordJson).length +
              ImportedLinkedCommitEditRecord.settlementReserve,
          lessThanOrEqualTo(ImportedLinkedCommitEditRecord.byteLimit),
        );
        h = pending.settle(request, linkedEditReceipt(request), at);
      } on FormatException {
        expect(h.recordJson, before);
        limited = true;
        break;
      }
    }
    expect(limited, true);
    expect(h.attempts.length, lessThan(16));
    expect(h.lastPrepared, isNotNull);
  });
}
