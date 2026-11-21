// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_commit_source_observation_test.dart'
    show commitObservationFixture;
import 'imported_linked_commit_source_intent_test.dart' show capture, observed;
import 'imported_linked_head_index_wire_test.dart' show linkedHeadRequest;

ImportedLinkedCommitSourceIntent sourceRequest() {
  final r = linkedHeadRequest();
  return capture(r, observed(r), paths: ['lib/main.dart']);
}

void rehashManifest(Map<String, dynamic> d) {
  final items = d['manifest'] as List;
  d['manifest_files'] = items.length;
  d['manifest_sha256'] = sha256
      .convert(
        utf8.encode(
          jsonEncode([
            for (final item in items)
              {
                'git_blob': item['git_blob'],
                'mode': item['mode'],
                'path': item['path'],
              },
          ]),
        ),
      )
      .toString();
}

Map<String, dynamic> linkedSourceData(ImportedLinkedCommitSourceIntent r) {
  final request = jsonDecode(r.requestJson) as Map<String, dynamic>;
  final selected = (commitObservationFixture()['files'] as List).single;
  final d = <String, dynamic>{
    'version': 1,
    'scope': 'imported-linked-commit-source-observation',
    'source_profile': ImportedLinkedCommitSourceIntent.profile,
    'request_sha256': r.digest,
    'read_id': r.readId,
    'root': r.roots.root,
    'metadata_root': r.roots.metadataRoot,
    'common_root': r.commonRoot,
    'status': 'observed',
    'reason': null,
    'recorded_at': DateTime.utc(2026, 11, 21).toIso8601String(),
    'commit': r.commit,
    'tree': 'f' * 40,
    'index_sha256': r.indexHash,
    'index_byte_length': r.indexByteLength,
    'layout_acquisition': request['layout_acquisition'],
    'manifest_sha256': null,
    'manifest_files': 2,
    'manifest_directories': 2,
    'manifest': [
      {'path': 'README.md', 'mode': '100644', 'git_blob': 'a' * 40},
      {
        'path': selected['path'],
        'mode': selected['mode'],
        'git_blob': selected['git_blob'],
      },
    ],
    'files': [selected],
    'object_acquisition': {
      'profile': 'bounded-loose-pack2-index2-v1',
      'loose_object_count': 4,
      'packed_object_count': 0,
      'encoded_bytes': 0,
      'expanded_bytes': 100,
      'max_delta_depth': 0,
      'indexes': [],
      'whole_pack_integrity_verified': false,
    },
    'object_count': 4,
    'object_bytes': 100,
    'source_verified': false,
    'git_state_verified': false,
    'repository_authenticated': false,
    'working_tree': 'unknown',
    'conflict': 'unknown',
    'mutation_authorized': false,
    'commit_authorized': false,
  };
  rehashManifest(d);
  return d;
}

