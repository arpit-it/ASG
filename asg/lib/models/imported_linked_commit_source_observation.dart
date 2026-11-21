// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_commit_source_observation.dart';
import 'imported_head_index_observation.dart';
import 'imported_linked_commit_source_intent.dart';
import 'imported_object_acquisition.dart';
import 'structured_proposal_json.dart';

enum ImportedLinkedCommitSourceStatus { observed, refused, stopped }

/// Supplied complete manifest metadata; decoding does not prove a native read.
final class ImportedLinkedCommitManifestEntry {
  const ImportedLinkedCommitManifestEntry._(this.path, this.mode, this.gitBlob);
  final String path, mode, gitBlob;
}

/// Strictly joined supplied source facts, never current Git or read authority.
final class ImportedLinkedCommitSourceObservation {
  ImportedLinkedCommitSourceObservation._(
    this.status,
    this.reason,
    this.recordJson,
    this.source,
    this.acquisition,
    this.directoryCount,
    List<ImportedLinkedCommitManifestEntry> manifest,
  ) : manifest = List.unmodifiable(manifest);

  final ImportedLinkedCommitSourceStatus status;
  final String? reason;
  final String recordJson;
  final ImportedCommitSourceObservation? source;
  final ImportedObjectAcquisition? acquisition;
  final int? directoryCount;
  final List<ImportedLinkedCommitManifestEntry> manifest;
  bool get observed => status == ImportedLinkedCommitSourceStatus.observed;
  bool get sourceVerified => false;
  bool get gitStateVerified => false;
  bool get repositoryAuthenticated => false;
  bool get authorizesMutation => false;
  bool get authorizesCommit => false;
  static const responseByteLimit = 128 * 1024;
  static const _keys = {
    'version',
    'scope',
    'source_profile',
    'request_sha256',
    'read_id',
    'root',
    'metadata_root',
    'common_root',
    'status',
    'reason',
    'recorded_at',
    'commit',
    'tree',
    'index_sha256',
    'index_byte_length',
    'layout_acquisition',
    'manifest_sha256',
    'manifest_files',
    'manifest_directories',
    'manifest',
    'files',
    'object_acquisition',
    'object_count',
    'object_bytes',
    'source_verified',
    'git_state_verified',
    'repository_authenticated',
    'working_tree',
    'conflict',
    'mutation_authorized',
    'commit_authorized',
  };
  static const _reasons = {
    'unsupported_host',
    'unsupported_layout',
    'unsupported_configuration',
    'changed',
    'stopped',
    'deadline',
    'object_limit',
    'object_unavailable',
    'cleanup_uncertain',
    'tree_limit',
    'missing_selection',
    'sources_limit',
    'response_limit',
    'invalid_object',
    'invalid_request',
    'unavailable',
  };

  // Stable stored identity across semantically equivalent JSON object orders.
  static String _record(Map<String, dynamic> data) {
    Object? ordered(Object? value) {
      if (value is Map<String, dynamic>) {
        final keys = value.keys.toList()..sort();
        return {for (final key in keys) key: ordered(value[key])};
      }
      if (value is List) return [for (final item in value) ordered(item)];
      return value;
    }

    return jsonEncode(ordered(data));
  }

