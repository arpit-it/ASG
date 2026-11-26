// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../structured_proposal_json.dart';

/// Historical point-in-time identity only; never current file authority.
class HtmlReviewedCheckObservation {
  HtmlReviewedCheckObservation({
    required this.binding,
    required this.at,
    required this.files,
    required this.bytes,
  }) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(binding) ||
        !at.isUtc ||
        at.year < 2020 ||
        at.year > 9999 ||
        files < 2 ||
        files > 4 ||
        bytes < 1 ||
        bytes > 140000) {
      throw const FormatException('Invalid identity observation.');
    }
  }
  static const prefix = 'studio.reviewedHtmlCheck.v1.';
  final String binding;
  final DateTime at;
  final int files, bytes;
  String encode() => jsonEncode({
    'version': 1,
    'binding': binding,
    'at': at.toIso8601String(),
    'files': files,
    'bytes': bytes,
  });
  factory HtmlReviewedCheckObservation.decode(String raw) {
    if (raw.length > 1024) {
      throw const FormatException('Observation too large.');
    }
    rejectDuplicateJsonMembers(raw);
    final v = jsonDecode(raw);
    if (v is! Map ||
        v.length != 5 ||
        v['version'] is! int ||
        v['version'] != 1 ||
        v['binding'] is! String ||
        v['at'] is! String ||
        v['files'] is! int ||
        v['bytes'] is! int) {
      throw const FormatException('Invalid identity observation.');
    }
    final at = DateTime.parse(v['at'] as String);
    if (at.toIso8601String() != v['at']) {
      throw const FormatException('Noncanonical observation time.');
    }
    return HtmlReviewedCheckObservation(
      binding: v['binding'] as String,
      at: at,
      files: v['files'] as int,
      bytes: v['bytes'] as int,
    );
  }
}
