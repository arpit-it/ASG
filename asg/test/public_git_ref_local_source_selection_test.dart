// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/public_git_ref.dart';
import 'package:asg/models/public_git_ref_local_source_selection.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:flutter_test/flutter_test.dart';

String publicLocalRecord({
  String root = '/project',
  String? commit,
  String branch = 'main',
}) {
  final request = PublicGitRefRequest(
    owner: 'example',
    repository: 'repo',
    branch: branch,
  );
  final observation = PublicGitRefObservation.parse(
    jsonEncode({
      'name': branch,
      'commit': {'sha': commit ?? 'b' * 40},
    }),
    request: request,
    observedAt: DateTime.utc(2026, 12, 17),
  );
  return PublicGitRefSelection(
    workspaceId: InspectedFolderStore.workspaceId(root),
    observation: observation,
    selectedAt: DateTime.utc(2026, 12, 17),
  ).encode();
}

void main() {
  test('typed historical target binds exact raw record without gaining read authority', () {
    final raw = publicLocalRecord(),
        target = PublicGitRefLocalSourceSelection.capture(
          publicLocalRecord(),
          workspaceId: InspectedFolderStore.workspaceId('/project'),
        );
    expect(target.commit, 'b' * 40);
    expect(target.recordJson, raw);
    final spaced = PublicGitRefLocalSourceSelection.capture(
      '$raw ',
      workspaceId: target.workspaceId,
    );
    expect(spaced.selection.encode(), target.selection.encode());
    expect(spaced.digest, isNot(target.digest));
    expect(jsonDecode(target.recordJson)['execution_authorized'], isFalse);
  });
  test('foreign corrupt oversize and extra private fields refuse before a target exists', () {
    for (final raw in [
      publicLocalRecord(root: '/other'),
      '{"private":"PRIVATE"}',
      ' ' * 4097,
      publicLocalRecord().replaceFirst(
        '"version":1',
        '"version":1,"private":"PRIVATE"',
      ),
    ]) {
      expect(
        () => PublicGitRefLocalSourceSelection.capture(
          raw,
          workspaceId: InspectedFolderStore.workspaceId('/project'),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.toString(),
            'private',
            isNot(contains('PRIVATE')),
          ),
        ),
      );
    }
  });
}
