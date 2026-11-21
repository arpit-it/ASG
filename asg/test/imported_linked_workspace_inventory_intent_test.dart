// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_linked_workspace_inventory_intent.dart';
import 'package:asg/models/imported_workspace_inventory_observation.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_index_observation_test.dart'
    show indexRequest, indexObservationData;
import 'imported_linked_index_wire_test.dart'
    show linkedRequest, linkedObservationData;

void main() {
  ImportedIndexObservation observed(ImportedIndexReadRequest r) =>
      ImportedIndexObservation.fromJson(
        jsonEncode(linkedObservationData(r)),
        request: r,
      );
  ImportedLinkedWorkspaceInventoryIntent capture({
    ImportedIndexReadRequest? request,
    ImportedIndexObservation? value,
    List<String> scopes = const ['lib'],
    String nonce = 'b',
  }) {
    final r = request ?? linkedRequest();
    return ImportedLinkedWorkspaceInventoryIntent(
      indexRequest: r,
      indexObservation: value ?? observed(r),
      scopes: scopes,
      inventoryId: nonce * 32,
    );
  }

  test('capture derives actual immutable parent identities and literal root proof without authority', () {
    final r = linkedRequest(), value = observed(linkedRequest());
    final intent = capture(request: r, value: value, scopes: ['test', 'lib']);
    expect(intent.indexRequestDigest, r.digest);
    expect(
      intent.indexObservationDigest,
      sha256.convert(utf8.encode(value.recordJson)).toString(),
    );
    expect(intent.roots.metadataRoot, r.linkedIntent!.metadataRoot);
    expect(
      intent.acquisition.gitfileHash,
      value.linkedAcquisition!.gitfileHash,
    );
    expect(
      intent.acquisition.backlinkHash,
      value.linkedAcquisition!.backlinkHash,
    );
    expect(intent.indexHash, value.indexHash);
    expect(intent.indexByteLength, value.indexByteLength);
    expect(intent.selectedScopes, ['lib', 'test']);
    expect(
      intent.authorizesMutation ||
          intent.authorizesCommit ||
          intent.gitStateVerified,
      false,
    );
  });

  test(
    'root and disjoint shared-prefix scopes retain component boundaries',
    () {
      expect(capture(scopes: ['.']).selection.contains('outside/file'), true);
      final intent = capture(scopes: ['lib/a', 'lib/b']);
      expect(intent.selection.contains('lib/a/file'), true);
      expect(intent.selection.contains('lib/another'), false);
      expect(capture().selection.contains('library/file'), false);
      // Reviewed directories need not be indexed paths. Acquisition is still pending.
      expect(capture(scopes: ['owned-unindexed']).selectedScopes, [
        'owned-unindexed',
      ]);
    },
  );

  test('direct refused and mismatched upstream cannot create a linked scope capture', () {
    final direct = indexRequest();
    final directValue = ImportedIndexObservation.fromJson(
      jsonEncode(indexObservationData(direct)),
      request: direct,
    );
    expect(
      () => capture(request: direct, value: directValue),
      throwsFormatException,
    );
    final r = linkedRequest(), value = observed(linkedRequest());
    expect(
      () => capture(
        request: linkedRequest(nonce: 'c'),
        value: value,
      ),
      throwsFormatException,
    );
    expect(
      () => capture(
        request: linkedRequest(metadata: '/different/private'),
        value: value,
      ),
      throwsFormatException,
    );
    final refused = ImportedIndexObservation.fromJson(
      jsonEncode({
        ...linkedObservationData(r),
        'status': 'unsupported',
        'reason': 'layout',
        'format': null,
        'index_sha256': null,
        'index_byte_length': null,
        'entries': <Object?>[],
        'optional_caches': <Object?>[],
        'layout_acquisition': null,
      }),
      request: r,
    );
    expect(() => capture(request: r, value: refused), throwsFormatException);
  });

  test('invalid aliased overlapping traversal and excessive scopes refuse', () {
    for (final scopes in <List<String>>[
      [],
      ['lib', 'LIB'],
      ['lib', 'lib/a'],
      ['lib', 'lib'],
      ['.', 'lib'],
      ['lib/../test'],
      ['/lib'],
      ['.git'],
      ['lib/.git'],
      [''],
      ['a', 'b', 'c', 'd', 'e'],
      [List.filled(9, 'dir').join('/')],
      ['a' * 1025],
    ]) {
      expect(() => capture(scopes: scopes), throwsFormatException);
    }
  });

  test(
    'caller mutation and fresh nonce cannot silently widen retained scopes',
    () {
      final paths = ['test', 'lib'];
      final intent = capture(scopes: paths);
      paths.clear();
      paths.add('.');
      expect(intent.selectedScopes, ['lib', 'test']);
      expect(() => intent.selectedScopes.add('.'), throwsUnsupportedError);
      for (final nonce in ['0', 'Z', '']) {
        expect(() => capture(nonce: nonce), throwsFormatException);
      }
      expect(capture(nonce: 'c').inventoryId, 'c' * 32);
    },
  );

  test(
    'capture alone never upgrades the original direct inventory factory',
    () {
      final intent = capture();
      expect(
        () => ImportedWorkspaceInventoryRequest.create(
          indexRequest: intent.indexRequest,
          indexObservation: intent.indexObservation,
          scopes: intent.selectedScopes,
          inventoryId: intent.inventoryId,
        ),
        throwsFormatException,
      );
    },
  );
}
