// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../models/ask_conversation.dart';
import '../models/local_model_config.dart';
import '../models/structured_proposal_json.dart';
import 'model_settings_store.dart';
import 'record_storage.dart';

typedef AskGlobalConnection = ({LocalModelConfig config, String? raw});

class AskStore {
  AskStore(this.records);
  final RecordStorage records;
  static const key = 'studio.ask.v1';

  static List<AskConversation> decode(String? raw) {
    if (raw == null) return [];
    final data = jsonDecode(raw);
    rejectDuplicateJsonMembers(raw);
    if (data is! Map ||
        data['version'] != 1 ||
        data['conversations'] is! List) {
      throw const FormatException('Invalid Ask history.');
    }
    final conversations = (data['conversations'] as List)
        .map(
          (c) => AskConversation.fromJson(Map<String, dynamic>.from(c as Map)),
        )
        .toList();
    if (conversations.map((c) => c.id).toSet().length != conversations.length) {
      throw const FormatException('Invalid Ask history.');
    }
    return List.unmodifiable(conversations);
  }

  // Only a deliberate open can replace the snapshot behind a pending question.
  // Save and retry must still compare against the original conversation.
  Future<void>? refreshHistory() {
    final storage = records;
    return storage is AskHistoryStorage ? storage.refreshAskHistory() : null;
  }

  List<AskConversation> load() => decode(records.getString(key));

  static String encode(List<AskConversation> history) => jsonEncode({
    'version': 1,
    'conversations': history.map((c) => c.toJson()).toList(),
  });

  String? _matchingHistory(List<AskConversation> before) {
    final raw = records.getString(key);
    if (encode(decode(raw)) != encode(before)) {
      throw StateError('Ask history changed. Reopen before saving.');
    }
    return raw;
  }

  AskGlobalConnection captureGlobal() {
    final raw = records.getString(ModelSettingsStore.activeKey);
    final config = ModelSettingsStore(records).load();
    if (records.getString(ModelSettingsStore.activeKey) != raw) {
      throw StateError('Model settings changed.');
    }
    return (config: config, raw: raw);
  }

  /// Capture the original destination once. Each verification checks durable
  /// records without writing and returns a guard for the final synchronous gap.
  Future<void Function()> Function() captureDispatch(
    List<AskConversation> history, {
    required AskGlobalConnection? global,
    required bool retry,
  }) {
    final storage = records;
    final expected = {
      key: _matchingHistory(history),
      // Legacy session adapters keep the initial question's pre-save snapshot.
      // A saved conversation preset is independent of both settings records.
      if (global != null && (retry || storage is ConditionalRecordStorage))
        ModelSettingsStore.activeKey: global.raw,
    };
    void check() {
      if (expected.entries.any((e) => storage.getString(e.key) != e.value)) {
        throw StateError('Saved Ask request changed.');
      }
    }

    return () async {
      check();
      if (storage is ConditionalRecordStorage) {
        await storage.commitRecords(
          expected: expected,
          updates: const {},
          authorize: check,
        );
      }
      return check;
    };
  }

  Future<void> save(
    List<AskConversation> before,
    List<AskConversation> after,
  ) async {
    final raw = _matchingHistory(before);
    final next = encode(after);
    decode(next);
    final storage = records;
    if (storage is ConditionalRecordStorage) {
      await storage.commitRecords(
        expected: {key: raw},
        updates: {key: next},
        authorize: () {},
      );
    } else if (!await storage.setString(key, next)) {
      throw StateError('Ask history could not be saved.');
    }
  }
}
