// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

class LocalModelConfig {
  const LocalModelConfig({
    this.baseUrl = 'http://127.0.0.1:8765/v1',
    this.model = defaultModel,
    this.disablePrototypeEdits = false,
    this.chatOutputTokens = defaultChatOutputTokens,
  });
  static const defaultModel = 'Qwen3.8-27B-4bit';
  static const defaultChatOutputTokens = 1536;
  static const chatTokenOptions = [512, 1024, 1536, 2048];
  final int chatOutputTokens;

  bool get checkpointChat =>
      model == defaultModel &&
      endpoint.host == '127.0.0.1' &&
      endpoint.port == 8765 &&
      endpoint.path == '/v1/';
  final bool disablePrototypeEdits;
  final String baseUrl, model;

  void validateChatLimit() {
    if (!chatTokenOptions.contains(chatOutputTokens)) {
      throw const FormatException(
        'Choose a supported chat output-token limit.',
      );
    }
  }

  // Runes combine valid pairs, leaving only unmatched UTF-16 halves in this range.
  static bool _hasUnpairedSurrogate(String value) =>
      value.runes.any((rune) => rune >= 0xd800 && rune <= 0xdfff);

  static bool isValidModelId(String value) =>
      value.length <= 4096 &&
      value.trim().isNotEmpty &&
      !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value) &&
      !_hasUnpairedSurrogate(value);

  /// Only an exact inventory ID can identify a verified managed launch.
  /// Other provider settings can still use the broader model ID format.
  static bool isValidInventoryId(String value) =>
      value.length <= 256 && value.trim() == value && isValidModelId(value);

  Uri get endpoint {
    // Uri.parse can percent-encode a lone surrogate as invalid UTF-8.
    if (_hasUnpairedSurrogate(baseUrl)) {
      throw const FormatException(
        'Use a local HTTP endpoint with valid Unicode.',
      );
    }
    final uri = Uri.parse(baseUrl);
    if (uri.scheme != 'http' ||
        !['localhost', '127.0.0.1', '::1', '10.0.2.2'].contains(uri.host) ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException(
        'Use a local HTTP endpoint, for example http://127.0.0.1:8765/v1 (10.0.2.2 on Android Emulator).',
      );
    }
    if (!isValidModelId(model)) {
      throw const FormatException(
        'Enter the exact server model identifier (1–4096 characters, no control characters).',
      );
    }
    return uri.replace(path: '${uri.path.replaceFirst(RegExp(r'/+$'), '')}/');
  }
}
