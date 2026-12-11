// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'imported_commit_copy_request.dart';
import 'imported_dart_diagnostics.dart' show ImportedDartSdkIdentity;
import 'imported_linked_commit_copy_record.dart';
import 'imported_linked_commit_edit_record.dart';
import 'imported_linked_commit_edit_comparison_request.dart';
import 'imported_linked_commit_edit_comparison_observation.dart';
import 'structured_proposal_json.dart';
import 'imported_dart_support_manifest.dart';

const _profile = 'explicit-linked-isolated-dart-diagnostics-v1';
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
  if (!valid) throw const FormatException('Invalid linked diagnostics data.');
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
bool _overlap(String a, String b) {
  a = a.toLowerCase();
  b = b.toLowerCase();
  return a == b || path.posix.isWithin(a, b) || path.posix.isWithin(b, a);
}

void _sdkRoot(String root, ImportedLinkedCommitEditComparisonRequest c) {
  _require(ImportedCommitCopyRequest.validPath(root));
  _require(
    !root
        .split('/')
        .any(
          (part) => [
            '.app',
            '.framework',
            '.xctest',
            '.bundle',
            '.plugin',
            '.xpc',
            '.appex',
          ].any(part.toLowerCase().endsWith),
        ),
  );
  for (final protected in [
    ...c.protectedRoots,
    c.originalDestination,
    path.posix.join(c.originalDestination, c.originalRun),
    c.originalCopy,
    c.proposedDestination,
    path.posix.join(c.proposedDestination, c.proposedRun),
    c.proposedCopy,
    c.python,
    path.posix.dirname(c.python),
  ]) {
    _require(!_overlap(root, protected));
  }
}

ImportedLinkedCommitEditComparisonRequest _current({
  required ImportedLinkedCommitCopyRecord copyHistory,
  required ImportedLinkedCommitEditRecord editHistory,
  required ImportedLinkedCommitEditComparisonRequest compared,
  required ImportedLinkedCommitEditComparisonObservation observation,
  required String python,
}) {
  final current = ImportedLinkedCommitEditComparisonRequest.create(
    copyHistory: copyHistory,
    editHistory: editHistory,
    selectedAttemptId: compared.editAttemptId,
    python: python,
    comparisonId: compared.comparisonId,
  );
  _require(current.matches(compared));
  final checked = ImportedLinkedCommitEditComparisonObservation.fromJson(
    observation.recordJson,
    request: current,
  );
  _require(checked.status == ImportedLinkedCommitEditComparisonStatus.matching);
  return current;
}