void main() {
  test('manifest joins exact selected BOM CRLF bytes modes and provenance', () {
    final r = sourceRequest(), d = linkedSourceData(sourceRequest());
    final o = ImportedLinkedCommitSourceObservation.fromJson(
      jsonEncode(d),
      request: r,
    );
    expect(o.observed, true);
    expect(o.manifest.map((e) => e.path), ['README.md', 'lib/main.dart']);
    expect(o.source!.commit, r.commit);
    expect(
      o.source!.files.single.source.bytes,
      utf8.encode('\ufeff// café\r\n'),
    );
    final reversed = {for (final key in d.keys.toList().reversed) key: d[key]};
    expect(
      ImportedLinkedCommitSourceObservation.fromJson(
        jsonEncode(reversed),
        request: r,
      ).recordJson,
      o.recordJson,
    );
    expect(o.acquisition!.objectCount, 4);
    expect(o.directoryCount, 2);
    expect(() => o.manifest.clear(), throwsUnsupportedError);
    expect(() => o.source!.files.clear(), throwsUnsupportedError);
    expect(
      o.sourceVerified ||
          o.gitStateVerified ||
          o.repositoryAuthenticated ||
          o.authorizesMutation ||
          o.authorizesCommit,
      false,
    );
    expect(
      ImportedLinkedCommitSourceObservation.fromJson(
        o.recordJson,
        request: r,
      ).recordJson,
      o.recordJson,
    );
  });
  test(
    'foreign envelope explicit commit proofs and authority claims refuse',
    () {
      final r = sourceRequest(), d = linkedSourceData(sourceRequest());
      final mutations = <String, Object?>{
        'version': 1.0,
        'scope': 'imported-commit-source',
        'source_profile': 'other',
        'request_sha256': 'e' * 64,
        'read_id': 'd' * 32,
        'root': '/other',
        'metadata_root': '/other',
        'common_root': '/other',
        'commit': 'd' * 40,
        'tree': '0' * 40,
        'index_sha256': 'e' * 64,
        'index_byte_length': r.indexByteLength.toDouble(),
        'recorded_at': '2026-11-21',
        'working_tree': 'clean',
        'conflict': 'none',
        'reason': 'changed',
        for (final flag in [
          'source_verified',
          'git_state_verified',
          'repository_authenticated',
          'mutation_authorized',
          'commit_authorized',
        ])
          flag: true,
      };
      for (final entry in mutations.entries) {
        expect(
          () => ImportedLinkedCommitSourceObservation.fromJson(
            jsonEncode({...d, entry.key: entry.value}),
            request: r,
          ),
          throwsFormatException,
          reason: entry.key,
        );
      }
      final proof = d['layout_acquisition'] as Map<String, dynamic>;
      expect(
        () => ImportedLinkedCommitSourceObservation.fromJson(
          jsonEncode({
            ...d,
            'layout_acquisition': {...proof, 'commondir_sha256': 'e' * 64},
          }),
          request: r,
        ),
        throwsFormatException,
      );
    },
  );
  test('manifest validates count hash sorting paths aliases modes and selected joins', () {
    final r = sourceRequest();
    void refuses(
      void Function(Map<String, dynamic>) change, {
      bool hash = false,
    }) {
      final d = linkedSourceData(r);
      change(d);
      if (hash) {
        rehashManifest(d);
      }
      expect(
        () => ImportedLinkedCommitSourceObservation.fromJson(
          jsonEncode(d),
          request: r,
        ),
        throwsFormatException,
      );
    }

    refuses((d) => d['manifest_files'] = 3);
    refuses((d) => d['manifest_sha256'] = 'e' * 64);
    for (final n in [1, 129, 2.0]) {
      refuses((d) => d['manifest_directories'] = n);
    }
    refuses(
      (d) => d['manifest'] = (d['manifest'] as List).reversed.toList(),
      hash: true,
    );
    for (final path in [
      '../a',
      'lib/.git/a',
      '/absolute',
      'lib//a',
      'lib/é',
      'a' * 101,
    ]) {
      refuses((d) => d['manifest'][0]['path'] = path, hash: true);
    }
    refuses((d) => d['manifest'][0]['mode'] = '120000', hash: true);
    refuses((d) => d['manifest'][0]['git_blob'] = '0' * 40, hash: true);
    refuses((d) => d['manifest'][0]['extra'] = 'unexpected', hash: true);
    refuses((d) => d['manifest'][1]['mode'] = '100755', hash: true);
    refuses((d) => d['manifest'][1]['git_blob'] = 'e' * 40, hash: true);
    refuses((d) => d['manifest'][0]['path'] = 'LIB/other.dart', hash: true);
    refuses((d) => d['manifest'][0]['path'] = 'lib', hash: true);
    refuses((d) => d['files'][0]['content_base64'] = base64Encode([1, 2]));
    refuses((d) => d['object_count'] = 5);
    refuses((d) {
      d['object_count'] = 3;
      d['object_acquisition']['loose_object_count'] = 3;
    });
    refuses((d) => d['object_bytes'] = 99);
    refuses((d) {
      d['object_bytes'] = 1;
      d['object_acquisition']['expanded_bytes'] = 1;
    });
    refuses(
      (d) => d['object_acquisition']['whole_pack_integrity_verified'] = true,
    );
  });
  test(
    'refused and stopped results cannot retain source or acquisition facts',
    () {
      final r = sourceRequest();
      for (final status in ['refused', 'stopped']) {
        final d = linkedSourceData(r);
        for (final key in [
          'commit',
          'tree',
          'index_sha256',
          'index_byte_length',
          'layout_acquisition',
          'manifest_sha256',
          'manifest_files',
          'manifest_directories',
          'object_acquisition',
        ]) {
          d[key] = null;
        }
        d.addAll({
          'status': status,
          'reason': status == 'stopped' ? 'stopped' : 'cleanup_uncertain',
          'manifest': [],
          'files': [],
          'object_count': 0,
          'object_bytes': 0,
        });
        final o = ImportedLinkedCommitSourceObservation.fromJson(
          jsonEncode(d),
          request: r,
        );
        expect(o.observed, false);
        expect(o.source, null);
        expect(o.acquisition, null);
        for (final key in [
          'commit',
          'tree',
          'index_sha256',
          'index_byte_length',
          'layout_acquisition',
          'manifest_sha256',
          'manifest_files',
          'manifest_directories',
          'object_acquisition',
          'files',
          'manifest',
          'object_count',
          'object_bytes',
        ]) {
          expect(
            () => ImportedLinkedCommitSourceObservation.fromJson(
              jsonEncode({...d, key: linkedSourceData(r)[key]}),
              request: r,
            ),
            throwsFormatException,
            reason: key,
          );
        }
        expect(
          () => ImportedLinkedCommitSourceObservation.fromJson(
            jsonEncode({
              ...d,
              'status': status == 'stopped' ? 'refused' : 'stopped',
            }),
            request: r,
          ),
          throwsFormatException,
        );
      }
    },
  );
  test('extra missing duplicate malformed oversized records refuse', () {
    final r = sourceRequest(), d = linkedSourceData(sourceRequest());
    for (final key in d.keys) {
      expect(
        () => ImportedLinkedCommitSourceObservation.fromJson(
          jsonEncode({...d}..remove(key)),
          request: r,
        ),
        throwsFormatException,
      );
    }
    final raw = jsonEncode(d);
    for (final invalid in [
      '',
      'null',
      '[]',
      '{',
      jsonEncode({...d, 'extra': null}),
      raw.replaceFirst('{', '{"version":1,'),
      raw.replaceFirst('"manifest":[{', '"manifest":[{"mode":"100644",'),
      '${' ' * ImportedLinkedCommitSourceObservation.responseByteLimit}$raw',
    ]) {
      expect(
        () =>
            ImportedLinkedCommitSourceObservation.fromJson(invalid, request: r),
        throwsFormatException,
      );
    }
  });
}
