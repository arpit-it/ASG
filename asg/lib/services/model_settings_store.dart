// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'record_storage.dart';

import '../models/structured_proposal_json.dart';
import '../models/local_model_config.dart';
import '../models/model_connection_preset.dart';

typedef ActiveSettingsSnapshot = ({LocalModelConfig config, String? record});

class ModelSettingsStore {
  ModelSettingsStore(this.records);
  ModelSettingsStore.fromPreferences(SharedPreferences preferences)
    : this(PreferenceRecords(preferences));
  final RecordStorage records;
  static const presetsKey = 'studio.modelConnectionPresets.v1';

  List<ModelConnectionPreset> loadPresets() {
    final raw = records.getString(presetsKey);
    if (raw == null) return const [];
    return decodePresets(raw);
  }

  static List<ModelConnectionPreset> decodePresets(String raw) {
    if (raw.length > 65536) {
      throw const FormatException('Saved connection presets exceed the limit.');
    }
    final data = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    if (data is! Map<String, dynamic> ||
        data.length != 2 ||
        data['version'] != 1 ||
        data['version'] is! int ||
        data['presets'] is! List) {
      throw const FormatException('Invalid saved connection presets.');
    }
    final presets = (data['presets'] as List)
        .map(ModelConnectionPreset.fromJson)
        .toList();
    _validatePresets(presets);
    return List.unmodifiable(presets);
  }

  static void _validatePresets(List<ModelConnectionPreset> presets) {
    if (presets.length > ModelConnectionPreset.maxPresets ||
        presets.map((p) => p.name).toSet().length != presets.length) {
      throw const FormatException('Connection preset limit or duplicate name.');
    }
    for (final preset in presets) {
      preset.validate();
    }
  }

  static String _encodePresets(List<ModelConnectionPreset> presets) {
    final value = jsonEncode({
      'version': 1,
      'presets': presets.map((p) => p.toJson()).toList(),
    });
    // JSON escaping can expand individually bounded fields beyond the reader's
    // whole-record limit. Every storage adapter must preserve round trips.
    if (value.length > 65536) {
      throw const FormatException(
        'Connection presets exceed the saved record limit.',
      );
    }
    return value;
  }

  Future<void> savePresets(
    List<ModelConnectionPreset> presets, {
    List<ModelConnectionPreset>? expected,
    void Function()? authorize,
  }) async {
    _validatePresets(presets);
    final raw = records.getString(presetsKey);
    final current = raw == null
        ? <ModelConnectionPreset>[]
        : decodePresets(raw);
    if (expected != null &&
        _encodePresets(current) != _encodePresets(expected)) {
      throw StateError(
        'Presets changed; close and reopen settings before retrying.',
      );
    }
    final value = _encodePresets(presets);
    final storage = records;
    if (storage is ConditionalRecordStorage) {
      await storage.commitRecords(
        expected: {presetsKey: raw},
        updates: {presetsKey: value},
        authorize: authorize ?? () {},
      );
    } else {
      authorize?.call();
      if (!await storage.setString(presetsKey, value)) {
        throw StateError('Unable to save connection presets.');
      }
    }
  }

  LocalModelConfig load() => loadForUpdate().config;

  /// Keep the exact bytes (including absence) that produced this draft.
  ActiveSettingsSnapshot loadForUpdate() {
    final raw = records.getString(activeKey);
    return (
      config: raw == null ? const LocalModelConfig() : _decodeActive(raw),
      record: raw,
    );
  }

  static LocalModelConfig _decodeActive(String raw) {
    final decoded = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    final data = decoded as Map<String, dynamic>;
    final tokens = data.containsKey('chatOutputTokens')
        ? data['chatOutputTokens']
        : LocalModelConfig.defaultChatOutputTokens;
    if (tokens is! int) {
      throw const FormatException('Invalid saved chat token limit.');
    }
    // Only an absent flag may default to allowing model-assisted edits.
    final disablePrototypeEdits = data.containsKey('disablePrototypeEdits')
        ? data['disablePrototypeEdits']
        : false;
    if (disablePrototypeEdits is! bool) {
      throw const FormatException('Invalid saved prototype edit setting.');
    }
    final config = LocalModelConfig(
      baseUrl: data['baseUrl'] as String,
      model: data['model'] as String,
      chatOutputTokens: tokens,
      disablePrototypeEdits: disablePrototypeEdits,
    );
    config.endpoint;
    config.validateChatLimit();
    return config;
  }

