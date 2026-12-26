// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/candidate_reopen_context.dart';
import 'package:asg/models/source_edit_proposal.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/source_candidate_fixture.dart' show seed;

SourceEditProposal _parse(String? id) => SourceEditProposal.parse(
  const {
    'summary': 'Review',
    'changes': [
      {
        'path': 'lib/main.dart',
        'before': 'void main() {}',
        'after': 'void main() { return; }',
      },
    ],
  },
  originals: const {'lib/main.dart': 'void main() {}'},
  responseModel: id,
);

// Older reviewed candidates can retain the reported ID without a request.
Map<String, dynamic> _legacy(CandidateReopenBasis basis, String? id) {
  final data = basis.toJson();
  (data['prepared'] as Map<String, dynamic>).remove('sourceRequest');
  (data['evidence'] as Map<String, dynamic>)
    ..['modelRequest'] = null
    ..['responseModel'] = id;
  return data;
}

void main() {
  for (final escape in [r'\ud800', r'\udfff']) {
    final id = jsonDecode('"before${escape}after"') as String;

    test('source review rejects a reported ID containing $escape', () {
      expect(() => _parse(id), throwsFormatException);
    });

    test('retained review rejects $escape without request metadata', () async {
      final fixture = await seed();
      final original = Map.of(fixture.records.values);
      final raw = jsonEncode(_legacy(fixture.basis, id));
      final data = jsonDecode(raw) as Map<String, dynamic>;
      expect(() => CandidateReopenBasis.fromJson(data), throwsFormatException);
      expect(jsonEncode(data), raw);
      expect(fixture.records.values, original);
    });
  }

  test('source review rejects blank, control and overlong IDs', () {
    for (final id in ['', '  ', 'a\nb', 'a\u007fb', 'm' * 4097]) {
      expect(() => _parse(id), throwsFormatException);
    }
  });

  test('absent and exact reported IDs survive review and reopen', () async {
    final fixture = await seed();
    final limit = " ${'m' * 4092}\u{1f680} ";
    expect(limit.length, 4096);
    for (final id in [null, 'm', limit]) {
      expect(_parse(id).responseModel, id);
      final data = _legacy(fixture.basis, id);
      final raw = jsonEncode(data);
      final reopened = CandidateReopenBasis.fromJson(data);
      (data['evidence'] as Map<String, dynamic>)['responseModel'] = 'changed';
      expect(reopened.evidence.proposal.responseModel, id);
      expect(reopened.evidence.modelRequest, isNull);
      expect(reopened.prepared.sourceRequest, isNull);
      expect(jsonEncode(reopened.toJson()), raw);
    }
  });
}
