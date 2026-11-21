// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_index_observation.dart';

import 'imported_index_observation_test.dart'
    show indexRequest, indexObservationData;

import 'package:asg/models/imported_workspace_inventory_observation.dart';

Map<String, Object?> inventoryObservationData(
  ImportedWorkspaceInventoryRequest r,
) => {
  'version': 1,
  'scope': 'imported-workspace-inventory-observation',
  'request_sha256': r.digest,
  'status': 'observed',
  'reason': null,
  'recorded_at': DateTime.utc(2026).toIso8601String(),
  'index_sha256': r.indexHash,
  'index_byte_length': r.indexByteLength,
  'scope_paths': r.scopes,
  'files': [
    {'path': 'lib/main.dart', 'index_declaration': 'indexed'},
    {'path': 'lib/new.dart', 'index_declaration': 'not_declared'},
  ],
  'index_paths_not_seen': <String>[],
  'git_state_verified': false,
  'git_untracked': 'unknown',
  'git_ignored': 'unknown',
  'git_filters': 'unknown',
  'repository_authenticated': false,
  'mutation_authorized': false,
  'commit_authorized': false,
};

void main() {
  test('reviewed scopes are sorted, private and immutable', () {
    final caller = ['test', 'lib'];
    final value = ImportedWorkspaceInventoryScope(caller);
    caller[0] = '.git';
    expect(value.paths, ['lib', 'test']);
    expect(() => value.paths.add('.'), throwsUnsupportedError);
    expect(value.contains('lib/main.dart'), isTrue);
    expect(value.contains('lib'), isTrue);
    expect(value.contains('library/other.dart'), isFalse);
    expect(value.contains('Lib/main.dart'), isFalse);
    expect(value.contains('.git/index'), isFalse);
  });

  test('whole root is an explicit singleton intent', () {
    expect(ImportedWorkspaceInventoryScope(['.']).contains('lib/a'), isTrue);
    expect(
      () => ImportedWorkspaceInventoryScope(['.', 'lib']),
      throwsFormatException,
    );
    expect(() => ImportedWorkspaceInventoryScope([]), throwsFormatException);
  });

  test('unsupported aliases, traversal and overlapping scopes refuse', () {
    for (final scopes in <List<String>>[
      ['.git'],
      ['lib/.GIT'],
      ['/lib'],
      ['lib/../test'],
      ['lib//test'],
      ['lib/'],
      ['lib', 'lib'],
      ['lib', 'LIB'],
      ['lib', 'LIB/sub'],
      ['lib', 'lib/sub'],
      ['é'],
      ['lib\n'],
      ['a', 'b', 'c', 'd', 'e'],
    ]) {
      expect(
        () => ImportedWorkspaceInventoryScope(scopes),
        throwsFormatException,
        reason: '$scopes',
      );
    }
  });

  test('workspace-relative depth and encoded path bounds are enforced', () {
    final eight = List.filled(8, 'dir').join('/');
    expect(ImportedWorkspaceInventoryScope([eight]).paths, [eight]);
    expect(
      () => ImportedWorkspaceInventoryScope(['$eight/dir']),
      throwsFormatException,
    );
    expect(
      ImportedWorkspaceInventoryScope(['a' * 1024]).paths.single.length,
      1024,
    );
    expect(
      () => ImportedWorkspaceInventoryScope(['a' * 1025]),
      throwsFormatException,
    );
  });
  ImportedWorkspaceInventoryRequest request({
    List<String> scopes = const ['lib'],
    String id = 'c',
  }) {
    final upstream = indexRequest();
    return ImportedWorkspaceInventoryRequest.create(
      indexRequest: upstream,
      indexObservation: ImportedIndexObservation.fromJson(
        jsonEncode(indexObservationData(upstream)),
        request: upstream,
      ),
      scopes: scopes,
      inventoryId: id * 32,
    );
  }

  test('new exact intent binds upstream fingerprints, scopes and nonce', () {
    final value = request(scopes: ['test', 'lib']);
    expect(value.scopes, ['lib', 'test']);
    expect(
      ImportedWorkspaceInventoryRequest.restore(value.requestJson)
          .matches(value),
      isTrue,
    );
    expect(request(id: 'd').digest, isNot(request().digest));
    expect(request(scopes: ['.']).digest, isNot(request().digest));
    expect(
      value.authorizesCommit ||
          value.authorizesMutation ||
          value.gitStateVerified,
      isFalse,
    );
    final data = jsonDecode(value.requestJson) as Map<String, dynamic>;
    for (final field in [
      'index_request_sha256',
      'index_observation_sha256',
      'index_sha256',
    ]) {
      expect(
        ImportedWorkspaceInventoryRequest.restore(
          jsonEncode({...data, field: 'a' * 64}),
        ).digest,
        isNot(value.digest),
      );
    }
  });
  test(
    'restore rejects malformed fields, duplicate keys and changed schema',
    () {
      final value = request();
      final data = jsonDecode(value.requestJson) as Map<String, dynamic>;
      for (final changed in <Map<String, dynamic>>[
        {...data, 'extra': false},
        {...data, 'version': true},
        {...data, 'scope': 'imported-index-read-request'},
        {
          ...data,
          'scope_paths': ['test', 'lib'],
        },
        {
          ...data,
          'scope_paths': [1],
        },
        {...data, 'scope_paths': []},
        {...data, 'inventory_id': '0' * 32},
        {...data, 'index_sha256': 'A' * 64},
        {...data, 'index_byte_length': true},
        {...data, 'index_byte_length': 262145},
        {...data, 'python': data['root']},
      ]) {
        expect(
          () => ImportedWorkspaceInventoryRequest.restore(jsonEncode(changed)),
          throwsFormatException,
        );
      }
      expect(
        () => ImportedWorkspaceInventoryRequest.restore(
          value.requestJson.replaceFirst('{', '{"version":1,'),
        ),
        throwsFormatException,
      );
    },
  );
  test('creation rejects foreign upstream evidence', () {
    final upstream = indexRequest();
    final foreign = ImportedIndexReadRequest(
      root: upstream.root,
      python: upstream.python,
      readId: 'd' * 32,
    );
    final observation = ImportedIndexObservation.fromJson(
      jsonEncode(indexObservationData(upstream)),
      request: upstream,
    );
    expect(
      () => ImportedWorkspaceInventoryRequest.create(
        indexRequest: foreign,
        indexObservation: observation,
        scopes: ['lib'],
        inventoryId: 'c' * 32,
      ),
      throwsFormatException,
    );
  });
  test('typed literal observation is immutable and verified against captured index', () {
    final r = request();
    final value = ImportedWorkspaceInventoryObservation.fromJson(
      jsonEncode(inventoryObservationData(r)),
      request: r,
    );
    final upstream = indexRequest();
    final o = ImportedIndexObservation.fromJson(
      jsonEncode(indexObservationData(upstream)),
      request: upstream,
    );
    value.verifyIndex(r, upstream, o);
    expect(value.files.map((f) => f.indexDeclaration), [
      'indexed',
      'not_declared',
    ]);
    expect(() => value.files.clear(), throwsUnsupportedError);
    expect(() => value.indexPathsNotSeen.clear(), throwsUnsupportedError);
    expect(
      value.authorizesCommit ||
          value.authorizesMutation ||
          value.repositoryAuthenticated ||
          value.gitStateVerified,
      isFalse,
    );
    expect(value.gitUntracked, 'unknown');
  });
  test('forged membership and incomplete or outside missing declarations refuse upstream verification', () {
    final r = request();
    final upstream = indexRequest();
    final o = ImportedIndexObservation.fromJson(
      jsonEncode(indexObservationData(upstream)),
      request: upstream,
    );
    for (final data in [
      {
        ...inventoryObservationData(r),
        'files': [
          {'path': 'lib/main.dart', 'index_declaration': 'not_declared'},
        ],
      },
      {...inventoryObservationData(r), 'files': <Object>[]},
      {
        ...inventoryObservationData(r),
        'index_paths_not_seen': ['lib/not-indexed.dart'],
      },
    ]) {
      final value = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode(data),
        request: r,
      );
      expect(() => value.verifyIndex(r, upstream, o), throwsFormatException);
    }
  });
  test('malformed name evidence, aliases, outside scopes and partial refusals fail closed', () {
    final r = request();
    final base = inventoryObservationData(r);
    for (final changed in <Map<String, Object?>>[
      {
        ...base,
        'files': [
          {'path': 'library/a', 'index_declaration': 'not_declared'},
        ],
      },
      {
        ...base,
        'files': [
          {'path': 'lib/.git/config', 'index_declaration': 'not_declared'},
        ],
      },
      {
        ...base,
        'files': [
          {'path': 'lib/a', 'index_declaration': 'indexed'},
          {'path': 'lib/A', 'index_declaration': 'indexed'},
        ],
      },
      {
        ...base,
        'files': [
          {'path': 'lib/a', 'index_declaration': 'indexed'},
          {'path': 'lib/a/b', 'index_declaration': 'indexed'},
        ],
      },
      {
        ...base,
        'files': [
          {'path': 'lib/a', 'index_declaration': 'untracked'},
        ],
      },
      {
        ...base,
        'index_paths_not_seen': ['lib/main.dart'],
      },
      {...base, 'git_untracked': 'verified'},
      {...base, 'repository_authenticated': true},
      {
        ...base,
        'scope_paths': ['.'],
      },
      {...base, 'index_byte_length': true},
      {...base, 'status': 'stopped', 'reason': 'stopped'},
      {...base, 'extra': false},
      {
        ...base,
        'files': List.generate(
          129,
          (i) => {'path': 'lib/f$i', 'index_declaration': 'not_declared'},
        ),
      },
    ]) {
      expect(
        () => ImportedWorkspaceInventoryObservation.fromJson(
          jsonEncode(changed),
          request: r,
        ),
        throwsFormatException,
      );
    }
  });
  test('each nonobserved status excludes every partial fact and requires its exact reason', () {
    final r = request();
    for (final row in {
      'unsupported': 'unsupported_layout',
      'invalid': 'bounds',
      'changed': 'index_changed',
      'unavailable': 'unavailable',
      'stopped': 'stopped',
    }.entries) {
      final data = {
        ...inventoryObservationData(r),
        'status': row.key,
        'reason': row.value,
        'index_sha256': null,
        'index_byte_length': null,
        'scope_paths': <String>[],
        'files': <Object>[],
        'index_paths_not_seen': <String>[],
      };
      final value = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode(data),
        request: r,
      );
      expect(value.observed, isFalse);
      expect(
        () => ImportedWorkspaceInventoryObservation.fromJson(
          jsonEncode({...data, 'reason': 'unknown'}),
          request: r,
        ),
        throwsFormatException,
      );
    }
  });
  test(
    'missing declarations may be deeper than enumerated workspace depth',
    () {
      final upstream = indexRequest();
      final deep = 'lib/${List.filled(10, 'sub').join('/')}/missing.dart';
      final o = ImportedIndexObservation.fromJson(
        jsonEncode(
          indexObservationData(
            upstream,
            entries: [
              {'path': deep, 'mode': '100644', 'oid': 'b' * 40},
            ],
          ),
        ),
        request: upstream,
      );
      final r = ImportedWorkspaceInventoryRequest.create(
        indexRequest: upstream,
        indexObservation: o,
        scopes: ['lib'],
        inventoryId: 'd' * 32,
      );
      final value = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode({
          ...inventoryObservationData(r),
          'files': <Object>[],
          'index_paths_not_seen': [deep],
        }),
        request: r,
      );
      value.verifyIndex(r, upstream, o);
      expect(value.indexPathsNotSeen, [deep]);
    },
  );
  test(
    'cross-scope index namespace aliases cannot become accepted inventory',
    () {
      final upstream = indexRequest();
      final o = ImportedIndexObservation.fromJson(
        jsonEncode(
          indexObservationData(
            upstream,
            entries: [
              {'path': 'Lib/main.dart', 'mode': '100644', 'oid': 'b' * 40},
            ],
          ),
        ),
        request: upstream,
      );
      final r = ImportedWorkspaceInventoryRequest.create(
        indexRequest: upstream,
        indexObservation: o,
        scopes: ['lib'],
        inventoryId: 'd' * 32,
      );
      final value = ImportedWorkspaceInventoryObservation.fromJson(
        jsonEncode({
          ...inventoryObservationData(r),
          'files': [
            {'path': 'lib/main.dart', 'index_declaration': 'not_declared'},
          ],
        }),
        request: r,
      );
      expect(() => value.verifyIndex(r, upstream, o), throwsFormatException);
    },
  );
}
