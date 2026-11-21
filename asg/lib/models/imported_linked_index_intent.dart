// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'imported_commit_copy_request.dart';

/// Literal inputs for a separate Mac index-only consent profile.
/// Validation performs no filesystem reads and establishes no root identity.
final class ImportedLinkedIndexIntent {
  ImportedLinkedIndexIntent._(this.root, this.metadataRoot, this.python);

  static const profile = 'explicit-absolute-gitfile-index-v1';
  static const rootByteLimit = 1023, rootDepthLimit = 32;
  final String root, metadataRoot, python;

  factory ImportedLinkedIndexIntent({
    required String root,
    required String metadataRoot,
    required String python,
  }) {
    bool inside(String parent, String child) =>
        child.toLowerCase() == parent.toLowerCase() ||
        child.toLowerCase().startsWith('${parent.toLowerCase()}/');
    bool reviewedRoot(String value) =>
        ImportedCommitCopyRequest.validPath(value) &&
        utf8.encode(value).length <= rootByteLimit &&
        value.split('/').length - 1 <= rootDepthLimit &&
        RegExp(r'^[A-Za-z0-9_. @+()/\-]+$').hasMatch(value);
    if (!reviewedRoot(root) ||
        !reviewedRoot(metadataRoot) ||
        !ImportedCommitCopyRequest.validPath(python) ||
        inside(root, metadataRoot) ||
        inside(metadataRoot, root) ||
        [root, metadataRoot].any(
          (reviewed) => inside(reviewed, python) || inside(python, reviewed),
        )) {
      throw const FormatException('Invalid explicit linked-index inputs.');
    }
    return ImportedLinkedIndexIntent._(root, metadataRoot, python);
  }

  bool get authorizesMutation => false;
  bool get authorizesCommit => false;
}
