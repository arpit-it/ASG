// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart' show PublicClient, preparePublic;
import 'public_git_ref_screen_test.dart' show showBranch;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;

void main() {
  testWidgets('Stop stays disabled while a withdrawn branch Save settles', (
    t,
  ) async {
    final client = PublicClient(), records = PublicRecords();
    final c = await showBranch(t, client, records);
    await c.inspect(preparePublic(c), confirmed: true);
    final before = Map.of(records.values);
    final gate = Completer<void>();
    var entered = false;
    records.beforeAuthorize = () {
      entered = true;
      return gate.future;
    };
    final pending = c.save();
    await t.pump();
    expect(entered, isTrue);
    final stop = find.widgetWithText(OutlinedButton, 'Stop public request');
    t.widget<OutlinedButton>(stop).onPressed!();
    await t.pump();
    final finishing = find.widgetWithText(OutlinedButton, 'Finishing cleanup…');
    try {
      expect(c.busy, isTrue);
      expect(c.stopping, isTrue);
      expect(stop, findsNothing);
      expect(t.widget<OutlinedButton>(finishing).onPressed, isNull);
    } finally {
      gate.complete();
      await pending;
    }
    await t.pumpAndSettle();
    expect(c.busy, isFalse);
    expect(c.stopping, isFalse);
    expect(finishing, findsNothing);
    expect(c.historical, isNull);
    expect(records.values, before);
    expect(c.canSave, isFalse);
    expect(client.cancelled, 0);
    expect(client.requests, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });
}
