// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/imported_linked_head_index_intent.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_head_index_observation_test.dart'
    show headIndexRequest, headIndexObservationData;
import 'imported_linked_head_index_intent_test.dart' show parent, value;

ImportedHeadIndexRequest linkedHeadRequest() => ImportedHeadIndexRequest.linked(
  intent: ImportedLinkedHeadIndexIntent(
    workfileRequest: parent(),
    workfileObservation: value(parent()),
    commonRoot: '/common',
    readId: 'f' * 32,
  ),
);
Map<String, Object?> linkedHeadData(ImportedHeadIndexRequest r) => {
  ...headIndexObservationData(r),
  'version': 4,
  'layout_profile': ImportedLinkedHeadIndexIntent.profile,
  'metadata_root': r.linkedRoots!.metadataRoot,
  'common_root': r.commonRoot,
  'index_byte_length': r.indexByteLength,
  'layout_acquisition': {
    ...(jsonDecode(r.requestJson) as Map<String, dynamic>)['layout_acquisition']
        as Map,
    'commondir_sha256': sha256.convert(utf8.encode('../..\n')).toString(),
    'commondir_byte_length': 6,
  },
};
void main() {
  test(
    'three-root wire roundtrips parent identity and literal common proof',
    () {
      final r = linkedHeadRequest(),
          restored = ImportedHeadIndexRequest.restore(
            linkedHeadRequest().requestJson,
          );
      expect(restored.matches(r), true);
      expect(restored.directDirectory, false);
      final o = ImportedHeadIndexObservation.fromJson(
        jsonEncode(linkedHeadData(r)),
        request: r,
      );
      expect(o.directDirectory, false);
      expect(o.observed, true);
      expect(o.linkedAcquisition!.commondirByteLength, 6);
      expect(
        o.linkedAcquisition!.layout.gitfileHash,
        r.linkedAcquisition!.gitfileHash,
      );
      expect(o.objectAcquisition!.wholePackIntegrityVerified, false);
      expect(
        o.repositoryAuthenticated || o.authorizesMutation || o.authorizesCommit,
        false,
      );
      expect(
        ImportedHeadIndexObservation.fromJson(
          o.recordJson,
          request: restored,
        ).recordJson,
        o.recordJson,
      );
    },
  );
  test(
    'request rejects downgrades extensions root rewiring and duplicate members',
    () {
      final r = linkedHeadRequest(),
          d = jsonDecode(
            linkedHeadRequest().requestJson,
          ) as Map<String, dynamic>;
      for (final patch in <Map<String, Object?>>[
        {'version': 2},
        {'version': 3.0},
        {'layout_profile': 'unknown'},
        {'metadata_root': '/other/worktrees/owned'},
        {'common_root': '/other'},
        {'common_root': '/trusted'},
        {'common_root': r.root},
        {'layout_acquisition': null},
        {'extra': false},
        {'object_profile': 'unknown'},
      ]) {
        expect(
          () => ImportedHeadIndexRequest.restore(jsonEncode({...d, ...patch})),
          throwsFormatException,
        );
      }
      expect(
        () => ImportedHeadIndexRequest.restore(
          r.requestJson.replaceFirst('"version":3', '"version":3,"version":3'),
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'observations reject foreign proof roots index authority and derived facts',
    () {
      final r = linkedHeadRequest(), d = linkedHeadData(linkedHeadRequest());
      final proof = Map<String, Object?>.from(d['layout_acquisition']! as Map);
      for (final patch in <Map<String, Object?>>[
        {'version': 3},
        {'version': 4.0},
        {'metadata_root': '/other/worktrees/owned'},
        {'common_root': '/different'},
        {'layout_profile': 'unknown'},
        {'index_byte_length': r.indexByteLength + 1},
        {'layout_acquisition': null},
        {
          'layout_acquisition': {...proof, 'commondir_sha256': 'a' * 64},
        },
        {
          'layout_acquisition': {...proof, 'commondir_byte_length': 5},
        },
        {
          'layout_acquisition': {...proof, 'extra': false},
        },
        {
          'layout_acquisition': {...proof, 'gitfile_sha256': 'a' * 64},
        },
        {'request_sha256': 'a' * 64},
        {'repository_authenticated': true},
        {'mutation_authorized': true},
        {'common_objects': 'verified'},
        {'extra': null},
        {
          'files': [
            for (final f in d['files']! as List)
              {...f as Map, 'index_matches_tree': false},
          ],
        },
      ]) {
        expect(
          () => ImportedHeadIndexObservation.fromJson(
            jsonEncode({...d, ...patch}),
            request: r,
          ),
          throwsFormatException,
        );
      }
    },
  );
  test('missing LF common declaration needs its exact known fingerprint', () {
    final r = linkedHeadRequest(), d = linkedHeadData(linkedHeadRequest());
    d['layout_acquisition'] = {
      ...d['layout_acquisition']! as Map,
      'commondir_sha256': sha256.convert(utf8.encode('../..')).toString(),
      'commondir_byte_length': 5,
    };
    expect(
      ImportedHeadIndexObservation.fromJson(
        jsonEncode(d),
        request: r,
      ).linkedAcquisition!.commondirByteLength,
      5,
    );
  });
  test('refusal and Stop retain only literal envelope and clear all acquired facts', () {
    final r = linkedHeadRequest();
    for (final status in ['refused', 'stopped']) {
      final d = {
        ...linkedHeadData(r),
        'status': status,
        'reason': status == 'stopped' ? 'stopped' : 'changed',
        'acquisition': null,
        'reference_acquisition': null,
        'object_acquisition': null,
        'head_form': null,
        'declared_ref': null,
        'head_oid': null,
        'tree_oid': null,
        'index_sha256': null,
        'object_count': 0,
        'object_bytes': 0,
        'files': <Object?>[],
        'layout_acquisition': null,
        'index_byte_length': null,
      };
      final o = ImportedHeadIndexObservation.fromJson(
        jsonEncode(d),
        request: r,
      );
      expect(o.observed, false);
      expect(o.directDirectory, false);
      expect(o.linkedAcquisition, null);
      for (final patch in <Map<String, Object?>>[
        {'index_byte_length': r.indexByteLength},
        {'layout_acquisition': linkedHeadData(r)['layout_acquisition']},
        {'object_acquisition': linkedHeadData(r)['object_acquisition']},
        {'files': linkedHeadData(r)['files']},
      ]) {
        expect(
          () => ImportedHeadIndexObservation.fromJson(
            jsonEncode({...d, ...patch}),
            request: r,
          ),
          throwsFormatException,
        );
      }
    }
  });
  test(
    'legacy direct requests and dated records preserve original wire shape',
    () {
      final r = headIndexRequest(),
          o = ImportedHeadIndexObservation.fromJson(
            jsonEncode(headIndexObservationData(headIndexRequest())),
            request: headIndexRequest(),
          );
      expect(r.directDirectory && o.directDirectory, true);
      expect(
        ImportedHeadIndexRequest.restore(r.requestJson).requestJson,
        r.requestJson,
      );
      expect(
        ImportedHeadIndexObservation.fromJson(
          o.recordJson,
          request: r,
        ).recordJson,
        o.recordJson,
      );
      expect(jsonDecode(r.requestJson), isNot(contains('common_root')));
      expect(jsonDecode(o.recordJson), isNot(contains('layout_acquisition')));
    },
  );
}
