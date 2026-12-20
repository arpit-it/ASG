// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart' show PublicClient, preparePublic;
import 'public_git_ref_screen_test.dart' show showBranch;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;
import 'public_git_ref_test.dart' show publicObservation;

void main() {
  testWidgets('covered branch Stop cannot interrupt a pending inspection', (
    t,
  ) async {
    final client = PublicClient();
    final c = await showBranch(t, client, PublicRecords());
    final gate = Completer<void>();
    client.read = (request) async {
      await gate.future;
      return publicObservation(request);
    };
    final pending = c.inspect(preparePublic(c), confirmed: true);
    await t.pump();
    final stop = find.widgetWithText(OutlinedButton, 'Stop public request');
    final retained = t.widget<OutlinedButton>(stop).onPressed!;
    final navigator = Navigator.of(t.element(stop));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Other page')),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Other page'), findsOneWidget);
    retained();
    final premature = client.cancelled;
    navigator.pop();
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    final current = stop.evaluate().isEmpty
        ? null
        : t.widget<OutlinedButton>(stop).onPressed;
    current?.call();
    current?.call();
    gate.complete();
    await pending;
    await t.pumpAndSettle();
    expect(premature, 0);
    expect(current, isNotNull);
    expect(client.cancelled, 1);
    expect(c.observation, isNull);
    expect(c.canSave, isFalse);
    await t.pumpWidget(const SizedBox());
  });
}
