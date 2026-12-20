// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart' show PublicClient, preparePublic;
import 'public_git_ref_screen_test.dart' show showBranch;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;

void main() {
  testWidgets('returning to branch review cannot revive a pending Save', (
    t,
  ) async {
    final client = PublicClient(), records = PublicRecords();
    final c = await showBranch(t, client, records);
    await c.inspect(preparePublic(c), confirmed: true);
    await t.pumpAndSettle();
    final before = Map.of(records.values);
    final save = find.widgetWithText(FilledButton, 'Save historical selection');
    await t.ensureVisible(save);
    await t.pumpAndSettle();
    final nav = Navigator.of(t.element(save));
    final gate = Completer<void>();
    var entered = false;
    records.beforeAuthorize = () {
      entered = true;
      return gate.future;
    };
    await t.tap(save);
    await t.pump();
    expect(entered, isTrue);
    final route = MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('Other page')),
    );

    nav.push(route);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Other page'), findsOneWidget);
    nav.pop();
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(save, findsOneWidget);
    gate.complete();
    await t.pumpAndSettle();
    expect(records.values, before);
    expect(c.historical, isNull);
    expect(c.canSave, isTrue);
    records.beforeAuthorize = null;
    await t.ensureVisible(save);
    await t.pumpAndSettle();
    await t.tap(save);
    await t.pumpAndSettle();
    expect(c.historical, isNotNull);
    expect(client.requests, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });
}
