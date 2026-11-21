// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_index_observation.dart';
import 'imported_linked_index_intent.dart';
import 'imported_linked_workspace_inventory_intent.dart';
import 'structured_proposal_json.dart';

const _linkedRequestKeys = {
  'layout_profile',
  'metadata_root',
  'layout_acquisition',
};
const _linkedObservationKeys = {..._linkedRequestKeys, 'common_objects'};
Map<String, Object> _proof(ImportedLinkedIndexAcquisition proof) => {
  'gitfile_sha256': proof.gitfileHash,
  'gitfile_byte_length': proof.gitfileByteLength,
  'backlink_sha256': proof.backlinkHash,
  'backlink_byte_length': proof.backlinkByteLength,
};

/// Reviewed literal directory scope; this does not interpret Git ignore rules.
/// Filesystem spelling, links and directory identity still require native checks.
final class ImportedWorkspaceInventoryScope {
  ImportedWorkspaceInventoryScope._(List<String> paths)
    : paths = List.unmodifiable(paths);

  static const maximumScopes = 4, maximumPathBytes = 1024, maximumDepth = 8;
  final List<String> paths;

  factory ImportedWorkspaceInventoryScope(List<String> selected) {
    // Snapshot before validation: a caller cannot later widen a reviewed scope.
    final paths = List<String>.of(selected);
    if (paths.isEmpty || paths.length > maximumScopes) {
      throw const FormatException('Review one to four directory scopes.');
    }
    paths.sort();
    if (paths.length == 1 && paths.single == '.') {
      return ImportedWorkspaceInventoryScope._(paths);
    }
    final names = <String>{};
    for (final path in paths) {
      final parts = path.split('/');
      if (utf8.encode(path).length > maximumPathBytes ||
          parts.length > maximumDepth ||
          parts.any(
            (part) =>
                part.isEmpty ||
                part == '.' ||
                part == '..' ||
                part.toLowerCase() == '.git' ||
                !RegExp(r'^[A-Za-z0-9_. @+()\-]+$').hasMatch(part),
          ) ||
          !names.add(path.toLowerCase())) {
        throw const FormatException('Unsupported or repeated directory scope.');
      }
    }
    for (final path in paths) {
      if (paths.any(
        (parent) =>
            path != parent &&
            path.toLowerCase().startsWith('${parent.toLowerCase()}/'),
      )) {
        throw const FormatException('Directory scopes must not overlap.');
      }
    }
    return ImportedWorkspaceInventoryScope._(paths);
  }

  /// Component boundaries avoid treating `library` as covered by `lib`.
  bool contains(String path) =>
      paths.singleOrNull == '.' ||
      paths.any((scope) => path == scope || path.startsWith('$scope/'));
}

/// A new read intent, bound to one current index observation and exact scopes.
final class ImportedWorkspaceInventoryRequest {
  ImportedWorkspaceInventoryRequest._(
    Map<String, dynamic> data,
    this.selection,
    this.roots,
    this.acquisition,
  ) : root = data['root'] as String,
      python = data['python'] as String,
      inventoryId = data['inventory_id'] as String,
      indexRequestDigest = data['index_request_sha256'] as String,
      indexObservationDigest = data['index_observation_sha256'] as String,
      indexHash = data['index_sha256'] as String,
      indexByteLength = data['index_byte_length'] as int,
      requestJson = jsonEncode(data) {
    digest = sha256.convert(utf8.encode(requestJson)).toString();
  }
  static const byteLimit = 16 * 1024;
  static const _keys = [
    'version',
    'scope',
    'root',
    'python',
    'inventory_id',
    'index_request_sha256',
    'index_observation_sha256',
    'index_sha256',
    'index_byte_length',
    'scope_paths',
  ];
  final String root, python, inventoryId, indexRequestDigest;
  final String indexObservationDigest, indexHash, requestJson;
  late final String digest;
  final int indexByteLength;
  final ImportedWorkspaceInventoryScope selection;
  final ImportedLinkedIndexIntent? roots;
  final ImportedLinkedIndexAcquisition? acquisition;
  bool get directDirectory => roots == null;
  List<String> get scopes => selection.paths;
  bool get authorizesCommit => false;
  bool get authorizesMutation => false;
  bool get gitStateVerified => false;

