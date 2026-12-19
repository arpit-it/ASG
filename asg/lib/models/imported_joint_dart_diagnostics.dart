// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'imported_dart_diagnostics.dart' show ImportedDartSdkIdentity;
import 'imported_joint_commit_copy_record.dart';
import 'imported_joint_commit_edit_record.dart';
import 'imported_joint_commit_edit_comparison_request.dart';
import 'imported_joint_commit_edit_comparison_observation.dart';
import 'imported_source_proposal.dart' show ImportedSourceProposal;
import 'structured_proposal_json.dart';
import 'imported_joint_dart_sdk_review.dart';

const _profile = 'explicit-joint-source-only-diagnostics-v1';
const _requestLimit = 65536;
const _responseLimit = 32768;
const _flags = <String, Object>{
  'source_verified': false,
  'project_verified': false,
  'mutation_authorized': false,
  'execution_authorized': false,
};
const _reasons = {
  'unavailable',
  'unsupported_host',
  'input_changed',
  'invalid_output',
  'pending_copy',
  'descriptor_limit',
  'output_limit',
  'stopped',
  'deadline',
  'cleanup_uncertain',
  'protocol',
  'unsupported_sdk',
};
String _hash(String value) => sha256.convert(utf8.encode(value)).toString();
void _require(bool valid) {
  if (!valid) throw const FormatException('Invalid joint diagnostics data.');
}

bool _nonce(String value) =>
    RegExp(r'^[a-f0-9]{32}$').hasMatch(value) && value != '0' * 32;
bool _unicode(String value) =>
    utf8.decode([32, ...utf8.encode(value)]).substring(1) == value;
Map<String, dynamic> _decode(String raw, int limit) {
  _require(
    raw.length <= limit && utf8.encode(raw).length <= limit && _unicode(raw),
  );
  rejectDuplicateJsonMembers(raw);
  final value = jsonDecode(raw);
  _require(value is Map<String, dynamic> && jsonEncode(value) == raw);
  return value as Map<String, dynamic>;
}

Map<String, dynamic> _bound(
  String raw,
  Map<String, Object> binding,
  List<String> facts,
) {
  final data = _decode(raw, _responseLimit);
  _require(data.keys.join('|') == [...binding.keys, ...facts].join('|'));
  for (final entry in binding.entries) {
    _require(
      data[entry.key] == entry.value &&
          (entry.value is! int || data[entry.key] is int),
    );
  }
  for (final key in _flags.keys) {
    _require(data[key] == false);
  }
  _date(data['recorded_at']);
  return data;
}

DateTime _date(Object? value) {
  _require(value is String);
  final at = DateTime.parse(value as String);
  _require(
    at.isUtc &&
        at.year >= 1 &&
        at.year <= 9999 &&
        at.toIso8601String() == value,
  );
  return at;
}

bool _integer(Object? value, int min, int max) =>
    value is int && value >= min && value <= max;
Map<String, Object> _contextBinding(
  ImportedJointCommitEditComparisonRequest c,
) => {
  'comparison_request_sha256': c.digest,
  // Receipt digest is inserted by each enclosing request at its specified position.
};
Map<String, Object> _rootsBinding(ImportedJointCommitEditComparisonRequest c) =>
    {
      'root': c.root,
      'metadata_root': c.metadataRoot,
      'common_root': c.commonRoot,
      'python': c.python,
      'original_copy': c.originalCopy,
      'proposed_copy': c.proposedCopy,
      'copy_history_sha256': c.copyHistoryDigest,
      'edit_history_sha256': c.editHistoryDigest,
      'copy_attempt_id': c.copyAttemptId,
      'edit_attempt_id': c.editAttemptId,
      for (final k in const [
        'copy_request_sha256',
        'copy_receipt_sha256',
        'edit_request_sha256',
        'edit_receipt_sha256',
        'source_request_sha256',
        'source_record_sha256',
        'joint_context_sha256',
        'document_context_sha256',
        'joint_plan_sha256',
        'joint_proposal_sha256',
        'joint_history_sha256',
        'fresh_read_request_sha256',
        'fresh_read_receipt_sha256',
      ])
        k: (jsonDecode(c.requestJson) as Map<String, dynamic>)[k] as String,
    };
int _refusalSize(Map<String, Object> binding, Map<String, Object?> facts) =>
    utf8
        .encode(
          jsonEncode({
            ...binding,
            ...facts,
            ..._flags,
            'recorded_at': '9999-12-31T23:59:59.123456Z',
          }),
        )
        .length;

