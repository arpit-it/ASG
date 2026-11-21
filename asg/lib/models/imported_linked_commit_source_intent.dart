// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_commit_source_observation.dart';
import 'imported_head_index_observation.dart';
import 'imported_index_observation.dart';
import 'imported_linked_index_intent.dart';
import 'structured_proposal_json.dart';

/// Frozen explicit immutable-source inputs, without IO or source availability.
/// Dated HEAD context never replaces the separately supplied commit identity.
final class ImportedLinkedCommitSourceIntent {
  ImportedLinkedCommitSourceIntent._(
    this.headRequest,
    this.headObservation,
    this.commitRequest,
    this.roots,
    this.acquisition,
    this.readId,
  ) : headObservationDigest = sha256
          .convert(utf8.encode(headObservation.recordJson))
          .toString();

  static const profile = 'explicit-linked-immutable-commit-source-v1';
  static const requestByteLimit = 64 * 1024;
  final ImportedHeadIndexRequest headRequest;
  final ImportedHeadIndexObservation headObservation;
  final ImportedCommitReadRequest commitRequest;
  final ImportedLinkedIndexIntent roots;
  final ImportedLinkedHeadIndexAcquisition acquisition;
  final String readId, headObservationDigest;
  String get headRequestDigest => headRequest.digest;
  String get commonRoot => headRequest.commonRoot!;
  String get commit => commitRequest.commit;
  List<String> get selectedPaths => commitRequest.selectedPaths;
  String get indexHash => headRequest.indexHash;
  int get indexByteLength => headRequest.indexByteLength;
  bool get sourceBytesVerified => false;
  bool get manifestVerified => false;
  bool get repositoryAuthenticated => false;
  bool get gitStateVerified => false;
  bool get authorizesMutation => false;
  bool get authorizesCommit => false;

  /// Canonical data-only request. A digest binds intent, not physical currentness
  /// or permission to read. Native acquisition must recheck every root/proof.
  String get requestJson => jsonEncode(_requestData);
  String get digest => sha256.convert(utf8.encode(requestJson)).toString();

  Map<String, Object?> get _requestData => {
    'version': 1,
    'scope': 'imported-linked-commit-source-read-request',
    'source_profile': profile,
    'root': roots.root,
    'metadata_root': roots.metadataRoot,
    'common_root': commonRoot,
    'python': roots.python,
    'read_id': readId,
    'head_request_sha256': headRequestDigest,
    'head_observation_sha256': headObservationDigest,
    'index_sha256': indexHash,
    'index_byte_length': indexByteLength,
    'layout_acquisition': {
      'gitfile_sha256': acquisition.layout.gitfileHash,
      'gitfile_byte_length': acquisition.layout.gitfileByteLength,
      'backlink_sha256': acquisition.layout.backlinkHash,
      'backlink_byte_length': acquisition.layout.backlinkByteLength,
      'commondir_sha256': acquisition.commondirHash,
      'commondir_byte_length': acquisition.commondirByteLength,
    },
    'commit': commit,
    'selected_paths': selectedPaths,
  };

  /// Restores only against separately supplied typed parents. Untrusted labels
  /// cannot replace those parents, and JSON key order does not affect identity.
  factory ImportedLinkedCommitSourceIntent.restore(
    String raw, {
    required ImportedHeadIndexRequest headRequest,
    required ImportedHeadIndexObservation headObservation,
  }) {
    try {
      if (raw.length > requestByteLimit ||
          utf8.encode(raw).length > requestByteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          data['commit'] is! String ||
          data['read_id'] is! String ||
          data['selected_paths'] is! List) {
        throw const FormatException();
      }
      final paths = data['selected_paths'] as List;
      if (paths.any((p) => p is! String)) throw const FormatException();
      final result = ImportedLinkedCommitSourceIntent(
        headRequest: headRequest,
        headObservation: headObservation,
        commit: data['commit'] as String,
        paths: paths.cast<String>(),
        readId: data['read_id'] as String,
      );
      if (!_sameRequest(result._requestData, data)) {
        throw const FormatException();
      }
      return result;
    } catch (_) {
      throw const FormatException('Invalid linked commit-source request.');
    }
  }

  static bool _sameRequest(Object? expected, Object? actual) {
    if (expected is Map<String, Object?>) {
      return actual is Map<String, dynamic> &&
          actual.length == expected.length &&
          expected.entries.every(
            (entry) =>
                actual.containsKey(entry.key) &&
                _sameRequest(entry.value, actual[entry.key]),
          );
    }
    if (expected is List) {
      return actual is List &&
          expected.length == actual.length &&
          List.generate(
            expected.length,
            (i) => i,
          ).every((i) => _sameRequest(expected[i], actual[i]));
    }
    if (expected is int && actual is! int) return false;
    return expected == actual;
  }

  factory ImportedLinkedCommitSourceIntent({
    required ImportedHeadIndexRequest headRequest,
    required ImportedHeadIndexObservation headObservation,
    required String commit,
    required List<String> paths,
    required String readId,
  }) {
    final request = ImportedHeadIndexRequest.restore(headRequest.requestJson);
    final observation = ImportedHeadIndexObservation.fromJson(
      headObservation.recordJson,
      request: request,
    );
    final roots = request.linkedRoots;
    final acquisition = observation.linkedAcquisition;
    if (roots == null ||
        request.directDirectory ||
        observation.directDirectory ||
        !observation.observed ||
        acquisition == null ||
        request.commonRoot == null ||
        observation.indexHash != request.indexHash) {
      throw const FormatException(
        'A matching observed linked HEAD context is required.',
      );
    }
    // Copy and validate the explicit selection; do not infer it from HEAD files.
    final sorted = List<String>.of(paths)..sort();
    final selected = ImportedCommitReadRequest(
      root: request.root,
      python: request.python,
      commit: commit,
      selectedPaths: sorted,
    );
    ImportedIndexReadRequest.linked(intent: roots, readId: readId);
    return ImportedLinkedCommitSourceIntent._(
      request,
      observation,
      selected,
      roots,
      acquisition,
      readId,
    );
  }
}
