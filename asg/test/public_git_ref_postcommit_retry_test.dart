// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart';
import 'public_git_ref_selection_store_test.dart';

void main() {
  test('removing a committed selection requires fresh branch review', () async {
    final records = PublicRecords(), client = PublicClient();
    final c = publicController(client, records);
    addTearDown(c.dispose);
    final key = PublicGitRefSelectionStore.key(c.root);
    final before = Map.of(records.values);
    String? removed;
    records.afterCommit = () async {
      removed = records.values.remove(key);
    };
    await c.inspect(preparePublic(c), confirmed: true);
    await c.save();
    expect(removed, isNotNull);
    expect(records.values, before);
    expect(c.historical, isNull);
    final retryEnabled = c.canSave;
    records.afterCommit = null;
    await c.save();
    expect(client.requests, hasLength(1));
    expect(records.values, before);
    expect(retryEnabled, isFalse);

    await c.inspect(preparePublic(c), confirmed: true);
    expect(c.canSave, isTrue);
    await c.save();
    expect(client.requests, hasLength(2));
    expect(records.values[key], isNotNull);
    expect(c.historical, isNotNull);
  });
}
