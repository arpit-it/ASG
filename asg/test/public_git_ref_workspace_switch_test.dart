// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart';
import 'public_git_ref_screen_test.dart' show showBranch, fillPublic;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;
import 'public_git_ref_test.dart' show publicObservation;

void main() {
  for (final stop in [false, true]) {
    final label = stop ? 'Stop public request' : 'Review public branch';
    testWidgets('restoring workspace retires queued $label', (t) async {
      final client = PublicClient(), records = PublicRecords();
      final c = publicController(client, records);
      var active = true;
      Widget page() => MaterialApp(
        home: PublicGitRefScreen(
          root: c.root,
          records: records,
          controller: c,
          workspaceCurrent: () => active,
        ),
      );
      await t.pumpWidget(page());
      await fillPublic(t);
      await t.pumpAndSettle();
      final gate = Completer<void>();
      client.read = (request) async {
        await gate.future;
        return publicObservation(request);
      };
      final pending = stop
          ? c.inspect(preparePublic(c), confirmed: true)
          : Future<void>.value();
      await t.pump();
      VoidCallback action() => t
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text(label),
              matching: find.bySubtype<ButtonStyleButton>(),
            ),
          )
          .onPressed!;
      final retained = action();
      active = false;
      await t.pumpWidget(page());
      active = true;
      await t.pumpWidget(page());
      retained();
      await t.pump();
      final premature = client.cancelled;
      final prompted = c.confirming;
      if (!prompted && premature == 0) {
        action()();
      }
      gate.complete();
      await pending;
      await t.pumpAndSettle();
      expect(premature, 0);
      expect(prompted, isFalse);
      if (stop) {
        expect(client.cancelled, 1);
        expect(c.observation, isNull);
        expect(c.busy, isFalse);
      } else {
        expect(find.text('Read public branch'), findsOneWidget);
        expect(client.requests, isEmpty);
        await t.tap(find.text('Cancel'));
        await t.pumpAndSettle();
      }
    });
  }

  testWidgets('withdrawn parent retires the branch read prompt before return', (
    t,
  ) async {
    final records = PublicRecords(), client = PublicClient();
    final c = publicController(client, records);
    var active = true;
    Widget page() => MaterialApp(
      home: PublicGitRefScreen(
        root: c.root,
        records: records,
        controller: c,
        workspaceCurrent: () => active,
      ),
    );
    await t.pumpWidget(page());
    await fillPublic(t);
    await t.pumpAndSettle();
    final review = find.text('Review public branch');
    final read = find.widgetWithText(FilledButton, 'Read public branch');
    await t.ensureVisible(review);
    await t.pumpAndSettle();
    await t.tap(review);
    await t.pumpAndSettle();
    final retained = t.widget<FilledButton>(read).onPressed!;
    active = false;
    await t.pumpWidget(page());
    await t.pumpAndSettle();
    active = true;
    await t.pumpWidget(page());
    retained();
    await t.pumpAndSettle();
    expect(client.requests, isEmpty);
    expect(c.confirming, isFalse);
    await t.tap(review);
    await t.pumpAndSettle();
    await t.tap(read);
    await t.pumpAndSettle();
    expect(client.requests, hasLength(1));
  });

  for (final committed in [false, true]) {
    testWidgets(
      'workspace replacement isolates pending Save (committed: $committed)',
      (t) async {
        final records = PublicRecords();
        records.values[InspectedFolderStore.key] = '["/workspace","/other"]';
        final before = Map.of(records.values);
        final first = PublicClient(), second = PublicClient();
        final old = await showBranch(t, first, records);
        await old.inspect(preparePublic(old), confirmed: true);
        await t.pumpAndSettle();
        final gate = Completer<void>();
        var entered = false;
        Future<void> hold() {
          entered = true;
          return gate.future;
        }

        if (committed) {
          records.afterCommit = hold;
        } else {
          records.beforeAuthorize = hold;
        }
        final save = find.widgetWithText(
          FilledButton,
          'Save historical selection',
        );
        await t.ensureVisible(save);
        await t.pumpAndSettle();
        await t.tap(save);
        await t.pump();
        expect(entered, isTrue);
        final atSwitch = Map.of(records.values);
        expect(atSwitch.length, before.length + (committed ? 1 : 0));
        final next = publicController(second, records, root: '/other');
        await t.pumpWidget(
          MaterialApp(
            home: PublicGitRefScreen(
              root: next.root,
              records: records,
              controller: next,
            ),
          ),
        );
        await next.inspect(preparePublic(next), confirmed: true);
        final reading = next.observation;
        gate.complete();
        await t.pumpAndSettle();
        expect(records.values, atSwitch);
        expect(next.observation, same(reading));
        expect(next.historical, isNull);
        expect(next.error, isNull);
        expect(next.canSave, isTrue);
        expect(first.disposed, 1);
        expect(second.requests, hasLength(1));
      },
    );
  }

  for (final pending in [true, false]) {
    final stage = pending ? 'pending' : 'queued';
    testWidgets('restoring parent ownership does not revive a $stage Save', (
      t,
    ) async {
      final records = PublicRecords(), client = PublicClient();
      final c = publicController(client, records);
      final before = Map.of(records.values);
      var active = true;
      Widget page() => MaterialApp(
        home: PublicGitRefScreen(
          root: c.root,
          records: records,
          controller: c,
          workspaceCurrent: () => active,
        ),
      );
      await t.pumpWidget(page());
      await c.inspect(preparePublic(c), confirmed: true);
      await t.pumpAndSettle();
      final save = find.widgetWithText(
        FilledButton,
        'Save historical selection',
      );
      await t.ensureVisible(save);
      await t.pumpAndSettle();
      final gate = Completer<void>();
      var entered = false;
      records.beforeAuthorize = () {
        entered = true;
        return gate.future;
      };
      final retained = t.widget<FilledButton>(save).onPressed!;
      if (pending) {
        retained();
        await t.pump();
        expect(entered, isTrue);
      }
      active = false;
      await t.pumpWidget(page());
      active = true;
      await t.pumpWidget(page());
      if (!pending) retained();
      gate.complete();
      await t.pumpAndSettle();
      expect(entered, pending);
      expect(records.values, before);
      expect(c.canSave, isTrue);
      records.beforeAuthorize = null;
      await t.ensureVisible(save);
      await t.pumpAndSettle();
      await t.tap(save);
      await t.pumpAndSettle();
      expect(c.historical, isNotNull);
      expect(client.requests, hasLength(1));
    });
  }
  testWidgets('workspace switch isolates in-flight branch reads and Stop', (
    t,
  ) async {
    final records = PublicRecords();
    records.values[InspectedFolderStore.key] = '["/workspace","/other"]';
    final before = Map.of(records.values);
    final first = PublicClient(), second = PublicClient();
    final oldGate = Completer<void>(), newGate = Completer<void>();
    first.read = (request) async {
      await oldGate.future;
      return publicObservation(request);
    };
    final old = await showBranch(t, first, records);
    final pending = old.inspect(preparePublic(old), confirmed: true);
    await t.pump();
    final stop = find.widgetWithText(OutlinedButton, 'Stop public request');
    final retained = t.widget<OutlinedButton>(stop).onPressed!;
    expect(first.requests, hasLength(1));

    final next = publicController(second, records, root: '/other');
    await t.pumpWidget(
      MaterialApp(
        home: PublicGitRefScreen(
          root: next.root,
          records: records,
          controller: next,
        ),
      ),
    );
    expect(first.disposed, 1);
    expect(second.requests, isEmpty);
    final request = preparePublic(next);
    final fresh = publicObservation(request);
    second.read = (_) async {
      await newGate.future;
      return fresh;
    };
    final reading = next.inspect(request, confirmed: true);
    await t.pump();
    retained();
    oldGate.complete();
    await pending;
    await t.pump();
    expect(old.observation, isNull);
    expect(next.busy, isTrue);
    expect(next.observation, isNull);
    expect(next.canSave, isFalse);
    expect(second.cancelled, 0);

    newGate.complete();
    await reading;
    await t.pumpAndSettle();
    expect(second.requests, hasLength(1));
    expect(next.observation, same(fresh));
    expect(next.canSave, isTrue);
    expect(records.values, before);
    await t.pumpWidget(const SizedBox());
    expect(first.disposed, 1);
    expect(second.disposed, 1);
  });
}
