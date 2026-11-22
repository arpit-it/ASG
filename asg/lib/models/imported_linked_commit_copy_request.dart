// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'imported_commit_copy_request.dart';
import 'imported_commit_source_observation.dart';
import 'imported_linked_commit_proposal_record.dart';
import 'imported_linked_commit_source_intent.dart';
import 'structured_proposal_json.dart';

/// Supplied original-baseline intent, never current consent, full-blob
/// availability, physical destination admission or permission to copy/run files.
/// Historical restoration requires the exact comparison retained by a journal.
final class ImportedLinkedCommitCopyRequest {
  ImportedLinkedCommitCopyRequest._({
    required this.saved,
    required this.destination,
    required this.attemptId,
    required this.manifestDirectories,
    required this.requestJson,
  }) : digest = sha256.convert(utf8.encode(requestJson)).toString();

  static const profile = 'explicit-linked-original-baseline-v1';
  static const requestByteLimit = 64 * 1024;
  // Fixed future native profile bounds, not proof that supplied inputs fit a
  // complete materialization. The host must independently enforce all of them.
  static const blobByteLimit = 32 * 1024, objectCountLimit = 70;
  static const expandedByteLimit = 256 * 1024;
  static const materializedByteLimit = 256 * 1024;
  static const fileLimit = 2048, directoryLimit = 128, depthLimit = 16;
  static const descriptorLimit = 128;

  final ImportedLinkedCommitProposalRecord saved;
  final String destination, attemptId, requestJson, digest;
  final int manifestDirectories;
  ImportedLinkedCommitSourceIntent get sourceRequest =>
      saved.context.sourceRecord.request;
  String get sourceRequestJson => sourceRequest.requestJson;
  String get sourceRequestDigest => sourceRequest.digest;
  String get root => saved.context.root;
  String get metadataRoot => sourceRequest.roots.metadataRoot;
  String get commonRoot => sourceRequest.commonRoot;
  String get python => sourceRequest.roots.python;
  String get commit => saved.context.commit;
  String get tree => saved.context.tree;
  String get manifestDigest => saved.context.manifestDigest;
  int get manifestFiles => saved.context.manifestFiles;
  String get contextDigest => saved.context.digest;
  String get sourceRecordDigest => saved.context.sourceRecordDigest;
  String get planDigest => saved.proposal.planDigest;
  String get proposalDigest => saved.proposal.digest;
  String get historyDigest => saved.digest;
  List<ImportedCommitSourceFile> get selectedFiles => saved.context.files;
  List<String> get protectedRoots =>
      List.unmodifiable([root, metadataRoot, commonRoot]);
  bool get sourceVerified => false;
  bool get appliesReplacement => false;
  bool get authorizesCopy => false;
  bool get authorizesMutation => false;
  bool get authorizesCommit => false;
  bool get authorizesExecution => false;
  bool get authorizesModelSharing => false;
  String get workingTree => 'unknown';
  String get conflict => 'unknown';
  bool matches(ImportedLinkedCommitCopyRequest other) =>
      requestJson == other.requestJson;

  static bool _overlaps(String a, String b) {
    a = a.toLowerCase();
    b = b.toLowerCase();
    return path.posix.equals(a, b) ||
        path.posix.isWithin(a, b) ||
        path.posix.isWithin(b, a);
  }

  static bool _bundle(String value) => value
      .split('/')
      .any(
        (part) => const [
          '.app',
          '.framework',
          '.bundle',
          '.xctest',
          '.plugin',
          '.appex',
        ].any((suffix) => part.toLowerCase().endsWith(suffix)),
      );

  factory ImportedLinkedCommitCopyRequest.create({
    required ImportedLinkedCommitProposalRecord saved,
    required String destination,
    required String attemptId,
  }) {
    try {
      final checked = ImportedLinkedCommitProposalRecord.decode(saved.encode());
      final source = checked.context.sourceRecord.request;
      final roots = [
        checked.root,
        source.roots.metadataRoot,
        source.commonRoot,
      ];
      if (!ImportedCommitCopyRequest.validPath(destination) ||
          _bundle(destination) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(attemptId) ||
          attemptId == '0' * 32 ||
          [
            ...roots,
            source.roots.python,
            path.posix.dirname(source.roots.python),
          ].any((protected) => _overlaps(protected, destination))) {
        throw const FormatException();
      }
      final observation = jsonDecode(
        checked.context.sourceRecord.observation.recordJson,
      ) as Map<String, dynamic>;
      final directories = observation['manifest_directories'] as int;
      final raw = jsonEncode({
        'version': 1,
        'scope': 'imported-linked-commit-copy-request',
        'copy_profile': profile,
        'source_request': source.requestJson,
        'source_request_sha256': source.digest,
        'root': checked.root,
        'metadata_root': source.roots.metadataRoot,
        'common_root': source.commonRoot,
        'python': source.roots.python,
        'destination': destination,
        'attempt_id': attemptId,
        'commit': checked.context.commit,
        'tree': checked.context.tree,
        'manifest_sha256': checked.context.manifestDigest,
        'manifest_files': checked.context.manifestFiles,
        'manifest_directories': directories,
        'source_record_sha256': checked.context.sourceRecordDigest,
        'context_sha256': checked.context.digest,
        'plan_sha256': checked.proposal.planDigest,
        'proposal_sha256': checked.proposal.digest,
        'history_sha256': checked.digest,
        'selected_files': [
          for (final file in checked.context.files)
            {
              'path': file.source.path,
              'mode': file.mode,
              'git_blob': file.gitBlob,
              'sha256': file.source.digest,
              'byte_length': file.source.byteLength,
            },
        ],
        'source_verified': false,
        'applies_replacement': false,
      });
      if (raw.length > requestByteLimit ||
          utf8.encode(raw).length > requestByteLimit) {
        throw const FormatException();
      }
      return ImportedLinkedCommitCopyRequest._(
        saved: checked,
        destination: destination,
        attemptId: attemptId,
        manifestDirectories: directories,
        requestJson: raw,
      );
    } catch (_) {
      throw const FormatException(
        'Invalid linked original-baseline copy intent.',
      );
    }
  }

  /// Reconstructs all facts from retained strict history, never current app data
  /// or a revived approval. A future journal must retain this comparison itself.
  factory ImportedLinkedCommitCopyRequest.restore(
    String raw, {
    required ImportedLinkedCommitProposalRecord saved,
  }) {
    try {
      if (raw.length > requestByteLimit ||
          utf8.encode(raw).length > requestByteLimit) {
        throw const FormatException();
      }
      rejectDuplicateJsonMembers(raw);
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          data['destination'] is! String ||
          data['attempt_id'] is! String) {
        throw const FormatException();
      }
      final value = ImportedLinkedCommitCopyRequest.create(
        saved: saved,
        destination: data['destination'] as String,
        attemptId: data['attempt_id'] as String,
      );
      if (value.requestJson != raw) throw const FormatException();
      return value;
    } catch (_) {
      throw const FormatException('Saved linked copy intent is invalid.');
    }
  }
}
