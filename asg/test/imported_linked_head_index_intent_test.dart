// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/imported_linked_head_index_intent.dart';
import 'package:asg/models/imported_linked_workfile_intent.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_index_wire_test.dart' show linkedRequest;
import 'imported_linked_workfile_intent_test.dart' show observation;
import 'imported_linked_workfile_wire_test.dart' show linkedWorkfileData;
import 'imported_workfile_comparison_test.dart'
    show workfileRequest, workfileObservationData;

ImportedWorkfileRequest parent({
  String metadata = '/common/worktrees/owned',
  String nonce = 'd',
}) {
  final r = linkedRequest(metadata: metadata);
  return ImportedWorkfileRequest.linked(
    intent: ImportedLinkedWorkfileIntent(
      indexRequest: r,
      indexObservation: observation(r),
      paths: ['test/z.dart', 'lib/a.dart'],
      comparisonId: nonce * 32,
    ),
  );
}

Map<String, Object?> data(ImportedWorkfileRequest r) => {
  ...linkedWorkfileData(r),
  'files': [
    for (final f in r.files)
      {
        'path': f.path,
        'byte_length': 5,
        'sha256': 'e' * 64,
        'raw_blob': f.oid,
        'executable': f.mode == '100755',
        'raw_blob_matches': true,
        'executable_matches': true,
      },
  ],
};

ImportedWorkfileObservation value(
  ImportedWorkfileRequest r, [
  Map<String, Object?>? patch,
]) => ImportedWorkfileObservation.fromJson(
  jsonEncode({...data(r), ...?patch}),
  request: r,
);

ImportedLinkedHeadIndexIntent capture(
  ImportedWorkfileRequest r,
  ImportedWorkfileObservation v, {
  String common = '/common',
  String nonce = 'f',
}) => ImportedLinkedHeadIndexIntent(
  workfileRequest: r,
  workfileObservation: v,
  commonRoot: common,
  readId: nonce * 32,
);

void main() {
  test(
    'capture derives actual parent identities and retains three literal roots',
    () {
      final r = parent(), v = value(parent());
      final intent = capture(r, v);
      expect(intent.roots.root, r.root);
      expect(intent.roots.metadataRoot, '/common/worktrees/owned');
      expect(intent.commonRoot, '/common');
      expect(intent.workfileRequestDigest, r.digest);
      expect(
        intent.workfileObservationDigest,
        sha256.convert(utf8.encode(v.recordJson)).toString(),
      );
      expect(intent.indexHash, r.indexHash);
      expect(intent.indexByteLength, r.indexByteLength);
      expect(intent.acquisition.gitfileHash, r.acquisition!.gitfileHash);
      expect(intent.acquisition.backlinkHash, r.acquisition!.backlinkHash);
      expect(intent.files.map((f) => f.path), ['lib/a.dart', 'test/z.dart']);
      expect(intent.files.last.indexMode, '100755');
      expect(intent.files.last.workingExecutable, true);
      expect(intent.files.first.workingHash, 'e' * 64);
      expect(intent.files.first.workingByteLength, 5);
      expect(intent.files.first.workingRawBlob, r.files.first.oid);
      expect(intent.readId, 'f' * 32);
      expect(
        intent.gitStateVerified ||
            intent.repositoryAuthenticated ||
            intent.authorizesMutation ||
            intent.authorizesCommit,
        false,
      );
    },
  );

  test(
    'direct refused stopped and foreign parents cannot create a linked capture',
    () {
      final direct = workfileRequest();
      final directValue = ImportedWorkfileObservation.fromJson(
        jsonEncode(workfileObservationData(direct)),
        request: direct,
      );
      expect(() => capture(direct, directValue), throwsFormatException);
      final r = parent(), v = value(parent());
      expect(() => capture(parent(nonce: 'c'), v), throwsFormatException);
      expect(
        () => capture(parent(metadata: '/other/worktrees/owned'), v),
        throwsFormatException,
      );
      for (final status in ['refused', 'stopped']) {
        final refused = value(r, {
          'status': status,
          'reason': status == 'stopped' ? 'stopped' : 'changed',
          'files': <Object?>[],
          'index_sha256': null,
          'index_byte_length': null,
          'layout_acquisition': null,
        });
        expect(() => capture(r, refused), throwsFormatException);
      }
    },
  );

  test(
    'common root must be independently valid with exact private-store geometry',
    () {
      final r = parent(), v = value(parent());
      for (final common in [
        '',
        '/',
        '/COMMON',
        '/other',
        r.root,
        '${r.root}/nested',
        r.python,
        '/common/../common',
        '/common/',
      ]) {
        expect(() => capture(r, v, common: common), throwsFormatException);
      }
      for (final metadata in [
        '/common/owned',
        '/common/worktrees/outer/inner',
      ]) {
        final other = parent(metadata: metadata);
        expect(() => capture(other, value(other)), throwsFormatException);
      }
      final runtimeAncestor = parent(metadata: '/trusted/worktrees/owned');
      expect(
        () => capture(
          runtimeAncestor,
          value(runtimeAncestor),
          common: '/trusted',
        ),
        throwsFormatException,
      );
      expect(capture(r, v).commonRoot, '/common');
    },
  );

  test('joined selections and canonical parent records remain immutable', () {
    final r = parent(),
        v = value(parent()),
        intent = capture(parent(), value(parent()));
    expect(intent.workfileRequest.requestJson, r.requestJson);
    expect(intent.workfileObservation.recordJson, v.recordJson);
    expect(() => intent.files.clear(), throwsUnsupportedError);
    expect(
      () => intent.selectedPaths.add('lib/foreign.dart'),
      throwsUnsupportedError,
    );
    expect(() => intent.workfileRequest.files.clear(), throwsUnsupportedError);
    expect(
      () => intent.workfileObservation.files.clear(),
      throwsUnsupportedError,
    );
  });

  test('new read nonce and working blob identity obey the HEAD contract', () {
    final r = parent(), v = value(parent());
    for (final nonce in ['', '0', 'Z']) {
      expect(() => capture(r, v, nonce: nonce), throwsFormatException);
    }
    expect(capture(r, v, nonce: 'c').readId, 'c' * 32);
    final changed = data(r);
    changed['files'] = [
      for (var i = 0; i < r.files.length; i++)
        {
          ...(data(r)['files']! as List)[i] as Map<String, Object?>,
          if (i == 0) 'raw_blob': '0' * 40,
          if (i == 0) 'raw_blob_matches': false,
        },
    ];
    final zero = ImportedWorkfileObservation.fromJson(
      jsonEncode(changed),
      request: r,
    );
    expect(() => capture(r, zero), throwsFormatException);
  });

  test('pure capture never upgrades the legacy HEAD request gate', () {
    final intent = capture(parent(), value(parent()));
    expect(
      () => ImportedHeadIndexRequest.create(
        workfileRequest: intent.workfileRequest,
        workfileObservation: intent.workfileObservation,
        readId: intent.readId,
      ),
      throwsFormatException,
    );
  });
}
