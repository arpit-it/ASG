// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'candidate_comparison.dart';
import 'imported_linked_commit_edit_comparison_request.dart';
import 'structured_proposal_json.dart';

enum ImportedLinkedCommitEditComparisonStatus { matching, changed, refused }

/// A strictly bound dated observation, never consent or execution authority.
final class ImportedLinkedCommitEditComparisonObservation {
  ImportedLinkedCommitEditComparisonObservation._(
    this.status,
    this.requestDigest,
    this.recordJson,
    this.reason,
    this.comparison,
    this.recordedAt,
    this._facts,
  );
  static const responseLimit = 32768;
  static const refusalReasons = {
    'unavailable',
    'unsupported_host',
    'input_changed',
    'pending_copy',
    'invalid_output',
    'output_limit',
    'descriptor_limit',
    'stopped',
    'deadline',
    'cleanup_uncertain',
  };
  final ImportedLinkedCommitEditComparisonStatus status;
  final String requestDigest, recordJson;
  final String? reason;
  final CandidateComparison? comparison;
  final DateTime recordedAt;
  final Map<String, dynamic> _facts;
  String? get originalFingerprint => _facts['original_fingerprint'] as String?;
  String? get proposedFingerprint => _facts['proposed_fingerprint'] as String?;
  String? get originalTree => _facts['original_tree'] as String?;
  String? get proposedTree => _facts['proposed_tree'] as String?;
  int? get originalFiles => _facts['original_files'] as int?;
  int? get proposedFiles => _facts['proposed_files'] as int?;
  int? get originalDirectories => _facts['original_directories'] as int?;
  int? get proposedDirectories => _facts['proposed_directories'] as int?;
  int? get originalBytes => _facts['original_bytes'] as int?;
  int? get proposedBytes => _facts['proposed_bytes'] as int?;
  int? get descriptorPeak => _facts['descriptor_peak'] as int?;
  bool? get selectedMatches => _facts['selected_matches'] as bool?;

  bool get cleanupUncertain => reason == 'cleanup_uncertain';
  bool get sourceVerified => false;
  bool get authorizesMutation => false;
  bool get authorizesExecution => false;
  bool get authorizesCommit => false;
  bool get authorizesModelSharing => false;
  String get workingTree => 'unknown';
  String get conflict => 'unknown';

