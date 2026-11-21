// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_index_observation.dart';
import 'imported_linked_index_intent.dart';
import 'project_source_observation.dart';

/// Private capture for a distinct selected-file consent profile, without IO.
/// Captured declarations do not establish current filesystem or Git state.
final class ImportedLinkedWorkfileIntent {
  ImportedLinkedWorkfileIntent._(
    this.indexRequest,
    this.indexObservation,
    this.roots,
    this.acquisition,
    this.indexHash,
    this.indexByteLength,
    this.comparisonId,
    List<ImportedIndexEntry> files,
  ) : files = List.unmodifiable(files),
      selectedPaths = List.unmodifiable(files.map((file) => file.path)),
      indexObservationDigest = sha256
          .convert(utf8.encode(indexObservation.recordJson))
          .toString();

  static const profile = 'explicit-linked-selected-workfile-v1';
  final ImportedIndexReadRequest indexRequest;
  final ImportedIndexObservation indexObservation;
  final ImportedLinkedIndexIntent roots;
  final ImportedLinkedIndexAcquisition acquisition;
  final String indexHash, indexObservationDigest, comparisonId;
  final int indexByteLength;
  final List<ImportedIndexEntry> files;
  final List<String> selectedPaths;
  String get indexRequestDigest => indexRequest.digest;
  bool get gitStateVerified => false;
  bool get authorizesMutation => false;
  bool get authorizesCommit => false;

  factory ImportedLinkedWorkfileIntent({
    required ImportedIndexReadRequest indexRequest,
    required ImportedIndexObservation indexObservation,
    required List<String> paths,
    required String comparisonId,
  }) {
    if (paths.isEmpty || paths.length > 4) {
      throw const FormatException('Select one to four indexed Dart paths.');
    }
    final sorted = List<String>.of(paths);
    // Reparse the private records against each other; never copy caller labels.
    final request = ImportedIndexReadRequest.restore(indexRequest.requestJson);
    final observation = ImportedIndexObservation.fromJson(
      indexObservation.recordJson,
      request: request,
    );
    final roots = request.linkedIntent;
    final acquisition = observation.linkedAcquisition;
    final hash = observation.indexHash;
    final size = observation.indexByteLength;
    if (roots == null ||
        request.directDirectory ||
        observation.directDirectory ||
        !observation.observed ||
        acquisition == null ||
        hash == null ||
        size == null ||
        !ProjectSourceObservation.validSelection(sorted)) {
      throw const FormatException(
        'A linked index and indexed Dart selection are required.',
      );
    }
    ImportedIndexReadRequest.linked(intent: roots, readId: comparisonId);
    sorted.sort();
    final declared = {for (final file in observation.entries) file.path: file};
    final files = <ImportedIndexEntry>[];
    for (final path in sorted) {
      final file = declared[path];
      if (file == null) {
        throw const FormatException(
          'Every selected path must match the captured index exactly.',
        );
      }
      files.add(file);
    }
    return ImportedLinkedWorkfileIntent._(
      request,
      observation,
      roots,
      acquisition,
      hash,
      size,
      comparisonId,
      files,
    );
  }
}