  factory ImportedWorkspaceInventoryRequest.create({
    required ImportedIndexReadRequest indexRequest,
    required ImportedIndexObservation indexObservation,
    required List<String> scopes,
    required String inventoryId,
  }) {
    final request = ImportedIndexReadRequest.restore(indexRequest.requestJson);
    final observation = ImportedIndexObservation.fromJson(
      indexObservation.recordJson,
      request: request,
    );
    if (!request.directDirectory ||
        !observation.directDirectory ||
        !observation.observed) {
      throw const FormatException('A matching observed index is required.');
    }
    final selection = ImportedWorkspaceInventoryScope(scopes);
    return ImportedWorkspaceInventoryRequest.restore(
      jsonEncode({
        'version': 1,
        'scope': 'imported-workspace-inventory-request',
        'root': request.root,
        'python': request.python,
        'inventory_id': inventoryId,
        'index_request_sha256': request.digest,
        'index_observation_sha256': sha256
            .convert(utf8.encode(observation.recordJson))
            .toString(),
        'index_sha256': observation.indexHash,
        'index_byte_length': observation.indexByteLength,
        'scope_paths': selection.paths,
      }),
    );
  }

  factory ImportedWorkspaceInventoryRequest.linked({
    required ImportedLinkedWorkspaceInventoryIntent intent,
  }) {
    final captured = ImportedLinkedWorkspaceInventoryIntent(
      indexRequest: intent.indexRequest,
      indexObservation: intent.indexObservation,
      scopes: intent.selectedScopes,
      inventoryId: intent.inventoryId,
    );
    return ImportedWorkspaceInventoryRequest.restore(
      jsonEncode({
        'version': 2,
        'scope': 'imported-workspace-inventory-request',
        'root': captured.roots.root,
        'python': captured.roots.python,
        'inventory_id': captured.inventoryId,
        'index_request_sha256': captured.indexRequestDigest,
        'index_observation_sha256': captured.indexObservationDigest,
        'index_sha256': captured.indexHash,
        'index_byte_length': captured.indexByteLength,
        'scope_paths': captured.selectedScopes,
        'layout_profile': ImportedLinkedWorkspaceInventoryIntent.profile,
        'metadata_root': captured.roots.metadataRoot,
        'layout_acquisition': _proof(captured.acquisition),
      }),
    );
  }

  factory ImportedWorkspaceInventoryRequest.restore(String raw) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      final linked = data is Map<String, dynamic> && data['version'] == 2;
      final keys = {..._keys, if (linked) ..._linkedRequestKeys};
      bool hash(Object? v) =>
          v is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(v);
      if (data is! Map<String, dynamic> ||
          data.length != keys.length ||
          !data.keys.toSet().containsAll(keys) ||
          data['version'] is! int ||
          data['version'] != (linked ? 2 : 1) ||
          data['scope'] != 'imported-workspace-inventory-request' ||
          data['root'] is! String ||
          data['python'] is! String ||
          data['inventory_id'] is! String ||
          ![
            'index_request_sha256',
            'index_observation_sha256',
            'index_sha256',
          ].every((k) => hash(data[k])) ||
          data['index_byte_length'] is! int ||
          data['index_byte_length'] < 32 ||
          data['index_byte_length'] > ImportedIndexObservation.indexLimit ||
          data['scope_paths'] is! List ||
          !(data['scope_paths'] as List).every((v) => v is String)) {
        throw const FormatException();
      }
      ImportedIndexReadRequest(
        root: data['root'],
        python: data['python'],
        readId: data['inventory_id'],
      );
      ImportedLinkedIndexIntent? roots;
      ImportedLinkedIndexAcquisition? acquisition;
      if (linked) {
        if (data['layout_profile'] !=
                ImportedLinkedWorkspaceInventoryIntent.profile ||
            data['metadata_root'] is! String) {
          throw const FormatException();
        }
        roots = ImportedLinkedIndexIntent(
          root: data['root'],
          metadataRoot: data['metadata_root'],
          python: data['python'],
        );
        acquisition = ImportedLinkedIndexAcquisition.decode(
          data['layout_acquisition'],
          roots,
        );
      }
      final paths = List<String>.from(data['scope_paths']);
      final selection = ImportedWorkspaceInventoryScope(paths);
      if (jsonEncode(paths) != jsonEncode(selection.paths)) {
        throw const FormatException();
      }
      return ImportedWorkspaceInventoryRequest._(
        {for (final key in keys) key: data[key]},
        selection,
        roots,
        acquisition,
      );
    } catch (_) {
      throw const FormatException(
        'Invalid scoped workspace inventory request.',
      );
    }
  }
  bool matches(ImportedWorkspaceInventoryRequest other) =>
      requestJson == other.requestJson;
}

