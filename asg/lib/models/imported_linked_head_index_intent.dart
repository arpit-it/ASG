// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_index_observation.dart';
import 'imported_linked_index_intent.dart';
import 'imported_object_acquisition.dart';
import 'imported_workfile_comparison.dart';

/// Frozen index and working-byte facts for one selected literal path.
final class ImportedLinkedHeadIndexSelection {
  const ImportedLinkedHeadIndexSelection._(
    this.path,
    this.indexMode,
    this.indexOid,
    this.workingHash,
    this.workingByteLength,
    this.workingRawBlob,
    this.workingExecutable,
  );

  final String path, indexMode, indexOid, workingHash, workingRawBlob;
  final int workingByteLength;
  final bool workingExecutable;
}

/// Pure capture for a separate three-root consent profile, without IO.
/// Saved declarations establish no current root, reference or object identity.
final class ImportedLinkedHeadIndexIntent {
  ImportedLinkedHeadIndexIntent._(
    this.workfileRequest,
    this.workfileObservation,
    this.roots,
    this.commonRoot,
    this.acquisition,
    this.readId,
    List<ImportedLinkedHeadIndexSelection> files,
  ) : files = List.unmodifiable(files),
      selectedPaths = List.unmodifiable(files.map((file) => file.path)),
      workfileObservationDigest = sha256
          .convert(utf8.encode(workfileObservation.recordJson))
          .toString();

  static const profile = 'explicit-linked-head-index-v1';
  final ImportedWorkfileRequest workfileRequest;
  final ImportedWorkfileObservation workfileObservation;
  final ImportedLinkedIndexIntent roots;
  final ImportedLinkedIndexAcquisition acquisition;
  final String commonRoot, readId, workfileObservationDigest;
  final List<ImportedLinkedHeadIndexSelection> files;
  final List<String> selectedPaths;
  String get workfileRequestDigest => workfileRequest.digest;
  String get indexHash => workfileRequest.indexHash;
  int get indexByteLength => workfileRequest.indexByteLength;
  String get objectProfile => ImportedObjectAcquisition.profile;
  bool get gitStateVerified => false;
  bool get repositoryAuthenticated => false;
  bool get authorizesMutation => false;
  bool get authorizesCommit => false;

  factory ImportedLinkedHeadIndexIntent({
    required ImportedWorkfileRequest workfileRequest,
    required ImportedWorkfileObservation workfileObservation,
    required String commonRoot,
    required String readId,
  }) {
    final request = ImportedWorkfileRequest.restore(
      workfileRequest.requestJson,
    );
    final observation = ImportedWorkfileObservation.fromJson(
      workfileObservation.recordJson,
      request: request,
    );
    final roots = request.roots;
    final acquisition = observation.linkedAcquisition;
    if (roots == null ||
        request.directDirectory ||
        observation.directDirectory ||
        !observation.observed ||
        acquisition == null ||
        observation.indexHash != request.indexHash ||
        observation.indexByteLength != request.indexByteLength) {
      throw const FormatException(
        'A matching observed linked selected-file comparison is required.',
      );
    }
    // Common metadata is a new explicit input, never derived from file contents.
    final common = ImportedLinkedIndexIntent(
      root: roots.root,
      metadataRoot: commonRoot,
      python: roots.python,
    );
    final prefix = '${common.metadataRoot}/worktrees/';
    if (!roots.metadataRoot.startsWith(prefix) ||
        roots.metadataRoot.substring(prefix.length).isEmpty ||
        roots.metadataRoot.substring(prefix.length).contains('/')) {
      throw const FormatException(
        'Unsupported explicit metadata-root geometry.',
      );
    }
    ImportedIndexReadRequest.linked(intent: roots, readId: readId);
    final files = <ImportedLinkedHeadIndexSelection>[];
    for (var i = 0; i < request.files.length; i++) {
      final selected = request.files[i], working = observation.files[i];
      if (working.rawBlob == '0' * 40) {
        throw const FormatException(
          'A nonzero working blob identity is required.',
        );
      }
      files.add(
        ImportedLinkedHeadIndexSelection._(
          selected.path,
          selected.mode,
          selected.oid,
          working.hash,
          working.byteLength,
          working.rawBlob,
          working.executable,
        ),
      );
    }
    return ImportedLinkedHeadIndexIntent._(
      request,
      observation,
      roots,
      common.metadataRoot,
      acquisition,
      readId,
      files,
    );
  }
}