  factory ImportedLinkedCommitSourceObservation.fromJson(
    String raw, {
    required ImportedLinkedCommitSourceIntent request,
  }) {
    try {
      if (raw.length > responseByteLimit ||
          utf8.encode(raw).length > responseByteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final d = jsonDecode(raw);
      if (d is! Map<String, dynamic> ||
          d.length != _keys.length ||
          !d.keys.toSet().containsAll(_keys) ||
          d['version'] is! int ||
          d['version'] != 1 ||
          d['scope'] != 'imported-linked-commit-source-observation' ||
          d['source_profile'] != ImportedLinkedCommitSourceIntent.profile ||
          d['request_sha256'] != request.digest ||
          d['read_id'] != request.readId ||
          d['root'] != request.roots.root ||
          d['metadata_root'] != request.roots.metadataRoot ||
          d['common_root'] != request.commonRoot ||
          d['working_tree'] != 'unknown' ||
          d['conflict'] != 'unknown' ||
          ![
            'source_verified',
            'git_state_verified',
            'repository_authenticated',
            'mutation_authorized',
            'commit_authorized',
          ].every((k) => d[k] == false) ||
          d['recorded_at'] is! String ||
          DateTime.parse(d['recorded_at']).toUtc().toIso8601String() !=
              d['recorded_at'] ||
          d['manifest'] is! List ||
          d['files'] is! List ||
          d['object_count'] is! int ||
          d['object_bytes'] is! int) {
        throw const FormatException();
      }
      final status = ImportedLinkedCommitSourceStatus.values.singleWhere(
        (s) => s.name == d['status'],
      );
      if (status != ImportedLinkedCommitSourceStatus.observed) {
        if (!_reasons.contains(d['reason']) ||
            ((status == ImportedLinkedCommitSourceStatus.stopped) !=
                (d['reason'] == 'stopped')) ||
            (d['manifest'] as List).isNotEmpty ||
            (d['files'] as List).isNotEmpty ||
            d['object_count'] != 0 ||
            d['object_bytes'] != 0 ||
            ![
              'commit',
              'tree',
              'index_sha256',
              'index_byte_length',
              'layout_acquisition',
              'manifest_sha256',
              'manifest_files',
              'manifest_directories',
              'object_acquisition',
            ].every((k) => d[k] == null)) {
          throw const FormatException();
        }
        return ImportedLinkedCommitSourceObservation._(
          status,
          d['reason'] as String,
          _record(d),
          null,
          null,
          null,
          [],
        );
      }
      if (d['reason'] != null ||
          d['commit'] != request.commit ||
          d['index_sha256'] != request.indexHash ||
          d['index_byte_length'] is! int ||
          d['index_byte_length'] != request.indexByteLength ||
          d['manifest_files'] is! int ||
          d['manifest_directories'] is! int ||
          d['manifest_directories'] < 1 ||
          d['manifest_directories'] > 128) {
        throw const FormatException();
      }
      final proof = ImportedLinkedHeadIndexAcquisition.decode(
        d['layout_acquisition'],
        request.headRequest,
      );
      if (proof.commondirHash != request.acquisition.commondirHash ||
          proof.commondirByteLength !=
              request.acquisition.commondirByteLength) {
        throw const FormatException();
      }
      final rawManifest = d['manifest'] as List;
      if (rawManifest.length != d['manifest_files'] ||
          rawManifest.isEmpty ||
          rawManifest.length > 2048) {
        throw const FormatException();
      }
      final manifest = <ImportedLinkedCommitManifestEntry>[];
      final canonical = <Map<String, String>>[];
      final lookup = <String, ImportedLinkedCommitManifestEntry>{};
      final spellings = <String, String>{}, directories = <String>{};
      final component = RegExp(r'^[A-Za-z0-9_. @-]{1,100}$');
      String? previous;
      for (final item in rawManifest) {
        if (item is! Map<String, dynamic> ||
            item.length != 3 ||
            !item.keys.toSet().containsAll({'path', 'mode', 'git_blob'}) ||
            item['path'] is! String ||
            item['mode'] is! String ||
            item['git_blob'] is! String ||
            !ImportedCommitReadRequest.validCommit(item['git_blob']) ||
            !['100644', '100755'].contains(item['mode'])) {
          throw const FormatException();
        }
        final name = item['path'] as String, parts = name.split('/');
        if (name.length > 512 ||
            parts.length > 16 ||
            (previous != null && previous.compareTo(name) >= 0) ||
            parts.any(
              (p) =>
                  !component.hasMatch(p) ||
                  ['.', '..', '.git'].contains(p.toLowerCase()),
            )) {
          throw const FormatException();
        }
        for (var i = 1; i <= parts.length; i++) {
          final prefix = parts.take(i).join('/'), folded = prefix.toLowerCase();
          if (spellings.containsKey(folded) && spellings[folded] != prefix) {
            throw const FormatException();
          }
          spellings[folded] = prefix;
          if (i < parts.length) directories.add(prefix);
        }
        previous = name;
        final entry = ImportedLinkedCommitManifestEntry._(
          name,
          item['mode'] as String,
          item['git_blob'] as String,
        );
        manifest.add(entry);
        lookup[name] = entry;
        // Matches the helper's ASCII json.dumps(sort_keys=True) manifest hash.
        canonical.add({
          'git_blob': entry.gitBlob,
          'mode': entry.mode,
          'path': entry.path,
        });
      }
      if (directories.any(lookup.containsKey) ||
          d['manifest_directories'] < directories.length + 1 ||
          d['manifest_sha256'] !=
              sha256.convert(utf8.encode(jsonEncode(canonical))).toString()) {
        throw const FormatException();
      }
      final source = ImportedCommitSourceObservation.fromJson(
        jsonEncode({
          'version': 1,
          'scope': 'imported-commit-source',
          'status': 'observed',
          'reason': null,
          'root': request.roots.root,
          'commit': request.commit,
          'selected_paths': request.selectedPaths,
          'tree': d['tree'],
          'manifest_sha256': d['manifest_sha256'],
          'manifest_files': d['manifest_files'],
          'source_verified': false,
          'working_tree': 'unknown',
          'conflict': 'unknown',
          'files': d['files'],
        }),
      );
      for (final file in source.files) {
        final entry = lookup[file.source.path];
        if (entry == null ||
            entry.gitBlob != file.gitBlob ||
            entry.mode != file.mode) {
          throw const FormatException();
        }
      }
      final acquisition = ImportedObjectAcquisition.fromMap(
        d['object_acquisition'],
      );
      final selectedLengths = <String, int>{
        for (final file in source.files) file.gitBlob: file.source.byteLength,
      };
      final selectedBytes = selectedLengths.values.fold<int>(
        0,
        (a, b) => a + b,
      );
      final maximumPathDepth = manifest
          .map((entry) => entry.path.split('/').length)
          .reduce((a, b) => a > b ? a : b);
      if (!acquisition.matchesTotals(
            count: d['object_count'],
            bytes: d['object_bytes'],
          ) ||
          acquisition.expandedBytes < selectedBytes ||
          acquisition.objectCount <
              1 + maximumPathDepth + selectedLengths.length) {
        throw const FormatException();
      }
      return ImportedLinkedCommitSourceObservation._(
        status,
        null,
        _record(d),
        source,
        acquisition,
        d['manifest_directories'] as int,
        manifest,
      );
    } catch (_) {
      throw const FormatException('Invalid linked commit-source observation.');
    }
  }
}
