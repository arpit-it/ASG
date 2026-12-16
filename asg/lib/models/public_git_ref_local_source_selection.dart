// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'public_git_ref.dart';

/// Exact historical app-record data, never permission to read local files.
final class PublicGitRefLocalSourceSelection {
  PublicGitRefLocalSourceSelection._(this.recordJson, this.selection)
    : digest = sha256.convert(utf8.encode(recordJson)).toString();
  factory PublicGitRefLocalSourceSelection.capture(
    String raw, {
    required String workspaceId,
  }) {
    final value = PublicGitRefSelection.decode(raw);
    if (value.workspaceId != workspaceId) {
      throw const FormatException(
        'Public commit target belongs to another workspace.',
      );
    }
    return PublicGitRefLocalSourceSelection._(raw, value);
  }
  final String recordJson, digest;
  final PublicGitRefSelection selection;
  String get workspaceId => selection.workspaceId;
  String get commit => selection.observation.commit;
}
