// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/models/ask_conversation.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    throw StateError('Unexpected legacy write');
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    writes++;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('Conflict');
    }
    authorize();
    values.addAll(updates);
  }
}

void main() {
  final conversation = AskConversation(
    id: 'ask-1',
    messages: [
      ChatMessage(role: 'user', content: 'Question {"model":"a","model":"b"}'),
    ],
    connectionPreset: const ModelConnectionPreset(
      name: 'Saved',
      config: LocalModelConfig(model: 'selected'),
    ),
  );
  final clean = AskStore.encode([conversation]);
  final corruptions = {
    'wrapper': clean.replaceFirst('"version":', '"version":2,"version":'),
    'model': clean.replaceFirst('"model":', '"model":"conflicting","model":'),
    'escaped model': clean.replaceFirst(
      '"model":',
      r'"mo\u0064el":"conflicting","model":',
    ),
    'message role': clean.replaceFirst('"role":', '"role":"assistant","role":'),
  };
  for (final entry in corruptions.entries) {
    for (final action in ['load', 'save']) {
      test('${entry.key} refuses $action', () async {
        final records = Records();
        records.values[AskStore.key] = entry.value;
        final before = Map.of(records.values);
        final store = AskStore(records);
        if (action == 'load') {
          expect(store.load, throwsFormatException);
        } else {
          await expectLater(
            store.save([conversation], []),
            throwsFormatException,
          );
        }
        expect(records.values, before);
        expect(records.writes, 0);
      });
    }
  }
  test('quoted content and separate conversations retain explicit edit compatibility', () async {
    final other = AskConversation(
      id: 'ask-2',
      messages: conversation.messages,
      connectionPreset: conversation.connectionPreset,
    );
    final records = Records();
    records.values[AskStore.key] = AskStore.encode([conversation, other]);
    final store = AskStore(records);
    expect(store.load().map((c) => c.toJson()).toList(), [
      conversation.toJson(),
      other.toJson(),
    ]);
    await store.save([conversation, other], [other]);
    expect(store.load().single.toJson(), other.toJson());
    expect(records.values['unrelated'], 'retained');
    expect(records.writes, 1);
  });
}