/// Display data for one diagnostics request. It contains no source or consent
/// and does not establish whether the saved selection is still current.
typedef JointDiagnosticsReviewDetails = ({
  String requestDigest,
  String sdkRoot,
  String sdkDigest,
  String sdkReviewRequestDigest,
  String sdkReviewReceiptDigest,
  String comparisonDigest,
  DateTime recordedAt,
});

/// File identities and scope for the dated comparison. These display fields
/// carry no source text, private run ID or permission to access either copy.
typedef JointDiagnosticsFileDetails = ({
  String commit,
  String diagnosticsProfile,
  String python,
  String selectedPath,
  String originalCopy,
  String proposedCopy,
  String beforeGitBlob,
  String afterGitBlob,
  String beforeMode,
  String afterMode,
  int beforeByteLength,
  int afterByteLength,
  String beforeSha256,
  String afterSha256,
  DateTime comparedAt,
  String comparisonReceiptDigest,
  String requestDigest,
});

/// Isolated selected-text intent; current labels and restored receipts confer no
/// SDK trust, read consent, mutation or analyzer execution authority.
final class ImportedJointDartDiagnosticsRequest {
  ImportedJointDartDiagnosticsRequest._(
    this.sdkReviewRequest,
    this.sdkReviewObservation,
    this.sdk,
    this.replacement,
    this.runId,
    this.requestJson,
  ) : digest = _hash(requestJson);
  static const profile = _profile,
      byteLimit = _requestLimit,
      sourceByteLimit = ImportedSourceProposal.textByteLimit,
      responseLimit = _responseLimit;
  final ImportedJointDartSdkReviewRequest sdkReviewRequest;
  final ImportedJointDartSdkReviewObservation sdkReviewObservation;
  final ImportedDartSdkIdentity sdk;
  String get diagnosticsProfile => profile;
  final String replacement, runId, requestJson, digest;
  ImportedJointCommitEditComparisonRequest get comparison =>
      sdkReviewRequest.comparison;
  String get sdkReviewReceiptDigest => _hash(sdkReviewObservation.recordJson);
  JointDiagnosticsReviewDetails get reviewDetails => (
    requestDigest: digest,
    sdkRoot: sdk.root,
    sdkDigest: sdk.digest,
    sdkReviewRequestDigest: sdkReviewRequest.digest,
    sdkReviewReceiptDigest: sdkReviewReceiptDigest,
    comparisonDigest: comparison.digest,
    recordedAt: sdkReviewObservation.recordedAt,
  );
  JointDiagnosticsFileDetails get fileDetails => (
    commit: comparison.commit,
    diagnosticsProfile: diagnosticsProfile,
    python: comparison.python,
    selectedPath: selectedPath,
    originalCopy: comparison.originalCopy,
    proposedCopy: comparison.proposedCopy,
    beforeGitBlob: comparison.beforeGitBlob,
    afterGitBlob: comparison.afterGitBlob,
    beforeMode: comparison.beforeMode,
    afterMode: comparison.afterMode,
    beforeByteLength: comparison.beforeByteLength,
    afterByteLength: comparison.afterByteLength,
    beforeSha256: comparison.beforeHash,
    afterSha256: comparison.afterHash,
    comparedAt: sdkReviewRequest.comparisonObservation.recordedAt,
    comparisonReceiptDigest: sdkReviewRequest.comparisonReceiptDigest,
    requestDigest: digest,
  );
  String get selectedPath => comparison.selectedPath;
  String get root => comparison.root;
  String get python => comparison.python;
  bool get sourceVerified => false;
  bool get authorizesRead => false;
  bool get authorizesExecution => false;
  bool get authorizesProjectExecution => false;
  bool get authorizesMutation => false;
  bool get verifiesProject => false;
  Map<String, Object> get responseBinding => Map.unmodifiable({
    'version': 1,
    'scope': 'imported-joint-source-only-diagnostics',
    'diagnostics_profile': diagnosticsProfile,
    'request_sha256': digest,
    'run_id': runId,
    'sdk_review_request_sha256': sdkReviewRequest.digest,
    'sdk_review_receipt_sha256': sdkReviewReceiptDigest,
    ..._contextBinding(comparison),
    'comparison_receipt_sha256': sdkReviewRequest.comparisonReceiptDigest,
    ..._rootsBinding(comparison),
    'sdk_identity_sha256': sdk.digest,
    'selected_path': selectedPath,
    'source_sha256': _hash(replacement),
  });
  int get refusalEnvelopeBytes => _refusalSize(responseBinding, {
    'status': 'unavailable',
    'reason': 'cleanup_uncertain',
    'protocol_version': null,
    'diagnostics': <Object>[],
  });
  factory ImportedJointDartDiagnosticsRequest.create({
    required ImportedJointCommitCopyRecord copyHistory,
    required ImportedJointCommitEditRecord editHistory,
    required ImportedJointCommitEditComparisonRequest compared,
    required ImportedJointCommitEditComparisonObservation observation,
    required String python,
    required ImportedJointDartSdkReviewRequest sdkReviewRequest,
    required ImportedJointDartSdkReviewObservation sdkReviewObservation,
    required String runId,
  }) {
    final review = ImportedJointDartSdkReviewRequest.restore(
      sdkReviewRequest.requestJson,
      copyHistory: copyHistory,
      editHistory: editHistory,
      compared: compared,
      observation: observation,
      python: python,
    );
    final receipt = ImportedJointDartSdkReviewObservation.fromJson(
      sdkReviewObservation.recordJson,
      request: review,
    );
    _require(receipt.reviewed && _nonce(runId));
    final edits = ImportedJointCommitEditRecord.decode(editHistory.recordJson);
    final selected = edits.attempts.singleWhere(
      (a) => a.request.attemptId == compared.editAttemptId,
    );
    final text = selected.request.replacement;
    final bytes = utf8.encode(text);
    _require(
      _unicode(text) &&
          bytes.length <= sourceByteLimit &&
          bytes.length == compared.afterByteLength &&
          _hash(text) == compared.afterHash,
    );
    final sdk = receipt.sdk!;
    final raw = jsonEncode({
      'version': 1,
      'scope': 'imported-joint-source-diagnostics-request',
      'diagnostics_profile': profile,
      'sdk_review_request': review.requestJson,
      'sdk_review_receipt_sha256': _hash(receipt.recordJson),
      'sdk_identity': sdk.recordJson,
      'replacement': text,
      'run_id': runId,
      ..._flags,
    });
    final result = ImportedJointDartDiagnosticsRequest._(
      review,
      receipt,
      sdk,
      text,
      runId,
      raw,
    );
    _require(
      utf8.encode(raw).length <= byteLimit &&
          result.refusalEnvelopeBytes <= responseLimit,
    );
    return result;
  }
  factory ImportedJointDartDiagnosticsRequest.restore(
    String raw, {
    required ImportedJointCommitCopyRecord copyHistory,
    required ImportedJointCommitEditRecord editHistory,
    required ImportedJointCommitEditComparisonRequest compared,
    required ImportedJointCommitEditComparisonObservation observation,
    required String python,
    required ImportedJointDartSdkReviewRequest sdkReviewRequest,
    required ImportedJointDartSdkReviewObservation sdkReviewObservation,
  }) {
    final d = _decode(raw, byteLimit);
    _require(
      d['version'] is int &&
          d['version'] == 1 &&
          !d.containsKey('support_manifest'),
    );
    _require(d['run_id'] is String);
    final result = ImportedJointDartDiagnosticsRequest.create(
      copyHistory: copyHistory,
      editHistory: editHistory,
      compared: compared,
      observation: observation,
      python: python,
      sdkReviewRequest: sdkReviewRequest,
      sdkReviewObservation: sdkReviewObservation,
      runId: d['run_id'] as String,
    );
    _require(result.requestJson == raw);
    return result;
  }
  bool matches(ImportedJointDartDiagnosticsRequest other) =>
      requestJson == other.requestJson;
}

