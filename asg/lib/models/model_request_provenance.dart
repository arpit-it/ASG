// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'local_model_config.dart';

/// App-captured request settings, never proof of the server's loaded weights.
class ModelRequestProvenance {
  const ModelRequestProvenance({
    required this.model,
    required this.outputTokens,
    this.responseModel,
    this.checkpointChat = false,
  });
  // Source proposals have a fixed ceiling independent of chat options.
  static const sourceOutputTokens = 4096;
  final String model;
  final int outputTokens;
  // Version 3 records an automatic chat budget explicitly. Prior formats
  // continue to require an exact positive output ceiling.
  final bool checkpointChat;
  ModelRequestProvenance asCheckpointChat() => ModelRequestProvenance(
    model: model,
    outputTokens: 0,
    checkpointChat: true,
    responseModel: responseModel,
  );
  final String? responseModel;

  ModelRequestProvenance withResponseModel(String? value) {
    if (value == null || !LocalModelConfig.isValidModelId(value)) return this;
    return ModelRequestProvenance(
      model: model,
      outputTokens: outputTokens,
      responseModel: value,
      checkpointChat: checkpointChat,
    );
  }

  factory ModelRequestProvenance.fromConfig(LocalModelConfig config) {
    config.endpoint;
    config.validateChatLimit();
    final result = ModelRequestProvenance(
      model: config.model,
      outputTokens: config.chatOutputTokens,
    );
    result.validate();
    return result;
  }

  void validate() {
    final response = responseModel;
    if (!LocalModelConfig.isValidModelId(model) ||
        (response != null && !LocalModelConfig.isValidModelId(response)) ||
        (checkpointChat
            ? (outputTokens != 0 || model != LocalModelConfig.defaultModel)
            : ![
                ...LocalModelConfig.chatTokenOptions,
                sourceOutputTokens,
              ].contains(outputTokens))) {
      throw const FormatException('Invalid saved model request provenance.');
    }
  }

  factory ModelRequestProvenance.fromJson(Object? value) {
    if (value is Map<String, dynamic> &&
        value['version'] is int &&
        value['version'] == 3 &&
        value['model'] == LocalModelConfig.defaultModel &&
        value['budget'] == 'checkpoint' &&
        (value.length == 3 ||
            (value.length == 4 && value['responseModel'] is String))) {
      final result = ModelRequestProvenance(
        model: LocalModelConfig.defaultModel,
        outputTokens: 0,
        checkpointChat: true,
        responseModel: value['responseModel'] as String?,
      );
      result.validate();
      return result;
    }
    if (value is! Map<String, dynamic> ||
        value['version'] is! int ||
        !(value['version'] == 1 && value.length == 3 ||
            value['version'] == 2 &&
                value.length == 4 &&
                value['responseModel'] is String) ||
        value['model'] is! String ||
        value['outputTokens'] is! int) {
      throw const FormatException('Invalid saved model request provenance.');
    }
    final result = ModelRequestProvenance(
      model: value['model'] as String,
      outputTokens: value['outputTokens'] as int,
      responseModel: value['version'] == 2
          ? value['responseModel'] as String
          : null,
    );
    result.validate();
    return result;
  }

  Map<String, Object> toJson() {
    validate();
    if (checkpointChat) {
      return {
        'version': 3,
        'model': model,
        'budget': 'checkpoint',
        'responseModel': ?responseModel,
      };
    }
    return {
      'version': responseModel == null ? 1 : 2,
      'model': model,
      'outputTokens': outputTokens,
      'responseModel': ?responseModel,
    };
  }

  String get description =>
      'Requested model: $model · ${checkpointChat ? "remaining checkpoint context" : "$outputTokens output tokens"}. '
      '${responseModel == null ? '' : 'Server-reported model: $responseModel. '}'
      'Server-loaded weights and revision are unverified.';
}
