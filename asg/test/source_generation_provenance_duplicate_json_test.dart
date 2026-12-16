// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    values[key] = value;
    return true;
  }
}

void main() {
  final project = GeneratedProject(
    directory: '/supplied',
    sdk: '/supplied/sdk',
    python: 'python3',
    confined: true,
    checkpointVersion: 1,
    phase: SourceGenerationPhase.failed,
    steps: const [
      GenerationStep(operation: 'resolve', exitCode: 0, output: 'passed'),
      GenerationStep(
        operation: 'analyze',
        exitCode: 1,
        output: 'supplied failure',
      ),
    ],
    sources: {'lib/main.dart': 'a' * 64},
    sourceRequest: const ModelRequestProvenance(
      model: 'selected {"model":"a","model":"b"}',
      outputTokens: 4096,
    ),
  );
  final clean = jsonEncode({
    ...project.toJson(),
    'buildHistoryVersion': 1,
    'buildHistory': [
      {'recordedAt': null, 'project': project.toJson()},
    ],
  });
  for (final member in ['model', r'mo\u0064el']) {
    for (final action in ['load', 'history', 'save']) {
      test('$member refuses $action', () async {
        final records = Records();
        records.values['studio.generation.v1.project'] = clean.replaceRange(
          action == 'history'
              ? clean.lastIndexOf('"model":')
              : clean.indexOf('"model":'),
          (action == 'history'
                  ? clean.lastIndexOf('"model":')
                  : clean.indexOf('"model":')) +
              8,
          '"$member":"conflicting","model":',
        );
        final before = Map.of(records.values);
        final store = SourceGenerationStore(records);
        if (action == 'load') {
          expect(() => store.load('project'), throwsFormatException);
        } else if (action == 'history') {
          expect(() => store.history('project'), throwsFormatException);
        } else {
          await expectLater(
            store.save('project', project),
            throwsFormatException,
          );
        }
        expect(records.values, before);
        expect(records.writes, 0);
      });
    }
  }
  test('valid quoted provenance and explicit update compatible', () async {
    final records = Records();
    records.values['studio.generation.v1.project'] = clean;
    final store = SourceGenerationStore(records);
    expect(
      store.load('project')!.sourceRequest!.toJson(),
      project.sourceRequest!.toJson(),
    );
    expect(
      store.history('project').single.project.sourceRequest!.toJson(),
      project.sourceRequest!.toJson(),
    );
    await store.save('project', project);
    expect(records.writes, 1);
    expect(
      store.load('project')!.sourceRequest!.toJson(),
      project.sourceRequest!.toJson(),
    );
    expect(records.values['unrelated'], 'retained');
  });
}
