// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/git_remote_observation.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> reply() => {
  'version': 1,
  'scope': 'declared-git-remotes',
  'status': 'observed',
  'reason': null,
  'remotes': [
    {
      'name': 'origin',
      'kind': 'https',
      'host': 'example.com',
      'path': null,
      'redacted': true,
    },
  ],
  'effective_configuration': false,
  'network_contacted': false,
  'credentials_retained': false,
};
void main() {
  test('only safe redacted identity survives typed decoding', () {
    final value = GitRemoteObservation.parse(jsonEncode(reply()));
    expect(
      value.remotes.single.displayIdentity,
      'https://example.com · private URL omitted',
    );
    expect(() => value.remotes.clear(), throwsUnsupportedError);
  });
  test('private malformed response never escapes error or typed values', () {
    for (final field in ['host', 'path', 'name', 'kind']) {
      final value = reply();
      (value['remotes'] as List).single[field] =
          'PRIVATE_TOKEN@secret?credential';
      expect(
        () => GitRemoteObservation.parse(jsonEncode(value)),
        throwsA(
          isA<FormatException>().having(
            (e) => e.toString(),
            'privacy',
            isNot(contains('PRIVATE')),
          ),
        ),
      );
    }
  });
  test(
    'unsafe authority, duplicates, mixed failure rows and oversize refuse',
    () {
      for (final value in [
        reply()..['network_contacted'] = true,
        reply()..['extra'] = 'PRIVATE',
        reply()..['status'] = 'changed',
        reply()
          ..['remotes'] = [
            ...(reply()['remotes'] as List),
            ...(reply()['remotes'] as List),
          ],
      ]) {
        expect(
          () => GitRemoteObservation.parse(jsonEncode(value)),
          throwsFormatException,
        );
      }
      expect(
        () => GitRemoteObservation.parse(' ' * 16385),
        throwsFormatException,
      );
      final raw = jsonEncode(reply())
          .replaceFirst('"version":1', '"version":1,"version":1');
      expect(() => GitRemoteObservation.parse(raw), throwsFormatException);
    },
  );
}
