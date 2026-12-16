// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/public_git_ref.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:flutter_test/flutter_test.dart';

PublicGitRefRequest publicRequest() => PublicGitRefRequest(
  owner: 'Example',
  repository: 'Repo',
  branch: 'feature/fix',
);
String publicReply({String branch = 'feature/fix', String? sha}) => jsonEncode({
  'name': branch,
  'commit': {'sha': sha ?? 'a' * 40},
  'ignored_private_author': 'PRIVATE_CANARY',
});
PublicGitRefObservation publicObservation([PublicGitRefRequest? request]) =>
    PublicGitRefObservation.parse(
      publicReply(branch: (request ?? publicRequest()).branch),
      request: request ?? publicRequest(),
      observedAt: DateTime.utc(2026, 12, 17),
    );
PublicGitRefSelection publicSelection() => PublicGitRefSelection(
  workspaceId: InspectedFolderStore.workspaceId('/workspace'),
  observation: publicObservation(),
  selectedAt: DateTime.utc(2026, 12, 17),
);
void main() {
  test('literal public route normalizes repository and encodes branch as one segment', () {
    final r = publicRequest();
    expect(r.owner, 'example');
    expect(
      r.endpoint.toString(),
      'https://api.github.com/repos/example/repo/branches/feature%2Ffix',
    );
    for (final branch in [
      '*',
      'main?PRIVATE',
      '../main',
      'main.lock',
      'a//b',
      'main\n',
      'é',
    ]) {
      expect(
        () => PublicGitRefRequest(
          owner: 'owner',
          repository: 'repo',
          branch: branch,
        ),
        throwsFormatException,
      );
    }
    for (final repo in ['repo.git', 'https://PRIVATE@host/repo', '..']) {
      expect(
        () => PublicGitRefRequest(
          owner: 'owner',
          repository: repo,
          branch: 'main',
        ),
        throwsFormatException,
      );
    }
  });
  test(
    'only exact branch/nonzero supported SHA survives public API parsing',
    () {
      expect(publicObservation().commit, 'a' * 40);
      for (final raw in [
        publicReply(branch: 'other'),
        publicReply(sha: '0' * 40),
        publicReply(sha: 'PRIVATE'),
        publicReply().replaceFirst('"name":', '"name":"other","name":'),
        'x' * 65537,
      ]) {
        expect(
          () => PublicGitRefObservation.parse(
            raw,
            request: publicRequest(),
            observedAt: DateTime.now(),
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.toString(),
              'privacy',
              isNot(contains('PRIVATE')),
            ),
          ),
        );
      }
    },
  );
  test(
    'historical record roundtrips only bounded public data with no authority',
    () {
      final raw = publicSelection().encode();
      expect(raw, isNot(contains('PRIVATE')));
      final d = PublicGitRefSelection.decode(raw);
      expect(d.encode(), raw);
      expect(d.observation.request.digest, publicRequest().digest);
    },
  );
  test('stored schema refuses authority/private extras/digests/types and duplicates', () {
    final data = jsonDecode(publicSelection().encode()) as Map<String, dynamic>;
    for (final pair in [
      ('version', 1.0),
      ('version', true),
      ('execution_authorized', true),
      ('connection_verified', true),
      ('headers', 'PRIVATE'),
    ]) {
      final altered = Map<String, dynamic>.from(data)..[pair.$1] = pair.$2;
      expect(
        () => PublicGitRefSelection.decode(jsonEncode(altered)),
        throwsFormatException,
      );
    }
    final changed = jsonDecode(publicSelection().encode());
    changed['observation']['request_sha256'] = 'b' * 64;
    expect(
      () => PublicGitRefSelection.decode(jsonEncode(changed)),
      throwsFormatException,
    );
    expect(
      () => PublicGitRefSelection.decode(
        publicSelection().encode().replaceFirst(
          '"version":1',
          '"version":1,"version":1',
        ),
      ),
      throwsFormatException,
    );
  });
}
