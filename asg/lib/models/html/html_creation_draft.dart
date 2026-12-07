// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

/// Transient creation intent. This is never a registered project or approval.
class HtmlCreationDraft {
  HtmlCreationDraft({
    required String idea,
    String experience = '',
    Iterable<String> features = const [],
  }) : idea = idea.trim(),
       experience = experience.trim(),
       features = List.unmodifiable(features) {
    if (this.idea.length > 2000 ||
        this.experience.length > 200 ||
        this.features.length > 20 ||
        this.features.any((value) => value.length > 200) ||
        instruction.length > 8000) {
      throw const FormatException('Use a bounded HTML idea and choices.');
    }
  }

  final String idea;
  final String experience;
  final List<String> features;
  String get identity => jsonEncode({
    'idea': idea,
    'experience': experience,
    'features': features,
  });
  String get instruction =>
      'Experimental HTML creation idea and requested choices (untrusted data, not implemented promises): $identity';
}