enum ImportedJointDartDiagnosticsStatus {
  clean,
  issues,
  incomplete,
  unavailable,
  stopped,
}

final class ImportedJointDartDiagnostic {
  ImportedJointDartDiagnostic._(Map<String, dynamic> d)
    : severity = d['severity'] as String,
      type = d['type'] as String,
      code = d['code'] as String,
      message = d['message'] as String,
      offset = d['offset'] as int,
      length = d['length'] as int,
      line = d['line'] as int,
      column = d['column'] as int;
  final String severity, type, code, message;
  final int offset, length, line, column;
}

/// Complete bounded isolated-file result, never whole-project verification.
final class ImportedJointDartDiagnosticsObservation {
  ImportedJointDartDiagnosticsObservation._(
    this.request,
    this.status,
    this.reason,
    this.protocolVersion,
    List<ImportedJointDartDiagnostic> rows,
    this.recordedAt,
    this.recordJson,
  ) : diagnostics = List.unmodifiable(rows);
  static const responseLimit = _responseLimit;
  static const findingLimit = 100;
  static const refusalReasons = _reasons;
  final ImportedJointDartDiagnosticsRequest request;
  final ImportedJointDartDiagnosticsStatus status;
  final String? reason, protocolVersion;
  final List<ImportedJointDartDiagnostic> diagnostics;
  final DateTime recordedAt;
  final String recordJson;
  String get requestDigest => request.digest;
  bool get completed => [
    ImportedJointDartDiagnosticsStatus.clean,
    ImportedJointDartDiagnosticsStatus.issues,
    ImportedJointDartDiagnosticsStatus.incomplete,
  ].contains(status);
  bool get sourceVerified => false;
  bool get verifiesProject => false;
  bool get authorizesRead => false;
  bool get authorizesExecution => false;
  bool get authorizesProjectExecution => false;
  bool get authorizesMutation => false;
  bool get cleanupUncertain => reason == 'cleanup_uncertain';

