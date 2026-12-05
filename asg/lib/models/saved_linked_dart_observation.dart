// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'imported_linked_commit_copy_record.dart';
import 'imported_linked_commit_edit_record.dart';
import 'imported_linked_commit_edit_comparison_request.dart';
import 'imported_linked_commit_edit_comparison_observation.dart';
import 'imported_linked_dart_diagnostics.dart';
import 'structured_proposal_json.dart';

/// Historical context only; restoring it never restores consent or SDK trust.
final class SavedLinkedDartObservation {
  SavedLinkedDartObservation._(this.observation, this.recordJson);
  static const byteLimit = 256 * 1024;
  final ImportedLinkedDartDiagnosticsObservation observation;
  final String recordJson;
  ImportedLinkedDartDiagnosticsRequest get request => observation.request;
  String get root => request.root;
  factory SavedLinkedDartObservation.capture(
    ImportedLinkedDartDiagnosticsObservation value,
  ) {
    final r = value.request, s = r.sdkReviewRequest, c = r.comparison;
    return SavedLinkedDartObservation.decode(
      jsonEncode({
        'version': 1,
        'copies': c.copyHistory.recordJson,
        'edits': c.editHistory.recordJson,
        'comparison': c.requestJson,
        'comparison_observation': s.comparisonObservation.recordJson,
        'review': s.requestJson,
        'review_observation': r.sdkReviewObservation.recordJson,
        'request': r.requestJson,
        'observation': value.recordJson,
      }),
    );
  }
  factory SavedLinkedDartObservation.decode(String raw) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final d = jsonDecode(raw);
      const keys = [
        'version',
        'copies',
        'edits',
        'comparison',
        'comparison_observation',
        'review',
        'review_observation',
        'request',
        'observation',
      ];
      if (d is! Map<String, dynamic> ||
          d.keys.join('|') != keys.join('|') ||
          d['version'] is! int ||
          d['version'] != 1 ||
          keys.skip(1).any((k) => d[k] is! String) ||
          jsonEncode(d) != raw) {
        throw const FormatException();
      }
      final copies = ImportedLinkedCommitCopyRecord.decode(d['copies']);
      final edits = ImportedLinkedCommitEditRecord.decode(d['edits']);
      final context = jsonDecode(d['comparison'] as String);
      if (context is! Map<String, dynamic> || context['python'] is! String) {
        throw const FormatException();
      }
      final c = ImportedLinkedCommitEditComparisonRequest.restore(
        d['comparison'],
        copyHistory: copies,
        editHistory: edits,
        python: context['python'],
      );
      final compared = ImportedLinkedCommitEditComparisonObservation.fromJson(
        d['comparison_observation'],
        request: c,
      );
      final review = ImportedLinkedDartSdkReviewRequest.restore(
        d['review'],
        copyHistory: copies,
        editHistory: edits,
        compared: c,
        observation: compared,
        python: c.python,
      );
      final reviewed = ImportedLinkedDartSdkReviewObservation.fromJson(
        d['review_observation'],
        request: review,
      );
      final r = ImportedLinkedDartDiagnosticsRequest.restore(
        d['request'],
        copyHistory: copies,
        editHistory: edits,
        compared: c,
        observation: compared,
        python: c.python,
        sdkReviewRequest: review,
        sdkReviewObservation: reviewed,
      );
      final value = ImportedLinkedDartDiagnosticsObservation.fromJson(
        d['observation'],
        request: r,
      );
      if (!value.completed) throw const FormatException();
      return SavedLinkedDartObservation._(value, raw);
    } catch (_) {
      throw const FormatException('Saved linked observation is invalid.');
    }
  }
}