  static const activeKey = 'studio.localModel.v1';
  static const recoveryPrefix = 'studio.localModel.recovery.v1.';
  bool get supportsRecovery => records is ModelSettingsRecoveryStorage;

  /// A confirmation snapshot, never permission to replace a newer record.
  String? unreadableActiveRecord() {
    final storage = records;
    if (storage is! ModelSettingsRecoveryStorage) return null;
    final raw = storage.rawModelSettingsForRecovery();
    if (raw == null) return null;
    if (raw.length > 65536) {
      throw const FormatException(
        'Unreadable settings exceed the recovery limit.',
      );
    }
    try {
      _decodeActive(raw);
      return null;
    } on FormatException {
      return raw;
    } on TypeError {
      return raw;
    }
  }

  static void validateRecoveryBackup(String key, String value) {
    if (value.length > 400000) {
      throw const FormatException(
        'Settings recovery backup exceeds its limit.',
      );
    }
    final decoded = jsonDecode(value);
    rejectDuplicateJsonMembers(value);
    if (decoded is! Map<String, dynamic> ||
        decoded.length != 2 ||
        decoded['version'] is! int ||
        decoded['version'] != 1 ||
        decoded['raw'] is! String ||
        (decoded['raw'] as String).length > 65536 ||
        key !=
            '$recoveryPrefix${sha256.convert(utf8.encode(decoded['raw'] as String))}') {
      throw const FormatException('Invalid settings recovery backup.');
    }
  }

  Future<ActiveSettingsSnapshot> recoverActive({
    required String expectedRaw,
    required void Function() authorize,
  }) async {
    final storage = records;
    if (storage is! ModelSettingsRecoveryStorage) {
      throw StateError('Atomic settings recovery is unavailable.');
    }
    authorize();
    if (unreadableActiveRecord() != expectedRaw) {
      throw StateError('Unreadable settings changed.');
    }
    final backupKey =
        '$recoveryPrefix${sha256.convert(utf8.encode(expectedRaw))}';
    final backup = jsonEncode({'version': 1, 'raw': expectedRaw});
    final previous = storage.getString(backupKey);
    if (previous != null && previous != backup) {
      throw StateError('Retained settings backup does not match.');
    }
    const config = LocalModelConfig(disablePrototypeEdits: true);
    final value = _encodeActive(config);
    await storage.commitRecords(
      expected: {activeKey: expectedRaw, backupKey: previous},
      updates: {backupKey: backup, activeKey: value},
      authorize: authorize,
    );
    return (config: config, record: value);
  }

  static String _encodeActive(LocalModelConfig config) {
    config.endpoint;
    config.validateChatLimit();
    return jsonEncode({
      'baseUrl': config.baseUrl,
      'model': config.model,
      'chatOutputTokens': config.chatOutputTokens,
      if (config.disablePrototypeEdits) 'disablePrototypeEdits': true,
    });
  }

  /// Dialog saves compare against their own last confirmed snapshot. A later
  /// read could belong to a competing writer, so return only our written bytes.
  Future<ActiveSettingsSnapshot> saveExpected(
    LocalModelConfig config, {
    required String? expectedRecord,
    required void Function() authorize,
  }) async {
    final value = _encodeActive(config);
    final storage = records;
    try {
      if (storage.getString(activeKey) != expectedRecord) {
        throw StateError('Saved model settings changed.');
      }
      if (storage is ConditionalRecordStorage) {
        await storage.commitRecords(
          expected: {activeKey: expectedRecord},
          updates: {activeKey: value},
          authorize: authorize,
        );
      } else {
        // Legacy adapters can only compare immediately before publication.
        authorize();
        if (!await storage.setString(activeKey, value)) {
          throw StateError('Unable to save local model settings.');
        }
      }
    } on FormatException {
      // Storage failures must not be reported as invalid user input.
      throw StateError('Saved model settings could not be confirmed.');
    }
    return (config: config, record: value);
  }

  Future<void> save(LocalModelConfig config) async {
    if (!await records.setString(activeKey, _encodeActive(config))) {
      throw StateError('Unable to save local model settings.');
    }
  }
}