enum ImportedWorkspaceInventoryStatus {
  observed,
  unsupported,
  invalid,
  changed,
  unavailable,
  stopped,
}

final class ImportedWorkspaceInventoryFile {
  const ImportedWorkspaceInventoryFile._(this.path, this.indexDeclaration);
  final String path, indexDeclaration;
  bool get indexed => indexDeclaration == 'indexed';
}

/// A dated literal name observation, never Git status or permission to write.
final class ImportedWorkspaceInventoryObservation {
  ImportedWorkspaceInventoryObservation._(
    this.status,
    this.requestDigest,
    this.reason,
    this.indexHash,
    this.indexByteLength,
    List<String> scopes,
    List<ImportedWorkspaceInventoryFile> files,
    List<String> missing,
    this.recordedAt,
    this.recordJson,
    this.directDirectory,
    this.linkedAcquisition,
  ) : scopes = List.unmodifiable(scopes),
      files = List.unmodifiable(files),
      indexPathsNotSeen = List.unmodifiable(missing);
  static const responseLimit = 512 * 1024;
  static const _keys = {
    'version',
    'scope',
    'request_sha256',
    'status',
    'reason',
    'recorded_at',
    'index_sha256',
    'index_byte_length',
    'scope_paths',
    'files',
    'index_paths_not_seen',
    'git_state_verified',
    'git_untracked',
    'git_ignored',
    'git_filters',
    'repository_authenticated',
    'mutation_authorized',
    'commit_authorized',
  };
  final ImportedWorkspaceInventoryStatus status;
  final bool directDirectory;
  final ImportedLinkedIndexAcquisition? linkedAcquisition;
  String get commonObjects => 'unknown';
  final String requestDigest, recordJson;
  final String? reason, indexHash;
  final int? indexByteLength;
  final List<String> scopes, indexPathsNotSeen;
  final List<ImportedWorkspaceInventoryFile> files;
  final DateTime recordedAt;
  bool get observed => status == ImportedWorkspaceInventoryStatus.observed;
  bool get gitStateVerified => false;
  bool get repositoryAuthenticated => false;
  bool get authorizesCommit => false;
  bool get authorizesMutation => false;
  String get gitUntracked => 'unknown';
  String get gitIgnored => 'unknown';
  String get gitFilters => 'unknown';

  static bool _filePath(Object? value, {bool enumerated = true}) {
    if (value is! String || utf8.encode(value).length > 1024) return false;
    final parts = value.split('/');
    return (!enumerated || parts.length <= 9) &&
        parts.every(
          (part) =>
              part.isNotEmpty &&
              part != '.' &&
              part != '..' &&
              part.toLowerCase() != '.git' &&
              RegExp(r'^[A-Za-z0-9_. @+()\-]+$').hasMatch(part),
        );
  }

