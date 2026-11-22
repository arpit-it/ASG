// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_observation.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_request.dart';

import 'imported_linked_commit_edit_comparison_request_test.dart' show intent;

Map<String, Object?> receipt(ImportedLinkedCommitEditComparisonRequest r) => {
  ...r.responseBinding,
  'status': 'matching',
  'reason': null,
  'original_tree': r.originalTree,
  'proposed_tree': r.proposedTree,
  'original_fingerprint': r.expectedOriginalFingerprint,
  'proposed_fingerprint': r.expectedProposedFingerprint,
  'original_files': r.originalFiles,
  'proposed_files': r.proposedFiles,
  'original_directories': r.originalDirectories,
  'proposed_directories': r.proposedDirectories,
  'original_bytes': r.originalBytes,
  'proposed_bytes': r.proposedBytes,
  'original_selected': {
    'mode': r.beforeMode,
    'git_blob': r.beforeGitBlob,
    'sha256': r.beforeHash,
    'byte_length': r.beforeByteLength,
  },
  'proposed_selected': {
    'mode': r.afterMode,
    'git_blob': r.afterGitBlob,
    'sha256': r.afterHash,
    'byte_length': r.afterByteLength,
  },
  'selected_matches': true,
  'comparison': {
    'schemaVersion': 1,
    'commit': r.commit,
    'digest': r.expectedProposedFingerprint,
    'counts': {'added': 0, 'modified': 1, 'removed': 0, 'executableChanged': 0},
    'changes': [
      {'path': r.selectedPath, 'kind': 'modified', 'executableChanged': false},
    ],
    'truncated': false,
  },
  'descriptor_peak': 128,
  'source_verified': false,
  'mutation_authorized': false,
  'execution_authorized': false,
  'working_tree': 'unknown',
  'conflict': 'unknown',
  'recorded_at': '2026-11-22T00:00:00.000Z',
};
ImportedLinkedCommitEditComparisonObservation parse(
  Map<String, Object?> d,
  ImportedLinkedCommitEditComparisonRequest r,
) => ImportedLinkedCommitEditComparisonObservation.fromJson(
  jsonEncode(d),
  request: r,
);
void main() {
  test('matching complete bound observation is dated and never authority', () {
    final r = intent(), o = parse(receipt(intent()), intent());
    expect(o.status, ImportedLinkedCommitEditComparisonStatus.matching);
    expect(o.requestDigest, r.digest);
    expect(o.comparison!.modified, 1);
    expect(o.authorizesExecution, false);
    expect(o.sourceVerified, false);
  });
  test('all refusal reasons clear every observed fact including peak', () {
    final r = intent();
    for (final reason
        in ImportedLinkedCommitEditComparisonObservation.refusalReasons) {
      final d = receipt(r)
        ..['status'] = 'refused'
        ..['reason'] = reason;
      for (final k
          in ImportedLinkedCommitEditComparisonRequest.observationFacts) {
        d[k] = null;
      }
      expect(parse(d, r).cleanupUncertain, reason == 'cleanup_uncertain');
      for (final k
          in ImportedLinkedCommitEditComparisonRequest.observationFacts) {
        final changed = Map<String, Object?>.of(d)..[k] = 1;
        expect(() => parse(changed, r), throwsFormatException, reason: k);
      }
    }
  });
  test('bound labels types order duplicate framing and overflow refuse', () {
    final r = intent(), d = receipt(intent());
    for (final k in r.responseBinding.keys) {
      expect(
        () => parse(Map.of(d)..[k] = null, r),
        throwsFormatException,
        reason: k,
      );
    }
    for (final raw in [
      '${jsonEncode(d)}\n',
      jsonEncode(Map.fromEntries(d.entries.toList().reversed)),
      jsonEncode(d).replaceFirst('{', '{"version":1,'),
      'x' * 32769,
    ]) {
      expect(
        () => ImportedLinkedCommitEditComparisonObservation.fromJson(
          raw,
          request: r,
        ),
        throwsFormatException,
      );
    }
    for (final k in [
      'source_verified',
      'mutation_authorized',
      'execution_authorized',
    ]) {
      expect(() => parse(Map.of(d)..[k] = true, r), throwsFormatException);
    }
  });
  test(
    'expected fingerprint cannot hide inconsistent complete or selected facts',
    () {
      final r = intent();
      for (final k in [
        'original_tree',
        'proposed_tree',
        'original_files',
        'proposed_bytes',
        'original_directories',
        'proposed_selected',
        'descriptor_peak',
        'selected_matches',
      ]) {
        final d = receipt(r);
        d[k] = k == 'descriptor_peak'
            ? 129
            : k == 'selected_matches'
            ? false
            : null;
        expect(() => parse(d, r), throwsFormatException, reason: k);
      }
      final d = receipt(r)..['status'] = 'changed';
      expect(() => parse(d, r), throwsFormatException);
    },
  );
  test('directory-only stable difference is changed with zero file rows', () {
    final r = intent(), d = receipt(intent());
    d['status'] = 'changed';
    d['original_fingerprint'] = 'a' * 64;
    d['proposed_fingerprint'] = 'b' * 64;
    d['original_tree'] = 'c' * 40;
    d['proposed_tree'] = 'd' * 40;
    d['original_bytes'] = r.originalBytes;
    d['proposed_bytes'] = r.originalBytes;
    d['proposed_directories'] = r.originalDirectories + 1;
    d['proposed_selected'] = d['original_selected'];
    d['selected_matches'] = false;
    d['comparison'] = {
      'schemaVersion': 1,
      'commit': r.commit,
      'digest': 'b' * 64,
      'counts': {
        'added': 0,
        'modified': 0,
        'removed': 0,
        'executableChanged': 0,
      },
      'changes': [],
      'truncated': false,
    };
    expect(
      parse(d, r).status,
      ImportedLinkedCommitEditComparisonStatus.changed,
    );
  });
  test(
    'changed observations never admit truncated rows or wrong delta arithmetic',
    () {
      final r = intent();
      for (final truncated in [false, true]) {
        final d = receipt(r)
          ..['status'] = 'changed'
          ..['original_fingerprint'] = 'a' * 64;
        d['comparison'] = {
          'schemaVersion': 1,
          'commit': r.commit,
          'digest': r.expectedProposedFingerprint,
          'counts': {
            'added': 1,
            'modified': 0,
            'removed': 0,
            'executableChanged': 0,
          },
          'changes': truncated
              ? []
              : [
                  {'path': 'new', 'kind': 'added', 'executableChanged': false},
                ],
          'truncated': truncated,
        };
        expect(() => parse(d, r), throwsFormatException);
      }
    },
  );
  test(
    'impossible tree counts selected hashes and omitted selected delta refuse',
    () {
      final r = intent();
      final cases = <Map<String, Object?>>[];
      for (final pair in [
        ['original_tree', '0' * 40],
        ['original_tree', '4b825dc642cb6eb9a060e54bf8d69288fbee4904'],
        ['original_files', 0],
        ['original_bytes', 262144],
      ]) {
        cases.add(
          receipt(r)
            ..['status'] = 'changed'
            ..['original_fingerprint'] = 'a' * 64
            ..[pair[0] as String] = pair[1],
        );
      }
      final omitted = receipt(r)
        ..['status'] = 'changed'
        ..['original_fingerprint'] = 'a' * 64;
      final c = omitted['comparison'] as Map<String, Object?>;
      c['changes'] = [
        {'path': 'unrelated', 'kind': 'modified', 'executableChanged': false},
      ];
      cases.add(omitted);
      final empty = receipt(r)
        ..['status'] = 'changed'
        ..['original_fingerprint'] = 'a' * 64;
      (empty['original_selected'] as Map<String, Object?>)['byte_length'] = 0;
      cases.add(empty);
      final equal = receipt(r)
        ..['status'] = 'changed'
        ..['original_fingerprint'] = 'a' * 64
        ..['proposed_fingerprint'] = 'a' * 64;
      (equal['comparison'] as Map<String, Object?>)['digest'] = 'a' * 64;
      cases.add(equal);
      for (final d in cases) {
        expect(() => parse(d, r), throwsFormatException);
      }
    },
  );
  test('nested canonical order and 512 byte changed paths are enforced', () {
    final r = intent();
    for (final key in ['comparison', 'counts', 'row']) {
      final d = receipt(r),
          c = receipt(r)['comparison'] as Map<String, Object?>;
      if (key == 'comparison') {
        d['comparison'] = Map.fromEntries(c.entries.toList().reversed);
      } else {
        d['comparison'] = c;
        if (key == 'counts') {
          final counts = c['counts'] as Map<String, Object?>;
          c['counts'] = Map.fromEntries(counts.entries.toList().reversed);
        } else {
          final row = (c['changes'] as List).single as Map<String, Object?>;
          c['changes'] = [Map.fromEntries(row.entries.toList().reversed)];
        }
      }
      expect(() => parse(d, r), throwsFormatException, reason: key);
    }
    final d = receipt(r)
      ..['status'] = 'changed'
      ..['original_fingerprint'] = 'a' * 64;
    final c = d['comparison'] as Map<String, Object?>;
    c['counts'] = {
      'added': 0,
      'modified': 2,
      'removed': 0,
      'executableChanged': 0,
    };
    c['changes'] = [
      {
        'path': List.filled(6, 'a' * 90).join('/'),
        'kind': 'modified',
        'executableChanged': false,
      },
      {'path': r.selectedPath, 'kind': 'modified', 'executableChanged': false},
    ];
    expect(() => parse(d, r), throwsFormatException);
  });
}