Map<String, Object> _contextBinding(
  ImportedLinkedCommitEditComparisonRequest c,
) => {
  'comparison_request_sha256': c.digest,
  // Receipt digest is inserted by each enclosing request at its specified position.
};
Map<String, Object> _rootsBinding(
  ImportedLinkedCommitEditComparisonRequest c,
) => {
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

/// Current typed journal joins and supplied SDK path only; never read consent,
/// physical SDK identity, trust or execution permission.
final class ImportedLinkedDartSdkReviewRequest {
  ImportedLinkedDartSdkReviewRequest._(
    this.comparison,
    this.comparisonObservation,
    this.sdkRoot,
    this.reviewId,
    this.requestJson,
  ) : digest = _hash(requestJson);
  static const profile = _profile,
      byteLimit = _requestLimit,
      responseLimit = _responseLimit;
  final ImportedLinkedCommitEditComparisonRequest comparison;
  final ImportedLinkedCommitEditComparisonObservation comparisonObservation;
  final String sdkRoot, reviewId, requestJson, digest;
  String get comparisonReceiptDigest => _hash(comparisonObservation.recordJson);
  String get root => comparison.root;
  String get python => comparison.python;
  bool get sourceVerified => false;
  bool get authorizesRead => false;
  bool get authorizesExecution => false;
  bool get authorizesMutation => false;
  bool get verifiesProject => false;
  Map<String, Object> get responseBinding => Map.unmodifiable({
    'version': 1,
    'scope': 'imported-linked-dart-sdk-review',
    'diagnostics_profile': profile,
    'request_sha256': digest,
    'review_id': reviewId,
    ..._contextBinding(comparison),
    'comparison_receipt_sha256': comparisonReceiptDigest,
    ..._rootsBinding(comparison),
    'sdk_root': sdkRoot,
  });
  int get refusalEnvelopeBytes => _refusalSize(responseBinding, {
    'status': 'refused',
    'reason': 'cleanup_uncertain',
    'sdk_identity': null,
    'descriptor_peak': null,
    'read_bytes': null,
    'metadata_bytes': null,
  });
  factory ImportedLinkedDartSdkReviewRequest.create({
    required ImportedLinkedCommitCopyRecord copyHistory,
    required ImportedLinkedCommitEditRecord editHistory,
    required ImportedLinkedCommitEditComparisonRequest compared,
    required ImportedLinkedCommitEditComparisonObservation observation,
    required String python,
    required String sdkRoot,
    required String reviewId,
  }) {
    final c = _current(
      copyHistory: copyHistory,
      editHistory: editHistory,
      compared: compared,
      observation: observation,
      python: python,
    );
    _sdkRoot(sdkRoot, c);
    _require(_nonce(reviewId));
    final checked = ImportedLinkedCommitEditComparisonObservation.fromJson(
      observation.recordJson,
      request: c,
    );
    final raw = jsonEncode({
      'version': 1,
      'scope': 'imported-linked-dart-sdk-review-request',
      'diagnostics_profile': profile,
      'comparison_request': c.requestJson,
      'comparison_receipt_sha256': _hash(checked.recordJson),
      'sdk_root': sdkRoot,
      'review_id': reviewId,
      'source_verified': false,
      'mutation_authorized': false,
      'execution_authorized': false,
    });
    final result = ImportedLinkedDartSdkReviewRequest._(
      c,
      checked,
      sdkRoot,
      reviewId,
      raw,
    );
    _require(
      utf8.encode(raw).length <= byteLimit &&
          result.refusalEnvelopeBytes <= responseLimit,
    );
    return result;
  }

  /// Rebuild against supplied CURRENT journals; decoding never restores consent.
  factory ImportedLinkedDartSdkReviewRequest.restore(
    String raw, {
    required ImportedLinkedCommitCopyRecord copyHistory,
    required ImportedLinkedCommitEditRecord editHistory,
    required ImportedLinkedCommitEditComparisonRequest compared,
    required ImportedLinkedCommitEditComparisonObservation observation,
    required String python,
  }) {
    final d = _decode(raw, byteLimit);
    _require(d['sdk_root'] is String && d['review_id'] is String);
    final rebuilt = ImportedLinkedDartSdkReviewRequest.create(
      copyHistory: copyHistory,
      editHistory: editHistory,
      compared: compared,
      observation: observation,
      python: python,
      sdkRoot: d['sdk_root'] as String,
      reviewId: d['review_id'] as String,
    );
    _require(rebuilt.requestJson == raw);
    return rebuilt;
  }
  bool matches(ImportedLinkedDartSdkReviewRequest other) =>
      requestJson == other.requestJson;
}

enum ImportedLinkedDartSdkReviewStatus { reviewed, refused }

/// Dated supplied review evidence. SDK hashes identify bytes, not trusted tools.
final class ImportedLinkedDartSdkReviewObservation {
  ImportedLinkedDartSdkReviewObservation._(
    this.request,
    this.status,
    this.reason,
    this.sdk,
    this.descriptorPeak,
    this.readBytes,
    this.metadataBytes,
    this.recordedAt,
    this.recordJson,
  );
  static const responseLimit = _responseLimit;
  static const refusalReasons = _reasons;
  final ImportedLinkedDartSdkReviewRequest request;
  final ImportedLinkedDartSdkReviewStatus status;
  final String? reason;
  final ImportedDartSdkIdentity? sdk;
  final int? descriptorPeak, readBytes, metadataBytes;
  final DateTime recordedAt;
  final String recordJson;
  String get requestDigest => request.digest;
  bool get reviewed => status == ImportedLinkedDartSdkReviewStatus.reviewed;
  bool get cleanupUncertain => reason == 'cleanup_uncertain';
  bool get sourceVerified => false;
  bool get verifiesProject => false;
  bool get authorizesRead => false;
  bool get authorizesExecution => false;
  bool get authorizesMutation => false;
  factory ImportedLinkedDartSdkReviewObservation.fromJson(
    String raw, {
    required ImportedLinkedDartSdkReviewRequest request,
  }) {
    final d = _bound(raw, request.responseBinding, [
      'status',
      'reason',
      'sdk_identity',
      'descriptor_peak',
      'read_bytes',
      'metadata_bytes',
      ..._flags.keys,
      'recorded_at',
    ]);
    _require(d['status'] == 'reviewed' || d['status'] == 'refused');
    final reviewed = d['status'] == 'reviewed';
    ImportedDartSdkIdentity? sdk;
    if (reviewed) {
      _require(
        d['reason'] == null &&
            d['sdk_identity'] is String &&
            _integer(d['descriptor_peak'], 16, 128) &&
            _integer(d['read_bytes'], 0, 1073741824) &&
            _integer(d['metadata_bytes'], 0, 16777216),
      );
      sdk = ImportedDartSdkIdentity.restore(d['sdk_identity'] as String);
      _require(
        sdk.recordJson == d['sdk_identity'] && sdk.root == request.sdkRoot,
      );
    } else {
      _require(_reasons.contains(d['reason']));
      for (final k in [
        'sdk_identity',
        'descriptor_peak',
        'read_bytes',
        'metadata_bytes',
      ]) {
        _require(d[k] == null);
      }
    }
    return ImportedLinkedDartSdkReviewObservation._(
      request,
      reviewed
          ? ImportedLinkedDartSdkReviewStatus.reviewed
          : ImportedLinkedDartSdkReviewStatus.refused,
      d['reason'] as String?,
      sdk,
      d['descriptor_peak'] as int?,
      d['read_bytes'] as int?,
      d['metadata_bytes'] as int?,
      _date(d['recorded_at']),
      raw,
    );
  }
}

/// Isolated selected-text intent; current labels and restored receipts confer no
/// SDK trust, read consent, mutation or analyzer execution authority.
final class ImportedLinkedDartDiagnosticsRequest {
  ImportedLinkedDartDiagnosticsRequest._(
    this.sdkReviewRequest,
    this.sdkReviewObservation,
    this.sdk,
    this.replacement,
    this.runId,
    this.requestJson,
    this.supportManifest,
  ) : digest = _hash(requestJson);
  static const profile = _profile,
      supportProfile = 'explicit-linked-captured-dart-support-v2',
      byteLimit = _requestLimit,
      responseLimit = _responseLimit;
  final ImportedLinkedDartSdkReviewRequest sdkReviewRequest;
  final ImportedLinkedDartSdkReviewObservation sdkReviewObservation;
  final ImportedDartSdkIdentity sdk;
  final ImportedDartSupportManifest? supportManifest;
  String get diagnosticsProfile =>
      supportManifest == null ? profile : supportProfile;
  final String replacement, runId, requestJson, digest;
  ImportedLinkedCommitEditComparisonRequest get comparison =>
      sdkReviewRequest.comparison;
  String get sdkReviewReceiptDigest => _hash(sdkReviewObservation.recordJson);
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
    'scope': 'imported-linked-dart-diagnostics',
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
  factory ImportedLinkedDartDiagnosticsRequest.create({
    required ImportedLinkedCommitCopyRecord copyHistory,
    required ImportedLinkedCommitEditRecord editHistory,
    required ImportedLinkedCommitEditComparisonRequest compared,
    required ImportedLinkedCommitEditComparisonObservation observation,
    required String python,
    required ImportedLinkedDartSdkReviewRequest sdkReviewRequest,
    required ImportedLinkedDartSdkReviewObservation sdkReviewObservation,
    required String runId,
    bool includeCapturedSupport = false,
  }) {
    final review = ImportedLinkedDartSdkReviewRequest.restore(
      sdkReviewRequest.requestJson,
      copyHistory: copyHistory,
      editHistory: editHistory,
      compared: compared,
      observation: observation,
      python: python,
    );
    final receipt = ImportedLinkedDartSdkReviewObservation.fromJson(
      sdkReviewObservation.recordJson,
      request: review,
    );
    _require(receipt.reviewed && _nonce(runId));
    final edits = ImportedLinkedCommitEditRecord.decode(editHistory.recordJson);
    final selected = edits.attempts.singleWhere(
      (a) => a.request.attemptId == compared.editAttemptId,
    );
    final text = selected.request.replacement;
    final bytes = utf8.encode(text);
    _require(
      _unicode(text) &&
          bytes.length <= 16384 &&
          bytes.length == compared.afterByteLength &&
          _hash(text) == compared.afterHash,
    );
    ImportedDartSupportManifest? support;
    if (includeCapturedSupport) {
      final captured = copyHistory.attempts
          .singleWhere((a) => a.request.attemptId == compared.copyAttemptId)
          .request
          .selectedFiles;
      _require(
        captured.where((f) => f.source.path == compared.selectedPath).length ==
            1,
      );
      support = ImportedDartSupportManifest.create(
        selectedPath: compared.selectedPath,
        selectedByteLength: bytes.length,
        files: [
          for (final file in captured)
            if (file.source.path != compared.selectedPath)
              ImportedDartSupportFile(
                path: file.source.path,
                byteLength: file.source.byteLength,
                digest: file.source.digest,
              ),
        ],
      );
    }
    final sdk = receipt.sdk!;
    final raw = jsonEncode({
      'version': support == null ? 1 : 2,
      'scope': 'imported-linked-dart-diagnostics-request',
      'diagnostics_profile': support == null ? profile : supportProfile,
      'sdk_review_request': review.requestJson,
      'sdk_review_receipt_sha256': _hash(receipt.recordJson),
      'sdk_identity': sdk.recordJson,
      'replacement': text,
      'run_id': runId,
      if (support != null) 'support_manifest': support.recordJson,
      ..._flags,
    });
    final result = ImportedLinkedDartDiagnosticsRequest._(
      review,
      receipt,
      sdk,
      text,
      runId,
      raw,
      support,
    );
    _require(
      utf8.encode(raw).length <= byteLimit &&
          result.refusalEnvelopeBytes <= responseLimit,
    );
    return result;
  }
  factory ImportedLinkedDartDiagnosticsRequest.restore(
    String raw, {
    required ImportedLinkedCommitCopyRecord copyHistory,
    required ImportedLinkedCommitEditRecord editHistory,
    required ImportedLinkedCommitEditComparisonRequest compared,
    required ImportedLinkedCommitEditComparisonObservation observation,
    required String python,
    required ImportedLinkedDartSdkReviewRequest sdkReviewRequest,
    required ImportedLinkedDartSdkReviewObservation sdkReviewObservation,
  }) {
    final d = _decode(raw, byteLimit);
    _require(d['run_id'] is String);
    final result = ImportedLinkedDartDiagnosticsRequest.create(
      copyHistory: copyHistory,
      editHistory: editHistory,
      compared: compared,
      observation: observation,
      python: python,
      sdkReviewRequest: sdkReviewRequest,
      sdkReviewObservation: sdkReviewObservation,
      runId: d['run_id'] as String,
      includeCapturedSupport: d['version'] == 2,
    );
    _require(result.requestJson == raw);
    return result;
  }
  bool matches(ImportedLinkedDartDiagnosticsRequest other) =>
      requestJson == other.requestJson;
}

enum ImportedLinkedDartDiagnosticsStatus {
  clean,
  issues,
  incomplete,
  unavailable,
  stopped,
}

final class ImportedLinkedDartDiagnostic {
  ImportedLinkedDartDiagnostic._(Map<String, dynamic> d)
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
final class ImportedLinkedDartDiagnosticsObservation {
  ImportedLinkedDartDiagnosticsObservation._(
    this.request,
    this.status,
    this.reason,
    this.protocolVersion,
    List<ImportedLinkedDartDiagnostic> rows,
    this.recordedAt,
    this.recordJson,
  ) : diagnostics = List.unmodifiable(rows);
  static const responseLimit = _responseLimit;
  static const refusalReasons = _reasons;
  final ImportedLinkedDartDiagnosticsRequest request;
  final ImportedLinkedDartDiagnosticsStatus status;
  final String? reason, protocolVersion;
  final List<ImportedLinkedDartDiagnostic> diagnostics;
  final DateTime recordedAt;
  final String recordJson;
  String get requestDigest => request.digest;
  bool get completed => [
    ImportedLinkedDartDiagnosticsStatus.clean,
    ImportedLinkedDartDiagnosticsStatus.issues,
    ImportedLinkedDartDiagnosticsStatus.incomplete,
  ].contains(status);
  bool get sourceVerified => false;
  bool get verifiesProject => false;
  bool get authorizesRead => false;
  bool get authorizesExecution => false;
  bool get authorizesProjectExecution => false;
  bool get authorizesMutation => false;
  bool get cleanupUncertain => reason == 'cleanup_uncertain';
  factory ImportedLinkedDartDiagnosticsObservation.fromJson(
    String raw, {
    required ImportedLinkedDartDiagnosticsRequest request,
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
      ImportedLinkedDartDiagnosticsStatus.values.any(
        (s) => s.name == d['status'],
      ),
    );
    final status = ImportedLinkedDartDiagnosticsStatus.values.singleWhere(
      (s) => s.name == d['status'],
    );
    _require(
      d['diagnostics'] is List && (d['diagnostics'] as List).length <= 100,
    );
    final rows = <ImportedLinkedDartDiagnostic>[];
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
      final units = request.replacement.length;
      _require(
        _integer(row['offset'], 0, units) &&
            _integer(row['length'], 0, units) &&
            (row['offset'] as int) + (row['length'] as int) <= units &&
            _integer(row['line'], 1, units + 1) &&
            _integer(row['column'], 1, units + 1),
      );
      rows.add(ImportedLinkedDartDiagnostic._(row));
    }
    final completed = [
      ImportedLinkedDartDiagnosticsStatus.clean,
      ImportedLinkedDartDiagnosticsStatus.issues,
      ImportedLinkedDartDiagnosticsStatus.incomplete,
    ].contains(status);
    if (completed) {
      _require(d['reason'] == null && d['protocol_version'] == '1.40.1');
      _require(
        (status == ImportedLinkedDartDiagnosticsStatus.clean) == rows.isEmpty,
      );
      _require(
        (status == ImportedLinkedDartDiagnosticsStatus.incomplete) ==
            rows.any((r) => r.code.startsWith('uri_')),
      );
    } else {
      _require(rows.isEmpty && d['protocol_version'] == null);
      _require(
        status == ImportedLinkedDartDiagnosticsStatus.stopped
            ? d['reason'] == 'stopped'
            : _reasons.contains(d['reason']) && d['reason'] != 'stopped',
      );
    }
    return ImportedLinkedDartDiagnosticsObservation._(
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
