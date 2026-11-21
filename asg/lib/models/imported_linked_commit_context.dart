// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_commit_source_observation.dart';
import 'imported_linked_commit_source_history.dart';
import 'imported_repository_context.dart';
import 'project_inspection.dart';
import 'requirements_board.dart';
import 'structured_proposal_json.dart';

/// Historical linked source plus app planning inputs, never current disk,
/// committed toolchain metadata, planning approval or a sharing/tool grant.
final class ImportedLinkedCommitContext implements ImportedRepositoryContext {
  ImportedLinkedCommitContext._(
    this.sourceRecord,
    this.recordJson,
    this._metadataJson,
    this._requirementsJson,
  ) : digest = sha256.convert(utf8.encode(recordJson)).toString(),
      sourceRecordDigest = sha256
          .convert(utf8.encode(jsonEncode(sourceRecord.data)))
          .toString();

  static const byteLimit = 256 * 1024;
  static const _scope = 'captured-imported-linked-commit-context';
  static const _flags = {
    'source_verified',
    'repository_authenticated',
    'git_state_verified',
    'mutation_authorized',
    'commit_authorized',
  };
  static const _keys = {
    'version',
    'scope',
    ..._flags,
    'metadata',
    'requirements',
    'source_record',
  };
  final ImportedLinkedCommitSourceRecord sourceRecord;
  @override
  final String recordJson;
  @override
  final String digest;
  final String sourceRecordDigest;
  final String _metadataJson, _requirementsJson;
  String get root => sourceRecord.request.roots.root;
  String get commit => sourceRecord.request.commit;
  String get tree => sourceRecord.observation.source!.tree!;
  String get manifestDigest => sourceRecord.observation.source!.manifestDigest!;
  int get manifestFiles => sourceRecord.observation.manifest.length;
  List<ImportedCommitSourceFile> get files =>
      sourceRecord.observation.source!.files;
  @override
  bool get includesSource => true;
  @override
  bool get sourceVerified => false;
  bool get repositoryAuthenticated => false;
  bool get gitStateVerified => false;
  bool get authorizesMutation => false;
  bool get authorizesCommit => false;
  bool get authorizesExecution => false;
  bool get authorizesModelSharing => false;
  bool get authorizesPlanningApproval => false;
  String get workingTree => 'unknown';
  String get conflict => 'unknown';
  @override
  List<({String path, int byteLength, String digest, String text})>
  get capturedFiles => List.unmodifiable([
    for (final file in files)
      (
        path: file.source.path,
        byteLength: file.source.byteLength,
        digest: file.source.digest,
        text: file.source.text,
      ),
  ]);

  static Map<String, Object> _metadata(ProjectInspection inspection) => {
    'root': inspection.root,
    'package': inspection.packageName,
    'dartSdk': inspection.dartSdk,
    'runners': List<String>.of(inspection.runners),
  };

  static void _unicode(Object? value, [int depth = 0]) {
    if (depth > 32) throw const FormatException();
    if (value is String) {
      for (var i = 0; i < value.length; i++) {
        final c = value.codeUnitAt(i);
        if (c >= 0xd800 && c <= 0xdbff) {
          if (++i >= value.length ||
              value.codeUnitAt(i) < 0xdc00 ||
              value.codeUnitAt(i) > 0xdfff) {
            throw const FormatException();
          }
        } else if (c >= 0xdc00 && c <= 0xdfff) {
          throw const FormatException();
        }
      }
    } else if (value is Map) {
      for (final entry in value.entries) {
        _unicode(entry.key, depth + 1);
        _unicode(entry.value, depth + 1);
      }
    } else if (value is List) {
      for (final item in value) {
        _unicode(item, depth + 1);
      }
    }
  }

  static RequirementsBoard _restoreBoard(Map<String, dynamic> data) {
    final empty = RequirementsBoard();
    return jsonEncode(data) == jsonEncode(empty.toJson())
        ? empty
        : RequirementsBoard.fromJson(data);
  }

