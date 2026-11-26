// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/html/html_approved_preview_attempt.dart';
import 'package:asg/models/html/html_approved_preview_attempt_journal.dart';
import 'package:flutter_test/flutter_test.dart';

HtmlApprovedPreviewAttempt attempt(
  int id, {
  bool terminal = false,
  String project = 'site',
  int minute = 0,
}) => HtmlApprovedPreviewAttempt(
  projectId: project,
  decision: 'a' * 64,
  id: id.toRadixString(16).padLeft(32, '0'),
  started: DateTime.utc(2026, 11, 26, 0, minute),
  finished: terminal ? DateTime.utc(2026, 11, 26, 1) : null,
  status: terminal
      ? HtmlPreviewAttemptStatus.failed
      : HtmlPreviewAttemptStatus.reserved,
  phase: terminal
      ? HtmlPreviewAttemptPhase.preview
      : HtmlPreviewAttemptPhase.identity,
);
void main() {
  test(
    'append and settlement preserve admission order and old unknown entry',
    () {
      final input = [attempt(1, minute: 20)];
      final original = HtmlApprovedPreviewAttemptJournal(
        projectId: 'site',
        attempts: input,
      );
      input.clear();
      final next = original.append(attempt(2, minute: 10));
      final settled = next.settleLast(
        attempt(2, minute: 10),
        attempt(2, minute: 10, terminal: true),
      );
      expect(
        settled.attempts.first.encode(),
        original.attempts.single.encode(),
      );
      expect(settled.attempts.first.status, HtmlPreviewAttemptStatus.reserved);
      expect(settled.attempts.last.status, HtmlPreviewAttemptStatus.failed);
      expect(() => settled.attempts.clear(), throwsUnsupportedError);
      expect(
        HtmlApprovedPreviewAttemptJournal.decode(settled.encode()).encode(),
        settled.encode(),
      );
      expect(
        () => settled.settleLast(
          attempt(2, minute: 10),
          attempt(2, minute: 10, terminal: true),
        ),
        throwsFormatException,
      );
      expect(
        () => next.settleLast(
          attempt(1, minute: 20),
          attempt(1, minute: 20, terminal: true),
        ),
        throwsFormatException,
      );
      expect(
        () =>
            next.settleLast(attempt(2, minute: 10), attempt(3, terminal: true)),
        throwsFormatException,
      );
    },
  );
  test('capacity refuses admission without pruning prior bytes', () {
    final journal = HtmlApprovedPreviewAttemptJournal(
      projectId: 'site',
      attempts: List.generate(
        HtmlApprovedPreviewAttemptJournal.maxAttempts,
        (i) => attempt(i),
      ),
    );
    final bytes = journal.encode();
    expect(() => journal.append(attempt(129)), throwsFormatException);
    expect(journal.encode(), bytes);
    expect(() => journal.append(attempt(0)), throwsFormatException);
    expect(
      () => journal.append(attempt(130, terminal: true)),
      throwsFormatException,
    );
  });
  test(
    'strict nested schema refuses corruption, duplicates and foreign project',
    () {
      final journal = HtmlApprovedPreviewAttemptJournal(
        projectId: 'site',
        attempts: [attempt(1)],
      );
      final map = jsonDecode(journal.encode()) as Map<String, dynamic>;
      for (final raw in [
        jsonEncode({...map, 'extra': true}),
        jsonEncode({...map, 'version': 1.0}),
        jsonEncode({
          ...map,
          'attempts': [
            jsonDecode(attempt(1).encode()),
            jsonDecode(attempt(1).encode()),
          ],
        }),
        jsonEncode({
          ...map,
          'attempts': [jsonDecode(attempt(2, project: 'other').encode())],
        }),
        journal.encode().replaceFirst('{', '{"version":1,'),
        journal.encode().replaceFirst(
          '"status":"reserved"',
          '"status":"reserved","status":"failed"',
        ),
        '${' ' * HtmlApprovedPreviewAttemptJournal.maxEncodedBytes}{}',
      ]) {
        expect(
          () => HtmlApprovedPreviewAttemptJournal.decode(raw),
          throwsFormatException,
        );
      }
    },
  );
}
