// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/models/public_git_ref.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart' show PublicClient, preparePublic;
import 'public_git_ref_screen_test.dart' show showBranch;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;
import 'public_git_ref_test.dart' show publicReply;

void main() {
  testWidgets('retained branch time follows successful readings before Save', (
    t,
  ) async {
    final client = PublicClient(), records = PublicRecords();
    final c = await showBranch(t, client, records);
    final before = Map.of(records.values);
    final first = DateTime.utc(2026, 12, 17, 12, 15);
    final later = first.add(const Duration(minutes: 42));
    Finder observed(DateTime time) => find.text('Observed: ${time.toLocal()}');

    Future<void> refresh(DateTime? time) async {
      client.read = (request) async {
        if (time == null) throw StateError('Lookup unavailable');
        return PublicGitRefObservation.parse(
          publicReply(),
          request: request,
          observedAt: time,
        );
      };
      await c.inspect(preparePublic(c), confirmed: true);
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Save historical selection'));
      await t.pumpAndSettle();
      expect(records.values, before);
    }

    await refresh(first);
    expect(observed(first), findsOneWidget);
    await refresh(null);
    expect(c.error, isNotNull);
    expect(observed(first), findsOneWidget);
    await refresh(later);
    expect(observed(first), findsNothing);
    expect(observed(later), findsOneWidget);
    expect(client.requests, hasLength(3));
    await t.pumpWidget(const SizedBox());
  });
}