  static Map<String, Object> _requirements(RequirementsBoard board) {
    board.validate();
    final data = board.toJson();
    _unicode(data);
    // Only the canonical absent/empty board may use revision zero. This keeps
    // capture and restore symmetric for values from the actual requirements store.
    final restored = _restoreBoard(Map<String, dynamic>.from(data));
    restored.validate();
    if (jsonEncode(restored.toJson()) != jsonEncode(data)) {
      throw const FormatException();
    }
    return restored.toJson();
  }

  static ImportedLinkedCommitContext _build(
    ImportedLinkedCommitSourceRecord supplied,
    ProjectInspection inspection,
    RequirementsBoard board,
  ) {
    final source = ImportedLinkedCommitSourceRecord.decode(supplied.data);
    final metadata = _metadata(inspection), requirements = _requirements(board);
    if (!source.observation.observed ||
        metadata['root'] != source.request.roots.root) {
      throw const FormatException();
    }
    final data = {
      'version': 1,
      'scope': _scope,
      for (final flag in _flags) flag: false,
      'metadata': metadata,
      'requirements': requirements,
      'source_record': source.data,
    };
    _unicode(data);
    final raw = jsonEncode(data);
    if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
      throw const FormatException();
    }
    return ImportedLinkedCommitContext._(
      source,
      raw,
      jsonEncode(metadata),
      jsonEncode(requirements),
    );
  }

  /// The caller must separately establish a current observed source, fresh
  /// planning review and unchanged app inputs. Construction performs no IO.
  factory ImportedLinkedCommitContext.capture({
    required ImportedLinkedCommitSourceRecord sourceRecord,
    required ProjectInspection inspection,
    required RequirementsBoard requirements,
  }) {
    try {
      return _build(sourceRecord, inspection, requirements);
    } catch (_) {
      throw const FormatException('Invalid linked commit planning capture.');
    }
  }

  @override
  bool matchesPlanningInputs(
    ProjectInspection inspection,
    RequirementsBoard board,
  ) {
    try {
      final metadata = _metadata(inspection),
          requirements = _requirements(board);
      _unicode(metadata);
      return _metadataJson == jsonEncode(metadata) &&
          _requirementsJson == jsonEncode(requirements);
    } catch (_) {
      return false;
    }
  }

  /// Restores canonical supplied history only; it never restores consent.
  factory ImportedLinkedCommitContext.restore(String raw) {
    try {
      if (raw.length > byteLimit || utf8.encode(raw).length > byteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final d = jsonDecode(raw);
      _unicode(d);
      if (d is! Map<String, dynamic> ||
          d.length != _keys.length ||
          !d.keys.toSet().containsAll(_keys) ||
          d['version'] is! int ||
          d['version'] != 1 ||
          d['scope'] != _scope ||
          !_flags.every((k) => d[k] == false)) {
        throw const FormatException();
      }
      final m = d['metadata'];
      if (m is! Map<String, dynamic> ||
          m.length != 4 ||
          !m.keys.toSet().containsAll({
            'root',
            'package',
            'dartSdk',
            'runners',
          }) ||
          m['root'] is! String ||
          m['package'] is! String ||
          m['dartSdk'] is! String ||
          m['runners'] is! List ||
          (m['runners'] as List).any((v) => v is! String) ||
          d['requirements'] is! Map<String, dynamic>) {
        throw const FormatException();
      }
      final result = _build(
        ImportedLinkedCommitSourceRecord.decode(d['source_record']),
        ProjectInspection(
          root: m['root'],
          packageName: m['package'],
          dartSdk: m['dartSdk'],
          runners: (m['runners'] as List).cast<String>(),
        ),
        _restoreBoard(d['requirements'] as Map<String, dynamic>),
      );
      if (result.recordJson != raw) throw const FormatException();
      return result;
    } catch (_) {
      throw const FormatException('Saved linked commit context is invalid.');
    }
  }
}
