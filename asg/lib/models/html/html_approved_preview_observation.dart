// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../structured_proposal_json.dart';

/// A past successful identity-check/passive-start pair, never running authority.
class HtmlApprovedPreviewObservation {
  HtmlApprovedPreviewObservation({
    required this.projectId,
    required this.decision,
    required this.at,
    required this.files,
    required this.bytes,
  }) {
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,95}$').hasMatch(projectId) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(decision) ||
        !at.isUtc ||
        at.year < 2020 ||
        at.year > 9999 ||
        files < 2 ||
        files > 4 ||
        bytes < 1 ||
        bytes > 140000) {
      throw const FormatException('Invalid approved preview observation.');
    }
  }
  static const prefix = 'studio.approvedHtmlPreview.v1.';
  final String projectId, decision;
  final DateTime at;
  final int files, bytes;
  String encode() => jsonEncode({
    'version': 1,
    'projectId': projectId,
    'decision': decision,
    'at': at.toIso8601String(),
    'files': files,
    'bytes': bytes,
  });
  factory HtmlApprovedPreviewObservation.decode(String raw) {
    if (raw.length > 1024) {
      throw const FormatException('Observation too large.');
    }
    rejectDuplicateJsonMembers(raw);
    final v = jsonDecode(raw);
    if (v is! Map ||
        v.length != 6 ||
        v['version'] is! int ||
        v['version'] != 1 ||
        v['projectId'] is! String ||
        v['decision'] is! String ||
        v['at'] is! String ||
        v['files'] is! int ||
        v['bytes'] is! int) {
      throw const FormatException('Invalid approved preview observation.');
    }
    final at = DateTime.parse(v['at'] as String);
    if (at.toIso8601String() != v['at']) {
      throw const FormatException('Noncanonical observation time.');
    }
    return HtmlApprovedPreviewObservation(
      projectId: v['projectId'] as String,
      decision: v['decision'] as String,
      at: at,
      files: v['files'] as int,
      bytes: v['bytes'] as int,
    );
  }
}
