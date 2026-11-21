// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/imported_linked_workfile_intent.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_index_wire_test.dart' show linkedRequest;
import 'imported_linked_workfile_intent_test.dart' show observation;
import 'imported_workfile_comparison_test.dart'
    show workfileRequest, workfileObservationData;

ImportedWorkfileRequest linkedWorkfileRequest() {
  final r = linkedRequest();
  return ImportedWorkfileRequest.linked(
    intent: ImportedLinkedWorkfileIntent(
      indexRequest: r,
      indexObservation: observation(r),
      paths: ['lib/a.dart'],
      comparisonId: 'd' * 32,
    ),
  );
}

Map<String, Object?> linkedWorkfileData(ImportedWorkfileRequest r) => {
  ...workfileObservationData(r),
  'version': 2,
  'layout_profile': ImportedLinkedWorkfileIntent.profile,
  'metadata_root': r.roots!.metadataRoot,
  'layout_acquisition':
      (jsonDecode(r.requestJson) as Map<String, dynamic>)['layout_acquisition'],
  'repository_authenticated': false,
  'common_objects': 'unknown',
  'index_byte_length': r.indexByteLength,
};

void main() {
  test('linked wire retains exact profile proof and parent identities', () {
    final r = linkedWorkfileRequest();
    final restored = ImportedWorkfileRequest.restore(r.requestJson);
    expect(restored.matches(r), true);
    expect(restored.directDirectory, false);
    final value = ImportedWorkfileObservation.fromJson(
      jsonEncode(linkedWorkfileData(r)),
      request: r,
    );
    expect(value.observed, true);
    expect(value.directDirectory, false);
    expect(value.indexByteLength, r.indexByteLength);
    expect(value.linkedAcquisition!.gitfileHash, r.acquisition!.gitfileHash);
    expect(value.authorizesMutation || value.authorizesCommit, false);
    expect(
      () => ImportedHeadIndexRequest.create(
        workfileRequest: r,
        workfileObservation: value,
        readId: 'e' * 32,
      ),
      throwsFormatException,
    );
  });

  test('request profile cannot be downgraded extended or rewired', () {
    final r = linkedWorkfileRequest();
    final d = jsonDecode(r.requestJson) as Map<String, dynamic>;
    for (final patch in <Map<String, Object?>>[
      {'version': 1},
      {'version': 2.0},
      {'layout_profile': 'unknown'},
      {'metadata_root': r.root},
      {'layout_acquisition': null},
      {'extra': false},
    ]) {
      expect(
        () => ImportedWorkfileRequest.restore(jsonEncode({...d, ...patch})),
        throwsFormatException,
      );
    }
    expect(
      () => ImportedWorkfileRequest.restore(
        r.requestJson.replaceFirst('"version":2', '"version":2,"version":2'),
      ),
      throwsFormatException,
    );
  });

  test(
    'observations reject mismatched profile proof identity and authority',
    () {
      final r = linkedWorkfileRequest(),
          d = linkedWorkfileData(linkedWorkfileRequest());
      final proof = Map<String, dynamic>.from(d['layout_acquisition']! as Map);
      for (final patch in <Map<String, Object?>>[
        {'version': 1},
        {'metadata_root': '/different/private'},
        {'repository_authenticated': true},
        {'common_objects': 'verified'},
        {'index_byte_length': r.indexByteLength + 1},
        {
          'layout_acquisition': {...proof, 'gitfile_sha256': 'a' * 64},
        },
        {'request_sha256': 'a' * 64},
        {'mutation_authorized': true},
        {'layout_acquisition': null},
        {'extra': false},
      ]) {
        expect(
          () => ImportedWorkfileObservation.fromJson(
            jsonEncode({...d, ...patch}),
            request: r,
          ),
          throwsFormatException,
        );
      }
    },
  );

  test('refusal and Stop clear every acquired fact', () {
    final r = linkedWorkfileRequest();
    for (final status in ['refused', 'stopped']) {
      final d = {
        ...linkedWorkfileData(r),
        'status': status,
        'reason': status == 'stopped' ? 'stopped' : 'changed',
        'files': <Object?>[],
        'index_sha256': null,
        'layout_acquisition': null,
        'index_byte_length': null,
      };
      final value = ImportedWorkfileObservation.fromJson(
        jsonEncode(d),
        request: r,
      );
      expect(value.observed, false);
      expect(value.linkedAcquisition, null);
      for (final patch in <Map<String, Object?>>[
        {'layout_acquisition': linkedWorkfileData(r)['layout_acquisition']},
        {'index_byte_length': r.indexByteLength},
        {'index_sha256': r.indexHash},
        {'files': linkedWorkfileData(r)['files']},
      ]) {
        expect(
          () => ImportedWorkfileObservation.fromJson(
            jsonEncode({...d, ...patch}),
            request: r,
          ),
          throwsFormatException,
        );
      }
    }
  });

  test('legacy direct wire stays separate and rejects linked extras', () {
    final r = workfileRequest();
    expect(
      ImportedWorkfileRequest.restore(r.requestJson).directDirectory,
      true,
    );
    final d = workfileObservationData(r);
    expect(
      ImportedWorkfileObservation.fromJson(
        jsonEncode(d),
        request: r,
      ).directDirectory,
      true,
    );
    expect(
      () => ImportedWorkfileObservation.fromJson(
        jsonEncode({...d, 'metadata_root': '/private/index'}),
        request: r,
      ),
      throwsFormatException,
    );
  });
}