  factory ImportedWorkspaceInventoryObservation.fromJson(
    String raw, {
    required ImportedWorkspaceInventoryRequest request,
  }) {
    try {
      if (raw.length > responseLimit ||
          utf8.encode(raw).length > responseLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final d = jsonDecode(raw);
      final keys = {
        ..._keys,
        if (!request.directDirectory) ..._linkedObservationKeys,
      };
      if (d is! Map<String, dynamic> ||
          d.length != keys.length ||
          !d.keys.toSet().containsAll(keys) ||
          d['version'] is! int ||
          d['version'] != (request.directDirectory ? 1 : 2) ||
          d['scope'] != 'imported-workspace-inventory-observation' ||
          d['request_sha256'] != request.digest ||
          d['git_state_verified'] != false ||
          d['repository_authenticated'] != false ||
          d['mutation_authorized'] != false ||
          d['commit_authorized'] != false ||
          [
            'git_untracked',
            'git_ignored',
            'git_filters',
          ].any((k) => d[k] != 'unknown') ||
          d['scope_paths'] is! List ||
          d['files'] is! List ||
          d['index_paths_not_seen'] is! List ||
          d['recorded_at'] is! String) {
        throw const FormatException();
      }
      final status = ImportedWorkspaceInventoryStatus.values.singleWhere(
        (s) => s.name == d['status'],
      );
      ImportedLinkedIndexAcquisition? acquisition;
      final roots = request.roots;
      if (roots != null) {
        if (d['layout_profile'] !=
                ImportedLinkedWorkspaceInventoryIntent.profile ||
            d['metadata_root'] != roots.metadataRoot ||
            d['common_objects'] != 'unknown') {
          throw const FormatException();
        }
        if (status == ImportedWorkspaceInventoryStatus.observed) {
          acquisition = ImportedLinkedIndexAcquisition.decode(
            d['layout_acquisition'],
            roots,
          );
          final expected = request.acquisition;
          if (expected == null ||
              jsonEncode(_proof(acquisition)) != jsonEncode(_proof(expected))) {
            throw const FormatException();
          }
        } else if (d['layout_acquisition'] != null) {
          throw const FormatException();
        }
      }
      final items = d['files'] as List,
          missingRaw = d['index_paths_not_seen'] as List;
      final files = <ImportedWorkspaceInventoryFile>[], missing = <String>[];
      final scopes = <String>[];
      if (status == ImportedWorkspaceInventoryStatus.observed) {
        if (d['reason'] != null ||
            d['index_sha256'] != request.indexHash ||
            d['index_byte_length'] is! int ||
            d['index_byte_length'] != request.indexByteLength ||
            jsonEncode(d['scope_paths']) != jsonEncode(request.scopes) ||
            items.length > 128 ||
            items.length + missingRaw.length > 256) {
          throw const FormatException();
        }
        scopes.addAll(request.scopes);
        final folded = <String>{};
        var bytes = 0;
        void path(Object? value, String? previous, {bool enumerated = true}) {
          if (!_filePath(value, enumerated: enumerated)) {
            throw const FormatException();
          }
          final p = value as String;
          if (!request.selection.contains(p) ||
              request.scopes.contains(p) ||
              (previous != null && previous.compareTo(p) >= 0) ||
              !folded.add(p.toLowerCase())) {
            throw const FormatException();
          }
          bytes += utf8.encode(p).length;
          if (bytes > 65536) throw const FormatException();
        }

        String? previous;
        for (final item in items) {
          if (item is! Map<String, dynamic> ||
              item.length != 2 ||
              !item.keys.toSet().containsAll(['path', 'index_declaration']) ||
              ![
                'indexed',
                'not_declared',
              ].contains(item['index_declaration'])) {
            throw const FormatException();
          }
          path(item['path'], previous);
          previous = item['path'] as String;
          files.add(
            ImportedWorkspaceInventoryFile._(
              previous,
              item['index_declaration'] as String,
            ),
          );
        }
        previous = null;
        for (final p in missingRaw) {
          path(p, previous, enumerated: false);
          previous = p as String;
          missing.add(previous);
        }
        final all = [...files.map((f) => f.path), ...missing];
        final names = all.map((p) => p.toLowerCase()).toSet();
        final namespace = <String, String>{};
        var namespaceBytes = 0;
        for (final p in all) {
          final parts = p.split('/');
          for (var i = 1; i <= parts.length; i++) {
            final prefix = parts.take(i).join('/'),
                key = parts.take(i).join('/').toLowerCase();
            if ((namespace.containsKey(key) && namespace[key] != prefix) ||
                (i < parts.length && names.contains(key))) {
              throw const FormatException();
            }
            if (!namespace.containsKey(key)) {
              namespaceBytes += prefix.length;
              if (namespace.length >= 8192 || namespaceBytes > 262144) {
                throw const FormatException();
              }
            }
            namespace[key] = prefix;
          }
        }
      } else {
        const reasons = {
          ImportedWorkspaceInventoryStatus.unsupported: ['unsupported_layout'],
          ImportedWorkspaceInventoryStatus.invalid: ['bounds', 'invalid_index'],
          ImportedWorkspaceInventoryStatus.changed: [
            'changed',
            'index_changed',
          ],
          ImportedWorkspaceInventoryStatus.unavailable: ['unavailable'],
          ImportedWorkspaceInventoryStatus.stopped: ['stopped'],
        };
        if (d['index_sha256'] != null ||
            d['index_byte_length'] != null ||
            (d['scope_paths'] as List).isNotEmpty ||
            items.isNotEmpty ||
            missingRaw.isNotEmpty ||
            !(reasons[status]?.contains(d['reason']) ?? false)) {
          throw const FormatException();
        }
      }
      final at = DateTime.parse(d['recorded_at'] as String).toUtc();
      if (at.toIso8601String() != d['recorded_at']) {
        throw const FormatException();
      }
      return ImportedWorkspaceInventoryObservation._(
        status,
        request.digest,
        d['reason'] as String?,
        d['index_sha256'] as String?,
        d['index_byte_length'] as int?,
        scopes,
        files,
        missing,
        at,
        jsonEncode({for (final k in keys) k: d[k]}),
        request.directDirectory,
        acquisition,
      );
    } catch (_) {
      throw const FormatException(
        'Invalid scoped workspace inventory observation.',
      );
    }
  }

  /// The host parses structure; the controller must verify captured upstream facts.
  void verifyIndex(
    ImportedWorkspaceInventoryRequest request,
    ImportedIndexReadRequest indexRequest,
    ImportedIndexObservation indexObservation,
  ) {
    final rebuilt = request.directDirectory
        ? ImportedWorkspaceInventoryRequest.create(
            indexRequest: indexRequest,
            indexObservation: indexObservation,
            scopes: request.scopes,
            inventoryId: request.inventoryId,
          )
        : ImportedWorkspaceInventoryRequest.linked(
            intent: ImportedLinkedWorkspaceInventoryIntent(
              indexRequest: indexRequest,
              indexObservation: indexObservation,
              scopes: request.scopes,
              inventoryId: request.inventoryId,
            ),
          );
    if (!rebuilt.matches(request) || requestDigest != request.digest) {
      throw const FormatException('Inventory inputs changed.');
    }
    if (!observed) return;
    final indexed = indexObservation.entries.map((e) => e.path).toSet();
    for (final file in files) {
      if (file.indexed != indexed.contains(file.path)) {
        throw const FormatException('Contradictory index declaration.');
      }
    }
    final namespace = <String, String>{};
    var namespaceBytes = 0;
    for (final p in indexed) {
      final parts = p.split('/');
      for (var i = 1; i <= parts.length; i++) {
        final prefix = parts.take(i).join('/'), key = prefix.toLowerCase();
        if ((namespace.containsKey(key) && namespace[key] != prefix) ||
            (i < parts.length && indexed.contains(prefix))) {
          throw const FormatException('Ambiguous index namespace.');
        }
        if (!namespace.containsKey(key)) {
          namespaceBytes += prefix.length;
          if (namespace.length >= 8192 || namespaceBytes > 262144) {
            throw const FormatException('Index namespace exceeds bounds.');
          }
        }
        namespace[key] = prefix;
      }
    }
    for (final file in files) {
      final parts = file.path.split('/');
      for (var i = 1; i <= parts.length; i++) {
        final prefix = parts.take(i).join('/'),
            canonical = namespace[parts.take(i).join('/').toLowerCase()];
        if (canonical != null && canonical != prefix) {
          throw const FormatException('Index name alias.');
        }
        if (i < parts.length && indexed.contains(prefix)) {
          throw const FormatException('Index file-parent collision.');
        }
      }
    }
    final seen = files.map((f) => f.path).toSet();
    final expected =
        indexed
            .where((p) => request.selection.contains(p) && !seen.contains(p))
            .toList()
          ..sort();
    if (jsonEncode(expected) != jsonEncode(indexPathsNotSeen)) {
      throw const FormatException('Incomplete missing index declarations.');
    }
  }
}
