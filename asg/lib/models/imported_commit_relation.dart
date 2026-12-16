// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_head_index_observation.dart';
import 'public_git_ref_local_source_selection.dart';
import 'structured_proposal_json.dart';

bool _reference(Object? value) {
  if (value is! String ||
      !value.startsWith('refs/heads/') ||
      value.length > 256 ||
      value.contains('..') ||
      value.contains('@{') ||
      value.codeUnits.any(
        (c) =>
            c <= 32 || c >= 127 || r'~^:?*[]\'.contains(String.fromCharCode(c)),
      )) {
    return false;
  }
  final parts = value.split('/');
  return parts.length <= 16 &&
      parts.every(
        (p) =>
            p.isNotEmpty &&
            !p.startsWith('.') &&
            !p.endsWith('.') &&
            !p.endsWith('.lock'),
      );
}

String _hash(String value) => sha256.convert(utf8.encode(value)).toString();
bool _oid(Object? value) =>
    value is String &&
    RegExp(r'^[a-f0-9]{40}$').hasMatch(value) &&
    value != '0' * 40;

/// A separate explicit read intent. Existing object-read consent is not reused.
final class ImportedCommitRelationRequest {
  ImportedCommitRelationRequest._(
    this.head,
    this.headObservationDigest,
    this.publicSelectionDigest,
    this.publicOid,
    this.headOid,
    this.headForm,
    this.declaredRef,
    this.commondirHash,
    this.commondirByteLength,
  );
  factory ImportedCommitRelationRequest.create({
    required ImportedHeadIndexRequest head,
    required ImportedHeadIndexObservation observation,
    required PublicGitRefLocalSourceSelection publicSelection,
  }) {
    if (!observation.observed ||
        observation.requestDigest != head.digest ||
        !_oid(observation.headOid) ||
        publicSelection.workspaceId != 'imported-${_hash(head.root)}') {
      throw const FormatException('Review matching declared HEAD evidence.');
    }
    return ImportedCommitRelationRequest._(
      head,
      _hash(observation.recordJson),
      publicSelection.digest,
      publicSelection.commit,
      observation.headOid!,
      observation.headForm!,
      observation.declaredRef,
      observation.linkedAcquisition?.commondirHash,
      observation.linkedAcquisition?.commondirByteLength,
    );
  }
  factory ImportedCommitRelationRequest.restore(String raw) {
    if (utf8.encode(raw).length > 32768) throw const FormatException();
    rejectDuplicateJsonMembers(raw);
    final d = jsonDecode(raw);
    const keys = {
      'version',
      'scope',
      'head_request',
      'head_observation_sha256',
      'public_selection_sha256',
      'public_oid',
      'head_oid',
      'head_form',
      'declared_ref',
      'commondir_sha256',
      'commondir_byte_length',
    };
    if (d is! Map<String, dynamic> ||
        d.keys.toSet().difference(keys).isNotEmpty ||
        d.length != keys.length ||
        d['version'] is! int ||
        d['version'] != 1 ||
        d['scope'] != 'imported-commit-relation-request' ||
        d['head_request'] is! String ||
        !_oid(d['public_oid']) ||
        !_oid(d['head_oid']) ||
        !{'symbolic', 'direct_oid'}.contains(d['head_form']) ||
        (d['head_form'] == 'direct_oid' && d['declared_ref'] != null) ||
        (d['head_form'] == 'symbolic' && !_reference(d['declared_ref']))) {
      throw const FormatException();
    }
    for (final key in ['head_observation_sha256', 'public_selection_sha256']) {
      if (d[key] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(d[key] as String)) {
        throw const FormatException();
      }
    }
    final head = ImportedHeadIndexRequest.restore(d['head_request'] as String);
    final size = d['commondir_byte_length'];
    if (head.directDirectory
        ? (size != null || d['commondir_sha256'] != null)
        : (size is! int ||
              ![5, 6].contains(size) ||
              d['commondir_sha256'] !=
                  _hash(size == 6 ? '../..\n' : '../..'))) {
      throw const FormatException();
    }
    return ImportedCommitRelationRequest._(
      head,
      d['head_observation_sha256'] as String,
      d['public_selection_sha256'] as String,
      d['public_oid'] as String,
      d['head_oid'] as String,
      d['head_form'] as String,
      d['declared_ref'] as String?,
      d['commondir_sha256'] as String?,
      d['commondir_byte_length'] as int?,
    );
  }
  final ImportedHeadIndexRequest head;
  final String headObservationDigest,
      publicSelectionDigest,
      publicOid,
      headOid,
      headForm;
  final String? declaredRef, commondirHash;
  final int? commondirByteLength;
  String get root => head.root;
  String get python => head.python;
  bool get directDirectory => head.directDirectory;
  String get requestJson => jsonEncode({
    'version': 1,
    'scope': 'imported-commit-relation-request',
    'head_request': head.requestJson,
    'head_observation_sha256': headObservationDigest,
    'public_selection_sha256': publicSelectionDigest,
    'public_oid': publicOid,
    'head_oid': headOid,
    'head_form': headForm,
    'declared_ref': declaredRef,
    'commondir_sha256': commondirHash,
    'commondir_byte_length': commondirByteLength,
  });
  String get digest => _hash(requestJson);
  bool matches(ImportedCommitRelationRequest other) =>
      requestJson == other.requestJson;
}

