// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_commit_relation.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/public_git_ref_local_source_selection.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_head_index_observation_test.dart'
    show headIndexRequest, headIndexObservationData;
import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

ImportedCommitRelationRequest relationRequest({String? publicOid}) {
  final h = headIndexRequest();
  return ImportedCommitRelationRequest.create(
    head: h,
    observation: ImportedHeadIndexObservation.fromJson(
      jsonEncode(headIndexObservationData(h)),
      request: h,
    ),
    publicSelection: PublicGitRefLocalSourceSelection.capture(
      publicLocalRecord(commit: publicOid),
      workspaceId: InspectedFolderStore.workspaceId('/project'),
    ),
  );
}

Map<String, Object?> relationReply(ImportedCommitRelationRequest r) => {
  'version': 1,
  'scope': 'imported-commit-relation-observation',
  'request_sha256': r.digest,
  'status': 'observed',
  'reason': null,
  'relationship': r.headOid == r.publicOid ? 'same_tip' : 'local_descendant',
  'common_oid': r.publicOid,
  'local_distance': r.headOid == r.publicOid ? 0 : 1,
  'historical_distance': 0,
  'commit_count': r.headOid == r.publicOid ? 1 : 2,
  'recorded_at': '2026-12-17T00:00:00Z',
  'repository_authenticated': false,
  'mutation_authorized': false,
  'ahead_behind': 'unknown',
};
void main() {
  test('request roundtrip preserves exact independently consented bytes', () {
    final r = relationRequest();
    expect(
      ImportedCommitRelationRequest.restore(r.requestJson).requestJson,
      r.requestJson,
    );
    expect(
      ImportedCommitRelationObservation.fromJson(
        jsonEncode(relationReply(r)),
        request: r,
      ).localDistance,
      1,
    );
  });
  test('foreign public workspace and unsafe declared references refuse', () {
    final h = headIndexRequest();
    expect(
      () => ImportedCommitRelationRequest.create(
        head: h,
        observation: ImportedHeadIndexObservation.fromJson(
          jsonEncode(headIndexObservationData(h)),
          request: h,
        ),
        publicSelection: PublicGitRefLocalSourceSelection.capture(
          publicLocalRecord(root: '/other'),
          workspaceId: InspectedFolderStore.workspaceId('/other'),
        ),
      ),
      throwsFormatException,
    );
    for (final ref in [
      'refs/heads/../x',
      'refs/heads/x.lock',
      'refs/heads/.x',
      'refs/heads/a//b',
    ]) {
      final d =
          jsonDecode(relationRequest().requestJson) as Map<String, dynamic>;
      d['head_form'] = 'symbolic';
      d['declared_ref'] = ref;
      expect(
        () => ImportedCommitRelationRequest.restore(jsonEncode(d)),
        throwsFormatException,
      );
    }
  });
  test('contradictory relationship claims and numeric versions refuse', () {
    final same = relationRequest(publicOid: 'a' * 40),
        different = relationRequest();
    for (final change in <Map<String, Object?>>[
      {
        'relationship': 'separate_complete_chains',
        'common_oid': null,
        'local_distance': null,
        'historical_distance': null,
      },
      {
        'relationship': 'local_descendant',
        'local_distance': 1,
        'commit_count': 2,
      },
      {
        'relationship': 'linear_fork',
        'local_distance': 1,
        'historical_distance': 1,
        'commit_count': 3,
      },
      {'commit_count': 2},
      {'version': 1.0},
      {'mutation_authorized': true},
      {'version': true},
    ]) {
      expect(
        () => ImportedCommitRelationObservation.fromJson(
          jsonEncode({...relationReply(same), ...change}),
          request: same,
        ),
        throwsFormatException,
      );
    }
    for (final change in <Map<String, Object?>>[
      {
        'relationship': 'separate_complete_chains',
        'common_oid': null,
        'local_distance': null,
        'historical_distance': null,
        'commit_count': 1,
      },
      {'common_oid': different.headOid},
      {
        'relationship': 'linear_fork',
        'historical_distance': 1,
        'common_oid': different.publicOid,
        'commit_count': 3,
      },
    ]) {
      expect(
        () => ImportedCommitRelationObservation.fromJson(
          jsonEncode({...relationReply(different), ...change}),
          request: different,
        ),
        throwsFormatException,
      );
    }
  });
  test(
    'unknown results cannot hide partial distances or extra private fields',
    () {
      final r = relationRequest();
      final unknown = {
        ...relationReply(r),
        'status': 'unknown',
        'reason': 'bounds',
        'relationship': 'unknown',
        'common_oid': null,
        'local_distance': null,
        'historical_distance': null,
        'commit_count': 0,
      };
      expect(
        ImportedCommitRelationObservation.fromJson(
          jsonEncode(unknown),
          request: r,
        ).observed,
        false,
      );
      for (final change in [
        {'local_distance': 0},
        {'private': 'CANARY'},
        {'request_sha256': 'f' * 64},
      ]) {
        expect(
          () => ImportedCommitRelationObservation.fromJson(
            jsonEncode({...unknown, ...change}),
            request: r,
          ),
          throwsFormatException,
        );
      }
      expect(
        () => ImportedCommitRelationObservation.fromJson(
          jsonEncode(unknown)
              .replaceFirst('"version":1', '"version":1,"version":1'),
          request: r,
        ),
        throwsFormatException,
      );
    },
  );
}
