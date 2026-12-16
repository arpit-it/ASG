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
GitRemoteReadRequest linkedRequest({String root = '/selected/folder'}) =>
    GitRemoteReadRequest.linked(
      root: root,
      python: '/trusted/python',
      metadataRoot: '/common/worktrees/one',
      commonRoot: '/common',
    );
Map<String, dynamic> linkedReply(GitRemoteReadRequest r) => {
  'version': 1,
  'scope': 'declared-linked-git-remotes',
  'request_sha256': r.digest,
  'layout_sha256': {
    'gitfile': 'a' * 64,
    'backlink': 'b' * 64,
    'commondir': 'c' * 64,
  },
  'observation': reply(),
};
void main() {
  test('linked intent requires separate literal three-root geometry', () {
    final r = linkedRequest();
    expect(r.linked, isTrue);
    expect(r.commonRoot, '/common');
    expect(r.metadataRoot, '/common/worktrees/one');
    for (final private in [
      '/different/one',
      '/common/worktrees/one/deeper',
      '/common/worktrees/',
    ]) {
      expect(
        () => GitRemoteReadRequest.linked(
          root: '/selected/folder',
          python: '/trusted/python',
          metadataRoot: private,
          commonRoot: '/common',
        ),
        throwsFormatException,
      );
    }
    expect(
      () => GitRemoteReadRequest.linked(
        root: '/common/work',
        python: '/trusted/python',
        metadataRoot: '/common/worktrees/one',
        commonRoot: '/common',
      ),
      throwsFormatException,
    );
  });
  test('linked response binds exact request and safe markers without pointer values', () {
    final r = linkedRequest(),
        value = GitRemoteObservation.parse(
          jsonEncode(linkedReply(linkedRequest())),
          request: linkedRequest(),
        );
    expect(value.requestDigest, r.digest);
    expect(value.layoutDigests, {
      'gitfile': 'a' * 64,
      'backlink': 'b' * 64,
      'commondir': 'c' * 64,
    });
    expect(() => value.layoutDigests.clear(), throwsUnsupportedError);
    expect(
      () => GitRemoteObservation.parse(jsonEncode(linkedReply(r))),
      throwsFormatException,
    );
    expect(
      () => GitRemoteObservation.parse(jsonEncode(reply()), request: r),
      throwsFormatException,
    );
    expect(
      () => GitRemoteObservation.parse(
        jsonEncode(linkedReply(r)),
        request: linkedRequest(root: '/other/folder'),
      ),
      throwsFormatException,
    );
  });
  test(
    'linked envelope rejects missing or forged acquisition binding privately',
    () {
      final r = linkedRequest();
      for (final key in ['request_sha256', 'scope', 'layout_sha256']) {
        final v = linkedReply(r)..[key] = 'PRIVATE_UNTRUSTED';
        expect(
          () => GitRemoteObservation.parse(jsonEncode(v), request: r),
          throwsA(
            isA<FormatException>().having(
              (e) => e.toString(),
              'private',
              isNot(contains('PRIVATE')),
            ),
          ),
        );
      }
      final version = linkedReply(r)..['version'] = 1.0;
      expect(
        () => GitRemoteObservation.parse(jsonEncode(version), request: r),
        throwsFormatException,
      );
      final v = linkedReply(r)..['layout_sha256'] = null;
      expect(
        () => GitRemoteObservation.parse(jsonEncode(v), request: r),
        throwsFormatException,
      );
    },
  );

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
