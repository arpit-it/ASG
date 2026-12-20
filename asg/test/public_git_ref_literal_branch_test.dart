// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/models/public_git_ref.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart'
    show PublicClient, publicController;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;
import 'public_git_ref_test.dart' show publicObservation, publicSelection;

void main() {
  for (final branch in ['HEAD', '-draft', 'head', 'release/-draft']) {
    final allowed = branch == 'head' || branch == 'release/-draft';
    test(
      'branch review ${allowed ? "accepts" : "rejects"} $branch before transport',
      () {
        final client = PublicClient(), records = PublicRecords();
        final before = Map.of(records.values);
        final c = publicController(client, records);
        addTearDown(c.dispose);
        final request = c.prepare(
          owner: 'Example',
          repository: 'Repo',
          branch: branch,
        );
        expect(request?.branch, allowed ? branch : null);
        expect(c.confirming, allowed);
        expect(client.requests, isEmpty);
        expect(records.values, before);
      },
    );
  }

  test('historical HEAD selection remains readable', () {
    final original = publicSelection();
    final request = PublicGitRefRequest(
      owner: 'Example',
      repository: 'Repo',
      branch: 'HEAD',
    );
    final raw = PublicGitRefSelection(
      workspaceId: original.workspaceId,
      observation: publicObservation(request),
      selectedAt: original.selectedAt,
    ).encode();
    final restored = PublicGitRefSelection.decode(raw);
    expect(restored.observation.request.branch, 'HEAD');
    expect(restored.encode(), raw);
  });
}