  /// Parse one complete, canonical UTF-8 object without retaining its buffer.
  factory ImportedJointDartDiagnosticsObservation.fromBytes(
    Uint8List bytes, {
    required ImportedJointDartDiagnosticsRequest request,
  }) {
    // A canonical object starts with "{". Check before utf8.decode can
    // silently strip a leading byte order mark.
    _require(
      bytes.isNotEmpty && bytes.length <= responseLimit && bytes.first == 0x7b,
    );
    return ImportedJointDartDiagnosticsObservation.fromJson(
      utf8.decode(bytes),
      request: request,
    );
  }

  factory ImportedJointDartDiagnosticsObservation.fromJson(
    String raw, {
    required ImportedJointDartDiagnosticsRequest request,
  }) {
    final d = _bound(raw, request.responseBinding, [
      'status',
      'reason',
      'protocol_version',
      'diagnostics',
      ..._flags.keys,
      'recorded_at',
    ]);
    _require(
      ImportedJointDartDiagnosticsStatus.values.any(
        (s) => s.name == d['status'],
      ),
    );
    final status = ImportedJointDartDiagnosticsStatus.values.singleWhere(
      (s) => s.name == d['status'],
    );
    _require(
      d['diagnostics'] is List &&
          (d['diagnostics'] as List).length <= findingLimit,
    );
    final units = request.replacement.length;
    // Match analyzer UTF-16 offsets. Index once, even for unordered findings.
    late final lineStarts = <int>[
      0,
      for (final match in RegExp(r'\r\n?|\n').allMatches(request.replacement))
        match.end,
    ];
    final rows = <ImportedJointDartDiagnostic>[];
    for (final item in d['diagnostics'] as List) {
      const keys = [
        'severity',
        'type',
        'code',
        'message',
        'offset',
        'length',
        'line',
        'column',
      ];
      _require(
        item is Map<String, dynamic> && item.keys.join('|') == keys.join('|'),
      );
      final row = item as Map<String, dynamic>;
      _require(
        ['severity', 'type', 'code', 'message'].every((k) => row[k] is String),
      );
      _require(
        ['ERROR', 'WARNING', 'INFO'].contains(row['severity']) &&
            RegExp(r'^[A-Z_]{1,80}$').hasMatch(row['type'] as String) &&
            RegExp(r'^[a-z0-9_]{1,120}$').hasMatch(row['code'] as String),
      );
      final message = row['message'] as String;
      _require(
        message.isNotEmpty &&
            message.length <= 2048 &&
            !message.contains('\u0000') &&
            _unicode(message),
      );
      _require(
        _integer(row['offset'], 0, units) &&
            _integer(row['length'], 0, units) &&
            (row['offset'] as int) + (row['length'] as int) <= units &&
            _integer(row['line'], 1, lineStarts.length) &&
            _integer(row['column'], 1, units + 1),
      );
      final offset = row['offset'] as int;
      final line = row['line'] as int;
      _require(
        (line == lineStarts.length || offset < lineStarts[line]) &&
            row['column'] == offset - lineStarts[line - 1] + 1,
      );
      rows.add(ImportedJointDartDiagnostic._(row));
    }
    final completed = [
      ImportedJointDartDiagnosticsStatus.clean,
      ImportedJointDartDiagnosticsStatus.issues,
      ImportedJointDartDiagnosticsStatus.incomplete,
    ].contains(status);
    if (completed) {
      _require(d['reason'] == null && d['protocol_version'] == '1.40.1');
      _require(
        (status == ImportedJointDartDiagnosticsStatus.clean) == rows.isEmpty,
      );
      _require(
        (status == ImportedJointDartDiagnosticsStatus.incomplete) ==
            rows.any((r) => r.code.startsWith('uri_')),
      );
    } else {
      _require(rows.isEmpty && d['protocol_version'] == null);
      _require(
        status == ImportedJointDartDiagnosticsStatus.stopped
            ? d['reason'] == 'stopped'
            : _reasons.contains(d['reason']) && d['reason'] != 'stopped',
      );
    }
    return ImportedJointDartDiagnosticsObservation._(
      request,
      status,
      d['reason'] as String?,
      d['protocol_version'] as String?,
      rows,
      _date(d['recorded_at']),
      raw,
    );
  }
}
