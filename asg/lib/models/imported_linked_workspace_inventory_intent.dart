// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'imported_index_observation.dart';
import 'imported_linked_index_intent.dart';
import 'imported_workspace_inventory_observation.dart';

/// Private capture for a distinct two-root literal-name consent profile.
/// Retained declarations establish no current filesystem or Git state.
final class ImportedLinkedWorkspaceInventoryIntent {
  ImportedLinkedWorkspaceInventoryIntent._(
    this.indexRequest,
    this.indexObservation,
    this.roots,
    this.acquisition,
    this.indexHash,
    this.indexByteLength,
    this.inventoryId,
    this.selection,
  ) : indexObservationDigest = sha256
          .convert(utf8.encode(indexObservation.recordJson))
          .toString();

  static const profile = 'explicit-linked-literal-workspace-inventory-v1';
  final ImportedIndexReadRequest indexRequest;
  final ImportedIndexObservation indexObservation;
  final ImportedLinkedIndexIntent roots;
  final ImportedLinkedIndexAcquisition acquisition;
  final String indexHash, indexObservationDigest, inventoryId;
  final int indexByteLength;
  final ImportedWorkspaceInventoryScope selection;
  List<String> get selectedScopes => selection.paths;
  String get indexRequestDigest => indexRequest.digest;
  bool get gitStateVerified => false;
  bool get authorizesMutation => false;
  bool get authorizesCommit => false;

  factory ImportedLinkedWorkspaceInventoryIntent({
    required ImportedIndexReadRequest indexRequest,
    required ImportedIndexObservation indexObservation,
    required List<String> scopes,
    required String inventoryId,
  }) {
    if (scopes.isEmpty ||
        scopes.length > ImportedWorkspaceInventoryScope.maximumScopes) {
      throw const FormatException('Review one to four directory scopes.');
    }
    final selection = ImportedWorkspaceInventoryScope(List<String>.of(scopes));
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
        size == null) {
      throw const FormatException(
        'A matching observed linked index is required.',
      );
    }
    ImportedIndexReadRequest.linked(intent: roots, readId: inventoryId);
    return ImportedLinkedWorkspaceInventoryIntent._(
      request,
      observation,
      roots,
      acquisition,
      hash,
      size,
      inventoryId,
      selection,
    );
  }
}
