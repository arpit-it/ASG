// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'imported_commit_copy_request.dart';
import 'imported_dart_diagnostics.dart' show ImportedDartSdkIdentity;
import 'imported_joint_commit_copy_record.dart';
import 'imported_joint_commit_edit_record.dart';
import 'imported_joint_commit_edit_comparison_request.dart';
import 'imported_joint_commit_edit_comparison_observation.dart';
import 'structured_proposal_json.dart';

const _profile = 'explicit-joint-isolated-sdk-review-v1';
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
  if (!valid) throw const FormatException('Invalid joint SDK review data.');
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

void _sdkRoot(String root, ImportedJointCommitEditComparisonRequest c) {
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

ImportedJointCommitEditComparisonRequest _current({
  required ImportedJointCommitCopyRecord copyHistory,
  required ImportedJointCommitEditRecord editHistory,
  required ImportedJointCommitEditComparisonRequest compared,
  required ImportedJointCommitEditComparisonObservation observation,
  required String python,
}) {
  final current = ImportedJointCommitEditComparisonRequest.create(
    copyHistory: copyHistory,
    editHistory: editHistory,
    selectedAttemptId: compared.editAttemptId,
    python: python,
    comparisonId: compared.comparisonId,
  );
  _require(current.matches(compared));
  final checked = ImportedJointCommitEditComparisonObservation.fromJson(
    observation.recordJson,
    request: current,
  );
  _require(checked.status == ImportedJointCommitEditComparisonStatus.matching);
  return current;
}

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
      for (final key in const [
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
        key: (jsonDecode(c.requestJson) as Map<String, dynamic>)[key] as String,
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
final class ImportedJointDartSdkReviewRequest {
  ImportedJointDartSdkReviewRequest._(
    this.comparison,
    this.comparisonObservation,
    this.sdkRoot,
    this.reviewId,
    this.requestJson,
  ) : digest = _hash(requestJson);
  static const profile = _profile,
      byteLimit = _requestLimit,
      responseLimit = _responseLimit;
  final ImportedJointCommitEditComparisonRequest comparison;
  final ImportedJointCommitEditComparisonObservation comparisonObservation;
  final String sdkRoot, reviewId, requestJson, digest;
  String get comparisonReceiptDigest => _hash(comparisonObservation.recordJson);
  String get root => comparison.root;
  String get python => comparison.python;
  List<String> get protectedRoots => [...comparison.protectedRoots, sdkRoot];
  String get originalDestination => comparison.originalDestination;
  String get proposedDestination => comparison.proposedDestination;
  String get originalCopy => comparison.originalCopy;
  String get proposedCopy => comparison.proposedCopy;

  bool get sourceVerified => false;
  bool get authorizesRead => false;
  bool get authorizesExecution => false;
  bool get authorizesMutation => false;
  bool get verifiesProject => false;
  Map<String, Object> get responseBinding => Map.unmodifiable({
    'version': 1,
    'scope': 'imported-joint-dart-sdk-review',
    'review_profile': profile,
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
  factory ImportedJointDartSdkReviewRequest.create({
    required ImportedJointCommitCopyRecord copyHistory,
    required ImportedJointCommitEditRecord editHistory,
    required ImportedJointCommitEditComparisonRequest compared,
    required ImportedJointCommitEditComparisonObservation observation,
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
    final checked = ImportedJointCommitEditComparisonObservation.fromJson(
      observation.recordJson,
      request: c,
    );
    final raw = jsonEncode({
      'version': 1,
      'scope': 'imported-joint-dart-sdk-review-request',
      'review_profile': profile,
      'comparison_request': c.requestJson,
      'comparison_receipt_sha256': _hash(checked.recordJson),
      'sdk_root': sdkRoot,
      'review_id': reviewId,
      'source_verified': false,
      'mutation_authorized': false,
      'execution_authorized': false,
    });
    final result = ImportedJointDartSdkReviewRequest._(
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
  factory ImportedJointDartSdkReviewRequest.restore(
    String raw, {
    required ImportedJointCommitCopyRecord copyHistory,
    required ImportedJointCommitEditRecord editHistory,
    required ImportedJointCommitEditComparisonRequest compared,
    required ImportedJointCommitEditComparisonObservation observation,
    required String python,
  }) {
    final d = _decode(raw, byteLimit);
    _require(d['sdk_root'] is String && d['review_id'] is String);
    final rebuilt = ImportedJointDartSdkReviewRequest.create(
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
  bool matches(ImportedJointDartSdkReviewRequest other) =>
      requestJson == other.requestJson;
}

enum ImportedJointDartSdkReviewStatus { reviewed, refused }

/// Dated supplied review evidence. SDK hashes identify bytes, not trusted tools.
final class ImportedJointDartSdkReviewObservation {
  ImportedJointDartSdkReviewObservation._(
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
  final ImportedJointDartSdkReviewRequest request;
  final ImportedJointDartSdkReviewStatus status;
  final String? reason;
  final ImportedDartSdkIdentity? sdk;
  final int? descriptorPeak, readBytes, metadataBytes;
  final DateTime recordedAt;
  final String recordJson;
  String get requestDigest => request.digest;
  bool get reviewed => status == ImportedJointDartSdkReviewStatus.reviewed;
  bool get cleanupUncertain => reason == 'cleanup_uncertain';
  bool get sourceVerified => false;
  bool get verifiesProject => false;
  bool get authorizesRead => false;
  bool get authorizesExecution => false;
  bool get authorizesMutation => false;
  factory ImportedJointDartSdkReviewObservation.fromJson(
    String raw, {
    required ImportedJointDartSdkReviewRequest request,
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
    return ImportedJointDartSdkReviewObservation._(
      request,
      reviewed
          ? ImportedJointDartSdkReviewStatus.reviewed
          : ImportedJointDartSdkReviewStatus.refused,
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
