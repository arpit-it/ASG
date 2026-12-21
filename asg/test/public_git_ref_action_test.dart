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
  for (final operation in ['inspect', 'save']) {
    testWidgets('input change during page check retires $operation', (t) async {
      final client = PublicClient(), records = PublicRecords();
      final c = await showBranch(t, client, records);
      final before = Map.of(records.values);
      var changed = false;
      bool stillCurrent() {
        if (!changed) {
          changed = true;
          c.inputsChanged();
        }
        return true;
      }

      if (operation == 'inspect') {
        await c.inspect(
          preparePublic(c),
          confirmed: true,
          stillCurrent: stillCurrent,
        );
        expect(client.requests, isEmpty);
      } else {
        await c.inspect(preparePublic(c), confirmed: true);
        await c.saveAction(stillCurrent: stillCurrent)();
        expect(client.requests, hasLength(1));
      }
      expect(changed, isTrue);
      expect(records.values, before);
      expect(c.historical, isNull);
      expect(c.canSave, isFalse);
      expect(c.busy, isFalse);

      await c.inspect(preparePublic(c), confirmed: true);
      await c.save();
      expect(c.historical, isNotNull);
      expect(client.requests, hasLength(operation == 'inspect' ? 1 : 2));
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('current Stop withdraws only the pending selection write', (
    t,
  ) async {
    final client = PublicClient(), records = PublicRecords();
    final c = await showBranch(t, client, records);
    await c.inspect(preparePublic(c), confirmed: true);
    final before = Map.of(records.values);
    final gate = Completer<void>();
    records.beforeAuthorize = () => gate.future;
    final pending = c.save();
    await t.pump();
    final stop = find.widgetWithText(OutlinedButton, 'Stop public request');
    final current = t.widget<OutlinedButton>(stop).onPressed!;
    current();
    current();
    gate.complete();
    await pending;
    expect(c.historical, isNull);
    expect(records.values, before);
    expect(c.canSave, isFalse);
    expect(client.cancelled, 0);
    expect(client.requests, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('failed selection write requires fresh Save consent', (t) async {
    final client = PublicClient(), records = PublicRecords();
    final c = await showBranch(t, client, records);
    await c.inspect(preparePublic(c), confirmed: true);
    final oldSave = c.save;
    records.fail = true;
    await oldSave();
    expect(c.canSave, isTrue);
    records.fail = false;
    await oldSave();
    expect(c.historical, isNull);
    await c.save();
    expect(c.historical, isNotNull);
    expect(client.requests, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('inspection Stop cannot withdraw a later selection save', (
    t,
  ) async {
    final client = PublicClient(), records = PublicRecords();
    final c = await showBranch(t, client, records);
    final gate = Completer<void>();
    client.read = (request) async {
      await gate.future;
      return publicObservation(request);
    };
    final inspection = c.inspect(preparePublic(c), confirmed: true);
    await t.pump();
    final stop = find.widgetWithText(OutlinedButton, 'Stop public request');
    final stale = t.widget<OutlinedButton>(stop).onPressed!;
    gate.complete();
    await inspection;
    final write = Completer<void>();
    records.beforeAuthorize = () => write.future;
    final pending = c.save();
    await t.pump();
    stale();
    write.complete();
    await pending;
    expect(c.historical, isNotNull);
    expect(client.requests, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('old Stop cannot cancel a later inspection', (t) async {
    final client = PublicClient();
    final c = await showBranch(t, client, PublicRecords());
    var gate = Completer<void>();
    client.read = (request) async {
      await gate.future;
      return publicObservation(request);
    };
    final stop = find.widgetWithText(OutlinedButton, 'Stop public request');
    final first = c.inspect(preparePublic(c), confirmed: true);
    await t.pump();
    final retained = t.widget<OutlinedButton>(stop).onPressed!;
    gate.complete();
    await first;
    await t.pumpAndSettle();
    final prior = c.observation;
    expect(prior, isNotNull);
    gate = Completer<void>();
    final next = c.inspect(preparePublic(c), confirmed: true);
    await t.pump();
    final current = t.widget<OutlinedButton>(stop).onPressed!;
    retained();
    final premature = client.cancelled;
    current();
    gate.complete();
    await next;
    await t.pumpAndSettle();
    expect(premature, 0);
    expect(client.cancelled, 1);
    expect(c.observation, same(prior));
    expect(c.canSave, isFalse);
    expect(client.requests, hasLength(2));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('old Save cannot persist a refreshed reading', (t) async {
    final client = PublicClient(), records = PublicRecords();
    final c = await showBranch(t, client, records);
    final save = find.widgetWithText(FilledButton, 'Save historical selection');
    await c.inspect(preparePublic(c), confirmed: true);
    await t.pumpAndSettle();
    final retained = t.widget<FilledButton>(save).onPressed!;
    final original = c.observation;
    await c.inspect(preparePublic(c), confirmed: true);
    await t.pumpAndSettle();
    expect(c.observation, isNot(same(original)));
    final before = Map.of(records.values);
    retained();
    await t.pumpAndSettle();
    expect(records.values, before);
    expect(c.historical, isNull);
    t.widget<FilledButton>(save).onPressed!();
    await t.pumpAndSettle();
    expect(c.historical, isNotNull);
    expect(client.requests, hasLength(2));
    await t.pumpWidget(const SizedBox());
  });
}