  factory ImportedLinkedCommitEditComparisonObservation.fromJson(
    String raw, {
    required ImportedLinkedCommitEditComparisonRequest request,
  }) {
    try {
      if (raw.length > responseLimit ||
          utf8.encode(raw).length > responseLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      final binding = request.responseBinding;
      final keys = [
        ...binding.keys,
        'status',
        'reason',
        ...ImportedLinkedCommitEditComparisonRequest.observationFacts,
        'source_verified',
        'mutation_authorized',
        'execution_authorized',
        'working_tree',
        'conflict',
        'recorded_at',
      ];
      if (data is! Map<String, dynamic> ||
          data.keys.join('|') != keys.join('|') ||
          jsonEncode(data) != raw) {
        throw const FormatException();
      }
      for (final e in binding.entries) {
        if (data[e.key] != e.value || (e.value is int && data[e.key] is! int)) {
          throw const FormatException();
        }
      }
      if (data['source_verified'] != false ||
          data['mutation_authorized'] != false ||
          data['execution_authorized'] != false ||
          data['working_tree'] != 'unknown' ||
          data['conflict'] != 'unknown' ||
          data['recorded_at'] is! String) {
        throw const FormatException();
      }
      final at = DateTime.parse(data['recorded_at'] as String).toUtc();
      if (at.year < 1 ||
          at.year > 9999 ||
          at.toIso8601String() != data['recorded_at']) {
        throw const FormatException();
      }
      final status = ImportedLinkedCommitEditComparisonStatus.values
          .singleWhere((s) => s.name == data['status']);
      CandidateComparison? comparison;
      if (status == ImportedLinkedCommitEditComparisonStatus.refused) {
        if (!refusalReasons.contains(data['reason']) ||
            ImportedLinkedCommitEditComparisonRequest.observationFacts.any(
              (k) => data[k] != null,
            )) {
          throw const FormatException();
        }
      } else {
        if (data['reason'] != null ||
            data['selected_matches'] is! bool ||
            !_integer(data['descriptor_peak'], 1, 128)) {
          throw const FormatException();
        }
        final expected =
            jsonDecode(request.requestJson) as Map<String, dynamic>;
        var bothExpected = true;
        final selectedExpected = <bool>[];
        for (final side in ['original', 'proposed']) {
          if (!_hash(data['${side}_tree'], 40) ||
              !_hash(data['${side}_fingerprint'], 64) ||
              !_integer(data['${side}_files'], 0, 2048) ||
              !_integer(data['${side}_directories'], 1, 128) ||
              !_integer(data['${side}_bytes'], 0, 262144)) {
            throw const FormatException();
          }
          if (data['${side}_tree'] == '0' * 40 ||
              data['${side}_bytes'] > data['${side}_files'] * 32768 ||
              ((data['${side}_tree'] ==
                      '4b825dc642cb6eb9a060e54bf8d69288fbee4904') !=
                  (data['${side}_files'] == 0 &&
                      data['${side}_directories'] == 1))) {
            throw const FormatException();
          }
          final selected = data['${side}_selected'];
          final prefix = side == 'original' ? 'before' : 'after';
          if (selected != null &&
              (selected is! Map<String, dynamic> ||
                  selected.keys.join('|') !=
                      'mode|git_blob|sha256|byte_length' ||
                  !{'100644', '100755'}.contains(selected['mode']) ||
                  !_hash(selected['git_blob'], 40) ||
                  !_hash(selected['sha256'], 64) ||
                  !_integer(selected['byte_length'], 0, 32768) ||
                  selected['byte_length'] > data['${side}_bytes'] ||
                  data['${side}_files'] == 0)) {
            throw const FormatException();
          }
          if (selected != null &&
              selected['byte_length'] == 0 &&
              (selected['git_blob'] !=
                      'e69de29bb2d1d6434b8b29ae775ad8c2e48c5391' ||
                  selected['sha256'] !=
                      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855')) {
            throw const FormatException();
          }
          final matches =
              selected != null &&
              [
                'mode',
                'git_blob',
                'sha256',
                'byte_length',
              ].every((k) => selected[k] == expected['${prefix}_$k']);
          selectedExpected.add(matches);
          final complete = [
            'tree',
            'fingerprint',
            'files',
            'directories',
            'bytes',
          ].every((k) => data['${side}_$k'] == expected['${side}_$k']);
          if (data['${side}_fingerprint'] == expected['${side}_fingerprint'] &&
              (!complete || !matches)) {
            throw const FormatException();
          }
          bothExpected = bothExpected && complete && matches;
        }
        if (data['selected_matches'] != selectedExpected.every((v) => v)) {
          throw const FormatException();
        }
        final delta = data['comparison'];
        if (delta is! Map<String, dynamic> ||
            delta.keys.join('|') !=
                'schemaVersion|commit|digest|counts|changes|truncated' ||
            delta['counts'] is! Map<String, dynamic> ||
            (delta['counts'] as Map<String, dynamic>).keys.join('|') !=
                'added|modified|removed|executableChanged' ||
            delta['changes'] is! List ||
            (delta['changes'] as List).any(
              (row) =>
                  row is! Map<String, dynamic> ||
                  row.keys.join('|') != 'path|kind|executableChanged',
            )) {
          throw const FormatException();
        }
        comparison = CandidateComparison.decode(jsonEncode(data['comparison']));
        if (comparison.commit != request.commit ||
            comparison.digest != data['proposed_fingerprint'] ||
            comparison.truncated ||
            comparison.changes.any(
              (row) => utf8.encode(row.path).length > 512,
            ) ||
            data['proposed_files'] !=
                data['original_files'] +
                    comparison.added -
                    comparison.removed ||
            comparison.removed + comparison.modified > data['original_files'] ||
            comparison.added + comparison.modified > data['proposed_files'] ||
            (status == ImportedLinkedCommitEditComparisonStatus.matching) !=
                bothExpected) {
          throw const FormatException();
        }
        if (bothExpected &&
            (comparison.added != 0 ||
                comparison.removed != 0 ||
                comparison.modified != 1 ||
                comparison.executableChanged != 0 ||
                comparison.changes.length != 1 ||
                comparison.changes.single.path != request.selectedPath ||
                comparison.changes.single.kind !=
                    CandidateChangeKind.modified)) {
          throw const FormatException();
        }
        final originalSelected = data['original_selected'];
        final proposedSelected = data['proposed_selected'];
        final selectedEqual =
            jsonEncode(originalSelected) == jsonEncode(proposedSelected);
        final row = comparison.changes
            .where((v) => v.path == request.selectedPath)
            .firstOrNull;
        final kind = originalSelected == null
            ? CandidateChangeKind.added
            : proposedSelected == null
            ? CandidateChangeKind.removed
            : CandidateChangeKind.modified;
        if ((selectedEqual && row != null) ||
            (!selectedEqual &&
                (row == null ||
                    row.kind != kind ||
                    row.executableChanged !=
                        (originalSelected != null &&
                            proposedSelected != null &&
                            originalSelected['mode'] !=
                                proposedSelected['mode'])))) {
          throw const FormatException();
        }
        if (data['original_fingerprint'] == data['proposed_fingerprint'] &&
            (!selectedEqual ||
                comparison.changes.isNotEmpty ||
                [
                  'tree',
                  'files',
                  'directories',
                  'bytes',
                ].any((k) => data['original_$k'] != data['proposed_$k']))) {
          throw const FormatException();
        }
        if (data['original_tree'] == data['proposed_tree'] &&
            (comparison.changes.isNotEmpty ||
                data['original_files'] != data['proposed_files'] ||
                data['original_directories'] != data['proposed_directories'] ||
                data['original_bytes'] != data['proposed_bytes'] ||
                jsonEncode(data['original_selected']) !=
                    jsonEncode(data['proposed_selected']))) {
          throw const FormatException();
        }
      }
      return ImportedLinkedCommitEditComparisonObservation._(
        status,
        request.digest,
        raw,
        data['reason'] as String?,
        comparison,
        at,
        Map.unmodifiable(data),
      );
    } on Object {
      throw const FormatException(
        'Invalid linked proposed-copy comparison observation.',
      );
    }
  }
  static bool _integer(Object? v, int minimum, int maximum) =>
      v is int && v >= minimum && v <= maximum;
  static bool _hash(Object? v, int length) =>
      v is String && RegExp('^[a-f0-9]{$length}\$').hasMatch(v);
}
