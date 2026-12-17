// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'imported_commit_copy_request.dart';
import 'imported_commit_source_observation.dart';
import 'imported_joint_commit_proposal_record.dart';
import 'imported_linked_commit_source_intent.dart';
import 'structured_proposal_json.dart';
import 'imported_linked_commit_source_history.dart';

/// Supplied original-baseline intent, never current consent, full-blob
/// availability, physical destination admission or permission to copy/run files.
/// Historical restoration requires the exact comparison retained by a journal.
final class ImportedJointCommitCopyRequest {
  ImportedJointCommitCopyRequest._({
    required this.saved,
    required this.sourceRecord,
    required this.destination,
    required this.attemptId,
    required this.manifestDirectories,
    required this.requestJson,
  }) : digest = sha256.convert(utf8.encode(requestJson)).toString();

  static const profile = 'explicit-joint-original-baseline-v1';
  static const requestByteLimit = 64 * 1024;
  // Fixed future native profile bounds, not proof that supplied inputs fit a
  // complete materialization. The host must independently enforce all of them.
  static const blobByteLimit = 32 * 1024, objectCountLimit = 70;
  static const expandedByteLimit = 256 * 1024;
  static const materializedByteLimit = 256 * 1024;
  static const fileLimit = 2048, directoryLimit = 128, depthLimit = 16;
  static const descriptorLimit = 128;

  final ImportedJointCommitProposalRecord saved;
  final ImportedLinkedCommitSourceRecord sourceRecord;
  final String destination, attemptId, requestJson, digest;
  final int manifestDirectories;
  ImportedLinkedCommitSourceIntent get sourceRequest => sourceRecord.request;
  String get sourceRequestJson => sourceRequest.requestJson;
  String get sourceRequestDigest => sourceRequest.digest;
  String get root => saved.proposal.root;
  String get metadataRoot => sourceRequest.roots.metadataRoot;
  String get commonRoot => sourceRequest.commonRoot;
  String get python => sourceRequest.roots.python;
  String get commit => saved.proposal.context.commit;
  String get tree => sourceRecord.observation.source!.tree!;
  String get manifestDigest => sourceRecord.observation.source!.manifestDigest!;
  int get manifestFiles => sourceRecord.observation.manifest.length;
  String get contextDigest => saved.proposal.context.digest;
  String get documentContextDigest =>
      saved.proposal.context.documentContextDigest;
  String get sourceRecordDigest => saved.proposal.context.sourceRecordDigest;
  String get planDigest => saved.proposal.planDigest;
  String get proposalDigest => saved.proposal.digest;
  String get historyDigest => saved.digest;
  List<ImportedCommitSourceFile> get selectedFiles =>
      sourceRecord.observation.source!.files;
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
  bool matches(ImportedJointCommitCopyRequest other) =>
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

  factory ImportedJointCommitCopyRequest.create({
    required ImportedJointCommitProposalRecord saved,
    required ImportedLinkedCommitSourceRecord sourceRecord,
    required String destination,
    required String attemptId,
  }) {
    try {
      final checked = ImportedJointCommitProposalRecord.decode(saved.encode());
      final original = ImportedLinkedCommitSourceRecord.decode(
        sourceRecord.data,
      );
      final c = checked.proposal.context;
      if (!original.observation.observed ||
          original.request.roots.root != c.root ||
          original.observation.source!.commit != c.commit ||
          sha256.convert(utf8.encode(jsonEncode(original.data))).toString() !=
              c.sourceRecordDigest ||
          jsonEncode([
                for (final f in original.observation.source!.files)
                  {
                    'path': f.source.path,
                    'byte_length': f.source.byteLength,
                    'sha256': f.source.digest,
                    'text': f.source.text,
                  },
              ]) !=
              jsonEncode([
                for (final f in c.files)
                  {
                    'path': f.path,
                    'byte_length': f.byteLength,
                    'sha256': f.digest,
                    'text': f.text,
                  },
              ])) {
        throw const FormatException();
      }
      final source = original.request;
      final roots = [
        checked.proposal.root,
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
      final observation =
          jsonDecode(original.observation.recordJson) as Map<String, dynamic>;
      final directories = observation['manifest_directories'] as int;
      final raw = jsonEncode({
        'version': 1,
        'scope': 'imported-joint-commit-copy-request',
        'copy_profile': profile,
        'source_request': source.requestJson,
        'source_request_sha256': source.digest,
        'root': checked.proposal.root,
        'metadata_root': source.roots.metadataRoot,
        'common_root': source.commonRoot,
        'python': source.roots.python,
        'destination': destination,
        'attempt_id': attemptId,
        'commit': c.commit,
        'tree': original.observation.source!.tree!,
        'manifest_sha256': original.observation.source!.manifestDigest!,
        'manifest_files': original.observation.manifest.length,
        'manifest_directories': directories,
        'source_record_sha256': c.sourceRecordDigest,
        'joint_context_sha256': c.digest,
        'document_context_sha256': c.documentContextDigest,
        'joint_plan_sha256': checked.proposal.planDigest,
        'joint_proposal_sha256': checked.proposal.digest,
        'joint_history_sha256': checked.digest,
        'selected_files': [
          for (final file in original.observation.source!.files)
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
      return ImportedJointCommitCopyRequest._(
        saved: checked,
        sourceRecord: original,
        destination: destination,
        attemptId: attemptId,
        manifestDirectories: directories,
        requestJson: raw,
      );
    } catch (_) {
      throw const FormatException(
        'Invalid joint original-baseline copy intent.',
      );
    }
  }

  /// Reconstructs all facts from retained strict history, never current app data
  /// or a revived approval. A future journal must retain this comparison itself.
  factory ImportedJointCommitCopyRequest.restore(
    String raw, {
    required ImportedJointCommitProposalRecord saved,
    required ImportedLinkedCommitSourceRecord sourceRecord,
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
      final value = ImportedJointCommitCopyRequest.create(
        saved: saved,
        sourceRecord: sourceRecord,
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
