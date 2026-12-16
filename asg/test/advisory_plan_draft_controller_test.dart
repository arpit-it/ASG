// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/advisory_plan_draft_controller.dart';

import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'advisory_plan_draft_store_test.dart' show draftFixture;

void main() {
  test('cancel retains original approved plan', () async {
    final f = draftFixture();
    final c = AdvisoryPlanDraftController(
      inspection: planningInspection(),
      answer: f.answer,
      store: f.store,
    );
    addTearDown(c.dispose);
    final before = Map.of(f.records.values);
    await c.prepare();
    await c.save(consent: false);
    expect(c.selection, isNull);
    expect(f.records.values, before);
  });
  for (final close in ['withdraw', 'dispose']) {
    test('pending $close cannot commit draft', () async {
      final f = draftFixture();
      final c = AdvisoryPlanDraftController(
        inspection: planningInspection(),
        answer: f.answer,
        store: f.store,
      );
      addTearDown(c.dispose);
      await c.prepare();
      final before = Map.of(f.records.values);
      final entered = Completer<void>(), gate = Completer<void>();
      f.records.beforeWrite = () async {
        entered.complete();
        await gate.future;
      };
      final pending = c.save(consent: true);
      await entered.future;
      if (close == 'dispose') {
        c.dispose();
      } else {
        c.withdraw();
      }
      gate.complete();
      await pending;
      expect(c.saved, isNull);
      expect(f.records.values, before);
    });
  }
  test('failed save retains reviewed draft for explicit retry', () async {
    final f = draftFixture();
    final c = AdvisoryPlanDraftController(
      inspection: planningInspection(),
      answer: f.answer,
      store: f.store,
    );
    addTearDown(c.dispose);
    await c.prepare();
    final selected = c.selection;
    f.records.beforeWrite = () async =>
        throw StateError('Supplied disk failure');
    await c.save(consent: true);
    expect(c.selection, same(selected));
    expect(c.error, isNotNull);
    f.records.beforeWrite = null;
    await c.save(consent: true);
    expect(c.saved!.approved, false);
    expect(c.saved!.text, selected!.text);
  });
  test(
    'withdrawal from save notification refuses before transaction',
    () async {
      final f = draftFixture();
      final c = AdvisoryPlanDraftController(
        inspection: planningInspection(),
        answer: f.answer,
        store: f.store,
      );
      addTearDown(c.dispose);
      await c.prepare();
      final before = Map.of(f.records.values);
      var withdrawn = false;
      c.addListener(() {
        if (c.busy && !withdrawn) {
          withdrawn = true;
          c.withdraw();
        }
      });
      await c.save(consent: true);
      expect(c.saved, isNull);
      expect(f.records.values, before);
    },
  );
}
