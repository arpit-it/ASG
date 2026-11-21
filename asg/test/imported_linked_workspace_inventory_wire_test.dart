// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_linked_workspace_inventory_intent.dart';
import 'package:asg/models/imported_workspace_inventory_observation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_index_wire_test.dart'
    show linkedRequest, linkedObservationData;
import 'imported_workspace_inventory_observation_test.dart'
    show inventoryObservationData;

ImportedIndexObservation linkedInventoryIndex(
  ImportedIndexReadRequest r, {
  bool missing = false,
}) => ImportedIndexObservation.fromJson(
  jsonEncode({
    ...linkedObservationData(r),
    'index_byte_length': 400,
    'entries': [
      {'path': 'lib/main.dart', 'mode': '100644', 'oid': 'b' * 40},
      if (missing)
        {'path': 'lib/missing.dart', 'mode': '100644', 'oid': 'c' * 40},
    ],
  }),
  request: r,
);
ImportedWorkspaceInventoryRequest linkedInventoryRequest({
  bool missing = false,
}) {
  final r = linkedRequest();
  return ImportedWorkspaceInventoryRequest.linked(
    intent: ImportedLinkedWorkspaceInventoryIntent(
      indexRequest: r,
      indexObservation: linkedInventoryIndex(r, missing: missing),
      scopes: ['lib'],
      inventoryId: 'd' * 32,
    ),
  );
}

