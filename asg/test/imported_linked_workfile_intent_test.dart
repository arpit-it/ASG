// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_linked_workfile_intent.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_index_observation_test.dart'
    show indexRequest, indexObservationData;
import 'imported_linked_index_wire_test.dart'
    show linkedRequest, linkedObservationData;

ImportedIndexObservation observation(ImportedIndexReadRequest request) =>
    ImportedIndexObservation.fromJson(
      jsonEncode({
        ...linkedObservationData(request),
        'entries': [
          {'path': 'lib/a.dart', 'mode': '100644', 'oid': 'b' * 40},
          {'path': 'test/z.dart', 'mode': '100755', 'oid': 'd' * 40},
        ],
        'index_byte_length': 400,
      }),
      request: request,
    );

void main() {
  ImportedLinkedWorkfileIntent capture(
    ImportedIndexReadRequest request,
    ImportedIndexObservation value, {
    List<String> paths = const ['lib/a.dart'],
    String nonce = 'b',
  }) => ImportedLinkedWorkfileIntent(
    indexRequest: request,
    indexObservation: value,
    paths: paths,
    comparisonId: nonce * 32,
  );

  test('capture derives actual parent identities and retains literal proof without authority', () {
    final r = linkedRequest(), value = observation(linkedRequest());
    final intent = capture(r, value, paths: ['test/z.dart', 'lib/a.dart']);
    expect(intent.roots.root, r.root);
    expect(intent.roots.metadataRoot, r.linkedIntent!.metadataRoot);
    expect(intent.indexRequestDigest, r.digest);
    expect(
      intent.indexObservationDigest,
      sha256.convert(utf8.encode(value.recordJson)).toString(),
    );
    expect(intent.indexHash, value.indexHash);
    expect(intent.indexByteLength, value.indexByteLength);
    expect(
      intent.acquisition.gitfileHash,
      value.linkedAcquisition!.gitfileHash,
    );
    expect(
      intent.acquisition.backlinkHash,
      value.linkedAcquisition!.backlinkHash,
    );
    expect(intent.files.map((file) => file.path), [
      'lib/a.dart',
      'test/z.dart',
    ]);
    expect(intent.files.last.mode, '100755');
    expect(intent.comparisonId, 'b' * 32);
    expect(intent.gitStateVerified, false);
    expect(intent.authorizesCommit, false);
    expect(intent.authorizesMutation, false);
  });

  test('direct refused and mismatched upstream records cannot create a linked capture', () {
    final direct = indexRequest();
    final directValue = ImportedIndexObservation.fromJson(
      jsonEncode(indexObservationData(direct)),
      request: direct,
    );
    expect(() => capture(direct, directValue), throwsFormatException);
    final linked = linkedRequest(), value = observation(linkedRequest());
    expect(
      () => capture(linkedRequest(nonce: 'c'), value),
      throwsFormatException,
    );
    expect(
      () => capture(linkedRequest(metadata: '/other/private'), value),
      throwsFormatException,
    );
    final refused = ImportedIndexObservation.fromJson(
      jsonEncode({
        ...linkedObservationData(linked),
        'status': 'unsupported',
        'reason': 'layout',
        'format': null,
        'index_sha256': null,
        'index_byte_length': null,
        'entries': <Object?>[],
        'optional_caches': <Object?>[],
        'layout_acquisition': null,
      }),
      request: linked,
    );
    expect(() => capture(linked, refused), throwsFormatException);
  });

  test(
    'selection must match exact indexed spelling and supported bounded paths',
    () {
      final r = linkedRequest(), value = observation(linkedRequest());
      for (final paths in <List<String>>[
        [],
        ['lib/a.dart', 'lib/A.dart'],
        ['lib/A.dart'],
        ['lib/missing.dart'],
        ['lib/../a.dart'],
        ['bin/a.dart'],
        ['lib/a.dart', 'test/z.dart', 'lib/b.dart', 'lib/c.dart', 'lib/d.dart'],
      ]) {
        expect(() => capture(r, value, paths: paths), throwsFormatException);
      }
    },
  );

  test('caller list mutations cannot rewire the private immutable capture', () {
    final r = linkedRequest(), value = observation(linkedRequest());
    final paths = ['test/z.dart', 'lib/a.dart'];
    final intent = capture(r, value, paths: paths);
    paths.clear();
    paths.add('lib/foreign.dart');
    expect(intent.selectedPaths, ['lib/a.dart', 'test/z.dart']);
    expect(
      () => intent.selectedPaths.add('lib/foreign.dart'),
      throwsUnsupportedError,
    );
    expect(() => intent.files.clear(), throwsUnsupportedError);
    expect(intent.indexObservation.recordJson, value.recordJson);
    expect(intent.indexRequest.requestJson, r.requestJson);
  });

  test('comparison nonce validates independently of retained index nonce', () {
    final r = linkedRequest(), value = observation(linkedRequest());
    for (final nonce in ['0', 'Z', '']) {
      expect(() => capture(r, value, nonce: nonce), throwsFormatException);
    }
    expect(capture(r, value, nonce: 'c').comparisonId, 'c' * 32);
  });

  test(
    'capture alone never upgrades the original workfile request factory',
    () {
      final r = linkedRequest(), value = observation(linkedRequest());
      final intent = capture(r, value);
      expect(
        () => ImportedWorkfileRequest.create(
          indexRequest: intent.indexRequest,
          indexObservation: intent.indexObservation,
          paths: intent.selectedPaths,
          comparisonId: intent.comparisonId,
        ),
        throwsFormatException,
      );
      expect(
        ImportedIndexReadRequest.restore(indexRequest().requestJson)
            .directDirectory,
        true,
      );
    },
  );
}
