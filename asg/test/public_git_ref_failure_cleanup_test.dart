// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/models/public_git_ref.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart' show PublicClient, preparePublic;
import 'public_git_ref_screen_test.dart' show showBranch;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;

void main() {
  testWidgets('failed lookup disables Stop until automatic cleanup settles', (
    t,
  ) async {
    final read = Completer<PublicGitRefObservation>();
    final cleanup = Completer<void>();
    final client = PublicClient()..read = (_) => read.future;
    client.stop = () => cleanup.future;
    final records = PublicRecords();
    final c = await showBranch(t, client, records);
    final before = Map.of(records.values);
    final pending = c.inspect(preparePublic(c), confirmed: true);
    await t.pump();
    final stop = find.widgetWithText(OutlinedButton, 'Stop public request');
    expect(t.widget<OutlinedButton>(stop).onPressed, isNotNull);
    read.completeError(StateError('lookup failed'));
    await t.pump();
    try {
      expect(client.cancelled, 1);
      expect(c.stopping, isTrue);
      expect(stop, findsNothing);
      final finishing = find.widgetWithText(
        OutlinedButton,
        'Finishing cleanup…',
      );
      expect(t.widget<OutlinedButton>(finishing).onPressed, isNull);
    } finally {
      cleanup.complete();
      await pending;
    }
    await t.pumpAndSettle();
    expect(c.busy, isFalse);
    expect(c.stopping, isFalse);
    expect(c.canSave, isFalse);
    client.read = null;
    await c.inspect(preparePublic(c), confirmed: true);
    await t.pumpAndSettle();
    expect(c.canSave, isTrue);
    expect(client.requests, hasLength(2));
    expect(records.values, before);
    await t.pumpWidget(const SizedBox());
  });
}