Map<String, Object?> linkedInventoryObservationData(
  ImportedWorkspaceInventoryRequest r, {
  bool missing = false,
}) => {
  ...inventoryObservationData(r),
  'version': 2,
  'layout_profile': ImportedLinkedWorkspaceInventoryIntent.profile,
  'metadata_root': r.roots!.metadataRoot,
  'layout_acquisition':
      (jsonDecode(r.requestJson) as Map<String, dynamic>)['layout_acquisition'],
  'common_objects': 'unknown',
  if (missing) 'index_paths_not_seen': ['lib/missing.dart'],
};
void main() {
  test('linked roundtrip binds current parents roots proof and complete missing names without authority', () {
    final r = linkedInventoryRequest(missing: true);
    expect(
      ImportedWorkspaceInventoryRequest.restore(r.requestJson).matches(r),
      true,
    );
    final value = ImportedWorkspaceInventoryObservation.fromJson(
      jsonEncode(linkedInventoryObservationData(r, missing: true)),
      request: r,
    );
    value.verifyIndex(
      r,
      linkedRequest(),
      linkedInventoryIndex(linkedRequest(), missing: true),
    );
    expect(r.directDirectory || value.directDirectory, false);
    expect(value.linkedAcquisition!.gitfileHash, r.acquisition!.gitfileHash);
    expect(value.indexPathsNotSeen, ['lib/missing.dart']);
    expect(value.commonObjects, 'unknown');
    expect(
      value.authorizesMutation ||
          value.authorizesCommit ||
          value.repositoryAuthenticated,
      false,
    );
    expect(() => value.files.clear(), throwsUnsupportedError);
  });
  test('request rejects downgrade malformed proof aliases extension and duplicate keys', () {
    final r = linkedInventoryRequest(),
        d = jsonDecode(
          linkedInventoryRequest().requestJson,
        ) as Map<String, dynamic>;
    for (final patch in <Map<String, Object?>>[
      {'version': 1},
      {'version': 2.0},
      {'layout_profile': 'other'},
      {'metadata_root': r.root},
      {'layout_acquisition': null},
      {'extra': false},
      {
        'scope_paths': ['lib', 'LIB'],
      },
    ]) {
      expect(
        () => ImportedWorkspaceInventoryRequest.restore(
          jsonEncode({...d, ...patch}),
        ),
        throwsFormatException,
      );
    }
    expect(
      () => ImportedWorkspaceInventoryRequest.restore(
        r.requestJson.replaceFirst(
          '"version":2',
          '"vers\\u0069on":2,"version":2',
        ),
      ),
      throwsFormatException,
    );
  });
  test('reply rejects foreign proof roots identity versions and authority', () {
    final r = linkedInventoryRequest(),
        d = linkedInventoryObservationData(linkedInventoryRequest());
    final proof = Map<String, dynamic>.from(d['layout_acquisition']! as Map);
    for (final patch in <Map<String, Object?>>[
      {'version': 1},
      {'version': 2.0},
      {'layout_profile': 'other'},
      {'metadata_root': '/other/private'},
      {
        'layout_acquisition': {...proof, 'backlink_sha256': 'a' * 64},
      },
      {'layout_acquisition': null},
      {'common_objects': 'verified'},
      {'request_sha256': 'a' * 64},
      {'repository_authenticated': true},
      {'mutation_authorized': true},
      {'extra': false},
      {'index_byte_length': 401},
    ]) {
      expect(
        () => ImportedWorkspaceInventoryObservation.fromJson(
          jsonEncode({...d, ...patch}),
          request: r,
        ),
        throwsFormatException,
      );
    }
  });
  test(
    'every nonobserved status clears index scope file missing and marker facts',
    () {
      final r = linkedInventoryRequest();
      for (final (status, reason) in [
        ('unsupported', 'unsupported_layout'),
        ('invalid', 'bounds'),
        ('changed', 'changed'),
        ('unavailable', 'unavailable'),
        ('stopped', 'stopped'),
      ]) {
        final d = {
          ...linkedInventoryObservationData(r),
          'status': status,
          'reason': reason,
          'layout_acquisition': null,
          'index_sha256': null,
          'index_byte_length': null,
          'scope_paths': <String>[],
          'files': <Object?>[],
          'index_paths_not_seen': <String>[],
        };
        final value = ImportedWorkspaceInventoryObservation.fromJson(
          jsonEncode(d),
          request: r,
        );
        value.verifyIndex(
          r,
          linkedRequest(),
          linkedInventoryIndex(linkedRequest()),
        );
        expect(value.observed, false);
        expect(value.linkedAcquisition, null);
        for (final patch in <Map<String, Object?>>[
          {
            'layout_acquisition': linkedInventoryObservationData(
              r,
            )['layout_acquisition'],
          },
          {'index_sha256': r.indexHash},
          {'index_byte_length': r.indexByteLength},
          {
            'scope_paths': ['lib'],
          },
          {'files': linkedInventoryObservationData(r)['files']},
          {
            'index_paths_not_seen': ['lib/missing.dart'],
          },
        ]) {
          expect(
            () => ImportedWorkspaceInventoryObservation.fromJson(
              jsonEncode({...d, ...patch}),
              request: r,
            ),
            throwsFormatException,
          );
        }
      }
    },
  );
  test('independent current index check rejects false membership omitted missing names and foreign parents', () {
    final r = linkedInventoryRequest(missing: true), index = linkedRequest();
    final baseline = linkedInventoryIndex(index, missing: true),
        correct = linkedInventoryObservationData(r, missing: true);
    for (final patch in <Map<String, Object?>>[
      {'index_paths_not_seen': <String>[]},
      {
        'files': [
          {'path': 'lib/main.dart', 'index_declaration': 'not_declared'},
          {'path': 'lib/new.dart', 'index_declaration': 'not_declared'},
        ],
      },
      {
        'index_paths_not_seen': ['lib/foreign.dart'],
      },
    ]) {
      final value = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode({...correct, ...patch}),
        request: r,
      );
      expect(
        () => value.verifyIndex(r, index, baseline),
        throwsFormatException,
      );
    }
    final value = ImportedWorkspaceInventoryObservation.fromJson(
      jsonEncode(correct),
      request: r,
    );
    expect(
      () => value.verifyIndex(r, linkedRequest(nonce: 'c'), baseline),
      throwsFormatException,
    );
  });
  test(
    'reply cannot widen scopes or cross exact component spelling boundaries',
    () {
      final r = linkedInventoryRequest(),
          d = linkedInventoryObservationData(linkedInventoryRequest());
      for (final patch in <Map<String, Object?>>[
        {
          'scope_paths': ['.'],
        },
        {
          'files': [
            {'path': 'library/outside', 'index_declaration': 'not_declared'},
          ],
        },
        {
          'files': [
            {'path': 'lib/A', 'index_declaration': 'not_declared'},
            {'path': 'lib/a', 'index_declaration': 'not_declared'},
          ],
        },
      ]) {
        expect(
          () => ImportedWorkspaceInventoryObservation.fromJson(
            jsonEncode({...d, ...patch}),
            request: r,
          ),
          throwsFormatException,
        );
      }
    },
  );
}
