// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_head_index_observation_test.dart'
    show headIndexRequest, headIndexObservationData;
import 'imported_linked_head_index_wire_test.dart'
    show linkedHeadRequest, linkedHeadData;

ImportedHeadIndexObservation observed(ImportedHeadIndexRequest r) =>
    ImportedHeadIndexObservation.fromJson(
      jsonEncode(linkedHeadData(r)),
      request: r,
    );

ImportedLinkedCommitSourceIntent capture(
  ImportedHeadIndexRequest r,
  ImportedHeadIndexObservation o, {
  String? commit,
  List<String> paths = const ['test/z.dart', 'lib/a.dart'],
  String? readId,
}) => ImportedLinkedCommitSourceIntent(
  headRequest: r,
  headObservation: o,
  commit: commit ?? 'b' * 40,
  paths: paths,
  readId: readId ?? 'c' * 32,
);

void main() {
  test('capture binds actual linked parents and preserves the separate explicit commit', () {
    final r = linkedHeadRequest(), o = observed(linkedHeadRequest());
    final intent = capture(r, o);
    expect(intent.headRequestDigest, r.digest);
    expect(
      intent.headObservationDigest,
      sha256.convert(utf8.encode(o.recordJson)).toString(),
    );
    expect(intent.roots.root, r.root);
    expect(intent.roots.metadataRoot, r.linkedRoots!.metadataRoot);
    expect(intent.commonRoot, r.commonRoot);
    expect(
      intent.acquisition.commondirHash,
      o.linkedAcquisition!.commondirHash,
    );
    expect(
      intent.acquisition.layout.gitfileHash,
      r.linkedAcquisition!.gitfileHash,
    );
    expect(intent.indexHash, r.indexHash);
    expect(intent.indexByteLength, r.indexByteLength);
    expect(intent.commit, 'b' * 40);
    expect(intent.commit, isNot(o.headOid));
    expect(intent.selectedPaths, ['lib/a.dart', 'test/z.dart']);
    expect(intent.readId, 'c' * 32);
    expect(
      intent.sourceBytesVerified ||
          intent.manifestVerified ||
          intent.repositoryAuthenticated ||
          intent.gitStateVerified ||
          intent.authorizesMutation ||
          intent.authorizesCommit,
      false,
    );
  });

  test('direct refused stopped and foreign HEAD parents cannot create linked source intent', () {
    final direct = headIndexRequest();
    final directValue = ImportedHeadIndexObservation.fromJson(
      jsonEncode(headIndexObservationData(direct)),
      request: direct,
    );
    expect(() => capture(direct, directValue), throwsFormatException);
    final r = linkedHeadRequest(), o = observed(linkedHeadRequest());
    final foreign = ImportedHeadIndexRequest.restore(
      jsonEncode({
        ...jsonDecode(r.requestJson) as Map<String, dynamic>,
        'read_id': 'd' * 32,
      }),
    );
    expect(() => capture(foreign, o), throwsFormatException);
    for (final status in ['refused', 'stopped']) {
      final refused = ImportedHeadIndexObservation.fromJson(
        jsonEncode({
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
        }),
        request: r,
      );
      expect(() => capture(r, refused), throwsFormatException);
    }
  });

  test(
    'commit identity is explicit strict and never a symbolic HEAD substitution',
    () {
      final r = linkedHeadRequest(), o = observed(linkedHeadRequest());
      for (final commit in [
        'HEAD',
        '0' * 40,
        'A' * 40,
        'b' * 64,
        'b' * 39,
        ' ${'b' * 40}',
      ]) {
        expect(() => capture(r, o, commit: commit), throwsFormatException);
      }
      final unknown = capture(r, o, commit: 'e' * 40);
      expect(unknown.commit, 'e' * 40);
      expect(unknown.sourceBytesVerified || unknown.manifestVerified, false);
    },
  );

  test('selection and new nonce validate independently of the retained HEAD selection', () {
    final r = linkedHeadRequest(), o = observed(linkedHeadRequest());
    for (final paths in <List<String>>[
      [],
      ['lib/a.dart', 'lib/a.dart'],
      ['lib/a.dart', 'lib/A.dart'],
      ['bin/a.dart'],
      ['lib/../a.dart'],
      [for (var i = 0; i < 5; i++) 'lib/file$i.dart'],
    ]) {
      expect(() => capture(r, o, paths: paths), throwsFormatException);
    }
    for (final id in ['', '0' * 32, 'Z' * 32, 'c' * 31]) {
      expect(() => capture(r, o, readId: id), throwsFormatException);
    }
    final other = capture(r, o, paths: ['lib/new.dart'], readId: 'd' * 32);
    expect(other.selectedPaths, ['lib/new.dart']);
    expect(other.readId, 'd' * 32);
    expect(other.headRequestDigest, r.digest);
  });

  test('caller selection mutations cannot rewire frozen parents or immutable intent', () {
    final r = linkedHeadRequest(), o = observed(linkedHeadRequest());
    final paths = ['test/z.dart', 'lib/a.dart'],
        intent = capture(r, o, paths: paths);
    paths.clear();
    paths.add('lib/foreign.dart');
    expect(intent.selectedPaths, ['lib/a.dart', 'test/z.dart']);
    expect(() => intent.selectedPaths.clear(), throwsUnsupportedError);
    expect(() => intent.headRequest.files.clear(), throwsUnsupportedError);
    expect(() => intent.headObservation.files.clear(), throwsUnsupportedError);
    expect(intent.headRequest.requestJson, r.requestJson);
    expect(intent.headObservation.recordJson, o.recordJson);
    expect(intent.commitRequest.root, r.root);
    expect(intent.commitRequest.python, r.python);
  });

  test('canonical observation digest captures the exact dated common-link evidence', () {
    final r = linkedHeadRequest(), original = observed(linkedHeadRequest());
    final changed = ImportedHeadIndexObservation.fromJson(
      jsonEncode({
        ...linkedHeadData(r),
        'recorded_at': DateTime.utc(2026, 2).toIso8601String(),
      }),
      request: r,
    );
    final first = capture(r, original), second = capture(r, changed);
    expect(second.headObservationDigest, isNot(first.headObservationDigest));
    expect(
      second.headObservationDigest,
      sha256.convert(utf8.encode(changed.recordJson)).toString(),
    );
    expect(second.headRequestDigest, first.headRequestDigest);
    expect(second.commit, first.commit);
  });

  test(
    'request round trip binds all inputs and canonicalizes JSON key order',
    () {
      final r = linkedHeadRequest(), o = observed(linkedHeadRequest());
      final intent = capture(r, o);
      final data = jsonDecode(intent.requestJson) as Map<String, dynamic>;
      final reordered = {
        for (final key in data.keys.toList().reversed)
          key: key == 'layout_acquisition'
              ? {
                  for (final entry
                      in (data[key] as Map<String, dynamic>).entries
                          .toList()
                          .reversed)
                    entry.key: entry.value,
                }
              : data[key],
      };
      final restored = ImportedLinkedCommitSourceIntent.restore(
        jsonEncode(reordered),
        headRequest: r,
        headObservation: o,
      );
      expect(restored.requestJson, intent.requestJson);
      expect(
        restored.digest,
        sha256.convert(utf8.encode(intent.requestJson)).toString(),
      );
      expect(restored.commit, isNot(o.headOid));
      expect(data['head_request_sha256'], r.digest);
      expect(data['head_observation_sha256'], intent.headObservationDigest);
      expect(
        data['layout_acquisition']['commondir_sha256'],
        intent.acquisition.commondirHash,
      );
      expect(data.containsKey('files'), false);
    },
  );

  test('request rejects altered parent roots proofs labels versions and numeric types', () {
    final r = linkedHeadRequest(), o = observed(linkedHeadRequest());
    final original = capture(r, o);
    final data = jsonDecode(original.requestJson) as Map<String, dynamic>;
    final mutations = <String, Object?>{
      'version': 1.0,
      'scope': 'imported-commit-source',
      'source_profile': 'unknown',
      'root': '/other',
      'metadata_root': '/other/private',
      'common_root': '/other/common',
      'python': '/other/python3',
      'head_request_sha256': 'e' * 64,
      'head_observation_sha256': 'e' * 64,
      'index_sha256': 'e' * 64,
      'index_byte_length': data['index_byte_length'] + 1,
    };
    void refuses(Map<String, dynamic> changed) => expect(
      () => ImportedLinkedCommitSourceIntent.restore(
        jsonEncode(changed),
        headRequest: r,
        headObservation: o,
      ),
      throwsFormatException,
    );
    for (final entry in mutations.entries) {
      refuses({...data, entry.key: entry.value});
    }
    for (final key in data.keys) {
      refuses({...data}..remove(key));
    }
    refuses({...data, 'extra': false});
    final proof = data['layout_acquisition'] as Map<String, dynamic>;
    for (final entry in proof.entries) {
      refuses({
        ...data,
        'layout_acquisition': {
          ...proof,
          entry.key: entry.value is int ? entry.value + 1 : 'e' * 64,
        },
      });
      refuses({
        ...data,
        'layout_acquisition': {...proof}..remove(entry.key),
      });
      if (entry.value is int) {
        refuses({
          ...data,
          'layout_acquisition': {
            ...proof,
            entry.key: (entry.value as int).toDouble(),
          },
        });
      }
    }
    refuses({
      ...data,
      'layout_acquisition': {...proof, 'extra': null},
    });
    refuses({
      ...data,
      'selected_paths': ['test/z.dart', 'lib/a.dart'],
    });
    refuses({
      ...data,
      'selected_paths': ['lib/a.dart', 3],
    });
  });

  test(
    'request refuses duplicate members oversized input and malformed JSON',
    () {
      final r = linkedHeadRequest(), o = observed(linkedHeadRequest());
      final raw = capture(r, o).requestJson;
      for (final invalid in [
        '',
        'null',
        '[]',
        '{',
        raw.replaceFirst('{', '{"version":1,'),
        raw.replaceFirst(
          '"layout_acquisition":{',
          '"layout_acquisition":{"commondir_sha256":"${'e' * 64}",',
        ),
        '${' ' * ImportedLinkedCommitSourceIntent.requestByteLimit}$raw',
      ]) {
        expect(
          () => ImportedLinkedCommitSourceIntent.restore(
            invalid,
            headRequest: r,
            headObservation: o,
          ),
          throwsFormatException,
        );
      }
    },
  );

  test('explicit commit selection and nonce each change request identity without HEAD substitution', () {
    final r = linkedHeadRequest(), o = observed(linkedHeadRequest());
    final initial = capture(r, o);
    for (final changed in [
      capture(r, o, commit: 'e' * 40),
      capture(r, o, paths: ['lib/new.dart']),
      capture(r, o, readId: 'd' * 32),
    ]) {
      expect(changed.digest, isNot(initial.digest));
      final restored = ImportedLinkedCommitSourceIntent.restore(
        changed.requestJson,
        headRequest: r,
        headObservation: o,
      );
      expect(restored.digest, changed.digest);
      expect(restored.sourceBytesVerified || restored.manifestVerified, false);
    }
    final changedParent = ImportedHeadIndexObservation.fromJson(
      jsonEncode({
        ...linkedHeadData(r),
        'recorded_at': DateTime.utc(2026, 3).toIso8601String(),
      }),
      request: r,
    );
    expect(
      () => ImportedLinkedCommitSourceIntent.restore(
        initial.requestJson,
        headRequest: r,
        headObservation: changedParent,
      ),
      throwsFormatException,
    );
  });
}
