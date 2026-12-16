// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/model_profile_notes.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    throw StateError('Unexpected legacywrite');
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
  const preset = ModelConnectionPreset(
    name: 'Example {"model":"a","model":"b"}',
    config: LocalModelConfig(model: 'selected'),
    profileNotes: ModelProfileNotes(revision: 'declared'),
  );
  final clean = jsonEncode({'version': 1, 'preset': preset.toJson()});
  final corruptions = {
    'wrapper version': clean.replaceFirst(
      '"version":',
      '"version":2,"version":',
    ),
    'nested model': clean.replaceFirst(
      '"model":',
      '"model":"conflicting","model":',
    ),
    'escaped model': clean.replaceFirst(
      '"model":',
      r'"mo\u0064el":"conflicting","model":',
    ),
    'profile revision': clean.replaceFirst(
      '"revision":',
      '"revision":"conflicting","revision":',
    ),
  };
  for (final entry in corruptions.entries) {
    for (final action in ['load', 'save']) {
      test('${entry.key} refuses $action preserving exact records', () async {
        final records = Records();
        records.values['${ConversationStore.selectionPrefix}project'] =
            entry.value;
        final before = Map.of(records.values);
        final store = ConversationStore(records);
        if (action == 'load') {
          expect(() => store.loadConnection('project'), throwsFormatException);
        } else {
          await expectLater(
            store.saveConnection('project', null, expected: preset),
            throwsFormatException,
          );
        }
        expect(records.values, before);
        expect(records.writes, 0);
      });
    }
  }
  test('valid quoted JSON and separate selections preserve explicit save semantics', () async {
    final records = Records();
    records.values['${ConversationStore.selectionPrefix}project'] = clean;
    records.values['${ConversationStore.selectionPrefix}other'] = clean;
    final store = ConversationStore(records);
    expect(store.loadConnection('project')?.toJson(), preset.toJson());
    await store.saveConnection('project', null, expected: preset);
    expect(store.loadConnection('project'), isNull);
    expect(store.loadConnection('other')?.toJson(), preset.toJson());
    expect(records.values['unrelated'], 'retained');
    expect(records.writes, 1);
  });
}
