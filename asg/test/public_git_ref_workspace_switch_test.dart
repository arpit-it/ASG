// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart';
import 'public_git_ref_screen_test.dart' show showBranch;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;
import 'public_git_ref_test.dart' show publicObservation;

void main() {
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
