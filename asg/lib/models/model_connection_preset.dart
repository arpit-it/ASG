// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'local_model_config.dart';
import 'model_profile_notes.dart';
import 'model_test_observation.dart';

enum ChatPresetMatch {
  matching,
  changed,
  missing,
  unavailable,
  invalidSelection,
}

/// A reusable connection draft, never evidence of model compatibility/readiness.
class ModelConnectionPreset {
  const ModelConnectionPreset({
    required this.name,
    required this.config,
    this.profileNotes,
    this.testObservation,
  });
  final ModelProfileNotes? profileNotes;
  final ModelTestObservation? testObservation;
  final String name;
  final LocalModelConfig config;
  static const maxPresets = 20;

  /// Compare the saved chat destination and request limits. Profile notes,
  /// past test observations and prototype controls do not affect chat requests.
  ChatPresetMatch compareChatPresets(List<ModelConnectionPreset>? presets) {
    try {
      validate();
    } on FormatException {
      return ChatPresetMatch.invalidSelection;
    }
    if (presets == null || presets.length > maxPresets) {
      return ChatPresetMatch.unavailable;
    }
    final names = <String>{};
    ModelConnectionPreset? loaded;
    for (final preset in presets) {
      try {
        preset.validate();
      } on FormatException {
        return ChatPresetMatch.unavailable;
      }
      if (!names.add(preset.name)) return ChatPresetMatch.unavailable;
      if (preset.name == name) loaded = preset;
    }
    if (loaded == null) return ChatPresetMatch.missing;
    final other = loaded.config;
    return config.endpoint == other.endpoint &&
            config.model == other.model &&
            config.chatOutputTokens == other.chatOutputTokens
        ? ChatPresetMatch.matching
        : ChatPresetMatch.changed;
  }

  /// A declaration can flag a conflict, but cannot establish usable capacity.
  bool get chatOutputConsumesDeclaredContext {
    final context = profileNotes?.contextTokens;
    return context != null && config.chatOutputTokens >= context;
  }

  // Valid UTF-16 pairs are combined into one scalar by String.runes.
  static bool _hasUnpairedSurrogate(String value) =>
      value.runes.any((rune) => rune >= 0xd800 && rune <= 0xdfff);

  void validate() {
    if (name.trim() != name ||
        name.isEmpty ||
        name.length > 64 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(name) ||
        config.baseUrl.length > 512 ||
        config.model.length > 256 ||
        _hasUnpairedSurrogate(name) ||
        _hasUnpairedSurrogate(config.model)) {
      throw const FormatException('Invalid connection preset.');
    }
    config.endpoint;
    config.validateChatLimit();
    profileNotes?.validate();
    testObservation?.validate();
    final responseModel = testObservation?.responseModel;
    if (responseModel != null && responseModel != config.model) {
      throw const FormatException(
        'Saved response model does not match preset.',
      );
    }
  }

  Map<String, Object> toJson() {
    validate();
    return {
      'name': name,
      'baseUrl': config.baseUrl,
      'model': config.model,
      'chatOutputTokens': config.chatOutputTokens,
      if (config.disablePrototypeEdits) 'disablePrototypeEdits': true,
      if (profileNotes != null) 'profileNotes': profileNotes!.toJson(),
      if (testObservation != null) 'testObservation': testObservation!.toJson(),
    };
  }

  factory ModelConnectionPreset.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        (value.length !=
            4 +
                (value.containsKey('profileNotes') ? 1 : 0) +
                (value.containsKey('testObservation') ? 1 : 0) +
                (value.containsKey('disablePrototypeEdits') ? 1 : 0)) ||
        value['name'] is! String ||
        value['baseUrl'] is! String ||
        value['model'] is! String ||
        value['chatOutputTokens'] is! int ||
        (value.containsKey('disablePrototypeEdits') &&
            value['disablePrototypeEdits'] is! bool)) {
      throw const FormatException('Invalid saved connection preset.');
    }
    final preset = ModelConnectionPreset(
      name: value['name'] as String,
      testObservation: value.containsKey('testObservation')
          ? ModelTestObservation.fromJson(value['testObservation'])
          : null,
      profileNotes: value.containsKey('profileNotes')
          ? ModelProfileNotes.fromJson(value['profileNotes'])
          : null,
      config: LocalModelConfig(
        baseUrl: value['baseUrl'] as String,
        model: value['model'] as String,
        chatOutputTokens: value['chatOutputTokens'] as int,
        disablePrototypeEdits: value['disablePrototypeEdits'] as bool? ?? false,
      ),
    );
    preset.validate();
    return preset;
  }
}
