// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'model_settings_store.dart';
import 'record_storage.dart';
import 'studio_database.dart';

import '../models/chat_message.dart';
import '../models/local_model_config.dart';
import '../models/structured_proposal_json.dart';
import '../models/model_connection_preset.dart';

/// A changed durable history is never silently merged into an old request.
class ConversationChanged implements Exception {
  const ConversationChanged();
}

/// Exact saved inputs for one request. An explicit project preset is already
/// a complete snapshot, independent of global settings and the preset library.
class ChatRequestConnection {
  ChatRequestConnection._(this.config, this._expected);
  final LocalModelConfig config;
  final Map<String, String?> _expected;
}

class ConversationStore {
  ConversationStore(this.records);
  ConversationStore.fromPreferences(SharedPreferences preferences)
    : this(PreferenceRecords(preferences));
  final RecordStorage records;

  static const historyPrefix = 'studio.chat.v1.';

  /// Only explicit opens refresh the snapshot. Writes and retries continue
  /// to compare against the exact history that the original screen saw.
  Future<void>? refreshHistory(String projectId) {
    final storage = records;
    return storage is ProjectChatHistoryStorage
        ? storage.refreshProjectChatHistory('$historyPrefix$projectId')
        : null;
  }

  List<ChatMessage> load(String projectId) {
    final raw = records.getString('$historyPrefix$projectId');
    if (raw == null) return [];
    final value = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    return (value as List)
        .map((m) => ChatMessage.fromJson(Map<String, dynamic>.from(m as Map)))
        .toList();
  }

  /// Capture the exact bytes paired with the decoded screen snapshot.
  ({List<ChatMessage> messages, String? record}) loadForUpdate(
    String projectId,
  ) {
    final key = '$historyPrefix$projectId';
    final raw = records.getString(key);
    final messages = load(projectId); // Preserve injected load behavior.
    if (records.getString(key) != raw) throw const ConversationChanged();
    return (messages: messages, record: raw);
  }

  String _encode(List<ChatMessage> messages) =>
      jsonEncode(messages.map((message) => message.toJson()).toList());

  /// Replace only the history originally loaded or committed by this owner.
  /// The returned bytes are this write's baseline, never a later competing read.
  /// Atomic exclusion requires conditional storage; legacy adapters retain save.
  Future<String> saveExpected(
    String projectId,
    List<ChatMessage> messages, {
    required String? expectedRecord,
    ChatRequestConnection? promptConnection,
  }) async {
    final key = '$historyPrefix$projectId';
    // A completed reply or a save retry belongs to the original request,
    // even if the project now uses a different connection.
    final expected = {key: expectedRecord, ...?promptConnection?._expected};
    _checkCached(expected);
    final encoded = _encode(messages);
    final storage = records;
    if (storage is ConditionalRecordStorage) {
      await storage.commitRecords(
        expected: expected,
        updates: {key: encoded},
        authorize: () {},
      );
    } else {
      await save(projectId, messages); // Keep legacy injected save overrides.
    }
    return encoded;
  }

  void _checkCached(Map<String, String?> expected) {
    if (expected.entries.any((e) => records.getString(e.key) != e.value)) {
      throw const ConversationChanged();
    }
  }

  ChatRequestConnection requestConnection(
    String projectId,
    ModelConnectionPreset? preset,
  ) {
    final key = '$selectionPrefix$projectId';
    final expected = {
      key: records.getString(key),
      if (preset == null)
        ModelSettingsStore.activeKey: records.getString(
          ModelSettingsStore.activeKey,
        ),
    };
    checkConnection(projectId, preset);
    final config = preset?.config ?? ModelSettingsStore(records).load();
    _checkCached(expected);
    return ChatRequestConnection._(config, expected);
  }

  /// Saving the prompt and notifying listeners can outlive a connection.
  /// Compare the accepted history and route again without writing either.
  Future<void> verifyDispatch(
    String projectId,
    String acceptedRecord,
    ChatRequestConnection connection,
  ) async {
    final expected = {
      '$historyPrefix$projectId': acceptedRecord,
      ...connection._expected,
    };
    _checkCached(expected);
    final storage = records;
    if (storage is ConditionalRecordStorage) {
      await storage.commitRecords(
        expected: expected,
        updates: const {},
        authorize: () {},
      );
    }
  }

  /// Provider construction and notifications can synchronously change the
  /// session after the read-only transaction, before the stream is started.
  void checkCachedDispatch(
    String projectId,
    String acceptedRecord,
    ChatRequestConnection connection,
  ) {
    _checkCached({
      '$historyPrefix$projectId': acceptedRecord,
      ...connection._expected,
    });
  }

  Future<void> save(String projectId, List<ChatMessage> messages) async {
    if (!await records.setString(
      '$historyPrefix$projectId',
      _encode(messages),
    )) {
      throw StateError('Conversation could not be saved.');
    }
  }

  static const selectionPrefix = 'studio.chatConnection.v1.';

  ModelConnectionPreset? loadConnection(String projectId) {
    final raw = records.getString('$selectionPrefix$projectId');
    return raw == null ? null : decodeConnection(raw);
  }

  static ModelConnectionPreset? decodeConnection(String raw) {
    if (raw.length > 8192) {
      throw const FormatException('Saved chat connection exceeds the limit.');
    }
    final data = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    if (data is! Map<String, dynamic> ||
        data.length != 2 ||
        data['version'] is! int ||
        data['version'] != 1 ||
        !data.containsKey('preset')) {
      throw const FormatException('Invalid saved chat connection.');
    }
    return data['preset'] == null
        ? null
        : ModelConnectionPreset.fromJson(data['preset']);
  }

  static String _encodeConnection(ModelConnectionPreset? preset) =>
      jsonEncode({'version': 1, 'preset': preset?.toJson()});

  void checkConnection(String projectId, ModelConnectionPreset? expected) {
    if (_encodeConnection(loadConnection(projectId)) !=
        _encodeConnection(expected)) {
      throw StateError('Chat connection changed. Reopen before retrying.');
    }
  }

  Future<void> saveConnection(
    String projectId,
    ModelConnectionPreset? preset, {
    required ModelConnectionPreset? expected,
  }) async {
    final key = '$selectionPrefix$projectId';
    final raw = records.getString(key);
    checkConnection(projectId, expected);
    final value = _encodeConnection(preset);
    // Encoding expansion must obey the same bound as the reader.
    decodeConnection(value);
    final storage = records;
    if (storage is ConditionalRecordStorage) {
      await storage.commitRecords(
        expected: {key: raw},
        updates: {key: value},
        authorize: () {},
      );
    } else if (!await storage.setString(key, value)) {
      throw StateError('Chat connection could not be saved.');
    }
  }

  static Future<ConversationStore> open() async =>
      ConversationStore(await StudioDatabase.open());
}
