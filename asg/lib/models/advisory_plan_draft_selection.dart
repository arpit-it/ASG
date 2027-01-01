// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_advisory_record.dart';
import 'imported_linked_commit_context.dart';
import 'imported_plan.dart';
import 'project_inspection.dart';
import 'saved_diagnostics_advisory_context.dart';

/// Frozen review input, never approval or tool authority.
final class AdvisoryPlanDraftSelection {
  AdvisoryPlanDraftSelection({
    required this.answerRaw,
    required this.sourceHistoryRaw,
    required this.runtimeRaw,
    required this.foldersRaw,
    required this.requirementsRaw,
    required this.previousPlanRaw,
    required this.source,
    required this.inspection,
    required this.previous,
    this.diagnostic,
  }) {
    answer = ImportedAdvisoryRecord.decode(answerRaw);
    if (answer.root != source.root || inspection.root != source.root) {
      throw const FormatException(
        'Advisory and selected source folders differ.',
      );
    }
    if (diagnostic != null && diagnostic?.digest != answer.contextDigest) {
      throw const FormatException('Diagnostic and advisory contexts differ.');
    }
    answerDigest = sha256.convert(utf8.encode(answerRaw)).toString();
    text =
        'Historical advisory draft — unapproved\n'
        'Answer SHA-256: $answerDigest\n'
        'Advisory context SHA-256: ${answer.contextDigest}\n'
        'Original source context SHA-256: ${source.digest}\n\n${answer.answer}';
    ImportedPlan.validateText(text);
  }
  final String answerRaw;
  final String? sourceHistoryRaw,
      runtimeRaw,
      foldersRaw,
      requirementsRaw,
      previousPlanRaw;
  final ImportedLinkedCommitContext source;
  final ProjectInspection inspection;
  final ImportedPlan? previous;
  final SavedDiagnosticsAdvisoryContext? diagnostic;
  late final ImportedAdvisoryRecord answer;
  late final String answerDigest, text;
}
