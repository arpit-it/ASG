// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/chat_message.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/record_storage.dart';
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
  const project = StudioProject(
    id: 'project',
    name: 'Example',
    description: 'Example',
    type: 'Flutter',
    platforms: ['Web'],
    location: '',
  );
  final records = Records();
  final starter = ApplicationStore(records).starter(project);
  const provenance = ModelRequestProvenance(
    model: 'selected {"model":"a","model":"b"}',
    outputTokens: 512,
  );
  final clean = jsonEncode({
    'definition': starter.toJson(),
    'messages': [
      ChatMessage(role: 'user', content: 'Question').toJson(),
      ChatMessage(
        role: 'assistant',
        content: 'Supplied answer',
        modelRequest: provenance,
      ).toJson(),
    ],
    'revision': 2,
  });
  for (final member in ['model', r'mo\u0064el']) {
    for (final action in ['load', 'loadForUpdate']) {
      test('$member refuses $action', () {
        final records = Records();
        records.values['studio.application.v1.project'] = clean.replaceFirst(
          '"model":',
          '"$member":"conflicting","model":',
        );
        final before = Map.of(records.values);
        final store = ApplicationStore(records);
        expect(
          () => action == 'load'
              ? store.load(project)
              : store.loadForUpdate(project),
          throwsFormatException,
        );
        expect(records.values, before);
        expect(records.writes, 0);
      });
    }
  }
  test('valid quoted provenance retains snapshot pairing', () {
    final records = Records();
    records.values['studio.application.v1.project'] = clean;
    final store = ApplicationStore(records);
    expect(
      store.load(project).messages.last.modelRequest!.toJson(),
      provenance.toJson(),
    );
    final result = store.loadForUpdate(project);
    expect(result.record, clean);
    expect(
      result.state.messages.last.modelRequest!.toJson(),
      provenance.toJson(),
    );
    expect(records.writes, 0);
  });
}
