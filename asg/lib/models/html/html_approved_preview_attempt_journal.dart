// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../structured_proposal_json.dart';
import 'html_approved_preview_attempt.dart';

/// Historical metadata in admission order. It grants no execution authority.
class HtmlApprovedPreviewAttemptJournal {
  HtmlApprovedPreviewAttemptJournal({
    required this.projectId,
    required List<HtmlApprovedPreviewAttempt> attempts,
  }) : attempts = List.unmodifiable(attempts) {
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,95}$').hasMatch(projectId) ||
        attempts.length > maxAttempts ||
        attempts.map((e) => e.id).toSet().length != attempts.length ||
        attempts.any((e) => e.projectId != projectId)) {
      throw const FormatException('Invalid preview attempt journal.');
    }
    for (final entry in attempts) {
      HtmlApprovedPreviewAttempt.decode(entry.encode());
    }
    if (utf8.encode(encode()).length > maxEncodedBytes) {
      throw const FormatException('Preview attempt journal is full.');
    }
  }
  static const prefix = 'studio.approvedHtmlAttemptJournal.v1.';
  static const maxAttempts = 128;
  static const maxEncodedBytes = 262144;
  final String projectId;
  final List<HtmlApprovedPreviewAttempt> attempts;
  String encode() => jsonEncode({
    'version': 1,
    'projectId': projectId,
    'attempts': attempts.map((e) => jsonDecode(e.encode())).toList(),
  });
  factory HtmlApprovedPreviewAttemptJournal.decode(String raw) {
    const invalid = FormatException('Invalid preview attempt journal.');
    if (raw.length > maxEncodedBytes ||
        utf8.encode(raw).length > maxEncodedBytes) {
      throw invalid;
    }
    rejectDuplicateJsonMembers(raw);
    final v = jsonDecode(raw);
    if (v is! Map ||
        v.length != 3 ||
        v['version'] is! int ||
        v['version'] != 1 ||
        v['projectId'] is! String ||
        v['attempts'] is! List ||
        (v['attempts'] as List).length > maxAttempts) {
      throw invalid;
    }
    return HtmlApprovedPreviewAttemptJournal(
      projectId: v['projectId'] as String,
      attempts: (v['attempts'] as List)
          .map((e) => HtmlApprovedPreviewAttempt.decode(jsonEncode(e)))
          .toList(),
    );
  }

  /// Refuses capacity exhaustion rather than pruning prior attempts.
  HtmlApprovedPreviewAttemptJournal append(HtmlApprovedPreviewAttempt entry) {
    if (entry.status != HtmlPreviewAttemptStatus.reserved) {
      throw const FormatException('New attempt must be reserved.');
    }
    return HtmlApprovedPreviewAttemptJournal(
      projectId: projectId,
      attempts: [...attempts, entry],
    );
  }

  /// Pure transition; storage must independently require its private handle.
  HtmlApprovedPreviewAttemptJournal settleLast(
    HtmlApprovedPreviewAttempt reserved,
    HtmlApprovedPreviewAttempt terminal,
  ) {
    if (attempts.isEmpty ||
        attempts.last.encode() != reserved.encode() ||
        reserved.status != HtmlPreviewAttemptStatus.reserved ||
        terminal.status == HtmlPreviewAttemptStatus.reserved ||
        terminal.projectId != reserved.projectId ||
        terminal.id != reserved.id ||
        terminal.decision != reserved.decision ||
        terminal.started != reserved.started) {
      throw const FormatException('Latest reserved attempt required.');
    }
    return HtmlApprovedPreviewAttemptJournal(
      projectId: projectId,
      attempts: [...attempts.take(attempts.length - 1), terminal],
    );
  }
}