/// Dated object relationship only; not current remote state or Git status.
final class ImportedCommitRelationObservation {
  ImportedCommitRelationObservation._(
    this.recordJson,
    this.relationship,
    this.commonOid,
    this.localDistance,
    this.historicalDistance,
    this.commitCount,
    this.recordedAt,
    this.reason,
    this.requestDigest,
    this.observed,
  );
  static const responseLimit = 65536;
  factory ImportedCommitRelationObservation.fromJson(
    String raw, {
    required ImportedCommitRelationRequest request,
  }) {
    if (utf8.encode(raw).length > responseLimit) throw const FormatException();
    rejectDuplicateJsonMembers(raw);
    final d = jsonDecode(raw);
    const keys = {
      'version',
      'scope',
      'request_sha256',
      'status',
      'reason',
      'relationship',
      'common_oid',
      'local_distance',
      'historical_distance',
      'commit_count',
      'recorded_at',
      'repository_authenticated',
      'mutation_authorized',
      'ahead_behind',
    };
    if (d is! Map<String, dynamic> ||
        d.length != keys.length ||
        !d.keys.toSet().containsAll(keys) ||
        d['version'] is! int ||
        d['version'] != 1 ||
        d['scope'] != 'imported-commit-relation-observation' ||
        d['request_sha256'] != request.digest ||
        d['repository_authenticated'] != false ||
        d['mutation_authorized'] != false ||
        d['ahead_behind'] != 'unknown' ||
        !{'observed', 'unknown'}.contains(d['status']) ||
        d['recorded_at'] is! String ||
        d['commit_count'] is! int ||
        (d['commit_count'] as int) < 0 ||
        (d['commit_count'] as int) > 32) {
      throw const FormatException();
    }
    final observed = d['status'] == 'observed';
    final kind = d['relationship'];
    if (!observed) {
      if (kind != 'unknown' ||
          d['common_oid'] != null ||
          d['local_distance'] != null ||
          d['historical_distance'] != null ||
          d['commit_count'] != 0 ||
          !{
            'unavailable',
            'changed',
            'bounds',
            'nonlinear_history',
            'invalid_object',
            'missing_loose_object',
            'unsupported_layout',
            'stopped',
          }.contains(d['reason'])) {
        throw const FormatException();
      }
    } else {
      if (d['reason'] != null ||
          !{
            'same_tip',
            'local_descendant',
            'historical_descendant',
            'linear_fork',
            'separate_complete_chains',
          }.contains(kind) ||
          d['commit_count'] == 0 ||
          (request.headOid == request.publicOid && kind != 'same_tip')) {
        throw const FormatException();
      }
      if (kind == 'separate_complete_chains') {
        if ((d['commit_count'] as int) < 2 ||
            d['common_oid'] != null ||
            d['local_distance'] != null ||
            d['historical_distance'] != null) {
          throw const FormatException();
        }
      } else {
        final a = d['local_distance'], b = d['historical_distance'];
        if (!_oid(d['common_oid']) ||
            a is! int ||
            b is! int ||
            a < 0 ||
            b < 0 ||
            a + b + 1 > (d['commit_count'] as int) ||
            (kind == 'same_tip' &&
                (a != 0 ||
                    b != 0 ||
                    request.headOid != request.publicOid ||
                    d['commit_count'] != 1)) ||
            (kind == 'local_descendant' && (a == 0 || b != 0)) ||
            (kind == 'historical_descendant' && (a != 0 || b == 0)) ||
            (kind == 'linear_fork' && (a == 0 || b == 0)) ||
            (a > 0 && d['common_oid'] == request.headOid) ||
            (b > 0 && d['common_oid'] == request.publicOid) ||
            (a == 0 && d['common_oid'] != request.headOid) ||
            (b == 0 && d['common_oid'] != request.publicOid)) {
          throw const FormatException();
        }
      }
    }
    final time = DateTime.tryParse(d['recorded_at'] as String);
    if (time == null || !time.isUtc) throw const FormatException();
    return ImportedCommitRelationObservation._(
      raw,
      kind as String,
      d['common_oid'] as String?,
      d['local_distance'] as int?,
      d['historical_distance'] as int?,
      d['commit_count'] as int,
      time,
      d['reason'] as String?,
      request.digest,
      observed,
    );
  }
  final String recordJson, relationship, requestDigest;
  final String? commonOid, reason;
  final int? localDistance, historicalDistance;
  final int commitCount;
  final DateTime recordedAt;
  final bool observed;
}
