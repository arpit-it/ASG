// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';

import 'imported_linked_commit_copy_request_test.dart' show linkedCopyIntent;
import 'imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceipt;

import 'package:asg/models/requirements_board.dart';

import 'imported_linked_commit_context_test.dart' show linkedContext;
import 'imported_linked_commit_proposal_record_test.dart'
    show linkedPreviewRecord;

void main() {
  final t = DateTime.utc(2026, 11, 22);
  test(
    'retained comparison restores pending history and never replays consent',
    () {
      final r = linkedCopyIntent(),
          pending = ImportedLinkedCommitCopyRecord.empty('/project')
              .begin(linkedCopyIntent(), t);
      final restored = ImportedLinkedCommitCopyRecord.decode(
        pending.recordJson,
      );
      expect(restored.latest!.request.saved.encode(), r.saved.encode());
      expect(restored.canBegin, false);
      expect(restored.lastPrepared, isNull);
      final acknowledged = restored.acknowledge(t);
      expect(acknowledged.latest!.phase, ImportedLinkedCommitCopyPhase.pending);
      expect(acknowledged.lastPrepared, isNull);
      expect(acknowledged.canBegin, true);
      expect(
        () => acknowledged.settle(r, linkedCopyReceipt(r), t),
        throwsStateError,
      );
      expect(() => acknowledged.begin(r, t), throwsStateError);
    },
  );
  test('cleanup uncertainty dominates and old prepared output survives newer unconfirmed receipt', () {
    final r = linkedCopyIntent(), r2 = linkedCopyIntent(id: 'b' * 32);
    final ready = ImportedLinkedCommitCopyRecord.empty('/project')
        .begin(r, t)
        .settle(r, linkedCopyReceipt(r), t);
    final uncertain = ready
        .begin(r2, t)
        .settle(r2, linkedCopyReceipt(r2, reason: 'cleanup_uncertain'), t);
    expect(uncertain.latest!.phase, ImportedLinkedCommitCopyPhase.unconfirmed);
    expect(uncertain.needsRecovery, true);
    expect(uncertain.lastPrepared!.request.matches(r), true);
    final gap = ready
        .begin(r2, t)
        .settle(r2, linkedCopyReceipt(r2), t, unconfirmed: true);
    expect(gap.lastPrepared!.request.matches(r), true);
    expect(
      gap.acknowledge(t).latest!.phase,
      ImportedLinkedCommitCopyPhase.unconfirmed,
    );
  });
  test('chronology schema retained identity and duplicate attempt tampering refuse', () {
    final r = linkedCopyIntent(),
        pending = ImportedLinkedCommitCopyRecord.empty('/project')
            .begin(linkedCopyIntent(), t);
    expect(
      () => pending.settle(
        r,
        linkedCopyReceipt(r),
        t.subtract(const Duration(seconds: 1)),
      ),
      throwsFormatException,
    );
    final done = pending.settle(
      r,
      linkedCopyReceipt(r),
      t.add(const Duration(seconds: 2)),
    );
    expect(
      () => done.begin(linkedCopyIntent(id: 'b' * 32), t),
      throwsFormatException,
    );
    final refused = pending.settle(
      r,
      linkedCopyReceipt(r, reason: 'stopped'),
      t,
    );
    expect(
      () => refused.acknowledge(t.subtract(const Duration(seconds: 1))),
      throwsFormatException,
    );
    final data = jsonDecode(done.recordJson) as Map<String, dynamic>;
    (data['attempts'] as List).add((data['attempts'] as List).single);
    expect(
      () => ImportedLinkedCommitCopyRecord.decode(jsonEncode(data)),
      throwsFormatException,
    );
    final old = done.recordJson.replaceFirst(
      'imported-linked-commit-copy-history',
      'imported-commit-copy-history',
    );
    expect(
      () => ImportedLinkedCommitCopyRecord.decode(old),
      throwsFormatException,
    );
  });
  test(
    'attempt budget and settlement reserve are enforced before host admission',
    () {
      var history = ImportedLinkedCommitCopyRecord.empty('/project');
      for (var i = 1; i <= 16; i++) {
        final r = linkedCopyIntent(id: i.toRadixString(16).padLeft(32, '0'));
        history = history.begin(r, t).settle(r, linkedCopyReceipt(r), t);
        expect(
          utf8.encode(history.recordJson).length,
          lessThanOrEqualTo(ImportedLinkedCommitCopyRecord.byteLimit),
        );
      }
      expect(history.canBegin, false);
      expect(
        () => history.begin(linkedCopyIntent(id: 'f' * 32), t),
        throwsStateError,
      );
      expect(
        ImportedLinkedCommitCopyRecord.settlementReserve,
        greaterThan(6 * 32768),
      );
    },
  );
  test('quote-rich retained comparisons hit whole journal reserve without dropping history', () {
    final board = RequirementsBoard(
      revision: 1,
      requirements: [
        for (var i = 0; i < 2; i++)
          ProjectRequirement(id: 'R$i', title: 'Owned', acceptance: '"' * 1900),
      ],
    );
    final saved = linkedPreviewRecord(context: linkedContext(board: board));
    var history = ImportedLinkedCommitCopyRecord.empty('/project');
    var refused = false;
    for (var i = 1; i <= 16; i++) {
      final r = linkedCopyIntent(
        saved: saved,
        id: i.toRadixString(16).padLeft(32, '0'),
      );
      final prior = history.recordJson;
      try {
        history = history.begin(r, t);
      } on FormatException {
        expect(history.recordJson, prior);
        expect(history.attempts.length, lessThan(16));
        expect(history.needsRecovery, false);
        refused = true;
        break;
      }
      // The reserved pending record can accept a receipt and acknowledgement.
      history = history
          .settle(r, linkedCopyReceipt(r, reason: 'stopped'), t)
          .acknowledge(t);
    }
    expect(refused, true);
  });
}
