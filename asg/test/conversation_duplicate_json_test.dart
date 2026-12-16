// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/chat_message.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    throw StateError('Unexpected write');
  }
}

void main() {
  final message = ChatMessage(
    role: 'assistant',
    content: 'Plan',
    planContext: 'Context',
  );
  final encoded = jsonEncode(message.toJson());
  for (final member in ['role', 'content', 'planContext', r'ro\u006ce']) {
    for (final action in ['load', 'loadForUpdate']) {
      test('duplicate $member refuses $action with records retained', () {
        final records = Records();
        records.values['studio.chat.v1.project'] =
            '[${encoded.replaceFirst('{', '{"$member":"conflicting",')}]';
        final before = Map.of(records.values);
        final store = ConversationStore(records);
        expect(
          () => action == 'load'
              ? store.load('project')
              : store.loadForUpdate('project'),
          throwsFormatException,
        );
        expect(records.values, before);
        expect(records.writes, 0);
      });
    }
  }
  test('separate messages and quoted JSON retain exact snapshot pairing', () {
    final records = Records();
    final messages = [
      message,
      ChatMessage(role: 'user', content: '{"role":"user","role":"assistant"}'),
    ];
    final raw = jsonEncode(messages.map((m) => m.toJson()).toList());
    records.values['studio.chat.v1.project'] = raw;
    final before = Map.of(records.values);
    final store = ConversationStore(records);
    expect(
      store.load('project').map((m) => m.toJson()).toList(),
      messages.map((m) => m.toJson()).toList(),
    );
    final loaded = store.loadForUpdate('project');
    expect(loaded.record, raw);
    expect(
      loaded.messages.map((m) => m.toJson()).toList(),
      messages.map((m) => m.toJson()).toList(),
    );
    expect(store.load('missing'), isEmpty);
    expect(records.values, before);
    expect(records.writes, 0);
  });
}
